# API

daemon の HTTP と WebSocket の口の一覧。アプリ・MCP（`taskboard mcp`）・hook・CLI は、どれもこの口で daemon を呼ぶ。各口の細部は、表の「詳細」の文書に書いてある。

## 認証

`/v1/*` は `Authorization: Bearer <token>` で呼ぶ。token は 2 種類ある。

- daemon の token: daemon が support ディレクトリに置く token。同じ Mac のアプリ・CLI・hook・MCP が読む（[保存](storage.md)）
- 端末の token: QR 接続（ペアリング）で端末ごとに発行する token（[連携](integrations.md)）

表の「token」の列の値:

- 両方: daemon の token と端末の token のどちらでも通す
- daemon: daemon の token だけ。端末の token は 403（`X-Taskboard-Auth: forbidden`）
  - `GET /v1/conversations/{id}/events` だけは、端末の token の接続を 4401 で閉じる
- 端末: 端末の token だけ。daemon の token は 400
- なし: 認証なし（`POST /v1/pair` と `/relay/...` は Cloudflare Access の内側に置く。`/relay/...` の認証は転送先の daemon が行う）
- 条件: 次の条件で断る
  - `POST /v1/pairings`: iPhone・iPad の端末の token は 403。Mac の端末の token は通す（ペアリングで追加した接続先の設定から QR を出すため）
  - `DELETE /v1/devices/{id}`: 端末の token で他の端末を指すと 403
  - `POST /v1/watches`: コマンドの見張りを作れるのは daemon の token（MCP・CLI）だけで、端末の token は 403（コマンドはこのユーザーの権限で動くため）
  - `GET /v1/relay/attach`: Mac の端末の token だけ。daemon の token と iPhone・iPad の端末の token は close code 1008 で閉じる
  - `GET /v1/tunnel/ssh`: daemon の token か Mac の端末の token。iPhone・iPad の端末の token は close code 1008 で閉じる

認証の失敗:

- daemon が返す 401 には `X-Taskboard-Auth: invalid` を付ける
- 認証に落ちた WebSocket は、upgrade の後に何も送らず 4401 で閉じる

## 1 本の接続（`GET /v1/stream`）

アプリは daemon ごとに 1 本の WebSocket（permessage-deflate）を張り、状態と会話の出来事を両方受ける。daemon の token と端末の token のどちらでも通す。

### 送る frame

- アプリ → daemon
  - `hello {epoch?, rev?}`
  - `subscribe {conversation, epoch?, after, subagents?}`
  - `unsubscribe {conversation}`
- daemon → アプリ
  - `state {epoch, rev, snapshot}`
  - `resume {epoch, rev}`
  - `event {rev, data}`
  - `subscribed {conversation, epoch, through}`
  - `conversation`
  - `unsubscribed {conversation, reason}`（`behind`・`removed`・`missing`）

### 繋いだ直後と状態の出来事

- `hello` は繋いでから 10 秒待ち、来なければ閉じる。`hello` の前の frame は読み捨てる
- 状態の出来事は `StreamJournal` に 2,000 件か 4MB まで控える
  - 上限より大きい 1 通は残さない。全体を配ったら空にする
- `hello` の `epoch`（daemon の起動ごとの id）が同じで、`rev` の続きが控えに全部あれば `resume` と続きを送る。無ければ `state` を送る
- アプリは接続先ごとの状態と `epoch`・`rev` を端末の Caches に書き出す（`StreamStateStore`）
  - 書き出すのは、`state` を反映したとき、iPhone・iPad が背面に移るとき、Mac のアプリが終了するとき
  - 次の起動では、繋がる前に書き出した状態を表示し、その `epoch`・`rev` で `hello` を送る。`state` が届けば表示を置き換える
  - 接続先を削除・差し替えたら、書き出した状態も削除する
- アプリは、起動した直後か繋がっていた接続が切れた後の 1 回目は 0.5 秒後に繋ぎ直し、続けて失敗したら 3 秒ごとに繋ぎ直す（`Fleet.add`）
- アプリは状態の出来事を、マシンの状態の写しに当てて溜め、前に書いてから 0.2 秒ごとに 1 回だけ画面の状態に書く（`Fleet.stage`。`state`・`resume` と、接続の切れはすぐ書く）
  - 1 件ごとに書くと、比較・受信箱の組み直し・サイドバーの描き直しが 1 件ごとに走る。daemon の起き直しの引き継ぎや、スリープの後の続き（控えの 2,000 件まで）で出来事が続けて届くと、主スレッドが数秒止まった（2026-12-15）
  - 書き出す状態（`StreamStateStore`）も溜めた写しから作る。受けた番号は溜めた出来事まで進んでいるため
- 状態の出来事（`{"event": ..., "data": ...}`）は `board.*`・`task.*`・`conversation.*` のほかに `work.updated` / `work.removed` / `schedule.updated` / `schedule.removed` / `settings.updated` / `orchestrator.updated` / `devices.updated` / `inbox.dismissals_updated`
  - ほかの出来事は、その状態を扱う文書の節に書いてある
- 会話の様子（`Conversation`）の変化は、購読でなく状態の出来事（`conversation.updated`・`conversation.removed`）で配る

### 会話の購読

- 購読は 1 本 64 会話まで
- `subscribe` には次の順に送る
  1. `subscribed`
  2. 必要なら `gap`
  3. `after` より後の会話の控え
  4. 以後の出来事
- `gap` を送るのは、`after > 0` で、次のどれかに当たるとき
  - `epoch` が違う
  - 控えから落ちた所より前を求めた
  - 今より先を求めた
- `/clear`（`conversation_reset`）と巻き戻しでは、控えを捨てて `reset` を送る。アプリは持っている発言を捨てて履歴を取り直す
- サブエージェントの発言は `subagents: true` の購読にだけ送る
  - ほかの購読と `GET /v1/conversations/{id}/events` には外して送る
  - 外して空になった `messages` も、seq を保つために送る
- 終わった発言の差分は控えから外す（gap にはしない）
  - 外すのは、止まっていて、終わった発言（同じ message の `assistant`）が届いた時点で始まっていた block の差分

### 詰まったとき

- 1 つの購読が書けていない出来事が 4,000 を超えたら、`behind` で終える。アプリは最後の seq から購読し直す
- 送り口は 8MB を超えたら 4408 で閉じる。アプリは繋ぎ直す

### アプリの受け方

- アプリ（`ConversationTimeline`）は、控えを最初から流した分を、前に流した発言のすぐ後ろに置く
- 履歴のページとは、どちらにもある発言を目印に重ね、目印の無い区間は時刻で並べる
  - 控えは古い順に流れ、ページは新しい 50 件なので、末尾に追加するとページより古い発言がページの後ろに並ぶため
- 届いた出来事はまとめて当てる。控えを流している間は、through まで届くか 400ms 経つまでためる
- 同じ block の差分は 50ms ためて 1 つにする

### CLI の実測

- Claude Code 2.1.303 は `assistant` を block の終わりより先に送る。後に送る版でも、終わった発言の差分は同じに外す

## 口の一覧

### 全体と状態

| 口 | token | 説明 | 詳細 |
|---|---|---|---|
| `GET /v1/health` | なし | 生きているか | — |
| `GET /v1/state` | 両方 | 状態の全体（boards / tasks を含む） | — |
| `GET /v1/stream` | 両方 | 1 本の接続（WebSocket） | この文書 |
| `GET /v1/resolve?session=` | daemon | セッションの解決 | — |
| `POST /v1/import/taskherd` | daemon | taskherd の取り込み | [storage.md](storage.md) |

### 案件・タスク・作業項目

| 口 | token | 説明 | 詳細 |
|---|---|---|---|
| `GET /v1/boards` | 両方 | 案件の一覧 | [board.md](board.md) |
| `POST /v1/boards` | 両方 | 案件の作成 | [board.md](board.md) |
| `PATCH /v1/boards/{id}` | 両方 | 名前・起動プロンプト・列ごとの上書き・マージしたら | [board.md](board.md) |
| `DELETE /v1/boards/{id}` | 両方 | 案件の削除 | [board.md](board.md) |
| `GET /v1/tasks[?board=]` | 両方 | タスクの一覧 | [board.md](board.md) |
| `POST /v1/tasks` | 両方 | タスクの作成 | [board.md](board.md) |
| `PATCH /v1/tasks/{number}` | 両方 | タスクの変更・案件の移動 | [board.md](board.md) |
| `DELETE /v1/tasks/{number}` | 両方 | タスクの削除 | [board.md](board.md) |
| `GET /v1/tasks/{number}/work` | 両方 | 作業項目の一覧 | [board.md](board.md) |
| `POST /v1/tasks/{number}/work` | 両方 | 作業項目の追加 | [board.md](board.md) |
| `PATCH /v1/work/{id}` | 両方 | 作業項目の変更 | [board.md](board.md) |
| `DELETE /v1/work/{id}` | 両方 | 作業項目の削除 | [board.md](board.md) |
| `POST /v1/work/{id}/finish` | 両方 | 済ませた手作業 | [board.md](board.md) |
| `GET /v1/tasks/{n}/link-notices` | 両方 | リンクの知らせ | [integrations.md](integrations.md) |

### セッションの紐づけと hook

| 口 | token | 説明 | 詳細 |
|---|---|---|---|
| `POST /v1/sessions/link` | 両方 | セッションをタスクに紐づける | この文書 |
| `DELETE /v1/tasks/{number}/sessions/{session_id}` | 両方 | 紐づけを外す | この文書 |
| `GET /v1/tasks/{number}/sessions/history` | 両方 | 紐づいたセッションの会話の題・最後の指示・ブランチ | — |
| `POST /v1/tasks/{number}/sessions/resume` | 両方 | セッションの再開 | [conversations.md](conversations.md) |
| `POST /v1/sessions/account` | 両方 | アカウントの切り替え | [integrations.md](integrations.md) |
| `POST /v1/hooks/stop` | daemon | Stop hook | [board.md](board.md)・[integrations.md](integrations.md) |
| `POST /v1/hooks/prompt` | daemon | UserPromptSubmit hook | [integrations.md](integrations.md) |

### 会話

| 口 | token | 説明 | 詳細 |
|---|---|---|---|
| `POST /v1/conversations` | 両方 | 会話を起こす（`ConversationStartRequest`） | [conversations.md](conversations.md) |
| `GET /v1/conversations` | 両方 | 会話の一覧 | [conversations.md](conversations.md) |
| `POST /v1/conversations/prewarm` | 両方 | 事前起動 | [conversations.md](conversations.md) |
| `GET /v1/conversations/search?q=&limit=` | 両方 | 全文検索 | [conversations.md](conversations.md) |
| `POST /v1/conversations/search/rebuild` | daemon | 索引の再作成 | [conversations.md](conversations.md) |
| `POST /v1/conversations/refresh` | daemon | 指示の反映（`ConversationRefreshRequest`） | [conversations.md](conversations.md) |
| `GET /v1/conversations/{id}` | 両方 | 会話の様子 | [conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/messages` | 両方 | 発言を送る | この文書・[conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/attachments` | 両方 | 画像の添付（5MB まで） | この文書 |
| `POST /v1/conversations/{id}/files?name=<名前>` | 両方 | 画像でないファイルの添付（50MB まで） | この文書 |
| `POST /v1/conversations/{id}/answers` | 両方 | 問いへの回答 | この文書・[conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/control` | 両方 | 制御 | この文書・[conversations.md](conversations.md) |
| `GET /v1/conversations/{id}/commands` | 両方 | `/` の候補 | [conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/fork` | 両方 | フォーク | [conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/handover` | 両方 | 知らせの引き継ぎ | [conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/rewind` | 両方 | 巻き戻し | [conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/rewind/undo` | 両方 | 巻き戻しの取り消し | [conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/rewind/redo` | 両方 | 巻き戻しの再適用 | [conversations.md](conversations.md) |
| `GET /v1/conversations/{id}/diff?scope=` | 両方 | 差分 | [conversations.md](conversations.md) |
| `GET /v1/conversations/{id}/diff/file?path=&scope=` | 両方 | ファイルの差分 | [conversations.md](conversations.md) |
| `GET /v1/conversations/{id}/workfiles?q=&limit=` | 両方 | `@` の候補 | [conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/shell` | 両方 | 会話のシェルを開く | [conversations.md](conversations.md) |
| `DELETE /v1/conversations/{id}/shell` | 両方 | 会話のシェルを閉じる | [conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/runs` | 両方 | コードブロックの Run | [conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/runs/reset` | 両方 | シェルの再起動 | [conversations.md](conversations.md) |
| `GET /v1/conversations/{id}/runs/{run}` | 両方 | Run の取得 | [conversations.md](conversations.md) |
| `DELETE /v1/conversations/{id}/runs/{run}` | 両方 | Run の取り消し | [conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/stop` | 両方 | 止める | [conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/close` | 両方 | 終了する | [conversations.md](conversations.md) |
| `POST /v1/conversations/{id}/resume` | 両方 | 再開する | [conversations.md](conversations.md) |
| `DELETE /v1/conversations/{id}` | 両方 | 記録の削除 | [conversations.md](conversations.md) |
| `GET /v1/conversations/{id}/history` | 両方 | 履歴 | [conversations.md](conversations.md) |
| `GET /v1/conversations/{id}/files/{tool_id}?at=&path=&part=` | 両方 | 発言のファイルの札の中身 | [conversations.md](conversations.md) |
| `GET /v1/conversations/{id}/images/{line_id}/{index}?at=` | 両方 | 人の発言に添えた画像 | [conversations.md](conversations.md) |
| `GET /v1/conversations/{id}/events?after=` | daemon | 会話の出来事（WebSocket） | この文書・[conversations.md](conversations.md) |
| `GET /v1/terminal/{pane_id}?cols=&rows=` | 両方 | 会話のシェルの端末（WebSocket） | [conversations.md](conversations.md) |
| `GET /v1/claude` | 両方 | このマシンの Claude Code（`ClaudeMachineInfo`） | [conversations.md](conversations.md) |

### 文書・質問・レビュー・部品

| 口 | token | 説明 | 詳細 |
|---|---|---|---|
| `GET /v1/tasks/{n}/docs` | 両方 | 文書の一覧 | [board.md](board.md) |
| `POST /v1/tasks/{n}/docs` | 両方 | 文書の publish | [board.md](board.md) |
| `GET /v1/docs/{id}` | 両方 | 文書 | [board.md](board.md) |
| `PATCH /v1/docs/{id}` | 両方 | 畳む・戻す（`{hidden}`） | [board.md](board.md) |
| `DELETE /v1/docs/{id}` | 両方 | 文書の削除 | [board.md](board.md) |
| `POST /v1/docs/{id}/asks` | 両方 | 質問だけ付ける | [board.md](board.md) |
| `POST /v1/docs/{id}/submit` | 両方 | 回答と承認の送信 | [board.md](board.md) |
| `POST /v1/docs/{id}/runs` | 両方 | 文書のコードブロックを lead の会話のシェルで動かす | — |
| `POST /v1/docs/{id}/drafts/{draft}/close` | 両方 | 文面を閉じる（`?reason=` は質問の取り下げと同じ） | [board.md](board.md) |
| `GET /v1/docs/{id}/revisions` | 両方 | 版の一覧 | [board.md](board.md) |
| `GET /v1/docs/{id}/content?rev=` | 両方 | 版の本文 | [board.md](board.md) |
| `GET /v1/docs/{id}/source` | daemon | 元のファイルのパス | [board.md](board.md) |
| `GET /v1/docs/{id}/comments` | 両方 | コメントの一覧 | [board.md](board.md) |
| `POST /v1/docs/{id}/comments` | 両方 | コメントの追加 | [board.md](board.md) |
| `PATCH /v1/comments/{id}` | 両方 | コメントの変更 | [board.md](board.md) |
| `DELETE /v1/comments/{id}` | 両方 | コメントの削除 | [board.md](board.md) |
| `POST /v1/comments/{id}/reply` | 両方 | 返信 | [board.md](board.md) |
| `POST /v1/comments/{id}/resolve` | 両方 | 解決 | [board.md](board.md) |
| `POST /v1/comments/{id}/reopen` | 両方 | 解決の取り消し | [board.md](board.md) |
| `GET /v1/tasks/{n}/review` | 両方 | レビューの下書き | [board.md](board.md) |
| `PATCH /v1/tasks/{n}/review` | 両方 | レビューの総括 | [board.md](board.md) |
| `POST /v1/tasks/{n}/review/submit` | 両方 | レビューを送る | [board.md](board.md) |
| `POST /v1/tasks/{n}/review-request` | 両方 | レビュー依頼 | [board.md](board.md) |
| `DELETE /v1/tasks/{n}/review-request` | 両方 | レビュー依頼を閉じる（`?reason=` は質問の取り下げと同じ） | [board.md](board.md) |
| `GET /v1/tasks/{n}/asks` | 両方 | 質問の一覧 | [board.md](board.md) |
| `POST /v1/asks/{id}/answer` | 両方 | 質問への回答 | [board.md](board.md) |
| `POST /v1/asks/{id}/cancel` | 両方 | 質問の取り下げ（`?reason=` で閉じた理由を会話に知らせる） | [board.md](board.md) |
| `POST /v1/asks/{id}/explain` | 両方 | 問いを開いたまま会話に説明を求める | [board.md](board.md) |
| `POST /v1/feedback/claim` | daemon | 未受領の束の claim | [board.md](board.md) |
| `POST /v1/feedback/ack` | daemon | 未受領の束の ack | [board.md](board.md) |
| `POST /v1/tasks/{n}/feedback/take` | daemon | 未受領の束を取る | [board.md](board.md) |
| `GET /v1/tasks/{n}/panel` | 両方 | 部品と導いた値（`{panel, resolved}`） | [board.md](board.md) |
| `PUT /v1/tasks/{n}/panel` | 両方 | 部品の置き換え（`panel_set`） | [board.md](board.md) |
| `POST /v1/tasks/{n}/panel/parts` | 両方 | 部品の追加・置き換え（`panel_update`） | [board.md](board.md) |
| `POST /v1/tasks/{n}/panel/parts/{id}/approve` | 両方 | 送る文面の承認 | [board.md](board.md) |
| `POST /v1/tasks/{n}/panel/parts/{id}/close` | 両方 | 送る文面を閉じる（`?reason=` は質問の取り下げと同じ） | [board.md](board.md) |

### 受信箱・作業ディレクトリ・worktree・コマンド

| 口 | token | 説明 | 詳細 |
|---|---|---|---|
| `GET /v1/inbox/dismissals` | 両方 | 非表示と既読の記録 | [board.md](board.md) |
| `POST /v1/inbox/dismiss` | 両方 | 非表示・既読にする | [board.md](board.md) |
| `POST /v1/inbox/restore` | 両方 | 戻す | [board.md](board.md) |
| `GET /v1/workdirs` | 両方 | 作業ディレクトリの候補 | [board.md](board.md) |
| `POST /v1/workdirs/bookmarks` | 両方 | ブックマークの追加 | [board.md](board.md) |
| `DELETE /v1/workdirs/bookmarks/{id}` | 両方 | ブックマークの削除 | [board.md](board.md) |
| `GET /v1/workdirs/complete?prefix=` | 両方 | パスの続き | [board.md](board.md) |
| `GET /v1/worktrees` | 両方 | 使っていない worktree | [board.md](board.md) |
| `POST /v1/worktrees/remove` | 両方 | worktree の削除 | [board.md](board.md) |
| `POST /v1/update/check` | 両方 | Taskboard の最新の版の確認（手元のビルドは 503） | [update.md](update.md) |
| `POST /v1/update/install` | 両方 | 最新の版への入れ替えの開始（すぐ戻る。手元のビルドは 503） | [update.md](update.md) |
| `GET /v1/commands?cwd=` | 両方 | `/` の候補の一覧 | [board.md](board.md) |

### 自動実行とマシンの設定

| 口 | token | 説明 | 詳細 |
|---|---|---|---|
| `GET /v1/schedules` | 両方 | 定期起動の一覧 | [automation.md](automation.md) |
| `POST /v1/schedules` | 両方 | 定期起動の作成 | [automation.md](automation.md) |
| `PATCH /v1/schedules/{id}` | 両方 | 定期起動の変更 | [automation.md](automation.md) |
| `DELETE /v1/schedules/{id}` | 両方 | 定期起動の削除 | [automation.md](automation.md) |
| `GET /v1/schedules/{id}/runs` | 両方 | 回の一覧 | [automation.md](automation.md) |
| `POST /v1/schedules/{id}/run` | 両方 | 今すぐ回す | [automation.md](automation.md) |
| `GET /v1/wakes` | 両方 | 予定の一覧 | [automation.md](automation.md) |
| `POST /v1/wakes` | 両方 | 予定の作成（`WakeCreateRequest`） | [automation.md](automation.md) |
| `POST /v1/wakes/{id}/cancel` | 両方 | 予定の取り消し | [automation.md](automation.md) |
| `GET /v1/watches` | 両方 | 見張りの一覧 | [automation.md](automation.md) |
| `POST /v1/watches` | 条件 | 見張りの作成 | [automation.md](automation.md) |
| `POST /v1/watches/{id}/cancel` | 両方 | 見張りの取り消し | [automation.md](automation.md) |
| `GET /v1/orchestrator` | 両方 | オーケストレーターの様子 | [automation.md](automation.md) |
| `POST /v1/orchestrator/start` | 両方 | オーケストレーターを起こす | [automation.md](automation.md) |
| `POST /v1/orchestrator/restart` | 両方 | 破棄して起こし直す | [automation.md](automation.md) |
| `POST /v1/orchestrator/prompt` | 両方 | オーケストレーターに送る | [automation.md](automation.md) |
| `GET /v1/settings` | 両方 | マシンの設定 | [automation.md](automation.md) |
| `PATCH /v1/settings` | 両方 | マシンの設定の変更 | [automation.md](automation.md) |

### 連携

| 口 | token | 説明 | 詳細 |
|---|---|---|---|
| `GET /v1/prs` | 両方 | PR 一覧 | [integrations.md](integrations.md) |
| `POST /v1/prs/refresh` | 両方 | PR 一覧の取り直し | [integrations.md](integrations.md) |
| `GET /v1/prs/detail?url=` | 両方 | PR の中身 | [integrations.md](integrations.md) |
| `GET /v1/boards/{id}/slack` | 両方 | 案件の Slack 連携（`BoardSlack`） | [integrations.md](integrations.md) |
| `PUT /v1/boards/{id}/slack` | 両方 | Slack 連携の設定（`BoardSlackUpdate`） | [integrations.md](integrations.md) |
| `DELETE /v1/boards/{id}/slack` | 両方 | Slack 連携を外す | [integrations.md](integrations.md) |
| `GET /v1/boards/{id}/slack/channels` | 両方 | bot が入っているチャンネル | [integrations.md](integrations.md) |
| `GET /v1/slack/requests/{id}` | daemon | Slack の依頼（`SlackRequestDetail`） | [integrations.md](integrations.md) |
| `POST /v1/slack/requests/{id}/reply` | daemon | 依頼のスレッドに返す | [integrations.md](integrations.md) |
| `POST /v1/devin/sessions` | 両方 | Devin のセッションの作成 | [integrations.md](integrations.md) |
| `GET /v1/devin/sessions/{id}` | 両方 | Devin のセッション | [integrations.md](integrations.md) |
| `POST /v1/devin/sessions/{id}/message` | 両方 | Devin へ送る | [integrations.md](integrations.md) |
| `POST /v1/dictation/polish` | 両方 | 音声入力の校正 | [integrations.md](integrations.md) |
| `POST /v1/dictation/prepare` | 両方 | 音声入力の校正の準備 | [integrations.md](integrations.md) |
| `GET /v1/codex` | 両方 | このマシンの codex（`CodexMachineInfo`） | [integrations.md](integrations.md) |
| `POST /v1/codex/connectors/refresh` | 両方 | コネクタの読み直し | [integrations.md](integrations.md) |
| `POST /v1/codex/connectors/login` | 両方 | コネクタの認証 | [integrations.md](integrations.md) |
| `POST /v1/codex/connectors/login/callback` | 両方 | 認証の戻り先 | [integrations.md](integrations.md) |
| `POST /v1/codex/connectors/login/cancel` | 両方 | 認証の取り消し | [integrations.md](integrations.md) |
| `POST /v1/codex/connectors/logout` | 両方 | コネクタのログアウト | [integrations.md](integrations.md) |
| `GET /v1/usage` | 両方 | 利用枠 | [integrations.md](integrations.md) |
| `POST /v1/usage/claude` | daemon | Claude の利用枠の報告 | [integrations.md](integrations.md) |
| `POST /v1/usage/claude/accounts` | 両方 | アカウントごとの利用枠 | [integrations.md](integrations.md) |
| `GET /v1/usage/history?from=&to=&bucket=` | 両方 | 利用状況の記録 | [integrations.md](integrations.md) |

### 端末

| 口 | token | 説明 | 詳細 |
|---|---|---|---|
| `POST /v1/pairings` | 条件 | ペアリングのコードを発行する | [integrations.md](integrations.md) |
| `POST /v1/pair` | なし | コードで端末の token を受け取る | [integrations.md](integrations.md) |
| `GET /v1/devices` | 両方 | 端末の一覧 | [integrations.md](integrations.md) |
| `DELETE /v1/devices/{id}` | 条件 | 端末を止める | [integrations.md](integrations.md) |
| `GET /v1/relay/attach` | 条件 | 外から届かない Mac が中継の接続を張る（WebSocket） | [integrations.md](integrations.md) |
| `* /relay/{端末の id}/...` | なし | その Mac の daemon へ要求を転送する（HTTP と WebSocket） | [integrations.md](integrations.md) |
| `GET /v1/tunnel/ssh` | 条件 | この Mac の SSH（`127.0.0.1:22`）につなぐ（WebSocket） | [integrations.md](integrations.md) |
| `PUT /v1/devices/current/push` | 端末 | APNs の登録 | [integrations.md](integrations.md) |
| `DELETE /v1/devices/current/push` | 端末 | APNs の登録を外す | — |
| `POST /v1/push/test` | daemon | 登録のある全端末にテストの通知を送る | — |
| `POST /v1/devices/current/diagnostics` | 端末 | アプリの止まりの記録 | [integrations.md](integrations.md) |
| `GET /v1/clients/prefs` | 両方 | 端末の設定の写し | [integrations.md](integrations.md) |
| `PUT /v1/clients/{id}/prefs` | 両方 | 端末の設定の報告（`ClientPrefsReport`） | [integrations.md](integrations.md) |

## 口の補足

表の「詳細」が「この文書」の口と、引数の細部をここに書く口。

### セッションの紐づけ

- `POST /v1/sessions/link` は、hook・MCP と、アプリの［セッションを紐づける…］が使う。`taskNumber` を入れるとそのタスクに紐づける
- `DELETE /v1/tasks/{number}/sessions/{session_id}` は、紐づけを外して、外した後のタスクを返す
  - セッションは止めない。無い紐づけは 404
  - そのタスクの host の会話の Claude の会話 ID なら、`/clear` の前の ID でも会話ごと外す（会話の `taskNumber` と全部の ID の行）。会話の様子を配り直す

### 発言を送る（`POST /v1/conversations/{id}/messages`）

- 本文は `{text, attachments, files, clientMessageID, later?}`
- 同じ `clientMessageID` は 2 回入れない。生成中なら次に回る
- `later: true` はアプリの ⌘↩ で、true のときだけ載せる
  - Claude では user の行に `priority: "later"` を付け、tool の区切りで今のターンに取り込ませず、今のターンが自分の result で終わってから新しいターンとして始めさせる
  - 途中送りの裏回しもしない
  - codex は生成中の発言をもともと待ち行列に入れるので、engine の表（`ConversationOperation.sendLater`）で持たず、アプリは普通に送る
- `files` は画像でない添付で、daemon のマシンの絶対パスを 20 個まで
  - 無いファイルと相対パスは 404 `attachment_missing` で断る
  - Kit の `MentionedFiles` の形で本文の頭に書く
  - Claude は Claude Desktop と同じ `<uploaded_files><file><file_path>…</file_path></file></uploaded_files>`
  - codex は Codex Desktop と同じ `# Files mentioned by the user:` と `## My request:`
  - ファイルは送らず、agent が自分のツールで読む

### 添付

- `POST /v1/conversations/{id}/attachments` は画像のバイト列を受ける。5MB まで
- `POST /v1/conversations/{id}/files?name=<名前>` は画像でないファイルのバイト列を受ける。50MB まで
  - support ディレクトリの `attachments/files/<UUID>/<名前>` に置き、`{id, path}` を返す。名前はディレクトリの部分と頭の . を外す
  - 別のマシン・iPhone から添付するときに使う。同じ Mac のアプリは、選んだファイルのパスをそのまま `files` に載せる
  - 画像と同じく 7 日で削除する

### 回答（`POST /v1/conversations/{id}/answers`）

- 質問は `answers`、権限の確認と計画は `allow`・`message`
- 許可には［常に許可］の候補を `suggestion_id` で添えられる
- 選択肢に無い label と、単一選択の問いに 2 つ以上の回答は 400
- MCP の `session_answer` も、同じ Kit の `AskQuestion.mismatch` で送る前に断る

### 制御（`POST /v1/conversations/{id}/control`）

操作の一覧。各操作の動きは [conversations.md](conversations.md) にある。

- `interrupt`・`set_model`・`set_effort`・`set_notify_parent`・`set_permission_mode`
- `mcp_status`・`mcp_reconnect`・`mcp_toggle`・`mcp_authenticate`・`mcp_oauth_callback`・`mcp_clear_auth`
- `context_usage`・`context_breakdown`・`usage`
- `rename`・`defer_questions`・`cancel_limit_resume`・`send_now`・`export_conversation`
- `list_background_tasks`・`task_output`・`stop_task`
- `permission_rules`・`hooks`・`memory`・`skills`・`side_question`・`add_directory`・`set_cwd`

### 会話の出来事（`GET /v1/conversations/{id}/events?after=`）

- WebSocket。daemon の token だけで、端末の token は 4401 で閉じる
- 送る出来事は `conversation`・`delta`・`messages`・`accepted`・`turn`・`gap`・`notice`・`commands`・`run`・`reset`
- サブエージェントの発言は外して送る（上の「会話の購読」）

### CLI の実測

- `later: true` の動き（priority の扱い）は Claude Code 2.1.310 で実測した

## エラー

- エラーは HTTP の状態と code（例: 409 `conversation_busy`）で返し、code によって params に値を添える（例: 409 `default_column_locked` の `change`、409 `conversation_limit` の `limit`）
- 認証のエラーは上の「認証」の形
- code が出る節
  - [conversations.md](conversations.md)
    - 会話の状態: `conversation_busy`・`conversation_changed`・`conversation_limit`・`conversation_not_sent`・`conversation_running`・`conversation_stopped`
    - 問い・Run・セッション: `question_pending`・`run_limit`・`session_running`・`session_command_failed`
    - 起動と CLI: `engine_unsupported`・`invalid_request`・`claude_unverified`・`codex_unverified`・`orchestrator_resident`
    - 添付: `attachment_missing`
  - [automation.md](automation.md): `orchestrator_missing`・`orchestrator_running`
  - [board.md](board.md): `default_column_locked`
