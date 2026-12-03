#!/bin/bash
# Mac のサイドバーの案件の開閉（全体で 1 つだけ開く）と、タスクを開いたときの追従（その案件・列を開いて行まで送る）を、
# 架空のデータ（demo+demo-laptop）で確かめ、各段を $out/sidebar-*.png に撮る（docs/app/home.md「サイドバー」）。
# 開閉は SwiftUI の状態でなく、画面の上の NSOutlineView の開き方（/outline）で見る。先に scripts/build-mac.sh でビルドしておく
#
#   scripts/ui/check-sidebar.sh     PORT（既定 5792）、OUT（既定 .build/ui）
set -uo pipefail
SCENARIO=${SCENARIO-demo+demo-laptop}
source "$(dirname "$0")/lib.sh"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2（期待: $3）"; fails=$((fails + 1)); fi; }
# 開いている案件（AppModel）と、画面の上で開いている段 1（案件）の行の数
expanded_board() { ui_get /outline | python3 -c 'import json,sys; print(json.load(sys.stdin).get("expandedBoard"))'; }
open_boards() { ui_get /outline | python3 -c 'import json,sys; print(sum(1 for r in json.load(sys.stdin)["rows"] if r["level"] == 1 and r["expanded"]))'; }
# 段 1 の n 番目（0 から）の開閉の三角を押す
click_board() {
    ui_get /outline | python3 -c "
import json,sys
rows = [r for r in json.load(sys.stdin)['rows'] if r['level'] == 1 and r['expandable']]
t = rows[$1]['triangle']; print(t['x'] + t['w'] // 2, t['y'] + t['h'] // 2)" | {
        read -r x y; ui_post /click "{\"x\": $x, \"y\": $y}" >/dev/null; }
    sleep 1
}

ui_launch
# 低い窓にして、開いた案件の行が下へはみ出す形にする
ui_frame 1200 560
check "初めはどの案件も畳む" "$(open_boards)" 0
ui_capture "$out/sidebar-initial.png"

# 計画の列のタスク（ストアフロント）を開くと、その案件が開き、行まで送る
ui_post /navigate '{"url": "taskboard://task/demo-studio/216"}' >/dev/null
sleep 1.5
check "開いたタスクの案件を開く" "$(expanded_board)" "board/demo-studio/demo-store"
check "画面の上で開いている案件は 1 つ" "$(open_boards)" 1
ui_capture "$out/sidebar-reveal.png"

# 三角で別の案件を開くと、前の案件は畳む（押す行が窓に入るよう高くする）
ui_frame 1200 1100
click_board 1
check "三角で開いた案件だけが開く" "$(open_boards)" 1
check "開いている案件が替わる" "$(expanded_board)" "board/demo-studio/demo-internal"
ui_capture "$out/sidebar-exclusive.png"

# 別のマシンの案件を選ぶと、マシンをまたいで 1 つだけ開く
ui_post /navigate '{"url": "taskboard://board/demo-laptop/demo-personal"}' >/dev/null
sleep 1
check "別のマシンの案件を選ぶ" "$(expanded_board)" "board/demo-laptop/demo-personal"
check "マシンをまたいで 1 つ" "$(open_boards)" 1
ui_capture "$out/sidebar-machine.png"

[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
