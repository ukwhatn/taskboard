#!/bin/bash
# iPad のサイドバー（SidebarCollection）の案件の開閉（全体で 1 つだけ開く）、タスクを開いたときの追従（その案件・列を開いて行まで送る）、
# 行の選択、ピン留めとマシンの並べ替えを、架空のデータ（demo+demo-laptop）で iPad シミュレータに通し、各段を $out/ipad-sidebar-*.png に撮る
# （docs/app/home.md「サイドバー」。Mac は check-sidebar.sh）。開閉は model でなく一覧の section snapshot（debug の /outline）で見る。
# 指の操作は simctl で送れないので、開閉の印は /sidebar/disclose、行を押すのは /sidebar/select、ドラッグは /sidebar/drag（一覧の interactive movement）で代える。
#
#   scripts/ui/check-ipad-sidebar.sh     先に iOS シミュレータのビルドを済ませておく（scripts/sync-strings.sh か docs/development.md「ビルド」）
#   SIMULATOR（既定 iPad Pro 13-inch (M5)）、SCHEME（既定 light）、PORT（既定 5795）、OUT（既定 .build/ui）
set -uo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
out=${OUT:-$here/.build/ui}
port=${PORT:-5795}
bundle=uk.whatn.taskboard.ios
app="$here/.build/DerivedData-iOS/Build/Products/Debug-iphonesimulator/Taskboard.app"
sim=$(xcrun simctl list devices available | sed -nE "s/^ *${SIMULATOR:-iPad Pro 13-inch \(M5\)} \(([0-9A-F-]+)\).*/\1/p" | head -1)
[ -n "$sim" ] || { echo "シミュレータが見つからない" >&2; exit 1; }
xcrun simctl boot "$sim" 2>/dev/null
mkdir -p "$out"
cleanup() { xcrun simctl terminate "$sim" "$bundle" >/dev/null 2>&1; }
trap cleanup EXIT

xcrun simctl terminate "$sim" "$bundle" >/dev/null 2>&1
xcrun simctl install "$sim" "$app" || exit 1
xcrun simctl ui "$sim" appearance "${SCHEME:-light}" >/dev/null
xcrun simctl launch "$sim" "$bundle" --scenario demo+demo-laptop --debug-port "$port" >/dev/null || exit 1
for _ in $(seq 50); do curl -sf "http://127.0.0.1:$port/outline" >/dev/null && break; sleep 0.2; done

fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2（期待: $3）"; fails=$((fails + 1)); fi; }
post() { curl -sf -XPOST "http://127.0.0.1:$port$1" -d "$2" >/dev/null || { echo "FAIL $1 $2" >&2; fails=$((fails + 1)); }; sleep "${3:-1}"; }
outline() { curl -sf "http://127.0.0.1:$port/outline" | python3 -c "import json,sys; d=json.load(sys.stdin); $1"; }
state() { curl -sf "http://127.0.0.1:$port/state" | python3 -c "import json,sys; d=json.load(sys.stdin); $1"; }
shot() { sleep 1; xcrun simctl io "$sim" screenshot "$out/ipad-sidebar-$1-${SCHEME:-light}.png" >/dev/null 2>&1; }
expanded_board() { outline 'print(d.get("expandedBoard"))'; }
# 一覧の上で開いている案件の行の数（行は節の id で見分ける。lead・ピン留めの組の中の段も段 1・2 にある）
open_boards() { outline 'print(sum(1 for r in d["rows"] if r["id"].startswith("board/") and r["expandable"] and r["expanded"]))'; }
row() { outline "r=[r for r in d['rows'] if r['id'] == '$1']; print(r[0]['$2'] if r else None)"; }
# 節の id の行と、開いた中の行の全部が見えているか（中の行が無ければ none）
contents_visible() { outline "
rows = d['rows']
at = next(i for i, r in enumerate(rows) if r['id'] == '$1')
end = next((i for i in range(at + 1, len(rows)) if rows[i]['level'] <= rows[at]['level']), len(rows))
print('none' if end == at + 1 else all(r['visible'] for r in rows[at:end]))"; }
selected_id() { outline 'print(d["rows"][d["selectedRow"]]["id"] if d["selectedRow"] >= 0 else None)'; }
pinned() { outline 'print(" ".join(d["pinned"]))'; }

check "初めはどの案件も畳む" "$(open_boards)" 0
check "すべての案件を選んでいる" "$(selected_id)" overview
shot initial

# 先頭のピン留めを長くして、開くタスクの行が初めは一覧の外にある形にする
many="199 200 209 214 216 217 219 220 221 222 223"
for n in $many; do post /sidebar/pin "{\"number\": $n, \"machine\": \"demo-studio\", \"pinned\": true}" 0; done
sleep 1
# 下の方の案件を開閉の印で開くと、開いた中の行まで見えるよう送る
check "開く前は先頭の行が見えている" "$(row overview visible)" True
post /sidebar/disclose '{"id": "board/demo-studio/demo-store"}' 1.5
check "開いた案件の中身まで送る" "$(contents_visible board/demo-studio/demo-store)" True
check "中身を見せるために一覧を送った" "$(row overview visible)" False
shot open-scroll
# 上の長い案件が畳まれて行がずれても、開いた案件の中身を見せる
post /sidebar/disclose '{"id": "board/demo-studio/demo-internal"}' 1.5
check "上の案件が畳まれても、開いた案件の中身を見せる" "$(contents_visible board/demo-studio/demo-internal)" True
post /navigate '{"url": "taskboard://task/demo-studio/215"}' 1.5
check "開いたタスクの案件を開く" "$(expanded_board)" "board/demo-studio/demo-store"
check "一覧の上で開いている案件は 1 つ" "$(open_boards)" 1
check "開いたタスクの行まで送る" "$(row tree/demo-studio/215 visible)" True
check "選んでいる行は替えない" "$(selected_id)" overview
shot reveal
for n in $many; do post /sidebar/pin "{\"number\": $n, \"machine\": \"demo-studio\", \"pinned\": false}" 0; done
post /task/close ''

# 開閉の印で別の案件を開くと、前の案件は畳む
post /sidebar/disclose '{"id": "board/demo-studio/demo-internal"}'
check "開閉の印で開いた案件だけが開く" "$(open_boards)" 1
check "開いている案件が替わる" "$(expanded_board)" "board/demo-studio/demo-internal"
shot exclusive

# 別のマシンの案件を選ぶと、マシンをまたいで 1 つだけ開く
post /navigate '{"url": "taskboard://board/demo-laptop/demo-personal"}'
check "別のマシンの案件を選ぶ" "$(expanded_board)" "board/demo-laptop/demo-personal"
check "マシンをまたいで 1 つ" "$(open_boards)" 1
check "選んだ案件の行を選んで見せる" "$(selected_id)" "board/demo-laptop/demo-personal"
shot machine

# タスクの行を選ぶと開き、選んで見せる行は案件の行に戻る（docs/app/home.md「木の形」）
post /navigate '{"url": "taskboard://board/demo-studio/demo-store"}'
post /sidebar/select '{"id": "tree/demo-studio/209"}'
check "タスクの行を選ぶと開く" "$(state 'print(d.get("selectedTask") or "")')" "demo-studio/209"
check "選んで見せる行は案件の行" "$(selected_id)" "board/demo-studio/demo-store"
shot select
post /task/close ''

# ピン留めの並べ替え（一覧の interactive movement で、並べ替えの handler を通し、保存先の順と一覧の行の順まで見る）
for n in 216 222; do post /sidebar/pin "{\"number\": $n, \"machine\": \"demo-studio\", \"pinned\": true}" 0; done
sleep 1
check "ピン留めの初めの順" "$(pinned)" "demo-studio/216 demo-studio/222"
post /sidebar/drag '{"id": "pinned/demo-studio/222", "onto": "pinned/demo-studio/216"}'
check "ピン留めを並べ替える" "$(pinned)" "demo-studio/222 demo-studio/216"
check "一覧の上のピン留めの行も並べ替わる" "$(outline 'print(" ".join(r["id"] for r in d["rows"] if r["id"].startswith("pinned/")))')" "pinned/demo-studio/222 pinned/demo-studio/216"
shot pinned
# lead の組（印は fixtures の #200・#214・#215。印を付けた順）。先頭のピン留めの組より前に出て、lead の行はピン留めしてもピン留めの組に重ねない
lead_rows() { outline 'print(" ".join(r["id"] for r in d["rows"] if r["id"].startswith("lead/")))'; }
check "lead の組のタスク（印を付けた順）" "$(outline 'print(" ".join(d["lead"]))')" "demo-studio/200 demo-studio/214 demo-studio/215"
check "lead の組をマシンと案件で分ける" "$(outline 'print(" ".join(r["id"] for r in d["rows"] if r["id"].startswith(("lead/", "lead-"))))')" "lead-machine/fixture:demo lead-board/demo-studio/demo-store lead/demo-studio/200 lead/demo-studio/214 lead/demo-studio/215"
check "lead の組はピン留めの組より前" "$(outline 'print(" ".join(r["id"] for r in d["rows"] if r["level"] == 0 and r["id"] in ("overview", "lead", "pinned")))')" "overview lead pinned"
post /sidebar/pin '{"number": 200, "machine": "demo-studio", "pinned": true}'
check "lead の組の行" "$(lead_rows)" "lead/demo-studio/200 lead/demo-studio/214 lead/demo-studio/215"
check "ピン留めした lead はピン留めの組に出さない" "$(outline 'print(" ".join(r["id"] for r in d["rows"] if r["id"].startswith("pinned/")))')" "pinned/demo-studio/222 pinned/demo-studio/216"
post /sidebar/pin '{"number": 200, "machine": "demo-studio", "pinned": false}'
# lead の並べ替え（ドラッグは一覧の interactive movement で並べ替えの handler を通し、行のメニューの［上へ移動］［下へ移動］は /sidebar/task-move で通す）
post /sidebar/drag '{"id": "lead/demo-studio/215", "onto": "lead/demo-studio/200"}'
check "lead をドラッグで先頭へ動かす" "$(outline 'print(" ".join(d["lead"]))')" "demo-studio/215 demo-studio/200 demo-studio/214"
check "一覧の上の lead の行も並べ替わる" "$(lead_rows)" "lead/demo-studio/215 lead/demo-studio/200 lead/demo-studio/214"
shot lead
post /sidebar/task-move '{"number": 214, "machine": "demo-studio", "group": "lead", "by": -1}'
check "［上へ移動］" "$(lead_rows)" "lead/demo-studio/215 lead/demo-studio/214 lead/demo-studio/200"
post /sidebar/lead-order '{"order": ["demo-studio/216", "demo-studio/999", "demo-studio/214"]}'
check "並びに無い lead は末尾・印の無いタスクと消えたタスクの記録は出さない" "$(lead_rows)" "lead/demo-studio/214 lead/demo-studio/200 lead/demo-studio/215"
post /sidebar/lead-order '{"order": []}'
check "並びを空にすると印を付けた順に戻る" "$(lead_rows)" "lead/demo-studio/200 lead/demo-studio/214 lead/demo-studio/215"
# マシンの並べ替え（後ろのマシンを先頭へ動かして戻す）。開いている案件を畳み、2 台の行を一覧に入れる
post /sidebar/disclose "{\"id\": \"$(expanded_board)\"}"
machines() { outline 'print(" ".join(r["id"] for r in d["rows"] if r["level"] == 0 and r["id"].startswith("machine/")))'; }
before=$(machines)
post /sidebar/drag '{"id": "machine/fixture:demo-laptop", "onto": "machine/fixture:demo"}'
check "マシンを並べ替える" "$(machines)" "machine/fixture:demo-laptop machine/fixture:demo"
# 動かしたマシンの下には、そのマシンの案件が続く（data source が並べ替えた木でなく、model から組み直した木）
check "マシンの中の行も一緒に動く" "$(outline 'ids=[r["id"] for r in d["rows"]]; i=ids.index("machine/fixture:demo-laptop"); print(ids[i + 1])')" "board/demo-laptop/demo-personal"
shot machines
post /sidebar/drag '{"id": "machine/fixture:demo", "onto": "machine/fixture:demo-laptop"}'
check "マシンを元の順に戻す" "$(machines)" "$before"
for n in 216 222; do post /sidebar/pin "{\"number\": $n, \"machine\": \"demo-studio\", \"pinned\": false}" 0; done

# 木の下の設定の行
post /sidebar/select '{"id": "settings"}'
check "設定の行を選ぶと設定を開く" "$(state 'print(d.get("sidebar"))')" settings
check "設定の行を選んで見せる" "$(selected_id)" settings
shot settings

[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
