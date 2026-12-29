#!/bin/bash
# Ricostruisce il semaforo di Claude: il ricevitore dei segnali e l'app nella barra dei menu.
set -e
cd "$(dirname "$0")"
swiftc -O -Xlinker -dead_strip hook.swift -o semaforo-hook.nuovo && strip -x semaforo-hook.nuovo && mv -f semaforo-hook.nuovo semaforo-hook   # scambio istantaneo: Claude lo usa di continuo

APP="$HOME/Applications/Semaforo Claude.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -wmo -Xlinker -dead_strip app.swift -o "$APP/Contents/MacOS/Semaforo"
strip -x "$APP/Contents/MacOS/Semaforo"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.semaforo.semaforo-claude</string>
  <key>CFBundleName</key><string>Semaforo Claude</string>
  <key>CFBundleDisplayName</key><string>Semaforo Claude</string>
  <key>CFBundleExecutable</key><string>Semaforo</string>
  <key>CFBundleIconFile</key><string>Semaforo</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>4.3.1</string>
  <key>CFBundleVersion</key><string>108</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Icona dell'app (la stessa del semaforo, in grande)
TMP=$(mktemp -d)
"$APP/Contents/MacOS/Semaforo" --anteprima "$TMP/png"
mkdir -p "$TMP/Semaforo.iconset"
for s in 16 32 64 128 256 512 1024; do
  sips -s format png -z $s $((s*12/22)) "$TMP/png/verde.png" --out "$TMP/v.png" >/dev/null
  sips -p $s $s "$TMP/v.png" --out "$TMP/i_$s.png" >/dev/null
done
cp "$TMP/i_16.png" "$TMP/Semaforo.iconset/icon_16x16.png"
cp "$TMP/i_32.png" "$TMP/Semaforo.iconset/icon_16x16@2x.png"
cp "$TMP/i_32.png" "$TMP/Semaforo.iconset/icon_32x32.png"
cp "$TMP/i_64.png" "$TMP/Semaforo.iconset/icon_32x32@2x.png"
cp "$TMP/i_128.png" "$TMP/Semaforo.iconset/icon_128x128.png"
cp "$TMP/i_256.png" "$TMP/Semaforo.iconset/icon_128x128@2x.png"
cp "$TMP/i_256.png" "$TMP/Semaforo.iconset/icon_256x256.png"
cp "$TMP/i_512.png" "$TMP/Semaforo.iconset/icon_256x256@2x.png"
cp "$TMP/i_512.png" "$TMP/Semaforo.iconset/icon_512x512.png"
cp "$TMP/i_1024.png" "$TMP/Semaforo.iconset/icon_512x512@2x.png"
iconutil -c icns "$TMP/Semaforo.iconset" -o "$APP/Contents/Resources/Semaforo.icns" || true
rm -rf "$TMP"

codesign --force --sign - "$APP"
echo "Fatto: $APP"
