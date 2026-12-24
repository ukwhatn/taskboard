#!/bin/bash
# 拡張機能（mod。docs/app/mods.md）を、API の版 1 の全部を使う mod（scripts/mods/contract）で確かめる。
#   1. 名前の一覧（出来事・場所・部品・$ の口）が、約束の一覧（scripts/mods/api-v1.json）から減っていないか
#   2. 一時の daemon に繋ぎ、書き込み（作成・題と期日・移動・作業項目）が届くか、出来事が届くか、$.data の項目が約束から減っていないか
#   3. 失敗する hook・終わらない hook があっても、ほかの mod とアプリが動き続けるか。保存すると読み直すか
#   4. 置いただけの mod は動かず、有効にすると動くか。前の起動が終わらなかったときは止めて起動するか
#   5. 見本の mod（App/Resources/Mods/examples）が全部読み込めて、描けるか
# 画面は $out/mods-*.png に撮る。どれも一時のフォルダで動かし、利用者の mod と設定には触らない。
#
#   scripts/ui/check-mods.sh   先に swift build と Mac アプリ（DerivedDataOpt）のビルドを済ませておく
#   UPDATE_CONTRACT=1 で、足した分を約束の一覧に入れる（減らす・改名するときは使わない）
set -uo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
source "$here/scripts/ui/ports.sh"
work=$(mktemp -d /tmp/taskboard-mods.XXXXXX)
daemon=
pid=
cleanup() { kill ${pid:-} ${daemon:-} 2>/dev/null; wait ${daemon:-} 2>/dev/null; rm -rf "$work"; }
trap cleanup EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2（期待: $3）"; fails=$((fails + 1)); fi; }
mods() { ui_get /mods | python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
wait_mods() { local got; for _ in $(seq "${3:-24}"); do got=$(mods "$1" 2>/dev/null); [ "$got" = "$2" ] && break; sleep 0.25; done; echo "$got"; }
logged() { wait_mods "any('''$1''' in l for l in d['logs'])" True; }
shot() { ui_post /window/order '{"back": true}' >/dev/null; ui_capture "$out/mods-$1.png" "${2:-}" && echo "$out/mods-$1.png"; }
launch() { ui_launch >/dev/null 2>"$work/launch.log"; grep "1 度前面に出す" "$work/launch.log"; trap cleanup EXIT; ui_frame "${WIDTH:-1500}" "${HEIGHT:-940}"; }
quit() { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; pid=; }

# 1. 約束の一覧
jsc=/System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc
echo "print(eval(readFile('$here/App/Resources/Mods/prelude.js')).contract())" >"$work/contract.js"
"$jsc" "$work/contract.js" >"$work/contract.json"
compare() { # 今の一覧の JSON、約束の一覧の鍵。約束から減ったものを出す
    python3 -I - "$1" "$here/scripts/mods/api-v1.json" "$2" "${UPDATE_CONTRACT:-}" <<'PY'
import json, sys
now, path, key, update = json.load(open(sys.argv[1])), sys.argv[2], sys.argv[3], sys.argv[4]
try: promised = json.load(open(path))
except FileNotFoundError: promised = {}
def missing(want, have, at):
    if isinstance(want, dict):
        return [m for k, v in want.items() for m in (missing(v, have[k], f"{at}.{k}") if isinstance(have, dict) and k in have else [f"{at}.{k}"])]
    if isinstance(want, list): return [f"{at}.{v}" for v in want if v not in (have or [])]
    return []
lost = missing(promised.get(key, {}), now, key)
print(" ".join(lost) or "なし")
added = missing(now, promised.get(key, {}), key)
if added: print("約束の一覧に無いもの: " + " ".join(added), file=sys.stderr)
if update and not lost:
    promised[key] = now
    json.dump(promised, open(path, "w"), ensure_ascii=False, indent=1, sort_keys=True); open(path, "a").write("\n")
PY
}
check "名前の一覧が約束から減っていない" "$(compare "$work/contract.json" names)" なし
check "型の文書に全部の名前がある" "$(python3 -I -c "
import json, re
now = json.load(open('$work/contract.json')); text = open('$here/App/Resources/Mods/taskboard-mods.d.ts').read()
names = now['events'] + now['wraps'] + list(now['values']) + [v for l in now['values'].values() for v in l] + now['places'] + now['elements'] + list(now['interface']) + [v for l in now['interface'].values() if isinstance(l, list) for v in l]
print(' '.join(n for n in names if not re.search(r'(?<![\\w.])' + re.escape(n) + r'(?![\\w.])', text)) or 'なし')")" なし

# 2〜3. 一時の daemon
daemon_port=$(free_port 5824)
"$here/.build/debug/taskboard" serve --support-dir "$work/support" --port "$daemon_port" >"$work/daemon.log" 2>&1 &
daemon=$!
for _ in $(seq 40); do curl -sf "http://127.0.0.1:$daemon_port/v1/health" >/dev/null && break; sleep 0.25; done
python3 -I "$here/scripts/fixtures/demo-docs.py" "$here/.build/debug/taskboard" "$daemon_port" "$work/support" >/dev/null || exit 1
(umask 077; printf 'Authorization: Bearer %s\n' "$(cat "$work/support/token")" >"$work/auth")
api() { curl -sf -H @"$work/auth" -H 'Content-Type: application/json' "http://127.0.0.1:$daemon_port$1" "${@:2}"; }
task() { api /v1/state | python3 -c "import json,sys; d=json.load(sys.stdin); t={t['number']:t for t in d['tasks']}; w=d['workItems']; print($1)"; }

mkdir "$work/mods" && cp -R "$here/scripts/mods/contract" "$work/mods/"
export SCENARIO= PORT=5826 EXTRA_ARGS="--daemon-url=http://127.0.0.1:$daemon_port --token-file=$work/support/token --local-only --mods-dir=$work/mods"
source "$here/scripts/ui/lib.sh"
launch
check "読み込んで動く" "$(wait_mods "[m['alive'] for m in d['mods']]" "[True]")" "[True]"
check "設定の既定の値が届く" "$(logged 'options {"count":3,"flag":true,"pick":"b"}')" True
check "supports が版を見分ける" "$(logged 'supports true true true false')" True
check "人が押していない間は外を開けない" "$(logged 'refused $.app.open')" True
check "失敗した hook の理由が残る" "$(mods "'わざと失敗する' in d['errors'].get('contract','')")" True
check "失敗した hook があっても、同じ場所の別の hook は描く" "$(mods "'HomeTop||||' in d['rendered']")" True
check "データの形が届く" "$(logged 'shape {')" True
mods "json.dumps(json.loads(next(l for l in d['logs'] if 'shape {' in l).split('shape ',1)[1]))" >"$work/shape.json"
check "渡すデータの項目が約束から減っていない" "$(python3 -I -c "
import json,sys; d=json.load(open('$work/shape.json')); d.pop('conversation'); json.dump(d,open('$work/shape.json','w'))"; compare "$work/shape.json" data)" なし
shot columns
ui_post /mods/command '{"id": "contract/write", "number": 1}' >/dev/null
wait_task() { local got; for _ in $(seq 24); do got=$(task "$1" 2>/dev/null); [ "$got" = "$2" ] && break; sleep 0.25; done; echo "$got"; }
check "タスクを作る" "$(wait_task "sum(t['title']=='mod が作ったタスク' and t['note']=='メモ' for t in t.values())" 1)" 1
check "題と期日を変える" "$(wait_task "t[1]['title']+' '+t[1]['due']" "mod が変えた題 2027-01-15")" "mod が変えた題 2027-01-15"
check "列を移す" "$(wait_task "t[1]['columnID']" done)" done
check "作業項目を足す" "$(wait_task "[i['title'] for i in w if i['taskNumber']==1]" "['mod が足した項目']")" "['mod が足した項目']"
check "作成の出来事" "$(logged 'event task.created 3')" True
check "移動の出来事に、前後の列と役割が付く" "$(logged 'event task.moved 1 planning>done closed')" True
check "作業項目の出来事" "$(logged 'event work.changed 1')" True
sleep 1
shot effect ||  { sleep 1; shot effect; }
api /v1/tasks/2 -XDELETE >/dev/null
check "削除の出来事に、消える前の値が付く" "$(logged 'event task.removed 2')" True
printf '\n$.log("読み直した")\n' >>"$work/mods/contract/mod.js"
check "保存すると読み直す" "$(logged '読み直した')" True
mkdir "$work/mods/broken" && printf 'const a = 1\nconst b = ;\n' >"$work/mods/broken/mod.js"
check "書き方の誤りは行番号つきで出て、ほかの mod は動く" "$(wait_mods "'2行目' in d['errors'].get('broken','') and [m['alive'] for m in d['mods']]" "[False, True]")" "[False, True]"
check "結果のファイルに誤りが残る" "$(python3 -c "import json; d={m['name']:m for m in json.load(open('$work/mods/_status.json'))['mods']}; print('2行目' in d['broken']['error'], d['contract']['running'])")" "True True"
ui_post /mods/command '{"id": "contract/loop"}' >/dev/null
check "終わらない mod の間も、アプリは答える" "$(ui_get /state >/dev/null && echo True)" True
check "終わらない mod だけを止める" "$(wait_mods "'秒以内に終わらなかった' in d['errors'].get('contract','') and [m['alive'] for m in d['mods']]" "[False, False]" 40)" "[False, False]"
quit
kill "$daemon"; wait "$daemon" 2>/dev/null; daemon=

# 会話のある場所と、タスク画面の画面・帯（架空のデータ）
rm -rf "$work/mods" && mkdir "$work/mods" && cp -R "$here/scripts/mods/contract" "$work/mods/"
export SCENARIO=demo+demo-laptop EXTRA_ARGS="--mods-dir=$work/mods" HOME_LAYOUT=conversations
port=$(free_port 5827)
launch
check "会話の札を包む" "$(wait_mods "any(k.startswith('ConversationCard') for k in d['rendered'])" True)" True
check "組の題と並べ方を変える" "$(wait_mods "sum(k.startswith('HomeGroup') for k in d['rendered'])" 4)" 4
shot conversations
ui_post /home/layout '{"layout": "mod:contract/home"}' >/dev/null
check "ホームに足した画面を描く" "$(wait_mods "any(k.startswith('Pane|contract|home') for k in d['rendered'])" True)" True
sleep 1.5
shot pane
press() { ui_post /mods/node '{"key": "Pane|contract|home||"}' | python3 -c "
import json,sys
def walk(n):
    yield n
    for c in n['children']: yield from walk(c)
print(next(n['props']['$2']['handler'] for n in walk(json.load(sys.stdin)['node']) if n['type']=='$1' and '$2' in n['props']))"; }
ui_post /mods/press "{\"handler\": \"$(press Button onPress)\"}" >/dev/null
check "押すと関数が動き、描き直される" "$(for _ in $(seq 20); do ui_post /mods/node '{"key": "Pane|contract|home||"}' | grep -q '押した回数 1' && { echo True; break; }; sleep 0.2; done)" True
ui_post /mods/press "{\"handler\": \"$(press Toggle onChange)\", \"value\": true}" >/dev/null
check "切り替えの値が残る" "$(for _ in $(seq 20); do python3 -c "import json; print(json.load(open('$work/mods/_data/contract.json')).get('on'))" 2>/dev/null | grep True && break; sleep 0.2; done)" True
number=214
machine=$(python3 -c "import json; print(json.load(open('$here/App/Fixtures/demo.json'))['machine']['id'])")
ui_post /navigate "{\"url\": \"taskboard://task/$machine/$number\"}" >/dev/null
check "タスクの見出しと入力欄の上に足す" "$(wait_mods "all(any(k.startswith(p) for k in d['rendered']) for p in ('TaskTop', 'ComposerTop'))" True)" True
ui_post /mods/open '{"id": "contract/task"}' >/dev/null
check "タスクの右の欄に足した画面を描く" "$(wait_mods "any(k.startswith('Pane|contract|task') for k in d['rendered'])" True)" True
ui_post /presentation '{"presentation": "full"}' >/dev/null
sleep 2
shot task
check "ドラッグするタスクは id で渡る" "$(ui_post /mods/node '{"key": "Pane|contract|task|'"$machine/$number"'|"}' | python3 -c "
import json,sys
def walk(n):
    yield n
    for c in n['children']: yield from walk(c)
print(next(type(n['props']['draggable']).__name__ for n in walk(json.load(sys.stdin)['node']) if 'draggable' in n['props']))")" str
# 同じ id の画面とコマンドを持つ別の mod（見本を写して直すと、こうなる）が、互いの中身に触らない
mkdir "$work/mods/twin" && cat >"$work/mods/twin/mod.js" <<'JS'
$.ui.pane({ id: 'home', title: '写し' })
on('ui.render', { component: 'Pane', id: 'home' }, () => Text('写しの画面'))
on('command.run', () => $.log('写しが受けた'))
JS
check "写した mod を読み込む" "$(wait_mods "[m['alive'] for m in d['mods']]" "[True, True]")" "[True, True]"
ui_post /home/layout '{"layout": "mod:contract/home"}' >/dev/null
check "同じ id の画面を、別の mod が上書きしない" "$(wait_mods "any(k == 'Pane|contract|home||' for k in d['rendered'])" True; ui_post /mods/node '{"key": "Pane|contract|home||"}' | grep -c '写しの画面')" "True
0"
ui_post /mods/command '{"id": "contract/write", "number": 214}' >/dev/null
check "別の mod のコマンドを受けない" "$(sleep 1; mods "any('写しが受けた' in l for l in d['logs'])")" False
rm -rf "$work/mods/twin"
# 置き場の中に、その置き場を含むアプリの画面を置く mod（入れ子が終わらないと、アプリが落ちる）
mkdir "$work/mods/nested" && cat >"$work/mods/nested/mod.js" <<'JS'
on('ui.render', { component: 'TaskCard' }, ($, e) => Native({ name: 'TaskCard', task: e.task }))
on('ui.render', { component: 'ConversationCard' }, ($, e) => Native({ name: 'ConversationCard', conversation: e.conversation }))
on('ui.render', { component: 'HomeTop' }, () => Box({ height: 160, clip: true }, Native({ name: 'Board' })))
on('ui.render', { component: 'ComposerTop' }, ($, e) => Box({ height: 160, clip: true }, Native({ name: 'Conversation', conversation: e.conversation })))
JS
check "入れ子の mod を読み込む" "$(wait_mods "[m['alive'] for m in d['mods']]" "[True, True]")" "[True, True]"
sleep 1
for layout in conversations columns; do ui_post /home/layout "{\"layout\": \"$layout\"}" >/dev/null; sleep 1; done
check "置き場の中に同じ置き場を置いても、アプリが動き続ける" "$(ui_get /state >/dev/null && echo True)" True
shot nested
quit

# 4. 設定の画面でサンプルを追加して有効にする（実際のボタンを押す）
mkdir "$work/empty"
export EXTRA_ARGS="--mods-dir=$work/empty --mods-need-approval" HOME_LAYOUT=conversations
port=$(free_port 5831)
launch
ui_post /settings '{"section": "mods"}' >/dev/null
# /elements の条件、枠の中の横と縦の位置（0〜1）、済んだかを見る命令。窓が今の画面（Space）から外れている間は届かないので、済むまで押し直す
click() {
    local at; for _ in $(seq 8); do
        at=$(ui_get "/elements?$1" | python3 -c "
import json,sys; f=json.load(sys.stdin)['elements'][0]; print(json.dumps({'x': f['x']+f['w']*$2, 'y': f['y']+f['h']*$3}))" 2>/dev/null) && ui_post /click "$at" >/dev/null
        for _ in $(seq 5); do sleep 0.2; eval "$4" >/dev/null 2>&1 && { echo True; return; }; done
    done
    echo False
}
sleep 1.5
check "［追加］でサンプルを置く" "$(click "kind=marker&id=mod-sample:quick-actions" 0.5 0.5 '[ -f "$work/empty/quick-actions/mod.js" ]')" True
sleep 1
check "追加しただけでは動かない" "$(mods "d['active']")" False
check "切り替えると確かめる" "$(click "kind=marker&id=mod-row:quick-actions" 0.97 0.25 'ui_get "/elements?kind=button&id=action-button-1" | grep -q action-button-1')" True
shot confirm 拡張機能
check "［有効にする］で動く" "$(click "kind=button&id=action-button-1" 0.5 0.5 '[ "$(mods "d[\"active\"]")" = True ]')" True
shot settings 拡張機能
quit

# 承認と、起動に失敗した後
rm -rf "$work/mods/_data" "$work/mods/nested"
export EXTRA_ARGS="--mods-dir=$work/mods --mods-need-approval" HOME_LAYOUT=columns
port=$(free_port 5828)
launch
check "置いただけの mod は動かない" "$(mods "(d['active'], d['mods'])")" "(False, [])"
ui_post /mods/enable '{"name": "contract"}' >/dev/null
check "有効にすると動く" "$(wait_mods "[m['alive'] for m in d['mods']]" "[True]")" "[True]"
ui_post /mods/enable '{"name": "contract", "enabled": false}' >/dev/null
check "無効にすると元の表示に戻る" "$(wait_mods "(d['active'], d['rendered'])" "(False, [])")" "(False, [])"
quit
python3 -c "import plistlib; plistlib.dump({'mods.loading': True, 'mods.enabled': ['contract']}, open('$work/crashed.plist', 'wb'))"
kept=$SCENARIO
export SCENARIO= EXTRA_ARGS="--mods-dir=$work/mods --mods-need-approval --local-only --defaults-file=$work/crashed.plist --daemon-url=http://127.0.0.1:9 --token-file=$work/auth"
port=$(free_port 5829)
launch
check "前の起動が終わらなかったら、止めて起動する" "$(mods "(d['paused'], d['active'])")" "(True, False)"
ui_post /mods/resume >/dev/null
check "［再開］で動く" "$(wait_mods "(d['paused'], d['active'])" "(False, True)")" "(False, True)"
quit

# 5. 見本
rm -rf "$work/mods" && cp -R "$here/App/Resources/Mods/examples" "$work/mods"
export SCENARIO=$kept EXTRA_ARGS="--mods-dir=$work/mods"
port=$(free_port 5830)
launch
examples=$(ls "$here/App/Resources/Mods/examples" | wc -l | tr -d ' ')
check "見本が全部動く" "$(wait_mods "sum(m['alive'] and m['errors'] == 0 for m in d['mods'])" "$examples")" "$examples"
for layout in mod:due-dates/agenda mod:weekly-stats/stats conversations columns; do
    ui_post /home/layout "{\"layout\": \"$layout\"}" >/dev/null
    sleep 1
    shot "example-$(basename "$layout")"
done
check "見本を描いて失敗が無い" "$(mods "d['errors']")" "{}"

[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
