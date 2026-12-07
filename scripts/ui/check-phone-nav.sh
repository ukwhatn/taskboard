#!/bin/bash
# iPhone の画面の道筋（根の案件・右下のボタン・切り替えの一覧・案件の節・主の会話・右から引き出す欄・移動の欄・設定のシート）を、
# 架空のデータ（demo+demo-laptop）で iOS シミュレータに通し、各段を $out/phone-nav-*.png に撮る。
# 指の長押しとなぞりと上のバーのボタンは simctl で送れないので、debug の口（/phone）で同じ状態にしてから撮る。指の操作そのものは実機で確かめる。
#
#   scripts/ui/check-phone-nav.sh     先に scripts/sync-strings.sh（iOS シミュレータのビルドを兼ねる）を済ませておく
#   SIMULATOR（既定 iPhone 18 Pro）、SCHEME（既定 light）、TEXT_SIZE（既定 large。大きな文字は accessibility-extra-large など）、OUT（既定 /tmp/tb-phone-nav）
set -uo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
out=${OUT:-/tmp/tb-phone-nav}
port=${PORT:-5794}
bundle=uk.whatn.taskboard.ios
app="$here/.build/DerivedData-iOS/Build/Products/Debug-iphonesimulator/Taskboard.app"
sim=$(xcrun simctl list devices available | sed -nE "s/^ *${SIMULATOR:-iPhone 18 Pro} \(([0-9A-F-]+)\).*/\1/p" | head -1)
[ -n "$sim" ] || { echo "シミュレータが見つからない" >&2; exit 1; }
xcrun simctl boot "$sim" 2>/dev/null
mkdir -p "$out"
cleanup() { xcrun simctl terminate "$sim" "$bundle" >/dev/null 2>&1; xcrun simctl ui "$sim" content_size large >/dev/null 2>&1; }
trap cleanup EXIT

xcrun simctl terminate "$sim" "$bundle" >/dev/null 2>&1
xcrun simctl install "$sim" "$app" || exit 1
xcrun simctl ui "$sim" appearance "${SCHEME:-light}" >/dev/null
xcrun simctl ui "$sim" content_size "${TEXT_SIZE:-large}" >/dev/null
xcrun simctl launch "$sim" "$bundle" --scenario demo+demo-laptop --debug-port "$port" >/dev/null || exit 1
for _ in $(seq 50); do curl -sf "http://127.0.0.1:$port/state" >/dev/null && break; sleep 0.2; done

post() { curl -sf -XPOST "http://127.0.0.1:$port$1" -d "$2" || { echo "FAIL $1 $2" >&2; fails=$((fails + 1)); }; }
phone() { curl -sf "http://127.0.0.1:$port/state" | python3 -c "import json,sys; print(json.load(sys.stdin)['phone']['$1'])"; }
suffix="${SCHEME:-light}-${TEXT_SIZE:-large}"
shot() { sleep "${2:-1}"; xcrun simctl io "$sim" screenshot "$out/phone-nav-$1-$suffix.png" >/dev/null 2>&1; echo "$out/phone-nav-$1-$suffix.png"; }
# 移動の欄の値（open・query・edge）と、節の id・行の id の並び
nav() { curl -sf "http://127.0.0.1:$port/state" | python3 -c "
import json,sys
d=json.load(sys.stdin)['phone']['navigator']
if '$1' == 'sections': print(' '.join(s['id'] for s in d['sections']))
elif '$1' == 'counts': print(' '.join('%s:%d/%d' % (s['id'], len(s['rows']), s['total']) for s in d['sections']))
elif '$1' == 'rows': print('\n'.join(r['id'] for s in d['sections'] for r in s['rows']))
else: print(d['$1'])"; }
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2（期待: $3）"; fails=$((fails + 1)); fi; }

post /phone '{"scope": "overview"}' >/dev/null
shot overview 2
post /phone '{"switcher": true}' >/dev/null
check "切り替えの一覧が開く" "$(phone switcherOpen)" True
shot switcher
post /phone '{"switcher": false, "scope": "board/demo-studio/demo-store"}' >/dev/null
check "根の案件が替わる" "$(phone scope)" "board/demo-studio/demo-store"
check "案件の題" "$(phone title)" "ストアフロント"
shot board
# オーケストレーターは根にせず、上に積む
post /phone '{"scope": "orchestrator/demo-studio"}' >/dev/null
check "オーケストレーターは積む" "$(phone path)" "['orchestrator/demo-studio']"
check "根は案件のまま" "$(phone scope)" "board/demo-studio/demo-store"
post /phone '{"scope": "board/demo-studio/demo-store"}' >/dev/null
check "選び直すと積んだ画面を閉じる" "$(phone path)" "[]"
# 会話のあるタスクは主の会話へ直接進み、タスクの画面を挟まない
post /phone '{"openTask": "demo-studio/216"}' >/dev/null
check "主の会話を積む" "$(phone routes | grep -c conversation)" 1
check "タスクの画面を挟まない" "$(phone showsTaskScreen)" False
shot conversation 2
post /phone '{"drawer": true}' >/dev/null
check "右から引き出す欄" "$(phone drawerOpen)" True
shot drawer
# 欄から文書を開くと、会話を閉じずに文書をシートで重ねる
post /navigate '{"url": "taskboard://task/demo-studio/216/doc/1"}' >/dev/null
check "文書を開いても会話は残る" "$(phone routes | grep -c conversation)" 1
check "文書のシート" "$(curl -sf "http://127.0.0.1:$port/state" | python3 -c "import json,sys; print(json.load(sys.stdin)['openDoc'])")" "demo-studio/doc/1"
shot doc 2
post /phone '{"drawer": false}' >/dev/null
post /phone '{"scope": "board/demo-studio/demo-store"}' >/dev/null
# タスクの少ない案件で、終わりの列が畳まれていることを撮る
post /phone '{"scope": "board/demo-studio/demo-internal"}' >/dev/null
shot board-folded
# 移動の欄。右端のなぞりと上のバーの［検索］は debug の navigator で代える（ボタンは overview・conversation の画像で見る）
post /phone '{"scope": "overview"}' >/dev/null
post /sidebar/pin '{"number": 216, "machine": "demo-studio", "pinned": true}' >/dev/null
check "根の画面の右端は移動の欄" "$(nav edge)" navigator
post /phone '{"navigator": true}' >/dev/null
check "移動の欄が開く" "$(nav open)" True
check "空の語は対応待ち・lead・ピン留め・最近見た会話" "$(nav sections)" "attention lead pinned recent"
# lead の節（印は fixtures の #200）。ピン留めしても、ピン留めの節には重ねない
post /sidebar/pin '{"number": 200, "machine": "demo-studio", "pinned": true}' >/dev/null
check "lead の節の行（印を付けた順）" "$(nav rows | grep '^lead/' | tr '\n' ' ' | sed 's/ $//')" "lead/demo-studio/200 lead/demo-studio/214 lead/demo-studio/215"
# lead の並べ替えは行の長押しのメニューの［上へ移動］［下へ移動］（/sidebar/task-move で同じ処理を通す）。根の一覧の組（sidebarTree の lead）と移動の欄の節が同じ並びになる
tree_lead() { curl -sf "http://127.0.0.1:$port/state" | python3 -c "import json,sys; d=json.load(sys.stdin); print(' '.join(map(str, next(m for m in d['sidebarTree'] if m['lead'])['lead'])))" 2>/dev/null; }
post /sidebar/task-move '{"number": 215, "machine": "demo-studio", "group": "lead", "by": -1}' >/dev/null
check "lead を［上へ移動］（移動の欄）" "$(nav rows | grep '^lead/' | tr '\n' ' ' | sed 's/ $//')" "lead/demo-studio/200 lead/demo-studio/215 lead/demo-studio/214"
check "lead を［上へ移動］（根の一覧の組）" "$(tree_lead)" "200 215 214"
post /sidebar/task-move '{"number": 200, "machine": "demo-studio", "group": "lead", "by": 1}' >/dev/null
check "lead を［下へ移動］" "$(nav rows | grep '^lead/' | tr '\n' ' ' | sed 's/ $//')" "lead/demo-studio/215 lead/demo-studio/200 lead/demo-studio/214"
post /sidebar/lead-order '{"order": ["demo-studio/214"]}' >/dev/null
check "並びに無い lead は末尾に印を付けた順で出る" "$(nav rows | grep '^lead/' | tr '\n' ' ' | sed 's/ $//')" "lead/demo-studio/214 lead/demo-studio/200 lead/demo-studio/215"
post /sidebar/lead-order '{"order": ["demo-studio/215", "demo-studio/216", "demo-studio/999"]}' >/dev/null
check "印の無いタスクと消えたタスクの記録は組に出さない" "$(nav rows | grep '^lead/' | tr '\n' ' ' | sed 's/ $//')" "lead/demo-studio/215 lead/demo-studio/200 lead/demo-studio/214"
shot navigator-lead 0
post /phone '{"navigator": false}' >/dev/null
shot overview-lead 1
post /phone '{"navigator": true}' >/dev/null
post /sidebar/lead-order '{"order": []}' >/dev/null
check "ピン留めした lead はピン留めの節に出さない" "$(nav rows | grep -c '^pinned/demo-studio/200$')" 0
post /sidebar/pin '{"number": 200, "machine": "demo-studio", "pinned": false}' >/dev/null
# 3 つの節の見出しが開いた直後に見えるよう、行は 3 件まで。見出しの数は節の全体（fixtures の対応待ちは 9 件）
check "対応待ちは 3 件まで・見出しは全体の 9" "$(nav counts | tr ' ' '\n' | grep '^attention:')" "attention:3/9"
check "どの節も行は min(3, 全体)" "$(nav counts | tr ' ' '\n' | awk -F'[:/]' '$2 != ($3 < 3 ? $3 : 3)' | wc -l | tr -d ' ')" 0
shot navigator-start
post /phone '{"navigatorQuery": "ランク"}' >/dev/null
check "語に合うタスク" "$(nav rows | grep -c '^results/task:demo-studio/216$')" 1
post /phone '{"navigatorQuery": "テスト"}' >/dev/null
sleep 1
check "会話の発言の一致" "$(nav rows | grep -c '^results/conversation:demo-studio/d-e2e$')" 1
check "コマンドは出さない" "$(nav rows | grep -c '^results/command:')" 0
shot navigator-search 0
post /phone '{"navigatorQuery": "ランク"}' >/dev/null
post /phone '{"navigatorPick": "results/task:demo-studio/216"}' >/dev/null
check "行を押すと欄を閉じる" "$(nav open)" False
check "行を押すとそのタスクの会話へ移る" "$(phone routes | grep -c conversation)" 1
check "移った先のタスク" "$(curl -sf "http://127.0.0.1:$port/state" | python3 -c "import json,sys; print(json.load(sys.stdin)['selectedTask'])")" "demo-studio/216"
check "タスクに紐づいた会話の右端はタスクの詳細" "$(nav edge)" taskDrawer
# タスクに紐づいた会話の画面でも、上のバーの［検索］で開ける。開くとタスクの詳細の欄は閉じる
post /phone '{"drawer": true}' >/dev/null
post /phone '{"navigator": true}' >/dev/null
check "ボタンで開く（タスクの会話）" "$(nav open)" True
check "タスクの詳細の欄は閉じる" "$(phone drawerOpen)" False
check "開くと語は空" "$(nav query)" ""
shot navigator-task
post /phone '{"navigatorPick": "pinned/demo-studio/216"}' >/dev/null
check "ピン留めの行を押すと閉じる" "$(nav open)" False
# タスクに紐づいていない会話の画面（オーケストレーター）は右端が移動の欄
post /phone '{"scope": "orchestrator/demo-studio"}' >/dev/null
check "オーケストレーターの右端は移動の欄" "$(nav edge)" navigator
post /phone '{"scope": "board/demo-studio/demo-store"}' >/dev/null
post /phone '{"newTask": true}' >/dev/null
shot newtask
curl -sf "http://127.0.0.1:$port/state" | python3 -c "import json,sys; d=json.load(sys.stdin); print('起票のシート', d['newTaskSheet'])"
[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
