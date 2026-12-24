# host の会話

host の会話は、Claude Code を stream-json（`-p --input-format stream-json --output-format stream-json`）で起動し、daemon が出来事を読む会話である。

codex の会話も同じ枠組みで、`codex app-server` を子にして動かす（[codex の会話](#codex-の会話)）。

CLI の子を持つのは daemon でなく agent host（`taskboard agent-host`、launchd の `uk.whatn.taskboard-agent-host`）なので、daemon を入れ替えても会話は止まらない。

daemon は host の子の出力を読んで会話の様子・発言・問いに組み立て、アプリと MCP に配る。

daemon 全体の入口は [daemon.md](../daemon.md)、全体のしくみは [architecture.md](../architecture.md)。API の一覧は [api.md](api.md)、MCP の tool は [mcp.md](mcp.md) にある。

## agent host

agent host は会話の CLI の子を持つ常駐のプロセスである。daemon とは support ディレクトリの socket で話し、daemon が入れ替わっても子を持ち続ける。

### 置く domain

`install-launchd` は、このユーザーが画面にログインしているかで host の置き場を決める。

- 画面にログインしていれば（`/dev/console` の持ち主が自分。ssh から実行しても同じ）、gui の domain に置く
- ログインしていなければ、Background の `user/<uid>` に置く
  - Background からは login keychain がロックされて見え、Keychain にだけ入る MCP の OAuth（`/mcp` で認証したもの）を会話が読めない
  - 画面にログインしていない Mac（FileVault で自動ログインできない Mac）は gui でも Keychain が開かないので、`~/.claude/.credentials.json` を読む Background に置く

### socket と lock

- support ディレクトリの `agent-host/`（700）に `host.sock`（600）と `host.lock` を置く
  - `host.sock` に繋いだ相手の UID が違えば切断する
- 起動するとまず `host.lock` を `flock` で取得する。取得できなければ別の host が動いているので終了する
- 次に、前の host が残した子を止めてから socket を再作成する（[前の host が残した子](#前の-host-が残した子)）
- 標準エラーは `agent-host/logs/<key>.log`（600）に書き、1MB で 1 世代回す

### 子の出力の控え

- 子の出力は行ごとに番号を振り、32MB まで控える
  - 1 行は 16MB まで。超えた行は捨てて `oversize` で知らせる
- daemon が繋ぎ直すと、番号で続きから送る。控えから落ちた分は `gap` で知らせる
- 接続ごとの送り口は、daemon が読まずに 64MB を超えると接続を切る（`AgentHostSink`）。daemon は繋ぎ直して、番号で続きから読み直す
  - 切ると、送りかけの 1 行は途中までで届く。daemon のログの「unreadable frame from agent host」がそれである
- 1 本の接続の要求は、同じ key の要求だけを届いた順に処理し、key をまたぐ要求は並行して処理する
  - `signal` と key の無い要求は順を待たない
  - stdin を読まない子への `write` は終わらない。順に待つと、ほかの会話の hook の答えまで止まり、CLI の 30 秒の時間切れで発言が捨てられていたため、key ごとに分けた

### daemon が起動し直したときの引き継ぎ

- daemon が起動し直したら、host の `list` の子を記録と突き合わせて引き継ぐ（`ConversationService.connected`）
  - 止まった扱いなのに host で子が生きている会話も引き継ぎ、記録の「起こせなかった」を外す
- 会話を起動する前にも `list` を取得し、自分の key の生きた子があれば起動し直さずに引き継ぐ
  - 突き合わせより先に、回答・知らせの配達や画面が会話を起動しに来たときのためである。起動し直すと host が「動いている」で断る
- 引き継ぐ会話は並べて読み直すが、同時に読み直す控えの合計を 16MB までにする（`ConversationService.attachReplayBudget`）
  - 終わった子の控えも host に残る（この Mac では 751 本・138MB）。全部を一度に読み直すと host の送り口の上限を超えて接続が切れ、引き継ぎと突き合わせが「接続が切れた」で失敗していた
  - 1 本で 16MB を超える控えは、ほかに読み直していないときに入れる。生きている子を先にする
  - 終わるとログに `conversations attached`（本数・控えの合計・かかった時間）を出す
- 引き継ぎか突き合わせ（initialize）が接続の切れで途中で終わった会話は、繋ぎ直して受け直した後にやり直す
  - 突き合わせないと CLI の `session_state` を知らず、入力待ちでも静かと判定されない（自動の圧縮・ターンの後の終了が効かない）ため
- 引き継いだ会話は控えを頭から読み直す（`ReplayedStream`）
  - 読み直しの間の生成中の差分は購読に流さない
  - 読み終えた時点で、終わった発言が届いていない block だけを、届いた分の文を 1 つの差分にして送る
  - 流すと、入れ替えの直後に開いた画面に過去の発言が 1 文字ずつ流れ込むためである
- 読み直しの間は会話の様子（`conversation.updated`）を配らず、読み終えたか読み直しの待ち（10 秒）が切れた所で 1 回だけ配る（Claude Code の会話。`ClaudeConversation.holdsPublish`）
  - 読み直しは過去のターンの phase の往復をなぞるので、1 件ずつ配ると、起動し直すたびに 700 余りの会話の分がアプリへ続けて届き、アプリの主スレッドが止まった（2026-12-15）
  - 読み直しの途中に会話を起こしたとき（送る・開く）と、host が起き直したときは、待たずに配る

### 前の host が残した子

host は子を別の process group の頭にするので、host が落ちても子は残る（親が launchd になる）。起動し直した host は bind の前に、次の条件をすべて満たすプロセスの group に TERM、5 秒後に KILL を送る（`OrphanedChildren`）。

- 本人のプロセスで、親が launchd（pid 1）
- env に会話の印（`TASKBOARD_CONVERSATION_ID`）と、自分の置き場の印（`TASKBOARD_AGENT_HOST`。host が子に渡す）を持つ
- アプリ（`.app` の中の実行ファイル）でない

会話の印は会話のシェルから起動したものすべてに受け継がれるので、会話の印だけでは選ばない。一時の置き場の host が、本物の host の会話のシェルから `open` で起動したアプリと、切り離したスクリプトを止めたことがあるためである。

- env は `KERN_PROCARGS2` で読む
- OS の実行ファイル（/bin の sh や sleep）の env は同じユーザーでも読めないので、この方法では探せない。Claude Code と node は読める（2026-10-19 に実測）

### 入れ替え

- `install-launchd` は host が動いていれば入れ替えない。plist が変わっていても、動いている会話があれば入れ替えずにその旨を出力する
- daemon は host の protocol の版（`AgentHostWire.protocolVersion`）が自分と違えば、次の順で入れ替える
  1. `list` で動いている子を取得する
  2. `drain` を送る。host は新しい起動を断り、子が全部終わってから終了する
  3. launchd が新しい実行ファイルで host を起動し直す
- 待っている間は `MachineInfo.agentHost` の `draining` が true で、`remaining` に動いている会話の id が載る（MCP の `health` にも出る）
- host の動きを変えたら版を上げる

### launchd の job の登録し直し

launchd から起動された daemon は host の job を、host は daemon の job を、30 秒ごとに `launchctl print` で見る（`LaunchdJobRepair`）。手で動かした daemon と一時の host は見張らない（`XPC_SERVICE_NAME` が自分の label のときだけ見張る）。

- 起動を断られ続ける job: 動いておらず、最後の終わり方が 78（EX_CONFIG）のまま 2 回続けて見えたら、`launchctl bootout` と plist からの `bootstrap` で登録し直す
- 読み込まれていない job: `~/Library/LaunchAgents` に plist があるのに gui・user のどちらの domain にも読み込まれていないのが 2 回続けて見えたら、`bootstrap` する
  - plist の `LimitLoadToSessionType` が Background なら `user/<uid>`、ほかは `gui/<uid>` に登録する
  - Studio を macOS 27.2 に上げた再起動の後、ssh でインストールした Background の herdr と host が読み込まれず、セッションも会話も起動できなくなったために入れた

再起動の後の LaunchAgent は、BTM が実行ファイルのハッシュに結んだ起動の制約（managed LWCR）を持つ。

ビルドし直した実行ファイルを AMFI が「Launch Constraint Violation」で断り、launchd は BTM で制約を修正しようとするが、BTM の項目が再作成されていると「Unable to get updated LWCR」で修正できず、10 秒ごとに 78 を繰り返す。

2026-10-25 に daemon が 8 時間止まり、`install-launchd` で戻った。

## 使う CLI と版の確認

会話が使う CLI は、`taskboard conversation check` が通した版だけである。check は使い捨ての会話を 1 本起動し、taskboard が頼る CLI の動きを段ごとに確認する。CLI を上げても会話が壊れないようにするための仕組みである。

### Claude Code の check

- 通した版は `agent-host/verified-cli.json`（600）に書く
- check は使い捨ての作業フォルダで haiku の会話を 1 本起動し、次の 13 段を通す（30 秒ほど）
  - 利用者の設定（`~/.claude/settings.json`）は読まない（`--setting-sources project,local`）。確かめるのは CLI の版の動きで、利用者の hook が AskUserQuestion を断ると「質問に答える」が通らず、新しい版が記録されないため。taskboard の hook は initialize で渡すので残る
  - Claude のアカウント（`claude-accounts.json`）に既定のアカウントがあれば、確かめもそのアカウントの settings（`--settings`）で起こす。会話はアカウントのトークンで動くので、マシンのログインが切れていても会話は動くが、確かめだけ「送信」で落ちて新しい版が記録されなかった
  - 送信
  - Stop の hook での続行
  - フォーク（`--fork-session` と `--resume-session-at`。写した transcript に元の uuid が残り、地点の後の行が無いこと）
  - `rewind_files` の dry run（書かせたファイルが、変わるファイルに出ること）
  - AskUserQuestion への答え
  - defer と `--resume` での答え
  - interrupt
  - `mcp_status`
  - `get_context_usage`
  - 繋ぎ直しての `initialize` の送り直し
  - 止める
- stream-json で届いた発言と返答の uuid が、transcript の発言の id（履歴の読み方と同じ `TranscriptParser`）に全部あるかも確認する
- 記録の形（`VerifiedCLI.currentFormat`、今は 2）が違う記録は、通していないものとして扱う。形を上げたら各 Mac で check を回し直す
- 確認の会話は画面に出ていないので、defer の段の外では問いの defer を切る
- 作業フォルダと transcript は終わったら削除する
- 通した版が無ければ会話を起動しない（409 `claude_unverified`）
- `TASKBOARD_CONTRACT_CLAUDE=1 swift test --filter ClaudeContractTests` も同じ会話を回す

### codex の check

- `taskboard conversation check --engine codex` が通した版だけを使う。通した版は `agent-host/verified-codex.json`（600）に書く
  - 実体は `~/.codex/packages/standalone/releases/<版>-<target>/bin/codex`
- check は使い捨ての作業フォルダで codex の既定のモデルの会話を 1 本起動し、次の 9 段を通す（30 秒ほど）
  - `thread/start`
  - 送信（発言の uuid が item の `clientId` に返ること）
  - 確認ありで `touch` の承認を許可する
  - `turn/interrupt`
  - `thread/tokenUsage/updated`
  - 控えの読み直しでの引き継ぎ
  - 止める
  - 止まった thread を別の app-server で `thread/items/list`
  - `thread/fork` の thread を戻して送る
- 作った thread は終わりに `thread/archive` する
- 通した版が無ければ codex の会話を起動しない（409 `codex_unverified`）

### codex の失敗したターン

- ターンが `failed` で終わったら、エラーの文を返事の行（`isError`）として出す。Claude Code の API のエラーの行と同じ形
  - 文は「応答できませんでした（codex のエラー <status> <code>）: <message>」。codex の `error.message` が API の応答の JSON なら、status・code・message に分ける
  - 行の id は `<turn の id>#failed`。生成中に出した行と履歴の行は同じ id になる
- 履歴（`thread/items/list`）にはエラーが無いので、頁に出た turn の状態とエラーを `thread/turns/list`（`itemsView: notLoaded`）で読み、失敗した turn の最後の item の後に置く
  - 新しい側から 100 件ずつ 5 頁まで読む。読めなければエラーの行を置かずに頁を返す
- 起動した側への通知の最後の返事も同じ行から取るので、通知にエラーの文が載る

### 版の自動の確認

daemon は CLI の新しい版を見つけると、人が check を回さなくても自分で確認する（`CLIVersionWatcher`。engine ごとに 1 つ）。

- 版ごとの実行ファイルの置き場で、実行できる最も新しい版を見る
  - Claude Code は `~/.local/share/claude/versions/`、codex は上の `releases/`
  - 見るのは、起動の 2 分後、1 時間ごと、置き場の中身が変わって 30 秒たったとき（`DirectoryWatch`。続けて変われば待ち直す）
  - 自動の更新で入った版も、数十秒で確認が済み、次に起動する会話からその版になる。置き場が変わったときに `health` の「新しい版」もすぐ更新する
- 確認した版の記録に無ければ同じ check を回し、通れば記録に追加する
- 1 度に engine ごとに 1 本だけ回す。確認する間は会話の枠の目安を 1 つ使い、空きが無ければ次の見回りまで待つ
- 通らなかった版を試し直すのは 1 日 1 回まで
  - 試した版・時刻・通らなかった最初の段は `agent-host/check-attempts.json`・`check-attempts-codex.json`（600）に書く
- 通った版が記録から落ちていれば（手で回した check の書き込みと重なったとき）、次の見回りで試し直す
- codex の版が通ったら、daemon の子の codex（`CodexMachine`）を、会話で使う版で起動し直す（モデルの一覧を会話と同じ版から読むため）
- `MachineInfo.claudeCLI`・`codexCLI` を state と MCP の `health` に載せる
  - 中身は会話が使う版、入っている最も新しい版、通らなかった版と段
  - codex が入っていないマシンでは `codexCLI` を載せない

### engine

- 記録の `engine` が `claude` と `codex` の会話を動かす
- どちらでもない会話（新しい版の daemon が書いた行）は、起動せずに止まった会話として state に載せる
  - 送信・回答・操作は 409 `invalid_request` で断る
  - host にその key の子が生きていても、止めも引き継ぎもしない（その版の daemon に戻したときに引き継ぐ）
- Kit は知らない値を読んでも落ちない
  - 知らない engine と問いの種類は `unknown` にする
  - 知らない会話の出来事の種類と、流れて出る塊の種類は `unsupported` にして番号だけ進める
- アプリは開き方を知らない engine の会話を開くと案内だけを表示し、知らない種類の問いにはアプリを更新するよう案内する
- engine ごとに使える操作は Kit の `Conversation.Engine.supports` が決める
  - 対象は制御の種類と、フォーク・巻き戻し・画像・ターンの後に送る
  - 使えない操作は 409 `engine_unsupported`（params `engine`）

## 会話を起こす

会話は `ConversationStartRequest` の項目で起動する。daemon は項目を確認して記録に書き、agent host に CLI の子を起動させ、initialize を送る。人と agent が API・MCP・アプリから起動するほか、daemon 自身も定期起動・wake・オーケストレーター・止まったセッションの再開で起動する。

### 起こし方の項目

`ConversationStartRequest` の項目は記録に残る（migration v19）。決まった値は Kit の `ConversationInput` に置き、MCP の enum・CLI の help・アプリの欄もそこから作る。

- `model`: マシンのモデルの一覧（[モデルの一覧](#モデルの一覧)）の名前を受ける
  - 別名・版つきの名前・解決した名前のどれでも受け、`[1m]` の有無も問わない
  - 起動の引数の名前（`ClaudeModels.argument`）に統一して、記録と `--model` に設定する。引数の名前は一覧の `resolvedModel`（`opus` は 2.1.354 なら `claude-opus-5-6`）。`[1m]` は付けない（2.1.316・2.1.354 とも、付けなくても Opus・Fable・Sonnet・Haiku は 1M で起きると `modelUsage.contextWindow` で実測、2026-12-22）
  - 一覧に無い名前は 400
  - `control` の `set_model`、事前起動、定期起動などの引数を会話に読み替えるとき（`ConversationArguments`）も同じ一覧で確認する
  - codex の会話は、daemon の子の codex（`CodexMachine`）の `model/list`（隠すものも含む）で確認する。子が会話で使う版と同じ版で動いているときだけ確認し、一覧に無い名前は 400
    - 断る文には、使える名前と、確認がまだ済んでいない新しい版があればその版を書く
    - codex はクライアントの版ごとに使えるモデルを出し分ける。古い版で起動すると、最初のターンが `model_not_found` で終わる
- `permissionMode`: アプリの欄で選べるのは `default`・`acceptEdits`・`plan`・`auto`・`bypassPermissions`
  - daemon は `dontAsk`・`manual` も受ける
  - 省くと `bypassPermissions`
- `extraArgs`: CLI にそのまま渡す引数
  - 受けるのは `--settings <絶対パス>`（存在するファイル）・`--add-dir <絶対パス>`・`--disallowedTools` / `--disallowed-tools` と `--allowedTools` / `--allowed-tools`（続く tool 名）だけ
  - 32 個・1 個 4KB まで。ほかは 400
- `worktree`（`{branch, base}`）: `git worktree add`（`GitWorktrees`）で `~/.taskboard/worktrees/<repo の名前>/<branch の / を - にしたもの>` に切り、その path を cwd にする
  - branch があればそれを checkout し、無ければ `-b` で base から作る。同じ branch の worktree が既にあればそれを使う
  - 会話のシェルは、開いたときに worktree で作る
  - 戻す会話には切れない（400）
  - 作った後に会話を起動できなくても worktree は残す。中身を削除するかは人が決める
- `title`: [題と名前](#題と名前)
- `parent`・`notifyParent`: [起動した側への通知](#起動した側への通知)

### モデルの一覧

- CLI の initialize の答えの `models` を、`default`（`--model` を渡さないのと同じ）を除いて `agent-host/claude-models.json`（600）に書く（`ClaudeModelRecord`）
  - 受けるのは会話を起動したとき・繋ぎ直したとき・事前起動・`conversation check`
  - 一覧と版が前と同じなら書かない。記録より古い版の一覧でも書かない
  - 既定のアカウント（`claude-accounts.json` の `default`。無ければログイン）で動く会話の一覧だけを書く。一覧はアカウントごとに違い、ほかのアカウントの一覧で上書きするとモデルの表示名と選べるモデルが変わる
- 1 件は値・解決した名前・表示名・説明・effort の段階を持つ。`supportsEffort` の無いモデルの effort は null
- `GET /v1/claude`（`ClaudeMachineInfo`）で返す。まだ受けていなければ `models` は null
- 一覧が無い間、アプリと MCP は Kit の控え（`ClaudeModels.fallback`）から取得する
- CLI の版が上がって新しいモデルが出ても、taskboard を再作成せずに選べる

### 起動の引数

Claude Code の子は次の引数で起動する。

- 常に渡す引数: `-p --input-format stream-json --output-format stream-json --verbose --include-partial-messages --replay-user-messages --permission-prompt-tool stdio --model --effort --permission-mode`（既定 `bypassPermissions`）`--allow-dangerously-skip-permissions --autocompact auto` と、記録の `extraArgs`
- 新しい会話は `--session-id`、戻すときは `--resume` を追加する
- `--allow-dangerously-skip-permissions` は、ほかのモードで起動した会話を後から `bypassPermissions` に替えるために渡す
  - 付けずに起動した CLI は、`set_permission_mode` を「not launched with --dangerously-skip-permissions」で断る（2.1.303 で実測）
- フォークの後でまだ transcript が無い会話は、`--resume <元> --fork-session --session-id <新> --resume-session-at <地点の uuid>` で起動する
  - transcript ができたら（初めのターンの後）、以後は `--resume <新>` で起動する
  - `--resume-session-at` は `claude --help` に無い引数なので、check の段で確認した版でだけ使う
- 起動・再開の予約がある会話は戻さない（409）

### 子の env

- ログインシェルから取得した env を使う
  - 10 分ごとに裏で取得し直す
  - 取得できなければ daemon の環境で代え、次に子を起動するときは取得し直しを待つ
  - daemon の plist の PATH は install-launchd を実行したシェルの PATH で、mise の版ごとの置き場は shims に替えてある
- そこから `CLAUDE_CODE_`・`TASKBOARD_`・`HERDR_` などを除き、次を追加する
  - `TASKBOARD_CONVERSATION_ID`
  - `CLAUDE_CODE_ENABLE_ASK_USER_QUESTION_TOOL=1`
  - `CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING=1`: 巻き戻しでファイルを戻すための控え。付けずに送った発言は後から戻せない
  - `CLAUDE_CODE_ENABLE_TODO_TOOLS=1`: `-p` では既定で無い TaskCreate・TaskUpdate・TaskList・TaskGet を、端末の Claude Code と同じく使わせる（2.1.310 で実測）

### ToDo の一覧（`plan`）

- 会話の様子の `plan` は、CLI が書く `<設定の置き場>/tasks/<Claude の会話 ID>/<番号>.json` を番号の順に読んだもの（`ClaudeTaskList`）
  - 削除した項目はファイルが消える
- TaskCreate・TaskUpdate の結果が届くたびと、会話 ID が替わったときに読み直す
- 項目が無ければ載せない
- アプリは済んでいない項目がある間だけ、入力欄の上に［ToDo］のカードを表示する

### initialize

`ClaudeConversation.initialize` は、起動した直後、控えの読み直しの後、事前起動の子に同じものを送る。

- SDK の hook（PreToolUse・UserPromptSubmit・Stop）と `perTaskStopAffordance: true` を宣言する
- `perTaskStopAffordance` を宣言すると、interrupt（［生成を停止］）が裏の subagent を止めない。宣言しないと止める（2.1.304 で実測。裏の Bash はどちらでも止まらない）
  - 宣言は最初の initialize だけが効くので、引き継ぐ事前起動の子も宣言する
  - 裏の task は `list_background_tasks` と `stop_task` で 1 つずつ止める

### 題と名前

会話の題には、自動の題（記録の `title`）と人が付けた名前（記録の `customTitle`、v29）の 2 つがある。

- 起動の `title`: 前後の空白と改行を落とし、改行なしの 200 字まで受ける。超えると 400
  - `control` の `rename` も同じ規則
  - 定期起動の名前から作る題は、改行を空白にして 200 字で切る
  - 起動した後に `rename_session` でも付ける
- タスクの題からの題: `title` を渡さず記録にも題が無いタスクの会話は、記録の題を「#番号 タスクの題」にする
  - hook で結んだ Claude Code と同じ。Claude Code の側の題は UserPromptSubmit の hook が付ける
  - タスクの題が変わると、そのタスクの動いている会話のうち、題が無いか「#番号 」で始まる自動の題の会話だけを付け直す（`SessionGuidance.retitle`）。人が付けた名前は残す
- 自動の題の出どころは、上の起動の題・タスクの題の付け直し・CLI の `session_title_changed`・codex の `thread/name/updated`
- 題も名前も無い Claude の会話（タスクに結んでいない会話）は、CLI に題を作らせる
  - 人が最初に送った発言（`/` で始まるものと空のものを除く）を、そのターンの終わりに `generate_session_title`（`persist: true`）で CLI に渡す
  - 返った題を自動の題にする。2.1.310 では `session_title_changed` が来ないので、応答の題を使う。CLI は transcript に `ai-title` を書く
  - 1 つのプロセスで 1 回だけ送り、作れなければ次のターンでもう一度送る
- 人が付けた名前: `control` の `rename` で付ける
  - MCP の `session_rename` の `conversation_id` と、アプリの［名前を変更…］が同じ口を通る
  - `rename` の値が空か無ければ名前を外し、自動の題に戻す
  - 動いている会話には、名前を付けたら名前を、外したら自動の題を `rename_session`（codex は `thread/name/set`）で送る
  - 名前がある間に自動の題が替わっても CLI には送らない。CLI が送り返した名前と同じ題は自動の題にしない（`ConversationRecord.takeReportedTitle`）
  - フォークは名前も写す
- 会話の様子の `title` は名前があれば名前、無ければ自動の題で、`customTitle` に名前そのものを載せる

### 役目（`purpose`）

- daemon の中だけで決め、API には無い
- `orchestrator`（1 台に 1 つ）と `schedule`（定期起動の回）がある。無ければ人か agent が起動した会話
- `orchestrator` の会話は、目安を超えたときの停止とアイドルの停止で止めない。タスクに結ばれていなくても、止めたときに記録を削除しない

### 起動の引数の読み替え

`ConversationArguments.convert` は、定期起動の引数・オーケストレーターの設定の引数・紐づけの記録の `launchArgs` を会話の項目に替える。

- `--dangerously-skip-permissions` は `bypassPermissions` にする
  - `--permission-mode` より強い。2.1.302 で、両方を渡すと順に関わらず bypass になった
- `--permission-mode`・`--model`・`--effort` はその項目にする（`=` の形も受ける）
- `extraArgs` の 4 種はそのまま `extraArgs` に加える
- 権限の引数が無ければ `default`
- ほかの引数が 1 つでもあれば読み替えない（`--remote-control` など）。呼んだ側が失敗にする

### daemon が自分で起こす口

定期起動・wake・オーケストレーター・止まったセッションの再開（[再開する](#再開する)）は、起動の引数を `ConversationService.launchRequest` で会話の項目にする。

- claude は上の読み替えを使う
- codex は `LaunchChoice` の `--model`・`-m`・`-c model_reasoning_effort=` から codex の会話にする
- 読み替えられなければ、読めなかった引数の名前を添えて断る（値は示さない）
- 断ったときと、会話を起動できないとき（確認した版が無い・agent host に繋がっていない）は失敗として記録する
  - 定期起動は次の回に、オーケストレーターは `retryDelay`（300 秒）の後に試し直す

### 事前起動

`POST /v1/conversations/prewarm {cwd, model?, effort?, permissionMode?}` は、起動の画面を開いた時点で、その条件の会話のプロセスを先に起動して `initialize`（hook の登録と MCP の接続）まで済ませる（204）。

- マシンに 1 本だけ持つ。DB に記録は作らず、会話の id と Claude の会話 ID を先に振って、枠と会話 ID の予約を持つ
- 目安の上限に空きが無ければ何もしない。温めるためにほかの会話を止めない
- 同じ条件なら、捨てる時を延ばすだけ
- 次のときは、止め終えて枠と予約を返してから次を起動する（2 本が同時に枠を持たない）
  - 違う条件の prewarm
  - 違う条件の `POST /v1/conversations`
  - 120 秒たったとき
- 同じ条件（cwd・モデル・effort・権限）の `POST /v1/conversations` は、起動し終えるのを待ってから記録を作り、その子を会話として引き継ぐ（`initialize` は送り直す）
- 子の env に `TASKBOARD_CONVERSATION_ID` があるので、settings.json の SessionStart の hook は何もしない（記録の無い会話 ID でタスクを作らない）
- host に繋ぎ直しただけなら、止めずに購読し直す。host が起動し直したら、終わったものとして枠と予約を返す
- daemon が起動し直したら、記録の無い host の子として止まる

### 購読で起こす

止まった会話の購読（`subscribe`）を受けたら、目安まで空きがあれば（ほかの会話を止めずに済むとき）`--resume` で起動する。止まった理由（`lastExit`）で起動するかを決める。

- 起動しない会話
  - 人が止めた会話（アプリ・MCP・CLI の停止。`lastExit` が「止めた」）。送ると起動する
  - defer で終えた問いのある会話。答えると起動する
  - 巻き戻しでファイルを戻せたか分からない会話
- 起動する会話
  - 使われていないので止めた会話
  - 巻き戻し・元に戻す・codex の新しい thread のために止めた会話（`lastExit` は「操作のために止めた」）
  - taskboard が止めた会話（起動した側の終了・常駐を切った・破棄して再起動・定期起動の回の後始末・版の確認。「taskboard が止めた」）

## 動いている間

会話が動いている間、daemon は CLI の行を読んで会話の様子（送り直し・止まり・圧縮・利用枠の待ち）を組み立て、必要なら会話に続きの発言を送る。この節は、枠・知らせの印・会話の様子の値と、それぞれの見張りを扱う。

### 枠

`ConversationSlots` が、同時に動かす会話の数を抑える。

- 目安は `max(6, 総メモリ / 3GiB)`（Claude Desktop と同じ式）、絶対の上限はその 2 倍
- 起動する前に枠を予約する。数えるのと予約を同じ lock の中で行う
- 絶対の上限に達していれば 409 `conversation_limit`（params の `limit`）
  - 止まった会話へ送る・defer の答えで起動し直すのも同じく断り、問いは残す
- 目安を超えて起動したら、止めてよい会話（[止める方針](#止める方針)）のうち、最後に使ったのが一番古いものを 1 つ止める（`lastExit` は「使われていないので止めた」）
- 同じ会話を同時に起動する呼び出しは、1 つの起動にまとめる

### 知らせの印

taskboard が会話に人の発言として入れる文は、1 行目を `<!-- taskboard: <種類> key=value … -->` にする（Kit の `TaskboardNotice.marker`）。

- 対象は委譲先の知らせ・リンク・監視・予定・利用枠の続き・`session_prompt`・まとめた発言
  - 種類は `delegate`・`link`・`watch`・`wake`・`limit_resume`・`session_prompt`・`batch`
  - 値は空白を含まない id と番号だけ（`batch` は、中の知らせの数の `count` と、種類をコンマでつないだ `kinds`）
- 質問の回答とレビューも 1 行目に印を付ける（`answer`（`task`・`ask`・`doc`）、`review`（`task`））
  - 人の答えなので、通知の頭の文（`[taskboard 通知]`）と送り主の項目は付けない
  - アプリは回答を人の吹き出しのまま畳む（`FeedbackText.forPrompt`）
- アプリは 1 行目の印で見分けて、人の吹き出しにせず畳む。開いた全文からは印の行を外す
- 知らない種類の印は、人の発言として表示する
- 印の無い文（履歴に残った、印を付ける前の文）は、印の次の行と同じ頭の文で見分ける
- MCP の `session_prompt` は、渡された文の頭の印を外してから、次の形で送る
  - 印（`from`・`task`）
  - `[taskboard 通知] 別のセッションからの発言`
  - `- 送り主: 会話 <id の先頭 8 字>「<題>」（#<番号>）。人の発言ではない`（host の会話でなければ `taskboard の外のセッション`）
  - 「本文:」の下に文

### 知らせをまとめる

回答・レビュー・知らせを会話に入れる経路（`ConversationService.deliver`）は、届け先の会話ごとに、まだ入れていない知らせを 1 つの発言にまとめる（`NoticeBatch`）。lead の会話は知らせ 1 件ごとに 1 ターンを使い、そのたびに文脈の全体を読み直すため。

- 待ちとまとめ方はマシンの設定（`MachineSettings.noticeBatching`。[自動実行](automation.md)「マシンの設定」）で決める
  - まとめる種類は、最初の知らせから `waitSeconds`（既定 180 秒）待ってから入れる。会話が空いていても待つ
  - 待たない種類（`immediate`。既定は `wake`）と、種類の無いもの（回答・レビュー・判断待ちの知らせ・利用枠の続き）は、届いたらすぐ入れる。そのとき待っている知らせも同じ発言に入れる
  - `waitSeconds` が 0 なら待たない
  - 種類は `delegate`（委譲先の知らせ）・`link`（リンク）・`watch`（監視）・`wake`（予定）
- 待ちが明けたら、会話が空いていれば入れる。生成中なら、会話が入力待ちに入ったとき（`becameIdle`。受け手を回した後）に入れる
- 同じ出どころ（委譲先の会話・タスクのリンク・監視・予定・回答）の知らせは、新しい方だけを持つ
  - 届けた側は、入らなかった（`busy`）たびに同じ uuid で呼び直す。待ちの起点は最初の知らせの時刻のまま延ばさない
- 1 件だけなら、その知らせの文と uuid のまま入れる
- 2 件以上なら、届いた順に次の形の 1 つの発言にする（Kit の `TaskboardNotice.batched`）
  - 1 行目は印 `<!-- taskboard: batch count=… kinds=… -->`
  - 次の行に頭の文（「taskboard がまだ入れていなかった N 件を…」。区切り線で分けた各部分を、それぞれの 1 行目の種類のとおりに扱うよう書く）
  - 続けて `---` の区切り線で分けた各知らせを、それぞれの印のまま置く
  - uuid は会話の id・取り消された回数・中の uuid から決める
- 入ったら、中の知らせの uuid をすべて会話が受けたものとして残す（`adoptDelivered`。engine の受けた uuid と記録の `recentMessageIds`）
  - 届けた側は自分の uuid で入れ直して受けたかを知る。daemon が起動し直しても記録で分かる
- 2 件以上の発言が待ち行列で取り消されたら、回数を進めて次は別の uuid で入れる
- 待っている知らせはメモリだけに持つ。daemon が起動し直したら、届けた側の呼び直しで新しく待ち始める
- 委譲先が待つだけで終えたターンの知らせは、ほかの知らせと一緒にだけ入れる（[委譲](#届ける)）。待ちの時刻にも、起こす判定にも数えない
- アプリはまとめた発言を「まとめた連絡」として畳み、中の種類を要約に並べる

### 会話の様子の値

- `contextPercent`: ターンの終わりに `get_context_usage {detail: summary}` で取得し直す。メモリだけに持つ
- `diff`: 差分の要約（[差分](#差分)）
- `forkSource`: フォーク元の会話の id（migration v18）
- `forkAt`: 分けた地点（フォーク元の transcript の行の uuid。codex は発言の id。migration v32）
  - 写した後も残し、アプリは元の発言の帯にフォークの数を表示する
  - codex の末尾からのフォークには無い
- `forkPending`: フォークして、まだ送っていない
- 止める途中（入力を閉じた後）は、取得し直しの要求を送らない

### 会話の値（`stats`）

`ConversationStats` は、engine の会話（Claude の session ID）ごとの値を持つ。

- 解決したモデルと CLI の版（毎ターンの init）
- 費用（result の `total_cost_usd`）とトークン（result の `modelUsage` のモデルごとの和。サブエージェントを含む）
  - engine の会話の累計で、`/clear`・フォーク・巻き戻しで session ID が替わると 0 から数える（`--resume` では続く。2.1.303 で実測）
- コンテキストの合計と上限（ターンの後の `get_context_usage`）
- 値には取得した session ID を添え、書く直前に今の ID と比べる。アプリは `currentStats`（今の ID の値だけ）を表示する
- 会話の記録の `stats` 列（v22。null を許す JSON）に最後の値を残し、止まった会話でも返す
  - 読めなければ無いものとして扱い、会話は読む
  - 書いても `updatedAt` は進めない

### 確認なしのモードの安全確認

確認なし（`bypassPermissions`）の会話でも、CLI は安全確認（`decision_reason_type` が `safetyCheck`）を `can_use_tool` で聞く。daemon がこれに答え、人に出さない（2026-12-23 の裁定「危ない消し方は断り、ほかは許可」）。

- `decision_reason_code` が `wide_removal`（ルート・ホーム・/tmp 以外の最上位のパス、空かもしれない変数で始まるパスを消す Bash・Monitor）は断る
  - 断りの文は `agent.permission.wideRemovalDenied` で、消す先を絞って書き直すよう促す
- Bash・Monitor の札の無い `safetyCheck` も断る（2026-12-24 の裁定）。CLI が中身を確認できなかったコマンドで、広い消し方のことがある
  - 断りの文は `agent.permission.uncheckedShellDenied` で、CLI の理由（`decision_reason`）を添え、`bash -c` で包まずに書き直すよう促す
  - 前は人に出していた。関数・ループ・プロセス置換を含む `bash -c '…; rm -f /tmp/mt.$$'` の確認で、会話が 95 分止まった（2026-12-24）
- ほかの `safetyCheck` は入力のまま許可する
- 規則（rule）・hook・AskUserQuestion・ExitPlanMode などは今までどおり人に出す
- 読み直し（daemon の起き直し）の分には答えない。書けなければ人に出す
- 答えたら info のログ（`conversation permission answered automatically`。道具・理由・札・許可か）を残す。コマンドの中身と `decision_reason` はログに出さない
- 2.1.354 の実測: 確認なしで聞かれたのは、`rm -rf /<最上位>` の `wide_removal`（2026-12-23）と、`bash -c` の中の `rm` を CLI が検査できなかったもの（札なし。「This shell -c script runs rm and could not be checked」、2026-12-24）だった
  - 関数・ループ・プロセス置換を含む `bash -c` で聞かれた。代入と `rm -f $f` だけの単純な `bash -c` は聞かれなかった
  - `rm -rf "$UNSET/x"`・`rm -rf ~/x`・`.git`・`.vscode`・`.claude/settings.json`・`.mcp.json` への書き込みは聞かれなかった

### 権限の確認の［常に許可］

Claude の会話の権限の確認に、CLI が示す［常に許可］の候補を載せる（CLI 2.1.304 で実測）。

- `can_use_tool` の `permission_suggestions` を、問い（`ConversationRequest.suggestions`）に `PermissionSuggestion` で載せる
  - 候補の種類は `addRules`・`addDirectories`・`setMode`、残す先 `destination` は session・localSettings・projectSettings・userSettings
  - `PermissionSuggestion` は id（候補の並びの番号）・種類・規則・パス・モードの名前・残す先を持つ
- 次の候補は載せない
  - Kit が知らない種類・残す先
  - `bypassPermissions` への `setMode`
  - `suppress_always_allow_rule` が true の要求の候補
- 答え（`ConversationAnswerRequest.suggestionID`。許可のときだけ）は id で指す
  - daemon が CLI の候補の JSON をそのまま `{"behavior":"allow","updatedInput":…,"updatedPermissions":[候補]}` で返す（クライアントは中身を作れない）
  - 知らない id・拒否に添えた id は 400
  - `setMode` を選んだら、記録の権限のモードも替える
- 残す先 localSettings は、そのフォルダの `.claude/settings.local.json` に書かれる（TUI の「Yes, and don't ask again」と同じ）。アプリは先を言葉で添える
- 通知の［常に許可］は、規則の候補のうち先頭の 1 つだけ（`alwaysSuggestion`）。本文に規則と先を書く

### hook の時間切れで捨てられた発言

UserPromptSubmit の hook が 30 秒答えを返さないと、CLI は発言を捨てる。daemon はこの発言を送り直す。

- CLI は `control_cancel_request` の後に、発言を `started`・`completed` まで進めてから捨て、`system/informational` の `prompt_submit_outcome`（`kind: no_verdict`・`prompt_kept: false`）を表示する
  - 発言の uuid は載らない
  - 生成中の待ち行列の発言は `completed` の後に、空いているときは前に届く（2.1.304 で実測）
- daemon は直前に `started` になった発言を、元の uuid から決まる別の uuid で 2 回まで送り直す
  - CLI は同じ uuid の発言には写しを返すだけで処理しないため、別の uuid にする
  - 送り直しの受付と写しは元の uuid で送る。アプリの発言と送り手の待ちは元の uuid のまま
- 尽きたら元の uuid を `cancelled` にし（アプリから送った発言は入力欄に戻る）、通知の行（「Claude Codeが時間内に受け付けなかったため、メッセージを送信できませんでした」）を会話に追加する
- ユーザーの hook が止めた発言（`no_verdict` でない）は送り直さない
- `started` で届いたことにした配達（回答・知らせ）は、送り直しで届く

### 発言の取り消し（`discarded`・`refused`）

`command_lifecycle` の `discarded`・`refused` は、どちらも `queued` を経ずに来ることがある（2.1.304 の schema と本体の文字列で確認）。

- `discarded`: end_session のときに待ち行列に残っていた（または受け側の方針で保留していた）発言
- `refused`: 受け側の方針（ほかのセッションからの発言の受け入れ）が、待ち行列に入れる前に断った発言
- daemon はどちらも取り消しと同じに扱う
  - 受付を `cancelled` にして記録から外し、送り手の待ちを終える
  - アプリは待ち行列から外して入力欄に戻す
  - 再生中でなければ、「Claude Codeが終了する途中だったため、メッセージを送信できませんでした」「Claude Codeが受け付けなかったため、メッセージを送信できませんでした」の通知の行を会話に追加する
- daemon が送る人の発言（stream-json の user）で `refused` を起こす入力は見つからなかった。受け側の方針は peer の経路の話である
- 待ち行列の並べ替えは作っていない
  - CLI に口が無い。Desktop の並べ替えは、Desktop が CLI に渡す前に持っている列の入れ替えで、CLI には何も送らない
  - 取り下げて送り直す形は、CLI の文書で取り下げの応答が一意でないため、発言の消失と二重を避けられると確認できなかった（まとめて 1 つのターンにした発言の取り下げは `cancelled: false` なのに、代表の発言を取り下げると全部が落ちる）

### API の送り直し

Claude の会話だけで、CLI が API の送り直しをしている間を会話の様子に載せる。

- CLI が API に届かず（または 429・529・5xx で断られ）送り直すたびに、`system/api_retry` が届く（2.1.304 の型の説明）
  - 中身は `attempt`・`max_retries`・`retry_delay_ms`・`error_status`（つながらないときは null）・`error`
  - `error` は `overloaded`・`rate_limit`・`authentication_failed`・`server_error`・`cloud_credential_error`・`unknown`。応答が来なかったときだけ `no_response`
  - 利用枠の待ちの間の心拍も同じ形で届く
- 会話の様子の `apiRetry` に載せる
  - 中身は回・上限・次に送る時刻（受けた時刻 + `retry_delay_ms`）・status・種類
  - `attempt` の無い行は読み飛ばす
- 次のどれかで外す
  - 主の流れ（`parent_tool_use_id` が無い）の stream の行・発言・`result`
  - 生成中でなくなること（`setPhase` が running 以外）
  - プロセスの終了
- daemon が起動し直して控えを読み直す間（`replaying`）の行は載せない。古い送り直しを今のものとして表示しないためである
- アプリは会話の末尾に、回る印と理由（つながらない・混み合い・利用枠・認証・サーバーの誤り）、「3/10回目」、次に送るまでの残りの秒（過ぎたら外す）を表示する
- 送り直しを諦めた後の誤りは、assistant の行の `is_api_error_message`（transcript は `isApiErrorMessage`）で分かる
  - `TranscriptParser` がその文の `ChatMessage` に `isError` を付ける
  - アプリは「応答を取得できませんでした」の見出しを付け、CLI の英語の文（理由ごとに違う）をそのまま添える

### 応答を待っている間（アプリ）

- 生成中の Claude の会話で、書いている block も実行中のツール（入力の block・結果の来ていない呼び出し）も無い間、アプリは会話の末尾に「応答を待っています…」と待ち始めからの時間を表示する
- 判定は手元の発言の列で行う（`ConversationTimeline.isAwaitingResponse`）
- block の間の切れ目で表示を切り替えないよう、1 秒続いてから表示する（`ConversationTranscript.waitingDelay`）
- 送り直し・止まり・圧縮の行があるときは、そちらを表示する

### 止まりの見張りと中断の段上げ

Claude の会話だけで、CLI が黙ったまま止まった会話を見つけ、interrupt に応えなければ起動し直す。

- 生成中（`running`）で、主の流れに結果の来ていないツールの呼び出しが無いのに、CLI から行が `stall`（5 分）を超えて来なければ、会話の様子に `stalledSince`（最後に行が来た時刻）を載せる
  - 行が来るか、生成中でなくなれば外す
  - 5 分は、host の会話の transcript（7 日・60 本）で結果や発言の後に次の発言が書かれるまでの間が 99% 34 秒・最長 233 秒、自動の圧縮が最長 119 秒だったことから決めた
  - CLI は待っている間 `keep_alive` を送らない（実測）
- `control` の `interrupt` は、CLI が 10 秒で応えないか、応えてから 10 秒でターンが終わらなければ段を上げる
  - 2.1.303 で、止まった CLI が interrupt に応えず running のまま残ったためである
  - TERM・KILL で止めて `--resume` で起動し直す
  - 待ち行列にあった人の発言を、送ったときの行のまま（同じ uuid で）入れ直す。入れ直すのは受付が `queued` のままの発言だけで、始まった・取り消された発言は入れない
  - 会話に「応答が無かったので、Claude Codeを起こし直しました」の知らせの行を追加し、`{"restarted": true}` を返す
- アプリは止まりを、会話の末尾に「応答が止まっています」と経過の時間と［生成を停止］で表示する

### 圧縮中

- 会話の様子の `compaction`（`startedAt`・`outputChars`）は、圧縮している間だけ載る
- Claude Code は `system/status` の `status: "compacting"` で始まる
  - 自動の圧縮では、要約の字数（`compact_output_chars`）が増えるたびに同じ行が届く。様子に流すのは 1 秒に 1 回まで
  - 手で送った `/compact` には字数が無い（2.1.304 の実測と型）
  - `status: null`・`compact_boundary`・`result`・プロセスの終了で外す
  - `compact_result: "failed"` なら、会話に「会話を圧縮できませんでした」の知らせの行を追加する（`compact_error` はログだけ）
- codex は `contextCompaction` の item の `item/started` から `item/completed`（か `turn/completed`・終了）まで載る。字数は無い
- アプリは会話の末尾の生成中の block の後ろに、回る印と「会話を圧縮しています…」と字数・経過の時間を表示する

### 圧縮の区切り

- 区切りの行（`system/compact_boundary`）を、会話の中の区切りの印（`notice`・`compactSummary`、id は区切りの行の uuid）にする
- transcript では `compactMetadata`、stream-json では `compact_metadata` を読む
  - `trigger` が `auto` なら「会話を自動で圧縮しました」
  - `preTokens`・`postTokens` が両方あれば「（51,832→15,968トークン）」を追加する
- 要約の本文の行は返さない（2.1.310 で実測）
  - transcript では `isCompactSummary`、stream-json では区切りの直後の `isSynthetic` の user の行で、本文は「This session is being continued…」

### 空いた会話の圧縮

Claude の会話は、返事の後に 50 分空いたら、daemon が `/compact` を発言として送る。prompt cache の 1 時間が切れる前に縮め、次の発言で書き込み直すキャッシュを減らすためである。

- 1 分ごとに見回る。返事は誤りでないターンの終わりを指す
- 送る条件
  - 空いている（自動停止と同じ `isResting`。画面に出ているかは問わない）
  - 56 分を過ぎていない
  - `get_context_usage` の Messages の行が 3 万トークン以上
- 1 つの空きで見るのは 1 回で、送らなかった空きでは後で大きくなっても送らない
- 圧縮のターンの終わりからは数えず、次の返事から数え直す
- 止まった会話は起動しない
- daemon を入れ替えると、その時の空きは数えない
- 利用枠で区切って待っている間は、この圧縮はしない（[利用枠の上限の前に区切る](#利用枠の上限の前に区切る)）
- codex の会話は圧縮しない

### 利用枠の上限の前に区切る

Claude の会話は、利用枠の窓が閾値を越えたら、ターンの終わりで区切って戻る時刻まで待つ（`UsagePauseRule`）。

- 最後に受けた `rate_limit_event` の窓（`five_hour`・`seven_day` の `utilization` と `resetsAt`）を持つ
- 誤りでないターンの終わりに、どちらかの窓が設定の閾値（`usagePause`。既定は 5 時間 90%・7 日 99%）以上なら区切る
  - 両方が越えていれば、戻るのが遅い方まで待つ
  - 区切るのはターンの終わりだけで、長いターンの途中では区切らない
- 待ちは上限と同じ `limitResumeAt`（戻る時刻の 60 秒後）に書く。記録の `limitPaused`（migration v28）を立て、上限で切れた待ちと見分ける（daemon が起動し直しても同じ）
- 待つ間の扱い
  - 上限と同じく、回答・知らせを入れずに溜める
  - 自動で止めず、空いた会話の圧縮もしない
  - 区切っても圧縮は送らない
- 時刻を過ぎたら（上限の待ちと同じ 30 秒ごとの見回り）、続きの発言は送らずに待ちを外し、入力待ちに入ったときと同じく溜まった回答・知らせを届ける
- 人か agent が発言する・止める・`cancel_limit_resume` で待ちを外すのも、上限の待ちと同じ
- 区切った・待ちを解いたは、それぞれ `conversation paused for usage`・`usage pause ended` の 1 行をログに出力する
- 定期起動の回の会話（ターンを終えたら閉じる）と codex の会話は区切らない
- アプリは会話の画面に「利用枠が残り少ないため、HH:mmまで待ちます。」と［取り消す］を表示する

### 利用枠の上限で待って続ける

stream-json の CLI は `autoContinueAtUsageLimit` を自分で守らないので、daemon が代わりに続きを送る。

- 会話ごとに、最後の `rate_limit_event` の `rate_limit_info` を持つ
- ターンが error で終わったときに `status` が `rejected` で `resetsAt` が先なら、`limitResumeAt`（`resetsAt` の 60 秒後）を記録に書いて会話の様子に載せる
- 30 秒ごとに時刻を過ぎた会話を見て、「利用枠が戻ったので、止まったところから続けてください。」を発言として送る
  - 止まっていれば起動する
  - uuid は会話の id と時刻から決める
  - 待ち行列で取り消されたら、60 秒後に送り直す
- 設定は次の順にこの鍵だけを読み、false なら待たない。どちらにも無ければ送る
  1. 会話の `extraArgs` の `--settings` のファイル
  2. CLI に渡す環境の `CLAUDE_CONFIG_DIR`（無ければ `~/.claude`）の `settings.json`
- 待ちは次で外れる
  - 人か agent が発言する
  - 時刻を過ぎた後に、回答や知らせを先に入れる
  - 止める（止まった会話でも）
  - `control` の `cancel_limit_resume`
- 待っている間は自動で止めない
- アプリは会話の画面に「利用枠の上限に達しました。HH:mmに続きを送ります。」と［取り消す］を表示する
- 定期起動の回の会話は待たない（[automation.md](automation.md)）

### ネットワークが戻ったら続ける

Claude の会話のターンが API に繋がらずに終わると、ネットワークが戻ってから daemon が続きを送る。

- 繋がらずに終わったターンの見分け方（2.1.310 で実測）
  - CLI が `api_retry` を 10 回、約 3 分送り直した後の result が、`is_error`・`terminal_reason: "api_error"`・`api_error_status: null`
  - 利用枠の上限・認証・過負荷は status が付き、人の中断は `terminal_reason` が違う。成功の result も status は null
- 記録の `networkResumeAt`（migration v30）に続きを送ってよい時刻を書き、会話の様子の `networkResume` に載せる
- 30 秒ごとの見回り（`ConversationService.runNetworkResumes`）が、次の両方を満たすときに、時刻を過ぎた会話へ「ネットワークの接続が戻ったので、止まったところから続けてください。」を発言として送る
  - 外へ出る経路がある（`NetworkPath`）
  - Mac が完全に起きている（DarkWake でない。`SystemPower`）
  - 止まっていれば起動する。uuid は会話の id と時刻から決める。待ち行列で取り消されたら 60 秒後に送り直す
- 送れたら印を外して `networkResumeTries` を 1 増やす
  - その続きもまた繋がらずに終われば、間を広げて印を付け直す（間は `NetworkResumeRule`。最初の失敗から 30 秒、続きの後は 5 分・15 分）
  - 続きを 3 回送っても繋がらなければ（経路はあるのに外へ出られない）、印を残したまま送るのをやめる
  - 経路が切れてからまた繋がったら（`NetworkPath.returns`。見回りの間の短い断も数える）、数え直してすぐ送る
- 誤りでないターンの終わりで、印と数を外す
- 人か agent が発言する・回答や知らせを先に入れる・止める・`cancel_limit_resume` で外れる
- 印がある間は自動で止めない
- 利用枠の上限で待っている間と、定期起動の回は印を付けない
- codex の会話は付けない
  - 0.162.1 は繋がらない間も turn を終えず、`error` の知らせ（`willRetry: true`、「Reconnecting... waiting for network」）を約 1 分ごとに送って待ち、戻ると同じ turn を続けたためである
- アプリは会話の画面に「APIに接続できませんでした。ネットワークの接続が戻ったら続きを送ります。」と［取り消す］を表示する。MCP の `session_list` は行に「接続が戻ったら続きを送る」を書く
- 印・送った・届かなかったは、それぞれ `conversation waits for network`・`conversation continued after network`・`conversation not continued after network` の 1 行をログに出力する

### マシンの利用枠

- 会話の `rate_limit_event`（1 ターン目に来る）の 5 時間の窓を、statusline の報告と同じ合わせ方でマシンの利用枠に反映する。会話を 1 つのセッションとして数える
- 1 週間の窓は、ターンの後と、30 秒ごとの見回りで空いている会話から `get_usage` で取得する
  - アカウントごとに 300 秒に 1 回まで
  - 見回りでも取得するのは、ターンを終える会話が無くても、起動し直した daemon が枠を知るためである
- `setup-token` の token のアカウントは `rate_limits` が null で、枠を返さない

### 問いの通知

- 会話の問いは、受信箱の対応待ちの項目になる（項目の id は `conversation/<会話>/<問い>`）
  - タスク画面の札とサイドバーの札に出る
- APNs の通知には、`conversation` と `request`（問いの id）を載せる
- 答えは問いの id で受けるので、古い通知で別の問いに答えない

### 回答・レビューの届け先

- MCP は、`doc_publish` の質問・`ask_user`・`review_request` に、呼び出し元の手がかり（`TASKBOARD_CONVERSATION_ID`・`CLAUDE_CODE_SESSION_ID`）を添える
- daemon はそれを今の Claude の会話 ID に決めて、質問・レビュー依頼に記録する（`requesterSessionId`、migration v16）
- 届けるときは、その会話 ID（`/clear` の前のものを含む）を持つ host の会話に入れる。その会話がある間は、ほかへ回さない
  - host の会話には、生成の合間に人の発言として送る（200,000 字まで）
  - 送り直しても 2 回入らないよう、発言の uuid は質問・レビューの id と送った回数から決める
- 頼んだ会話が host の会話でない分は、Stop hook が取りに来なければ、タスクの lead に入れる
  - 該当するのは、taskboard の外の Claude Code・頼まれずに送ったレビュー・前の版の記録・頼んだ会話がもう無いとき
  - lead は、リンクの知らせの届け先と同じ `TaskDeliveryTarget`（[integrations.md](integrations.md)）
- hook の claim が取るのは、届け先の host の会話が無い分だけ

### 状況の 1 文

- 会話の状況の 1 文は、最後の応答の頭（`Conversation.lastReply`）を表示する

## 委譲

会話が別の会話を起動して作業を任せると、委譲先のターンの終わりと回答待ちを、起動した側の会話に人の発言として届ける。起動した側は委譲先を見張らずに待てる。

### 起動した側への通知

- `parent` は `{conversationID}`（host の会話）で指す
  - `agentSessionID` を添えたら、その会話が持つ Claude の会話 ID かを確認する
  - 存在しない会話は 400。`parent` の無い `notifyParent` も 400
- 起動した後は、制御の `set_notify_parent`（`value` は on・off）で入れるか止める
  - 止まった会話も記録を替える
  - 止めると、残っている知らせも削除する
  - `parent` の無い会話に on は 400

### 残す

- 委譲先のターンが終わり、そのとき裏のタスクが 0 と分かっていれば、`parentNoticeTurns` を 1 増やして `parentNoticeAt` を今にする
  - `result` の seq を `parentNoticeSeq` に控え、控えの読み直しで同じ `result` を 2 回数えない
  - seq は host が key ごとに振る番号で、host が起動し直すと 1 から振り直す。新しい子を起動するときに、`trimmedThrough` と一緒に今の host で読んだ所へ合わせる
- 問いを待ち始めたら、数を増やさず `parentNoticeAt` だけ今にする
- 記録の列で持つので、daemon が起動し直しても落とさない

### 届ける

`ConversationNotices` が、残した知らせを起動した側の会話に入れる。

- 委譲先が生成中でなく、起動した側の会話が空いているときだけ入れる
  - 起動した側が止まっていれば起動する
  - 人が止めた会話は起動せず、人が戻すまで残す
- 見直すのは、委譲先か起動した側の会話が空いたときと 60 秒ごと
- uuid は委譲先の id と `parentNoticeAt` から決める（2 回入れない）
- 入れるときは、ほかの知らせとまとめる（[知らせをまとめる](#知らせをまとめる)）
- 委譲先の最後の返事の最後の行が `<!-- taskboard: waiting -->`（Kit の `TaskboardNotice.waitingMarker`）で、回答待ちが無ければ、待つだけのターンとして扱う
  - 委譲先は、CI・レビューのような外の処理を待つだけでターンを終えるときにこの行を書く
  - 書き方の案内は、ターンの終わりが起動した側に届く会話（記録の `notifyParent`）の最初の発言と、圧縮・`/clear` の後の発言に、タスクの案内と一緒に入れる（`SessionGuidance.text` の `notifiesParent`。Codex は thread の instructions）
  - MCP の instructions に置いていたときは、すべての会話が読み、委譲先でない会話も印を書いた（#436 で 12 回）
  - 起動した側を起こさず、待ちの時刻にも数えず、次に届ける知らせと同じ発言に入れる
  - 文の「最後の返事」からは印の行を外す。アプリの会話の画面も、返事の本文と［コピー］から外す（`TaskboardNotice.shownReply`）
- 届いて `parentNoticeAt` が変わっていなければ、数と時刻を削除する
- 起動した側の会話が消えていれば知らせを捨て、log に残す

### 文

知らせの文は agent が読むもので、画面には表示しない。

- 印の次の行は `[taskboard 通知] 委譲先の会話がターンを終えた`。回答待ちだけなら `…が回答を待っている`（Kit の `TaskboardNotice.delegateTurnHead`・`delegateAskHead`）
- 続けて項目を並べる
  - `- 会話: <id の先頭 8 字>「<題>」（#<番号>）`
  - `- conversation_id`
  - `- 送り主: taskboard の自動の通知。人の発言でも承認でもない`
  - 未通知のターンが 2 つ以上なら `- 未通知のターン`
  - 回答待ちがあれば `- 回答待ち`
  - `- 次の操作`
- 回答待ちがあれば、「回答待ち:」の下に MCP の `session_answer` と同じ行（Kit の `ConversationRequest.lines`）を置く
  - 質問は「回答待ち <id>: 質問」に、質問ごとの id・文・選択肢
  - 権限の確認は tool と要約
  - 計画の承認は本文の頭 500 字
- 最後に「最後の返事:」の下に、最後のターンの assistant の文（2,000 字まで）を置く
- 履歴に残った「taskboard: 委譲先の会話 …がターンを終えました」の頭の文も、アプリは同じ見出しで畳む

### 最後の返事の取得

`ConversationService.latestReply` が、最後の返事を engine ごとに取得する。

- Claude は、transcript の最後のターンの最後の assistant の文
- codex は、`thread/items/list` を新しい側から読み、終わった最後の turn の最後の agentMessage
- 考えている途中・コマンド・人の発言は取らない。最後の turn に返事が無ければ前の turn に戻らない。生成中の turn は飛ばす
- codex の止まった会話は、使い捨ての app-server を 1 本起動して読む
  - 送るのは `initialize`・`initialized`・`thread/items/list` だけで、モデルは呼ばない
  - 動いている会話は、その app-server に聞く
  - 起動から読み終えるまでを `timing.noticeReply`（5 秒）で切る
  - 時間切れで諦めた app-server も終わらせる（stdin を閉じ、2 秒後に SIGTERM、さらに 2 秒後に SIGKILL）
- 読めない（thread が無い・起動できない・断られた・時間切れ）ときは、返事の代わりに「（返事を読めなかった。session_history で読む）」を載せる。知らせは遅れずに届く

### 親を移す

- オーケストレーターの破棄して再起動は、古い会話の委譲先の親を新しい会話に移す
- `POST /v1/conversations/{id}/handover {to}`（Kit の `ConversationHandoverRequest`、MCP の `session_handover`）は、`{id}` の会話に届く知らせを `to` の会話に移す（`Store.handoverConversation`。1 つのトランザクション）
  - 委譲先の起動元（`parentConversationId`）
  - 会話宛ての監視のうち動いているもの（`watch.conversationId`）
  - 会話宛ての予定のうち届けていないもの（`wake.conversationId`）。「仕掛けた会話を終了する」（`closeConversationId`）は移さない
  - `to` の起動元が `{id}` なら外し、知らせの印も切る。`{id}` から起こした新しい会話は委譲先でなくなり、タスクの lead の候補になる（[integrations.md](integrations.md)「届け先」）
  - タスク宛ての監視・予定は、届ける時点の lead に届くので移さない
  - 返すのは移した委譲先・監視・予定の id と、起動元を外したか（`ConversationHandoverResponse`）
  - 会話を立ち上げ直すとき（スキルの /session-restart）に、新しい会話を起こしてから古い会話を終了する前に呼ぶ

## 止める・終了する・削除する・再開する

会話の終わり方は 4 つある。止める（記録は残り、送れば起動する）、終了する（一覧から外し、知らせでは起動しない）、削除する（記録を削除する）、自動で止める（使われていない会話の枠を空ける）。止まった会話は再開できる。

### 止める方針

止めてよい会話は、次をすべて満たす会話だけである。

- 動いていて空いている（生成中・問いの待ち・答えている途中・起動している途中でない）
- どの接続も購読していない
- 裏のタスク（`task_started`・`task_updated`・`task_notification` で数える）が無いと分かっている
- cutoff より前から使っていない
- タスクに結ばれている

細部は次のとおり。

- host の控えから daemon が捨てた所（`trimmedThrough`、migration v17）より先が `gap` で落ちたら、裏のタスクの数が分からない会話として、プロセスが終わるか CLI の task の一覧（`background_tasks_changed`）が届くまで止めない
- 自動停止（`IdleReaper`）は、設定の `idleStopMinutes` で止める
- 止まった会話に送る・回答を届けると、`--resume` で起動してから入れる
- 止める・終わらせるは、その時の世代（起動し直した回数）を取得してから進め、途中で起動し直した新しい子には signal を送らない

### 問いの defer

- 既定（`auto`）では、購読している接続がある会話は defer せず、誰も見ていない会話は defer で終える
- `control` の `defer_questions` で on・off に替えられる
- 1 つの message で 2 つ以上のツールを呼んだときと、裏のタスクが動いている（数が分からない）間は、on でも defer しない
  - 裏のタスクがあるとプロセスが終わらず、CLI はその知らせで次のターンを始め、問いを内部の誤りの結果で埋めて先へ進むためである
  - 2.1.316 で、記録に残った問いに答えられず、止める指示も閉じた入力に書けずに起動し直しになった

### 止める

- `POST /v1/conversations/{id}/stop` は、動いていれば止めて 204
  - 止まっている会話は、利用枠の上限の後に続きを送る予定だけを外す
  - 止まっていた会話の記録は削除しないので、何度呼んでも同じになる
- 止めた会話のうち、タスクにも役目にも結ばれていない会話（Kit の `Conversation.removedOnStop`）は記録も削除する。画面から開き直す道が無いためである
- 常駐が入っているオーケストレーターの会話は 409 `orchestrator_resident`（常駐の見回りと破棄して再起動は daemon が止める）
- 止めた理由は記録の `lastExit` に決まった文で残す（Kit の `ConversationStopCause`）
  - 文と理由は 1 対 1 で、前の記録の読み方が変わるので文は変えない
  - 終了コードや signal のような決まった文でないものは `unexpected`
- CLI は `taskboard conversation stop <id>`

### 削除する

- `DELETE /v1/conversations/{id}` は、止まっている会話の記録を削除して 204
  - 動いている・起動している・答えている途中なら 409 `conversation_running`、無ければ 404
- 削除した後の取得・送る・答えるは 404。購読は `removed` で終わる
- host から遅れて届いた知らせで、会話を再作成しない
- タスクとの結び（`taskSession`）と、回答を頼んだ会話の記録は残す。タスクの履歴から会話で開き直せる
- CLI は `taskboard conversation delete <id>`

### 終了する

`POST /v1/conversations/{id}/close` は、動いていれば止め、記録は残して終了の印（`lastExit` の「終了した」）を付けて 204 を返す。止まっている会話も受ける。

- 会話のシェルを閉じ、`shellId` を空にする
- 終了した会話と、定期起動の回の終わった会話（「定期起動の回が終わったので止めた」）は、Kit の `Conversation.isClosed` が true
  - アプリの一覧と MCP の `session_list` に載せない。`task_get` には `closed` で載る
- 人が止めた会話と同じく、画面で開いても、委譲先やリンクの知らせが来ても起動しない（`ConversationStopCause.keepsStopped`）
- 送るか `resume` すると起動し、印は次に止まったときの理由で上書きされる
- オーケストレーターの会話だけは記録を削除する
  - 1 台に 1 つで、次に起動するときに記録を取得するので、印を残すと終えた会話を起動し直すためである
  - 常駐が入っているオーケストレーターの会話は 409 `orchestrator_resident`
- 終了した会話の委譲先（`parentConversationId` がその会話）は、空いていれば止める
  - 空いているとは、生成中・問いの待ち・裏のタスク・利用枠の上限の待ちが無いこと
  - 止めた理由は「taskboard が止めた」なので、画面で開くと起動する
- 使う口
  - アプリの［終了］
  - MCP の `session_stop` の `close`（生成の途中なら `force` と `confirm` が必要）
  - CLI の `taskboard conversation close <id>`（生成の途中なら確認する。端末から読めないときは `--yes` が必要）

### ターンの後に終了する

- `POST /v1/conversations/{id}/close` に `{"afterTurn": true}`（Kit の `ConversationCloseRequest`）を付けると、ターンの後に終了する
  - 静かな会話・止まった会話はすぐ終了する
  - 生成中の会話は、入力待ちに入ってから終了する。入力待ちの受け手が回答を入れて動き出したら、次に入力待ちに入るまで待つ
- 待っている印は daemon のメモリにだけ持つ。daemon が落ちると会話は終了せず、入力待ちで残る
- 人が止めると印は外れる
- MCP の `session_exit`（host の会話が自分を終了する）が使う

### idle の会話の自動停止

- `IdleReaper` は 5 分ごとに、設定の `idleStopMinutes` 分より前から使っていない会話のうち、止めてよいもの（[止める方針](#止める方針)）を止める（`ConversationService.stopIdle`）
  - 0 は止めない
  - オーケストレーターの会話は止めない
- 止めた会話は `lastExit` が「使われていないので止めた」で、画面で開くか送ると同じ会話で起動する

自動停止の確認のしかた:

- `TASKBOARD_IDLE_STOP_SECONDS=60 .build/debug/taskboard serve --port 5781 --support-dir /tmp/tb-idle` のように、別のポート・別の DB で秒数を渡す
  - 秒数は設定の分より優先し、見る間隔も秒数の 1/4（5 秒以上）に縮む
  - 確認のためだけの値で、launchd の plist には書かない
- タスクに結んだ使い捨ての会話が、画面に表示せず idle のまま 60 秒を過ぎると止まり（`lastExit` は「使われていないので止めた」）、画面で開くと同じ会話で起動し直すことを見る
- 購読している・裏のタスクがある・問いを待っている会話は止まらない

### 再開する

- `POST /v1/tasks/{number}/sessions/resume {"agentSessionID","account"?}` は、タスクに結んだ止まったセッションを、同じ Claude の会話 ID の host の会話で戻す（`ConversationService.resume`）
- その会話 ID の会話の記録があれば、それを起動する
- 無ければ、紐づけの記録の cwd と `launchArgs` を `launchRequest`（[daemon が自分で起こす口](#daemon-が自分で起こす口)）で会話の項目にして起動する。プロンプトは送らない
  - 読み替えられなければ断る
  - リンクの知らせ・回答の配送も、同じ `resumeSession` を呼ぶ
- 応答は `SessionResumeResult`（`conversation`）で、アプリは会話の画面を開く
- 紐づけが無ければ 404、同じ会話がほかで動いていれば 409 `session_running`

## 制御

`POST /v1/conversations/{id}/control` は、会話のモデル・権限・待ち行列・MCP の server などを操作する。操作ごとに動いている会話と止まった会話での扱いが違う。

engine で送るものが違う操作は次のとおり。細部は各節にある。

| 操作 | Claude | codex |
|---|---|---|
| `compact` | 断る | `thread/compact/start` |
| `review` | 断る | `review/start` |
| `new_thread` | 断る | `thread/start` |
| `set_effort` | `apply_flag_settings` | `thread/settings/update` |
| `set_cwd` | `set_cwd` | `thread/settings/update` |
| `cancel_queued` | `cancel_async_message` | `thread/queue/delete` |
| `export_conversation` | `export_conversation` | `thread/items/list` |
| `list_background_tasks` | daemon の控え | `thread/backgroundTerminals/list` |
| `login` | `claude_authenticate` | `account/login/start` |
| `mcp_reconnect` | `mcp_reconnect` | `config/mcpServer/reload` |
| `side_question` | `side_question` | `engine_unsupported` |
| `add_directory` | `register_repo_root` | `engine_unsupported` |
| `sandbox` | `get_sandbox_dialog` | `engine_unsupported` |
| `login_code` | `claude_oauth_callback` | `engine_unsupported` |

### 設定の切り替え（`set_model`・`set_effort`・`set_permission_mode`・`rename`）

- 止まった会話では記録だけを書き換え、次に起動するときの引数に入る
- Claude の `set_effort` は、CLI に `apply_flag_settings {effortLevel}` を送る
- Claude の動いている会話の `set_model` は、会話の CLI の版（init の版、無ければ記録の `stats.engineVersion`）がマシンのモデルの一覧を作った版より古ければ、`set_model` を送らずに記録を替えて止め、`--resume` で今の版で起こし直す（`{"restarted":true}`）
  - 古い版は知らないモデルの文脈の上限を 200k とみなす。別の Mac の 2.1.307 の会話を Opus 5.6 に替えたら、1M のモデルなのに 17 万トークンほどで圧縮が続いた（100 分で 26 回、2026-12-24）
  - 生成中・問いの待ち・裏のタスクがあれば busy で断る

### 新しい版への起こし直し

会話の CLI は起こしたときの版のまま動く。止まらずに続く会話（lead・オーケストレーター）は、新しい版を確かめても何日も古い版で動き、新しいモデルを知らなかった。そこで、発言を入れる前に版を比べる（2026-12-24 の裁定「次の発言の前に起こし直す」）。

- 人の発言（`send`）と taskboard が入れる発言（`deliver`）の前に見る
- 動いている CLI の版（init の版、無ければ記録の `stats.engineVersion`）が、確かめた版のうち最も新しいものより古ければ、止めて `--resume` で起こし直してから入れる
- 空いていない会話（生成中・問いの待ち・裏のタスク・利用枠の待ち）では何もせず、今の CLI に入れる
- 起こし直しは info のログ `conversation restarting for newer cli`（前と後の版）に残る
- 起こし直しでは prompt cache と MCP の接続を失う。cache はしばらく使わなければもともと切れている
- codex の動いている会話の `set_model`・`set_effort` は、記録を書き換えたうえで `thread/settings/update`（替えた欄だけ）を送る
  - codex が待ち行列から始める turn は `turn/start` を通らないので、これで効かせる
  - 生成中なら `turn/settings/update`（今の turn のこの後の手順）も送る
  - `turn/settings/update` は 0.162.1 では、開発中の feature `step_model_switching`（既定は無効）が無いと -32600 で断られ、turn が終わっていれば `targetUnavailable` を返す。どちらも次の turn から効くとして成功にする（`turn/start` は記録の値を毎回渡す）
  - `thread/settings/update` が断られたときも、ログに残して成功にする

### 続きの予定を外す（`cancel_limit_resume`）

- 利用枠の上限の後・ネットワークが戻った後に続きを送る予定を外す（[利用枠の上限で待って続ける](#利用枠の上限で待って続ける)・[ネットワークが戻ったら続ける](#ネットワークが戻ったら続ける)）
- 止まった会話でも効く

### 今すぐ送る（`send_now`）

`send_now` は、生成中に送って待っている発言（`value` は発言の uuid）を今すぐ渡す。engine ごとに渡し方が違う。

| engine | 裏に回せる tool があるとき | 回せないとき | 空いているとき |
|---|---|---|---|
| Claude | `background_tasks` で裏に回す | `interrupt` の `send_now` | `interrupt` の `send_now` |
| codex | `turn/steer` | `turn/steer` | `thread/queue/start` |

Claude の細部:

- `later` の発言は、priority を付けたままでは裏に回しても取り込まれず、`interrupt` の `send_now` はターンを止める（2.1.310 で実測）
  - そのため先に `cancel_async_message` で取り下げ、priority を外した同じ文を新しい uuid（元の uuid から決まる）で送り直してから、下の規則で渡す
  - 取り下げられなければ、もう始まっていたとして送り直さない
- 発言が CLI の待ち行列にあり、主の流れの前景で結果を待っている Bash・PowerShell・Agent・Task の task があれば、その tool_use ごとに `background_tasks {tool_use_id}` を送る
  - 前景の task は、`task_started` の `is_backgrounded` が false で、`parent_task_id`・`owned_by_subagent` が無いもの
  - 1 つでも `backgrounded: true` なら `{"send_now":"delivering","backgrounded":true}` を返し、interrupt は送らない
  - tool はすぐ「バックグラウンドに移した」の結果を返し、発言はそのターンの中で読まれる。回した直後に interrupt を送ると、CLI が tool の結果を拒否に書き換えるためである
- tool_use から `task_started` まで（Bash は 3.4〜3.9 秒）は回せない。前景の task が無く、task になっていない tool_use があれば、`detachWait`（5 秒）まで待つ
- priority `now` は使わない。裏に回した subagent が、その中の作業の次の一手で止められるためである
- 回せない（生成中・MCP の呼び出し中・ほかの tool・回せなかった）か、発言がもう待ち行列に無ければ、`interrupt` に `send_now: true` と `message_uuid` を付けて送る
  - `cancel_queued` は付けない
  - CLI が自分で裏に回すかターンを止めるかを選ぶが、2.1.304 では前景の Bash も止めた
  - CLI の答え（`{"send_now": "stopped" | "delivering" | "nothing_waiting"}`、Kit の `ConversationSendNow`）を返す
  - init の capabilities に `interrupt_send_now_v1` が無い CLI には送らない

codex の細部:

- 生成中なら、待ち行列の発言を `turn/steer`（`expectedTurnId` は今の turn）で今の turn に追加する。通ったら `thread/queue/delete` で待ち行列から削除して `delivering` を返す
- 圧縮・review の turn で断られたら（`error.data` の `codexErrorInfo.activeTurnNotSteerable`）、待ち行列に残して `delivering` を返す
  - 会話に「圧縮中のため、圧縮が終わってから送信します」（review は「レビュー中のため、レビューが終わってから送信します」）を追加する
- 空いているか、turn が無い・替わっていたら、`thread/queue/start` でその 1 件を codex に始めさせる
  - `turn/start` で送ると、空いたときに codex が同じ発言を始めることがあるためである
- ほかの turn が動いていて始められなければ、待ち行列に残して `delivering`。もう始まっていれば `nothing_waiting`
- ほかの断りは失敗で返す

### 途中送りの裏回し

［今すぐ送信］を押さなくても、生成中に送った Claude の発言が CLI の待ち行列に入る（`command_lifecycle` の `queued`）と、daemon は前景の task を裏に回す。Desktop が普通に送ったときと同じ規則である。

- 対象は、主の流れの前景の task のうち、tool_use から `steerDetachAge`（3 秒）たったもの。`background_tasks` を送る
- 1 つの発言で回すのは 2 つまで（`steerDetachLimit`）
  - 回せた task は `task_backgrounded` を待たずに、その場で前景から外す。試し直しで数え直さない
- 回せなければ `steerDetachRetry`（1 秒）ごとに試し直し、発言が待ち行列を出るか `steerDetachGiveUp`（15 秒）でやめる
- 控えの読み直しの間は始めない
- 回せる tool（task になったものと、task になるのを待っているもの）の数は、会話の様子の `detachableTools` に載せる
  - 0 なら載せない。数が変わるたびに載せ直す
  - アプリの［今すぐ送信］の説明が、裏に回すか生成を止めるかを書き分けるのに使う
- 裏に回った・初めから裏で起動した tool の結果の発言には、裏のタスクの id を `backgroundTaskID` で付ける
  - Bash は `toolUseResult` の `backgroundTaskId`、Agent は `status` が `async_launched` の `agentId`
  - `TranscriptParser` が付けるので、履歴にも付く

### 待っている発言の取り下げ（`cancel_queued`）

- 待っている発言（`value` は発言の uuid）を、Claude は CLI の `cancel_async_message` で待ち行列から外し、`{"cancelled": Bool}`（Kit の `ConversationQueuedCancel`）を返す
  - 外せたら受付は cancelled で終わる
- codex は `thread/queue/delete` で削除する。削除できなければ（もう始まっていた）`cancelled: false`
- アプリの［編集］は、取り下げてから修正した文を送る

### MCP の server（`mcp_status`・`mcp_reconnect`・`mcp_toggle`）

- 動いている会話だけで使える。止まっていれば 409 `conversation_stopped`
- `mcp_status` の `payloadJSON` は、daemon が組み直した `ConversationMcpStatus`
  - server ごとの名前・状態・scope・source・名乗った名前と版・tool の数・繋ぎ方（設定の `type`。stdio・http・sse・claudeai-proxy など）を載せる
  - CLI の応答の `config`（stdio の env・HTTP の headers）と `error`（server が返した文）は返さず、ログにも書かない
- `mcp_toggle` で切ると、CLI が `~/.claude.json` の `projects[<cwd>].disabledMcpServers` に書く（2.1.302 で実測）
  - そのフォルダで動く Claude Code（TUI を含む）全部に効き、プロセスが終わっても残る

### 指示の反映

taskboard の指示・tool を変えた後に、このマシンの会話を停止せずに新しい MCP と変更の通知を届ける（`InstructionRefresh`）。呼び出し口は `POST /v1/conversations/refresh`（daemon の token だけ）、`taskboard conversation refresh [--note-file <path>|-]`、MCP の `session_refresh`。配布の手順は daemon の入れ替えの後に CLI を呼ぶ。

- MCP: 動いている host の会話（Claude Code・codex）に、server `taskboard` の `mcp_reconnect` を送る
  - 静かな会話（`LiveConversation.isResting`）にはすぐ送る。ツールの呼び出しの途中で再接続しないため、生成中・問いの途中の会話は入力待ちになったとき（`onIdle`）に送る。この受け手は、回答を届ける受け手より先に回す
  - daemon の入れ替えの直後は、記録を読み直し終えるまで会話が静かと判定されない。待っている会話には 30 秒後に 1 回だけ再試行する
  - 止まった会話には送らない。再開すると MCP も新しい実行ファイルで起動する
- 通知の文（`note`、4,000 字まで）: 渡したときだけ、Claude Code のセッションの次の UserPromptSubmit か PostToolUse の文脈に 1 回だけ追加する。会話に発言は送らない
  - 対象は、動いている host の会話と、完了・見送りでないタスクに紐づく端末のセッション
  - host の会話には UserPromptSubmit の callback で追加する。端末のセッションには印（`FeedbackMarkers`）を置き、PostToolUse・UserPromptSubmit の hook が `hookPrompt` の `context` で受け取る
  - 端末で動いているかは daemon に分からないので、終わったセッションにも印が残る
- 待っている再接続と通知の文は daemon の記憶だけに持つ。daemon を起動し直すと消える
- 応答は、すぐ再接続した数・ターンの終わりに再接続する数・失敗した数・通知の文を追加するセッションの数

### コネクタの認証

動いている会話だけで使える（2.1.303 で実測）。

- `mcp_authenticate`（`value` は server の名前）は、CLI の `mcp_authenticate` の応答から `authURL`・`requiresUserAction`・`callbackExpected` だけを `ConversationMcpAuthentication` で返す
  - callback の port と state は返さない
- 応答の行に認証の URL があるので、会話が空いていてターンの終わりと同じ条件（問い・照らし直し・待ち行列・裏のタスクが無い）なら、その行まで agent host の控えを切る
  - 生成中なら、ターンの終わりの trim に任せる
- 認証の URL と callback の URL は、要求した端末への応答にだけ載せる。ログ・state・DB・知らせに載せない
- 認証の後の繋ぎ方は端末で違う
  - 同じ Mac: CLI が localhost の callback で待っていて、ブラウザが戻ると CLI が自分で繋ぐ。アプリは `mcp_status` を 3 秒ごとに 5 分まで取得し直す
  - 別の端末: 下の [別の端末からの認証](#別の端末からの認証)
  - claude.ai のコネクタ（`claudeai-proxy`）: `callbackExpected` が false で、claude.ai の画面で認証した後に `mcp_reconnect` で繋ぐ
- `mcp_clear_auth` は、CLI が持つその server のトークンを削除する。その後は needs-auth

### 別の端末からの認証

戻り先（認証のページの `redirect_uri`）は、CLI が自分の Mac で待っている port と同じ番号の localhost である。別の端末ではそれがその端末の localhost になるので、アプリが受けて daemon に渡す。

- アプリが同じ port を loopback だけで受ける（`ConnectorCallbackCatcher`）
  - 受け始めてから認証のページを開く
  - 戻り先の path に、認証のページと同じ state と（code か error）の付いた要求を 1 回受けたら閉じる。state の違う要求は 404 で受け流す
  - 待ち受けはコネクタごと
- 受けたアドレスを `mcp_oauth_callback`（`callbackURL`）で渡す
- iPhone・iPad は認証のページをアプリの中の Safari で開く。Safari のアプリに移るとアプリが止まり、戻り先を受けられないためである
- 受けられなければ（port が使われている・待ち受けが落ちた）、開いたページのアドレスを貼る形に落とす
- daemon は Kit の `OAuthLinks.callback` で確認する
  - 127.0.0.1・localhost の http、userinfo と fragment なし、query に state と（code か error）、4KB まで
- 確認できたら CLI に `mcp_oauth_callback_url` を送り、続けて `mcp_reconnect` を送る（callback だけでは needs-auth のまま）
- どちらかが失敗したら `mcp_status` を取得し、その server が connected なら成功として返す
  - 応答だけが失われて送り直すと、CLI は 2 回目を「No active OAuth flow」で断るためである
- CLI（`taskboard conversation control <id> mcp_oauth_callback <server>`）は、アドレスを標準入力から読む。認証のコードを引数に含めない

### MCP の server からの問い

CLI の `elicitation` を、問い（`ConversationRequest` の `elicitation`）にする（2.1.303 で実測）。

- form は MCP の仕様の範囲だけを欄にする
  - 平らな object の文字・数・整数・真偽・1 つ選ぶ文字の選択
  - format・長さ・範囲・既定・必須
  - 欄 20・選択肢 100・schema 64KB まで
- 範囲の外（多く選ぶ選択・入れ子・知らない鍵など）と、開けない URL と知らない mode は、断る・取り消すだけを受ける
- 欄の順は、CLI の行の `requested_schema` の文から取る
- 答え（`action`・`content`）は、Kit の `Elicitation.check` で確認してから CLI に `{action, content}` で返す。合わなければ CLI に送らずに 400
- url の開く先の扱い
  - state・DB・ログ・知らせ・MCP と CLI の文には、scheme・host・port だけを載せる
  - 全文は会話の actor のメモリにだけ持つ
  - ［開く］の要求（`control` の `elicitation_url`、`value` は問いの id）の応答で、`OAuthLinks.openable` を通してから返す
- 問いの行は、答えるまで agent host の控えに残す。daemon が起動し直したら、読み直しで開く先を取得し直す。答えた後のターンの終わりの trim で切る
- CLI の `initialize` の待っている問いの一覧に MCP の問いは載らないので、照らし直しでは外さない
  - 答える・CLI の取り消し・子が終わる・（読み直しで得た問いは）ターンの終わりで外す
- ログは server の名前と mode だけ
- MCP の `session_answer` は `action`・`content`、CLI は `conversation answer --action --content` で答える

### 読む画面とその場の操作

次の制御は、どれも動いている会話だけで使える（Claude Code 2.1.303 で実測）。daemon は CLI の応答から必要な欄だけを Kit の型に写して返す。codex の会話での扱いは [codex の会話の制御](#codex-の会話の制御)。

- `export_conversation`（`/export`）: CLI の `export_conversation` の本文と、CLI が付けるファイル名を返す（`ConversationExport`）
- `permission_rules`・`hooks`・`memory`・`skills`（`/permissions`・`/hooks`・`/memory`・`/skills`）: `list_permission_rules`・`get_hooks_listing`・`get_memory_dialog`・`get_skills_dialog` を読むだけ
  - hook は event・matcher・出どころ（元の名前と plugin の名前。CLI の英語の説明は返さない）・種類・動くものの文字・`timeoutSeconds`・`statusMessage` を返す
  - hook には、書き換えられる行の鍵（`editKey`。中身のハッシュ。[設定の書き込み](#設定の書き込み)）と、置き換え・外すことができるか（`editable`）も付ける。`editable` は、鍵があり、出どころが user・project・local の設定の行のときに true で、daemon が断る条件と同じ
  - 規則は外せるか（`editable`）を返す
  - メモリは、自動のメモリとその整理の有効と、替えられるか（`autoMemory`・`autoDream`）も返す
- `sandbox`: `get_sandbox_dialog` を読むだけ（`ConversationSandbox`）
  - 使えるか・上の層で固定か・動き方・sandbox の外で動かすのを許すか・外で動かすコマンドの決まり・依存が不足しているか
- `side_question`（`/btw`）: `value` の質問を `side_question` で聞き、答えの文だけを返す
  - 会話の記録には入らない。待つのは 180 秒まで
- `add_directory`（`/add-dir`）: `register_repo_root` を送る
  - CLI が受けるのは、今の作業フォルダか起動の `--add-dir` の下だけ。ほかは CLI の断りのまま失敗にする
  - アプリは今の作業フォルダの下のパスを指定するよう案内する
- `set_cwd`（`/cd`）: `set_cwd` を送る
  - `ok` のときだけ記録の作業フォルダを替え、差分を取得し直す。CLI が transcript を新しいフォルダの置き場へ移す（元のフォルダからの `--resume` でも開ける）
  - `needs_trust`（ホームの下の信頼していないフォルダ）と `rejected`（理由）は、記録を変えずに返す
  - 信頼は daemon もアプリも与えない（`trust_accepted` を送らない）
  - CLI の `message`（パスを含む）は返さない

### 裏のタスク（`list_background_tasks`）

`list_background_tasks`（`/tasks`）は、daemon が持っている今の裏のタスクを返す（`ConversationBackgroundTasks`。CLI には聞かない）。

- daemon は `system/task_started`（id・`task_type`・`description`）と終わりの知らせで、裏のタスクを持つ
- CLI が `system/background_tasks_changed` を送ると、その一覧で置き換える
  - 一覧は主の流れの task で、前景のものも入り、subagent の中のものは入らない
  - 控えから行が落ちて数が分からなくなった会話（`known: false`）も、分かった印に戻す（自動で止める方針がまた効く）
- 各タスクの `backgrounded` は、前景（false。Claude が結果を待っている）か裏（true）か
  - `task_started` の `is_backgrounded` と `task_updated` の `patch.is_backgrounded` から付ける
  - 一覧の行には載らないので、置き換えても引き継ぐ
- `task_output` は `get_task_output`（出力の末尾 8KiB まで）、`stop_task` は `stop_task` を送る。どちらも `value` がタスクの id
- 会話の様子の `backgroundTaskStates`（Kit の `ConversationBackgroundTaskState`）の並べ方
  - 裏に回っている（`backgrounded` が false でない）タスクを、`running` で始めた順に並べる
  - 続けて、終わったものを終わった順に新しい 100 件まで並べる
  - codex は載せない
- 終わり方は、`task_notification` の `status`・`task_updated` の `patch.status` から決める
  - `completed`・`failed`・`stopped`（`killed`・`stopped`）
  - 知らない値・プロセスの終わりで終わったもの・知らせなしに CLI の一覧から消えたものは `ended`。後から知らせが届けば修正する
- 終わったものはプロセスが終わっても覚えておく。daemon が起動し直したら、控えの読み直しで再作成する
- id はツールの結果の `backgroundTaskID` と同じ値で、アプリはツールの行の様子に使う

### ログイン（`login`）

`login`（`/login`）は `claude_authenticate`（`loginWithClaudeAi`）を送り、CLI の OAuth の流れを端末から進める。

- 応答の `manualUrl`・`automaticUrl`（どちらも https のときだけ）を、`ConversationLogin` で要求した端末にだけ返す
  - 空いていれば、応答の行まで agent host の控えを切る（生成中ならターンの終わりの trim）
  - ログインの URL・コード・アカウントは、ログ・state・DB・知らせに載せない
- 会話の Mac のアプリは `automaticUrl` をブラウザで開く。CLI が 127.0.0.1 で戻りを待つ
- ほかの端末は `manualUrl` を開き、ページに出たコード（`<code>#<state>`）を `login_code` の `code` で渡す
  - `value` でなく `code` で渡す。CLI は標準入力から読む
- daemon は形と、`manualUrl` の state と同じかを確認してから `claude_oauth_callback` に渡し、応答を待たない
  - 1 つの流れに 1 回だけ。state の無いページは始めない
- 終わりは、HTTP の要求から切り離した `claude_oauth_wait_for_completion` で知る
  - 時間で切らない。応答に `account` があるときだけ成功
  - 会話の `login`（`waiting`・`succeeded`・`failed`。DB には書かない）に載せる
- 2 回目の `login` は CLI が同じ流れのページを返すので、待ちは 1 本のまま
- 会話が止まると `login` を外す。CLI の流れはプロセスと一緒に終わる
- daemon が起動し直すと段階は消え、もう一度 `login` すると同じ流れに戻る
- 認証情報は流れが終わったときだけ CLI が書き、その Mac の Claude Code 全部に効く

### コンテキストの内訳（`context_breakdown`）

- `get_context_usage` の `categories`（名前・トークン・`used`／`deferred`／`buffer`／`free`）と、合計・上限・自動圧縮を始める量を、`ConversationContextBreakdown` に組み直して返す
- 応答の全体は 85KB あるので、区分のほかは返さない
- state には載せない

### codex の会話の制御

codex 0.162.1 で実測した。`CodexControls` が応答を Claude と同じ Kit の型に写す。`side_question`・`add_directory`・`login_code`・`sandbox` は無く、`engine_unsupported` を返す。

#### MCP の server

アプリのコネクタの欄は、Claude と同じ制御の種類で操作する（動いている会話だけ）。

- `mcp_status`: `config/read` の `mcp_servers` と `origins` に、`mcpServerStatus/list` の実行中の状態・名乗り・ツールの数を合わせる
  - 有効・無効は `enabled`。書いていなければ有効
  - `origins` は層の名前を `scope` にする。`enabled` の鍵の出どころを先に使い、無ければその server の鍵の出どころのうち、`includeLayers` の `layers` で最も優先される層を使う。`layers` は優先の高い順で、project が user より先（実測）
  - `mcpServerStatus/list` には thread を渡し、頁をたどる
  - 状態は Claude の言葉（connected・failed・needs-auth・pending・disabled）に写す
  - 設定の url・headers・env の値は写さない
  - codex は呼ばれるたびに繋がらない server を試し直し、1 つでもあると 30 秒かかる（実測）。全部の頁を通して 45 秒の期限を 1 つ置き（各頁の要求には残りの時間を渡す）、間に合わなければ設定だけで返す（状態は pending）
- `mcp_toggle`: 下の `edit_settings` の `mcp_server` と同じ書き込み（ユーザーの設定の `enabled`）と、`config/mcpServer/reload` を送る
  - ユーザーの設定に書くので、そのマシンの codex のすべてのセッションに効く
- `mcp_reconnect`: `config/mcpServer/reload` を送る。codex は server ごとに繋ぎ直せず、全部を読み直す
- `mcp_authenticate`: 会話の app-server の `mcpServer/oauth/login`（`timeoutSecs` 600）で始め、`ConversationMcpAuthentication`（`requiresUserAction` と `callbackExpected` は true）で返す
  - app-server は資格情報をプロセスごとに覚えるので、マシンの接続（`CodexMachine`）でなく会話の app-server で認証する
  - 待ちの表（`CodexOAuthLogins`。`loginId` だけでの照らし合わせ、戻り先の確認、600 秒の時間切れ）は、マシンの接続と同じものを使う
  - 応答の行に認証の URL があるので、空いていれば（問いと生成中の turn が無い）その行まで agent host の控えを切る
- `mcp_oauth_callback`: 待っている認証の redirect_uri（port・path・state）と同じ戻り先だけを、そのマシンの上で 1 度 GET する（redirect は追わない）
  - `mcpServer/oauthLogin/completed` を `ConversationTiming.control` まで待つ
  - 成功なら `config/mcpServer/reload` の後に返し、失敗なら 502
  - 待ちが無い（済んだ・時間が過ぎた・子が終わった）送り直しは 502
  - この Mac では、codex が戻り先を自分で受ける。完了の知らせが届いたら、制御を待たずに `config/mcpServer/reload` を送る（認証の後に、動いている server が自分で繋ぎ直すかは確認していない）
- `mcp_clear_auth`: `config/read` の `mcp_servers` にある名前だけを受ける（無ければ 400）
  - `codex mcp logout -- <名前>` を、会話を起動するときと同じ確認した版の codex と環境で実行し（`CodexConnectors.logout`）、`config/mcpServer/reload` を送る
  - 失敗は理由の種類だけを返す（502）

#### 書き出しと裏のタスク

- `export_conversation`: codex に書き出しの method は無いので、`thread/items/list` を古い順に全部の頁で読み、Claude Code の書き出しと同じ記号の文にする
  - 人の発言は `>`、返事とツールは `⏺`、結果は `⎿`
  - 考えている途中（reasoning）は含めない
  - item は codex が返す順（終わった順）で、裏に回ったコマンドは終わった後に並ぶ
  - ファイル名は時刻と最初の指示（`yyyy-MM-dd-HHmmss-<指示の 1 行目の文字と数字、50 字まで>.txt`）
- `list_background_tasks`: `thread/backgroundTerminals/list`（experimental）を頁をたどって読む
  - タスクの id は `processId`。`type` は `background_terminal`、`description` はコマンド。`cwd`・`pid`・`cpuPercent`・`memoryKB` も写す
- `task_output`: daemon が `item/commandExecution/outputDelta`（ターンの後も届く）を item ごとに貯めた末尾 8KiB
  - codex は起動直後の出力をツールの結果にだけ載せて知らせないことがあるので、いつも `truncated: true`
  - item が終わったら、貯めた分は捨てる
- `stop_task`: `thread/backgroundTerminals/terminate` を送る。終わっていて `terminated: false` でも成功にする
- 会話の様子の `backgroundTasks` は、終わっていないコマンドの item（`item/started` から `item/completed` まで）のうち、今のターンのものでない数
  - codex に裏へ回ったことの知らせは無いが、自分で終わっても止めても、ターンの後に `item/completed` が届く（実測）
  - 控えの行が落ちたときと、daemon が起動し直して控えを読み終えたときは、`backgroundTasksKnown` を false にし、`thread/backgroundTerminals/list` で読み直して合わせる（控えはターンの終わりまで切ってあり、その前に始まったコマンドは控えに無い）
  - 数が 1 以上か分からない間は、idle での自動停止・予約の会話の終わりの停止をしない。止めると app-server ごと裏のターミナルが終わるためである

#### codex の読む画面

- `permission_rules`: codex に Claude Code の形の規則は無く、`rules` は空
  - `settings` には、まず今の会話に効いている値を `source: session` で置く。thread を開いた応答と `thread/settings/updated` の承認の方針・sandbox・ネットワーク・権限 profile で、daemon が起動し直した後は taskboard が渡している値
  - 続けて、`config/read{cwd}` の `approval_policy`・`approvals_reviewer`・`sandbox_mode`・`sandbox_workspace_write` の真偽・`default_permissions`・作業フォルダに効く `projects.<path>.trust_level` を、層の名前（`origins` の `user`・`project` など）つきで並べる
  - `directories` は、thread の workspace root と書けるフォルダ
  - `config/read` は MCP の server のヘッダなどの秘密も返すので、ほかの鍵は写さない
- `hooks`・`skills`: `hooks/list`・`skills/list` を `cwds: [作業フォルダ]` で読む
  - hook の出来事は Claude Code と同じ形にする（`sessionStart` → `SessionStart`）
  - hook は `enabled`・`trust`・`sourcePath`・`timeoutSeconds`・`isAsync`・`statusMessage`・`managed` と、書き換えと信頼に使う `editKey`（[設定の書き込み](#設定の書き込み)）を返す
  - 置き換え・外すことができるか（`editable`）は、daemon が断る条件と同じく、管理者のものでなく、ユーザーの `config.toml`（`config/read` の user の層のファイル）にある hook のときに true。読めなければ載せない。有効と信頼は `editKey` があれば替えられる
  - 読めなかったファイル（`problems`）と `warnings` も返す
  - mcpTool の hook の動くものは `server/tool`
  - skill は出どころの `scope`（user・repo・system・admin）、無効なら `state: off`、`path`・`plugin`・`shortDescription` を返す
- `memory`: thread を開いた応答の `instructionSources`（AGENTS.md など読み込んだ指示のファイル）を返す
  - codex の置き場（`initialize` の `codexHome`）の下は `user`、ほかは `project`
  - daemon が起動し直して、開いた応答を見ていない会話は失敗にする

#### 作業フォルダとログイン

- `set_cwd`: codex の `thread/settings/update`（experimental）はどんなパスも確認せずに受けるので、daemon が確認してから送る
  - `~` を展開して実体のパスにする。無ければ `rejected`（`not_found`）、フォルダでなければ `rejected`（`not_a_directory`）で送らない
  - フォルダなら `cwd` を送り、記録の作業フォルダを替えて差分を取得し直す
  - codex は替えた作業フォルダを thread に残し、次の `thread/resume` はそのフォルダで戻る（指示のファイルもそのフォルダのものになる）
  - codex にフォルダの信頼の問いは無く、`needs_trust` は返さない
- `login`: `account/login/start{type: chatgptDeviceCode}`（localhost の戻りを通らない）で始める
  - アプリはログインのシートにページとコード（`userCode`）を表示し、人がページでコードを打ち込む。貼り返すコードは無い
  - 応答の確認のページ（https のときだけ）とコードを、`ConversationLogin` の `manualURL`・`automaticURL`（同じページ）と `userCode` で、要求した端末にだけ返す
  - 問いが無く生成中でなければ、応答の行まで agent host の控えを切る
  - 前の流れが残っていれば、`account/login/cancel` で取り消してから始める
  - 終わりは、同じ `loginId` の `account/login/completed`（`success`）で会話の `login` を `succeeded`・`failed` にする
  - ページ・コード・`loginId` は、ログ・state・DB・知らせに載せない
  - ログインは codex の置き場の認証を替えるので、その Mac のすべての codex に効く

### 設定の書き込み

`control` の `edit_settings` は、権限の規則・hook・メモリ・skill・sandbox・MCP の server の設定を書く。`edit` に `ConversationSettingsEdit` を渡し、応答は `ConversationSettingsEditResult`。動いている会話だけで使える（Claude Code 2.1.304 と codex 0.162.1 で実測）。

- 書ける設定は engine ごとに違う（Kit の `supports(edit:)`）。無いものは `engine_unsupported`
- Claude は CLI の隠しのサブコマンドで書き、codex はユーザーの `config.toml` を `config/batchWrite` で書く

| 書く対象 | Claude の書く先 | codex の書く先 |
|---|---|---|
| hook | `scope` の層 | ユーザーの `config.toml` |
| skill | `.claude/settings.local.json` | `skills/config/write` |
| MCP の server | `mcp_toggle` | ユーザーの `config.toml` |

#### Claude の会話の設定

daemon は、Claude Code の隠しのサブコマンドを、確認した版の CLI で、会話の作業フォルダで起動する（`ClaudeSettingsEdits`。30 秒で打ち切る）。会話のプロセスには送らない。

- サブコマンドは VS Code の拡張が使う `claude edit-permission-rules`・`edit-hook`・`edit-memory-settings`・`edit-skill-overrides`・`edit-sandbox-settings`
  - どれも `--json` で、stdin に 1 件の編集の JSON を渡す
- 環境は、ログインシェルの環境から `CLAUDE_CODE_CHILD_SESSION`・`CLAUDECODE` を外したもの。Claude Code の中から起動されたと見ると、書くのを断るためである
- 書く先
  - 権限の規則と hook は `scope`（`userSettings`・`projectSettings`・`localSettings`）
  - メモリ（自動のメモリとその整理）はユーザーの設定
  - skill の状態と sandbox は、作業フォルダの `.claude/settings.local.json`
  - ユーザーの設定は、その Mac のすべての会話に効く
- 動いている CLI は書いたファイルを自分で読み直す（hook は 1 秒ほど、権限の規則・メモリ・sandbox は 3 秒以内に読む画面に出た）。そのため `needsRestart` は false で、`reload_skills`・`reload_plugins` も送らない
- 権限の規則は追加する（1〜100 個）か外す（1 個。読む画面の `rule` の文字のまま）
  - 読む画面の規則には、外せるか（`editable`。出どころが上の 3 つの層）を付ける
- hook の置き換え・外すは、読む画面の行の `editKey` で指す
  - 鍵は、一覧の行の中身（`editable.config`）と出来事・層・matcher のハッシュ。中身（http の hook のヘッダなど）はアプリに渡さない
  - daemon は書く直前に `get_hooks_listing` を取得し直し、鍵の合う行の中身を CLI の `target` に渡す。一覧を開いた後に変わっていれば `not_found`
- sandbox は `mode`（auto-allow・regular・disabled）と `allowUnsandboxedCommands` だけを書く
  - sandbox の外で動かすコマンド（`excludeCommand`）は、CLI に追加する形しか無く外せないので書かない
  - 読む画面の `sandbox`（`get_sandbox_dialog`）は、状態と依存が不足しているかを返す。英語の誤りの文は写さない
- 断りの理由は、hook は CLI の `code`、ほかは CLI の文で分ける
- 設定のファイルは、CLI が書くたびに全体を書き換える。外した後も空の配列・空の表が残り、鍵の順も変わるので、元のバイト列には戻らない（意味は戻る）

#### codex の会話の設定

codex が書けるのはユーザーの `config.toml` だけである（`CodexSettingsEdits`）。

- daemon は `config/read`（`includeLayers`）の user の層の中身と版を読み、書き換える表と配列を丸ごと作って `config/batchWrite` に渡す
  - `expectedVersion`（user の層の版）と `reloadUserConfig: true` を付ける
  - `upsert` は入れ子の表を深く混ぜて鍵を外せないので使わない
  - 版が衝突したら（人がファイルを修正していた）1 回だけ読み直して再作成し、続けば `conflict`
- codex の書き込みはどれもユーザーの設定なので、その Mac のすべての codex に効く
- 書くたびに codex がファイルを書き換え、外した後も空の表（`[hooks]` など）が残る

権限の設定（`permission_setting`）:

- 書ける鍵は `approval_policy`・`sandbox_mode`・`default_permissions`・`approvals_reviewer`・`sandbox_workspace_write` の `network_access`・`exclude_tmpdir_env_var`・`exclude_slash_tmp` だけ
  - ほかの鍵には、MCP の server のヘッダなどの秘密がある
- 値の検証は codex に任せる（config の `approval_policy` は `untrusted` を受けない）
- taskboard は thread を開くとき（`thread/start`・`thread/resume`）に承認の方針と sandbox を、turn ごとに承認の方針を渡し、それが config の `approval_policy`・`sandbox_mode`・`default_permissions` に勝つ
  - この 3 つは taskboard の会話に効かない（端末で起動する codex には効く）。応答は `overriddenBy: permission_mode`
- `sandbox_workspace_write` の値は、開くときに渡す `workspace-write` に重なる。ただし動いている thread には `reloadUserConfig` でも届かない（ネットワークを許しても、その thread のコマンドは外に出られなかった）
- `approvals_reviewer` は taskboard が渡さないので、開いたときの設定が効く
- `sandbox_workspace_write` と `approvals_reviewer` は `needsRestart: true`。会話を起動し直すと `thread/resume` で入る
- 上の層が値を上書きしている（`okOverridden`）ときは、`overriddenBy` にその層の名前（`system` など）を設定する

hook:

- 追加・置き換え・外すは、`hooks.<出来事>` の配列を書き換える
  - 配列の要素は group の `matcher` と `hooks`。handler は `type`・`command`・`timeout`・`statusMessage`
  - 種類は command だけ（0.162.1 は prompt の hook を読み飛ばす）
  - 出来事は codex の一覧にあるものだけ（知らない名前を codex は黙って受けて無視する）
  - 置き換え・外すのは、ユーザーの `config.toml` の hook だけ。`hooks.json` やほかの層のものは `locked`
- 有効と信頼（`hook_state`）は `hooks.state` の表に書く
  - 鍵は「ファイルのパス:出来事:配列の位置:handler の位置」、値は `trusted_hash`・`enabled`
  - 信頼は今の中身の hash（`currentHash`）を書き、外すと hash だけを削除する
  - 置き換えた hook は中身が替わるので `modified` になり、もう一度信頼するまで動かない
- 外すと後ろの hook の位置が詰まり、信頼の鍵がずれる。同じファイルの同じ出来事の鍵を詰め直す（詰め直さないと、後ろの hook の信頼が外れる）
- 読む画面の `editKey` は、`key` と `currentHash` のハッシュ（管理者の hook には付けない）
  - daemon は書く直前に `hooks/list` を取得し直して鍵の合う行を探す。見た後に中身が替わった hook は `not_found` で、見ていない中身を信頼しない
- 追加した hook と信頼は、`reloadUserConfig` で、動いている thread の次のツールの呼び出しから動いた

skill:

- on と off だけを書く
- `skills/list` で、名前（同じ名前が複数あれば読む画面の `path`）からパスを取得して `skills/config/write` に渡す。codex は無い名前でも断らずに書く
- `skills/config/write` だけでは動いている thread に届かない（次に開く thread から）。続けて中身の無い `config/batchWrite`（`reloadUserConfig: true`）で読み直させると、次の turn から効いた

MCP の server（`mcp_server`）:

- ユーザーの設定にある server の `mcp_servers.<名前>.enabled` だけを書き、`config/mcpServer/reload` で起動し直す
  - 動いている thread の `mcpServerStatus/list` が `disabled` になった
- ほかの層だけにある server は `locked`。ユーザーの設定に `enabled` だけの表ができるためである
- 無い名前と、点を含む名前は書かない
- Claude の会話は今の `mcp_toggle` を使う

### plugin と marketplace

`plugin`・`marketplace` は両 engine で使える（Claude Code 2.1.304 と codex 0.162.1 で実測）。

#### plugin の読む画面

- 読む画面の `plugins`（`ConversationPlugins`）は、インストールした plugin・インストールできる plugin・marketplace を返す
- インストールできる plugin は公式の目録で数千件（Claude は 3,603 件・2MB）ある。`value` の文字で id・名前・説明を絞り、200 件までにして総数（`availableTotal`）を添える
- アプリは会話の［プラグイン］のシート（`/plugin`。Claude は `/plugins`・`/marketplace`、codex は `/plugins` も）で表示する
  - `shownCommand`・`confirmation` が返ったときだけ、シートの中で確認してから送り直す

#### Claude の会話の plugin

daemon は `claude plugin` のサブコマンドを、edit-* と同じ環境で会話の作業フォルダから起動する（`ClaudePlugins`）。

- サブコマンドは `install`・`uninstall`・`enable`・`disable`・`update`・`configure`・`list`・`marketplace add|remove|update|list`。どれも `--json`
- git や npm から取得するので、3 分・16MB まで受ける
- 結果は stdout の最後の行（前に人向けの文が出る）
- id・名前・source は、`-` で始まるもの・空白を含むものを受けない（オプションと読まれる）
- 動いている CLI は plugin の変化を自分では読み直さない（インストールしても切っても、4 秒たって skill の一覧が変わらなかった）
  - daemon は書いた後に `reload_plugins` を送る。その場で入る（更新した版の中身も）ので、`needsRestart` は false
- marketplace が決めたコマンドでインストールする plugin（source が `command`）は、1 回目に CLI が `command_source_refused` と `shownCommand`（コマンドと sha256）を返して入れない
  - daemon は結果の `shownCommand` で返す
  - 人が見て選んだら、`acceptCommand` に sha256 を載せた要求で `--accept-command` を付けてインストールする
  - 目録かコマンドが替わっていれば、CLI はまた `shownCommand` を返す
- 外すときは `--keep-data` を付け、データの置き場（`~/.claude/plugins/data/<id>/`）を残す
  - ただし保存した設定（userConfig。秘密の値を含む）は、`--keep-data` でも消え、再インストールしても戻らない
  - daemon は `configure --json` で値のある設定の名前を取得し、あれば `confirmation`（`loss: options`、外す plugin と層・設定の名前・`digest`）を返して外さない
  - `configure` が読めない（終了コード・時間切れ・出力の上限・JSON の誤り・`configured` の型の違い）ときは、設定なしとみなさず失敗にする
  - 層を省いたら、インストールした層で外す
- データごと削除する（`purge`）は、`--keep-data` を付けずに外す。いつも `confirmation`（`loss: data`）を返す
- 確認した後の送り直しは、`confirm: true` と `confirmDigest`（前の `confirmation.digest`）を付ける
  - daemon は書く直前の対象（外す plugin と層、消える設定の名前）から digest を再計算する
  - 合わなければ（人が見た後に対象が増えた・替わった）書かずに新しい `confirmation` を返す
  - 確認した状態は daemon に持たない（コマンドでインストールする plugin の sha256 と同じ考え方）
- marketplace を外すと、CLI はその marketplace の plugin をデータと設定ごと外す。daemon は次の順で外す
  1. `plugin list --json` で外す plugin を決める。配列でない・項目に id か層が無い・JSON の誤りは、空とみなさず失敗にする（plugin を外すときも同じ）
  2. その plugin を、インストールした層で `--keep-data` で外す。設定があれば `confirmation` を返す（確認する対象は外す plugin の全部）
  3. marketplace を外す。データは残った
- 層を付けたら、その層の plugin だけを外す
  - その層が marketplace を宣言していない（層の設定のファイルの `extraKnownMarketplaces` に無い）ときは、CLI は plugin を外した後で `not_configured` で断る。そのため daemon が書く前に `not_found` で断る
- 途中で失敗したら（marketplace の削除の 2 件目で CLI が断ったなど）、外せた分は戻さず、インストールした plugin の一覧を読み直して `reload_plugins` を送ってから失敗を返す
- 切った plugin を切る（`already_in_goal_state`）は成功にする。インストールしていない plugin を外すのは `not_found`

#### codex の会話の plugin

- 使う method は `plugin/install`・`plugin/uninstall`・`marketplace/add`・`marketplace/remove`・`marketplace/upgrade`（`CodexPlugins`）
  - `plugin/install` は、`plugin/list` で id から名前を取得する。ファイルの marketplace は `marketplacePath`、目録だけのものは `remoteMarketplaceName` を取得する
- 有効と無効は、config の `plugins` の表に `{"<id>": {"enabled": …}}` を upsert する（id の点で鍵が切れないように）
- どれもユーザーの設定だけに書く
- 入れた・切った・外した plugin は、動いている thread の次の turn から効いた（`needsRestart` は false）
- インストールした plugin のアプリでログインが必要なものは、`appsNeedingAuth` に名前で返す
- codex に plugin ごとの更新は無く、`update` は再インストールする（新しい版が cache に入った）
- `marketplace/upgrade` は git の marketplace だけで、ファイルの marketplace は断る（`other`）
- codex は外してもデータの置き場を削除しないので、`purge` は無い（invalid）
- marketplace が決めたコマンドでインストールする plugin は一覧に出ず、インストールしようとすると `not_found`
- `marketplace/remove` は plugin を外さず、config と cache が marketplace の無いまま残る
  - daemon は先に、その marketplace のインストールした plugin を外してから marketplace を外す
  - `plugin/list` の形が違う（`marketplaces` が無い・項目に id か `installed` が無い）ときは、空とみなさず書く前に失敗にする
  - 途中で失敗したら、`plugin/list` を読み直してから失敗を返す

### 断りと秘密の扱い

- 設定の書き込みと plugin の操作が断られたら、409 `session_command_failed` を返す
  - params の `reason` には、理由の種類（duplicate・not_found・ambiguous・locked・file_error・invalid・conflict・other）だけを載せる
- engine の文（CLI の stdout・stderr・JSON の error と message、app-server の message）は、応答にもログにも出力しない。書いた値（規則・hook のコマンドの秘密）を引用しうるためである
- ログに残すのは、理由の種類・終了コード（app-server は JSON-RPC の code）・時間切れや上限の印だけ
- 成功の応答の `warnings` も、Claude の CLI の注意の文なので含めない（数だけをログに残す）
- 設定の書き込みは MCP の tool に含めない（アプリと API だけ）。エージェントが tool で自分の権限を広げる道を作らないためである
  - ただし同じユーザーで動くエージェントは、daemon の token のファイルを読んで API を直接呼び出せ、設定ファイルも直接書けるので、これは境界にならない
  - 境界は OS のユーザーで、アプリ専用の資格情報は作らないと決めた（2026-10-20）

## 履歴・フォーク・巻き戻し・Run・差分・シェル

会話の過去の発言は、CLI が書く transcript から読む。フォークと巻き戻しは transcript を写して新しい会話にし、差分・シェル・`@` の候補・全文検索は会話の作業フォルダと記録を相手にする。

### 履歴

`GET /v1/conversations/{id}/history?before=&limit=` は、今の Claude の会話 ID の transcript を後ろから読んで返す。

- `limit` は 1〜50、既定 20。範囲の外は 400
- transcript を後ろから 1MB ずつ読んで行に切り、新しい方から `limit` 件を古い順に返す
  - 1 回に読むのは 4MB まで。読み切れなければ、そこまでの分と次の cursor を返す
- cursor は「Claude の会話 ID.行の頭の byte の位置」で、daemon が作る
  - 200MB を超える transcript があるので、message の id から位置を探さない
  - 別の Claude の会話 ID の cursor（`/clear` の後）は末尾から読む。アプリは返った `agentSessionID` で手元を捨てる
  - 形の違う cursor は 400
- 1MB を超える行は中身を読まず、「大きい出力（n.nMB）を省きました」の印（id は `large-<行の頭の位置>`）にする
- transcript が無ければ空を返す
- `/clear` の前の分は別の transcript なので読まない
- `subagents=1` を付けると、ページの中の Agent の呼び出しのサブエージェントの発言を後ろに追加する（[チャットのサブエージェント](#チャットのサブエージェント)）
  - `limit` の件数に数えず、cursor は親の transcript の位置のまま

### フォークした会話の履歴

- フォークしてまだ transcript が無い会話は、元の transcript を地点の行まで読む。地点は人の発言の親の system・attachment の行でもよい
  - cursor は元の Claude の会話 ID で作る
- 頭まで読み終えたら、写し元へ続ける
  - CLI のフォーク・巻き戻しは、地点から親をたどって最後の圧縮の区切り（`compact_boundary`）までしか写さない。新しい transcript の頭が区切りなら、区切りより前は写し元の transcript にだけ残る（2.1.303 で実測）
  - daemon は transcript ができたときに、写し元（会話 ID と区切りの行の頭の位置）を `conversationSession` の `forkSourceSessionId`・`forkSourceEnd`（migration v27）に書く
  - 頭まで読んだページの cursor を「写し元の会話 ID.区切りの位置」にする。巻き戻しを重ねていれば順にたどる（64 段まで）
- 記録の無い会話（v27 より前に巻き戻した会話）は、transcript の頭が区切りで、`previousSessionId` の transcript に同じ区切りの行があるときだけ、そこを写し元とみなす
- フォークの地点（`messageID`）も、同じ並びで探す

### local コマンドの出力

local コマンドは、モデルを呼ばず CLI が答えるコマンド（`/usage`・`/reload-plugins`・`/context` など）である。

- 出力は transcript の `system/local_command` の行（`content` の `<local-command-stdout>`）から、発言にして返す
  - stream-json のライブの `assistant` の行（`local_command_source`）と同じ uuid・同じ中身にする（id は `<uuid>#0`）
  - 出力が空の `/clear` は返さない
- 会話で使えない組み込み（`commandOutcome`・`local_command_outcome` の kind が `unavailable_headless`）は、CLI の英語の文（「/theme isn't available in this environment.」）を返さず、「「/theme」は会話では使えません。」の通知の行（`notice`）にする（2.1.304 で実測）
- 型にある kind（`unknown`・`failed`・`restart_required`）は、出た文をそのまま返す。型に無い kind の行は読み飛ばす
- TUI で書かれた transcript（会話で戻した TUI のセッション）の local コマンドの出力に入る、端末の制御の並び（CSI・OSC・単独の ESC）は外す

### コマンドの一覧

- `GET /v1/conversations/{id}/commands` は、会話のプロセスが `initialize` の応答と `system/commands_changed` で知らせた一覧を返す
  - 項目は `name`・`description`・`argumentHint`・`builtin`・`aliases`
  - プロセスが終わっても最後に受けた分を残す（`source: session`）
- 一度も受けていなければ、`.claude` の skill と command だけを返す（組み込みなし、`source: catalog`）
- 一覧が変わったら、購読に `commands` を流す
- 名前と alias の解決は CLI に任せる

### フォーク

`POST /v1/conversations/{id}/fork {requestID, messageID?, prompt?}` は、同じタスク・cwd・モデル・effort・権限・題の会話を作ってすぐ起動し、新しい会話を返す。

- `prompt` があれば送る
- 同じ `requestID`（`forkRequestId`、UNIQUE、migration v18）は、作った会話を返す
- `messageID`（`#n` は落とす）の行は、元の今の transcript の末尾 4MB から探す。無ければ 404（kind `message`）
- `messageID` を省くと、作る時点の末尾の行を地点にする。送らずに止まって起動し直しても同じ地点になる
  - 元が生成中なら 409 `conversation_busy`
- 元がまだ送っていないフォークなら、その写す元の地点までの行から選ぶ。無ければ 409 `conversation_not_sent`
- 新しい Claude の会話 ID は daemon が振る

### 巻き戻し

`POST /v1/conversations/{id}/rewind {messageID, expectedAgentSessionID, files, dryRun}` は、人が送った発言（`messageID`）の前まで会話を戻す。`files` なら作業フォルダのファイルも戻す。

断る条件:

- `expectedAgentSessionID` が今の Claude の会話 ID と違えば 409 `conversation_changed`（古い画面からの要求と、送り直しの 2 回目）
- 生成中・ほかの操作の途中・裏のタスクが動いているか数が分からない間は 409 `conversation_busy`
- 問いを待つ間は 409 `question_pending`
- 戻せるのは最後の圧縮の区切りより後の発言だけで、それより前の発言は 400 `invalid_request`
  - dry run も同じ。アプリは前の発言に巻き戻しを表示しない

dry run:

- `dryRun` は会話を変えない
- `files` なら、`rewind_files {dry_run: true}` の結果（`canRewind`・`error`・`filesChanged`・`insertions`・`deletions`）を返す
- 止まった会話は、下の補助のプロセスで聞く

本番の流れ:

1. 会話のプロセスを止める
2. 1 つの transaction で、記録を新しい Claude の会話 ID に替える
   - `previousSessionId` に今の ID、`pendingForkSessionId`・`pendingForkAt` に今の ID と発言の親を書き、`rewindFilesPending` を立てる
   - 最初の発言まで戻すなら、新しい会話として始める
   - 次の起動は、フォークと同じ引数になる
3. ファイルは記録を替えた後で、補助のプロセスが戻す
   - 補助のプロセスは、別の host の key（`<会話の id>-rewind`）で `--resume <前の ID>` と checkpoint の環境変数を付けて起動する。hook は付けない
   - `initialize` の後に `rewind_files` を送る
   - 補助のプロセスが終わるまで、前の ID の予約をその key で持つ（その間に、ほかの起動が同じ会話を起動できない）

失敗の扱い:

- CLI がはっきり断ったら（`canRewind: false`・制御要求のエラー・起動できない）、記録を操作の前に戻して 502
- 結果が分からなければ（応答が無い・補助のプロセスが終わった）、巻き戻したまま `rewindFilesPending` を残し、会話の様子に `rewindIncomplete` を載せる
  - ファイルだけが戻って会話が戻らない状態を作らないためである
  - daemon が途中で終わったときも同じで、補助の key は記録の無い子として繋ぎ直しで止まる
  - `rewindIncomplete` は、次に送るか元に戻すと外れる

応答と購読:

- 応答の `draft` は、戻した発言の本文。アプリは入力欄に戻す
- `skippedLinks` は、戻せなかったリンクの数
- 購読には `reset` を流し、アプリは手元の履歴を捨てて取得し直す

### 巻き戻しを元に戻す・再適用する

- `POST /v1/conversations/{id}/rewind/undo {expectedAgentSessionID}` は、直前の巻き戻しを取り消して、前の Claude の会話 ID に戻す
  - 戻すのは会話だけで、ファイルは戻らない
  - 1 段だけで、2 回目は 409 `conversation_changed`
  - 前の ID がほかで動いていれば 409 `session_running`
  - 会話の様子の `canUndoRewind` が立っている間だけ使える
  - 元に戻すときに、巻き戻した先の ID と、まだ送っていなければフォークの印（`pendingForkSessionId`・`pendingForkAt`）を、記録の `redoSessionId`・`redoForkSessionId`・`redoForkAt`（v32）に取っておく
- `POST /v1/conversations/{id}/rewind/redo {expectedAgentSessionID}` は、元に戻した巻き戻しの先の Claude の会話 ID に戻す
  - 戻すのは会話だけで、ファイルは戻さない
  - もう一度元に戻せる（`previousSessionId` に今の ID）
  - 会話の様子の `canRedoRewind` が立っている間だけ使え、無ければ 409 `conversation_changed`
  - 元に戻した後に発言を送る（人・agent・taskboard の知らせ）か、もう一度巻き戻すと外れる。送った続きを捨てないためである
  - 巻き戻した先の ID がほかで動いていれば 409 `session_running`

### Run

`POST /v1/conversations/{id}/runs {code, language, messageID?}` は、コードブロックを会話のシェルで動かし、`ConversationRun` を返す（`ConversationRuns`）。

シェル:

- シェルは会話と種類（bash・zsh・fish）ごとに 1 本で、agent host の擬似端末（key は `run-<会話の id>-<種類>`、幅 200）で起動したままにする
- コードを 0600 のファイル（support ディレクトリの `runs/`）に書いて `.`（fish は `source`）で読ませるので、変数と cd が次の Run に残る
- 札とシェルの対応
  - bash・sh は bash、zsh は zsh、fish は fish
  - shell・console はログインシェル（bash・zsh・fish でなければ bash）
  - ログインシェルと同じ種類ならその実行ファイル、違えば `/bin/bash`・`/bin/zsh`・PATH の fish（無ければ 502）
  - ほかの言語は 400
- 起動は対話モードで行う（bash `-i`、zsh `-i -o histignorespace`、fish `-i --private`。`-l` は付けない）
- 環境は、会話の CLI と同じログインシェルの環境に `TERM=dumb` を加えたもの
  - fish 4 は dumb でなければ DA1 の答えを待つ。来た DA1 には Run の外でだけ答える
- 最初の 1 行で、履歴を書かせず、ジョブ制御を切り（Ctrl-C で行の全体を止めるため）、`exit` でシェルが終わるときに終了コードの目印を出力させる

Run の行:

- 始まり・終わり（終了コード）の目印（`\x1eTB:<種類>:<id>\x1e`）でコードを挟み、その間の出力から端末の制御の列と CR を落としたものを出力にする
- 標準入力は `/dev/null`
- 1 本のシェルで同時に動かすのは 1 つ（409 `run_limit`、params の `limit` は 1）

止め方:

- 取り消し（`DELETE /v1/conversations/{id}/runs/{run}`、`cancelled`）・10 分の打ち切り（`timedOut`）・daemon の SIGTERM では Ctrl-C を送る
  - 停止の目印の行を 300ms ごとに書き込み直す（zsh は Ctrl-C で、先に打った入力を捨てる）
  - 5 秒たっても目印が来なければ、シェルを閉じる
- コードの `exit` とシェルを閉じたときは、次の Run で新しいシェルを起動する
- `POST /v1/conversations/{id}/runs/reset` は会話のシェルを全部閉じる（動いている Run は `cancelled`。アプリの［シェルを再起動］）
- 会話の終了と削除でも閉じる
- daemon の普通の終了では閉じない。入れ替えた後の最初の Run で購読し直し、ためた出力の最後の目印で空いているかを決める（Run の途中か目印が無ければ、閉じて起動し直す）
- host が起動し直したらシェルは無くなり、動いていた Run は失敗にする

出力:

- 出力は 1MB まで（超えたら `truncated`）
- 記録は会話ごとに直近 20 件を、メモリにだけ持つ
- 出力の続きは 100ms ごとにまとめて購読に `run` で流し、控えには積まない
  - 長い出力で発言が控えから落ちないためである
  - アプリは購読し直したら、動いている Run を `GET /v1/conversations/{id}/runs/{run}` で取得し直す
- 終わったら差分を取得し直す
- CLI は `taskboard conversation run`・`run-cancel`

### 差分

`GET /v1/conversations/{id}/diff` は、cwd を含む git の根で、HEAD（初めのコミットの前は空の tree）と作業フォルダを比べる。

- ブランチと、ファイルごとの状態を返す
  - rename・copy の元を含む
  - 追跡していないファイルの行の数は、1MB まで・500 件まで数える
- git の外なら `isRepo: false`
- `?scope=`（Kit の `ConversationDiffScope`）で、比べる相手を替える
  - `all`: 既定。HEAD と作業フォルダ
  - `unstaged`: index と作業フォルダ。status の Y の欄が変わったファイルと、追跡していないファイル
  - `staged`: HEAD と index。X の欄が変わったファイル
  - `branch`: `merge-base HEAD <base>` と作業フォルダ。`git diff --name-status` のファイルと、追跡していないファイル。`<base>` は `refs/remotes/origin/HEAD`、無ければ main・master・origin/main・origin/master の順に初めにあるもの
  - ほかの値は 400
- 応答には `scope` と、branch で比べたブランチの `base` を載せる。`base` が無ければ nil でファイルは空（初めのコミットの前も同じ）
- 会話の様子の `diff` に載せるのは、`all` の要約だけ
- `GET /v1/conversations/{id}/diff/file?path=&scope=` は、1 ファイルの unified diff を 1MB まで返す
  - 超えたら最後の改行で切って `truncated`
  - `path` は、その範囲の今の差分に出た path か rename の元だけを受ける。`..`・絶対 path・空は 400
- git は `GIT_OPTIONAL_LOCKS=0` で動かし（agent の git と index.lock を取り合わない）、1 回 5 秒で打ち切る
- 会話の様子の `diff` は、起動した後・ターンの終わり・Edit・Write・MultiEdit・NotebookEdit・Bash の結果で、1 秒まとめて取得し直す
  - 取得できなければ前の要約を残す
  - ファイルの見張りはしない

### シェル

`POST /v1/conversations/{id}/shell` は、会話の cwd に agent host の擬似端末のログインシェルを開き、id（`shell-<会話の id>`）を記録（`shellId`、migration v35 で `shellPaneId` から改名）に書いて返す。

- シェルは `<シェル> -l` で開く。環境は、会話の CLI と同じログインシェルの環境に `TERM=xterm-256color`・`COLORTERM=truecolor` を加えたもの
- host はシェルを会話の子と同じく持つので、daemon を入れ替えても切れない（`AgentHostShells`）
- 生きていれば同じシェルを返す。作っている途中の 2 回目は、その結果を待つ
- タスクには結ばない
- 画面は `/v1/terminal/{id}` の WebSocket で繋ぐ（[端末の中継](#端末の中継)）
- `DELETE /v1/conversations/{id}/shell` は、シェルを閉じて記録から外す
  - アプリが端末の欄を閉じたときに呼ぶ
  - 作っている途中なら、できたシェルを閉じる。無ければ何もしない
- 会話を終了するか記録を削除すると、シェルも閉じる
- シェルが終わるか、繋ぎ直した host に無ければ、記録から外す

### 端末の中継

`ConversationShells` が、`/v1/terminal/{id}` の WebSocket と会話のシェルを中継する。

- 受けるのは会話のシェル（`shell-` で始まる id）だけで、ほかの id は理由 `pane_not_found` で閉じる
- 送るもの
  - サーバ → クライアント: 端末のバイト列をバイナリ frame で、制御情報（`frame` の予告・`mode`・`controller_busy`・`control_lost`・`closed`）を JSON テキストで送る
  - クライアント → サーバ: `acquire` / `input`（base64）/ `resize` / `release`
- 開くと、host がためた出力（1MB まで）を全画面の frame で送る（前の画面とスクロールバックを消去してから描かせる）。以後の出力はそのまま流す
- 書き込みと擬似端末の大きさは、操作権を持つ画面が 1 つだけ持つ
  - 最後に `acquire(takeover: true)` した画面が取る。奪われた画面には `control_lost(taken_over)`
  - 観察中に入力が来たら、ほかに持つ画面が無ければ操作権を取ってから書き、あれば `controller_busy` を返す
- 過去の行は画面のエミュレータが持ち、`scroll` は受けても何もしない
- 未送信が 4 MB を超えた画面は `closed(queue_overflow)` で切り、再接続の最初の frame（全画面）で復帰させる

### 端末のクリック

- マウスの報告のモードはシェルのアプリ（vim など）が入れ、エミュレータがクリックを SGR の列（`ESC[<0;x;yM` / `m`）で `input` に送る
- アプリは操作中だけ送り、表示のみの間の報告は捨てる（`TerminalMouse.removingReports`）
- Shift を押したドラッグは選択になる（ghostty の `mouse-shift-capture` の既定 `false`）

### 入力欄の `@` の候補

`GET /v1/conversations/{id}/workfiles?q=<打った文字>&limit=` は、会話の cwd のファイルとフォルダ（フォルダは末尾 `/`）から、`q` にあいまい一致するものを `limit` 件（1〜20、既定 8）返す。

- 受けるのは打った文字（100 字まで）だけ。探す場所は会話の記録の cwd に限るので、パスは受けず、`..` の対策も不要
- 一覧は `@` を打ったときに作る（見張りはしない）
  - cwd ごとに 10 秒だけ控える（6 か所まで）
  - 同じ cwd への続けての要求は、走っている 1 本にまとめる
- git の repo は `git ls-files --cached --others --exclude-standard` で一覧にする
  - .gitignore に従う
  - cwd が repo の下の 1 フォルダなら、その下だけ
  - 出力 16MB・10 万件まで
- repo でなければフォルダを歩く
  - `.git`・`node_modules`・`.build`・`DerivedData` などは入らない
  - 深さ 8・2 万件・2 秒まで。シンボリックリンクはたどらない
- 上限に達したらそこまでの分で探し、応答の `truncated` を true にする
- 歩く・並べる処理は専用のキューで回し、actor と協調プールを塞がない
- 返す前に、消えたファイルを外す
- 送る文は `@パス` のまま（Claude Code も Codex もパスの文字を読む）

### 会話をまたいだ全文検索

`GET /v1/conversations/search?q=<語>&limit=` は、空白（全角を含む）で区切った語（8 つまで）をすべて含む発言を、大文字と小文字を区別せずに探す。

- `q` は 200 字まで、`limit` は 1〜100・既定 20。範囲の外は 400。索引が無ければ 503
- 会話ごとに一致した最新の発言を 1 つ、一致の新しい会話から返す
  - 項目は `messageID`・`role`・`at`・一致の前後の 1 行の抜粋・その会話の一致の数
- `indexing` は、最初の見回りを終える前（まだ載っていない会話がある）に立つ

索引:

- migration v33 の 3 つの表で持つ。追加するだけで、ほかの表は変えない
  - `conversationSearchEntry`: 発言の本文。会話を削除すると消える
  - `conversationSearchText`: その FTS5 の表（trigram）。本文の表を元にして、trigger で合わせる
  - `conversationSearchSource`: 読んだ所
- 3 字以上の語は FTS5 で、2 字以下の語は本文を順に見て探す（trigram は 3 字に満たない語を探せない）
- 載せるのは、履歴に出る発言のうち人の発言と返答の文だけ
  - ツール・思考・差し込まれた文・サブエージェントは載せない
  - 1 発言 5 万字まで
- 索引は記録から作るので、いつ捨ててもよい

読み足し:

- Claude の会話は、履歴と同じ transcript の並びを、前に読んだ所から読み足す
  - 並びが替わったら（フォーク・巻き戻し・`/clear`）、外れた transcript と、写し元の地点より後ろの発言を削除する
- codex の会話は、履歴（`thread/items/list`）を新しい方から、載せた発言に当たるまで読む
  - 動いていない会話は app-server を起動して読むので、読むのはターンを終えて記録が替わったときだけ
- 読み足すのは `ConversationSearchIndex.run` の 1 本だけ
  - 15 秒ごと（会話が入力待ちになれば 1 秒で）に、記録が替わった会話と入力待ちになった会話を読む
  - 10 分ごとに全部を見回る
- 書き込みは 1MB ごとのトランザクションに分ける。DB は WAL なので、読みはこれを待たない

点検と再作成:

- 起動の後に 1 度だけ、FTS5 の `integrity-check` で索引と本文を突き合わせる
  - この間は DB の書き込みを握る。この Mac の transcript を全部載せた 106MB で 2.2 秒
  - 食い違っていれば、3 つの表を空にして初めから読み直す
- 手で再作成するのは `taskboard conversation rebuild-search`（`POST /v1/conversations/search/rebuild`、daemon の token だけ）
  - 204 を返し、空にするのは次の見回りの頭
- どちらも、読み終えるまで `indexing` が立つ
- 壊れた索引に、本文を削除する trigger の `delete` を当てると malformed で失敗する。空にするときは trigger を外して本文を削除し、`rebuild` で索引を空にしてから trigger を戻す

## チャットの transcript

アプリのチャットは、Claude の会話の transcript と stream-json の行を、同じ `ChatMessage` の並びにして描く。履歴・ファイルの札・画像の口は transcript を読み、生きている発言は stream-json から同じ形で届く。

### 読む transcript

- daemon は `~/.claude/projects/*/<session_id>.jsonl` を読む（`ClaudeConfigDirectory`）
  - `CLAUDE_CONFIG_DIR` があれば、その下を読む
  - 会話と同じく、daemon の起動時にログインシェルの環境から取得する
- 読むのは user / assistant の行と、ターンの途中に CLI が取り込んだ発言だけ
  - 取り込んだ発言は、`attachment` の `queued_command` で `commandMode` が `prompt` の行。user の行が無いので、id を送った発言の uuid の `source_uuid` にして、人の文として読む。stream-json の経路では読まない
  - 親の transcript の sidechain の行と system-reminder は捨てる
- 1 MB を超える行と、tool_result の 4 KB 超は切る

### 差し込まれた文と人の発言

- Claude Code が人の側に差し込んだ文は、捨てずに `ChatMessage.injected` を付けて送る
  - 対象は transcript の `isMeta`、stream-json の `isSynthetic`、`origin` が human・plugin 以外の行。スキルの本文・hook の出力・添付の説明・ほかのセッションからの文がこれに当たる
  - アプリは畳んだ「Claude Codeが追加したメッセージ」の行で表示する
  - 人の発言として扱わない。巻き戻しの対象・オーケストレーターの返事の境目・`session_history` の人の発言にしない
  - `injected` は true のときだけ書く
- 人の発言かは、1 つの規則（`TranscriptParser.humanPrompt`・Kit の `ChatMessage.isHumanPrompt`）で決める
  - Stop hook のターンの始まり（`TranscriptTurn`）と、フォーク・巻き戻しの地点（`TranscriptLines`）も同じ規則で見る
  - `origin` の plugin は、前の版の taskboard の mod が人の発言として入れた文なので、人の発言に数える
  - 圧縮の要約・サブエージェントの行・ツールの結果・印だけの文（中断・system-reminder だけ）は数えない

### 思考

- assistant の thinking は、中身があるものを `ChatMessage.thinking` を付けた `text` で送る。署名だけで中身の空のものは捨てる
- アプリは生成中の行と同じ畳んだ「思考」の行で表示し、押すと中身を開く
  - 呼び出しの間に挟まる思考は、続いたツールの組に入れる
  - 組の前と後ろの思考は 1 行で表示する（`ChatRows.rows`）
- オーケストレーターの返事・`ClaudeCheck` の返答には数えない
- MCP の `session_history` は「assistant の思考」と印を付けて、1 行目だけを載せる
- `thinking` も true のときだけ書く

### チャットのサブエージェント

Agent（旧名 Task）の呼び出しが起動したサブエージェントの発言とツールは、呼び出しの tool_use の id を `ChatMessage.parentToolID` に設定して、本筋と同じ平らな並びで送る。

- 送るのは、求めた接続（履歴の `subagents=1`・購読の `subagents: true`）にだけ
- アプリは `parentToolID` で本筋の行から外し、呼び出しの行の下に畳んで並べる

Claude の transcript:

- Claude Code 2.1.303 は、親の transcript にサブエージェントの行を書かず、`<projects>/<dir>/<session_id>/subagents/agent-<agentId>.jsonl` に書く
  - 行はみな `isSidechain: true` と `agentId` を持つ
- 呼び出しとの結びは、同じ名前の `agent-<agentId>.meta.json` の `toolUseId`
  - meta は `agentType`・`description`・`spawnDepth`、入れ子なら `parentAgentId` も持つ
  - 親の tool_result の `toolUseResult.agentId` にも載るが、background の Agent は起動の時点で結果が返るので、meta で結ぶ
- daemon は履歴の頁の中の Agent の呼び出しを meta で結び、見つけたサブエージェントを末尾 1MB・200 件から読む（`SubagentTranscripts`。履歴の `limit` に数えない）
- サブエージェントの中の Agent の呼び出し（入れ子）も同じ置き場にあり、同じ形で結ぶ
- uuid の無い印（`large-…`）は、呼び出しの id を前に付けて、親の印と重ねない
- ファイルの札（`files`）は外す。中身の口は親の transcript の位置で読む

Claude の stream-json（host の会話）:

- サブエージェントの `user`・`assistant` は、`parent_tool_use_id`（呼び出しの id）と `agent_id` 付きで届く
  - uuid は transcript の行と同じなので、履歴と購読を id で重ねられる
- daemon は終わった発言だけを `parentToolID` を付けて `messages` で配り、生成中の差分は送らない
- foreground の Agent では、サブエージェントの最後の text は stream-json に出ない（親の tool_result に入る）。履歴を読み直すと transcript から入る
- background の Agent では最後の text も届くが、依頼の文（最初の `user`）は届かない

codex の会話（codex 0.162.1 の実測）:

- 子は `subAgentActivity` の item で知らせる
  - `kind` が started で起動し、completed で終わる
  - `agentThreadId` が子の thread、`agentPath` が名前
  - started の id は起動した呼び出しの id で、completed の id は別
  - `wait` などの `collabAgentToolCall` の `receiverThreadIds` は空
- started を Agent の行（文は `agentPath`）、completed・interrupted をその結果にし、どちらも toolID を子の thread の ID にして組にする（`CodexItems`）
- 子の thread の通知は、本筋の app-server の接続に届く
  - started を受けた子の thread の `item/completed` を、本筋と同じ読み替えで発言にする
  - id と toolID の頭に「子の thread の ID/」を付けて本筋と重ねず、`parentToolID` に子の thread の ID を設定して `messages` で配る（`CodexItems.subagentMessages`）
  - 子の中の started（孫）は、子の thread で分けた toolID（「子/孫」）に結ぶ
- 結んでいない thread の通知は、thread と method を debug のログに出力して捨てる。子の turn の始まり・終わり・差分も捨てる（会話の様子を動かさない）
- 子の thread の承認は断る
- 履歴の `subagents=1` では、頁の中の started の子の thread を `thread/items/list` で新しい 200 件まで読む
  - 子の分だけが返り、親から写した分は入らない
  - 同じ id と `parentToolID` で頁の後ろに追加する（`limit` に数えない。孫も 4 段までたどる）
  - 読めない子（消えた・断られた）は Agent の行の下を空にし、頁は返す
- 電文の控えは `Tests/TaskboardDaemonTests/CodexWire/subagent.jsonl`
  - `scripts/fixtures/record-codex-subagent.py` が、本物の codex で子と孫を起動して記録する（モデルを呼ぶ）

### チャットのファイル

`ChatMessage.files` は、tool_result の行の上位の `toolUseResult` から、ツールが読んだ・書いたファイルの要約を載せる。

- 要約の種類
  - Read の文（`read`）: パス・読んだ範囲・全体の行の数
  - Read の画像（`image`）: 種類・元の大きさ・幅と高さ。結果にパスが無いので、呼び出しの `file_path` から取得する
  - Write の新規（`created`）: 書いた行の数
  - Edit・Write の上書き（`edited`）: `structuredPatch` の hunk
  - Bash の `bashEditDiff`: 変えたファイルごとに 1 つ
- 全文と画像は載せない
- diff が 32KB を超えたら、hunk を載せず `hunksOmitted`
- 1 MB を超えて読み飛ばす行も、先頭 16KB と末尾 4KB から呼び出しの id と画像の情報を取り、呼び出しに結ぶ
- `offset` は、その行の頭の transcript の中の位置
- stream-json の `user` の行は同じ形を `tool_use_result` で運ぶ（2.1.304 で実測）ので、生きている発言にも札が付く。ただし transcript の位置を持たない（`offset` は 0）

中身の口:

- `GET /v1/conversations/{id}/files/{tool_id}?at=<offset>` は、transcript のその行を読み直して返す
  - 返すのは `toolUseResult` の記録の時点の中身で、ディスクの今のファイルは読まない
  - 読んだ文と新規の文は `text/plain`、diff は `text/x-diff`（unified）、画像は base64 を解いたバイト列（Content-Type は先頭のバイトで決める）
  - `part=original` は、Edit・Write の上書きの変える前の全文
  - `path` は、Bash で選ぶファイル
- 行の頭でない位置・別のツールの行は 404（`kind: file`）
- 端末の token でも呼び出せる
- 読む transcript は、今の Claude の会話 ID のもの（フォークの後でまだ無ければ写す元）
  - `at` があればその行を読む
  - 無いか合わなければ、transcript を末尾から `"tool_use_id":"<id>"` の字で探す。一致した行の頭までだけ読み、64MB を超える行は飛ばす
- codex の会話の札（`fileChange`）は diff を札に載せていて、中身の口は無い（404 `kind: file`）
  - アプリは札の diff を表示し、変える前の全文の行を開くボタンは表示しない
- 無い会話は 404（`kind: conversation`）

アプリ:

- ツールの呼び出しの行に札（パスの末尾と、`+n −m`・「読み取り済み」・画像の大きさ）を表示し、押すとファイルの欄を開く
- 欄は、チャットと並べて入る幅（`ChatFileMetrics`）ではチャットの右、入らなければシート（iPhone は全面）
- 欄の上に、この会話で触ったファイルの一覧を表示する（最後に触った順、Write・Edit・Bash の累計の行の数）
- 欄の下に、diff・読んだ文・画像を表示する
  - diff は、hunk の間の変わらない行を畳む
  - Edit・Write の上書きは、押すと変える前の全文から開く
- 取得した中身は、会話ごとに最近の 20 件まで持つ

### 人の発言の画像

`ChatMessage.images` は、人の発言の行の画像の block を、その行の最初の文の発言に添える。

- 項目は、行の中の順番・`media_type`・base64 を解いた大きさ・行の頭の位置
- 文の無い行は、空の文の発言（id は `<uuid>#<block の位置>`）にする
- base64 は行に載せない
- Claude Code が画像を添えた発言の直後に差し込む `[Image: source: <パス>]` の行（`isMeta`）は、縮小版と重なるので表示しない
- ターンの途中に取り込まれた発言（`attachment` の `queued_command`）も同じで、行の uuid は `source_uuid`
- 1 MB を超えて読み飛ばす行は、先頭 16KB の本文と、末尾 4KB の `uuid`・`timestamp`・`imagePasteIds`（画像の数）から発言を作る
  - Claude Code が差し込んだ `isMeta` の行と、本文が先頭に収まらない行は、「大きい出力を省きました」の印のまま

中身の口:

- `GET /v1/conversations/{id}/images/{line_id}/{index}?at=<offset>` は、`line_id`（`ChatMessage.lineID`。id の「#位置」の前）の行の `index` 番目の画像を、base64 を解いたバイト列で返す
  - Content-Type は先頭のバイトで決める
- `at` が無いか合わなければ（生きている発言は位置 0）、transcript を末尾から `"uuid":"<line_id>"`、次に `"source_uuid":"<line_id>"` の字で探す
- 無い画像は 404（`kind: file`）。`line_id` が 8〜80 字の英数字と `-` でなければ 400
- 読む transcript・codex の会話・無い会話の扱いは、ファイルの札の口と同じ

アプリ:

- 吹き出しの頭に縮小版（`ChatMetrics.thumbnail`）を並べ、押すとシートで大きく開く
- 画像でない添付（`MentionedFiles`）は名前の札で表示する

## codex の会話

codex の会話（`CodexConversation`）は、会話ごとに `codex app-server`（stdio。確認した版の codex）を host の子にする。会話の記録・問い・様子は Claude の会話と同じ形に統一し、codex の要求と通知を読み替える。

### Claude の会話との違い

| 項目 | Claude | codex |
|---|---|---|
| 子 | `claude -p`（stream-json） | `codex app-server`（stdio） |
| 待ち行列 | CLI の待ち行列 | `thread/queue/add` |
| 圧縮 | CLI の `/compact` を文で送る | 制御の `compact` |
| レビュー | CLI の `/review` を文で送る | 制御の `review` |
| 新しい thread | CLI の `/clear` を文で送る | 制御の `new_thread` |
| 履歴 | transcript | `thread/items/list` |
| フォーク | `--fork-session` | `thread/fork` |
| 巻き戻し | ある | 無い |
| 空いた会話の圧縮 | する | しない |
| 利用枠の前の区切り | する | しない |
| ネットワークの続き | する | しない |

### 起動と thread

- `initialize`（`experimentalApi`）→ `initialized` → `thread/start`（新しい会話）か `thread/resume{excludeTurns}`（戻す）の順に送る
- thread の ID は `thread/start` の応答で決まる。それまで記録の会話 ID は会話の id で、応答で thread の ID に替える（`switchConversationSession`）
- 案内は `developerInstructions` で渡す
- taskboard の MCP は、`config` の `mcp_servers.taskboard` に `TASKBOARD_CONVERSATION_ID` の env 付きで入れる
  - 点区切りの鍵で渡す。表ごと渡すと、ユーザーの設定の MCP の server が消える
- 権限のモードは、承認の方針と sandbox に読み替える（`CodexPermissions`）
  - 既定の bypassPermissions は `never` と `danger-full-access`
  - plan は `on-request` と `read-only`
  - ほかは `on-request` と `workspace-write`
- MCP の `session_start` は `kind: codex` で codex の会話を起動する。モデルと effort は codex の名前のまま
- thread を戻すときに「already has an active writer」で断られたら、1 秒おきに 5 回まで試し直す

### turn ごとに渡す値

- 承認の方針・モデル・effort は、turn ごとに `turn/start` で渡す
- `collaborationMode`（experimental）も毎 turn 載せる
  - 権限が plan なら `mode: plan`、ほかは `default`
  - settings の model・reasoning_effort は会話の値で、`developer_instructions` は null
  - model は記録か thread を開いた応答の値で、分からなければ載せない
  - 断られたら欄なしで送り直し、その子の間は載せない
- 権限を替えて sandbox が変わったときだけ、次の turn に `sandboxPolicy` を付ける

### 発言と待ち行列

- 送る発言は `clientUserMessageId` に uuid を載せる
- 生成中なら codex の待ち行列（`thread/queue/add`、experimental）に入れ、受付を `queued` にする
  - 待ち行列は codex の状態の DB に残り、thread が空くと codex が先頭を自動で始める
  - 中断で空いたときは始めず、次の turn が普通に終わるまで止まる
- 最後の turn が中断で終わり、turn が無く、待っている発言があれば、会話の様子に `queuePaused: true` を載せる
  - ほかのときは載せない。次の turn が始まるか、待っている発言が無くなれば外す
  - アプリは待機中のメッセージのカードに「生成を停止したため、自動では送信しません。」と［送信を再開］（先頭の発言の `send_now`。空いているので `thread/queue/start` になる）を表示する
- 始まった発言は、userMessage の item の clientId で `started` にする
- `thread/queue/changed` と、引き継いだとき・thread を戻したときに `thread/queue/list` で読み直す
  - 一覧にある発言を `queued` にする
  - 読む前に待っていて一覧から消えた発言は、codex が始めたとして `started` にする
- 状態の DB が無い codex（「user message queue is unavailable」で断る）では、生成中の発言を `turn/steer` で今の turn に追加する
  - turn が無い・替わっていたら（「no active turn to steer」「expected active turn id …」）`turn/start` で送る
  - 圧縮・review の turn で追加できない・ほかの断りは、送れなかったことにする

### 承認と問い

- 承認の要求（コマンド・ファイル・権限）は問い `codex-<要求の id>` にし、`serverRequest/resolved` で外す
- コマンドの要求の `availableDecisions`（experimental の欄）のうち、文字列の答え（accept・acceptForSession・decline・cancel）は問いの `decisions` に載せ、答えの `decision` をそのまま返す
  - 問いに載せていない答えは 400
  - 選択肢の無い要求は、`decision` を省いた `allow` の許可か拒否で、accept か decline
  - acceptForSession は、同じコマンドをこの会話の間は聞かずに通す
  - cancel は拒否してターンを止める
- MCP の server からの問い（`mcpServer/elicitation/request`。MCP の `elicitation/create` と同じ形）は、Claude の会話と同じ Kit の問い（`kind: elicitation`）にする
  - 答えを確認して `{action, content}` で返す
  - url の開く先の全文は state に載せず、`control` の `elicitation_url` の応答にだけ返す
  - 別の thread の問いは断る
- 入力の問い（`item/tool/requestUserInput`。Plan モードで使われる）は、Kit の質問（`kind: question`）にする
  - 問いの id は codex の問いの id。選択肢が null の問いは選択肢なし。`isSecret` は `AskQuestion.isSecret`
  - 答えは `AskQuestion.mismatch` で確認し、`{answers: {<問いの id>: {answers: [選んだ label…, 自由記述]}}}`（答えた問いだけ）で返す
  - 秘密の問いの答えは、state・ログ・記録に残さない
- ほかの答えられない要求（動的なツールなど）は、method が無いとして断る
  - 控えの読み直しの間に見たものは、読み終えても解決していなければ断る
- こちらの要求の id は、起動するたびに変える世代つきの文字列にする。前の daemon の要求への応答は捨てる

### item の写し方

- `plan` の item と `item/plan/delta` は assistant の発言にする
- `turn/plan/updated`（ToDo の一覧）は画面に写さず捨てる
- 子の thread（サブエージェント）の通知は、会話の様子・問いに混ぜない。終わった item だけを、子を起動した行の下に写す（[チャットのサブエージェント](#チャットのサブエージェント)）
- ほかに写す item（0.162.1 の型）
  - `imageView` は Read の組（文はパス）
  - `dynamicToolCall` は「namespace.tool」の組（結果は `contentItems` の文）
  - `imageGeneration` は ImageGeneration の組（文は `revisedPrompt`、結果は `savedPath`）。`result` の base64 は写さない。`failure`（利用枠の上限）は失敗の結果

### 費用・止める

- 費用はターンの後の `account/usage/read{threadId}`、トークンとコンテキストは `thread/tokenUsage/updated` で取得する
- 止めるときは、生成中なら `turn/interrupt` を送り、次に入力を閉じる（app-server は stdin が閉じると終わる）

### 圧縮・レビュー・新しい thread

いずれも codex だけの制御で、Claude の会話は断る（Claude の会話は CLI の `/compact`・`/review`・`/clear` を文で送る）。

- 圧縮は制御の `compact` で、`thread/compact/start` を送る
  - 空いているときだけ。生成中は 409 `conversation_busy`
  - 圧縮は codex の turn として動き、様子は `contextCompaction` の item で表示する。`thread/compacted` が届いたときも外す
- レビュー（アプリの `/review`）は制御の `review` で、`review/start` を今の thread に送る
  - `value` が無ければ `target` は `uncommittedChanges`、あれば `custom` の `instructions`
  - 空いているときだけ。生成中は 409 `conversation_busy`
  - レビューも codex の turn として動き、`enteredReviewMode`（`review` は対象の説明）と `exitedReviewMode` の item を印の行にする
  - 指摘の本文は終わりの後の agentMessage で届くので、終わりの印には含めない（`exitedReviewMode.review` にも同じ本文が入る。codex の `core/src/tasks/review.rs`）
- 新しい thread（アプリの `/new`・`/clear`）は制御の `new_thread` で始める
  - 子を止めて、記録の会話 ID を会話の id に戻す（`switchConversationSession`）。前の thread は会話のタスクに結んだまま
  - 起動し直して `thread/start` を送る。1 つの子に 1 つの thread なので、同じ子で thread を替えない
  - 控えは捨て、`reset` を流す
  - 生成中・問い・裏のターミナルが残っている間は 409 `conversation_busy`

### 履歴とフォーク

- 履歴は `thread/items/list` を新しい順に読む。頁の中は古い順で、人の発言は送った uuid
- フォークは `thread/fork`（発言の turn まで。`lastTurnId`）で写した thread を、新しい会話で戻す
- どちらも、会話が動いていればその app-server に、止まっていれば 1 本だけ起動した app-server（`CodexOneShot`）に送る
  - フォークを動いている app-server で作ると、その app-server が新しい thread の書き手になり、新しい会話の resume が書き手の lock で断られるためである
- 巻き戻しはまだ無い

