#!/usr/bin/env python3
"""文書の画面を撮るための架空の文書を、一時の daemon に MCP で載せる（scripts/ui/demo-doc-shots.sh から呼ぶ）。

fixtures の接続は文書の本文を返せないので、一時の daemon に案件「ストアフロント」とタスク 2 件を作り、
markdown の計画書（図・質問 2 問・送る文面・前の版からの変更）と HTML の報告を載せる。中身は demo-docs/ の架空のデータ。

使い方: python3 -I scripts/fixtures/demo-docs.py <taskboard の実行ファイル> <daemon の port> <support ディレクトリ>
最後の行に daemon のマシンの id を出す。
"""
import json
import os
import pathlib
import re
import subprocess
import sys

here = pathlib.Path(__file__).resolve().parent / "demo-docs"
binary, port, support = sys.argv[1:4]
plan = (here / "plan.md").read_text()
report = (here / "report.html").read_text()

calls = [
    {"name": "board_create", "arguments": {"name": "ストアフロント"}},
    {"name": "task_create", "arguments": {"title": "会員ランクの仕組みを設計する", "board": "ストアフロント", "column": "planning", "link_session": False}},
    {"name": "task_create", "arguments": {"title": "商品検索の応答を 200 ms 以内にする", "board": "ストアフロント", "column": "working", "link_session": False}},
    {"name": "doc_publish", "arguments": {
        "task_id": 1, "name": "member-rank-plan.md", "title": "会員ランクの計画", "format": "markdown", "content": plan,
        "questions": [
            {"header": "期間", "question": "ランクを決める期間はどちらにしますか", "options": [
                {"label": "直近 12 か月", "description": "毎月入れ替わる。下がる人への案内が要る", "recommended": True},
                {"label": "年度ごと", "description": "4 月にまとめて決める。上がるまで最長 1 年待つ"}]},
            {"header": "特典", "question": "ゴールドの特典に送料無料を入れますか", "options": [
                {"label": "入れる", "description": "送料の負担は月 40 万円ほどの見込み"},
                {"label": "入れない", "description": "ポイントの倍率と先行セールだけにする", "recommended": True}]}],
        "drafts": [{"id": "announce", "title": "会員ランクの告知", "to": "#shop-dev",
                    "body": "会員ランクの仕様が決まりました。\n- ランクは直近 12 か月の購入額で毎月決めます\n- 特典はポイントの倍率と先行セールです\n1 月 15 日のリリースに向けて、管理画面の表示から着手します。",
                    "checks": [{"label": "数値は計画書と一致", "ok": True}, {"label": "リリース日は SHOP-140 と一致", "ok": True}]}],
        "changes": [{"id": "threshold", "title": "シルバーの条件", "context": "ランクと条件の表",
                     "before": "シルバー: 5 万円〜（ポイント 1.5 倍）", "after": "シルバー: 3 万円〜（ポイント 1.5 倍）"}]}},
    {"name": "doc_publish", "arguments": {"task_id": 2, "name": "search-latency.html", "title": "商品検索の速さの報告", "format": "html", "content": report}},
]

# 呼んだ会話の id が環境にあると、作ったタスクをその会話に結んでしまう
env = {k: v for k, v in os.environ.items() if k not in ("TASKBOARD_CONVERSATION_ID", "CLAUDE_CODE_SESSION_ID")}
proc = subprocess.Popen([binary, "mcp", "--port", port, "--support-dir", support], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)


def request(id, method, params):
    proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": id, "method": method, "params": params}) + "\n")
    proc.stdin.flush()
    while True:
        line = proc.stdout.readline()
        if not line:
            raise SystemExit("taskboard mcp が終了した")
        message = json.loads(line)
        if message.get("id") == id:
            return message


request(0, "initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "demo-docs", "version": "1"}})
proc.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
texts = []
for index, call in enumerate(calls, start=1):
    result = request(index, "tools/call", call)
    if "error" in result or result["result"].get("isError"):
        raise SystemExit(f"{call['name']} が失敗した: {json.dumps(result, ensure_ascii=False)[:500]}")
    texts += [part.get("text", "") for part in result["result"].get("content", [])]
proc.stdin.close()
proc.wait(timeout=10)
machine = re.search(r"taskboard://task/([^/]+)/", "\n".join(texts))
if not machine:
    raise SystemExit("doc_publish の応答にマシンの id が無い")
print(machine.group(1))
