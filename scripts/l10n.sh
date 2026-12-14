#!/bin/bash
# 화면 문자열을 소스에서 뽑아 Resources/Localizable.xcstrings에 맞춘다.
# 새 문자열은 번역이 빈 채로 들어가고, 소스에서 사라진 문자열은 지운다.
#   scripts/l10n.sh           뽑아서 맞추기
#   scripts/l10n.sh --check   번역이 빠졌거나 stale인 키가 있으면 실패
set -euo pipefail
cd "$(dirname "$0")/.."
CAT=Resources/Localizable.xcstrings
WORK=.build-l10n

if [ "${1:-}" != "--check" ]; then
  rm -rf "$WORK"
  # 실행 파일마다 따로 빌드한다. 모듈마다 main.swift가 있어 한곳에 뽑으면 서로 덮어쓴다
  for p in RetouchApp RetouchCore retouch; do
    mkdir -p "$WORK/strings/$p"
    if ! swift build --product "$p" --scratch-path "$WORK/build-$p" \
      -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$PWD/$WORK/strings/$p" \
      > "$WORK/build-$p.log" 2>&1; then
      grep -E 'error:' "$WORK/build-$p.log" | sort -u >&2
      echo "빌드 실패: $p" >&2
      exit 1
    fi
  done
  [ -f "$CAT" ] || echo '{"sourceLanguage":"ko","strings":{},"version":"1.0"}' > "$CAT"
  xcrun xcstringstool sync "$CAT" --stringsdata "$WORK"/strings/*/*.stringsdata
  # 소스에서 사라진 문자열은 번역째 지운다
  python3 -I - "$CAT" <<'PY'
import json, sys
p = sys.argv[1]
cat = json.load(open(p))
stale = [k for k, e in cat["strings"].items() if e.get("extractionState") == "stale"]
for k in stale:
    del cat["strings"][k]
if stale:
    json.dump(cat, open(p, "w"), ensure_ascii=False, indent=2, separators=(",", " : "), sort_keys=True)
    open(p, "a").write("\n")
    print(f"사라진 문자열 {len(stale)}개를 지움")
PY
fi

python3 -I - "$CAT" "$@" <<'PY'
import json, sys
cat = json.load(open(sys.argv[1]))
missing, stale = [], []
for key, entry in cat["strings"].items():
    if entry.get("shouldTranslate") is False:
        continue
    if entry.get("extractionState") == "stale":
        stale.append(key)
    en = entry.get("localizations", {}).get("en", {})
    unit = en.get("stringUnit", {})
    if unit.get("state") != "translated" and "variations" not in en:
        missing.append(key)
print(f"키 {len(cat['strings'])}개, 영어 번역 없음 {len(missing)}개, stale {len(stale)}개")
for k in missing[:20]: print("  번역 없음:", k)
for k in stale[:20]: print("  stale:", k)
sys.exit(1 if (missing or stale) and "--check" in sys.argv else 0)
PY
