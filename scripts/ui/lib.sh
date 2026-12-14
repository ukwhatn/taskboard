# scripts/ui の共通の手順（source して使う）。docs/ui-system.md「確かめ方」。
# アプリを別に起動し、前面に出さずに開き直しの知らせ（open -g）で窓を作らせ、窓はほかの窓の後ろへ回す。作らなかったときだけ 1 度前面に出して、前面を元のアプリに返す。
# マウスとキーボードは動かさない。押す・送るはアプリの debug の口（/click・/cursor・/key）で、アプリの中でイベントを作って渡す。
#
# 変数: PORT（既定 5792。使われていれば空いている口）、SCENARIO（既定 stress。空にすると保存してある接続先＝本物のデータ）、APP、OUT、
#       EXTRA_ARGS（足す起動引数。例: "--daemon-url=http://127.0.0.1:5797 --token-file=<path>"。値は = でつなぐ）
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
app=${APP:-$root/.build/DerivedDataOpt/Build/Products/Debug/Taskboard.app}
out=${OUT:-$root/.build/ui}
source "$root/scripts/ui/ports.sh"
# 指定の口（スクリプトの既定を含む）が使われていれば、空いている口にする（並べて回した確かめ方のアプリと取り合わない）
port=$(free_port "${PORT:-5792}")
probe="$out/uiprobe"
mkdir -p "$out"
[ "$probe" -nt "$root/scripts/ui/uiprobe.swift" ] || swiftc -O -o "$probe" "$root/scripts/ui/uiprobe.swift"

ui_post() { curl -sf -XPOST "http://127.0.0.1:$port$1" -d "${2:-{\}}"; }
ui_get() { curl -sf "http://127.0.0.1:$port$1"; }

ui_launch() {
    local scenario=${SCENARIO-stress}
    # 保存された窓の状態を読まず、書かない（同じ bundle ID のユーザーのアプリと共有していて、窓の無い状態が残ると主ウィンドウが開かなかった）
    local args=(--debug-port "$port" --no-notifications -ApplePersistenceIgnoreState YES)
    [ -n "$scenario" ] && args+=(--scenario "$scenario")
    # shellcheck disable=SC2206
    [ -n "${EXTRA_ARGS:-}" ] && args+=($EXTRA_ARGS)
    "$app/Contents/MacOS/Taskboard" "${args[@]}" >"$out/app-$port.log" 2>&1 &
    pid=$!
    trap 'kill $pid 2>/dev/null || true' EXIT
    for _ in $(seq 50); do ui_get /state >/dev/null 2>&1 && break; sleep 0.2; done
    ui_raise_once
    # 本物のデータは接続して読み込むまで待つ
    if [ -n "$scenario" ]; then sleep 1.5; else sleep 6; fi
    # 確かめ方は列の形のホーム（カードの並び・/board/cards・/board/scroll）を前提にする。見張り盤を見るときは HOME_LAYOUT=conversations
    ui_post /home/layout "{\"layout\": \"${HOME_LAYOUT:-columns}\"}" >/dev/null
    ui_post /window/order '{"back": true}' >/dev/null
}

# 後ろで起動したアプリは、前面に出るか開き直しの知らせを受けるまで最初の窓を作らない（2026-10-06 に実測。fixtures でも NSApp.windows が空のままだった）。
# open -g の開き直しの知らせで窓ができる（2026-12-14 に check-board・check-panel・check-conversation で実測）。できなければ 1 度だけ前面に出して窓を作らせ、前面を元のアプリに返す。lsappinfo の出力は "CFBundleIdentifier"="…" と bundleID="…" の 2 つの形がある
# （macOS 27.2 では後者。終了したアプリが前面として返ることもある）ので両方から取り、返せなくても止まらない
ui_raise_once() {
    # まず前面に出さずに開き直しの知らせだけを送り、窓ができれば前面を奪わずに済ませる（12/14、確かめ方がユーザーの作業中に前面を 3 回取った）
    open -g -a "$app"
    for _ in $(seq 25); do [ "$(ui_windows)" -gt 0 ] && { echo "ui: 前面に出さずに窓ができた" >&2; return 0; }; sleep 0.2; done
    echo "ui: 前面に出さずには窓ができず、1 度前面に出す" >&2
    local front
    front=$(lsappinfo info -only bundleID "$(lsappinfo front)" 2>/dev/null | sed -nE 's/.*("CFBundleIdentifier"=|bundleID=)"([^"]+)".*/\2/p' | head -1)
    open -a "$app"
    for _ in $(seq 50); do [ "$(ui_windows)" -gt 0 ] && break; sleep 0.2; done
    # 前面が Taskboard（終了したものを含む）のとき open -b で戻すと、登録済みの版が引数なしで起動し本物の daemon に繋がる
    local own
    own=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null)
    if [ -n "$front" ] && [ "$front" != "$own" ]; then open -b "$front" 2>/dev/null || true; fi
}

# 見えている主ウィンドウの数
ui_windows() { ui_get /menu | python3 -c "import json,sys; print(len(json.load(sys.stdin)['windows']))" 2>/dev/null || echo 0; }

# 窓の大きさを変え、後ろへ回し直す
ui_frame() {
    ui_post /window/frame "{\"width\": $1, \"height\": $2}" >/dev/null
    ui_post /window/order '{"back": true}' >/dev/null
    sleep 1
}

# 窓を撮る（ほかの窓の後ろにあっても、窓の番号で撮れる）。2 つめの引数は窓の題の先頭（省くと主ウィンドウ）
ui_capture() {
    local wid=
    # 開き方や大きさを替えた直後は、窓が画面上の窓の一覧から一時的に外れることがある
    for _ in $(seq 50); do
        read -r wid _ < <("$probe" window "$pid" ${2:+"$2"} 2>/dev/null) && break
        sleep 0.1
    done
    [ -n "$wid" ] || { echo "ウィンドウが見つからない" >&2; return 1; }
    screencapture -x -o -l "$wid" "$1"
}
