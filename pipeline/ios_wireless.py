#!/usr/bin/env python3
"""Local, upgrade-only EnglishPod release. No installation unless --install is set.

Run on a Mac with Xcode, Flutter, an authorized Ad Hoc signing identity in
the keychain, and Homebrew libimobiledevice. The default is a read-only check.
"""
import argparse
import contextlib
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

from select_ios_device import find_devices_via_devicectl, select_device
from validate_ios_profile import BUNDLE_ID
from versioning import ROOT, load_manifest, parse_semver

APP = ROOT / 'flutter_app'


class Stop(Exception):
    pass


def require(condition, message):
    if not condition:
        raise Stop(message)


def run(label, command, *, data=b'', cwd=None, timeout=45):
    # Device outputs, profile metadata and Xcode diagnostics contain private IDs.
    try:
        proc = subprocess.run(command, input=data, capture_output=True, cwd=cwd, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        raise Stop(f'{label} unavailable or timed out') from None
    if proc.returncode:
        detail = ''
        for pattern, reason in (
            (b'does not match the bundle ID', 'profile and Bundle ID differ'),
            (b'No signing certificate', 'no matching signing identity'),
            (b'device is locked', 'unlock the phone'),
        ):
            if pattern in proc.stderr + proc.stdout:
                detail = ' - ' + reason
                break
        raise Stop(f'{label} failed (exit {proc.returncode}){detail}')
    return proc.stdout


def query_target(udid=None):
    return select_device(find_devices_via_devicectl(), udid=udid, wireless_only=True)


def device_command(target, operation, args):
    raw = run('devicectl ' + ' '.join(operation), [
        'xcrun', 'devicectl', 'device', *operation, '--device', target['core_device_id'],
        *args, '--json-output', '-', '--timeout', '110'], timeout=130)
    msg = json.loads(raw)
    require(msg['info']['outcome'] == 'success', 'Device operation was not confirmed')
    return msg['result']


def compile_reader(directory):
    tool = directory / 'ep-installed-identity'
    prefix = Path(run('Homebrew', ['brew', '--prefix']).decode().strip())
    run('Installed app reader compilation', ['xcrun', 'clang', '-Wall', '-Werror',
        '-I' + str(prefix / 'include'), '-L' + str(prefix / 'lib'),
        Path(__file__).with_name('ios_installed_identity.c'),
        '-limobiledevice-1.0', '-lplist-2.0', '-o', tool])
    return tool


def installed(target, tool):
    listing = device_command(target, ['info', 'apps'],
                             ['--bundle-id', BUNDLE_ID, '--include-default-apps'])
    apps = [x for x in listing['apps'] if x['bundleIdentifier'] == BUNDLE_ID]
    require(len(apps) == 1, 'Expected one installed original EnglishPod')
    value = plistlib.loads(run('Installed signing identity lookup', [tool],
                              data=(target['udid'] + '\n').encode()))
    require((apps[0]['version'], apps[0]['bundleVersion']) ==
            (value['version'], value['build']), 'Version readbacks disagree')
    parse_semver(value['version'])
    require(value['build'].isdigit(), 'Unrecognized installed build number')
    return value


def validate_upgrade(profile, old, udid, release, now):
    team = old['team']
    require(re.fullmatch('[A-Z0-9]{10}', team) and
            profile['TeamIdentifier'] == [team], 'Team differs from installed app')
    require(profile['CreationDate'] <= now < profile['ExpirationDate'],
            'Profile is outside its validity period')
    require('iOS' in profile['Platform'] and not profile.get('ProvisionsAllDevices')
            and udid.lower() in {d.lower() for d in profile.get('ProvisionedDevices', [])},
            'Profile does not include this iPhone for Ad Hoc installation')
    ent = profile['Entitlements']
    require(ent.get('com.apple.developer.team-identifier') == team and
            not ent.get('get-task-allow', False), 'Expected a distribution profile for this team')
    pattern = ent['application-identifier']
    prefix = pattern.partition('.')[0]
    require(prefix in profile['ApplicationIdentifierPrefix'] and
            re.fullmatch('[A-Z0-9]{10}', prefix), 'Profile App ID prefix cannot be verified')
    candidate = prefix + '.' + BUNDLE_ID
    exact = pattern == candidate
    wildcard = (pattern.count('*') == 1 and pattern.endswith('.*')
                and candidate.startswith(pattern[:-1]))
    problems = []
    if not (exact or wildcard):
        problems.append('Profile does not authorize the EnglishPod Bundle ID')
    if candidate != old['application-identifier']:
        problems.append('Standard Xcode App ID would change the installed application-identifier')
    require(not problems, ' / '.join(problems))
    require(profile.get('DeveloperCertificates') and
            re.fullmatch(r'[\da-fA-F]{8}(?:-[\da-fA-F]{4}){3}-[\da-fA-F]{12}', profile['UUID']),
            'Missing profile identity')
    require(release['build'] > int(old['build']) and
            parse_semver(release['version']) >= parse_semver(old['version']),
            'Refusing a repeated build or downgrade')


def signing_identity_available(profile):
    # security find-identity identifies certificates by their SHA-1 fingerprint.
    # This only selects an identity. Xcode and codesign verify the signatures.
    listing = run('Keychain identity lookup',
                  ['security', 'find-identity', '-v', '-p', 'codesigning'])
    identities = set(re.findall(rb'(?m)^\s*\d+\) ([A-F0-9]{40}) ', listing.upper()))
    return any(hashlib.sha1(der, usedforsecurity=False).hexdigest().upper().encode() in identities
               for der in profile['DeveloperCertificates'])


def scoped_settings(source, team, uuid):
    # A global PROVISIONING_PROFILE_SPECIFIER also signs Swift Package targets.
    block = re.compile(r'(?ms)^\t\t[A-F0-9]+ /\* Release \*/ = \{\n\t\t\tisa = XCBuildConfiguration;\n'
                       r'(?:(?!^\t\t\};).)*?^\t\t\};')
    matches = [m.group() for m in block.finditer(source)
               if 'PRODUCT_BUNDLE_IDENTIFIER = ' + BUNDLE_ID + ';' in m.group()]
    require(len(matches) == 1, 'Expected exactly one EnglishPod Release configuration')
    old = matches[0]
    require('PROVISIONING_PROFILE' not in old and 'CODE_SIGN_STYLE' not in old,
            'Review existing Release signing overrides before proceeding')
    settings = [f'DEVELOPMENT_TEAM = {team};', 'CODE_SIGN_STYLE = Manual;',
                'CODE_SIGN_IDENTITY = "Apple Distribution";',
                f'PROVISIONING_PROFILE_SPECIFIER = "{uuid}";']
    replacement, count = re.subn(r'DEVELOPMENT_TEAM = [A-Z0-9]+;',
                                  '\n\t\t\t\t'.join(settings), old)
    require(count == 1, 'Release signing configuration changed')
    return source.replace(old, replacement)


@contextlib.contextmanager
def stage_profile(directory, uuid, data):
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    dest = directory / (uuid + '.mobileprovision')
    if dest.exists():
        require(not dest.is_symlink() and dest.read_bytes() == data,
                'Refusing to replace an existing profile')
        yield
        return
    with dest.open('xb') as f:
        inode = os.fstat(f.fileno()).st_ino
        f.write(data)
    try:
        yield
    finally:
        if dest.exists():
            require(dest.lstat().st_ino == inode and dest.read_bytes() == data,
                    'Temporary profile changed, inspect manually')
            dest.unlink()


def build(work, profile, raw):
    run('Flutter release configuration', ['flutter', 'build', 'ios', '--release',
        '--no-codesign', '--config-only', '--no-pub', '--target=lib/main.dart'],
        cwd=APP, timeout=300)
    ios = work / 'ios'
    shutil.copytree(APP / 'ios', ios, symlinks=True)
    pbx = ios / 'Runner.xcodeproj/project.pbxproj'
    require(not pbx.is_symlink() and pbx.resolve().is_relative_to(ios), 'Unsafe project path')
    pbx.write_text(scoped_settings(pbx.read_text(), profile['TeamIdentifier'][0], profile['UUID']))
    folder = Path.home() / 'Library/Developer/Xcode/UserData/Provisioning Profiles'
    with stage_profile(folder, profile['UUID'], raw):
        run('Xcode signed Release', ['xcodebuild', '-project', 'Runner.xcodeproj',
            '-scheme', 'Runner', '-configuration', 'Release', '-destination',
            'generic/platform=iOS', '-derivedDataPath', work / 'Derived',
            '-skipPackageUpdates', 'build'], cwd=ios, timeout=1200)
    return work / 'Derived/Build/Products/Release-iphoneos/Runner.app'


def verify(app, work, profile, raw, old, release):
    require(app.is_dir() and not app.is_symlink(), 'Expected a built Runner.app')
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    require(info['CFBundleIdentifier'] == BUNDLE_ID and
            info['CFBundleShortVersionString'] == release['version'] and
            info['CFBundleVersion'] == str(release['build']), 'Built version or bundle differs')
    require((app / 'embedded.mobileprovision').read_bytes() == raw,
            'Unexpected embedded profile')
    run('Signature verification', ['codesign', '--verify', '--deep', '--strict', app])
    ent = plistlib.loads(run('Signature metadata', ['codesign', '-d', '--entitlements', ':-',
                           '--extract-certificates=' + str(work / 'signer'), app]))
    require(ent['application-identifier'] == old['application-identifier'] and
            ent['com.apple.developer.team-identifier'] == old['team'] and
            not ent.get('get-task-allow', False), 'Signed identity differs from installed app')
    require((work / 'signer0').read_bytes() in profile['DeveloperCertificates'],
            'Signing certificate is not authorized by the selected profile')


def push(target, tool, app, old, release):
    current = query_target(target['udid'])
    require(current['udid'] == target['udid'] and
            current['core_device_id'] == target['core_device_id'] and
            installed(current, tool) == old, 'Device or installed app changed before install')
    device_command(current, ['install', 'app'], [str(app)])
    expected = dict(old, version=release['version'], build=str(release['build']))
    require(installed(current, tool) == expected, 'Version or signing identity not confirmed after install')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--profile', required=True, type=Path)
    parser.add_argument('--install', action='store_true',
                        help='Build, verify and upgrade the existing app on the selected iPhone')
    args = parser.parse_args()
    os.umask(0o077)
    release = load_manifest()['mobile']
    data = args.profile.read_bytes()
    profile = plistlib.loads(run('Profile decode', ['security', 'cms', '-D'], data=data))
    target = query_target(os.environ.get('NATIVE_DEVICE') or None)
    with tempfile.TemporaryDirectory(prefix='ep-ios-') as folder:
        work = Path(folder)
        tool = compile_reader(work)
        old = installed(target, tool)
        print(f"Wi-Fi confirmed. Installed EnglishPod {old['version']} ({old['build']}).", flush=True)
        validate_upgrade(profile, old, target['udid'], release, dt.datetime.now(dt.timezone.utc).replace(tzinfo=None))
        require(signing_identity_available(profile), 'No authorized distribution identity in the active keychain')
        print('PASS identity, profile, device and upgrade eligibility. No installation yet.')
        if args.install:
            app = build(work, profile, data)
            verify(app, work, profile, data, old, release)
            push(target, tool, app, old, release)
            print('PASS installed version and signing identity confirmed.')


if __name__ == '__main__':
    try:
        main()
    except Stop as exc:
        sys.exit(f'BLOCKED {exc}')
    except ValueError as exc:
        if str(exc).startswith(('No eligible iPhone.', 'Multiple devices match.')):
            sys.exit(f'BLOCKED {exc}')
        sys.exit('BLOCKED Invalid response. No automatic retry.')
    except (OSError, KeyError, TypeError, AttributeError, plistlib.InvalidFileException,
            subprocess.SubprocessError):
        sys.exit('BLOCKED Device, toolchain or metadata unavailable. No automatic retry.')
