// Taskboard の拡張機能（mod）の型。API の版 1
//
// mod.js の先頭に次の 1 行を書くと、エディタが補完と検査をする（動作には要らない）:
//   /// <reference path="../_reference/taskboard-mods.d.ts" />
//
// ここにある名前・引数・値の語彙は、アプリを更新しても消えず、意味も変わらない。増えることはある。
// 例外は `$.experimental` だけで、中の名前と働きは予告なく変わるか無くなる。
// 使い方と注意は guide.md、動く見本は examples/ にある。

// ───────── 登録 ─────────

/**
 * 出来事に関数を結ぶ。条件は、値の一致・値の配列（どれか）・正規表現を並べたものか、`e => boolean`。
 * 同じ出来事に複数の mod が結ぶと、名前の順で後の mod が外側になり、`next(e)` で内側とアプリの元の表示を呼ぶ。
 */
declare function on<C extends keyof ModRenderInput>(
  event: 'ui.render',
  matcher: { component: C | C[]; id?: string | string[] } & Record<string, unknown>,
  run: ($: Mod$, e: ModRenderInput[C], next: (e?: ModRenderInput[C]) => ModNext<C>) => ModNext<C> | ModChild | void,
): void
declare function on<E extends keyof ModEvents>(event: E, matcher: ModMatcher<ModEvents[E]> | null, run: ($: Mod$, e: ModEvents[E], next: (e?: ModEvents[E]) => void) => void | Promise<void>): void
declare function on<E extends keyof ModEvents>(event: E, run: ($: Mod$, e: ModEvents[E], next: (e?: ModEvents[E]) => void) => void | Promise<void>): void

/** mod のファイルの全体で使える。hook の引数の `$` と同じもの */
declare const $: Mod$

type ModMatcher<E> = { [K in keyof E]?: E[K] | E[K][] | RegExp } | ((e: E) => boolean)
type ModNext<C extends keyof ModRenderInput> = C extends 'HomeGroup' | 'BoardColumn' | 'SidebarTask' ? ModRenderInput[C] : ModElement | null

// ───────── 描き替えの場所（ui.render） ─────────

interface ModRenderInput {
  /** 包むか置き換える。`next(e)` がアプリの元の札で、返さなければ置き換えになる */
  TaskCard: { component: 'TaskCard'; task: ModTask; board: ModBoard }
  ConversationCard: { component: 'ConversationCard'; conversation: ModConversation }

  /** 値だけを変える。`next({ ...e, title: '…' })` の形で返す。省いた値はアプリの既定のまま */
  HomeGroup: { component: 'HomeGroup'; id: 'waiting' | 'running' | 'unread' | 'idle'; title?: string; /** auto はアプリの決まり（件数で変わる） */ style?: 'cards' | 'lines' | 'auto'; hidden?: boolean }
  BoardColumn: { component: 'BoardColumn'; board: ModBoard; column: ModColumn; title?: string; color?: ModColor; icon?: ModIcon; /** この件数を超えた分を畳む */ limit?: number }
  SidebarTask: { component: 'SidebarTask'; task: ModTask; board: ModBoard; title?: string; color?: ModColor; icon?: ModIcon; /** 題の後ろの短い文 */ suffix?: string }

  /** 中身を足す。ほかの mod の分を残すには `Column(next(e), 自分の部品)` を返す */
  HomeTop: { component: 'HomeTop' }
  HomeBottom: { component: 'HomeBottom' }
  SidebarBottom: { component: 'SidebarBottom' }
  TaskTop: { component: 'TaskTop'; task: ModTask; board: ModBoard }
  /** 会話の入力欄の上。会話の高さの 3 分の 1 を超えた分は、中でスクロールする */
  ComposerTop: { component: 'ComposerTop'; conversation: ModConversation; task?: ModTask; board?: ModBoard }
  /** 窓の右下に重ねる */
  WindowOverlay: { component: 'WindowOverlay' }

  /** `$.ui.pane` で足した自分の画面。`id` は自分が付けた id。`task` は place が task のときだけ */
  Pane: { component: 'Pane'; id: string; task?: ModTask; board?: ModBoard }
}

// ───────── 出来事 ─────────

interface ModEvents {
  /** 登録したコマンドが選ばれた。`task`・`conversation` は、出した場所のもの（パレットでは開いているタスク） */
  'command.run': { mod: string; id: string; task: ModTask | null; conversation: ModConversation | null }
  'task.created': { task: ModTask }
  /** 列か案件が変わった。`toKind` が closed なら、終わった（完了か見送り）。区別は `to`（列の id）で行う */
  'task.moved': { task: ModTask; from: string; to: string; fromKind: ModColumnKind; toKind: ModColumnKind; before: ModTask }
  /** 何かが変わった（移動・文書・作業項目の変化のときも、それぞれの出来事の後に届く） */
  'task.updated': { task: ModTask; before: ModTask }
  /** `task` は消える前の値 */
  'task.removed': { task: ModTask; before: ModTask }
  /** 会話の状態が変わった。始まったときは `from` が無く、終わったときは `to` が closed */
  'conversation.changed': { conversation: ModConversation; from?: ModConversationState; to: ModConversationState | 'closed'; before?: ModConversation }
  /** 文書が載った・更新された */
  'document.published': { task: ModTask; document: ModDocument }
  /** 作業項目ができた・状態が変わった。できたときは `from` が無い */
  'work.changed': { task: ModTask; work: ModWork; from?: ModWorkState; to: ModWorkState }
}

// ───────── $ ─────────

interface Mod$ {
  readonly mod: { readonly name: string; readonly version: string }
  /** mod.json の settings に、人が設定の画面で選んだ値 */
  readonly options: Readonly<Record<string, any>>
  /** 今の状態。読むたびに最新。書き換えられない */
  readonly data: ModData
  /** 出来事・場所・部品の名前が、このアプリにあるか（後の版で増えたものを、古いアプリで避けるため） */
  supports(name: string): boolean
  /** 記録に残す。_status.json の logs で読める */
  log(...values: unknown[]): void

  readonly ui: {
    /** 画面を足す。中身は `on('ui.render', { component: 'Pane', id }, …)` で描く */
    pane(pane: {
      id: string
      title: string
      icon?: ModIcon
      /** home はホームの切り替え、side は右のパネル、task はタスク画面の右の欄、none は open で開くシート。既定は home */
      place?: 'home' | 'side' | 'task' | 'none'
      /** side の幅の初めの値 */
      width?: number
      /** 外側の余白・外側のスクロール。既定はどちらも true */
      padding?: boolean
      scroll?: boolean
    }): void
    /** 自分の画面か、アプリのホームの形を開く */
    open(id: string | 'conversations' | 'columns', options?: { as?: 'auto' | 'sheet' | 'window' }): void
    close(id: string): void
    toast(text: string): void
    /** macOS の通知 */
    notify(note: { title?: string; body?: string }): void
    /** 窓に重ねる動き。title・text・icon を渡すと、真ん中に札も出す。banner は札だけ */
    effect(kind: 'confetti' | 'emoji' | 'banner', options?: { title?: string; text?: string; icon?: ModIcon; color?: ModColor; colors?: ModColor[]; emoji?: string; count?: number; /** 0.5〜10。既定は 3 */ seconds?: number }): void
    /** macOS の音の名前（Glass・Ping・Hero・Pop など） */
    sound(name?: string): void
  }

  readonly command: {
    register(command: {
      id: string
      title: string
      icon?: ModIcon
      /** 出す場所。palette は ⌘K、toolbar は窓の上、task・conversation は右クリックのメニュー。既定は palette だけ */
      places?: ('palette' | 'toolbar' | 'task' | 'conversation')[]
      /** `ctrl+cmd+d` の形。アプリのショートカットと重なるものは避ける */
      shortcut?: string
      /** パレットで見つけるための語 */
      keywords?: string[]
    }): void
  }

  readonly app: {
    /** タスク・会話（その id でもよい）・taskboard:// は画面を移る。http・https・mailto は外で開き、人が押した操作の中だけで使える */
    open(target: ModTask | ModConversation | string): void
    /** 起票のシートを、値を入れて開く。作るのは人 */
    newTask(draft?: { board?: string; column?: string; title?: string; note?: string }): void
    /** クリップボードに書く。人が押した操作の中だけで使える */
    copy(text: string): void
  }

  /** `task` は、タスク・その id・番号のどれか。列は id かその列 */
  readonly tasks: {
    create(task: { title: string; board?: string; column?: string; note?: string; /** YYYY-MM-DD */ due?: string; links?: string[] }): void
    move(task: ModTask | string | number, column: ModColumn | string): void
    /** due に null を渡すと期日を外す */
    update(task: ModTask | string | number, changes: { title?: string; note?: string; due?: string | null }): void
    pin(task: ModTask | string | number, pinned?: boolean): void
  }
  readonly work: {
    add(task: ModTask | string | number, title: string): void
    update(task: ModTask | string | number, item: ModWork | number, changes: { title?: string; state?: ModWorkState }): void
  }

  /** mod ごとの保存場所。JSON にできる値だけ。アプリを終えても残る */
  readonly store: {
    get<T = any>(key: string, fallback?: T): T
    set(key: string, value: unknown): void
    delete(key: string): void
    keys(): string[]
  }

  readonly clock: {
    /** ミリ秒 */
    now(): number
    /** 1 秒より短くはならない。返る関数で止める */
    every(ms: number, run: () => void): () => void
    after(ms: number, run: () => void): () => void
  }

  /** 約束の外。中の名前と働きは予告なく変わるか無くなる */
  readonly experimental: {
    theme(theme: { accent?: ModColor; cardColor?: ModColor; cardRadius?: number; columnWidth?: number; tileWidth?: number; cardLimit?: number }): void
  }
}

// ───────── $.data ─────────
// id は `マシン/番号` の形の文字列で、マシンをまたいで重ならない。時刻はすべてミリ秒。会話の本文は入らない

type ModColumnKind = 'open' | 'closed'
type ModConversationState = /** 対応待ち */ 'waiting' | /** 実行中 */ 'running' | /** 未読 */ 'unread' | /** 待機 */ 'idle'
type ModWorkState = 'todo' | 'doing' | 'waiting' | 'done' | 'dropped'

interface ModData {
  readonly machines: readonly ModMachine[]
  readonly boards: readonly ModBoard[]
  readonly tasks: readonly ModTask[]
  /** 動いている会話 */
  readonly conversations: readonly ModConversation[]
  readonly pullRequests: readonly ModPullRequest[]
  /** 利用枠。新しさは 30 秒ほど遅れることがある */
  readonly usage: readonly ModUsage[]
  readonly app: ModApp
  /** id で引く。タスクは番号でも引ける（複数のマシンで重なる番号は null） */
  task(id: string | number): ModTask | null
  board(id: string): ModBoard | null
  conversation(id: string): ModConversation | null
  machine(id: string): ModMachine | null
}

interface ModMachine { readonly id: string; readonly name: string; readonly connected: boolean; /** この接続先に書き込めるか */ readonly writable: boolean }
interface ModColumn { readonly id: string; readonly label: string; /** closed は完了・見送り */ readonly kind: ModColumnKind; readonly collapsed: boolean }
interface ModBoard { readonly id: string; readonly name: string; readonly machine: string; readonly columns: readonly ModColumn[] }

interface ModTask {
  readonly id: string
  readonly number: number
  readonly title: string
  readonly note: string
  /** YYYY-MM-DD */
  readonly due?: string
  readonly machine: string
  readonly board: string
  readonly boardName: string
  /** 列の id */
  readonly column: string
  readonly columnLabel: string
  readonly columnKind: ModColumnKind
  readonly lead: boolean
  readonly pinned: boolean
  /** 会話が書いた短い状態の文 */
  readonly status?: string
  /** 札の 2 行目に出る待ち。mine は自分の番、theirs は相手待ち、info は情報だけ */
  readonly wait?: { readonly text: string; readonly tone: 'mine' | 'theirs' | 'info' }
  readonly links: readonly ModLink[]
  readonly work: readonly ModWork[]
  readonly progress?: { readonly done: number; readonly total: number }
  /** 新しい順 */
  readonly documents: readonly ModDocument[]
  /** 動いている会話の id */
  readonly conversations: readonly string[]
  /** 会話の状態のうち、いちばん手前のもの（waiting・running・unread・idle の順） */
  readonly state?: ModConversationState
  readonly createdAt: number
  readonly updatedAt: number
}

interface ModLink {
  readonly url: string
  readonly label: string
  readonly kind: 'pull_request' | 'issue' | 'jira' | 'other'
  /** PR は open・draft・merged・closed、Jira は todo・doing・done。取れていなければ無い */
  readonly state?: 'open' | 'draft' | 'merged' | 'closed' | 'todo' | 'doing' | 'done'
  /** Jira の状態の名前 */
  readonly stateLabel?: string
  readonly checks?: ModChecks
  readonly review?: ModReview
}
type ModChecks = 'passing' | 'failing' | 'running'
type ModReview = 'approved' | 'changes_requested' | 'review_required'

interface ModWork { readonly id: number; readonly title: string; readonly state: ModWorkState; readonly group: string; readonly code: string; readonly owner: string }
interface ModDocument { readonly id: number; readonly title: string; readonly updatedAt: number }

interface ModConversation {
  readonly id: string
  readonly title: string
  readonly machine: string
  /** タスクの id */
  readonly task?: string
  readonly state: ModConversationState
  readonly engine: 'claude' | 'codex' | 'other'
  readonly model?: string
  readonly effort?: string
  readonly contextPercent?: number
  /** 最後の応答の頭の 1 行 */
  readonly reply?: string
  /** 今の状態になった時刻 */
  readonly since?: number
  /** 作業フォルダ */
  readonly directory: string
}

interface ModPullRequest {
  readonly url: string
  readonly repository: string
  readonly number: number
  readonly title: string
  readonly author: string
  /** mine は自分の PR、review_requested はレビュー待ち、reviewed はレビュー済み */
  readonly role: 'mine' | 'review_requested' | 'reviewed'
  readonly draft: boolean
  readonly checks?: ModChecks
  readonly review?: ModReview
  readonly updatedAt: number
}

interface ModUsageWindow { /** 使った割合（0〜100） */ readonly percent: number; readonly resetsAt?: number }
interface ModUsage { readonly machine: string; readonly account?: string; readonly fiveHour?: ModUsageWindow; readonly sevenDay?: ModUsageWindow }

interface ModApp {
  /** 今のホーム。conversations・columns か `mod の名前/画面の id` */
  readonly home: string
  /** サイドバーで選んでいる案件の id。すべての案件なら無い */
  readonly board?: string
  /** 開いているタスクの id */
  readonly task?: string
  /** 対応待ちの数（Dock のバッジと同じ） */
  readonly waiting: number
}

// ───────── 部品 ─────────
// どれも `部品(属性?, ...子)` で呼ぶ。属性は省ける（`Text('文')`）。false・null・undefined・'' の子は飛ばす

type ModChild = ModElement | string | number | boolean | null | undefined | readonly ModChild[]
interface ModElement { readonly type: string }

/** SF Symbols の名前（`calendar`・`checkmark.circle.fill` など） */
type ModIcon = string
/**
 * primary・secondary・accent・red・orange・yellow・green・mint・teal・cyan・blue・indigo・purple・pink・brown・gray・white・black・clear・
 * fill（札の地）・separator（薄い線）か `#RRGGBB`。`red/0.3` のように濃さを付けられる
 */
type ModColor = string
/** 余白。inline（狭い）・row・block・section（広い）はアプリの余白の役割で、数でもよい */
type ModSpace = 'none' | 'inline' | 'row' | 'block' | 'section' | number
type ModInsets = ModSpace | { x?: ModSpace; y?: ModSpace; top?: ModSpace; bottom?: ModSpace; left?: ModSpace; right?: ModSpace }
type ModAlign = 'topLeft' | 'top' | 'topRight' | 'left' | 'center' | 'right' | 'bottomLeft' | 'bottom' | 'bottomRight'

/** どの部品にも付けられる属性 */
interface ModCommon {
  /** 並びが変わっても同じものとして扱う印。繰り返しの子に付ける */
  key?: string | number
  padding?: ModInsets
  /** fill は空いている分の全部 */
  width?: number | 'fill'
  height?: number | 'fill'
  minWidth?: number
  maxWidth?: number
  minHeight?: number
  maxHeight?: number
  background?: ModColor
  border?: ModColor
  borderWidth?: number
  dashed?: boolean
  radius?: number
  /** はみ出した分を切る */
  clip?: boolean
  opacity?: number
  tooltip?: string
  onPress?: () => void
  /** このタスクとしてドラッグできる */
  draggable?: ModTask | string
  /** タスクを落とされたとき */
  onDropTask?: (e: { task: ModTask }) => void
}

interface ModTextStyle {
  size?: 'caption' | 'small' | 'body' | 'headline' | 'title' | 'large' | number
  weight?: 'light' | 'regular' | 'medium' | 'semibold' | 'bold'
  color?: ModColor
  italic?: boolean
  strike?: boolean
  mono?: boolean
  /** 数字の幅をそろえる */
  digits?: boolean
  /** 行の上限。超えた分は省く */
  lines?: number
  truncate?: 'end' | 'middle'
  align?: 'left' | 'center' | 'right'
}

type ModPart<P> = { (props: P & ModCommon, ...children: ModChild[]): ModElement; (...children: ModChild[]): ModElement }

declare const Row: ModPart<{ gap?: ModSpace; align?: 'top' | 'center' | 'bottom' | 'baseline' }>
declare const Column: ModPart<{ gap?: ModSpace; align?: 'left' | 'center' | 'right' }>
/** 子を重ねる */
declare const Layer: ModPart<{ align?: ModAlign }>
/** columns は列の数、minColumn は 1 列の最小の幅（幅に合わせて列の数が変わる） */
declare const Grid: ModPart<{ columns?: number; minColumn?: number; gap?: ModSpace }>
/** 横に並べ、入らなければ折り返す */
declare const Flow: ModPart<{ gap?: ModSpace }>
declare const Scroll: ModPart<{ axis?: 'vertical' | 'horizontal' | 'both'; gap?: ModSpace; contentPadding?: ModInsets }>
declare const Box: ModPart<{ gap?: ModSpace; align?: ModAlign }>
/** 地と角丸の付いた札 */
declare const Card: ModPart<{ gap?: ModSpace; align?: ModAlign }>
declare const Spacer: ModPart<{ min?: number }>
declare const Divider: ModPart<{}>
/** markdown は 1 行の書式（太字・斜体・コード・リンク）だけ */
declare const Text: ModPart<ModTextStyle & { markdown?: boolean; selectable?: boolean }>
declare const Icon: ModPart<{ name: ModIcon; size?: number; color?: ModColor }>
/** file は mod のフォルダの中の画像。外の URL は読まない */
declare const Image: ModPart<{ file: string; fit?: 'fit' | 'fill' }>
declare const Badge: ModPart<{ icon?: ModIcon; color?: ModColor }>
declare const Button: ModPart<{ title?: string; icon?: ModIcon; style?: 'default' | 'primary' | 'plain' | 'link'; destructive?: boolean; disabled?: boolean }>
declare const Toggle: ModPart<{ title?: string; value: boolean; onChange?: (value: boolean) => void }>
/** onChange は、打つのが止まってから届く */
declare const Input: ModPart<{ value?: string; placeholder?: string; multiline?: boolean; onChange?: (text: string) => void; onSubmit?: (text: string) => void; clearOnSubmit?: boolean }>
declare const Picker: ModPart<{ title?: string; value?: string; options: (string | { value: string; label?: string })[]; style?: 'menu' | 'chips'; onChange?: (value: string) => void }>
/** 子は Button・Divider・Menu */
declare const Menu: ModPart<{ title?: string; icon?: ModIcon }>
/** value は 0〜1 */
declare const Progress: ModPart<{ value: number; color?: ModColor; thickness?: number }>
declare const Chart: ModPart<{ kind?: 'bar' | 'line'; unit?: string; series: { name: string; points: { x: string; y: number }[] }[]; target?: number; targetLabel?: string }>
/** script と外の読み込みを含まない HTML。色は CSS の変数 --tb-accent などで合わせる */
declare const Html: ModPart<{ html: string }>
/** アプリの画面を埋める。Original は、包んでいる元の表示（`next(e)` と同じ） */
declare const Native: ModPart<
  | { name: 'Original' | 'Board' | 'Conversations' }
  | { name: 'Orchestrator'; machine?: string }
  | { name: 'Conversation' | 'ConversationCard'; conversation: ModConversation | string }
  | { name: 'TaskCard'; task: ModTask | string }
>
/** 決めた大きさの面。子は Line・Path・Circle・Rect・Place だけ。Place は、部品を位置を決めて置く */
declare const Canvas: ModPart<{ width: number; height: number }>
declare const Place: ModPart<{ x?: number; y?: number }>
interface ModStroke { color?: ModColor; fill?: ModColor; thickness?: number }
declare const Line: ModPart<ModStroke & { from: [number, number]; to: [number, number]; curve?: 'horizontal' | 'vertical' }>
/** d は SVG の path の M・L・H・V・C・Q・Z（小文字も） */
declare const Path: ModPart<ModStroke & { d: string }>
declare const Circle: ModPart<ModStroke & { x: number; y: number; r: number }>
declare const Rect: ModPart<ModStroke & { x: number; y: number; width: number; height: number }>
/** 今からの経過（「5分前」）。1 分ごとに進む */
declare const Time: ModPart<ModTextStyle & { at: number }>
