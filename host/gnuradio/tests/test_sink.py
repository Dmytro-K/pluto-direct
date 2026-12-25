# SPDX-License-Identifier: BSD-2-Clause
import re
import subprocess
import sys
import time

import numpy as np
import pmt
import pytest
from gnuradio import analog, blocks, gr, pdu
from test_source import Recorder, finish

import gr_iqnet

FULL = {"cs16": (32767, 0), "cs12": (2047, 4), "cs8": (127, 8)}  # amplitude, zeros below it


def played(board, ports=1):
    return np.fromfile(board.played, "<i2").reshape(-1, ports, 2)


def bursts(board):
    """How many transmissions the board has counted."""
    return int(re.search(r"TXEND .*bursts=(\d+)", "\n".join(board.log())).group(1))


def vector(data, type="fc32", tags=()):
    tags = [gr.tag_utils.python_to_tag((offset, pmt.intern(key), pmt.to_pmt(value), pmt.PMT_F))
            for offset, key, value in tags]
    if type == "fc32":
        return blocks.vector_source_c(data, False, 1, tags)
    make = blocks.vector_source_s if type == "sc16" else blocks.vector_source_b
    return make(data.reshape(-1).view(np.uint8 if type == "sc8" else np.int16), False, 2, tags)


@pytest.mark.parametrize("channels", ["A", "AB"])
@pytest.mark.parametrize("wire", FULL)
def test_samples(board, wire, channels):
    """A finite signal is played completely, also its end."""
    rng = np.random.default_rng(1)
    signals = [rng.uniform(-1, 1, (70001, 2)).astype(np.float32) for _ in channels]
    snk = gr_iqnet.sink(wire=wire, channels=channels, samp_rate=2e6, **board.args)
    tb = gr.top_block()
    for port, x in enumerate(signals):
        tb.connect(vector(x.view(np.complex64)[:, 0]), (snk, port))
    tb.run()
    got, want = played(board, len(channels)), np.stack(signals, 1)
    full, zeros = FULL[wire]
    assert len(got) >= len(want) and (got[len(want):] == 0).all()
    assert (np.abs(got[:len(want)] / (1 << zeros) - want * full) <= 0.51).all()
    assert snk.lost_datagrams() == 0 and bursts(board) == 1


@pytest.mark.parametrize("wire, least", [("ad8-b32", 45), ("ad6-b32", 33)])
def test_compressed(board, wire, least):
    n = np.arange(70001)
    signals = [0.9 * np.exp(2j * np.pi * f * n) for f in (0.02, -0.013)]
    snk = gr_iqnet.sink(wire=wire, channels="AB", samp_rate=2e6, **board.args)
    tb = gr.top_block()
    for port, x in enumerate(signals):
        tb.connect(vector(x.astype(np.complex64)), (snk, port))
    tb.run()
    got = played(board, 2)[:len(n)].astype(float)
    for port, x in enumerate(signals):
        error = got[:, port, 0] + 1j * got[:, port, 1] - x * 32767
        assert -20 * np.log10(np.std(error) / (0.9 * 32767)) > least
    assert f" {wire} " in board.starts()[0] + " "


def test_no_false_alarm(board):
    """At a rate so low that the FIFO of the board lasts for 0.6 s, also on a busy computer."""
    snk = gr_iqnet.sink(samp_rate=100e3, **board.args)
    tb = gr.top_block()
    tb.connect(blocks.null_source(8), blocks.head(8, 60000), snk)
    tb.run()
    assert snk.underflows() == snk.lost_datagrams() == 0


@pytest.mark.parametrize("type", ["sc16", "sc8"])
def test_integers(board, type):
    limit = 32767 if type == "sc16" else 127
    x = np.random.default_rng(2).integers(-limit, limit + 1, (30000, 2))
    x = x.astype(np.int16 if type == "sc16" else np.int8)
    snk = gr_iqnet.sink(type=type, wire="cs16", samp_rate=2e6, **board.args)
    tb = gr.top_block()
    tb.connect(vector(x, type), snk)
    tb.run()
    assert (played(board)[:len(x), 0] >> (0 if type == "sc16" else 8) == x).all()


def test_quiet_by_default(board):
    """Full power only if somebody asks for it."""
    gr_iqnet.sink(channels="AB", **board.args)
    for channel in range(2):
        assert board.radio(f"voltage{channel}|out|hardwaregain") == "-89"


def test_settings(board):
    gr_iqnet.sink(channels="AB", samp_rate=1e6, interpolation=8, center_freq=2.4e9, bandwidth=4e6,
                  gain0=10, gain1=89, **board.args)
    assert board.radio("phy_rate") == "8000000"
    assert board.radio("altvoltage1|out|frequency") == "2400000000"
    assert board.radio("voltage0|out|rf_bandwidth") == "4000000"
    assert board.radio("voltage0|out|hardwaregain") == "-79"
    assert board.radio("voltage1|out|hardwaregain") == "0"


def test_eob_tags(board):
    """tx_eob ends a transmission at its sample; the rest is closed by the end."""
    x = np.full(70000, 0.5, np.complex64)
    tags = [(0, "tx_sob", True), (999, "tx_eob", True), (1000, "tx_sob", True),
            (2000, "tx_eob", False), (49999, "tx_eob", True)]
    snk = gr_iqnet.sink(wire="cs16", samp_rate=1e6, **board.args)
    tb = gr.top_block()
    tb.connect(vector(x, tags=tags), snk)
    tb.run()
    assert bursts(board) == 3
    got = played(board)[:, 0, 0]
    assert np.count_nonzero(got) == len(x)
    # the last datagram of every burst is filled up with zeros
    edges = np.flatnonzero(np.diff((got != 0).astype(int), prepend=0, append=0))
    assert list(edges[1::2] - edges[::2]) == [1000, 49000, 20000]


def test_length_tags(board, capfd):
    """Tagged streams: one burst per packet, and nothing from between them."""
    x = np.full(9000, 0.5, np.complex64)
    x[:100] = x[3100:4000] = -0.5
    tags = [(100, "packet_len", 3000), (4000, "packet_len", 1000), (5000, "packet_len", 4000)]
    snk = gr_iqnet.sink(wire="cs16", samp_rate=1e6, len_tag_name="packet_len", **board.args)
    tb = gr.top_block()
    tb.connect(vector(x, tags=tags), snk)
    tb.run()
    assert bursts(board) == 3
    got = played(board)[:, 0, 0]
    assert np.count_nonzero(got > 0) == 8000 and not (got < 0).any()
    assert "".join(capfd.readouterr()).count("without a length tag") == 1


def test_pdus(board):
    """Messages every 50 ms: each one goes out at once, although the next is not there yet."""
    snk = gr_iqnet.sink(wire="cs16", samp_rate=1e6, len_tag_name="packet_len", **board.args)
    message = pmt.cons(pmt.PMT_NIL, pmt.init_c32vector(1500, [0.5] * 1500))
    strobe = blocks.message_strobe(message, 50)
    stream = pdu.pdu_to_tagged_stream(gr.types.complex_t, "packet_len")
    tb = gr.top_block()
    tb.msg_connect(strobe, "strobe", stream, "pdus")
    tb.connect(stream, snk)
    tb.start()
    time.sleep(0.5)
    finish(tb)
    n = bursts(board)
    assert n >= 4
    assert np.count_nonzero(played(board)[:, 0, 0]) == n * 1500
    assert snk.underflows() == 0


def test_underflows(board, capfd):
    """A flowgraph that is too slow: the counter, the message and the log tell it."""
    snk = gr_iqnet.sink(wire="cs16", samp_rate=4e6, tx_start_level=20000, **board.args)
    rec = Recorder()
    tb = gr.top_block()
    tb.connect(analog.noise_source_c(analog.GR_GAUSSIAN, 0.1), blocks.throttle(8, 1e6), snk)
    tb.msg_connect(snk, "status", rec, "msg")
    tb.connect(blocks.null_source(8), blocks.throttle(8, 1e4), rec)  # or it would end at once
    tb.start()
    time.sleep(1)
    finish(tb)
    assert snk.underflows() > 0
    assert rec.messages and rec.messages[-1]["underflows"] > 0
    assert rec.messages[-1]["lost_datagrams"] == 0
    assert "underflows and 0 lost datagrams" in "".join(capfd.readouterr())


def test_board_ends_the_stream(board, capfd):
    snk = gr_iqnet.sink(samp_rate=1e6, **board.args)
    tb = gr.top_block()
    tb.connect(blocks.null_source(8), snk)
    tb.start()
    time.sleep(0.3)
    board.fault("HANGUP")
    tb.wait()
    assert "the stream has ended" in "".join(capfd.readouterr())


def test_commands(board):
    snk = gr_iqnet.sink(samp_rate=1e6, channels="B", **board.args)
    tb = gr.top_block()
    tb.connect(blocks.null_source(8), snk)
    tb.start()
    snk.to_basic_block()._post(pmt.intern("cmd"), pmt.to_pmt({"freq": 900e6, "gain": 80}))
    time.sleep(0.3)
    finish(tb)
    assert board.radio("altvoltage1|out|frequency") == "900000000"
    assert board.radio("voltage1|out|hardwaregain") == "-9"


def test_both_directions(board, capfd):
    """Two blocks, one board. Rates that do not fit together are reported."""
    for rate, fits in ((2e6, True), (3e6, False)):
        src = gr_iqnet.source(samp_rate=1e6, decimation=4, **board.rx_args)
        snk = gr_iqnet.sink(samp_rate=rate, interpolation=2, **board.args)
        rec = Recorder()
        tb = gr.top_block()
        tb.connect(src, rec)
        tb.connect(blocks.null_source(8), snk)
        tb.start()
        rec.wait_for(200000)
        finish(tb)
        assert src.gaps() == 0 and snk.lost_datagrams() == 0
        assert ("the sample rate is" in "".join(capfd.readouterr())) != fits
        assert rec.tags[0][1][2] == (1e6 if fits else 1.5e6)


def test_sink_changes_the_rate(board, capfd):
    """The source learns it at once, so its tags stay right. The next start reports it."""
    src = gr_iqnet.source(samp_rate=4e6, **board.rx_args)
    snk = gr_iqnet.sink(samp_rate=4e6, **board.args)
    rec = Recorder()
    tb = gr.top_block()
    tb.connect(src, rec)
    tb.connect(blocks.null_source(8), snk)
    tb.start()
    rec.wait_for(100000)
    snk.set_samp_rate(2e6)
    rec.wait_for(rec.count() + 200000)
    board.fault("GAP 3")
    rec.wait_for(rec.count() + 200000)
    finish(tb)
    assert [v for _, key, v in rec.tags[0] if key == "rx_rate"] == [4e6, 2e6, 2e6]
    times = [(at, sum(v)) for at, key, v in rec.tags[0] if key == "rx_time"]
    _, (at, begin), (after, end) = times
    assert (end - begin) * 2e6 == pytest.approx(after - at + 1080, abs=1)
    assert "the sample rate is" not in "".join(capfd.readouterr())  # GRC changes one by one
    tb.start()
    finish(tb)
    assert "".join(capfd.readouterr()).count("the sample rate is") == 1


def test_source_changes_the_rate(board):
    """The sink learns it if it has the same radio."""
    src = gr_iqnet.source(samp_rate=4e6, **board.rx_args)
    snk = gr_iqnet.sink(samp_rate=4e6, interpolation=2, **board.args)
    tb = gr.top_block()
    tb.connect(src, blocks.null_sink(8))
    tb.connect(blocks.null_source(8), snk)
    tb.start()
    src.set_samp_rate(2e6)
    assert snk._rate_now == 1e6
    snk._radio = "ip:another"
    src.set_samp_rate(3e6)
    assert snk._rate_now == 1e6
    finish(tb)


def test_exit_without_stop(board):
    """A program that just ends leaves no carrier on the air."""
    program = f"""
import time
from gnuradio import blocks, gr
import gr_iqnet
snk = gr_iqnet.sink(samp_rate=1e6, **{board.args})
tb = gr.top_block()
tb.connect(blocks.null_source(8), snk)
tb.start()
time.sleep(0.3)
print("off:", open({str(board.state)!r}).read().count("altvoltage1|out|powerdown=1"))
"""
    r = subprocess.run([sys.executable, "-c", program], capture_output=True, text=True, timeout=20)
    assert "off: 0" in r.stdout, r.stderr
    assert board.radio("altvoltage1|out|powerdown") == "1"
