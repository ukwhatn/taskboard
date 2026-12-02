#!/bin/bash
# iPhone の画面の道筋（根の案件・右下のボタン・切り替えの一覧・案件の節・主の会話・右から引き出す欄・設定のシート）を、
# 架空のデータ（demo+demo-laptop）で iOS シミュレータに通し、各段を $out/phone-nav-*.png に撮る。
# 指の長押しとなぞりは simctl で送れないので、debug の口（/phone）で同じ状態にしてから撮る。指の操作そのものは実機で確かめる。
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
post /phone '{"scope": "board/demo-studio/demo-store"}' >/dev/null
post /phone '{"newTask": true}' >/dev/null
shot newtask
curl -sf "http://127.0.0.1:$port/state" | python3 -c "import json,sys; d=json.load(sys.stdin); print('起票のシート', d['newTaskSheet'])"
[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
