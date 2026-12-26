#!/usr/bin/env python3
"""Mac-side zsign + devicectl signing, Wi-Fi in-place upgrade, cert-rotation check & progress recovery.

Security & safety guarantees:
- Sets umask(0o077) and disables core dumps.
- Never accepts plaintext certificate passwords via CLI arguments.
- Passes decrypted private keys to zsign ONLY via an unnamed pipe (/dev/fd/0).
- Never uninstalls apps, never clears data, never auto-retries a failed install,
  and never logs device UDIDs, CoreDevice UUIDs, Team IDs, full App IDs, or sync tokens.
"""
import argparse
import copy
import datetime as dt
import getpass
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import resource
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import zipfile

from ios_wireless import Stop, compile_reader, device_command, query_target, require, run
from package_unsigned_ipa import package as package_unsigned_ipa
from validate_ios_profile import BUNDLE_ID
from versioning import ROOT, load_manifest, parse_semver

APP = ROOT / "flutter_app"
DEFAULT_SIGNING_DIR = Path.home() / "Library/Application Support/EnglishPod/Signing/current"
DEFAULT_BACKUP_DIR = Path.home() / "Library/Application Support/EnglishPod/ProgressBackups"
PREFS_SUBDIR = "Library/Preferences"
PREFS_FILENAME = BUNDLE_ID + ".plist"

SAFE_BACKUP_KEYS = (
    "flutter.ep_study_progress_v1",
    "flutter.ep_last_lesson_id",
    "flutter.user_theme_preference",
)
ALLOWED_UNSIGNED_MODES = (0o100644, 0o100600, 0o100700, 0o100755)
ALLOWED_ZSIGN_EXTRA_SUFFIXES = ("/_CodeSignature/CodeResources", "/embedded.mobileprovision")
EXPECTED_FRAMEWORKS = {"App.framework", "Flutter.framework", "objective_c.framework"}

COMPAT_STANDARD = "IN_PLACE_STANDARD"
COMPAT_EXPLICIT_EXCEPTION = "IN_PLACE_EXPLICIT_EXCEPTION"
COMPAT_CERT_ROTATION = "CERT_ROTATION_REQUIRED"
COMPAT_BLOCKED_PREREQ = "BLOCKED_PREREQUISITE"


def file_sha256(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def redact_sensitive_text(text: str, extra_secrets=()) -> str:
    out = text or ""
    for secret in extra_secrets:
        if secret and len(secret) >= 6:
            out = out.replace(secret, "<redacted>")
            out = out.replace(secret.lower(), "<redacted>")
            out = out.replace(secret.upper(), "<redacted>")
    out = re.sub(
        r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}",
        "<uuid>",
        out,
    )
    out = re.sub(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}", "<udid>", out)
    out = re.sub(r"\b[A-Z0-9]{10}\.[A-Za-z0-9._*-]+\b", "<app-id>", out)
    return out


def extract_devicectl_error(raw_stdout: str, raw_stderr: str, extra_secrets=()) -> str:
    parts = []
    try:
        doc = json.loads(raw_stdout)
        err = doc.get("error")
        if isinstance(err, dict):
            _collect_error_chain(err, parts, extra_secrets, depth=0)
    except Exception:
        if raw_stderr:
            parts.append("stderr=" + redact_sensitive_text(raw_stderr[:600], extra_secrets))
    return " | ".join(parts) if parts else "unstructured devicectl error"


def _collect_error_chain(err: dict, parts: list, extra_secrets, depth: int):
    if depth > 4:
        return
    domain = err.get("domain")
    code = err.get("code")
    ui = err.get("userInfo") or {}
    desc = ui.get("NSLocalizedDescription")
    if isinstance(desc, dict):
        desc = desc.get("string")
    reason = ui.get("NSLocalizedFailureReason")
    if isinstance(reason, dict):
        reason = reason.get("string")
    prefix = "error" if depth == 0 else f"underlying[{depth}]"
    entry = f"{prefix}={domain}:{code}"
    if desc:
        entry += " " + redact_sensitive_text(str(desc), extra_secrets)
    if reason:
        entry += " (" + redact_sensitive_text(str(reason), extra_secrets) + ")"
    parts.append(entry)
    nested = ui.get("NSUnderlyingError")
    if isinstance(nested, dict) and isinstance(nested.get("error"), dict):
        _collect_error_chain(nested["error"], parts, extra_secrets, depth + 1)
    for child in (err.get("underlyingErrors") or [])[:3]:
        if isinstance(child, dict):
            _collect_error_chain(child, parts, extra_secrets, depth + 1)


def decode_and_verify_profile(raw_profile: bytes) -> dict:
    """Decode provisioning profile and verify CMS signature chain against Apple system roots."""
    require(bool(raw_profile) and len(raw_profile) < 2_000_000, "Invalid provisioning profile size")
    decoded = run("Profile CMS decode", ["/usr/bin/security", "cms", "-D"], data=raw_profile)
    roots = run(
        "Export Apple system root certificates",
        ["/usr/bin/security", "find-certificate", "-a", "-p", "/System/Library/Keychains/SystemRootCertificates.keychain"],
    )
    with tempfile.TemporaryDirectory(prefix="ep-cms-") as tmp:
        td = Path(tmp)
        pfile = td / "profile.mobileprovision"
        rfile = td / "system-roots.pem"
        ofile = td / "verified.plist"
        pfile.write_bytes(raw_profile)
        rfile.write_bytes(roots)
        verified = subprocess.run(
            ["openssl", "cms", "-verify", "-inform", "DER", "-in", str(pfile), "-CAfile", str(rfile), "-out", str(ofile)],
            capture_output=True,
            timeout=15,
        )
        require(verified.returncode == 0 and ofile.is_file(), "Provisioning profile CMS signature verification failed")
        require(ofile.read_bytes() == decoded, "Provisioning profile CMS verified content mismatch")
    profile = plistlib.loads(decoded)
    require(isinstance(profile, dict) and "Entitlements" in profile, "Malformed provisioning profile")
    return profile


def read_p12_password(args) -> bytes:
    """Obtain PKCS#12 passphrase safely without accepting CLI plaintext arguments."""
    if getattr(args, "password_fd", None) is not None:
        fd = args.password_fd
        require(fd >= 0, "Invalid --password-fd")
        with os.fdopen(os.dup(fd), "rb") as stream:
            pw = stream.read().rstrip(b"\r\n")
        require(bool(pw), "Empty passphrase from --password-fd")
        return pw
    if getattr(args, "password_keychain_service", None):
        proc = subprocess.run(
            ["/usr/bin/security", "find-generic-password", "-s", args.password_keychain_service, "-w"],
            capture_output=True,
            timeout=15,
        )
        require(proc.returncode == 0 and bool(proc.stdout.strip()), "Keychain passphrase lookup failed")
        return proc.stdout.rstrip(b"\r\n")
    env_pw = os.environ.get("EP_P12_PASSWORD")
    if env_pw:
        return env_pw.encode("utf-8")
    require(sys.stdin.isatty(), "Provide PKCS#12 passphrase via --password-fd, --password-keychain-service, EP_P12_PASSWORD, or TTY prompt")
    entered = getpass.getpass("PKCS#12 passphrase: ").encode("utf-8")
    require(bool(entered), "Empty PKCS#12 passphrase")
    return entered


def load_and_verify_p12(p12_bytes: bytes, password: bytes, profile: dict, now: dt.datetime | None = None):
    """Parse encrypted PKCS#12 in memory, prove key/cert match, validity, EKU, and profile membership."""
    try:
        from cryptography import x509
        from cryptography.hazmat.primitives import hashes, serialization
        from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa
        from cryptography.hazmat.primitives.serialization import pkcs12
    except ImportError as exc:
        raise Stop("Python cryptography package is required for in-memory PKCS#12 parsing") from exc

    now_utc = now or dt.datetime.now(dt.timezone.utc)
    if now_utc.tzinfo is None:
        now_utc = now_utc.replace(tzinfo=dt.timezone.utc)

    try:
        key, leaf, _chain = pkcs12.load_key_and_certificates(p12_bytes, password)
    except Exception:
        raise Stop("Failed to decrypt PKCS#12 with provided passphrase") from None

    require(key is not None and leaf is not None, "PKCS#12 missing private key or leaf certificate")
    leaf_der = leaf.public_bytes(serialization.Encoding.DER)
    require(
        leaf_der in profile.get("DeveloperCertificates", []),
        "Signing certificate is not listed in the provisioning profile",
    )
    require(
        leaf.not_valid_before_utc <= now_utc < leaf.not_valid_after_utc,
        "Signing certificate is outside its validity period",
    )
    try:
        eku = leaf.extensions.get_extension_for_class(x509.ExtendedKeyUsage).value
    except x509.ExtensionNotFound:
        raise Stop("Signing certificate missing ExtendedKeyUsage") from None
    require(x509.oid.ExtendedKeyUsageOID.CODE_SIGNING in eku, "Certificate lacks CODE_SIGNING usage")

    challenge = b"EnglishPod-key-proof-" + os.urandom(32)
    if isinstance(key, rsa.RSAPrivateKey):
        sig = key.sign(challenge, padding.PKCS1v15(), hashes.SHA256())
        leaf.public_key().verify(sig, challenge, padding.PKCS1v15(), hashes.SHA256())
    elif isinstance(key, ec.EllipticCurvePrivateKey):
        sig = key.sign(challenge, ec.ECDSA(hashes.SHA256()))
        leaf.public_key().verify(sig, challenge, ec.ECDSA(hashes.SHA256()))
    else:
        raise Stop("Unsupported private key algorithm")

    key_pem = key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    )
    cert_pem = leaf.public_bytes(serialization.Encoding.PEM)
    return key_pem, cert_pem, leaf.not_valid_after_utc


def repair_ipa_permissions(unsigned_ipa: Path, raw_signed_ipa: Path, repaired_ipa: Path) -> int:
    """Restore Unix file modes stripped by zsign while verifying byte-identical entry contents."""
    with zipfile.ZipFile(unsigned_ipa) as src_zip, zipfile.ZipFile(raw_signed_ipa) as z_zip, zipfile.ZipFile(
        repaired_ipa, "x"
    ) as out_zip:
        origin = {info.filename: info for info in src_zip.infolist()}
        names = z_zip.namelist()
        require(len(names) == len(set(names)), "Duplicate entries in zsign output archive")
        for entry in z_zip.infolist():
            require(
                ".." not in Path(entry.filename).parts and not entry.filename.startswith("/"),
                "Unsafe path in zsign output archive",
            )
            cloned = copy.copy(entry)
            cloned.create_system = 3  # Unix
            if cloned.is_dir():
                mode = 0o040755
            elif cloned.filename in origin:
                mode = origin[cloned.filename].external_attr >> 16
                require(mode in ALLOWED_UNSIGNED_MODES, "Unexpected Unix file mode in unsigned IPA")
            else:
                require(
                    cloned.filename.endswith(ALLOWED_ZSIGN_EXTRA_SUFFIXES),
                    "Unexpected extra file added by zsign",
                )
                mode = 0o100644
            cloned.external_attr = (mode << 16) | (16 if cloned.is_dir() else 0)
            out_zip.writestr(cloned, z_zip.read(entry))

    with zipfile.ZipFile(repaired_ipa) as fixed, zipfile.ZipFile(raw_signed_ipa) as orig:
        require(fixed.testzip() is None, "Repaired IPA CRC check failed")
        require(
            fixed.namelist() == orig.namelist()
            and all(fixed.read(name) == orig.read(name) for name in orig.namelist()),
            "Repaired IPA entry contents differ from zsign output",
        )
        return len(fixed.namelist())


def safe_unpack_ipa(ipa_path: Path, dest_dir: Path) -> Path:
    require(ipa_path.is_file() and not ipa_path.is_symlink(), "Expected regular IPA file")
    with zipfile.ZipFile(ipa_path) as archive:
        infos = archive.infolist()
        require(len(set(archive.namelist())) == len(infos), "Duplicate entries in IPA")
        require(sum(i.file_size for i in infos) < 800_000_000, "IPA uncompressed size exceeds safety limit")
        for info in infos:
            require(
                ".." not in Path(info.filename).parts
                and not info.filename.startswith("/")
                and not stat.S_ISLNK(info.external_attr >> 16),
                "Unsafe archive member in IPA",
            )
        require(archive.testzip() is None, "IPA CRC verification failed")
    run("Unpack IPA", ["ditto", "-x", "-k", str(ipa_path), str(dest_dir)], timeout=120)
    app = dest_dir / "Payload/Runner.app"
    require(app.is_dir() and list(dest_dir.rglob("*.app")) == [app], "Expected single Payload/Runner.app")
    require(not list(dest_dir.rglob("*.appex")), "Unexpected app extensions in IPA")
    require(not any(p.is_symlink() for p in dest_dir.rglob("*")), "Unexpected symlink in unpacked IPA")
    frameworks = {p.name for p in app.rglob("*.framework")}
    require(frameworks == EXPECTED_FRAMEWORKS, "Unexpected framework set in Runner.app")
    return app


def verify_signed_app_bundle(
    app: Path,
    work_dir: Path,
    profile: dict,
    raw_profile: bytes,
    expected_release: dict | None = None,
    unsigned_ipa: Path | None = None,
    baseline_ipa: Path | None = None,
) -> dict:
    """Run strict Apple codesign, entitlement, slot, resource, and optional baseline DR checks."""
    work_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    require((app / "embedded.mobileprovision").read_bytes() == raw_profile, "Embedded profile mismatch")

    info = plistlib.loads((app / "Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == BUNDLE_ID, "Signed Info.plist Bundle ID mismatch")
    if expected_release is not None:
        require(
            info.get("CFBundleShortVersionString") == expected_release["version"]
            and str(info.get("CFBundleVersion")) == str(expected_release["build"]),
            "Signed version/build does not match release manifest",
        )

    # Check non-signing resources unchanged if unsigned source IPA provided.
    if unsigned_ipa is not None:
        with zipfile.ZipFile(unsigned_ipa) as src_zip:
            src_names = {
                i.filename.removeprefix("Payload/Runner.app/")
                for i in src_zip.infolist()
                if not i.is_dir()
            }
            code_dirs = [app] + sorted((app / "Frameworks").glob("*.framework"))
            exec_rels = {
                str((d / plistlib.loads((d / "Info.plist").read_bytes())["CFBundleExecutable"]).relative_to(app))
                for d in code_dirs
            }

            def keep(rel: str) -> bool:
                return rel not in exec_rels and "_CodeSignature" not in Path(rel).parts and rel != "embedded.mobileprovision"

            actual_files = {
                str(p.relative_to(app))
                for p in app.rglob("*")
                if p.is_file() and keep(str(p.relative_to(app)))
            }
            expected_files = {name for name in src_names if keep(name)}
            require(actual_files == expected_files, "Non-signing resource file set changed after signing")
            changed = [
                rel for rel in actual_files if src_zip.read("Payload/Runner.app/" + rel) != (app / rel).read_bytes()
            ]
            require(not changed, "Non-signing resource file contents changed after signing")

    # Verify Runner.app and every nested framework strictly.
    components = [app] + sorted((app / "Frameworks").glob("*.framework"))
    main_entitlements = None
    for comp in components:
        cinfo = plistlib.loads((comp / "Info.plist").read_bytes())
        exe = comp / cinfo["CFBundleExecutable"]
        require(exe.parent == comp and exe.is_file(), "Component executable missing")
        if comp == app:
            require(os.access(exe, os.X_OK), "Main executable missing Unix execute permission")
        archs = run("Inspect archs", ["lipo", "-archs", str(exe)]).decode().split()
        require("arm64" in archs, "Component missing arm64 architecture")

        run(f"codesign strict ({comp.name})", ["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(comp)])

        cert_prefix = work_dir / f"cert-{comp.name}-"
        meta = subprocess.run(
            ["codesign", "-dvvvvvv", "--entitlements", ":-", f"--extract-certificates={cert_prefix}", str(comp)],
            capture_output=True,
            timeout=30,
        )
        require(meta.returncode == 0, f"Failed to read signature metadata for {comp.name}")
        stderr_text = meta.stderr.decode("utf-8", errors="replace")
        fields = dict(line.split("=", 1) for line in stderr_text.splitlines() if "=" in line)
        require(fields.get("Identifier") == cinfo.get("CFBundleIdentifier"), f"CodeDirectory ID mismatch on {comp.name}")
        require(fields.get("TeamIdentifier") == profile["TeamIdentifier"][0], f"Team mismatch on {comp.name}")
        leaf_path = Path(str(cert_prefix) + "0")
        require(leaf_path.read_bytes() in profile["DeveloperCertificates"], f"Unauthorized signer cert on {comp.name}")

        ent = plistlib.loads(meta.stdout) if meta.stdout else {}
        if comp == app:
            # Verify XML (-5) and DER (-7) entitlement slots are non-zero.
            slot_m5 = re.search(r"(?m)^\s*-5=([0-9a-fA-F]+)$", stderr_text)
            slot_m7 = re.search(r"(?m)^\s*-7=([0-9a-fA-F]+)$", stderr_text)
            require(
                slot_m5 is not None and any(ch != "0" for ch in slot_m5.group(1)),
                "Missing or zero XML entitlement slot (-5)",
            )
            require(
                slot_m7 is not None and any(ch != "0" for ch in slot_m7.group(1)),
                "Missing or zero DER entitlement slot (-7)",
            )
            require(not ent.get("get-task-allow", False), "Signed app unexpectedly has get-task-allow=True")
            require(ent == profile["Entitlements"], "Signed entitlements differ from provisioning profile")
            main_entitlements = ent
        else:
            require(not ent, f"Unexpected entitlements on framework {comp.name}")

    # Optional cross-version Designated Requirement check against baseline IPA.
    if baseline_ipa is not None:
        base_dir = work_dir / "baseline"
        base_app = safe_unpack_ipa(baseline_ipa, base_dir)
        for comp in components:
            target_base = base_app if comp == app else base_app / "Frameworks" / comp.name
            dr_proc = subprocess.run(["codesign", "-d", "-r-", str(target_base)], capture_output=True, timeout=15)
            require(dr_proc.returncode == 0, f"Cannot read baseline designated requirement for {comp.name}")
            req_line = next(
                (
                    line.partition(" => ")[2]
                    for line in (dr_proc.stdout + dr_proc.stderr).decode("utf-8", errors="replace").splitlines()
                    if line.startswith("designated => ")
                ),
                None,
            )
            require(bool(req_line), f"Missing baseline designated requirement for {comp.name}")
            sat = subprocess.run(
                ["codesign", "--verify", "--strict", "-R", "=" + req_line, str(comp)],
                capture_output=True,
                timeout=30,
            )
            require(sat.returncode == 0, f"New {comp.name} does not satisfy baseline designated requirement")

    return {
        "version": info["CFBundleShortVersionString"],
        "build": str(info["CFBundleVersion"]),
        "entitlements": main_entitlements,
    }


def read_installed_with_entitlements(target: dict, tool: Path) -> dict:
    """Dual readback via devicectl and libimobiledevice (--entitlements)."""
    listing = device_command(
        target,
        ["info", "apps"],
        ["--bundle-id", BUNDLE_ID, "--include-default-apps"],
    )
    apps = [x for x in listing.get("apps", []) if x.get("bundleIdentifier") == BUNDLE_ID]
    require(len(apps) == 1, "Expected exactly one installed original EnglishPod")
    raw = run(
        "Installed signing identity lookup",
        [str(tool), "--entitlements"],
        data=(target["udid"] + "\n").encode("utf-8"),
    )
    value = plistlib.loads(raw)
    require(
        (apps[0].get("version"), apps[0].get("bundleVersion")) == (value.get("version"), value.get("build")),
        "devicectl and libimobiledevice version readbacks disagree",
    )
    parse_semver(value["version"])
    require(str(value["build"]).isdigit(), "Unrecognized installed build number")
    require(isinstance(value.get("Entitlements"), dict), "Missing installed entitlements dictionary")
    value["containerAccessible"] = bool(apps[0].get("containerAccessible"))
    return value


def assess_compatibility(
    profile: dict,
    installed: dict,
    udid: str,
    target_release: dict,
    now_naive_utc: dt.datetime,
    signed_entitlements: dict | None = None,
) -> dict:
    """Classify upgrade eligibility into IN_PLACE_STANDARD, IN_PLACE_EXPLICIT_EXCEPTION, or CERT_ROTATION_REQUIRED."""
    reasons = []
    rotation_triggers = []

    team_installed = installed.get("team", "")
    profile_teams = profile.get("TeamIdentifier") or []
    if not re.fullmatch(r"[A-Z0-9]{10}", team_installed) or profile_teams != [team_installed]:
        rotation_triggers.append("TeamIdentifier differs from installed app")

    if not (profile["CreationDate"] <= now_naive_utc < profile["ExpirationDate"]):
        reasons.append("Provisioning profile is outside its validity period")

    if "iOS" not in (profile.get("Platform") or []):
        reasons.append("Provisioning profile platform does not include iOS")
    if profile.get("ProvisionsAllDevices"):
        reasons.append("Enterprise ProvisionsAllDevices profile is not allowed")

    provisioned = {d.lower() for d in (profile.get("ProvisionedDevices") or [])}
    if udid.lower() not in provisioned:
        reasons.append("Current iPhone UDID is not registered in the provisioning profile")

    prof_ent = profile.get("Entitlements") or {}
    if prof_ent.get("get-task-allow", False):
        reasons.append("Debug profile (get-task-allow=True) cannot replace distribution app")
    if prof_ent.get("com.apple.developer.team-identifier") != team_installed:
        rotation_triggers.append("Profile com.apple.developer.team-identifier differs from installed app")

    pattern = prof_ent.get("application-identifier", "")
    prefix = pattern.partition(".")[0]
    if prefix not in (profile.get("ApplicationIdentifierPrefix") or []) or not re.fullmatch(r"[A-Z0-9]{10}", prefix):
        reasons.append("Provisioning profile App ID prefix cannot be verified")

    if not (
        profile.get("DeveloperCertificates")
        and re.fullmatch(r"[\da-fA-F]{8}(?:-[\da-fA-F]{4}){3}-[\da-fA-F]{12}", str(profile.get("UUID", "")))
    ):
        reasons.append("Provisioning profile missing DeveloperCertificates or valid UUID")

    if not (
        int(target_release["build"]) > int(installed["build"])
        and parse_semver(target_release["version"]) >= parse_semver(installed["version"])
    ):
        reasons.append("Target version/build is not newer than installed app (refusing repeat or downgrade)")

    installed_app_id = installed.get("application-identifier", "")
    installed_ent = installed.get("Entitlements") or {}

    candidate_standard = f"{prefix}.{BUNDLE_ID}"
    exact_bundle = pattern == candidate_standard
    wildcard_bundle = (
        pattern.count("*") == 1 and pattern.endswith(".*") and candidate_standard.startswith(pattern[:-1])
    )
    bundle_authorized_standard = exact_bundle or wildcard_bundle

    # Effective application-identifier that zsign / Xcode will embed:
    effective_ent = signed_entitlements if signed_entitlements is not None else prof_ent
    effective_app_id = effective_ent.get("application-identifier", "")
    if effective_app_id != installed_app_id:
        rotation_triggers.append("Full application-identifier differs from installed app")

    if effective_ent.get("keychain-access-groups") != installed_ent.get("keychain-access-groups"):
        rotation_triggers.append("keychain-access-groups differs from installed app")

    if effective_ent.get("com.apple.security.application-groups") != installed_ent.get(
        "com.apple.security.application-groups"
    ):
        rotation_triggers.append("application-groups differs from installed app")

    if signed_entitlements is not None and signed_entitlements != installed_ent:
        added = len(set(signed_entitlements) - set(installed_ent))
        missing = len(set(installed_ent) - set(signed_entitlements))
        changed = sum(
            1 for k in (signed_entitlements.keys() & installed_ent.keys()) if signed_entitlements[k] != installed_ent[k]
        )
        reasons.append(f"Signed entitlements differ from installed app (added={added}, missing={missing}, changed={changed})")

    all_issues = rotation_triggers + reasons
    if all_issues:
        return {
            "status": COMPAT_CERT_ROTATION if rotation_triggers else COMPAT_BLOCKED_PREREQ,
            "can_upgrade_in_place": False,
            "requires_explicit_exception": False,
            "rotation_required": bool(rotation_triggers),
            "reasons": all_issues,
        }

    if bundle_authorized_standard and candidate_standard == installed_app_id:
        return {
            "status": COMPAT_STANDARD,
            "can_upgrade_in_place": True,
            "requires_explicit_exception": False,
            "rotation_required": False,
            "reasons": [],
        }

    return {
        "status": COMPAT_EXPLICIT_EXCEPTION,
        "can_upgrade_in_place": True,
        "requires_explicit_exception": True,
        "rotation_required": False,
        "reasons": [
            "Profile explicit App ID suffix differs from project CFBundleIdentifier, "
            "but full application-identifier, TeamIdentifier, keychain groups, and entitlements match installed app"
        ],
    }


def _container_cmd(target: dict, op: list[str], extra_args: list[str], timeout: int = 30) -> dict:
    raw = run(
        "devicectl " + " ".join(op),
        [
            "xcrun",
            "devicectl",
            "device",
            *op,
            "--device",
            target["core_device_id"],
            "--domain-type",
            "appDataContainer",
            "--domain-identifier",
            BUNDLE_ID,
            *extra_args,
            "--json-output",
            "-",
            "--timeout",
            str(max(15, timeout - 5)),
        ],
        timeout=timeout,
    )
    doc = json.loads(raw)
    require(doc.get("info", {}).get("outcome") == "success", "Device container operation was not confirmed")
    return doc.get("result") or {}


def read_device_preferences(target: dict) -> dict:
    """Read EnglishPod preferences plist from iPhone into memory without logging secrets."""
    listing = _container_cmd(target, ["info", "files"], ["--subdirectory", PREFS_SUBDIR, "--no-recurse"])
    files = listing.get("files") or []
    matches = [
        f
        for f in files
        if not (f.get("resources") or {}).get("isDirectory")
        and not (f.get("resources") or {}).get("isSymbolicLink")
        and (f.get("resources") or {}).get("isReadable")
        and f.get("name") == PREFS_FILENAME
    ]
    if not matches:
        return {
            "exists": False,
            "size": 0,
            "keys": [],
            "canon_hash": None,
            "raw_hash": None,
            "safe_snapshot": {},
            "sync_summary": None,
            "contents": {},
        }
    require(len(matches) == 1, "Ambiguous preferences file match")
    size = (matches[0].get("metadata") or {}).get("size", 0)
    require(0 < size < 10_000_000, "Unexpected preferences file size")

    with tempfile.TemporaryDirectory(prefix="ep-prefs-") as tmp:
        dest = Path(tmp) / "prefs.plist"
        _container_cmd(
            target,
            ["copy", "from"],
            ["--source", f"{PREFS_SUBDIR}/{PREFS_FILENAME}", "--destination", str(dest)],
        )
        raw_bytes = dest.read_bytes()
        require(len(raw_bytes) == size, "Preferences file size changed while reading")
        contents = plistlib.loads(raw_bytes)

    return summarize_preferences_dict(contents, raw_bytes=raw_bytes)


def summarize_preferences_dict(contents: dict, raw_bytes: bytes | None = None) -> dict:
    require(isinstance(contents, dict), "Preferences plist must be a dictionary")
    canon_bytes = plistlib.dumps(contents, fmt=plistlib.FMT_BINARY, sort_keys=True)
    canon_hash = hashlib.sha256(canon_bytes).hexdigest()
    raw_hash = hashlib.sha256(raw_bytes).hexdigest() if raw_bytes is not None else canon_hash

    safe_snapshot = {}
    for key in SAFE_BACKUP_KEYS:
        if key in contents:
            safe_snapshot[key] = contents[key]

    lesson_count = 0
    if "flutter.ep_study_progress_v1" in safe_snapshot:
        raw_prog = safe_snapshot["flutter.ep_study_progress_v1"]
        require(isinstance(raw_prog, str), "Unexpected ep_study_progress_v1 type")
        parsed_prog = json.loads(raw_prog)
        require(
            isinstance(parsed_prog, dict) and all(isinstance(v, dict) for v in parsed_prog.values()),
            "Unexpected ep_study_progress_v1 structure",
        )
        lesson_count = len(parsed_prog)

    sync_summary = None
    sync_raw = contents.get("flutter.ep_sync_state_v1")
    if isinstance(sync_raw, str):
        parsed_sync = json.loads(sync_raw)
        if isinstance(parsed_sync, dict):
            dirty_lessons = parsed_sync.get("dirtyLessons")
            sync_summary = {
                "dirty_lessons": len(dirty_lessons) if isinstance(dirty_lessons, dict) else -1,
                "dirty_last_opened": parsed_sync.get("dirtyLastOpened") is not None,
                "linked": bool(parsed_sync.get("groupId") or parsed_sync.get("deviceId")),
            }

    return {
        "exists": True,
        "size": len(raw_bytes) if raw_bytes is not None else len(canon_bytes),
        "keys": sorted(contents.keys()),
        "canon_hash": canon_hash,
        "raw_hash": raw_hash,
        "lesson_count": lesson_count,
        "has_last_lesson": "flutter.ep_last_lesson_id" in safe_snapshot,
        "safe_snapshot": safe_snapshot,
        "sync_summary": sync_summary,
        "contents": contents,
    }


def write_progress_backup(
    safe_snapshot: dict,
    installed_meta: dict,
    backup_dir: Path = DEFAULT_BACKUP_DIR,
    output_path: Path | None = None,
) -> Path:
    """Persist ONLY whitelisted learning progress & theme keys (never sync secrets) with 0600 permissions."""
    require(bool(safe_snapshot), "No learning progress or preference keys to back up")
    require(set(safe_snapshot).issubset(SAFE_BACKUP_KEYS), "Backup attempted to include non-whitelisted keys")

    if "flutter.ep_study_progress_v1" in safe_snapshot:
        parsed = json.loads(safe_snapshot["flutter.ep_study_progress_v1"])
        require(isinstance(parsed, dict), "Corrupt study progress payload")

    payload = {
        "schema_version": 1,
        "bundle_id": BUNDLE_ID,
        "source_version": str(installed_meta.get("version", "")),
        "source_build": str(installed_meta.get("build", "")),
        "created_at": dt.datetime.now().astimezone().isoformat(timespec="seconds"),
        "keys": dict(safe_snapshot),
    }
    blob = plistlib.dumps(payload, fmt=plistlib.FMT_BINARY, sort_keys=True)

    if output_path is not None:
        dest = output_path
        dest.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    else:
        backup_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
        dest = backup_dir / f"iPhone-b{installed_meta.get('build', 'unknown')}-{stamp}.plist"

    require(not dest.exists() and not dest.is_symlink(), "Refusing to overwrite existing backup file")
    with dest.open("xb") as handle:
        handle.write(blob)
        handle.flush()
        os.fsync(handle.fileno())
    dest.chmod(0o600)
    readback = plistlib.loads(dest.read_bytes())
    require(readback == payload, "Progress backup readback verification failed")
    return dest


def load_progress_backup(backup_path: Path) -> dict:
    require(backup_path.is_file() and not backup_path.is_symlink(), "Backup file not found")
    payload = plistlib.loads(backup_path.read_bytes())
    require(isinstance(payload, dict) and payload.get("schema_version") == 1, "Unsupported backup schema")
    require(payload.get("bundle_id") == BUNDLE_ID, "Backup bundle_id mismatch")
    keys = payload.get("keys")
    require(isinstance(keys, dict) and bool(keys), "Backup contains no keys")
    require(set(keys).issubset(SAFE_BACKUP_KEYS), "Backup contains disallowed keys")
    if "flutter.ep_study_progress_v1" in keys:
        parsed = json.loads(keys["flutter.ep_study_progress_v1"])
        require(
            isinstance(parsed, dict) and all(isinstance(v, dict) for v in parsed.values()),
            "Backup study progress JSON is invalid",
        )
    return payload


def is_app_running(target: dict) -> bool:
    procs = (device_command(target, ["info", "processes"], []) or {}).get("runningProcesses") or []
    for proc in procs:
        exe = str(proc.get("executable") or "")
        if exe.endswith("/Runner.app/Runner"):
            return True
    return False


def get_lock_state(target: dict) -> dict:
    return device_command(target, ["info", "lockState"], []) or {}


def restore_progress_to_device(target: dict, backup_path: Path, force_overwrite: bool = False) -> dict:
    """Safely restore backed-up learning progress keys into a newly-installed EnglishPod container."""
    payload = load_progress_backup(backup_path)
    restore_keys = payload["keys"]

    require(
        not is_app_running(target),
        "Close EnglishPod on the iPhone before restoring preferences (avoids cfprefsd overwrite race)",
    )

    current = read_device_preferences(target)
    if current["exists"] and not force_overwrite:
        has_existing_progress = (
            "flutter.ep_study_progress_v1" in current["safe_snapshot"]
            or "flutter.ep_last_lesson_id" in current["safe_snapshot"]
        )
        require(
            not has_existing_progress,
            "Target device already has local learning progress; pass --force-overwrite to replace it",
        )

    merged = dict(current["contents"])
    merged.update(restore_keys)
    merged_bytes = plistlib.dumps(merged, fmt=plistlib.FMT_BINARY)

    with tempfile.TemporaryDirectory(prefix="ep-restore-") as tmp:
        src = Path(tmp) / PREFS_FILENAME
        src.write_bytes(merged_bytes)
        src.chmod(0o600)
        _container_cmd(
            target,
            ["copy", "to"],
            ["--source", str(src), "--destination", f"{PREFS_SUBDIR}/{PREFS_FILENAME}"],
        )

    readback = read_device_preferences(target)
    require(readback["exists"], "Preferences file missing after restore")
    for key, val in restore_keys.items():
        require(readback["contents"].get(key) == val, f"Restored key {key} failed readback verification")
    return readback


def cmd_sign(args) -> int:
    release = load_manifest()["mobile"]
    unsigned_ipa = args.unsigned_ipa

    with tempfile.TemporaryDirectory(prefix="ep-zsign-") as tmp:
        wd = Path(tmp)
        if args.build:
            run(
                "Flutter iOS Release build (--no-codesign)",
                [
                    "flutter",
                    "build",
                    "ios",
                    "--release",
                    "--no-codesign",
                    "--no-pub",
                    "--target=lib/main.dart",
                ],
                cwd=APP,
                timeout=1200,
            )
            built_app = APP / "build/ios/iphoneos/Runner.app"
            unsigned_ipa = wd / f"EnglishPod-{release['version']}-b{release['build']}-unsigned.ipa"
            package_unsigned_ipa(built_app, unsigned_ipa, release)
            print(f"PASS built unsigned IPA {release['version']} ({release['build']})")

        require(unsigned_ipa is not None and unsigned_ipa.is_file(), "Provide --unsigned-ipa or --build")
        raw_profile = args.profile.read_bytes()
        profile = decode_and_verify_profile(raw_profile)
        p12_bytes = args.p12.read_bytes()
        password = read_p12_password(args)
        key_pem, cert_pem, expires_utc = load_and_verify_p12(p12_bytes, password, profile)
        del password

        zsign_bin = shutil.which("zsign") or "/opt/homebrew/bin/zsign"
        require(Path(zsign_bin).is_file(), "zsign executable not found")

        cert_file = wd / "leaf.pem"
        cert_file.write_bytes(cert_pem)
        cert_file.chmod(0o600)
        raw_out = wd / "raw-signed.ipa"

        # Scrub EP_P12_PASSWORD from zsign subprocess environment; pass private key only on stdin.
        clean_env = {k: v for k, v in os.environ.items() if k != "EP_P12_PASSWORD"}
        proc = subprocess.run(
            [
                zsign_bin,
                "-k",
                "/dev/fd/0",
                "-c",
                str(cert_file),
                "-m",
                str(args.profile),
                "-t",
                str(wd),
                "-o",
                str(raw_out),
                str(unsigned_ipa),
            ],
            input=key_pem,
            capture_output=True,
            timeout=240,
            cwd=wd,
            env=clean_env,
        )
        del key_pem
        require(proc.returncode == 0 and raw_out.is_file(), f"zsign failed (exit {proc.returncode})")

        repaired = wd / "repaired.ipa"
        entry_count = repair_ipa_permissions(unsigned_ipa, raw_out, repaired)
        print(f"PASS zsign + ZIP Unix permission repair ({entry_count} entries)")

        unpacked = safe_unpack_ipa(repaired, wd / "verify")
        meta = verify_signed_app_bundle(
            unpacked,
            wd / "verify-work",
            profile,
            raw_profile,
            expected_release=release,
            unsigned_ipa=unsigned_ipa,
            baseline_ipa=args.baseline_ipa,
        )
        print(
            f"PASS strict Apple codesign & entitlement verification: "
            f"EnglishPod {meta['version']} ({meta['build']}), "
            f"entitlements={len(meta['entitlements'])}, cert_expires={expires_utc.astimezone().isoformat(timespec='minutes')}"
        )

        out_path: Path = args.output
        out_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        if out_path.exists():
            require(args.force and not out_path.is_symlink(), "Output IPA already exists; pass --force to replace")
        staged = out_path.with_name(out_path.name + ".partial")
        shutil.copyfile(repaired, staged)
        staged.chmod(0o600)
        staged.replace(out_path)
        print(f"PASS wrote signed IPA ({out_path.name}) SHA-256={file_sha256(out_path)}")
    return 0


def cmd_check(args) -> int:
    release = load_manifest()["mobile"]
    target = query_target(os.environ.get("NATIVE_DEVICE") or None)

    with tempfile.TemporaryDirectory(prefix="ep-check-") as tmp:
        wd = Path(tmp)
        reader = compile_reader(wd)
        installed = read_installed_with_entitlements(target, reader)
        print(
            f"Wi-Fi iPhone confirmed. Installed EnglishPod {installed['version']} ({installed['build']}), "
            f"entitlements={len(installed['Entitlements'])}, container_accessible={installed['containerAccessible']}."
        )

        signed_ent = None
        if args.ipa:
            app = safe_unpack_ipa(args.ipa, wd / "ipa")
            raw_profile = args.profile.read_bytes() if args.profile else (app / "embedded.mobileprovision").read_bytes()
            profile = decode_and_verify_profile(raw_profile)
            verified = verify_signed_app_bundle(app, wd / "vwork", profile, raw_profile, expected_release=release)
            signed_ent = verified["entitlements"]
            print(f"PASS candidate IPA strict verification: {verified['version']} ({verified['build']})")
        else:
            require(args.profile is not None, "Provide --profile or --ipa")
            raw_profile = args.profile.read_bytes()
            profile = decode_and_verify_profile(raw_profile)

        now_naive = dt.datetime.now(dt.timezone.utc).replace(tzinfo=None)
        compat = assess_compatibility(
            profile, installed, target["udid"], release, now_naive, signed_entitlements=signed_ent
        )
        print(f"Compatibility status: {compat['status']}")
        for reason in compat["reasons"]:
            print(f"  - {reason}")

        prefs = read_device_preferences(target)
        print(
            f"Device preferences: exists={prefs['exists']} lessons={prefs.get('lesson_count', 0)} "
            f"last_lesson={prefs.get('has_last_lesson', False)} sync={prefs['sync_summary']}"
        )

        if compat["status"] == COMPAT_CERT_ROTATION:
            print(
                "ACTION REQUIRED: In-place upgrade is BLOCKED due to signing identity change. "
                "Before replacing the installed app with a rotated certificate, run `backup-progress` "
                "(or ensure cloud sync has 0 dirty lessons), then use `restore-progress` or cloud re-pairing."
            )
            return 2
        if compat["status"] == COMPAT_BLOCKED_PREREQ:
            return 2
    return 0


def cmd_upgrade(args) -> int:
    release = load_manifest()["mobile"]
    target = query_target(os.environ.get("NATIVE_DEVICE") or None)

    with tempfile.TemporaryDirectory(prefix="ep-upgrade-") as tmp:
        wd = Path(tmp)
        app = safe_unpack_ipa(args.ipa, wd / "ipa")
        raw_profile = args.profile.read_bytes() if args.profile else (app / "embedded.mobileprovision").read_bytes()
        profile = decode_and_verify_profile(raw_profile)
        verified = verify_signed_app_bundle(app, wd / "vwork", profile, raw_profile, expected_release=release)

        reader = compile_reader(wd)
        old = read_installed_with_entitlements(target, reader)
        now_naive = dt.datetime.now(dt.timezone.utc).replace(tzinfo=None)
        compat = assess_compatibility(
            profile, old, target["udid"], release, now_naive, signed_entitlements=verified["entitlements"]
        )
        if compat["status"] in (COMPAT_CERT_ROTATION, COMPAT_BLOCKED_PREREQ):
            raise Stop("In-place upgrade blocked (" + "; ".join(compat["reasons"]) + ")")
        if compat["status"] == COMPAT_EXPLICIT_EXCEPTION and not args.allow_explicit_appid_exception:
            raise Stop(
                "Profile explicit App ID suffix differs from Bundle ID (identical to installed app); "
                "pass --allow-explicit-appid-exception only after explicit owner authorization"
            )

        pre_prefs = read_device_preferences(target)
        if pre_prefs["safe_snapshot"] and (
            "flutter.ep_study_progress_v1" in pre_prefs["safe_snapshot"]
            or "flutter.ep_last_lesson_id" in pre_prefs["safe_snapshot"]
        ):
            backup_file = write_progress_backup(pre_prefs["safe_snapshot"], old)
            print(f"PASS automatic pre-upgrade progress backup saved: {backup_file.name}")
        else:
            print("PRE progress snapshot: no local course progress on device (no empty backup created)")

        secrets = [
            target["udid"],
            target["core_device_id"],
            old["team"],
            old["application-identifier"],
            profile.get("UUID", ""),
            profile.get("Name", ""),
        ]

        # Re-verify device identity immediately before single install call.
        fresh_target = query_target(target["udid"])
        require(
            fresh_target["core_device_id"] == target["core_device_id"],
            "Device connection changed right before install",
        )
        print(
            f"Issuing single devicectl Wi-Fi in-place install "
            f"({old['version']} b{old['build']} -> {release['version']} b{release['build']})...",
            flush=True,
        )
        proc = subprocess.run(
            [
                "xcrun",
                "devicectl",
                "device",
                "install",
                "app",
                "--device",
                fresh_target["core_device_id"],
                str(app),
                "--json-output",
                "-",
                "--timeout",
                "180",
            ],
            capture_output=True,
            text=True,
            timeout=200,
        )
        outcome = None
        try:
            outcome = json.loads(proc.stdout).get("info", {}).get("outcome")
        except Exception:
            pass

        if proc.returncode != 0 or outcome != "success":
            err_summary = extract_devicectl_error(proc.stdout, proc.stderr, secrets)
            print(f"FAIL devicectl install (exit={proc.returncode}, outcome={outcome}): {err_summary}")
            after_fail = read_installed_with_entitlements(fresh_target, reader)
            fail_prefs = read_device_preferences(fresh_target)
            print(
                f"POST-FAIL readback: version={after_fail['version']} ({after_fail['build']}) "
                f"entitlements_intact={after_fail['Entitlements'] == old['Entitlements']} "
                f"prefs_intact={fail_prefs['canon_hash'] == pre_prefs['canon_hash']}"
            )
            return 2

        # Immediate post-install readback BEFORE launching app.
        post = read_installed_with_entitlements(fresh_target, reader)
        require(
            post["version"] == release["version"] and post["build"] == str(release["build"]),
            "Post-install version readback did not match expected release",
        )
        require(
            post["team"] == old["team"]
            and post["application-identifier"] == old["application-identifier"]
            and post["Entitlements"] == old["Entitlements"],
            "Post-install signing identity or entitlements changed unexpectedly",
        )
        post_prefs = read_device_preferences(fresh_target)
        require(
            post_prefs["canon_hash"] == pre_prefs["canon_hash"],
            "Preferences changed unexpectedly during in-place installation",
        )
        print(
            f"PASS post-install dual readback: EnglishPod {post['version']} ({post['build']}), "
            f"all {len(post['Entitlements'])} entitlements & preferences preserved (raw_equal={post_prefs['raw_hash'] == pre_prefs['raw_hash']})."
        )

        # Lock-aware launch verification.
        if not args.skip_launch:
            lock = get_lock_state(fresh_target)
            if lock.get("passcodeRequired"):
                print(
                    "NOTE: iPhone is currently locked (passcodeRequired=true); "
                    "skipping foreground launch check. Unlock the iPhone to verify app launch and UI."
                )
            else:
                lproc = subprocess.run(
                    [
                        "xcrun",
                        "devicectl",
                        "device",
                        "process",
                        "launch",
                        "--device",
                        fresh_target["core_device_id"],
                        BUNDLE_ID,
                        "--json-output",
                        "-",
                        "--timeout",
                        "45",
                    ],
                    capture_output=True,
                    text=True,
                    timeout=60,
                )
                lout = None
                try:
                    lout = json.loads(lproc.stdout).get("info", {}).get("outcome")
                except Exception:
                    pass
                if lproc.returncode != 0 or lout != "success":
                    print("WARN launch check failed:", extract_devicectl_error(lproc.stdout, lproc.stderr, secrets))
                else:
                    time.sleep(3)
                    alive = is_app_running(fresh_target)
                    print(f"PASS foreground launch verified (process alive after 3s: {alive})")
    return 0


def cmd_backup_progress(args) -> int:
    target = query_target(os.environ.get("NATIVE_DEVICE") or None)
    with tempfile.TemporaryDirectory(prefix="ep-backup-") as tmp:
        reader = compile_reader(Path(tmp))
        installed = read_installed_with_entitlements(target, reader)
    prefs = read_device_preferences(target)
    print(
        f"Device EnglishPod {installed['version']} ({installed['build']}): "
        f"lessons={prefs.get('lesson_count', 0)}, last_lesson={prefs.get('has_last_lesson', False)}, "
        f"sync={prefs['sync_summary']}"
    )
    if not prefs["safe_snapshot"]:
        print("No local course progress or theme preference exists on device; no empty backup created.")
        return 0
    dest = write_progress_backup(prefs["safe_snapshot"], installed, output_path=args.output)
    print(f"PASS progress backup saved and verified: {dest}")
    return 0


def cmd_restore_progress(args) -> int:
    target = query_target(os.environ.get("NATIVE_DEVICE") or None)
    readback = restore_progress_to_device(target, args.backup, force_overwrite=args.force_overwrite)
    print(
        f"PASS progress restored and verified via readback: "
        f"lessons={readback.get('lesson_count', 0)}, last_lesson={readback.get('has_last_lesson', False)}"
    )
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    p_sign = sub.add_parser("sign", help="Sign an unsigned IPA with zsign, repair permissions, and verify")
    p_sign.add_argument("--unsigned-ipa", type=Path)
    p_sign.add_argument("--build", action="store_true", help="Build Release --no-codesign and package unsigned IPA first")
    p_sign.add_argument("--p12", type=Path, default=DEFAULT_SIGNING_DIR / "signing.p12")
    p_sign.add_argument("--profile", type=Path, default=DEFAULT_SIGNING_DIR / "profile.mobileprovision")
    p_sign.add_argument("--output", type=Path, required=True)
    p_sign.add_argument("--baseline-ipa", type=Path, help="Optional previous signed IPA for Designated Requirement check")
    p_sign.add_argument("--password-fd", type=int, help="Read PKCS#12 passphrase from an open file descriptor")
    p_sign.add_argument("--password-keychain-service", help="Read PKCS#12 passphrase from a macOS Keychain generic password item")
    p_sign.add_argument("--force", action="store_true", help="Overwrite existing output IPA")

    p_check = sub.add_parser("check", help="Read-only Wi-Fi device, signing compatibility & cert-rotation precheck")
    p_check.add_argument("--profile", type=Path)
    p_check.add_argument("--ipa", type=Path)

    p_up = sub.add_parser("upgrade", help="Single-shot Wi-Fi in-place upgrade via devicectl with readback")
    p_up.add_argument("--ipa", type=Path, required=True)
    p_up.add_argument("--profile", type=Path)
    p_up.add_argument(
        "--allow-explicit-appid-exception",
        action="store_true",
        help="Explicitly authorize upgrade when profile App ID suffix differs from Bundle ID but matches installed app",
    )
    p_up.add_argument("--skip-launch", action="store_true", help="Skip post-install foreground launch check")

    p_bak = sub.add_parser("backup-progress", help="Back up learning progress & theme keys (excluding sync secrets)")
    p_bak.add_argument("--output", type=Path)

    p_res = sub.add_parser("restore-progress", help="Restore learning progress backup into a newly-signed container")
    p_res.add_argument("--backup", type=Path, required=True)
    p_res.add_argument("--force-overwrite", action="store_true", help="Overwrite existing local learning progress on device")

    return parser


def main(argv=None) -> int:
    os.umask(0o077)
    try:
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    except (OSError, ValueError):
        pass

    args = build_parser().parse_args(argv)
    handlers = {
        "sign": cmd_sign,
        "check": cmd_check,
        "upgrade": cmd_upgrade,
        "backup-progress": cmd_backup_progress,
        "restore-progress": cmd_restore_progress,
    }
    return handlers[args.command](args)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Stop as exc:
        sys.exit(f"BLOCKED {exc}")
    except ValueError as exc:
        if str(exc).startswith(("No eligible iPhone.", "Multiple devices match.")):
            sys.exit(f"BLOCKED {exc}")
        sys.exit("BLOCKED Invalid response or metadata. No automatic retry.")
    except (OSError, KeyError, TypeError, AttributeError, plistlib.InvalidFileException, subprocess.SubprocessError):
        sys.exit("BLOCKED Device, toolchain or metadata unavailable. No automatic retry.")
