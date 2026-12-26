#!/usr/bin/env python3
"""Reject stale ArkWeb assets before building the HarmonyOS application."""
import json
import os
from pathlib import Path
import re
import shlex
import sys


def check(harmony, source):
    app = json.loads((harmony / 'AppScope/app.json5').read_text(encoding='utf-8'))['app']
    name, build = app['versionName'], app['versionCode']
    if not isinstance(name, str) or not name or type(build) is not int or build < 1:
        raise ValueError('Invalid versionName or versionCode in AppScope/app.json5')
    expected = f'{name}+{build}'
    pubspec = (source / 'flutter_app/pubspec.yaml').read_text(encoding='utf-8')
    if re.findall(r'(?m)^version: (.+)$', pubspec) != [expected]:
        raise ValueError(f'flutter_app/pubspec.yaml must match AppScope/app.json5 ({expected})')

    web = harmony / 'entry/src/main/resources/rawfile/flutter_web'
    version = json.loads((web / 'version.json').read_text(encoding='utf-8'))
    if (version['version'], version['build_number']) != (name, str(build)):
        raise ValueError(f"Stale flutter_web/version.json ({version['version']}+"
                         f"{version['build_number']}). Expected {expected}")
    for filename in ('index.html', 'main.dart.js'):
        path = web / filename
        if not path.is_file() or not path.stat().st_size:
            raise ValueError(f'Missing or empty {path}')
    main_js = (web / 'main.dart.js').read_text(encoding='utf-8', errors='ignore')
    if '43.155.232.185:8888/audio/' in main_js:
        raise ValueError(
            'flutter_web/main.dart.js contains hardcoded 43.155.232.185:8888/audio/ fallback; '
            'rebuild with --dart-define=WEB_AUDIO_ROOT=/audio/'
        )
    return expected


if __name__ == '__main__':
    harmony = Path(__file__).resolve().parents[1]
    source = Path(os.environ.get('FLUTTER_SOURCE_ROOT', harmony.parent))
    try:
        version = check(harmony, source)
    except (OSError, ValueError, KeyError, TypeError) as error:
        rebuild = shlex.quote(str(harmony / 'scripts/build_flutter_web.py'))
        sys.exit(f'ERROR: {error}\nAlign the source versions, then rebuild Flutter Web with '
                 f'python3 {rebuild} or run sync_assets.sh with REBUILD_WEB=1.')
    print(f'HarmonyOS and Flutter Web versions match ({version})')
