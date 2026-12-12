#!/usr/bin/env python3
"""Run the existing synthetic-WAV Flutter driver against an iOS simulator.

Run from the staged flutter_app directory. The caller owns the simulator and
finalizes response.json with the project's native_test_evidence.py as usual.
"""
import json
import os
from pathlib import Path
import plistlib
from datetime import datetime, timezone
import time
import re
import signal
import subprocess
import sys
from threading import Thread
from urllib.parse import urlsplit

TARGET = 'integration_test/native_regression_test.dart'
DRIVER = 'test_driver/native_regression.dart'
FIXTURE = '--dart-define=EP_NATIVE_SYNTHETIC_WAV=true'
APP = Path('build/ios/iphonesimulator/Runner.app')
DEVICE = os.environ['NATIVE_DEVICE']
OUT = Path(os.environ['NATIVE_REPORT_DIR']).resolve()
SIMCTL = ['xcrun', 'simctl']
URL = re.compile(r'Dart VM [Ss]ervice is listening on (https?://[^\s]+)')


def stop(proc):
    if proc.poll() is None:
        os.killpg(proc.pid, signal.SIGTERM)
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()


def run_logged(argv, filename, timeout, device=DEVICE):
    # With --use-existing-app Flutter can forward simulator-wide logging.
    # Preserve test events and diagnostics, never unrelated app or system data.
    allowed = re.compile(
        r'^(?:flutter: |VMServiceFlutterDriver: |All tests |Some tests |'
        r'Failure (?:Details|in method)|Expected:|Actual:|TestFailure|'
        r'Error[: ]|Failed to |Launching |Exception:|Could not |Warning:|'
        r'The following |When the exception |The test description |'
        r'Building |Running Xcode build|Xcode build done|✓ Built )')
    with (OUT / filename).open('w') as log:
        proc = subprocess.Popen(argv, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, start_new_session=True)
        def drain():
            for raw in proc.stdout:
                line = raw.decode('utf-8', 'replace').replace(device, '<simulator>')
                if not allowed.match(line):
                    continue
                line = re.sub(r'(?:https?|wss?)://\S+', '<redacted-url>', line)
                line = re.sub(r'--use-existing-app=\S+', '--use-existing-app=<redacted>', line)
                line = re.sub(r'\b\d{12,}\b', '<id>', line)
                print(line, end='', file=log, flush=True)
                print(line, end='', flush=True)
        reader = Thread(target=drain, daemon=True)
        reader.start()
        try:
            proc.wait(timeout=timeout)
        finally:
            stop(proc)
            reader.join(timeout=2)
        if proc.returncode:
            raise RuntimeError(f'{filename} failed (exit {proc.returncode})')


def wait_service(pid, started):
    deadline = time.monotonic() + 90
    # The simulator may emit NSLog before Flutter's log stream subscribes.
    # Read only the just-launched PID's VM line from bounded local history.
    predicate = (f'processID == {pid} AND '
                 'eventMessage CONTAINS[c] "Dart VM service is listening on"')
    while time.monotonic() < deadline:
        history = subprocess.run(
            SIMCTL + ['spawn', DEVICE, 'log', 'show', '--style', 'json', '--last', '2m',
                      '--predicate', predicate], capture_output=True, timeout=15)
        if history.returncode:
            raise RuntimeError('Simulator log history query failed')
        for row in json.loads(history.stdout):
            if row['processID'] != pid or datetime.fromisoformat(row['timestamp']) < started:
                continue
            match = URL.search(row['eventMessage'])
            if not match:
                continue
            url = match[1]
            parsed = urlsplit(url)
            if (parsed.scheme != 'http' or parsed.hostname not in {'localhost', '127.0.0.1', '::1'}
                    or not parsed.port or parsed.path in {'', '/'} or parsed.username
                    or parsed.query or parsed.fragment):
                raise RuntimeError('Unexpected simulator VM service address')
            return url
        time.sleep(1)
    raise RuntimeError('No VM service from this simulator launch within 90 seconds')


def run():
    marker = json.loads(Path('build/native-fixture.json').read_text())
    if marker != {'resourceKind': 'synthetic-wav', 'lessonCount': 1}:
        raise RuntimeError('Native WAV fixture not staged')
    devices = json.loads(subprocess.check_output(SIMCTL + ['list', 'devices', '--json']))
    if not any(d['udid'] == DEVICE and d['state'] == 'Booted'
               for key, items in devices['devices'].items()
               if key.startswith('com.apple.CoreSimulator.SimRuntime.iOS-') for d in items):
        raise RuntimeError('NATIVE_DEVICE is not a booted iOS simulator')
    if (OUT / 'response.json').exists():
        raise RuntimeError('Refusing to reuse old response.json')
    run_logged(['flutter', 'build', 'ios', '--debug', '--simulator', '--no-pub',
                FIXTURE, '--target=' + TARGET], 'simulator-build.log', 600)
    plist = plistlib.loads((APP / 'Info.plist').read_bytes())
    if plist.get('DTPlatformName') != 'iphonesimulator':
        raise RuntimeError('Not a simulator bundle')
    bundle = plist['CFBundleIdentifier']
    subprocess.run(SIMCTL + ['install', DEVICE, str(APP)], check=True)
    # Use the same paused test isolate as flutter drive. Read its actual PID
    # directly from simctl and never use a log entry that predates this launch.
    started = datetime.now(timezone.utc)
    launch = subprocess.run(SIMCTL + ['launch', '--terminate-running-process', DEVICE,
        bundle, '--enable-dart-profiling', '--start-paused', '--enable-checked-mode',
        '--verify-entry-points'], capture_output=True, text=True, timeout=60)
    if launch.returncode:
        raise RuntimeError('Test simulator launch failed')
    pid = re.fullmatch(re.escape(bundle) + r':\s*([1-9]\d*)', launch.stdout.strip())
    if not pid:
        raise RuntimeError('Missing PID in simulator launch result')
    try:
        url = wait_service(int(pid[1]), started)
        print('Current launch identified, attaching native regression driver.', flush=True)
        run_logged(['flutter', 'drive', '--no-pub', '--driver=' + DRIVER, FIXTURE,
                    '--target=' + TARGET, '-d', DEVICE, '--use-existing-app=' + url],
                   'flutter.log', 300)
    finally:
        subprocess.run(SIMCTL + ['terminate', DEVICE, bundle], capture_output=True, timeout=30)
    if not (OUT / 'response.json').is_file():
        raise RuntimeError('The existing native driver produced no response.json')


if __name__ == '__main__':
    OUT.mkdir(parents=True, exist_ok=True)
    code = 1
    try:
        run()
        code = 0
    except subprocess.TimeoutExpired:
        code = 124
        print('Simulator build or attached driver exceeded its deadline.', file=sys.stderr)
    finally:
        (OUT / 'exit-code.txt').write_text(f'{code}\n')
    sys.exit(code)
