#!/bin/bash
# Mac アプリをビルドし、~/Applications に置く。
# symlink にしないのは、Spotlight が symlink の先（.build はドット始まりで索引の外）をたどらず、検索に出ないため
set -euo pipefail
"$(dirname "$0")/lint-ui.sh"
cd "$(dirname "$0")/../App"
xcodegen generate >/dev/null
# Debug 構成のまま最適化する。-Onone のままだと、ボードのスクロールで引っかかりが 4 倍になった（フェーズ 6 の計測）。
# Release 構成にしないのは、debug server（--debug-port）を残すのと、署名の設定を Debug に持っているため。
# DerivedData を分けるのは、テストと -Onone のビルドの中間生成物を上書きし合わないようにするため
xcodebuild -project Taskboard.xcodeproj -scheme Taskboard -destination 'platform=macOS' -configuration Debug -derivedDataPath ../.build/DerivedDataOpt -quiet \
    SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=s build
src=../.build/DerivedDataOpt/Build/Products/Debug/Taskboard.app
# 公開の版と入れ替えても macOS の許可が残るように、条件を付けて署名し直す（ad hoc のビルドはそのまま）
identity=$(codesign -dvv "$src" 2>&1 | sed -n 's/^Authority=//p' | head -1)
[ -z "$identity" ] || ../scripts/sign-mac.sh "$identity" "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$src/Contents/Info.plist")" "$src" --preserve-metadata=entitlements,flags
# 入れ替える前に、変えた画面の確認の手順をビルドしたアプリで回し、通らなければ入れ替えない。
# 急ぎで飛ばすときは SKIP_UI_CHECKS に理由を入れる（理由は出力に残る）
if [ -n "${SKIP_UI_CHECKS:-}" ]; then
  echo "確認の手順を飛ばした: $SKIP_UI_CHECKS" >&2
else
  # 文書の手順（check-doc-threads・check-doc-forms）は .build/debug/taskboard を一時の daemon に使うので、古い daemon で回さないよう先に作り直す
  (cd .. && swift build)
  ../scripts/ui/check-changed.sh
fi
dst="$HOME/Applications/Taskboard.app"
# 入れ替える前の版は scripts/rollback-mac.sh で戻せるよう残す。.noindex は Spotlight に前の版を出さないため
prev="$HOME/Library/Application Support/taskboard/app-prev.noindex/Taskboard.app"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
mkdir -p "$HOME/Applications" "$(dirname "$prev")"
if [ -d "$dst" ]; then
  rm -rf "$prev"
  mv "$dst" "$prev"
  "$lsregister" -u "$prev" 2>/dev/null || true
fi
ditto "$src" "$dst"
"$lsregister" -f "$dst"
mdimport "$dst"
git rev-parse HEAD >"$HOME/Library/Application Support/taskboard/app-installed.commit"
echo "$dst"
