# SPDX-License-Identifier: BSD-2-Clause
"""A client of the SDR++ server: the menu and the samples of a source module without a screen."""
import array
import cmath
import socket
import struct
import threading

PACKET_COMMAND, PACKET_ACK, PACKET_BASEBAND = 0, 1, 2
GET_UI, UI_ACTION, START, STOP, SET_FREQUENCY = 0, 1, 2, 3, 4
SET_SAMPLERATE = 0x80

# draw steps of SmGui that are followed by the values of a widget
WIDGETS = {0x80: "combo", 0x87: "label", 0x89: "slider", 0x8d: "text input", 0x8e: "text"}
DISABLED = {2: True, 3: False}


class Client:
    def __init__(self, port):
        self.socket = socket.create_connection(("127.0.0.1", port), timeout=10)
        self.socket.settimeout(None)
        self.changed = threading.Condition()
        self.acks = []
        self.rate = None
        self.received = 0  # samples
        self.recent = []
        self.thread = threading.Thread(target=self._receive, daemon=True)
        self.thread.start()
        # SDR++ greets with the sample rate, from another thread than the one that takes commands:
        # an earlier command gets into its way
        with self.changed:
            if not self.changed.wait_for(lambda: self.rate, 10):
                raise TimeoutError("SDR++ does not greet")

    def close(self):
        try:
            self.socket.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass  # the server was faster
        self.thread.join()
        self.socket.close()

    def _read(self, length):
        data = bytearray()
        while len(data) < length:
            part = self.socket.recv(length - len(data))
            if not part:
                raise EOFError
            data += part
        return bytes(data)

    def _receive(self):
        try:
            while True:
                kind, length = struct.unpack("<II", self._read(8))
                data = self._read(length - 8)
                with self.changed:
                    if kind == PACKET_COMMAND and data[0] == SET_SAMPLERATE:
                        self.rate = struct.unpack("<d", data[4:12])[0]
                    elif kind == PACKET_ACK:
                        self.acks.append(data[4:])
                    elif kind == PACKET_BASEBAND:
                        self.received += (len(data) - 8) // 4
                        self.recent = self.recent[-9:] + [data]
                    self.changed.notify_all()
        except (EOFError, OSError):
            pass

    def _command(self, command, data=b""):
        self.socket.sendall(struct.pack("<III", PACKET_COMMAND, 12 + len(data), command) + data)

    def _ack(self):
        with self.changed:
            if not self.changed.wait_for(lambda: self.acks, 10):
                raise TimeoutError("SDR++ does not answer")
            return self.acks.pop(0)

    def start(self):
        self._command(START)

    def stop(self):
        self._command(STOP)

    def tune(self, frequency):
        self._command(SET_FREQUENCY, struct.pack("<d", frequency))
        self._ack()

    def menu(self):
        self._command(GET_UI)
        return Menu(self._ack())

    def set(self, widget, value):
        def element(x):
            if isinstance(x, int):
                return struct.pack("<Bi", 2, x)
            if isinstance(x, float):
                return struct.pack("<Bf", 3, x)
            return struct.pack("<BH", 4, len(x.encode())) + x.encode()
        self._command(UI_ACTION, b"\x01" + element(widget) + element(value))
        return Menu(self._ack())

    def choose(self, widget, name):
        """Choose an entry of a combo by its name."""
        return self.set(widget, self.menu().entries[widget].index(name))

    def tone(self):
        """(cycles per sample, amplitude) of the strongest part of the newest samples."""
        with self.changed:
            self.recent = []
            if not self.changed.wait_for(lambda: len(self.recent) > 3, 5):
                raise TimeoutError("no samples")
            data = self.recent[-1]
        scale = struct.unpack("<HHf", data[:8])[2]
        values = array.array("h", data[8:8 + 4 * 4096])
        samples = [complex(i, q) * scale / 32768 for i, q in zip(values[::2], values[1::2])]
        step = sum(b * a.conjugate() for a, b in zip(samples, samples[1:]))
        frequency = cmath.phase(step) / (2 * cmath.pi)
        level = sum(s * cmath.exp(-2j * cmath.pi * frequency * n) for n, s in enumerate(samples))
        return frequency, abs(level) / len(samples)


class Menu:
    """What the module has drawn."""

    def __init__(self, data):
        self.values = {}    # widget -> value
        self.entries = {}   # combo -> names
        self.disabled = {}  # widget -> bool
        self.text = ""
        disabled = 0
        elements = list(self._elements(data))
        for n, (is_step, step) in enumerate(elements):
            if not is_step:
                continue
            if step in DISABLED:
                disabled += 1 if DISABLED[step] else -1
                continue
            kind = WIDGETS.get(step)
            if kind is None:
                continue
            name = elements[n + 1][1]
            if kind == "text":
                self.text = name.replace("\n", " ")
            elif kind != "label":
                self.values[name] = elements[n + 2][1]
                self.disabled[name] = disabled > 0
                if kind == "combo":
                    self.entries[name] = elements[n + 3][1].split("\0")[:-1]

    @staticmethod
    def _elements(data):
        """Pairs (is a draw step, value)."""
        sizes = {0: 2, 1: 1, 2: 4, 3: 4}
        formats = {1: "<?", 2: "<i", 3: "<f"}
        pos = 0
        while pos < len(data):
            kind = data[pos]
            pos += 1
            if kind == 4:
                length = struct.unpack_from("<H", data, pos)[0]
                yield False, data[pos + 2:pos + 2 + length].decode()
                pos += 2 + length
                continue
            yield kind == 0, data[pos] if kind == 0 else struct.unpack_from(formats[kind], data,
                                                                            pos)[0]
            pos += sizes[kind]
