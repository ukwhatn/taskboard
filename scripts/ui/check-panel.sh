#!/bin/bash
# タスクのパネルを開き方 4 種（サイドビュー・全面・中央モーダル・別ウィンドウ）と幅 3 種で撮り、文書の画面も撮る（docs/ui-system.md「確かめ方」）。
# 撮った画像を見て崩れを確かめる。あわせて、パネルの右上の「閉じる」がパネルの中に描かれているか（押し広げられて外に出ていないか）を確かめる。
# 窓の枠と「閉じる」の位置（目印 panel-close）はアプリの debug の口（/windows・/elements）がプロセスの中で読むので、アクセシビリティの許可は要らない。
# アプリは前面に出さず、窓はほかの窓の後ろに置く。マウスとキーボードは動かさない（scripts/ui/lib.sh）。先に scripts/build-mac.sh でビルドしておく。
# あわせて、fixtures のアプリがユーザーのアプリの窓の枠とサイドバーの分割の位置（UserDefaults.standard の「NSWindow Frame <名前>」「NSSplitView Subview Frames <名前>」）を
# 読み書きしないかを確かめる（AppDefaults.useScratch）。全部の窓の自動保存の名前が空か（/windows の autosave）と、手順の前後で bundle ID の保存先のその鍵が変わらないか（アプリを終えてから比べる）
#
#   scripts/ui/check-panel.sh [タスクの番号] [文書の id]   既定は fixtures stress の #200（長い題と長い待ち理由）と文書 1
set -euo pipefail
source "$(dirname "$0")/lib.sh"
number=${1:-200}
doc=${2:-1}
widths=(1280 1728 2560)

bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")
window_frames() { defaults read "$bundle" 2>/dev/null | grep -E '"NSWindow Frame |"NSSplitView Subview Frames ' -A2 || true; }
frames_before=$(window_frames)

ui_launch
failed=()
# 自動保存の名前が付いている窓の「題: 名前」
check_autosave() {
    local named
    named=$(ui_get /windows | python3 -c '
import json, sys
for w in json.load(sys.stdin)["windows"]:
    if w["autosave"]: print(w["title"] + ": " + w["autosave"])
')
    [ -n "$named" ] || return 0
    failed+=("$1: 窓の枠を自動保存する名前が付いている（$(echo "$named" | paste -sd , -)）")
    # 後の撮影が途中で止まっても残るよう、見つけた時点でも出す
    echo "  崩れ: ${failed[${#failed[@]}-1]}" >&2
}
check_autosave "起動した直後"
machine=$(ui_get /board/cards | python3 -c 'import json,sys; print(json.load(sys.stdin)["columns"][0]["cards"][0].split("/")[0])')
open_task() { ui_post /navigate "{\"url\": \"taskboard://task/$machine/$number\"}" >/dev/null; sleep 1; }
# 題がそれで始まる窓（省くと主ウィンドウ）の「x y w h」（画面の座標、左上が原点）
window_frame() { ui_get /windows | python3 -c '
import json, sys
title = sys.argv[1] if len(sys.argv) > 1 else None
for w in json.load(sys.stdin)["windows"]:
    if (w["title"].startswith(title) if title else w["main"] and not w["title"].startswith("#")):
        f = w["frame"]; print(f["x"], f["y"], f["w"], f["h"]); break
' "$@"; }

for mode in side full modal; do
    ui_post /presentation "{\"mode\": \"$mode\"}" >/dev/null
    for width in "${widths[@]}"; do
        ui_frame "$width" 1000
        open_task
        ui_capture "$out/panel-$mode-$width.png"
        # 「閉じる」のボタン（パネルの右上と帯）が、どれも窓の中に描かれているか
        read -r wx wy ww wh < <(window_frame)
        # パネルの最小の高さが窓に伝わると、開いたタスクの長い文で窓が画面より高く伸びる（TaskPanel の根の minHeight）。
        # 窓が伸びずに中身がはみ出したときは、下の「閉じる」の検査で上下の端を見る
        [ "$wh" = 1000 ] || failed+=("$mode $width: 窓の高さが ${wh} に変わった")
        if ! ui_get "/elements?kind=marker&id=panel-close" | python3 -c '
import json, sys
r, t, b = (int(v) for v in sys.argv[1:4])
found = [e for e in json.load(sys.stdin)["elements"] if not e["window"].startswith("#")]
sys.exit(not found or any(e["x"] + e["w"] > r + 1 or e["y"] < t - 1 or e["y"] + e["h"] > b + 1 for e in found))
' $((wx + ww)) "$wy" $((wy + wh)); then
            failed+=("$mode $width: 閉じるが窓の外か、見つからない")
        fi
        echo "$out/panel-$mode-$width.png"
    done
done

# 文書の画面（全面のパネルの中と、別ウィンドウ）
ui_post /presentation '{"mode": "full"}' >/dev/null
ui_frame 1728 1000
open_task
ui_post /doc/open "{\"id\": $doc, \"number\": $number}" >/dev/null
sleep 1
ui_capture "$out/document-full-1728.png"
echo "$out/document-full-1728.png"
ui_post /doc/close >/dev/null
ui_post /task/close >/dev/null

# 別ウィンドウ（題は「#番号 題」）
ui_post /window/open "{\"task\": $number}" >/dev/null
sleep 1.5
title=$(ui_get /menu | python3 -c 'import json,sys; print(next((w for w in json.load(sys.stdin)["windows"] if w.startswith("#")), ""))')
if [ -z "$title" ]; then
    failed+=("別ウィンドウが開かない")
else
    check_autosave "別ウィンドウを開いた直後"
    # 開いた直後は既定の大きさ（TaskboardApp の defaultSize の高さ 760）。ユーザーのアプリが残した枠は読まない（AppDefaults.useScratch）。パネルの最小の高さで伸びない
    read -r _ _ _ wh < <(window_frame "#$number")
    [ "$wh" = 760 ] || failed+=("別ウィンドウ: 開いた直後の高さが ${wh}（期待 760）")
    for width in 900 1280; do
        ui_post /window/frame "{\"width\": $width, \"height\": 900, \"title\": \"$title\"}" >/dev/null
        ui_post /window/order '{"back": true}' >/dev/null
        sleep 1
        ui_capture "$out/panel-window-$width.png" "#$number"
        echo "$out/panel-window-$width.png"
    done
    check_autosave "別ウィンドウの大きさを変えた後"
    ui_post /window/close "{\"title\": \"$title\"}" >/dev/null
fi

# アプリを終えてから（終えるときに枠を書く経路も含めて）保存先の鍵を比べる
kill "$pid" 2>/dev/null || true
wait "$pid" 2>/dev/null || true
frames_after=$(window_frames)
if [ "$frames_before" != "$frames_after" ]; then
    failed+=("$bundle の窓の枠か分割の位置の鍵が変わった: $(diff <(echo "$frames_before") <(echo "$frames_after") | grep '^[<>]' | paste -sd ' ' -)")
fi

for line in "${failed[@]+"${failed[@]}"}"; do echo "  崩れ: $line"; done
[ ${#failed[@]} -eq 0 ]
