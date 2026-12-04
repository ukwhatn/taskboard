#!/bin/bash
# 入れ替える前の版に戻す。もう一度回すと、戻す前の版に戻る（今の版と前の版を入れ替える）。
# 使い方: scripts/rollback-mac.sh [app|daemon]（既定 app）
#   app:    ~/Applications/Taskboard.app を build-mac.sh が残した版と入れ替える。動いているアプリは止めないので、開き直すと前の版になる
#   daemon: install-cli.sh が残した bin.prev/ の実行ファイルを入れ直し、daemon を起こし直す
set -euo pipefail
support="$HOME/Library/Application Support/taskboard"
case "${1:-app}" in
  app)
    dst="$HOME/Applications/Taskboard.app"
    prev="$support/app-prev.noindex/Taskboard.app"
    [ -d "$prev" ] || { echo "前の版がありません: $prev" >&2; exit 1; }
    lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    swap="$(mktemp -d "$support/app-prev.noindex/.swap.XXXXXX")"
    trap 'rmdir "$swap" 2>/dev/null || true' EXIT
    mv "$dst" "$swap/Taskboard.app"
    mv "$prev" "$dst"
    mv "$swap/Taskboard.app" "$prev"
    "$lsregister" -u "$prev" 2>/dev/null || true
    "$lsregister" -f "$dst"
    mdimport "$dst"
    echo "$dst を前の版に戻しました。アプリを開き直すと反映されます"
    ;;
  daemon)
    prev="$support/bin.prev/taskboard"
    [ -f "$prev" ] || { echo "前の版がありません: $prev" >&2; exit 1; }
    exec "$(dirname "$0")/install-cli.sh" "$prev"
    ;;
  *) echo "使い方: $0 [app|daemon]" >&2; exit 2 ;;
esac
