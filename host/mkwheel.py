#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
"""Makes the packages for GNU Radio and URH, with the iqnet library inside.

    python3 host/mkwheel.py -o build/dist build/soapy/iqnet/libiqnet.so.1     Linux
    python host/mkwheel.py -o build/dist build/soapy/iqnet-windows            Windows

A folder stands for all DLLs in it; `cmake --build build/soapy --target iqnet_bundle` makes the
one of Windows. The result is a wheel for each program, and for URH also a zip with the folder
PlutoDirect for urh/plugins. One Windows wheel serves the Python of python.org, conda
(radioconda) and MSYS2 (UCRT64), as the library is plain C.

Needs only Python 3.11 or later, and runs anywhere, also for another platform.
"""
import argparse
import base64
import hashlib
import re
import struct
import sys
import tomllib
import zipfile
from pathlib import Path

HOST = Path(__file__).resolve().parent
LICENSE = HOST.parent / "LICENSE"
PACKAGES = {"gnuradio": "gr_iqnet", "urh": "urh_pluto_direct"}
LIBRARY = re.compile(r"iqnet\.dll|libiqnet\.(so\.1|1\.dylib)")  # what iqnet.py looks for
# a compressed tag set has to be in alphabetical order
PE = {0x8664: "mingw_x86_64_ucrt_gnu.win_amd64", 0xAA64: "win_arm64"}
ELF = {62: "linux_x86_64", 183: "linux_aarch64"}


def platform_of(library):
    """The platform tag of a DLL or ELF file. That of a dylib depends on the macOS version."""
    data = library.read_bytes()[:4096]
    tag = None
    if data[:2] == b"MZ":
        header, = struct.unpack_from("<I", data, 60)
        tag = PE.get(struct.unpack_from("<H", data, header + 4)[0])
    elif data[:4] == b"\x7fELF":
        tag = ELF.get(struct.unpack_from("<H", data, 18)[0])
    if tag is None:
        sys.exit(f"{library}: unknown platform, give it with --platform")
    return tag


def collect(paths):
    """The files that go beside the Python code: {name: contents}, and the iqnet library."""
    files = {}
    library = None
    for path in paths:
        for file in sorted(path.glob("*.dll")) if path.is_dir() else [path]:
            if file.name in files:
                sys.exit(f"{file.name} is there twice")
            files[file.name] = file.read_bytes()
            if LIBRARY.fullmatch(file.name):
                library = file
    if library is None:
        sys.exit("the iqnet library is missing: iqnet.dll, libiqnet.so.1 or libiqnet.1.dylib")
    return files, library


def write_zip(path, files):
    with zipfile.ZipFile(path, "w") as archive:
        for name, data in files.items():
            info = zipfile.ZipInfo(name)  # the date is fixed: the same input, the same file
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o100644 << 16
            archive.writestr(info, data)
    print(path)


def lines(*items):
    return "".join(f"{item}\n" for item in items).encode()


def write_wheel(out, project, tag, package, licenses):
    base = f"{project['name'].replace('-', '_')}-{project['version']}"
    info = f"{base}.dist-info/"
    files = dict(package)
    for name, data in licenses.items():
        files[f"{info}licenses/{name}"] = data
    files[info + "METADATA"] = lines(
        "Metadata-Version: 2.4", f"Name: {project['name']}", f"Version: {project['version']}",
        f"Summary: {project['description']}", f"Requires-Python: {project['requires-python']}",
        *(f"Requires-Dist: {name}" for name in project["dependencies"]),
        *(f"License-File: {name}" for name in licenses))
    files[info + "WHEEL"] = lines(
        "Wheel-Version: 1.0", "Generator: mkwheel", "Root-Is-Purelib: false",
        *(f"Tag: py3-none-{one}" for one in tag.split(".")))
    if "scripts" in project:
        files[info + "entry_points.txt"] = lines(
            "[console_scripts]", *(f"{a} = {b}" for a, b in project["scripts"].items()))
    record = []
    for name, data in files.items():
        digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode()
        record.append(f"{name},sha256={digest},{len(data)}")
    files[info + "RECORD"] = lines(*record, f"{info}RECORD,,")
    write_zip(out / f"{base}-py3-none-{tag}.whl", files)


def build(layer, libraries, licenses, tag, out):
    project = tomllib.loads((HOST / layer / "pyproject.toml").read_text("utf-8"))["project"]
    name = PACKAGES[layer]
    package = {
        path.relative_to(HOST / layer / name).as_posix(): path.read_bytes()
        for path in sorted((HOST / layer / name).rglob("*"))
        if path.is_file() and "__pycache__" not in path.parts}
    package.update(libraries)
    write_wheel(out, project, tag, {f"{name}/{file}": data for file, data in package.items()},
                licenses)
    if layer == "urh":
        folder = {**package, **{f"licenses/{file}": data for file, data in licenses.items()}}
        write_zip(out / f"PlutoDirect-{project['version']}-{tag.split('.')[-1]}.zip",
                  {f"PlutoDirect/{file}": data for file, data in folder.items()})


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("library", type=Path, nargs="+",
                        help="the iqnet library and what it needs: files, or a folder with DLLs")
    parser.add_argument("-o", "--output", type=Path, default=Path("."), metavar="DIR",
                        help="where the packages are written, default: here")
    parser.add_argument("--only", choices=PACKAGES, help="only the package of this program")
    parser.add_argument("--platform", metavar="TAG",
                        help="platform tag, if the library does not tell it: macosx_11_0_arm64")
    parser.add_argument("--license", action="append", default=[], metavar="NAME=FILE",
                        help="license text of a library, e.g. libuv.txt=libuv/LICENSE; may be "
                             "repeated. Needed if you pass the packages on")
    args = parser.parse_args()

    libraries, library = collect(args.library)
    licenses = {"LICENSE": LICENSE.read_bytes()}
    for pair in args.license:
        name, separator, path = pair.partition("=")
        if not separator:
            parser.error("--license NAME=FILE")
        licenses[name] = Path(path).read_bytes()
    args.output.mkdir(parents=True, exist_ok=True)
    for layer in [args.only] if args.only else PACKAGES:
        build(layer, libraries, licenses, args.platform or platform_of(library), args.output)


if __name__ == "__main__":
    main()
