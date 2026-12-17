import Foundation
import TaskboardKit

/// サイドバーの木の節。Mac の `SidebarOutlineView` は NSOutlineView の行、iPad の `SidebarCollection` は UICollectionView の行として直接扱う。
/// id は変わらない識別子で、開閉の保存（`SidebarNode`）・送り先・ドラッグの対象・行の同一性に使う
struct SidebarOutlineNode: Identifiable, Equatable {
    enum Kind: Equatable {
        case overview(waiting: Int)
        case lead(count: Int)
        case pinned(count: Int)
        case machine(fleetID: String)
        case board(MachineID, String)
        case column(label: String, count: Int)
        /// 状態で分けた組と、lead・ピン留めの組の中のマシンと案件の段
        case group(label: String, count: Int)
        case task(TaskKey, status: TaskRowStatus?)
        case note(String)
        case unassigned(MachineID)
        case noMachine
        /// iPad の木の下の「設定」（Mac の設定は ⌘, の窓）。`sidebarOutline()` には入れず、iPad の部品が別の節に置く
        case settings
    }

    /// ドラッグで並べ替えられる組。同じ組の兄弟の間でだけ動かす
    enum Reorder: Equatable {
        case lead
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
    /// 中にある対応待ちのタスクの数（マシン・案件の行と、lead・ピン留めの組の中のマシンと案件の段。ほかは 0）。数え方はタスクの行の自分の番の印と同じ
    var waiting = 0

    /// 見出しに出す対応待ちの数（`SidebarWaitingMark` と読み上げの名前）。畳んでいるときだけ出し、開いていれば 0
    /// （開いていれば中のタスクの行の印で見える。2026-12-17 のユーザーの指示）
    var waitingMark: Int { expanded == false ? waiting : 0 }

    /// 選ぶと開く行き先。選べない行（見出し・注記）は nil
    var destination: SidebarOutlineDestination? {
        switch kind {
        case .overview: .item(.overview)
        case .board(let machine, let board): .item(.board(machine: machine, id: board))
        case .unassigned(let machine): .item(.unassigned(machine: machine))
        case .settings: .item(.settings)
        // 組（lead・ピン留め）の行は並べ替えの情報を持つ。木の中の同じタスクの行まで開いて送らない
        case .task(let key, _): reorder == nil ? .task(key) : .groupTask(key)
        case .lead, .pinned, .machine, .column, .group, .note, .noMachine: nil
        }
    }
}

enum SidebarOutlineDestination: Equatable {
    case item(SidebarItem)
    case task(TaskKey)
    /// lead・ピン留めの組の行
    case groupTask(TaskKey)
}

/// 木の組み立てと、木への操作（開閉・並べ替え・選択）。表示の条件と並びは `AppModel+Sidebar` の関数をそのまま使う
extension AppModel {
    func sidebarOutline() -> [SidebarOutlineNode] {
        let waiting = waitingItemsByTask
        var roots = [SidebarOutlineNode(id: "overview", kind: .overview(waiting: inboxWaitingCount))]
        let leads = leadSidebarTasks()
        if !leads.isEmpty {
            let id = "lead"
            roots.append(SidebarOutlineNode(
                id: id, kind: .lead(count: leads.count),
                children: groupNodes(leads, group: id, reorder: .lead, waiting: waiting),
                expanded: isSidebarNodeExpanded(id)))
        }
        let pinned = pinnedSidebarTasks()
        if !pinned.isEmpty {
            let id = "pinned"
            roots.append(SidebarOutlineNode(
                id: id, kind: .pinned(count: pinned.count),
                children: groupNodes(pinned, group: id, reorder: .pinned, waiting: waiting),
                expanded: isSidebarNodeExpanded(id)))
        }
        for machine in orderedMachines {
            roots.append(machineNode(fleetID: machine.id, state: machine.state, waiting: waiting))
        }
        if orderedMachines.isEmpty {
            roots.append(SidebarOutlineNode(id: "no-machine", kind: .noMachine))
        }
        return roots
    }

    /// lead・ピン留めの組の中身。下の木と同じくマシン → 案件 → タスクに分け、マシンと案件の段も畳める（`toggledSidebarNodes`。初めは開く）。
    /// マシンと案件はサイドバーの順（`orderedMachines`・`orderedBoards`）で、サイドバーに出さない案件（保管した案件）は後ろに組の並びで出てきた順。案件の中は組の並び。
    /// 段の id は組の名前に `-machine`・`-board` を付け、タスクの行の id（`lead/<machine>/<番号>`）と重ねない。タスクの行の id は組の名前を含める（同じタスクが木の列にも出るので、TaskKey だけでは行が 2 つになる）
    private func groupNodes(_ tasks: [BoardTask], group: String, reorder: SidebarOutlineNode.Reorder, waiting: [TaskKey: [InboxItem]]) -> [SidebarOutlineNode] {
        var seen: Set<MachineID> = []
        return orderedMachines.compactMap { entry -> SidebarOutlineNode? in
            let (fleetID, state) = (entry.id, entry.state)
            guard let machine = state.machine?.id, seen.insert(machine).inserted else { return nil }
            let mine = tasks.filter { $0.machine == machine }
            guard !mine.isEmpty else { return nil }
            var boards = orderedBoards(state, fleetID: fleetID).map(\.id).filter { board in mine.contains { $0.boardID == board } }
            for task in mine where !boards.contains(task.boardID) { boards.append(task.boardID) }
            let boardNodes = boards.map { board -> SidebarOutlineNode in
                let rows = mine.filter { $0.boardID == board }
                let id = "\(group)-board/\(machine.rawValue)/\(board)"
                return SidebarOutlineNode(
                    id: id, kind: .group(label: state.boards[board]?.name ?? board, count: rows.count),
                    children: rows.map {
                        SidebarOutlineNode(id: "\(group)/\(machine.rawValue)/\($0.number)", kind: .task($0.id, status: rowStatus(of: $0, waiting: waiting[$0.id] ?? [])), reorder: reorder)
                    },
                    expanded: isSidebarNodeExpanded(id), waiting: rows.filter { waiting[$0.id] != nil }.count)
            }
            let id = "\(group)-machine/\(fleetID)"
            return SidebarOutlineNode(
                id: id, kind: .group(label: machineName(fleetID: fleetID, state: state), count: mine.count),
                children: boardNodes, expanded: isSidebarNodeExpanded(id), waiting: mine.filter { waiting[$0.id] != nil }.count)
        }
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
        let machineID = state.machine?.id
        return SidebarOutlineNode(
            id: "machine/\(fleetID)", kind: .machine(fleetID: fleetID), children: children,
            expanded: !collapsedMachines.contains(fleetID), reorder: .machines, waiting: waiting.keys.filter { $0.machine == machineID }.count)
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
            expanded: isSidebarBoardExpanded(board.machine, board.id), reorder: .boards(fleetID: fleetID),
            waiting: waiting.keys.filter { $0.machine == board.machine && state.tasks[$0]?.boardID == board.id }.count)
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
        case .lead, .pinned, .group:
            setSidebarNode(node.id, expanded: expanded)
        case .overview, .task, .note, .unassigned, .noMachine, .settings:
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
        case .lead, .pinned:
            // 兄弟は同じマシン・案件の段の行。model も同じ範囲（`sidebarPeers`）の中で動かす
            guard case .task(let key, _) = node.kind else { return false }
            moveSidebarTask(key, in: reorder == .lead ? .lead : .pinned, to: index)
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
        case .groupTask(let key): navigate(to: .task(key, revealBoard: false, revealSidebar: false), from: .sidebar)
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
        case .lead(let count):
            return "\(String(localized: "lead")) \(count)"
        case .pinned(let count):
            return "\(String(localized: "ピン留め")) \(count)"
        case .column(let label, let count):
            return "\(label) \(count)"
        case .group(let label, let count):
            return withSidebarWaiting("\(label) \(count)", node)
        case .machine(let fleetID):
            return withSidebarWaiting(fleet.machines[fleetID].map { machineName(fleetID: fleetID, state: $0) } ?? fleetID, node)
        case .board(let machine, let id):
            return withSidebarWaiting(fleet.board(id: id, on: machine)?.name ?? id, node)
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

    /// 読み上げの名前に、見出しに出している対応待ちの数（`waitingMark`）を足す
    private func withSidebarWaiting(_ label: String, _ node: SidebarOutlineNode) -> String {
        let waiting = node.waitingMark
        return waiting > 0 ? [label, String(localized: "対応待ち\(waiting)件")].joined(separator: "、") : label
    }

    /// 行の右の数（List の `.badge` の数）。数の無い行と 0 は nil。`waiting` は対応待ちの数（橙）
    func sidebarOutlineCount(_ node: SidebarOutlineNode) -> (value: Int, waiting: Bool)? {
        let value: Int
        switch node.kind {
        case .overview(let waiting):
            return waiting > 0 ? (waiting, true) : nil
        case .lead(let count), .pinned(let count), .column(_, let count), .group(_, let count):
            value = count
        case .board(let machine, let id):
            // 数は進行中のタスク
            guard let board = fleet.board(id: id, on: machine), let state = fleet.machineState(for: machine) else { return nil }
            value = board.openTaskCount(state.tasks.values)
        case .unassigned(let machine):
            let contents = unassigned(on: machine)
            value = contents.sessions.rows.count + contents.schedules.count
        case .machine, .task, .note, .noMachine, .settings:
            return nil
        }
        return value > 0 ? (value, false) : nil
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
