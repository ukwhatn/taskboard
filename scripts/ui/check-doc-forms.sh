#!/bin/bash
# 文書の本文の中の質問の欄（選択肢・自由記述・回答の送信・会話で説明を求める・別の画面から戻っても書きかけが残る・publish し直しても書きかけが残る）と、送る文面の欄（承認・理由を選んで閉じる・伝えずに閉じる）を、
# 一時の daemon に載せた架空の文書で確かめる。
# demo-docs.py で計画書（質問 2 問と送る文面 1 本を本文の印に置いたもの）を載せ、欄のボタンと入力欄を本文の JS から押して（MessageProxy を通る本物の経路）、
# 送った回答と承認が daemon に届いたかを API で確かめる。閉じる文面と閉じる質問は、文書をもう 1 つずつ API で載せて通す。
# 閉じた理由と説明の求めが会話への知らせになったか（理由を選ばずに閉じたときはならないか）は、未受領の知らせを feedback/take で取り出して数える。
# 各段の画面を $out/doc-forms-*.png に撮る。
#
#   scripts/ui/check-doc-forms.sh     先に swift build と Mac アプリ（DerivedDataOpt）のビルドを済ませておく
#   DAEMON_PORT（既定 5822）、PORT（既定 5823）、WIDTH（既定 1400）、HEIGHT（既定 1000）、SCHEME（既定 light）
set -uo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
source "$here/scripts/ui/ports.sh"
daemon_port=${DAEMON_PORT:-$(free_port 5822)}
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
judgments() { # タスクの番号。未受領の判断待ちの知らせを取り出し、「kind:reason:target:題」を | でつないで出す（取り出すと受領済みになる）
    api "/v1/tasks/$1/feedback/take" -XPOST | python3 -c 'import json,sys; print("|".join(":".join([j["kind"], j.get("reason") or "", j["target"], ",".join(j["subjects"])]) for j in json.load(sys.stdin)["bundle"].get("judgments", [])))'
}
wait_judgments() { # タスクの番号 期待。届くまで待つ（取り出した分は足し合わせる）
    local got="" next
    for _ in $(seq 20); do next=$(judgments "$1"); [ -n "$next" ] && got="${got:+$got|}$next"; [ "$got" = "$2" ] && break; sleep 0.5; done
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

# ［会話で説明を求める］: 問いは開いたまま、説明の求めが会話への知らせになる。押した後はボタンが止まり、案内が出る
explain_button="document.querySelector('[data-tb-card=\"ask:q1\"] .tb-explain button')"
check "問いの欄に［会話で説明を求める］" "$(js "$explain_button?.textContent")" "会話で説明を求める"
js "$explain_button.click(); 'ok'" >/dev/null
check "説明の求めが会話への知らせになる" "$(wait_judgments 1 "explain::question:ランクを決める期間はどちらにしますか")" "explain::question:ランクを決める期間はどちらにしますか"
check "説明を求めた後も問いは開いたまま" "$(api /v1/state | python3 -c 'import json,sys; print([a["status"] for a in json.load(sys.stdin)["asks"] if a["askID"] == 1][0])')" open
check "求めた後は案内が出る" "$(wait_for "document.querySelector('[data-tb-card=\"ask:q1\"] .tb-explain .tb-hint')?.textContent" "会話に説明を求めました。返答を読んでから答えてください。")" "会話に説明を求めました。返答を読んでから答えてください。"
check "求めた後はボタンが止まる" "$(js "String($explain_button.disabled)")" true
js "document.querySelector('[data-tb-card=\"ask:q1\"]').scrollIntoView({ block: 'center' }); 'ok'" >/dev/null
sleep 1
shot explain

# 選択肢を押すと選んだ印が付き、もう 1 問が残る間は送信できない
js "document.querySelector('[data-tb-card=\"ask:q1\"] .tb-option').click(); 'ok'" >/dev/null
check "押した選択肢を選ぶ" "$(wait_for "[...document.querySelectorAll('[data-tb-card=\"ask:q1\"] .tb-option')].map(b => b.getAttribute('aria-checked')).join(',')" "true,false")" "true,false"
check "1 問だけでは送信できない" "$(js "String($send_button.disabled)")" true
# 自由記述だけでも答えになる
js "(() => { const a = document.querySelector('[data-tb-card=\"ask:q2\"] textarea'); a.value = '送料は別の施策で扱います。'; a.dispatchEvent(new Event('input')); return 'ok'; })()" >/dev/null
check "自由記述で答えると送信できる" "$(wait_for "String($send_button.disabled)" false)" false
check "送信のボタンの名前" "$(js "$send_button.textContent")" "回答を送信"
# 送る文面を承認の印にすると、ボタンが回答と承認の両方を送る名前になる
js "document.querySelector('[data-tb-card=\"draft:announce\"] .tb-approve').click(); 'ok'" >/dev/null
check "承認の印" "$(wait_for "document.querySelector('[data-tb-card=\"draft:announce\"] .tb-form-head .tb-accent')?.textContent" "承認する")" "承認する"
check "承認のボタンが［承認を外す］になる" "$(js "document.querySelector('[data-tb-card=\"draft:announce\"] .tb-approve').textContent")" "承認を外す"
check "回答と承認を一緒に送る" "$(js "$send_button.textContent")" "回答と承認を送信"
shot filled

# 書きかけのまま別のタスクへ移って戻っても、選んだ選択肢・書いた文・承認の印・コメントの書きかけが残る（文書の画面が作り直されても AppModel.documentInputs から戻す）
js "(() => { __tbThreads.compose(null); const a = document.querySelector('[data-tb-composer-text]'); a.value = '期間の根拠を追記してください。'; a.dispatchEvent(new Event('input')); return 'ok'; })()" >/dev/null
sleep 1
ui_post /navigate "{\"url\": \"taskboard://task/$machine/2\"}" >/dev/null
sleep 2
ui_post /navigate "{\"url\": \"taskboard://task/$machine/1/doc/1\"}" >/dev/null
sleep 3
check "戻ると選んだ選択肢が残る" "$(wait_for "[...document.querySelectorAll('[data-tb-card=\"ask:q1\"] .tb-option')].map(b => b.getAttribute('aria-checked')).join(',')" "true,false")" "true,false"
check "戻ると書いた文が残る" "$(js "document.querySelector('[data-tb-card=\"ask:q2\"] textarea')?.value")" "送料は別の施策で扱います。"
check "戻ると承認の印が残る" "$(js "document.querySelector('[data-tb-card=\"draft:announce\"] .tb-approve')?.textContent")" "承認を外す"
check "戻るとコメントの書きかけが残る" "$(js "document.querySelector('[data-tb-composer-text]')?.value")" "期間の根拠を追記してください。"
js "__tbThreads.closeComposer(); 'ok'" >/dev/null
check "戻った後も回答と承認を一緒に送る" "$(js "$send_button.textContent")" "回答と承認を送信"
shot restored

js "$send_button.click(); 'ok'" >/dev/null
check "daemon の質問が回答済みになる" "$(wait_api /v1/state '[a["status"] for a in d["asks"] if a["askID"] == 1][0]' answered)" answered
check "daemon の回答" "$(api /v1/state | python3 -c 'import json,sys; a=[a for a in json.load(sys.stdin)["asks"] if a["askID"] == 1][0]; print("|".join(":".join([x["questionID"], ",".join(x["selected"]), x.get("freeText") or ""]) for x in a["answers"]))')" "q1:直近 12 か月:|q2::送料は別の施策で扱います。"
check "daemon の文面が承認済みになる" "$(wait_api /v1/docs/1 '[x for x in d["drafts"] if x["id"] == "announce"][0].get("answer") is not None' True)" True
check "欄に回答済みと出る" "$(wait_for "[...document.querySelectorAll('[data-tb-card=\"ask:q1\"] .tb-chip')].some(c => c.textContent === '回答済み') + ''" true)" true
check "文面に承認済みと出る" "$(wait_for "String(!!document.querySelector('[data-tb-card=\"draft:announce\"] .tb-status:last-child')?.textContent.startsWith('✓ 承認済み'))" true)" true
check "送った後は帯が消える" "$(wait_for "String(document.getElementById('tb-forms-bar').hidden)" true)" true
shot sent

# 印の無い文面は本文の末尾に置き、［文面を閉じる］のメニューで承認せずに閉じる。理由を選ぶと会話に伝え、［会話に伝えずに閉じる］は伝えない
body=$(python3 -c 'import json; print(json.dumps({"name": "followup.md", "format": "markdown", "title": "検索の改善の報告", "content": "# 検索の改善\n\n応答は 180 ms になりました。\n",
    "drafts": [{"id": "followup", "title": "検索の改善の告知", "to": "#shop-dev", "body": "商品検索の応答を 180 ms にしました。"},
               {"id": "followup-ops", "title": "検索の改善の連絡", "to": "#shop-ops", "body": "検索の監視の閾値を 200 ms にします。"}]}, ensure_ascii=False))')
doc=$(api /v1/tasks/2/docs -XPOST -d "$body" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("docID") or d["document"]["docID"])')
ui_post /navigate "{\"url\": \"taskboard://task/$machine/2/doc/$doc\"}" >/dev/null
sleep 4
check "印の無い文面は末尾" "$(wait_for "String(!!document.querySelector('#tb-forms-end [data-tb-card=\"draft:followup\"]'))" true)" true
check "承認の印が無い間は送信できない" "$(js "String($send_button.disabled)")" true
menu() { echo "document.querySelector('[data-tb-card=\"$1\"] details.tb-close')"; }
js "$(menu draft:followup).querySelector('summary').click(); 'ok'" >/dev/null
check "［文面を閉じる］で理由のメニューが開く" "$(wait_for "String($(menu draft:followup).open)" true)" true
check "メニューの項目" "$(js "[...$(menu draft:followup).querySelectorAll('.tb-menu-item')].map(b => b.textContent).join(',')")" "自分で対応した,不要になった,会話に伝えずに閉じる"
shot close-menu
js "$(menu draft:followup).querySelector('[data-tb-reason=\"unneeded\"]').click(); 'ok'" >/dev/null
check "daemon の文面が閉じる" "$(wait_api "/v1/docs/$doc" '[x for x in d["drafts"] if x["id"] == "followup"][0].get("closedAt") is not None' True)" True
check "理由を選んで閉じた文面が会話への知らせになる" "$(wait_judgments 2 "closed:unneeded:draft:検索の改善の告知")" "closed:unneeded:draft:検索の改善の告知"
check "閉じた文面に取り下げ済みと出る" "$(wait_for "document.querySelector('[data-tb-card=\"draft:followup\"] .tb-form-head .tb-chip')?.textContent" "取り下げ済み")" "取り下げ済み"
check "閉じた文面には承認のボタンが無い" "$(js "String(document.querySelectorAll('[data-tb-card=\"draft:followup\"] .tb-actions').length)")" 0
js "$(menu draft:followup-ops).querySelector('[data-tb-reason=\"\"]').click(); 'ok'" >/dev/null
check "伝えずに閉じた文面も閉じる" "$(wait_api "/v1/docs/$doc" '[x for x in d["drafts"] if x["id"] == "followup-ops"][0].get("closedAt") is not None' True)" True
sleep 2
check "伝えずに閉じた文面は会話への知らせにならない" "$(judgments 2)" ""
shot closed

# 下の帯の［質問を閉じる］のメニューで、理由を選んで質問を閉じる
body=$(python3 -c 'import json; print(json.dumps({"name": "cache.md", "format": "markdown", "title": "検索のキャッシュの相談", "content": "# キャッシュ\n\n<!-- ask: q1 -->\n",
    "questions": [{"id": "q1", "question": "検索の結果を 5 分キャッシュしますか", "options": [{"label": "する", "recommended": True}, {"label": "しない"}]}]}, ensure_ascii=False))')
doc=$(api /v1/tasks/2/docs -XPOST -d "$body" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("docID") or d["document"]["docID"])')
ask=$(api /v1/state | python3 -c 'import json,sys; print(max(a["askID"] for a in json.load(sys.stdin)["asks"] if a["taskNumber"] == 2))')
ui_post /navigate "{\"url\": \"taskboard://task/$machine/2/doc/$doc\"}" >/dev/null
sleep 4
bar_menu="document.querySelector('#tb-bar-forms details.tb-close')"
check "帯に［質問を閉じる］のメニュー" "$(wait_for "$bar_menu?.querySelector('summary').textContent" "質問を閉じる")" "質問を閉じる"
js "$bar_menu.querySelector('summary').click(); 'ok'" >/dev/null
check "帯のメニューは上に開く" "$(wait_for "String($bar_menu.open && $bar_menu.classList.contains('tb-up'))" true)" true
shot close-ask-menu
js "$bar_menu.querySelector('[data-tb-reason=\"handled\"]').click(); 'ok'" >/dev/null
check "daemon の質問が取り下げになる" "$(wait_api /v1/tasks/2/asks "[a[\"status\"] for a in d if a[\"askID\"] == $ask][0]" cancelled)" cancelled
check "理由を選んで閉じた質問が会話への知らせになる" "$(wait_judgments 2 "closed:handled:question:検索の結果を 5 分キャッシュしますか")" "closed:handled:question:検索の結果を 5 分キャッシュしますか"
check "閉じた質問に取り下げ済みと出る" "$(wait_for "[...document.querySelectorAll('[data-tb-card=\"ask:q1\"] .tb-chip')].some(c => c.textContent === '取り下げ済み') + ''" true)" true
shot closed-ask

# 質問専用の文書を publish し直すと、未回答の問いは新しい ask で出し直される。書きかけの答えは、問いの id と文が同じ問いにだけ引き継ぐ
questions_doc() { # q2 の問いの文
    python3 -c 'import json,sys; print(json.dumps({"name": "questions.md", "format": "markdown", "title": "未回答の問い", "content": "# 問い\n\n## 表示件数\n\n<!-- ask: q1 -->\n\n## 並び順\n\n<!-- ask: q2 -->\n",
        "questions": [{"id": "q1", "question": "一覧の表示件数を何件にしますか", "options": [{"label": "20 件", "recommended": True}, {"label": "50 件"}]},
                      {"id": "q2", "question": sys.argv[1], "options": [{"label": "新しい順", "recommended": True}, {"label": "古い順"}]}]}, ensure_ascii=False))' "$1"
}
doc=$(api /v1/tasks/2/docs -XPOST -d "$(questions_doc "一覧の並び順をどうしますか")" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("docID") or d["document"]["docID"])')
ui_post /navigate "{\"url\": \"taskboard://task/$machine/2/doc/$doc\"}" >/dev/null
sleep 4
js "document.querySelectorAll('[data-tb-card=\"ask:q1\"] .tb-option')[1].click(); 'ok'" >/dev/null
js "document.querySelectorAll('[data-tb-card=\"ask:q2\"] .tb-option')[1].click(); 'ok'" >/dev/null
check "出し直す前に選んだ選択肢" "$(wait_for "[...document.querySelectorAll('[data-tb-card=\"ask:q1\"] .tb-option')].map(b => b.getAttribute('aria-checked')).join(',')" "false,true")" "false,true"
first=$(api /v1/state | python3 -c 'import json,sys; print(max(a["askID"] for a in json.load(sys.stdin)["asks"] if a["taskNumber"] == 2))')
api /v1/tasks/2/docs -XPOST -d "$(questions_doc "一覧の並び順の既定をどちらにしますか")" >/dev/null
second=$(wait_api /v1/state "max(a['askID'] for a in d['asks'] if a['taskNumber'] == 2) > $first" True)
check "publish し直すと問いが新しい ask になる" "$second" True
# 前の版の画面でも q1 は同じ選択なので、先に q2 で新しい版が画面に出るのを待つ
check "問いの文が変わった問いは引き継がない" "$(wait_for "[...document.querySelectorAll('[data-tb-card=\"ask:q2\"] .tb-option')].map(b => b.getAttribute('aria-checked')).join(',')" "false,false")" "false,false"
check "問いの文が同じ問いは選んだ選択肢が残る" "$(wait_for "[...document.querySelectorAll('[data-tb-card=\"ask:q1\"] .tb-option')].map(b => b.getAttribute('aria-checked')).join(',')" "false,true")" "false,true"
shot republished
[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
