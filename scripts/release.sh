#!/bin/bash
# Cut a release that Sparkle can deliver: ./scripts/release.sh 0.2.0
#
# 1. Writes the version into Resources/Info.plist (CFBundleShortVersionString and CFBundleVersion; Sparkle compares
#    CFBundleVersion, so it must grow with every release) and commits it as "chore(release): <version>".
# 2. Builds, signs, and notarizes build/Perspace-<version>.dmg with make-dmg.sh.
# 3. Signs the DMG with the Sparkle EdDSA key and writes build/appcast/appcast.xml with Sparkle's generate_appcast.
# 4. Pushes the version commit and creates a *draft* GitHub release v<version> on it, with the DMG, its .sha256, and
#    appcast.xml (needs the gh CLI). Publishing the draft is what makes the update go live: the app reads
#    https://github.com/ridemountainpig/perspace/releases/latest/download/appcast.xml,
#    so every release must carry its own appcast.xml.
#
# Run it from a clean checkout of the branch you release from (main). If a step fails after the version commit,
# fix the cause and run the same command again: the commit is reused, not made twice.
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
command -v gh >/dev/null || { echo "error: the gh CLI is needed to create the release." >&2; exit 1; }

PLIST="Resources/Info.plist"
TAG="v$VERSION"
if /usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$PLIST" | grep -q '^REPLACE'; then
    echo "error: SUPublicEDKey in $PLIST is still a placeholder; run Sparkle's generate_keys and paste the public key." >&2
    exit 1
fi
# The release is built from HEAD, so HEAD must be exactly what gets committed and tagged
if [[ -n "$(git status --porcelain)" ]]; then
    echo "error: the working tree has uncommitted changes; commit or stash them first." >&2
    exit 1
fi
if git ls-remote --exit-code --tags origin "refs/tags/$TAG" >/dev/null; then
    echo "error: tag $TAG already exists on GitHub." >&2
    exit 1
fi
CURRENT="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
if [[ "$CURRENT" != "$VERSION" && "$(printf '%s\n%s\n' "$CURRENT" "$VERSION" | sort -V | tail -1)" != "$VERSION" ]]; then
    echo "error: $VERSION is lower than the current version $CURRENT; Sparkle would never offer it." >&2
    exit 1
fi

# Edit the two <string> values in place: PlistBuddy rewrites the whole file (tabs, key order) and drops its comments
if [[ "$CURRENT" != "$VERSION" ]]; then
    for KEY in CFBundleShortVersionString CFBundleVersion; do
        perl -0pi -e "s#(<key>$KEY</key>\\s*<string>)[^<]*(</string>)#\${1}$VERSION\${2}#" "$PLIST"
        [[ "$(/usr/libexec/PlistBuddy -c "Print :$KEY" "$PLIST")" == "$VERSION" ]] || {
            echo "error: couldn't set $KEY in $PLIST." >&2; exit 1; }
    done
    git commit -q -m "chore(release): $VERSION" -- "$PLIST"
    echo "Committed the version change: $(git log -1 --format='%h %s')"
fi

./scripts/make-dmg.sh

DMG="build/Perspace-$VERSION.dmg"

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

# Tag the commit the DMG was built from, not whatever the remote branch points at
git push -q origin HEAD
gh release create "$TAG" --draft --target "$(git rev-parse HEAD)" --title "Perspace $VERSION" --generate-notes \
    "$DMG" "$DMG.sha256" "$OUT/appcast.xml"
echo "Created a draft release $TAG. Review the notes and publish it to ship the update."
