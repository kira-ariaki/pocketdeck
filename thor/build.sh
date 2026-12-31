#!/bin/bash
# 在 Mac 上跑：编译 release 并组装 thor/build/PocketDeckThor.app（ad-hoc 签名）。
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
OUT="$(swift build -c release --show-bin-path)"

APP="$PWD/build/PocketDeckThor.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$OUT/PocketDeckThor" "$APP/Contents/MacOS/"
# DeckCore 的键码表和演示图；Bundle.module 在 Contents/Resources 里找它
cp -R "$OUT/PocketDeckApple_DeckCore.bundle" "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>me.ariaki.pocketdeck.thor</string>
  <key>CFBundleName</key><string>PocketDeckThor</string>
  <key>CFBundleDisplayName</key><string>PocketDeck Thor</string>
  <key>CFBundleExecutable</key><string>PocketDeckThor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>0.1.0</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

codesign --force --sign - --identifier me.ariaki.pocketdeck.thor "$APP"
codesign --verify --strict "$APP"
echo "built $APP"
