#!/bin/bash
# build/Retouch.app을 끌어다 놓는 설치 창이 있는 DMG로 묶는다. 서명된 앱이 먼저 있어야 한다.
# Finder를 띄우지 않는다: 볼륨을 화면에 보이지 않게 붙이고, 창 배치(.DS_Store)는 dmg_layout.py가 쓴다.
#   IDENTITY="Developer ID Application: …"   DMG에도 서명할 때
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/Retouch.app
[ -d "$APP" ] || { echo "먼저 scripts/build-app.sh" >&2; exit 1; }
[ -f Resources/dmg/background.tiff ] || { echo "먼저 swift scripts/art/make-art.swift Resources <작업 폴더>" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
VOL=Retouch
DMG="build/Retouch-$VERSION.dmg"
TMP="$(mktemp -d)"
MNT="$TMP/mnt"
cleanup() { hdiutil detach "$MNT" -quiet 2>/dev/null || true; rm -rf "$TMP"; }
trap cleanup EXIT

STAGE="$TMP/stage"
mkdir -p "$STAGE/.background" "$MNT"
ditto "$APP" "$STAGE/Retouch.app"
ln -s /Applications "$STAGE/Applications"
cp Resources/dmg/background.tiff "$STAGE/.background/background.tiff"
cp Resources/AppIcon.icns "$STAGE/.VolumeIcon.icns"

hdiutil create -volname "$VOL" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$TMP/rw.dmg" >/dev/null
hdiutil attach "$TMP/rw.dmg" -nobrowse -noautoopen -readwrite -mountpoint "$MNT" >/dev/null
python3 -I scripts/dmg_layout.py "$MNT" --volume "$VOL" --window 660x400 --icon-size 128 \
  --background .background/background.tiff --item Retouch.app=170,212 --item Applications=490,212 \
  --dump-alias "$TMP/alias.bin"
# 볼륨 아이콘
SetFile -a C "$MNT"
if [ -n "${CHECK_ALIAS:-}" ]; then swift scripts/check_alias.swift "$TMP/alias.bin"; fi
rm -rf "$MNT/.fseventsd"
sync
hdiutil detach "$MNT" -quiet
rm -f "$DMG"
hdiutil convert "$TMP/rw.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG" >/dev/null
if [ -n "${IDENTITY:-}" ]; then codesign --force --timestamp -s "$IDENTITY" "$DMG"; fi
echo "DMG: $(pwd)/$DMG"
