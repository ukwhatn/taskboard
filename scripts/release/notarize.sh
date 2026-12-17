#!/bin/bash
# 公証に出して結果を待ち、通ったら staple する。通らなければ公証の記録（断られたファイルと理由）を出して止まる。
# notarytool submit --wait は、断られても（Invalid）終了コード 0 を返す（2026-12-17 に実測。次の staple が 65 で落ちるだけで、理由はログに出なかった）。
#
#   scripts/release/notarize.sh <出すファイル（zip・dmg）> [staple する先（省くと出したファイル）]
#   環境変数: NOTARY_KEY_FILE（.p8 のパス）・NOTARY_KEY_ID・NOTARY_ISSUER_ID
set -euo pipefail
file=$1
target=${2:-$1}
auth=(--key "$NOTARY_KEY_FILE" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
result=$(xcrun notarytool submit "$file" "${auth[@]}" --wait --timeout 30m --output-format json)
# 結果の JSON は 1 行（進みの表示が混じっても、JSON の行だけを読む）
field() { python3 -c 'import json, sys; line = [l for l in sys.argv[1].splitlines() if l.startswith("{")][-1]; print(json.loads(line).get(sys.argv[2], ""))' "$result" "$1"; }
id=$(field id) || { echo "$result"; exit 1; }
status=$(field status)
echo "公証: ${status}（${id}）"
if [ "$status" != "Accepted" ]; then
    [ -n "$id" ] && xcrun notarytool log "$id" "${auth[@]}"
    exit 1
fi
xcrun stapler staple "$target"
