#!/usr/bin/env python3
"""
Sends a build that is in TestFlight to the App Store.

No external dependencies: only the Python 3 standard library and the system openssl binary.

Steps performed:
  1. Wait until the uploaded build is processed
  2. Withdraw a submission that waits for review
  3. Create a new App Store version, or reuse the one that is being edited
  4. Link the build to the version
  5. Update the store page (all locales)
  6. Submit the version for review

Field mapping (metadata directory on disk <-> App Store Connect API):
  name.txt             <-> appInfoLocalizations.name
  subtitle.txt         <-> appInfoLocalizations.subtitle
  description.txt      <-> appStoreVersionLocalizations.description
  keywords.txt         <-> appStoreVersionLocalizations.keywords
  support_url.txt      <-> appStoreVersionLocalizations.supportUrl
  promotional_text.txt <-> appStoreVersionLocalizations.promotionalText
  release_notes.txt    <-> appStoreVersionLocalizations.whatsNew

Usage:
  python3 app-store-release.py \
    --key-id        <KEY_ID> \
    --issuer-id     <ISSUER_ID> \
    --key-content   "$(cat AuthKey.p8)" \
    --bundle-id     com.example.app \
    --platform      ios|maccatalyst \
    --app-version   <CFBundleShortVersionString> \
    --metadata-dir  /path/to/locale-dirs \
    [--release-notes /path/to/release-notes.md] \
    [--max-attempts 20] [--retry-delay 60]
"""

import argparse
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

ASC_API = "https://api.appstoreconnect.apple.com/v1"
PLATFORMS = {"ios": "IOS", "maccatalyst": "MAC_OS"}


# ── JWT (ES256) ───────────────────────────────────────────────────────────────

def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def _der_to_raw_ec_sig(der: bytes) -> bytes:
    """
    Convert a DER-encoded ECDSA signature to the 64-byte raw r||s form
    required by JWT ES256.  DER layout: SEQUENCE { INTEGER r, INTEGER s }.
    """
    pos = 0
    assert der[pos] == 0x30, "Expected SEQUENCE"
    pos += 1
    if der[pos] & 0x80:
        pos += (der[pos] & 0x7F) + 1
    else:
        pos += 1

    def read_integer(p):
        assert der[p] == 0x02, f"Expected INTEGER at offset {p}"
        p += 1
        length = der[p]; p += 1
        if length & 0x80:
            nb = length & 0x7F
            length = int.from_bytes(der[p:p + nb], "big")
            p += nb
        value = der[p:p + length]
        p += length
        return value.lstrip(b"\x00").rjust(32, b"\x00"), p

    r, pos = read_integer(pos)
    s, _   = read_integer(pos)
    return r + s


def _normalize_pem(key_pem: str) -> str:
    """
    Reconstruct a well-formed PEM from key content that may have been mangled
    by CI variable storage (literal \\n escapes, spaces instead of newlines,
    or the entire key on a single line).
    """
    key_pem      = key_pem.replace("\\n", "\n")
    begin_marker = "-----BEGIN PRIVATE KEY-----"
    end_marker   = "-----END PRIVATE KEY-----"
    start = key_pem.find(begin_marker)
    stop  = key_pem.find(end_marker)
    if start == -1 or stop == -1:
        raise ValueError("Key content is missing PEM markers")
    b64    = "".join(key_pem[start + len(begin_marker):stop].split())
    chunks = [b64[i:i + 64] for i in range(0, len(b64), 64)]
    return f"{begin_marker}\n" + "\n".join(chunks) + f"\n{end_marker}\n"


def make_jwt(key_id: str, issuer_id: str, key_pem: str) -> str:
    now           = int(time.time())
    header        = _b64url(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"},
                                        separators=(",", ":")).encode())
    payload       = _b64url(json.dumps({"iss": issuer_id, "iat": now, "exp": now + 1200,
                                         "aud": "appstoreconnect-v1"},
                                        separators=(",", ":")).encode())
    signing_input = f"{header}.{payload}"

    with tempfile.NamedTemporaryFile(suffix=".p8", mode="w", delete=False) as f:
        f.write(_normalize_pem(key_pem))
        key_path = f.name
    try:
        result = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", key_path],
            input=signing_input.encode(),
            capture_output=True,
        )
    finally:
        os.unlink(key_path)

    if result.returncode != 0:
        raise RuntimeError(f"openssl dgst failed: {result.stderr.decode().strip()}")

    sig = _b64url(_der_to_raw_ec_sig(result.stdout))
    return f"{signing_input}.{sig}"


# ── App Store Connect API client ──────────────────────────────────────────────

def _request(method: str, url: str, token: str, body=None) -> dict:
    data = json.dumps(body).encode() if body is not None else None
    req  = urllib.request.Request(
        url, data=data, method=method,
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type":  "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req) as resp:
            raw = resp.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode(errors="replace")
        raise RuntimeError(f"HTTP {exc.code} {method} {url}\n{detail}") from None


def api_get(path: str, token: str) -> dict:
    return _request("GET", f"{ASC_API}/{path.lstrip('/')}", token)


def api_patch(path: str, token: str, body: dict) -> dict:
    return _request("PATCH", f"{ASC_API}/{path.lstrip('/')}", token, body)


def api_post(path: str, token: str, body: dict) -> dict:
    return _request("POST", f"{ASC_API}/{path.lstrip('/')}", token, body)


def get_all(path: str, token: str) -> list:
    items    = []
    next_url = f"{ASC_API}/{path.lstrip('/')}"
    while next_url:
        req = urllib.request.Request(next_url, headers={"Authorization": f"Bearer {token}"})
        with urllib.request.urlopen(req) as resp:
            page = json.loads(resp.read())
        items.extend(page.get("data", []))
        next_url = page.get("links", {}).get("next")
    return items


# ── Metadata loading ──────────────────────────────────────────────────────────

def _workspace_path(value: str, label: str) -> Path:
    """An existing path from the command line, which must be inside the current directory."""
    root = Path.cwd().resolve()
    path = (root / value).resolve()
    if not path.is_relative_to(root):
        sys.exit(f"{label} is outside {root}: {value}")
    if not path.exists():
        sys.exit(f"{label} not found: {value}")
    return path


def _read_text(path: Path):
    return path.read_text(encoding="utf-8").strip() or None if path.exists() else None


FIELDS = ("name", "subtitle", "description", "keywords", "support_url",
          "promotional_text", "release_notes")


def load_locales(metadata_dir: Path) -> dict:
    return {
        folder.name: {field: _read_text(folder / f"{field}.txt") for field in FIELDS}
        for folder in sorted(metadata_dir.iterdir())
        if folder.is_dir() and folder.name != "screenshots"
    }


# ── Build ─────────────────────────────────────────────────────────────────────

def find_processed_build(app_id: str, app_version: str, platform: str, token: str):
    builds = get_all(
        f"builds"
        f"?filter[app]={app_id}"
        f"&filter[preReleaseVersion.version]={app_version}"
        f"&filter[preReleaseVersion.platform]={platform}"
        f"&filter[processingState]=VALID",
        token,
    )
    return builds[0]["id"] if builds else None


def wait_for_build(args, app_id: str, platform: str, new_token) -> str:
    for attempt in range(1, args.max_attempts + 1):
        build_id = find_processed_build(app_id, args.app_version, platform, new_token())
        if build_id:
            print(f"Build {args.app_version} is ready (ID: {build_id})")
            return build_id
        if attempt < args.max_attempts:
            print(f"Build {args.app_version} not found or not yet processed "
                  f"(attempt {attempt}/{args.max_attempts}), "
                  f"retrying in {args.retry_delay}s...")
            time.sleep(args.retry_delay)
    sys.exit(f"TestFlight has no usable build {args.app_version} for "
             f"{platform} after {args.max_attempts} attempts.")


# ── App Store version ─────────────────────────────────────────────────────────

def versions_in_state(app_id: str, platform: str, state: str, token: str) -> list:
    return get_all(
        f"apps/{app_id}/appStoreVersions"
        f"?filter[platform]={platform}"
        f"&filter[appStoreState]={state}",
        token,
    )


def cancel_open_submissions(app_id: str, platform: str, token: str) -> None:
    """Cancel what was not sent to Apple yet. Stops while Apple is reviewing."""
    for submission in get_all(
            f"apps/{app_id}/reviewSubmissions?filter[platform]={platform}", token):
        state = submission["attributes"].get("state")
        submission_id = submission["id"]
        if state == "IN_REVIEW":
            sys.exit("Cannot proceed: a review submission is IN_REVIEW. "
                     "Wait for Apple to complete the review.")
        if state not in ("READY_FOR_REVIEW", "UNRESOLVED_ISSUES"):
            continue  # WAITING_FOR_REVIEW is handled below; the others block nothing.
        print(f"Cancelling review submission {submission_id} ({state})...")
        try:
            api_patch(f"reviewSubmissions/{submission_id}", token, {
                "data": {"type": "reviewSubmissions", "id": submission_id,
                         "attributes": {"submitted": False}}
            })
            print("Cancelled.")
        except RuntimeError as exc:
            print(f"Warning: could not cancel submission {submission_id}: {exc}")


def clear_the_way(app_id: str, platform: str, token: str) -> None:
    """Withdraw every submission that blocks a new one, or stop when that is impossible."""
    cancel_open_submissions(app_id, platform, token)

    # The old appStoreVersionSubmissions DELETE is what the "Remove from Review" button of App Store Connect does; it
    # moves the version to DEVELOPER_REJECTED.
    for version in versions_in_state(app_id, platform, "WAITING_FOR_REVIEW", token):
        print(f"Removing {version['attributes'].get('versionString')} from review "
              f"(WAITING_FOR_REVIEW -> DEVELOPER_REJECTED)...")
        _request("DELETE", f"{ASC_API}/appStoreVersionSubmissions/{version['id']}", token)
        print("Removed.")

    # Approved by Apple but not released by the developer. The API cannot undo this.
    for version in versions_in_state(app_id, platform, "PENDING_DEVELOPER_RELEASE", token):
        sys.exit(f"Cannot proceed: version {version['attributes'].get('versionString')} is "
                 f"PENDING_DEVELOPER_RELEASE. Release or reject it in App Store Connect first.")


def create_version(app_id: str, platform: str, app_version: str, token: str) -> str:
    print(f"Creating version {app_version}...")
    response = api_post("appStoreVersions", token, {
        "data": {
            "type": "appStoreVersions",
            "attributes": {
                "platform":      platform,
                "versionString": app_version,
                "releaseType":   "MANUAL",
            },
            "relationships": {
                "app": {"data": {"type": "apps", "id": app_id}}
            },
        }
    })
    version_id = response["data"]["id"]
    print(f"Version {app_version} created (ID: {version_id})")
    return version_id


def prepare_version(app_id: str, platform: str, app_version: str, token: str) -> str:
    """
    The version to submit. App Store Connect refuses to delete a version that has a build, so a version that can still
    be edited gets the new number instead.
    """
    for state in ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED"):
        editable = versions_in_state(app_id, platform, state, token)
        if not editable:
            continue
        version_id = editable[0]["id"]
        current = editable[0]["attributes"].get("versionString")
        if current == app_version:
            print(f"Reusing {state} version {current}.")
        else:
            print(f"Reusing {state} version {current}, updating to {app_version}...")
            api_patch(f"appStoreVersions/{version_id}", token, {
                "data": {"type": "appStoreVersions", "id": version_id,
                         "attributes": {"versionString": app_version}}
            })
        return version_id
    return create_version(app_id, platform, app_version, token)


def link_build(version_id: str, build_id: str, token: str) -> None:
    """
    Link the build, also again when the version is not in PREPARE_FOR_SUBMISSION: a changed build is what moves it back
    to that state, and only then the name and subtitle can be edited.
    """
    version = api_get(f"appStoreVersions/{version_id}", token)
    state = version["data"]["attributes"].get("appStoreState")
    linked = api_get(f"appStoreVersions/{version_id}/relationships/build", token)
    if (linked.get("data") or {}).get("id") == build_id and state == "PREPARE_FOR_SUBMISSION":
        print("Build already linked, skipping.")
        return
    api_patch(f"appStoreVersions/{version_id}/relationships/build", token, {
        "data": {"type": "builds", "id": build_id}
    })
    print(f"Build {build_id} linked to version.")


# ── Store page ────────────────────────────────────────────────────────────────

def save_localizations(kind: str, parent_kind: str, parent_id: str, relationship: str,
                       texts: dict, token: str) -> None:
    """Update the texts of each locale, or add a locale that the store does not have yet."""
    existing = {
        item["attributes"]["locale"]: item["id"]
        for item in get_all(f"{parent_kind}/{parent_id}/{kind}", token)
    }
    for locale, values in texts.items():
        attributes = {name: value for name, value in values.items() if value}
        if not attributes:
            continue
        if locale in existing:
            api_patch(f"{kind}/{existing[locale]}", token, {
                "data": {"type": kind, "id": existing[locale], "attributes": attributes}
            })
            print(f"  Updated {kind} [{locale}]")
        else:
            api_post(kind, token, {
                "data": {
                    "type": kind,
                    "attributes": {**attributes, "locale": locale},
                    "relationships": {
                        relationship: {"data": {"type": parent_kind, "id": parent_id}}
                    },
                }
            })
            print(f"  Created {kind} [{locale}]")


def update_app_info(app_id: str, locales: dict, token: str) -> None:
    """Name and subtitle belong to the app and can be edited only in some states."""
    app_infos = get_all(f"apps/{app_id}/appInfos", token)
    states = [info["attributes"].get("appStoreState") for info in app_infos]
    # DEVELOPER_REJECTED is not in the list: link_build moves that state to PREPARE_FOR_SUBMISSION first.
    editable = [info for info, state in zip(app_infos, states)
                if state in ("PREPARE_FOR_SUBMISSION", "REJECTED", "METADATA_REJECTED")]
    if not editable:
        print(f"  No editable appInfo found (states: {states}), skipping name/subtitle update.")
        return
    save_localizations("appInfoLocalizations", "appInfos", editable[0]["id"], "appInfo", {
        locale: {"name": meta["name"], "subtitle": meta["subtitle"]}
        for locale, meta in locales.items()
    }, token)


def update_version_texts(version_id: str, locales: dict, token: str) -> None:
    save_localizations("appStoreVersionLocalizations", "appStoreVersions", version_id, "appStoreVersion", {
        locale: {
            "description":     meta["description"],
            "keywords":        meta["keywords"],
            "supportUrl":      meta["support_url"],
            "promotionalText": meta["promotional_text"],
            "whatsNew":        meta["release_notes"],
        }
        for locale, meta in locales.items()
    }, token)


# ── Review ────────────────────────────────────────────────────────────────────

def submit_for_review(app_id: str, version_id: str, platform: str,
                      token: str) -> None:
    # Create fresh review submission.
    rs = api_post("reviewSubmissions", token, {
        "data": {
            "type": "reviewSubmissions",
            "attributes": {"platform": platform},
            "relationships": {"app": {"data": {"type": "apps", "id": app_id}}},
        }
    })
    rs_id = rs["data"]["id"]
    print(f"Review submission created (ID: {rs_id})")

    # Add the App Store version as an item.
    api_post("reviewSubmissionItems", token, {
        "data": {
            "type": "reviewSubmissionItems",
            "relationships": {
                "reviewSubmission": {"data": {"type": "reviewSubmissions", "id": rs_id}},
                "appStoreVersion":  {"data": {"type": "appStoreVersions", "id": version_id}},
            },
        }
    })
    print("Version added to submission.")

    # Submit for review.
    api_patch(f"reviewSubmissions/{rs_id}", token, {
        "data": {"type": "reviewSubmissions", "id": rs_id,
                 "attributes": {"submitted": True}}
    })
    print("Submitted for review.")


# ── Entry point ───────────────────────────────────────────────────────────────

def parse_args():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--key-id", required=True)
    parser.add_argument("--issuer-id", required=True)
    parser.add_argument("--key-content", required=True, help="Full .p8 PEM text")
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--platform", required=True, choices=list(PLATFORMS))
    parser.add_argument("--app-version", required=True,
                        help="CFBundleShortVersionString, for example 2026.11225.11412")
    parser.add_argument("--metadata-dir", required=True)
    parser.add_argument("--release-notes",
                        help="Text file with the release notes for every locale, "
                             "instead of release_notes.txt in each locale folder")
    parser.add_argument("--max-attempts", type=int, default=20)
    parser.add_argument("--retry-delay", type=int, default=60)
    return parser.parse_args()


def main():
    args = parse_args()
    platform = PLATFORMS[args.platform]
    metadata_dir = _workspace_path(args.metadata_dir, "Metadata directory")
    locales = load_locales(metadata_dir)
    if not locales:
        sys.exit(f"No locale directories found under {metadata_dir}")
    print(f"Locales: {', '.join(locales)}")
    if args.release_notes:
        notes = _read_text(_workspace_path(args.release_notes, "Release notes"))
        for meta in locales.values():
            meta["release_notes"] = notes

    def new_token() -> str:
        # A token lives for twenty minutes, so every longer step starts with a fresh one.
        return make_jwt(args.key_id, args.issuer_id, args.key_content)

    apps = api_get(f"apps?filter[bundleId]={args.bundle_id}", new_token()).get("data", [])
    if not apps:
        sys.exit(f"No app found with bundle ID '{args.bundle_id}'")
    app_id = apps[0]["id"]
    print(f"App ID: {app_id}")

    # First, so that a wrong or expired version leaves the App Store as it is.
    build_id = wait_for_build(args, app_id, platform, new_token)

    token = new_token()
    clear_the_way(app_id, platform, token)
    version_id = prepare_version(app_id, platform, args.app_version, token)
    link_build(version_id, build_id, new_token())

    token = new_token()
    update_app_info(app_id, locales, token)
    update_version_texts(version_id, locales, token)
    submit_for_review(app_id, version_id, platform, new_token())
    print("\nDone: version submitted for review.")


if __name__ == "__main__":
    main()
