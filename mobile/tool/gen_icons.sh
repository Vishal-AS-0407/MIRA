#!/bin/sh
# Regenerates the Android and iOS app icons from assets/branding (macOS `sips`).
#   assets/branding/icon.png            1024 px, brand teal square with the robot (iOS + legacy Android icon)
#   assets/branding/icon_foreground.png 1024 px, robot on transparent (Android adaptive icon foreground)
# The PNGs are rendered from web/public/favicon.svg; re-render them if the logo changes.
set -e
cd "$(dirname "$0")/.."
SRC=assets/branding/icon.png
FG=assets/branding/icon_foreground.png
RES=android/app/src/main/res

# Android legacy icons (48 dp) and adaptive foregrounds (108 dp).
for pair in mdpi:48:108 hdpi:72:162 xhdpi:96:216 xxhdpi:144:324 xxxhdpi:192:432; do
  d=${pair%%:*}; rest=${pair#*:}; px=${rest%%:*}; fg=${rest#*:}
  mkdir -p "$RES/mipmap-$d"
  sips -z "$px" "$px" "$SRC" --out "$RES/mipmap-$d/ic_launcher.png" >/dev/null
  sips -z "$fg" "$fg" "$FG" --out "$RES/mipmap-$d/ic_launcher_foreground.png" >/dev/null
done
mkdir -p "$RES/mipmap-anydpi-v26"
cat > "$RES/mipmap-anydpi-v26/ic_launcher.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
</adaptive-icon>
XML
cat > "$RES/values/ic_launcher_background.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">#3DB394</color>
</resources>
XML

# iOS: every size listed in AppIcon.appiconset/Contents.json (no alpha: the source has none).
SET=ios/Runner/Assets.xcassets/AppIcon.appiconset
for spec in 20:1 20:2 20:3 29:1 29:2 29:3 40:1 40:2 40:3 60:2 60:3 76:1 76:2 83.5:2 1024:1; do
  size=${spec%%:*}; scale=${spec#*:}
  px=$(python3 -c "print(int(round($size*$scale)))")
  sips -z "$px" "$px" "$SRC" --out "$SET/Icon-App-${size}x${size}@${scale}x.png" >/dev/null
done
echo "icons generated"
