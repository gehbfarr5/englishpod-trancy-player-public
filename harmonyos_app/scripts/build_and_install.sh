#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
python3 "${SCRIPT_DIR}/check_flutter_web.py"

DMG_PATH="${HOME}/Downloads/devecostudio-mac-arm-26.0.1.290/deveco-studio-26.0.1.290-aarch64.dmg"
DEVECO_APP="/Volumes/DevEco-Studio/DevEco-Studio.app"
if [ -d "/Applications/DevEco-Studio.app" ]; then
  DEVECO_APP="/Applications/DevEco-Studio.app"
elif [ ! -d "${DEVECO_APP}" ] && [ -f "${DMG_PATH}" ]; then
  echo "Mounting DevEco Studio DMG..."
  hdiutil attach "${DMG_PATH}" -nobrowse -readonly >/dev/null
fi

if [ ! -d "${DEVECO_APP}/Contents" ]; then
  echo "ERROR: DevEco-Studio.app not found." >&2
  exit 1
fi

export DEVECO_HOME="${DEVECO_APP}/Contents"
export PATH="${DEVECO_HOME}/tools/node/bin:${DEVECO_HOME}/tools/ohpm/bin:${DEVECO_HOME}/tools/hvigor/bin:${DEVECO_HOME}/jbr/Contents/Home/bin:${PATH}"
export JAVA_HOME="${DEVECO_HOME}/jbr/Contents/Home"
export DEVECO_SDK_HOME="${DEVECO_HOME}/sdk"

cd "${APP_DIR}"
hvigorw assembleHap --mode module -p product=default -p buildMode=debug --no-daemon

UNSIGNED_HAP="${APP_DIR}/entry/build/default/outputs/default/entry-default-unsigned.hap"
if [ ! -f "${UNSIGNED_HAP}" ]; then
  echo "ERROR: Built HAP not found at ${UNSIGNED_HAP}" >&2
  exit 1
fi

if [ "${SKIP_INSTALL:-0}" = "1" ]; then
  echo "SKIP_INSTALL=1 set. Built ${UNSIGNED_HAP}"
  exit 0
fi

HAPSIGN_BIN="${HAPSIGN_BIN:-${HOME}/Library/Application Support/HapSign/cli/v0.2.0-rc.2/external-toolchain/HapSign-CLI-ExternalToolchain/hapsign-cli}"
if [ ! -x "${HAPSIGN_BIN}" ]; then
  echo "ERROR: hapsign-cli not found at ${HAPSIGN_BIN}" >&2
  exit 1
fi

HDC_BIN="${HDC_BIN:-$(command -v hdc || echo "${DEVECO_HOME}/sdk/default/openharmony/toolchains/hdc")}"
SERIAL="${HDC_SERIAL:-}"
if [ -z "${SERIAL}" ]; then
  SERIAL="$("${HDC_BIN}" list targets 2>/dev/null | grep -v '\[Empty\]' | grep -v '^$' | head -n 1 | tr -d '\r' || true)"
fi
if [ -z "${SERIAL}" ]; then
  echo "ERROR: No connected HarmonyOS device found. Run 'hdc tconn <ip:port>' or pass HDC_SERIAL=<serial>." >&2
  exit 1
fi

OUT_HAP="${HOME}/Library/Application Support/HapSign/signed_haps/EnglishPod-v1.0.2-b3-sync-com.jin.englishpod-unsigned_signed.hap"

"${HAPSIGN_BIN}" deploy \
  --hap "${UNSIGNED_HAP}" \
  --bundle-name "com.jin.englishpod" \
  --serial "${SERIAL}" \
  --output "${OUT_HAP}" \
  --overwrite-output \
  --json

echo "SUCCESS: com.jin.englishpod HAP built, signed via hapsign-cli, and installed to ${SERIAL}."
