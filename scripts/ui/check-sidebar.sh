#!/bin/bash
# Mac のサイドバーの案件の開閉（全体で 1 つだけ開く）と、タスクを開いたときの追従（その案件・列を開いて行まで送る）、
# lead・ピン留めの組のマシンと案件の段、畳んだ行だけの対応待ちの数を、架空のデータ（demo+demo-laptop）で確かめ、各段を $out/sidebar-*.png に撮る（docs/app/home.md「サイドバー」）。
# 開閉は SwiftUI の状態でなく、画面の上の NSOutlineView の開き方（/outline）で見る。先に scripts/build-mac.sh でビルドしておく
#
#   scripts/ui/check-sidebar.sh     PORT（既定 5792）、OUT（既定 .build/ui）
set -uo pipefail
SCENARIO=${SCENARIO-demo+demo-laptop}
source "$(dirname "$0")/lib.sh"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2（期待: $3）"; fails=$((fails + 1)); fi; }
# 開いている案件（AppModel）と、画面の上で開いている案件の行の数（行は節の id で見分ける。lead・ピン留めの組の中の段も段 1・2 にある）
expanded_board() { ui_get /outline | python3 -c 'import json,sys; print(json.load(sys.stdin).get("expandedBoard"))'; }
open_boards() { ui_get /outline | python3 -c 'import json,sys; print(sum(1 for r in json.load(sys.stdin)["rows"] if r["id"].startswith("board/") and r["expanded"]))'; }
# 案件の行の n 番目（0 から）の開閉の三角を押す
click_board() {
    ui_get /outline | python3 -c "
import json,sys
rows = [r for r in json.load(sys.stdin)['rows'] if r['id'].startswith('board/') and r['expandable']]
t = rows[$1]['triangle']; print(t['x'] + t['w'] // 2, t['y'] + t['h'] // 2)" | {
        read -r x y; ui_post /click "{\"x\": $x, \"y\": $y}" >/dev/null; }
    sleep 1
}
# 節の id の行の開閉の三角を押す
click_triangle() {
    ui_get /outline | python3 -c "
import json,sys
t = next(r for r in json.load(sys.stdin)['rows'] if r['id'] == sys.argv[1])['triangle']; print(t['x'] + t['w'] // 2, t['y'] + t['h'] // 2)" "$1" | {
        read -r x y; ui_post /click "{\"x\": $x, \"y\": $y}" >/dev/null; }
    sleep 1
}
# 節の id の行の読み上げの名前（model の名前。窓の外の行も引ける）に、対応待ちの数（「対応待ちN件」）があるか
has_waiting() {
    ui_get /outline | python3 -c "
import json,sys
r = next((r for r in json.load(sys.stdin)['rows'] if r['id'] == sys.argv[1]), None)
print('none' if r is None else 'yes' if '対応待ち' in r['name'] else 'no')" "$1"
}
# 節の id の行がサイドバーの見えている範囲にあるか
row_visible() { ui_get /outline | python3 -c 'import json,sys; print(next((r["visible"] for r in json.load(sys.stdin)["rows"] if r["id"] == sys.argv[1]), None))' "$1"; }
# 節の id の行と、開いた中の行の全部が見えているか（中の行が無ければ none）
contents_visible() {
    ui_get /outline | python3 -c '
import json,sys
rows = json.load(sys.stdin)["rows"]
at = next(i for i, r in enumerate(rows) if r["id"] == sys.argv[1])
end = next((i for i in range(at + 1, len(rows)) if rows[i]["level"] <= rows[at]["level"]), len(rows))
print("none" if end == at + 1 else all(r["visible"] for r in rows[at:end]))' "$1"
}
# サイドバーの送った位置（先頭の行の y）
scrolled() { ui_get /outline | python3 -c 'import json,sys; print(json.load(sys.stdin)["rows"][0]["frame"]["y"])'; }
row_expanded() { ui_get /outline | python3 -c 'import json,sys; print(next((r["expanded"] for r in json.load(sys.stdin)["rows"] if r["id"] == sys.argv[1]), None))' "$1"; }

ui_launch
# 低い窓にして、開いた案件の行が下へはみ出す形にする
ui_frame 1200 560
check "初めはどの案件も畳む" "$(open_boards)" 0
ui_capture "$out/sidebar-initial.png"

# 下の方の案件を開くと、開いた中の行まで見えるよう送る（前は送らず、開いても中身が窓の下に隠れていた）
click_triangle board/demo-studio/demo-store
check "三角で開いた案件の中身まで送る" "$(contents_visible board/demo-studio/demo-store)" True
ui_capture "$out/sidebar-open-scroll.png"
# 開いている案件を選び直しても送らない（中身が窓の外にある状態を、窓を低くして作る）
ui_frame 1200 532
at=$(scrolled)
ui_post /sidebar/select '{"id": "board/demo-studio/demo-store"}' >/dev/null; sleep 1
check "開いている案件を選び直しても送らない" "$(scrolled)" "$at"
# 上の長い案件が畳まれて行がずれても、開いた案件の中身を見せる
ui_post /navigate '{"url": "taskboard://board/demo-studio/demo-internal"}' >/dev/null; sleep 1
check "上の案件が畳まれても、選んだ案件の中身まで送る" "$(contents_visible board/demo-studio/demo-internal)" True
# 中身が窓に収まらない案件は、案件の行を上端に置く（すぐ上のマシンの行は隠れる）
ui_post /navigate '{"url": "taskboard://board/demo-studio/demo-store"}' >/dev/null; sleep 1
check "収まらない案件は案件の行を見せる" "$(row_visible board/demo-studio/demo-store)" True
check "収まらない案件の行を上端に置く" "$(row_visible machine/fixture:demo)" False
check "収まらない案件は中身の一部が下に残る" "$(contents_visible board/demo-studio/demo-store)" False
ui_capture "$out/sidebar-open-tall.png"
# 次の手順のために、別の案件を開いた状態にして窓の高さを戻す
ui_post /navigate '{"url": "taskboard://board/demo-laptop/demo-personal"}' >/dev/null; sleep 1
ui_frame 1200 560

# 計画の列のタスク（ストアフロント）を開くと、その案件が開き、行まで送る
ui_post /navigate '{"url": "taskboard://task/demo-studio/216"}' >/dev/null
sleep 1.5
check "開いたタスクの案件を開く" "$(expanded_board)" "board/demo-studio/demo-store"
check "画面の上で開いている案件は 1 つ" "$(open_boards)" 1
check "開いたタスクの行まで送る" "$(row_visible tree/demo-studio/216)" True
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

# 根の組（段 0 の行の節の id。マシンの前まで）と、組（lead か pinned）の中のタスクの行の番号（画面の上の順）
top_groups() { ui_get /outline | python3 -c 'import json,sys; print(" ".join(r["id"] for r in json.load(sys.stdin)["rows"] if r["level"] == 0 and r["id"] in ("overview", "lead", "pinned")))'; }
group_rows() { ui_get /outline | python3 -c 'import json,sys; print(" ".join("#" + r["id"].rsplit("/", 1)[1] for r in json.load(sys.stdin)["rows"] if r["id"].startswith(sys.argv[1] + "/")))' "$1"; }
# 組の中の行の節の id（マシンと案件の段と、タスクの行。画面の上の順）
group_tree() { ui_get /outline | python3 -c 'import json,sys; g = sys.argv[1]; print(" ".join(r["id"] for r in json.load(sys.stdin)["rows"] if r["id"].startswith((g + "/", g + "-"))))' "$1"; }
# ピン留めの並べ替え（ドラッグと同じ処理を /sidebar/move で通し、保存先の順まで見る）
pinned() { ui_get /outline | python3 -c 'import json,sys; print(" ".join(json.load(sys.stdin)["pinned"]))'; }
for n in 216 222; do ui_post /sidebar/pin "{\"number\": $n, \"machine\": \"demo-studio\", \"pinned\": true}" >/dev/null; done
sleep 1
check "ピン留めの初めの順" "$(pinned)" "demo-studio/216 demo-studio/222"
ui_post /sidebar/move '{"id": "pinned/demo-studio/222", "to": 0}' >/dev/null
sleep 1
check "ピン留めを並べ替える" "$(pinned)" "demo-studio/222 demo-studio/216"
check "画面の上のピン留めの行も並べ替わる" "$(group_rows pinned)" "#222 #216"
ui_capture "$out/sidebar-pinned.png"

# 組の行から開いても、下のマシンと案件の段は開閉を変えない。#222 の案件（demo-store）を畳んだ状態で、ピン留めの組の #222 を選ぶ
ui_post /navigate '{"url": "taskboard://board/demo-laptop/demo-personal"}' >/dev/null
ui_post /task/close >/dev/null; sleep 1
ui_post /sidebar/select '{"id": "pinned/demo-studio/222"}' >/dev/null
sleep 1
check "ピン留めの組の行を選ぶと開く" "$(selected)" "demo-studio/222"
check "ピン留めの組の行から開いても木の開閉は変わらない" "$(expanded_board)" "board/demo-laptop/demo-personal"
ui_capture "$out/sidebar-pinned-open.png"
# 対照: 同じタスクを URL（キー・通知と同じ経路）で開くと、今どおり木がその案件まで開く
ui_post /task/close >/dev/null; sleep 1
ui_post /navigate '{"url": "taskboard://task/demo-studio/222"}' >/dev/null
sleep 1
check "URL で開くと木がその案件まで開く" "$(expanded_board)" "board/demo-studio/demo-store"
ui_post /task/close >/dev/null; sleep 1

# lead の組（印は fixtures の #200・#214・#215。印を付けた順）。先頭のピン留めの組より前に出て、lead の行はピン留めしてもピン留めの組に重ねない
leads() { ui_get /outline | python3 -c 'import json,sys; print(" ".join(json.load(sys.stdin)["lead"]))'; }
lead_order() { ui_get /outline | python3 -c 'import json,sys; print(" ".join(json.load(sys.stdin)["leadOrder"]))'; }
check "lead の組のタスク（印を付けた順）" "$(leads)" "demo-studio/200 demo-studio/214 demo-studio/215"
check "lead の組の行" "$(group_rows lead)" "#200 #214 #215"
check "lead の組はピン留めの組より前" "$(top_groups)" "overview lead pinned"
ui_post /sidebar/pin '{"number": 200, "machine": "demo-studio", "pinned": true}' >/dev/null
sleep 1
check "ピン留めした lead はピン留めの組に出さない" "$(group_rows pinned)" "#222 #216"
ui_capture "$out/sidebar-lead.png"
ui_post /sidebar/pin '{"number": 200, "machine": "demo-studio", "pinned": false}' >/dev/null
# lead の並べ替え（ドラッグと同じ処理を /sidebar/move で、行のメニューと同じ処理を /sidebar/task-move で通し、覚えた並びまで見る）
check "並べ替える前は覚えた並びが無い" "$(lead_order)" ""
ui_post /sidebar/move '{"id": "lead/demo-studio/215", "to": 0}' >/dev/null
sleep 1
check "lead をドラッグで先頭へ動かす" "$(leads)" "demo-studio/215 demo-studio/200 demo-studio/214"
check "画面の上の lead の行も並べ替わる" "$(group_rows lead)" "#215 #200 #214"
check "動かすと組の全体の並びを覚える" "$(lead_order)" "demo-studio/215 demo-studio/200 demo-studio/214"
ui_capture "$out/sidebar-lead-moved.png"
ui_post /sidebar/task-move '{"number": 215, "machine": "demo-studio", "group": "lead", "by": 1}' >/dev/null
sleep 1
check "［下へ移動］" "$(group_rows lead)" "#200 #215 #214"
ui_post /sidebar/task-move '{"number": 214, "machine": "demo-studio", "group": "lead", "by": -1}' >/dev/null
sleep 1
check "［上へ移動］" "$(group_rows lead)" "#200 #214 #215"
ui_post /sidebar/task-move '{"number": 200, "machine": "demo-studio", "group": "lead", "by": -1}' >/dev/null
sleep 1
check "先頭の［上へ移動］は何もしない" "$(group_rows lead)" "#200 #214 #215"
check "lead の並べ替えはピン留めの並びを動かさない" "$(pinned)" "demo-studio/222 demo-studio/216"
# 並びに無い lead は末尾（印を付けた順）。lead でないタスク（#216）と消えたタスク（#999）の記録は出さない
ui_post /sidebar/lead-order '{"order": ["demo-studio/214"]}' >/dev/null
sleep 1
check "並びに無い lead は末尾に印を付けた順で出る" "$(group_rows lead)" "#214 #200 #215"
ui_post /sidebar/lead-order '{"order": ["demo-studio/216", "demo-studio/999", "demo-studio/215"]}' >/dev/null
sleep 1
check "印の無いタスクと消えたタスクの記録は組に出さない" "$(group_rows lead)" "#215 #200 #214"
# 覚えた並びは AppDefaults の保存先（fixtures は起動ごとに空から）に書く。書いた中身を見る
saved() { defaults export "uk.whatn.taskboard.scratch.fixtures-$port" - | plutil -convert json -o - - | python3 -c 'import json,sys; print(" ".join(v.replace("\n", "/") for v in json.load(sys.stdin)["sidebar.leadOrder"]))'; }
check "覚えた並びを保存先に書く" "$(saved)" "demo-studio/216 demo-studio/999 demo-studio/215"
ui_post /sidebar/lead-order '{"order": []}' >/dev/null
sleep 1
check "並びを空にすると印を付けた順に戻る" "$(group_rows lead)" "#200 #214 #215"
# マシンの並べ替え（後ろのマシンを先頭へ）
machines() { ui_get /outline | python3 -c 'import json,sys; print(" ".join(r["id"] for r in json.load(sys.stdin)["rows"] if r["id"].startswith("machine/")))'; }
before=$(machines)
ui_post /sidebar/move '{"id": "machine/fixture:demo-laptop", "to": 0}' >/dev/null
sleep 1
after=$(machines)
check "マシンを並べ替える" "$([ "$before" != "$after" ] && echo moved)" moved
ui_post /sidebar/move '{"id": "machine/fixture:demo-laptop", "to": 2}' >/dev/null
sleep 1
check "マシンを元の順に戻す" "$(machines)" "$before"
for n in 216 222; do ui_post /sidebar/pin "{\"number\": $n, \"machine\": \"demo-studio\", \"pinned\": false}" >/dev/null; done

# 対応待ちの数は、畳んだマシン・案件の行だけに出す（読み上げの名前に足した数で見る。2026-12-17 の指示）。
# ストアフロントには対応待ちのタスクがある（#215 の権限の確認、#216・#222 の質問、#217 の計画の承認）
ui_post /navigate '{"url": "taskboard://board/demo-laptop/demo-personal"}' >/dev/null
sleep 1
check "畳んだ案件の行に対応待ちの数を出す" "$(has_waiting board/demo-studio/demo-store)" yes
check "開いたマシンの行に対応待ちの数を出さない" "$(has_waiting machine/fixture:demo)" no
ui_post /navigate '{"url": "taskboard://board/demo-studio/demo-store"}' >/dev/null
sleep 1
check "開いた案件の行に対応待ちの数を出さない" "$(has_waiting board/demo-studio/demo-store)" no
ui_capture "$out/sidebar-waiting-open.png"
click_triangle machine/fixture:demo
check "三角で畳んだマシンの行に対応待ちの数を出す" "$(has_waiting machine/fixture:demo)" yes
ui_capture "$out/sidebar-waiting-machine.png"
click_triangle machine/fixture:demo
check "開き直したマシンの行から対応待ちの数を消す" "$(has_waiting machine/fixture:demo)" no

# lead・ピン留めの組は、下の木と同じくマシン → 案件 → タスクに分ける。マシンと案件はサイドバーの順、案件の中は組の並び
ui_post /navigate '{"url": "taskboard://board/demo-laptop/demo-personal"}' >/dev/null
for n in 216 222 302; do ui_post /sidebar/pin "{\"number\": $n, \"machine\": \"demo-studio\", \"pinned\": true}" >/dev/null; done
ui_post /sidebar/pin '{"number": 41, "machine": "demo-laptop", "pinned": true}' >/dev/null
sleep 1
check "lead の組をマシンと案件で分ける" "$(group_tree lead)" "lead-machine/fixture:demo lead-board/demo-studio/demo-store lead/demo-studio/200 lead/demo-studio/214 lead/demo-studio/215"
check "ピン留めの組をマシンと案件で分ける" "$(group_tree pinned)" "pinned-machine/fixture:demo pinned-board/demo-studio/demo-store pinned/demo-studio/216 pinned/demo-studio/222 pinned-board/demo-studio/demo-internal pinned/demo-studio/302 pinned-machine/fixture:demo-laptop pinned-board/demo-laptop/demo-personal pinned/demo-laptop/41"
check "開いている段には対応待ちの数を出さない" "$(has_waiting pinned-board/demo-studio/demo-store)" no
ui_capture "$out/sidebar-groups.png"
# 段を三角で畳む。畳みは覚え、畳んだ段には中の対応待ちの数を出す
click_triangle pinned-board/demo-studio/demo-store
check "三角で段を畳む" "$(row_expanded pinned-board/demo-studio/demo-store)" False
check "段の畳みを覚える" "$(ui_get /outline | python3 -c 'import json,sys; print("pinned-board/demo-studio/demo-store" in json.load(sys.stdin)["toggled"])')" True
check "畳んだ段の中の行は出さない" "$(group_rows pinned)" "#302 #41"
check "畳んだ段に対応待ちの数を出す" "$(has_waiting pinned-board/demo-studio/demo-store)" yes
check "開いているマシンの段には出さない" "$(has_waiting pinned-machine/fixture:demo)" no
click_triangle lead-machine/fixture:demo
check "lead の組のマシンの段も畳める" "$(row_expanded lead-machine/fixture:demo)" False
check "畳んだマシンの段に対応待ちの数を出す" "$(has_waiting lead-machine/fixture:demo)" yes
ui_capture "$out/sidebar-groups-folded.png"
click_triangle lead-machine/fixture:demo
click_triangle pinned-board/demo-studio/demo-store
check "開き直した段の中の行を出す" "$(group_rows pinned)" "#216 #222 #302 #41"
# 並べ替えは同じ段の中だけで、ほかの段の行の並びの位置は変えない
ui_post /sidebar/move '{"id": "pinned/demo-studio/222", "to": 0}' >/dev/null
sleep 1
check "段の中で並べ替える" "$(pinned)" "demo-studio/222 demo-studio/216 demo-studio/302 demo-laptop/41"
check "画面の上の段の中の行も並べ替わる" "$(group_rows pinned)" "#222 #216 #302 #41"
ui_post /sidebar/task-move '{"number": 302, "machine": "demo-studio", "group": "pinned", "by": -1}' >/dev/null
sleep 1
check "段の先頭の［上へ移動］は別の段へ動かさない" "$(pinned)" "demo-studio/222 demo-studio/216 demo-studio/302 demo-laptop/41"
check "別の段の位置へは落とせない" "$(curl -s -o /dev/null -w '%{http_code}' -XPOST "http://127.0.0.1:$port/sidebar/move" -d '{"id": "pinned/demo-studio/302", "to": 2}')" 400
for n in 216 222 302; do ui_post /sidebar/pin "{\"number\": $n, \"machine\": \"demo-studio\", \"pinned\": false}" >/dev/null; done
ui_post /sidebar/pin '{"number": 41, "machine": "demo-laptop", "pinned": false}' >/dev/null

[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
