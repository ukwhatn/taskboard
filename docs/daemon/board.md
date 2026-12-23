# ボードとタスク

daemon はボードを、案件 → 列 → タスク → 作業項目の階層で持つ。

タスクには、会話が人に見せる文書（版・質問・送る文面・コメント）と、会話の流れから読みにくい状態を表示する部品（概況）が付く。受信箱は daemon が持たず、アプリがこれらの状態から導く。

API の一覧は [api.md](api.md)、MCP の tool は [mcp.md](mcp.md)、表と migration の一覧は [storage.md](storage.md) にある。

## 案件

### 案件の設定

`PATCH /v1/boards/{id}` で案件の設定を変える。省略した項目は変えない。

- `name`: 前後の空白を落とす。空の名前と、同じマシン内で重複する名前は 400
- `archived`: アーカイブした案件へのタスクの作成・移動は 409。最後の 1 つはアーカイブできない
- `launchDefaults` / `clearLaunchDefaults`: 起動の既定
- `columns` + `reassign`: 列の全体を配列の順に置き換える
  - `id` の無い列には `c-<8 桁>` を振る
  - 案件に無い既定の列の id を渡すと、その列を既定の説明と起動プロンプトで戻す
  - `description` で列の説明を書く（省くと変えない）。説明は SessionStart の案内と MCP の応答に入る
  - 既定の列は完了扱いを変えられず、`done` は削除できない（409 `default_column_locked`。params の `change` が `kind` か `remove`）
  - タスクが残る列を削除するときは `reassign` で移動先を渡す。無ければ 409。移動したタスクは `task.updated` でも配る
- `promptTemplate`・`columnTemplates`: 起動プロンプトのテンプレート（下の「起動プロンプトのテンプレート」）
- `leadInstructions`: lead への指示のうち、この案件で既定の文の後ろに追加する文。前後の空白を落とし、空文字で外す（下の「lead の印」）

### 案件の削除と既定の起票先

- `DELETE /v1/boards/{id}` は、タスクが 0 件で、ほかにアーカイブしていない案件が残るときだけ 204 を返し、`board.removed` を配る
- hook・MCP の `task_create` / `schedule_create` の既定の起票先は、アーカイブしていない案件のうち先頭のもの

### タスクを別の案件へ移す

- `PATCH /v1/tasks/{n}` で `boardID` だけを渡すと、移動先に同じ id の列があればその列に入る
- 同じ id の列が無ければ、常設とレビュー依頼を除く先頭の進行中の列に入る（`BoardColumn.firstWorkColumnID`）
  - MCP の `task_create` の既定の列も、`todo` が無ければ同じ規則で決める
  - MCP の `task_update` の `board` はこの経路を通る

### 列の並びと既定の列

- PR の状態で列を進める向きは、表示の並びでなく既定の列の順（`BoardColumn.progressOrder`）で決める。追加した列のタスクは動かさない
- 新しい案件の列は、常設・レビュー依頼・未着手・計画・作業中・レビュー中・デプロイ中・完了・見送りの 9 列
- migration v14 は、既存の案件の先頭に常設を追加し、説明が空の既定の列に既定の説明を設定した
- `import taskherd` は、タスクが指す列が無ければ追加する（削除した列も戻る）

### 起動プロンプトのテンプレート

- 案件の既定は `board.promptTemplate`、列ごとの上書きは `columns[].promptTemplate`（空文字で外す）
- 新しく作る案件には、Kit の `PromptTemplate.defaultBoardTemplate`（タスクの中身だけ）と、レビュー依頼の列の `defaultReviewRequestTemplate`（`/pr-review {{links}}`）が入る
  - 文は `Sources/TaskboardKit/Resources/Prompts/ja/` の `board-start.md`・`review-request-start.md`（`docs/agent-copy.md`）
- 既存の案件の値は `PATCH /v1/boards/{id}` の `promptTemplate`・`columnTemplates` で書き換える
- `import taskherd` は `[session_start] prompt_template` と `[session_start.templates]` を取り込む
- lead の印のあるタスクは、案件と列のテンプレートの代わりに lead の最初の指示（`Prompts/ja/lead-start.md`）を使う（`PromptTemplate.template(for:in:)`。MCP の `session_start`・wake・アプリの起動のシートの初期値が同じ関数を通る）

## タスクと作業項目

### lead の印

タスクに「lead」の印を付け、そのタスクの会話を lead として扱う。

- `PATCH /v1/tasks/{n}` の `lead`（true で付ける、false で外す）。MCP は `task_update` の `lead`、アプリは行の右クリックの［lead にする］［lead を外す］
- `task.leadAt`（migration v57）に付けた時刻を持つ。NULL は lead でない。付いているタスクに付け直しても時刻は変えない（サイドバーの lead の組は付けた順に並ぶ）
- 案内（SessionStart と `session_guide`、host の会話の起動時の案内）は会話の役割で変える（`MachineState.leadRole`・`SessionGuidance.text`）
  - lead: 印のあるタスクの、委譲先でない会話。端末の Claude Code は委譲元の記録が無いので、印のあるタスクに紐づけば lead として扱う。案内の末尾に、全案件で同じ既定の文（`Prompts/ja/lead-guidance.md`）と、案件の `leadInstructions`（空でなければ「案件「名前」の lead への追加の指示:」の後ろ）を続ける
  - lead の委譲先: 委譲元の会話のタスクに印のある会話。「人への問い」の行を、lead は判断しないので範囲・進め方・統合・タスクをまたぐ方針も含めて判断は自分のタスクの文書の `questions` で自分で問い、回答も自分で受け、lead（委譲元の会話）へは新しいタスクの切り出し・別のタスクへの転送・同じ変更をしているタスクの確認のときだけ `session_prompt` で送る案内に置き換える
  - 同じ案件に lead の印のタスクがある、lead でも lead の委譲先でもない会話: 「人への問い」の行の次に、lead のタスクの番号と、新しいタスクの切り出し・別のタスクへの転送・同じ変更をしているタスクの確認のときだけ `task_get` で lead の会話を確認して `session_prompt` で送り、判断の問い（統合・タスクをまたぐ方針を含む）は自分のタスクの文書で問う案内を足す（`MachineState.boardLead`。lead が通知なしで起こした会話は委譲元の記録を持たないので、委譲先の案内が届かない）
  - 印の無いタスクの会話と、委譲元が lead でない委譲先は今までどおり
- 定期起動・オーケストレーターの会話には lead への指示を案内しない（定期起動の回は、印のあるタスクに結ばれても `leadRole` が `none`）

### タスクの状態の文

会話が、タスクが何を待っているか・どこまで進んだかを短い文で書く。

- 会話は MCP の `task_status`（`TaskUpdateRequest.status`）で書く。改行なしで 20 文字まで、空で外す
- `task` の列 `statusText`・`statusConversationId`・`statusSetAt`（migration v53）に持つ
- 次のときに外す
  - 書いた host の会話が終了したとき（`ConversationService.onClose`）
  - タスクを完了・見送りの列に移したとき
- lead が文を書き換えずにツールを使ったターンの終わりに、Stop hook が確認を積み、次の発言の UserPromptSubmit の `additionalContext` で、文がまだ正しいかを確認させる（`HookService.noteStatusCheck`・`promptContext`）
  - 同じ文（`statusSetAt`）については会話ごとに 1 回だけ。Stop の block で返すと、モデルは「変えていません」の返答を書かずにターンを終えられないため
  - 端末の Claude Code には、印のファイル（`FeedbackMarkers`）を置いて `hook prompt` を呼ばせる

### 作業項目のまとまりと番号

- migration v44 で `workItem` に `groupName`・`code` を追加した（どちらも既定は空の文字列）
- API と MCP の欄は `group`・`code`
  - `work_add`・`work_update` は空の文字列で外す
  - `work_list`・`task_get` は「M3.6 題」と `group: M3` の形で返す
- 作業項目の欄は、まとまりごとの進みを表示する
- 概況の計画の部品は `WorkPlan.groups` でまとまりを計画の順に並べる
  - まとまりの中は、作業中・待ち・着手できる・未着手・済み・見送りの順にする
  - 最初の済んでいないまとまりを、今のまとまりにする

### 済ませた手作業

会話が利用者に手作業を頼み、利用者が済ませたことを会話に届ける仕組み。

1. 会話は作業項目を手作業待ちにする（`blockerKind` が `manual`、頼む文は `blockerText`）
2. 受信箱に手作業の依頼が表示される（id `manual/<項目の id>`。終わったタスクの分は出さない）
3. 利用者が［対応済みにする］を押すと、アプリが `POST /v1/work/{id}/finish` を呼ぶ
4. `Store.finishManualWork` が項目を作業中に戻して待ち理由を削除し、頼んだ文を `finishedRequest`・`finishedAt` に写して 204 を返す
5. 済ませた分は、回答・レビューと同じ未受領の束（`FeedbackBundle.finishedWork`）に入り、同じ 3 つの道で届く（下の「届け先」）

細部:

- 手作業待ちでない項目（会話が先に動かした・2 回押した）は 409
- migration v42 で `workItem` に `finishedRequest`・`finishedAt`・`finishDeliveredAt`・`finishDeliveryAttempts` を追加した
- 届け先はタスクの lead
- 文は「taskboard で手作業を済ませました（#番号）。」から始まり、作業項目ごとに題と頼んだ文を並べる。1 行目の印は `<!-- taskboard: finished task=N work=M -->`
- Stop hook の待ちの見直しの依頼は、手作業待ちを対象にしない（利用者が済ませるまで、会話は待ちのままでよい）

## 文書・質問・レビュー

会話が人に読ませて判断を求める仕組み（kairan の置き換え）。文書に質問と送る文面を付け、人の回答・承認・コメントを会話に届ける。

### 文書と版

- 文書はタスクに属し、`(taskNumber, name)` で一意。同じ名前への publish は新しいリビジョンになる
- 利用者が一覧で畳んだ文書は `doc.hiddenAt`（migration v54）に持ち、`Document.hidden` で配る
  - publish はこの列を書かないので、新しい版を載せても畳んだまま残る（毎日書き換える報告を一覧に戻さないため）
- 修正前と修正後の対比は `doc_publish` の `changes`（id・title・context・before・after）で渡す
  - 1 文書に 20 件まで、before と after は 4,000 字まで
  - 印 `<!-- change: id -->`（`data-change`）の位置にアプリがその場で描く。幅があれば左右、640px 以下は上下に並べ、共通の頭と尻を除いた部分に印を付ける。答えは返さない
  - 版の一部なので、migration v51 の `docRevision.changes`（JSON）に版ごとに持つ。省略はその版に対比が無いことを表す
  - `GET /v1/docs/{id}/content` の `changes` で配る

### 本文の印

本文に印を置くと、アプリはその位置に質問か送る文面の欄を描き、印の無いものを本文の末尾にまとめる。

- markdown は `<!-- ask: q1 -->`・`<!-- draft: id -->`、HTML は `data-ask="q1"`・`data-draft="id"` の属性。どちらの形式でも 4 形を読む
- 印の読み方は Kit の `DocMarkers` の 1 か所にある（markdown は fenced code と backtick の中を読まない）
- `Store.publish` は印を照合し、無い id を指す印と同じ印の重複を 400 で断る
  - 照合の相手は、`questions`・`drafts` を渡せばそれ、省けば今ある質問（本文と一緒に載せた最新の束）と文面
- 印が指すのは、`doc_publish` の `questions` で本文と一緒に載せた束だけ（migration v48 の `ask.inBody`）。`ask_user` で既存の文書に付けた束は本文の末尾に出る

### 質問

- 質問は必ず文書に付く。1 文書に未回答は 1 束で、内容が同じ再 publish では束を再作成しない
- `ask_user` は、既存の文書に質問だけ付けるとき以外 `context` を必須にする（前提の無い質問を作らせないため）
- MCP の `ask_user` は、publish 済みの文書名を渡されると `POST /v1/docs/{id}/asks`（本文を変えずに質問だけ付ける）を使う
- タスクを終端の列（完了・見送り）に移すと、未回答の質問は取り下げになる（`Store.updateTaskCancellingAsks`。API と PR の追随の両方）

### 文書の送る文面

- `doc_publish` の `drafts`（id・title・to・body・checks）で文書に送る文面を付ける
  - 欄と予算は概況の部品の送る文面と同じ（下の「予算と書式」）。1 文書に 8 件まで
  - 省略は今ある文面に触らず、空配列は全部外す
- migration v48 の `docDraft` に持ち、文書と一緒に cascade で消える。`Document.drafts` で state と `doc.updated` に載る
- 本文の変わらない文面は、再 publish しても承認を残す。変わった文面は承認を外して待ち直す
- 承認から届くまでの流れは、下の「会話が置く部品」の「送る文面」と同じ経路を通る

### 文書の欄からの送信

- `POST /v1/docs/{id}/submit {askID?, answers, approvals: [{draftID, body}]}` が文書の欄の［送信］
  - その文書の質問の回答と送る文面の承認を 1 つの書き込みで記録し、送った後の文書を返す
  - 回答も承認も無い送信と、どれか 1 つでも断られる送信は、何も書かずに断る
  - 会話には同じ未受領の束から 1 通で届く

### 答えずに閉じる

利用者が答えずに閉じた判断待ち（`docs/ux-principles.md` の「不要にする」）は、理由を選んだときだけ会話に知らせる。選ばずに閉じたら何も送らない。

- 質問は `ask.status = cancelled`
- 送る文面は `docDraft.closedAt`・`panelPart.closedAt`（migration v55）
  - `DocDraft.closedAt`・`PanelPart.closedAt` で配り、`openDrafts` から外れる
  - 会話が本文を書き換えると、承認と同じく外れて待ち直す
  - 閉じた文面への承認は書かない
- レビュー依頼は行の削除で持つ
- 口は `POST /v1/asks/{id}/cancel`、`POST /v1/docs/{id}/drafts/{draft}/close`、`POST /v1/tasks/{n}/panel/parts/{id}/close`、`DELETE /v1/tasks/{n}/review-request`。どれも済んだものには何もしない
- 理由は 4 つの口で共通の `?reason=handled`（自分で対応した）・`?reason=unneeded`（不要になった）。知らない値は 400。省くと今までどおり何も送らない
  - 理由つきで閉じると、閉じる書き込みと同じ transaction で `judgmentNotice` に 1 行書く（migration v56。下の「判断待ちの知らせ」）
  - MCP の `ask_cancel`（会話が自分で取り下げる）は理由を渡さない

### 判断待ちの知らせ

利用者が理由を選んで閉じた判断待ちと、問いの説明の求めを、回答と同じ未受領の束（`FeedbackBundle.judgments`）で会話に届ける。

- 説明の求めは `POST /v1/asks/{id}/explain {questionID}`。問いは開いたまま残し、204 を返す
  - open でない質問は 409、束に無い問いの id は 400
  - 同じ問いの求めが届く前に重ねて押されたら、行を書き足さない
- 表は migration v56 の `judgmentNotice`（`Store+JudgmentNotices`）
  - 列は `taskNumber`（タスクと cascade）、`kind`（`closed`・`explain`）、`reason`、`target`（`question`・`draft`・`review_request`）、`subjects`（問いの文・文面の題・レビュー依頼の添え書きの JSON の配列）、`docName`、`askId`、`questionId`、`requesterSessionId`、`createdAt`、`deliveredAt`、`deliveryAttempts`
  - 閉じた元の行は消えたり書き換わったりするので、届ける文に要る題と届け先（元の行の `requesterSessionId`）を写しておく
  - 受領・再試行は回答と同じ列の扱い（`FeedbackItem.judgment`）で、届け先も同じ規則で決める（下の「届け先」）
- 止まった会話を起こすかは種類で分ける
  - 閉じた知らせだけの束は `DeliveryKind.closedJudgment` で届け、止まった会話も止まった TUI の lead も起こさない。会話が次に動いたとき（入力待ちに入った・再開した・Stop hook・`feedback_list`）に渡る
  - 説明の求めは回答と同じ `feedback` で、止まった会話も起こす（利用者が返事を待つため）。閉じた知らせが同じ束にあれば一緒に届く
- 文は「taskboard で判断待ちを閉じました（#番号）。」と「taskboard で問いの説明を求めました（#番号）。」から始まる。1 行目の印は `<!-- taskboard: judgment_closed task=N -->` と `<!-- taskboard: explain task=N ask=M -->`
  - MCP の instructions は、閉じた知らせを利用者の判断、説明の求めを利用者の依頼として扱うと書く

### レビューとコメント

- 人のコメントと返信は、レビューを送るまで下書きで、送るとセッションに届く
- コメントは `GET|POST /v1/docs/{id}/comments`、`PATCH|DELETE /v1/comments/{id}`、`POST /v1/comments/{id}/reply|resolve|reopen`
- レビューは `GET|PATCH /v1/tasks/{n}/review` と `POST /v1/tasks/{n}/review/submit`、レビュー依頼は `POST /v1/tasks/{n}/review-request`
- コメントと返信を変えると `doc.updated` が出る。`Document` の `openComments`・`draftComments`・`replyCount`（返信の数）のどれかが変わると、開いている文書の画面がコメントを読み直す

### 届け先

回答・レビュー・承認・済ませた手作業は、同じ未受領の束から 3 つの道で会話に届く。

1. 頼んだ会話が host の会話なら、daemon が生成の合間に人の発言として入れる（[会話](conversations.md)）
   - 文は Kit の `FeedbackText.forPrompt` で作り、「taskboard で質問に答えました（#番号）。」から始まる
   - 質問ごとの選択と補足、レビューの総括とコメント（commentId 付き）を並べる
   - 上限に収まらなければ、レビューから項目ごとに落として「feedback_list で取ってください」と添え、載せた分だけ受領済みにする
2. taskboard の外のセッションは、Stop hook の claim → stderr（10,000 文字まで。切ったら ack しない）→ ack で届く
3. ターンの途中は、PostToolUse・UserPromptSubmit の hook の待たない claim → `additionalContext` → ack で届く
   - hook が claim してから 30 秒は、その分を会話に入れない

頼んだ会話が決まっていない分:

- 届け先はタスクの lead（`TaskDeliveryTarget`。[連携](integrations.md)）
- lead が止まった会話なら起こして入れる。止まった TUI なら会話で戻し、空いたら入れる
- 頼んだセッションか lead のセッションが taskboard の外（端末・デスクトップアプリ）で動いていれば、会話で戻さず、次の hook に任せる
  - 動いているかは、Claude Code が動いている間だけ置く `~/.claude/sessions/<pid>.json` と、その pid のプロセスで見る（`ClaudeLiveSessions`）
  - Stop hook の待ち（1 時間）が切れた後に答えた分は、そのセッションで次に発言したときに届く
  - 取りに来ないままセッションが終わったら、5 分ごとの見直しで会話で戻して届ける
- 会話で戻せない TUI には入れず、次の Stop hook の claim か feedback_list で取る
- Stop hook が待っていればそちらに任せる（待ちを解いてから claim が置かれるまでの間も、lead に入れない）。入れている間の分は hook の claim に載せない

hook と API:

- `POST /v1/hooks/stop` の応答は `{task, messages, reminder?}`。`feedbackViaPane` も載るが常に false
- 束の受け取りは `POST /v1/feedback/claim|ack` と `POST /v1/tasks/{n}/feedback/take`

### 文書の API と出来事

- 文書: `GET|POST /v1/tasks/{n}/docs`、`GET|PATCH|DELETE /v1/docs/{id}`（PATCH は `{hidden}` で畳む・戻す）
- 版: `GET /v1/docs/{id}/revisions`、`GET /v1/docs/{id}/content?rev=`（版の `externalHosts` を含む）
- 元のファイル: `GET /v1/docs/{id}/source`（daemon の token だけ）
- 質問: `POST /v1/docs/{id}/asks`、`GET /v1/tasks/{n}/asks`、`POST /v1/asks/{id}/answer|cancel`
- events に `doc.updated` / `doc.removed` / `ask.updated` / `review_request.updated` / `review_request.removed`

## 会話が置く部品

主に lead の会話が、会話の流れからは読みにくい状態を、タスクの画面に部品（概況）として置く。

- MCP の instructions と SessionStart の案内には置き方を書かない。tool の説明に「普通のタスクでは置かない。人に頼まれたら置く」と書いてある
- 会話は次の 2 つで登録する
  - `panel_set`（`PUT /v1/tasks/{n}/panel {parts, requester}`）: 部品の配列で置き換える。空の配列で外す
  - `panel_update`（`POST /v1/tasks/{n}/panel/parts {part?, remove?, position?, requester}`）: id で置き換えるか加える
- 部品は `PanelPartSpec`（`id`・`kind`・`place`・`bind` と、種類ごとの欄を同じ階層に並べた JSON）
  - 種類は gauge・table・plan・diagram・chart・draft・html
  - 欄は Kit の `Panel.swift` と、会話へ送る説明の `Prompts/ja/panel-parts.md` にある

### 保存と古さ

- 表は migration v45 の 3 つで、タスクと一緒に cascade で消える
  - `panel`: タスクごとのターン数
  - `panelPart`: 中身の JSON、更新の時刻とそのときのターン数
  - `panelAnswer`: 送る文面の承認
- 中身の変わらない部品は、置き換えても時刻とターン数を残す
- ターン数は、概況のあるタスクに紐づいたセッションの Stop hook のたびに 1 増える（`Store.notePanelTurn`）
- 紐づけの無い部品で、ターン数が 2 以上離れたものを古い部品とする（`OverviewPanel.isStale`）

### 予算と書式

- `PanelValidation.check` を Store の書き込みの入口（`setPanel`・`updatePanelPart`）で、置き換えた後の部品の全部に 1 回だけ当てる
  - MCP は daemon の HTTP を呼ぶので同じ判定を通る
  - 超えた登録は 400 で、部品は変わらない
- 置く場所（`place`。Kit の `PanelPlace`）ごとの数と種類

| place | 位置 | 置ける種類 | 数 |
|---|---|---|---|
| band | タスクの見出しの下の 1 行 | gauge | 4 |
| head | 会話の一覧の上 | table・plan・diagram・chart・html | 1 |
| composer | 入力欄の上 | draft | 2 |
| side | 右の欄 | head と同じ | 1 |

- `place` を省いた部品は head として読む。spec は JSON の文字列で持つので migration は無い
  - 計器と送る文面は place を書かないと断られ、誤りの文にその種類を置ける場所が出る
- 中身の予算は `PanelBudget`
  - 表: 5 列・50 行。セルと列の見出しは 1 行 20 字
  - 図: 項目 12 個・辺 20 本
  - グラフ: 4 系列、点は全部で 50 個
  - 送る文面: 本文 4,000 字・宛先 200 字・検査 8 個
  - 自由の部品（HTML）: 1 個 20,000 字
  - 名前 40 字・値 20 字・題 60 字・補足 120 字
  - id は英数字と `._-` で 40 字
- 画面は 8 行を超えた表を「ほかN件」に折りたたむ

### 自由の部品（HTML）

- 次のものは誤りで返す
  - `<script`・`on…=` の属性・`javascript:`
  - 外部の読み込み: `<link>`・`<iframe>`・`<object>`・`<embed>`・`<base>`・`meta http-equiv`・`@import`、`src`/`srcset`/`poster`/`background`/`data`/`action` の http(s) と `//`、`url(http…)`
- 押して開く `<a href>` は通す
- style の属性と要素・`color` 属性に、色（#hex・rgb・hsl）か余白（margin・padding・gap の px・pt・rem・em）を直接書いた箇所は、受け付けたうえで注意を返す（`PanelWriteResult.warnings`。`panel_update` は置き換えた部品の分だけ）
- アプリは文書と同じく外部の読み込みを拒否する WKWebView に載せる（`PanelHTMLPage`）
  - ChatPalette・Space・Radius の CSS 変数（`--tb-text`・`--tb-space-row` など）を付ける
  - 基本のクラス（`tb-h`・`tb-table`・`tb-gauges`・`tb-gauge`・`tb-badge`・`tb-muted`・`tb-row`）を付ける

### 紐づけ先

部品の値を state から導く仕組み。紐づけた部品は値を持たないので古くならない。

- `bind {source, group}` の source
  - work: 作業項目。`group` でまとまりを選ぶ
  - links: リンクした PR・issue・Jira の状態・CI・レビュー
  - children: このタスクの会話が起動した会話の、別のタスク
  - watches: 監視
  - questions: 未回答の文書の質問と会話の問い
- gauge・table・plan に付けられる。plan は work だけ
- 値は Kit の `MachineState.resolve` が state から導く
  - アプリは fleet の state に当てる
  - `GET /v1/tasks/{n}/panel`（`{panel, resolved}`）は、daemon が配っている state に同じ関数を当てる

### 送る文面

会話が置いた文面を人が承認し、承認した本文で会話に送らせる仕組み。

- 承認待ちの文面の出る場所
  - 部品の文面: アプリの入力欄の上（composer）と、受信箱の対応待ち（id `draft/<タスク>/<部品>`）。質問と同じ種類で鳴らし、終わったタスクの分は出さない
  - 文書の本文に置いた文面（上の「文書の送る文面」の `drafts`）: 本文の欄と受信箱（id `docdraft/<文書>/<文面>`）
- 部品の［承認］は `POST /v1/tasks/{n}/panel/parts/{id}/approve {body}`
  - body は人が編集した本文。同じ本文への承認は 1 回だけ
  - `panelAnswer` に書き、回答・レビューと同じ未受領の束（`FeedbackBundle.drafts`）で登録した会話へ届ける
- 文書の欄の［承認］は印を付けるだけ。文書の下の帯の［送信］（`POST /v1/docs/{id}/submit`）で質問の回答と一緒に送る
  - 承認は `panelAnswer` に同じ形で入る。migration v48 で文書の名前の `docName` を追加した（文書を削除しても届けるまで残る）
  - そのため、未受領の束・届け方・再試行は部品の文面と同じ経路を通る
- 届く文
  - 「taskboard で送る文面を承認しました（#番号）。」から始まる
  - 部品の id・宛先・承認した本文（編集したかどうか）と、承認した本文で送信する指示を並べる
  - 1 行目の印は `<!-- taskboard: draft task=N part=… -->`
  - 文書の文面は同じ見出しで始まり、文書の名前と「送ったら drafts から外して doc_publish で更新する」指示を添える
- 会話が本文を書き換えると承認は外れ、承認を待ち直す

### 出来事

- `panel.updated`（`OverviewPanel`）と `panel.removed`（`TaskKey`）
- `task_get` は部品ごとの id・種類・場所・更新の時刻・紐づけ・古さ・承認の有無を返す

## 受信箱

daemon は受信箱を持たず、アプリが state から導く。

### 対応待ちとお知らせ

- 対応待ち
  - 未回答の質問
  - レビュー依頼
  - blocked のセッション
  - 自分の番の PR: 人からレビューを頼まれた PR と、タスクにリンクした PR の CI 失敗・修正依頼・bot からのレビュー依頼
    - 作者が bot かは、検索の `author { __typename }` が `Bot` かで決め、`PullRequestSummary.authorIsBot` に持つ
- お知らせ: 24 時間以内に更新された文書、PR の変化、PR を取れないアカウント
- 作業項目の承認・回答待ちは受信箱に表示せず、カードの待ち理由に表示する
- `ask_user`・`doc_publish` の `work_item` で質問に結んだ作業項目は、質問を載せると回答待ちになり、回答か取り下げで作業中に戻る（`ask.workItemId`、migration v39）
- 対応待ちが増えると、アプリはローカル通知を送る

### 非表示と既読

対応待ちの［非表示］とお知らせの「既読にする」を、全部の端末で統一する仕組み。

- 項目のマシンの daemon の `inboxDismissal` 表（migration v15）に `(itemID = InboxItem.localID, revision)` で記録する
- `StateSnapshot.inboxDismissals` と `inbox.dismissals_updated`（全部を置き換える）で全部の端末に配る
- 口はどれも記録の全部を返し、端末の token でも呼び出せる
  - `POST /v1/inbox/dismiss {"items":[{"itemID","revision"}]}`: 同じ項目は置き換える。1 回 500 件まで
  - `POST /v1/inbox/restore {"itemIDs":[…]}`
  - `GET /v1/inbox/dismissals`
- 項目の今の revision（`InboxItem.revision`）が記録と同じ間だけ隠し、変わったら再び表示する
  - revision は、応答待ちになった時刻・レビュー依頼の時刻・PR の更新時刻と理由・取得の失敗の文
  - 質問とお知らせは id に束・版・回が入っているので空
- 30 日より古い記録は、書き込みのときに捨てる
- APNs は記録を見ない（非表示にする前に送った通知も取り消さない）

## 文書の本文の外部の資源

- 文書の本文は WKWebView で描き、外部リソースは content rule list で全部拒否する（script は動く）
- markdown は swift-markdown で HTML にする
- publish は本文から外部の資源のホストを集めて版に持つ（Kit の `DocExternalHosts`）
  - 対象は https だけ。`src`・`srcset`・`poster`・`a`・`area` 以外の `href`・`url()`・`@import`、markdown の画像と参照の画像
  - markdown のコードの中は読まない
  - migration v49 の `docRevision.externalHosts` に持つ。それより前の版も migration で集めた
  - `GET /v1/docs/{id}/content` の `externalHosts`（空なら書かない）で返す
- アプリはホストがあれば帯を表示し、利用者が［読み込む］を押した文書だけ規則を外して描く
  - 許したホストはその端末に文書ごとに覚え、daemon には持たない
- 元のファイルのパスは `GET /v1/docs/{id}/source`（`{path}`。daemon の token だけ、端末の token は 403）
  - 同じ Mac のアプリだけが［Finderで表示］［エディタで開く］に使う

文書の切り替えと閉じ方（`DocumentSequence`・`DocumentEscape`）は [app/documents.md](../app/documents.md)。

## 作業ディレクトリと worktree

### 作業ディレクトリの候補

- `GET /v1/workdirs` は `{"bookmarks":[{"id","path","createdAt"}],"recent":[…]}` を返す
  - 最近使ったものは、タスクに結んだ会話の cwd を新しい順に 8 件。重複とホームは除く
- ブックマークは `POST /v1/workdirs/bookmarks {"path"}`（同じパスは 1 件）と `DELETE /v1/workdirs/bookmarks/{id}`
  - `workdirBookmark` 表（migration v10）に持つ
- `GET /v1/workdirs/complete?prefix=` は、打ちかけのパスの続きになるディレクトリを返す
  - `~/` か `/` で始まる入力だけを受ける
  - 最後の `/` までを親、後ろを名前の頭として、大文字と小文字を区別せずに比べる
  - `.` で始まる名前は、`.` を打ったときだけ返す
  - 入力と同じ書き方で、末尾の `/` は付けず、20 件まで
- アプリは Mac では入力欄の候補（`textInputSuggestions`）、iOS では欄の下の行に表示する

### 使っていない worktree の一覧と削除

`WorktreeCleaner` が受け持つ。端末の token でも通す。

- `GET /v1/worktrees` は `{"worktrees":[{path, repo, branch?, base?, users:[{kind: conversation, id, title?}], blockers:[{kind, count?}], hasWorkspace}]}` を返す
  - `blockers` が空なら削除できる
  - `hasWorkspace` は常に false
- `POST /v1/worktrees/remove {"paths":[…]}` は `{"results":[{path, outcome: removed|refused|failed, blockers, branch?, branchDeleted, message?}]}` を返す

### 探す repo

- 次の場所から `git worktree list --porcelain -z` で取得する。先頭の 1 件が本体で、同じ repo は 1 回だけ
  - 会話の記録の cwd
  - 作業ディレクトリのブックマークと最近のもの
  - worktree の置き場の下の `<repo>/<branch>`（`~/.taskboard/worktrees` と `~/.herdr/worktrees`）
- ここに無い repo の worktree は出ない

### 削除できない理由

`blockers.kind` の値:

- `main`: repo の本体
- `locked`
- `inUse`: 終了していない会話の cwd がその下にある。止まった会話も数える
- `uncommitted`: 追跡しているファイルの変更
- `untracked`: 追跡していないファイル。`.gitignore` で除かれたものは数えない
- `unpushed`: どの remote の ref にも無いコミット
  - upstream が無ければ `--not --remotes` で数えるので、切ったばかりで増えていないブランチは未 push にならない
- `unmerged`: 比べ先に含まれていないコミット
- `noBase`: 比べ先が決まらない
- `noBranch`: detached HEAD
- `missing`: ディレクトリが無い・prunable
- `unknown`: git が答えられなかった項目があった。削除できる側に倒さない

### 比べ先

- 比べ先（`base`）は、次の順で最初に当たる ref
  1. ブランチの upstream が別の名前のブランチ（`origin/develop` から切って追跡している）
  2. `origin/develop`・`origin/main`・`origin/master`
  3. ローカルの `develop`・`main`・`master`
- 自分と同じ名前のものは使わない
- 案件の `mergeTarget` は列（`deploying`・`done`）で git のブランチではないので使わない
- squash merge したブランチは `base` に入らず、`unmerged` のまま削除できない（安全側）

### 削除の手順

- パスごとに、worktree の根のパスであることと、使っているセッション・git の状態を今の値で読み直して判定する（一覧の判定は引き継がない）
- 削除できるものだけ `git worktree remove <path>`（`--force` を付けない）で削除し、続けて `git branch -d`（`-D` は使わない）を回す
- 結果
  - ブランチの削除を git が断ったら、worktree は消えたまま `outcome: removed`、`branchDeleted: false`、`message` に git の文
  - worktree の削除を git が断ったら `failed` と `message`（その文をそのまま）
- 1 件ごとに結果を返し、1 件の失敗で残りを中断しない

## `/` の候補の一覧

- `GET /v1/commands?cwd=` は `[{"name","description","kind":"skill|command|builtin","scope":"user|project|builtin"}]` を返す
- 集め方
  1. daemon のマシンの `skills/<名前>/SKILL.md`（frontmatter の `name`・`description`。`user-invocable: false` は除く）と `commands/<名前>.md` を集める
  2. 場所は `cwd` とその親（ホームの手前まで）の `.claude`、`~/.claude` の順。同じ名前は近い方を残す
  3. plugin の skill は読まない
  4. その後に、Claude Code の組み込みのコマンドと同梱の skill（`BuiltinSlashCommands`、`kind: builtin`）を、同じ名前の無いものだけ追加する
- 組み込みは公式の commands reference（https://code.claude.com/docs/en/commands）から写した固定の一覧で、版が上がったら追加する。削除済みと条件付きで出ないものは持たない
- アプリはこの口を読まない
  - 会話の `/` の候補は `GET /v1/conversations/{id}/commands`（[会話](conversations.md)）
  - プロセスから受けた一覧が無い Claude Code の会話には、ここと同じ集め方の skill と command を返す
