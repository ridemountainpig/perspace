#!/bin/bash
# Sign build/Perspace.app from the inside out: Sparkle's helpers, then Sparkle.framework, then the app itself.
# (Not --deep: that would re-sign Sparkle's helpers with the app's entitlements, which Apple and Sparkle advise against.)
#
# Usage: ./scripts/sign-app.sh <identity> [app]
#   identity  "-" for an ad-hoc signature (local builds), or e.g. "Developer ID Application: Your Name (TEAMID)",
#             which also turns on the hardened runtime and a secure timestamp, as notarization requires.
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY="${1:?usage: sign-app.sh <identity> [app]}"
APP="${2:-build/Perspace.app}"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"

if [[ "$IDENTITY" == "-" ]]; then
    OPTS=(--force --sign -)
else
    OPTS=(--force --options runtime --timestamp --sign "$IDENTITY")
fi

if [[ -d "$SPARKLE" ]]; then
    codesign "${OPTS[@]}" "$SPARKLE/Versions/Current/Autoupdate"
    codesign "${OPTS[@]}" "$SPARKLE/Versions/Current/Updater.app"
    codesign "${OPTS[@]}" "$SPARKLE"
fi
codesign "${OPTS[@]}" --entitlements Resources/Perspace.entitlements "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
