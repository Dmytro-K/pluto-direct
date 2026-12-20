# SPDX-License-Identifier: BSD-2-Clause
"""Entry point of the folder urh/plugins/PlutoDirect. URH loads every plugin when it starts."""

from urh.plugins.Plugin import SDRPlugin
from urh.util.Logger import logger


class PlutoDirectPlugin(SDRPlugin):
    def __init__(self):
        super().__init__(name="PlutoDirect")  # the name of the folder
        try:
            from .register import register

            register()
        except Exception as e:  # anything but ImportError would keep URH from starting
            logger.error("Pluto-direct is not available: {}".format(e))
