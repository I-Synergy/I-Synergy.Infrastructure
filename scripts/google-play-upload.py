#!/usr/bin/env python3
"""
Automated Google Play Publishing pipeline.

No external dependencies — uses only Python 3 stdlib and the system openssl binary
(both ship with macOS and Linux).

Steps performed:
  1. Authenticate via service account JWT -> access token
  2. Create a new Google Play Edit
  3. Upload the AAB, or take a bundle that is already in Google Play (--version-code)
  4. Set track release with version codes and release notes
  5. Update store listings (all locales), unless --skip-listings is given
  6. Commit the edit

Field mapping (metadata directory on disk <-> Google Play API):
  title.txt              <-> listings.title
  short_description.txt  <-> listings.shortDescription
  full_description.txt   <-> listings.fullDescription
  release_notes.txt      <-> track.releaseNotes[locale]

Usage:
  python3 google-play-upload.py \
    --service-account-json  "$(cat service-account.json)" \
    --package-name          com.example.app \
    --aab-file              /path/to/app.aab \
    --track                 production \
    --app-version           "2026.1" \
    --metadata-dir          /path/to/locale-dirs \
    [--max-attempts 20] [--retry-delay 60] \
    [--release-notes /path/to/release-notes.md] \
    [--changes-not-sent-for-review]

Test first, then promote the same bundle:
  ... --aab-file app.aab --track internal --skip-listings
  ... --version-code 62345678 --track production
"""

import argparse
import base64
import json
import os
import random
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ANDROID_API = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications"
ANDROID_UPLOAD = "https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications"
TOKEN_URL = "https://oauth2.googleapis.com/token"


# ── JWT (RS256) ───────────────────────────────────────────────────────────────

def _b64url(data: bytes) -> str:
    """Base64url-encode *data* and strip trailing padding."""
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def _normalize_pem(key_pem: str) -> str:
    """
    Reconstruct a well-formed PEM from key content that may have been mangled
    by CI variable storage (literal \\n escapes, spaces instead of newlines,
    or the entire key on a single line).
    """
    key_pem = key_pem.replace("\\n", "\n")
    begin_marker = "-----BEGIN PRIVATE KEY-----"
    end_marker = "-----END PRIVATE KEY-----"
    start = key_pem.find(begin_marker)
    stop = key_pem.find(end_marker)
    if start == -1 or stop == -1:
        raise ValueError("Key content is missing PEM markers")
    b64 = "".join(key_pem[start + len(begin_marker):stop].split())
    chunks = [b64[i:i + 64] for i in range(0, len(b64), 64)]
    return f"{begin_marker}\n" + "\n".join(chunks) + f"\n{end_marker}\n"


def make_assertion(client_email: str, private_key_pem: str) -> str:
    """Create an RS256 JWT assertion for Google OAuth 2.0 token exchange."""
    now = int(time.time())
    header = _b64url(json.dumps({"alg": "RS256", "typ": "JWT"},
                                 separators=(",", ":")).encode())
    payload = _b64url(json.dumps({
        "iss":   client_email,
        "scope": "https://www.googleapis.com/auth/androidpublisher",
        "aud":   TOKEN_URL,
        "iat":   now,
        "exp":   now + 3600,
    }, separators=(",", ":")).encode())
    signing_input = f"{header}.{payload}"

    with tempfile.NamedTemporaryFile(suffix=".pem", mode="w", delete=False) as f:
        f.write(_normalize_pem(private_key_pem))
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

    sig = _b64url(result.stdout)
    return f"{signing_input}.{sig}"


# ── OAuth 2.0 token management ───────────────────────────────────────────────

def _exchange_assertion(assertion: str) -> str:
    """Exchange a JWT assertion for a Google OAuth 2.0 access token."""
    data = urllib.parse.urlencode({
        "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
        "assertion":  assertion,
    }).encode()
    req = urllib.request.Request(
        TOKEN_URL, data=data, method="POST",
        headers={"Content-Type": "application/x-www-form-urlencoded"},
    )
    try:
        with urllib.request.urlopen(req) as resp:
            body = json.loads(resp.read())
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode(errors="replace")
        raise RuntimeError(f"Token exchange failed: HTTP {exc.code}\n{detail}") from None
    if "access_token" not in body:
        raise RuntimeError(f"Token exchange failed: {body.get('error', 'unknown error')}")
    return body["access_token"]


class TokenManager:
    """Caches and refreshes the OAuth 2.0 access token."""

    def __init__(self, client_email: str, private_key_pem: str):
        self._client_email = client_email
        self._private_key_pem = private_key_pem
        self._token = None
        self._expires_at = 0

    def get_token(self) -> str:
        if time.time() >= self._expires_at - 60:  # Refresh 60s before expiry
            assertion = make_assertion(self._client_email, self._private_key_pem)
            self._token = _exchange_assertion(assertion)
            self._expires_at = time.time() + 3599
        return self._token


# ── HTTP helpers ──────────────────────────────────────────────────────────────

def _request_json(method: str, url: str, token: str, body: dict = None) -> dict:
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(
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


def _request_binary(method: str, url: str, token: str, body: bytes) -> dict:
    req = urllib.request.Request(
        url, data=body, method=method,
        headers={
            "Authorization":   f"Bearer {token}",
            "Content-Type":    "application/octet-stream",
            "Content-Length":  str(len(body)),
        },
    )
    try:
        with urllib.request.urlopen(req) as resp:
            raw = resp.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode(errors="replace")
        raise RuntimeError(f"HTTP {exc.code} {method} {url}\n{detail}") from None


# ── Retry / backoff ──────────────────────────────────────────────────────────

class EditExpiredError(RuntimeError):
    """The current edit has expired; a new one must be created."""


def _is_edit_expired(exc: RuntimeError) -> bool:
    msg = str(exc).lower()
    return "edit has expired" in msg or "edit expi" in msg


def _backoff_delay(attempt: int, base_delay: float = 5.0,
                   max_delay: float = 60.0) -> float:
    delay = min(base_delay * (2 ** attempt), max_delay)
    jitter = random.uniform(0, delay * 0.5)
    return delay + jitter


def _parse_http_code(msg: str):
    """Extract the HTTP status code from a RuntimeError message, or None."""
    for line in msg.split("\n"):
        if line.startswith("HTTP "):
            try:
                return int(line.split()[1])
            except (IndexError, ValueError):
                return None
    return None


def _call_with_retry(fn, token_manager: TokenManager, *args,
                     max_attempts: int = 20, retry_delay: float = 60.0,
                     **kwargs):
    """
    Call an API function with exponential-backoff retry on 5xx / 429.

    * If the server replies 404 with an "edit has expired" message the
      exception is re-raised as `EditExpiredError`.
    * Other 4xx errors are raised immediately.
    * Transient errors (429, 5xx) are retried with jittered exponential
      backoff up to *max_attempts* times.
    """
    last_exc = None
    for attempt in range(1, max_attempts + 1):
        try:
            return fn(token_manager.get_token(), *args, **kwargs)
        except RuntimeError as exc:
            last_exc = exc
            http_code = _parse_http_code(str(exc))

            if http_code is None:
                raise  # Not an HTTP error (e.g. file I/O) — surface immediately

            if 400 <= http_code < 500 and http_code != 429:
                if _is_edit_expired(exc):
                    raise EditExpiredError(str(exc)) from None
                raise  # Other 4xx: unrecoverable

            # 429 / 5xx: retry with backoff
            if attempt < max_attempts:
                delay = _backoff_delay(attempt)
                print(f"  API error (attempt {attempt}/{max_attempts}), "
                      f"retrying in {delay:.1f}s ...  ({exc})")
                time.sleep(delay)
            else:
                raise RuntimeError(
                    f"API call failed after {max_attempts} attempts: {exc}"
                ) from None

    raise RuntimeError(
        f"API call failed after {max_attempts} attempts: {last_exc}"
    )


# ── Metadata loading ──────────────────────────────────────────────────────────

def _read_text(path: Path):
    return path.read_text(encoding="utf-8").strip() if path.exists() else None


LOCALE_DIR_RE = re.compile(r"^[a-z]{2,3}(-[A-Za-z0-9]{2,8})?$")


def load_locales(metadata_dir: Path) -> dict:
    locales = {}
    for d in sorted(metadata_dir.iterdir()):
        if not d.is_dir():
            continue
        if not LOCALE_DIR_RE.match(d.name):
            print(f"  Skipping non-locale directory: {d.name}")
            continue
        locales[d.name] = {
            "title":             _read_text(d / "title.txt"),
            "short_description": _read_text(d / "short_description.txt"),
            "full_description":  _read_text(d / "full_description.txt"),
            "release_notes":     _read_text(d / "release_notes.txt"),
        }
    return locales


# ── Google Play API steps ─────────────────────────────────────────────────────

def create_edit(token: str, package_name: str) -> str:
    """Create a new edit and return its ID."""
    resp = _request_json("POST",
                         f"{ANDROID_API}/{package_name}/edits", token)
    edit_id = resp.get("id")
    if not edit_id:
        raise RuntimeError(f"Failed to create edit: {resp}")
    print(f"  Edit created (ID: {edit_id})")
    return edit_id


def upload_aab(token: str, package_name: str, edit_id: str,
               aab_path: Path) -> int:
    """Upload an AAB and return its versionCode."""
    url = (f"{ANDROID_UPLOAD}/{package_name}/edits/{edit_id}/bundles"
           f"?uploadType=media")
    with open(aab_path, "rb") as f:
        aab_data = f.read()
    resp = _request_binary("POST", url, token, aab_data)
    vc = resp.get("versionCode")
    if vc is None:
        raise RuntimeError(f"Upload response missing versionCode: {resp}")
    print(f"  AAB uploaded (versionCode: {vc})")
    return int(vc)


def set_track(token: str, package_name: str, edit_id: str, track: str,
              version_code: int, app_version: str,
              release_notes: dict, status: str = "completed") -> None:
    """Set the track release for the given version."""
    url = f"{ANDROID_API}/{package_name}/edits/{edit_id}/tracks/{track}"
    release = {
        "name": app_version,
        "versionCodes": [str(version_code)],
        "status": status,
    }
    notes_list = [
        {"language": locale, "text": text}
        for locale, text in sorted(release_notes.items())
        if text
    ]
    if notes_list:
        release["releaseNotes"] = notes_list

    body = {"track": track, "releases": [release]}
    _request_json("PUT", url, token, body)
    print(f"  Track '{track}' set to version {version_code} (status: {status})")


def update_listing(token: str, package_name: str, edit_id: str,
                   locale: str, title: str, short_description: str,
                   full_description: str) -> None:
    """Update the store listing for a single locale."""
    url = f"{ANDROID_API}/{package_name}/edits/{edit_id}/listings/{locale}"
    attrs = {"language": locale}
    if title:             attrs["title"] = title
    if short_description: attrs["shortDescription"] = short_description
    if full_description:  attrs["fullDescription"] = full_description
    _request_json("PUT", url, token, attrs)
    print(f"  Listing updated [{locale}]")


def commit_edit(token: str, package_name: str, edit_id: str,
                changes_not_sent_for_review: bool = False) -> None:
    """Commit (apply) the edit, making all changes live.

    `changesNotSentForReview=true` commits the edit without submitting it for
    review. Play requires it when the app is set up to publish only after a
    manual review request (for example while another release is under review),
    and answers the plain commit with HTTP 400 / INVALID_ARGUMENT instead.
    """
    url = f"{ANDROID_API}/{package_name}/edits/{edit_id}:commit"
    if changes_not_sent_for_review:
        url += "?changesNotSentForReview=true"
    _request_json("POST", url, token)
    print(f"  Edit {edit_id} committed"
          + (" (not sent for review)." if changes_not_sent_for_review else "."))


def report_next_step(track: str, app_version: str, sent_for_review: bool) -> None:
    """Say what a person still has to do, also in the summary of a GitHub run."""
    where = "Play Console > Publishing overview"
    if not sent_for_review:
        text = (f"Android {app_version} is in Google Play, but nobody gets it yet: "
                f"Google does not send changes for review by itself after a rejected "
                f"update. Choose 'Submit changes for review' in {where}.")
        print(f"::warning title=Google Play waits for you::{text}")
    elif track == "production":
        text = (f"Android {app_version} is sent to production. After the review, "
                f"choose 'Publish changes' in {where}. Without managed publishing "
                f"it goes live by itself.")
        print(text)
    else:
        text = f"Android {app_version} is on the {track} track."
        print(text)
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as f:
            f.write(text + "\n")


# ── Entry point ───────────────────────────────────────────────────────────────

def main():
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("--service-account-json", required=True,
                        help="Full JSON content of a Google service account key")
    parser.add_argument("--package-name", required=True,
                        help="Application package name (e.g. com.example.app)")
    bundle = parser.add_mutually_exclusive_group(required=True)
    bundle.add_argument("--aab-file",
                        help="Path to the .aab file to upload")
    bundle.add_argument("--version-code", type=int,
                        help="Release a bundle that was uploaded before, for "
                             "example the one on the internal track")
    parser.add_argument("--track", required=True,
                        choices=["internal", "alpha", "beta", "production"])
    parser.add_argument("--app-version", required=True,
                        help="Human-readable version name for the release")
    parser.add_argument("--metadata-dir", required=True,
                        help="Directory with locale subdirs containing metadata TXT files")
    parser.add_argument("--release-notes",
                        help="Text file with the release notes for every locale, "
                             "instead of release_notes.txt in each locale folder")
    parser.add_argument("--skip-listings", action="store_true",
                        help="Leave the store page alone. A listing belongs to "
                             "the app and not to a track, so a test release "
                             "must not change it.")
    parser.add_argument("--max-attempts", type=int, default=20)
    parser.add_argument("--retry-delay", type=int, default=60)
    parser.add_argument("--changes-not-sent-for-review", action="store_true",
                        help="Commit without submitting the change for review "
                             "(Play requires this once the app publishes only "
                             "on a manual review request). The release then "
                             "waits in the Play Console publishing overview.")
    args = parser.parse_args()

    metadata_dir = Path(args.metadata_dir)
    aab_file = Path(args.aab_file) if args.aab_file else None

    if not metadata_dir.is_dir():
        sys.exit(f"Metadata directory not found: {metadata_dir}")
    if aab_file and not aab_file.is_file():
        sys.exit(f"AAB file not found: {aab_file}")
    if args.release_notes and not Path(args.release_notes).is_file():
        sys.exit(f"Release notes not found: {args.release_notes}")

    # ── Parse service account key ─────────────────────────────────────────────
    try:
        sa = json.loads(args.service_account_json)
    except json.JSONDecodeError as exc:
        sys.exit(f"Invalid service account JSON: {exc}")

    client_email = sa.get("client_email")
    private_key = sa.get("private_key")
    if not client_email or not private_key:
        sys.exit("Service account JSON must contain 'client_email' and 'private_key'")

    # ── Load metadata ─────────────────────────────────────────────────────────
    locales = load_locales(metadata_dir)
    if not locales:
        sys.exit(f"No locale directories found under {metadata_dir}")
    print(f"Locales loaded: {', '.join(sorted(locales))}")

    release_notes = {
        locale: meta["release_notes"]
        for locale, meta in locales.items()
        if meta.get("release_notes")
    }
    if args.release_notes:
        release_notes = dict.fromkeys(locales, _read_text(Path(args.release_notes)))

    # ── Authenticate ──────────────────────────────────────────────────────────
    print("Authenticating with Google Play...")
    token_manager = TokenManager(client_email, private_key)
    token_manager.get_token()  # Force initial token fetch
    print("Authenticated.")

    rc = _call_with_retry  # shorthand
    max_attempts   = args.max_attempts
    retry_delay    = args.retry_delay
    max_edit_retries = 5

    # ── Edit-based workflow with retry on expiry ──────────────────────────────
    # If the edit expires mid-workflow, the outer loop creates a fresh edit and
    # replays all steps (upload, track, listings, commit).
    for edit_attempt in range(1, max_edit_retries + 1):
        try:
            # Step 1 — Create edit
            print("Creating edit...")
            edit_id = rc(create_edit, token_manager, args.package_name,
                         max_attempts=max_attempts, retry_delay=retry_delay)

            # Step 2 — Upload the AAB, or keep the one Google Play already has
            if aab_file:
                print(f"Uploading AAB ({aab_file})...")
                version_code = rc(upload_aab, token_manager, args.package_name,
                                  edit_id, aab_file,
                                  max_attempts=max_attempts, retry_delay=retry_delay)
            else:
                version_code = args.version_code
                print(f"Using the bundle with versionCode {version_code}, "
                      f"already in Google Play.")

            # Step 3 — Set track
            print(f"Setting track '{args.track}'...")
            rc(set_track, token_manager, args.package_name, edit_id,
               args.track, version_code, args.app_version, release_notes,
               max_attempts=max_attempts, retry_delay=retry_delay)

            # Step 4 — Update listings
            print("Store listings left alone." if args.skip_listings
                  else "Updating store listings...")
            for locale, meta in [] if args.skip_listings else sorted(locales.items()):
                title = meta.get("title") or ""
                short_desc = meta.get("short_description") or ""
                full_desc  = meta.get("full_description") or ""
                if not any([title, short_desc, full_desc]):
                    print(f"  Skipping listing [{locale}] (all fields empty)")
                    continue
                rc(update_listing, token_manager, args.package_name,
                   edit_id, locale, title, short_desc, full_desc,
                   max_attempts=max_attempts, retry_delay=retry_delay)

            # Step 5 — Commit. Two cases need a second attempt:
            #  * never-published ("draft") apps only accept draft releases, and
            #  * Play refuses a plain commit with "Changes cannot be sent for
            #    review automatically" when the app publishes only on a manual
            #    review request; that commit needs changesNotSentForReview=true.
            # Either way the build still lands in the Console for manual work.
            print("Committing edit...")
            sent_for_review = not args.changes_not_sent_for_review
            try:
                rc(commit_edit, token_manager, args.package_name, edit_id,
                   max_attempts=max_attempts, retry_delay=retry_delay,
                   changes_not_sent_for_review=args.changes_not_sent_for_review)
            except RuntimeError as exc:
                message = str(exc)
                if "draft app" in message.lower():
                    print("\nApp is still in draft state (never published); "
                          "retrying with a draft release ...")
                    rc(set_track, token_manager, args.package_name, edit_id,
                       args.track, version_code, args.app_version, release_notes,
                       max_attempts=max_attempts, retry_delay=retry_delay,
                       status="draft")
                    rc(commit_edit, token_manager, args.package_name, edit_id,
                       max_attempts=max_attempts, retry_delay=retry_delay,
                       changes_not_sent_for_review=args.changes_not_sent_for_review)
                    print("\nNOTE: Draft release created. Publish the first "
                          "release manually in the Play Console; automated "
                          "rollouts work once the app is live.")
                elif "changesNotSentForReview" in message and not args.changes_not_sent_for_review:
                    # The app must not be auto-submitted; commit the same edit again
                    # with the query parameter Play asked for.
                    print("\nPlay will not send this change for review "
                          "automatically; committing with "
                          "changesNotSentForReview=true ...")
                    rc(commit_edit, token_manager, args.package_name, edit_id,
                       max_attempts=max_attempts, retry_delay=retry_delay,
                       changes_not_sent_for_review=True)
                    sent_for_review = False
                else:
                    raise

            print("\nDone -- changes committed.")
            report_next_step(args.track, args.app_version, sent_for_review)
            return

        except EditExpiredError:
            if edit_attempt < max_edit_retries:
                print(f"\nEdit expired (attempt {edit_attempt}/"
                      f"{max_edit_retries}), creating a fresh edit and "
                      f"retrying ...\n")
            else:
                sys.exit(
                    f"Edit expired after {max_edit_retries} retries. "
                    f"Aborting."
                )

        except RuntimeError as exc:
            if "409" in str(exc):
                sys.exit(
                    f"Duplicate version code error: your AAB's versionCode has "
                    f"already been used in a previous committed release. "
                    f"Please increment the versionCode in your Android app and "
                    f"rebuild.\n\nDetails: {exc}"
                )
            raise


if __name__ == "__main__":
    main()
