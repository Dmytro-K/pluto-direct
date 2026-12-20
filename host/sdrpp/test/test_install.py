# SPDX-License-Identifier: BSD-2-Clause
"""Tests of install.py with a made-up SDR++ directory."""
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import install  # noqa: E402

CONFIG = {
    "frequency": 100000000.0,
    "theme": "D\u00fcster",
    "modules": ["/elsewhere/other_source.so"],
    "moduleInstances": {
        "File Source": {"enabled": True, "module": "file_source"},
        "Radio": "radio",
    },
}


class InstallTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.dir = Path(directory.name)
        self.root = self.dir / "root"
        self.root.mkdir()
        self.config = self.root / "config.json"
        self.config.write_text(json.dumps(CONFIG), encoding="utf-8")
        self.module = self.dir / "pluto_direct_source.so"
        self.module.write_bytes(b"first")
        self.platform("linux")
        self.running([])

    def platform(self, name):
        patch = mock.patch.object(install.sys, "platform", name)
        patch.start()
        self.addCleanup(patch.stop)

    def running(self, pids):
        patch = mock.patch.object(install, "running_sdrpp", lambda: pids)
        patch.start()
        self.addCleanup(patch.stop)

    def read(self):
        return json.loads(self.config.read_text(encoding="utf-8"))

    def backups(self):
        return sorted(self.root.glob("config.json.*.bak"))

    def test_linux(self):
        install.install(self.module, root=self.root)
        target = self.root / "modules/pluto_direct_source.so"
        self.assertEqual(target.read_bytes(), b"first")
        config = self.read()
        self.assertEqual(config["modules"], CONFIG["modules"] + [str(target)])
        self.assertEqual(config["moduleInstances"], {
            **CONFIG["moduleInstances"],
            "pluto-direct Source": {"module": "pluto_direct_source", "enabled": True}})
        self.assertEqual(config["theme"], CONFIG["theme"])
        self.assertEqual([json.loads(b.read_text()) for b in self.backups()], [CONFIG])

        # an update replaces the module and leaves the configuration alone
        self.module.write_bytes(b"second")
        install.install(self.module, root=self.root)
        self.assertEqual(target.read_bytes(), b"second")
        self.assertEqual(self.read(), config)
        self.assertEqual(len(self.backups()), 1)

    def test_windows(self):
        self.platform("win32")
        module = self.module.rename(self.dir / "pluto_direct_source.dll")
        with self.assertRaisesRegex(install.InstallError, "--sdrpp"):
            install.install(module)
        with self.assertRaisesRegex(install.InstallError, "no sdrpp.exe"):
            install.install(module, self.root)
        (self.root / "sdrpp.exe").write_bytes(b"")
        install.install(module, self.root)
        self.assertTrue((self.root / "modules/pluto_direct_source.dll").is_file())
        self.assertEqual(self.read()["modules"], CONFIG["modules"])
        self.assertIn("pluto-direct Source", self.read()["moduleInstances"])

    def test_plugins_directory(self):
        install.install(self.module, root=self.root, plugins=self.dir / "plugins")
        self.assertTrue((self.dir / "plugins/pluto_direct_source.so").is_file())
        self.assertEqual(self.read()["modules"], CONFIG["modules"])

    def set_up_plugins(self, directory, **config):
        config = {**CONFIG, "modulesDirectory": str(directory), **config}
        self.config.write_text(json.dumps(config), encoding="utf-8")

    def test_copy_in_the_directory_of_sdrpp(self):
        """SDR++ would load that one and refuse the new one"""
        plugins = self.dir / "plugins"
        self.set_up_plugins(plugins)
        install.install(self.module, root=self.root, plugins=plugins)
        self.assertEqual(self.read()["modules"], CONFIG["modules"])
        for backup in self.backups():
            backup.unlink()
        self.module.write_bytes(b"second")
        copy = plugins / self.module.name
        self.refused(str(copy))
        self.refused(str(copy), plugins=self.dir / "another")
        self.assertEqual(copy.read_bytes(), b"first")
        copy.unlink()
        install.install(self.module, root=self.root)
        target = self.root / "modules" / self.module.name
        self.assertEqual(self.read()["modules"], CONFIG["modules"] + [str(target)])

        # the other way round: no path to the unused copy is left
        install.install(self.module, root=self.root, plugins=plugins)
        self.assertEqual(copy.read_bytes(), b"second")
        self.assertEqual(self.read()["modules"], CONFIG["modules"])

    def test_directory_that_sdrpp_does_not_load(self):
        self.set_up_plugins(self.dir / "plugins")
        install.install(self.module, root=self.root, plugins=self.dir / "another")
        target = self.dir / "another" / self.module.name
        self.assertEqual(self.read()["modules"], CONFIG["modules"] + [str(target)])

    def test_relative_directory_of_sdrpp(self):
        """It depends on where SDR++ is started, so nothing is known about it"""
        for directory in ("./modules", "../Plugins", "."):
            self.set_up_plugins(directory)
            install.install(self.module, root=self.root)
            target = self.root / "modules" / self.module.name
            self.assertEqual(self.read()["modules"], CONFIG["modules"] + [str(target)])
            install.install(self.module, root=self.root, plugins=self.dir / "plugins")
            self.assertEqual(self.read()["modules"], CONFIG["modules"] + [str(target)])

    def test_instance_of_the_user_is_kept(self):
        for value in ("pluto_direct_source", {"module": "pluto_direct_source", "enabled": False}):
            config = {**CONFIG, "moduleInstances": {"My radio": value}}
            self.config.write_text(json.dumps(config))
            install.install(self.module, root=self.root)
            self.assertEqual(self.read()["moduleInstances"], {"My radio": value})

    def refused(self, pattern, **arguments):
        before = self.config.read_bytes() if self.config.exists() else None
        with self.assertRaisesRegex(install.InstallError, pattern):
            install.install(arguments.pop("module", self.module), root=self.root, **arguments)
        self.assertEqual(self.config.read_bytes() if self.config.exists() else None, before)
        self.assertFalse((self.root / "modules").exists())
        self.assertEqual(self.backups(), [])

    def test_refused_while_running(self):
        self.running([4711])
        self.refused("4711")
        install.install(self.module, root=self.root, force=True)

    def test_unknown_whether_running(self):
        self.running(None)
        self.assertIn("has to be closed", install.install(self.module, root=self.root)[0])

    def test_refused_without_configuration(self):
        self.config.unlink()
        self.refused("start SDR\\+\\+ once")

    def test_refused_with_bad_configuration(self):
        for text in ("{", "[]", '{"moduleInstances": []}', '{"modules": 3}'):
            self.config.write_text(text)
            self.refused("config.json")

    def test_refused_without_module(self):
        self.refused("not the built module", module=self.dir / "pluto_direct_source.dll")
        self.refused("not the built module", module=self.config)


class RunningTest(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "linux", "Linux only")
    def test_process_is_found(self):
        with tempfile.TemporaryDirectory() as directory:
            program = shutil.copy(shutil.which("sleep"), Path(directory) / "sdrpp")
            with subprocess.Popen([program, "60"]) as process:
                try:
                    self.assertIn(process.pid, install.running_sdrpp())
                finally:
                    process.kill()
        self.assertNotIn(process.pid, install.running_sdrpp())

    def test_windows_list(self):
        for text, pids in (('"sdrpp.exe","4711","Console","1","99,000 K"\n', [4711]),
                           ("INFO: No tasks are running which match the criteria.\n", [])):
            with mock.patch.object(install.sys, "platform", "win32"), \
                    mock.patch.object(install.subprocess, "run") as run:
                run.return_value.stdout = text
                self.assertEqual(install.running_sdrpp(), pids)


if __name__ == "__main__":
    unittest.main()
