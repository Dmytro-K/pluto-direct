# SPDX-License-Identifier: BSD-2-Clause
"""The SoapySDR module as Gqrx uses it: through the source of gr-osmosdr, with a fake board.

The flowgraph runs in a process of its own: the module is linked with libiio, so the fake one has
to be preloaded.
"""
import json
import os
import re
import shutil
import socket
import subprocess
import sys

import pytest

import fake_board

MODULE = fake_board.BUILD / "libTezukaSupport.so"

# The calls of Gqrx, in its order: receiver.cpp and mainwindow.cpp
CLIENT = """
import json, sys, time
import numpy
from gnuradio import blocks, gr
import osmosdr

source = osmosdr.source(sys.argv[1])
result = {}
rates = source.get_sample_rates()
result["rates"] = [rates.start(), rates.stop()]
result["rate"] = source.set_sample_rate(4e6)
source.set_bandwidth(0)
source.set_iq_balance_mode(0)
source.set_freq_corr(0)
source.set_antenna(source.get_antennas()[0])
result["gains"] = {}
for name in source.get_gain_names():
    span = source.get_gain_range(name)
    result["gains"][name] = [span.start(), span.stop(), span.step()]
    source.set_gain_mode(True)
    result["agc"] = source.get_gain_mode()
    source.set_gain_mode(False)
    result["gain"] = source.set_gain(40, name)
result["frequency"] = source.set_center_freq(100e6)

head, sink = blocks.head(gr.sizeof_gr_complex, 400000), blocks.vector_sink_c()
graph = gr.top_block()
graph.connect(source, head, sink)
result["runs"] = []
for run in range(2):  # the button "Start DSP", twice
    head.reset()
    sink.reset()
    graph.start()
    result["retuned"] = source.set_center_freq(433.92e6 + run)
    graph.wait()
    samples = numpy.array(sink.data())
    result["runs"].append([len(samples), float(abs(samples).max())])
print("RESULT", json.dumps(result))
"""


def free_udp_port():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@pytest.fixture
def board(tmp_path):
    reason = fake_board.missing()
    if not reason and not MODULE.exists():
        reason = f"{MODULE} is missing"
    if not reason and subprocess.run([sys.executable, "-c", "import osmosdr"],
                                     capture_output=True).returncode != 0:
        reason = f"gr-osmosdr is not installed for {sys.executable}"
    if reason:
        pytest.skip(reason)
    board = fake_board.FakeBoard(tmp_path, "--pattern", "tone")
    yield board
    board.close()


def environment(board, tmp_path):
    # only this module, not an installed one
    modules = tmp_path / "modules"
    modules.mkdir(exist_ok=True)
    link = modules / MODULE.name
    if not link.exists():
        link.symlink_to(MODULE)
    return dict(os.environ, **board.environment, HOME=str(tmp_path), XDG_CONFIG_HOME=str(tmp_path),
                GR_STATE_PATH=str(tmp_path), SOAPY_SDR_ROOT=str(tmp_path / "none"),
                SOAPY_SDR_PLUGIN_PATH=str(modules), LD_PRELOAD=str(fake_board.FAKE_IIO))


def receive(board, tmp_path, options="", device=None):
    env = environment(board, tmp_path)
    device = device or ("soapy=0,driver=tezuka,hostname=127.0.0.1,tezuka_transport=udp,"
                        f"tezuka_udp_path=pl,tezuka_udp_ctrl_port={board.port}")
    device += f",tezuka_udp_port={free_udp_port()}{options}"
    done = subprocess.run([sys.executable, "-c", CLIENT, device], env=env, timeout=50, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    result = re.search("^RESULT (.*)$", done.stdout, re.M)
    if done.returncode != 0 or not result:
        # gr-osmosdr can be linked with another version of SoapySDR than the module
        if "failed ABI check" in done.stdout:
            pytest.skip("gr-osmosdr cannot load the module:\n" + done.stdout)
        pytest.fail(done.stdout)
    return json.loads(result[1])


def test_receive(board, tmp_path):
    result = receive(board, tmp_path)
    assert result["rates"][0] < 1e6 and result["rates"][1] == 61.44e6
    assert result["rate"] == 4e6
    # Gqrx divides by the step
    assert result["gains"] == {"PGA": [0, 71, 1]}
    assert result["agc"] is True and result["gain"] == 40
    assert result["frequency"] == 100e6
    for count, peak in result["runs"]:
        assert count == 400000 and peak == pytest.approx(0.5, abs=0.01)
    assert board.radio("voltage0|in|hardwaregain") == "40"
    assert abs(int(board.radio("altvoltage0|out|frequency")) - 433.92e6) <= 2
    assert [line.split()[2:4] for line in board.starts()] == [["cs16", "path=pl"]] * 2


def test_decimation(board, tmp_path):
    result = receive(board, tmp_path, ",tezuka_format=CS12,decimation=8")
    assert result["rates"][0] < 66e3 and result["rate"] == 4e6
    assert board.radio("phy_rate") == "32000000"
    assert all("cs12" in line for line in board.starts())
    assert [count for count, _ in result["runs"]] == [400000] * 2


def find(board, tmp_path, options=""):
    """The device list, by label."""
    if not shutil.which("SoapySDRUtil"):
        pytest.skip("SoapySDRUtil is missing")
    done = subprocess.run(
        ["SoapySDRUtil", f"--find=driver=tezuka,tezuka_udp_ctrl_port={board.port}{options}"],
        env=environment(board, tmp_path), timeout=30, text=True, capture_output=True)
    devices = {}
    for block in done.stdout.split("Found device")[1:]:
        entry = dict(re.findall(r"^  (\w+) = (.*)$", block, re.M))
        devices[entry.pop("label")] = entry
    return devices


def test_found_device(board, tmp_path):
    devices = find(board, tmp_path)
    iio, udp = sorted(devices)
    assert udp == "UDP: " + iio
    assert "tezuka_transport" not in devices[iio]
    assert devices[udp].items() >= {"tezuka_transport": "udp", "tezuka_udp_path": "pl"}.items()
    assert "tezuka_tx_transport" not in devices[udp]

    # as Gqrx writes an entry of its list: device_t::to_string() of gr-osmosdr, quoted once more
    entry = ",".join(f"{key}='{value}'" if " " in value else f"{key}={value}"
                     for key, value in {**devices[udp], "soapy": "0"}.items())
    quoted = entry.replace("'", "\\'")
    receive(board, tmp_path, device=f"'{quoted}'")
    assert len(board.starts()) == 2


def test_found_once(board, tmp_path):
    """Without a service on the port, or if the transport is given, there is only one entry."""
    assert len(find(board, tmp_path, ",tezuka_transport=iio")) == 1
    board.port = 1
    assert len(find(board, tmp_path)) == 1
