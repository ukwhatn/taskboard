import SwiftUI
import TaskboardKit
import UserNotifications

/// mod がアプリに頼んだ操作（`$`）を行う。問いと権限への答え・会話への送信・削除・設定の変更は、頼む口を持たない
/// （mod のファイルは会話のエージェントも書けるので、自分の権限の確認を自分で通せる作りにしない）
extension AppModel {
    func perform(_ operation: ModOperation) {
        let args = operation.args
        switch operation.op {
        case "navigate": navigateFromMod(args)
        case "pane.open":
            if let id = args.text("id"), let layout = HomeLayout(rawValue: id), HomeLayout.standard.contains(layout) {
                closeTask()
                homeLayout = layout
                return
            }
            guard let pane = mods.manifest.panes.first(where: { $0.id == args.text("id") }) else { return }
            openPane(pane, as: args.text("as") ?? "auto")
        case "pane.close":
            if mods.sheet?.id == args.text("id") { mods.sheet = nil }
            if sidePaneID == args.text("id") { sidePaneShown = false }
        case "toast":
            if let text = args.text("text") { inform(text) }
        case "notify": notifyFromMod(title: args.text("title") ?? "", body: args.text("body") ?? "")
        case "effect": mods.effect = ModEffect(kind: args.text("kind") ?? "", props: args)
        case "sound":
            #if os(macOS)
            NSSound(named: args.text("name") ?? "Glass")?.play()
            #endif
        case "openURL":
            // 外のアプリの操作に使える scheme（shortcuts: など）は開かない
            guard let url = args.text("url").flatMap(URL.init(string:)), ExternalLinks.isWeb(url) else { return }
            ExternalLinks.open(url)
        case "copy":
            if let text = args.text("text") { Pasteboard.copy(text) }
        case "newTask":
            guard let board = args.text("board").flatMap(modBoard) ?? newTaskBoard else { return }
            var draft = NewTaskDraft(board: board)
            if let title = args.text("title") { draft.title = title }
            if let note = args.text("note") { draft.note = note }
            if let column = args.text("column"), board.columns.contains(where: { $0.id == column }) { draft.columnID = column }
            newTaskSheet = draft
        case "task.create": createTaskFromMod(args)
        case "task.update": updateTaskFromMod(args)
        case "task.pin":
            if let task = modTask(args) { setPinned(task, args.flag("pinned") != false) }
        case "work.add":
            if let task = modTask(args), let title = args.text("title") { addWorkItem(to: task, title: title) }
        case "work.update":
            guard let task = modTask(args), let id = args.number("id"), let item = fleet.workItems(for: task.id).first(where: { $0.itemID == Int64(id) }) else { return }
            updateWorkItem(item, WorkItemUpdateRequest(title: args.text("title"), state: args.text("state").flatMap(ModWord.workState)))
        default: break
        }
    }

    func modTaskKey(_ id: String) -> TaskKey? {
        guard let slash = id.lastIndex(of: "/"), let number = Int(id[id.index(after: slash)...]) else { return nil }
        return TaskKey(machine: MachineID(rawValue: String(id[..<slash])), number: number)
    }

    func modConversationKey(_ id: String) -> ConversationKey? {
        guard let slash = id.lastIndex(of: "/") else { return nil }
        return ConversationKey(machine: MachineID(rawValue: String(id[..<slash])), id: String(id[id.index(after: slash)...]))
    }

    func modTask(_ args: ModProps) -> BoardTask? { args.text("task").flatMap(modTaskKey).flatMap { fleet.task(for: $0) } }

    private func modBoard(_ id: String) -> Board? {
        guard let slash = id.firstIndex(of: "/") else { return nil }
        return fleet.board(id: String(id[id.index(after: slash)...]), on: MachineID(rawValue: String(id[..<slash])))
    }

    private func navigateFromMod(_ args: ModProps) {
        if let task = args.text("task").flatMap(modTaskKey) {
            navigate(to: .task(task, revealBoard: false), from: .app)
        } else if let conversation = args.text("conversation").flatMap(modConversationKey) {
            navigate(to: .conversation(conversation), from: .app)
        } else if let url = args.text("url").flatMap(URL.init(string:)) {
            open(url, from: .app)
        }
    }

    private func createTaskFromMod(_ args: ModProps) {
        guard let board = args.text("board").flatMap(modBoard) ?? newTaskBoard, let title = args.text("title") else { return }
        let column = args.text("column").flatMap { id in board.columns.first { $0.id == id }?.id } ?? board.defaultColumn?.id ?? ""
        let request = TaskCreateRequest(
            boardID: board.id, columnID: column, title: title, note: args.text("note") ?? "", due: args.text("due"),
            links: args.list("links").compactMap { if case .string(let url) = $0 { url } else { nil } })
        let window = beginAction()
        Task {
            do { _ = try await create(task: request, on: board.machine) } catch { fail("タスクを追加できませんでした", error, in: window) }
        }
    }

    private func updateTaskFromMod(_ args: ModProps) {
        guard let task = modTask(args) else { return }
        let columns = fleet.board(id: task.boardID, on: task.machine)?.columns ?? []
        let column = args.text("column")
        // 無い列の id は送らない（daemon に任せると、列の無いタスクになりうる）
        if let column, !columns.contains(where: { $0.id == column }) { return inform(String(localized: "列「\(column)」はこの案件にありません")) }
        update(
            task: task,
            TaskUpdateRequest(
                title: args.text("title"), note: args.text("note"), columnID: column == task.columnID ? nil : column, due: args.text("due"),
                clearDue: args["due"] == .null))
    }

    private func notifyFromMod(title: String, body: String) {
        guard !AppDefaults.isScratch else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "mod-\(UUID().uuidString)", content: content, trigger: nil))
    }

    // MARK: 画面（Pane）

    /// 画面を開く。`auto` は置き場のとおり（ホームならホームの形、右ならパネル、置き場が無ければシート）
    func openPane(_ pane: ModPane, as style: String) {
        switch style {
        case "sheet": mods.sheet = pane
        case "window": mods.windowRequest = pane.id
        default:
            switch pane.place {
            case .home:
                closeTask()
                homeLayout = .mod(pane.id)
            case .side:
                sidePaneID = pane.id
                sidePaneShown = true
            case .task: showSidePane(.mod)
            case .none: mods.sheet = pane
            }
        }
    }
}
