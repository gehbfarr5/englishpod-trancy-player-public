#!/usr/bin/env bash
# Runs automated integration regression tests against a connected physical iPhone.
# Enforces strict sandbox isolation and bounds execution.
set -euo pipefail

cd "$(dirname "$0")/../../flutter_app"
test -s build/native-fixture.json

export NATIVE_REPORT_DIR="${NATIVE_REPORT_DIR:-$(pwd)/../native-evidence}"
mkdir -p "$NATIVE_REPORT_DIR"
log="$NATIVE_REPORT_DIR/flutter-device.log"
: > "$log"

if [ -z "${NATIVE_DEVICE:-}" ]; then
  echo "ERROR: NATIVE_DEVICE environment variable is not set." | tee -a "$log"
  exit 1
fi

echo "=== Running iOS Physical Device Regression ===" | tee -a "$log"

# Remove the target identifier from Flutter output before logging or upload.
redact_device_id() {
  python3 -u -c '
import os, re, sys
target = re.escape(os.environ["NATIVE_DEVICE"])
core_uuid = r"[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}"
device = re.compile(f"{target}|{core_uuid}", re.I)
for line in sys.stdin:
    sys.stdout.write(device.sub("[device]", line))
'
}

set +e
python3 - <<'PY' 2>&1 | redact_device_id | tee -a "$log"
import os
import signal
import subprocess
import sys

device_id = os.environ['NATIVE_DEVICE']

# Run Flutter integration test with dedicated native regression driver
process = subprocess.Popen([
    'flutter', 'drive', '--no-pub',
    '--dart-define=EP_NATIVE_SYNTHETIC_WAV=true',
    '--driver=test_driver/native_regression.dart',
    '--target=integration_test/native_regression_test.dart',
    '-d', device_id,
], start_new_session=True)

try:
    result = process.wait(timeout=1200) # 20 minute limit
except subprocess.TimeoutExpired:
    print('Device test command exceeded 20 minutes timeout; marking failed.', flush=True)
    os.killpg(process.pid, signal.SIGTERM)
    try:
        process.wait(timeout=20)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait()
    result = 124

sys.exit(result)
PY
result=$?
set -e

printf '%s\n' "$result" > "$NATIVE_REPORT_DIR/exit-code.txt"
echo "=== iOS Physical Device Regression finished with exit code: $result ===" | tee -a "$log"
exit "$result"
