#!/usr/bin/env python3
"""公開しない語（勤務先・取引先・社内の識別子）を含むコミットと push を拒否する git hook。~/.claude の bin/check-private-terms.py と同じ検査に、このリポジトリの例外を足したもの。

使い方:
  check-private-terms.py --install   このリポジトリの git 設定に hook を登録する（clone ごとに 1 回。worktree にも効く。git 2.54 以上）
  check-private-terms.py --all       追跡中の全ファイルの内容（index）とパスを検査する
  check-private-terms.py pre-commit  ステージした内容とパスを検査する
  check-private-terms.py commit-msg <file>  コミットメッセージを検査する
  check-private-terms.py pre-push <remote> <url>  remote に無いコミットの内容・パス・メッセージを検査する

語の一覧は ~/.claude/local/private-terms.txt（~/.claude と共通。どの git にも入れない）に、1 行 1 つの正規表現で置く。大文字と小文字は区別しない。
`#` で始まる行と空行は読まない。一覧そのものが公開しない語なので、このリポジトリには置かない。
一覧が無い・空・正規表現として読めないときは、検査できないので拒否する。
"""
import re
import shlex
import subprocess
import sys
from pathlib import Path

TERMS = Path.home() / ".claude/local/private-terms.txt"
EVENTS = ("pre-commit", "commit-msg", "pre-push")
# 一覧の語に当たるが公開してよい書き方。hiddenAt・hiddenAncestor のような識別子と、Devin の公開のドメイン（テナント名の付いた host は当てる）
# （この行が検査に当たらないよう、1 字を [] で囲む）
ALLOWED = re.compile(r"[Hh]idden[A]|(?<![\w-])\.devin[e]nterprise\.com")
# 圧縮された外部のライブラリは変数名が偶然当たるので、中身を見ない
VENDORED = re.compile(r"App/Resources/DocumentScripts/[^/]+\.min\.js")


def git(*args):
    result = subprocess.run(["git", *args], capture_output=True)
    if result.returncode != 0:
        sys.exit(f"公開しない語の検査に失敗した: git {args[0]}: {result.stderr.decode(errors='replace').strip()}")
    return result.stdout


def load_terms():
    try:
        lines = TERMS.read_text(encoding="utf-8").splitlines()
    except OSError:
        sys.exit(f"公開しない語の一覧 {TERMS} を読めないので拒否した。別のマシンから写す")
    terms = [line.strip() for line in lines if line.strip() and not line.startswith("#")]
    if not terms:
        sys.exit(f"公開しない語の一覧 {TERMS} が空なので拒否した")
    try:
        return re.compile("|".join(f"(?:{term})" for term in terms), re.IGNORECASE)
    except re.error as error:
        sys.exit(f"公開しない語の一覧 {TERMS} を正規表現として読めないので拒否した: {error}")


def find(pattern, text):
    allowed = [match.span() for match in ALLOWED.finditer(text)]
    return [match.group(0) for match in pattern.finditer(text)
            if not any(start < match.end() and match.start() < end for start, end in allowed)]


def scan(pattern, where, data):
    """該当した行を `場所:行番号: 語` で返す。バイナリは偶然の一致が出るので中身を見ない。"""
    if b"\0" in data[:8000]:
        return []
    return [f"{where}:{number}: {term}"
            for number, line in enumerate(data.decode("utf-8", errors="replace").splitlines(), 1)
            for term in find(pattern, line)]


def scan_paths(pattern, label, listing, blob):
    """listing は -z 区切りのパス。blob はパスから内容の object 名を作る関数。"""
    hits = []
    for raw in filter(None, listing.split(b"\0")):
        path = raw.decode("utf-8", errors="surrogateescape")
        where = f"{label}{path}"
        hits += [f"{where}（パス）: {term}" for term in find(pattern, path)]
        if VENDORED.fullmatch(path):
            continue
        entry = blob(path)
        # submodule は中身が commit で、このリポジトリに object が無い
        if git("cat-file", "-t", entry).strip() == b"blob":
            hits += scan(pattern, where, git("cat-file", "blob", entry))
    return hits


def check_staged(pattern):
    listing = git("diff", "--cached", "--name-only", "--no-renames", "--diff-filter=d", "-z")
    return scan_paths(pattern, "", listing, lambda path: f":0:{path}")


def check_push(pattern, remote, updates):
    hits = []
    for line in updates.splitlines():
        _, local_sha, _, _ = line.split()
        if not local_sha.strip("0"):
            continue  # ref の削除
        for sha in git("rev-list", local_sha, "--not", f"--remotes={remote}").decode().split():
            label = f"{sha[:7]} "
            hits += scan(pattern, f"{label}コミットメッセージ", git("log", "-1", "--format=%an <%ae>%n%cn <%ce>%n%B", sha))
            listing = git("diff-tree", "--root", "-m", "-r", "--no-commit-id", "--name-only", "--no-renames",
                          "--diff-filter=d", "-z", sha)
            hits += scan_paths(pattern, label, listing, lambda path, sha=sha: f"{sha}:{path}")
    return hits


def check_all(pattern):
    return scan_paths(pattern, "", git("ls-files", "-z", "--full-name", ":/"), lambda path: f":0:{path}")


def install():
    load_terms()
    # 古いブランチの worktree にはこのファイルが無いので、元の clone のものを絶対パスで呼ぶ
    common = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir").decode().strip())
    script = shlex.quote(str(common.parent / "scripts/check-private-terms.py"))
    for event in EVENTS:
        name = f"hook.private-terms-{event}"
        git("config", "--local", f"{name}.event", event)
        git("config", "--local", f"{name}.command", f"python3 {script} {event}")
    print("登録した: " + ", ".join(EVENTS))


def main():
    event = sys.argv[1] if len(sys.argv) > 1 else ""
    if event == "--install":
        return install()
    if event not in (*EVENTS, "--all"):
        sys.exit(__doc__)
    pattern = load_terms()
    if event == "--all":
        hits = check_all(pattern)
    elif event == "pre-commit":
        hits = check_staged(pattern)
    elif event == "commit-msg":
        hits = scan(pattern, "コミットメッセージ", Path(sys.argv[2]).read_bytes())
    else:
        hits = check_push(pattern, sys.argv[2], sys.stdin.read())
    if hits:
        print("公開しない語が含まれるので拒否した。このリポジトリは公開されている。例示の名前（example など）に置き換える:",
              file=sys.stderr)
        print("\n".join(f"  {hit}" for hit in dict.fromkeys(hits)), file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
