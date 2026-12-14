#!/bin/bash
# 見張り盤の対応待ちの判断待ちの文書の札と、文書だけのモーダル（［前の文書］［次の文書］）を確かめる。
# 前半は fixtures の demo（判断待ちの文書 2 つ）で、札が対応待ちに会話の札と混ざって出るか、押すとタスクを開かずにモーダルが開くか、
# 次へ移ると位置が変わるか、［タスクで開く］でタスクの画面へ移るか、バッジの数が文書の札で増えないかを見る。fixtures は本文を返せないので本文は空状態になる。
# 後半は一時の daemon に架空の文書を 2 つ載せ、モーダルの本文の中の欄で答えても文書を出したままにするか、次へ移ると答えた文書が並びから抜けるか、
# 最後に「判断待ちの文書はありません」になるかを見る。シートの中のボタンは /click で押せないので、帯のボタンと同じ関数を debug の POST /home/judgment で呼ぶ。
# 各段の画面を $out/judgment-*.png に撮る。後ろで作ったシートの WKWebView は窓の撮影に写らない（別ウィンドウの文書でも同じ。2026-12-14 に実測）ので、
# 本文は WKWebView の写し（/doc/screenshot）を $out/judgment-*-body.png に撮る。
#
#   scripts/ui/check-judgment.sh     先に swift build と Mac アプリ（DerivedDataOpt）のビルドを済ませておく
#   DAEMON_PORT（既定 5824）、PORT（既定 5825）、WIDTH（既定 1500）、HEIGHT（既定 1000）、SCHEME（既定 light）
set -uo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
source "$here/scripts/ui/ports.sh"
fails=0
check() { # 名前 実際 期待
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2（期待: $3）"; fails=$((fails + 1)); fi
}
home() { ui_get /state | python3 -c "import json,sys; h=json.load(sys.stdin)['home']; print($1)"; }
judgment() { ui_post /home/judgment "$1" | python3 -c "import json,sys; d=json.load(sys.stdin); j=d.get('judgment') or {}; print($2)"; }
shot() { sleep "${2:-1}"; ui_post /window/order '{"back": true}' >/dev/null; ui_capture "$out/judgment-$1.png"; echo "$out/judgment-$1.png"; }
body_shot() { ui_post /doc/screenshot >"$out/judgment-$1-body.png" && echo "$out/judgment-$1-body.png"; }

# 前半: fixtures
export SCENARIO=demo HOME_LAYOUT=conversations PORT=${PORT:-5825}
source "$here/scripts/ui/lib.sh"
ui_launch >/dev/null 2>&1
ui_frame "${WIDTH:-1500}" "${HEIGHT:-1000}"
ui_post /appearance "{\"scheme\": \"${SCHEME:-light}\"}" >/dev/null
check "文書の札の数" "$(home 'h["counts"]["documents"]')" 2
check "対応待ちに会話と文書の札が混ざる" "$(home '",".join("doc" if k.startswith("doc:") else "conv" for k in h["waiting"])')" "doc,conv,doc,conv,conv"
check "文書の札の数え方" "$(home '";".join(f"{d["task"]}:{d["questions"]}:{d["drafts"]}" for d in h["documents"])')" "222:1:0;216:1:0"
badge=$(home 'h["badge"]')
# バッジは受信箱の対応待ち（会話の問いを除く）と会話の対応待ちの札の数。文書の札は受信箱の質問と同じ事実なので足さない
expected=$(python3 -c 'import json,sys; i=json.loads(sys.argv[1]); h=json.loads(sys.argv[2]); print(sum(1 for x in i["items"] if x["group"] == "waiting" and x["kind"] != "応答待ち") + h["counts"]["waiting"])' \
    "$(ui_get /inbox)" "$(ui_get /state | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["home"]))')")
check "バッジは文書の札を足さない" "$badge" "$expected"
shot board
check "開くとモーダルの 1 件目" "$(judgment '{"action":"open"}' 'f"{j["position"]}/{j["count"]}:{d["selectedTask"]}"')" "1/2:None"
shot open
check "次の文書で 2 件目" "$(judgment '{"action":"next"}' 'f"{j["position"]}/{j["count"]}"')" "2/2"
shot next
check "モーダルの間もバッジは同じ" "$(home 'h["badge"]')" "$badge"
check "最後の文書から次へは先頭へ戻る（どちらも判断待ち）" "$(judgment '{"action":"next"}' 'f"{j["position"]}/{j["count"]}"')" "1/2"
check "［タスクで開く］でモーダルを閉じてタスクを開く" "$(judgment '{"action":"task"}' 'f"{d["judgment"]}:{d["selectedTask"]}"')" "None:demo-studio/#222"
kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null

# 後半: 一時の daemon の文書
daemon_port=${DAEMON_PORT:-$(free_port 5824)}
work=$(mktemp -d /tmp/taskboard-judgment.XXXXXX)
"$here/.build/debug/taskboard" serve --support-dir "$work/support" --port "$daemon_port" >"$work/daemon.log" 2>&1 &
daemon=$!
cleanup() { kill "${pid:-}" "$daemon" 2>/dev/null; wait "$daemon" 2>/dev/null; rm -rf "$work"; }
trap cleanup EXIT
for _ in $(seq 40); do curl -sf "http://127.0.0.1:$daemon_port/v1/health" >/dev/null && break; sleep 0.25; done
machine=$(python3 -I "$here/scripts/fixtures/demo-docs.py" "$here/.build/debug/taskboard" "$daemon_port" "$work/support" | tail -1) || exit 1
(umask 077; printf 'Authorization: Bearer %s\n' "$(cat "$work/support/token")" >"$work/auth")
api() { curl -sf -H @"$work/auth" -H 'Content-Type: application/json' "http://127.0.0.1:$daemon_port$1" "${@:2}"; }
body=$(python3 -c 'import json; print(json.dumps({"name": "cache.md", "format": "markdown", "title": "検索のキャッシュの相談", "content": "# キャッシュ\n\n結果を残すと応答が 40 ms 縮みます。\n\n<!-- ask: q1 -->\n",
    "questions": [{"id": "q1", "question": "検索の結果を 5 分キャッシュしますか", "options": [{"label": "する", "recommended": True}, {"label": "しない"}]}]}, ensure_ascii=False))')
doc=$(api /v1/tasks/2/docs -XPOST -d "$body" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("docID") or d["document"]["docID"])')
ask=$(api /v1/state | python3 -c 'import json,sys; print(max(a["askID"] for a in json.load(sys.stdin)["asks"] if a["taskNumber"] == 2))')

export SCENARIO= EXTRA_ARGS="--daemon-url=http://127.0.0.1:$daemon_port --token-file=$work/support/token --local-only"
ui_launch >/dev/null 2>&1
trap cleanup EXIT # ui_launch がアプリを止める trap に置き換えるので付け直す
ui_frame "${WIDTH:-1500}" "${HEIGHT:-1000}"
ui_post /appearance "{\"scheme\": \"${SCHEME:-light}\"}" >/dev/null
check "一時の daemon の文書の札" "$(home '",".join(d["title"] for d in h["documents"])')" "会員ランクの計画,検索のキャッシュの相談"
# 質問 3 問（2 問の束と 1 問の束）と文面 1 本。会話は無い
check "バッジは受信箱の対応待ちの数のまま" "$(home 'h["badge"]')" 3
check "計画書から開く" "$(judgment '{"action":"open","doc":1}' 'f"{j["position"]}/{j["count"]}:{j["pending"]}:{d["selectedTask"]}"')" "1/2:True:None"
shot doc-open 4
body_shot doc-open
check "次の文書で相談へ" "$(judgment '{"action":"next"}' 'f"{j["position"]}/{j["count"]}:{j["current"]}"')" "2/2:$machine/doc/$doc"
# 本文にフォーカスがあり入力欄が無いときの Esc でモーダルを閉じる（前面に出さずに起動したので、本文の窓に直に渡す /doc/key で送る）。同じ文書で開き直す
sleep 3
ui_post /doc/key '{"key": "escape"}' >/dev/null
sleep 0.5
check "本文で Esc を押すとモーダルを閉じる" "$(home 'h.get("judgment")')" None
check "同じ文書で開き直す" "$(judgment '{"action":"open","doc":'"$doc"'}' 'f"{j["position"]}/{j["count"]}:{j["current"]}"')" "2/2:$machine/doc/$doc"
sleep 3
ui_post /ask/answer "{\"askID\": $ask, \"answers\": [{\"questionID\": \"q1\", \"selected\": [\"する\"]}]}" >/dev/null
sleep 2
check "答えても文書を出したまま、位置も同じ" "$(home 'f"{h["judgment"]["position"]}/{h["judgment"]["count"]}:{h["judgment"]["pending"]}:{h["counts"]["documents"]}"')" "2/2:False:1"
shot answered 2
body_shot answered
check "次へ移ると答えた文書が抜ける" "$(judgment '{"action":"next"}' 'f"{j["position"]}/{j["count"]}:{j["current"]}"')" "1/1:$machine/doc/1"
sleep 4
# 本文の中の欄で答える（MessageProxy を通る本物の経路）
js() { python3 -c 'import json,sys; print(json.dumps({"script": sys.argv[1]}))' "$1" >"$work/js.json"; ui_post /doc/js @"$work/js.json" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("result", ""))'; }
js "document.querySelector('[data-tb-card=\"ask:q1\"] .tb-option').click(); document.querySelectorAll('[data-tb-card=\"ask:q2\"] .tb-option')[1].click(); document.querySelector('[data-tb-card=\"draft:announce\"] .tb-approve').click(); 'ok'" >/dev/null
sleep 1
js "document.querySelector('#tb-bar-forms .tb-primary').click(); 'ok'" >/dev/null
for _ in $(seq 20); do [ "$(home 'h["counts"]["documents"]')" = 0 ] && break; sleep 0.5; done
check "モーダルの本文の欄で答えると判断待ちが無くなる" "$(home 'h["counts"]["documents"]')" 0
check "答えた計画書を出したまま" "$(home 'f"{h["judgment"]["position"]}/{h["judgment"]["count"]}:{h["judgment"]["pending"]}:{h["judgment"]["canForward"]}"')" "1/1:False:True"
shot plan-answered 2
body_shot plan-answered
check "最後の次は「判断待ちの文書はありません」" "$(judgment '{"action":"next"}' 'f"{j["current"]}:{j["count"]}"')" "None:0"
shot finished
check "閉じる" "$(judgment '{"action":"close"}' 'd["judgment"]')" None
[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
