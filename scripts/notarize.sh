#!/bin/bash
# 공증하고 스테이플한다.
#   scripts/notarize.sh app          build/Retouch.app (zip으로 보낸다)
#   scripts/notarize.sh dmg [파일]   DMG (기본: 가장 최근 build/Retouch-*.dmg)
# 자격 증명은 키체인 프로필로 한 번 저장해 둔다 (App Store Connect 팀 API 키):
#   xcrun notarytool store-credentials retouch-notary --key AuthKey_<ID>.p8 --key-id <ID> --issuer <Issuer ID>
set -euo pipefail
cd "$(dirname "$0")/.."
PROFILE="${NOTARY_PROFILE:-retouch-notary}"
WHAT="${1:-dmg}"
case "$WHAT" in
  app) TARGET=build/Retouch.app; SUBMIT=build/Retouch-notarize.zip
       rm -f "$SUBMIT"; ditto -c -k --keepParent "$TARGET" "$SUBMIT" ;;
  dmg) TARGET="${2:-$(ls -t build/Retouch-*.dmg | head -1)}"; SUBMIT="$TARGET" ;;
  *) echo "app 또는 dmg" >&2; exit 2 ;;
esac
OUT="$(xcrun notarytool submit "$SUBMIT" --keychain-profile "$PROFILE" --wait --output-format json)"
ID="$(printf '%s' "$OUT" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["id"])')"
STATUS="$(printf '%s' "$OUT" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["status"])')"
echo "공증 $ID: $STATUS"
if [ "$STATUS" != "Accepted" ]; then
  xcrun notarytool log "$ID" --keychain-profile "$PROFILE"
  exit 1
fi
[ "$WHAT" = app ] && rm -f "$SUBMIT"
xcrun stapler staple "$TARGET"
if [ "$WHAT" = app ]; then
  spctl -a -vv -t exec "$TARGET"
else
  spctl -a -vv -t open --context context:primary-signature "$TARGET"
fi
