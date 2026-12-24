import SwiftUI
import TaskboardKit

/// プラットフォームごとの殻。Mac と iPad はサイドバーと中身の 2 列、iPhone は今の案件を根にしたスタック（`PhoneShell`）。
struct RootView: View {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        @Bindable var model = model
        Group {
            #if os(iOS)
            if AppModel.isPhone {
                PhoneShell()
            } else {
                splitView
            }
            #else
            splitView
            #endif
        }
        .modifier(ModWindow())
        .pageInsets()
        .sheet(item: $model.newTaskSheet) { draft in
            NewTaskSheet(draft: draft)
        }
        .sheet(item: $model.renaming) { target in SessionRenameSheet(target: target.conversation) }
        .sheet(item: $model.worktreeCleanup) { target in WorktreeCleanupSheet(machine: target.machine) }
        .sheet(item: $model.newBoardSheet) { draft in NewBoardSheet(draft: draft) }
        .sheet(isPresented: $model.paletteOpen) { CommandPalette() }
        #if os(macOS)
        .sheet(item: $model.orchestratorSheet) { target in OrchestratorSheet(machine: target.machine) }
        .sheet(item: $model.setup) { setup in SetupSheet(setup: setup) }
        #endif
        .sheet(isPresented: $model.shortcutsOpen) { ShortcutOverlay() }
        .sheet(item: $model.scheduleSheet) { draft in ScheduleForm(draft: draft) }
        #if os(macOS)
        .sheet(item: $model.judgmentDeck) { _ in JudgmentSheet() }
        #endif
        #if os(macOS)
        .onAppear { MenuCheckmarks.start(model: model) }
        .onChange(of: model.settingsWindowRequests) { _, _ in openSettings() }
        .onChange(of: model.taskWindowRequest) { _, key in
            guard let key else { return }
            openWindow(value: key)
            model.taskWindowRequest = nil
        }
        .onChange(of: model.docWindowRequest) { _, key in
            guard let key else { return }
            openWindow(value: key)
            model.docWindowRequest = nil
        }
        #endif
    }

    /// Mac / iPad はサイドバーと、全体のボード（か一覧）。タスクはその右（サイド）・全面・中央に開く。
    private var splitView: some View {
        NavigationSplitView {
            OverviewSidebar()
                .navigationSplitViewColumnWidth(min: WindowMetrics.sidebar.min, ideal: WindowMetrics.sidebar.ideal)
        } detail: {
            MinimumFrame(minimum: WindowMetrics.detailColumn) { TaskPresentationHost { detailContent } }
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) { NavigationHistoryButtons() }
                    if let label = model.onlyMachineLabel {
                        ToolbarItem(placement: Self.onlyMachinePlacement) { OnlyMachineBadge(label: label) }
                    }
                }
                #if os(macOS)
                .modifier(ModSidePanel())
                #endif
        }
        .modifier(FailureBanner())
    }

    @ViewBuilder
    private var detailContent: some View {
        switch model.sidebar {
        case .settings:
            // Mac は設定ウィンドウで開くので、ここに来るのは iPad だけ
            SettingsView()
        case .orchestrator(let machine):
            // マシンが替わったら帯の押した値（常駐）を持ち越さない
            OrchestratorScreen(machine: machine).id(machine)
        case .unassigned(let machine):
            UnassignedScreen(machine: machine).id(machine)
        case .overview, .board:
            NavigationStack { HomeScreen() }
        }
    }
}

extension RootView {
    #if os(macOS)
    static let onlyMachinePlacement = ToolbarItemPlacement.status
    #else
    static let onlyMachinePlacement = ToolbarItemPlacement.topBarLeading
    #endif
}

/// 1 台だけ表示の間、ツールバーに出す「◯◯ のみ」。押すと解除し、メニューで残すマシンを選び直す
struct OnlyMachineBadge: View {
    @Environment(AppModel.self) private var model
    let label: String

    var body: some View {
        Menu {
            Picker("表示するMac", selection: Binding(get: { model.onlyMachineID }, set: { model.onlyMachineID = $0 })) {
                ForEach(model.onlyMachineCandidates, id: \.id) { candidate in
                    Text(candidate.name).tag(candidate.id)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("1台だけ表示を解除") { model.onlyMachineEnabled = false }
        } label: {
            Label(label, systemImage: "eye.slash")
                .labelStyle(.titleAndIcon)
        } primaryAction: {
            model.onlyMachineEnabled = false
        }
        .tint(.orange)
        .help("押すと解除します（⌃⌘1）。▾で表示するMacを選べます。")
    }
}

