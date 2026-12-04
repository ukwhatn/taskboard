#!/bin/bash
# 文書の本文の中の質問の欄（選択肢・自由記述・回答の送信）と、送る文面の欄（承認・文面を閉じる）を、一時の daemon に載せた架空の文書で確かめる。
# demo-docs.py で計画書（質問 2 問と送る文面 1 本を本文の印に置いたもの）を載せ、欄のボタンと入力欄を本文の JS から押して（MessageProxy を通る本物の経路）、
# 送った回答と承認が daemon に届いたかを API で確かめる。閉じる文面は、印の無い文面を持つ文書をもう 1 つ API で載せて通す。各段の画面を $out/doc-forms-*.png に撮る。
#
#   scripts/ui/check-doc-forms.sh     先に swift build と Mac アプリ（DerivedDataOpt）のビルドを済ませておく
#   DAEMON_PORT（既定 5822）、PORT（既定 5823）、WIDTH（既定 1400）、HEIGHT（既定 1000）、SCHEME（既定 light）
set -uo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
daemon_port=${DAEMON_PORT:-5822}
work=$(mktemp -d /tmp/taskboard-doc-forms.XXXXXX)
"$here/.build/debug/taskboard" serve --support-dir "$work/support" --port "$daemon_port" >"$work/daemon.log" 2>&1 &
daemon=$!
cleanup() { kill "${pid:-}" "$daemon" 2>/dev/null; wait "$daemon" 2>/dev/null; rm -rf "$work"; }
trap cleanup EXIT
for _ in $(seq 40); do curl -sf "http://127.0.0.1:$daemon_port/v1/health" >/dev/null && break; sleep 0.25; done
machine=$(python3 -I "$here/scripts/fixtures/demo-docs.py" "$here/.build/debug/taskboard" "$daemon_port" "$work/support" | tail -1) || exit 1

# token はコマンドラインに載せず、ヘッダのファイルで渡す
(umask 077; printf 'Authorization: Bearer %s\n' "$(cat "$work/support/token")" >"$work/auth")
api() { curl -sf -H @"$work/auth" -H 'Content-Type: application/json' "http://127.0.0.1:$daemon_port$1" "${@:2}"; }

export SCENARIO= PORT=${PORT:-5823}
export EXTRA_ARGS="--daemon-url=http://127.0.0.1:$daemon_port --token-file=$work/support/token --local-only"
source "$here/scripts/ui/lib.sh"
ui_launch >/dev/null 2>&1
trap cleanup EXIT # ui_launch がアプリを止める trap に置き換えるので、daemon と一時ディレクトリの片付けを付け直す
ui_frame "${WIDTH:-1400}" "${HEIGHT:-1000}"
ui_post /appearance "{\"scheme\": \"${SCHEME:-light}\"}" >/dev/null
fails=0
js() { python3 -c 'import json,sys; print(json.dumps({"script": sys.argv[1]}))' "$1" >"$work/js.json"; ui_post /doc/js @"$work/js.json" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("result", ""))'; }
shot() { ui_post /window/order '{"back": true}' >/dev/null; ui_capture "$out/doc-forms-$1.png"; echo "$out/doc-forms-$1.png"; }
check() { # 名前 実際 期待
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2（期待: $3）"; fails=$((fails + 1)); fi
}
wait_for() { # JS の式 期待 回数
    local got
    for _ in $(seq "${3:-20}"); do got=$(js "$1"); [ "$got" = "$2" ] && break; sleep 0.5; done
    echo "$got"
}
wait_api() { # API の path python の式（d が JSON） 期待
    local got
    for _ in $(seq 20); do got=$(api "$1" | python3 -c "import json,sys; d=json.load(sys.stdin); print($2)" 2>/dev/null); [ "$got" = "$3" ] && break; sleep 0.5; done
    echo "$got"
}
send_button="document.querySelector('#tb-bar-forms .tb-primary')"
ui_post /navigate "{\"url\": \"taskboard://task/$machine/1/doc/1\"}" >/dev/null
sleep 4

# 本文の印の位置に欄を置き、全部に答えるまで送信できない
check "質問 1 は本文の印の位置" "$(wait_for "String(!!document.querySelector('[data-tb-slot=\"ask:q1\"] [data-tb-card=\"ask:q1\"]'))" true)" true
check "質問 2 は本文の印の位置" "$(js "String(!!document.querySelector('[data-tb-slot=\"ask:q2\"] [data-tb-card=\"ask:q2\"]'))")" true
check "送る文面は本文の印の位置" "$(js "String(!!document.querySelector('[data-tb-slot=\"draft:announce\"] [data-tb-card=\"draft:announce\"]'))")" true
check "選択肢の数" "$(js "String(document.querySelectorAll('[data-tb-card=\"ask:q1\"] .tb-option').length)")" 2
check "推奨の印" "$(js "document.querySelector('[data-tb-card=\"ask:q1\"] .tb-option .tb-accent')?.textContent")" "推奨"
check "答える前は送信できない" "$(js "String($send_button.disabled)")" true
check "帯の案内" "$(js "document.querySelector('#tb-bar-forms .tb-hint')?.textContent")" "すべての質問に答えると送信できます。"
shot top

# 選択肢を押すと選んだ印が付き、もう 1 問が残る間は送信できない
js "document.querySelector('[data-tb-card=\"ask:q1\"] .tb-option').click(); 'ok'" >/dev/null
check "押した選択肢を選ぶ" "$(wait_for "[...document.querySelectorAll('[data-tb-card=\"ask:q1\"] .tb-option')].map(b => b.getAttribute('aria-checked')).join(',')" "true,false")" "true,false"
check "1 問だけでは送信できない" "$(js "String($send_button.disabled)")" true
# 自由記述だけでも答えになる
js "(() => { const a = document.querySelector('[data-tb-card=\"ask:q2\"] textarea'); a.value = '送料は別の施策で扱います。'; a.dispatchEvent(new Event('input')); return 'ok'; })()" >/dev/null
check "自由記述で答えると送信できる" "$(wait_for "String($send_button.disabled)" false)" false
check "送信のボタンの名前" "$(js "$send_button.textContent")" "回答を送信"
# 送る文面を承認の印にすると、ボタンが回答と承認の両方を送る名前になる
js "document.querySelector('[data-tb-card=\"draft:announce\"] .tb-actions button:last-child').click(); 'ok'" >/dev/null
check "承認の印" "$(wait_for "document.querySelector('[data-tb-card=\"draft:announce\"] .tb-form-head .tb-accent')?.textContent" "承認する")" "承認する"
check "承認のボタンが［承認を外す］になる" "$(js "document.querySelector('[data-tb-card=\"draft:announce\"] .tb-actions button:last-child').textContent")" "承認を外す"
check "回答と承認を一緒に送る" "$(js "$send_button.textContent")" "回答と承認を送信"
shot filled

js "$send_button.click(); 'ok'" >/dev/null
check "daemon の質問が回答済みになる" "$(wait_api /v1/state '[a["status"] for a in d["asks"] if a["askID"] == 1][0]' answered)" answered
check "daemon の回答" "$(api /v1/state | python3 -c 'import json,sys; a=[a for a in json.load(sys.stdin)["asks"] if a["askID"] == 1][0]; print("|".join(":".join([x["questionID"], ",".join(x["selected"]), x.get("freeText") or ""]) for x in a["answers"]))')" "q1:直近 12 か月:|q2::送料は別の施策で扱います。"
check "daemon の文面が承認済みになる" "$(wait_api /v1/docs/1 '[x for x in d["drafts"] if x["id"] == "announce"][0].get("answer") is not None' True)" True
check "欄に回答済みと出る" "$(wait_for "[...document.querySelectorAll('[data-tb-card=\"ask:q1\"] .tb-chip')].some(c => c.textContent === '回答済み') + ''" true)" true
check "文面に承認済みと出る" "$(wait_for "String(!!document.querySelector('[data-tb-card=\"draft:announce\"] .tb-status:last-child')?.textContent.startsWith('✓ 承認済み'))" true)" true
check "送った後は帯が消える" "$(wait_for "String(document.getElementById('tb-forms-bar').hidden)" true)" true
shot sent

# 印の無い文面は本文の末尾に置き、［文面を閉じる］で承認せずに閉じる
body=$(python3 -c 'import json; print(json.dumps({"name": "followup.md", "format": "markdown", "title": "検索の改善の報告", "content": "# 検索の改善\n\n応答は 180 ms になりました。\n",
    "drafts": [{"id": "followup", "title": "検索の改善の告知", "to": "#shop-dev", "body": "商品検索の応答を 180 ms にしました。"}]}, ensure_ascii=False))')
doc=$(api /v1/tasks/2/docs -XPOST -d "$body" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("docID") or d["document"]["docID"])')
ui_post /navigate "{\"url\": \"taskboard://task/$machine/2/doc/$doc\"}" >/dev/null
sleep 4
check "印の無い文面は末尾" "$(wait_for "String(!!document.querySelector('#tb-forms-end [data-tb-card=\"draft:followup\"]'))" true)" true
check "承認の印が無い間は送信できない" "$(js "String($send_button.disabled)")" true
js "document.querySelector('[data-tb-card=\"draft:followup\"] .tb-actions button:first-child').click(); 'ok'" >/dev/null
check "daemon の文面が閉じる" "$(wait_api "/v1/docs/$doc" '[x for x in d["drafts"] if x["id"] == "followup"][0].get("closedAt") is not None' True)" True
check "閉じた文面に取り下げ済みと出る" "$(wait_for "document.querySelector('[data-tb-card=\"draft:followup\"] .tb-form-head .tb-chip')?.textContent" "取り下げ済み")" "取り下げ済み"
check "閉じた文面には承認のボタンが無い" "$(js "String(document.querySelectorAll('[data-tb-card=\"draft:followup\"] .tb-actions').length)")" 0
shot closed
[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
