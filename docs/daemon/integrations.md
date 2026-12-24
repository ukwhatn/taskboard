# 連携

daemon は、ボードの外のものに繋いで、タスクと会話に状態を運ぶ。
繋ぐ先は、GitHub（`gh` で PR・issue・CI を取る）、Slack（依頼を受けて会話に渡す）、Jira と Devin（リンクの状態を取る）、Claude Code のアカウント（会話ごとに使い分ける）、
Claude Code と codex の CLI の設定（hook・MCP・statusline）、APNs（iPhone・iPad への通知）、ほかの端末のアプリ（ペアリングと設定の写し）である。
Jira・Devin・APNs は、設定のファイルか鍵が無ければ何もしない。Claude Code のアカウントの設定が無ければ、会話はマシンのログインで起きる。設定のファイルの置き場は [保存](storage.md) に書く。

## GitHub

daemon は `gh` で PR と issue を取り、タスクの列を進め、タスクの lead に動きを知らせる。lead のセッションは、自分で gh を回して見張らなくてよい。

### gh のアカウント

- `gh` のアカウントは `~/Library/Application Support/taskboard/github-accounts.json` で決める
  - 中身は `"host/owner"` か `"host"` から `gh auth` のアカウント名への対応表
  - `import taskherd` が、taskherd の config の `[github.accounts]` から書く
  - 手で修正してよく、daemon は巡回ごとに読み直す
- token は `gh auth token --user` で取り、子プロセスの環境変数だけに渡す
- 自分の login は、gh が実際に名乗るアカウント（`GitHubCLI.identity`）
  - 対応表のアカウントの token が取れれば、そのアカウント
  - 取れないか対応表に無ければ、`gh auth status --json hosts` でその host の active なアカウント。active は 10 分覚える
  - 取得できない回は、前の様子と比べない

### PR の状態への追随

daemon は、終端列以外の全タスクのリンクの PR を `gh pr view` で見て、列を進める。間隔は下の「リンクの知らせ」の取り方と同じ。

- open で draft でなければ `review` へ進める
- merged だけなら、案件の「マージしたら」の列（`Board.mergeTarget`）へ進める
  - 既定は `deploying`。`done` も選べる（`PATCH /v1/boards/{id} {"mergeTarget"}`）
  - `deploying` を削除した案件では `done`
- 進めるのは前向きだけ
  - 常設 `standing` と、追加した列は動かさない
  - 進める先の列が案件に無ければ動かさない
- `review_req` の列のタスクは、紐づく PR が全部取れていて、どれも merged か closed のときだけ `done` へ進める
  - 1 本でも open か、取れていなければ動かさない

取った状態（open / merged / closed・draft・CI の rollup・reviewDecision）は、リンクの状態としてアプリに配る。

- `GET /v1/state` の `links` と `links.updated` で配り、カードのチップと待ち理由に使う
- 配った一覧は migration v47 の `linkStatusCache` に残し、起動のときに戻す
  - メモリだけだと、再起動の後に取り直すまで状態が空になり、マージ済みのリンクを見出しで折りたためないため
  - マージ済み・クローズは 30 分ごとにしか取り直さない

### リンクの知らせ

タスクにリンクした GitHub の PR・issue に動きがあったら、そのタスクの lead に人の発言として知らせる。

#### 取り方

取るのは `GitHubSync` で、同じ URL は 1 回だけ取る。

- 間隔
  - open の PR と issue は、セッションを結んだタスクのリンクなら 60 秒、ほかは 180 秒ごと
  - マージ・クローズしたものは 30 分ごと
  - Stop hook の `syncNow` は間隔を待たない
- PR は次のコマンドで取る

  ```sh
  gh pr view --json state,isDraft,statusCheckRollup,reviewDecision,headRefOid,mergedBy,mergeable,reviews,comments
  ```

- open の PR は、行のコメントを REST の `gh api repos/{o}/{r}/pulls/{n}/comments` で追加する
  - 新しい順に 100 件、前に取った時刻の 10 分前から取る
  - `gh pr view` の `comments` は会話のコメントだけのため
- issue は `gh issue view --json state,stateReason,comments` で取る
- rate limit の待ちは、下の「GitHub の rate limit」

#### 比べ方

前の様子と比べて、知らせを作る（Kit の `LinkSnapshot`・`LinkNotice.diff`）。

- 前の様子は、リンク 1 本（`taskLink.id`）ごとに `taskLinkSnapshot` に持つ（migration v21）
  - リンクを外すと消える
  - 結び直したら、初めて見たのと同じく元を記録するだけ
- PR で知らせる動き
  - マージ（誰が）・クローズ・開き直し・ready・draft に戻った
  - 新しいコミット（head の SHA）
  - CI: まとめた状態が終わりに移ったとき。同じ head の回し直しも、失敗 → 実行中 → 成功で 2 回
  - レビュー: 承認・修正の依頼・本文のあるコメント
  - 会話のコメント、行のコメントと返信
  - conflict: `CONFLICTING` に移ったら出た、`MERGEABLE` に移ったら消えた。`UNKNOWN` は前の値を持ち越す
- issue で知らせる動きは、クローズ（理由）・開き直し・コメント
- 自分のレビューとコメントは除く（大文字小文字を区別しない）
- 自分の login を取得できない回と、行のコメントを取れない回は、前の様子のまま比べない

書き込みは、知らせの取りこぼしと重なりを防ぐ形にしてある。

- 取得は transaction の外で行う
- 次の 3 つを 1 つの書き込みで行う
  - 前の様子を読む
  - 知らせを `taskLinkNotice` に追加する
  - 新しい様子を書く（時刻は、その URL を取り始めた時刻）
- 取っている間に同じ URL を後から取り始めていたら、遅れて返った古い結果は捨てる
  - 巡回と Stop hook が重なったときに起きる
- 届けた知らせは 7 日で削除する（届け役の 60 秒ごとの見直し）。届けていない知らせは削除しない

#### 届け先

知らせを届ける lead は `TaskDeliveryTarget` が選ぶ。

- タスクに結ばれた host の会話（`conversation.taskNumber`。止まっていてもよい）から選ぶ
  - 定期起動の回の会話（`purpose` が `schedule`）は除く。回の会話が lead になると、タスク宛ての依頼・回答・リンクの知らせが、終了した回の会話を起こして届くため
  - 起こした側が分かるもの（委譲先。Kit の `MachineState.isDelegate`）は除く
  - 残りのうち、最後に結んだもの
  - 全部が委譲先なら、全部から選ぶ
  - 終了していない会話があれば、終了した会話は選ばない。終了した会話のほうが後に結ばれていると、動いている lead を差し置いて終了した会話を起こして届くため
- 会話の結んだ時刻は、その会話の Claude の会話 ID の紐づけの記録のうち最後のもの
  - 会話 ID には `/clear` の前のものを含む
  - 記録が無ければ、会話を作った時刻
- 会話が無ければ、Kit の `MachineState.stoppedSessions` のうち最後に結んだ Claude の TUI
  - 会話の `/clear` の前の ID は除く
- それも無ければ（定期起動の回だけを結ぶタスク）、最後に結んだ定期起動の回の会話
- MCP の `task_get` の会話・セッション・止まったセッションと、`session_resume` の既定も、同じ Kit の見分けを使う

#### 届け方

届けるのは `LinkNotices` で、lead の会話が入力待ちのときだけ送る。

- 見直すのは、知らせを追加した直後・会話が入力待ちに入ったとき・60 秒ごと
- 溜まった分は 1 通にまとめる
  - 同じリンクの状態の移りは、新しい方だけ載せる
  - 載せるのは新しい 20 件まで。残りは件数だけ書き、全部を届けた扱いにする
- 止まった会話は、対応が必要な知らせを含むときだけ起こす
  - 対応が必要な知らせは、CI が落ちた・レビュー・コメント・conflict が出た・マージ・クローズ
  - 人が停止した会話は起こさず、人が戻すまで残す
  - 止まった TUI は同じときだけ会話で戻す（5 分は戻し直さない）
- 対応が不要な知らせは、次に動いたときに渡す

届けるものごとに、起こすか・戻すかを `DeliveryKind` の 1 つの表で決める。

- 回答・レビューは、止まった会話を起こし、止まった TUI も会話で戻す（taskboard の外で動いているセッションは戻さず、hook に任せる。[board.md](board.md)「届け先」）
- 委譲先の知らせは、人が停止した会話を起こさず、止まった TUI を戻さない
- 利用枠の後の続きは起こす
- 戻すのは `ConversationService.resumeStoppedLead`（Claude の会話 ID ごとに 5 分に 1 回）

会話に入れるときは、同じ会話に届くほかの知らせ（委譲先の知らせ・監視・予定）とまとめる（[conversations.md](conversations.md)「知らせをまとめる」）。既定ではリンクの知らせは最初の知らせから 180 秒待って入る。

lead への振り分け、会話・止まった TUI への入れ方、uuid と取り消された回数は `NoticeDelivery` にある。見張り（`WatchNotices`）と起こす予定（`WakeService`）も同じものを使う（[自動実行](automation.md)）。

#### 届ける文

- 文に GitHub の本文は載せない
  - 代わりに `- 本文: 載せていない（外部の人が書いた文のため）。URL を開いて読む` を置く
  - 「動き:」の下には、種類・作者・URL と、落ちたチェックの名前（1 行・80 字）だけを載せる
- 印の次の行は `[taskboard 通知] タスク #<番号> のリンク先の PR・issue に動きがあった`
- 本文より前に `- 送り主: taskboard の自動の通知。人の発言でも承認でもない` を置く
- 省いた分は `- 省いた動き: N 件`
- 印の形は [会話](conversations.md) に書く

#### 届ける回数

- 届けるのは少なくとも 1 回
- 会話へは、知らせの id と送り直しの回数から決めた uuid で送る
  - 届けてから記録するまでに daemon が落ちて送り直しても、会話が前に受けていれば 2 回は入らない

#### 読む口

- `GET /v1/tasks/{n}/link-notices` は `{undelivered, notices}` を返す
  - 届けていない数と、届けたものを含む新しい 20 件
- state には載せない。変わるたびに `task.updated` を配らないため
- MCP の `task_get`・`work_list` は、GitHub のリンクのあるタスクで、届けていない数を 1 行出す

### PR 一覧

daemon は、このマシンの gh にログインしている全アカウントの PR を集め、アプリの PR の一覧に表示する。

#### 取り方

- 対象は `gh auth status --json hosts` で state が success のアカウント
- 5 分ごとに、GraphQL の search を 3 本取る（いずれも open・archived 除外）
  - `review-requested:@me`
  - `reviewed-by:@me -author:@me`
  - `author:@me`
- 4 区分にまとめる
  - レビュー依頼・未レビュー
  - レビュー済み・未マージ
  - 自分の Draft
  - 自分の Ready
- CI の状態は、リンクと同じ規則（下の「CI の状態」）で contexts から組む

#### 取り直し

- レビューを頼まれている PR をリンクしたタスクの会話が、ターンを終えたとき・終了したときは、待たずに取り直す
  - 5 秒後と 30 秒後に全アカウントを取る（`PullRequestSync.conversationSettled`）
  - レビューを提出した後の依頼が、受信箱の対応待ちに残らないようにするため
  - GitHub の検索は提出したレビューをすぐには反映しないので、2 回取る
- 取得の途中に来た取り直しの要求は捨てず、今の取得が終わった後にもう 1 回取る
  - アカウントの確認だけで 10 秒ほどかかる
- rate limit の待ちの間は、手動の更新でも取らない
  - 当たった後の取り直しは 5 分より早めない（下の「GitHub の rate limit」）

#### 残し方とお知らせ

- 最後に取れた一覧は SQLite の `prCache` にアカウント単位で残し、起動の直後から配る
- 前回との差を、24 時間お知らせにする（メモリだけ）
  - 自分の PR の CI の失敗・成功と、approve / changes requested
  - 判定の無い repo の新しいレビュー
  - 新しいレビュー依頼

#### アプリの表示

- 一覧は GitHub のアカウントごとに分ける。アカウントが 1 つなら見出しを表示しない
- 同じアカウントの同じ PR を複数の Mac が取っていたら、1 行にまとめる
  - `updatedAt` の新しい方を使う
  - 鍵は host・アカウント・URL（`Fleet.mergePullRequests`）
- 違うアカウントの同じ PR は、それぞれのアカウントの区分に表示する
- 取得の失敗はアカウントごとに失敗したマシンを、最後の取得はいちばん新しい時刻を表示する
- PR の中身は、その PR を取ったマシンのうち、接続しているものに頼む

#### API と token

- `GET /v1/prs`
- `POST /v1/prs/refresh`
- `GET /v1/prs/detail?url=`: PR の中身。60 秒キャッシュする
  - PR でない URL は 404、gh の失敗は 502
- events に `prs.updated`
- gh の token は `gh auth token --user` で取ってメモリにだけ持つ
  - 子プロセスには環境変数（`GH_TOKEN` / `GH_ENTERPRISE_TOKEN`）で渡す
  - gh の失敗の文面は、token を `<token>` に伏せてから状態とログに出力する

### GitHub の rate limit

rate limit の待ちは、PR 一覧とリンクの取得で共有する。

- 待ちは、gh が名乗るアカウント（host + login）ごとに 1 つ
  - `GitHubCLI` がメモリにだけ持つ
  - どちらで当たっても、明けるまでどちらも取らない
- 初めは 2 分で、当たるたびに倍にする（1 時間まで）
- 待ちを解除するのは、取得が全部通ったとき
  - PR 一覧は、1 回の検索が全部通ったとき
  - リンクは、1 つの URL の取得が全部通ったとき

### CI の状態

CI の状態（`CheckRollup`）は、PR 一覧・PR の中身・リンクのどれも同じ規則で組む。

- 元にするのは head の contexts
  - PR 一覧と PR の中身は、GraphQL の `statusCheckRollup.contexts` を 100 件
  - リンクは `gh pr view` の `statusCheckRollup`
- 同じチェックは、最新の run だけを見る
  - CheckRun は workflow 名 + 名前、StatusContext は context で同じチェックとみなす
- 失敗が 1 つでもあれば FAILURE。次に ERROR・PENDING・EXPECTED、残りは SUCCESS
- GitHub の `statusCheckRollup.state` は使わない

#### 実測

- 公開 repo の open な PR 150 本で、`statusCheckRollup.state` が同じ値になることを確認した（2026-10-20）

## Slack からの依頼

Slack でメンションや DM で頼まれたことを、タスクの lead かオーケストレーターの会話に届ける（`SlackBridge`、migration v37 の `slackRequest`）。案件ごとに Slack アプリを 1 つ設定できる。

### 設定

- 設定と token は support ディレクトリの `slack/<案件の id>.json` に置く（`SlackSettingsStore`）
  - ディレクトリは 0700、ファイルは 0600
  - Keychain に置かないのは、APNs の鍵と同じく、launchd の daemon と ssh の CLI の両方から読むため
- 1 つのアプリは、1 台の Mac だけに設定する
  - Slack は 10 本までの接続に知らせを振り分けるので、2 台でつなぐと届く Mac が決まらないため
- bot の scope と app-level token の scope は、下の「scope」。manifest は getting-started.md

### 設定の API

- `GET /v1/boards/{id}/slack`（`BoardSlack`）は token を返さない
  - 返すのは、ワークスペース・bot の名前・受け付ける人・チャンネルの対応表・接続の様子
- `PUT`（`BoardSlackUpdate`）で保存する
  - token は `xoxb-`・`xapp-` の形を確認する
  - 入れ替えるときは、`auth.test` と `apps.connections.open` で通ることを確認してから保存する
  - 省いた token は前のまま
  - 人の名前とチャンネルの名前は、保存のときに `users.info`・`conversations.info` で取る
  - 対応表のタスクが無ければ断る
- 対応表のタスクは、ほかの案件のものでもよい
  - 会話を起こすときは、そのタスクの案件の起動の既定を使う
- `DELETE` は設定を削除して接続を切る。案件を削除したときも同じ
- `GET …/slack/channels` は bot が入っているチャンネルを返す（1,000 件まで）

### 接続

接続は Socket Mode で、案件ごとに 1 本持つ（`SlackSocket`）。

- envelope は、中身を扱う前に受領を返す
- つなぎ直しの間
  - `disconnect` はすぐつなぎ直す
  - ほかの切断は、1 秒から倍にして 5 分までの間をおく
- 接続の URL を取る HTTP が Slack に届かなかったときは、間を延ばさずに 2 秒ごとに試す
  - Slack の呼び出しの上限を使わないため
  - 眠りから起きた直後は、経路が戻っても VPN が張り直されるまで 1 分ほど通らない
  - ログは届かなくなった最初の 1 回だけ出力する
- 回線が切れると、受け取りは何も来ないまま待ち続ける。そのため生きているかを見る（`SlackSocket.Liveness`）
  - つないでから 30 秒で hello が来なければ切る
  - hello の後は 20 秒ごとに ping を送り、10 秒で pong が無ければ切る

### 受ける発言

- 受けるのは `app_mention` と、bot への DM（`message.im`）
- bot の発言・編集・削除は読まない
- 受け付ける人（`allowedUsers`）の発言だけを、`event_id` で 1 回だけ記録して届ける
  - 記録は 30 日で削除する
- `app_home_opened` は Agents の画面の条件として購読するが、読まずに捨てる
- 停止のボタン（`agent_session_stopped`）は購読しない
  - 届け先のオーケストレーターや常設の lead はほかの仕事もしているので、停止するとその仕事も止まるため
  - 購読しないと、Slack は押せない表示にする

### 届け先

- 対応表にあるチャンネルなら、そのタスクの lead（`TaskDeliveryTarget.lead`）に届ける
  - 会話が無ければ、案件の起動の既定で起こす（`WakeService.launchPlan`）
  - 端末で止まっていれば届けない
- 対応表に無ければ、オーケストレーターに届ける
- スレッドの続きの依頼は、そのスレッドの最初の依頼と同じ届け先にする（`firstSlackRequest`）
- アプリとの DM の依頼は、依頼した人が横で開いていたチャンネルの対応表を使う
  - Slack が `message.im` に付ける `app_context.entities` の最初の `slack#/types/channel_id` を見る（アプリとの DM 自身は除く）
  - そのチャンネルの名前を、event に `taskboard_viewing_name` として記録する
  - `app_context_changed` を購読していないと、Slack は context を付けない
  - 受けた DM は、entity の type だけをログに残す
- 起動の直後は agent host を待ち、届けていない依頼を届け直す

### 会話に送る文

会話には人の発言として送る。

- 載せるもの
  - 印（`slack`）・送り主・場所・元の発言の URL・依頼の id
  - 受け方（文は `agent.notice.slack.intake`）: 届け先は受付の会話なので、返答だけで済む質問以外は、タスクを切って起動した会話に渡す
  - 転送とスレッドの有無
  - 「依頼:」の下に、メンションを外した本文
- 外から来た文のため、送らないもの
  - 転送されたメッセージ（attachment の `is_share`・`is_msg_unfurl`）
  - 本文の Slack のメッセージのリンク
  - スレッドの前の発言
- 発言の uuid は `event_id` から決める
  - 届けてから記録するまでに落ちても、2 回入らない

### 受け付けの表示

- 届けたら、返信のスレッドの agent session を `agents.sessions.setStatus` で `processing` にする
  - `initiator_user_id` は依頼した人
  - `title` は依頼の 1 行目を 60 字まで
- 通らなければ（Agents を有効にしていないアプリ）、元の発言に `eyes` のリアクションを付ける
- 届けられなければ、理由をスレッドに返す

### メッセージのショートカット

メッセージのショートカット（callback_id `taskboard_send_message`）で、任意のメッセージを会話に送れる。bot の入っていないチャンネルのメッセージも送れるようにするため。

- Socket Mode の `interactive` で届き、受領を返してから扱う
- 受け付ける人なら、確認の画面（`views.open`、callback_id `taskboard_send`）を開く
  - 送り先の選択肢は、オーケストレーターと、各案件の終わりの列でないタスク（案件ごとに 99 件まで）
  - 案件は、設定している案件を先に並べる
  - 既定は、そのチャンネルの対応表のタスク。無ければオーケストレーター
  - 画面には指示の欄（任意）もある
- 受け付けない人には、`response_url` で本人にだけ、メンバー ID を添えて断る
- 対象のメッセージは、画面を開いてから送信まで daemon のメモリに 50 件まで控える
  - daemon が落ちると消える。そのときの送信には、DM で送り直しを頼む
- 送信を受けたら、依頼した人への DM に受付の発言を置く
  - その DM を返信の先にして、`view:<view の id>` で記録し、同じように届ける
  - DM に送れなければ、元のメッセージのスレッドを返信の先にする
- 会話に送る本文は指示
  - 対象のメッセージは、`slack_get` の転送として読ませる
  - そのスレッドは、bot が入っているチャンネルなら前後の発言として読ませる

### 依頼を読む口と返信

次の 2 つは daemon の token だけで呼び出せる。

- `GET /v1/slack/requests/{id}`（`SlackRequestDetail`）
  - 転送とリンクの中身、スレッドの前の発言
  - DM の依頼なら、開いていたチャンネルの新しい発言 10 件（`viewing`）
  - `viewing` は読んだときの発言で、bot が入っていなければ `readable` が false
- `POST /v1/slack/requests/{id}/reply`（`SlackReplyRequest`）
  - 40,000 字まで。受けた依頼のスレッドにだけ送る
  - 送った後に `status` で session を切り替える: `done`→`active`、`working`→`processing`（1 時間で切れる時計も戻る）、`waiting`→`suspended`
  - 切り替えが通らなくても、返信は成功として返す
- token はログ・エラー文に出力しない

### scope

- bot: `app_mentions:read`・`commands`（ショートカット）・`assistant:write`（Agents）・`chat:write`・`reactions:write`
- bot（読み）: `im:history`・`channels:history`・`groups:history`・`channels:read`・`groups:read`・`users:read`
- app-level token: `connections:write`

## Jira

終端列以外のタスクの Jira リンクから、状態の名前と category を取得してリンクの状態に記録する。

- 設定は `~/Library/Application Support/taskboard/jira.json`

  ```json
  {"site": "<site>.atlassian.net", "email": "...", "tokenFile": "~/path/to/token"}
  ```

- daemon が 5 分ごとに REST v3 で取る
  - 対象のリンクは `/browse/<KEY>` か `selectedIssue=<KEY>`
- 401 は 30 分、429 は `Retry-After` だけあける
- ファイルが無ければ何もしない。置けば次の回から取る
- token はファイルからメモリに読むだけで、ログ・エラー文に出力しない

## Devin

タスクにリンクした Devin のセッションの様子を取り、カードに表示してリンクの知らせにする（`DevinSync`）。

### 設定

設定は `~/Library/Application Support/taskboard/devin.json` に置く。

```json
{"accounts": [{"name": "shop", "tokenFile": "~/path/.env.local", "tokenVariable": "DEVIN_API_KEY", "boards": ["Storefront"], "apiBase": "https://api.devin.ai"}]}
```

- アカウントは org ごとのトークン
- `tokenVariable` があれば、ファイルの `NAME=value` の行から読む
  - `export` つき・引用符つきの行も読む
  - 無ければ、ファイル全体がトークン
- `boards` は、そのアカウントを先に試す案件の id か名前
- `apiBase` は省ける
- devin.json が無ければ何もしない
- トークンはログ・エラー文に出力しない

### 取り方

- daemon が 60 秒ごとに、終端列以外のタスクの Devin のセッションのリンクを取る
  - リンクは `app.devin.ai` か `*.devinenterprise.com` の `/sessions/<id>`
  - リンクの種類は `other` のまま、`DevinSession.id(fromURL:)` で見分ける
  - v1 の API（`GET /v1/sessions/devin-<id>`）で取る
- 終わった・期限が切れたセッションは 10 分ごと
- 様子（`status_enum`・名前・PR）は、リンクの状態の `devin` に記録する
  - カードのチップに状態（実行中・応答待ち・終了・期限切れ）を表示する

### アカウントの選び方

セッションの URL は org を運ばないので、アカウントを順に試す。

- 試す順
  1. 前に通ったもの（リンクの前の様子に残すので、daemon を起動し直しても覚えている）
  2. タスクの案件を `boards` に書いたもの
  3. 残り
- 見つからない（404）・401 なら、次へ進む
- 401 を返したアカウントは 30 分使わない
- 429 は `Retry-After`（無ければ 5 分）あける

### 知らせ

- 前の様子（`taskLinkSnapshot` に `DevinSnapshot` の JSON）と比べて、リンクの知らせにする（`Store.recordDevinSnapshot`）
  - `devin_waiting`: 返答を待ち始めた（blocked になった、blocked のまま Devin がまた発言した）
  - `devin_pull_request`: PR を作成した
  - `devin_finished`: 終わった
  - `devin_expired`: 期限が切れた
  - どれも止まった会話を起こす
- 前の様子が無いリンクは、元を記録するだけ
- Devin の発言は知らせに載せない
  - 外から来た文が人の発言として入るため
  - lead は `devin_get` で読む
- 作成した PR は、Devin のセッションをリンクしたタスクにリンクする（`Store.linkIfUnlinked`）
  - そのため、PR の状態で列が進む
- Devin のセッションの URL は、見張り（`watch_create`）では選べない

### API

- `POST /v1/devin/sessions`（`DevinStartRequest`）でセッションを作る。応答は `DevinStarted`
  - 作るアカウントは `account` の名前
  - 無ければ、そのタスクの Devin のセッションで通った 1 つ → タスクの案件を `boards` に書いた 1 つ → アカウントが 1 つならそれ
  - 決められなければ 400
  - 1 つの案件に org の違う仕事が混ざるときは、タスクで初めて起動するときに `account` を渡す
  - `maxAcuLimit` は必須で、Devin に `idempotent: true` で作る
  - `taskNumber` のタスクにリンクして、元の様子を取る
- `GET /v1/devin/sessions/{id}`（`DevinSessionDetail`）: 新しい 20 件の発言。1 件 4,000 字まで
- `POST /v1/devin/sessions/{id}/message`: 止まったセッションには届かず、Devin の理由を `refused` に返す
- `{id}` は `devin-<id>`・`<id>`・URL のどれでもよい

## 音声入力の校正

アプリが端末の中の Whisper で文字にした文を、daemon が Claude Code で校正して返す。

- `POST /v1/dictation/polish`（`DictationPolishRequest`）。daemon の token と端末の token で呼び出せる
  - `text` は 4,000 字まで
  - `recent` は 12 件、1 件 600 字まで
  - `vocabulary` は 100 語まで
- 受けるのは、文と一緒に、会話のタスクの題と番号・最近の発言・会話に出た語
- 確認した版の Claude Code で `claude -p --model sonnet` を 1 回回して校正し、`{text}` を返す（`ClaudeDictationPolish`）
  - user の設定・hook・MCP・ツールを読ませず、会話を保存しない
  - 20 秒で打ち切る
  - 結果の行が届いたら、CLI が終わるのを待たずに返す（片付けに 1 秒ほどかかる）
  - 指示文は `Prompts/ja/dictation-polish.md`
- 文を待つ `claude -p` を 1 本だけ先に起こしておく（`DictationPolishPool`）
  - 起こすのは、アプリが聞き始めたとき（`POST /v1/dictation/prepare`。204。確かめた版が無ければ 409）と、起きている 1 本に文を渡した直後
  - 1 本に渡す文は 1 つだけにする（前の文を次の校正に混ぜない）
  - 120 秒使わなければ止める
  - 2.1.354 の実測で、起きているものに渡すと 1.1 秒ほど、起こしてから渡すと 2〜2.5 秒（前の、終わるのを待つ形では 3.2〜4.3 秒）
- 同時に回すのは 3 本まで。超えたら 503
- 失敗の返し方
  - 確認した版が無ければ 409 `claude_unverified`
  - 失敗・時間切れは 502
  - 校正した文の字数が元の半分から 2 倍に収まらなければ 502（指示に答えたとみなす）
- 音声は受けない
- 比べ方と数値は `scripts/voice-eval/README.md`

## Claude Code のアカウント

taskboard が起こす Claude Code（host の会話）を、案件や利用枠に応じて複数のアカウントで使い分ける（`ClaudeAccounts`）。`~/Library/Application Support/taskboard/claude-accounts.json` が無ければ、どのセッションもマシンのログインで起きる。

### 設定

```json
{"accounts": [{"name": "sub", "tokenFile": "~/Library/Application Support/taskboard/claude-accounts.env", "tokenVariable": "CLAUDE_ACCOUNT_1", "boards": ["Storefront"]}]}
```

- トークンは `claude setup-token` の 1 年有効のもの
- `tokenFile`・`tokenVariable` の読み方は Devin と同じ
- `name` は英数字・`-`・`_` の 64 字まで。`login` は使えない
- `boards` は、そのアカウントで起こす案件の id か名前
- 最上位の `default` に名前を書くと、割り当ての無い会話をそのアカウントで起こす

### 起こし方

- daemon が各アカウントの settings（`claude-accounts/<名前>.json`）を書く
  - ディレクトリは 0700、ファイルは 0600
  - 中身は `env` の `CLAUDE_CODE_OAUTH_TOKEN` と `TASKBOARD_CLAUDE_ACCOUNT`
- 会話には `--settings <そのパス>` で渡す
- 設定は起こすたびに読み直し、消えたアカウントの settings は削除する
- 引数は会話の引数（`extraArguments`）に残るので、再開は同じアカウントで起きる
- 止まった会話をどの経路で起こしても、CLI を起こす直前に下の決め方を通し直し、変われば引数を書き換える
  - 経路は、送る・答える・画面で開く・ネットワークの回復・`conversation resume`
  - 引数の無い、マシンのログインで起きていた会話も、`default` を追加すれば次に起こしたときからそのアカウントになる

### アカウントの決め方

起こすアカウントは `ClaudeAccounts.choose` が次の順で決める。

1. 頼まれたアカウント（`LaunchRequest.claudeAccount`・`ConversationStartRequest.account`・`SessionResumeRequest.account`）
   - `login` はマシンのログイン。知らない名前は断る
2. 引数のアカウント（再開）
3. タスクの案件を `boards` に書いたアカウント
4. 利用枠の閾値（`MachineSettings.usagePause`）を越えていないもののうち、1 週間の窓が早く戻るもの
   - 先に戻る枠の残りは、使わなければ捨てることになるため
   - 戻る時刻の分からないものは後ろ。並んだら `default`、ログイン、設定の順

マシンのログインで起きていた会話を戻すときは、次のように扱う。対象は、引数のアカウント・割り当て・既定のアカウントの無いマシンの会話。

- 閾値を越えるまでアカウントを替えない（替えるとプロンプトのキャッシュが効かないため）
- 越えていれば、越えていないもののうち早く戻るものに移す
- どれも越えていれば元のまま。枠を知らないアカウントは越えていないとみる

`default` があるときは、`login` を頼まれない限りマシンのログインを使わず、移し先にも含めない。

- ログインの期限が切れても会話が止まらないよう、全部のアカウントを `setup-token` の token にするときに使う
- `default` が読めないアカウントを指していれば無視する

### 上限と枠

- 上限で断られた `rate_limit_event` は、その窓を 100% の枠として報告する
  - この event には `unifiedWindows` が無く、`rateLimitType` と `resetsAt` だけが載る
- 上限で待っている会話は、30 秒ごとの見回りで同じ決め方を通す
  - 枠の残っている別のアカウントになれば、そのアカウントで同じ会話を起こし直し、すぐ続きを送る
- 枠は support ディレクトリの `claude-usage.json` に 30 秒ごとに書く
  - 起き直した daemon は、アカウントを読んだ直後に戻す（戻る時刻を過ぎた窓は捨てる）
  - 報告が届く前に、上限のアカウントを選ばないため
- 定期起動は、全部のアカウントが閾値を越えているときだけ飛ばす
- 枠の報告の流れ
  - statusline の hook が `TASKBOARD_CLAUDE_ACCOUNT` を `SessionContext.account` として報告する
  - この値は settings の `env` から hook の子に渡る。トークンは渡らない
  - 会話は引数からアカウントを読む
  - 枠は `UsageSnapshot.claudeAccounts` にアカウントごとに記録する（`claude` はマシンのログインの枠）

### アカウントの切り替え

- `POST /v1/sessions/account`（`SessionAccountRequest`）で、動いている会話のアカウントを替える
  - 会話を停止して引数を替え、次に送ったときに起こす
  - 応答は `SessionResumeResult`
- MCP は `session_start`・`session_resume` の `account` と、`session_account`

### CLI の実測

- `CLAUDE_CODE_OAUTH_TOKEN` のセッションは、claude.ai のコネクタを読まない
- `claude auth status` は、どのアカウントかを返さない

## Claude Code との接続

`install-hooks` が、Claude Code の hook と taskboard の CLI を繋ぐ。

- `~/.local/bin/taskboard` の symlink を張る
- `~/.claude/settings.json` に次の hook を追加する（下の各節）
  - SessionStart に `hook session`
  - Stop に `hook stop`
  - PostToolUse に `hook tool`
  - UserPromptSubmit に `hook prompt`
- taskherd と kairan の hook は外す
- settings.json の鍵は辞書順に並べ直す
  - Claude Code が書く並びとは違うので、同期している settings.json に書き込むときは差分の大きさを見る
- command は次の形にする

  ```sh
  if [ -x "$HOME/.local/bin/taskboard" ]; then "$HOME/.local/bin/taskboard" hook ...; else exit 0; fi
  ```

  - settings.json の同期先に taskboard をインストールしていない Mac があっても、hook error にしないため
  - build のパスも書かない
- MCP は Mac ごとに登録する（`~/.claude.json` は同期されないため）

  ```sh
  claude mcp add --scope user --transport stdio taskboard -- ~/.local/bin/taskboard mcp
  ```

### 除外するフォルダ

`MachineSettings.excludedFolders` のフォルダとその中で、端末から起動した Claude Code の会話を taskboard に載せない（`HookService.isExcluded`、照合は Kit の `ExcludedFolders`）。設定は Mac ごと。

- 照合するのは、hook の入力の cwd と、Claude Code を起動したフォルダ（hook の環境の `CLAUDE_PROJECT_DIR`）。会話の中の `cd` で外へ出ても除外したままにする
  - 書かれたパスと realpath の両方を、大文字と小文字を区別せずに比べる
- SessionStart: 結ばず、案内も返さない（`method` は `excluded`）。設定する前に結んだ会話にも返さない
- Stop: 列を進めず、PR からの起票もしない
- MCP の `task_create`（`link_session: false` を除く）と `task_update` の `link_session: true` は、タスクに書く前に断る。`POST /v1/sessions/link` でタスクの番号を指定しても 409
- 利用状況は使った量だけを数え、セッションの題とフォルダを返さない（前に記録した分も同じ）
- 止めないもの
  - taskboard が起動した会話（アプリ・`session_start`・定期起動）
  - 設定する前に載せたタスクと紐づけ。その会話はタスクのセッションの並びに残り、人の回答の受け取りと題の付け直しも続く（外すなら［このタスクから外す］）
  - 会話が `link_session: false` やタスクの番号を付けて自分から書いたもの

hook の command に条件を手で書き足して同じことをしていると、`install-hooks` が command を差し替えたときに消える。差し替える前に「手で変更した部分がある」と出し、`--dry-run --exit-code` は 2 で終わる。

### SessionStart: hook session

セッションをタスクに結び、タスクの案内を会話に渡す。

- 除外するフォルダの会話は結ばない（上の「除外するフォルダ」）
- 結ぶ先は、明示 → 既存 → 同じ cwd のタスク、の順に探す
  - 同じ cwd はホームを除く
  - オーケストレーターの会話は結ばない
- 結べたら、`hookSpecificOutput` の `additionalContext` に案内を返す
  - タスクの番号・題・マシン・案件・今の列
  - 案件の全部の列の id と名前と説明
  - MCP の使い方の案内
  - 文は Kit の `SessionGuidance`
- 案内は、起動・再開・/clear・圧縮のたびに渡す
- 題を空のまま起票したタスクは、daemon が「無題」にし、案内に題を付ける依頼を追加する

会話の題は `sessionTitle` に「#番号 題」を返して付ける（`SessionGuidance.retitle`）。

- 返すのは、`source` が startup / resume / fork で、次のどちらかのとき
  - 会話に題が無い
  - hook が付けた形（`#番号 `）の題が、タスクの題と違う
- `#番号 ` で始まらない題は、人が /rename で付けたものとして触らない

### Stop: hook stop

ターンの終わりに、列を進め、差し戻しを返し、人の回答を待つ。timeout は 3900 で、`asyncRewake` を付ける。

#### 列と PR

- 紐づくタスクの列を、PR の状態へ進める
- タスクが無ければ、open PR から起票して結ぶ
- タスクがあれば、ブランチの open PR がどのタスクにもリンクされていないときだけ、そのタスクに追加する
- ブランチの PR の取り方（`GitHubSync.openPullRequest`）
  - 既定のブランチ（`origin/HEAD`）と detached HEAD では、gh を呼ばずに無しとする
  - 同じ cwd とブランチは、60 秒の間、前の結果を使う

#### 差し戻し

hook の入力の `transcript_path` の末尾から、終わったターンを読む（`TranscriptTurn`）。

- 読むのは、ターンの始まり（最後の人の発話）と、その後に taskboard 以外のツールを呼んだか
- 待ちの見直し（`HookService.waitReminder`）
  - 作業したターンなのに、そのターンより前に待ちにした作業項目が待ちのままなら差し戻す
  - 見直しの依頼を stderr に載せて exit 2
  - 同じ待ちには 1 回だけ
- 問いの移し替え（`HookService.askReminder`）
  - 対象は、そのターンに文書・質問・レビューの依頼・送る文面・AskUserQuestion・計画の承認（`TranscriptTurn.presentingTools`）のどれも提示しなかった lead の会話
  - 最後の応答の終わりの 3 行（コードの塊と引用を除く）に人への問いがあれば、文書か質問の欄に移すよう差し戻す
  - 人への問いは、「？」で終わる行か、「よいでしょうか」などの語（`HookService.endsWithQuestion`）
  - 最後の応答は hook の入力の `last_assistant_message` から読む。transcript には、この時点でまだ書けていないことがあるため
  - 会話とターンごとに 1 回だけ
  - 文の問いは会話が進むと流れ、受信箱の依頼にもならないため
- host の会話の Stop の callback も、同じ判定を通る

#### 回答の待ち

- 続けて、人の回答・レビューを最大 1 時間待つ
- 届いたら stderr に載せて exit 2
- host の会話に届ける分は daemon が会話に入れ、hook には渡さない（[ボード](board.md)）

### PostToolUse・UserPromptSubmit: hook tool・hook prompt

ターンの途中に届いた回答・レビューを待たずに取り、`hookSpecificOutput` の `additionalContext` で渡す。Stop hook はターンの終わりにしか走らず、Esc の割り込みでは走らないため。

- 待たない claim（`timeoutMs: 0`）は自分の印を削除し、Stop hook の待ちを切らない
- `hook prompt` は `POST /v1/hooks/prompt` に、入力の `session_title` を渡す
  - タスクの題が変わって会話の題が古ければ、`sessionTitle` で付け直す
  - 会話の題を途中で変えられる hook は UserPromptSubmit だけ
- `hooks/prompt` は、未受領の回答・レビューが無ければ印を削除する
- `hooks/prompt` は、Stop hook が積んだ状態の文の確認（[board.md](board.md)「タスクの状態の文」）も `context` で返し、`hook prompt` は回答・レビューの文と並べて `additionalContext` に入れる

ツールのたびに taskboard を起こさないよう、command はシェルで印のファイルの有無を見て、あるときだけ呼ぶ。

- 印のファイルは `~/Library/Application Support/taskboard/feedback-pending/$CLAUDE_CODE_SESSION_ID`
- 印は daemon が、回答・レビューの送信のときに結ばれたセッションに置き、受領で削除する

## 起こした daemon への接続

daemon は、起こす Claude Code と codex の CLI の環境に、自分の port と support ディレクトリを設定する（`TASKBOARD_DAEMON_PORT`・`TASKBOARD_SUPPORT_DIR`、`DaemonLocation`）。`--support-dir` の一時の daemon が起こした会話も、本物の 5780 に繋がないようにするため。

- codex の taskboard の MCP には、server の env でも渡す
- 会話の中の `taskboard mcp` と `taskboard hook` は、`--port`・`--support-dir` を渡されていなければこの値で繋ぐ
- ほかのコマンド（`serve`・`install-*` など）は読まない
  - 会話のシェルから回したときに、起こした daemon の値を取り違えるため
- 会話のシェルとコードの塊の実行の環境には設定しない

## 利用枠と context

Claude Code と Codex の利用枠と、セッションごとの context を集め、アプリのバーとピルに表示する。

### Claude Code の枠

- `~/.claude/statusline-command.sh` が、statusline の入力を `taskboard hook statusline` に裏で渡す
  - stdout は捨てる
  - `~/.local/bin/taskboard` が無い Mac では呼ばない
- CLI がアカウント（`TASKBOARD_CLAUDE_ACCOUNT`）を添えて、`POST /v1/usage/claude` へ送る
- daemon はアカウントの 5h / 1w と、session ごとの model・effort・context をメモリに持つ
  - 30 分届かない session は落とす
  - 時刻以外が変わったときだけ `usage.updated` を配る
  - 保存はしない（statusline は 10 秒ごとに届く）

アカウントの 5h / 1w は、次の規則で決める（`UsageWindow.resolve`）。

- 動かすのは、届いた statusline に `rate_limits` があるときだけ
- 止まっているセッションも前の値を送り続ける。そのため、セッションごとに最後の値と、報告が変わった時刻を持つ
  - 報告は、枠の読みか context
- 最後に変わったセッションの値を採る
- どれもまだ変わっていなければ、同じ窓の中で大きいほう

アカウントの枠は、使ったマシンの daemon にしか届かない。そのためアプリが枠をほかのマシンに渡す。

- アプリは接続先の全部の枠を見て、名前の同じアカウントの最も新しい枠を選ぶ
- 1 分より古い値を持つマシンへ、`POST /v1/usage/claude/accounts {account, usage}` で渡す（同じ値は 2 回送らない）
- daemon は、今の一覧にある名前で、手元の値より新しいときだけ採る
  - 名前の同じアカウントを、同じアカウントとみなす

### Codex の枠とマシンの情報

daemon は、thread の無い `codex app-server` を子として 1 本持ち、Codex の枠とマシンの情報を読む（`CodexMachine`）。codex は会話と同じ確認した版（`agent-host/verified-codex.json` の最も新しい版）を使い、無ければログインシェルの PATH から探す。環境はログインシェルから取る。

- 版の確認が新しい版を通したら、子を止めて新しい版で起動し直す（モデルの一覧が会話の版のものになる）

- 枠は `account/rateLimits/read` を、起こしたときと 5 分ごとに読む
  - 従量の契約の `individualLimit` は `monthly` にする（使用率は used / limit、読めなければ 100 − remainingPercent）
  - 窓のある契約の `primary`・`secondary` は窓にする
- `account/rateLimits/updated` は一部の欄だけを運ぶので、値は使わない
  - `individualLimit` が null で届く
  - 続けて届いた分を 3 秒まとめて、1 回だけ読み直す
- 起こしたときに、同じ子で次も読む
  - アカウント（`account/read`）: 種類とプランだけを持ち、email は読まない
  - モデルの一覧（`model/list`）: 隠すものも含む
  - コネクタ（`mcpServerStatus/list` の `toolsAndAuthOnly`）: 1 回 3 秒ほどかかり MCP の server を起こすので、起こしたときだけ
- `account/updated` で、アカウントと枠を読み直す
- method が無い・応答が読めない古い codex（JSON-RPC の error）は、その値を無しにして続ける
- 子が終わったら、2 秒から倍にして 5 分までの間をおいて起こし直す
  - 1 分より長く動いていれば 2 秒に戻す
- daemon が終わるときは、stdin を閉じて停止する
- 版は、握手の `userAgent` からログに 1 行出す

### Codex の API

- `GET /v1/codex`（`CodexMachineInfo`）が読んだ値を返す。読めない値は null
  - 握手が済んだか・版・アカウントの種類とプラン
  - モデルの一覧
  - コネクタの名前と認証の状態と tool の数
- `POST /v1/codex/connectors/refresh` は、コネクタを読み直してから同じ形で返す
  - 前に読んでから 30 秒たっていなければ読まず、読んでいる途中なら待つ
- アプリは設定の［接続先］の Codex の区画を開くと、GET の値を表示してから読み直す

### コネクタの認証

- `POST /v1/codex/connectors/login {name}` が `mcpServer/oauth/login`（`timeoutSecs` 600）を呼ぶ
  - 認証のページと `loginId` を返す
  - ページは https か、127.0.0.1・localhost の http だけ。頼んだ端末への応答にだけ載せ、ログに出力しない
  - `loginId` を返さない古い codex では認証を始めず、502 で断る
- 待ちは `GET /v1/codex` の `logins`（waiting・succeeded・failed）に出る
- 完了の知らせ `mcpServer/oauthLogin/completed` は、`loginId` だけで照らし合わせる
  - `loginId` の無い知らせは捨てる
  - 当たったら、30 秒の間隔に関わらずコネクタを読み直す
- この Mac では、codex が自分の localhost の戻り先で受ける
- ほかの端末は、戻り先を受けて `POST /v1/codex/connectors/login/callback {loginId, callbackURL}` に送る
  - 受けられなければ、開いたページのアドレスを貼って送る
  - daemon がそのマシンの上で 1 度だけ GET する（redirect は追わない）
- 開くのは、`OAuthLinks.callback` を満たし、port・path・state が待っている認証の redirect_uri と同じものだけ
  - `OAuthLinks.callback` の条件: http・127.0.0.1 か localhost・userinfo と fragment が無い・query に state と（code か error）・4KB まで
- 待ちは次のときに消え、その後の戻り先は 400 で断る
  - 終わった
  - `POST /v1/codex/connectors/login/cancel {loginId}`（アプリが区画を離れたとき）
  - 子が終わった
  - 600 秒たった（その後に届いた完了の知らせは捨てる）

### コネクタの認証の解除

- `POST /v1/codex/connectors/logout {name}`（`CodexMachine.logout`）
- 名前は、今読んでいるコネクタの一覧にあるものだけ受ける
  - 無ければ 400、マシンの接続が無ければ 503
- `codex mcp logout -- <名前>` を走らせる
  - codex と環境は、app-server を起こすときと同じ（`CodexInstall`。ログインシェルの PATH の codex）
  - ホームを作業フォルダにする
  - 引数は配列で、シェルを通さない。30 秒で打ち切る
  - 出力は読まず、ログにも書かない
- 失敗は理由の種類だけを返す
  - codex を起こせない: 503
  - 終了コードが 0 以外: 502
  - 時間切れ: 502
- 成功したら、app-server に `config/mcpServer/reload` を送る
  - CLI が削除した資格情報を app-server が覚えているため。断られても続ける
  - 30 秒の間隔に関わらずコネクタを読み直し、`GET /v1/codex` と同じ形で返す

### アプリの表示

- マシンの見出しにバーを表示する（Claude 5h / 1w。Codex の枠の値があれば Codex を 3 本目）
- バーを押すと「使用・着地・リセット」の表を表示する
  - 着地は statusline-command.sh と同じ式で、今のペースで窓の終わりまで使った値
  - 窓の 1/10、1w は 6 時間経つまで表示しない
- セッションのピルは、context が 40% を超えると % を表示する
  - ホバー（iOS は長押し）で model・effort・context

### CLI の実測

- 認証していないコネクタの解除は、codex が exit 0 で返すので成功になる（codex 0.162.1）

## 利用状況の記録

Claude Code と Codex の OpenTelemetry の代わりに、transcript と rollout を読んで利用状況を記録する（`UsageRecorder`、migration v31）。

### 読むもの

- 60 秒ごとに、このマシンの次のファイルの追記された分を、最後の改行まで読む（1 ファイル 1 回 32MB まで）
  - Claude Code の transcript（`~/.claude/projects` の下。`tool-results` には入らない）
  - Codex の rollout（ログインシェルの `CODEX_HOME`、無ければ `~/.codex` の `sessions` の下）
- taskboard の外で起こしたセッションも数える
- 人の transcript は読むだけで書かない

### 数えるもの

- トークン（`usageToken`）: 1 時間・セッション・model ごとに合計する
  - Claude Code は assistant の行の `usage`
  - 1 つの応答が content の塊ごとの行に分かれ、同じ `message.id` と usage を繰り返すので、id で 1 回にする。`<synthetic>` は除く
  - Codex は `token_count` の `last_token_usage`。累計の `total_tokens` が変わったときだけ数え、input から cached を差し引く
- セッションの最大コンテキスト（`usageSession` の `maxContext`）: 本筋の応答の入力（入力・キャッシュ書き・キャッシュ読み）の最大
  - Claude Code は、`usage.iterations` があれば最後の本筋の回（`type` が `message`）の入力を使う
  - 応答の中で advisor を呼ぶと、本筋の推論が advisor の前と後の 2 回になり、最上位の usage はその 2 回の合計を書くためである（advisor の回は `advisor_message` で、合計に入らない）。合計から数えると実際のおよそ 2 倍になっていた
  - 記録は大きいほうを残すので、直す前に記録した値は直らない
  - Codex は `last_token_usage` の input
- スキル（`usageEvent` の `skill`）
  - Claude Code は、Skill の tool_use の `input.skill`（モデル）と、人の発言の `<command-name>/x</command-name>`（/コマンド。組み込みのコマンドは除く）
  - Codex は、`SKILL.md` を読むコマンドの呼び出し
- 圧縮（`usageEvent` の `compaction`）
  - Claude Code は `compact_boundary`（自動か手動か・直前と直後のトークン）
  - Codex は `compacted`。自動か手動かは無く、直前はその前の応答の入力
- 応答したセッションの数（`usageSample`）: 5 分の区切りごとに、応答のあったセッションの数
- 利用枠: 区切りの時点の Claude と Codex の枠で、区切りの中で大きいほう
  - 窓の終わりを過ぎた値は記録しない

### 読んだ位置

- 読んだ位置は、ファイルごとに inode と offset で持つ（`usageCursor`）
- 初めて動いたときに今あるファイルは、末尾から読み、前の分は数えない
- 動いている間に現れたファイルと、inode が変わった・縮んだファイルは、頭から読む
  - ただし、見つけた 10 分前より前の行は数えない（フォーク・再開で写した前の会話の行）
- 読み続けているファイルも、末尾まで読んだ時刻の 2 分前より前の行は数えない
  - 会話を戻した Claude Code が、前の会話の行を元の時刻のまま末尾に再度書き込むため（下の「CLI の実測」）
- 90 日より古い記録と、無くなったファイルの位置は、6 時間ごとに削除する

### 読む口

- `GET /v1/usage/history?from=&to=&bucket=`
  - 引数は UNIX 秒と、粒度の秒
  - 粒度は 300 秒〜7 日。始まりは 90 日前までに縮め、区切りは 2,000 まで。外れたら 400
- 返すもの
  - 区切りごとの枠と、応答したセッションの最大
  - 区切りごとのトークン（1 時間より細かくしない）
  - スキルの回数
  - 圧縮（新しい順に 2,000 件まで）
  - トークンの多いセッション 50 件と、期間のセッションの数。除外するフォルダのセッションは、題と作業フォルダを空にする
- アプリは設定の［利用状況］で、接続先ごとに取得して合計する（`UsageReport`。枠は Mac ごとの系列のまま）
- MCP は `usage_history`（`days` 1〜90）が文にまとめる

### CLI の実測

- 会話を戻した Claude Code は、前の会話の行を元の時刻のまま末尾に再度書き込む（2026-10-25 に lead の transcript で 38 応答ぶん起きた）

## ほかの端末から繋ぐ

アプリは、ほかの Mac の daemon にも繋いで、全部のマシンを 1 画面に並べる。繋ぐ方法は、daemon の token を設定する方法と、QR で端末の token を受け取る方法の 2 つ。

### リモートの daemon への接続

- アプリの「接続先」で、次を保存する
  - URL
  - daemon の token
  - Cloudflare Access の service token（`CF-Access-Client-Id` / `CF-Access-Client-Secret`、任意）
- HTTP と WebSocket の upgrade の両方にヘッダを付ける
- 失敗の表示
  - 401 は「token が違う」
  - 403 と、Access のログイン画面へのリダイレクトは「Access に拒否された」
  - 無効なサービストークンに、Access は 403 でなく 302 を返す
- Access の Cookie は持たない
  - 共有すると、取り消したトークンでも Cookie が切れるまで通るため
- Access のポリシーは、Action を Service Auth にする
  - Allow の Include にサービストークンを含めても、ログイン画面に回されるため
- 端末のトークンで接続した接続先を削除すると、先に接続先の Mac でこの端末の登録を解除する
  - 解除に失敗しても削除は進め、設定の接続先に知らせを表示する

#### 資格情報の保存

- 保存先は Keychain だけ
  - service は `uk.whatn.taskboard.connection`
  - 1 接続 1 項目、`AfterFirstUnlockThisDeviceOnly`
- macOS は data protection keychain（`kSecUseDataProtectionKeychain`）に置く
- 旧来の file keychain の項目は、読めたときに data protection 側へ写す
  - 読み直して同じ値が取れたときだけ、元を削除する
  - 写せなければ元のまま使い、ログにだけ出力する
- data protection 側を使えないビルドは、旧来の側だけで読み書きする
  - ad hoc 署名の test host（`errSecMissingEntitlement`）が該当する

### QR 接続（ペアリング）

Mac のアプリが表示する QR のコードで、iPhone・iPad や別の Mac に端末の token を渡す。

- `POST /v1/pairings`（body `{}`）で、5 分・1 回限りの 8 文字のコード（Crockford base32）を発行する
  - メモリにだけ持ち、再起動で消える
  - 同時に有効なのは 5 本まで。超えたら古いものから捨てる
- `POST /v1/pair {"code","name","platform"}` でコードを token に換える
  - 認証なしで呼び出せる（Access の内側）
  - コードは大文字にし、`-` と空白を除いてから比べる
  - name は前後の空白を除いて 1〜64 字、platform は `ios` / `ipados` / `macos`
- 有効なら、端末の token（32 バイトの hex）を発行する
  - `device` 表（migration v9）に記録する。token は SHA-256 だけを持つ
  - `{deviceID, token, machineID}` を返す
- 無効なコードは 400「コードが違うか、期限が切れている」
- 失敗は接続元（`CF-Connecting-IP`、無ければ接続の相手）ごとに数える
  - 5 分間に 10 回失敗すると、以後 5 分 429
  - 有効なコードは捨てない

### 中継（外から届かない Mac）

外から接続を受けられない Mac（業務の PC など）は、中継の daemon（Access の内側にある別の Mac の daemon）へ外向きの WebSocket を張る。アプリはその Mac に、中継の daemon を経由して接続する。

- 繋ぐ側の Mac で `taskboard relay join --url <中継の daemon の URL>` を実行する
  - 標準入力の 1 行目に、中継の Mac のアプリが表示するペアリングのコードを渡す。Access の service token を使うときは `--access-client-id` を渡し、2 行目に secret を渡す
  - 中継の daemon が発行した Mac の端末の token を、support ディレクトリの `relay.json`（600）に書き込む
  - アプリの接続先に保存する URL（`<中継の daemon の URL>/relay/<端末の id>`）を出力する
- daemon は `relay.json` があれば `GET /v1/relay/attach` に接続し続ける
  - 無ければ 30 秒ごとに置かれたかを確認する。中身が変わったら（`relay join` の再実行・`relay leave`）、接続を切って次の設定で張り直す
  - 20 秒ごとに ping を送り、10 秒 pong が無ければ切る。張り直しの間隔は 1 秒から 60 秒まで倍にする
- 中継の daemon は、端末の id ごとに接続を 1 本持つ。同じ端末が張り直したら、前の接続を閉じる
  - 端末の登録を解除すると（`DELETE /v1/devices/{id}`）、その接続も閉じる
- `/relay/<端末の id>/...` に届いた要求を、その接続の上のチャンネル（要求 1 つに 1 つ）に載せて転送する
  - path と query は届いたまま渡す。`Authorization` もそのまま渡し、認証は転送先の daemon が行う
  - Access の資格情報・Cookie・hop-by-hop のヘッダは渡さない
  - HTTP は本文を受け取り終えてから転送し、応答を受け取り終えてから返す（本文は 64MB まで、応答は 300 秒まで待つ）
  - WebSocket は両方向の 1 通ずつを転送し、転送先が閉じた close code（認証の 4401 など）をそのまま返す
  - 本文と WebSocket の 1 通は 256KB の片に分けて送る（state の 1 通は数 MB になり、WebSocket の 1 通の上限の 1MB を超えるため）
  - 接続が無ければ 502 と `X-Taskboard-Relay: offline` を返す。応答が 300 秒で返らなければ 504
- 繋ぐ側の Mac は、届いた要求を自分の daemon（`127.0.0.1:<port>`）に送り直す
- 中身は暗号化せずに中継の daemon を通る。中継の daemon と、その手前の Cloudflare は中身を読める
- `taskboard relay status` は設定（token と secret を除く）、`taskboard relay leave` は `relay.json` を削除する。中継の daemon の端末の一覧からは、中継の Mac のアプリで削除する

#### 中継越しの SSH

外から届かない Mac には、中継越しに SSH で接続できる。VNC（画面共有）は SSH のポート転送（`ssh -L 5901:localhost:5900 <ホスト>` の後に `localhost:5901`）で使う。

- 接続先の Mac の daemon は `GET /v1/tunnel/ssh`（WebSocket）で、届いたバイナリの 1 通をそのまま `127.0.0.1:22` との TCP に流す。行き先は 22 番に固定する
  - daemon の token か Mac の端末の token だけを通し、iPhone・iPad の端末の token は close code 1008 で閉じる
  - sshd に接続できなければ（リモートログインが無効など）、1011 と理由の文で閉じる
- 接続元の Mac で `taskboard ssh join <名前> --url <中継の URL>` を実行する
  - 中継の URL は `<中継の daemon の URL>/relay/<接続先の端末の id>`。標準入力の 1 行目に接続先の Mac の daemon が発行したペアリングのコードを渡し、`--access-client-id` を渡すときは 2 行目に secret を渡す
  - 接続先の daemon が発行した Mac の端末の token を、support ディレクトリの `ssh/<名前>.json`（600）に書き込む
- `~/.ssh/config` の `ProxyCommand` に `taskboard ssh proxy <名前>` を書く。標準入出力を `/v1/tunnel/ssh` につなぎ、標準出力には SSH のバイト列だけを書く
  - ホスト鍵は接続先の sshd の鍵なので、以前の経路の名前で記録した鍵を使うなら `HostKeyAlias` で指す

### 端末の一覧と取り消し

- `GET /v1/devices` は端末の一覧を返す
  - 端末の token で呼ぶと、自分の行が `current: true`
- `DELETE /v1/devices/{id}` は行を削除して 204 を返す
  - その端末の WebSocket を close code 4401 で閉じる
  - `devices.updated` を配る
- `lastSeenAt` は、表へは端末ごとに 60 秒に 1 回書く

### 端末の token

端末の token で呼び出せない口がある。断るときは 403（`X-Taskboard-Auth: forbidden`）を返す。

- iPhone・iPad の端末の token では、`POST /v1/pairings` を断る
  - Mac の端末の token では通す。ペアリングで追加した接続先の設定から QR を表示するため
- 端末の token では、次を断る
  - 他の端末の `DELETE`
  - `import/taskherd`・`usage/claude`
  - `feedback/claim|ack`・`tasks/{n}/feedback/take`
  - `resolve`・`hooks/stop`・`hooks/prompt`
- daemon が返す 401 には `X-Taskboard-Auth: invalid` を付ける
- 認証に落ちた WebSocket は、upgrade の後に何も送らず 4401 で閉じる
- ほかの口と認証の一覧は [API](api.md) に書く

取り消せるのは、端末の token までである。端末の token でも会話のシェルを開いて入力できるので、daemon の token のファイルを読まれていたら取り消せない。

- token のファイルは `~/Library/Application Support/taskboard/token`
- 読まれていたら、token のファイルを削除して daemon を再起動する（無ければ daemon が作成する）
- 同じ Mac のアプリ・CLI・hook は、新しいファイルを読む
- 手で設定した接続先は、token を設定し直す

### アプリの止まりの記録

iPhone・iPad のアプリが、止まりの記録を daemon のログに残す（`AppDiagnosticReport`）。

```
POST /v1/devices/current/diagnostics {"reports":[{id, kind, at, durationMS, screen?, appVersion?, osVersion?, frames}]}
```

- 端末の token だけで呼び出せる。daemon の token は 400
- 送るのは 2 種類
  - 主スレッドの止まり（`kind` が `stall`）
  - MetricKit の止まりの診断（`hang`）
- 1 回に 1〜20 件。外れたら 400
  - id は 64 字、各欄は 128 字まで
  - `frames` は 40 個（1 個 160 字）まで
  - 長さは 0〜1 日
- 残す分は、daemon のログに 1 件 1 行で書き、DB には記録しない
  - `app stall`・`app hang` の warning
  - metadata は、端末の id・記録の id・ms・時刻・画面・版と、`frames` を ` < ` でつないだもの
  - 改行などの制御文字は空白にする
- 同じ id は、daemon が動いている間 1 回だけ残す（新しい 500 件を覚える）
- 端末ごとに 1 時間 30 件を越えた分は捨てる
- 応答は `{logged, skipped}`
  - 捨てた分も送れたものとして扱い、アプリは送り直さない

### 端末の設定の写し

設定画面の項目を、接続先の daemon を通して端末どうしで統一する（表 `clientPrefs`、migration v52）。

- `GET /v1/clients/prefs`・`PUT /v1/clients/{id}/prefs`（`ClientPrefsReport`）
  - 項目ごとに、書いた側の時刻 `at` を持ち、新しい方を重ねる
  - 変わったら `client_prefs.updated` を配る（`StateSnapshot` には載せない）
- 対象は設定画面の項目（`ClientPref`）
  - キーはアプリの UserDefaults のキーと同じ
  - daemon は型と範囲だけを確認する
- 真実源は各端末の UserDefaults
  - アプリ（`ClientPrefsSync`）が見回りのたびに、接続先すべてへ報告する
  - 自分より新しい値を採り、ほかの接続先にも送る
- 端末の id はアプリが作る id で、ペアリングの `DeviceInfo.id` とは別
  - この Mac のアプリは daemon の token で接続し、端末の行を持たない
- fixtures・debug の口のアプリは報告しない
- 設定を既定に戻した（保存先から削除した）項目は報告せず、daemon には前の値が残る
- MCP は `app_settings`（名前と種類を省いて、値だけを書く）

## iPhone・iPad への通知（APNs）

daemon は、受信箱に増えた項目を、通知の登録のある端末に APNs で送る。項目は、アプリのローカル通知と同じ `MachineState.inboxItems` と `InboxNotification` から作る。アプリを閉じていても届く。鍵が無ければ何も送らない。

### 鍵の入れ方

```sh
# 鍵（.p8）を ~/Library/Application Support/taskboard/apns/ に権限 600 で写し、Key ID・Team ID・環境を apns.json に書く。
# --key-file - なら標準入力から読む（ssh で別の Mac に入れるときに一時ファイルを作らない）。鍵の中身は出力に出さない
.build/debug/taskboard apns install --key-file AuthKey_XXXXXXXXXX.p8 --key-id XXXXXXXXXX --team-id XXXXXXXXXX --environment sandbox
ssh <host> '~/.local/bin/taskboard apns install --key-file - --key-id XXXXXXXXXX --team-id XXXXXXXXXX --environment sandbox' < AuthKey_XXXXXXXXXX.p8
.build/debug/taskboard apns status                # Key ID・Team ID・環境・鍵のファイルの権限
.build/debug/taskboard apns check                 # 端末の要らない確かめ方（下）
.build/debug/taskboard apns test                  # 動いている daemon から、登録のある全端末にテストの通知を送る
.build/debug/taskboard apns remove
```

- `--environment` を付けると、その環境に登録した端末だけに送る（鍵がその環境専用のとき）
  - 省くと、端末が登録した環境に送る
- daemon は送るときに鍵と設定を読み、ファイルが変わっていれば読み直す
  - 鍵を設定した後に daemon を再起動しなくてよい

### 鍵の確認

`apns check` は、鍵で JWT を作り、sandbox と production に存在しないトークン（0 を 64 字）で 1 回ずつ送り、答えを表示する。

- 鍵が正しければ、その環境は `400 BadDeviceToken`
- Key ID・Team ID・鍵が違えば `403 InvalidProviderToken`
- 鍵がその環境で使えなければ `403 BadEnvironmentKeyInToken`

### 端末の登録

- 端末の登録は `PUT /v1/devices/current/push`
  - 端末の token だけで呼び出せる。daemon の token は 400
- 登録は端末の行（`device`）に持つ
  - 端末の登録を解除する（`DELETE /v1/devices/{id}`）と、一緒に削除される
- 同じトークンを別の端末の行が持っていれば、そちらの登録を削除する
- APNs が 410・`BadDeviceToken`・`DeviceTokenNotForTopic` を返したら、登録を削除する
- 応答の `delivering` は、鍵が入っていて、環境の制限にも当たらないときだけ true

### 差分の取り方

- agent host の会話を引き継ぐのを待ち、その時点の受信箱を基準にする（通知しない）
- 状態が変わったら、2 秒まとめて受信箱を再作成し、基準に無い項目を送る
  - 応答待ちが解けてまた応答待ちになれば、また送る
- 5 分ごとに snapshot から再作成する
- 鍵が無い間も、基準は進める
  - 鍵を設定したときに、それまでの項目がまとめて鳴らないようにするため

### ターンの完了

応答中だった host の会話（running から idle へ）を、受信箱の項目と一緒に送る（`TurnWatch`）。

- 出来事ごとに見て溜める
  - 2 秒まとめる間に始めて終えた分も落とさない
- オーケストレーター・定期起動・委譲先（親のある会話）は数えない
- 送るのは、登録の `turns` が `background`・`always` で、種類（`kinds`）が空でない端末だけ
  - `turns` は登録の任意の欄で、省けば送らない
  - daemon は列を追加せず、`pushKinds` の列に `turns=<値>` の語を追加して持つ
- 題は「応答の完了」、本文は会話の題か「Claude Codeが応答を終えました」
  - 外の値に `turn: "1"` を載せる
- 前面のときに表示するか（`background` は表示しない）は、届いた端末が決める
  - アプリの `InboxNotifier` の `willPresent`
  - Mac と、APNs の届かない接続先のローカル通知も同じ

### 権限の確認

権限の確認の応答待ち（会話の問い）は、通知から答えられるようにする。

- 通知に載せるもの
  - 会話と問いの id
  - ツール名と中身の要約
  - 確認の hash
  - 「許可」「拒否」の category: ［常に許可］を表示できる問いは `taskboard.permission.always`、ほかは `taskboard.permission`
- 答えは `POST /v1/conversations/{id}/answers` で、問いの id に返す
  - 古い通知で、別の問いに答えないため

### JWT

- JWT（ES256）は 40 分使う
- `403 ExpiredProviderToken` なら再作成し、1 回だけ送り直す
- 送れなかったときは、daemon のログに端末の id・トークンの先頭 8 字・status・reason を出力する
  - JWT・鍵・トークンの全体は出力しない

### 実測

- 作者の sandbox 用の鍵は、`apns check` で sandbox が 400 BadDeviceToken、production が 403 BadEnvironmentKeyInToken を返した（sandbox 専用。2026-10-06）
  - どちらも h2 で繋がった
