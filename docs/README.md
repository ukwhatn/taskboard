# ドキュメント

## 使う

- [getting-started.md](getting-started.md): 自分の Mac に入れて動かす
- [features.md](features.md): 何ができるかを知る
- [guide.md](../App/Resources/Mods/guide.md): 拡張機能を作って、画面と操作を自分向けに変える

## しくみ

- [architecture.md](architecture.md): daemon・agent host・アプリ・エージェントがどう繋がるか
- [daemon.md](daemon.md): daemon の入口。主な流れと CLI のコマンド
  - [daemon/conversations.md](daemon/conversations.md): host の会話（起動・待ち・圧縮・委譲・停止・再開・制御）
  - [daemon/board.md](daemon/board.md): 案件・タスク・作業項目・文書・質問・会話が置く部品
  - [daemon/automation.md](daemon/automation.md): 定期起動・再開の予定・監視・オーケストレーター
  - [daemon/integrations.md](daemon/integrations.md): GitHub・Slack・Jira・Devin・Claude Code の設定・利用枠・ほかの端末・APNs
  - [daemon/storage.md](daemon/storage.md): 保存先・バックアップ・migration
  - [daemon/update.md](daemon/update.md): 新しい版の確認と入れ替え
  - [daemon/api.md](daemon/api.md): HTTP と WebSocket の API の一覧
  - [daemon/mcp.md](daemon/mcp.md): MCP の tool の一覧
- [app/](app/README.md): アプリの画面ごとの挙動（ホームとサイドバー・タスク画面・会話・文書・設定・拡張機能）

## 作る

- [development.md](development.md): ビルド、snapshot test、debug の口を使った動作確認、ログ、配布、プラグインのスキル、依存の版
- [ux-principles.md](ux-principles.md): 画面に出す情報の種類（依頼・状況・お知らせ）と、出し方・鳴らし方・閉じ方
- [ui-system.md](ui-system.md): 画面の余白・幅の部品、使わない書き方、端末ごとの作法、確かめ方
- [ui-copy.md](ui-copy.md): 画面の文言の文体・表記・用語
- [agent-copy.md](agent-copy.md): 会話へ送る文と CLI の出力の置き場と書き方、画面と共通の使わない語
