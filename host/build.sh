#!/bin/bash
# 在 Mac 上跑：编译 release 并组装 host/build/PocketDeck.app。
# 环境变量：PD_SIGN_ID（签名身份，可选；不设就 ad-hoc 签名）。
set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"
REPO="$(cd .. && pwd)"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/PocketDeck"

APP="$HERE/build/PocketDeck.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PocketDeck"
cp "$REPO/protocol/keycodes.json" "$APP/Contents/Resources/keycodes.json"
cp -R "$REPO/panels" "$APP/Contents/Resources/panels"
cp -R "$REPO/host/locales" "$APP/Contents/Resources/locales"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>me.ariaki.pocketdeck</string>
  <key>CFBundleName</key><string>PocketDeck</string>
  <key>CFBundleDisplayName</key><string>PocketDeck</string>
  <key>CFBundleExecutable</key><string>PocketDeck</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>0.1.0</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleAllowMixedLocalizations</key><true/>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

if [ -n "${PD_SIGN_ID:-}" ]; then
  codesign --force --options runtime --sign "$PD_SIGN_ID" --identifier me.ariaki.pocketdeck "$APP"
else
  codesign --force --sign - --identifier me.ariaki.pocketdeck "$APP"
fi
codesign --verify --strict "$APP"
echo "built $APP"
