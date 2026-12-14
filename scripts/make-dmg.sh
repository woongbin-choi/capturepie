#!/bin/bash
# 배포용 dist/LassoCap.dmg 를 만든다.
# - Developer ID 로 서명 + Apple 공증(notarize) + 공증 결과 붙이기(staple)
#   → 업데이트해도 화면 기록 권한이 유지되고, 처음 열 때 "확인되지 않은 개발자" 경고가 없다.
# - 공증 로그인 정보는 미리 키체인에 저장해 둔다:
#     xcrun notarytool store-credentials lassocap --apple-id <Apple ID> --team-id <팀 ID>
#   (프로필 이름을 바꾸려면 NOTARY_PROFILE 로 지정)
# - 열면 LassoCap.app 과 Applications 바로가기가 보이는 DMG
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${NOTARY_PROFILE:-lassocap}"
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ {print $2; exit}')}"
if [ -z "$IDENTITY" ]; then
  echo "Developer ID Application 인증서가 키체인에 없습니다." >&2
  exit 1
fi

SIGN_IDENTITY="$IDENTITY" HARDENED=1 scripts/make-app.sh

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# 1) 앱 공증 → 앱에 공증 결과를 붙인다 (설치 후 오프라인에서도 경고 없이 열림)
ditto -c -k --keepParent dist/LassoCap.app "$WORK/LassoCap.zip"
xcrun notarytool submit "$WORK/LassoCap.zip" --keychain-profile "$PROFILE" --wait
xcrun stapler staple dist/LassoCap.app

# 2) DMG 만들기 → 서명 → 공증 → 붙이기
mkdir "$WORK/stage"
ditto dist/LassoCap.app "$WORK/stage/LassoCap.app"
ln -s /Applications "$WORK/stage/Applications"
rm -f dist/LassoCap.dmg
hdiutil create -volname LassoCap -srcfolder "$WORK/stage" -ov -format UDZO dist/LassoCap.dmg >/dev/null
codesign --force --sign "$IDENTITY" --timestamp dist/LassoCap.dmg
xcrun notarytool submit dist/LassoCap.dmg --keychain-profile "$PROFILE" --wait
xcrun stapler staple dist/LassoCap.dmg

spctl -a -t open --context context:primary-signature -v dist/LassoCap.dmg
spctl -a -t exec -v dist/LassoCap.app
echo "완료: dist/LassoCap.dmg"
