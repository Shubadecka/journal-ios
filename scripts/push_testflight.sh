#!/usr/bin/env bash
#
# push_testflight.sh — build Journal Saver for a physical iPhone and upload
# the resulting .ipa to App Store Connect so it shows up in TestFlight.
#
# Runs on the Mac that has Xcode. Trigger it over SSH/VPN from anywhere —
# the iPhone plays no part in this script (that's the whole point).
#
# ── One-time setup ─────────────────────────────────────────────────────────
#  1. Paid Apple Developer Program membership, and an app record in App Store
#     Connect (appstoreconnect.apple.com → My Apps → +) whose bundle ID is
#     com.wtconservatory.journal-app (matches project.pbxproj). Xcode's
#     automatic signing registers the App ID itself on the first archive.
#
#  2. Credentials — pick ONE:
#     a) App Store Connect API key (preferred for automation):
#          appstoreconnect.apple.com → Users and Access → Integrations →
#          App Store Connect API → Team Keys → generate (role: Developer).
#          Download the .p8 (it is shown exactly once).
#            export ASC_API_KEY_ID=<Key ID>
#            export ASC_API_ISSUER_ID=<Issuer ID>
#            export ASC_API_KEY_PATH=</path/to/AuthKey_XXXX.p8>
#        (altool wants the key named AuthKey_<key ID>.p8 inside a directory
#        named by API_PRIVATE_KEYS_DIR — this script arranges that for you.)
#     b) App-specific password (appleid.apple.com → Sign-In and Security →
#        App-Specific Passwords), stored once in the login keychain:
#            security add-generic-password -a "$USER" -s asc-app-password -w
#        plus:  export APPLE_ID=you@example.com
#
#  3. Xcode on this Mac signed in to team LVQ42XNY3J (Xcode → Settings →
#     Accounts), since the build uses automatic signing.
#
# ── Usage ──────────────────────────────────────────────────────────────────
#  scripts/push_testflight.sh                 # build number = epoch seconds
#  BUILD_NUMBER=42 scripts/push_testflight.sh # pin a specific build number
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$ROOT/app/Journal.xcodeproj"
SCHEME="Journal"                      # shared scheme; product name is "Journal Saver"
WORK="$ROOT/build/TestFlight"
ARCHIVE="$WORK/Journal.xcarchive"
EXPORT_DIR="$WORK/export"

# TestFlight requires an integer build number higher than every previous
# upload of the same version. The project ships CURRENT_PROJECT_VERSION =
# 0.1.0, which Apple cannot compare, so this script overrides it at archive
# time. Epoch seconds is monotonic and collision-free; override with
# BUILD_NUMBER= if you prefer your own scheme.
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%s)}"

echo "==> Archiving (build $BUILD_NUMBER)"
rm -rf "$ARCHIVE" "$EXPORT_DIR" "$WORK/keys"
mkdir -p "$WORK"

xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
    -destination 'generic/platform=iOS' \
    -archivePath "$ARCHIVE" \
    -derivedDataPath "$WORK/DerivedData" \
    -allowProvisioningUpdates \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    archive

echo "==> Exporting signed .ipa"
cat > "$WORK/ExportOptions.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>app-store-connect</string>
    <key>signingStyle</key>
    <string>automatic</string>
</dict>
</plist>
PLIST

xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportOptionsPlist "$WORK/ExportOptions.plist" \
    -exportPath "$EXPORT_DIR" \
    -allowProvisioningUpdates

IPA="$(find "$EXPORT_DIR" -name '*.ipa' -print -quit)"
[[ -n "$IPA" ]] || { echo "export produced no .ipa — check the export step above" >&2; exit 1; }

# ── Credentials ────────────────────────────────────────────────────────────
if [[ -n "${ASC_API_KEY_PATH:-}" ]]; then
    : "${ASC_API_KEY_ID:?ASC_API_KEY_ID not set}"
    : "${ASC_API_ISSUER_ID:?ASC_API_ISSUER_ID not set}"
    mkdir -p "$WORK/keys"
    cp "$ASC_API_KEY_PATH" "$WORK/keys/AuthKey_${ASC_API_KEY_ID}.p8"
    chmod 600 "$WORK/keys/AuthKey_${ASC_API_KEY_ID}.p8"
    export API_PRIVATE_KEYS_DIR="$WORK/keys"
    AUTH=(--apiKey "$ASC_API_KEY_ID" --apiIssuer "$ASC_API_ISSUER_ID")
else
    : "${APPLE_ID:?set APPLE_ID=you@example.com (or use ASC_API_KEY_* for API-key auth)}"
    PASS="${ASC_APP_PASSWORD:-}"
    if [[ -z "$PASS" ]]; then
        PASS="$(security find-generic-password -a "$USER" -s asc-app-password -w 2>/dev/null || true)"
    fi
    if [[ -z "$PASS" && -t 0 ]]; then
        read -r -s -p "App-specific password: " PASS; echo
    fi
    [[ -n "$PASS" ]] || { echo "no app-specific password found — see setup notes at the top of this script" >&2; exit 1; }
    AUTH=(-u "$APPLE_ID" -p "$PASS")
fi

echo "==> Validating upload with Apple"
xcrun altool --validate-app -f "$IPA" -t ios "${AUTH[@]}"

echo "==> Uploading to App Store Connect / TestFlight"
xcrun altool --upload-app -f "$IPA" -t ios "${AUTH[@]}"

echo
echo "Done. Build $BUILD_NUMBER uploaded."
echo "  * Processing takes ~5-15 min: appstoreconnect.apple.com → your app → TestFlight."
echo "  * If it shows 'Missing Compliance', open the build and answer the export-"
echo "    compliance question (an app using only standard HTTPS encryption is exempt)."
echo "  * On the iPhone: open TestFlight → Journal Saver → Update."
