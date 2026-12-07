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
check "空の語は対応待ち・ピン留め・最近見た会話" "$(nav sections)" "attention pinned recent"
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
# 根の一覧の「会話」の節（docs/app/phone.md）。今から数えた時刻の会話に替え、Mac・iPad のサイドバーと同じ並びと件数かを見る
post /new-task '{"close": true}' >/dev/null
post /phone '{"scope": "overview"}' >/dev/null
post /sidebar/pin '{"number": 216, "machine": "demo-studio", "pinned": false}' >/dev/null
source "$(dirname "$0")/lib-conversations.sh"
seed_conversations "$port"
convs() { curl -sf "http://127.0.0.1:$port/state" | python3 -c "import json,sys; v=json.load(sys.stdin)['sidebarConversations']['$1']; print(' '.join(v) if isinstance(v, list) else v)"; }
check "実行中は始まった時刻の新しい順" "$(convs running)" "$CONVERSATIONS_RUNNING"
check "最近終わったは終わった時刻の新しい順に 10 件" "$(convs recent)" "$CONVERSATIONS_RECENT"
check "終了した会話" "$(convs ended)" d-coupon
# 対応待ちの節の下まで送って、会話の節を撮る
post /scroll '{"to": "top"}' >/dev/null
post /scroll '{"dy": 700}' >/dev/null
shot conversations
post /phone '{"openConversation": "demo-studio/d-e2e"}' >/dev/null
check "会話の行を押すと会話を積む" "$(curl -sf "http://127.0.0.1:$port/state" | python3 -c "import json,sys; print((json.load(sys.stdin).get('activeConversation') or {}).get('key'))")" demo-studio/d-e2e
shot conversation-open
post /phone '{"scope": "overview"}' >/dev/null
post /phone '{"conversationsExpanded": false}' >/dev/null
check "見出しで折りたたむ" "$(convs expanded)" False
post /scroll '{"to": "top"}' >/dev/null
post /scroll '{"dy": 700}' >/dev/null
shot conversations-folded
post /phone '{"conversationsExpanded": true}' >/dev/null

[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
