#!/bin/bash
# 외부 공유용 폴더를 만든다: dist/<버전>/
#   공증하고 스테이플한 DMG, 설치 안내, 라이선스, 소스 묶음, SHA-256
# 디버그 기호(dSYM)는 빌드한 맥의 경로가 들어 있어 dist/내부용/에 따로 둔다 (공유하지 않는다)
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/Retouch.app
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="build/Retouch-$VERSION.dmg"
[ -f "$DMG" ] || { echo "DMG가 없음: $DMG" >&2; exit 1; }
xcrun stapler validate "$DMG" >/dev/null || { echo "DMG에 공증 티켓이 없음. scripts/notarize.sh dmg" >&2; exit 1; }
spctl -a -t open --context context:primary-signature "$DMG"

OUT="dist/$VERSION"
rm -rf "$OUT"; mkdir -p "$OUT" dist/내부용
cp "$DMG" "$OUT/"
sed "s/__VERSION__/$VERSION/g" "Release/설치 안내.md" > "$OUT/설치 안내.md"
cp LICENSE NOTICE "$OUT/"

# 소스: 깃 작업 트리가 깨끗하면 커밋 그대로(git archive), 아니면 넣을 것만 골라 묶는다
# (빌드 캐시 폴더는 이름이 여럿이라 빼는 방식은 새기 쉽다)
if git rev-parse --is-inside-work-tree >/dev/null 2>&1 && [ -z "$(git status --porcelain)" ]; then
  git archive --format=tar.gz --prefix="Retouch-$VERSION/" -o "$OUT/Retouch-$VERSION-source.tar.gz" HEAD
  echo "소스 묶음: 커밋 $(git rev-parse --short HEAD)"
else
  echo "깃 작업 트리가 깨끗하지 않아 파일 목록으로 묶습니다" >&2
  SRC=(Package.swift Sources Tests Recordings Resources scripts Release docs README.md README.ko.md CHANGELOG.md LICENSE NOTICE .gitignore)
  [ -f Package.resolved ] && SRC+=(Package.resolved)
  COPYFILE_DISABLE=1 tar -czf "$OUT/Retouch-$VERSION-source.tar.gz" --no-mac-metadata --exclude '.DS_Store' \
    -s ",^,Retouch-$VERSION/," "${SRC[@]}"
fi

(cd "$OUT" && shasum -a 256 "Retouch-$VERSION.dmg" "Retouch-$VERSION-source.tar.gz" > SHA256SUMS.txt)

# dSYM은 내부용으로
if [ -d build/dSYMs ]; then
  rm -f "dist/내부용/Retouch-$VERSION-dSYMs.zip"
  ditto -c -k --keepParent build/dSYMs "dist/내부용/Retouch-$VERSION-dSYMs.zip"
fi

# 공유 파일에 이 맥의 홈 폴더 경로가 섞이지 않았는지 본다 (압축을 풀어서)
CHECK="$(mktemp -d)"
tar -xzf "$OUT/Retouch-$VERSION-source.tar.gz" -C "$CHECK"
MNT="$CHECK/mnt"; mkdir -p "$MNT"
hdiutil attach "$OUT/Retouch-$VERSION.dmg" -nobrowse -noautoopen -readonly -mountpoint "$MNT" >/dev/null
LEAK="$(grep -r -a -l -F "$HOME" "$CHECK" "$OUT"/*.md "$OUT"/*.txt 2>/dev/null || true)"
hdiutil detach "$MNT" -quiet
rm -rf "$CHECK"
if [ -n "$LEAK" ]; then echo "공유 파일에 홈 폴더 경로가 있음:" >&2; echo "$LEAK" >&2; exit 1; fi

echo "공유용 폴더: $(pwd)/$OUT"
ls -la "$OUT"
