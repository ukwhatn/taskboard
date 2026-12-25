# 画面の作り

アプリのレイアウトの決まり。余白・幅・揃え・折り返しは部品が持ち、画面のコードは部品を組むだけにする。Web で layout component が gap と padding を持ち、中の要素が外側の margin を持たないのと同じ考え方。

- 何を出すか（依頼・状況・お知らせ）は [ux-principles.md](ux-principles.md)、文言は [ui-copy.md](ui-copy.md)
- 画面ごとの挙動（サイドバー・タスク画面・会話・文書など）は [app/](app/README.md)

## 原則

- 余白はコンテナが持つ。中に置く view は外側の余白を持たず、`padding` を書くのは部品の中だけにする
- 余白は役割で選ぶ。`Space` の値から選び、数値を直接書かない
  - `Space.row + 2` のような足し算もしない
  - Markdown の本文の中（ブロック・リスト・コードの塊・表）は、`Space` より詰めた `MarkdownMetrics` から選ぶ
- 長さの変わる文字は、折り返すか省略するかを文字の役割（`TextRole`）で決める。横の `fixedSize` で幅を取らせない
- 大きさは中身と置かれた枠で決まる。高さと幅を固定の値にしない
  - 決めてよいのは最小と最大（読める幅、押せる大きさ、パネルの最小幅）
- 標準の部品を先に使う。一覧は `List` と `Table`、入力は `Form`、確認は `confirmationDialog`
  - 自前で組むのは、標準に無いもの（ボードの列とカード、端末）と、測って重かったもの（空状態の `EmptyState`、帯の `BannerLayout`）と、状態や操作を外から扱えないもの（「AppKit・UIKit との境目」）だけ
- 大きさの変わる動きを付けない。transition と `withAnimation` は使わず、開閉・切り替え・スクロール・畳みは即時にする
  - アニメーションの毎フレームで、ボードの全カードを計り直していた
  - 動かしてよいのは、並びを計り直さない不透明度と回転だけ（チャットの発言の操作の帯と開閉の印。`ChatMotion`）
  - 「視差効果を減らす」（reduce motion）が入っていれば、それも止める

## SwiftUI の同一性と更新

Apple が示している作法。下の「使わない書き方」の多くは、この作法から外れて起きた。画面のコードを変える前に読む。

出典は [Demystify SwiftUI](https://developer.apple.com/videos/play/wwdc2021/10022/)（WWDC21）、[Demystify SwiftUI performance](https://developer.apple.com/videos/play/wwdc2023/10160/)（WWDC23）、[Use SwiftUI with AppKit](https://developer.apple.com/videos/play/wwdc2022/10075/)（WWDC22）、[Use SwiftUI with AppKit and UIKit](https://developer.apple.com/videos/play/wwdc2026/272/)（WWDC26）。

- 同一性が変わると、その view の寿命が終わり、`@State` と `@StateObject` は再作成される（WWDC21「whenever the identity changes, the state is replaced」）
  - 状態の変化を `.id(状態)` で反映しない。`.id` は、外から指す view（スクロールの行き先など）に付ける
  - 同じ部品の 2 つの状態を `if` / `else` に分けない。条件は modifier の値に置く（`opacity(expired ? 0.5 : 1)`。効かない値の modifier は安い）
  - `AnyView` で型を消去しない。`@ViewBuilder` と `if` / `switch` にする
- 一覧の行の id は、変わらず、重ならない値にする（WWDC21）
  - 添字、毎回計算する値、乱数を id にしない。保存している id か、変わらない属性から作る
  - 同じ id を 2 つの行に使わない。同じタスクを 2 つの組に表示するときは、組も id に含める（サイドバーのピン留めの行）
- `List`・`Table` の中の `ForEach` は、1 つの要素から決まった数の行を生成する（WWDC23）
  - `List` は行の id を初めに全部集める。`ForEach` の中で `if` によって行の有無を分けると、id を知るために全部の行を組むことになる
  - 絞り込みは model で行い、結果を持っておく（`body` の中で `filter` しない）
- view の入力は、その view が読む値だけにする（WWDC23）
  - 大きな値を丸ごと渡さず、使う値を渡す。小さな view に切り出して依存を分ける
  - `body` で重い処理（絞り込み、文字列の組み立て、bundle の読み出し、同期の取得）をしない。取得は `task` で非同期にする

## AppKit・UIKit との境目

- 標準の部品で満たせないときは、AppKit・UIKit の部品を使う。WWDC26 は、アプリを SwiftUI だけで作る必要は無く、組み合わせ方はアプリと問題によって決定するとしている
  - このアプリで AppKit・UIKit にしたもの: 会話の一覧（`ChatList`・`ChatCollection`。行の測りが重かった）、入力欄（`MultilineTextField`。長い文で固まった）、Mac と iPad のサイドバー（`SidebarOutlineView`・`SidebarCollection`。`List` では開閉を `.id` の再作成でしか反映できず、行のボタンが押下を取ってドラッグでの並べ替えが始まらなかった）
- 一覧のセルに SwiftUI を置くときは、セルに hosting view を 1 つだけ持たせ、中身が変わったら `rootView` を差し替える（WWDC22）。UICollectionView のセルは `UIHostingConfiguration` を当て直す
  - diffable data source は、id の同じ行を snapshot を当て直しても組み直さない。中身の変わった行は、置いているセルを自分で組み直す（`SidebarCollection`。iPad のサイドバーの「すべての案件」の数が初めの 0 のまま残った）
  - data source の handler（並べ替えの `didReorder` など）の中で、同じ data source に snapshot を当てない。再入として UIKit が止める。次の runloop で当てる
  - セルの再利用の間に subview を追加・削除しない
  - hosting view の外側の制約は AppKit 側で張る
- `NSViewRepresentable`・`UIViewRepresentable` は、作る処理と更新する処理を分ける（WWDC22）
  - 一度だけの準備（delegate の設定）は `makeNSView` で行う。coordinator は view と同じ寿命で、`updateNSView` で中の `representable` を新しいものにする
  - `updateNSView` は何度も呼ばれる。部品の今の値と比べ、変わった所だけを設定する（入力欄の `MultilineFieldSync` はこの作法の実装）
- 入力中のフォーカスと変換、ドラッグでの並べ替え、開閉は、4 つの資料に無い。このアプリの不具合から決め、「使わない書き方」に置く

## 部品

`App/Sources/Design/` にある。

### 余白・角丸・幅

- `Space`: 余白の役割
  - `inline`: アイコンと文字、チップどうし
  - `row`: 行の中、詰めた行どうし、列の中のカードどうし
  - `block`: 見出しと中身、塊どうし、ボードの列どうし
  - `section`: 節どうし
  - `card`: カードの内側
  - ページの左右は環境値の `pageInset`（Mac 20、iPhone と iPad は compact 16、regular 20）
- `Radius`: 角丸。チップは Capsule
  - `chip`（4）: 行内のコード
  - `control`（6）
  - `box`（8）: チャットのコードの塊・開いたツールの行
  - `card`（10）: カード・吹き出し
  - `composer`（12）: チャットの入力欄
- `ReadableWidth`: 読む画面の最大幅
  - `text`（760）: 文書・PR の本文
  - `chat`（768）: チャットの会話・検索の欄・入力欄。Claude Desktop の既定と同じ。コードの塊は箱の中で折り返し、ツールの出力は箱の中で横に送る
  - `form`（640）: 設定と入力
- `.readableColumn()`: 読める幅（既定は `ReadableWidth.text`、チャットは `.chat`）の列に入れて中央に置く。チャットの会話・検索の欄・入力欄の左端を揃える
- `BoardMetrics`: ボードの列の幅と、1 列に出すカードの数
- `TaskPanelMetrics`: タスクのパネルの詳細の欄の幅（320〜440）と、セッションに要る幅（480）
  - 並べて入らなければ、Mac は上下に重ね、iPad は会話と詳細を入れ替える（`swapsWhenStacked`）。iPad は下の帯の［会話］と欄のボタンで切り替え、画面のキーボードを出している間は見出しを畳む
  - 詳細は帯の［詳細を隠す］で隠せる（この端末で覚える）
  - チャットのファイルの欄が入らない幅では、ファイルを開いている間だけ詳細を畳む（`makesRoomForFile`）
- `DocumentMetrics`: 文書の本文の最小の幅（640）
- `ChatFileMetrics`: チャットの右に並べるファイルの欄の幅（360〜620）と、隣のチャットに要る幅（420）、欄の上のファイルの一覧の高さの上限
  - 並べて入らなければシートで出す。Mac は最小 560×520、普段 760×720、上限 1,100×1,000 のシートで、中身の高さまで伸ばさない
  - iPad の狭い幅もシート、iPhone は全面
- `ListRowMetrics`: 一覧の行頭のアイコンの列の幅。種別で幅の違うアイコンでも題の左端が揃う。区切り線は本文の列に置き、本文の左端に揃える
- `WindowMetrics`・`.windowMinimum(_:)`: macOS の窓の最小の大きさ。窓の根に置く
  - 主ウィンドウ 720×480、タスク 420×480、文書 640×480
  - 設定の窓は最小 760×520、開いたとき 860×640
- `SheetMetrics`: macOS のシートの高さと、`SheetScaffold` に載せないシートの大きさ。幅は `SheetScaffold` の `width` で渡す
  - 外観の選び方の最小の高さ 480
  - 承認の確認 620×520〜720×640
  - オーケストレーターへのメッセージの高さ 300〜620
  - ショートカットの一覧の高さ 420〜720
  - コマンドパレット 640×440
  - 判断待ちの文書のモーダル 720×560〜1,200×1,100（普段 960×820）
- `.cappedWidth(_:)`: 幅を中身に合わせ、上限を超える分は省略させる。`.frame(maxWidth:)` は上限まで広がり、短い中身の後ろに空きを作る
- `.hitTarget()`: 押せる範囲を最小の大きさ（iPhone と iPad 44、Mac 24）に広げる
- `.stickyLeading()`: 横にスクロールする面の中で、見出しを左端に留める（全体のボードのマシンと案件の見出し）
- `.clipLeadingEdge()`: 左端だけで中身を切る（上・下・右は切らない）
  - macOS 26 のサイドバーは中身の上に浮くので、横に送った全体のボードの列がサイドバーの下に透けないようにする
  - 上のバーの下に回る中身は残す（`.clipped()` は上も切る）

### 文字と補足

- `TextRole`: 文字の役割。書体・色・行数・省略の仕方を決める（`.textRole(.title)`）
- `MetaLine`: 「・」で区切った補足の並び。入らなければ次の行へ送る（`FlowRow`）
- `RelativeTime`: 「3分前」。時間の経過で描き直す
- `LiveClock`: 「今」を渡して中身を描き、時間の経過で描き直す（`LiveClock { now in … }`、既定 30 秒ごと）
  - 1 つの文字列なら `RelativeTime` を使う。`LiveClock` は、複数の値を同じ「今」で組むとき（利用枠の表）と、`Text` しか受けない所（`badge`）に使う
  - snapshot test が `liveClock` を切ると、`today` で 1 回だけ描く
- `MachineName`: マシンの名前。接続先に付けた名前を `AppModel.machineName` で引き、daemon のコンピュータ名を直接出さない

### 画面の枠と帯

- `Page`: 縦にスクロールする画面。左右に `pageInset`、節どうしに `section` を取る。`maxWidth` を渡すと中央に寄せる
- `PageSection`: 節。見出しと右端の操作、中身。見出しと中身の間に `block`
- `Card`: 囲み。内側に `card`、角丸 `card`。幅は置かれた枠いっぱい
- `Chip`: 短いラベル。1 行で省略する
  - 押せるものは `ChipButton`
  - 中身を自分で組むチップ（PR の印付きのリンク）は `.chipStyle()` で形だけ揃える
- `Banner`: 全幅の帯（自分の番 `waiting`、相手待ち `pending`、エラー、知らせ）
  - 文は折り返して全文を出す。閉じるボタンと操作を持てる
  - 操作は、文と 1 行に入れば右、入らなければ文の下に置く
- `EmptyState`: 空状態。「{対象}はありません」と、あれば次の操作のボタン
- `FailureBanner`: 操作の失敗の帯。どの端末でも画面の下に出し、閉じられる
  - 出すのは、その窓で始めた操作の失敗だけ。操作は始めに `beginAction` で窓を捕まえ、後から届く失敗もその窓に出す。窓を閉じたら捨てる
  - iPhone は根の NavigationStack に付ける（`PhoneShell`）
- `WindowRoot`: 窓の根。モデルと保存先を配り、窓の印（`\.window`）を作る
  - 終了・再起動の確認のダイアログもここに置き、確認を出した窓に出す
  - 新しい窓の根にはこれを付ける
- `DeferredMount`・`MountQueue`: 重い部品を、画面が出た後の runloop で 1 回に 1 つずつ組む
  - 1 回で組むと、初めて会話を開くタスクのパネルで主スレッドが 200 ms 余り止まった
  - 使っている所: タスクのパネルの見出しのチップと帯・セッションの欄（`.first`）、会話の入力欄の帯（`.first`）、右の欄とその中身（`.later`）、全体のボードの案件の帯（`.later`。8 案件を 1 回で組むと 190 ms 止まった）
  - 組むまでの 1〜数回は、置き場が大きさ 0 で空に見える。入力欄のフォーカスは帯が出たときに当てる
  - 組む前の部品の位置へ送るときは、`MountQueue.afterQueued` で組み終えた後にもう一度送る（全体のボードのタスクを開いたときの案件への送り）
  - snapshot test は環境値 `defersMount` を切り、1 回で組んだ形を撮る

### 入力

- `SheetScaffold`: 入力のシート
  - Mac は上に見出し、下の帯にエラーとボタン
  - iPhone と iPad は上のバーの左に「キャンセル」、右に確定のボタン
  - iPhone は題をバーの下に大きく出す（バーの中では長い確定のボタンに挟まれて切れる）
- `LabeledTextField`・`LabeledContentField`: ラベル付きの 1 行の欄。iOS の Form は TextField のラベルを出さないので、左にラベルを置く
- `MultilineTextField`: 複数行の入力欄（チャットと会話の入力欄・題とメモのその場の編集・コメント・質問の自由記述・設定の欄）
  - Mac は NSTextView、iPhone と iPad は UITextView（どちらも TextKit 2）で、長い文でも打鍵ごとに全文を組み直さない
  - 行の数の範囲で文に合わせて伸び、上を超えたら中でスクロールする
  - Mac のキーは ↩ が `submit`、⇧↩ と ⌥↩ が改行（`newlineOnShiftReturn: false` なら ⇧↩ も ↩ と同じ）
  - iPhone と iPad の ↩ は、縦に伸びる TextField と同じく改行で、`submit` を呼ばない
  - 枠の形は `style`（`roundedBorder` は TextField と同じ角丸の枠）、字の大きさは `font`（Mac の本文は control size に、iPhone と iPad は文字の大きさの設定に合わせる）
  - iPhone と iPad で自動の大文字と修正を切るのは `literal`（`.textInputAutocapitalization` は UITextView に届かない）
- `LabeledTextEditor`: ラベル付きの複数行の欄（起動プロンプト）。iOS はラベルを欄の上に置く。Mac はラベルの右の残りの幅を全部使う（`LabeledContent` は中身を理想の幅で置くので使わない）
- `StackedField`: ラベルを上に置き、欄を行の幅いっぱい・左寄せで出す（起票の題・リンク・備考、作業ディレクトリ）
  - Mac の grouped Form でラベルの右に置くと文が右に寄り、末尾の空白が見えず欄の範囲も分からなかった
  - 文を書く欄はこれにし、選ぶもの（案件・列・横並び）はラベルを左に置く
- `DueDateField`: 期日の選択。「なし・今日・明日・日付を指定」の横並びと、指定のときだけ日付（Mac は押すとカレンダーを出すボタン、iOS は compact の DatePicker）。「今日」は環境値 `today`
- `LabeledSegmentedPicker`: ラベル付きの横並びの選択。iOS の Form は segmented の Picker のラベルを出さないので、ラベルを上に置く
  - iOS で横並びに入り切らない幅ではメニューに替わる（札は一番長い札の幅に揃うので、1 つ長いと全体が入らない）
- `MachinePicker`: マシンの選択。1 台なら名前だけ、2〜5 台は `LabeledSegmentedPicker`、6 台からメニュー
- `LaunchChoiceFields`: 起動のエージェント・モデル・effort（起票・起動・定期起動・案件の起動の既定・オーケストレーター）
  - エージェント・モデル・effort は横並びで、Claude Code と Codex で同じ形
  - モデルはマシンの一覧（Claude Code は `GET /v1/claude`、Codex は `GET /v1/codex` の隠さないもの）の系統ごとの最新を横並びにし、残りは［ほかのモデル］のメニューに置く（`ModelFamilies`。系統は Claude Code が `claude-<系統>-`、Codex が名前の末尾の `-astra` など）。［ほかのモデル］から選んだものと、一覧に無い古い名前は横並びの終わりに足して印を付ける
  - 「デフォルトのモデル」は置かない。既定は案件の起動の既定で、無ければ taskboard の既定（`LaunchChoice.standard(for:)`。Claude Code は系統の最新の Opus / high、Codex は gpt-6.3-astra / high）。名前の無い保存済みの値は taskboard の既定で埋める。それでも名前の無い Codex の値は codex の既定（`isDefault`）と既定の effort に印を付ける
  - effort はモデルが受ける段階だけを出し、段階の無いモデルでは出さない
  - Codex のモデルの一覧が読めないマシンでは、モデルと effort を出さずに codex の既定に任せる
  - 形に合わない引数は「カスタムの引数」として引数を出し、選び直すまで変えない
  - 会話の下の帯の［モデル］の札から開く欄は縦の一覧のまま（主なモデル、その下に［ほかのモデル］）

### 判断を待つもの

- `DecisionCard`: 許可と拒否の 2 択のカード（権限の確認・計画の承認）
  - 題・中身・2 つのボタンと、あれば［常に許可］のメニュー（候補ごとに「何を許可するか（どこに残すか）」を書く）
  - 答えられない間は理由の文を出してボタンを止める
- `.attentionCard()`: 人の答えを待つものの囲み（問い・権限の確認・計画の承認・聞き取りの欄）。橙の地と枠
- `.pillStyle(selected:)`: セッションや会話を切り替える札の形。選んだものは accent の地と枠

### チャット

- `ChatPalette`: チャットの部品（発言・ツールの行・コード・入力欄）だけに使う色
  - Claude Desktop の Code の画面の黄みのある灰色 1 系統（地 2 段・文字 3 段・墨の濃さ 3 段）と、状態の色。ライトとダークで値を持つ
  - 窓の枠・サイドバー・ボード・注意のカード（`attentionCard`。承認のシートや文書の画面と共有）はシステムの色のまま
- `ChatMetrics`: チャットの寸法
  - 吹き出しの内側 12×8 と、幅の上限 min(85%, 472)
  - アシスタントの本文の字下げ 4
  - コードの塊の内側と最小の幅 318
  - 開いたツールの行の内側 10×8
  - 発言の操作の帯の高さ 24
  - 入力欄の最小の高さ 44
  - 貼った画像の見本
- `ChatFonts`: チャットの文字。設定の pt（Mac の既定 14、iPhone・iPad 16）を基準にする
  - 行の高さは 1.43 倍
  - コードは 2pt 小さく、1.42 倍
  - 行どうしの間は行の高さの 0.5 倍、発言の切れ目は 0.75 倍
- `ChatBubbleView`: 人の発言の吹き出し。右に寄せ、幅は中身に合わせる
- `ChatCodeBox`・`ChatIconButton`・`ChatCopyButton`: チャットのコードの塊（中身の幅、1pt の枠、右上の［実行］［コピー］）と、チャットの小さなアイコンのボタン
- `ChatOutlineCard`: 開いたツールの行・差し込まれた文・実行の出力の中身。1pt の枠と区切り線で行を分ける
- `ChatRowHeader`・`ChatRowChevron`・`.chatRowIndented(fonts:)`: チャットの畳める行（ツール・サブエージェント・差し込まれた文）の見出しと開閉の印と字下げ
  - 見出しは補足の色で、ホバーで本文の色。開閉の印は開くと 90° 回る
  - 開いた中身・ファイルの札・入れ子の行は、開閉の印の幅の後ろ、状態の印の左端に揃い、文字の大きさを変えても揃ったまま
  - Mac の会話の一覧は `ChatChevron`（同じ枠と字下げ）。押すと行を組み直すので、押した見出しの印だけ前の向きから回す
- `MarkdownMetrics`: Markdown の本文の中の間隔（ブロック・リスト・引用・コードの塊・表）と角丸。`Space` とは別の値で持つ
  - チャットの表は線を引かず、セルごとに地を敷く（見出しのセルは `ChatPalette.fillStrong`、中身は `fill`。セルの間 2・内側 6・角丸 3）
  - 行内のコードの地は角丸 4 で、字から左右 2・上下 1 はみ出す。SwiftUI は `TextRenderer`、Mac の会話の一覧は `ChatLayoutManager` で描く（`backgroundColor` の地は角が無く、行の高さいっぱいになる）
  - 会話の一覧の行（Mac と iPhone・iPad で共通の `ChatPlatform`）の表と行内のコードも同じ値
- `DiffPalette`: diff の色。足した行・消した行の印（+・−）と地にだけ使う（チャットの札の `+n −m`、ファイルの欄）
- `DiffCode`: 言語が diff・patch のコードの塊の行の種類
  - 足した行と消した行に `DiffPalette` の地（文の幅いっぱい）と行の頭の + − の色、hunk と見出しの行に薄い色を付ける（ファイルの欄の `ChatDiffLine` と同じ色）
  - SwiftUI は `TextRenderer`、Mac の会話の一覧は `ChatLayoutManager`、文書の HTML は行を `tb-diff-*` の span で包んで描く

## 使わない書き方

どれも実際に起きた不具合から決めた。各項目の子に、起きたことと代わりの書き方を置く。

### 配置と大きさ

- 長さの変わる文字に、横の `fixedSize()` を付けない
  - 待ち理由の行がパネルを押し広げ、右端のボタンが押せなくなった
- 長さの変わる文字に、`frame(maxWidth:)` と `layoutPriority` で上限を付けない
  - 枠が上限まで広がり、指示バーの送り先の後ろに空きができて、入力欄の文字が「オーケス…」で切れた
  - `.cappedWidth(_:)` にする
- 向きの違う lazy な stack を入れ子にしない（縦の Lazy の中に横の Lazy、その中に縦の Lazy）
  - 内側が作った分しか高さを測らず、帯の高さが実際より低くなった
- `scrollClipDisabled()` を使わない
  - 枠の外に描いたカードが見えるのに押せなかった
- 中身で決まる高さを `frame(height:)` で固定しない
  - シートの中に余計なスクロールが出た。エラーが下に隠れた
- 中身の幅を固定しない（一覧 340、欄 340 など）
  - 狭い画面ではみ出し、広い画面で余った
- `GeometryReader` で測った寸法で親の大きさを決めない
  - 測る、描く、測り直すの繰り返しで崩れる
- 中身の形を選ぶ帯の幅を、その帯に付けた `onGeometryChange` で測らない
  - 中身が入らないと帯が中身に押されて広がり、測った幅も広がるので、入ると判定し続ける
  - 広がった帯は親の stack ごと画面より広げ、iPhone の会話の画面で一覧・入力欄・下の帯の左右が切れた（上の帯に差分の数が出る会話）
  - 帯を `FillWidth` に入れ、その幅を測る
- スクロールの面の横の余白を `contentMargins` で取らない
  - ウィンドウの外で描く snapshot で、初めの位置の余白が隠れた（チャットの会話、ボード）
  - 横は中身の `padding` にする（縦は `contentMargins` でよい）
- 狭い欄の中に `EmptyState` を置かない
  - 欄に対して大きすぎた（タスクの詳細の欄の PR の失敗）
  - 欄の中の失敗は `Banner`、空は 1 行の文にする
- 全文を折り返す文（`Banner`）を持つ面を、最小の高さを止めずに NavigationSplitView の列に置かない
  - 幅 0 で測られた文が 1 字ずつ折り返し、列の最小の高さが 1,800pt 近くになって、窓が画面より高く伸びた（#200 を「大きく表示」で開いたとき）
  - 面の根で `frame(minHeight: 0)` にする（`TaskPanel`）
- アイコンの幅から手で計算した字下げ（`lg + 28`）にしない
  - 文字の大きさを変えるとずれた
  - `Grid` か `alignmentGuide` で揃える
- サイドバーのシステムの行に、自前の見出しを混ぜない
  - 内側の余白が違い、右端が揃わなかった
- 接続や購読を持つ子（端末・チャット）を、測った幅で `if sideBySide { HStack } else { VStack }` と分けて置かない
  - 幅が分かる前の 1 回目は 0 で描かれ、分かった後に枝が替わって子が作り直された
  - 新しい子の onAppear が古い子の onDisappear より先に来るので、端末は接続が 2 本になり、操作権の取得と返却が 1 往復余計に走った（タスクのパネル）
  - 同じ子のまま配置だけ替える（セッションの欄と右の欄は `SessionSplit`）

### 重さ

- サイドバーの行のように描き直しの多い view の入力に、マシンの状態（`MachineState`）を丸ごと渡さない
  - SwiftUI は描き直しのたびに前の入力と比べるので、会話の辞書（700 余り）を行ごとに比べていた。daemon の起き直しで会話の知らせが続いた間、主スレッドの 15% ほどをこの比較が占めた（2026-12-15 の hang の記録）
  - 行が読む値（マシンの ID・接続しているか・対応待ちの数）を渡す（`MachineHeaderLabel`・`BoardRowLabel`・`MachineUsageBars`）
  - 行ごとに会話の札の一覧だけが要る所（札・未読・裏のタスク）は `taskConversations(for:)` を引く。`taskSessions(for:)` は開く会話・再開の候補・終了した会話も並べ替えて数え、サイドバーの描き直しでタスクごとに 2〜3 回走っていた
- 中身の多い面を、選び直したときに `.id` で作り直して位置を戻さない
  - 中身を全部組み直すので、全体のボードでサイドバーの案件を選び直すたびに主スレッドが 90 ms ほど使った（作り直さなければ 26 ms）
  - 位置は `ScrollPosition` で戻す（`OverviewBoardPosition`）
- タスクのパネルを `.id(タスク)` で作り直さない
  - タスクを替えるたびに中の部品を全部作り直し、切り替えが 40 ms ほど遅れた
  - パネルは使い回し、そのタスクの間だけ持つ値は `TaskState` で持つ（`@State` のままだと、前のタスクの下書きや選択が残る）
- `ContentUnavailableView` を使わない
  - 1 つ出すのに 100 ms 近くかかり、タスクを開く時間の半分を占めた（セッションの欄の「ターミナルを表示できません」）
  - 同じ見た目を `EmptyState` で組む
- よく開く画面に segmented の `Picker` を置かない（Mac）
  - NSSegmentedControl を作って測るのが重く、タスクのパネルを開く主スレッドの時間の 4 割（約 32 ms）を占めた（上の帯の開き方）
  - 文字の札は `ChipButton`、アイコンだけなら塗りのアイコンと accent の色で選んだものを示すボタンにする
  - 設定・フォームのシートのように、たまにしか開かない所は segmented のままでよい
- ボタンを含む部品を、`ViewThatFits` で 2 つの形に並べない
  - 両方の形を作って測るので、帯 1 本で 15 ms ほどかかり、ボタンも 2 つずつ作られた
  - 窓のどこかの大きさが変わるたび（入力欄に 1 字打つたび）に測り直し、会話の上の帯では 1 打鍵に 20 ms ほどかかった
  - 子を 1 組だけ持つ `Layout` で置き方を決める（`BannerLayout`）
  - ポップオーバーを持つボタンのように 2 組置けないものは、ラベルだけの見えない写しの幅と、置く所の幅を測って、1 つの形だけを置く（`ConversationTopBar`）
- 中身の重い欄どうしを、`AnyLayout(HStackLayout / VStackLayout)` や HStack・VStack で並べない
  - stack は子の伸び方を調べるために、子を幅 0 や無限の提案で何度も測る。子の中も stack が重なっているので、測る回数が段の数だけ掛け算で増える
  - 長い会話を中央に開いていると、入力欄と文の測り直しで主スレッドが 1.6〜5.5 秒止まり、20 秒を超えたこともあった
  - 2 つ並べた会話を HStack で置いていたときは、並べたまま長い会話をスクロールする間に、揃えを問うたびに両方の欄の中身を辿り、100 ms を超える止まりが 5〜20 回出た
  - 枠の大きさから欄の場所を決め、中身には決めた大きさを 1 回だけ渡す `Layout` で置く（`SessionSplit`。タスク画面で 2 つ並べる欄は `EvenSplit`）
- 中身の高さが後から変わる札を `LazyVGrid` に並べない
  - 見張り盤で広げた札が、メッセージを読み込んで伸びた後も行の高さを測り直さず、下の節に重なった
  - 並ぶ数が限られる格子は、行ごとの HStack を VStack に積み、列の幅は面の幅から決める（`ConversationBoardSurface.grid`）
- 打鍵ごとに `AppDefaults.store` へ書かない
  - 同じ保存先を `@AppStorage` で読む画面が、どの鍵が書かれても描き直される（会話の画面と一覧が 1 打鍵ごとに走った）
  - 打つのが止まってからと、アプリが終わる・裏に回るときにまとめて書く（`ChatDraftTexts`）
- 生成中の本文を、差分が届くたびに初めから塊に分けない
  - 返答の全体を 1 字ずつ数え直し、書き終えた塊の文字列も作り直していた（-O で 20,000 字に 0.45 ms、60,000 字に 1.3 ms ほど。差分ごとに長さに比例して増える）
  - 行に発言か block の id を渡し、`ChatMarkdownChunks` が前の区切りの続きから数え、変わらない塊は前の文字列を使い回す
- スクロールの位置の変化（`onScrollGeometryChange` など）を受けて、同じスクロールの位置を書き戻さない（下端へ `scrollTo` し直さない）
  - 書き戻した位置がまた変化として届き、往復が止まらなかった
  - iPhone の会話の画面で、キーボードを出した後は下端の判定がずれて常に「下端でない」となり、位置の変化のたびに `scrollTo` を呼び続けて主スレッドが止まった
  - 下端へ送る口は 1 つ（`requestBottom`）にし、同じ runloop の要求は 1 回にまとめ、続けて呼ばれたら追従を外す

### 入力欄

- 長い文を貼る欄に、縦に伸びる `TextField(axis: .vertical)` を使わない
  - 大きさを聞かれるたびに全文を組み直し（Mac は NSTextFieldCell の `cellSizeForBounds`）、1 回の配置で何度も聞かれる
  - Mac は改行を含む 4,000 字を貼ると打鍵 1 回に 5 秒を超え、アプリが固まった（チャットと会話の入力欄）。iPhone も設定の列の起動プロンプトの 20,000 字で打鍵 1 回に 969 ms かかった
  - `MultilineTextField`（Mac は NSTextView、iPhone と iPad は UITextView）にする。高さは置かれた幅で組んだものを返す（提案の幅ごとに組み直すと同じことになる）
  - 題・メモ・コメント・質問の自由記述・設定の欄など、ほかの複数行の欄も同じ
- AppKit の文（NSTextView の `string` など）を、そのまま SwiftUI の状態・Binding に入れない
  - NSString のままの文で、`==` が Swift の文の千倍ほど遅い。SwiftUI は打鍵のたびに View の入力の Binding を比べるので、長い文を値に持つ Binding が多い画面ほど重くなる（設定の列の表の 20,000 字で、打鍵 1 回に 250 ms）
  - `makeContiguousUTF8()` で Swift の置き場に移してから渡す（`MultilineTextView`）
- 入力欄の文とカーソルを、一覧を含む画面の `@State` に持たない
  - 1 打鍵・カーソルの 1 移動ごとに、画面の全体と一覧の body が走る
  - 入力欄の周りだけの view（`ConversationComposerArea`）に持ち、書きかけは `AppModel.chatDrafts`（観測しない）に書き戻す
- 入力欄の部品（NSTextView・UITextView）の `updateNSView`・`updateUIView` で、Binding の文が部品の文と違えば入れ直す、という書き方をしない
  - Binding は書いた文をすぐには返さないことがある（打鍵の直後の描き直し、`Binding(get:set:)` で別の置き場に写す欄、`.constant`）。古い文を入れ直すと打った字が消え、カーソルが末尾に飛んだ（文書のコメント欄）
  - 文は部品が持ち、届いた文を入れるのは外で本当に変わったときだけにする。判定は `MultilineFieldSync` に置き、入れ直すときもカーソルの位置を残す
  - 同期の修正は画面ごとにせず `MultilineTextView` に入れる
- 文書の web view の欄（スレッド・質問・送る文面）を、Swift から更新が届くたびに全部再作成しない
  - 打っている欄も再作成され、フォーカスと日本語の変換が切れた（文書のコメント欄。中身が同じ更新も、ハイライトを送るたびと総括の下書きを保存するたびに届いていた）
  - 描き直しは `__tbLive.apply` に渡す。打っている間とボタンを押している間は待たせ、欄を離れてから描き直す（`DocumentForms.liveInputScript`）
- `ScrollView` の中に、自分でも送る WKWebView を置かない
  - 会話の頭の自由の部品（HTML）が、web view の高さの上限（640）を超えた分を中で送り、外の ScrollView と 2 段になった。ホイールを当てた位置でどちらが動くかが変わり、上が切れたまま戻せなかった
  - 高さは中身に合わせ、送るのは外の ScrollView だけにする（`DocumentWebController` の `fitsContent`。Mac はホイールを外へ渡し、iPhone・iPad は web view の送りを止める。高さは幅が変わるたびに頁が測って送る `PanelHTMLPage.heightScript`）
- Form の下書きを 1 つの `@State` に持ち、各行に `$draft.…` を渡さない
  - `@State` から作った Binding を持つ view は、下書きのどこが変わっても親を通らずに描き直され、`EquatableView` でも止まらない
  - 設定の案件の画面では、起動プロンプトを 1 字打つたびに列の表と全部の欄が組み直され、iPad で入れた直後に 100 ms を超えた（起票のシートも同じで、起動先の区分とメモの欄が組み直されていた）
  - 行には `Binding(get:set:)` で渡し、行は `Redraw` で包む。区分（Section）は view を Equatable にして見せる値を比べる（`Redraw` で区分を包むと、Form が 1 行として扱い、見出しと注記が枠の中に入る）
  - 区分の比べには、その区分が見せる値だけを入れる。列の表の比べに列の起動プロンプトを入れると、1 字打つたびに表が組み直される（`ColumnSection.Key`、`LaunchTargetSection`）
  - 打つたびに同じ値を書き直さない。起動プロンプトの `promptEdited` を毎回書くと、下書きがもう 1 回変わってシートごと組み直された
  - 打つたびに書く model の値は観測しない（`AppModel.settingsBoardDrafts`。観測すると画面ごと 2 回目の組み直しになった）

### Mac の会話の一覧と AppKit の描画

- Mac の会話の一覧を `ScrollView` + `LazyVStack` で組まない
  - 行を作るたびに全行の見積もりを並べ直し、窓のレイアウト・当たり判定・ホバーが作った行の数に比例して重くなった
  - 窓の外の snapshot では上下の余白が隠れ、下端まで届かず、低い欄では行が描かれなかった
  - 自前の一覧 `ChatList` に置く
- Mac の会話の一覧の行を、行ごとの NSHostingView に SwiftUI で組まない
  - 端まで送る間の主スレッドの大半が、行の NSHostingView の測り（`intrinsicContentSize`）とレイアウトだった。マウスの移動と行の描き直しのたびに、AppKit が全部の行の当たり判定と tracking area をなめ直した
  - 行の中身を AppKit の部品で組む（`ChatRowFactory`）。ホバーは一覧の 1 つの tracking area で受けて配る（`ChatHoverable`）
- 会話の一覧の行の文ごとに NSTextView を作らない
  - NSTextView は編集しない形にするとき（`isEditable` の setter）と文を入れるときに、フォーカスのある入力欄の入力メソッドと同期を取る（`NSTextInputContext currentInputContext_withFirstResponderSync:`）
  - 日本語入力の入力欄にフォーカスがあると、IMK の答えを待つ入れ子のループに入り、その中で SwiftUI の更新が回って、表の升目ごとに作る行でアプリが固まった（本番 45ff6d8）
  - 文は `ChatTextView`（TextKit 1 で並べて自分で描く）にし、選択は一覧（`ChatListView`）が持って文と行をまたいで選ぶ。表の升目も升目ごとに一覧の選択に入る（`ChatSelectableText`）
  - 選ぶための NSTextView は、一覧の外の文と升目に、押したときとメニューを出すときだけ付ける
- 会話の一覧の表の升目ごとに view を作らない
  - 50 行×6 列の表で view が 600 枚になり、組むたびに作る・layer を付ける・制約の仕組みが枠を見張る・外すのが view の数だけ掛かった（主スレッドで 1 つの表に約 85 ms）
  - 升目は並べ方（`ChatTextLayout`）だけを持ち、表の格子（`ChatTableGridView`）が 1 枚に描く。選ぶための NSTextView は押した升目にだけ付け、読み上げは升目ごとの要素で出す
- 1 枚の NSTextView（TextKit 2）に会話の全部を流さない
  - 1,500 件の試作で、全体の高さの見積もりが下端と上端で半分以下に外れ（送る間に 219 回変わった）、1 回の最大が 48 ms だった。吹き出し・コードの箱・ホバーの帯を、添付と断片の描画で組むことにもなる
  - 行ごとの AppKit の部品は最大 15 ms
- AppKit の部品の地・枠・角丸を layer（`backgroundColor`・`cornerRadius`・`borderColor`）に持たせない。`alphaValue` で薄くしない
  - snapshot の `cacheDisplay` に写らない
  - `draw(_:)` で描き（`ChatDrawing`）、薄くするのは色の濃さにする
- 色を `withAlphaComponent` で薄くしない
  - 濃さを掛けずに置き換えるので、もとから薄い色（`secondaryLabelColor`）が濃くなった（札の地と印）
  - 掛ける `NSColor.fading` を使う。印を色で塗るのも `sourceAtop` でなく `sourceIn` にする（`sourceAtop` では半透明の色の下に黒い画像が残る）
- TextKit 1 の `usedRect(for:)` で中身の幅を測らない
  - 入れ物の幅を変えた後は、入れ物の幅いっぱいを返した（吹き出しとコードの箱が縮まなかった）
  - 行ごとの used rect の幅で測る（`ChatTextView.idealWidth`）
- 観察の知らせ（`withObservationTracking` の `onChange`）で、`Task` に組み直しを積まない
  - 主 actor の今の仕事が終わるまで走らず、テストの同期の処理の中では最後まで来なかった
  - `RunLoop.main.perform` に積む（`ChatRowHost`）

### ナビゲーションとキー

- 並べ替えられる一覧（`List` の `onMove`、NSOutlineView のドラッグ）の行を、行の中のボタンで開かない
  - ボタンが押下を取り、一覧がドラッグを始められなかった（Mac のサイドバーのピン留め。押すと色が変わるだけで行が持ち上がらない）。行をボタンにすると NSOutlineView が受ける押下が 0 になることを `check-sidebar.sh` で確認した
  - 行は選択で開く（`SidebarOutlineView`・`SidebarCollection`）
- iPhone の上のバーの principal に、`fixedSize()` の横並びの選択を置かない
  - 戻ると追加のボタンの下に潜った（ボードの絞り込み）
  - 上のバーにはメニューで置く
- `NavigationStack(path:)` の画面に、path と型の違う値の `NavigationLink(value:)` や `navigationDestination(item:)` を混ぜない
  - タスクの画面のセッションの行が押せなかった。開いているタスクを別のタスクに替えると、閉じた知らせで選択が消えてボードに戻った
  - 積む画面は 1 つの型（`PhoneRoute`）にして path に載せる
- 修飾キーなしのキーボードショートカット（1〜4、y、n）を置かない
  - 入力待ちが解けた後に、動いているセッションへ文字が入った
- ↩ で欄を移る・行を足すシートと、確定でセッションを起動するシートの確定のボタンに、`keyboardShortcut(.defaultAction)` を付けない
  - 1 行の欄で ↩ を押すと確定した（起票のリンクの欄で、起票してセッションまで起動していた）
  - 確定は ⌘↩（`.commandReturn`）にする。名前やコードを入れて追加するだけのシートは、↩ で確定してよい

## 幅と並べ方

- 列を揃えるのは `Grid`。並べて入らなければ次の行へ送るのは `FlowRow`
- 形は size class で決め、機種（`AppModel.isPhone`）は「できること」だけに使う
  - size class で決める形: 設定を押して開くか並べるか、一覧と中身、シートか popover か、余白
  - 機種で決めること: iPhone の殻（`PhoneShell`）、タスクの開き方を選べるか、ショートカットの区分、端末の登録の platform
  - 狭い iPad は形が iPhone と同じになり、殻はサイドバーのまま
- 幅で形を変えるのは、size class と、子を 1 組だけ持つ `Layout`（`BannerLayout`）
  - `ViewThatFits` は中身の軽いもの（文字だけ）に限る
  - 枠の大きさに合わせるのは `containerRelativeFrame`
  - 測った幅で縦横を替えるときは、同じ子の配置だけ替える（セッションの欄と右の欄は `SessionSplit`）
- スクロールの面の縦の余白は `contentMargins`、横の余白は中身の `padding`
- 独自の並べ方は `Layout`（ボードの列など）

## 選択の形

選ぶ数と頻度で決める。

- 2〜5 個から毎回か頻繁に選ぶものは横並び（`segmented` か `ChipButton`）。Mac でよく開く画面（タスクのパネル）は segmented にしない
- マシンは、案件の追加・定期起動のフォーム・オーケストレーターへの指示のどれも `MachinePicker`（1 台なら名前だけ、2〜5 台は横並び、6 台からメニュー）
- 数が変わるもの、6 個以上のもの、まれにしか変えないものはメニュー
- 数百あるものは検索できる一覧
- 自由入力は候補を付けた欄（作業ディレクトリは `WorkdirField`。ブックマークと最近使ったものを候補に出す）

## 端末ごとの作法

- Mac
  - 設定は ⌘, の設定ウィンドウ
  - シートのボタンは右下に「キャンセル」と確定
  - 読むだけのシート（会話の差分の画面・ファイルの欄・送った画像）は、親の窓を押しても閉じる（`dismissOnOutsideClick`。macOS のシートは外を押しても閉じない）。入力のシートには付けない（押し間違いで下書きが消える）
  - メニューは標準の構成（ファイル、編集、表示、ウィンドウ、ヘルプ）。ショートカットの一覧は［ヘルプ］
  - 切り替えの項目のチェックは、メニューを開くたびに `MenuCheckmarks` が付ける（Commands は描き直されない）
  - キーの表記は ⌃⌥⇧⌘ の順
- iPhone と iPad
  - シートは上のバーの左に「キャンセル」、右に確定
  - 押せる範囲は 44pt 以上
  - iPhone は 1 画面 1 列で、詳細は縦に並べる

## 確かめ方

- 画面のコードを変える前に `scripts/ui/check-changed.sh --plan` を回し、出た節をこの文書で読む。変更の範囲と、読む節・回す確認の手順の対応は `scripts/ui/checks.json` に置く
- `scripts/build-mac.sh` は、ビルドの前に `scripts/lint-ui.sh` で「使わない書き方」の一部（状態で同一性を変える `.id`）を調べ、ビルドの後に `scripts/ui/check-changed.sh` で、最後にインストールした版からの変更に対応する確認の手順を回す。どちらかが通らなければアプリを入れ替えない
  - 回した手順が撮った画像の一覧は `.build/ui/changed-shots.txt` に出る。一覧の画像を開いて見てから完了にする
  - 入れ替えた版に不具合があれば `scripts/rollback-mac.sh app` で前の版に戻す（[development.md](development.md)「ビルド」）
- 新しい画面や操作を作ったら、その確認の手順を `scripts/ui/` に追加し、`checks.json` に範囲を載せる
- 確認の手順が使うアプリの debug の口と一時の daemon の口は、既定の番号が使われていれば空いている番号にする（`scripts/ui/ports.sh` の `free_port`）。一時の daemon を起こす手順を追加するときも `free_port` を通す。固定の番号のままだと、並べて回した別の確認（委譲先の worktree を含む）の daemon に繋ぎ、unauthorized で落ちる
- 実ウィンドウは `scripts/ui/` のスクリプトで撮り、クリックとスクロールを送って確かめる。どれもアプリを fixtures（既定は `stress`）で別に起動するので、本物の daemon とセッションには触れない。先に `scripts/build-mac.sh` でビルドしておく
  - `scripts/ui/check-board.sh [幅] [高さ]`: 全体のボードの見えているカードを 1 枚ずつ本当にクリックし、押したカードのタスクが開くかを `/state` で確かめる。開かないカードと、別のタスクが開いたカードを出して失敗する
  - `scripts/ui/check-panel.sh [番号] [文書の id]`: タスクのパネルを開き方 4 種（並べて表示・大きく表示・中央に表示・別ウインドウ）と幅 3 種で撮り、文書の画面も撮る。タスクを開いて窓の高さが変わったときと、「閉じる」が窓の外に出ていれば失敗する。窓に枠を自動保存する名前が付いているときと、手順の前後でユーザーのアプリの窓の枠とサイドバーの分割の位置の保存値（`NSWindow Frame`・`NSSplitView Subview Frames` の鍵）が変わったときも失敗する（`AppDefaults.useScratch`）。崩れは画像を見て確かめる
  - `scripts/ui/check-doc-threads.sh`: 一時の daemon に架空の文書とコメントを載せ、本文の中のスレッドの置き場、選んだ所の下の入力欄、Esc、下書きの追加、返信、レビューの送信を通して各段を撮る（`SCHEME`・`WIDTH` で外観と幅を変える）
  - `scripts/ui/check-judgment.sh`: fixtures の demo で、見張り盤の対応待ちに判断待ちの文書の札が会話の札と混ざって出るか、バッジの数に文書の札を足さないか、押すとタスクを開かずにモーダルが開くか、［次の文書］で位置が変わるか、［タスクで開く］でタスクの画面へ移るかを確かめ、一時の daemon に載せた文書で、モーダルの本文の欄で答えても文書を出したままにするか、次へ移ると答えた文書が抜けるか、最後に「判断待ちの文書はありません」になるかを確かめて撮る。後ろで作ったシートの WKWebView は窓の撮影に写らない（別ウィンドウの文書でも同じ）ので、本文は `/doc/screenshot` で撮る
  - `scripts/ui/check-doc-forms.sh`: 一時の daemon に架空の計画書を載せ、本文の中の質問の欄（選択肢・自由記述・回答の送信・会話で説明を求める）と送る文面の欄（承認・理由を選んで閉じる・会話に伝えずに閉じる）、帯の［質問を閉じる］のメニューを通し、回答と承認と閉じた結果が daemon に届いたか、閉じた理由と説明の求めが会話への知らせになったか（伝えずに閉じたらならないか）を API で確かめて各段を撮る
  - `scripts/ui/check-conversation.sh`: fixtures の会話に発言を足し、Mac の会話の一覧が発言を置くか、下端に付いていくか、上へ送ると出る［最新のメッセージへ］で戻るか、会話が書いたマシンを書かないタスクのリンク（押すと会話のマシンのタスクが開く）と、リンクでない `#番号` は文字のまま、なぞった文の選択と右クリックのメニューの［コピー］、入力欄の位置とフォーカスを確かめて撮る
  - `scripts/ui/check-settings.sh`: 設定のウィンドウの区分を全部開いて撮り、設定の案件の画面で列の表の行の数、［折りたたむ］、起動プロンプトの欄の書き替え、保存の失敗（fixtures は書き込めない）、［キャンセル］を通す
  - `scripts/ui/check-sidebar.sh`: 架空のデータで、サイドバーの案件が全体で 1 つだけ開くか（三角で開く・別のマシンの案件を選ぶ）と、案件を開くと中の行まで送るか、タスクを開くとその案件が開いて行まで送るか、先頭の lead の組がピン留めの組より前に出て lead の行をピン留めの組に重ねないか、lead・ピン留めの組をマシンと案件の段に分けて段ごとに畳めるか、対応待ちの数を畳んだマシン・案件の行だけに出すかを、画面の上の開閉（`/outline`）で確かめて撮る
  - `scripts/ui/check-mods.sh`: 拡張機能（[app/mods.md](app/mods.md)）を、API の全部を使う mod で確かめる。約束した名前と項目が減っていないか、書き込みと出来事が届くか、失敗する mod・終わらない mod・入れ子の mod があってもアプリが動き続けるか、有効にするまで動かないか、見本が全部描けるかを見て、各段を撮る（先に `swift build` も要る）
  - `scripts/ui/check-setup.sh`: 初回の画面（[app/setup.md](app/setup.md)）を、CLI を動かさない見本（`--setup-preview`。fixtures で起動したときだけ出る）で、始める前・フックの承認待ち・失敗・完了・アップデートの段ごとに撮る
  - `scripts/ui/check-history.sh`: 架空のデータで、3 か所を開いてから ⌃⌘← ⌃⌘→ と［移動］の［戻る］［進む］で行き来し、場所と戻る・進むの件数を `/state` の `history` で確かめ、ツールバーの左上のボタンを撮る
  - `scripts/ui/check-ipad-sidebar.sh`: iPad シミュレータに架空のデータで、`check-sidebar.sh` と同じ項目（案件が全体で 1 つだけ開く・案件を開くと中の行まで送る・タスクを開くと木が追って行まで送る・行を選ぶと開く・ピン留め・lead・マシンの並べ替え）と設定の行を、一覧の上の開閉（`/outline`）で確かめて撮る。開閉の印・行の押下・ドラッグは debug の `/sidebar/disclose`・`/sidebar/select`・`/sidebar/drag`（一覧の interactive movement で並べ替えの handler を通す）で代える（`SCHEME` で外観を変える）
  - `scripts/ui/check-phone-nav.sh`: iOS シミュレータに架空のデータで、iPhone の根の切り替え・案件の節・主の会話・右から引き出す欄・移動の欄・文書と起票のシートを通して撮る（`SCHEME`・`TEXT_SIZE` で外観と文字の大きさを変える。指の長押しとなぞりと上のバーのボタンは debug の `POST /phone` で代える）
  - `scripts/ui/capture.sh <名前> [taskboard://…] [幅…]`: 幅ごとに撮る（既定 1280、1728、2560）。`List` の画面（サイドバー、一覧、設定）はこちらで見る。`APPEARANCE=dark` でダーク
  - `scripts/ui/uiprobe.swift`: 窓の番号を取る道具（`screencapture -l` に渡す）。窓の一覧を読むだけで、アクセシビリティの許可は要らない
  - カードやボタンの位置は、アプリの debug の口（`/board/card-frames`・`/elements`・`/windows`）がプロセスの中の NSView の階層から読んで返す。アクセシビリティの許可の無いプロセス（taskboard の会話）からも回せる
  - SwiftUI が描く部品は、プロセスの中からは読み上げの木でも NSView でも位置を読めない（読み上げの木は外の AX クライアントが繋いだときだけ作られる）。位置で押す・確かめる部品には `.debugFrame("名前")` の目印を付ける（`--debug-port` で起こしたときだけ置く。今はカード、パネルの「閉じる」、会話の［最新のメッセージへ］）。シートの中のボタンは `/click` では押せない（後ろにある窓の最初のクリックは窓を前に出すだけ）
  - アプリは起動の直後に、前面に出さずに開き直しの知らせ（`open -g`）を送って最初の窓を作らせる（後ろで起動したアプリは、前面に出るか開き直しの知らせを受けるまで最初の窓を作らない。2026-10-06・2026-12-14 に実測）。窓ができなければ 1 度だけ前面に出し、すぐ前面を元のアプリに返す。窓はほかの窓の後ろに置く
  - 押す・送るはアプリの debug の口（`/click`・`/cursor`）がアプリの中でイベントを作って渡すので、マウスとキーボードは動かない。ほかの作業をしながら回せる（`scripts/ui/lib.sh`）
  - `scripts/ui/perf.sh`（滑らかさの計測）だけは、隠れた窓の描画が止まるので窓を前に出す（アプリは前面に出さない）
  - 本物のデータで確かめるときは `SCENARIO=`（空）。開いたタスクの端末は操作権を取り、ほかの端末で開いている会話のシェルの大きさがアプリの枠に合わせて変わるので、シェルを開かない
  - ⌘ を押しながらのクリックと、トラックパッドの横のスクロールは、この方法では作れない。手で確かめる
- iPad と iPhone はシミュレータで撮る（iOS の snapshot test の target は持たない）
  - `TextRenderer` で描くもの（チャットの行内のコードの角丸の地）は、snapshot test と debug の `/screenshot`（どちらも `cacheDisplay`）に写らず、普通の文として描かれる。シミュレータの `simctl io` で見る
- 画面を変えたら、snapshot の PNG と実ウィンドウの画像を見てから完了にする。snapshot test の通過だけでは完了にしない
