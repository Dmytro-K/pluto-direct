# SPDX-License-Identifier: BSD-2-Clause
"""Starts URH and uses its dialogs as a user would. Run by test_urh.py.

gui_driver.py launcher|plugin ADDRESS PLAYED_FILE
"""

import sys
import time
import traceback
from pathlib import Path
from unittest import mock

import numpy as np
from PyQt6.QtCore import QTimer
from PyQt6.QtWidgets import QApplication

NAME = "Pluto-direct"


def pump(condition, seconds=15.0):
    end = time.monotonic() + seconds
    while not condition():
        assert time.monotonic() < end, "timeout"
        QApplication.processEvents()
        time.sleep(0.005)


def wait(seconds):
    end = time.monotonic() + seconds
    pump(lambda: time.monotonic() >= end)


def choose_device(dialog, address=None):
    ui = dialog.device_settings_widget.ui
    ui.cbDevice.setCurrentText(NAME)
    assert ui.cbDevice.currentText() == NAME
    if address is not None:
        ui.lineEditIP.setText(address)
    ui.spinBoxSampleRate.setValue(2e6)
    ui.spinBoxSampleRate.editingFinished.emit()
    ui.spinBoxFreq.setValue(868.3e6)
    return ui


def receive(manager, address):
    from urh.controller.dialogs.ReceiveDialog import ReceiveDialog

    dialog = ReceiveDialog(manager, testing_mode=True)
    dialog.show()
    ui = choose_device(dialog)
    assert ui.lineEditIP.text() == ""
    visible = [
        name
        for name in (
            "lineEditIP",
            "spinBoxPort",
            "comboBoxChannel",
            "comboBoxAntenna",
            "spinBoxGain",
            "spinBoxIFGain",
            "spinBoxBasebandGain",
            "checkBoxBiasTee",
            "comboBoxDeviceIdentifier",
            "spinBoxFreqCorrection",
        )
        if not getattr(ui, name).isHidden()
    ]
    assert visible == ["lineEditIP", "comboBoxChannel", "spinBoxGain"], visible
    assert (ui.spinBoxGain.minimum(), ui.spinBoxGain.maximum()) == (0, 71)
    assert ui.spinBoxSampleRate.minimum() == 65105
    ui.lineEditIP.setText(address)
    ui.checkBoxDCCorrection.setChecked(False)
    dialog.ui.btnStart.click()
    pump(lambda: dialog.device.current_index > 200000)
    dialog.ui.btnStop.click()
    n = dialog.device.current_index
    numbers = np.array(dialog.device.data[:n, 0]) // 16 + 2048
    assert (numbers == np.arange(n) % 4096).all()
    messages = dialog.ui.txtEditErrors.toPlainText()
    assert "successfully started rx mode" in messages, messages
    assert "PlutoDirect-SET_FREQUENCY to 868.3M: Success" in messages, messages
    dialog.close()


def send(manager, played):
    from urh.controller.dialogs.SendDialog import SendDialog
    from urh.signalprocessing.IQArray import IQArray

    iq = np.random.default_rng(2).integers(-32768, 32768, (200000, 2), np.int16)
    dialog = SendDialog(manager, IQArray(iq.copy()), testing_mode=True)
    dialog.show()
    ui = choose_device(dialog)  # the address is remembered
    assert ui.spinBoxGain.maximum() == 0 and ui.spinBoxGain.value() < -50
    ui.spinBoxNRepeat.setValue(2)
    dialog.ui.btnStart.click()
    pump(lambda: dialog.ui.lblCurrentRepeatValue.text() == "Sending finished")
    data = np.fromfile(played, "<i2").reshape(-1, 2)
    assert (data[:400000] == np.tile(iq, (2, 1))).all() and not data[400000:].any()
    dialog.close()


def send_continuously(manager, played):
    from urh.controller.dialogs.ContinuousSendDialog import ContinuousSendDialog
    from urh.signalprocessing.Message import Message
    from urh.signalprocessing.MessageType import MessageType
    from urh.signalprocessing.Modulator import Modulator

    modulator = Modulator("test")
    modulator.samples_per_symbol = 1000
    messages = [Message([1, 0] * 20, 1000, MessageType("test")) for _ in range(5)]
    total = 5 * (40 * 1000 + 1000)
    dialog = ContinuousSendDialog(manager, messages, [modulator], total, None, testing_mode=True)
    dialog.show()
    choose_device(dialog).spinBoxNRepeat.setValue(2)
    dialog.ui.btnStart.click()
    native = dialog.device._VirtualDevice__dev
    pump(lambda: not native.transmit_process.is_alive())
    assert native.transmit_process.exitcode == 0
    dialog.ui.btnStop.click()
    samples = len(np.fromfile(played, "<i2")) // 2
    assert 2 * total <= samples < 2 * total + 20 * 360, samples
    dialog.close()


def analyze_spectrum(manager):
    from urh.controller.dialogs.SpectrumDialogController import SpectrumDialogController

    dialog = SpectrumDialogController(manager, testing_mode=True)
    dialog.show()
    ui = choose_device(dialog)
    dialog.ui.btnStart.click()
    pump(lambda: dialog.device.current_index > 0)
    ui.spinBoxFreq.setValue(500e6)
    ui.spinBoxFreq.editingFinished.emit()
    pump(lambda: "SET_FREQUENCY to 500" in dialog.ui.txtEditErrors.toPlainText())
    assert len(dialog.device.spectrum[0]) == 32768
    dialog.ui.btnStop.click()
    dialog.close()


def sniff(manager):
    from urh.controller.dialogs.ProtocolSniffDialog import ProtocolSniffDialog

    dialog = ProtocolSniffDialog(manager, testing_mode=True)
    dialog.show()
    choose_device(dialog)
    dialog.ui.btnStart.click()
    pump(lambda: dialog.device.current_index > 0)
    dialog.ui.btnStop.click()
    dialog.close()


def never_begin_loud(window, played):
    """The TX gain of another device, or of an earlier transmission, must not be full power"""
    from urh.controller.dialogs.ContinuousSendDialog import ContinuousSendDialog
    from urh.controller.dialogs.SendDialog import SendDialog
    from urh.signalprocessing.IQArray import IQArray
    from urh.simulator.SimulatorConfiguration import SimulatorConfiguration

    manager = window.project_manager
    iq = IQArray(np.zeros((1000, 2), np.int16))

    def check(widget, gain):
        ui = widget.ui
        assert ui.cbDevice.currentText() == NAME
        assert ui.spinBoxGain.value() == gain, (conf, ui.spinBoxGain.value())
        assert ui.sliderGain.value() == gain + 89
        widget.emit_editing_finished_signals()  # as the button Start
        assert widget.device.gain == gain

    # HackRF is not enabled here, so URH takes the first device there is
    for name, stored, gain in (
        (NAME, 14, -67),
        ("HackRF", 14, -67),
        ("HackRF", 0, -67),
        (None, 0, -67),
        (NAME, 0, -67),
        (NAME, None, -67),
        (NAME, -20, -20),
    ):
        conf = {"name": name, "tx_gain": stored}
        conf = {key: value for key, value in conf.items() if value is not None}
        for key in ("name", "tx_gain"):
            manager.device_conf.pop(key, None)
        manager.device_conf.update(conf)
        dialog = SendDialog(manager, iq)
        check(dialog.device_settings_widget, gain)
        if stored == 14:
            dialog.device_settings_widget.ui.spinBoxNRepeat.setValue(1)
            dialog.ui.btnStart.click()
            pump(lambda: dialog.ui.lblCurrentRepeatValue.text() == "Sending finished")
            radio = Path(played).with_name("radio.txt").read_text()
            assert "voltage0|out|hardwaregain={}\n".format(gain) in radio, radio
        dialog.testing_mode = True  # no question when it is closed
        dialog.close()
        if stored != 14:
            continue  # the others have the same widget

        dialog = ContinuousSendDialog(manager, [], [], 1000, None)
        check(dialog.device_settings_widget, gain)
        dialog.testing_mode = True
        dialog.close()

        manager.simulator_tx_conf = conf
        with mock.patch.object(SimulatorConfiguration, "tx_needed", True):
            dialog = window.simulator_tab_controller.get_simulator_dialog()
        check(dialog.device_settings_tx_widget, gain)
        dialog.close()


def show_options(window, plugin):
    from urh.controller.dialogs.OptionsDialog import OptionsDialog

    dialog = OptionsDialog(window.plugin_manager.installed_plugins, parent=window)
    model = dialog.device_options_model
    assert NAME in [model.data(model.index(row, 0)) for row in range(model.rowCount())]
    ours = [p for p in window.plugin_manager.installed_plugins if p.name == "PlutoDirect"]
    assert len(ours) == int(plugin)
    if plugin:
        assert ours[0].description.startswith("Adds the device")
        assert ours[0].settings_frame is not None
    dialog.close()


def use(window, mode, address, played):
    result = 1
    try:
        manager = window.project_manager
        receive(manager, address)
        send(manager, played)
        show_options(window, mode == "plugin")
        if mode == "launcher":
            never_begin_loud(window, played)
            send_continuously(manager, played)
            analyze_spectrum(manager)
            sniff(manager)
        wait(0.1)
        print("all dialogs work", flush=True)
        result = 0
    except BaseException:
        traceback.print_exc()
    QApplication.exit(result)


def main():
    from urh import settings
    from urh.controller.MainController import MainController
    from urh.dev.BackendHandler import BackendHandler

    # no dialog may begin with a device that is really there
    settings.write("ram_threshold", 0.001)  # of the memory for one recording
    for name in BackendHandler.DEVICE_NAMES:
        settings.write(name.lower() + "_is_enabled", False)

    mode, address, played = sys.argv[1:]
    show = MainController.showMaximized

    def show_and_use(window):
        show(window)
        QTimer.singleShot(0, lambda: use(window, mode, address, played))

    MainController.showMaximized = show_and_use
    if mode == "launcher":
        from urh_pluto_direct.launcher import main as start
    else:
        from urh.main import main as start
    start()


if __name__ == "__main__":
    main()
