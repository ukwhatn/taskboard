# daemon

各 Mac に常駐する daemon（`taskboard serve`）の入口。全体のしくみは [architecture.md](architecture.md)、ビルドと確かめ方は [development.md](development.md)。

## daemon が持つもの

- ボード: 案件・列・タスク・作業項目・文書・質問・レビュー・会話が置く部品を SQLite に持つ（[daemon/board.md](daemon/board.md)、保存は [daemon/storage.md](daemon/storage.md)）
- 会話: taskboard が起こす Claude Code と codex の会話の記録と状態を持つ。CLI の子とシェルは agent host が持ち、daemon は出来事を読んでアプリに配る（[daemon/conversations.md](daemon/conversations.md)）
- 自動実行: 定期起動・再開の予定・監視・オーケストレーターで、人がいないときも会話を起こす（[daemon/automation.md](daemon/automation.md)）
- 外との連携: GitHub の PR と issue、Slack、Jira、Devin、Claude Code の設定と利用枠、ほかの端末からの接続、APNs（[daemon/integrations.md](daemon/integrations.md)）

daemon が持たないもの:

- 受信箱: アプリが state から導く（[daemon/board.md](daemon/board.md)）
- 画面: アプリの画面ごとの挙動は [app/](app/README.md)

アプリと CLI は HTTP と WebSocket の API（[daemon/api.md](daemon/api.md)）で、会話のエージェントは MCP の tool（[daemon/mcp.md](daemon/mcp.md)）で daemon を扱う。

## 主な流れ

### 会話を起こしてタスクに結ぶ

1. アプリの［起動］か MCP の `session_start` が、daemon に会話を起こすよう頼む（`POST /v1/conversations`）
2. daemon が agent host に頼み、host が Claude Code（stream-json）か `codex app-server` を子として起こす
3. 会話はタスクに結ばれ、daemon は子の出来事を読んで、アプリのチャットに流す
4. 会話のエージェントは MCP の tool で、列を進め、作業項目を更新し、文書を載せる

普段使いの端末で起こした Claude Code は、hook でタスクに結ばれ、MCP でボードを扱う（[daemon/integrations.md](daemon/integrations.md)「Claude Code との接続」）。

### 待ちを人に届ける

1. 会話が問い（AskUserQuestion・権限の確認・計画の承認）で止まるか、文書に質問や送る文面を置く
2. アプリが state から受信箱の対応待ちを導き、サイドバーの札とタスク画面に出す
3. アプリを閉じていても、daemon が iPhone と iPad に APNs で通知を送る
4. 人の回答・承認・レビューは、daemon が会話に人の発言として届ける

### PR に追随する

1. daemon が、タスクにリンクした PR の状態を `gh` で取る
2. PR を出したら「レビュー中」へ、マージしたら案件で決めた列へ、カードを進める
3. PR と issue に動き（CI・レビュー・コメント・conflict・マージ）があれば、そのタスクの lead の会話に知らせる

## コマンド

`.build/debug/taskboard`（入れた後は `~/.local/bin/taskboard`）のサブコマンド。ほかのサブコマンドは `--help`。

- `serve`: 前景で daemon を起こす。127.0.0.1:5780
- `install-launchd`: `~/Library/LaunchAgents/` に daemon（`uk.whatn.taskboardd`）と agent host（`uk.whatn.taskboard-agent-host`）の plist を作って load する
  - herdr server の job（`uk.whatn.taskboard-herdr`）が残っていれば、降ろして plist を消す
- `install-hooks`: `~/.claude/settings.json` の hooks を taskboard に向ける（backup を取ってから書く。無ければ作る）。`--dry-run` は差分だけを出し、`--exit-code` を付けると変更があれば 1、手で変更した hook を差し替えるなら 2 で終わる
- `install-mcp`: Claude Code に taskboard の MCP サーバーを user の scope で登録する（`claude mcp add`。登録済みなら何もしない）。`claude` はログインシェルの PATH で探し、無ければ 3 で終わる
- `update --check`: GitHub の Releases に新しい版があるかを確認する。`--install` は、落として確かめた版に daemon と CLI を入れ替え、起動しなければ戻す（[daemon/update.md](daemon/update.md)）
- `debug state`: 動いている daemon の `/v1/state`
- `import taskherd`: `~/.local/state/taskherd/tasks.json` をボード "default" に取り込む（冪等。`--file` / `--config` / `--board`）
- `backup --label manual`: `~/Library/Application Support/taskboard/backups/` に 3 世代残す
- `restore <file> --verify-only`: 検証だけ。本番の restore は daemon を止めてから行う
- `apns status`: APNs の鍵が入っているか（中身は出さない）。install・remove・check・test は [daemon/integrations.md](daemon/integrations.md)「iPhone・iPad への通知（APNs）」
- `conversation check`: Claude Code を haiku の短い会話で通し、通った版を host の会話に使う版として記録する（codex は `--engine codex`。[daemon/conversations.md](daemon/conversations.md)）
- `conversation start --task 172 "質問"`: host の会話を起こす
  - codex は `--engine codex`
  - 委譲先は `--parent-from-env --notify`。`--disallowed-tools`・`--worktree-branch`・`--title` も渡せる
  - list・send・watch・answer・control・commands・fork・rewind・diff・shell・run・run-cancel・prewarm・stop・close・resume・delete・rebuild-search・refresh は `--help`

daemon の入れ替えは `scripts/install-cli.sh` で行う。ビルドした実行ファイルを support ディレクトリの `bin/` に写して署名し（team の証明書、無ければ ad hoc）、`~/.local/bin/taskboard` と launchd の job をそこへ向けて daemon を起こし直す。
