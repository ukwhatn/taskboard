#!/bin/bash
# 文書の本文の中のコメントのスレッドと、下の帯のレビューの送信を、一時の daemon に載せた架空の文書で確かめる。
# demo-docs.py で文書を載せ、API でコメント（未解決・返信つき・解決済み・文書全体・引用の見つからないもの・下書き）を作ってから、
# 本文の中の置き場・選んだ所の下の入力欄・下書きの追加・返信・レビューの送信を通し、各段の画面を $out/doc-threads-*.png に撮る。
#
#   scripts/ui/check-doc-threads.sh     先に swift build と Mac アプリ（DerivedDataOpt）のビルドを済ませておく
#   DAEMON_PORT（既定 5798）、WIDTH（既定 1400）、HEIGHT（既定 1000）、SCHEME（既定 light）
set -uo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
source "$here/scripts/ui/ports.sh"
daemon_port=${DAEMON_PORT:-$(free_port 5798)}
work=$(mktemp -d /tmp/taskboard-doc-threads.XXXXXX)
"$here/.build/debug/taskboard" serve --support-dir "$work/support" --port "$daemon_port" >"$work/daemon.log" 2>&1 &
daemon=$!
cleanup() { kill "${pid:-}" "$daemon" 2>/dev/null; wait "$daemon" 2>/dev/null; rm -rf "$work"; }
trap cleanup EXIT
for _ in $(seq 40); do curl -sf "http://127.0.0.1:$daemon_port/v1/health" >/dev/null && break; sleep 0.25; done
machine=$(python3 -I "$here/scripts/fixtures/demo-docs.py" "$here/.build/debug/taskboard" "$daemon_port" "$work/support" | tail -1) || exit 1

# token はコマンドラインに載せず、ヘッダのファイルで渡す
(umask 077; printf 'Authorization: Bearer %s\n' "$(cat "$work/support/token")" >"$work/auth")
api() { curl -sf -H @"$work/auth" -H 'Content-Type: application/json' "http://127.0.0.1:$daemon_port$1" "${@:2}"; }
id_of() { python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])'; }
comment() { # 引用 本文
    local anchor=null
    [ -n "$1" ] && anchor=$(python3 -c 'import json,sys; print(json.dumps({"exact": sys.argv[1], "prefix": "", "suffix": ""}))' "$1")
    api /v1/docs/1/comments -XPOST -d "$(python3 -c 'import json,sys; print(json.dumps({"rev": 1, "anchor": json.loads(sys.argv[1]), "body": sys.argv[2]}))' "$anchor" "$2")" | id_of
}
a=$(comment "12 月末までに仕様を決めて 1 月に出す" "1 月の何日に出すかも書いてください。告知の日付と合わせたいです。")
b=$(comment "3 万円〜" "シルバーを 3 万円に下げた理由を、表の下に 1 行で書いてください。")
comment "" "全体の流れはこれでよいと思います。" >/dev/null
comment "リピート率 +10pt" "この数値が本文に見つかりません。" >/dev/null
api /v1/tasks/1/review/submit -XPOST -d '{}' >/dev/null
api "/v1/comments/$a/reply" -XPOST -d '{"author": "agent", "body": "1 月 15 日にします。告知の文面にも入れました。", "resolve": false}' >/dev/null
api "/v1/comments/$b/resolve" -XPOST -d '{}' >/dev/null
comment "毎月の入れ替わりと運用の手間が変わる" "運用の手間は誰が持つのかも書いてください。" >/dev/null

export SCENARIO= PORT=${PORT:-5796}
export EXTRA_ARGS="--daemon-url=http://127.0.0.1:$daemon_port --token-file=$work/support/token --local-only"
source "$here/scripts/ui/lib.sh"
ui_launch >/dev/null 2>&1
trap cleanup EXIT # ui_launch がアプリを止める trap に置き換えるので、daemon と一時ディレクトリの片付けを付け直す
ui_frame "${WIDTH:-1400}" "${HEIGHT:-1000}"
ui_post /appearance "{\"scheme\": \"${SCHEME:-light}\"}" >/dev/null
fails=0
js() { python3 -c 'import json,sys; print(json.dumps({"script": sys.argv[1]}))' "$1" >"$work/js.json"; ui_post /doc/js @"$work/js.json" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("result", ""))'; }
shot() { ui_post /window/order '{"back": true}' >/dev/null; ui_capture "$out/doc-threads-$1.png"; echo "$out/doc-threads-$1.png"; }
check() { # 名前 実際 期待
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2（期待: $3）"; fails=$((fails + 1)); fi
}
wait_for() { # JS の式 期待 回数
    local got
    for _ in $(seq "${3:-20}"); do got=$(js "$1"); [ "$got" = "$2" ] && break; sleep 0.5; done
    echo "$got"
}
ui_post /navigate "{\"url\": \"taskboard://task/$machine/1/doc/1\"}" >/dev/null
sleep 4

check "本文の中のスレッド" "$(wait_for "String(document.querySelectorAll('main [data-tb-ui=threads] .tb-thread').length)" 3)" 3
check "表のスレッドは表の後" "$(js "String(document.querySelector('table').nextElementSibling?.dataset.tbUi)")" threads
check "解決済みは畳む" "$(js "String(!!document.querySelector('[data-tb-thread=\"$b\"] .tb-thread-folded'))")" true
check "そのほかのコメント" "$(js "String(document.querySelectorAll('#tb-threads-end .tb-thread').length)")" 2
check "帯のレビューの区画" "$(js "document.querySelector('#tb-bar-review .tb-chip')?.textContent")" "下書き1件"
# ハイライトするのは同じ版の未解決と下書きで、本文に見つかるもの（スレッドの中の引用の文を数えると 3 になる）
check "引用の検索はスレッドの文を数えない" "$(js "String(Object.keys(__tb.ranges).length)")" 2
shot top

# 会話が返信すると、開いたままの画面のスレッドに出る（返信は未解決と下書きの数を変えないので、画面は返信の数で読み直す）
api "/v1/comments/$a/reply" -XPOST -d '{"author": "agent", "body": "告知は 1 月 8 日に出します。", "resolve": false}' >/dev/null
check "会話の返信が開いたまま出る" "$(wait_for "String([...document.querySelectorAll('[data-tb-thread=\"$a\"] .tb-thread-body')].some(e => e.textContent === '告知は 1 月 8 日に出します。'))" true)" true
check "返信の後のスレッドの文" "$(js "String(document.querySelectorAll('[data-tb-thread=\"$a\"] .tb-thread-body').length)")" 3
shot agent-reply

# 選んだ所の下に入力欄を開き、下書きに追加する
ui_post /doc/select '{"text": "毎月ランクが動く"}' >/dev/null
sleep 0.5
shot selection
# 選んだ所が下の帯に隠れるまで送ると、［コメント］は帯の上（選んだ所の上側）に出る
js "const b = window.getSelection().getRangeAt(0).getBoundingClientRect(); window.scrollBy(0, b.top - document.getElementById('tb-forms-bar').getBoundingClientRect().top - 4); 'ok'" >/dev/null
sleep 0.5
check "選んだ所が帯に隠れる" "$(js "String(window.getSelection().getRangeAt(0).getBoundingClientRect().top >= document.getElementById('tb-forms-bar').getBoundingClientRect().top)")" true
shot selection-under-bar
js "window.getSelection().getRangeAt(0).startContainer.parentElement.scrollIntoView({block: 'center'}); 'ok'" >/dev/null
sleep 0.5
js "__tbThreads.compose(__tb.selection())" >/dev/null
sleep 0.5
check "入力欄は選んだ段落の直後" "$(js "String(document.querySelector('[data-tb-composer]').closest('[data-tb-ui=threads]').previousElementSibling.textContent.includes('毎月ランクが動く'))")" true
# Esc: 空の入力欄は欄だけ閉じ、書きかけがあれば閉じない（どちらも文書は開いたまま）。前面に出さずに起動したアプリには /key が届かないので、本文の窓に直に渡す /doc/key で送る
ui_post /doc/key '{"key": "escape"}' >/dev/null
check "Esc で空の入力欄を閉じる" "$(wait_for "String(!document.querySelector('[data-tb-composer]'))" true 6)" true
ui_post /doc/select '{"text": "毎月ランクが動く"}' >/dev/null
js "__tbThreads.compose(__tb.selection())" >/dev/null
sleep 0.5
js "(() => { const a = document.querySelector('[data-tb-composer-text]'); a.value = '下がる人への案内の文面も計画に入れてください。'; a.dispatchEvent(new Event('input')); return 'ok'; })()" >/dev/null
ui_post /doc/key '{"key": "escape"}' >/dev/null
sleep 1
check "Esc は書きかけの入力欄を閉じない" "$(js "String(!!document.querySelector('[data-tb-composer]'))")" true
shot composer
# 打っている間に別のコメントが届いても欄を作り直さず（フォーカスと文が残る）、欄を離れてから届いた分を出す
# 下書きのコメントを足して確かめ、後で消す
js "document.querySelector('[data-tb-composer-text]').focus(); 'ok'" >/dev/null
extra=$(comment "" "入力中に届いたコメントです。")
sleep 4
check "入力中は欄を作り直さない" "$(js "String(document.activeElement && document.activeElement.dataset.tbComposerText === '1' && document.activeElement.value.length > 0)")" true
check "入力中は届いたコメントを待たせる" "$(js "String(document.querySelectorAll('#tb-threads-end .tb-thread').length)")" 2
js "document.activeElement.blur(); 'ok'" >/dev/null
check "欄を離れると届いたコメントを出す" "$(wait_for "String(document.querySelectorAll('#tb-threads-end .tb-thread').length)" 3)" 3
api "/v1/comments/$extra" -XDELETE >/dev/null
wait_for "document.querySelector('#tb-bar-review .tb-chip')?.textContent" "下書き1件" >/dev/null
js "document.querySelector('[data-tb-composer] .tb-primary').click(); 'ok'" >/dev/null
check "下書きを追加すると入力欄を閉じる" "$(wait_for "String(!document.querySelector('[data-tb-composer]'))" true)" true
check "帯の件数が増える" "$(wait_for "document.querySelector('#tb-bar-review .tb-chip')?.textContent" "下書き2件")" "下書き2件"
check "daemon の下書き" "$(api /v1/tasks/1/review | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["comments"]))')" 2

# 返信を下書きに追加する
js "[...document.querySelectorAll('[data-tb-thread=\"$a\"] .tb-link')].find(b => b.textContent === '返信').click(); 'ok'" >/dev/null
sleep 0.3
js "(() => { const a = document.querySelector('[data-tb-reply=\"$a\"]'); a.value = '了解しました。'; a.dispatchEvent(new Event('input')); return 'ok'; })()" >/dev/null
js "document.querySelector('[data-tb-reply=\"$a\"]').closest('.tb-thread-item').querySelector('.tb-primary').click(); 'ok'" >/dev/null
check "返信が下書きで並ぶ" "$(wait_for "String(document.querySelectorAll('[data-tb-thread=\"$a\"] .tb-thread-item .tb-chip').length)" 1)" 1
check "返信の後の件数" "$(wait_for "document.querySelector('#tb-bar-review .tb-chip')?.textContent" "下書き3件")" "下書き3件"
shot reply

# 総括を書いてレビューを送信する
js "document.querySelector('#tb-bar-review .tb-button').click(); 'ok'" >/dev/null
sleep 0.3
js "(() => { const a = document.getElementById('tb-review-summary'); a.value = '告知の日付と運用の担当を足せば進めてよいです。'; a.dispatchEvent(new Event('input')); return 'ok'; })()" >/dev/null
sleep 1.2
check "総括を下書きに保存する" "$(api /v1/tasks/1/review | python3 -c 'import json,sys; print(json.load(sys.stdin)["review"]["summary"])')" "告知の日付と運用の担当を足せば進めてよいです。"
shot review
js "document.querySelector('.tb-review-panel .tb-primary').click(); 'ok'" >/dev/null
check "送信すると帯が消える" "$(wait_for "String(document.getElementById('tb-bar-review').childElementCount)" 0)" 0
check "送信の後の下書き" "$(api /v1/tasks/1/review | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["comments"]))')" 0
js "window.scrollTo(0, document.body.scrollHeight); 'ok'" >/dev/null
sleep 0.5
shot end

# HTML の文書にも置ける
api /v1/docs/2/comments -XPOST -d '{"rev": 1, "anchor": {"exact": "型番の索引が無かった", "prefix": "", "suffix": ""}, "body": "索引を足した日を書いてください。"}' >/dev/null
ui_post /navigate "{\"url\": \"taskboard://task/$machine/2/doc/2\"}" >/dev/null
sleep 4
check "HTML の文書のスレッド" "$(wait_for "String(document.querySelectorAll('[data-tb-ui=threads] .tb-thread').length)" 1)" 1
shot html
[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
