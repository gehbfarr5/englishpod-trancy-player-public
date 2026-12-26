#!/usr/bin/env python3
"""Select one physical iPhone without printing personal names or device IDs."""
import json
import os
import re
import subprocess
import sys


# Current and legacy hardware IDs. A simulator or CoreDevice UUID is neither.
HARDWARE_ID = re.compile(r"(?:[0-9a-f]{8}-[0-9a-f]{16}|[0-9a-f]{40})", re.I)


def run_command(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.PIPE, timeout=30)


def find_devices_via_devicectl():
    """Return paired developer iPhone candidates. Discovery alone can't prove reachability."""
    raw = run_command("xcrun", "devicectl", "list", "devices", "--json-output", "-")
    devices = []
    for item in json.loads(raw)["result"]["devices"]:
        # Xcode 27 deprecated the three top-level *Properties dictionaries.
        props = item.get("properties") or {}
        hardware = props.get("hardware") or item.get("hardwareProperties") or {}
        connection = props.get("connection") or item.get("connectionProperties") or {}
        state = props.get("state") or item.get("deviceProperties") or {}
        software = props.get("software") or item.get("deviceProperties") or {}
        udid = hardware.get("udid")
        core_id = item.get("identifier")
        transport = connection.get("transportType")
        # Xcode 27 emits a tagged enum ({"enabled": {}}) in properties.state.
        mode = state.get("developerModeStatus")
        if isinstance(mode, dict):
            mode = "enabled" if set(mode) == {"enabled"} and (
                mode["enabled"] is True or isinstance(mode["enabled"], dict)
            ) else None
        # An idle Wi-Fi device can report "disconnected" until the first
        # device request. Reject cached devices without a supported transport.
        if (hardware.get("platform") != "iOS"
                or hardware.get("deviceType") != "iPhone"
                or hardware.get("reality", "physical") != "physical"
                or transport not in ("wired", "localNetwork")
                or connection.get("state", connection.get("tunnelState")) == "unavailable"
                or connection.get("pairingState") != "paired"
                or mode != "enabled"
                or not isinstance(udid, str) or not HARDWARE_ID.fullmatch(udid)
                or not isinstance(core_id, str) or not core_id or core_id == udid):
            continue
        version = software.get("osVersionNumber")
        if isinstance(version, dict):
            version = version.get("stringValue")
        devices.append({
            "udid": udid, "core_device_id": core_id, "transport": transport,
            "name": hardware.get("marketingName") or "iPhone",
            "os_version": version or "", "is_paired": True, "developer_mode": True,
        })
    return devices


def find_devices_via_flutter():
    """Legacy CLI regression fallback. Flutter doesn't attest CoreDevice properties."""
    devices = []
    for item in json.loads(run_command("flutter", "devices", "--machine")):
        udid = item.get("id")
        if (item.get("targetPlatform") != "ios" or item.get("emulator") is not False
                or not item.get("isSupported") or not isinstance(udid, str)
                or not HARDWARE_ID.fullmatch(udid)):
            continue
        devices.append({
            "udid": udid, "core_device_id": None, "transport": None,
            "name": "iOS device", "os_version": "",
            "is_paired": None, "developer_mode": None,
        })
    return devices


def select_device(devices, *, udid=None, wireless_only=False):
    """Require a unique match. Use udid for profiles/Flutter and core_device_id for Xcode."""
    matches = [d for d in devices
               if (udid is None or d["udid"] == udid)
               and (not wireless_only or d["transport"] == "localNetwork")]
    if not matches:
        raise ValueError("No eligible iPhone. Check USB/Wi-Fi, pairing and Developer Mode.")
    if len(matches) != 1:
        raise ValueError("Multiple devices match. Specify the hardware UDID via NATIVE_DEVICE.")
    return matches[0]


def main():
    try:
        try:
            devices = find_devices_via_devicectl()
        except (FileNotFoundError, subprocess.CalledProcessError):
            # Do not revive devices rejected by a successful devicectl query.
            print("devicectl unavailable. Checking Flutter regression targets.", file=sys.stderr)
            devices = find_devices_via_flutter()
        target = select_device(devices, udid=os.environ.get("NATIVE_DEVICE") or None)
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError, KeyError, TypeError, AttributeError):
        sys.exit("ERROR: Cannot read the iOS device inventory.")
    except ValueError as error:
        sys.exit(f"ERROR: {error}")

    model = target["name"]
    version = target["os_version"]
    runtime = f"{model} (iOS {version})" if version else model
    print(f"Selected physical device: {runtime}")
    if github_env := os.environ.get("GITHUB_ENV"):
        with open(github_env, "a", encoding="utf-8") as stream:
            stream.write(f"NATIVE_DEVICE={target['udid']}\nNATIVE_RUNTIME={runtime}\n")


if __name__ == "__main__":
    main()
