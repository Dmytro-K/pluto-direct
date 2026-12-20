#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
"""Install the pluto-direct source module into SDR++.

Copies the module and adds an instance of it to config.json of SDR++ (a backup is made first),
because SDR++ loads a new module but does not create the source by itself.

Windows:  python install.py build\\Release\\pluto_direct_source.dll --sdrpp C:\\sdrpp_windows_x64
Linux:    python3 install.py build/pluto_direct_source.so
"""
import argparse
import csv
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

MODULE = "pluto_direct_source"
INSTANCE = "pluto-direct Source"


class InstallError(Exception):
    """A reason to stop that the user can do something about."""


def running_sdrpp():
    """Process ids of SDR++, None if that cannot be told."""
    try:
        if sys.platform == "win32":
            out = subprocess.run(
                ["tasklist", "/NH", "/FO", "CSV", "/FI", "IMAGENAME eq sdrpp.exe"],
                capture_output=True, text=True, check=True, timeout=30).stdout
            rows = csv.reader(out.splitlines())
            return [int(row[1]) for row in rows if row and row[0].lower() == "sdrpp.exe"]
        out = subprocess.run(["ps", "-A", "-o", "pid=,comm="], capture_output=True, text=True,
                             check=True, timeout=30).stdout
        found = (line.split(None, 1) for line in out.splitlines())
        return [int(f[0]) for f in found if len(f) == 2 and Path(f[1].strip()).name == "sdrpp"]
    except (OSError, ValueError, IndexError, subprocess.SubprocessError):
        return None


def default_root(sdrpp_dir):
    """The directory with config.json."""
    if sys.platform == "win32":
        return sdrpp_dir
    if sys.platform == "darwin":
        return Path.home() / "Library/Application Support/sdrpp"
    return Path.home() / ".config/sdrpp"


def read_config(path):
    try:
        config = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        # SDR++ would not add its own modules to a file made here
        raise InstallError(f"{path} does not exist: start SDR++ once, close it, and run this "
                           "again") from None
    except (OSError, ValueError) as error:
        raise InstallError(f"cannot read {path}: {error}") from None
    if not isinstance(config, dict) or not isinstance(config.get("moduleInstances", {}), dict) \
            or not isinstance(config.get("modules", []), list):
        raise InstallError(f"{path} is not a configuration of SDR++")
    return config


def add_instance(config):
    """Add the source unless there is one already."""
    instances = config.setdefault("moduleInstances", {})
    for value in instances.values():
        if value == MODULE or (isinstance(value, dict) and value.get("module") == MODULE):
            return
    name = INSTANCE
    number = 2
    while name in instances:
        name = f"{INSTANCE} {number}"
        number += 1
    instances[name] = {"module": MODULE, "enabled": True}


def set_module_paths(config, paths):
    """The paths of this module, for a module outside of the directory of SDR++."""
    modules = [m for m in config.get("modules", []) if Path(str(m)).stem != MODULE]
    config["modules"] = modules + [str(path) for path in paths]


def plugin_directory(config):
    """The one that SDR++ loads by itself; None if it is relative to some working directory."""
    path = config.get("modulesDirectory")
    return Path(path).resolve() if isinstance(path, str) and Path(path).is_absolute() else None


def write_config(path, config):
    """Replace the file in one step; returns the path of the backup."""
    path = path.resolve()
    backup = path.with_name(path.name + time.strftime(".%Y%m%d-%H%M%S.bak"))
    number = 1
    while backup.exists():
        number += 1
        backup = path.with_name(path.name + time.strftime(f".%Y%m%d-%H%M%S-{number}.bak"))
    shutil.copy2(path, backup)
    new = path.with_name(path.name + ".new")
    new.write_text(json.dumps(config, indent=4, ensure_ascii=False), encoding="utf-8")
    shutil.copymode(path, new)
    if hasattr(os, "geteuid") and os.geteuid() == 0:  # sudo: SDR++ has to write it as the user
        owner = path.stat()
        for made in (backup, new):
            os.chown(made, owner.st_uid, owner.st_gid)
    os.replace(new, path)
    return backup


def copy_module(source, target):
    """Through a second file: a program that has the old one loaded must not see it change."""
    new = target.with_name(target.name + ".new")
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, new)
        os.replace(new, target)
    except OSError as error:
        new.unlink(missing_ok=True)
        raise InstallError(f"cannot write {target}: {error}") from None


def install(module, sdrpp_dir=None, root=None, plugins=None, force=False):
    """Returns the lines to show to the user."""
    module = Path(module)
    if module.stem != MODULE or not module.is_file():
        raise InstallError(f"{module} is not the built module ({MODULE}.dll or .so)")
    if sys.platform == "win32":
        if sdrpp_dir is None:
            raise InstallError("give the folder of sdrpp.exe with --sdrpp")
        if not (Path(sdrpp_dir) / "sdrpp.exe").is_file():
            raise InstallError(f"there is no sdrpp.exe in {sdrpp_dir}")
    root = Path(root if root is not None else default_root(sdrpp_dir))

    running = running_sdrpp()
    if running and not force:
        raise InstallError("SDR++ is running (process "
                           + ", ".join(map(str, running))
                           + "). Close it first: it would overwrite config.json on exit.")
    lines = []
    if running is None:
        lines.append("Could not find out whether SDR++ is running. It has to be closed.")

    # read before anything is changed
    path = root / "config.json"
    config = read_config(path)
    before = json.dumps(config)

    own = plugin_directory(config)
    if plugins is not None:
        target = Path(plugins).absolute() / module.name
    elif sys.platform == "win32":
        target = Path(sdrpp_dir) / "modules" / module.name
        own = None
    else:  # the directory of the package belongs to root
        target = root.absolute() / "modules" / module.name
    if own == target.parent.resolve():
        set_module_paths(config, [])
    elif own is not None and (own / module.name).exists():
        # SDR++ loads its directory first, and then no second module of the same name
        raise InstallError(f"SDR++ would go on with the older copy {own / module.name}. Delete "
                           f"that, or replace it with --plugins {own}")
    elif own is not None or (plugins is None and sys.platform != "win32"):
        set_module_paths(config, [target])
    add_instance(config)

    copy_module(module, target)
    lines.append(f"Module: {target}")
    if json.dumps(config) == before:
        lines.append(f"{path} needs no change")
    else:
        try:
            backup = write_config(path, config)
        except OSError as error:
            raise InstallError(f"cannot write {path}: {error}") from None
        lines.append(f"Changed: {path}")
        lines.append(f"Backup:  {backup}")
    lines.append('Start SDR++ and choose "pluto-direct" in the Source menu.')
    return lines


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("module", help=f"the built {MODULE}.dll or {MODULE}.so")
    parser.add_argument("--sdrpp", metavar="DIR", help="Windows: the folder with sdrpp.exe")
    parser.add_argument("--root", metavar="DIR",
                        help="directory of config.json (Windows: the folder with sdrpp.exe; "
                             "Linux: ~/.config/sdrpp)")
    parser.add_argument("--plugins", metavar="DIR",
                        help="copy the module to this directory, which SDR++ loads already, for "
                             "example /usr/lib/sdrpp/plugins")
    parser.add_argument("--force", action="store_true", help="also while SDR++ is running")
    args = parser.parse_args(arguments)
    try:
        print("\n".join(install(args.module, args.sdrpp, args.root, args.plugins, args.force)))
    except InstallError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
