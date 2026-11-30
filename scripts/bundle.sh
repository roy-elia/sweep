#!/bin/zsh
# Builds a release binary and wraps it in dist/Sweep.app (signed with .signing when present, else ad-hoc).
set -euo pipefail
cd "${0:a:h}/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Sweep"
APP="dist/Sweep.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Sound effects made by scripts/make_sounds.py.
cp -R Resources/Sounds "$APP/Contents/Resources/Sounds"
# Optional owner-supplied art pack (see docs/asset-pack.md), when present.
[ -d Resources/Licensed ] && cp -R Resources/Licensed "$APP/Contents/Resources/Licensed"
# App icon, drawn by scripts/make-icon.swift.
cp Assets/Sweep.icns "$APP/Contents/Resources/Sweep.icns"
cp "$BIN" "$APP/Contents/MacOS/Sweep"
# The optional read-only system helper; Settings installs it into /Library when asked.
mkdir -p "$APP/Contents/Library/LaunchServices"
cp "$(dirname "$BIN")/SweepHelper" "$APP/Contents/Library/LaunchServices/local.sweep.helper"
# The browser extension and its native messaging host (Browser Tabs).
mkdir -p "$APP/Contents/Helpers"
cp "$(dirname "$BIN")/SweepBrowserHost" "$APP/Contents/Helpers/sweep-browser-host"
cp -R Resources/BrowserExtension "$APP/Contents/Resources/BrowserExtension"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Sweep</string>
  <key>CFBundleIdentifier</key><string>local.sweep</string>
  <key>CFBundleName</key><string>Sweep</string>
  <key>CFBundleDisplayName</key><string>Sweep</string>
  <key>CFBundleIconFile</key><string>Sweep</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.11.0</string>
  <key>CFBundleVersion</key><string>11</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPhotoLibraryUsageDescription</key><string>Sweep looks for duplicate and similar pictures in your Photos library. Pictures you remove go to Recently Deleted in Photos.</string>
  <key>NSAppleEventsUsageDescription</key><string>Sweep asks System Events for your login items, Finder to empty the Trash, and your browsers for their open tabs.</string>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>local.sweep</string>
    <key>CFBundleURLSchemes</key><array><string>sweep</string></array>
  </dict></array>
  <key>NSServices</key>
  <array><dict>
    <key>NSMenuItem</key><dict><key>default</key><string>Remove with Sweep</string></dict>
    <key>NSMessage</key><string>uninstallWithSweep</string>
    <key>NSPortName</key><string>Sweep</string>
    <key>NSRequiredContext</key><dict/>
    <key>NSSendFileTypes</key><array><string>com.apple.application-bundle</string></array>
  </dict></array>
</dict>
</plist>
PLIST

# Extended attributes make macOS reject the enclosing app signature.
/usr/bin/xattr -cr "$APP"

# Sign with the project's own self-signed certificate when it exists (.signing, not in git), so the code
# requirement stays the same across builds and macOS keeps permissions such as Full Disk Access.
# Without it, fall back to ad-hoc signing (permissions then reset on every build).
KC="$PWD/.signing/sweep.keychain-db"
if [ -f "$KC" ]; then
  security unlock-keychain -p sweep "$KC"
  # The certificate is self-signed, so it is found by its hash rather than its name.
  ID=$(security find-identity -p codesigning "$KC" | awk '/Sweep Local Signing/ { print $2; exit }')
  # codesign only looks in the search list: add the project keychain for this one call, then put the list back.
  OLD=("${(@f)$(security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//')}")
  security list-keychains -d user -s "${OLD[@]}" "$KC"
  codesign --force --keychain "$KC" --identifier local.sweep.helper --options runtime --sign "$ID" "$APP/Contents/Library/LaunchServices/local.sweep.helper" || STATUS=$?
  [ "${STATUS:-0}" = 0 ] && { codesign --force --keychain "$KC" --identifier local.sweep.browser-host --options runtime --sign "$ID" "$APP/Contents/Helpers/sweep-browser-host" || STATUS=$?; }
  [ "${STATUS:-0}" = 0 ] && { codesign --force --keychain "$KC" --identifier local.sweep --sign "$ID" "$APP" || STATUS=$?; }
  security list-keychains -d user -s "${OLD[@]}"
  [ "${STATUS:-0}" = 0 ] || exit "$STATUS"
else
  codesign --force --sign - "$APP/Contents/Library/LaunchServices/local.sweep.helper"
  codesign --force --sign - "$APP/Contents/Helpers/sweep-browser-host"
  codesign --force --sign - "$APP"
fi
echo "Built $APP"
