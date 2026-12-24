# 自動実行

人が画面にいないときも、daemon は会話を起こして仕事を進めさせる。仕組みは 4 つある。

- 定期起動: 決めた規則で、毎回新しい会話を起こす
- 起こす予定（wake）: 決めた時刻に 1 回、既にある会話かタスクの lead に文を入れる
- 見張り: GitHub の PR・issue・repo・タグか、このマシンのコマンドの結果を見て、動きがあれば会話に知らせる
- オーケストレーター: 1 台に 1 つ常駐し、人の指示を待つ会話

どれも会話は host の会話（[会話](conversations.md)）で動かし、文を入れるときは人の発言として入れる。会話の 1 行目の印の形も [会話](conversations.md) に書く。

## 定期起動

決めた規則で会話を起こし、巡回や定型の作業をさせる。

### 規則と見回り

- 規則は cron か `intervalMinutes` のどちらかで決める
  - cron は 5 フィールドで、`* , - /` を使える。日と曜日を両方絞ったら OR で読む
  - `intervalMinutes` は 5 分以上
- daemon は 20 秒ごとに、期限の来た定期起動を見る（起動の直後は 5 秒待つ）
- 各回は、`scheduleRun` に記録してから会話を起こす
- 同じ予定時刻の回は UNIQUE で 1 回だけ作る
- 「今すぐ実行」は、下の「起こさない条件」を確認しない

### 回の会話

- 各回は host の会話で動かす（claude も codex も）
  - 引数は会話の項目に読み替える（`ConversationService.launchRequest`。[会話](conversations.md)）
  - 役目は `schedule`、題は定期起動の名前
- 会話の id は回の id から決める
  - `taskboard-schedule-run:<回の id>` の SHA-256 から作る UUID（`StableUUID`）
  - 回を記録する書き込みで `scheduleRun.conversationId`（migration v19）にも書き込む
  - 同じ回の 2 つ目の会話は、会話の表の主キーが断る
- 最初の発言の uuid も回から決める（`taskboard-schedule-prompt:<回の id>`）
- 引数を読み替えられないか、会話を起こせなければ、回を失敗（`stage: failed`）にする
  - 理由は `scheduleRun.failure`（migration v11）に書く
- 各回の段階は、`failure` があれば失敗、会話の記録があれば done

### 回の失敗

- daemon が起き直したら、起動の前 1 時間に記録した会話の回を見直す
  - agent host に繋がるのを 120 秒まで待ってから見る
  - 会話の記録が無い回と、最初の発言を受けていない回は「起動の途中でTaskboardが停止しました」で失敗にする
  - その会話は停止し、起こし直さない
- 最初のターンが error で終わった回は「実行がエラーで終わりました（<stop reason>）」で失敗にする
- 利用枠の上限で断られた回は、戻るのを待たずに「利用枠の上限で止まりました」で失敗にする
  - 待つと、その間ずっと回の会話が停止せずに残るため

### 起こさない条件

期限の来た回を起こす前に、次のどちらかに当たれば起こさず、スキップの理由として記録する。

- 回線が無い: 「ネットワークに接続していないため、接続してから実行します」
  - 回線の有無は `NetworkPath` が `NWPathMonitor` の経路の状態で決める。自分からは通信しない
  - 最初の知らせが届く前は、繋がっているとみなす
- claude の回で、利用枠が尽きそう: 「利用枠が残り少ないため、戻ってから実行します」
  - マシンの利用枠の 5 時間・7 日の窓が、区切る閾値以上のとき
  - 上限か区切りで待っている Claude の会話があるとき

最後の回をこの理由で後へ回した定期起動は、理由が消えた最初の tick で、今の時刻の回を 1 回だけ起こす。後へ回した後に定期起動を変えたものは起こさない。

### 止まっていた間とスリープ

- 止まっていた間の回はさかのぼらず、最後の 1 回だけ起こす
  - 規則を変えたときと再開したときは、起点をいまに進める
- ふたを閉じたスリープの短い復帰（DarkWake）の間は、記録もしない
  - DarkWake は、IOPMrootDomain の `System Capabilities` にグラフィックのビットが無い状態（`SystemPower`）
  - 完全に起きた最初の tick で、その間に過ぎた最新の 1 回を起こす
  - DarkWake で起こした回はネットワークが無いまま止まり、`skip` で次の回まで飛ばしていたため
- 回が重なったとき、`skip` は前の回の会話が停止していなければ「スキップ」として記録だけ残す

### 回の会話を停止する

回の会話は、最初の発言を受けてターンを終え、静かになったら停止する（`ScheduledRunCloser`）。終わった後に読む人がいないので、`idleStopMinutes` を待たない。

- 静かとみなす条件は次のすべて
  - 空いていて、裏のタスクが 0 と分かっている
  - 問いが無く、答えている途中でない
  - どの接続も購読していない
  - 利用枠の上限で待っていない
  - daemon が起き直した後なら、控えを読み直して CLI と突き合わせ終えている
- 最後の条件は、daemon が引き継いだ会話を読み直しの前に空いている扱いにするために必要
  - 待たないと、走っている回を起き直した直後に停止していた
- 会話の様子が変わるたびと、60 秒ごとに見直す

### タスクとの結び付き

- 作るときに `newTask`（ボードと列）を渡すと、常設タスクを 1 枚作る
  - 各回のセッションはそのタスクに紐づく。回ごとにカードは作らない
- `PATCH /v1/schedules/{id}` の `newTask {"boardID","columnID"}` は、常設タスクを作って紐づけ直す
  - `taskNumber`・`clearTask` と同時には送らない
- タスクは省略できる。定期起動を削除しても、タスクとセッションは残る

### アプリと MCP

- アプリは 2 か所で定期起動を扱う
  - タスク画面の右の欄の「定期起動」: タスクに結んだもの
  - サイドバーのマシンの「タスクなし」: 結んでいないもの
- どの端末でも、読む・有効にする・今すぐ実行・各回を見る、ができる
- iPhone 以外では、作成・編集・削除もできる
  - 作成はタスク画面の［定期起動を追加］とマシンの右クリック
  - 会話の回の行には［会話を開く］がある
- カードに ⏱ を表示し、失敗した回は通知する
- MCP は `schedule_list` / `schedule_create` / `schedule_update` / `schedule_run`

## 起こす予定（wake）

決めた時刻に会話を起こし、文を発言として入れる（`WakeService`、migration v24 の `wake`）。

### 届け先

- 届け先は host の会話か、タスクのどちらか
  - タスク宛ては、その時刻の lead に届ける（`TaskDeliveryTarget`。止まった会話も候補。終了した会話は、ほかに終了していない lead の会話が無いときだけ候補）
- 止まっていれば `--resume` で起こしてから入れる
  - 人が停止した会話と終了した会話も起こす（`DeliveryKind.wake`）
  - 起こすと終了の印が外れ、一覧に戻る
- 止まった TUI の lead は、会話で戻してから入れる
- 届け先の会話の記録が消えていたら `failed` にする

### lead が居ないタスク

タスク宛てで lead が居なければ、案件の起動の既定で新しく起こす。

- 既定は `Board.launchDefaults` の kind・引数・cwd
  - kind と引数は、MCP の `session_start` で省いたときと同じ `LaunchChoice(defaults:)` で決める
  - 既定が無ければ `LaunchChoice.standard`
- cwd は `launchDefaults` → タスクに最後に結んだセッション → 予定を作ったところ、の順に取る
- 最初の発言は、予定の文の後に列の起動プロンプト（`PromptTemplate`）を付ける
- 会話の id は予定から決める（`taskboard-wake-conversation:<id>` の `StableUUID`）

### 届けるとき

- 見回りは 20 秒ごとと、会話が入力待ちに入ったとき
- DarkWake の間は届けない
- Mac が眠っていた間と daemon が停止していた間に過ぎた予定は、次に完全に起きた最初の回に届ける
  - 5 分より遅れたら、文に届けた時刻も書く
- 発言の uuid は予定の id と、待ち行列で取り消された回数から決める（`taskboard-wake:<id>.<回数>`）
  - 会話は受けた uuid を受け直さない
  - そのため、届けてから記録するまでに daemon が落ちても 2 回入らない

### 届けられない回

- 生成中・問いの待ち・起こせない、の回は、理由を `failure` に残して再試行する
  - 起こせなかった回は 10 分あける
- 最初の回から 24 時間届かなければ `failed` にする
- `failure` の文は、理由と 1 対 1 の決まった文（Kit の `WakeProblem`）
  - 文を変えると前の記録の読み方が変わるので、文は変えない
  - `wake_list`・`health` に出る
- アプリは文を表示せず、理由から原因と再試行の様子の文を組む（`WakeRow.note`）

### 届ける文

- 印の次の行は `[taskboard 通知] 予定 #<id>（<時刻>）の時刻になった`（Kit の `TaskboardNotice.wake`）
  - アプリは通知として折りたたむ
- 続けて `- 送り主: …` を置く。遅れたときは `- 遅れ: …` も置く
- 最後に「作成時の指示:」の下に、作ったときの文を置く
- 前の版の頭（`taskboard: 予定 #…`）も見分ける

### 仕掛けた会話の終了

- 作るときに、仕掛けた会話の終了（`closeConversationID`）を頼める
- その会話が静かになったら（`LiveConversation.isResting`）終了する
  - 画面に出ているかは問わない
  - tool の途中で停止すると返事が返らないので、ターンの後に終了する
- オーケストレーターの会話は終了の対象にできない

### API と MCP

- 届けた・取り消した・失敗した予定は 7 日で削除する
- `GET /v1/wakes`
- `POST /v1/wakes`（`WakeCreateRequest`）
  - 時刻はいまより後で 1 年以内
  - 届け先は `conversationID` か `taskNumber` の 1 つ
- `POST /v1/wakes/{id}/cancel`（`pending` だけ）
- `GET /v1/state` の `wakes` と、`wake.updated` / `wake.removed` で配る
- MCP は `wake_create` / `wake_list` / `wake_cancel`

## 見張り

決めたものに動きがあったら、届け先の会話を起こして知らせる（`WatchNotices`）。種類は `watch.kind` で分け、PR・issue・repo・タグ・コマンドがある。PR・issue・repo・タグの見張りは、GitHub の取得とリンクの知らせの比べ方を [連携](integrations.md) の「リンクの知らせ」と共有する。

### PR・issue の見張り

決めた GitHub の issue・PR を見張る（migration v25 の `watch`・`watchEvent`）。

#### リンクで済む見張りは作らない

- リンクの知らせと同じものを待つ PR の見張り（`WatchCreateRequest.coveredByLinkNotices`）は作らない
  - 条件: `events`・`tagPattern`・`once`・`expiresAt` が無く、`link` が false でない
  - かつ、届け先がタスク（届けるときの lead）か、そのタスクの今の lead の会話
- 代わりに PR をそのタスクにリンクし、`prompt` をリンクのメモ（`taskLink.note`）にする（`Store.linkInsteadOfWatch`）
  - 応答の `WatchCreated.watch` は空
  - ほかのタスクにリンク済みなら、今までどおり見張りを作る
- リンクの知らせは、動いたリンクにメモがあれば、最後に「作成時の指示:」の下に載せる

#### 取り方

- 取るのは `GitHubSync` の巡回で、有効な見張りの URL を 60 秒ごとに追加する
  - タスクのリンクと同じ URL は 1 回だけ取り、リンクの知らせと見張りの出来事の両方にする
  - rate limit の待ちも、リンクと同じものを使う
- 同じ動きが 2 通にならないよう、リンクの側の知らせを作らない場合がある（`Store.recordLinkSnapshot`）
  - 対象は、元の様子を取った見張りの届け先のタスクのリンク（会話宛てなら、その会話が結ばれたタスク）
  - 作らないのは、見張りが受ける種類の知らせだけ
  - 見張りの方は作ったときの文を持つので、見張りの方を残す
- 作ったときに 1 回取って元の様子にし（`syncWatch`）、それより前の動きは届けない
- 次からはリンクの知らせと同じ比べ方（`LinkNotice.diff`。自分のコメントとレビューは除く）で差を求める
- `events`（`LinkNotice.Kind`）で絞って `watchEvent` に残す
  - 空なら `tagged` 以外の全部
  - issue で選べるのは closed・reopened・comment
- 取れなかった回は理由を `error` に残し、取れたら削除する
  - gh が無ければ、作ったときに「gh が PATH に無い」
- `fetchedAt` は取るたびには配らない。`GET /v1/watches` が今の値を返す

#### PR をタスクに載せる

- PR の見張りは、作るときに届け先のタスクへその PR をリンクする（`Store.linkIfUnlinked`）
  - ほかのタスクにリンク済みなら追加しない
  - `WatchCreateRequest.link` が false なら追加しない
  - 結果は応答の `WatchCreated.link`
- Devin のように手元のブランチを通らない PR も、見張りを張ればタスクに載る
  - `devin_start` で起動したセッションの PR は、張らなくても載る

#### 届け方

- 届け先は会話か、タスク（届ける時点の lead。`TaskDeliveryTarget`）
- 止まった・終了した・人が停止した会話も起こす（`DeliveryKind.watch`）
  - 止まった TUI は会話で戻す
- タスクにセッションが 1 つも無ければ、新しく起こさずに、できるまで溜める
- 届けるのは、出来事を追加した直後・会話が入力待ちに入ったとき・60 秒ごと
  - 溜まった分は 1 通にまとめ、新しい 20 件まで載せる
- 発言の uuid は、見張りの id と出来事の id と取り消された回数から決める
  - 形は `taskboard-watch:<id>:<出来事の id>.<回数>`
- 印の次の行は `[taskboard 通知] 監視 #<id>（<repo>#<番号>）に動きがあった`（Kit の `TaskboardNotice.watch`）
  - 続けて `- 送り主: …`・`- 本文: 載せていない（…）`、「動き:」の下に出来事を置く
  - GitHub の本文は載せない
  - 作ったときの文（`prompt`）があれば、最後に「作成時の指示:」の下に載せる
- 前の版の頭（`taskboard: 見張り #…`）も見分ける

#### 終え方

- マージ・クローズして届けるものが無くなったら `finished`
  - タグを待つ見張りは、タグに含まれたことを届けたとき
- `once` で 1 回届けたら `delivered`
- `expiresAt` を過ぎたら `expired`。届けていない出来事も届けない
- 届け先の会話の記録が無ければ `target_missing`
- タスクを削除すると、そのタスク宛ての見張りも消える
- 終えた・取り消した見張りと届けた出来事は 7 日で削除する
- URL・届け先・種類が同じ有効な見張りを作ると、新しく作らずにそれを返す（`existing`）

#### API と MCP

- `GET /v1/watches`
- `POST /v1/watches`（`WatchCreateRequest`）
  - 応答は `WatchCreated` で、作ったときの様子 `snapshot` を添える
- `POST /v1/watches/{id}/cancel`（`active` だけ）
- `GET /v1/state` の `watches` と、`watch.updated` / `watch.removed` で配る
- MCP は `watch_create` / `watch_list` / `watch_cancel`

### repo の見張り

repo に新しく出た issue・PR を知らせる（`watch.kind` が `repo`、`LinkNotice.Kind.opened`）。

- `repo` は `owner/name`。github.com 以外は `host/owner/name`
- 知らせには作者と label の名前だけを載せ、題と本文は載せない
- `query` は gh の検索語で、1 行・256 字まで
  - `repo:`・`created:`・`sort:` は daemon が付けるので断る
- 取るのは `GitHubSync` の巡回の最後で、GraphQL の search（`RepoWatchSearch`）を使う
  - 作成順の昇順で 50 件、前の回から 10 分重ねて取る
  - 見た番号（大きい方から 500 件）で重なりを除く
  - 50 件を超えた回は、取った中でいちばん新しい作成時刻から、次の回で続きを取る
- 作ったときの 1 回（`syncRepoWatch`）は、今あるものを見たことにするだけ
- 自分（gh のアカウント）が作った issue・PR は知らせない
- 前の様子は `watch.snapshot` に持つ（次の回の作成時刻の下限と、見た番号）

#### 間隔と点

- 間隔はアカウントごとに `3600 × cost × そのアカウントの repo の見張りの数 ÷ 500` 秒
  - 60 秒より短くしない。1 時間に 500 点まで使う
- GraphQL の残りの点が 500 を切ったら、明ける時刻まで repo の見張りを取らない
- rate limit の待ちは、リンクと PR の一覧と共有する

#### 終え方

- マージ・クローズで終えることはない
- 終えるのは `once`・`expiresAt`・届け先が無いとき・取り消し
- repo・host・検索語・届け先が同じ有効な見張りを作ると、それを返す

### タグの見張り

マージした PR が、決めた形のタグに含まれたら知らせる（migration v26）。`events` に `tagged` を含めるか、`tagPattern` を決めた PR の見張りが対象。

- マージした PR の merge commit（`gh pr view` の `mergeCommit`）が、名前が `tagPattern` に合うタグに含まれたら `tagged` を届ける
  - `tagPattern` は glob（`*-prod` など）。省くと全部のタグ
  - `LinkNotice.detail` にタグの名前を設定する
  - `targetURL` はリリースの画面 `https://<host>/<owner>/<repo>/releases/tag/<タグ>`。リリースの無いタグでもタグの画面が開く
- マージ前は見ない。マージしても、含まれるまで終えない（クローズは終える）

#### 含まれたかの判定

- 取るのは `GitHubSync` の巡回で、repo ごとに GraphQL でタグをコミットの新しい順に 50 件取る（`TagWatch`）
- 見ていない型に合うタグを、古い順に `compare/{merge commit}...{タグのコミット}` で比べる
- 含まれるのは、`status` が `ahead` か `identical` のときだけ
  - `diverged` は別の線のタグで、含まれていない
  - develop と release の 2 本の線を持つ repo では、develop の PR が release ブランチのタグに対して diverged になる
- compare に失敗した回は見たことにせず、次の回に比べ直す

#### 見始めと終え方

- 見始めの回は、いちばん新しい型に合うタグだけと比べ、型に合うほかのタグは見たことにする
- そこで含まれていて、見張りを作る前から PR がマージされていたなら、前からの様子として届けずに終える
  - 含まれたタグは `Watch.tag` に持ち、MCP は作ったときにそう返す
- 1 つのタグに含まれたら届けて終えるので、後のタグで二重に届けない
- 見たタグの名前（型に合うものを 200 件まで）は `watch.tagState` に持つ
- 間隔と点は repo の見張りと同じ枠を使う
  - 数えるのは、repo の見張りとタグの repo の和
  - rate limit の待ちと、残りの点での停止も共有する

### コマンドの見張り

このマシンで決めたコマンドを回し、結果が条件に合ったら届け先へ知らせる（`watch.kind` が `command`、migration v36）。Claude Code の Monitor を、会話の外で回すもの。

- 回すのは `CommandWatcher`
  - 常駐するのは 5 秒ごとの見回りだけ
  - コマンドを回している間だけ子のプロセスがいる
- 作れるのは daemon の token（MCP・CLI）だけで、端末の token は 403
  - コマンドはこのユーザーの権限で動くため
- 作ったらすぐ 1 回目を回す

#### 指定する値

`WatchCreateRequest.command`（`CommandWatchSpec`）に次を渡す。

- `command`: 4,096 バイトまで
- `cwd`: 在るディレクトリの絶対パス。省くとホーム
- `condition` と `pattern`: 下の「条件」
- `intervalSeconds`: 前の回が終わってから 30〜86,400 秒（既定 60）
- `timeoutSeconds`: 既定 60 秒（上限 600）。`finishes` は 3,600 秒（上限 86,400）

#### 条件

- `succeeds`: 終了コードが 0
- `fails`: 終了コードが 0 以外か、打ち切り
- `matches`: 出力に `pattern` の正規表現が合う
  - 行ごとに `^` `$` が効く
  - 最初に合った行を添える
- `changes`: 出力と終了コードの SHA-256 が前の回と違う。1 回目は元にするだけ
- `finishes`: 1 回だけ回し、終わったら結果を届ける
  - `once` になり、間隔は持たない
  - 結果を記録したら、届くまで有効なまま待つ。その間は回し直さない
- `succeeds`・`fails`・`matches` は、前の回が合っていなかったときだけ届ける
  - 1 回目は、前の回が合っていなかったとみなす

#### 回し方

- 打ち切りは、プロセスグループに TERM を送り、5 秒後も残れば KILL
- `/bin/bash -c` で回す（`CommandProcess`）
  - 標準入力は `/dev/null`
  - 標準出力と標準エラーは 1 本にまとめる
  - 環境は、会話と同じログインシェルの環境
- 持つ出力は先頭から 1MB で、届けるのはその末尾 2,000 字
- 有効な command の見張りは 20 件まで、同時に回すのは 4 本まで
- DarkWake の間は回さない（`SystemPower.isFullWake`）
- 起こせなかった回は理由を `error` に残し、間隔をあけて回し直す
- daemon の停止（SIGTERM）では、回しているコマンドを停止する

#### 記録

- 前の回の様子（合ったか・digest・`finishes` を始めた時刻）は `watch.snapshot` に持つ
- 各回の結果（`Store.CommandWatchResult`）は `watchEvent.notice` に JSON で持つ
- `finishes` は、始める前に始めた時刻を書く
  - daemon が途中で起き直したら（この daemon で始めていなければ）、`interrupted` の結果を届けて終える

#### 知らせと表示

- 文は `[taskboard 通知] 監視 #<id>（コマンド）に動きがあった`
- 続けて、コマンドの 1 行目・作業フォルダ・条件を載せる
- 「結果:」の下に、新しい 3 回までの各回を載せる
  - 終了コードと秒数、合った行
  - 出力の末尾は、中の ``` より長い fence で囲む
- コマンド・条件・届け先が同じ有効な見張りを作ると、それを返す
  - 終わって届くのを待っている `finishes` は返さず、新しく作って回す
- `GET /v1/state` と `watch.updated` で、ほかの見張りと同じく配る
- アプリはタスクの［状態］の「監視」に表示する（題はコマンドの 1 行目、条件と間隔を添える）
- Kit は見張りを 1 件ずつ読み、知らない種類を飛ばす

## 子プロセス

daemon が回す子プロセス（`Subprocess.run`）は、パイプを握られても止まらないように終わらせる。gh の孫プロセスがパイプを握って、PR の取得が止まったことがあるため。

- 終了は `terminationHandler` で受ける
- 終了から 1 秒で閉じないパイプは、読むのをやめる
- timeout では terminate を送り、2 秒後も残れば SIGKILL を送る

## オーケストレーターの会話

オーケストレーターは、人の指示を待って動く会話で、1 台に 1 つ置く。

- host の会話で動かす
  - 役目は `orchestrator`、題は「オーケストレーター」
  - cwd はホームで、タスクに結ばない
- daemon を再起動しても host の会話は残るので、daemon は引き継ぐだけ

### 常駐

常駐（`OrchestratorKeeper`）は、agent host に繋がって会話を引き継いでから、30 秒ごとに見る。

- 設定の `orchestrator.enabled` が入っていて、会話が動いていなければ起こす
  - 設定の `agentArgs` を会話の項目に読み替える
  - 記録が無ければ新しく起こし、`OrchestratorInfo.startPrompt` を送る（役割と、人の指示を待つ案内。見回りはさせない）
  - 記録が止まっていれば、同じ会話を `--resume` で戻す（指示は送り直さない）
- 読み替えられないか、会話を起こせなければ、`lastError` に残す
  - `retryDelay`（300 秒）あけて再試行する
  - 設定を変えたら待たない
- 常駐を切ると会話を停止する。記録は残す

### API

- `POST /v1/orchestrator/start`（body は `LaunchRequest`）
  - 引数を会話の項目に読み替えて起こし、止まった記録があれば戻す
  - 動いていれば 409 `orchestrator_running`
- `POST /v1/orchestrator/restart`: 破棄して再起動する。body は `{}` か空
  - 古い会話を停止し、常駐と同じ中身の新しい会話を起こす（設定の `agentArgs`・`startPrompt`、`--resume` なし）
  - 古い会話が起こした委譲先の親を、新しい会話に移してから古い記録を削除する
  - 常駐を切っていても起こし、常駐の失敗の後の待ちも取り消す
- `POST /v1/orchestrator/prompt {"text"}`: 会話に送る
  - 止まっていれば起こし、生成中なら待ち行列に追加する
  - 会話が無ければ 409 `orchestrator_missing`
- 起こしている間と、破棄して再起動している間の指示は、終わるまで待たせる
- `GET /v1/orchestrator` と `orchestrator.updated` は `enabled`・`lastError`・`lastReply`・`conversationID` を返す
  - `StateSnapshot.orchestrator` にも載る
- `lastReply` は、会話のターンが終わって空いたときの最後の応答（メモリだけ）
  - transcript の最後の user の発話（tool の結果を除く）より後の assistant の文を、2000 字まで持つ

### アプリ

- アプリはオーケストレーターの画面で会話を表示する。画面はサイドバーのマシンの行の印から開く
- 止まっている会話は、利用枠の上限の後に続きを送る予定があるときだけ表示する
- タスクなしの画面からは外す

## マシンの設定

マシンごとの設定は `setting` 表に持つ（値は JSON）。行が無ければ Kit の `MachineSettings.defaults` を使う。

- `GET /v1/settings`
- `PATCH /v1/settings {"orchestratorEnabled"?, "orchestratorAgentArgs"?, "idleStopMinutes"?, "usagePauseFiveHourPercent"?, "usagePauseSevenDayPercent"?, "noticeWaitSeconds"?, "noticeImmediateKinds"?, "excludedFolders"?}`
  - 省略した項目は変えない
  - `idleStopMinutes` は 0 / 30 / 60 / 120 / 240 のどれか。ほかは 400
  - 区切る使用率は 1〜100。外れたら 400
  - `noticeWaitSeconds` は 0〜900。外れたら 400
  - `noticeImmediateKinds` は `delegate`・`link`・`watch`・`wake` の一覧で、渡した一覧で置き換える
  - `excludedFolders` は除外するフォルダの一覧で、渡した一覧で置き換える。`~/` は daemon が展開し、末尾の `/` と重複を除く。絶対パスでなければ 400 `folder_path_invalid`、足したパスにフォルダが無ければ 400 `folder_not_found`（打ち間違えると、除外できたように見えて効かないため。前からあるパスは、フォルダが消えていても残せる）
- 区切る使用率は `MachineSettings.usagePause` で返す
- 知らせのまとめ方は `MachineSettings.noticeBatching`（`waitSeconds` 既定 180、`immediate` 既定 `wake`）で返す。動きは [conversations.md](conversations.md)「知らせをまとめる」
  - 行の鍵は `noticeBatching`。前の版の行（鍵の無い設定）は既定で読む
- 除外するフォルダは `MachineSettings.excludedFolders`（既定は空の一覧）で返す。何を止めるかは [integrations.md](integrations.md)「除外するフォルダ」
  - この設定を知らない前の daemon は返さない（nil）。アプリと MCP は、空と見なさずに更新を案内する
- MCP は `settings_get`・`settings_update`（`usage_pause_five_hour_percent`・`usage_pause_seven_day_percent`・`notice_wait_seconds`・`notice_immediate_kinds`・`excluded_folders`）
- `StateSnapshot.settings` と `settings.updated` で配る
