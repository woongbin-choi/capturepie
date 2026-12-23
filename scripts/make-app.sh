#!/bin/bash
# CapturePie.app 을 dist/ 에 만든다. 서명 인증서가 있으면 그걸로 서명해서
# 재빌드해도 화면 기록 권한이 풀리지 않게 한다. (SIGN_IDENTITY 로 직접 지정 가능)
set -euo pipefail
cd "$(dirname "$0")/.."

# Apple Silicon + 인텔 맥 양쪽에서 돌아가는 유니버설 바이너리
swift build -c release --arch arm64 --arch x86_64
# 결과물 위치는 Swift 버전마다 다르다. 박아 두면 예전 위치에 남은 옛 파일을 조용히 넣게 되므로 도구에 물어본다
# 소스 폴더와 빌드 대상 이름은 예전 그대로 LassoCap 이고, 앱에 넣을 때 CapturePie 로 바꾼다
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/LassoCap"
APP=dist/CapturePie.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/CapturePie"

# 앱 아이콘은 메뉴바와 같은 그림(Logo.swift)으로 그때그때 만든다
ICONS=$(mktemp -d)
trap 'rm -rf "$ICONS"' EXIT
"$BIN" --app-icon "$ICONS/AppIcon.iconset"
iconutil -c icns "$ICONS/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

# 번들 ID 는 예전 그대로 둔다. 바꾸면 쓰던 사람의 화면 기록 권한과 설정이 끊긴다
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>CapturePie</string>
  <key>CFBundleDisplayName</key><string>CapturePie</string>
  <key>CFBundleIdentifier</key><string>com.lassocap.app</string>
  <key>CFBundleExecutable</key><string>CapturePie</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION:-$(cat "$(dirname "$0")/../VERSION")}</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDesktopFolderUsageDescription</key><string>캡처와 화면 녹화 파일을 바탕화면에 저장하고 녹화 목록을 보여 줍니다.</string>
</dict>
</plist>
PLIST

# SIGN_IDENTITY=- 를 주면 인증서 없이(ad-hoc) 서명한다. 남에게 배포할 때 개인 인증서 정보를 넣지 않으려고 쓴다.
# 배포본과 같은 Developer ID 를 먼저 고른다. 다른 인증서로 서명하면 macOS 가 다른 앱으로 보아 화면 기록 권한이 풀린다.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ {id=$2; exit} /\)/ && !first {first=$2} END {print id ? id : first}')}"
if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ]; then
  # 배포용(Developer ID)은 공증 요건인 Hardened Runtime + 서명 시각 도장을 붙인다.
  if [ "${HARDENED:-0}" = "1" ]; then
    codesign --force --sign "$IDENTITY" --options runtime --timestamp "$APP"
  else
    codesign --force --sign "$IDENTITY" "$APP"
  fi
else
  echo "서명 인증서가 없어 ad-hoc 서명합니다 (재빌드마다 화면 기록 권한을 다시 줘야 할 수 있음)"
  codesign --force --sign - "$APP"
fi
echo "완료: $APP"
