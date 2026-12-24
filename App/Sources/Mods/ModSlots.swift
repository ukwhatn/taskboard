import SwiftUI
import TaskboardKit

// 拡張機能（mod）の結果を画面に置く口。mod が動いていなければ、どれも元の表示をそのまま出す

extension EnvironmentValues {
    /// 今どの置き場の中を描いているか。mod は置き場の中にアプリの画面（`Native`）を置けるので、
    /// その中の同じ置き場をもう一度描くと、入れ子が終わらずにアプリが落ちる。中では元の表示だけにする
    @Entry fileprivate var modInside: Set<String> = []
}

/// アプリの部品 1 つを、mod が包むか置き換えられるようにする（タスクの札・会話の札）
struct ModWrap<Original: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.modInside) private var inside
    let request: ModRequest
    @ViewBuilder let original: () -> Original

    var body: some View {
        if !inside.contains(request.component), let node = model.mods.render(request)?.node {
            ModNodeView(node: node, original: original).environment(\.modInside, inside.union([request.component]))
        } else {
            original()
        }
    }
}

/// mod が中身を足すだけの場所（`HomeTop` など）。足す mod が無ければ何も置かない
struct ModPlace: View {
    @Environment(AppModel.self) private var model
    @Environment(\.modInside) private var inside
    @Environment(\.pageInset) private var pageInset
    let request: ModRequest
    var insets = EdgeInsets()
    /// 左右を、画面のほかの中身の端にそろえるか
    var alignsToPage = false
    /// これより高い中身は、この中でスクロールする
    var maxHeight: CGFloat?
    /// 横いっぱいの帯か（窓に重ねる中身だけは、中身の幅にする）
    var spans = true

    var body: some View {
        if model.mods.isActive, !inside.contains(request.component), model.mods.manifest.hooks(request.component) {
            Group {
                if let node = model.mods.render(request)?.node {
                    if let maxHeight {
                        CappedHeight(limit: maxHeight) {
                            ScrollView { band(node) }.scrollBounceBehavior(.basedOnSize)
                        }
                    } else {
                        band(node)
                    }
                }
            }
            .environment(\.modInside, inside.union([request.component]))
            .modifier(ModMount(request: request))
        }
    }

    private func band(_ node: ModNode) -> some View {
        ModNodeView(node: node).padding(insets).padding(.horizontal, alignsToPage ? pageInset : 0).frame(maxWidth: spans ? .infinity : nil, alignment: .leading)
    }
}

/// 出ている間だけ、エンジンにこの置き場を描かせる
private struct ModMount: ViewModifier {
    @Environment(AppModel.self) private var model
    let request: ModRequest

    func body(content: Content) -> some View {
        // 中身がまだ無い間も出たことにする（空の中身に付けた onAppear は呼ばれず、いつまでも描かれなかった）
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: 0, height: 0)
                .onAppear { model.mods.mount(request) }
                .onDisappear { model.mods.unmount(request) }
                .onChange(of: request) { old, new in
                    model.mods.mount(new)
                    model.mods.unmount(old)
                }
            content
        }
    }
}

/// mod の画面（`$.ui.pane`）の中身
struct ModPaneView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageInset) private var inset
    let pane: ModPane
    var task: TaskKey?
    /// 自分でスクロールするか（右の欄のように、外側がスクロールする所では false）
    var scrolls = true

    var body: some View {
        let request = ModRequest(component: "Pane", id: pane.paneID, task: task.map(AppModel.modID), mod: pane.mod)
        let node = model.mods.render(request)?.node
        ZStack(alignment: .topLeading) {
            // 描く前と、mod が何も返さないとき。大きさを確保し、出ている間を数える
            Color.clear.frame(minHeight: scrolls ? 0 : HitTarget.size)
            if let node {
                let content = ModNodeView(node: node, mod: pane.mod).padding(pane.padding && !node.fillsPane ? inset : 0)
                if scrolls, pane.scroll, !node.fillsPane {
                    ScrollView { content.frame(maxWidth: .infinity, alignment: .topLeading) }
                } else {
                    content.frame(maxWidth: .infinity, maxHeight: scrolls ? .infinity : nil, alignment: .topLeading)
                }
            } else if let error = model.mods.errors[pane.mod] {
                Text(verbatim: error).textRole(.secondary).textSelection(.enabled).padding(inset)
            }
        }
        .frame(minHeight: 0)
        .modifier(ModMount(request: request))
    }
}

/// タスク画面の右の欄に、mod の画面を上から並べる
struct ModTaskPanes: View {
    @Environment(AppModel.self) private var model
    let task: TaskKey

    var body: some View {
        let panes = model.mods.panes(.task)
        VStack(alignment: .leading, spacing: Space.section) {
            ForEach(panes) { pane in
                VStack(alignment: .leading, spacing: Space.row) {
                    Label(pane.title, systemImage: pane.icon).textRole(.sectionTitle)
                    ModPaneView(pane: pane, task: task, scrolls: false).environment(\.pageInset, 0)
                }
            }
        }
    }
}

/// 右クリック（長押し）のメニューに足す、mod の操作
struct ModMenuItems: View {
    @Environment(AppModel.self) private var model
    let place: ModCommand.Place
    var task: TaskKey?
    var conversation: ConversationKey?

    var body: some View {
        let commands = model.mods.commands(in: place)
        if !commands.isEmpty {
            Divider()
            ForEach(commands) { command in
                Button(command.title, systemImage: command.icon) { model.mods.run(command, task: task, conversation: conversation) }
            }
        }
    }
}

// MARK: 窓

#if os(macOS)
/// 右のパネルと、ツールバーの mod の操作
struct ModSidePanel: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let panes = model.mods.panes(.side)
        let shown = panes.first { $0.id == model.sidePaneID } ?? panes.first
        content
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    ForEach(model.mods.commands(in: .toolbar)) { command in
                        Button(command.title, systemImage: command.icon) {
                            model.mods.run(command, task: model.selectedTask, conversation: model.activeConversation?.key)
                        }
                        .help(command.title)
                    }
                    if !panes.isEmpty {
                        Button("拡張機能のパネル", systemImage: "sidebar.trailing") { model.sidePaneShown.toggle() }
                            .help(model.sidePaneShown ? "拡張機能のパネルを閉じる" : "拡張機能のパネルを開く")
                    }
                }
            }
            .inspector(isPresented: Binding(get: { model.sidePaneShown && shown != nil }, set: { if shown != nil { model.sidePaneShown = $0 } })) {
                if let shown {
                    VStack(spacing: 0) {
                        if panes.count > 1 {
                            FlowRow(spacing: Space.inline, lineSpacing: Space.inline) {
                                ForEach(panes) { pane in
                                    ChipButton(text: pane.title, symbol: pane.icon, selected: pane.id == shown.id) { model.sidePaneID = pane.id }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Space.row)
                            Divider()
                        }
                        ModPaneView(pane: shown).id(shown.id)
                    }
                    .inspectorColumnWidth(min: 260, ideal: shown.width > 0 ? min(max(shown.width, 260), 700) : 380, max: 700)
                }
            }
    }
}
#endif

/// 主ウインドウに 1 つ付ける、mod のキー・シート・別ウインドウ・重ねる中身・効果
struct ModWindow: ViewModifier {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    func body(content: Content) -> some View {
        #if os(macOS)
        @Bindable var mods = model.mods
        content
            .background { shortcuts }
            .overlay(alignment: .bottomTrailing) {
                ModPlace(request: ModRequest(component: "WindowOverlay"), insets: EdgeInsets(top: Space.block, leading: Space.block, bottom: Space.block, trailing: Space.block), spans: false)
            }
            .overlay { ModEffectView() }
            .sheet(item: $mods.sheet) { pane in ModPaneSheet(pane: pane) }
            .onChange(of: mods.windowRequest) { _, id in
                guard let id else { return }
                openWindow(id: "mod", value: id)
                mods.windowRequest = nil
            }
        #else
        content
        #endif
    }

    #if os(macOS)
    /// メニューの Commands は描き直されず、後から足せないので、見えないボタンでキーを受ける
    private var shortcuts: some View {
        ZStack {
            ForEach(model.mods.manifest.commands) { command in
                if let shortcut = ModShortcut(command.shortcut) {
                    Button("") { model.mods.run(command, task: model.keyboardTarget, conversation: model.activeConversation?.key) }
                        .keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
                }
            }
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
    #endif
}

#if os(macOS)
private struct ModPaneSheet: View {
    @Environment(\.dismiss) private var dismiss
    let pane: ModPane

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: pane.title).textRole(.sectionTitle)
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(Space.block)
            Divider()
            ModPaneView(pane: pane)
        }
        .frame(minWidth: 360, idealWidth: pane.width > 0 ? pane.width : ReadableWidth.form, minHeight: 280, idealHeight: 520)
        .pageInsets()
    }
}

/// 別ウインドウに出した mod の画面
struct ModPaneWindow: View {
    @Environment(AppModel.self) private var model
    let id: String

    var body: some View {
        Group {
            if let pane = model.mods.manifest.panes.first(where: { $0.id == id }) {
                ModPaneView(pane: pane).navigationTitle(pane.title)
            } else {
                EmptyState("この拡張機能の画面はありません", symbol: "puzzlepiece.extension")
            }
        }
        .frame(minWidth: 320, minHeight: 240)
        .pageInsets()
    }
}
#endif

/// `cmd+shift+g` の形のキー
struct ModShortcut {
    let key: KeyEquivalent
    let modifiers: EventModifiers
    /// Apple の順（⌃⌥⇧⌘）の表記
    let label: String

    init?(_ text: String) {
        let parts = text.lowercased().split(separator: "+").map(String.init)
        guard let last = parts.last else { return nil }
        let names = Set(parts.dropLast())
        var modifiers: EventModifiers = []
        var label = ""
        for (name, modifier, symbol) in [("ctrl", EventModifiers.control, "⌃"), ("opt", .option, "⌥"), ("shift", .shift, "⇧"), ("cmd", .command, "⌘")] where names.contains(name) {
            modifiers.insert(modifier)
            label += symbol
        }
        // 修飾キーの無いキーは、入力欄の文字を奪うので受けない
        guard names.isSubset(of: ["ctrl", "opt", "shift", "cmd"]), modifiers.contains(.command) || modifiers.contains(.control) else { return nil }
        switch last {
        case "return": key = .return; label += "↩"
        case "space": key = .space; label += "Space"
        case "up": key = .upArrow; label += "↑"
        case "down": key = .downArrow; label += "↓"
        case "left": key = .leftArrow; label += "←"
        case "right": key = .rightArrow; label += "→"
        default:
            guard last.count == 1, let character = last.first else { return nil }
            key = KeyEquivalent(character)
            label += last.uppercased()
        }
        self.modifiers = modifiers
        self.label = label
    }
}
