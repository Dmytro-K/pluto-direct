# SPDX-License-Identifier: BSD-2-Clause
"""Makes the device known to URH, which has no interface for that: some methods are replaced.

Needed only in the process of URH itself, see device.py.
"""

import inspect

from PyQt6.QtCore import QObject

from urh import settings
from urh.dev import config
from urh.dev.BackendHandler import BackendContainer, BackendHandler, Backends
from urh.dev.VirtualDevice import Mode, VirtualDevice

NAME = "Pluto-direct"  # must not begin with the name of another device, such as PlutoSDR
KEY = NAME.lower()
ADDRESS_KEY = "pluto-direct_ip"  # in the settings of URH
DEVICE_ATTRIBUTE = "_VirtualDevice__dev"
DEFAULT_TX_GAIN = -60  # dB, where urh_cli has no --gain

# The AD9361 runs at 520833 to 61440000 samples per second, the FPGA divides by up to 8. URH
# couples rate and bandwidth, so both need the same range; the library limits the bandwidth.
RATES = config.dev_range(start=65105, stop=61440000, step=1)
CONFIG = {
    "center_freq": config.dev_range(start=70 * 10**6, stop=6 * 10**9, step=1),
    "sample_rate": RATES,
    "bandwidth": RATES,
    "rx_rf_gain": list(range(0, 72)),
    "tx_rf_gain": list(range(-89, 1)),
    "rx_channel": ["RX1", "RX2"],
    "tx_channel": ["TX1", "TX2"],
    "ip": "",  # only shows the field
}


def register():
    if NAME in BackendHandler.DEVICE_NAMES:
        return
    if DEVICE_ATTRIBUTE not in VirtualDevice.__init__.__code__.co_names:
        raise RuntimeError("this version of URH is not supported")
    config.DEVICE_CONFIG[NAME] = CONFIG
    BackendHandler.DEVICE_NAMES = tuple(BackendHandler.DEVICE_NAMES) + (NAME,)
    _extend_backends()
    _extend_virtual_device()
    _extend_settings_widget()


def _extend_backends():
    original = BackendHandler.get_backends

    def get_backends(self):
        original(self)
        self.device_backends[KEY] = BackendContainer(KEY, {Backends.native}, True, True)

    BackendHandler.get_backends = get_backends


def _extend_virtual_device():
    original = VirtualDevice.__init__
    signature = inspect.signature(original)

    def __init__(self, *args, **kwargs):
        bound = signature.bind(self, *args, **kwargs)
        bound.apply_defaults()
        given = bound.arguments
        if str(given["name"]).lower() != KEY:
            original(self, *args, **kwargs)
            return

        from .device import PlutoDirect

        def value(name, default):
            return default if given[name] is None else given[name]

        # what the original does for a native device
        QObject.__init__(self, given["parent"])
        self.name = given["name"]
        self.mode = given["mode"]
        self.backend_handler = given["backend_handler"]
        self.backend = Backends.native
        self._VirtualDevice__data_timestamp = 0
        sending, spectrum = self.mode == Mode.send, self.mode == Mode.spectrum
        device = PlutoDirect(
            center_freq=value("freq", config.DEFAULT_FREQUENCY),
            sample_rate=value("sample_rate", config.DEFAULT_SAMPLE_RATE),
            bandwidth=value("bandwidth", config.DEFAULT_BANDWIDTH),
            gain=value("gain", DEFAULT_TX_GAIN if sending else config.DEFAULT_GAIN),
            resume_on_full_receive_buffer=spectrum or given["resume_on_full_receive_buffer"],
        )
        # not given["device_ip"]: there the dialogs have a fixed address for other devices
        device.device_ip = settings.read(ADDRESS_KEY, "", str)
        device.is_in_spectrum_mode = spectrum
        if sending:
            device.init_send_parameters(given["samples_to_send"], given["sending_repeats"])
        setattr(self, DEVICE_ATTRIBUTE, device)

    VirtualDevice.__init__ = __init__


def _extend_settings_widget():
    """Remember the address, and never begin with full power."""
    from urh.controller.widgets.DeviceSettingsWidget import DeviceSettingsWidget

    load = DeviceSettingsWidget.bootstrap
    show = DeviceSettingsWidget.set_device_ui_items_visibility
    edited = DeviceSettingsWidget.on_line_edit_ip_editing_finished

    def bootstrap(self, conf_dict, enforce_default=False):
        # URH keeps one TX gain for all devices. Those of the others begin at 0, which is full
        # power here. Without a gain URH takes its default, a low one.
        if self.is_tx and conf_dict.get("tx_gain", -1) >= 0:
            # the name may be that of a device which is not there: then the selection stays
            name, devices = conf_dict.get("name", ""), self.ui.cbDevice
            if NAME == (name if devices.findText(name) >= 0 else devices.currentText()):
                conf_dict = {k: v for k, v in conf_dict.items() if k != "tx_gain"}
        load(self, conf_dict, enforce_default)

    def set_device_ui_items_visibility(self, device_name, overwrite_settings=True):
        # URH begins with 127.0.0.1 in every new dialog
        show(self, device_name, overwrite_settings=overwrite_settings)
        if device_name == NAME:
            self.ui.lineEditIP.setText(settings.read(ADDRESS_KEY, "", str))

    def on_line_edit_ip_editing_finished(self):
        edited(self)
        if self.device is not None and self.device.name == NAME:
            settings.write(ADDRESS_KEY, self.ui.lineEditIP.text())

    DeviceSettingsWidget.bootstrap = bootstrap
    DeviceSettingsWidget.set_device_ui_items_visibility = set_device_ui_items_visibility
    DeviceSettingsWidget.on_line_edit_ip_editing_finished = on_line_edit_ip_editing_finished
