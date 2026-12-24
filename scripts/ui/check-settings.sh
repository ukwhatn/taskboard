#!/bin/bash
# 設定のウィンドウの区分を全部開いて撮り、設定の案件の画面で列の表と起動プロンプトの欄を通す。
# fixtures の settings+settings-second（2 台）で起動する。設定の区分の一覧は List なので /screenshot に写らず、窓の番号で screencapture -l で撮る（$out/settings-*.png）。
# 設定の窓の題は開いている区分の名前で、「案件」は主ウィンドウと同じ題になるので、窓は /windows の番号（windowNumber）で見分ける。
# 列の表と起動プロンプトは入力欄の一覧（/fields。アプリの中で読む）で数え、文は /field/fill で入れる。表の Toggle は SwiftUI が描き、位置を読めないので押さない。
# fixtures は書き込めないので、保存はしない。
#
#   scripts/ui/check-settings.sh   PORT（既定 5825）。先に Mac アプリ（DerivedDataOpt）をビルドしておく
set -uo pipefail
SCENARIO=${SCENARIO-settings+settings-second}
PORT=${PORT:-5825}
source "$(dirname "$0")/lib.sh"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2（期待: $3）"; fails=$((fails + 1)); fi; }
field() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
fixture=$root/App/Fixtures/settings.json
# 設定の窓の入力欄（/fields の並びの添字つき）を JSON で
settings_fields() { ui_get /fields | python3 -c '
import json, sys
print(json.dumps([dict(f, index=i) for i, f in enumerate(json.load(sys.stdin)["fields"]) if f.get("windowNumber") == int(sys.argv[1])], ensure_ascii=False))' "$number"; }
shot() { ui_post /window/order '{"back": true}' >/dev/null; screencapture -x -o -l "$number" "$out/settings-$1.png"; echo "$out/settings-$1.png"; }

ui_launch
mains=$(ui_get /windows | field '" ".join(str(w["number"]) for w in d["windows"])')
ui_post /settings '{"section": "connections"}' >/dev/null
number=
for _ in $(seq 20); do
    number=$(ui_get /windows | python3 -c '
import json, sys
old = sys.argv[1].split()
print(next((str(w["number"]) for w in json.load(sys.stdin)["windows"] if str(w["number"]) not in old), ""))' "$mains")
    [ -n "$number" ] && break
    sleep 0.3
done
check "設定の窓が開く" "$([ -n "$number" ] && echo True || echo False)" True
[ -n "$number" ] || { echo "1 件が通らなかった"; exit 1; }
# 題が「接続先」の間に大きさを変える（/window/frame は題で窓を選び、「案件」だと主ウィンドウに当たる）。列の表が全部窓に入る高さにする
check "設定の窓の大きさを変える" "$(ui_post /window/frame '{"width": 1100, "height": 1000, "title": "接続先"}' | field 'd["frame"]')" "[1100, 1000]"

# 区分を順に開いて撮る
for section in connections boards sessions terminal chat notifications display usage mods shortcuts; do
    ui_post /settings "{\"section\": \"$section\"}" >/dev/null
    sleep 1
    check "区分 $section を開く" "$(ui_get /state | field 'd["settingsSection"]')" "$section"
    shot "$section"
done

# 設定の案件の画面: 列の表は列ごとに名前と説明の欄を並べ、起動プロンプトの欄は案件の文と列ごとの欄を出す
check "案件の中身を開く" "$(ui_post /settings '{"section": "boards", "board": "fixture-board"}' | field 'd["board"]')" "default"
sleep 1.5
labels=$(python3 -c 'import json,sys; print("|".join(c["label"] for c in json.load(open(sys.argv[1]))["boards"][0]["columns"]))' "$fixture")
template=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["boards"][0]["promptTemplate"]))' "$fixture")
descriptions() { settings_fields | field '"|".join(f["name"][1:-len("」の説明")] for f in d if f["name"].startswith("「") and f["name"].endswith("」の説明"))'; }
check "列の表は列ごとに説明の欄を並べる" "$(descriptions)" "$labels"
# 名前の欄（読み上げの名前が無い欄）は、説明の欄のすぐ上にあり、列の名前の字数を持つ
check "列の表の名前の欄が列の名前を持つ" "$(settings_fields | python3 -c '
import json, sys
fields = json.load(sys.stdin)
out = []
for i, f in enumerate(fields):
    if f["name"].startswith("「") and f["name"].endswith("」の説明") and i > 0: out.append(str(fields[i - 1]["chars"]))
print("|".join(out))')" "$(python3 -c 'import sys; print("|".join(str(len(l)) for l in sys.argv[1].split("|")))' "$labels")"
check "列ごとの起動プロンプトの欄が列の数" "$(settings_fields | python3 -c '
import json, sys
names = set(sys.argv[1].split("|"))
print("|".join(f["name"] for f in json.load(sys.stdin) if f["name"] in names))' "$labels")" "$labels"
check "起動プロンプトの欄に案件の文を出す" "$(settings_fields | field 'next((f["chars"] for f in d if f["name"] == "案件"), -1)')" "$template"
shot board

# 列の名前を書き替えると、説明と列ごとの起動プロンプトの欄の名前も替わる。起動プロンプトを書き替えると欄の字数が替わる
index=$(settings_fields | python3 -c '
import json, sys
fields = json.load(sys.stdin)
print(next(fields[i - 1]["index"] for i, f in enumerate(fields) if f["name"] == "「作業中」の説明"))')
ui_post /field/fill "{\"index\": $index, \"text\": \"実装中\", \"settleMs\": 500, \"keep\": true}" >/dev/null
check "列の名前を書き替えると説明の欄の名前が替わる" "$(descriptions)" "${labels/作業中/実装中}"
check "列の名前を書き替えると列ごとの起動プロンプトの欄の名前が替わる" "$(settings_fields | field 'sum(1 for f in d if f["name"] == "実装中")')" 1
index=$(settings_fields | field 'next(f["index"] for f in d if f["name"] == "案件")')
prompt="タスク #{{id}} の続きをしてください。"
ui_post /field/fill "$(python3 -c 'import json,sys; print(json.dumps({"index": int(sys.argv[1]), "text": sys.argv[2], "settleMs": 500, "keep": True}))' "$index" "$prompt")" >/dev/null
check "起動プロンプトを書き替える" "$(settings_fields | field 'next((f["chars"] for f in d if f["name"] == "案件"), -1)')" "$(python3 -c 'import sys; print(len(sys.argv[1]))' "$prompt")"
shot board-edited

[ "$fails" -eq 0 ] && echo "すべて通った" || { echo "$fails 件が通らなかった"; exit 1; }
