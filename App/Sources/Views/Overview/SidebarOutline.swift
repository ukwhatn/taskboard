import Foundation
import TaskboardKit

/// サイドバーの木の節。Mac の `SidebarOutlineView` は NSOutlineView の行、iPad の `SidebarCollection` は UICollectionView の行として直接扱う。
/// id は変わらない識別子で、開閉の保存（`SidebarNode`）・送り先・ドラッグの対象・行の同一性に使う
struct SidebarOutlineNode: Identifiable, Equatable {
    enum Kind: Equatable {
        case overview(waiting: Int)
        case pinned(count: Int)
        /// 全マシン・全案件の会話の組（ピン留めの次）
        case conversations(count: Int)
        case machine(fleetID: String)
        case board(MachineID, String)
        case column(label: String, count: Int)
        case group(label: String, count: Int)
        case task(TaskKey, status: TaskRowStatus?)
        /// 「会話」の組の会話の行。時刻は節に持たせず行が描く（時間の経過で木を組み直さない）
        case conversation(ConversationKey, running: Bool)
        case note(String)
        case unassigned(MachineID)
        case noMachine
        /// iPad の木の下の「設定」（Mac の設定は ⌘, の窓）。`sidebarOutline()` には入れず、iPad の部品が別の節に置く
        case settings
    }

    /// ドラッグで並べ替えられる組。同じ組の兄弟の間でだけ動かす
    enum Reorder: Equatable {
        case pinned
        case machines
        case boards(fleetID: String)
    }

    let id: String
    let kind: Kind
    var children: [SidebarOutlineNode] = []
    /// 開閉できる節なら今の開閉。開閉できない行は nil
    var expanded: Bool?
    var reorder: Reorder?

    /// 選ぶと開く行き先。選べない行（見出し・注記）は nil
    var destination: SidebarOutlineDestination? {
        switch kind {
        case .overview: .item(.overview)
        case .board(let machine, let board): .item(.board(machine: machine, id: board))
        case .unassigned(let machine): .item(.unassigned(machine: machine))
        case .settings: .item(.settings)
        case .task(let key, _): .task(key)
        case .conversation(let key, _): .conversation(key)
        case .pinned, .conversations, .machine, .column, .group, .note, .noMachine: nil
        }
    }
}

enum SidebarOutlineDestination: Equatable {
    case item(SidebarItem)
    case task(TaskKey)
    case conversation(ConversationKey)
}

/// 木の組み立てと、木への操作（開閉・並べ替え・選択）。表示の条件と並びは `AppModel+Sidebar` の関数をそのまま使う
extension AppModel {
    func sidebarOutline() -> [SidebarOutlineNode] {
        let waiting = waitingItemsByTask
        var roots = [SidebarOutlineNode(id: "overview", kind: .overview(waiting: inboxWaitingCount))]
        let pinned = pinnedSidebarTasks()
        if !pinned.isEmpty {
            let id = "pinned"
            roots.append(SidebarOutlineNode(
                id: id, kind: .pinned(count: pinned.count),
                // 組の行の id は組の名前を含める。同じタスクが木の列にも出るので、TaskKey だけでは行が 2 つになる
                children: pinned.map {
                    SidebarOutlineNode(id: "\(id)/\($0.machine.rawValue)/\($0.number)", kind: .task($0.id, status: rowStatus(of: $0, waiting: waiting[$0.id] ?? [])), reorder: .pinned)
                },
                expanded: isSidebarNodeExpanded(id)))
        }
        if let conversations = conversationsNode() { roots.append(conversations) }
        for machine in orderedMachines {
            roots.append(machineNode(fleetID: machine.id, state: machine.state, waiting: waiting))
        }
        if orderedMachines.isEmpty {
            roots.append(SidebarOutlineNode(id: "no-machine", kind: .noMachine))
        }
        return roots
    }

    /// 全マシンの会話の組。実行中と最近終わったの組を子に持ち、どちらも空なら出さない（ピン留めの組と同じ）
    private func conversationsNode() -> SidebarOutlineNode? {
        let conversations = fleet.sidebarConversations
        guard !conversations.isEmpty else { return nil }
        let id = SidebarNode.conversations
        let groups = [
            (id: "\(id)/running", label: String(localized: "実行中"), rows: conversations.running, running: true),
            (id: "\(id)/recent", label: String(localized: "最近終わった"), rows: conversations.recent, running: false),
        ].filter { !$0.rows.isEmpty }.map { group in
            SidebarOutlineNode(
                id: group.id, kind: .group(label: group.label, count: group.rows.count),
                // 行の id は組の名前を含める。会話が実行中と最近終わったの間を移ると、別の行として作り直す
                children: group.rows.map {
                    SidebarOutlineNode(id: "\(group.id)/\($0.machine.rawValue)/\($0.id)", kind: .conversation($0.key, running: group.running))
                },
                expanded: isSidebarNodeExpanded(group.id))
        }
        return SidebarOutlineNode(
            id: id, kind: .conversations(count: conversations.running.count + conversations.recent.count), children: groups,
            expanded: isSidebarNodeExpanded(id))
    }

    private func machineNode(fleetID: String, state: MachineState, waiting: [TaskKey: [InboxItem]]) -> SidebarOutlineNode {
        var children: [SidebarOutlineNode] = []
        let boards = orderedBoards(state, fleetID: fleetID)
        let active = sidebarActiveTasks(state)
        switch sidebarArrangement.grouping {
        case .boards:
            children += boards.map { boardNode($0, state: state, fleetID: fleetID, waiting: waiting, active: active) }
        case .state:
            children += sidebarStateGroups(on: state, fleetID: fleetID, waiting: waiting, active: active).map { group, rows in
                let id = "state/\(fleetID)/\(group)"
                return SidebarOutlineNode(
                    id: id, kind: .group(label: group.label, count: rows.count),
                    children: rows.map { taskNode($0.task, status: $0.status) },
                    expanded: isSidebarNodeExpanded(id))
            }
        case .none:
            children += sidebarTasks(on: state, fleetID: fleetID, waiting: waiting, active: active).map {
                taskNode($0, status: rowStatus(of: $0, waiting: waiting[$0.id] ?? []))
            }
        }
        if boards.isEmpty {
            children.append(SidebarOutlineNode(id: "note/\(fleetID)", kind: .note(state.connected ? String(localized: "案件はありません") : String(localized: "未接続"))))
        }
        if let machine = state.machine?.id, !unassigned(on: machine).isEmpty {
            children.append(SidebarOutlineNode(id: "unassigned/\(machine.rawValue)", kind: .unassigned(machine)))
        }
        return SidebarOutlineNode(
            id: "machine/\(fleetID)", kind: .machine(fleetID: fleetID), children: children,
            expanded: !collapsedMachines.contains(fleetID), reorder: .machines)
    }

    private func boardNode(_ board: Board, state: MachineState, fleetID: String, waiting: [TaskKey: [InboxItem]], active: Set<Int>) -> SidebarOutlineNode {
        let columns = board.orderedColumns.compactMap { column -> SidebarOutlineNode? in
            let tasks = sidebarTasks(in: board, column: column, state: state, waiting: waiting, active: active)
            guard !tasks.isEmpty else { return nil }
            return SidebarOutlineNode(
                id: SidebarNode.column(board.machine, board.id, column.id), kind: .column(label: column.label, count: tasks.count),
                children: tasks.map { taskNode($0, status: rowStatus(of: $0, waiting: waiting[$0.id] ?? [])) },
                expanded: isSidebarNodeExpanded(SidebarNode.column(board.machine, board.id, column.id), collapsedByDefault: column.collapsed))
        }
        return SidebarOutlineNode(
            id: SidebarNode.board(board.machine, board.id), kind: .board(board.machine, board.id), children: columns,
            expanded: isSidebarBoardExpanded(board.machine, board.id), reorder: .boards(fleetID: fleetID))
    }

    private func taskNode(_ task: BoardTask, status: TaskRowStatus?) -> SidebarOutlineNode {
        SidebarOutlineNode(id: SidebarNode.taskRow(task.id), kind: .task(task.id, status: status))
    }

    /// 節を開閉する（Mac は NSOutlineView の三角、iPad は UICollectionView の開閉、debug の口）。保存先は節の種類ごとの今の置き場
    func setSidebarOutlineNode(_ node: SidebarOutlineNode, expanded: Bool) {
        switch node.kind {
        case .machine(let fleetID):
            if expanded == collapsedMachines.contains(fleetID) { toggleCollapsed(fleetID) }
        case .board(let machine, let board):
            setSidebarBoard(machine, board, expanded: expanded)
        case .column:
            // 列の初めの開き方は案件の設定の畳み。節の id から列を引いて渡す
            setSidebarNode(node.id, expanded: expanded, collapsedByDefault: sidebarColumnCollapsedByDefault(node.id))
        case .pinned, .conversations, .group:
            setSidebarNode(node.id, expanded: expanded)
        case .overview, .task, .conversation, .note, .unassigned, .noMachine, .settings:
            break
        }
    }

    private func sidebarColumnCollapsedByDefault(_ id: String) -> Bool {
        let parts = id.split(separator: "/", maxSplits: 3).map(String.init)
        guard parts.count == 4, parts[0] == "column" else { return false }
        return fleet.board(id: parts[2], on: MachineID(rawValue: parts[1]))?.columns.first { $0.id == parts[3] }?.collapsed ?? false
    }

    /// 並べ替え。`node` を同じ組の兄弟の中で `index` 番目（動かす前の並びで数える、`onMove` の destination と同じ）へ動かす。
    /// ドラッグと debug の `/sidebar/move` が同じここを通る。動かせなければ false
    @discardableResult
    func moveSidebarOutlineNode(_ id: String, toIndex index: Int, in roots: [SidebarOutlineNode]) -> Bool {
        guard let (node, siblings) = Self.findWithSiblings(id, in: roots), let reorder = node.reorder else { return false }
        let group = siblings.filter { $0.reorder == reorder }
        guard let from = group.firstIndex(where: { $0.id == id }), (0...group.count).contains(index) else { return false }
        switch reorder {
        case .pinned:
            movePinned(from: [from], to: index)
        case .machines:
            moveMachines(from: [from], to: index)
        case .boards(let fleetID):
            guard let state = fleet.machines[fleetID] else { return false }
            moveBoards(state, fleetID: fleetID, from: [from], to: index)
        }
        return true
    }

    /// サイドバーで選んで見せる行（選んでいる案件など）。タスクを開いても選択は替えず、開いたタスクの行は題を太くして示す
    /// （docs/app/home.md「木の形」。行を押すと選択が一度その行に移り、開いた後にここへ戻る）
    var sidebarOutlineSelection: String? {
        switch sidebar {
        case .overview: return "overview"
        case .board(let machine, let id): return SidebarNode.board(machine, id)
        case .unassigned(let machine): return "unassigned/\(machine.rawValue)"
        case .settings: return "settings"
        case .orchestrator: return nil
        }
    }

    /// 行を選んだときの行き先へ移る
    func openSidebarOutline(_ destination: SidebarOutlineDestination) {
        switch destination {
        case .task(let key): navigate(to: .task(key, revealBoard: false), from: .sidebar)
        case .conversation(let key): navigate(to: .conversation(key), from: .sidebar)
        case .item(.board(let machine, let id)): navigate(to: .board(machine: machine, id: id), from: .sidebar)
        case .item(.unassigned(let machine)): navigate(to: .unassigned(machine), from: .sidebar)
        case .item(.orchestrator(let machine)): navigate(to: .orchestrator(machine), from: .sidebar)
        case .item(let item):
            logNavigation(item == .overview ? .overview : .settings(settingsSection), from: .sidebar)
            sidebar = item
            closeTask()
        }
    }

    /// 行の読み上げの名前（NSOutlineView のセルと debug の `/outline`。中の SwiftUI の読み上げの木は、読み上げの道具が問い合わせるまで作られない）
    func sidebarOutlineLabel(_ node: SidebarOutlineNode) -> String {
        switch node.kind {
        case .overview(let waiting):
            return [String(localized: "すべての案件"), waiting > 0 ? String(localized: "対応待ち\(waiting)件") : nil].compactMap { $0 }.joined(separator: "、")
        case .pinned(let count):
            return "\(String(localized: "ピン留め")) \(count)"
        case .conversations(let count):
            return "\(String(localized: "会話")) \(count)"
        case .conversation(let key, let running):
            guard let conversation = fleet.conversation(for: key) else { return key.id }
            return ([conversation.displayTitle, conversationRowDetail(conversation)]
                + (running ? [] : [conversation.hasNoProcess ? String(localized: "終了") : nil])).compactMap { $0 }.joined(separator: "、")
        case .column(let label, let count), .group(let label, let count):
            return "\(label) \(count)"
        case .machine(let fleetID):
            return fleet.machines[fleetID].map { machineName(fleetID: fleetID, state: $0) } ?? fleetID
        case .board(let machine, let id):
            return fleet.board(id: id, on: machine)?.name ?? id
        case .task(let key, let status):
            guard let task = fleet.task(for: key) else { return "#\(key.number)" }
            return ["#\(task.number) \(task.title)", status?.label, statusNote(of: task)].compactMap { $0 }.joined(separator: "、")
        case .note(let text):
            return text
        case .unassigned:
            return String(localized: "タスクなし")
        case .noMachine:
            return String(localized: "接続先はありません")
        case .settings:
            return String(localized: "設定")
        }
    }

    /// 行の右の数（List の `.badge` の数）。数の無い行と 0 は nil。`waiting` は対応待ちの数（橙）
    func sidebarOutlineCount(_ node: SidebarOutlineNode) -> (value: Int, waiting: Bool)? {
        let value: Int
        switch node.kind {
        case .overview(let waiting):
            return waiting > 0 ? (waiting, true) : nil
        case .pinned(let count), .conversations(let count), .column(_, let count), .group(_, let count):
            value = count
        case .board(let machine, let id):
            // 数は進行中のタスク
            guard let board = fleet.board(id: id, on: machine), let state = fleet.machineState(for: machine) else { return nil }
            value = board.openTaskCount(state.tasks.values)
        case .unassigned(let machine):
            let contents = unassigned(on: machine)
            value = contents.sessions.rows.count + contents.schedules.count
        case .machine, .task, .conversation, .note, .noMachine, .settings:
            return nil
        }
        return value > 0 ? (value, false) : nil
    }

    /// 会話の行の 2 行目（「#番号 タスクの題 · マシン名」）。タスクに結ばれていない会話はマシン名だけ
    func conversationRowDetail(_ conversation: Conversation) -> String {
        let task = conversation.taskNumber.flatMap { fleet.task(for: TaskKey(machine: conversation.machine, number: $0)) }
        return [task.map { "#\($0.number) \($0.title)" }, machineName(conversation.machine)].compactMap { $0 }.joined(separator: " · ")
    }

    static func find(_ id: String, in nodes: [SidebarOutlineNode]) -> SidebarOutlineNode? {
        findWithSiblings(id, in: nodes)?.node
    }

    private static func findWithSiblings(_ id: String, in nodes: [SidebarOutlineNode]) -> (node: SidebarOutlineNode, siblings: [SidebarOutlineNode])? {
        for node in nodes {
            if node.id == id { return (node, nodes) }
            if let found = findWithSiblings(id, in: node.children) { return found }
        }
        return nil
    }
}
