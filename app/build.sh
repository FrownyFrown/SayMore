#!/bin/sh
# 어느 작업 디렉터리에서도 실행 가능. 앱은 빌드만 하고 실행하지 않는다.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP="$ROOT/build/SayMore.app"
mkdir -p "$APP/Contents/MacOS" "$ROOT/build/module-cache"
xcrun swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete -O -target arm64-apple-macos26.0 \
  -module-cache-path "$ROOT/build/module-cache" \
  "$ROOT/app/SayMore.swift" -o "$APP/Contents/MacOS/SayMore"
if [ ! -f "$ROOT/app/icon.png" ]; then
  xcrun swift -module-cache-path "$ROOT/build/module-cache" "$ROOT/app/icon.swift" "$ROOT/app/icon.png"
fi
ICONSET="$ROOT/build/AppIcon.iconset"
mkdir -p "$ICONSET" "$APP/Contents/Resources"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$ROOT/app/icon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" "$ROOT/app/icon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.frownyfrown.saymore</string>
<key>CFBundleName</key><string>SayMore</string>
<key>CFBundleExecutable</key><string>SayMore</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.7.3</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>목소리를 글자로 바꾸려고 마이크를 씁니다</string>
<key>NSSpeechRecognitionUsageDescription</key><string>목소리를 한국어 글자로 바꾸려고 음성 인식을 씁니다</string>
</dict></plist>
PLIST
/usr/bin/plutil -lint "$APP/Contents/Info.plist"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
# 기본은 ad-hoc 서명. 개발자 인증서가 있으면 SIGN_IDENTITY="이름" sh app/build.sh
# ad-hoc 서명은 빌드마다 코드 해시가 바뀌어 macOS 권한을 다시 켜야 할 수 있다
/usr/bin/codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
/usr/bin/codesign --verify --strict "$APP"
echo "built build/SayMore.app (arm64, macOS 26+, Swift 6 strict concurrency)"
