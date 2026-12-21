import datetime as dt
import json
from pathlib import Path
import plistlib
import tempfile
from unittest import TestCase
from unittest.mock import patch
import zipfile

import ios_zsign_wireless as zw


class ZsignWirelessTests(TestCase):
    def setUp(self):
        self.now = dt.datetime(2026, 12, 21, 15, 0, 0)
        self.team = "TESTTEAM01"
        self.prefix = "TESTTEAM01"
        self.standard_appid = f"{self.prefix}.{zw.BUNDLE_ID}"
        self.alt_appid = f"{self.prefix}.com.vendor.explicit"
        self.release = {"version": "1.0.43", "build": 44}
        self.udid = "00008140-0011223344556677"
        self.base_ent = {
            "application-identifier": self.standard_appid,
            "com.apple.developer.team-identifier": self.team,
            "keychain-access-groups": [f"{self.prefix}.*"],
            "com.apple.security.application-groups": ["group.example"],
        }
        self.profile = {
            "UUID": "abcd1234-5678-9012-3456-abcdef987654",
            "Name": "Vendor Profile",
            "TeamIdentifier": [self.team],
            "ApplicationIdentifierPrefix": [self.prefix],
            "Entitlements": dict(self.base_ent),
            "DeveloperCertificates": [b"leaf-der"],
            "Platform": ["iOS"],
            "CreationDate": self.now - dt.timedelta(days=1),
            "ExpirationDate": self.now + dt.timedelta(days=300),
            "ProvisionedDevices": [self.udid],
        }
        self.installed = {
            "application-identifier": self.standard_appid,
            "team": self.team,
            "version": "1.0.42",
            "build": "43",
            "Entitlements": dict(self.base_ent),
        }

    def test_compatibility_standard(self):
        res = zw.assess_compatibility(
            self.profile, self.installed, self.udid, self.release, self.now, signed_entitlements=self.base_ent
        )
        self.assertEqual(res["status"], zw.COMPAT_STANDARD)
        self.assertTrue(res["can_upgrade_in_place"])
        self.assertFalse(res["requires_explicit_exception"])

    def test_compatibility_explicit_exception_matches_installed(self):
        alt_ent = dict(self.base_ent, **{"application-identifier": self.alt_appid})
        self.profile["Entitlements"] = dict(alt_ent)
        self.installed["application-identifier"] = self.alt_appid
        self.installed["Entitlements"] = dict(alt_ent)
        res = zw.assess_compatibility(
            self.profile, self.installed, self.udid, self.release, self.now, signed_entitlements=alt_ent
        )
        self.assertEqual(res["status"], zw.COMPAT_EXPLICIT_EXCEPTION)
        self.assertTrue(res["can_upgrade_in_place"])
        self.assertTrue(res["requires_explicit_exception"])

    def test_compatibility_blocks_cert_rotation_changes(self):
        # Changing team or full application-identifier must force CERT_ROTATION_REQUIRED.
        new_ent = dict(self.base_ent, **{"application-identifier": "NEWTEAM999." + zw.BUNDLE_ID})
        new_ent["com.apple.developer.team-identifier"] = "NEWTEAM999"
        self.profile["TeamIdentifier"] = ["NEWTEAM999"]
        self.profile["ApplicationIdentifierPrefix"] = ["NEWTEAM999"]
        self.profile["Entitlements"] = new_ent
        res = zw.assess_compatibility(
            self.profile, self.installed, self.udid, self.release, self.now, signed_entitlements=new_ent
        )
        self.assertEqual(res["status"], zw.COMPAT_CERT_ROTATION)
        self.assertFalse(res["can_upgrade_in_place"])
        self.assertTrue(res["rotation_required"])
        joined = " ".join(res["reasons"])
        self.assertIn("TeamIdentifier", joined)
        self.assertIn("application-identifier", joined)

    def test_compatibility_blocks_keychain_group_drift_and_unregistered_device(self):
        drifted = dict(self.base_ent, **{"keychain-access-groups": ["OTHER.*"]})
        self.profile["Entitlements"] = drifted
        self.profile["ProvisionedDevices"] = ["00008140-ffffffffffffffff"]
        res = zw.assess_compatibility(
            self.profile, self.installed, self.udid, self.release, self.now, signed_entitlements=drifted
        )
        self.assertEqual(res["status"], zw.COMPAT_CERT_ROTATION)
        joined = " ".join(res["reasons"])
        self.assertIn("keychain-access-groups", joined)
        self.assertIn("not registered", joined)

    def test_compatibility_repeat_build_is_blocked_prereq_not_cert_rotation(self):
        self.installed["version"] = "1.0.43"
        self.installed["build"] = "44"
        res = zw.assess_compatibility(
            self.profile, self.installed, self.udid, self.release, self.now, signed_entitlements=self.base_ent
        )
        self.assertEqual(res["status"], zw.COMPAT_BLOCKED_PREREQ)
        self.assertFalse(res["rotation_required"])
        self.assertFalse(res["can_upgrade_in_place"])

    def test_repair_ipa_permissions_restores_exec_mode_and_rejects_unexpected_extra(self):
        with tempfile.TemporaryDirectory() as tmp:
            td = Path(tmp)
            unsigned = td / "unsigned.ipa"
            raw_signed = td / "raw.ipa"
            repaired = td / "repaired.ipa"

            with zipfile.ZipFile(unsigned, "w") as z:
                exe_info = zipfile.ZipInfo("Payload/Runner.app/Runner")
                exe_info.create_system = 3
                exe_info.external_attr = 0o100755 << 16
                z.writestr(exe_info, b"unsigned-bin")

                plist_info = zipfile.ZipInfo("Payload/Runner.app/Info.plist")
                plist_info.create_system = 3
                plist_info.external_attr = 0o100644 << 16
                z.writestr(plist_info, b"plist-data")

            with zipfile.ZipFile(raw_signed, "w") as z:
                # Simulate zsign stripping external_attr to 0
                for name, data in (
                    ("Payload/Runner.app/Runner", b"signed-bin"),
                    ("Payload/Runner.app/Info.plist", b"plist-data"),
                    ("Payload/Runner.app/embedded.mobileprovision", b"prof"),
                    ("Payload/Runner.app/_CodeSignature/CodeResources", b"cr"),
                ):
                    zi = zipfile.ZipInfo(name)
                    zi.external_attr = 0
                    z.writestr(zi, data)

            count = zw.repair_ipa_permissions(unsigned, raw_signed, repaired)
            self.assertEqual(count, 4)
            with zipfile.ZipFile(repaired) as z:
                self.assertEqual(z.getinfo("Payload/Runner.app/Runner").external_attr >> 16, 0o100755)
                self.assertEqual(z.getinfo("Payload/Runner.app/Info.plist").external_attr >> 16, 0o100644)
                self.assertEqual(z.getinfo("Payload/Runner.app/embedded.mobileprovision").external_attr >> 16, 0o100644)
                self.assertEqual(z.read("Payload/Runner.app/Runner"), b"signed-bin")

            # Unexpected extra file added by signer must be rejected
            bad_signed = td / "bad.ipa"
            with zipfile.ZipFile(bad_signed, "w") as z:
                z.writestr("Payload/Runner.app/injected.dylib", b"nope")
            with self.assertRaisesRegex(zw.Stop, "Unexpected extra file"):
                zw.repair_ipa_permissions(unsigned, bad_signed, td / "bad-out.ipa")

    def test_progress_backup_excludes_sync_secrets_and_roundtrips(self):
        raw_prefs = {
            "flutter.ep_study_progress_v1": json.dumps({"0001": {"completed": True}}),
            "flutter.ep_last_lesson_id": "0028",
            "flutter.user_theme_preference": "dark",
            "flutter.ep_sync_state_v1": json.dumps(
                {"groupId": "secret-group", "deviceToken": "secret-token", "dirtyLessons": {}, "dirtyLastOpened": None}
            ),
            "flutter.ep_sync_last_pairing_code_v1": "ABCD1234",
        }
        summary = zw.summarize_preferences_dict(raw_prefs)
        self.assertEqual(summary["lesson_count"], 1)
        self.assertTrue(summary["has_last_lesson"])
        self.assertEqual(summary["sync_summary"], {"dirty_lessons": 0, "dirty_last_opened": False, "linked": True})
        self.assertEqual(
            set(summary["safe_snapshot"]),
            {"flutter.ep_study_progress_v1", "flutter.ep_last_lesson_id", "flutter.user_theme_preference"},
        )

        with tempfile.TemporaryDirectory() as tmp:
            bak = zw.write_progress_backup(summary["safe_snapshot"], self.installed, backup_dir=Path(tmp))
            loaded = zw.load_progress_backup(bak)
            self.assertEqual(loaded["keys"], summary["safe_snapshot"])
            self.assertNotIn("flutter.ep_sync_state_v1", loaded["keys"])
            self.assertNotIn("flutter.ep_sync_last_pairing_code_v1", loaded["keys"])

    def test_restore_refuses_running_app_and_existing_progress_without_force(self):
        with tempfile.TemporaryDirectory() as tmp:
            bak = zw.write_progress_backup(
                {"flutter.ep_study_progress_v1": json.dumps({"0001": {"completed": True}})},
                self.installed,
                backup_dir=Path(tmp),
            )
            target = {"udid": self.udid, "core_device_id": "core-uuid"}

            with patch.object(zw, "is_app_running", return_value=True):
                with self.assertRaisesRegex(zw.Stop, "Close EnglishPod"):
                    zw.restore_progress_to_device(target, bak)

            existing = zw.summarize_preferences_dict(
                {"flutter.ep_study_progress_v1": json.dumps({"0002": {"completed": True}})}
            )
            with patch.object(zw, "is_app_running", return_value=False), patch.object(
                zw, "read_device_preferences", return_value=existing
            ):
                with self.assertRaisesRegex(zw.Stop, "already has local learning progress"):
                    zw.restore_progress_to_device(target, bak, force_overwrite=False)

    def test_redaction_and_nested_devicectl_error_extraction(self):
        sample_json = json.dumps(
            {
                "error": {
                    "domain": "com.apple.dt.CoreDeviceError",
                    "code": 10002,
                    "userInfo": {
                        "NSLocalizedDescription": {"string": "Failed on 00008140-0011223344556677"},
                        "NSUnderlyingError": {
                            "error": {
                                "domain": "FBSOpenApplicationErrorDomain",
                                "code": 7,
                                "userInfo": {
                                    "NSLocalizedFailureReason": {
                                        "string": "Locked for TESTTEAM01.com.jin.englishpod.trancyplayer"
                                    }
                                },
                            }
                        },
                    },
                }
            }
        )
        summary = zw.extract_devicectl_error(sample_json, "", extra_secrets=[self.udid, self.team])
        self.assertIn("CoreDeviceError:10002", summary)
        self.assertIn("FBSOpenApplicationErrorDomain:7", summary)
        self.assertNotIn(self.udid, summary)
        self.assertNotIn(self.team, summary)
