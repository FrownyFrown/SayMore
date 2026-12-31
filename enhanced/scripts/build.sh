#!/bin/sh
# 어느 작업 디렉터리에서도 실행 가능. 앱은 빌드만 하고 실행하지 않는다.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP_NAME="SayMore Enhanced"
BUNDLE_ID="com.saymore.enhanced"
APP="$ROOT/build/$APP_NAME.app"
cd "$ROOT"
mkdir -p build/tmp
export TMPDIR="$ROOT/build/tmp/"
rm -rf "$APP"
cache=${SAYMORE_MODULE_CACHE:-$ROOT/build/module-cache}  # 여러 작업 폴더가 함께 쓸 때 절대 경로로 지정한다
mkdir -p "$APP/Contents/MacOS" "$cache"
# [A-Z] 는 UTF-8 로캘에서 소문자 icon.swift 까지 잡는다.
xcrun swiftc -parse-as-library -swift-version 5 -whole-module-optimization -O -target arm64-apple-macos15.0 \
  -module-cache-path "$cache" \
  -module-name SayMoreEnhanced "$ROOT"/app/[[:upper:]]*.swift -o "$APP/Contents/MacOS/$APP_NAME"
if [ ! -f "$ROOT/build/icon.png" ] || [ "$ROOT/app/icon.swift" -nt "$ROOT/build/icon.png" ]; then
  xcrun swift -module-cache-path "$cache" "$ROOT/app/icon.swift" "$ROOT/build/icon.png"
fi
ICONSET="$ROOT/build/AppIcon.iconset"
mkdir -p "$ICONSET" "$APP/Contents/Resources"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$ROOT/build/icon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" "$ROOT/build/icon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleName</key><string>$APP_NAME</string>
<key>CFBundleDisplayName</key><string>$APP_NAME</string>
<key>CFBundleExecutable</key><string>$APP_NAME</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>목소리를 글자로 바꾸려고 마이크를 씁니다</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSDocumentsFolderUsageDescription</key><string>로컬 맥락과 회의 녹음을 읽고 저장합니다.</string>
</dict></plist>
PLIST
/usr/bin/plutil -lint "$APP/Contents/Info.plist"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
RES="$APP/Contents/Resources"
mkdir -p "$RES/engine"
cp "$ROOT"/engine/*.py "$ROOT/engine/requirements.txt" "$ROOT/engine/models.json" "$ROOT/engine/bootstrap.sh" "$RES/engine/"
cp "$ROOT/LICENSE" "$ROOT/NOTICE" "$RES/"
sh scripts/sign.sh "$APP"
echo "built $APP"
