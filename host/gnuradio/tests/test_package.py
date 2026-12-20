# SPDX-License-Identifier: BSD-2-Clause
"""GNU Radio Companion, the examples, the installation and the wheel."""
import inspect
import os
import re
import signal
import subprocess
import sys
import time

import numpy as np
import pytest
import yaml
from conftest import ROOT
from fake_board import LIBRARY

import gr_iqnet

GRC = ROOT / "gr_iqnet/grc"
EXAMPLES = ROOT / "examples"


def run(*command, env=None, code=0, **options):
    r = subprocess.run(list(map(str, command)), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                       text=True, env={**os.environ, **(env or {})}, **options)
    assert r.returncode == code, r.stdout
    return r.stdout


def grcc(output, file):
    run("grcc", "-o", output, file, env={"GRC_BLOCKS_PATH": str(GRC)})
    return output / f"{file.stem}.py"


@pytest.mark.parametrize("name", ["source", "sink"])
def test_grc_passes_all_parameters(name):
    description = yaml.safe_load((GRC / f"iqnet_{name}.block.yml").read_text())
    constructor = list(inspect.signature(getattr(gr_iqnet, name)).parameters)
    assert sorted(p["id"] for p in description["parameters"]) == sorted(constructor)
    passed = re.findall(r"(\w+)='?\$\{(\w+)\}'?", description["templates"]["make"])
    assert all(a == b for a, b in passed)
    assert sorted(a for a, _ in passed) == sorted(constructor)
    for callback in description["templates"]["callbacks"]:
        assert hasattr(getattr(gr_iqnet, name), callback.split("(")[0])


@pytest.mark.parametrize("name", ["source", "sink"])
def test_grc_rates_of_the_formats(board, capfd, name):
    """The highest rate in the label of a format is one that "Automatic" takes it for."""
    description = yaml.safe_load((GRC / f"iqnet_{name}.block.yml").read_text())
    wire, = (p for p in description["parameters"] if p["id"] == "wire")
    labels = re.findall(r"(CS\d+) \(to (\d+) MSPS\)", " ".join(wire["option_labels"]))
    assert [label for label, _ in labels] == ["CS16", "CS12", "CS8"]
    for label, rate in labels:
        block = getattr(gr_iqnet, name)(samp_rate=float(rate) * 1e6,
                                        **(board.rx_args if name == "source" else board.args))
        block.start()
        block.stop()
        assert label.lower() in board.starts()[-1].split()
    assert "do not fit" not in "".join(capfd.readouterr())


def test_grc_begins_with_the_least_power():
    description = yaml.safe_load((GRC / "iqnet_sink.block.yml").read_text())
    gains = [p["default"] for p in description["parameters"] if p["id"].startswith("gain")]
    assert gains == ["0", "0"]


def edited(example, directory, block, **parameters):
    """A copy of an example with other parameters of one block."""
    graph = yaml.safe_load((EXAMPLES / f"{example}.grc").read_text())
    next(b for b in graph["blocks"] if b["name"] == block)["parameters"].update(parameters)
    file = directory / f"{example}.grc"
    file.write_text(yaml.safe_dump(graph))
    return file


@pytest.mark.parametrize("example", ["rx_spectrum", "tx_tone"])
def test_examples_compile(tmp_path, example):
    program = grcc(tmp_path, EXAMPLES / f"{example}.grc")
    compile(program.read_text(), program, "exec")


def test_grc_options(tmp_path):
    """Two ports, every value that is not a default, and the checks of GRC."""
    file = edited("tx_tone", tmp_path, "sink", channels="AB", type="fc32", wire="cs12",
                  interpolation="8", gain1="3", len_tag_name="packet_len", radio="optional")
    graph = yaml.safe_load(file.read_text())
    graph["connections"].append(["wave", "0", "sink", "1"])
    file.write_text(yaml.safe_dump(graph))
    program = grcc(tmp_path, file).read_text()
    for text in ("(self.sink, 1)", "channels='AB'", "wire='cs12'", "interpolation=8",
                 "len_tag_name='packet_len'", "radio='optional'"):
        assert text in program
    file = edited("tx_tone", tmp_path, "sink", interpolation="1", samp_rate="100e3")
    r = subprocess.run(["grcc", "-o", tmp_path, file], capture_output=True, text=True,
                       env={**os.environ, "GRC_BLOCKS_PATH": str(GRC)})
    assert "invalid" in r.stdout + r.stderr


def test_example_tone(board, tmp_path):
    program = grcc(tmp_path, edited("tx_tone", tmp_path, "sink", ctrl_port=board.port))
    process = subprocess.Popen([sys.executable, program, "--host", "127.0.0.1", "--gain", "7"],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, text=True)
    time.sleep(3)
    output, _ = process.communicate("\n", timeout=20)
    assert process.returncode == 0, output
    assert board.radio("voltage0|out|hardwaregain") == "-82"
    x = np.fromfile(board.played, "<i2").astype(float).reshape(-1, 2) @ [1, 1j]
    spectrum = np.abs(np.fft.fft(x[:65536] * np.hanning(65536)))
    assert np.argmax(spectrum) / 65536 * 2e6 == pytest.approx(100e3, abs=100)


def test_example_spectrum(board, tmp_path):
    program = grcc(tmp_path, edited("rx_spectrum", tmp_path, "source", ctrl_port=board.port,
                                    rx_port="-1"))
    process = subprocess.Popen([sys.executable, program, "--host", "127.0.0.1"],
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                               env={**os.environ, "QT_QPA_PLATFORM": "offscreen"})
    end = time.monotonic() + 20
    while not board.starts():
        assert process.poll() is None and time.monotonic() < end, process.communicate()[0]
        time.sleep(0.1)
    time.sleep(1)
    board.fault("GAP 4")
    time.sleep(1.5)
    process.send_signal(signal.SIGTERM)
    output, _ = process.communicate(timeout=20)
    assert process.returncode == 0, output
    assert "lost_samples" in output  # the message debug block


def module(*args, python=sys.executable, **options):
    return run(python, "-m", "gr_iqnet", *args, **options)


def test_install_and_uninstall(tmp_path):
    names = sorted(p.name for p in GRC.iterdir())
    target = tmp_path / "blocks"
    module("install", "--dir", target)
    assert sorted(p.name for p in target.iterdir()) == names
    module("uninstall", "--dir", target)
    assert list(target.iterdir()) == []
    module("uninstall", "--dir", target)

    # the directory of the user is one that GRC searches without any setting
    state = tmp_path / "state"
    state.mkdir()
    env = {"GR_STATE_PATH": str(state)}
    assert str(state) in module("install", "--user", env=env)
    assert f"{state}: yes" in module("info", env=env)
    run("grcc", "-o", tmp_path, EXAMPLES / "tx_tone.grc", env=env)
    module("uninstall", "--user", env=env)
    assert not any(state.glob("*.yml"))


def test_library_that_is_missing(tmp_path):
    output = module("info", env={"IQNET_LIB": str(tmp_path / "none.so")}, code=1)
    assert "cannot load the iqnet library" in output and "none.so" in output


def test_wheel(tmp_path):
    """The library in the wheel is found without any setting."""
    run(sys.executable, ROOT.parent / "mkwheel.py", "--only", "gnuradio", "-o", tmp_path, LIBRARY)
    wheel, = tmp_path.glob("gr_iqnet-*-py3-none-linux_*.whl")
    env = {"IQNET_LIB": "", "PYTHONPATH": ""}
    venv = tmp_path / "venv"
    run(sys.executable, "-m", "venv", "--system-site-packages", venv)
    python = venv / "bin/python"
    run(python, "-m", "pip", "install", "--no-index", wheel, env=env)
    output = module("info", python=python, env=env, cwd=tmp_path)
    assert str(venv) in output and "API version" in output
    assert "yes" in module("install", "--dir", tmp_path / "grc", python=python, env=env,
                           cwd=tmp_path) + module("info", "--dir", tmp_path / "grc",
                                                  python=python, env=env, cwd=tmp_path)
    run(python, "-m", "pip", "uninstall", "-y", "gr_iqnet", env=env)
