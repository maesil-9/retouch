#!/bin/bash
# Retouch.app을 조립하고 서명한다. 실행하지는 않는다.
#   scripts/build-app.sh                      개발 빌드 (이 맥의 아키텍처, Apple Development 서명)
#   UNIVERSAL=1 scripts/build-app.sh          배포용 (arm64 + x86_64)
#   IDENTITY="Developer ID Application: …"    서명 인증서를 직접 고를 때 (IDENTITY=- 는 임시 서명)
#   VERSION=1.0.13 BUILD=18                   번들 버전
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-1.0.13}"
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"
OUT=build
APP="$OUT/Retouch.app"

ARCHS=()
if [ -n "${UNIVERSAL:-}" ]; then ARCHS=(--arch arm64 --arch x86_64); fi
mkdir -p "$OUT"
# 빌드가 실패하면 여기서 멈춘다. 예전 실행 파일로 앱을 조립하지 않게
if ! swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} > "$OUT/build.log" 2>&1; then
  grep -E 'error:' "$OUT/build.log" | sed 's/\x1b\[[0-9;]*m//g' | sort -u >&2
  echo "빌드 실패: $OUT/build.log" >&2
  exit 1
fi
BIN="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)"
for p in RetouchApp RetouchCore retouch; do
  [ -x "$BIN/$p" ] || { echo "빌드 결과가 없음: $p" >&2; exit 1; }
done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/LaunchAgents" "$APP/Contents/Resources"
cp "$BIN/RetouchApp" "$BIN/RetouchCore" "$BIN/retouch" "$APP/Contents/MacOS/"
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/$BUILD/g" Resources/Info.plist > "$APP/Contents/Info.plist"
cp Resources/local.retouch.core.plist "$APP/Contents/Library/LaunchAgents/"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp LICENSE NOTICE "$APP/Contents/Resources/"
# 화면 문자열 (한국어가 원문, 영어 번역). 코어와 명령줄 도구도 같은 번들이라 이것을 함께 쓴다
for t in Localizable InfoPlist; do
  xcrun xcstringstool compile "Resources/$t.xcstrings" --output-directory "$APP/Contents/Resources" >/dev/null
done
plutil -lint "$APP/Contents/Info.plist" "$APP/Contents/Library/LaunchAgents/local.retouch.core.plist" >/dev/null

if [ -z "${IDENTITY:-}" ]; then
  IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/{print $2; exit}')"
  [ -z "$IDENTITY" ] && IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')"
fi
if [ -z "$IDENTITY" ]; then
  # 인증서가 없으면 임시 서명. 팀 ID가 없어 XPC 서명 확인은 건너뛰고, 다시 빌드할 때마다 손쉬운 사용 권한을 새로 줘야 할 수 있다
  echo "서명 인증서가 없어 임시(ad hoc) 서명을 씁니다" >&2
  IDENTITY="-"
fi
# 디버그 기호는 dSYM으로 따로 남기고 실행 파일에서 지운다. 빌드한 맥의 경로(사용자 이름)가 배포 파일에 남지 않게
DSYM="$OUT/dSYMs"
rm -rf "$DSYM"; mkdir -p "$DSYM"
for f in RetouchApp RetouchCore retouch; do
  dsymutil "$APP/Contents/MacOS/$f" -o "$DSYM/$f.dSYM" 2>/dev/null || true
  strip -S -x "$APP/Contents/MacOS/$f"
done
if grep -q -a "$HOME" "$APP/Contents/MacOS/"*; then echo "실행 파일에 홈 폴더 경로가 남아 있음" >&2; exit 1; fi

TS="--timestamp=none"
case "$IDENTITY" in "Developer ID Application"*) TS="--timestamp" ;; esac
SIGN=(codesign --force --options runtime "$TS" -s "$IDENTITY" --entitlements Resources/Retouch.entitlements)
# 안쪽부터 서명한다. 식별자는 XPC 요구사항(CodeIdentity.peerRequirement)과 맞아야 한다
"${SIGN[@]}" -i local.retouch.cli "$APP/Contents/MacOS/retouch"
"${SIGN[@]}" -i local.retouch.core "$APP/Contents/MacOS/RetouchCore"
"${SIGN[@]}" -i local.retouch.Retouch "$APP"
codesign --verify --deep --strict "$APP"
echo "빌드 완료: $(pwd)/$APP ($VERSION, $BUILD)"
for f in retouch RetouchCore; do
  printf '  %-12s ' "$f"; codesign -dv "$APP/Contents/MacOS/$f" 2>&1 | sed -n 's/^Identifier=//p'
done
