import datetime as dt
from pathlib import Path
import plistlib
import tempfile
from unittest import TestCase
from unittest.mock import patch

import ios_wireless as w


class DeploymentTests(TestCase):
    def setUp(self):
        self.now = dt.datetime(2026, 10, 1)
        self.team = 'TESTTEAM01'
        self.prefix = 'OTHERAPP01'
        self.appid = self.prefix + '.' + w.BUNDLE_ID
        self.device = dict(udid='hardware', core_device_id='core')
        self.old = {'application-identifier': self.appid, 'team': self.team,
                    'version': '1.0.42', 'build': '43'}
        self.release = {'version': '1.0.43', 'build': 44}
        self.profile = {
            'UUID': 'abcd1234-5678-9012-3456-abcdef987654',
            'TeamIdentifier': [self.team], 'ApplicationIdentifierPrefix': [self.prefix],
            'Entitlements': {'application-identifier': self.appid,
                             'com.apple.developer.team-identifier': self.team},
            'DeveloperCertificates': [b'leaf'], 'Platform': ['iOS'],
            'CreationDate': self.now, 'ExpirationDate': self.now + dt.timedelta(hours=3),
            'ProvisionedDevices': ['hardware'],
        }

    def validate(self):
        w.validate_upgrade(self.profile, self.old, 'hardware', self.release, self.now)

    def test_explicit_and_authorized_wildcard_with_legacy_prefix(self):
        self.validate()
        self.profile['Entitlements']['application-identifier'] = self.prefix + '.com.jin.*'
        self.validate()
        self.profile['Entitlements']['application-identifier'] = self.prefix + '.com.jins.*'
        with self.assertRaisesRegex(w.Stop, 'does not authorize'):
            self.validate()

    def test_all_sign_observation_has_two_independent_errors(self):
        other = self.prefix + '.another.identifier'
        self.profile['Entitlements']['application-identifier'] = other
        self.old['application-identifier'] = other
        with self.assertRaisesRegex(w.Stop, 'does not authorize.*would change'):
            self.validate()
        self.profile['Entitlements']['application-identifier'] = self.appid
        with self.assertRaisesRegex(w.Stop, '^Standard Xcode App ID would change'):
            self.validate()

    def test_rejects_missing_eligibility(self):
        for k, v in [('TeamIdentifier', ['OTHERTEAM1']), ('Platform', ['OSX']),
                     ('ApplicationIdentifierPrefix', ['BAD']), ('ProvisionedDevices', ['core']),
                     ('ExpirationDate', self.now), ('DeveloperCertificates', []),
                     ('UUID', '../other')]:
            with self.subTest(k=k), patch.dict(self.profile, {k: v}), self.assertRaises(w.Stop):
                self.validate()
        self.profile['Entitlements']['get-task-allow'] = True
        with self.assertRaises(w.Stop):
            self.validate()

    def test_no_downgrade(self):
        for k, v in [('version', '1.0.39'), ('build', 43), ('build', 42)]:
            with self.subTest(k=k), patch.dict(self.release, {k: v}), self.assertRaises(w.Stop):
                self.validate()

    def test_only_release_runner_changes(self):
        src = (w.APP / 'ios/Runner.xcodeproj/project.pbxproj').read_text()
        dest = w.scoped_settings(src, self.team, self.profile['UUID'])
        self.assertEqual(dest.count(self.profile['UUID']), 1)
        self.assertEqual(dest.count(self.team), 1)
        self.assertEqual(dest.count('PRODUCT_BUNDLE_IDENTIFIER = ' + w.BUNDLE_ID + ';'), 3)
        with self.assertRaises(w.Stop):
            w.scoped_settings(dest, self.team, self.profile['UUID'])

    def test_profile_removal_only_for_own_copy(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / 'p.mobileprovision'
            with self.assertRaises(RuntimeError):
                with w.stage_profile(Path(tmp), 'p', b'ab'):
                    self.assertEqual(dst.read_bytes(), b'ab')
                    raise RuntimeError()
            self.assertFalse(dst.exists())
            dst.write_bytes(b'existing')
            with w.stage_profile(Path(tmp), 'p', b'existing'):
                self.assertTrue(dst.exists())
            with self.assertRaises(w.Stop):
                with w.stage_profile(Path(tmp), 'p', b'replacement'):
                    self.fail('staged over an existing file')
            self.assertEqual(dst.read_bytes(), b'existing')

    def test_codesign_metadata_must_be_consistent(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            app = work / 'Runner.app'
            app.mkdir()
            (app / 'Info.plist').write_bytes(plistlib.dumps(dict(
                CFBundleIdentifier=w.BUNDLE_ID, CFBundleShortVersionString='1.0.43',
                CFBundleVersion='44')))
            (app / 'embedded.mobileprovision').write_bytes(b'profile')
            (work / 'signer0').write_bytes(b'leaf')
            ent = self.profile['Entitlements']
            with patch.object(w, 'run', return_value=plistlib.dumps(ent)):
                w.verify(app, work, self.profile, b'profile', self.old, self.release)
                (work / 'signer0').write_bytes(b'wrong')
                with self.assertRaisesRegex(w.Stop, 'certificate'):
                    w.verify(app, work, self.profile, b'profile', self.old, self.release)
            with patch.object(w, 'run', return_value=plistlib.dumps({'application-identifier':'changed'})):
                with self.assertRaisesRegex(w.Stop, 'Signed identity'):
                    w.verify(app, work, self.profile, b'profile', self.old, self.release)

    def test_target_rechecked_before_single_upgrade_and_after(self):
        after = dict(self.old, version='1.0.43', build='44')
        with patch.object(w, 'query_target', return_value=self.device) as choose, \
                patch.object(w, 'installed', side_effect=[self.old, after]), \
                patch.object(w, 'device_command') as send:
            w.push(self.device, 'reader', Path('Runner.app'), self.old, self.release)
            choose.assert_called_once_with('hardware')
            send.assert_called_once_with(self.device, ['install', 'app'], ['Runner.app'])

    def test_stale_readback_is_not_success_and_no_automatic_retry(self):
        with patch.object(w, 'query_target', return_value=self.device), \
                patch.object(w, 'installed', return_value=self.old), \
                patch.object(w, 'device_command') as send:
            with self.assertRaisesRegex(w.Stop, 'not confirmed after'):
                w.push(self.device, 'reader', Path('Runner.app'), self.old, self.release)
            self.assertEqual(send.call_count, 1)

    def test_changed_device_no_install(self):
        with patch.object(w, 'query_target', return_value=dict(self.device, core_device_id='new')), \
                patch.object(w, 'device_command') as send:
            with self.assertRaises(w.Stop):
                w.push(self.device, 'reader', Path('Runner.app'), self.old, self.release)
            send.assert_not_called()

    def test_active_keychain_must_contain_profile_certificate(self):
        import hashlib
        fingerprint = hashlib.sha1(b'leaf', usedforsecurity=False).hexdigest().upper()
        with patch.object(w, 'run', return_value=f'  1) {fingerprint} "Signing"'.encode()):
            self.assertTrue(w.signing_identity_available(self.profile))
            self.profile['DeveloperCertificates'] = [b'different cert']
            self.assertFalse(w.signing_identity_available(self.profile))

    def test_check_only_does_not_build_or_install(self):
        self.profile['CreationDate'] = dt.datetime(2020, 1, 1)
        self.profile['ExpirationDate'] = dt.datetime(2099, 1, 1)
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / 'test.mobileprovision'
            p.write_bytes(b'fixture')
            with patch.object(w.sys, 'argv', ['ios_wireless.py', '--profile', str(p)]), \
                    patch.object(w, 'compile_reader'), patch.object(w, 'load_manifest', return_value={'mobile':self.release}), \
                    patch.object(w, 'run', return_value=plistlib.dumps(self.profile)), \
                    patch.object(w, 'signing_identity_available', return_value=True), \
                    patch.object(w, 'query_target', return_value=self.device), \
                    patch.object(w, 'installed', return_value=self.old), \
                    patch.object(w, 'build') as build, patch.object(w, 'push') as push, \
                    patch.object(w.os, 'umask'):
                w.main()
                build.assert_not_called()
                push.assert_not_called()
                w.sys.argv.append('--install')
                self.old['application-identifier'] = self.prefix + '.other'
                with self.assertRaisesRegex(w.Stop, 'would change'):
                    w.main()
                build.assert_not_called()
                push.assert_not_called()
