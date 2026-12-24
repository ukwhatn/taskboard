import SwiftUI
import TaskboardKit

/// Mac / iPad のサイドバー。上に「すべての案件」、その下にマシン → 案件 → 列 → タスクの 1 本の木と、マシンごとのタスクなし。
/// マシンと案件はドラッグで並べ替え、マシン・案件・列は畳める（並びと畳みはこの端末に保存）。
/// Mac の設定は ⌘, の設定ウィンドウにあるので、ここには置かない
struct OverviewSidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        sidebar
            .toolbar {
                #if os(iOS)
                // Mac は ⌘K とメニューから開くので、指で開く入口は iPad にだけ置く
                ToolbarItem {
                    Button("検索", systemImage: "magnifyingglass") { model.paletteOpen = true }
                }
                #endif
                ToolbarItem { SidebarArrangementMenu() }
            }
    }

    /// Mac は NSOutlineView（`SidebarOutlineView`）、iPad は UICollectionView（`SidebarCollection`）を直接扱う。List では開閉・行の同一性・ドラッグをアプリから扱えなかった
    private var sidebar: some View {
        let roots = model.sidebarOutline()
        #if os(macOS)
        return SidebarOutlineView(model: model, roots: roots, selection: model.sidebarOutlineSelection, scroll: model.sidebarScrollTarget)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ModPlace(request: ModRequest(component: "SidebarBottom"), insets: EdgeInsets(top: Space.row, leading: Space.block, bottom: Space.block, trailing: Space.block))
            }
        #else
        return SidebarCollection(model: model, roots: roots, selection: model.sidebarOutlineSelection, scroll: model.sidebarScrollTarget)
        #endif
    }
}

/// サイドバーの右上の「並べ方」。分け方と並び順を選ぶ（この端末に保存）
struct SidebarArrangementMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Menu {
            Picker("分け方", selection: $model.sidebarArrangement.grouping) {
                ForEach(SidebarArrangement.Grouping.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("並び順", selection: $model.sidebarArrangement.order) {
                ForEach(SidebarArrangement.Order.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("並べ方", systemImage: "line.3.horizontal.decrease.circle")
        }
        .help("並べ方")
    }
}

/// 接続先が 1 つも無いときの行。サイドバーの木と iPhone の一覧に出す
struct NoMachineRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            Text("接続先はありません").foregroundStyle(.secondary)
            if let noMachineMessage {
                Text(noMachineMessage).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button("接続先を追加") {
                model.navigate(to: .settings(.connections), from: .sidebar)
                model.addingConnection = .menu
            }
        }
    }

    private var noMachineMessage: String? {
        #if os(macOS)
        model.connectionNote == nil ? nil : String(localized: "このMacのTaskboardに接続できません。Taskboardが起動しているかを確認してください。")
        #else
        nil
        #endif
    }
}

/// 押すと選ぶ行。Mac・iPad はサイドバーの選択（tag）、iPhone は根の上に積む
struct SidebarItemRow<Content: View>: View {
    let item: SidebarItem
    let selectable: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if selectable {
            content.tag(item)
        } else {
            NavigationLink(value: PhoneRoute.item(item)) { content }
        }
    }
}

/// マシンの見出しの行の中身。名前・対応待ちの数・未接続の印と、右にオーケストレーターの印と今の利用枠。
/// マシンの状態（`MachineState`）は渡さない。描き直しのたびに前の入力と比べるので、会話の辞書を丸ごと比べることになる
struct MachineHeaderLabel: View {
    @Environment(AppModel.self) private var model
    let fleetID: String
    let machine: MachineInfo?
    let connected: Bool
    /// 対応待ちのあるタスクの数（畳んでいるときだけ。開いていれば 0 を渡す。`SidebarOutlineNode.waitingMark`）
    let waiting: Int

    var body: some View {
        let name = model.machineName(fleetID: fleetID, fixtureName: machine?.name)
        HStack(spacing: Space.inline) {
            Text(name).fontWeight(.semibold).lineLimit(1)
            SidebarWaitingMark(count: waiting)
            if !connected {
                Image(systemName: "bolt.horizontal.circle").foregroundStyle(.secondary).help("未接続").accessibilityLabel("未接続")
            }
            Spacer(minLength: Space.row)
            if model.showsUpdateMark(fleetID: fleetID, machine: machine), let version = machine?.availableUpdate {
                UpdateMark(version: version)
            }
            if let machine = machine?.id, let row = model.orchestratorRow(on: machine) {
                OrchestratorMark(row: row)
            }
            MachineUsageBars(machine: machine?.id, name: name)
        }
    }
}

/// マシンの見出しの右の、新しいバージョンがある印。押すと、アップデートできる設定の［接続先］を開く
private struct UpdateMark: View {
    @Environment(AppModel.self) private var model
    let version: ReleaseVersion

    var body: some View {
        let label = String(localized: "バージョン\(version.description)にアップデートできます")
        Button {
            model.navigate(to: .settings(.connections), from: .sidebar)
        } label: {
            Image(systemName: "arrow.down.circle")
                .foregroundStyle(.secondary)
                .frame(minWidth: HitTarget.size, minHeight: HitTarget.size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityHint("押すと設定の接続先を開きます")
    }
}

/// マシンの見出しの右の、オーケストレーターの状態の印。押すとオーケストレーターの画面を開く
private struct OrchestratorMark: View {
    @Environment(AppModel.self) private var model
    let row: OrchestratorRow

    var body: some View {
        let title = String(localized: "オーケストレーター")
        Button {
            model.navigate(to: .orchestrator(row.machine), from: .sidebar)
        } label: {
            OrchestratorGlyph(row: row)
                .frame(minWidth: HitTarget.size, minHeight: HitTarget.size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help([title, row.statusLabel].joined(separator: "\n"))
        .accessibilityLabel([title, row.statusLabel].joined(separator: "、"))
        .accessibilityHint("押すとオーケストレーターを開きます")
    }
}

/// マシンの見出しの右クリック（長押し）のメニュー。並べ替え、オーケストレーターの操作（`OrchestratorActions`）と Mac だけ指示のシート、定期起動の追加
struct MachineMenuItems: View {
    @Environment(AppModel.self) private var model
    let fleetID: String
    let machine: MachineID?

    var body: some View {
        let machines = model.orderedMachines.map(\.id)
        if let index = machines.firstIndex(of: fleetID) {
            Button("上へ移動") { model.moveMachines(from: [index], to: index - 1) }.disabled(index == 0)
            Button("下へ移動") { model.moveMachines(from: [index], to: index + 2) }.disabled(index == machines.count - 1)
        }
        if let machine {
            Divider()
            Button("オーケストレーターを開く", systemImage: "text.bubble") { model.navigate(to: .orchestrator(machine), from: .sidebar) }
            if let row = model.orchestratorRow(on: machine) {
                OrchestratorActions(row: row, style: .menu)
            }
            if AppModel.showsOrchestratorSheet {
                Button("メッセージを送信…", systemImage: "text.bubble") { model.orchestratorSheet = AppModel.OrchestratorTarget(machine: machine) }
            }
            if AppModel.canEditSchedules {
                Divider()
                Button("定期起動を追加…", systemImage: "clock.arrow.circlepath") { model.scheduleSheet = ScheduleDraft(machine: machine) }
                    .disabled(!model.canWrite(machine))
            }
            Divider()
            Button("使っていないworktreeを削除…", systemImage: "trash") { model.worktreeCleanup = WorktreeCleanupTarget(machine: machine) }
                .disabled(!model.canWrite(machine))
        }
    }
}

/// 状態の印。動いていれば会話の印、無ければ未起動の印
struct OrchestratorGlyph: View {
    let row: OrchestratorRow

    var body: some View {
        if let conversation = row.conversation {
            StatusGlyph(conversation: conversation)
        } else {
            StatusGlyph(appearance: StatusAppearance(label: row.statusLabel, color: .secondary, symbol: "stop.circle"))
        }
    }
}

/// 案件の行の中身（印・名前・対応待ちの数）。数の札は置き場（サイドバーの木の `SidebarCount`）が付ける
struct BoardRowLabel: View {
    let board: Board
    /// 対応待ちのあるタスクの数（畳んでいるときだけ。開いていれば 0 を渡す。`SidebarOutlineNode.waitingMark`）
    let waiting: Int

    var body: some View {
        Label {
            HStack(spacing: Space.inline) {
                Text(board.name).lineLimit(1)
                SidebarWaitingMark(count: waiting)
            }
        } icon: {
            Image(systemName: "rectangle.grid.2x2")
        }
    }
}

/// タスクの行。1 行目に番号と題、2 行目に札（応答待ち・回答待ち・CI失敗・未読・実行中など。呼び手が `AppModel.rowStatus` で引いて渡す）と委譲先の進み。サイドバーの木の行で、押すと行の選択でタスク画面を開く
/// （行の中にボタンを置かない。押下をボタンが取り、一覧が選択とドラッグを始められない）
struct TaskTreeRow: View {
    @Environment(AppModel.self) private var model
    let task: BoardTask
    let status: TaskRowStatus?
    @State private var hovering: Bool

    /// `hovering` はマウスを載せた形を snapshot test で描くときだけ渡す
    init(task: BoardTask, status: TaskRowStatus?, hovering: Bool = false) {
        self.task = task
        self.status = status
        _hovering = State(initialValue: hovering)
    }

    var body: some View {
        let progress = model.delegateProgress(of: task)
        let selected = model.selectedTask == task.id
        let note = model.statusNote(of: task)
        let badge = [[status?.label, note].compactMap { $0 }.joined(separator: " · "), progress?.label ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        let progressText = progress.map { String(localized: "委譲先\($0.total)件中\($0.done)件済み") }
        let background = model.runningBackgroundTasks(of: task)
        let values = model.mods.render(ModRequest(component: "SidebarTask", task: AppModel.modID(task.id)))?.values
        let backgroundText = background > 0 ? StatusAppearance.backgroundTasks(background).label : nil
        Label {
            // タイトル行と状態の行。状態（札と委譲先の進み）は幅によらず題の下に置く
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Space.inline) {
                    Text(verbatim: values?.text("title") ?? "#\(task.number) \(task.title)")
                        .lineLimit(1)
                        .fontWeight(selected ? .semibold : nil)
                        .foregroundStyle(values?.color("color").map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
                    if let suffix = values?.text("suffix") { Text(verbatim: suffix).font(.caption).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1) }
                    BackgroundTasksGlyph(count: background)
                    #if os(macOS)
                    Spacer(minLength: 0)
                    // マウスを載せたときの操作の置き場。載せている間だけ幅を取り、ほかのときは題に全幅を使わせる（高さは常に取り、行の高さは動かさない）
                    TaskRowHoverActions.placeholder
                        .frame(width: hovering ? nil : 0)
                        .anchorPreference(key: TaskRowActionSlot.self, value: .bounds) { $0 }
                    #endif
                }
                if !badge.isEmpty {
                    Text(verbatim: badge)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Group {
                if let icon = values?.text("icon") {
                    Image(systemName: icon).foregroundStyle(values?.color("color") ?? .secondary)
                } else {
                    TaskRowGlyph(status: status)
                }
            }
                #if os(iOS)
                // iPad の List の sidebar は、状態の丸を行頭のほかの印のように大きくしない
                .imageScale(.medium)
                #endif
        }
        .contentShape(Rectangle())
        #if os(macOS)
        // ほかの操作はホバーで出す（右クリックと同じ中身。会話が 1 つなら［終了］も）
        .overlayPreferenceValue(TaskRowActionSlot.self) { slot in
            if hovering, let slot {
                GeometryReader { proxy in
                    // 縦は題の行に合わせ、横は行の右端に置く
                    let rect = proxy[slot]
                    TaskRowHoverActions(task: task, status: status)
                        .frame(width: proxy.size.width, height: rect.height, alignment: .trailing)
                        .offset(y: rect.minY)
                }
            }
        }
        .onHover { hovering = $0 }
        #endif
        .contextMenu { TaskRowMenuItems(task: task, status: status) }
        .help((["#\(task.number) \(task.title)", status?.label, note, progressText, backgroundText]).compactMap { $0 }.joined(separator: "\n"))
        .accessibilityLabel((["#\(task.number) \(task.title)", status?.label, note, progressText, backgroundText]).compactMap { $0 }.joined(separator: "、"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#if os(macOS)
/// タスクの行にマウスを載せたときの操作。［ピン留め］、会話が 1 つなら［終了］、残りは［⋯］（右クリックと同じメニュー）
struct TaskRowHoverActions: View {
    @Environment(AppModel.self) private var model
    let task: BoardTask
    let status: TaskRowStatus?

    var body: some View {
        let targets = model.endTargets(of: task).conversations
        let pinned = model.pinnedTasks.contains(task.id)
        HStack(spacing: 0) {
            Button { model.setPinned(task, !pinned) } label: {
                Self.target(Self.icon(pinned ? "pin.slash" : "pin"))
            }
            .buttonStyle(.plain)
            .help(pinned ? "ピン留めを外す" : "ピン留め")
            .accessibilityLabel(pinned ? "ピン留めを外す" : "ピン留め")
            if targets.count == 1, let conversation = targets.first, model.canWrite(task.machine) {
                Button { model.close(conversation: conversation.key) } label: {
                    Self.target(Self.icon("xmark.circle"))
                }
                .buttonStyle(.plain)
                .help("会話を終了")
                .accessibilityLabel("会話を終了")
            } else {
                Self.slot
            }
            Menu { TaskRowMenuItems(task: task, status: status) } label: {
                Self.target(Self.icon("ellipsis.circle"))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("タスクの操作")
            .accessibilityLabel("タスクの操作")
        }
        .foregroundStyle(.secondary)
    }

    private static func icon(_ name: String) -> some View {
        Image(systemName: name).imageScale(.medium)
    }

    /// 押せる範囲。横は置き場（`placeholder`）と同じ幅、縦は題の行からはみ出して押せる範囲の最小の高さまで広げる
    private static func target(_ icon: some View) -> some View {
        icon.frame(width: HitTarget.size).frame(minHeight: HitTarget.size).contentShape(Rectangle())
    }

    /// 1 つ分の置き場の幅。操作の数が行ごとに違っても、題の右端の位置を揃える
    private static var slot: some View {
        Color.clear.frame(width: HitTarget.size, height: 0)
    }

    /// 操作と同じ大きさの見えない置き場（題の行の右に取っておく）。高さは印の高さで、題の行を高くしない
    static var placeholder: some View {
        HStack(spacing: 0) {
            ForEach(["pin", "xmark.circle", "ellipsis.circle"], id: \.self) { icon($0).frame(width: HitTarget.size) }
        }
        .hidden()
    }
}

/// 行の中の、操作の置き場の位置
private struct TaskRowActionSlot: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}
#endif

/// タスクの行の右クリック（長押し）のメニュー。開く・既読にする・対応待ちを非表示・判断待ちをすべて閉じる・lead の印と並べ替え・ピン留めと並べ替えと、動いている会話ごとの停止（タスク画面の札と同じ項目）と［すべて終了］。
/// 会話が 2 つ以上あれば、名前ごとのサブメニューにする
struct TaskRowMenuItems: View {
    @Environment(AppModel.self) private var model
    let task: BoardTask
    /// 行の札。自分の番の札のときだけ［対応待ちを非表示］を出す（受信箱を引くのは押したときだけ）
    let status: TaskRowStatus?

    var body: some View {
        Button("開く") { model.navigate(to: .task(task.id, revealBoard: false), from: .sidebar) }
        if model.hasUnread(task) {
            Button("既読にする") { model.markRead(task) }
        }
        if status?.isMine == true {
            Button("対応待ちを非表示", systemImage: "eye.slash") { model.dismiss(model.waitingItems(for: task.id)) }
            if model.canWrite(task.machine) {
                Menu("判断待ちをすべて閉じる", systemImage: "xmark.circle") { JudgmentCloseItems(judgments: model.closableJudgments(for: task.id)) }
            }
        }
        if task.isLead {
            Button("lead を外す") { model.setLead(task, false) }
            moveItems(in: .lead)
        } else {
            Button("lead にする") { model.setLead(task, true) }
        }
        if model.pinnedTasks.contains(task.id) {
            Button("ピン留めを外す") { model.setPinned(task, false) }
            moveItems(in: .pinned)
        } else {
            Button("ピン留め") { model.setPinned(task, true) }
        }
        let rows = model.taskSessions(for: task).rows
        if !rows.isEmpty { Divider() }
        ForEach(rows, id: \.conversation.id) { row in
            if rows.count == 1 {
                ConversationMenuItems(conversation: row.conversation)
            } else {
                Menu { ConversationMenuItems(conversation: row.conversation) } label: { Text(row.conversation.displayTitle) }
            }
        }
        ModMenuItems(place: .task, task: task.id)
        // 1 つだけなら、その行の［終了］と同じになる
        if model.canWrite(task.machine), model.endTargets(of: task).count > 1 {
            Button("すべて終了") { model.requestEndAll(task) }
        }
    }

    /// 組の中での［上へ移動］［下へ移動］。動かすのは同じマシン・案件の段の中だけ（`AppModel.sidebarPeers`）。
    /// 組に出ていない行（終端の列の lead など）と、段が 1 行だけのときは出さない
    @ViewBuilder
    private func moveItems(in group: AppModel.SidebarTaskGroup) -> some View {
        let shown = model.sidebarPeers(of: task, in: group)
        if shown.count > 1, let index = shown.firstIndex(of: task.id) {
            Button("上へ移動", systemImage: "arrow.up") { model.moveSidebarTask(task, in: group, by: -1) }.disabled(index == 0)
            Button("下へ移動", systemImage: "arrow.down") { model.moveSidebarTask(task, in: group, by: 1) }.disabled(index == shown.count - 1)
        }
    }
}

/// マシンと案件の見出しの、中にある対応待ちのタスクの数。タスクの行の自分の番の印と同じ橙で、畳んで中の行が見えないときに分かるようにする
/// （出すのは畳んでいるときだけ。`SidebarOutlineNode.waitingMark`）
struct SidebarWaitingMark: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text("\(Image(systemName: "exclamationmark.circle.fill")) \(count)")
                .monospacedDigit()
                .foregroundStyle(.orange)
            .help("対応待ち\(count)件")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("対応待ち\(count)件")
        }
    }
}

/// タスクの行頭の印。自分の番は橙、未読は青、実行中は緑、どれでもなければ空の丸
struct TaskRowGlyph: View {
    let status: TaskRowStatus?

    var body: some View {
        switch status {
        case nil: StatusGlyph(appearance: StatusAppearance(label: String(localized: "待機"), color: .secondary, symbol: "circle"))
        case .unread: StatusGlyph(appearance: .of(.unread))
        case .running: StatusGlyph(appearance: .of(.running))
        case let status?: StatusGlyph(appearance: StatusAppearance(label: status.label, color: .orange, symbol: "exclamationmark.circle.fill"))
        }
    }
}

/// マシンのタスクなし。中身（タスクに結ばれていない会話・定期起動・PR）があるときだけ出す
struct UnassignedTreeRow: View {
    @Environment(AppModel.self) private var model
    let machine: MachineID
    let selectable: Bool

    var body: some View {
        let contents = model.unassigned(on: machine)
        if !contents.isEmpty {
            let count = contents.sessions.rows.count + contents.schedules.count
            SidebarItemRow(item: .unassigned(machine: machine), selectable: selectable) {
                Label {
                    Text("タスクなし")
                } icon: {
                    Image(systemName: "tray").foregroundStyle(.secondary)
                }
                .badge(count)
            }
        }
    }
}
