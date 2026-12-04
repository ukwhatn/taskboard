#if os(macOS)
import AppKit
import SwiftUI
import TaskboardKit

/// Mac のサイドバー。`SidebarOutline` の木を NSOutlineView の行として直接扱う。
/// 開閉は expandItem・collapseItem、選択は行の選択、並べ替えは data source のドラッグで受け、どれも model の同じ関数に渡す。
/// 行の中身は SwiftUI で、セルごとに hosting view を 1 つ持ち、中身が変わったら rootView を差し替える（docs/ui-system.md「AppKit・UIKit との境目」）
struct SidebarOutlineView: NSViewRepresentable {
    let model: AppModel
    let roots: [SidebarOutlineNode]
    let selection: String?
    let scroll: SidebarScrollRequest?

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = SidebarNSOutlineView()
        outline.style = .sourceList
        outline.headerView = nil
        outline.usesAutomaticRowHeights = true
        outline.floatsGroupRows = false
        outline.allowsEmptySelection = true
        outline.autosaveExpandedItems = false
        let column = NSTableColumn(identifier: Coordinator.column)
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.registerForDraggedTypes([Coordinator.dragType])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.draggingDestinationFeedbackStyle = .regular
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        let scrollView = NSScrollView()
        scrollView.documentView = outline
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        context.coordinator.outline = outline
        context.coordinator.apply(roots: roots, selection: selection, scroll: scroll)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.model = model
        context.coordinator.apply(roots: roots, selection: selection, scroll: scroll)
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        static let column = NSUserInterfaceItemIdentifier("sidebar")
        static let cell = NSUserInterfaceItemIdentifier("sidebar.row")
        static let dragType = NSPasteboard.PasteboardType("uk.whatn.taskboard.sidebar-node")

        /// NSOutlineView は行を item の同一性で覚えるので、節の id ごとに同じ箱を使い続ける
        final class Box {
            var node: SidebarOutlineNode
            init(_ node: SidebarOutlineNode) { self.node = node }
        }

        var model: AppModel
        weak var outline: NSOutlineView?
        private var roots: [SidebarOutlineNode] = []
        private var boxes: [String: Box] = [:]
        /// 自分で開閉・選択を変えている間。そのとき届く通知を model に返さない
        private var applying = false
        /// ドラッグの間に届いた木は、終わってから当てる（途中で行を作り直すとドラッグが切れる）
        private var dragging = false
        private var pending: (roots: [SidebarOutlineNode], selection: String?, scroll: SidebarScrollRequest?)?
        private var lastScrollSerial: Int?

        init(model: AppModel) { self.model = model }

        func apply(roots newRoots: [SidebarOutlineNode], selection: String?, scroll: SidebarScrollRequest?) {
            guard let outline else { return }
            if dragging {
                pending = (newRoots, selection, scroll)
                return
            }
            applying = true
            defer { applying = false }
            if Self.shape(of: newRoots) != Self.shape(of: roots) {
                roots = newRoots
                rebox()
                outline.reloadData()
            } else if newRoots != roots {
                // 形が同じなら、中身の変わった行だけを描き直す
                var changed: [Box] = []
                Self.walk(newRoots) { node in
                    guard let box = boxes[node.id], box.node != node else { return }
                    box.node = node
                    changed.append(box)
                }
                roots = newRoots
                for box in changed { outline.reloadItem(box, reloadChildren: false) }
            }
            syncExpansion(roots, in: outline)
            syncSelection(selection, in: outline)
            if let scroll, scroll.serial != lastScrollSerial {
                lastScrollSerial = scroll.serial
                if let box = boxes[scroll.node] {
                    let row = outline.row(forItem: box)
                    if row >= 0 { outline.scrollRowToVisible(row) }
                }
            }
        }

        private func rebox() {
            var next: [String: Box] = [:]
            Self.walk(roots) { node in
                let box = boxes[node.id] ?? Box(node)
                box.node = node
                next[node.id] = box
            }
            boxes = next
        }

        /// 親を先に開く（畳んだ親の中の子は開けない）
        private func syncExpansion(_ nodes: [SidebarOutlineNode], in outline: NSOutlineView) {
            for node in nodes {
                guard let expanded = node.expanded, let box = boxes[node.id] else { continue }
                if expanded {
                    if !outline.isItemExpanded(box) { outline.expandItem(box) }
                    syncExpansion(node.children, in: outline)
                } else if outline.isItemExpanded(box) {
                    outline.collapseItem(box)
                }
            }
        }

        private func syncSelection(_ id: String?, in outline: NSOutlineView) {
            let row = id.flatMap { boxes[$0] }.map { outline.row(forItem: $0) } ?? -1
            if row >= 0 {
                if outline.selectedRow != row { outline.selectRowIndexes([row], byExtendingSelection: false) }
            } else if outline.selectedRow >= 0 {
                outline.deselectAll(nil)
            }
        }

        // MARK: data source

        private func children(of item: Any?) -> [SidebarOutlineNode] {
            (item as? Box)?.node.children ?? roots
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            children(of: item).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            let node = children(of: item)[index]
            return boxes[node.id] ?? Box(node)
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? Box)?.node.expanded != nil
        }

        // MARK: delegate

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let box = item as? Box else { return nil }
            let cell = outlineView.makeView(withIdentifier: Self.cell, owner: nil) as? SidebarOutlineCell ?? SidebarOutlineCell()
            cell.identifier = Self.cell
            cell.show(SidebarOutlineRow(model: model, node: box.node))
            cell.setAccessibilityLabel(model.sidebarOutlineLabel(box.node))
            return cell
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            SidebarRowView()
        }

        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
            (item as? Box)?.node.destination != nil
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !applying, let outline, outline.selectedRow >= 0,
                  let destination = (outline.item(atRow: outline.selectedRow) as? Box)?.node.destination
            else { return }
            model.openSidebarOutline(destination)
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            expansionChanged(notification, expanded: true)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            expansionChanged(notification, expanded: false)
        }

        private func expansionChanged(_ notification: Notification, expanded: Bool) {
            guard !applying, let box = notification.userInfo?["NSObject"] as? Box, box.node.expanded != expanded else { return }
            model.setSidebarOutlineNode(box.node, expanded: expanded)
        }

        // MARK: ドラッグでの並べ替え

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
            guard let node = (item as? Box)?.node, node.reorder != nil else { return nil }
            let writer = NSPasteboardItem()
            writer.setString(node.id, forType: Self.dragType)
            return writer
        }

        func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
            dragging = true
        }

        func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            dragging = false
            if let pending {
                self.pending = nil
                apply(roots: pending.roots, selection: pending.selection, scroll: pending.scroll)
            }
        }

        func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
            guard let target = dropTarget(info, item: item, index: index) else { return [] }
            // 兄弟の間に入れるときだけ受ける。組の外と行の上には落とさせず、組の端に寄せる
            if target.index != index || (item as? Box)?.node.id != target.parentID {
                outlineView.setDropItem(target.parentID.flatMap { boxes[$0] }, dropChildIndex: target.index)
            }
            return .move
        }

        func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
            guard let target = dropTarget(info, item: item, index: index), let id = Self.draggedID(info) else { return false }
            let siblings = target.parentID.flatMap { boxes[$0]?.node.children } ?? roots
            guard let reorder = AppModel.find(id, in: roots)?.reorder else { return false }
            // 組の中の位置に直す（ルートにはすべての案件とピン留めの組もある）
            let groupIndex = siblings.prefix(target.index).filter { $0.reorder == reorder }.count
            return model.moveSidebarOutlineNode(id, toIndex: groupIndex, in: roots)
        }

        /// 落とす先の親と、親の子の中の位置。動かす行と同じ親の、同じ組の範囲に収める
        private func dropTarget(_ info: any NSDraggingInfo, item: Any?, index: Int) -> (parentID: String?, index: Int)? {
            guard let id = Self.draggedID(info), let parent = Self.parent(of: id, in: roots), let node = AppModel.find(id, in: roots) else { return nil }
            let siblings = parent.map(\.children) ?? roots
            let group = siblings.indices.filter { siblings[$0].reorder == node.reorder }
            guard let first = group.first, let last = group.last else { return nil }
            let proposedParent = (item as? Box)?.node.id
            var position: Int
            if proposedParent == parent?.id, index >= 0 {
                position = index
            } else if index < 0, let onto = proposedParent, let at = siblings.firstIndex(where: { $0.id == onto }) {
                // 行の上に落としたら、その行の前に入れる
                position = at
            } else {
                return nil
            }
            position = min(max(position, first), last + 1)
            return (parent?.id, position)
        }

        private static func draggedID(_ info: any NSDraggingInfo) -> String? {
            info.draggingPasteboard.string(forType: dragType)
        }

        /// 節の親。ルートの節なら `.some(nil)`、見つからなければ nil
        private static func parent(of id: String, in nodes: [SidebarOutlineNode], parent: SidebarOutlineNode? = nil) -> SidebarOutlineNode??  {
            for node in nodes {
                if node.id == id { return .some(parent) }
                if let found = Self.parent(of: id, in: node.children, parent: node) { return found }
            }
            return nil
        }

        // MARK: 木の形

        private static func walk(_ nodes: [SidebarOutlineNode], _ body: (SidebarOutlineNode) -> Void) {
            for node in nodes {
                body(node)
                walk(node.children, body)
            }
        }

        /// 行の並びと親子（中身は比べない）。形が変わったときだけ全体を読み直す
        private static func shape(of nodes: [SidebarOutlineNode]) -> [String] {
            var ids: [String] = []
            func visit(_ nodes: [SidebarOutlineNode], depth: Int) {
                for node in nodes {
                    ids.append("\(depth)/\(node.id)")
                    visit(node.children, depth: depth + 1)
                }
            }
            visit(nodes, depth: 0)
            return ids
        }
    }
}

/// 前面でない窓でも、1 回目のクリックで行を選ぶ（List の行のボタンと同じく、押せばタスクが開く）。
/// 窓は、押下を受けた view（行・セルの hosting view・一覧の余白）に最初のクリックを受けるかを問うので、その 3 つで受ける
final class SidebarNSOutlineView: NSOutlineView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    #if DEBUG
    /// 受けた押下の数（debug の `/outline`）。行の中の SwiftUI が押下を取ると増えない
    private(set) static var mouseDowns = 0
    override func mouseDown(with event: NSEvent) {
        Self.mouseDowns += 1
        super.mouseDown(with: event)
    }
    #endif
}

final class SidebarRowView: NSTableRowView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class SidebarRowHost: NSHostingView<SidebarOutlineRow> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 行のセル。hosting view を 1 つだけ持ち、使い回すときは rootView を差し替える
final class SidebarOutlineCell: NSTableCellView {
    private var host: SidebarRowHost?

    func show(_ row: SidebarOutlineRow) {
        if let host {
            host.rootView = row
            return
        }
        let host = SidebarRowHost(rootView: row)
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor, constant: ListRowMetrics.sidebarRowInset),
            host.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -ListRowMetrics.sidebarRowInset),
            heightAnchor.constraint(greaterThanOrEqualToConstant: ListRowMetrics.sidebarRowMinHeight),
        ])
        self.host = host
    }
}

/// 行の中身。節の種類ごとに今の List の行と同じ部品を置く
struct SidebarOutlineRow: View {
    let model: AppModel
    let node: SidebarOutlineNode

    var body: some View {
        SidebarOutlineRowContent(node: node)
            .labelStyle(SidebarRowLabelStyle())
            .imageScale(.large)
            .environment(model)
    }
}

/// List の sidebar と同じく、行頭の印を決まった幅の列に置いて題の左端を揃える
private struct SidebarRowLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.inline) {
            configuration.icon.frame(width: ListRowMetrics.icon)
            configuration.title
        }
    }
}

private struct SidebarOutlineRowContent: View {
    @Environment(AppModel.self) private var model
    let node: SidebarOutlineNode

    var body: some View {
        switch node.kind {
        case .overview(let waiting):
            HStack(spacing: Space.inline) {
                Label("すべての案件", systemImage: "square.grid.2x2")
                Spacer(minLength: Space.row)
                // 対応待ちの数（Dock のバッジと同じ数）
                if waiting > 0 { SidebarCount(count: waiting, color: .orange) }
            }
        case .pinned(let count):
            SidebarGroupLabel(label: String(localized: "ピン留め"), count: count)
        case .machine(let fleetID):
            if let state = model.fleet.machines[fleetID] {
                MachineHeaderLabel(fleetID: fleetID, state: state, waiting: model.waitingItemsByTask)
                    .contextMenu { MachineMenuItems(fleetID: fleetID, state: state) }
            }
        case .board(let machine, let id):
            if let board = model.fleet.board(id: id, on: machine), let state = model.fleet.machineState(for: machine) {
                HStack(spacing: Space.inline) {
                    BoardRowLabel(board: board, state: state, waiting: model.waitingItemsByTask)
                    Spacer(minLength: Space.row)
                    // 数は進行中のタスク
                    SidebarCount(count: board.openTaskCount(state.tasks.values))
                }
            }
        case .column(let label, let count), .group(let label, let count):
            SidebarGroupLabel(label: label, count: count)
        case .task(let key, let status):
            if let task = model.fleet.task(for: key) {
                TaskTreeRow(task: task, status: status, opensOnTap: false)
            }
        case .note(let text):
            Text(text).foregroundStyle(.secondary)
        case .unassigned(let machine):
            let contents = model.unassigned(on: machine)
            HStack(spacing: Space.inline) {
                Label {
                    Text("タスクなし")
                } icon: {
                    Image(systemName: "tray").foregroundStyle(.secondary)
                }
                Spacer(minLength: Space.row)
                SidebarCount(count: contents.sessions.rows.count + contents.schedules.count)
            }
        case .noMachine:
            NoMachineRow()
        }
    }
}

/// 列・組の見出し（ピン留め・状態で分けた組）
private struct SidebarGroupLabel: View {
    let label: String
    let count: Int

    var body: some View {
        HStack(spacing: Space.inline) {
            Text(label).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: Space.row)
            SidebarCount(count: count)
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// 行の右の数。List の `.badge` と同じ置き方
private struct SidebarCount: View {
    let count: Int
    var color: Color = .secondary

    var body: some View {
        if count > 0 {
            Text(verbatim: "\(count)").font(.subheadline).monospacedDigit().foregroundStyle(color)
        }
    }
}
#endif
