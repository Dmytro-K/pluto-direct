# SPDX-License-Identifier: BSD-2-Clause
"""The C library iqnet through ctypes. What everything means is in iqnet.h.

GNU Radio and URH get the same file, host/gnuradio/gr_iqnet/iqnet.py and
host/urh/urh_pluto_direct/iqnet.py: change both. host/tests compares them, and their constants
and structs with iqnet.h.

ctypes.CDLL gives the GIL away during every call, so a waiting read stops no other thread.
"""
import ctypes as C
import ctypes.util
import os
import sys
import weakref

API_VERSION = 1

ERR_TIMEOUT, ERR_STREAM, ERR_OVERFLOW = -1, -2, -4
LOG_WARNING = 4
OPEN_NO_RADIO, OPEN_RADIO_OPTIONAL, OPEN_RX_ANY_PORT = 1, 2, 4
TX, RX = 0, 1
AGC_OFF, AGC_SLOW, AGC_FAST, AGC_HYBRID = 0, 1, 2, 3
FORMAT_CF32, FORMAT_CS16, FORMAT_CS8 = 0, 1, 3
WIRE_CS16, WIRE_CS12, WIRE_CS8, WIRE_AUTO, WIRE_AD8, WIRE_AD6 = range(6)
STREAM_CS16_FULL = 1
TX_END_BURST = 1
TX_STOP_NOW = 1

if sys.platform == "win32":
    NAMES = ("iqnet.dll", "libiqnet.dll")
elif sys.platform == "darwin":
    NAMES = ("libiqnet.1.dylib", "libiqnet.dylib")
else:
    NAMES = ("libiqnet.so.1", "libiqnet.so")


def _fields(names32, names64="", more32=""):
    return ([(name, C.c_uint32) for name in names32.split()] +
            [(name, C.c_uint64) for name in names64.split()] +
            [(name, C.c_uint32) for name in more32.split()])


class Config(C.Structure):
    _fields_ = (_fields("struct_size flags") + [("uri", C.c_char_p), ("host", C.c_char_p)] +
                _fields("ctrl_port rx_port payload rcvbuf tx_start_level connect_timeout_ms"))


class Caps(C.Structure):
    _fields_ = _fields("struct_size radio rx tx max_decim max_interp channels adlns")


class StreamConfig(C.Structure):
    _fields_ = _fields("struct_size format wire channels flags reserved")


class RxStats(C.Structure):
    _fields_ = _fields("struct_size running",
                       "datagrams bytes gaps lost_datagrams lost_bytes board_lost_bytes last_gap "
                       "late bad", "wire reserved")


class TxStats(C.Structure):
    _fields_ = _fields("struct_size running",
                       "datagrams sent consumed underflows gaps late drops bad", "wire reserved")


_DEV, _INT, _U32, _F64 = C.c_void_p, C.c_int, C.c_uint32, C.c_double
_BUFFERS = C.POINTER(C.c_void_p)
_LOG = C.CFUNCTYPE(None, _INT, C.c_char_p, C.c_void_p)
_FUNCTIONS = {  # name: (result, arguments)
    "iqnet_api_version": (_U32, ()),
    "iqnet_strerror": (C.c_char_p, (_INT,)),
    "iqnet_last_error": (C.c_char_p, ()),
    "iqnet_set_log": (None, (_INT, _LOG, C.c_void_p)),
    "iqnet_open": (_INT, (C.POINTER(Config), C.POINTER(_DEV))),
    "iqnet_close": (None, (_DEV,)),
    "iqnet_get_caps": (_INT, (_DEV, C.POINTER(Caps))),
    "iqnet_set_frequency": (_INT, (_DEV, _INT, _F64)),
    "iqnet_get_frequency": (_INT, (_DEV, _INT, C.POINTER(_F64))),
    "iqnet_set_gain": (_INT, (_DEV, _INT, _INT, _F64)),
    "iqnet_set_agc": (_INT, (_DEV, _INT, _INT)),
    "iqnet_set_bandwidth": (_INT, (_DEV, _INT, _F64)),
    "iqnet_set_rate": (_INT, (_DEV, _INT, _F64)),
    "iqnet_get_rate": (_INT, (_DEV, _INT, C.POINTER(_F64))),
    "iqnet_set_factor": (_INT, (_DEV, _INT, _U32)),
    "iqnet_set_rate_auto": (_INT, (_DEV, _INT, _F64)),
    "iqnet_rx_start": (_INT, (_DEV, C.POINTER(StreamConfig))),
    "iqnet_rx_read": (_INT, (_DEV, _BUFFERS, _U32, _U32, C.c_int32)),
    "iqnet_rx_stop": (_INT, (_DEV,)),
    "iqnet_rx_get_stats": (_INT, (_DEV, C.POINTER(RxStats))),
    "iqnet_tx_start": (_INT, (_DEV, C.POINTER(StreamConfig))),
    "iqnet_tx_write": (_INT, (_DEV, _BUFFERS, _U32, _U32, C.c_int32)),
    "iqnet_tx_wait_event": (_INT, (_DEV, C.c_int32)),
    "iqnet_tx_stop": (_INT, (_DEV, _U32)),
    "iqnet_tx_get_stats": (_INT, (_DEV, C.POINTER(TxStats))),
}

_library = None
_log = None


class IqnetError(RuntimeError):
    """A call of the library has failed; `code` is its IQNET_ERR_* value."""

    def __init__(self, code, text):
        super().__init__(text)
        self.code = code


def candidates():
    """Where the library is looked for, in this order."""
    override = os.environ.get("IQNET_LIB")
    if override:
        return [override]
    here = os.path.dirname(os.path.abspath(__file__))
    found = [os.path.join(here, name) for name in NAMES]
    found = [path for path in found if os.path.exists(path)]
    if sys.platform == "win32":
        # ctypes does not search PATH, where MSYS2 and conda have their libraries
        found += filter(None, (ctypes.util.find_library(name) for name in NAMES))
    return found + list(NAMES)


def load():
    """The library, loaded once. Raises ImportError with everything that has been tried."""
    global _library
    if _library is not None:
        return _library
    errors = []
    for path in candidates():
        try:
            lib = C.CDLL(path)
            for name, (result, arguments) in _FUNCTIONS.items():
                function = getattr(lib, name)
                function.restype, function.argtypes = result, arguments
        except (OSError, AttributeError) as e:
            errors.append(f"  {path}: {e}")
            continue
        if lib.iqnet_api_version() < API_VERSION:
            errors.append(f"  {path}: too old")
            continue
        _library = lib
        return lib
    raise ImportError("cannot load the iqnet library (set IQNET_LIB to its full path):\n" +
                      "\n".join(errors))


def set_log(level, function=None):
    """Messages go to function(level, text), from any thread; None = to stderr."""
    global _log
    lib = load()
    if function is None:
        callback = _LOG()
    else:
        callback = _LOG(lambda level, text, _: function(level, text.decode(errors="replace")))
    lib.iqnet_set_log(level, callback, None)
    _log = callback  # nothing else keeps it alive


class Device:
    """One open board. Functions of the library are called by name, without `iqnet_`."""

    def __init__(self, **config):
        self._lib = load()
        self._dev = _DEV()
        self.check(self._lib.iqnet_open(
            C.byref(Config(struct_size=C.sizeof(Config), **config)), C.byref(self._dev)))
        self.close = weakref.finalize(self, self._lib.iqnet_close, self._dev)
        # Not at the exit of Python, where another thread may still be reading: closing must be
        # the last call.
        self.close.atexit = False
        self.caps = self.read(Caps, "get_caps")

    def check(self, result):
        """The result of a call, or IqnetError if it is an error."""
        if result < 0:
            text = self._lib.iqnet_last_error() or self._lib.iqnet_strerror(result)
            raise IqnetError(result, text.decode(errors="replace"))
        return result

    def call(self, name, *args):
        return self.check(getattr(self._lib, "iqnet_" + name)(self._dev, *args))

    def get(self, name, *args):
        """A setting: the last argument of the function is a pointer to double."""
        value = _F64()
        self.call("get_" + name, *args, C.byref(value))
        return value.value

    def read(self, struct, name):
        """A struct that the library fills."""
        value = struct(struct_size=C.sizeof(struct))
        self.call(name, C.byref(value))
        return value

    def rx_stats(self):
        return self.read(RxStats, "rx_get_stats")

    def tx_stats(self):
        return self.read(TxStats, "tx_get_stats")

    def start(self, direction, **config):
        self.call("rx_start" if direction == RX else "tx_start",
                  C.byref(StreamConfig(struct_size=C.sizeof(StreamConfig), **config)))

    def stop(self, direction, flags=0):
        """flags: TX_STOP_NOW"""
        if direction == RX:
            self.call("rx_stop")
        else:
            self.call("tx_stop", flags)

    # These return the plain result, errors too: a timeout or lost data is not an exception.

    def rx_read(self, buffers, samples, min_samples, timeout_ms):
        return self._lib.iqnet_rx_read(self._dev, buffers, samples, min_samples, timeout_ms)

    def tx_write(self, buffers, samples, flags, timeout_ms):
        return self._lib.iqnet_tx_write(self._dev, buffers, samples, flags, timeout_ms)

    def tx_wait_event(self, timeout_ms):
        return self._lib.iqnet_tx_wait_event(self._dev, timeout_ms)
