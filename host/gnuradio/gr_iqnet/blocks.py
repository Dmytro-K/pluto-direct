# SPDX-License-Identifier: BSD-2-Clause
"""The blocks `source` (receive) and `sink` (transmit).

Rules of the GNU Radio scheduler that shape this file:
  - An exception in start() hangs top_block.start() for ever. So the constructor does what can
    fail, and start() only logs.
  - An exception in work() or in a message handler ends the thread of the block, silently.
  - stop() is called after work() has returned, so work() never waits for long. An exception in
    stop() aborts the whole program.
"""
import atexit
import ctypes as C
import functools
import sys
import time

import numpy as np
import pmt
from gnuradio import gr

from . import iqnet

# GNU Radio type: numpy type, IQNET_FORMAT_*
TYPES = {"fc32": (np.complex64, iqnet.FORMAT_CF32), "sc16": ((np.int16, 2), iqnet.FORMAT_CS16),
         "sc8": ((np.int8, 2), iqnet.FORMAT_CS8)}
WIRES = {"auto": iqnet.WIRE_AUTO, "cs16": iqnet.WIRE_CS16, "cs12": iqnet.WIRE_CS12,
         "cs8": iqnet.WIRE_CS8, "ad8-b32": iqnet.WIRE_AD8, "ad6-b32": iqnet.WIRE_AD6}
CHANNELS = {"A": (0,), "B": (1,), "AB": (0, 1)}  # channels of the board, in the order of the ports
AGC_MODES = {"off": iqnet.AGC_OFF, "slow": iqnet.AGC_SLOW, "fast": iqnet.AGC_FAST,
             "hybrid": iqnet.AGC_HYBRID}
RADIO_MODES = {"on": 0, "optional": iqnet.OPEN_RADIO_OPTIONAL, "off": iqnet.OPEN_NO_RADIO}
FACTORS = (0, 1, 2, 4, 8)

WORK_DONE = -1
TIMEOUT_MS = 100  # the longest wait in work(), and so the delay of stop()
REPORT_S = 1.0    # at most one report of losses in this time
# Python gives the GIL to the next thread after this time if it is asked to. With its default of
# 5 ms one busy Python block makes the stream break at high rates.
SWITCH_INTERVAL_S = 1e-4

# Blocks whose thread may run. GNU Radio keeps only the C++ part of a Python block alive, so
# without this a block that the program has no reference to could disappear while it runs.
_running = set()


@atexit.register
def _stop_all():
    """A program may end without stopping its flowgraph: the transmitter must not stay on.

    Waiting for the threads is for Python itself: one that needs the interpreter while that is
    being taken down never returns, and then the program does not end.
    """
    for block in list(_running):
        block._halt()
    end = time.monotonic() + 1.0
    while _running and time.monotonic() < end:
        time.sleep(0.01)
    time.sleep(0.01)  # the way from stop() to the end of the thread


def _choice(options, name, value):
    if value not in options:
        raise ValueError(f"{name} is {value!r}, possible are {', '.join(map(str, options))}")
    return value


def _setter(method):
    """A setting of the radio: raises in the constructor, only logs in a running flowgraph.

    It is called from message handlers and from slots of Qt there, where an exception would end
    the block or the program.
    """
    name = method.__name__.lstrip("_")

    @functools.wraps(method)
    def call(self, *args, **kwargs):
        if not self._dev.caps.radio:
            if self._ready:
                self.logger.warn(f"{name}: there is no radio control")
            return
        try:
            method(self, *args, **kwargs)
        except (iqnet.IqnetError, ValueError, TypeError) as e:
            if not self._ready:
                raise
            self.logger.error(f"{name}: {e}")
    return call


class _Block:
    """What source and sink have in common: the device, the settings, the messages."""

    def _open(self, direction, type, wire, channels, samp_rate, factor, host, uri, radio,
              ctrl_port, rx_port, payload, rcvbuf, tx_start_level, connect_timeout_ms):
        self._ready = False
        self._direction = direction
        self._channels = CHANNELS[channels]
        self._factor = int(_choice(FACTORS, "factor", int(factor)))
        self._stream = {"format": TYPES[type][1],
                        "wire": WIRES[_choice(WIRES, "wire", wire)],
                        "channels": sum(1 << c for c in self._channels),
                        "flags": iqnet.STREAM_CS16_FULL}
        flags = RADIO_MODES[_choice(RADIO_MODES, "radio", radio)]
        if rx_port < 0:
            flags |= iqnet.OPEN_RX_ANY_PORT
        self._dev = iqnet.Device(
            flags=flags, uri=uri.encode() or None, host=host.encode() or None,
            ctrl_port=int(ctrl_port), rx_port=max(int(rx_port), 0), payload=int(payload),
            rcvbuf=int(rcvbuf), tx_start_level=int(tx_start_level),
            connect_timeout_ms=int(connect_timeout_ms))

        self._pointers = (C.c_void_p * len(self._channels))()
        self._live = False
        self._radio = uri or "ip:" + host
        # _rate belongs to work(); _rate_wanted is what this block has asked for
        self._rate = self._rate_now = self._rate_wanted = float(samp_rate)
        self._freq = self._freq_now = None
        if self._factor:
            self._dev.call("set_factor", direction, self._factor)
        self.set_samp_rate(samp_rate)

        self._counters = self._reported = (0, 0)
        self._next_report = 0.0
        self.message_port_register_in(pmt.intern("cmd"))
        self.set_msg_handler(pmt.intern("cmd"), self._on_cmd)
        self.message_port_register_out(pmt.intern("status"))
        # A block that had nothing to do is called again after 1 ms instead of 250 ms
        if hasattr(self, "set_blkd_input_timer_value"):
            self.set_blkd_input_timer_value(1)

    # ------------------------------------------------------------------ settings

    def set_samp_rate(self, samp_rate):
        """Samples per second on the computer."""
        if self._dev.caps.radio:
            self._set_rate(float(samp_rate))
        else:
            self._rate_now = float(samp_rate)  # nobody can tell: believe it

    @_setter
    def _set_rate(self, samp_rate):
        self._dev.call("set_rate" if self._factor else "set_rate_auto", self._direction, samp_rate)
        self._rate_now = self._rate_wanted = self._dev.get("rate", self._direction)
        # The AD9361 has one rate, so that of the other direction has changed too. That is no
        # fault yet: a flowgraph with both sets one after the other.
        for block in list(_running):
            if block is not self and block._radio == self._radio and block._dev.caps.radio:
                try:
                    block._rate_now = block._dev.get("rate", block._direction)
                except iqnet.IqnetError:
                    pass  # the setting of this block has worked

    @_setter
    def set_center_freq(self, freq):
        """Centre frequency, Hz. Channels A and B share it."""
        self._dev.call("set_frequency", self._direction, float(freq))
        self._freq_now = self._dev.get("frequency", self._direction)

    @_setter
    def set_bandwidth(self, bandwidth):
        """Analog bandwidth, Hz; 0 = it follows the sample rate."""
        self._dev.call("set_bandwidth", self._direction, float(bandwidth))

    @_setter
    def set_gain(self, gain, chan=0):
        """Gain of channel A (0) or B (1), dB."""
        self._dev.call("set_gain", self._direction, _choice((0, 1), "chan", chan), float(gain))

    # ------------------------------------------------------------------ messages

    def _commands(self):
        """Keys of a command in the order in which they take effect."""
        return {"rate": self.set_samp_rate, "bandwidth": self.set_bandwidth,
                "freq": self.set_center_freq}, {"gain": self.set_gain}

    def _on_cmd(self, msg):
        try:
            if pmt.is_pair(msg) and pmt.is_symbol(pmt.car(msg)):
                items = {pmt.symbol_to_string(pmt.car(msg)): pmt.to_python(pmt.cdr(msg))}
            elif pmt.is_dict(msg):
                items = dict(pmt.to_python(msg))
            else:
                raise ValueError("neither a dictionary nor a pair (key . value)")
            chan = items.pop("chan", None)
            for_all, for_channel = self._commands()
            for key, setter in for_all.items():
                if key in items:
                    setter(items.pop(key))
            for key, setter in for_channel.items():
                if key in items:
                    value = items.pop(key)
                    for c in self._channels if chan is None else (chan,):
                        setter(value, c)
            if items:
                self.logger.warn(f"cmd: unknown: {', '.join(map(str, items))}")
        except Exception as e:  # whatever the message is, the block must live on
            self.logger.error(f"cmd: {e}")

    def _report(self, at_once=False):
        """Tell about new losses, in the log and at the port `status`."""
        if self._counters == self._reported:
            return
        now = time.monotonic()
        if now < self._next_report and not at_once:
            return
        self._next_report = now + REPORT_S
        self._reported = self._counters
        self.logger.warn(self._REPORT.format(*self._counters))
        status = pmt.make_dict()
        for key, value in zip(self._COUNTERS, self._counters):
            status = pmt.dict_add(status, pmt.intern(key), pmt.from_uint64(value))
        self.message_port_pub(pmt.intern("status"), status)

    # ------------------------------------------------------------------ start and stop

    def _start(self):
        _running.add(self)
        self._counters = self._reported = (0, 0)
        self._next_report = 0.0
        try:
            if sys.getswitchinterval() > SWITCH_INTERVAL_S:
                sys.setswitchinterval(SWITCH_INTERVAL_S)
            if self._dev.caps.radio:
                # the block of the other direction may have changed it
                wanted, self._rate_now = self._rate_wanted, self._dev.get("rate", self._direction)
                if abs(self._rate_now - wanted) > 1e-4 * wanted:
                    self.logger.error(
                        f"the sample rate is {self._rate_now:g}, not {wanted:g}: the AD9361 has "
                        "one rate for both directions, so samp_rate * decimation of the source "
                        "must be samp_rate * interpolation of the sink")
            self._rate = self._rate_now
            self._dev.start(self._direction, **self._stream)
            self._live = True
        except Exception as e:
            self._live = False
            self.logger.error(f"cannot start: {e}")

    def _halt(self):
        """Stop the stream. A read or write of another thread returns at once."""
        self._live = False
        try:
            self._dev.stop(self._direction)
        except iqnet.IqnetError as e:
            self.logger.error(f"cannot stop: {e}")

    def _fail(self, result):
        """The stream has ended: log why, unless it was stopped here, and end the block."""
        try:
            self._dev.check(result)
        except iqnet.IqnetError as e:
            if self._live:
                self.logger.error(f"the stream has ended: {e}")
        return WORK_DONE


class source(_Block, gr.sync_block):
    """Receive samples from the board.

    host: address or name of the board
    type: fc32, sc16 or sc8; full scale is 1.0, 32752 (2047 * 16) and 127
    wire: samples in the network: auto, cs16, cs12, cs8, ad8-b32 or ad6-b32
    channels: A, B or AB (two outputs)
    samp_rate: samples per second on the computer
    decimation: in the FPGA: 1, 2, 4, 8; 0 = the smallest one that can do samp_rate,
        chosen while the flowgraph is stopped
    center_freq, bandwidth: Hz; bandwidth 0 = it follows samp_rate
    gain0, gain1: dB, 0 to 71, for channel A and B
    agc0, agc1: off (the gain counts), slow, fast or hybrid
    uri: of libiio; empty = ip:host
    radio: on; optional = stream also without libiio; off = leave the radio as it is
    ctrl_port, rx_port: 0 = 30433 and 30432; rx_port -1 = any free port
    payload, rcvbuf, connect_timeout_ms: see iqnet.h; 0 = default
    """

    _COUNTERS = ("gaps", "lost_samples")
    _REPORT = "lost samples: {1} in {0} gaps since the start"

    def __init__(self, host="", type="fc32", wire="auto", channels="A", samp_rate=2e6,
                 decimation=0, center_freq=433.92e6, bandwidth=0, gain0=40, gain1=40, agc0="off",
                 agc1="off", uri="", radio="on", ctrl_port=0, rx_port=0, payload=0, rcvbuf=0,
                 connect_timeout_ms=0):
        item = TYPES[_choice(TYPES, "type", type)][0]
        ports = len(CHANNELS[_choice(CHANNELS, "channels", channels)])
        gr.sync_block.__init__(self, "iqnet_source", None, [item] * ports)
        self._open(iqnet.RX, type, wire, channels, samp_rate, decimation, host, uri, radio,
                   ctrl_port, rx_port, payload, rcvbuf, 0, connect_timeout_ms)
        self.set_bandwidth(bandwidth)
        self.set_center_freq(center_freq)
        self._gains = [gain0, gain1]
        self._agc = ["off", "off"]
        for c in self._channels:
            self.set_agc((agc0, agc1)[c], c)
        self._ready = True
        self._chunk = self._chunk_size()
        self.set_min_output_buffer(max(8192, 8 * self._chunk))

    def _chunk_size(self):
        # about 1 ms: a call of work() costs the same for 1 sample and for 100000
        return max(64, int(self._rate * 1e-3))

    @_setter
    def set_agc(self, mode, chan=0):
        """Gain control of channel A (0) or B (1): off, slow, fast, hybrid, True or False."""
        if isinstance(mode, bool):
            mode = "slow" if mode else "off"
        _choice((0, 1), "chan", chan)
        self._dev.call("set_agc", chan, AGC_MODES[_choice(AGC_MODES, "agc", mode)])
        self._agc[chan] = mode
        self.set_gain(self._gains[chan], chan)

    @_setter
    def set_gain(self, gain, chan=0):
        """Gain of channel A (0) or B (1), dB. While the AGC is on it is only remembered."""
        self._gains[_choice((0, 1), "chan", chan)] = float(gain)
        if self._agc[chan] == "off":
            self._dev.call("set_gain", iqnet.RX, chan, float(gain))

    def _commands(self):
        for_all, for_channel = super()._commands()
        return for_all, {"gain_mode": self.set_agc, **for_channel}

    def gaps(self):
        """Places with lost samples since the start."""
        return self._counters[0]

    def lost_samples(self):
        """Samples per channel lost since the start."""
        return self._counters[1]

    def start(self):
        self._start()
        self._chunk = self._chunk_size()
        self._position = 0            # samples since _time, the lost ones too
        self._time = (0, 0.0)         # s since the start, whole and fraction
        self._tag = True
        return True

    def stop(self):
        if self._live:
            self._halt()
        self._report(at_once=True)
        _running.discard(self)
        return True

    def _seconds(self):
        """Time of the next sample. Split, as a double alone gets too coarse after days."""
        whole, rest = divmod(self._position, self._rate)
        fraction = self._time[1] + rest / self._rate
        return self._time[0] + int(whole) + int(fraction), fraction % 1.0

    def _add_tags(self):
        whole, fraction = self._seconds()
        tags = [("rx_time", pmt.make_tuple(pmt.from_uint64(whole), pmt.from_double(fraction))),
                ("rx_rate", pmt.from_double(self._rate))]
        if self._freq is not None:
            tags.append(("rx_freq", pmt.from_double(self._freq)))
        for port in range(len(self._channels)):
            for key, value in tags:
                self.add_item_tag(port, self.nitems_written(port), pmt.intern(key), value)

    def work(self, input_items, output_items):
        if not self._live:
            return WORK_DONE
        if self._rate != self._rate_now:
            self._time, self._position = self._seconds(), 0
            self._rate, self._tag = self._rate_now, True
            self._chunk = self._chunk_size()
        if self._freq != self._freq_now:
            self._freq, self._tag = self._freq_now, True

        n = len(output_items[0])
        for port, items in enumerate(output_items):
            self._pointers[port] = items.ctypes.data
        while True:
            got = self._dev.rx_read(self._pointers, n, min(n, self._chunk), TIMEOUT_MS)
            if got != iqnet.ERR_OVERFLOW:
                break
            lost = self._dev.rx_stats().last_gap
            self._position += lost
            self._counters = (self._counters[0] + 1, self._counters[1] + lost)
            self._tag = True
        self._report()
        if got == iqnet.ERR_TIMEOUT:
            return 0
        if got < 0:
            return self._fail(got)
        if self._tag:
            self._tag = False
            self._add_tags()
        self._position += got
        return got


class sink(_Block, gr.sync_block):
    """Transmit samples with the board.

    interpolation: in the FPGA: 1, 2, 4, 8; 0 = the smallest one that can do samp_rate,
        chosen while the flowgraph is stopped
    gain0, gain1: dB, 0 to 89, where 89 is full power
    len_tag_name: name of the length tag that begins a burst (packet_len); empty = a tag
        tx_eob at the last sample ends one
    tx_start_level: bytes in the board before it begins to transmit; 0 = half of its FIFO
    All others as in source; full scale of sc16 is 32767.
    """

    _COUNTERS = ("underflows", "lost_datagrams")
    _REPORT = "{0} underflows and {1} lost datagrams since the start"

    def __init__(self, host="", type="fc32", wire="auto", channels="A", samp_rate=2e6,
                 interpolation=0, center_freq=433.92e6, bandwidth=0, gain0=0, gain1=0,
                 len_tag_name="", uri="", radio="on", ctrl_port=0, payload=0, tx_start_level=0,
                 connect_timeout_ms=0):
        item = TYPES[_choice(TYPES, "type", type)][0]
        ports = len(CHANNELS[_choice(CHANNELS, "channels", channels)])
        gr.sync_block.__init__(self, "iqnet_sink", [item] * ports, None)
        self._open(iqnet.TX, type, wire, channels, samp_rate, interpolation, host, uri, radio,
                   ctrl_port, 0, payload, 0, tx_start_level, connect_timeout_ms)
        self.set_bandwidth(bandwidth)
        self.set_center_freq(center_freq)
        for c in self._channels:
            self.set_gain((gain0, gain1)[c], c)
        self._ready = True
        self._len_tag = pmt.intern(len_tag_name) if len_tag_name else None
        self._eob_tag = pmt.intern("tx_eob")
        self.set_tag_propagation_policy(gr.TPP_DONT)
        self._ask_for_buffer()

    def _ask_for_buffer(self):
        """Make GNU Radio allocate a large buffer in front of this block.

        It does so for a block that takes many samples at once. start() takes the demand back,
        or the end of a burst would wait for the next one to fill it up.
        """
        self.set_output_multiple(max(1, int(self._rate_now * 2e-3)))

    def underflows(self):
        """How often the board ran out of samples since the start."""
        return self._counters[0]

    def lost_datagrams(self):
        """Datagrams that did not come to the board in time, since the start."""
        return self._counters[1]

    def start(self):
        self._start()
        self.set_output_multiple(1)
        self._left = 0          # samples of the burst that the length tag has announced
        self._in_burst = False  # something was sent that no END_BURST has closed
        self._untagged = False  # samples outside of bursts: reported once
        self._next_check = 0.0
        return True

    def stop(self):
        if self._live:
            if self._in_burst:  # or the board would throw away what it has not played yet
                self._dev.tx_write(None, 0, iqnet.TX_END_BURST, TIMEOUT_MS)
            self._check_losses()
            self._halt()
            self._ask_for_buffer()  # for a flowgraph that is connected anew
        self._report(at_once=True)
        _running.discard(self)
        return True

    def _check_losses(self):
        s = self._dev.tx_stats()
        self._counters = (s.underflows, s.gaps + s.late + s.drops + s.bad)

    def _find_burst(self, n):
        """How many of the first n samples go out together: (count, they end a burst).

        A negative count: these samples belong to no burst.
        """
        at = self.nitems_read(0)
        if self._len_tag is None:
            for tag in self.get_tags_in_window(0, 0, n, self._eob_tag):
                if not pmt.eqv(tag.value, pmt.PMT_F):
                    return tag.offset - at + 1, True
            return n, False
        if self._left == 0:
            for tag in self.get_tags_in_window(0, 0, n, self._len_tag):
                number = pmt.is_integer(tag.value) or pmt.is_uint64(tag.value)
                length = pmt.to_python(tag.value) if number else 0
                if length <= 0:
                    continue
                if tag.offset > at:
                    return at - tag.offset, False
                self._left = length
                break
            else:
                return -n, False
        return min(n, self._left), self._left <= n

    def work(self, input_items, output_items):
        if not self._live:
            return WORK_DONE
        n, last = self._find_burst(len(input_items[0]))
        if n < 0:
            if not self._untagged:
                self._untagged = True
                self.logger.warn("samples without a length tag are not transmitted")
            return -n
        for port, items in enumerate(input_items):
            self._pointers[port] = items.ctypes.data
        done = self._dev.tx_write(self._pointers, n, iqnet.TX_END_BURST if last else 0, TIMEOUT_MS)
        now = time.monotonic()
        if now >= self._next_check:
            self._next_check = now + 0.1
            self._check_losses()
            self._report()
        if done == iqnet.ERR_TIMEOUT:
            return 0
        if done < 0:
            return self._fail(done)
        if self._len_tag is not None:
            self._left -= done
        if done > 0:
            self._in_burst = not (last and done == n)
        return done
