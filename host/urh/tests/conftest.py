# SPDX-License-Identifier: BSD-2-Clause
"""Tests of the device with the installed URH and a fake board, see ../../tests/fake_board.py.

Without URH or the build with the fake board they are skipped.
"""

import atexit
import importlib.util
import os
import shutil
import sys
import tempfile
import time
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path[:0] = [str(ROOT), str(ROOT.parent / "tests")]

import fake_board  # noqa: E402


def private_environment(directory):
    """Settings that keep URH away from the files and the screen of the user"""
    environment = {"QT_QPA_PLATFORM": "offscreen", "PYTHONDONTWRITEBYTECODE": "1"}
    for name in (
        "HOME",
        "XDG_CONFIG_HOME",
        "XDG_CACHE_HOME",
        "XDG_DATA_HOME",
        "XDG_RUNTIME_DIR",
        "TMPDIR",
    ):
        path = Path(directory) / name.lower()
        path.mkdir(mode=0o700, parents=True)
        environment[name] = str(path)
    return environment


def clean_up(directory):
    if "PyQt6.QtCore" in sys.modules:  # or Qt would write the settings once more, later
        settings = sys.modules["PyQt6.QtCore"].QSettings
        settings(settings.Format.IniFormat, settings.Scope.UserScope, "urh", "urh").sync()
    shutil.rmtree(directory, ignore_errors=True)


def missing():
    if importlib.util.find_spec("urh") is None:
        return "URH is not installed for " + sys.executable
    return fake_board.missing()


MISSING = missing()
if MISSING is None:
    # before anything imports URH, and inherited by all processes
    private = tempfile.mkdtemp(prefix="urh-pluto-direct-")
    atexit.register(clean_up, private)
    os.environ.update(private_environment(private))
    os.environ.update(fake_board.ENVIRONMENT)
    for variable in ("DISPLAY", "WAYLAND_DISPLAY"):
        os.environ.pop(variable, None)
    tempfile.tempdir = None
else:
    collect_ignore = ["test_device.py"]  # it imports URH


def pytest_collection_modifyitems(items):
    if MISSING is not None:
        for item in items:
            item.add_marker(pytest.mark.skip(reason=MISSING))


def pytest_terminal_summary(terminalreporter):
    if MISSING is not None:
        terminalreporter.write_line("URH layer not tested: " + MISSING)


class Board(fake_board.FakeBoard):
    @property
    def address(self):
        return "127.0.0.1:{}".format(self.port)


@pytest.fixture
def board(tmp_path, monkeypatch):
    fake = Board(tmp_path)
    monkeypatch.setenv("FAKE_IIO_STATE", fake.environment["FAKE_IIO_STATE"])
    yield fake
    fake.close()


def wait_until(condition, seconds=10.0):
    end = time.monotonic() + seconds
    while not condition():
        assert time.monotonic() < end, "timeout"
        time.sleep(0.005)
