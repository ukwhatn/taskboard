#!/bin/bash
# Mac の実行ファイルかアプリに、証明書の種類で変わらない条件（designated requirement）を付けて署名する。
# 使い方: scripts/sign-mac.sh <証明書の名前（ad hoc は -）> <identifier> <パス> [codesign の引数…]
# macOS は画面収録・マイク・Keychain などの許可を、許可したときの条件と一緒に覚える。codesign の既定の条件は証明書の種類を含むので、
# 手元のビルド（Apple Development）と公開の版（Developer ID）を入れ替えるたびに許可が外れた。どちらも満たす「同じ Team と identifier」にする。
# 条件を変えると、付けてある許可が外れることがある。アップデートの署名の確認（ReleasePackage）はこれとは別に Developer ID を求める
set -euo pipefail
identity=$1 identifier=$2 path=$3
shift 3
sign() { codesign --force --sign "$identity" --identifier "$identifier" "$@" "$path"; }
sign "$@"
# ad hoc には Team が無く、条件を付けられない（ハッシュに結ばれる）
team=$(codesign -dv "$path" 2>&1 | sed -n 's/^TeamIdentifier=//p')
[ "$identity" != - ] && [ -n "$team" ] && [ "$team" != "not set" ] || exit 0
sign "$@" -r="designated => anchor apple generic and identifier \"$identifier\" and certificate leaf[subject.OU] = \"$team\""
