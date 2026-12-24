# MCP の tool

`taskboard mcp` は、会話がボードを扱うための MCP の server。daemon の HTTP（[api.md](api.md)）に頼むだけで、状態は持たない。主にオーケストレーターが全体の health を保つために使う。tool は 73 個ある。

表の「確認」の列は、`confirm: true` が無ければ実行せずに、何が消える（止まる）かを返す tool を示す（下の「削除する tool の確認」）。

## 見る

| tool | 何をするか | 確認 |
|---|---|---|
| `health` | 全体の様子（下の「health が返すもの」） | 不要 |
| `board_overview` | ボードの一覧 | 不要 |
| `task_get` | タスクの中身 | 不要 |
| `session_guide` | 紐づけた後の案内 | 不要 |
| `work_list` | 作業項目の一覧 | 不要 |
| `doc_list` | 文書の一覧 | 不要 |
| `doc_read` | 文書の本文 | 不要 |
| `session_list` | セッションの一覧 | 不要 |
| `schedule_list` | 定期起動の一覧 | 不要 |
| `schedule_runs` | 定期起動の回 | 不要 |
| `orchestrator_status` | オーケストレーターの様子 | 不要 |
| `settings_get` | マシンの設定 | 不要 |
| `inbox_list` | 受信箱（アプリと同じ `MachineState.inbox`） | 不要 |
| `prs_list` | PR 一覧 | 不要 |
| `usage_get` | 利用枠 | 不要 |
| `usage_history` | 利用状況の記録 | 不要 |
| `feedback_list` | 未受領の回答・レビュー・判断待ちの知らせ（閉じた理由・説明の求め） | 不要 |

### health が返すもの

- daemon・gh・APNs の鍵のファイルの有無
- 会話の host の状態と、会話が使う Claude Code の版（確認していない新しい版と、通らなかった版と段）
- オーケストレーター
- 利用枠
- 回答待ちの会話
- うまくいかなかった定期起動と、常設タスクの無い定期起動
- 予定（wake）の失敗と、再試行中の予定
- 監視の数と、取得できていない監視・取り消した監視（届け先の会話が無くなって終えたものを含む）
- 受信箱の対応待ちの数
- Slack の、案件ごとの接続の様子・受け付ける人の数・対応表の数

### 一覧の絞り込み

会話が一覧の tool の応答を読むたびに文脈が増えるので、必要な分だけを返す引数を持つ。

- `board_overview` の `board` は、その案件の行だけを返す。省くと全部の案件（下の「案件の引数の解き方」の既定は当てない）
- `session_list` の `board` はその案件のタスクの会話だけ、`state` は `starting`・`idle`・`running`・`waiting`・`stopped` のどれかの会話だけを返す
- `task_get` と `work_list` の `hide_done_items` は、完了と見送りの作業項目を数だけにする
- `watch_list` の `all` は、有効な監視の全部と、終えた・取り消した監視を新しい順に合わせて 20 件まで返し、残りは数だけ書く

## 案件とタスク

| tool | 何をするか | 確認 |
|---|---|---|
| `board_create` | 案件を作る | 不要 |
| `board_update` | 案件の名前・列・起動の既定・lead への追加の指示を変える | 不要 |
| `board_delete` | 案件を削除する | 必要 |
| `task_create` | タスクを作る（`board` で案件を選ぶ。題は 40 字まで（`TaskTitle.agentLimit`）で、超えると断る。`task_update` の題も同じ） | 不要 |
| `task_status` | 状態の文を書く | 不要 |
| `task_update` | タスクを変える・別の案件へ移す・lead の印を付け外しする | 不要 |
| `task_delete` | タスクを削除する | 必要 |
| `work_add` | 作業項目を追加する | 不要 |
| `work_update` | 作業項目を変える | 不要 |
| `work_delete` | 作業項目を削除する | 必要 |

- `board_update`
  - 列は `edit_columns`・`add_columns`・`remove_columns` を今の列に当て、`columns` の全体で送る
  - `lead_instructions` で lead への追加の指示を記載する（空文字で外す）。応答の末尾に今の追加の指示を返す
  - 起動の既定は `launch_kind`・`launch_model`・`launch_effort`・`launch_agent_args`・`launch_cwd`・`launch_worktree` を今の既定（無ければ `LaunchChoice.standard`）に当てて全体で送る。`clear_launch_defaults` で外す
- `task_update`
  - `board` で別の案件へ移す（[board.md](board.md) の「タスクを別の案件へ移す」）
  - `remove_links` でリンクを外す
  - `unlink_session` / `unlink_sessions` で紐づけを外す
  - `lead` で lead の印を付け外しする（[board.md](board.md) の「lead の印」）。印は `task_get` の「- lead:」の行と、`board_overview` のタスクの行の「lead」に出る
- `task_status` の文の扱いは [board.md](board.md) の「タスクの状態の文」

## 文書と質問

| tool | 何をするか | 確認 |
|---|---|---|
| `doc_publish` | 文書を載せる | 不要 |
| `doc_delete` | 文書を削除する | 必要 |
| `ask_user` | 文書に質問を付ける | 不要 |
| `ask_cancel` | 質問を取り下げる | 不要 |
| `review_request` | レビューを頼む | 不要 |
| `comment_reply` | コメントに返信する | 不要 |
| `panel_set` | 概況の部品を置き換える | 不要 |
| `panel_update` | 概況の部品を 1 つ置き換える・加える | 不要 |

文書・質問・部品の動きは [board.md](board.md)。

## 定期起動

| tool | 何をするか | 確認 |
|---|---|---|
| `schedule_create` | 定期起動を作る | 不要 |
| `schedule_update` | 定期起動を変える | 不要 |
| `schedule_run` | 今すぐ回す | 不要 |
| `schedule_delete` | 定期起動を削除する | 必要 |

- `schedule_create`・`schedule_update` は、`board` と `new_task`、`task_id`、`clear_task` で常設タスクを付ける・外す
- 定期起動の動きは [automation.md](automation.md)

## 予定（wake）

| tool | 何をするか | 確認 |
|---|---|---|
| `wake_create` | 決めた時刻に会話へ文を送る | 不要 |
| `wake_list` | 予定の一覧 | 不要 |
| `wake_cancel` | 予定を取り消す | 不要 |

- `wake_create` は `at`・`prompt` を受ける
  - 届け先は、省くとこの host の会話。会話の外から呼ぶと、このセッションのタスク
  - `task_id` でタスクの lead に届ける
  - `close` でこの会話をターンの後に終了する
- `wake_list` の既定はこのセッション宛ての待っている予定で、`all` で全部
- 予定の動きは [automation.md](automation.md)

## PR・issue・コマンドの監視

| tool | 何をするか | 確認 |
|---|---|---|
| `watch_create` | 監視を作る | 不要 |
| `watch_list` | 監視の一覧 | 不要 |
| `watch_cancel` | 監視を取り消す | 不要 |

- `watch_create` の引数
  - 対象は `url` か、`repo`（と `query`）か、`command`（と `condition`・`pattern`・`interval_seconds`・`timeout_seconds`・`cwd`）
  - `events` は `url` のときだけ、`tag_pattern` は PR のときだけ
  - ほかに `prompt`・`once`・`expires_at`・`link`（false で PR をタスクにリンクしない）
  - 届け先は `wake_create` と同じ
- `watch_create` が返す文
  - リンクしたら、そう書く
  - 基準にした状態（open・draft・CI・conflict）を添える
- `watch_list` の既定はこのセッション宛ての有効な監視で、`all` でこのマシンの監視（上の「一覧の絞り込み」の 20 件まで）。最後に取得した時刻と、取得できなかった理由も返す
- 監視の動きは [automation.md](automation.md)

## Devin

| tool | 何をするか | 確認 |
|---|---|---|
| `devin_start` | Devin のセッションを作り、タスクにリンクする | 不要 |
| `devin_get` | 様子と発言 | 不要 |
| `devin_message` | Devin へ送る | 不要 |

- `devin_start` は `prompt` か `prompt_file`、`max_acu_limit`（必須）、`title`・`tags`・`task_id`・`account` を受ける
- `devin_get` は、発言を外から来た文として扱うよう添える
- task_get のリンクの行は、Devin のセッションをそう書く
- Devin との連携は [integrations.md](integrations.md)

## Slack

| tool | 何をするか | 確認 |
|---|---|---|
| `slack_get` | 依頼の中身を読む | 不要 |
| `slack_reply` | 依頼のスレッドに返す | 不要 |

- `slack_get` は `request` を受け、依頼の本文・転送とリンクの中身・スレッドの前の発言を返す。外から来た文として扱うよう添える
- `slack_reply` は `request`・`text`・`status`（`done` 既定・`working`・`waiting`）を受ける
  - ショートカットで送られた依頼は、依頼した人への DM のスレッドに返す
- Slack との連携は [integrations.md](integrations.md)

## セッション

| tool | 何をするか | 確認 |
|---|---|---|
| `session_start` | host の会話を起こす | 不要 |
| `session_control` | model・effort・permission_mode・`notify` の切り替えと `interrupt` | 不要 |
| `session_prompt` | 会話へ送る | 不要 |
| `session_stop` | 会話を止める・終了する | 条件つき |
| `session_resume` | 会話を再開する | 不要 |
| `session_answer` | 回答待ちに答える | 不要 |
| `session_fork` | 会話をフォークする | 不要 |
| `session_history` | 会話の直近の発言 | 不要 |
| `session_rename` | 会話の題を変える | 不要 |
| `session_exit` | 自分の会話を、このターンの後に終了する | 不要 |
| `session_handover` | 会話に届く知らせ（委譲先の報告・会話宛ての監視・予定）を別の会話に移す | 不要 |
| `session_refresh` | このマシンの会話の taskboard の MCP を再接続させ、通知の文を次の文脈に追加する | 不要 |

### `session_start`

- `kind`・`model`・`effort` を省くと、案件の起動の既定（`LaunchChoice(defaults:)`。wake と同じ）で起こす。既定の無い案件は Claude Code が opus / high、Codex が gpt-6.3-astra / high
- 渡した値は既定に重ねる。既定と違う `kind` なら、その kind の既定から重ねる
- 既定の引数がモデルと effort の形に合わなければ、wake と同じく `ConversationArguments.convert` で読み替える。読み替えられなければ断る
- `worktree_branch` で worktree を切る
- `disallowed_tools`（`--disallowedTools` にする）と `notify` を渡せる
- `notify` を省いたときの既定
  - host の会話から自分のタスク（`task_id` を省くか、呼び手のタスクと同じ）に起こしたときは入
  - 別のタスクとオーケストレーターから起こしたときは切
- `notify` のときだけ、呼び手の会話（`TASKBOARD_CONVERSATION_ID`）を `parent` にする。会話の外で `notify` を渡すと断る
- 別のタスクに起こした会話は委譲先にせず、起こしたタスクの lead になる

### ほかのセッションの tool

- `session_control` は、止まった会話では記録だけを替える
- `session_prompt`・`session_stop`・`session_resume` は `conversation_id` で host の会話を指す。id は先頭 8 字以上の頭で 1 件に決まれば取得する
- `session_resume` は `conversation_id` を省くと、タスクの止まったセッションを会話で再開する（[conversations.md](conversations.md)）
- `session_answer` は選択肢の label を確認し、単一選択は 1 つまでにする
- `session_fork` は、host の会話を発言の所か末尾からフォークし、新しい会話に `prompt` を送る。`requestID` は tool が振る
- `session_history` と `session_rename` は `conversation_id` を受ける
  - `session_history` は直近の発言を既定 10 件・50 件まで返す。文は 1 件 2,000 字まで、tool の結果は名前だけ
  - `session_rename` の題は 200 字まで
- `session_list` は host の会話の行に、役目・起動元・未通知・利用枠の上限の待ち・ネットワークの続きの待ちを書く
- 止まった会話の `session_stop` は、利用枠の上限の後・ネットワークが戻った後に続きを送る予定があれば取り消す
- `session_refresh` は `note`（4,000 字まで）を受ける。動きは [conversations.md](conversations.md)「指示の反映」

## アカウント

| tool | 何をするか | 確認 |
|---|---|---|
| `session_account` | 会話の Claude Code のアカウントを替える | 不要 |

- `session_start`・`session_resume` の `account` でアカウントを選べる（claude だけ）
- `session_account` は `conversation_id` と `account` を受ける
  - `account` を省くと、使えるアカウントと枠を返す
  - 替えると会話は止まり、次に送ったときに新しいアカウントで起きる
  - 自分の会話は替えられない
- `session_list` は、記録の引数のアカウントを `account=` で表示する

## マシン

| tool | 何をするか | 確認 |
|---|---|---|
| `orchestrator_start` | オーケストレーターを起こす | 不要 |
| `orchestrator_restart` | 今の会話を破棄して新しく起こす | 不要 |
| `orchestrator_prompt` | オーケストレーターへ送る | 不要 |
| `settings_update` | マシンの設定を変える | 不要 |
| `board_slack_update` | 案件の Slack 連携を設定する | `remove` のとき |
| `workdir_bookmarks` | 作業ディレクトリの星の追加・削除 | 不要 |
| `devices` | 端末の一覧・ペアリング・失効 | `revoke` のとき |
| `app_settings` | 各端末のアプリの設定画面の値の一覧と変更 | 不要 |
| `codex_connectors` | codex のコネクタの一覧・認証 | `logout` のとき |
| `inbox_dismiss` | 受信箱の項目を非表示・既読にする | 不要 |
| `inbox_restore` | 非表示・既読を戻す | 不要 |
| `prs_refresh` | PR 一覧を取り直す | 不要 |

- `settings_update` の `notice_wait_seconds`（0〜900）と `notice_immediate_kinds` で、知らせをまとめて届けるまでの待ちと、待たない種類を変える（[conversations.md](conversations.md)「知らせをまとめる」）。`settings_get` はその値も返す
- `settings_update` の `excluded_folders` は、除外するフォルダの一覧を置き換える（[integrations.md](integrations.md)「除外するフォルダ」）。そのフォルダで端末から起動した会話からは、`task_create` と `task_update` の `link_session` を断る
- `orchestrator_start` は設定の引数で起こし、プロンプトは daemon が入れる
- `orchestrator_status` は会話の id を返す
- `board_slack_update` は、受け付ける人とチャンネルの対応、token、`remove`（連携を外す）を受ける
  - token は値でなく、ファイルのパス `bot_token_file`・`app_token_file` で受ける。引数と応答に値を載せない
- `devices` は `pair` でペアリングのコードを発行し、`revoke` で失効させる
- `app_settings` の写し方は [integrations.md](integrations.md)
- `codex_connectors` は、一覧と読み直し、`login` で認証の URL を返し、`callback_url` で戻り先を開き、`logout` でログアウトする
- 外すもの・失効・ログアウトは `confirm: true` まで実行しない

## 削除する tool の確認

- 削除する tool（`task_delete`・`board_delete`・`work_delete`・`doc_delete`・`schedule_delete`）と、`session_stop` の `force`・`close`（`conversation_id` の会話の終了）は、`confirm: true` が無ければ、何が消える（止まる）かを返すだけで daemon に送らない
- `task_delete` は `task_id` を省けない
- 生成中の会話の `session_stop` は `force` が必要
- `force` のときと、タスクに紐づいていない会話（止めると記録が消える）の `session_stop` は `confirm: true` が必要
- 自分の会話には `session_prompt`・`session_answer`・`session_stop`・`session_account`・`session_control` の `interrupt` を使えない
  - 自分の会話の終了は `session_exit` で、このターンの後に終わる

## 案件の引数の解き方

- 案件の引数（`board`）は id か名前
- 名前は大文字と小文字を区別せずに比べる。無いか重なるときは候補を返す
- 省くと、アーカイブしていない先頭の案件

## 委譲の親子

- 委譲先は、会話の記録の起こした側（`parentConversationID`）で持つ（[conversations.md](conversations.md)）
- MCP の `session_start` は、`notify` のときだけ親を付ける（上の「`session_start`」）
- アプリは会話の［状態］に、その会話が起こした会話を委譲先として並べる（`MachineState.delegates(of:)`）
