# 開発

ビルド、snapshot test、人の手を借りない動作確認（debug の口）、ログ、依存の版。daemon の仕様は [daemon.md](daemon.md)、画面の作りと文言は [ui-system.md](ui-system.md) と [ui-copy.md](ui-copy.md)。

## ビルド

```sh
swift build                 # Kit / daemon / CLI
cd App && xcodegen generate # Taskboard.xcodeproj を作る（.gitignore 済み。Sources にファイルを加えたら生成し直す）
scripts/build-mac.sh        # Mac アプリをビルドし ~/Applications/Taskboard.app にコピー（Spotlight から開ける）
xcodebuild -project App/Taskboard.xcodeproj -scheme Taskboard \
  -destination 'platform=iOS Simulator,id=<udid>' -configuration Debug -derivedDataPath .build/DerivedData-iOS -quiet build
```

- `build-mac.sh` は、ビルドの前に `scripts/lint-ui.sh` で [ui-system.md](ui-system.md) が禁じる書き方を調べ、新しい箇所があれば止まる。コミットの前にも回すには `printf '#!/bin/sh\nexec scripts/lint-ui.sh\n' > .git/hooks/pre-commit && chmod +x .git/hooks/pre-commit`（hook は git の追跡外のため、clone ごとに置く）
- 公開しない語（勤務先・取引先・社内の識別子）を含む commit と push は、`scripts/check-private-terms.py` が拒否する。clone ごとに 1 回 `python3 scripts/check-private-terms.py --install` で登録する（git 2.54 以上。上の `.git/hooks` の hook と両方動く）。語の一覧は git の追跡外の `~/.claude/local/private-terms.txt` で、無い Mac では commit を拒否するので、先に設定済みの Mac から写す。拒否されたら架空の名前に置き換え、`--no-verify` で通さない。語に偶然当たる識別子は、スクリプトの `ALLOWED` に足す
- `build-mac.sh` は入れ替える前のアプリを support ディレクトリの `app-prev.noindex/` に、`install-cli.sh` は前の実行ファイルと bundle を `bin.prev/` に残す。壊れた版をインストールしたときは `scripts/rollback-mac.sh app`（アプリ。開き直すと前の版になる）か `scripts/rollback-mac.sh daemon`（daemon を起動し直す）で戻す。もう一度回すと、戻す前の版に戻る
- Mac Studio（Xcode 無し、CLT の Swift 6.3）では、daemon だけを `swift build -c release` でビルドする。アプリは Xcode 27 のある Mac で作る

## snapshot test の揺れ

全体を回すと、毎回違う画面が 1〜2 枚落ちることがある（2026-10-20 に 12 回中 7 回）。原因は分かっていない。

- どれも AppKit の入力欄で、欄の高さが 1〜4pt 違うか、欄の中の字の描き方が少し違う
- 分かっていること
  - 保存先（`AppDefaults.store`）の共有ではない（1 つの test の中で、同じ model と保存先から 30 回撮っても揺れた）
  - 高さは最初の配置から違い、待っても変わらないので、`LayoutMatrixSnapshotTests.host` の配置が止まるまで回す待ちでは防げない
- 落ちた画像の違いがこの形だけなら、回し直して確かめる
- 入力欄が 16pt でなく 17pt に配置され、その行から下がそっくり 1pt 下がる回がある（コネクタのシートの検索欄で、2026-10-25 に全体の回だけ落ちた）
  - 窓の無い view の AppKit の部品が、倍率 1 で高さを切り上げるためと見ている。2026-10-26 に全体を 8 回回しても再現せず、確かめていない
  - 窓に載せて倍率を揃えると、部品が非アクティブの見た目になり、参照の 506 枚が変わった
  - そのため揺れた画面だけ、`assertImageSnapshot` の `allowingFieldGrowth` で、この形を参照と同じとみなす（`FieldGrowth`）。この形とは、違う行が 16pt 以内の 1 帯だけで、その下は参照と同じ行か、1pt 上の参照の行と同じもの

## アプリの動作確認

DEBUG ビルドだけが、`--debug-port` で loopback に制御口を開く。

```sh
APP=.build/DerivedData/Build/Products/Debug/Taskboard.app/Contents/MacOS/Taskboard
$APP --debug-port 5790 --scenario sessions-basic &   # fixtures で起動
curl :5790/state                                      # 画面の今（JSON）
curl -X POST :5790/screenshot -o shot.png             # 自ウィンドウの PNG
```

### 起動のしかた

- `--scenario <名前>` で fixtures を読む。省くと同じ Mac の daemon に繋ぐ
- `--mods-dir <path>` で拡張機能を読む（承認なしで動く。[app/mods.md](app/mods.md)）。`GET /mods` で読み込みの結果と誤り、`POST /mods/node` で描いた木を見る
  - 「settings+settings-second」のように + でつなぐと、別のマシンとして並ぶ（設定の撮影用）
  - fixtures は書き込めないので、保存すると「表示用のデータです」の失敗が出る
- debug の口で起こしたアプリは、fixtures でなくても、この端末の設定（`AppDefaults`）を、ユーザーのアプリと別の空の保存先に置き、イベントのログも書かない
- `--defaults-file <plist>` を付けると、その保存先に plist の中身を入れてから起動する
  - `defaults export uk.whatn.taskboard <plist>` で写したユーザーの設定で、ユーザーのアプリと同じ並びと開き方を再現する
  - 写しには会話の下書きも入るので、確かめ終えたら消す

口の多くは JSON の body を受ける。以下、`{"close":true}` を受ける口は、それで開いたシートを閉じる。

### 画面と窓

- `GET /state`: 画面の今（JSON）。直近 50 件のイベント（`events`）と、サイドバーの木（`sidebarTree` の `arranged`・`pinned`）も出る
- `POST /screenshot`: 自ウィンドウの PNG。プロセス内で描く
  - `{"window":1}` で `/menu` の windows の 1 番目の窓（設定の窓など）、`{"popover":true}` で一番手前の popover の窓
  - シートが出ていればシートを撮る
  - サイドバーとインスペクタの material は黒や虹色に写り、NSSwitch の on も写らない。インスペクタの中身は snapshot test か iPhone シミュレータで見る
- `POST /appearance {"scheme":"dark"}`: light / dark / system
- `POST /navigate {"url":"taskboard://…"}`: 行き先を開く
  - `conversation/<machine-id>/<会話の id>`・`board/<machine-id>/<board-id>`・`task/<machine-id>/<number>`・`unassigned/<machine-id>`・`pr?url=`
  - conversation は、その置き場（タスク・オーケストレーター・タスクなし）の画面で札を選ぶ
- `POST /presentation {"mode":"modal"}`: タスクの開き方（side / full / modal）
- `POST /phone {"scope","switcher","openTask","drawer","newTask","navigator","navigatorQuery","navigatorPick"}`（iPhone だけ）: 根の案件（`SidebarItem.id`）の切り替え、切り替えの一覧の開け閉め、一覧からタスクを開く（`<machine>/<番号>`）、右から引き出す欄の開け閉め、右下のボタンの起票、移動の欄の開け閉め・検索の語・行を押す（行の id）。`/state` の `phone` に根・積んだ画面・各状態と、移動の欄（`navigator`）
- `POST /home/layout {"layout":"conversations"}`: ホームの形（conversations / columns）。⌘B と同じ所に書く
- `POST /window/order {"back":true}`: 窓をほかのアプリの窓の後ろへ回す
- `POST /window/open {"task":200}`: タスク（`{"doc":1}` で文書）を別ウィンドウで開く
- `POST /window/frame {"width":…,"height":…}`: 窓の大きさ
- `GET /menu`・`POST /window/close {"title":"#7 ..."}`: メニューの項目とウィンドウの一覧、題でウィンドウを閉じる
  - `/menu?update=1` で、メニューを開いたときと同じ更新をかけ、チェックの `state` も読む
- `GET /windows`: 見えている窓の題・枠・中身の枠（題の帯とツールバーを除く）・載っている画面の使える枠（どれも /click と同じ座標）と、枠を自動保存する名前（`autosave`。fixtures と debug の口では空）
- `GET /elements?kind=marker&id=panel-close`: 見えている窓の目印（`.debugFrame` を付けた部品。kind は marker）と AppKit のボタン（kind は button。SwiftUI が AppKit で描くボタンは名前が空）の名前・値（ボタンの state）・画面の枠。`id` は先頭一致。プロセスの中で読むので、アクセシビリティの許可の無いプロセスからも使える
- `POST /menu/perform {"title":"Taskboardについて"}`: メニューの項目を題で探して実行する（標準のパネルの撮影用）
- `POST /overlay {"name":"palette"}`: ⌘K / ⌘/ / 案件を作るシートを出す（palette / shortcuts / newBoard、none で閉じる）
- `POST /only-machine {"enabled":true,"id":"local"}`: 1 台だけ表示（⌃⌘1 と同じ所。id を省くと今の残すマシン）
- `POST /orientation {"landscape":true}`: iPad と iPhone の画面の向き（シミュレータの横向きの撮影用。iOS だけ）
- `POST /settings {"section":"boards","board":"<board-id>"}`: 設定を開く（connections / boards / sessions / terminal / chat / notifications / display / shortcuts）。board を渡すと案件の中身（名前・マージしたら・列・起動）まで開く
- `POST /defaults {"key":"terminal.fontSize","value":18}`: @AppStorage の値（⌘+ / ⌘- と同じ所）
- `POST /scenario {"name":"sessions-basic"}`: fixtures を読み直す。+ でつなぐと別のマシンとして並べる
  - stress+machine-second: オーケストレーターの送り先
  - stress+lists-second+lists-long: 3 台
  - lists-second+prs-second: PR のアカウントが 2 つ（どちらも 2 台が取る）
  - empty: 空のマシン
  - 2 台目の fixtures は `scripts/fixtures/make-second-machine.py` が作る

### サイドバーとボード

- `POST /sidebar/toggle`: 主ウィンドウのサイドバーを開閉し、閉じているかを返す（メニューの項目は窓が key でないと届かないので、分割の controller に直に送る）
- `POST /sidebar/node {"id":"column/<machine-id>/<board-id>/done","expanded":true,"collapsedByDefault":true}`: サイドバーの案件・列の節の開け閉め
- `POST /sidebar/arrangement {"grouping":"state","order":"recent"}`: サイドバーの「並べ方」
- `POST /sidebar/pin {"number":131,"pinned":true}`: ［ピン留め］。`machine` を省くと、選んでいるタスクのマシンか最初のマシン
- `POST /sidebar/task-move {"number":131,"group":"lead","by":-1}`（行のメニューの［上へ移動］［下へ移動］。group は lead か pinned）、`POST /sidebar/lead-order {"order":["demo-studio/214"]}`（lead の組の覚えた並びを直接置く。並びに無い lead と記録だけ残ったタスクの確認用。`/outline` の `leadOrder` で読む）、`POST /sidebar/lead {"number":131,"lead":true}`: ［lead にする］［lead を外す］。行の右クリックと同じ処理で daemon に書く（fixtures は書き込めないので失敗の帯が出る）。lead の組の並びは `/outline` と `/state` の `sidebarTree` の `lead`
- `GET /outline`: サイドバー（List）の行の節の id（`id`）・model の読み上げの名前（`name`。窓の外の行も引ける。`label` は置いた行の view から読む）・段・画面の上で開いているか・行の全体が見えているか（`visible`。ツールバーの下に潜る分を除く）・行と開閉の三角の位置（/click と同じ座標）と、AppModel の開閉の状態
  - List は /screenshot に写らない。アクセシビリティの許可の無いプロセスからも開閉を確かめられる
- `POST /attention/next`: ［次の入力待ちへ移動］。開いた項目か、無いときの知らせを返す
- `GET /board/cards`: 全体のボードのカードの並び。scroll に面と中身の大きさと位置（位置はサイドバーとツールバーの分だけ負から始まる）
- `GET /board/card-frames`: 全体のボードのカードの描かれた位置と、ボードの見えている範囲（`area`。/click と同じ座標）
- `POST /cursor {"key":"<machine>/<number>"}`: そのカードまで送るキーのカーソル（開かない）
- `POST /cursor/move {"direction":"down"}`: ↑↓←→ と同じくカーソルを動かす
- `POST /board/scroll {"dy":24,"steps":90,"interval":16}`: 全体のボードを 1 フレームずつ下へ送って戻す（合成したホイールは ScrollView に届かないので、位置を直接動かす）

### タスク

- `POST /new-task {"title":"...","links":"https://...\nhttps://...","due":"2026-10-05"}`: ⌘N のシートを下書き入りで出す
  - `"submit":true` で作成まで、`"launch":true` で「追加して起動」
  - cwd / kind / model / effort / args / prompt も受ける。model は `--model` に渡す名前（opus・claude-sonnet-5-5 など）、effort は low〜max
- `POST /launch {"number":138,"cwd":"~/dev/x","model":"sonnet","effort":"high","prompt":"..."}`: タスク画面の「起動」と同じ経路
  - Codex は `"kind":"codex"` に `"codexModel"`・`"codexEffort"`（codex の名前のまま）
  - `submit` を省くと本当に起動する。`"submit":false` でシートを出すだけ
- `POST /task/move {"number":138,"column":"working"}`: カードの「列を移す」と同じ経路
- `POST /task/split {"conversation":"c-gen"}`: 開いているタスクの右に 2 つ目を並べる（札を ⌘ を押しながら押したのと同じ。窓の会話の一覧の数を返す）
- `POST /task/end-all {"number":137}`: ［すべて終了］。終えるものと、確認を出したならその本文を返す（fixtures では終了は送られない）
- `GET /work`: 選択中のタスクの作業項目（"number" で指定も可）
- `POST /work/add {"title":"実装する"}`: インスペクタの追加欄と同じ経路
- `POST /work/update {"id":2,"state":"doing"}`: 行の状態の印と同じ経路（title / blockerKind / blockerText / `"delete":true`）
- `POST /side-pane {"tab":"status"}`: タスク画面の右側の欄を開く（status / docs / work / changes / part / terminal）
  - terminal は、開いている会話のシェルを起こして欄に出し、`"close":true` で閉じて止める
- `POST /side-panels/drag {"handle":"status|docs","by":120,"steps":60,"gapMs":8}`: 右側の欄の境目（handle は「上の欄|下の欄」）を、取っ手のドラッグと同じく、動かし始めからの移動量で steps 回動かして離す
  - 取っ手の DragGesture は、裏にある窓に /drag で作ったマウスのイベントでは動かない
- `POST /worktrees/sheet`: サイドバーのマシンの行の［使っていないworktreeを削除…］（見ている画面のマシン）
  - 一覧はそのマシンの daemon から読むので、fixtures では「書き込めません」になる。本物でない daemon に繋ぐなら `--daemon-url` と `--token-file`
- `POST /orchestrator/start`: サイドバーのマシンの行の右クリックの「起動」
- `POST /steer {"text":"..."}`: 指示のシート（Mac）の「送信」（居なければ 409）

### 受信箱・通知・PR

- `GET /inbox`: 受信箱の項目。鳴らす項目は、通知の題・補足・本文・行き先も
- `POST /inbox/open {"id":"<machine>/ask/1"}`: 項目の行き先への遷移
- `POST /inbox/notification {"id":"<machine>/ask/1"}`: その行の通知を押すのと同じ遷移（本物の通知は出さない）
- `POST /inbox/dismiss {"task":128,"machine":"<machine-id>"}`: カードの右クリックの［対応待ちを非表示］（そのタスクの対応待ちを全部。daemon に記録し、全部の端末から消える）。`{"id"}` で 1 つ
- `GET /push`: iPhone・iPad の APNs。トークンの有無と先頭 8 字・環境・通知の許可・接続先ごとの登録（届くか・最後に送った時刻・失敗の理由）。秘密は返さない
- `GET /push/delivered`: 通知センターに残っている通知（本物の APNs から届いたか、/push/respond に渡す userInfo）
- `POST /push/respond {"action":"allow","userInfo":{"connection":"conn:<uuid>","conversation":"<会話の id>","request":"<問いの id>"}}`: 通知の「許可」「拒否」（`"deny"`）を押すのと同じ処理。失敗の知らせのローカル通知も出す
- `GET /prs`・`POST /prs/open {"url":"https://github.com/o/r/pull/1"}`: 取った PR の一覧と、通知の PR を押すのと同じ遷移（結んだタスクのサイドパネルの PR か、タスクなしの画面）
- `GET /prs/detail?url=…`・`POST /prs/refresh`: 中身の要約と「更新」

### 会話

- `GET /conversation`: 開いている host の会話の手元（phase・seq・epoch・末尾の発言・生成中の block・先に出した発言）と、答えを待っている問い
  - openField・connectors・contextBreakdown・commands・runs・diff・fileDiffs で、開いた欄の中身を読む
- `POST /conversation/send {"text":"..."}`: 会話の入力欄の「送信」（先に出してから送る）。`{"clientMessageID":"..."}` を /conversation/retry に送ると［再送信］
- `POST /conversation/answer {"allow":true}`: 今の問いに答える（権限・計画は allow、質問は `{"answers":[{"questionID":"q0","selected":["HTML"]}]}`）
- `POST /conversation/interrupt`: 生成を停止（プロセスは残す。待ち行列の発言は下書きに戻る）
- `POST /conversation/close`: 終了する（確認は出さない。記録は消さずに終了の印を付ける）
- `POST /conversation/field {"open":"model"}`: 入力欄の下の欄を開く（model / effort / permission）
- `POST /conversation/sheet {"open":"rewind"}`: シートを出す
  - rewind: 巻き戻しの確認（`"message"` で指示の id、省くと最後の指示）
  - diff: 差分の画面、connectors: コネクタ、context: コンテキストの内訳、info: 上の帯の［状態］
- `POST /conversation/slash {"text":"/mo"}`: 入力欄に打ったときの / の候補（名前・操作・合った別名）
- `POST /conversation/keep-subscriptions {"enabled":true}`: 画面を離れても unsubscribe を送らない（購読の数がいつ減るかを測る）。返りに今の購読と数
- `GET /conversation/composer`: Mac の入力欄の文・選択・変換中か・窓の first responder か・高さ
- `POST /conversation/composer`: 入力欄を操作する（本物の入力メソッドとクリップボードは使わない）
  - `{"mark":"にほんご"}` で変換中の文を置き、`{"unmark":true}` で確定する
  - `{"key":"return","modifiers":["shift"]}` は入力欄の窓に直にキーを渡す（アプリが前面に無くても届く）
  - `{"focus":true}` は入力欄にフォーカスする
  - `{"replace":"文"}` は打鍵と同じ経路で文を入れ替える
  - `{"paste":"文"}` は ⌘V と同じ経路で入れる（5,000 字以上なら添付の札、短ければ入力欄）
  - `{"addFiles":["/パス"]}` はドロップと ⌘V のファイルと同じ経路（`AppModel.addChatFiles`）で下書きに加え、応答の `files`（札の名前とフォルダか）と `filesFailure` で確かめる
  - ↩・⇧↩・変換中の ↩・/ の候補・Tab・下書きの持ち越しは、`scripts/ui/check-composer.sh` でまとめて確かめる
- `POST /conversation/dictation {"file": ...}`・`GET /conversation/dictation`: 音声入力の確かめ方（[app/conversation.md](app/conversation.md)「音声入力」）
- `GET /conversation/rows`: iPhone・iPad だけ。一覧に今ある行の上端（見えている所の上端から。DEBUG のビルドで行ごとに控える）と位置。/bench/older の前後で比べ、見ていた行が動かないかを見る
- `GET /approval/screen`・`POST /approval/keys {"keys":["esc"]}`: シートが読んでいる画面と、ボタンと同じ送信

### チャット（会話の画面の古い口）

- `GET /chat`・`POST /chat/send {"text":"..."}`: 開いているセッションの会話と貼った画像、入力欄の「送信」（貼った画像も送る）
- `POST /chat/paste {"path":"/tmp/a.png"}`: ⌘V・ドロップ・［ペースト］の代わりに、この Mac の画像のファイルを入力欄に貼る
- `GET /chat/question`・`POST /chat/answer {"choices":[2]}`: AskUserQuestion の今の問（画面を読み直す）と、質問の欄の［次へ］・［回答を送信］（`"other"` で自由記述。確かめの画面は `{}`）
- `GET /chat/selection`: 会話の一覧が選んでいる文（⌘C で写す文。クリップボードには書かない）
- `GET /chat/menu`: 選んでいる会話の一覧の右クリックのメニューの項目（メニューは開かず、実行もしない）
- `GET /chat/links`: 会話の一覧に置いている文のリンク（描いている字・行き先・頭の枠）
- `POST /chat/press {"x":100,"y":200}`: その位置の会話の文に、押して離すのを直に渡す（後ろの窓の文には `/click` の押下が届かないため。リンクを押す確かめ）
- `POST /session/mode {"mode":"chat"}`: セッションの表示（chat / terminal）。UserDefaults に残る
- `POST /session/actions {"action":"find"}`: 表示のメニューの［検索…］（zoomIn / zoomOut / zoomReset は拡大・縮小・実際のサイズ）。開いているチャット・会話・端末が受け、受ける画面が無ければ 409

### 文書・質問・レビュー

- `GET /doc/text`・`POST /doc/screenshot`: 開いている文書の本文・画像と外部の CSS の読み込み有無（`images`・`stylesheets`）・外部の読み込みを止めているか（`blocksRemote`）と、WKWebView の描画（/screenshot には写らない）
- `POST /doc/js {"script":"…"}`: 開いている文書の WKWebView で JS を回し、結果を文字で返す
  - 本文の質問と送る文面の欄の押す操作は、MessageProxy を通る本物の経路
  - 欄は `[data-tb-card="ask:q1"]`・`[data-tb-card="draft:id"]`、送信の帯は `#tb-forms-bar`。`pendingInput` は欄の書きかけの有無
  - 例: `{"script":"document.querySelector(\"#tb-forms-bar .tb-primary\").click()"}`
- `POST /doc/select {"text":"本文の一部"}`: 文書の本文の最初の一致を選び、選んだ所の枠を返す（作ったドラッグは WKWebView の選択にならない）。浮いた［コメント］は /screenshot に写る
- `POST /file/comment`: 会話の差分の画面で選んだ行の［コメント］と同じ操作。開いた popover の窓は `/screenshot {"popover":true}` で撮る
- `POST /ask/answer {"askID":1,"answers":[{"questionID":"q1","selected":["A"]}]}`
- `POST /comment {"docID":1,"body":"ここ","quote":"一行目"}`・`POST /review/submit {"number":145,"summary":"よい"}`

### 端末

- `GET /terminal/text`: 開いている端末に見えている文字（Metal の描画も PNG に写るが、文字で確かめる方が確実）
- `POST /terminal/input {"pane":"shell-<会話の id>","text":"ls\r"}`: 開いているシェルへ入力（/terminal/paste は貼り付けと同じ経路）。開いているシェルと違えば 409
- `POST /terminal/takeover`・`POST /terminal/release`: 操作を引き継ぐ・返す
- `POST /terminal/scroll {"lines":300}`: ホイールと同じ経路で過去へ（`{"bottom":true}` で最新へ）

### 定期起動・接続先・利用枠

- `GET /schedules`・`GET /schedules/runs?id=1`: 全マシンの定期起動（要約・次回・前回）と履歴
- `POST /schedules/create {"name":"tb-確認","intervalMinutes":5,"cwd":"/tmp/x","model":"sonnet","effort":"high","prompt":"...","board":"<board-id>","column":"todo"}`: フォームの保存と同じ経路（`"cron"` も可。`"task"` で既存タスク、どちらも無ければ紐づけない）
- `POST /schedules/run {"id":1}`: 「今すぐ実行」。`/schedules/enable {"id","enabled"}`、`/schedules/delete {"id"}`
- `POST /schedules/form {"id":3}`: 定期起動の編集のシートを出す（id を省くと追加。保存はしない）
- `GET /connections`: 接続先と状態（秘密は返さない）
- `POST /connections {"name":"Studio","url":"https://...","tokenFile":"<path>","accessFile":"<path>"}`: 接続先を加える。秘密は path で渡し、accessFile は `{"clientID","clientSecret"}`。`/connections/delete {"name"}` で消す
- `GET /usage`: マシンごとの枠の表の行と、セッションの context

### マウスとキーを作る

マウスとキーボードは動かさず、アプリの中でイベントを作って渡す。

- `POST /click {"x":400,"y":300}`: 画面の座標（左上が原点）をアプリの中で作ったクリックで押す。前面にも出さない
  - シートと popover の窓にも届く（popover は panel なので `orderedWindows` に無く、`NSApp.windows` から探す）
- `POST /drag {"from":{"x":400,"y":300},"to":{"x":500,"y":700},"steps":12}`: 同じ座標で押して動かして離す
  - `"clickCount":2` で二度押し。窓が後ろにあっても、押した位置の view に直に渡す
  - 返りの `hit` は押下を渡した view の型
- `POST /key {"key":"k","modifiers":["command"],"activate":true}`: キーを 1 つ送る
  - `"window"` で送り先のウィンドウの題を指定する。key の窓が無ければ、見えている窓に送る
  - `"activate"` を付けたときだけアプリを前面に出す。前面に無いと、フォーカスが要る onKeyPress には届かないことがある
- `POST /wheel {"x":4900,"y":-300,"lines":6,"count":20}`: 画面の座標に phase の無いホイール（マウスのホイール）を送る。lines が正なら上へ
  - 会話の画面の追従を確かめる（窓に直に渡し、local monitor にも見せる）
- `POST /mouse/move {"count":600,"intervalMs":8,"region":"list"}`: mouseMoved を窓の中で動かしながら窓に渡す（本物のカーソルは動かさない）
  - 前面に無い窓は mouseMoved を受けないので、窓を key にして受けさせる
  - list は会話の一覧、window は窓の全体

### 入力欄を測る

- `GET /fields`: 見えている窓の入力欄（Mac は NSTextField・NSTextView、iPhone と iPad は UITextField・UITextView）。名前・種類・字数・窓・位置・フォーカスがあるか
- `POST /field/fill {"index":2,"text":"…","settleMs":3000,"then":"あいう"}`: その index 番目の欄に、長い文を貼り付けと同じ経路（insertText）で入れたときの主スレッドの使用時間と、続けて打った打鍵ごとの時間
  - `"name"` で、読み上げの名前かプレースホルダーで選ぶ（SwiftUI の TextField は名前が空のことが多い）
- `POST /field/focus {"index"}`: フォーカスを置いて見える所まで動かす（`{"resign":true}` はその窓のフォーカスを外す）
- `POST /field/key {"index","key","modifiers"}`: その欄の窓に /key と同じキーを直に渡す（Mac だけ。窓が前面に無くても届く）
- `POST /field/scroll {"index","to":"bottom"}` か `{"index","dy"}`: iPhone と iPad で、欄を中に持つ一覧を送る（どちらも無ければその欄が見える所まで。Form は画面に出た行の欄しか作らない）
- `POST /field/return {"index"}`: iPhone と iPad で、キーボードの ↩ と同じく delegate に聞いてから末尾に改行を入れる
- `POST /lab/field {"kind":"memo"}`: fixtures では書き込めず開けない欄（title・memo・link のその場の編集、blocker）を、部品のまま載せた窓「測りの欄」に開く
  - Mac は後ろに、iPhone と iPad は画面の上に重ねる
  - `GET /lab/field` は、その欄で呼ばれた確定・取り消し・送信の記録
- `POST /conversation/type {"text":"…","gapMs":80,"caret":false,"noop":false,"keep":false}`: 開いている会話の入力欄の文を 1 字ずつ伸ばし、打鍵ごとの主スレッドの時間・画面の更新間隔・body の回数を返す
  - caret はカーソルを動かす。keep で終わった後も文を残し、`GET /conversation/draft` で書きかけを読む
- `POST /conversation/fill {"text":"…","settleMs":3000,"then":"あいう","gapMs":80,"insert":true}`: 開いている会話の入力欄に長い文を一度に入れる（貼り付けと同じく全部が一度に変わる）
  - settleMs の間の主スレッドの使用時間（spanMaxMs が一番長くふさがった時間）と、続けて then を末尾に 1 字ずつ加えた打鍵ごとの時間を返す
  - insert なら Mac の入力欄の insertText で入れる（打鍵・貼り付けと同じ経路）。省くと文の Binding を差し替える
  - 長い文で入力欄が止まらないかは、`scripts/ui/composer-perf.sh` で測る

### 滑らかさと止まりを測る

測るのは -O のビルドで、同じ手順を 3 回回して比べる（CLAUDE.md）。

- `POST /perf/start`・`POST /perf/stop`: 画面の更新間隔を記録し、中央値・p95・最大と、引っかかり（中央値の 2 倍超）の回数・ms/s を返す
- `POST /bench {"kind":"task-switch","count":20,"gapMs":300}`: 操作してから描き終わる（画面の更新が 2 回届く）までを 1 回ずつ測り、中央値・p95・最大を返す
  - open-close は開くと閉じるを別に測る
  - sidebar は「すべての案件」と各案件を順に選ぶ
  - session は今の画面のまま、agent のいる最初のセッションの状態を回した知らせを fixtures の流れに差し込む
  - `"numbers"` でタスクを指定する（省くと案件の終わっていないタスク。案件は `"board"` に id で指定し、省くと最初の案件）
- `POST /fixture/flow {"seconds":10,"perSecond":2}`: fixtures だけ。動いている daemon が送り続けるのと同じ種類の知らせ（会話の様子が 4 回に 3 回、残りは終わっていないタスクの作業項目の更新）を、各マシンに順に流す
  - 測る口に触らないので、/hitch と並べて送れる
  - fixtures に差し込む知らせ（これと /fixture/work・/bench の session）は、その知らせのマシンの fixtures にだけ届く
- `POST /bench/conversation {"messages":1500,"chunk":10,"streamSeconds":5,"deltaMs":50}`: 開いている会話に、新しい控えとして発言を chunk 件ずつ流す
  - 流し終えるまでの ms と、続けて生成中の差分を流した間の画面の更新間隔・主スレッドの使用時間・body の回数・流した字数を返す
  - `"thinking":true` で段落の発言の半分を畳んだ思考の行にする
  - fixtures の conversations で `taskboard://conversation/fixture-studio/c-gen` を開いてから使う
- `POST /bench/stream {"seconds":10,"deltaMs":50}`: 開いている会話に、生成中の返答の差分を流す。測る口に触らないので、/conversation/scroll・/mouse/move と並べて送れる
- `POST /bench/thinking {"holdMs":3000}`: 開いている会話に思考を書いている block を出し、holdMs の後に、終わった思考の発言（履歴の行）で置き換える
  - 置き換わる前後に /screenshot を撮って、思考の行の高さと位置が動かないかを見る（fixtures `chat-thinking` の c-think を開いて）
- `POST /bench/table {"rows":50,"columns":6}`: 開いている会話に大きな表を含む発言を 1 つ届け、描き終わるまでの ms と、会話の一覧の中の NSTextView の数（listTextViews。行の文は NSTextView にしないので 0）を返す
- `POST /bench/older {"messages":200}`: 開いている会話の前に、古いページを読んだのと同じに人の発言（「古いページ 0」が一番古い）を加える。一番上まで送ってから加え、見ている所が飛ばないかを撮って確かめる
- `POST /conversation/scroll {"dy":20,"steps":240,"intervalMs":16,"back":false}`（Mac）: 会話の一覧（`ChatListScrollView`。2 つ並べているときは中身の高い方）に、ピクセル単位のホイールを 1 フレームずつ渡す。会話の一覧が無ければ 404 の「会話の一覧が無い」を返す（ほかの NSScrollView は測らない。前は中身の一番高い NSScrollView を選び、サイドバーが会話より長いとサイドバーを測っていた）
  - 会話が短いとサイドバーの List を選ぶので、/bench/conversation で流し込んでから使う
  - back なら同じだけ戻す。合成したホイールには窓が付かないので、一覧の NSScrollView に直に渡す（窓に渡しても一覧は動くが、それは /wheel で確かめる）
  - untilEdge で端に着いたら止め、trackpad で phase（began・changed・ended）と momentum の付いたなでにし、settleMs だけ待って位置を読み直す
  - 送る前・向きを変える所・後・待った後の位置（offset と下端までの gap）を返す
- `POST /conversation/scroll {"dy":40,"steps":60,"intervalMs":32}`（iPhone・iPad）: 一覧の UIScrollView の位置を、1 回ごとに dy だけ上へずらす（負なら下へ）
  - delegate になでの始めと終わりを知らせる（知らせないと SwiftUI は人が送った位置と見なさず、ScrollPosition が下端を指したままになる）
  - 両方の回に見えていた行の動きから送った量を引いた分を、ずれ（jumpSteps・maxJump）として返し、主スレッドの使用時間・画面の更新・body の回数も返す
- `POST /hitch/start {"intervalMs":10}`・`POST /hitch/stop`: 主スレッドの止まりを、本番の main.hitch と同じ見張り（MainThreadWatchdog、100 ms 超え）で数え、数・最大・長い順を返す
  - 見張る間は App Nap を止める（Mac）。iPhone・iPad でも返す
- `POST /main/block {"ms":3000}`: 主スレッドを ms だけ止める（60,000 まで）。見張り・/hitch・止まりの記録が拾うかを確かめる
- `GET /diagnostics`・`POST /diagnostics/hang {"durationMS":4100,"callStackTree":{…}}`: iPhone・iPad だけ。接続先の daemon へ送る前の止まりの記録（溜まり）と、MetricKit の MXHangDiagnostic を受けたのと同じ経路で記録を加える（callStackTree は `MXCallStackTree.jsonRepresentation()` の形）

## ログ

### イベントのログ

- アプリはイベントのログを JSON Lines で `~/Library/Application Support/taskboard/logs/app-events.jsonl` に書く
  - iOS はアプリの container の同じ所
  - 5MB で `app-events.1.jsonl`・`.2.jsonl` に回す
  - fixtures・test host・snapshot test は書かない
  - 直近の 50 件は `/state` の `events` にも出る
- 種類
  - `session.switch`: セッションの切替の段階。opened → connected → first_frame → control_acquired → first_draw、チャットは shown_cached・reloaded
  - `main.hitch`: Mac の主スレッドが 100 ms 以上ふさがった。`ms` がふさがっていた長さ、`mode` がそのとき開いていた画面
  - `main.stall`: 1.5 秒以上の止まり。`stage` が書き出したファイルの名前
  - `nav.open`: 画面を開いた経路。`mode` が経路（sidebar・board・palette・key・notification・attention・link・app・url・debug）、`stage` が行き先の種類、`machine` が行き先のマシン。`AppModel.navigate(to:from:)` が 1 回の操作に 1 行を書く
  - `conversation.select`: 画面の中での会話の選び替え。`mode` が pill・beside・key、`pane` が会話の id
- 集計は `scripts/perf/switch-report.py <ログ>...`
  - 開き方・マシン・持ち越したかごとの段階の p50・p95と、遅かった回を出す
  - `--since 2026-10-06T18:00` で時刻を絞る

### 止まりの記録

- Mac のアプリは、主スレッドが 1.5 秒より長く応答しないと、`/usr/bin/sample` で 2 秒ぶんの全スレッドのスタックを、同じ `logs/` の `hang-<時刻>.txt` に書く（`MainThreadWatchdog`）
  - 新しい 10 個だけ残す。fixtures・test host・snapshot test は見張らない
  - 固まって強制終了した回は、macOS が ips も spindump も残さないことがあるので、何で止まったかはこのファイルで見る
- iPhone・iPad のアプリも、同じ見張りで `main.hitch` と `main.stall` を記録する
  - `sample` が無いので、スタックは書かず、`stage` は空
  - 背面にいる間は見張りを止め、前面に戻ってから数え直す（背面で止められた時間を止まりと数えない）
  - 止まり（1.5 秒以上）と MetricKit の `MXHangDiagnostic` は、アプリの保存先に溜めてから、接続先の全部の daemon に送る（`POST /v1/devices/current/diagnostics`。[daemon/integrations.md](daemon/integrations.md)）。daemon の logs に 1 件 1 行で残る
  - `MXHangDiagnostic` は OS が翌日までにまとめて届ける。スタックは止まった元のスレッドの、標本の多い枝の `<binary>+0x<offset>`
  - 送れなかった分は、次の起動か前面に戻ったときに送り直す
  - 止まりは 1 時間に 10 件・溜まりは 50 件まで、7 日で捨てる
  - fixtures・test host・snapshot test は見張らないが、`--watchdog` を付けると fixtures でも見張る（`ios-hang-check.sh` が使う）

## 配布

`.github/workflows/release.yml` が、main への push のたびに GitHub Actions の `xcode-27` の runner で Mac のアプリをビルドし、Releases に `Taskboard.dmg` を出す。この Mac と Studio ではビルドしない。

- 文書・`*.md`・`plugin/`・`.claude-plugin/`・`scripts/plugin/`・スキルを写す workflow だけの変更では動かない。新しい push が来たら前の実行を取り消す
- 版は `0.1.<実行の番号>`（アプリの `MARKETING_VERSION`）で、tag `v0.1.<番号>` は公開のときに `gh release create` が打つ
  - CLI と daemon の版は、ビルドの前に workflow が `Sources/TaskboardKit/BuildVersion.swift` に書き込む。手元のビルドは `local` と名乗る
  - `taskboard update --check` が、今の版と Releases の最新を比べる（[daemon/update.md](daemon/update.md)）
- CLI（`swift build -c release`）をアプリの `Contents/Helpers/taskboard` に、resource の bundle を `Contents/Resources/cli/` に入れ、外側だけを署名し直す。アプリの初回の画面がここから入れる（[app/setup.md](app/setup.md)）
- 署名は `scripts/sign-mac.sh` で、Developer ID Application（Team `94PKPCFVNL`）と hardened runtime。条件（designated requirement）は「同じ Team と identifier」で、手元のビルド（`build-mac.sh`・`install-cli.sh`）にも同じものを付ける。証明書の種類を含む既定の条件では、手元のビルドと公開の版を入れ替えるたびに、画面収録などの macOS の許可が外れる。アプリを公証して staple し、dmg を作って署名し、dmg も公証して staple する
- secrets（repo の Actions secrets。値はログに出ない）
  - `MACOS_CERTIFICATE_P12`: Developer ID Application の証明書と秘密鍵の .p12 を base64 にしたもの。`MACOS_CERTIFICATE_PASSWORD` はその .p12 のパスワード
  - `NOTARY_KEY_P8`: 公証に使う App Store Connect の API の鍵（.p8 の中身）。`NOTARY_KEY_ID`・`NOTARY_ISSUER_ID` は鍵の ID と Issuer ID
  - `MACOS_CERTIFICATE_P12` と `NOTARY_KEY_P8` が無ければ ad hoc で作り、公開せずに dmg を artifact に 3 日残す
- 手動の実行（workflow_dispatch）は、`publish` を選ばなければ公開しない。署名の secrets があれば署名・公証・staple までは行い、dmg を artifact に 3 日残すので、公開の前に公証まで通るかを見られる。ブランチで動かせば、push の前にビルドが通るかを見られる
- 公開の版の hardened runtime では、マイクに `com.apple.security.device.audio-input` の entitlement が要る（`App/project.yml`）

## プラグインのスキル

taskboard の会話が使うスキルは、Claude Code のプラグインで配る（`/plugin marketplace add ukwhatn/taskboard`）。marketplace は根の `.claude-plugin/marketplace.json`、プラグインは `plugin/`。

- スキルの真実源は `ukwhatn/.claude`（作者の `~/.claude`）。`plugin/` の中身は `scripts/plugin/sync-skills.py` が写して作るので、手で直さない。直すときは `~/.claude` の側を直して push する
- 写すのは、スキルの `taskboard`・`lead`・`taskboard-adopt`・`session-restart` と、それが指す `context/delegation.md`・`context/decision-docs.md`・`bin/taskboard-delegate.sh`。足すときはスクリプトの `SKILLS`・`FILES` を直す
- 写しの中の `~/.claude` の道は書き換える
  - SKILL.md は `${CLAUDE_PLUGIN_ROOT}/...` にする。Claude Code がスキルの本文を読み込むときに置き換える（Bash の環境には入らない）
  - ほかの文書はプラグインの根からの道にし、冒頭にそう書き添える
  - `bin/` の実行ファイルは名前だけにする。プラグインが有効な間、Bash の PATH に入る
  - 行き先の無い参照（写さない文書・hook・スキル）はそのまま残し、標準出力に `unresolved:` で出す
- `.github/workflows/sync-skills.yml` が毎時と手動で写し、変わっていれば `github-actions[bot]` が main に commit する
  - 手元の main が古いと次の push が断られるので、`git pull --rebase` してから push する
  - GITHUB_TOKEN の push は他の workflow を起こさないので、この commit では公開の workflow が動かない
- `plugin.json` に `version` を書かない。書くと、その値を変えるまで入れた人のプラグインが更新されない（`claude plugin validate` は書くよう警告するが、従わない）
- 手元で写すときは `python3 -I scripts/plugin/sync-skills.py ~/.claude plugin`
- 確かめ方: `claude plugin validate .` と、プラグインを読み込んだ使い捨ての会話（`claude -p --plugin-dir plugin --strict-mcp-config --settings '{"disableAllHooks":true}'`）で、スキルの道が写した文書に届くかを見る。hook と MCP を外すのは、確かめの会話を taskboard に結ばないため。終わったら `~/.claude/projects/` に残る transcript を消す

## 依存の版

版は 2 つの Package.resolved に分けて固定する。

- 根の `Package.resolved`: SwiftPM（`swift build`）の分。`Package.swift` の依存だけが載る
- `App/Taskboard.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`: Xcode（xcodebuild）の分。アプリだけが使うものも含めて全部が載る
  - xcodeproj は .gitignore 済みなので、このファイルだけを `git add -f` で追跡している（`xcodegen generate` は消さない）
  - Xcode は、xcworkspace の分があれば根のファイルを読み書きしない

分けている理由: 1 つのファイルを共有していたときは、SwiftPM が App だけの依存を落として書き直し、xcodebuild が全部を書き戻していた。落ちた依存は、書き戻すときに新しい版に上がることがあった（swift-issue-reporting が 2.1.2 になり、`sync-strings.sh` の iOS のビルドが止まった）。

### 上げ方

1. `Package.swift` か `App/project.yml` を書き換え、`swift package update <パッケージ>` で根を書き直す
2. 変わった pin を Xcode の分に写す
3. `xcodebuild -resolvePackageDependencies -project App/Taskboard.xcodeproj -scheme Taskboard` を回す（Xcode は、満たしている pin を変えない）

両方にある package は、同じ版と revision にする。

### 版の表

| パッケージ | tag | 使う所 |
|---|---|---|
| hummingbird | 2.27.0 | daemon |
| hummingbird-websocket | 2.8.0 | daemon |
| swift-nio | 2.103.0 以上 | daemon |
| swift-argument-parser | 1.8.2 | CLI |
| swift-log | 1.15.1 以上 | daemon |
| swift-sdk（MCP） | 0.12.1 | CLI |
| GRDB | 7.11.1 | daemon |
| libghostty-spm | 1.6.20261003 | アプリのみ（`App/project.yml`） |
| swift-markdown | 0.9.0 | アプリのみ（`App/project.yml`） |
| swift-cmark | 0.9.0 | swift-markdown の依存 |
| argmax-oss-swift（WhisperKit） | 1.1.1 | アプリのみ（`App/project.yml`） |

### speech.cpp（Mac の音声認識）

SwiftPM の package が無いので、公式の配布物（`speech-<版>-macos-arm64-metal.zip`、MIT）を `scripts/fetch-speech.sh` が取得し、`App/Vendor/SpeechCpp.xcframework`（git の追跡外）に組む。`xcodegen generate` の前に毎回走り、同じ版があれば何もしない。

- 版と sha256 はスクリプトの先頭に書く（今は 0.20.0）。上げるときは、配布物の `SHA256SUMS` の値に替え、`App/Resources/Licenses/speech.cpp-LICENSE`（ggml などの分も入る。framework の中に同梱する）を取り直す
- モデル（Haas）の取得元の commit と sha256 は `HaasRecognizer` に書く
- 上げたら `scripts/voice-eval/run.sh` で認識を比べ、アプリを終了してクラッシュの記録（`~/Library/Logs/DiagnosticReports`）が出ないことを見る

### 文書の画面で動かす JS

npm の配布物から写して `App/Resources/DocumentScripts/` に置く（SwiftPM の依存ではない。アプリの資源として同梱し、ライセンスの文も同じ場所に置く）。上げるときは tarball を取り直し、sha256 と下の表を書き換える。

| 配布物 | 版 | 写したファイル | tarball の sha256 | ライセンス |
|---|---|---|---|---|
| mermaid | 12.3.0 | `dist/mermaid.min.js`（5.5MB） | be0684e8d20bfc874df12c0f04927a5c482f57f2200eec54cca52a4583fd4040 | MIT（`mermaid-LICENSE`） |
| @highlightjs/cdn-assets | 11.12.0 | `highlight.min.js`（129KB、共通の 36 言語）、`styles/github.min.css`・`styles/github-dark.min.css` | b8a006d30f45afe783072569f3d69c5b60c0e7b9ca28cd474e12f2584e2a3bd9 | BSD-3-Clause（`highlight.js-LICENSE`） |
