import Foundation
import TaskboardKit

/// mod に見せる状態の写し（`$.data`）。会話の本文と、秘密になる値（token・接続先の URL）は入れない。時刻はミリ秒。
/// 名前と値の語彙は利用者の mod との約束なので（`prelude.js` の頭）、アプリの中の型の rawValue をそのまま出さず、ここで決まった語に直す。
/// 中の型を変えても、ここの出力は変えない。増やすのは項目の追加だけにする
struct ModSnapshot: Encodable, Equatable, Sendable {
    struct Machine: Encodable, Equatable, Sendable {
        var id: String
        var name: String
        var connected: Bool
        var writable: Bool
    }

    struct Column: Encodable, Equatable, Sendable {
        var id: String
        var label: String
        /// `open`（進行中）か `closed`（完了・見送り）
        var kind: String
        var collapsed: Bool
    }

    struct Board: Encodable, Equatable, Sendable {
        /// `マシン/案件`
        var id: String
        var name: String
        var machine: String
        var columns: [Column]
    }

    struct Link: Encodable, Equatable, Sendable {
        var url: String
        var label: String
        var kind: String
        /// PR は open・draft・merged・closed、Jira は todo・doing・done。取れていなければ nil
        var state: String?
        /// Jira の状態の名前
        var stateLabel: String?
        /// passing・failing・running
        var checks: String?
        /// approved・changes_requested・review_required
        var review: String?
    }

    struct Work: Encodable, Equatable, Sendable {
        var id: Int64
        var title: String
        /// todo・doing・waiting・done・dropped
        var state: String
        var group: String
        var code: String
        var owner: String
    }

    struct Progress: Encodable, Equatable, Sendable {
        var done: Int
        var total: Int
    }

    struct Wait: Encodable, Equatable, Sendable {
        var text: String
        /// `mine`（自分の番）・`theirs`（相手待ち）・`info`（情報だけ）
        var tone: String
    }

    struct Doc: Encodable, Equatable, Sendable {
        var id: Int64
        var title: String
        var updatedAt: Double
    }

    struct Task: Encodable, Equatable, Sendable {
        /// `マシン/番号`
        var id: String
        var number: Int
        var title: String
        var note: String
        var due: String?
        var machine: String
        var board: String
        var boardName: String
        var column: String
        var columnLabel: String
        var columnKind: String
        var lead: Bool
        var pinned: Bool
        var status: String?
        var wait: Wait?
        var links: [Link]
        var work: [Work]
        var progress: Progress?
        var documents: [Doc]
        /// 動いている会話の id
        var conversations: [String]
        /// 会話の状態のうち、いちばん強いもの（waiting・running・unread・idle）
        var state: String?
        var createdAt: Double
        var updatedAt: Double
    }

    struct Conversation: Encodable, Equatable, Sendable {
        /// `マシン/会話`
        var id: String
        var title: String
        var machine: String
        var task: String?
        /// waiting（対応待ち）・running（実行中）・unread（未読）・idle（待機）
        var state: String
        var engine: String
        var model: String?
        var effort: String?
        var contextPercent: Int?
        /// 最後の応答の頭の 1 行
        var reply: String?
        var since: Double?
        /// 作業フォルダ
        var directory: String
    }

    struct PullRequest: Encodable, Equatable, Sendable {
        var url: String
        var repository: String
        var number: Int
        var title: String
        var author: String
        /// 自分との関係: mine・review_requested・reviewed
        var role: String
        var draft: Bool
        var checks: String?
        var review: String?
        var updatedAt: Double
    }

    struct Window: Encodable, Equatable, Sendable {
        var percent: Double
        var resetsAt: Double?
    }

    struct Usage: Encodable, Equatable, Sendable {
        var machine: String
        var account: String?
        var fiveHour: Window?
        var sevenDay: Window?
    }

    struct App: Encodable, Equatable, Sendable {
        var home: String
        /// サイドバーで選んでいる案件（すべての案件なら nil）
        var board: String?
        /// 開いているタスク
        var task: String?
        /// 対応待ちの数（Dock のバッジと同じ）
        var waiting: Int
    }

    var machines: [Machine] = []
    var boards: [Board] = []
    var tasks: [Task] = []
    var conversations: [Conversation] = []
    var pullRequests: [PullRequest] = []
    var usage: [Usage] = []
    var app = App(home: "", board: nil, task: nil, waiting: 0)
}

/// mod に配る出来事。前と今の写しを比べて作る
struct ModEvent: Encodable, Sendable {
    struct Detail: Encodable, Sendable {
        var task: String?
        var conversation: String?
        var from: String?
        var to: String?
        var fromKind: String?
        var toKind: String?
        var document: ModSnapshot.Doc?
        var work: ModSnapshot.Work?
        var before: Before?
    }

    /// 変わる前の値（消えたタスクは、これだけが中身になる）
    enum Before: Encodable, Sendable {
        case task(ModSnapshot.Task)
        case conversation(ModSnapshot.Conversation)

        func encode(to encoder: any Encoder) throws {
            switch self {
            case .task(let task): try task.encode(to: encoder)
            case .conversation(let conversation): try conversation.encode(to: encoder)
            }
        }
    }

    var event: String
    var detail: Detail

    /// 前と今の両方で接続していたマシンの変化だけを出来事にする。
    /// 起動の直後と繋ぎ直した直後の差は、その間に起きたことの全部で、今起きたことではない
    static func changes(from old: ModSnapshot, to new: ModSnapshot) -> [ModEvent] {
        let live = Set(old.machines.filter(\.connected).map(\.id)).intersection(new.machines.filter(\.connected).map(\.id))
        guard !live.isEmpty else { return [] }
        var events: [ModEvent] = []
        func add(_ event: String, _ detail: Detail) { events.append(ModEvent(event: event, detail: detail)) }
        if old.tasks != new.tasks {
            let before = Dictionary(uniqueKeysWithValues: old.tasks.map { ($0.id, $0) })
            let after = Set(new.tasks.map(\.id))
            for task in new.tasks where live.contains(task.machine) {
                guard let was = before[task.id] else {
                    add("task.created", Detail(task: task.id))
                    continue
                }
                guard was != task else { continue }
                if was.column != task.column || was.board != task.board {
                    add(
                        "task.moved",
                        Detail(
                            task: task.id, from: was.column, to: task.column, fromKind: was.columnKind, toKind: task.columnKind, before: .task(was)))
                }
                let documents = Dictionary(uniqueKeysWithValues: was.documents.map { ($0.id, $0) })
                for document in task.documents where documents[document.id] != document { add("document.published", Detail(task: task.id, document: document)) }
                let work = Dictionary(uniqueKeysWithValues: was.work.map { ($0.id, $0) })
                for item in task.work where work[item.id]?.state != item.state {
                    add("work.changed", Detail(task: task.id, from: work[item.id]?.state, to: item.state, work: item))
                }
                add("task.updated", Detail(task: task.id, before: .task(was)))
            }
            for task in old.tasks where live.contains(task.machine) && !after.contains(task.id) { add("task.removed", Detail(task: task.id, before: .task(task))) }
        }
        if old.conversations != new.conversations {
            let before = Dictionary(uniqueKeysWithValues: old.conversations.map { ($0.id, $0) })
            let after = Set(new.conversations.map(\.id))
            for conversation in new.conversations where live.contains(conversation.machine) {
                let was = before[conversation.id]
                guard was?.state != conversation.state else { continue }
                add(
                    "conversation.changed",
                    Detail(conversation: conversation.id, from: was?.state, to: conversation.state, before: was.map(Before.conversation)))
            }
            for conversation in old.conversations where live.contains(conversation.machine) && !after.contains(conversation.id) {
                add("conversation.changed", Detail(conversation: conversation.id, from: conversation.state, to: "closed", before: .conversation(conversation)))
            }
        }
        return events
    }
}

extension AppModel {
    static func modID(_ key: TaskKey) -> String { "\(key.machine.rawValue)/\(key.number)" }
    static func modID(_ key: ConversationKey) -> String { "\(key.machine.rawValue)/\(key.id)" }
    static func modID(board: String, on machine: MachineID) -> String { "\(machine.rawValue)/\(board)" }

    /// 今の状態の写し。読んだ値の変化で作り直すので（`ModCenter.observe`）、頻繁に変わる値（利用枠・使っているツール）は読まず、`modUsage` に分ける
    func modSnapshot() -> ModSnapshot {
        var snapshot = ModSnapshot()
        let tiles = fleet.conversationTiles
        var strongest: [TaskKey: String] = [:]
        for (state, list) in [("waiting", tiles.waiting), ("running", tiles.running), ("unread", tiles.unread), ("idle", tiles.idle)] {
            for tile in list {
                let conversation = tile.conversation
                if let task = tile.task?.id, strongest[task] == nil { strongest[task] = state }
                snapshot.conversations.append(
                    ModSnapshot.Conversation(
                        id: Self.modID(tile.id), title: conversation.displayTitle, machine: tile.id.machine.rawValue, task: tile.task.map { Self.modID($0.id) }, state: state,
                        engine: ModWord.of(conversation.engine), model: conversation.model, effort: conversation.effort, contextPercent: conversation.contextPercent,
                        reply: conversation.lastReply?.headline, since: tile.since?.modTime, directory: conversation.cwd))
            }
        }
        let live = Dictionary(grouping: snapshot.conversations.filter { $0.task != nil }, by: { $0.task ?? "" }).mapValues { $0.map(\.id) }
        let pinned = Set(pinnedTasks)
        for machine in orderedMachines {
            guard let id = machine.state.machine?.id else { continue }
            let state = machine.state
            snapshot.machines.append(
                ModSnapshot.Machine(
                    id: id.rawValue, name: machineName(fleetID: machine.id, state: state), connected: state.connected, writable: canWrite(id)))
            let documents = Dictionary(grouping: state.documents.values, by: \.taskNumber)
            for board in orderedBoards(state, fleetID: machine.id) {
                snapshot.boards.append(
                    ModSnapshot.Board(
                        id: Self.modID(board: board.id, on: id), name: board.name, machine: id.rawValue,
                        columns: board.orderedColumns.map { ModSnapshot.Column(id: $0.id, label: $0.label, kind: ModWord.of($0.kind), collapsed: $0.collapsed) }))
            }
            let boards = state.activeBoards
            for task in state.tasks.values.sorted(by: { $0.number < $1.number }) {
                guard let board = boards[task.boardID] else { continue }
                let column = board.columns.first { $0.id == task.columnID }
                let items = state.workItems(forTask: task.number)
                let terminal = column?.kind == .terminal
                let progress = TaskProgress.derive(items)
                let key = Self.modID(task.id)
                snapshot.tasks.append(
                    ModSnapshot.Task(
                        id: key, number: task.number, title: task.title, note: task.note, due: task.due, machine: id.rawValue,
                        board: Self.modID(board: board.id, on: id), boardName: board.name, column: task.columnID, columnLabel: column?.label ?? task.columnID,
                        columnKind: ModWord.of(column?.kind ?? .open), lead: task.isLead, pinned: pinned.contains(task.id), status: statusNote(of: task),
                        // 待ち理由は PR の一覧まで引くので、終わったタスクでは計算しない（出さない決まりも同じ。`waitLine`）
                        wait: terminal ? nil : task.waitLine(cardSignals(for: task)).map { ModSnapshot.Wait(text: $0.text, tone: ModWord.of($0.tone)) },
                        links: task.links.map { link in ModSnapshot.Link(link, status: state.links[link.url]) },
                        work: items.map { ModSnapshot.Work(id: $0.itemID, title: $0.title, state: ModWord.of($0.state), group: $0.group, code: $0.code, owner: $0.owner) },
                        progress: progress.map { ModSnapshot.Progress(done: $0.done, total: $0.total) },
                        documents: (documents[task.number] ?? []).sorted { $0.updatedAt > $1.updatedAt }.map {
                            ModSnapshot.Doc(id: $0.id.id, title: $0.displayTitle, updatedAt: $0.updatedAt.modTime)
                        },
                        conversations: live[key] ?? [], state: strongest[task.id], createdAt: task.createdAt.modTime, updatedAt: task.updatedAt.modTime))
            }
        }
        snapshot.pullRequests = fleet.pullRequestsByURL.map {
            ModSnapshot.PullRequest(
                url: $0.url, repository: $0.repository, number: $0.number, title: $0.title, author: $0.author, role: ModWord.of($0.category), draft: $0.isDraft,
                checks: $0.checks.map(ModWord.of), review: $0.decision.flatMap(ModWord.of), updatedAt: $0.updatedAt.modTime)
        }
        snapshot.app = ModSnapshot.App(
            home: homeLayout.paneID ?? homeLayout.rawValue, board: focusedBoard.map { Self.modID(board: $0.id, on: $0.machine) }, task: selectedTask.map(Self.modID), waiting: inboxWaitingCount)
        return snapshot
    }

    /// 利用枠。statusline のたびに届くので、これを読んで写しを作り直さない（ほかの変化か 30 秒ごとの見直しのときに一緒に渡す）
    func modUsage() -> [ModSnapshot.Usage] {
        fleet.usage.sorted { $0.key < $1.key }.flatMap { fleetID, usage -> [ModSnapshot.Usage] in
            guard let machine = fleet.machines[fleetID]?.machine?.id.rawValue else { return [] }
            let accounts = usage.claudeAccounts ?? []
            func entry(_ account: String?, _ value: ClaudeUsage?) -> ModSnapshot.Usage? {
                value.map {
                    ModSnapshot.Usage(
                        machine: machine, account: account, fiveHour: $0.fiveHour.map(ModSnapshot.Window.init), sevenDay: $0.sevenDay.map(ModSnapshot.Window.init))
                }
            }
            return [entry(nil, usage.claude)].compactMap { $0 } + accounts.compactMap { entry($0.name, $0.usage) }
        }
    }
}

extension ModSnapshot.Window {
    init(_ window: UsageWindow) { self.init(percent: window.usedPercent, resetsAt: window.resetsAt?.modTime) }
}

extension ModSnapshot.Link {
    init(_ link: TaskLink, status: LinkStatus?) {
        self.init(url: link.url, label: link.shortLabel, kind: ModWord.of(link.kind))
        if let pr = status?.pullRequest {
            state = pr.state == .open && pr.isDraft ? "draft" : ModWord.of(pr.state)
            checks = pr.checks.map(ModWord.of)
            review = pr.decision.flatMap(ModWord.of)
        } else if let jira = status?.jira {
            state = ModWord.of(jira.category)
            stateLabel = jira.statusName
        }
    }
}

/// アプリの中の値を、mod に約束した語に直す
enum ModWord {
    static func of(_ kind: BoardColumn.Kind) -> String {
        switch kind {
        case .open: "open"
        case .terminal: "closed"
        }
    }

    static func of(_ engine: Conversation.Engine) -> String {
        switch engine {
        case .claude: "claude"
        case .codex: "codex"
        case .unknown: "other"
        }
    }

    static func of(_ tone: WaitLine.Tone) -> String {
        switch tone {
        case .mine: "mine"
        case .theirs: "theirs"
        case .quiet: "info"
        }
    }

    static func of(_ state: WorkItem.State) -> String {
        switch state {
        case .todo: "todo"
        case .doing: "doing"
        case .wait: "waiting"
        case .done: "done"
        case .drop: "dropped"
        }
    }

    static func workState(_ word: String) -> WorkItem.State? { WorkItem.State.allCases.first { of($0) == word } }

    static func of(_ kind: TaskLink.Kind) -> String {
        switch kind {
        case .githubPR: "pull_request"
        case .githubIssue: "issue"
        case .jira: "jira"
        case .other: "other"
        }
    }

    static func of(_ state: PullRequestLinkState.State) -> String {
        switch state {
        case .open: "open"
        case .merged: "merged"
        case .closed: "closed"
        }
    }

    static func of(_ checks: CheckState) -> String { checks.isFailing ? "failing" : checks.isRunning ? "running" : "passing" }

    static func of(_ review: PRReviewState) -> String? {
        switch review {
        case .approved: "approved"
        case .changesRequested: "changes_requested"
        case .reviewRequired: "review_required"
        default: nil
        }
    }

    static func of(_ category: PRCategory) -> String {
        switch category {
        case .reviewRequested: "review_requested"
        case .reviewed: "reviewed"
        case .myDraft, .myReady: "mine"
        }
    }

    static func of(_ category: JiraLinkState.Category) -> String? {
        switch category {
        case .new: "todo"
        case .indeterminate: "doing"
        case .done: "done"
        case .unknown: nil
        }
    }
}

extension Date {
    /// JavaScript の `Date.now()` と同じミリ秒
    var modTime: Double { (timeIntervalSince1970 * 1000).rounded() }
}
