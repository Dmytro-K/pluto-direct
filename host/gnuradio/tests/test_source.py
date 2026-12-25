# SPDX-License-Identifier: BSD-2-Clause
import gc
import time
import weakref

import numpy as np
import pmt
import pytest
from gnuradio import blocks, gr

import gr_iqnet
from gr_iqnet.iqnet import IqnetError

ITEM = {"fc32": 8, "sc16": 4, "sc8": 2}
DTYPE = {"fc32": np.float32, "sc16": np.int16, "sc8": np.int8}


class Recorder(gr.sync_block):
    """Keeps samples, tags and messages; gr.tag_debug and vector_sink together."""

    def __init__(self, type="fc32", ports=1):
        item = np.complex64 if type == "fc32" else (DTYPE[type], 2)
        gr.sync_block.__init__(self, "recorder", [item] * ports, None)
        self.parts, self.tags, self.messages = [], [[] for _ in range(ports)], []
        self.dtype = DTYPE[type]
        self.message_port_register_in(pmt.intern("msg"))
        self.set_msg_handler(pmt.intern("msg"), self.on_message)

    def on_message(self, msg):
        self.messages.append(pmt.to_python(msg))

    def work(self, input_items, output_items):
        n = len(input_items[0])
        self.parts.append([np.array(x).view(self.dtype).reshape(-1, 2) for x in input_items])
        for port, tags in enumerate(self.tags):
            tags += [(t.offset, pmt.symbol_to_string(t.key), pmt.to_python(t.value))
                     for t in self.get_tags_in_window(port, 0, n)]
        return n

    def count(self):
        return sum(len(p[0]) for p in self.parts)

    def data(self, port=0):
        return np.concatenate([p[port] for p in self.parts])

    def wait_for(self, samples, timeout=10):
        end = time.monotonic() + timeout
        while self.count() < samples:
            assert time.monotonic() < end, f"only {self.count()} samples"
            time.sleep(0.01)


def post(block, message):
    block.to_basic_block()._post(pmt.intern("cmd"), message)


def flowgraph(source, recorder):
    tb = gr.top_block()
    for port in range(len(recorder.tags)):
        tb.connect((source, port), (recorder, port))
    tb.msg_connect(source, "status", recorder, "msg")
    return tb


def finish(tb):
    t = time.monotonic()
    tb.stop()
    tb.wait()
    assert time.monotonic() - t < 2


@pytest.mark.parametrize("wire", ["cs16", "cs12", "cs8", "ad8-b32", "ad6-b32"])
@pytest.mark.parametrize("type", ["fc32", "sc16", "sc8"])
def test_samples(board, type, wire):
    """Every sample of the pattern, in both channels, at the right speed."""
    src = gr_iqnet.source(type=type, wire=wire, channels="AB", samp_rate=1e6, **board.rx_args)
    rec = Recorder(type, 2)
    tb = flowgraph(src, rec)
    begin = time.monotonic()
    tb.start()
    rec.wait_for(300000)
    assert 0.25 < time.monotonic() - begin < 5
    finish(tb)
    a, b = rec.data(0), rec.data(1)
    period, coarse = {"cs8": (256, 16), "ad8-b32": (128, 1), "ad6-b32": (32, 1)}.get(
        wire, (4096, 1))
    n = np.arange(len(a))
    i = (n % period - period // 2) * coarse  # 12 bit
    want = np.stack([i, -coarse - i], 1)
    want = {"fc32": want / 2048, "sc16": want * 16, "sc8": want >> 4}[type]
    assert (a == want).all() and (b == want[:, ::-1]).all()
    assert src.gaps() == src.lost_samples() == 0 and rec.messages == []
    mode = f"{wire} path=pl"
    assert mode in board.starts()[0]


def test_settings(board):
    src = gr_iqnet.source(channels="AB", samp_rate=1e6, decimation=4, center_freq=433.92e6,
                          bandwidth=3e6, gain0=12, gain1=34, agc1="fast", **board.rx_args)
    assert board.radio("phy_rate") == "4000000"
    assert board.radio("altvoltage0|out|frequency") == "433920000"
    assert board.radio("voltage0|in|rf_bandwidth") == "3000000"
    assert board.radio("voltage0|in|hardwaregain") == "12"
    assert board.radio("voltage0|in|gain_control_mode") == "manual"
    assert board.radio("voltage1|in|gain_control_mode") == "fast_attack"
    assert board.radio("voltage1|in|hardwaregain") != "34"
    src.set_agc("off", 1)
    assert board.radio("voltage1|in|hardwaregain") == "34"
    src.set_bandwidth(0)
    assert board.radio("voltage0|in|rf_bandwidth") == "1000000"
    src.set_samp_rate(2e6)
    assert board.radio("voltage0|in|rf_bandwidth") == "2000000"
    assert board.radio("phy_rate") == "8000000"


def test_automatic_decimation(board):
    src = gr_iqnet.source(samp_rate=100e3, **board.rx_args)
    assert board.radio("phy_rate") == "800000"
    rec = Recorder()
    tb = flowgraph(src, rec)
    tb.start()
    rec.wait_for(10000)
    finish(tb)
    assert "decim=8" in board.starts()[0]


def test_start_tags(board):
    src = gr_iqnet.source(channels="AB", samp_rate=1e6, center_freq=1e9, **board.rx_args)
    rec = Recorder(ports=2)
    tb = flowgraph(src, rec)
    tb.start()
    rec.wait_for(1000)
    finish(tb)
    want = {"rx_time": (0, 0.0), "rx_rate": 1e6, "rx_freq": 1e9}
    for tags in rec.tags:
        assert {key: value for _, key, value in tags} == want
        assert {offset for offset, _, _ in tags} == {0}


@pytest.mark.parametrize("fault", ["GAP 3", "SKIP 5"])
def test_lost_samples(board, capfd, fault):
    """The tag, the counters, the message and the log all tell the size of the gap."""
    src = gr_iqnet.source(type="sc16", wire="cs16", samp_rate=1e6, **board.rx_args)
    rec = Recorder("sc16")
    tb = flowgraph(src, rec)
    tb.start()
    rec.wait_for(50000)
    board.fault(fault)
    rec.wait_for(rec.count() + 100000)
    finish(tb)
    lost = int(fault.split()[1]) * 1440 // 4
    assert (src.gaps(), src.lost_samples()) == (1, lost)
    assert rec.messages == [{"gaps": 1, "lost_samples": lost}]
    assert f"lost samples: {lost} in 1 gaps" in "".join(capfd.readouterr())

    i = rec.data()[:, 0].astype(int) // 16 + 2048
    places = np.flatnonzero(np.diff(i) % 4096 != 1) + 1
    assert len(places) == 1
    at = places[0]
    assert (i[at] - i[at - 1] - 1) % 4096 == lost % 4096
    times = [(offset, value) for offset, key, value in rec.tags[0] if key == "rx_time"]
    assert [offset for offset, _ in times] == [0, at]
    seconds, fraction = times[1][1]
    assert seconds + fraction == pytest.approx((at + lost) / 1e6, abs=1e-9)


def test_many_gaps(make_board):
    """Reports are limited in number, the counters are exact."""
    board = make_board("--rx-gap", "20:2")
    src = gr_iqnet.source(wire="cs16", samp_rate=4e6, **board.rx_args)
    rec = Recorder()
    tb = flowgraph(src, rec)
    tb.start()
    rec.wait_for(2000000)
    finish(tb)
    gaps = src.gaps()
    assert gaps > 200 and src.lost_samples() == gaps * 720
    assert sum(key == "rx_time" for _, key, _ in rec.tags[0]) >= gaps
    assert 1 <= len(rec.messages) < 10


def test_commands(board):
    src = gr_iqnet.source(samp_rate=1e6, channels="AB", **board.rx_args)
    rec = Recorder(ports=2)
    tb = flowgraph(src, rec)
    tb.start()
    rec.wait_for(10000)
    post(src, pmt.cons(pmt.intern("freq"), pmt.from_double(1.5e9)))  # as the GUI sinks do
    for junk in (pmt.intern("junk"), pmt.PMT_NIL, pmt.from_long(1), pmt.cons(pmt.PMT_T, pmt.PMT_F),
                 pmt.to_pmt({"nope": 1}), pmt.to_pmt({"freq": "high"}), pmt.to_pmt({"chan": 7,
                                                                                    "gain": 1}),
                 pmt.to_pmt({"gain_mode": "turbo"}), pmt.to_pmt({"rate": 1e9})):
        post(src, junk)
    post(src, pmt.to_pmt({"gain": 33, "gain_mode": False}))
    post(src, pmt.to_pmt({"gain": 44.0, "chan": 1, "bandwidth": 5e6}))
    rec.wait_for(rec.count() + 300000)
    finish(tb)
    assert board.radio("altvoltage0|out|frequency") == "1500000000"
    assert board.radio("voltage0|in|hardwaregain") == "33"
    assert board.radio("voltage1|in|hardwaregain") == "44"
    assert board.radio("voltage0|in|rf_bandwidth") == "5000000"
    assert [v for _, key, v in rec.tags[1] if key == "rx_freq"] == [433.92e6, 1.5e9]


def test_rate_change(board):
    src = gr_iqnet.source(samp_rate=1e6, **board.rx_args)
    rec = Recorder()
    tb = flowgraph(src, rec)
    tb.start()
    rec.wait_for(100000)
    src.set_samp_rate(2e6)
    rec.wait_for(rec.count() + 400000)
    finish(tb)
    at = [offset for offset, key, _ in rec.tags[0] if key == "rx_rate"]
    assert [v for _, key, v in rec.tags[0] if key == "rx_rate"] == [1e6, 2e6]
    assert [v for _, key, v in rec.tags[0] if key == "rx_time"][1] == (0, at[1] / 1e6)


def test_time_is_exact_after_days():
    src = gr_iqnet.source.__new__(gr_iqnet.source)
    src._rate, src._time, src._position = 61.44e6, (5, 0.75), 61440000 * 86400 * 30 + 30720000
    assert src._seconds() == (5 + 86400 * 30 + 1, 0.25)


def test_errors_of_the_constructor(board):
    with pytest.raises(IqnetError, match="127.0.0.1"):
        gr_iqnet.source(host="127.0.0.1", ctrl_port=1, connect_timeout_ms=300)
    for bad in ({"type": "fc64"}, {"wire": "cs4"}, {"channels": "C"}, {"decimation": 3},
                {"radio": "maybe"}, {"agc0": "turbo"}, {"samp_rate": 100e6},
                {"samp_rate": 1e6, "decimation": 1, "payload": 100}):
        with pytest.raises((ValueError, IqnetError)):
            gr_iqnet.source(**{**board.rx_args, **bad})


def test_refused_start(make_board, capfd):
    """Neither a hang nor silence: the flowgraph ends and the log says why."""
    board = make_board("--busy")
    src, rec = gr_iqnet.source(samp_rate=1e6, **board.rx_args), Recorder()
    tb = flowgraph(src, rec)
    tb.run()
    assert "cannot start" in "".join(capfd.readouterr())


def test_board_ends_the_stream(board, capfd):
    src, rec = gr_iqnet.source(samp_rate=1e6, **board.rx_args), Recorder()
    tb = flowgraph(src, rec)
    tb.start()
    rec.wait_for(10000)
    board.fault("HANGUP")
    tb.wait()
    assert "the stream has ended" in "".join(capfd.readouterr())


def test_without_radio_control(board):
    before = board.state.read_text() if board.state.exists() else None
    src = gr_iqnet.source(samp_rate=30.72e6, radio="off", wire="cs8", **board.rx_args)
    src.set_center_freq(1e9)
    rec = Recorder()
    tb = flowgraph(src, rec)
    tb.start()
    rec.wait_for(100000)
    finish(tb)
    assert (board.state.read_text() if board.state.exists() else None) == before
    assert "rx_freq" not in {key for _, key, _ in rec.tags[0]}


def test_reconfigure_and_restart(board):
    src = gr_iqnet.source(samp_rate=1e6, **board.rx_args)
    first, second = Recorder(), Recorder()
    tb = gr.top_block()
    tb.connect(src, first)
    tb.start()
    first.wait_for(10000)
    tb.lock()
    tb.disconnect(src, first)
    tb.connect(src, second)
    tb.unlock()
    second.wait_for(10000)
    finish(tb)
    n = second.count()
    tb.start()
    second.wait_for(n + 10000)
    finish(tb)


def test_unused_block_closes_the_device(board):
    src = gr_iqnet.source(**board.rx_args)
    tb = gr.top_block()
    tb.connect(src, blocks.null_sink(8))
    device = weakref.ref(src._dev)
    del src, tb
    gc.collect()
    assert device() is None


def test_block_without_a_reference_lives_while_it_runs(board):
    src, rec = gr_iqnet.source(samp_rate=1e6, **board.rx_args), Recorder()
    tb = flowgraph(src, rec)
    tb.start()
    rec.wait_for(1)
    del src
    for _ in range(3):
        gc.collect()
        rec.wait_for(rec.count() + 10000)
    finish(tb)
