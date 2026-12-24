#!/bin/bash
# 初回の画面（docs/app/setup.md）を、CLI を動かさない見本（--setup-preview）で段ごとに撮る（$out/setup-<段>.png）。
# 見本は fixtures（既定 demo）で起動したアプリにだけ出る。シートは主ウィンドウと別の窓なので、/windows の主ウィンドウでない窓の番号で screencapture -l で撮る。
# シートの中のボタンは /click で押せないので、段ごとにアプリを起動し直して撮る。押した後の動き（CLI を写して動かす）は公開の版で確かめる。
#
#   scripts/ui/check-setup.sh   PORT（既定 5826）。先に Mac アプリ（DerivedDataOpt）をビルドしておく
set -uo pipefail
SCENARIO=${SCENARIO-demo}
PORT=${PORT:-5826}
source "$(dirname "$0")/lib.sh"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2（期待: $3）"; fails=$((fails + 1)); fi; }

for stage in ready review review-customized failed finished update; do
    EXTRA_ARGS="--setup-preview=$stage"
    ui_launch
    number=
    for _ in $(seq 20); do
        number=$(ui_get /windows | python3 -c '
import json, sys
windows = json.load(sys.stdin)["windows"]
print(next((str(w["number"]) for w in windows if not w["main"]), ""))')
        [ -n "$number" ] && break
        sleep 0.3
    done
    check "初回の画面が出る（${stage}）" "$([ -n "$number" ] && echo True || echo False)" True
    if [ -n "$number" ]; then
        screencapture -x -o -l "$number" "$out/setup-$stage.png"
        echo "$out/setup-$stage.png"
    fi
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
done

[ "$fails" -eq 0 ] || { echo "$fails 件が通らなかった"; exit 1; }
echo "すべて通った"
