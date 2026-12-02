#!/bin/zsh
# Builds build/Ghostly.app (menu-bar app).
#   ./build.sh                      signed for this Mac (Apple Development cert if present, else ad-hoc)
#   SIGN_ID="Developer ID Application: …" ./build.sh dmg                      signed DMG
#   SIGN_ID="…" NOTARY_PROFILE=name ./build.sh dmg                            + notarized & stapled
set -e
cd "$(dirname "$0")"
VERSION=1.1
swift build -c release
.build/release/Ghostly --selftest
# Assembled outside this folder: synced folders add Finder metadata that codesign rejects.
APP="$(mktemp -d)/Ghostly.app"
# Email sign-in: put SUPABASE_URL and SUPABASE_ANON_KEY (the public key) in supabase.config. Empty = no sign-in.
SUPABASE_URL=""; SUPABASE_ANON_KEY=""
[[ -f supabase.config ]] && source ./supabase.config
if [[ "$SUPABASE_ANON_KEY" == sb_secret_* ]] || print -r -- "${SUPABASE_ANON_KEY#*.}" | cut -d. -f1 | base64 -D 2>/dev/null | grep -q service_role; then
  echo "Refusing to build: that is a secret Supabase key, not the public one." >&2; exit 1
fi
rm -rf build/Ghostly.app build/AppIcon.iconset; mkdir -p build; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Ghostly "$APP/Contents/MacOS/"
.build/release/Ghostly --export-icon build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Ghostly</string>
  <key>SupabaseURL</key><string>$SUPABASE_URL</string>
  <key>SupabaseAnonKey</key><string>$SUPABASE_ANON_KEY</string>
  <key>CFBundleIdentifier</key><string>app.ghostly.desktop</string>
  <key>CFBundleExecutable</key><string>Ghostly</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.graphics-design</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDesktopFolderUsageDescription</key><string>ClipShelf adds new screenshots saved here to your clipboard history.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>ClipShelf adds new screenshots saved here to your clipboard history.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>ClipShelf adds new screenshots saved here to your clipboard history.</string>
</dict></plist>
PLIST
xattr -cr "$APP"
# Hardened runtime (required for notarization); a real identity also gets a secure timestamp.
if [[ -n "$SIGN_ID" ]]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
else
  # A development certificate keeps macOS permission grants across rebuilds; ad-hoc signing loses them.
  DEV_ID=$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')
  codesign --force --options runtime --sign "${DEV_ID:--}" "$APP"
fi
codesign --verify --strict "$APP"
ditto "$APP" build/Ghostly.app
echo "Built build/Ghostly.app"

if [[ "$1" == "dmg" ]]; then
  STAGE=$(mktemp -d)
  cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
  DMG=build/Ghostly-$VERSION.dmg
  rm -f "$DMG"
  hdiutil create -volname Ghostly -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
  rm -rf "$STAGE"
  [[ -n "$SIGN_ID" ]] && codesign --timestamp --sign "$SIGN_ID" "$DMG"
  if [[ -n "$NOTARY_PROFILE" ]]; then
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
  fi
  echo "Built $DMG"
fi
