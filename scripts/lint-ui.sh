#!/bin/bash
# 画面のコードに、docs/ui-system.md が禁じる書き方が新しく入っていないかを調べる。見つけたら 1 で終わる。
# 今ある箇所は scripts/lint-ui.baseline に載せて通す（再作成したら一覧から外す）。一覧の行は「パス<TAB>空白を詰めた行」で、同じ行が何か所あるかも数える。
# 使い方: scripts/lint-ui.sh [--update-baseline]（一覧を今の箇所で書き直す。外すときだけ使い、新しい箇所を足すのに使わない）
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 -I - "$@" <<'PY'
import collections, pathlib, re, sys
rules = [
    ("id-state",
     re.compile(r'\.id\("[^"]*\\\('),
     "状態の変化を .id(…) の再作成で反映しない（docs/ui-system.md「SwiftUI の同一性と更新」）。"
     "変わらない識別子なら行末に // lint-ui: stable-id を付ける"),
]
baseline_path = pathlib.Path("scripts/lint-ui.baseline")
found = []
for path in sorted(pathlib.Path("App/Sources").rglob("*.swift")):
    for no, line in enumerate(path.read_text().splitlines(), 1):
        if "lint-ui: stable-id" in line:
            continue
        for name, pattern, message in rules:
            if pattern.search(line):
                found.append((name, str(path), no, " ".join(line.split()), message))
keys = [f"{p}\t{t}" for _, p, _, t, _ in found]
if sys.argv[1:] == ["--update-baseline"]:
    baseline_path.write_text("".join(k + "\n" for k in sorted(keys)))
    print(f"{baseline_path}: {len(keys)} 行")
    sys.exit(0)
baseline = collections.Counter(baseline_path.read_text().splitlines() if baseline_path.exists() else [])
allowed = baseline.copy()
new = []
for f, k in zip(found, keys):
    if allowed[k] > 0:
        allowed[k] -= 1
    else:
        new.append(f)
stale = sorted((baseline - collections.Counter(keys)).elements())
for name, p, no, text, message in new:
    print(f"{p}:{no}: [{name}] {message}\n    {text}", file=sys.stderr)
if stale:
    print("scripts/lint-ui.baseline に、もう無い箇所が残っている（scripts/lint-ui.sh --update-baseline で外す）:", file=sys.stderr)
    for s in stale:
        print("    " + s, file=sys.stderr)
sys.exit(1 if new or stale else 0)
PY
