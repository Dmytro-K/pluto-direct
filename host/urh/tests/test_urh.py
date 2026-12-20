# SPDX-License-Identifier: BSD-2-Clause
"""URH itself with the device: its windows, its command line, and both packages."""

import importlib.util
import os
import shutil
import signal
import subprocess
import sys
import time
import zipfile
from pathlib import Path

import numpy as np
import pytest
from conftest import HERE, ROOT, private_environment, wait_until
from fake_board import LIBRARY

CLI = ["-d", "Pluto-direct", "-f", "433.92e6", "-s", "2e6", "--parameters", "0", "100%", "-r"]


@pytest.fixture
def run(board, tmp_path):
    """Run a command with the fake board, as a new user"""
    environment = dict(os.environ, **private_environment(tmp_path / "user"))

    def function(*command, status=0, **more):
        result = subprocess.run(
            [str(part) for part in command],
            cwd=tmp_path,
            timeout=90,
            text=True,
            env={k: v for k, v in dict(environment, **more).items() if v is not None},
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        assert result.returncode == status, result.stdout
        return result.stdout

    return function


@pytest.fixture(scope="module")
def packages(tmp_path_factory):
    """The wheel and the zip with the library of this platform"""
    out = tmp_path_factory.mktemp("dist")
    subprocess.run(
        [sys.executable, ROOT.parent / "mkwheel.py", "--only", "urh", "-o", out, LIBRARY],
        check=True,
        stdout=subprocess.DEVNULL,
    )
    return next(out.glob("*.whl")), next(out.glob("*.zip"))


def test_dialogs(run, board):
    text = run(
        sys.executable,
        HERE / "gui_driver.py",
        "launcher",
        board.address,
        board.played,
        PYTHONPATH=str(ROOT),
    )
    assert "all dialogs work" in text


def test_plugin_folder(run, board, packages, tmp_path):
    """The folder in urh/plugins of an unchanged URH, with the library in the folder"""
    installed = Path(importlib.util.find_spec("urh").origin).parent
    copy = tmp_path / "site" / "urh"
    copy.mkdir(parents=True)
    for path in installed.iterdir():
        if path.name != "plugins":
            (copy / path.name).symlink_to(path)
    shutil.copytree(installed / "plugins", copy / "plugins")
    zipfile.ZipFile(packages[1]).extractall(copy / "plugins")
    text = run(
        sys.executable,
        HERE / "gui_driver.py",
        "plugin",
        board.address,
        board.played,
        PYTHONPATH=str(copy.parent),
        IQNET_LIB=None,
    )
    assert "all dialogs work" in text


def test_wheel(run, board, packages, tmp_path):
    """The installed commands, and the command line of URH"""
    if importlib.util.find_spec("pip") is None:
        pytest.skip("needs pip")
    environment = tmp_path / "venv"
    run(sys.executable, "-m", "venv", "--system-site-packages", "--without-pip", environment)
    run(
        sys.executable,
        "-m",
        "pip",
        "--python",
        environment / "bin" / "python",
        "install",
        "--no-index",
        "--no-deps",
        packages[0],
    )
    commands = environment / "bin"
    run(commands / "urh-pluto-direct", "autoclose", IQNET_LIB=None)

    cli = [commands / "urh-pluto-direct-cli", *CLI]
    run(*cli, "-rx", "-file", "rx.iq", "-rt", "0.5", "-di", board.address, IQNET_LIB=None)
    samples = np.fromfile(tmp_path / "rx.iq", np.int16).reshape(-1, 2)
    assert len(samples) > 100000
    assert (samples[:, 0] // 16 + 2048 == np.arange(len(samples)) % 4096).all()

    tone = np.exp(2j * np.pi * np.arange(100000) / 100).astype(np.complex64)
    tone.tofile(tmp_path / "tx.complex")
    run(*cli, "-tx", "-file", "tx.complex", "-g", "-40", "-di", board.address, IQNET_LIB=None)
    played = np.fromfile(board.played, "<i2").reshape(-1, 2)[: len(tone)]
    expected = np.stack([tone.real, tone.imag], axis=1) * 32767
    assert (np.abs(played - expected) <= 1).all()
    assert board.radio("voltage0|out|hardwaregain") == "-40"

    text = run(*cli, "-rx", "-file", "rx.iq", "-rt", "5", "-di", "127.0.0.1:1", status=1)
    assert "failed to start: " in text
    text = run(
        *cli,
        "-rx",
        "-file",
        "rx.iq",
        "-rt",
        "5",
        "-di",
        board.address,
        status=1,
        IQNET_LIB="/nonexistent/libiqnet.so"
    )
    assert "cannot load the iqnet library" in text


def cli_program():
    """urh-pluto-direct-cli without its installation"""
    program = "from urh_pluto_direct.launcher import cli; cli()"
    return sys.executable, "-c", program


@pytest.mark.parametrize(
    "project, option, gain",
    [
        (None, (), "-60"),
        (("HackRF", 0), (), "-60"),
        (("HackRF", 14), (), "-60"),
        (("Pluto-direct", 0), (), "-60"),
        (("Pluto-direct", -20), (), "-20"),
        (("HackRF", 14), ("-g", "-30"), "-30"),
        (("HackRF", 14), ("-g", "0"), "0"),
    ],
)
def test_full_power_only_if_asked_for(run, board, tmp_path, project, option, gain):
    """The gain in a project file can be that of another device"""
    np.zeros(1000, np.complex64).tofile(tmp_path / "tx.complex")
    if project is not None:
        conf = "<name>{}</name><tx_gain>{}</tx_gain>".format(*project)
        (tmp_path / "project.xml").write_text(
            "<project><device_conf>{}</device_conf></project>".format(conf)
        )
    file = () if project is None else ("project.xml",)
    send = ("-tx", "-file", "tx.complex", "-di", board.address)
    run(*cli_program(), *file, *CLI, *send, *option, PYTHONPATH=str(ROOT))
    assert board.radio("voltage0|out|hardwaregain") == gain


@pytest.mark.parametrize("direction", ["rx", "tx"])
def test_ctrl_c(board, tmp_path, direction):
    """The only way to end an endless recording: no traceback of the process that streams"""
    if direction == "rx":
        options = ("-rx", "-rt", "-100", "-file", "rx.iq")
    else:
        options = ("-tx", "-file", "tx.complex")
        np.zeros(10**7, np.complex64).tofile(tmp_path / "tx.complex")  # 5 s
    with open(tmp_path / "output.txt", "w+") as output:
        process = subprocess.Popen(
            [*cli_program(), *CLI, *options, "-di", board.address],
            cwd=tmp_path,
            env=dict(os.environ, PYTHONPATH=str(ROOT), **private_environment(tmp_path / "user")),
            stdout=output,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        try:
            wait_until(board.starts, 30)
            time.sleep(0.5)
            os.killpg(process.pid, signal.SIGINT)  # as a terminal does it
            assert process.wait(20) == 0
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()
        output.seek(0)
        text = output.read()
    assert "Traceback" not in text and "KeyboardInterrupt" not in text, text
    assert board.log()[-1].startswith("STOP" if direction == "rx" else "TXEND"), board.log()
