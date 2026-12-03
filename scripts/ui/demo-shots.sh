#!/bin/bash
# README の画面（docs/images）を、架空のデータの fixtures（scripts/fixtures/make-demo.py）で撮り直す。
# Mac は実際の窓を screencapture で撮る（サイドバーも写る。ターミナルに画面収録の許可が要る）。iPhone はシミュレータで撮る。
# アプリは「N日更新なし」などを実際の時刻から数えるので、撮る前に `python3 scripts/fixtures/make-demo.py --now` で作り直し、Mac アプリをビルドし直す。
#
#   scripts/ui/demo-shots.sh            先に Mac アプリ（DerivedDataOpt）と iOS シミュレータのビルド（scripts/sync-strings.sh と同じ置き場）を済ませておく
# 文書の画面（doc-*.png）は fixtures で本文を出せないので、scripts/ui/demo-doc-shots.sh が一時の daemon で撮る。
#   SIMULATOR（既定 iPhone 18 Pro の名前）、WIDTH（既定 1760）、HEIGHT（既定 1100）、MAC_ONLY=1 で iPhone を撮らない、IOS_ONLY=1 で Mac を撮らない
set -uo pipefail
export SCENARIO=demo+demo-laptop PORT=${PORT:-5793}
source "$(dirname "$0")/lib.sh"
images="$root/docs/images"

if [ -z "${IOS_ONLY:-}" ]; then
ui_launch >/dev/null 2>&1
ui_frame "${WIDTH:-1760}" "${HEIGHT:-1100}"
# サイドバーは状態ごとに並べ、lead と進行中の 1 件をピン留めする
ui_post /sidebar/arrangement '{"grouping": "state", "order": "recent"}' >/dev/null
for number in 200 214; do ui_post /sidebar/pin "{\"number\": $number, \"machine\": \"demo-studio\", \"pinned\": true}" >/dev/null; done
mac_shot() { # 名前 URL 外観 [右の欄]
    ui_post /appearance "{\"scheme\": \"$3\"}" >/dev/null
    ui_post /navigate "{\"url\": \"$2\"}" >/dev/null
    sleep 1
    [ -n "${4:-}" ] && ui_post /side-pane "{\"tab\": \"$4\"}" >/dev/null
    sleep 1.5
    ui_post /window/order '{"back": true}' >/dev/null
    ui_capture "$out/demo-raw.png"
    sips -Z 2400 "$out/demo-raw.png" --out "$images/$1-$3.png" >/dev/null
    echo "$images/$1-$3.png"
}
for scheme in light dark; do
    mac_shot board taskboard://boards "$scheme"
    mac_shot task taskboard://task/demo-studio/214 "$scheme" work
    mac_shot orchestrator taskboard://conversation/demo-studio/d-orch "$scheme"
    mac_shot ask taskboard://conversation/demo-studio/d-rank "$scheme" docs
done
kill "$pid" 2>/dev/null
fi
[ -n "${MAC_ONLY:-}" ] && exit 0

sim=$(xcrun simctl list devices available | sed -nE "s/^ *${SIMULATOR:-iPhone 18 Pro} \(([0-9A-F-]+)\).*/\1/p" | head -1)
ios_app="$root/.build/DerivedData-iOS/Build/Products/Debug-iphonesimulator/Taskboard.app"
xcrun simctl boot "$sim" 2>/dev/null
xcrun simctl bootstatus "$sim" -b >/dev/null
xcrun simctl status_bar "$sim" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
xcrun simctl install "$sim" "$ios_app"
xcrun simctl terminate "$sim" uk.whatn.taskboard.ios 2>/dev/null
xcrun simctl launch "$sim" uk.whatn.taskboard.ios --scenario "$SCENARIO" --debug-port 5794 >/dev/null
# 入れ直した直後は起動に時間がかかり、決まった秒数では根の画面が描かれる前に撮れていた
for _ in $(seq 60); do curl -sf localhost:5794/state >/dev/null && break; sleep 0.5; done
sleep 3
ios_shot() { # 名前 URL（空ならそのまま）
    [ -n "$2" ] && curl -sf -XPOST localhost:5794/navigate -d "{\"url\": \"$2\"}" >/dev/null && sleep 3
    xcrun simctl io "$sim" screenshot "$out/demo-ios.png" 2>/dev/null
    sips -Z 1400 "$out/demo-ios.png" --out "$images/iphone-$1.png" >/dev/null
    echo "$images/iphone-$1.png"
}
ios_shot home ""
ios_shot chat taskboard://conversation/demo-studio/d-checkout
ios_shot ask taskboard://conversation/demo-studio/d-rank
xcrun simctl status_bar "$sim" clear
xcrun simctl shutdown "$sim"
