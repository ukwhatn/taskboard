#!/bin/bash
# README の文書の画面（docs/images/doc-*.png）を、一時の daemon に載せた架空の文書で撮り直す。
# fixtures の接続は文書の本文を返せないので、一時の support ディレクトリで daemon を起こし、scripts/fixtures/demo-docs.py で文書を載せる。
# 撮るのは計画書の先頭（図と質問）、計画書の下（送る文面と前の版からの変更）、HTML の報告の 3 つで、それぞれ light と dark。
#
#   scripts/ui/demo-doc-shots.sh        先に swift build と Mac アプリ（DerivedDataOpt）のビルドを済ませておく
#   DAEMON_PORT（既定 5799）、WIDTH（既定 1760）、HEIGHT（既定 1100）
set -uo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
source "$here/scripts/ui/ports.sh"
daemon_port=${DAEMON_PORT:-$(free_port 5799)}
work=$(mktemp -d /tmp/taskboard-demo-docs.XXXXXX)
"$here/.build/debug/taskboard" serve --support-dir "$work/support" --port "$daemon_port" >"$work/daemon.log" 2>&1 &
daemon=$!
cleanup() { kill "${pid:-}" "$daemon" 2>/dev/null; wait "$daemon" 2>/dev/null; rm -rf "$work"; }
trap cleanup EXIT
for _ in $(seq 40); do curl -sf "http://127.0.0.1:$daemon_port/v1/health" >/dev/null && break; sleep 0.25; done
machine=$(python3 -I "$here/scripts/fixtures/demo-docs.py" "$here/.build/debug/taskboard" "$daemon_port" "$work/support" | tail -1) || exit 1

export SCENARIO= PORT=${PORT:-5795}
export EXTRA_ARGS="--daemon-url=http://127.0.0.1:$daemon_port --token-file=$work/support/token --local-only"
source "$here/scripts/ui/lib.sh"
images="$root/docs/images"
ui_launch >/dev/null 2>&1
trap cleanup EXIT # ui_launch がアプリを止める trap に置き換えるので、daemon と一時ディレクトリの片付けを付け直す
ui_frame "${WIDTH:-1760}" "${HEIGHT:-1100}"
save() { # 名前 外観
    ui_post /window/order '{"back": true}' >/dev/null
    ui_capture "$out/demo-raw.png"
    sips -Z 2400 "$out/demo-raw.png" --out "$images/$1-$2.png" >/dev/null
    echo "$images/$1-$2.png"
}
open_doc() { # URL 外観
    ui_post /appearance "{\"scheme\": \"$2\"}" >/dev/null
    ui_post /navigate "{\"url\": \"$1\"}" >/dev/null
    sleep 4 # 本文の取得と mermaid の描画を待つ
}
scroll_to_draft='{"script": "[...document.querySelectorAll(\"h2\")].find(e => e.textContent.includes(\"告知\"))?.scrollIntoView({block: \"start\"})"}'
for scheme in light dark; do
    open_doc "taskboard://task/$machine/1/doc/1" "$scheme"
    save doc-plan "$scheme"
    ui_post /doc/js "$scroll_to_draft" >/dev/null
    sleep 1.5
    save doc-draft "$scheme"
    open_doc "taskboard://task/$machine/2/doc/2" "$scheme"
    save doc-html "$scheme"
done
