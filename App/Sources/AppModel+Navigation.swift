import Foundation
import TaskboardKit
#if os(iOS)
import UIKit
#endif

/// 画面の行き先。サイドバー・パレット・メニュー・通知・`taskboard://` の URL・debug の口が、どれも `AppModel.navigate(to:)` を通る
enum Destination: Hashable {
    /// すべての案件
    case overview
    case board(machine: MachineID, id: String)
    /// タスクを開く。`doc` はその文書も開き、`focus` は札（iPhone は積む画面）で選ぶ。
    /// `revealBoard` なら全体のボードをその案件までスクロールする（カードを押したときは、見ている位置のままにする）。
    /// `revealSidebar` が false なら、サイドバーの木をそのタスクまで開いて送らない（lead・ピン留めの組の行から開いたとき）
    case task(TaskKey, doc: DocKey? = nil, focus: ConversationKey? = nil, revealBoard: Bool = true, revealSidebar: Bool = true)
    /// 文書を開く（そのタスクの画面に移ってから）
    case doc(DocKey)
    /// 会話を開く。置き場の画面でその会話を選ぶ
    case conversation(ConversationKey)
    /// PR を開く。結んだタスクがあればその画面の PR の欄、無ければ PR を取ったマシンのタスクなしの画面
    case pullRequest(url: String)
    /// オーケストレーターの画面。マシンが無ければ送り先のマシン（`orchestratorMachine`）
    case orchestrator(MachineID?, focus: ConversationKey? = nil)
    /// マシンのタスクなしの画面
    case unassigned(MachineID, focus: ConversationKey? = nil)
    /// 設定。Mac は ⌘, の設定ウィンドウ、iPad はサイドバーの「設定」、iPhone は「設定」タブ
    case settings(SettingsSection)

    init(_ link: TaskboardLink) {
        switch link {
        case .pullRequest(let url): self = .pullRequest(url: url)
        case .orchestrator(let machine): self = .orchestrator(machine)
        case .conversation(let key): self = .conversation(key)
        case .boards: self = .overview
        case .board(let machine, let id): self = .board(machine: machine, id: id)
        case .task(let key, let doc): self = .task(key, doc: doc.map { DocKey(machine: key.machine, id: $0) })
        case .unassigned(let machine): self = .unassigned(machine)
        }
    }
}

extension Destination {
    /// `nav.open` の記録に書く行き先の種類
    var logName: String {
        switch self {
        case .overview: "overview"
        case .board: "board"
        case .task: "task"
        case .doc: "doc"
        case .conversation: "conversation"
        case .pullRequest: "pull_request"
        case .orchestrator: "orchestrator"
        case .unassigned: "unassigned"
        case .settings: "settings"
        }
    }

    var logMachine: MachineID? {
        switch self {
        case .overview, .pullRequest, .settings: nil
        case .board(let machine, _), .unassigned(let machine, _): machine
        case .task(let key, _, _, _, _): key.machine
        case .doc(let key): key.machine
        case .conversation(let key): key.machine
        case .orchestrator(let machine, _): machine
        }
    }
}

/// 画面を開いた経路。`nav.open` の記録に残し、経路ごとの手数を数える
enum NavigationSource: String {
    case sidebar
    case board
    case palette
    /// キーボードのショートカットとメニュー
    case key
    case notification
    /// 受信箱と［次の入力待ちへ移動］
    case attention
    /// 画面の中のボタンとリンク
    case link
    /// 起票・fork・紐づけなどの操作の後に、アプリが移る
    case app
    /// 外から開いた `taskboard://` の URL
    case url
    /// 戻る・進む
    case history
    case debug
}

/// 会話を並べる画面（札の並びを持つ画面）
enum SessionScope: Hashable {
    case task(TaskKey)
    case orchestrator(MachineID)
    case unassigned(MachineID)

    var machine: MachineID {
        switch self {
        case .task(let key): key.machine
        case .orchestrator(let machine), .unassigned(let machine): machine
        }
    }

    var home: SessionHome {
        switch self {
        case .task(let key): .task(key.number)
        case .orchestrator: .orchestrator
        case .unassigned: .unassigned
        }
    }

    init(_ home: SessionHome, on machine: MachineID) {
        switch home {
        case .task(let number): self = .task(TaskKey(machine: machine, number: number))
        case .orchestrator: self = .orchestrator(machine)
        case .unassigned: self = .unassigned(machine)
        }
    }
}

/// 画面を開いたときに札で選ぶもの（`AppModel.sessionFocus`）。`beside` ならタスク画面の右に 2 つ目として並べる
struct SessionFocus: Hashable {
    let scope: SessionScope
    let item: ConversationKey
    var beside = false
}

/// 画面の移り方（サイドバー・iPhone のタブとスタック・`taskboard://` の URL）
extension AppModel {
    /// iPhone の殻（根の一覧とスタック）を使う端末か。札で選ぶか画面に積むかもこれで分ける（`RootView`）
    static var isPhone: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    /// 行き先へ移る。行き先ごとに、開いていたタスク（と文書）のどれを閉じるかはこの中で決める
    func navigate(to destination: Destination, from source: NavigationSource) {
        logNavigation(destination, from: source)
        route(to: destination)
    }

    func logNavigation(_ destination: Destination, from source: NavigationSource) {
        eventLog.record(AppEvent(at: Date(), type: "nav.open", id: String(UUID().uuidString.prefix(8)).lowercased(), machine: destination.logMachine?.rawValue, mode: source.rawValue, stage: destination.logName))
    }

    /// 画面の中で会話を選び替えた（札・⌃Tab）。`via` は `pill`・`beside`（右に並べる）・`key`
    func logConversationSelect(_ key: ConversationKey, via: String) {
        eventLog.record(AppEvent(
            at: Date(), type: "conversation.select", id: String(UUID().uuidString.prefix(8)).lowercased(), machine: key.machine.rawValue, pane: key.id, mode: via))
    }

    private func route(to destination: Destination) {
        switch destination {
        case .overview:
            closeTask()
            sidebar = .overview
            showPhone(.overview)
        case .board(let machine, let id):
            // 案件を選び直したのにパネルが前のタスクのまま残らないよう、開いていたタスクは閉じる
            closeTask()
            sidebar = .board(machine: machine, id: id)
            revealInSidebar(machine, board: id)
            showPhone(sidebar)
        case .task(let key, let doc, let focus, let revealBoard, let revealSidebar):
            openTask(key, revealBoard: revealBoard, revealSidebar: revealSidebar)
            if let doc { openDoc = doc }
            if let focus { self.focus(focus, in: .task(key)) } else { showPhoneTask(key) }
        case .doc(let key):
            if let doc = fleet.document(for: key) {
                let task = TaskKey(machine: doc.machine, number: doc.taskNumber)
                openTask(task, revealBoard: true)
                showPhoneTask(task)
            }
            openDoc = key
        case .conversation(let key):
            open(key, in: conversationScope(for: key))
        case .pullRequest(let url):
            if let task = tasks(linkedTo: url).first {
                route(to: .task(task.id))
            } else if let machine = (fleet.machinesFetching(url: url) + fleet.machines.values.compactMap { $0.machine?.id }).first {
                route(to: .unassigned(machine))
            } else {
                return
            }
            show(pr: url)
        case .orchestrator(let machine, let focus):
            // 動いていても止まっていても同じ画面で、止まっていれば画面の［起動］から起こす。iPhone は根の上に積む
            guard let machine = machine ?? orchestratorMachine else { return }
            closeTask()
            sidebar = .orchestrator(machine: machine)
            showPhone(sidebar)
            if let focus { self.focus(focus, in: .orchestrator(machine)) }
        case .unassigned(let machine, let focus):
            closeTask()
            sidebar = .unassigned(machine: machine)
            showPhone(sidebar)
            if let focus { self.focus(focus, in: .unassigned(machine)) }
        case .settings(let section):
            settingsSection = section
            #if os(macOS)
            settingsWindowRequests += 1
            #else
            closeTask()
            sidebar = .settings
            if Self.isPhone { showPhone(.settings) }
            // 狭い幅の設定は区分の一覧から押して開くので、開く区分を積む（iPhone と、狭い iPad）。`showPhone` が外すので後に入れる
            compactSettingsSection = section
            #endif
        }
    }

    private func open(_ item: ConversationKey, in scope: SessionScope) {
        switch scope {
        case .task(let task): route(to: .task(task, focus: item))
        case .orchestrator(let machine): route(to: .orchestrator(machine, focus: item))
        case .unassigned(let machine): route(to: .unassigned(machine, focus: item))
        }
    }

    /// 本文の `taskboard://…` の文字に出す行き先の名前（`TaskboardLinkText`）。タスクは「#番号 題」、文書は題、会話と案件は画面に出す名前
    func linkTitle(_ link: TaskboardLink) -> String? {
        switch link {
        case .task(let key, let doc):
            if let doc, let document = fleet.document(for: DocKey(machine: key.machine, id: doc)) { return document.displayTitle }
            return fleet.task(for: key).map(SessionGuidance.title(task:))
        case .conversation(let key): return fleet.conversation(for: key)?.displayTitle
        case .board(let machine, let id): return fleet.board(id: id, on: machine)?.name
        case .pullRequest, .orchestrator, .boards, .unassigned: return nil
        }
    }

    /// `taskboard://…` の遷移（通知・DebugServer）。開いていた起票と起動のシートは閉じる
    func open(_ url: URL, from source: NavigationSource) {
        guard let link = TaskboardLink(url: url) else { return }
        newTaskSheet = nil
        launchSheet = nil
        navigate(to: Destination(link), from: source)
    }

    /// 画面の中で選ぶ会話。iPhone は画面の上に積み、Mac と iPad は札で選ぶ
    func focus(_ item: ConversationKey, in scope: SessionScope) {
        if Self.isPhone {
            phoneTaskItem = item
        } else {
            sessionFocus = SessionFocus(scope: scope, item: item)
        }
    }

    /// タスクを開く。サイドビューならそのボードをサイドバーで選び、詳細にタスクを出す。別のタスクなら開いていた文書は閉じる
    private func openTask(_ key: TaskKey, revealBoard: Bool, revealSidebar: Bool = true) {
        cursorTask = key
        if let task = fleet.task(for: key) {
            markRead(task)
            // 受信箱・通知・ボード・キーから開くと、サイドバーの木はそのタスクの案件を開いてその行まで送る（lead・ピン留めの組の行から開いたときは送らない）
            if revealSidebar { revealInSidebar(key.machine, board: task.boardID, task: task) }
            let item = SidebarItem.board(machine: key.machine, id: task.boardID)
            // 中央・全面ではボードがタスクに隠れるので、裏の画面は替えない。閉じると開く前の画面に戻る
            if taskPresentation == .side {
                // 「すべての案件」を見ているときは、全部を出したままその案件まで送る（開いたカードの案件だけに絞らない）。
                // 案件を選んでいるときはその案件だけを出し、送らない（選び直した直後の面は、描き終わる前に送るとサイドバーの分を数えずに止まった）
                if sidebar == .overview {
                    if revealBoard { overviewScrollTarget = "\(key.machine.rawValue)/\(task.boardID)" }
                } else if sidebar != item {
                    sidebar = item
                }
            }
            showPhone(item)
        }
        if selectedTask != key { openDoc = nil }
        selectedTask = key
    }

    func closeTask() {
        selectedTask = nil
        openDoc = nil
        phoneShowsTaskScreen = false
    }

    func closeDoc() {
        openDoc = nil
    }

    /// iPhone の一覧の行を押したとき。会話のあるタスクは主の会話を、無ければタスクの画面を積む。戻ると一覧
    func openFromPhoneList(_ task: BoardTask) {
        logNavigation(.task(task.id, revealBoard: false), from: .sidebar)
        markRead(task)
        if selectedTask != task.id { openDoc = nil }
        selectedTask = task.id
        showPhoneTask(task.id)
    }

    /// iPhone で開いたタスクの積み方。このタスクの会話を出していればそのまま、主の会話（札の先頭）があればそれを、無ければタスクの画面を積む
    private func showPhoneTask(_ key: TaskKey) {
        guard Self.isPhone, phoneTaskItem == nil else { return }
        if let task = fleet.task(for: key), let main = taskSessions(for: task).rows.first?.conversation.key {
            phoneShowsTaskScreen = false
            phoneTaskItem = main
        } else {
            phoneShowsTaskScreen = true
        }
    }

    /// 会話が結ばれた、今あるタスク
    func taskKey(of conversation: Conversation) -> TaskKey? {
        guard let number = conversation.taskNumber else { return nil }
        let key = TaskKey(machine: conversation.machine, number: number)
        return fleet.task(for: key) == nil ? nil : key
    }

    /// iPhone のスタックの中身。根の上に積んだ案件・オーケストレーター・タスクなし、開いているタスクの画面（`phoneShowsTaskScreen` のとき）、そこから開いた会話の順に積む。
    /// 会話のあるタスクは、タスクの画面を挟まずに会話を積む（タスクは `selectedTask` に開いたまま）
    var phoneTaskRoutes: [PhoneRoute] {
        get {
            var routes = phoneTaskPath.map(PhoneRoute.item)
            if let selectedTask, phoneShowsTaskScreen { routes.append(.task(selectedTask)) }
            if let phoneTaskItem { routes.append(.conversation(phoneTaskItem)) }
            return routes
        }
        set {
            phoneTaskPath = newValue.compactMap { if case .item(let item) = $0 { item } else { nil } }
            let task = newValue.lazy.compactMap { if case .task(let key) = $0 { key } else { nil } }.last
            let conversation = newValue.lazy.compactMap { if case .conversation(let key) = $0 { key } else { nil } }.last
            if let task {
                if selectedTask != task { selectedTask = task }
                phoneShowsTaskScreen = true
            } else if conversation == nil {
                closeTask()
            } else {
                phoneShowsTaskScreen = false
            }
            // 開いているタスクが替わると `selectedTask` が積んだ画面を外すので、その後に入れる
            phoneTaskItem = conversation
        }
    }

    /// iPhone でその項目を開く。根に出している案件はそのまま根に戻り、ほかは根の上に積む。設定はシート
    func showPhone(_ item: SidebarItem) {
        compactSettingsSection = nil
        switch item {
        case .settings:
            phoneSettingsOpen = true
        case .overview:
            phoneSettingsOpen = false
            phoneTaskPath = []
        case .board, .orchestrator, .unassigned:
            phoneSettingsOpen = false
            phoneTaskPath = item == phoneScope ? [] : [item]
        }
    }

    /// iPhone の根に出す案件を替える（右下のボタンの長押し・題のメニュー）。積んでいた画面は閉じる
    func switchPhoneScope(to item: SidebarItem) {
        phoneScope = item
        closeTask()
        phoneTaskPath = []
    }
}

/// 戻る・進む（Mac・iPad のツールバーと［移動］のメニュー）。履歴は経路ごとに書かず、`RootView` が今の場所の変化を渡す
extension AppModel {
    /// 今の画面の場所。会話は今の画面に属するもの（開いているタスクの会話、タスクを開いていなければそのマシンのオーケストレーター・タスクなしの会話）だけを数える
    var currentPlace: NavigationPlace {
        NavigationPlace(sidebar: sidebar, task: selectedTask, doc: openDoc, conversation: shownConversation.flatMap { key in
            if let selectedTask {
                return fleet.conversation(for: key).flatMap(taskKey(of:)) == selectedTask ? key : nil
            }
            switch sidebar {
            case .orchestrator(let machine), .unassigned(let machine): return key.machine == machine ? key : nil
            case .overview, .board, .settings: return nil
            }
        })
    }

    func placeChanged() {
        guard !Self.isPhone else { return }
        historyRecording?.cancel()
        historyRecording = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            let place = currentPlace
            if let restored = historyRestoredAt, Date().timeIntervalSince(restored) < 1.5 {
                history.settle(place)
            } else {
                history.record(place)
            }
        }
    }

    /// 項目は常に有効なので、行き先が無ければ何もしない（`BoardCommands`）
    func goBack(from source: NavigationSource) {
        guard let place = history.goBack(where: isReachable) else { return }
        restore(place, from: source)
    }

    func goForward(from source: NavigationSource) {
        guard let place = history.goForward(where: isReachable) else { return }
        restore(place, from: source)
    }

    private func isReachable(_ place: NavigationPlace) -> Bool {
        if let task = place.task, fleet.task(for: task) == nil { return false }
        if case .board(let machine, let id) = place.sidebar, fleet.board(id: id, on: machine) == nil { return false }
        return true
    }

    private func restore(_ place: NavigationPlace, from source: NavigationSource) {
        historyRecording?.cancel()
        historyRestoredAt = Date()
        shownConversation = place.conversation
        if let task = place.task {
            // 「すべての案件」から開いたタスクは、サイドバーを案件に替えずに開く（`openTask`）
            sidebar = place.sidebar
            let destination = Destination.task(task, doc: place.doc, focus: place.conversation)
            logNavigation(destination, from: source)
            route(to: destination)
            if place.doc == nil { openDoc = nil }
            return
        }
        let destination: Destination = switch place.sidebar {
        case .overview: .overview
        case .board(let machine, let id): .board(machine: machine, id: id)
        case .orchestrator(let machine): .orchestrator(machine, focus: place.conversation)
        case .unassigned(let machine): .unassigned(machine, focus: place.conversation)
        case .settings: .settings(settingsSection)
        }
        logNavigation(destination, from: source)
        route(to: destination)
    }
}
