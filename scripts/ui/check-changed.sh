#!/bin/bash
# 最後に ~/Applications へ入れた版からの App/Sources の変更に対応する確認の手順を、scripts/ui/checks.json に従って全部回す。
# 1 つでも通らなければ 1 で終わる。build-mac.sh は、これが通ったときだけアプリを入れ替える。
# 撮った画像の一覧を $out/changed-shots.txt に書く。完了にする前に、一覧の画像を開いて見る（docs/ui-system.md「確かめ方」）。
#
#   scripts/ui/check-changed.sh          回す
#   scripts/ui/check-changed.sh --plan   回さず、読む節と回す手順だけを出す（変更を始める前に使う）
#   BASE（既定は最後に入れた版の commit。記録が無ければ全部の手順）、PLATFORM（既定 mac。ios も回すなら all）
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
out=${OUT:-$root/.build/ui}
mkdir -p "$out"
installed="$HOME/Library/Application Support/taskboard/app-installed.commit"
base=${BASE:-$(cat "$installed" 2>/dev/null || true)}
mode=${1:-run}
plan=$(BASE="$base" PLATFORM="${PLATFORM:-mac}" python3 -I - <<'PY'
import fnmatch, json, os, subprocess
conf = json.load(open("scripts/ui/checks.json"))
base = os.environ["BASE"]
platform = os.environ["PLATFORM"]
if base:
    changed = subprocess.run(["git", "diff", "--name-only", base, "--", "App/Sources"], capture_output=True, text=True, check=True).stdout.split()
    changed += subprocess.run(["git", "ls-files", "--others", "--exclude-standard", "--", "App/Sources"], capture_output=True, text=True, check=True).stdout.split()
else:
    changed = None
checks, sections = [], list(conf["always_sections"])
def add(rule):
    if rule.get("platform", "mac") != platform and platform != "all":
        return
    for c in rule["checks"]:
        if c not in checks: checks.append(c)
    for s in rule["sections"]:
        if s not in sections: sections.append(s)
if changed is None:
    for rule in conf["rules"]: add(rule)
    note = "最後に入れた版の記録が無いので、全部の手順"
else:
    for path in changed:
        hit = [r for r in conf["rules"] if any(fnmatch.fnmatch(path, p) for p in r["paths"])]
        for r in hit or [conf["fallback"]]: add(r)
    note = f"{base[:10]} からの変更 {len(changed)} ファイル"
print(note)
print(" ".join(checks))
print("\t".join(sections))
PY
)
note=$(sed -n 1p <<<"$plan"); checks=$(sed -n 2p <<<"$plan"); sections=$(sed -n 3p <<<"$plan")
echo "対象: $note"
echo "読む節（docs/ui-system.md）: ${sections//$'\t'/、}"
echo "回す手順: ${checks:-なし}"
[ "$mode" = --plan ] && exit 0
stamp="$out/.check-changed.start"
touch "$stamp"
failed=()
for c in $checks; do
    echo "== $c"
    if ! "$root/scripts/ui/$c.sh" >"$out/check-changed-$c.log" 2>&1; then
        failed+=("$c")
        tail -20 "$out/check-changed-$c.log"
    else
        tail -1 "$out/check-changed-$c.log"
    fi
done
find "$out" /tmp/tb-phone-nav -name '*.png' -newer "$stamp" 2>/dev/null | sort >"$out/changed-shots.txt" || true
echo "撮った画像 $(wc -l <"$out/changed-shots.txt" | tr -d ' ') 枚: $out/changed-shots.txt（開いて見てから完了にする）"
if [ ${#failed[@]} -gt 0 ]; then
    echo "通らなかった手順: ${failed[*]}（ログは $out/check-changed-<手順>.log）" >&2
    exit 1
fi
