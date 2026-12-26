"""Offline fixtures. Never enumerate real devices in unit tests."""
import io
import json
import os
import subprocess
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import select_ios_device as selector


# Synthetic identifiers have the distinct shapes reported by devicectl.
UDID = "00000000-" + "A" * 16
CORE_ID = "11111111-2222-3333-4444-555555555555"


def record():
    return {
        "identifier": CORE_ID,
        "properties": {
            "hardware": {"udid": UDID, "platform": "iOS", "deviceType": "iPhone",
                         "reality": "physical", "marketingName": "iPhone 17"},
            "connection": {"transportType": "localNetwork", "state": "disconnected",
                           "pairingState": "paired"},
            "state": {"developerModeStatus": {"enabled": {}}, "name": "Private iPhone name"},
            "software": {"osVersionNumber": {"stringValue": "27.2.1"}},
        },
    }


def raw(*devices):
    return json.dumps({"result": {"devices": devices}})


class DeviceSelectionTests(unittest.TestCase):
    def setUp(self):
        runner = patch.object(selector, "run_command")
        self.command = runner.start()
        self.addCleanup(runner.stop)

    def discover(self, *devices):
        self.command.return_value = raw(*devices)
        return selector.find_devices_via_devicectl()

    def test_wireless_idle_tunnel_is_candidate_not_proof_of_reachability(self):
        target = selector.select_device(self.discover(record()), wireless_only=True)
        self.assertEqual(target["udid"], UDID)
        self.assertEqual(target["core_device_id"], CORE_ID)
        self.assertEqual(target["transport"], "localNetwork")
        self.assertEqual(target["os_version"], "27.2.1")
        self.assertTrue(target["is_paired"] and target["developer_mode"])

    def test_legacy_properties_use_hardware_id_and_connection_pairing(self):
        props = record()["properties"]
        old = {
            "identifier": CORE_ID, "hardwareProperties": props["hardware"],
            "connectionProperties": {"transportType": "wired", "pairingState": "paired"},
            "deviceProperties": {"developerModeStatus": "enabled", "osVersionNumber": "18.5"},
        }
        devices = self.discover(old)
        self.assertEqual(selector.select_device(devices)["udid"], UDID)
        with self.assertRaises(ValueError):
            selector.select_device(devices, wireless_only=True)
        old["connectionProperties"]["pairingState"] = "unpaired"
        old["deviceProperties"]["pairingState"] = "paired"
        self.assertEqual(self.discover(old), [])

    def test_ineligible_or_synthetic_records_do_not_fall_back_to_flutter(self):
        for section, key, value in [
            ("hardware", "udid", CORE_ID), ("hardware", "udid", None),
            ("hardware", "deviceType", "iPad"), ("hardware", "platform", "macOS"),
            ("hardware", "reality", "simulated"), ("connection", "transportType", "sameMachine"),
            ("connection", "transportType", None), ("connection", "pairingState", "unpaired"),
            ("connection", "state", "unavailable"), ("state", "developerModeStatus", "disabled"),
            ("state", "developerModeStatus", {"disabled": {}}),
            ("state", "developerModeStatus", {"enabled": False}),
        ]:
            with self.subTest(section=section, key=key):
                device = record()
                device["properties"][section][key] = value
                self.assertEqual(self.discover(device), [])
        self.command.reset_mock()
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            selector.main()
        self.command.assert_called_once()

    def test_two_phones_need_an_exact_target(self):
        other = record()
        other["identifier"] = "22222222-2222-3333-4444-555555555555"
        other["properties"]["hardware"]["udid"] = "B" * 40
        devices = self.discover(other, record())
        with self.assertRaises(ValueError):
            selector.select_device(devices)
        with self.assertRaises(ValueError):
            selector.select_device(devices, udid=CORE_ID)
        self.assertEqual(selector.select_device(devices, udid=UDID)["core_device_id"], CORE_ID)

    def test_only_hardware_id_goes_to_ci_no_personal_names_in_logs(self):
        self.command.return_value = raw(record())
        logs = io.StringIO()
        with TemporaryDirectory() as tmp, patch.dict(os.environ, {}, clear=True):
            with redirect_stdout(logs), redirect_stderr(logs):
                selector.main()
                env = Path(tmp) / "env"
                os.environ["GITHUB_ENV"] = str(env)
                selector.main()
            self.assertEqual(env.read_text(), f"NATIVE_DEVICE={UDID}\nNATIVE_RUNTIME=iPhone 17 (iOS 27.2.1)\n")
        for value in (UDID, CORE_ID, "Private iPhone name"):
            self.assertNotIn(value, logs.getvalue())

    def test_legacy_flutter_does_not_promote_macs_or_emulators_to_phones(self):
        phone = {"id": UDID, "targetPlatform": "ios", "name": "Private iPhone name",
                 "emulator": False, "isSupported": True}
        self.command.return_value = json.dumps([
            dict(phone, targetPlatform="darwin-arm64"), dict(phone, emulator=True),
            dict(phone, isSupported=False), dict(phone, id=CORE_ID), phone,
        ])
        devices = selector.find_devices_via_flutter()
        self.assertEqual([d["udid"] for d in devices], [UDID])
        self.assertIsNone(devices[0]["core_device_id"])
        self.assertIsNone(devices[0]["is_paired"])
        with self.assertRaises(ValueError):
            selector.select_device(devices, wireless_only=True)


class RegressionLoggingTests(unittest.TestCase):
    def test_mocked_flutter_receives_udid_without_leaking_ids_to_ci(self):
        script = Path(__file__).resolve().parents[1] / ".github/scripts/run-ios-device-regression.sh"
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            runner = root / ".github/scripts" / script.name
            runner.parent.mkdir(parents=True)
            runner.write_bytes(script.read_bytes())
            fixture = root / "flutter_app/build/native-fixture.json"
            fixture.parent.mkdir(parents=True)
            fixture.write_text("{}")
            flutter = root / "flutter"
            flutter.write_text(
                "#!/bin/bash\n"
                'test "${!#}" = "$NATIVE_DEVICE" || exit 22\n'
                'echo "device_$NATIVE_DEVICE"\n'
                f'echo "{CORE_ID}" >&2\n'
                'exit "$TEST_RESULT"\n'
            )
            flutter.chmod(0o700)
            report = root / "reports"
            for code in (0, 17):
                env = dict(os.environ, PATH=f"{root}:{os.environ['PATH']}",
                           NATIVE_DEVICE=UDID, NATIVE_REPORT_DIR=str(report), TEST_RESULT=str(code))
                run = subprocess.run(["bash", str(runner)], capture_output=True, text=True, env=env)
                self.assertEqual(run.returncode, code)
                self.assertEqual((report / "exit-code.txt").read_text().strip(), str(code))
                for log in [run.stdout + run.stderr, (report / "flutter-device.log").read_text()]:
                    self.assertNotIn(UDID, log)
                    self.assertNotIn(CORE_ID, log)
                    self.assertEqual(log.count("[device]"), 2)


if __name__ == "__main__":
    unittest.main()
