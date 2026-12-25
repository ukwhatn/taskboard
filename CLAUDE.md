# taskboard

何台もの Mac の Claude Code・Codex の会話をタスクに結んで見るタスクボード（daemon + agent host + macOS / iPadOS / iOS アプリ）。設計の真実源は `~/dev/8_tools/.local/memory/261002_taskboard-native-client/`（`00_spec.md` 要件、`30_plan.md` 計画、`99_history.md` 裁定、`60_design_direction.html` デザイン方針、`70〜72_mock_*_v4.html` 承認済みモック）。

## コミット運用

新規・自分だけのリポジトリで、ユーザーが「PR 分割は不要、フェーズで動作確認」と裁定（判定日: 2026-10-03）。main への直コミットを許容する。フェーズの終わりに計画の「確認」項目を通してからコミットする。

## 入れ替えと公開

作者の 3 台の Mac は、公開版（GitHub の Releases）で動かす。

- 直したものを公開の前に使うときは、手元のビルドを入れてよい（`scripts/install-cli.sh`・`scripts/build-mac.sh`）。ビルドの前に origin/main を取り込む（古い main から入れると、公開済みの機能が消える）
- 手元のビルドを入れたら、公開して全部の Mac を公開版に戻すところまでをその作業に含める。手元のビルドは［アップデート］の対象にならず、放っておくと古いまま残る（2026-12-24 に試した版が、公開の後も 3 台に残っていた）
- main を push したら、release workflow の成功を watch_create の command で待ち（25 分ほど）、`~/dev/8_tools/.local/memory/261002_taskboard-native-client/deploy_tools/update-all.sh` で 3 台に入れる。最後の行が `== done` になるまでを完了とする。今の版を並べるだけなら `--check`
- 文書だけの push では公開版は出ないので、入れ替えも要らない
- iPhone・iPad は公開版の対象外。画面を変えたら手元のビルドを入れる

## 規定コマンド

- ビルド: `swift build`（`.build/debug` は `.build/out/Products/Debug` への symlink）。daemon の入れ替えは `scripts/install-cli.sh`（実行ファイルを support ディレクトリの `bin/` に写して署名し、launchd と `~/.local/bin/taskboard` はその写しを指す。repo のビルドは `swift test` でも作り直されるので、動いている daemon の実行ファイルにしない）、Mac アプリは `scripts/build-mac.sh`（Debug 構成を -O でビルドして `~/Applications/Taskboard.app` にコピーし、Spotlight に登録する。symlink は Spotlight が拾わない。DerivedData は `.build/DerivedDataOpt`）
- テストは書かない（2026-11-20 裁定。速く作って速く出すことを優先する）。代わりに、実装の前に変更が触るもの（呼び出し元・同じデータを読み書きする経路・画面）を検索で全部挙げて読み、変えた操作を実物（daemon の API・アプリの `/state`・`/screenshot`・3 台の `usage_get` など）で 1 回確認する
- 画面のコードを変える前に `scripts/ui/check-changed.sh --plan` を回し、出た `docs/ui-system.md` の節を読む。`scripts/build-mac.sh` は書き方の検査（`scripts/lint-ui.sh`）と、変えた画面の確認の手順（`check-changed.sh`）が通ったときだけアプリを入れ替える。壊れた版は `scripts/rollback-mac.sh app|daemon` で戻す
- 動作確認: `docs/development.md`「アプリの動作確認」。daemon は `taskboard serve`、アプリは `--debug-port` で起動して `/state` と `/screenshot` を見る。実ウィンドウのクリックと幅ごとの撮影は `scripts/ui/check-board.sh`・`scripts/ui/check-panel.sh`・`scripts/ui/capture.sh`（`docs/ui-system.md`「確かめ方」）
- 画面の文の catalog: 文を足したり直したりしたら `scripts/sync-strings.sh`（`docs/ui-copy.md`「String Catalog」）。`Localizable.xcstrings` の差分も一緒にコミットする
- `swift build` と xcodebuild は、それぞれ自分の Package.resolved しか書かないので、回した後に Package.resolved を `git checkout` で戻さなくてよい

## 決まりごと

- README は英語の `README.md` と日本語の `README.ja.md` を同じ中身で保つ。README は repo を初めて見る人向けの短い紹介（何をするか、画面、最短の動かし方、文書への案内）だけを書く。機能の一覧は `docs/features.md`、しくみは `docs/architecture.md`、入れ方は `docs/getting-started.md`、仕様と手順は `docs/daemon.md`（daemon の入口。会話・ボード・自動実行・連携・保存・API・MCP は `docs/daemon/` の各文書）、`docs/app/`（画面ごとの挙動）、`docs/development.md`（ビルド・確かめ方・依存の版）に置き、入口は `docs/README.md`。README の画面は架空のデータの fixtures（`scripts/fixtures/make-demo.py` が作る `demo`・`demo-laptop`）で撮り、本物のデータを写さない
- 識別子は複合キー（会話は `ConversationKey`（マシンと会話の id）、タスクは `TaskKey`）。会話の id・タスクの番号を単独で扱わない
- daemon とアプリの列の動きは列の id で決め、列の説明（`BoardColumn.description`）は読まない。「完了」以外の既定の列は案件から消えていることがあるので、列の id に頼る処理は、列が無ければ動かさないか `Board.defaultColumn`・`firstWorkColumn`・`mergeTargetColumnID` に寄せる。常設（`standing`）は PR の状態で動かさず、常設とレビュー依頼（`review_req`、他人の PR の受け口）は起票と移動の受け皿にもしない（ほかに進行中の列が無いときだけ使う）
- 画面に出す情報の種類（依頼・状況・お知らせ）と、それぞれの出し方・鳴らし方・閉じ方は `docs/ux-principles.md`。受信箱・札・通知・待ちの表示を追加したり変えたりするときは、末尾の「追加するときの確認」を通してからコードに入る
- 会話へ送る文（MCP の instructions と tool の説明、taskboard の知らせ、hook の文、起動プロンプト）と CLI の出力は、Swift に直書きせず `Sources/TaskboardKit/Resources/` の `Agent.xcstrings` と `Prompts/ja/` に置き、`Copy.text`・`Copy.prompt` で引く（`docs/agent-copy.md`。書き方と、画面と共通の使わない語の表もここ）
- UI 文言は `docs/ui-copy.md`（文体、表記、用語表、エラーの組み立て、検査の基準）。画面に置く文字の取捨は `~/.claude/context/ui-artifact-standards.md`
- 画面の作りは `docs/ui-system.md`（余白と幅の部品、使わない書き方、選択の形、端末ごとの作法、確かめ方）。余白・角丸・幅の数値を画面のコードに書かず、`App/Sources/Design/` の部品（数値は `Layout.swift`）を組む
- `plugin/`（Claude Code のプラグインのスキル）は `ukwhatn/.claude` から `scripts/plugin/sync-skills.py` が写したもので、`.github/workflows/sync-skills.yml` が毎時 main に commit する。手で直さず `~/.claude` の側を直す。push が断られたら `git pull --rebase` する（`docs/development.md`「プラグインのスキル」）
- 外部依存は 2 つの Package.resolved で固定する（根は SwiftPM の分、`App/Taskboard.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` は Xcode の分で `git add -f` で追跡）。両方にある package は同じ版と revision にする。上げるときは `docs/development.md`「依存の版」の手順に従い、表も直す
- 署名: 値は `App/Signing.xcconfig` の `TASKBOARD_MAC_SIGN_IDENTITY`・`TASKBOARD_TEAM_ID`・`TASKBOARD_IOS_BUNDLE_ID` で、`App/project.yml` はそれを読むだけ（ターゲットに直接書いた値は xcconfig より優先されるので、値だけを変数にしてある）。既定は ad hoc で、作者の Mac は gitignore した `App/Signing.local.xcconfig` に Team の値を書く（例は `App/Signing.local.xcconfig.example`）。シミュレータは ad hoc で、bundle ID は iOS 実機の既定と同じ `uk.whatn.taskboard.ios`（APNs の鍵は Team の App ID にしか送れない。scripts/ui のスクリプトもこの ID で起こす）。macOS を ad hoc で署名すると、署名の条件が実行ファイルのハッシュになり、再ビルドのたびに Keychain の確認でアプリが起動の途中で止まる。Team の署名は初回だけ codesign と Keychain の「常に許可」が要る。プロファイルが無い端末は `-allowProvisioningUpdates -allowProvisioningDeviceRegistration` で登録する
- iOS の APNs の entitlement（`aps-environment`）は `App/Entitlements/Taskboard-iOS.entitlements` に置き、`CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*]`・`[sdk=iphonesimulator*]` で指す（XcodeGen の `entitlements:` はターゲットに 1 つで、macOS の分）。シミュレータのビルドは entitlement を署名でなく実行ファイルの `__TEXT,__entitlements` に入れるので、`codesign -d --entitlements` では空に見える（`otool -s __TEXT __entitlements` で見る）
- iPhone・iPad の APNs の登録は `PushCenter`（`App/Sources/Push/`）。送るかは 2 秒ごとの見回りで今の中身と前に送ろうとした中身を比べて決め、通知の設定・接続先・1 台だけ表示の変化を個別に拾わない。失敗した中身は、中身が変わるか前面に戻るまで送り直さない。APNs が届く接続先のマシンの項目は `InboxNotifier` がローカル通知にしない（Mac は APNs を使わない）
- アプリのアイコンは `App/Resources/AppIcon.icon`（Icon Composer の形式。背景は `icon.json` の fill、前景は `Assets` の SVG 2 枚。ダーク・色付き・クリアはシステムに任せる）。直したら Xcode の `Icon Composer.app/Contents/Executables/ictool` で `--rendition` を Default・Dark・TintedLight・ClearLight などに替えて書き出し、見てからコミットする
- 拡張機能（mod。`App/Sources/Mods/`・`App/Resources/Mods/`）の API は利用者のファイルとの約束で、消す・改名する・意味を変えることをしない（足すのは自由。`docs/app/mods.md`「約束」）。ホーム・カード・サイドバー・タスク画面・会話の入力欄を作り替えるときは、`ModWrap`・`ModPlace` の置き場を新しい画面にも付け、`scripts/ui/check-mods.sh` を通す
- `App/Sources` にファイルを足したら `xcodegen generate` を回す（回さないと Xcode のビルドに入らず、`\.today` のような新しい定義が「見つからない」エラーになる）
- マシン名は接続先に付けた名前（同じ Mac は「このMac」）を `AppModel.machineName` で引き、daemon のコンピュータ名を直接出さない
- `taskboard mcp` の stdout は JSON-RPC 専用。ログは stderr（swift-log を `StreamLogHandler.standardError` に bootstrap 済み）。`print` を足さない
- `~/.claude/settings.json` に書く hook の command は `if [ -x "$HOME/.local/bin/taskboard" ]; then "$HOME/.local/bin/taskboard" hook ...; else exit 0; fi`（`HooksEdit.command`。同期先に taskboard を入れていない Mac があるので存在するときだけ呼ぶ。build のパスも書かない）。ツールのたびに走る PostToolUse・UserPromptSubmit は、その前に印のファイル（`FeedbackMarkers`）の有無をシェルで見る（`HooksEdit.pendingCommand`）。書式は `JSONPretty`（Claude Code と同じ 2 スペース・`": "`）。ただし鍵は辞書順に並べ直すので、同期している settings.json を `install-hooks` で書くとファイル全体が動く（Claude Code は入れた順で書く。Python の `json.dumps(indent=2, ensure_ascii=False)` なら今のファイルをそのまま書き戻せる）
- この端末の設定は `AppDefaults.store` に読み書きする（`UserDefaults.standard` を直接使わない。シーンの根に `.defaultAppStorage(AppDefaults.store)` を付けてある）。fixtures で起動したアプリと test host、snapshot test は別の保存先を空から使う。同じ bundle ID の保存先をユーザーのアプリと共有していて、分けないと確かめるたびにユーザーの開き方や幅が書き換わり、並べて回した確かめ方どうしも上書きし合う（F2 で、直前に切り替えた開き方を snapshot test が拾って失敗した）
- アプリの一覧に `List` を使うと snapshot test に描かれない（NSTableView はウィンドウ外で描画しない）。`ScrollView` + `LazyVStack` で組む。会話の一覧だけは自前で、Mac は `ChatList`（NSScrollView に見えている行だけを置く）、iPhone・iPad は `ChatCollection`（UICollectionView と自前の layout）。行の中身はどちらも同じ部品（`App/Sources/Views/ChatPlatform/`。AppKit と UIKit の違いは `PlatformShims.swift` の名前と各部品の `#if` に閉じる）で組む。行の文は NSTextView にせず `ChatTextView` が描く（NSTextView は作るたびに入力欄の入力メソッドと同期を取り、日本語入力で固まった。`docs/ui-system.md`「使わない書き方」）。文と行をまたぐ選択は `ChatListView` が持ち、選べる部品（`ChatSelectableText`。`ChatTextView` は 1 片、表は升目ごとに 1 片）に選んだ範囲を渡して描かせる。その部品の地・枠・角丸は layer に持たせず `draw(_:)` で描く（snapshot の `cacheDisplay` は layer の地・枠と view の `alphaValue` を写さない。薄くするのは色の濃さで、`PlatformColor.fading`）。iPhone・iPad の行には範囲の選択が無く、長押しで近い親のメニューか文の［コピー］を出す（`ChatCollectionCell`）
- 設定画面の区分の一覧は `List`（選択の見た目が要る）なので、debug の `/screenshot` には写らない。設定画面は `screencapture -l <ウィンドウ ID>` で撮る
- 入力のシートは `SheetScaffold`（見出し・grouped Form・下の帯にエラーとボタン。macOS は幅を固定する。固定しないと中の欄が伸びて端が切れる）に載せる。iOS の Form は TextField のラベルを出さないので、ラベルの要る欄は `LabeledTextField` / `LabeledContentField` で組む
- grouped Form の行の中の Toggle は、ラベルを出すと幅いっぱいに伸びて隣の欄を潰す。1 行に複数の操作を並べるときは `labelsHidden()` にし、見出しの行で何の操作かを示す（列の設定の表）
- debug の `/launch` は `submit` を省くと本当に起動する。シートを出すだけなら `"submit":false`、閉じるのは `{"close":true}`
- APNs の鍵は support ディレクトリの `apns/`（700）に `AuthKey.p8` と `apns.json`（どちらも 600）で置く（`APNsKeyStore`。Keychain に入れない。launchd の daemon と ssh の CLI の両方から読むため）。入れるのは `taskboard apns install`（`--key-file -` で標準入力から）。鍵・JWT・端末のトークンの全体はログ・出力・引数に出さない（トークンは先頭 8 字だけ）。鍵が効くかは端末なしで `taskboard apns check` で確かめる（正しければ `400 BadDeviceToken`、使えない環境は `403 BadEnvironmentKeyInToken`、ID か鍵の違いは `403 InvalidProviderToken`。作者の Key ID は sandbox 専用と実測）。確かめるときは `--support-dir` に一時ディレクトリを渡し、本物の support ディレクトリに置かない。APNs への HTTP は `APNsTransport` で差し替え、テストで本物に送らない
- gh の token はメモリにだけ持ち、ログ・エラー文・コマンドライン引数に出さない（`GitHubCLI` が取得と受け渡しを持ち、失敗の文面は `GitHubCLI.redact` で伏せる）
- 画面の滑らかさは -O のビルド（`build-mac.sh` と同じ設定）で `/perf/start`・`/perf/stop` を使って測る。-Onone では SwiftUI の外の処理が数倍遅く、改善の効き目を取り違える。1 回の値はばらつくので、同じ手順を 3 回回して比べる
- `Fleet` に頻繁に変わる値を足すときは、`allMachines` と別のプロパティに置く。`allMachines` は 1 つの辞書なので、どのマシンのどの値が変わっても、マシンの状態を読む画面がすべて描き直される（利用枠を同じ所に持っていたら、Studio の statusline が 1 秒ごとに全画面を描き直していた）
- Claude Code 2.1.290 の実測（2026-10-06）: MCP の process の環境の `CLAUDE_CODE_SESSION_ID` は起動したときの ID で、`/clear` の後も変わらない（hook の `session_id` と hook の環境は新しい ID になり、hook の入力に前の ID は無い）。`/exit` の後の `--continue`・`--resume` では MCP が起動し直されて揃う。MCP が普段使いの端末のセッションを結ぶのはこの ID（`TaskboardTools.agentSessionID`）
- Claude Code 2.1.291 の実測（r3）: Stop hook の exit 2 の stderr は「SYSTEM NOTIFICATION - NOT USER INPUT」で包まれてモデルに渡り、回答を承認と受け取られない
- hummingbird-websocket の 1 通の上限（`maxFrameSize`）の既定は 16KB で、超えた 1 通を受けると接続を切る。端末に 12KB ほど貼っただけで切れていた（base64 と JSON で膨らむ）ので、`APIServer` で 1MB にしてある。アプリは貼り付けを 200KB ごとに分けて送る
- アプリは端末を開くと自分から操作権を取り、シェルを枠の大きさに合わせる（`TerminalPaneController.wantsControl`）。別の端末で開いている会話のシェルをアプリで開くと、その大きさが変わる
- 端末やチャットのように接続を持つ view は、親の `if` の枝が替わると作り直される（新しい方の onAppear が古い方の onDisappear より先に来て、接続が 2 本になる）。測った幅で縦横を替えるときは、同じ子のまま配置だけ替える（セッションの欄と右の欄は `SessionSplit`。`AnyLayout` の HStack・VStack は中の欄を何度も測り直すので使わない。切替のログで同じ pane の `opened` が 30 ms 後にもう 1 回出ていたら、これを疑う）
- 端末の画面を離れると、Mac のアプリは操作権を持ったまま、接続と画面を時間で切らずに新しい順に 8 個まで残し、frame も描き続ける（`TerminalShelf`・`TerminalPaneController.holdsControlWhileParked`。ほかの端末は［引き継ぐ］で取る）。iPhone・iPad は操作権をすぐ返し、30 秒（4 個まで）残す。戻ると接続し直さない（操作権を返していれば取り直す）。端末の view は `GhosttyTerminalEngine` が持ち続けて同じものを渡す（作り直すと surface ごと前の画面が消える）
- 端末のフォント・テーマ・⌥ の扱いは `TerminalSettings` の初期値（普段使っている Ghostty の設定の値）。Ghostty の設定ファイルは読まない。libghostty-spm は config の diagnostics が 1 件でもあると設定全体を捨てるので、`.custom` に渡す値は Ghostty が受け付ける書式だけにする
- SwiftUI の Commands は model の変化で描き直されない（起動直後の有効・無効のまま残る）。メニューの項目は常に有効にし、使えない場面では何もしない作りにする（`AppModel.sessionActions` など）
- 表示のみの端末は frame の大きさに格子が揃ってから書く（狭い格子に書くと折り返し、広がったときの reflow で崩れる。`TerminalPaneController` がためておく）。固定する枠は半セル大きく取る（ghostty は格子を切り捨てで数え、iPad で 1 つ足りなくなった）
- Hummingbird は path の引数を decode しない（`%3A` のまま届く）。id を path に載せるルートは `removingPercentEncoding` する
- hummingbird-websocket 2.8.0 は upgrade の判定で断った要求（middleware の throw を含む）に、ヘッダの無い 400 を固定で返す。認証の失敗は `TaskboardRequestContext.principal` を空のまま upgrade を通し、handler が何も送らずに `close(.unknown(4401))` で閉じる（`DeviceSocket`）。`URLSessionWebSocketTask.closeCode.rawValue` は 4401 をそのまま返す（P8 で実測）
- macOS の Keychain は `kSecMatchLimitAll` と `kSecReturnData` の組を -50 で断る。属性で全件を引いて 1 件ずつ読む
- 接続先の資格情報は macOS では data protection keychain に置く（`ConnectionStore`）。旧来の file keychain の項目は、写して読み直せたときだけ消す。ad hoc 署名の test host は data protection 側に書けず（-34018）、そのときは旧来の側だけで読み書きする。Keychain のテストは本物の項目に触らないよう、テスト用の service 名で回す（`ConnectionStoreTests`）
- fixtures の接続は書き込めない（`FixtureSource` は `DaemonWriter` でない）。設定の案件とセッションはマシンの情報があれば出し、保存は「表示用のデータです」の失敗になる。複数のマシンは `--scenario settings+settings-second` のように + でつなぐ
- 起動中に Claude Code が出す確認ダイアログ（フォルダの信頼・bypass permissions）は `Launcher.startupDialogKeys` が画面文字で判定して Down + Enter を送る。他の入力待ちには送らない
- 会話の CLI の子とシェルは agent host（launchd `uk.whatn.taskboard-agent-host`）が持つ。シェルは host の擬似端末（`AgentHostShells`）で、daemon は画面ごとに中継する（`ConversationShells`、id は `shell-<会話の id>`）。host がシェルを扱えない版のまま動いていれば、daemon の中（`InProcessAgentHost`）で開く。`install-launchd` は、そのユーザーが画面にログインしていれば（`/dev/console` の持ち主。自動ログインの Studio）host を gui の domain に、していなければ（FileVault で自動ログインできない Mac）Background のセッション（`user/<uid>`）に置く。Background からは login keychain がロックされて見え、Keychain にだけある MCP の OAuth が会話で読めない（Studio で実測。`claude mcp list` を両方の domain で回して確かめた、2026-10-31）。Background の Claude Code は `~/.claude/.credentials.json` を読む
- 実機確認の会話は使い捨てのタスクに起こし、終わったら close してタスクを消す。動いている人の会話に送らない
- host の会話（stream-json の Claude Code。`docs/daemon/conversations.md`）の CLI の子は agent host（launchd `uk.whatn.taskboard-agent-host`）が持つ。daemon は CLI の新しい版を、版の置き場が変わって 30 秒後と 1 時間ごとに確かめるが、すぐ使うなら各 Mac で `taskboard conversation check`（codex は `--engine codex`）を回す（通した版しか起こさない）。host の要求・知らせ・動きを変えたら `AgentHostWire.protocolVersion` を上げる（daemon が版の違う host に drain を送り、会話が全部終わってから新しい実行ファイルに替わる。`install-launchd` は会話のある host を入れ替えない）。テストと確かめは一時の support ディレクトリの host で行い、本物の `agent-host/host.sock` に繋がない
- macOS（Darwin 25.6）の実測（2026-10-19）: 同じユーザーの別のプロセスの env は `KERN_PROCARGS2`（`ps -E`）で読めるが、OS の実行ファイル（`/bin/sleep`・`/bin/zsh`）のものは読めない。写して `codesign --force -s -` で署名し直したものは読める（`AgentHostTests.stopsOrphans`）。`/bin/sh` は `/bin/bash` を exec し直す起動役で、exec の後の `KERN_PROCARGS2` の実行ファイルのパスは `/bin/bash` になる（写した sh で試すと、exec の前か後かで結果が変わる）。親を失った子は ppid が 1 になり、pgid は死んだ頭の pid のまま残る
- macOS（Darwin 25.6）の実測（2026-10-25）: 再起動の後の LaunchAgent は BTM の起動の制約（managed LWCR、ad hoc 署名ではハッシュ）を持ち、ビルドし直した実行ファイルを `kickstart` で起こすと AMFI が断る。launchd の直しが効かないと 78 で止まり続けるので、daemon と host が互いに登録し直す（`LaunchdJobRepair`、`docs/daemon/conversations.md`「launchd の job の登録し直し」）。macOS 27.2 に上げた再起動の後は、ssh で入れた Background の host がどの domain にも読み込まれなかった（Studio で実測、2026-10-29）。GUI の domain のプロセスから `launchctl bootstrap user/<uid>` で Background の job を入れられる（この Mac の 27.2 で実測）実行ファイルは team の証明書で署名した写し（`scripts/install-cli.sh`）にしてある。理由は `/usr/bin/log show` で読む（zsh の `log` は組み込みで、macOS の log を呼ばない）。`sfltool dumpbtm` は管理者のパスワードを求めるので使わない
- `URL.resolvingSymlinksInPath()` は `/private` を外す（`/private/var/...` が `/var/...` になる）。Claude Code は transcript の置き場を realpath の名前（`~/.claude/projects/-private-var-...`）で決めるので、パスから置き場を引くときは `realpath` を使う（`ClaudeCheck.removeTranscripts`）
