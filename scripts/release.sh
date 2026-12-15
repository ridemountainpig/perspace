#!/bin/bash
# Cut a release that Sparkle can deliver: ./scripts/release.sh 0.2.0
#
# 1. Writes the version into Resources/Info.plist (CFBundleShortVersionString and CFBundleVersion; Sparkle compares
#    CFBundleVersion, so it must grow with every release). Commit that change.
# 2. Builds, signs, and notarizes build/Perspace-<version>.dmg with make-dmg.sh.
# 3. Signs the DMG with the Sparkle EdDSA key and writes build/appcast/appcast.xml with Sparkle's generate_appcast.
# 4. Creates a *draft* GitHub release v<version> with the DMG, its .sha256, and appcast.xml (needs the gh CLI).
#    Publishing the draft is what makes the update go live: the app reads
#    https://github.com/ridemountainpig/perspace/releases/latest/download/appcast.xml,
#    so every release must carry its own appcast.xml.
#
# Needs:
#   DEVELOPER_ID        e.g. "Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE      a keychain profile made with: xcrun notarytool store-credentials <name>
#   The Sparkle private key, either in the login keychain (where generate_keys put it) or, for CI,
#   in SPARKLE_PRIVATE_KEY (the contents of the file exported with: generate_keys -x <file>).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "usage: $0 <version>   e.g. $0 0.2.0" >&2
    exit 1
fi
: "${DEVELOPER_ID:?Set DEVELOPER_ID: Sparkle updates must be signed with your Developer ID}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE: updates must be notarized, or Gatekeeper blocks them}"

PLIST="Resources/Info.plist"
if /usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$PLIST" | grep -q '^REPLACE'; then
    echo "error: SUPublicEDKey in $PLIST is still a placeholder; run Sparkle's generate_keys and paste the public key." >&2
    exit 1
fi

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$PLIST"

./scripts/make-dmg.sh

DMG="build/Perspace-$VERSION.dmg"
TAG="v$VERSION"

# Sparkle's command line tools ship inside the SwiftPM artifact (swift build has fetched it by now)
BIN=".build/artifacts/sparkle/Sparkle/bin"
if [[ ! -x "$BIN/generate_appcast" ]]; then
    echo "error: $BIN/generate_appcast not found; run swift package resolve first." >&2
    exit 1
fi

# One archive per appcast: the feed only needs the newest version, and no old archives means no delta updates to host
OUT="build/appcast"
rm -rf "$OUT"
mkdir -p "$OUT"
cp "$DMG" "$OUT/"
ARGS=(--download-url-prefix "https://github.com/ridemountainpig/perspace/releases/download/$TAG/")
if [[ -n "${SPARKLE_PRIVATE_KEY:-}" ]]; then
    printf '%s' "$SPARKLE_PRIVATE_KEY" | "$BIN/generate_appcast" --ed-key-file - "${ARGS[@]}" "$OUT"
else
    "$BIN/generate_appcast" "${ARGS[@]}" "$OUT"
fi
echo "Appcast: $OUT/appcast.xml"

if command -v gh >/dev/null; then
    gh release create "$TAG" --draft --title "Perspace $VERSION" --generate-notes \
        "$DMG" "$DMG.sha256" "$OUT/appcast.xml"
    echo "Created a draft release $TAG. Review the notes and publish it to ship the update."
else
    echo "gh not found: create release $TAG by hand and attach $DMG, $DMG.sha256, and $OUT/appcast.xml."
fi
echo "Don't forget to commit the version change in $PLIST."
