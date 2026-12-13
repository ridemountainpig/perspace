#!/bin/bash
# Build a drag-to-install DMG: ./scripts/make-dmg.sh
# Output: build/Perspace-<version>.dmg (and its .sha256 next to it).
#
# Packages build/Perspace.app (built by make-app.sh first, unless SKIP_BUILD=1) with an Applications
# shortcut on the Perspace-styled background from Resources/DMG (regenerate with scripts/make-dmg-background.mjs).
# Finder lays out the window through AppleScript, so the first run asks to let Terminal control Finder.
#
# Signing and notarizing use the same variables as package-release.sh:
#   DEVELOPER_ID    e.g. "Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE  a keychain profile made with: xcrun notarytool store-credentials <name>
set -euo pipefail
cd "$(dirname "$0")/.."

[[ "${SKIP_BUILD:-}" == 1 ]] || ./scripts/make-app.sh

APP="build/Perspace.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
VOLNAME="Perspace"
DMG="build/Perspace-$VERSION.dmg"
RW_DMG="build/Perspace-rw.dmg"

# Window layout (points). Icon centers must match scripts/make-dmg-background.mjs.
WIN_W=440
WIN_H=580
CHROME_H=96  # Finder bounds include the title bar, toolbar, and status bar (macOS 26 always shows them)
ICON_SIZE=128
CENTER_X=220
APP_Y=244
APPS_Y=460

if [[ -d "/Volumes/$VOLNAME" ]]; then
    echo "error: /Volumes/$VOLNAME is already mounted; eject it first." >&2
    exit 1
fi

# The app inside must carry the Developer ID signature with the hardened runtime too: notarization checks everything in the DMG
if [[ -n "${DEVELOPER_ID:-}" ]]; then
    echo "Signing app with: $DEVELOPER_ID"
    codesign --force --deep --options runtime --timestamp \
        --entitlements Resources/Perspace.entitlements \
        --sign "$DEVELOPER_ID" "$APP"
    codesign --verify --strict --verbose=2 "$APP"
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"; rm -f "$RW_DMG"' EXIT

# Staging folder: the app, an Applications shortcut, the hidden background, and the volume icon
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir "$STAGE/.background"
tiffutil -cathidpicheck Resources/DMG/background.png Resources/DMG/background@2x.png \
    -out "$STAGE/.background/background.tiff" 2>/dev/null
cp "$APP/Contents/Resources/AppIcon.icns" "$STAGE/.VolumeIcon.icns"

# Writable image with some headroom for Finder's .DS_Store
SIZE_MB=$(( $(du -sm "$STAGE" | cut -f1) + 20 ))
rm -f "$RW_DMG" "$DMG" "$DMG.sha256"
hdiutil create -quiet -srcfolder "$STAGE" -volname "$VOLNAME" -fs HFS+ -format UDRW -size "${SIZE_MB}m" "$RW_DMG"

DEVICE="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG" | awk '/Apple_HFS/ {print $1; exit}')"
MOUNT="/Volumes/$VOLNAME"

# Custom volume icon (SetFile ships with the Command Line Tools; skip quietly without it)
if command -v SetFile >/dev/null; then
    SetFile -a C "$MOUNT"
fi

echo "Laying out the Finder window…"
osascript <<EOF
tell application "Finder"
    tell disk "$VOLNAME"
        open
        delay 1
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 200 + $WIN_W, 120 + $WIN_H + $CHROME_H}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to $ICON_SIZE
        set text size of opts to 13
        set background picture of opts to file ".background:background.tiff"
        set position of item "Perspace.app" of container window to {$CENTER_X, $APP_Y}
        set position of item "Applications" of container window to {$CENTER_X, $APPS_Y}
        close
        -- Reopen so Finder commits the window size along with the view options
        open
        delay 1
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 200 + $WIN_W, 120 + $WIN_H + $CHROME_H}
        update without registering applications
        delay 2
        close
    end tell
end tell
EOF

# Let Finder finish writing .DS_Store before detaching
sync
sleep 1
rm -rf "$MOUNT/.fseventsd"
chmod -Rf go-w "$MOUNT" || true
hdiutil detach -quiet "$DEVICE" || { sleep 2; hdiutil detach -force -quiet "$DEVICE"; }

hdiutil convert -quiet "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
    echo "Signing DMG with: $DEVELOPER_ID"
    codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        echo "Notarizing DMG…"
        xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$DMG"
    fi
fi

(cd build && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "Done: $DMG"
cat "$DMG.sha256"
