# SPDX-License-Identifier: BSD-2-Clause
"""What the packages for GNU Radio and URH have in common: iqnet.py and mkwheel.py."""
import ctypes
import importlib.util
import re
import struct
import subprocess
import sys
import tomllib
import zipfile
from pathlib import Path

import pytest

HOST = Path(__file__).resolve().parents[1]
HEADER = HOST.parent / "SoapyPlutoPAPR/iqnet/iqnet.h"
BINDINGS = [HOST / "gnuradio/gr_iqnet/iqnet.py", HOST / "urh/urh_pluto_direct/iqnet.py"]
STRUCTS = {"iqnet_config": "Config", "iqnet_caps": "Caps", "iqnet_stream_config": "StreamConfig",
           "iqnet_rx_stats": "RxStats", "iqnet_tx_stats": "TxStats"}
TYPES = {"uint32_t": ctypes.c_uint32, "uint64_t": ctypes.c_uint64, "const char *": ctypes.c_char_p}


@pytest.fixture(scope="module")
def binding():
    spec = importlib.util.spec_from_file_location("iqnet_binding", BINDINGS[0])
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@pytest.fixture(scope="module")
def header():
    return re.sub(r"/\*.*?\*/", "", HEADER.read_text(), flags=re.S)


def test_copies_are_equal():
    assert BINDINGS[0].read_bytes() == BINDINGS[1].read_bytes()


def test_constants(binding, header):
    values = {name: int(value) for name, value in
              re.findall(r"^#define IQNET_([A-Z0-9_]+) \(?(-?\d+)u?\)? *$", header, re.M)}
    used = {name: value for name, value in vars(binding).items()
            if name.isupper() and name[0] != "_" and isinstance(value, int)}
    assert len(used) > 20
    for name, value in used.items():
        assert values[name] == value, name


def test_structs(binding, header):
    for name, python in STRUCTS.items():
        body = re.search(rf"typedef struct {name}\s*{{(.*?)}}", header, re.S).group(1)
        fields = [(field, TYPES[type]) for type, field in
                  re.findall(r"(uint32_t|uint64_t|const char \*) *(\w+);", body)]
        assert getattr(binding, python)._fields_ == fields, name


def test_functions(binding, header):
    """The number of arguments of every function that is used."""
    for name, (_, arguments) in binding._FUNCTIONS.items():
        text = re.search(rf"IQNET_CALL {name}\((.*?)\);", header, re.S).group(1)
        assert len(arguments) == (0 if text == "void" else text.count(",") + 1), name


def test_version():
    project = tomllib.loads((HOST / "gnuradio/pyproject.toml").read_text())["project"]
    assert f'__version__ = "{project["version"]}"' in (
        HOST / "gnuradio/gr_iqnet/__init__.py").read_text()


def mkwheel(*arguments, code=0):
    r = subprocess.run([sys.executable, HOST / "mkwheel.py", *map(str, arguments)], text=True,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    assert r.returncode == code, r.stdout
    return r.stdout


def test_packages_for_windows(tmp_path):
    bundle = tmp_path / "bundle"
    bundle.mkdir()
    library = b"MZ".ljust(60, b"\0") + struct.pack("<I4sH", 64, b"PE", 0x8664)
    for name in ("iqnet.dll", "libiio.dll", "iqnet.h", "iqnet.lib"):
        (bundle / name).write_bytes(library)
    license = tmp_path / "COPYING"
    license.write_text("text")
    out = tmp_path / "dist"
    assert "library is missing" in mkwheel("-o", out, bundle / "libiio.dll", code=1)
    mkwheel("-o", out, "--license", f"libiio.txt={license}", bundle)

    parse = pytest.importorskip("packaging.utils").parse_wheel_filename
    wheels = sorted(out.glob("*.whl"))
    assert [str(parse(wheel.name)[0]) for wheel in wheels] == ["gr-iqnet", "urh-pluto-direct"]
    for wheel, package in zip(wheels, ("gr_iqnet", "urh_pluto_direct")):
        assert {tag.platform for tag in parse(wheel.name)[3]} == \
            {"win_amd64", "mingw_x86_64_ucrt_gnu"}
        with zipfile.ZipFile(wheel) as z:
            names = z.namelist()
            assert z.testzip() is None and z.read(f"{package}/iqnet.dll") == library
        assert {f"{package}/libiio.dll", f"{package}/iqnet.py"} <= set(names)
        assert any(name.endswith("licenses/libiio.txt") for name in names)
        assert not any(name.endswith((".h", ".lib", ".pyc")) for name in names)
    assert "gr_iqnet/grc/iqnet_sink.block.yml" in zipfile.ZipFile(wheels[0]).namelist()
    folder, = out.glob("PlutoDirect-*-win_amd64.zip")
    assert {"PlutoDirect/iqnet.dll", "PlutoDirect/PlutoDirectPlugin.py", "PlutoDirect/descr.txt",
            "PlutoDirect/licenses/LICENSE"} <= set(zipfile.ZipFile(folder).namelist())


def test_unknown_platform(tmp_path):
    library = tmp_path / "libiqnet.1.dylib"
    library.write_bytes(b"\xcf\xfa\xed\xfe")
    assert "--platform" in mkwheel("-o", tmp_path, library, code=1)
    mkwheel("-o", tmp_path, "--only", "urh", "--platform", "macosx_11_0_arm64", library)
    assert len(list(tmp_path.glob("*.whl"))) == 1
