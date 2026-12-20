# SPDX-License-Identifier: BSD-2-Clause
"""python -m gr_iqnet install | uninstall | info: GNU Radio Companion and this package.

GRC does not look into Python packages. The descriptions of the blocks have to be in a directory
that it searches.
"""
import argparse
import os
import shutil
import sys

from gnuradio import gr

from . import __version__, iqnet

SOURCE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "grc")


def directories(user_only=False):
    """What GRC searches anyway: the directory of the installation, the one of the user."""
    from gnuradio.grc.core.Config import Config
    user = Config.hier_block_lib_dir
    if user_only:
        return [user]
    return [os.path.join(gr.prefix(), "share", "gnuradio", "grc", "blocks"), user]


def install(paths):
    """Into the first directory that can be written."""
    for path in paths:
        try:
            os.makedirs(path, exist_ok=True)
            for name in sorted(os.listdir(SOURCE)):
                shutil.copyfile(os.path.join(SOURCE, name), os.path.join(path, name))
        except OSError as e:
            print(f"not in {path}: {e.strerror}")
            continue
        print(f"installed in {path}\nRestart GNU Radio Companion or press its Reload Blocks.")
        return 0
    return 1


def uninstall(paths):
    """From all directories."""
    result = 0
    for path in paths:
        for name in sorted(os.listdir(SOURCE)):
            file = os.path.join(path, name)
            try:
                os.remove(file)
                print(f"removed {file}")
            except FileNotFoundError:
                pass
            except OSError as e:
                print(f"cannot remove {file}: {e.strerror}")
                result = 1
    return result


def info(paths):
    print(f"gr_iqnet {__version__}, GNU Radio {gr.version()}, Python {sys.version.split()[0]}")
    for path in paths:
        found = all(os.path.exists(os.path.join(path, name)) for name in os.listdir(SOURCE))
        print(f"blocks for GRC in {path}: {'yes' if found else 'no'}")
    try:
        lib = iqnet.load()
    except ImportError as e:
        print(e)
        return 1
    print(f"library: {lib._name}, API version {lib.iqnet_api_version()}")
    return 0


def main():
    parser = argparse.ArgumentParser(prog="python -m gr_iqnet", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("action", choices=("install", "uninstall", "info"))
    where = parser.add_mutually_exclusive_group()
    where.add_argument("--user", action="store_true", help="only the directory of the user")
    where.add_argument("--dir", help="only this directory")
    args = parser.parse_args()
    paths = [args.dir] if args.dir else directories(args.user)
    return {"install": install, "uninstall": uninstall, "info": info}[args.action](paths)


if __name__ == "__main__":
    sys.exit(main())
