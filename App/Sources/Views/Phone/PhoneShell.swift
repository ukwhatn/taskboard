#if os(iOS)
import SwiftUI
import TaskboardKit

/// iPhone の殻。根に今の案件（`AppModel.phoneScope`）の画面を置き、通知・一覧から開いた案件・タスク・会話をその上に積む。
/// 設定は上のバーの左からシートで、文書はどの画面からもシートで開く
struct PhoneShell: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.phoneTaskRoutes) {
            PhoneHome()
                .navigationDestination(for: PhoneRoute.self) { route in
                    // 会話の画面（オーケストレーターを含む）の右端のなぞりは、発言の一覧が受ける（`ConversationView`）
                    switch route {
                    case .item(.board(let machine, let id)):
                        PhoneBoardScreen(machine: machine, id: id).phoneNavigatorEdge().phoneNavigatorButton()
                    case .item(.orchestrator(let machine)):
                        OrchestratorScreen(machine: machine).phoneNavigatorButton()
                    case .item(.unassigned(let machine)):
                        UnassignedScreen(machine: machine).phoneNavigatorEdge().phoneNavigatorButton()
                    case .item:
                        EmptyView()
                    case .task(let key):
                        TaskDetailScreen(key: key).phoneNavigatorEdge().phoneNavigatorButton()
                    case .conversation(let key):
                        ConversationView(key: key, feed: model.conversationFeed(for: key)).id(key).phoneNavigatorButton()
                    }
                }
        }
        .phoneDrawer(isOpen: $model.phoneNavigatorOpen, pull: $model.phoneNavigatorPull) { close in PhoneNavigator(close: close) }
        // 通知・URL から移ったときも、移った先を隠さないよう閉じる
        .onChange(of: model.phoneTaskRoutes) { _, _ in model.phoneNavigatorOpen = false }
        .modifier(FailureBanner())
        .sheet(isPresented: $model.phoneSettingsOpen) { PhoneSettingsSheet() }
        // 文書の切り替えでシートを出し直さないよう、出すかどうかだけを Bool で持ち、中身が開いている文書を読む
        .sheet(isPresented: docSheetShown) {
            NavigationStack {
                if let task = model.selectedTask { DocumentSheetContent(task: task) }
            }
        }
    }

    private var docSheetShown: Binding<Bool> {
        Binding(
            get: { model.selectedTask.flatMap(model.openDoc(in:)) != nil },
            set: { if !$0 { model.closeDoc() } })
    }
}

/// 根の画面。題は今の案件で、押すと切り替えのメニュー。右下のボタンは押すと起票、長押しで切り替えの一覧
private struct PhoneHome: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let scope = model.phoneScope
        content(scope)
            .contentMargins(.bottom, PhoneMetrics.actionButtonClearance, for: .scrollContent)
            .navigationTitle(model.phoneScopeTitle(scope))
            .navigationSubtitle(model.phoneScopeSubtitle(scope))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu { PhoneScopeMenuItems() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("設定", systemImage: "gearshape") { model.phoneSettingsOpen = true }
                }
            }
            .phoneNavigatorButton()
            // 右下のボタンの縁を右端の帯が覆わないよう、切り替えの一覧より先に付ける
            .phoneNavigatorEdge()
            .overlay { PhoneScopeSwitcher() }
    }

    @ViewBuilder
    private func content(_ scope: SidebarItem) -> some View {
        switch scope {
        case .board(let machine, let id):
            PhoneBoardScreen(machine: machine, id: id)
        case .unassigned(let machine):
            UnassignedScreen(machine: machine).id(machine)
        case .overview, .orchestrator, .settings:
            PhoneTaskList()
        }
    }
}

private struct PhoneSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SettingsView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } }
                }
        }
    }
}

// MARK: 案件の切り替え

/// 切り替えの一覧の 1 台分。マシンが 1 台なら名前を出さない
struct PhoneScopeGroup: Identifiable {
    let id: String
    let name: String?
    let boards: [(item: SidebarItem, name: String)]
    let unassigned: SidebarItem?
    let orchestrator: SidebarItem?
}

extension AppModel {
    var phoneScopeGroups: [PhoneScopeGroup] {
        let many = orderedMachines.count > 1
        return orderedMachines.compactMap { machine in
            guard let id = machine.state.machine?.id else { return nil }
            return PhoneScopeGroup(
                id: machine.id, name: many ? machineName(fleetID: machine.id, state: machine.state) : nil,
                boards: orderedBoards(machine.state, fleetID: machine.id).map { (SidebarItem.board(machine: $0.machine, id: $0.id), $0.name) },
                unassigned: .unassigned(machine: id),
                orchestrator: orchestratorRow(on: id) == nil ? nil : .orchestrator(machine: id))
        }
    }

    func phoneScopeTitle(_ item: SidebarItem) -> String {
        switch item {
        case .board(let machine, let id): fleet.board(id: id, on: machine)?.name ?? String(localized: "案件")
        case .unassigned: String(localized: "タスクなし")
        case .orchestrator: String(localized: "オーケストレーター")
        case .overview, .settings: String(localized: "すべての案件")
        }
    }

    /// 題の下のマシン名（マシンが 2 台以上のときだけ）
    func phoneScopeSubtitle(_ item: SidebarItem) -> String {
        guard orderedMachines.count > 1 else { return "" }
        switch item {
        case .board(let machine, _), .unassigned(let machine), .orchestrator(let machine): return machineName(machine)
        case .overview, .settings: return ""
        }
    }

    /// 切り替えの一覧で選んだ行。オーケストレーターは会話の画面なので根にせず上に積み、ほかは根を替える
    func choosePhoneScope(_ item: SidebarItem) {
        if case .orchestrator(let machine) = item {
            navigate(to: .orchestrator(machine), from: .sidebar)
        } else {
            switchPhoneScope(to: item)
        }
    }
}

/// 上のバーの題のメニュー。長押しの一覧と同じ行き先（指でなぞれない場合の経路を兼ねる）
private struct PhoneScopeMenuItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = model.phoneScope
        Button {
            model.choosePhoneScope(.overview)
        } label: {
            Label("すべての案件", systemImage: current == .overview ? "checkmark" : "square.grid.2x2")
        }
        ForEach(model.phoneScopeGroups) { group in
            Section {
                ForEach(group.boards, id: \.item) { board in
                    Button {
                        model.choosePhoneScope(board.item)
                    } label: {
                        Label(board.name, systemImage: current == board.item ? "checkmark" : "rectangle.split.3x1")
                    }
                }
                if let item = group.unassigned {
                    Button { model.choosePhoneScope(item) } label: {
                        Label("タスクなし", systemImage: current == item ? "checkmark" : "tray")
                    }
                }
                if let item = group.orchestrator {
                    Button { model.choosePhoneScope(item) } label: { Label("オーケストレーター", systemImage: "sparkles") }
                }
            } header: {
                if let name = group.name { Text(verbatim: name) }
            }
        }
    }
}

/// 切り替えの一覧の行の位置と、指の位置を測る座標の名前
private let switcherSpace = "phoneScopeSwitcher"

/// 右下のボタンと、長押しで開く案件の切り替えの一覧。
/// 長押ししたまま指をずらすと指の下の行を選び、離すとその行へ切り替える。一覧の外で離すと閉じ、ボタンの上で離すと開いたまま残して押して選べる
private struct PhoneScopeSwitcher: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageInset) private var inset
    @State private var highlighted: SidebarItem?
    @State private var frames: [SidebarItem: CGRect] = [:]
    /// 行の印の幅（文字の大きさの設定に合わせて伸ばす）
    @ScaledMetric(relativeTo: .body) private var symbolWidth = HitTarget.size / 2
    /// 一覧の幅（文字の大きさに合わせて伸ばし、画面の幅で止める）
    @ScaledMetric(relativeTo: .body) private var listWidth = PhoneMetrics.switcherWidth

    var body: some View {
        let open = model.phoneScopeSwitcherOpen
        ZStack(alignment: .bottomTrailing) {
            if open {
                Color.black.opacity(0.2)
                    .ignoresSafeArea()
                    .onTapGesture { close() }
                    .accessibilityHidden(true)
                list
                    .padding(.horizontal, inset)
                    .padding(.bottom, PhoneMetrics.actionButton + Space.section)
                    .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
            }
            actionButton
                .padding(.trailing, inset)
                .padding(.bottom, Space.block)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .coordinateSpace(.named(switcherSpace))
        .animation(.snappy(duration: 0.2), value: open)
        .sensoryFeedback(.selection, trigger: highlighted) { _, new in new != nil }
        .sensoryFeedback(.impact(weight: .medium), trigger: open) { _, new in new }
        .accessibilityAction(.escape) { close() }
    }

    private var actionButton: some View {
        let press = LongPressGesture(minimumDuration: PhoneMetrics.switcherPress)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(switcherSpace)))
            .onChanged { value in
                guard case .second(true, let drag) = value else { return }
                if !model.phoneScopeSwitcherOpen {
                    highlighted = nil
                    model.phoneScopeSwitcherOpen = true
                }
                if let drag { highlighted = item(at: drag.location) }
            }
            .onEnded { value in
                guard case .second(true, let drag) = value else { return }
                if let drag, let item = item(at: drag.location) {
                    choose(item)
                } else if let drag, hypot(drag.translation.width, drag.translation.height) > PhoneMetrics.switcherDismissDistance {
                    close()
                } else {
                    highlighted = nil
                }
            }
        let tap = TapGesture().onEnded {
            if model.phoneScopeSwitcherOpen { close() } else { model.startNewTask() }
        }
        return Image(systemName: model.phoneScopeSwitcherOpen ? "xmark" : "plus")
            .font(.title2.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: PhoneMetrics.actionButton, height: PhoneMetrics.actionButton)
            .background(Color.accentColor, in: Circle())
            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
            .contentShape(Circle())
            .gesture(press.exclusively(before: tap))
            .accessibilityElement()
            .accessibilityLabel(model.phoneScopeSwitcherOpen ? "閉じる" : "タスクを追加")
            .accessibilityHint("長押しすると案件を切り替えます")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if model.phoneScopeSwitcherOpen { close() } else { model.startNewTask() } }
            .accessibilityAction(named: "案件を切り替える") { model.phoneScopeSwitcherOpen = true }
    }

    private var list: some View {
        let current = model.phoneScope
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                row(.overview, title: String(localized: "すべての案件"), symbol: "square.grid.2x2", current: current)
                ForEach(model.phoneScopeGroups) { group in
                    if let name = group.name {
                        Text(verbatim: name)
                            .textRole(.caption)
                            .lineLimit(1)
                            .padding(.horizontal, Space.block)
                            .padding(.top, Space.block)
                            .padding(.bottom, Space.inline)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Divider().padding(.vertical, Space.inline)
                    }
                    ForEach(group.boards, id: \.item) { board in
                        row(board.item, title: board.name, symbol: "rectangle.split.3x1", current: current)
                    }
                    if let item = group.unassigned {
                        row(item, title: String(localized: "タスクなし"), symbol: "tray", current: current)
                    }
                    if let item = group.orchestrator {
                        row(item, title: String(localized: "オーケストレーター"), symbol: "sparkles", current: current)
                    }
                }
            }
            .padding(Space.inline)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.bottom)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: listWidth)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Radius.card))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }

    private func row(_ item: SidebarItem, title: String, symbol: String, current: SidebarItem) -> some View {
        let selected = item == current
        let lit = item == highlighted
        return HStack(spacing: Space.row) {
            Image(systemName: symbol).foregroundStyle(lit ? Color.white : .secondary).frame(width: symbolWidth)
            Text(verbatim: title).lineLimit(1)
            Spacer(minLength: 0)
            if selected {
                Image(systemName: "checkmark").foregroundStyle(lit ? Color.white : Color.accentColor).accessibilityHidden(true)
            }
        }
        .foregroundStyle(lit ? Color.white : Color.primary)
        .padding(.horizontal, Space.row)
        .frame(maxWidth: .infinity, minHeight: PhoneMetrics.switcherRow, alignment: .leading)
        .background(lit ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: Radius.control))
        .contentShape(Rectangle())
        .onTapGesture { choose(item) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(switcherSpace)) } action: { frames[item] = $0 }
        .onDisappear { frames[item] = nil }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { choose(item) }
    }

    private func item(at point: CGPoint) -> SidebarItem? {
        frames.first { $0.value.contains(point) }?.key
    }

    private func choose(_ item: SidebarItem) {
        close()
        model.choosePhoneScope(item)
    }

    private func close() {
        highlighted = nil
        model.phoneScopeSwitcherOpen = false
    }
}
#endif
