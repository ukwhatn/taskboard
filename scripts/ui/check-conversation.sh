#!/bin/bash
# Mac の会話の画面を確かめる: 会話の一覧（ChatList）が発言を置くか、開いたときと流し込んだ後に下端にいるか、上へ送ると［最新のメッセージへ］が出て押すと下端へ戻るか、
# 文の #番号にタスクの題を添えたリンクを描き、押すとタスクが開き、写すと元の文になるか、
# 文をなぞって選ぶと選んだ文が取れ、右クリックのメニューの頭が［コピー］になるか、入力欄が窓の中に出てフォーカスを持つか。
# fixtures の conversations の c-tools を全面で開き、/bench/conversation で発言を足して一覧を窓より長くする。
# なぞりは /drag、押すのは /click（どちらもアプリの中でイベントを作る）。メニューは開かず項目だけを /chat/menu で読み、クリップボードには書かない。各段を $out/conversation-*.png に撮る。
#
#   scripts/ui/check-conversation.sh   PORT（既定 5824）。先に Mac アプリ（DerivedDataOpt）をビルドしておく
set -uo pipefail
SCENARIO=${SCENARIO-conversations}
PORT=${PORT:-5824}
source "$(dirname "$0")/lib.sh"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2（期待: $3）"; fails=$((fails + 1)); fi; }
field() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
shot() { ui_post /window/order '{"back": true}' >/dev/null; ui_capture "$out/conversation-$1.png"; echo "$out/conversation-$1.png"; }
# ［最新のメッセージへ］（目印 chat-latest）の中心。出ていなければ空
latest_button() { ui_get "/elements?kind=marker&id=chat-latest" | field '" ".join(str(e["x"] + e["w"] // 2) + " " + str(e["y"] + e["h"] // 2) for e in d["elements"][:1])'; }
# 一覧の下端までの残り（pt）。送らずに位置だけ読む
gap() { ui_post /conversation/scroll '{"steps": 0, "back": false}' | field 'round(d["position"]["after"]["gap"])'; }
at_bottom() { local g; for _ in $(seq 10); do g=$(gap); [ "${g#-}" -le 2 ] && break; sleep 0.5; done; [ "${g#-}" -le 2 ] && echo True || echo "False（残り ${g}）"; }

ui_launch
ui_frame 1600 1000
ui_post /presentation '{"mode": "full"}' >/dev/null
ui_post /navigate '{"url": "taskboard://conversation/fixture-studio/c-tools"}' >/dev/null
sleep 3

# 一覧が発言を置き、入力欄が窓の中に出てフォーカスを持つ
check "会話の一覧が 1 つ" "$(ui_get /chat/selection | field 'd["lists"]')" 1
check "最初の指示の文を置く" "$(ui_get /chat/selection | field 'any(t["text"].startswith("差分の画面を作って") for t in d["texts"])')" True
check "最後の返答の文を置く" "$(ui_get /chat/selection | field 'any(t["text"].startswith("テストを回します") for t in d["texts"])')" True
check "開いたときは下端" "$(at_bottom)" True
read -r wx wy ww wh < <(ui_get /windows | field '" ".join(str(w["frame"][k]) for w in d["windows"] if w["main"] for k in "xywh")')
check "入力欄が窓の中" "$(ui_get /fields | field "any(f['name'] == 'メッセージ' and f['frame']['height'] > 0 and $wx <= f['frame']['x'] and f['frame']['x'] + f['frame']['width'] <= $((wx + ww)) and $wy <= f['frame']['y'] and f['frame']['y'] + f['frame']['height'] <= $((wy + wh)) for f in d['fields'])")" True
check "入力欄にフォーカスがある" "$(ui_get /conversation/composer | field 'd["firstResponder"]')" True
shot open

# 会話の文の #番号は、会話のマシンにタスクがあれば題を添えたリンクになる（無い番号、行内のコードの中、直前の語が PR・issue の番号は文字のまま、題が書いてあれば重ねない）。
# 押すとそのタスクが開き、なぞって写すと題を添えない元の文になる
mention="差分の画面は #131 の続きで、#110 taskboard フェーズ 1: daemon と一覧 の一覧を使います。#999 と #131 と修正 PR #131 は番号のまま残します。"
links=$(ui_get /chat/links)
link_count() { python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(sum(1 for l in d["links"] if l["text"] == sys.argv[2] and l["url"] == sys.argv[3]))' "$links" "$1" "$2"; }
check "#131 に題を添えたリンク" "$(link_count "#131 doorman PR #41 のレビュー対応" taskboard://task/fixture-studio/131)" 1
check "題が書いてある #110 は題を重ねずにリンク" "$(link_count "#110 taskboard フェーズ 1: daemon と一覧" taskboard://task/fixture-studio/110)" 1
check "無い番号 #999 はリンクにしない" "$(python3 -c 'import json,sys; print(sum(1 for l in json.loads(sys.argv[1])["links"] if "#999" in l["text"]))' "$links")" 0
check "行内のコードと「PR #131」の #131 はリンクにしない" "$(python3 -c 'import json,sys; print(sum(1 for l in json.loads(sys.argv[1])["links"] if l["url"].endswith("/fixture-studio/131")))' "$links")" 1
read -r mx my mw mh < <(ui_get /chat/selection | field '" ".join(str(int(t[k])) for t in d["texts"] if t["text"].startswith("差分の画面は") for k in ("x", "y", "width", "height"))')
if [ -n "${mh:-}" ]; then
    ui_post /drag "{\"from\": {\"x\": $((mx + 2)), \"y\": $((my + 8))}, \"to\": {\"x\": $((mx + mw - 1)), \"y\": $((my + mh - 4))}, \"steps\": 12}" >/dev/null
    sleep 0.5
fi
check "なぞって写す文は題を添えない元の文" "$(ui_get /chat/selection | field 'd["selections"][0]')" "$mention"
shot mention
read -r lx ly < <(python3 -c 'import json,sys; print(*next((int(l["x"] + l["width"] / 2), int(l["y"] + l["height"] / 2)) for l in json.loads(sys.argv[1])["links"] if l["url"].endswith("/131")))' "$links")
# 後ろの窓の文には /click の押下が届かないので、押した位置の文に押して離すのを直に渡す
ui_post /chat/press "{\"x\": $lx, \"y\": $ly}" >/dev/null
sleep 1
check "#131 を押すとタスクが開く" "$(ui_get /state | field 'd.get("selectedTask") or ""')" fixture-studio/131
ui_post /task/close >/dev/null
ui_post /navigate '{"url": "taskboard://conversation/fixture-studio/c-tools"}' >/dev/null
sleep 2

# 発言を足して窓より長くしても下端に付いていく
ui_post /bench/conversation '{"messages": 200, "chunk": 20, "streamSeconds": 0}' >/dev/null
sleep 2
check "流し込んだ後も下端" "$(at_bottom)" True
check "一覧が窓より長い" "$(ui_post /conversation/scroll '{"steps": 0, "back": false}' | field 'd["position"]["after"]["offset"] > 1000')" True
shot streamed

# 上へ送ると追従が外れて［最新のメッセージへ］が出て、押すと下端へ戻る
ui_post /conversation/scroll '{"dy": 40, "steps": 40, "back": false}' >/dev/null
sleep 1
check "上へ送ると下端から離れる" "$(python3 -c "print($(gap) > 500)")" True
latest=$(latest_button)
check "［最新のメッセージへ］が出る" "$([ -n "$latest" ] && echo True || echo False)" True
shot scrolled
if [ -n "$latest" ]; then
    read -r lx ly <<<"$latest"
    ui_post /click "{\"x\": $lx, \"y\": $ly}" >/dev/null
    sleep 1
fi
check "［最新のメッセージへ］で下端へ戻る" "$(at_bottom)" True
check "下端に戻るとボタンが消える" "$(latest_button)" ""
# 下端へ送った後の位置で行を置き直す（送る前の位置の行のままだと、下端なのに一覧が空白になる）
check "［最新のメッセージへ］の後も一覧に文を置く" "$(ui_get /chat/selection | field 'sum(1 for t in d["texts"] if d["frames"][0]["y"] <= t["y"] < d["frames"][0]["y"] + d["frames"][0]["height"]) > 0')" True
shot latest
# 少し上へ送ってから、ホイールで下端まで戻す
ui_post /conversation/scroll '{"dy": 40, "steps": 20, "back": false}' >/dev/null
ui_post /conversation/scroll '{"dy": -40, "steps": 200, "back": false, "untilEdge": true}' >/dev/null
sleep 1
check "ホイールで下端へ戻る" "$(at_bottom)" True

# 見えている 2 つの文をなぞって選ぶと、2 つにまたがる文が取れ、右クリックのメニューの頭が［コピー］になる
read -r fx fy tx ty first second < <(ui_get /chat/selection | python3 -c '
import json, sys
d = json.load(sys.stdin); f = d["frames"][0]
seen = [t for t in d["texts"] if t["text"].strip() and t["y"] > f["y"] + 40 and t["y"] + t["height"] < f["y"] + f["height"] - 40]
seen.sort(key=lambda t: t["y"])
a, b = seen[-2], seen[-1]
print(int(a["x"] + 2), int(a["y"] + 8), int(b["x"] + b["width"] - 2), int(b["y"] + b["height"] - 4), a["text"][:6].replace(" ", "_"), b["text"][:6].replace(" ", "_"))
')
ui_post /drag "{\"from\": {\"x\": $fx, \"y\": $fy}, \"to\": {\"x\": $tx, \"y\": $ty}, \"steps\": 12}" >/dev/null
sleep 0.5
selected=$(ui_get /chat/selection | field 'd["selections"][0]')
check "なぞった所を選ぶ" "$([ -n "$selected" ] && echo True || echo False)" True
check "選んだ文は 1 つ目の文から始まる" "$(python3 -c 'import sys; print(bool(sys.argv[1]) and bool(sys.argv[2]) and sys.argv[1].startswith(sys.argv[2].replace("_", " ")))' "$selected" "${first:-}")" True
check "選んだ文は 2 つ目の文を含む" "$(python3 -c 'import sys; print(bool(sys.argv[1]) and bool(sys.argv[2]) and sys.argv[2].replace("_", " ") in sys.argv[1])' "$selected" "${second:-}")" True
check "右クリックのメニューの頭は［コピー］" "$(ui_get /chat/menu | field 'd["items"][0]["title"] + ":" + str(d["items"][0]["enabled"])' 2>/dev/null)" "コピー:True"
shot selected

[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
