# SPDX-License-Identifier: BSD-2-Clause
"""Commands urh-pluto-direct and urh-pluto-direct-cli: URH with the device added."""

import sys


def main():
    from .register import register

    register()
    from urh.main import main as urh_main

    sys.exit(urh_main())


def cli():
    from .register import KEY, register

    register()  # before urh_cli, which copies the device names when it is imported
    from urh.cli import urh_cli

    build = urh_cli.build_device_from_args

    def build_device_from_args(arguments):
        # 0 dB is full power, but in a project file it may be the gain of another device
        if arguments.transmit and arguments.device.lower() == KEY:
            given = urh_cli.create_parser().parse_args().gain
            if given is None and arguments.gain is not None and arguments.gain >= 0:
                arguments.gain = None  # the default, a low one
        return build(arguments)

    urh_cli.build_device_from_args = build_device_from_args
    sys.exit(urh_cli.main())
