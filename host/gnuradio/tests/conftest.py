# SPDX-License-Identifier: BSD-2-Clause
"""Tests of the blocks with the installed GNU Radio and a fake board, ../../tests/fake_board.py.

Without GNU Radio or the build with the fake board they are skipped.
"""
import faulthandler
import functools
import os
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT.parent / "tests")]

import fake_board  # noqa: E402


@functools.cache
def missing():
    try:
        import gnuradio.gr  # noqa: F401
    except ImportError as e:
        return f"GNU Radio is not installed for {sys.executable}: {e}"
    return fake_board.missing()


class Skipped(pytest.Item):
    def runtest(self):
        pytest.skip(missing())

    def reportinfo(self):
        return self.path, None, self.path.name


class SkippedModule(pytest.Module):
    def collect(self):
        return [Skipped.from_parent(self, name="all")]


def pytest_pycollect_makemodule(module_path, parent):
    """Skip a whole file without importing it: that needs GNU Radio."""
    return SkippedModule.from_parent(parent, path=module_path) if missing() else None


@pytest.fixture(scope="session", autouse=True)
def environment(tmp_path_factory):
    """The fake libraries, and directories of GNU Radio that are not those of the user."""
    os.environ.update(fake_board.ENVIRONMENT)
    home = tmp_path_factory.mktemp("home")
    for name in ("GR_STATE_PATH", "XDG_STATE_HOME", "XDG_CACHE_HOME", "XDG_CONFIG_HOME"):
        path = home / name.lower()
        path.mkdir()
        os.environ[name] = str(path)
    os.environ["PYTHONPATH"] = str(ROOT)


@pytest.fixture(autouse=True)
def watchdog():
    """A flowgraph that hangs cannot be ended in another way."""
    faulthandler.dump_traceback_later(60, exit=True)
    yield
    faulthandler.cancel_dump_traceback_later()


class Board(fake_board.FakeBoard):
    def __init__(self, directory, *options):
        super().__init__(directory, *options)
        os.environ.update(self.environment)
        # for the constructors of the blocks
        self.args = {"host": "127.0.0.1", "ctrl_port": self.port}
        self.rx_args = {"rx_port": -1, **self.args}


@pytest.fixture
def make_board(tmp_path):
    boards = []

    def make(*options):
        boards.append(Board(tmp_path, *options))
        return boards[-1]
    yield make
    for board in boards:
        board.close()


@pytest.fixture
def board(make_board):
    return make_board()
