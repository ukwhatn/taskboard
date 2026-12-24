# アプリの画面

Taskboard.app（Mac・iPad・iPhone）の画面ごとの挙動。レイアウトの決まりと部品は [ui-system.md](../ui-system.md)、出す情報の種類は [ux-principles.md](../ux-principles.md)、文言は [ui-copy.md](../ui-copy.md)。

| 文書 | 画面 |
|---|---|
| [home.md](home.md) | ホーム（見張り盤と全体のボード）、サイドバー、タスクなしの画面、オーケストレーターの画面 |
| [task.md](task.md) | タスク画面（会話の札・右側の欄・作業項目・会話が置く部品・端末）、タスクの編集と削除 |
| [conversation.md](conversation.md) | 会話の画面（一覧・発言・ツールの行・入力欄・添付・音声入力・コネクタ・設定の書き込み・ファイルの欄） |
| [documents.md](documents.md) | 文書の画面と、選んだ所へのコメント |
| [settings.md](settings.md) | 設定の窓と利用状況 |
| [mods.md](mods.md) | 拡張機能（利用者が JavaScript で画面と操作を足す仕組み。置き場・動き・API の約束） |
| [setup.md](setup.md) | 初回の画面（公開の版のアプリが daemon・フック・コネクタを入れる） |
| [phone.md](phone.md) | iPhone の画面の道筋（根の案件・右下のボタン・案件の節・右から引き出すタスクの詳細・移動の欄） |

## 画面の構成

- 画面はタスクボード（サイドバーとホーム）とタスク画面の 2 つ
- Mac のホームは、会話を札で並べる見張り盤（`ConversationBoard`。既定）と、全体のボード（`OverviewBoard`）を ⌘B で切り替え、この端末に覚える（`AppModel.homeLayout`）
- iPad のホームは全体のボードだけ。iPhone は今の案件の画面を根にする（[phone.md](phone.md)）
- 受信箱・PR の一覧・セッションの一覧・定期起動の一覧の画面は置かない
- 設定は、Mac は ⌘, の設定ウィンドウ、iPad はサイドバーの「設定」、iPhone は上のバーの左の［設定］から開くシート

## 会話の置き場と行き先

- どの会話も、タスク・オーケストレーター・タスクなしのどれかの画面で開く（Kit の `MachineState.home(of:)`）
  - 委譲先は、起こした側の置き場に入る（`AppModel.conversationScope`）
- サイドバー・パレット・メニュー・通知・URL のどれも、`Destination` 1 つで行き先を決め、その画面の札でその会話を選ぶ（`AppModel.sessionFocus`）
  - iPhone は根の上に画面を積む。会話のあるタスクはタスクの画面を挟まずに会話を積む
- URL の組み立てと読み取りは Kit の `TaskboardLink`

## リンクを押したとき

チャット・PR の本文・文書のリンクの扱い。`MarkdownView` の `openURL` と文書の `DocumentWebController` が、どちらも `LinkDestination` で振り分ける。

- `[文字](URL)` と素の http・https の URL（コードの中は除く）は、既定のブラウザで開く
- `taskboard://` はアプリの中で開く
- 会話の文のタスクのリンクは、会話が書く（MCP の instructions の「タスクの番号」で `[#12 題](taskboard://task/12)` の形を求める）。マシンを書かない `taskboard://task/12` は、会話のマシンのタスクとして開く（`TaskboardLink(url:relativeTo:)`）
  - 文の `#番号` を画面が推し量ってリンクにすることはしない。会話の `#番号` は PR・issue・監視・作業項目の番号のことも多く、番号の重なるタスクに取り違えるため
- ファイルと相対パスは開かない（会話のファイルはファイルの札から開く）
- 文書は押したリンクだけを開き、script などの遷移は開かない
