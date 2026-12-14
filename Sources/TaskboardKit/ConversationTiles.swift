import Foundation

/// 見張り盤の札 1 枚（会話 1 本）。iPhone の一覧の先頭の「対応待ち」の節も、対応待ちの組の札を読む
public struct ConversationTile: Hashable, Sendable, Identifiable {
    public enum State: Hashable, Sendable {
        /// 答えを待っている問い（先頭の 1 つ。defer で終えた問いを含む）
        case request(ConversationRequest)
        /// 止まりの異常
        case problem(ConversationProblem)
        case starting
        case running
        /// この端末で見ていないターンの終わり（`UnreadMarks`）
        case unread
        /// 入力待ち（プロセスが動いている）
        case idle
    }

    public var conversation: Conversation
    public var state: State
    /// 会話のタスクと、その案件。タスクに結ばれていない会話（オーケストレーター・タスクなし）は nil
    public var task: BoardTask?
    public var board: Board?

    public var id: ConversationKey { conversation.key }

    public var group: ConversationTileGroup {
        switch state {
        case .request, .problem: .waiting
        case .starting, .running: .running
        case .unread: .unread
        case .idle: .idle
        }
    }

    /// 状態の時刻。問いは待ち始め、止まりは止まった時刻、実行中はターンの始まり、未読と待機は最後の応答。分からなければ nil
    public var since: Date? {
        switch state {
        case .request(let request): request.waiting.since
        case .problem(let problem): problem.since
        case .starting, .running: conversation.turnStartedAt
        case .unread, .idle: conversation.lastReply?.at
        }
    }

    /// 会話を札にする。札にしない会話は nil（`State.of`）
    public init?(_ conversation: Conversation, task: BoardTask?, board: Board?, unread: Bool, dismissed: Set<String> = [], now: Date) {
        guard let state = State.of(conversation, unread: unread, dismissed: dismissed, now: now) else { return nil }
        self.conversation = conversation
        self.state = state
        self.task = task
        self.board = board
    }
}

extension ConversationTile.State {
    /// 会話の状態の判定。見張り盤の札・サイドバーの札（`SidebarStatus.of`）・バッジ（`ConversationTiles.waitingCount`）がこれを読む。
    /// nil は見張り盤に出さない会話（終了した会話と、止まっていて異常も問いも未読も無い会話）。
    /// 問いは止まりの異常より先（札の上で答えられる）。`dismissed` は受信箱で非表示にした問いの id で、対応待ちに数えない。
    /// 未読は止まった会話にも付く（サイドバーの行の札と同じ）
    public static func of(_ conversation: Conversation, unread: Bool, dismissed: Set<String> = [], now: Date) -> Self? {
        guard !conversation.isClosed else { return nil }
        if let request = conversation.requests.first(where: { !dismissed.contains($0.id) }) { return .request(request) }
        if let problem = ConversationProblem(conversation, now: now) { return .problem(problem) }
        switch conversation.phase {
        case .starting: return .starting
        case .running: return .running
        case .waiting:
            // 問いが届く前の一瞬だけ、問いの無い waiting がある。答えるものが無いので実行中に入れる。
            // 問いを全部非表示にした会話は、入力を待っているので待機
            if conversation.requests.isEmpty { return .running }
            return unread ? .unread : .idle
        case .idle: return unread ? .unread : .idle
        case .stopped: return unread ? .unread : nil
        }
    }
}

/// 札の組（並びは case の順）。サイドバーの［並べ方］の「状態」と同じ 4 つ
public enum ConversationTileGroup: CaseIterable, Hashable, Sendable {
    case waiting, running, unread, idle
}

/// 止まりの異常（見張り盤では対応待ちの組に出す）。並びは会話の画面の行（`ConversationActivity`）と同じく、止まりが送り直しより先
public enum ConversationProblem: Hashable, Sendable {
    /// 生成中なのに engine から何も届かない。値は最後に届いた時刻
    case stalled(since: Date)
    /// API に届かず engine が送り直している
    case apiRetry(ConversationAPIRetry)
    /// 利用枠の上限で止まり、`resumeAt` に続きを送る。`paused` は上限の前に taskboard が区切った待ち
    case usageLimit(resumeAt: Date, paused: Bool)
    /// ネットワークに繋がらずに止まり、接続が戻ったら続きを送る
    case network
    /// プロセスが予期せず終わった（`ConversationStopCause.unexpected`）。値は終わり方の文
    case exited(String)

    /// 予期しない終了を出す期間（終了から）。止まった会話は送るまでそのまま残るので、切らないと古いものが対応待ちに溜まる
    public static let exitedWindow: TimeInterval = 24 * 3600

    public init?(_ conversation: Conversation, now: Date) {
        if let since = conversation.stalledSince {
            self = .stalled(since: since)
        } else if let retry = conversation.apiRetry {
            self = .apiRetry(retry)
        } else if let resumeAt = conversation.limitResumeAt {
            self = .usageLimit(resumeAt: resumeAt, paused: conversation.limitPaused)
        } else if conversation.networkResume == true {
            self = .network
        } else if conversation.phase == .stopped, conversation.stoppedInTurn, let lastExit = conversation.lastExit,
            case .unexpected(let text) = ConversationStopCause(lastExit: lastExit), now < Self.exitedUntil(conversation)
        {
            self = .exited(text)
        } else {
            return nil
        }
    }

    /// 予期しない終了の札を外す時刻
    static func exitedUntil(_ conversation: Conversation) -> Date { conversation.updatedAt.addingTimeInterval(exitedWindow) }

    /// 止まりの時刻（分かるものだけ）
    var since: Date? {
        if case .stalled(let since) = self { return since }
        return nil
    }
}

/// 見張り盤の判断待ちの文書の札 1 枚（文書 1 つ）。受信箱の文書の質問（`.question`）と文書の送る文面（`.docDraft`）を文書ごとにまとめる。
/// 札は受信箱の項目への入口で、対応待ちの数には足さない（項目の側で数えている）
public struct DocumentTile: Hashable, Sendable, Identifiable {
    public var document: Document
    public var task: BoardTask?
    public var board: Board?
    /// 未回答の質問の数（開いている束の質問の合計）
    public var questions: Int
    /// 未承認の送る文面の数
    public var drafts: Int
    /// 待ち始め（いちばん古い質問か文面の時刻）
    public var since: Date
    /// 開いたときに送る欄（本文の中の最初の質問か文面。`DocMarker.slot`）。質問を先にする
    public var firstSlot: String?

    public var id: DocKey { document.id }

    /// 受信箱（非表示にしたものを除いたもの）から作る。完了・見送りの列のタスクの文書と、マシンの分からない項目は札にしない。待ち始めの古い順
    public static func tiles(_ items: [InboxItem], states: [MachineID: MachineState]) -> [DocumentTile] {
        var tiles: [DocKey: DocumentTile] = [:]
        for item in items where item.group == .waiting {
            guard let state = states[item.machine] else { continue }
            let key: DocKey
            var questions = 0
            var drafts = 0
            var slot: String?
            switch item.kind {
            case .question(let ask):
                key = DocKey(machine: item.machine, id: ask.docID)
                questions = ask.questions.count
                slot = ask.questions.first.map { DocMarker(kind: .ask, id: ask.inBody ? $0.id : "\(ask.askID).\($0.id)").slot }
            case .docDraft(let doc, let draft):
                key = doc.id
                drafts = 1
                slot = DocMarker(kind: .draft, id: draft.id).slot
            default:
                continue
            }
            guard let document = state.documents[key] else { continue }
            let task = state.tasks[TaskKey(machine: item.machine, number: document.taskNumber)]
            if let task, state.isTerminal(task) { continue }
            if var tile = tiles[key] {
                // 質問の欄を先に開く（質問は前提を読んで答えるもの、文面はその後で承認するもの）
                if questions > 0, tile.questions == 0 { tile.firstSlot = slot }
                tile.questions += questions
                tile.drafts += drafts
                if item.at < tile.since { tile.since = item.at }
                tiles[key] = tile
            } else {
                tiles[key] = DocumentTile(
                    document: document, task: task, board: task.flatMap { state.boards[$0.boardID] }, questions: questions, drafts: drafts, since: item.at,
                    firstSlot: slot)
            }
        }
        return tiles.values.sorted { a, b in
            a.since != b.since ? a.since < b.since : (a.id.machine.rawValue, a.id.id) < (b.id.machine.rawValue, b.id.id)
        }
    }
}

/// 見張り盤の対応待ちの組の札 1 枚（会話か判断待ちの文書）
public enum WaitingTile: Hashable, Sendable, Identifiable {
    case conversation(ConversationTile)
    case document(DocumentTile)

    public var id: TileKey {
        switch self {
        case .conversation(let tile): .conversation(tile.id)
        case .document(let tile): .document(tile.id)
        }
    }
}

/// 見張り盤の札の id（キーで選ぶ相手）
public enum TileKey: Hashable, Sendable, CustomStringConvertible {
    case conversation(ConversationKey)
    case document(DocKey)

    public var conversation: ConversationKey? {
        if case .conversation(let key) = self { return key }
        return nil
    }

    public var description: String {
        switch self {
        case .conversation(let key): key.description
        case .document(let key): "doc:\(key.description)"
        }
    }
}

/// 全マシンの札を組に分けたもの（`Fleet.conversationTiles`）
public struct ConversationTiles: Hashable, Sendable {
    /// 対応待ち。待ち始めの古い順（⌥⌘A の「次の入力待ち」と同じ向き）。時刻の分からない止まりは後ろ
    public var waiting: [ConversationTile] = []
    /// 実行中。ターンの始まりの新しい順
    public var running: [ConversationTile] = []
    /// 未読。最後の応答の新しい順
    public var unread: [ConversationTile] = []
    /// 待機。最後の応答の新しい順
    public var idle: [ConversationTile] = []
    /// 判断待ちの文書（未回答の質問か未承認の送る文面がある文書）。待ち始めの古い順。見張り盤の対応待ちの組に会話の札と混ぜて出す（`waitingTiles`）。
    /// `waiting` に入れないのは、対応待ちの数（`waitingCount`。受信箱の質問と文面をすでに足している）と iPhone の対応待ちの節を今のままにするため
    public var documents: [DocumentTile] = []
    /// 中身が時刻で変わる最初の時刻（予期しない終了の札が外れる）。無ければ nil
    public var validUntil: Date?

    public init() {}

    /// マシンの会話を札にして組に分ける。`unread` はこの端末で見ていないターンの終わりの会話、
    /// `dismissed` は受信箱で非表示にした会話の問い（会話 → 問いの id）、`inbox` は非表示にしたものを除いた受信箱（判断待ちの文書の札を作る）
    public init(
        _ states: some Sequence<MachineState>, unread: Set<ConversationKey>, dismissed: [ConversationKey: Set<String>] = [:], inbox: [InboxItem] = [],
        now: Date = Date()
    ) {
        var tiles: [ConversationTile] = []
        var byMachine: [MachineID: MachineState] = [:]
        for state in states {
            guard let machine = state.machine?.id else { continue }
            byMachine[machine] = state
            for conversation in state.conversations.values {
                let task = conversation.taskNumber.flatMap { state.tasks[TaskKey(machine: machine, number: $0)] }
                let board = task.flatMap { state.boards[$0.boardID] }
                guard
                    let tile = ConversationTile(
                        conversation, task: task, board: board, unread: unread.contains(conversation.key), dismissed: dismissed[conversation.key] ?? [], now: now)
                else { continue }
                tiles.append(tile)
            }
        }
        self.init(sorting: tiles, documents: DocumentTile.tiles(inbox, states: byMachine))
        validUntil = tiles.compactMap { tile in
            if case .problem(.exited) = tile.state { return ConversationProblem.exitedUntil(tile.conversation) }
            return nil
        }.min()
    }

    /// 受信箱で非表示にした会話の問い（`Fleet` が受信箱を分けた結果から作る）
    public static func dismissedRequests(_ items: [InboxItem]) -> [ConversationKey: Set<String>] {
        items.reduce(into: [:]) { result, item in
            switch item.kind {
            case .conversationRequest(let conversation, let request): result[conversation.key, default: []].insert(request.id)
            default: break
            }
        }
    }

    /// 対応待ちの数（Dock とアプリのバッジ、「すべての案件」の数）。会話の分は対応待ちの札（会話 1 本で 1 つ。止まりの異常を含む）で数え、
    /// 受信箱のほかの対応待ち（文書の質問・レビュー依頼・承認・PR）を足す。`items` は非表示にしたものを除いた受信箱
    public func waitingCount(with items: [InboxItem]) -> Int {
        items.filter { item in
            guard item.group == .waiting else { return false }
            switch item.kind {
            case .conversationRequest: return false
            default: return true
            }
        }.count + waiting.count
    }

    private init(sorting tiles: [ConversationTile], documents: [DocumentTile]) {
        self.documents = documents
        let grouped = Dictionary(grouping: tiles, by: \.group)
        // 同じ時刻は会話の作った順、さらに key で決める（決めておかないと、更新のたびに札が入れ替わる）
        func order(_ newest: Bool, _ time: @escaping (ConversationTile) -> Date?) -> (ConversationTile, ConversationTile) -> Bool {
            { a, b in
                switch (time(a), time(b)) {
                case let (x?, y?) where x != y: return newest ? x > y : x < y
                case (_?, nil): return true
                case (nil, _?): return false
                default: return Conversation.listOrder(a.conversation, b.conversation)
                }
            }
        }
        waiting = (grouped[.waiting] ?? []).sorted(by: order(false, \.since))
        running = (grouped[.running] ?? []).sorted(by: order(true) { $0.since ?? $0.conversation.createdAt })
        unread = (grouped[.unread] ?? []).sorted(by: order(true) { $0.since ?? $0.conversation.updatedAt })
        idle = (grouped[.idle] ?? []).sorted(by: order(true) { $0.since ?? $0.conversation.updatedAt })
    }

    public subscript(group: ConversationTileGroup) -> [ConversationTile] {
        switch group {
        case .waiting: waiting
        case .running: running
        case .unread: unread
        case .idle: idle
        }
    }

    /// その案件の札だけ（サイドバーで案件を選んだとき）。タスクに結ばれていない会話は、どの案件にも入れない
    public func filtered(board id: String, machine: MachineID) -> ConversationTiles {
        ConversationTiles(
            sorting: (waiting + running + unread + idle).filter { $0.board?.id == id && $0.conversation.machine == machine },
            documents: documents.filter { $0.board?.id == id && $0.id.machine == machine })
    }

    /// 見張り盤の対応待ちの組に出す札（会話の札と判断待ちの文書の札を、待ち始めの古い順に混ぜる）。時刻の分からない会話の札は後ろ
    public var waitingTiles: [WaitingTile] {
        var result: [WaitingTile] = []
        var docs = documents[...]
        for tile in waiting {
            if let since = tile.since {
                while let doc = docs.first, doc.since < since {
                    result.append(.document(doc))
                    docs = docs.dropFirst()
                }
            } else {
                result += docs.map(WaitingTile.document)
                docs = []
            }
            result.append(.conversation(tile))
        }
        return result + docs.map(WaitingTile.document)
    }
}

/// 見張り盤の並べ方（札にするものと 1 行に送るもの）
public struct ConversationBoardLayout: Hashable, Sendable {
    /// 実行中の組の出し方
    public enum Running: Hashable, Sendable {
        case tiles([ConversationTile])
        /// 札が入りきらないので 1 行ずつ
        case lines([ConversationTile])
        /// 1 行でも入りきらないので、案件ごとの見出しで分ける
        case boards([BoardLines])
    }

    /// 案件 1 つの実行中の 1 行。`lines` は新しい `perBoard` 件、残りは `hidden` 件として折りたたむ
    public struct BoardLines: Hashable, Sendable {
        /// 見出しの案件。タスクに結ばれていない会話の組は nil
        public var board: Board?
        public var machine: MachineID
        public var lines: [ConversationTile]
        public var hidden: Int
    }

    /// 対応待ちは常に札（答えるボタンを札に残す）。判断待ちの文書の札を混ぜる（`ConversationTiles.waitingTiles`）
    public var waiting: [WaitingTile]
    public var running: Running
    /// 未読は 1 行ずつ（題と最後の応答の頭）
    public var unread: [ConversationTile]
    /// 待機は件数の 1 行に折りたたむ（押すと 1 行の一覧で開く）
    public var idle: [ConversationTile]

    /// 札を窓の高さの 3 分の 2 までに収める。対応待ちと実行中の札が収まらなければ実行中を 1 行に送り、1 行でも収まらなければ案件の見出しで分けて
    /// 各案件の新しい `perBoard` 件だけを出す。札は `columns` 枚ずつ横に並べ、段の高さはその段のいちばん高い札（`tileHeight` は札と段の間を含めた高さ）
    public init(
        _ tiles: ConversationTiles, windowHeight: Double, columns: Int, lineHeight: Double, perBoard: Int = 2,
        documentHeight: Double = 0, tileHeight: (ConversationTile) -> Double
    ) {
        let budget = windowHeight * 2 / 3
        func gridHeight<T>(_ tiles: [T], _ tileHeight: (T) -> Double) -> Double {
            stride(from: 0, to: tiles.count, by: max(1, columns)).reduce(0) { sum, start in
                sum + (tiles[start..<min(tiles.count, start + max(1, columns))].map(tileHeight).max() ?? 0)
            }
        }
        waiting = tiles.waitingTiles
        let waitingHeight = gridHeight(waiting) { entry in
            switch entry {
            case .conversation(let tile): tileHeight(tile)
            case .document: documentHeight
            }
        }
        unread = tiles.unread
        idle = tiles.idle
        if waitingHeight + gridHeight(tiles.running, tileHeight) <= budget {
            running = .tiles(tiles.running)
        } else if waitingHeight + Double(tiles.running.count) * lineHeight <= budget {
            running = .lines(tiles.running)
        } else {
            running = .boards(Self.byBoard(tiles.running, perBoard: perBoard))
        }
    }

    /// マシン・案件の並び（`Fleet.allBoards` と同じ）で、タスクの無い会話の組はそのマシンの後ろ。中は新しい順のまま
    private static func byBoard(_ running: [ConversationTile], perBoard: Int) -> [BoardLines] {
        struct Key: Hashable {
            var machine: MachineID
            var board: String?
        }
        var order: [Key] = []
        var grouped: [Key: [ConversationTile]] = [:]
        for tile in running {
            let key = Key(machine: tile.conversation.machine, board: tile.board?.id)
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(tile)
        }
        return order.sorted { a, b in
            if a.machine != b.machine { return a.machine.rawValue < b.machine.rawValue }
            let x = grouped[a]?.first?.board?.position ?? .max
            let y = grouped[b]?.first?.board?.position ?? .max
            return x != y ? x < y : (a.board ?? "") < (b.board ?? "")
        }.map { key in
            let tiles = grouped[key] ?? []
            return BoardLines(board: tiles.first?.board, machine: key.machine, lines: Array(tiles.prefix(perBoard)), hidden: max(0, tiles.count - perBoard))
        }
    }
}
