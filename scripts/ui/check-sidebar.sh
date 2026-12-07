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
open_boards() { ui_get /outline | python3 -c 'import json,sys; print(sum(1 for r in json.load(sys.stdin)["rows"] if r["id"].startswith("board/") and r["expanded"]))'; }
# 段 1 の n 番目（0 から）の開閉の三角を押す
click_board() {
    ui_get /outline | python3 -c "
import json,sys
rows = [r for r in json.load(sys.stdin)['rows'] if r['id'].startswith('board/')]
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

# 行の題を押すと、押下が行の中の SwiftUI に取られず NSOutlineView まで届く（List の版は行のボタンが取り、ドラッグが始まらなかった）。
# 作ったクリックでは NSOutlineView が選択を始めないので、選んで開くのは /sidebar/select で、行を押したときと同じ選択の知らせを通す
selected() { ui_get /state | python3 -c 'import json,sys; print(json.load(sys.stdin).get("selectedTask") or "")'; }
mouse_downs() { ui_get /outline | python3 -c 'import json,sys; print(json.load(sys.stdin)["mouseDowns"])'; }
click_row() {
    ui_get /outline | python3 -c "
import json,sys
rows = [r for r in json.load(sys.stdin)['rows'] if sys.argv[1] in r['label']]
f = rows[0]['frame']; print(f['x'] + f['w'] // 2, f['y'] + f['h'] // 2)" "$1" | {
        read -r x y; ui_post /click "{\"x\": $x, \"y\": $y}" >/dev/null; }
    sleep 0.5
}
ui_post /navigate '{"url": "taskboard://board/demo-studio/demo-store"}' >/dev/null
ui_post /task/close >/dev/null; sleep 1
before=$(mouse_downs)
click_row "#209 "
check "行の題の押下が NSOutlineView に届く" "$(($(mouse_downs) - before))" 1
ui_post /sidebar/select '{"id": "tree/demo-studio/209"}' >/dev/null
sleep 1
check "タスクの行を選ぶと開く" "$(selected)" "demo-studio/209"
ui_capture "$out/sidebar-click.png"

# ピン留めの並べ替え（ドラッグと同じ処理を /sidebar/move で通し、保存先の順まで見る）
pinned() { ui_get /outline | python3 -c 'import json,sys; print(" ".join(json.load(sys.stdin)["pinned"]))'; }
for n in 216 222; do ui_post /sidebar/pin "{\"number\": $n, \"machine\": \"demo-studio\", \"pinned\": true}" >/dev/null; done
sleep 1
check "ピン留めの初めの順" "$(pinned)" "demo-studio/216 demo-studio/222"
ui_post /sidebar/move '{"id": "pinned/demo-studio/222", "to": 0}' >/dev/null
sleep 1
check "ピン留めを並べ替える" "$(pinned)" "demo-studio/222 demo-studio/216"
rows=$(ui_get /outline | python3 -c 'import json,sys; r=json.load(sys.stdin)["rows"]; print(" ".join(x["label"].split()[0] for x in r[2:4]))')
check "画面の上のピン留めの行も並べ替わる" "$rows" "#222 #216"
ui_capture "$out/sidebar-pinned.png"
# マシンの並べ替え（後ろのマシンを先頭へ）
machines() { ui_get /outline | python3 -c 'import json,sys; print(" ".join(r["label"].split()[0] for r in json.load(sys.stdin)["rows"] if r["id"].startswith("machine/")))'; }
before=$(machines)
ui_post /sidebar/move '{"id": "machine/fixture:demo-laptop", "to": 0}' >/dev/null
sleep 1
after=$(machines)
check "マシンを並べ替える" "$([ "$before" != "$after" ] && echo moved)" moved
ui_post /sidebar/move '{"id": "machine/fixture:demo-laptop", "to": 2}' >/dev/null
sleep 1
check "マシンを元の順に戻す" "$(machines)" "$before"
for n in 216 222; do ui_post /sidebar/pin "{\"number\": $n, \"machine\": \"demo-studio\", \"pinned\": false}" >/dev/null; done

# 「会話」の組（docs/app/home.md「会話の組」）。今から数えた時刻の会話に替えてから、ピン留めの次に組が出て、実行中と最近終わったが決まった並びと件数で出るかを見る
source "$(dirname "$0")/lib-conversations.sh"
seed_conversations "$port"
outline_ids() { ui_get /outline | python3 -c "
import json,sys
rows = json.load(sys.stdin)['rows']
print(' '.join(r['id'].split('/')[-1] for r in rows if r['id'].startswith('conversations/$1/')))"; }
roots() { ui_get /outline | python3 -c 'import json,sys; print(" ".join(r["id"] for r in json.load(sys.stdin)["rows"] if r["level"] == 0))'; }
ui_frame 1200 1400
check "会話の組はピン留めの次・マシンの前" "$(roots | cut -d' ' -f1-2)" "overview conversations"
check "実行中は始まった時刻の新しい順" "$(outline_ids running)" "$CONVERSATIONS_RUNNING"
check "最近終わったは終わった時刻の新しい順に 10 件" "$(outline_ids recent)" "$CONVERSATIONS_RECENT"
label_of() { ui_get /outline | python3 -c "import json,sys; print([r['label'] for r in json.load(sys.stdin)['rows'] if r['id'] == '$1'][0])"; }
check "終了したタスクの行に「終了」" "$(label_of conversations/recent/demo-studio/222 | grep -c '終了')" 1
check "行はタスクの番号と題" "$(label_of conversations/running/demo-studio/214 | grep -c '^#214 決済画面を新しい決済 API に移す、')" 1
check "委譲先の会話は行にしない" "$(ui_get /outline | python3 -c "import json,sys; print(sum(1 for r in json.load(sys.stdin)['rows'] if r['id'].startswith('conversations/') and r['label'].find('委譲先') >= 0))")" 0
ui_capture "$out/sidebar-conversations.png"
# 行を選ぶと、そのタスクを開き、サイドバーは送らない（木の中の同じタスクの行まで送ると、選んだ行が動く）
row_y() { ui_get /outline | python3 -c "import json,sys; print([r['frame']['y'] for r in json.load(sys.stdin)['rows'] if r['id'] == '$1'][0])"; }
# 窓を低くして、木の中の同じタスクの行を窓の外に置く（見えていると送らないので、動いたかを見分けられない）
ui_frame 1200 700
sleep 0.5
before=$(row_y conversations/recent/demo-studio/209)
ui_post /sidebar/select '{"id": "conversations/recent/demo-studio/209"}' >/dev/null
sleep 1.5
check "組の行を選ぶとタスクが開く" "$(ui_get /state | python3 -c 'import json,sys; print(json.load(sys.stdin).get("selectedTask"))')" demo-studio/209
check "組の行を選んでもサイドバーが動かない" "$(row_y conversations/recent/demo-studio/209)" "$before"
ui_frame 1200 1400
ui_capture "$out/sidebar-conversation-open.png"
ui_post /task/close >/dev/null; sleep 0.5
# 見出しの三角で折りたたむと、起動し直しても畳んだまま
triangle() { ui_get /outline | python3 -c "
import json,sys
t = [r for r in json.load(sys.stdin)['rows'] if r['id'] == '$1'][0]['triangle']; print(t['x'] + t['w'] // 2, t['y'] + t['h'] // 2)"; }
triangle conversations | { read -r x y; ui_post /click "{\"x\": $x, \"y\": $y}" >/dev/null; }
sleep 1
expanded_of() { ui_get /outline | python3 -c "import json,sys; print([r['expanded'] for r in json.load(sys.stdin)['rows'] if r['id'] == '$1'][0])"; }
check "見出しで折りたたむ" "$(expanded_of conversations)" False
ui_capture "$out/sidebar-conversations-folded.png"
saved="$out/sidebar-defaults.plist"
defaults export "uk.whatn.taskboard.scratch.fixtures-$port" "$saved"
kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
EXTRA_ARGS="--defaults-file=$saved" ui_launch
ui_frame 1200 1400
check "起動し直しても畳んだまま" "$(expanded_of conversations)" False
rm -f "$saved"

[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
