#!/bin/zsh
set -euo pipefail

# Notarization is Apple's malware scan. It requires a paid Apple Developer
# Program membership and a "Developer ID Application" certificate.
# A free Personal Team cannot do this.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/dist/archive-$(uname -m)/Lowkey.app}"
PROFILE="${NOTARY_PROFILE:-lowkey-notary}"

if ! security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application"; then
    cat <<'EOF'
No Developer ID Application certificate on this Mac.

Hardened Runtime is already on (the local "Lowkey Local" cert).
Notarization is the extra Apple scan that lets other Macs open the app
without a right-click override. It needs:

  1. Enroll in the Apple Developer Program ($99/year)
     https://developer.apple.com/programs/
  2. In Xcode > Settings > Accounts, select your paid team and
     manage certificates > Developer ID Application
  3. Create an app-specific password at https://appleid.apple.com
  4. Store notary credentials once:
       xcrun notarytool store-credentials lowkey-notary \
         --apple-id YOUR_APPLE_ID \
         --team-id YOUR_TEAM_ID \
         --password THAT_APP_SPECIFIC_PASSWORD
  5. LOWKEY_SIGNING_IDENTITY="Developer ID Application: YOUR NAME (TEAM_ID)" ./Scripts/bundle.sh --archive
  6. ./Scripts/notarize.sh

Your free Personal Team cannot notarize. That is an Apple limit, not a
Lowkey limit.
EOF
    exit 1
fi

if [ ! -d "$APP" ]; then
    echo "Missing app bundle: $APP"
    echo "Set LOWKEY_SIGNING_IDENTITY to your Developer ID Application identity and run ./Scripts/bundle.sh --archive first."
    exit 1
fi

codesign --verify --strict --deep -R='identifier "app.lowkey.local" and anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$APP"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/Lowkey-notarize.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
ZIP="$STAGE/Lowkey.zip"
ditto -c -k --keepParent "$APP" "$ZIP"

echo "Submitting $APP to Apple notary..."
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"

xcrun stapler validate "$APP"
spctl --assess --type execute -v "$APP"
echo "Stapled and verified $APP"
