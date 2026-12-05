#!/bin/bash
# Build a release zip: ./scripts/package-release.sh
# Output: build/Perspace-<version>.zip and its .sha256 next to it.
#
# Without signing credentials it ships the ad-hoc signed app from make-app.sh (users will see a Gatekeeper warning).
# To sign and notarize, set:
#   DEVELOPER_ID    e.g. "Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE  a keychain profile made with: xcrun notarytool store-credentials <name>
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/make-app.sh

APP="build/Perspace.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
ZIP="build/Perspace-$VERSION.zip"
rm -f "$ZIP" "$ZIP.sha256"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
    echo "Signing with: $DEVELOPER_ID"
    codesign --force --deep --options runtime --timestamp \
        --entitlements Resources/Perspace.entitlements \
        --sign "$DEVELOPER_ID" "$APP"
    codesign --verify --strict --verbose=2 "$APP"

    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        echo "Notarizing…"
        ditto -c -k --keepParent "$APP" "build/notarize.zip"
        xcrun notarytool submit "build/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
        rm -f "build/notarize.zip"
        xcrun stapler staple "$APP"
        spctl --assess --type execute --verbose "$APP"
    else
        echo "warning: NOTARY_PROFILE not set; the app is signed but not notarized." >&2
    fi
else
    echo "warning: DEVELOPER_ID not set; shipping an ad-hoc signed app (Gatekeeper will warn on first launch)." >&2
fi

ditto -c -k --keepParent "$APP" "$ZIP"
(cd build && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")
echo "Done: $ZIP"
cat "$ZIP.sha256"
