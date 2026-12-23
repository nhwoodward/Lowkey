#!/bin/zsh
set -euo pipefail

# Build a downloadable Lowkey.app archive. By default this produces an
# ad-hoc-signed build, which is useful for testing. Release CI can provide a
# Developer ID identity and notarization credentials through environment
# variables (see .github/workflows/release.yml).

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
REQUESTED="${LOWKEY_VERSION:-$VERSION}"
if [[ "${REQUESTED#v}" != "$VERSION" ]]; then
    echo "Version $REQUESTED does not match Info.plist ($VERSION)." >&2
    exit 1
fi
ARCH="${LOWKEY_ARCH:-$(uname -m)}"
OUTPUT="${LOWKEY_OUTPUT_DIR:-$ROOT/dist/release/$VERSION}"
APP="$ROOT/dist/archive-$ARCH/Lowkey.app"
ZIP="$OUTPUT/Lowkey-$ARCH.zip"
IDENTITY="${LOWKEY_SIGNING_IDENTITY:-}"
"$ROOT/Scripts/bundle.sh" --archive
mkdir -p "$OUTPUT"

# ditto --keepParent preserves the .app bundle as the single item in the zip.
# Disable AppleDouble metadata files so the archive contains only Lowkey.app.
rm -f "$ZIP" "$ZIP.sha256"
COPYFILE_DISABLE=1 ditto -c -k --norsrc --keepParent "$APP" "$ZIP"

# A notarized app must be stapled before the final archive is generated.
if [[ -n "${LOWKEY_NOTARY_APPLE_ID:-}" || -n "${LOWKEY_NOTARY_TEAM_ID:-}" || -n "${LOWKEY_NOTARY_PASSWORD:-}" ]]; then
    if [[ -z "${LOWKEY_NOTARY_APPLE_ID:-}" || -z "${LOWKEY_NOTARY_TEAM_ID:-}" || -z "${LOWKEY_NOTARY_PASSWORD:-}" ]]; then
        echo "Notarization requires LOWKEY_NOTARY_APPLE_ID, LOWKEY_NOTARY_TEAM_ID, and LOWKEY_NOTARY_PASSWORD." >&2
        exit 1
    fi
    if [[ -z "$IDENTITY" ]]; then
        echo "Notarization requires a Developer ID signing identity." >&2
        exit 1
    fi

    echo "Submitting to Apple for notarization"
    xcrun notarytool submit "$ZIP" \
        --apple-id "$LOWKEY_NOTARY_APPLE_ID" \
        --team-id "$LOWKEY_NOTARY_TEAM_ID" \
        --password "$LOWKEY_NOTARY_PASSWORD" \
        --wait
    xcrun stapler staple "$APP"
    rm -f "$ZIP"
    COPYFILE_DISABLE=1 ditto -c -k --norsrc --keepParent "$APP" "$ZIP"
fi

( cd "$OUTPUT" && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256" )
echo "Built $ZIP"
