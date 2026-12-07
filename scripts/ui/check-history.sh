#!/bin/bash
# Mac の戻る・進む（ツールバーの左上と［移動］の ⌃⌘← ⌃⌘→）が、開いた場所を順に戻り、進めることを、
# 架空のデータ（demo+demo-laptop）で確かめ、ボタンの見た目を $out/history-*.png に撮る（docs/app/home.md「戻る・進む」）。
# 場所の変化は 0.4 秒まとめてから履歴に積むので、移るたびに 1 秒待つ。先に scripts/build-mac.sh でビルドしておく
#
#   scripts/ui/check-history.sh     PORT（既定 5792）、OUT（既定 .build/ui）
set -uo pipefail
SCENARIO=${SCENARIO-demo+demo-laptop}
source "$(dirname "$0")/lib.sh"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2（期待: $3）"; fails=$((fails + 1)); fi; }
# 今の場所（サイドバー・タスク）と、戻る・進むの件数
place() { ui_get /state | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["sidebar"], d.get("selectedTask"))'; }
counts() { ui_get /state | python3 -c 'import json,sys; h=json.load(sys.stdin)["history"]; print(h["back"], h["forward"])'; }
go() { ui_post /navigate "{\"url\": \"$1\"}" >/dev/null; sleep 1; }
key() { ui_post /key "{\"key\": \"$1\", \"modifiers\": [\"control\", \"command\"]}" >/dev/null; sleep 1; }

ui_launch
ui_frame 1200 700
check "初めは戻る先も進む先も無い" "$(counts)" "0 0"
ui_capture "$out/history-initial.png"

go taskboard://task/demo-studio/214
go taskboard://task/demo-studio/216
go taskboard://unassigned/demo-studio
check "3 か所を開くと戻る先が 3 つ" "$(counts)" "3 0"
ui_capture "$out/history-after-open.png"

key left
check "⌃⌘← で 1 つ前のタスクに戻る" "$(place | cut -d' ' -f2)" "demo-studio/216"
check "戻ると進む先が 1 つ" "$(counts)" "2 1"
key left
check "もう 1 回戻るとその前のタスク" "$(place | cut -d' ' -f2)" "demo-studio/214"
key left
check "最初の場所（すべての案件）まで戻る" "$(place)" "overview None"
check "最初の場所では戻る先が無い" "$(counts)" "0 3"
ui_capture "$out/history-back.png"
key left
check "戻る先が無いときは何もしない" "$(place)" "overview None"

key right
check "⌃⌘→ で進む" "$(place | cut -d' ' -f2)" "demo-studio/214"
ui_post /menu/perform '{"title": "進む"}' >/dev/null
sleep 1
check "［移動］の［進む］でも進む" "$(place | cut -d' ' -f2)" "demo-studio/216"

go taskboard://task/demo-studio/207
check "戻った途中で別の場所を開くと進む先は消える" "$(counts)" "3 0"
ui_post /menu/perform '{"title": "戻る"}' >/dev/null
sleep 1
check "［移動］の［戻る］で戻る" "$(place | cut -d' ' -f2)" "demo-studio/216"

echo
if [ "$fails" -eq 0 ]; then echo "すべて通った"; else echo "$fails 件が通らなかった"; exit 1; fi
