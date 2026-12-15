#!/usr/bin/env python3
"""ukwhatn/.claude（作者の ~/.claude）から、taskboard のスキルとそれが指す文書を plugin/ に写す。

真実源は ~/.claude で、plugin/ の中身はこのスクリプトが作る（手で直さない）。
写しの中の ~/.claude の道は、プラグインの中の道に書き換える。SKILL.md は ${CLAUDE_PLUGIN_ROOT}
（Claude Code がプラグインのスキルの本文で置き換える）を使い、ほかの文書はプラグインの根からの道にする。
bin/ の実行ファイルは、プラグインが有効な間 Bash の PATH に入るので、名前だけにする。
写した先で行き先の無い参照（プラグインに入れない ~/.claude の文書・hook・スキル）は、標準出力に一覧で出す。

使い方: sync-skills.py <~/.claude の checkout> <plugin/ の道>
"""
import re
import shutil
import sys
from pathlib import Path

# 写すもの（~/.claude からの道）。スキルはディレクトリごと写す
SKILLS = ["taskboard", "lead", "taskboard-adopt", "session-restart"]
FILES = ["context/delegation.md", "context/decision-docs.md", "bin/taskboard-delegate.sh"]

# ~/.claude の中の道を指す書き方（`~/.claude/context/x.md`・`context/x.md`・`bin/x.sh`・`hooks/x.py`・`skills/x/SKILL.md`）
REF = re.compile(r"(~/\.claude/|(?<![\w./~-]))((?:context|bin|hooks|skills)/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*)")


def copied_paths() -> set[str]:
    paths = set(FILES)
    for skill in SKILLS:
        paths.add(f"skills/{skill}")
    return paths


def resolves(ref: str, copied: set[str]) -> bool:
    return ref in copied or any(ref.startswith(p + "/") for p in copied)


def rewrite(text: str, in_skill: bool, copied: set[str], missing: set[str]) -> str:
    root = "${CLAUDE_PLUGIN_ROOT}/" if in_skill else ""

    def replace(match: re.Match) -> str:
        ref = match.group(2).rstrip(".")
        tail = match.group(2)[len(ref):]
        if not resolves(ref, copied):
            missing.add(ref)
            return match.group(0)
        # プラグインの bin/ は、有効な間 Bash の PATH に入るので、名前だけで呼ぶ
        if ref.startswith("bin/"):
            return ref.removeprefix("bin/") + tail
        return root + ref + tail

    return REF.sub(replace, text)


# ${CLAUDE_PLUGIN_ROOT} はスキルの本文でしか置き換わらないので、ほかの文書の道はプラグインの根からの道にし、そう書き添える
NOTE = "> この文書の `context/`・`skills/` で始まる道は、この文書の 1 つ上のディレクトリ（taskboard のプラグインの根）からの道。\n"


def add_note(text: str) -> str:
    head, sep, rest = text.partition("\n")
    if head.startswith("# "):
        return head + sep + "\n" + NOTE + rest
    return NOTE + "\n" + text


def main() -> int:
    source, dest = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    copied = copied_paths()
    missing: set[str] = set()
    # plugin/.claude-plugin（マニフェスト）は残し、写したものだけを作り直す
    for name in ["skills", "context", "bin"]:
        shutil.rmtree(dest / name, ignore_errors=True)
    for path in sorted(copied):
        src = source / path
        targets = sorted(p for p in src.rglob("*") if p.is_file()) if src.is_dir() else [src]
        for file in targets:
            rel = file.relative_to(source)
            out = dest / rel
            out.parent.mkdir(parents=True, exist_ok=True)
            if file.suffix in {".md", ".sh", ".py"}:
                in_skill = file.name == "SKILL.md"
                text = rewrite(file.read_text(encoding="utf-8"), in_skill, copied, missing)
                if file.suffix == ".md" and not in_skill:
                    text = add_note(text)
                out.write_text(text, encoding="utf-8")
            else:
                shutil.copyfile(file, out)
            shutil.copymode(file, out)
    for ref in sorted(missing):
        print(f"unresolved: {ref}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
