#!/usr/bin/env bash
# Prepares Apple code signing on a macOS runner, or cleans it up again. Used by publish-apple.yml.
#
#   bash apple-signing.sh install
#   bash apple-signing.sh remove
#
# install reads these environment variables; files are base64 text:
#   DISTRIBUTION_CERT, DISTRIBUTION_CERT_PASSWORD   Apple Distribution certificate (.p12)
#   INSTALLER_CERT, INSTALLER_CERT_PASSWORD         Mac Installer Distribution certificate (.p12), macCatalyst only
#   PROFILE, PROFILE_EXTENSION                      provisioning profile, "mobileprovision" or "provisionprofile"
# and writes to $GITHUB_ENV: SIGNING_KEYCHAIN, CODESIGN_KEY, CODESIGN_PROVISION and, with an installer certificate,
# INSTALLER_KEY. The names come from the files themselves, so they cannot differ from what was uploaded.
set -euo pipefail

keychain="$RUNNER_TEMP/apple-ci.keychain-db"
login_keychain="$HOME/Library/Keychains/login.keychain-db"
profiles="$HOME/Library/MobileDevice/Provisioning Profiles"

if [[ "${1:-}" = remove ]]; then
  security list-keychains -d user -s "$login_keychain"
  security delete-keychain "$keychain" 2>/dev/null || true
  rm -f "$profiles"/ci-signing.*
  exit 0
fi
[[ "${1:-}" = install ]] || { echo "usage: $0 install|remove" >&2; exit 2; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

password="$(openssl rand -hex 24)"
echo "::add-mask::$password"
security delete-keychain "$keychain" 2>/dev/null || true
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$password" "$keychain"

import_certificate() {
  local certificate="$1" certificate_password="$2"
  printf '%s' "$certificate" | base64 -D > "$work/cert.p12"
  security import "$work/cert.p12" -P "$certificate_password" -A -t cert -f pkcs12 -k "$keychain"
}
# The quoted names of the certificates with a private key; without -v, so the names also show when a chain is incomplete.
identities() { security find-identity "$keychain" | sed -n 's/^ *[0-9]*) [0-9A-F]* "\(.*\)".*/\1/p' | sort -u; }

import_certificate "$DISTRIBUTION_CERT" "$DISTRIBUTION_CERT_PASSWORD"
if [[ -n "${INSTALLER_CERT:-}" ]]; then
  import_certificate "$INSTALLER_CERT" "$INSTALLER_CERT_PASSWORD"
fi
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" > /dev/null
security list-keychains -d user -s "$keychain" "$login_keychain"

codesign_key="$(identities | grep -vi installer | head -1 || true)"
[[ -n "$codesign_key" ]] || { echo "::error::The distribution certificate holds no signing identity."; exit 1; }
echo "Signing identity: $codesign_key"

printf '%s' "$PROFILE" | base64 -D > "$work/profile"
security cms -D -i "$work/profile" > "$work/profile.plist"
provision="$(/usr/libexec/PlistBuddy -c 'Print :Name' "$work/profile.plist")"
echo "Provisioning profile: $provision (expires $(/usr/libexec/PlistBuddy -c 'Print :ExpirationDate' "$work/profile.plist"))"
mkdir -p "$profiles"
cp "$work/profile" "$profiles/ci-signing.$PROFILE_EXTENSION"

{
  echo "SIGNING_KEYCHAIN=$keychain"
  echo "CODESIGN_KEY=$codesign_key"
  echo "CODESIGN_PROVISION=$provision"
} >> "$GITHUB_ENV"

if [[ -n "${INSTALLER_CERT:-}" ]]; then
  installer_key="$(identities | grep -i installer | head -1 || true)"
  [[ -n "$installer_key" ]] || { echo "::error::The installer certificate holds no installer identity."; exit 1; }
  echo "Installer identity: $installer_key"
  echo "INSTALLER_KEY=$installer_key" >> "$GITHUB_ENV"
fi
