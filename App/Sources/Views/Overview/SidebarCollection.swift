#if os(iOS)
import SwiftUI
import TaskboardKit
import UIKit

/// iPad のサイドバー。`SidebarOutline` の木を UICollectionView の list（sidebar の見た目）の行として直接扱う。
/// 木は節ごとの section snapshot に組み、開閉は section snapshot の handler、選択は行の選択、並べ替えは reordering の handler で受け、
/// どれも Mac の `SidebarOutlineView` と同じ model の関数に渡す。木の下に「設定」の節を置く
struct SidebarCollection: UIViewRepresentable {
    let model: AppModel
    let roots: [SidebarOutlineNode]
    let selection: String?
    let scroll: SidebarScrollRequest?

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> UICollectionView {
        var list = UICollectionLayoutListConfiguration(appearance: .sidebar)
        list.showsSeparators = false
        list.backgroundColor = .clear
        let view = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout.list(using: list))
        view.backgroundColor = .clear
        view.delegate = context.coordinator
        view.dragDelegate = context.coordinator
        view.dropDelegate = context.coordinator
        view.dragInteractionEnabled = true
        context.coordinator.attach(view)
        context.coordinator.apply(roots: roots, selection: selection, scroll: scroll)
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        context.coordinator.model = model
        context.coordinator.apply(roots: roots, selection: selection, scroll: scroll)
    }

    enum Section: Int { case tree, settings }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
        static let settings = SidebarOutlineNode(id: "settings", kind: .settings)

        var model: AppModel
        private weak var view: UICollectionView?
        private var dataSource: UICollectionViewDiffableDataSource<Section, String>?
        private(set) var roots: [SidebarOutlineNode] = []
        /// 節の id から今の節（セルを組むときと、handler が id から引くとき）と、木の段
        private var nodes: [String: SidebarOutlineNode] = [:]
        private var levels: [String: Int] = [:]
        /// 行を載せているセル。中身だけ変わった行は、置いているセルを組み直す（使い回しの列に入ったものは id が無い）
        private let cells = NSHashTable<SidebarCollectionCell>.weakObjects()
        /// 自分で開閉・選択を変えている間。そのとき届く知らせを model に返さない
        private var applying = false
        /// ドラッグの間に届いた木は、終わってから当てる（途中で行を組み直すとドラッグが切れる）
        private var dragging = false
        private var pending: (roots: [SidebarOutlineNode], selection: String?, scroll: SidebarScrollRequest?)?
        private var selection: String?
        private var lastScrollSerial: Int?

        init(model: AppModel) { self.model = model }

        func attach(_ view: UICollectionView) {
            self.view = view
            #if DEBUG
            Self.current = self
            #endif
            let registration = UICollectionView.CellRegistration<SidebarCollectionCell, String> { [weak self] cell, _, id in
                guard let self, let node = self.nodes[id] else { return }
                self.cells.add(cell)
                cell.show(node, level: self.levels[id] ?? 0, model: self.model)
            }
            let dataSource = UICollectionViewDiffableDataSource<Section, String>(collectionView: view) { collection, indexPath, id in
                collection.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
            }
            dataSource.sectionSnapshotHandlers.willExpandItem = { [weak self] id in self?.expansionChanged(id, expanded: true) }
            dataSource.sectionSnapshotHandlers.willCollapseItem = { [weak self] id in self?.expansionChanged(id, expanded: false) }
            dataSource.reorderingHandlers.canReorderItem = { [weak self] id in self?.nodes[id]?.reorder != nil }
            dataSource.reorderingHandlers.didReorder = { [weak self] transaction in self?.didReorder(transaction) }
            self.dataSource = dataSource
            var sections = NSDiffableDataSourceSnapshot<Section, String>()
            sections.appendSections([.tree, .settings])
            dataSource.apply(sections, animatingDifferences: false)
            var settings = NSDiffableDataSourceSectionSnapshot<String>()
            settings.append([Self.settings.id])
            nodes[Self.settings.id] = Self.settings
            dataSource.apply(settings, to: .settings, animatingDifferences: false)
        }

        func apply(roots newRoots: [SidebarOutlineNode], selection: String?, scroll: SidebarScrollRequest?) {
            guard let view, let dataSource else { return }
            if dragging {
                pending = (newRoots, selection, scroll)
                return
            }
            applying = true
            defer { applying = false }
            if newRoots != roots {
                // data source は id の同じ行を組み直さないので、中身の変わった行は置いているセルを組み直す
                var changed: Set<String> = []
                Self.walk(newRoots) { node in
                    if nodes[node.id] != node { changed.insert(node.id) }
                }
                let reshaped = Self.shape(of: newRoots) != Self.shape(of: roots)
                setRoots(newRoots)
                if reshaped {
                    dataSource.apply(Self.sectionSnapshot(newRoots), to: .tree, animatingDifferences: false)
                } else {
                    syncExpansion(newRoots, dataSource: dataSource)
                }
                for cell in cells.allObjects {
                    guard let id = cell.nodeID, changed.contains(id), let node = nodes[id] else { continue }
                    cell.show(node, level: levels[id] ?? 0, model: model)
                    // 設定を当て直しただけでは一覧が行の高さを測り直さない（オーケストレーターの印が後から出たマシンの行が低いまま残った）
                    cell.invalidateIntrinsicContentSize()
                }
            }
            syncSelection(selection, in: view)
            if let scroll, scroll.serial != lastScrollSerial {
                lastScrollSerial = scroll.serial
                if let indexPath = dataSource.indexPath(for: scroll.node) { reveal(indexPath, contents: scroll.contents, in: view) }
            }
        }

        /// 行（`contents` なら、開いた中の行まで）が見えるまで送る。行の高さは置いてから測るので、送った先で上の行が測り直されると行がずれる。並べ直して、まだ見えなければ送り直す
        private func reveal(_ indexPath: IndexPath, contents: Bool, in view: UICollectionView) {
            let last = contents ? lastDescendant(of: indexPath) : indexPath
            for _ in 0..<6 {
                view.layoutIfNeeded()
                guard let first = view.layoutAttributesForItem(at: indexPath)?.frame, let end = view.layoutAttributesForItem(at: last)?.frame else { return }
                let insets = view.adjustedContentInset
                guard let top = SidebarScrollRequest.top(showing: first.union(end), in: view.bounds.inset(by: insets)) else { return }
                let limit = max(view.contentSize.height + insets.bottom - view.bounds.height, -insets.top)
                let y = min(max(top - insets.top, -insets.top), limit)
                guard abs(y - view.contentOffset.y) >= 0.5 else { return }
                view.contentOffset.y = y
            }
        }

        /// 節の中で、一覧に出ている最後の行（開いていなければ節の行）
        private func lastDescendant(of indexPath: IndexPath) -> IndexPath {
            guard let snapshot = dataSource?.snapshot(for: .tree) else { return indexPath }
            let visible = snapshot.visibleItems
            guard indexPath.section == Section.tree.rawValue, visible.indices.contains(indexPath.item) else { return indexPath }
            let level = snapshot.level(of: visible[indexPath.item])
            let count = visible[(indexPath.item + 1)...].prefix { snapshot.level(of: $0) > level }.count
            return IndexPath(item: indexPath.item + count, section: indexPath.section)
        }

        private func setRoots(_ newRoots: [SidebarOutlineNode]) {
            roots = newRoots
            var next = [Self.settings.id: Self.settings]
            var depth: [String: Int] = [:]
            func visit(_ nodes: [SidebarOutlineNode], level: Int) {
                for node in nodes {
                    next[node.id] = node
                    depth[node.id] = level
                    visit(node.children, level: level + 1)
                }
            }
            visit(newRoots, level: 0)
            nodes = next
            levels = depth
        }

        /// 節の開閉を section snapshot に当てる。畳んだ親の中の子の開閉も覚えさせる（親を開いたときにそのまま出す）
        private func syncExpansion(_ roots: [SidebarOutlineNode], dataSource: UICollectionViewDiffableDataSource<Section, String>) {
            var snapshot = dataSource.snapshot(for: .tree)
            var expand: [String] = []
            var collapse: [String] = []
            Self.walk(roots) { node in
                guard let expanded = node.expanded, snapshot.contains(node.id), snapshot.isExpanded(node.id) != expanded else { return }
                if expanded { expand.append(node.id) } else { collapse.append(node.id) }
            }
            guard !expand.isEmpty || !collapse.isEmpty else { return }
            snapshot.expand(expand)
            snapshot.collapse(collapse)
            dataSource.apply(snapshot, to: .tree, animatingDifferences: false)
        }

        private func syncSelection(_ id: String?, in view: UICollectionView) {
            selection = id
            let target = id.flatMap { dataSource?.indexPath(for: $0) }
            let selected = view.indexPathsForSelectedItems ?? []
            if let target {
                if selected != [target] { view.selectItem(at: target, animated: false, scrollPosition: []) }
            } else {
                for indexPath in selected { view.deselectItem(at: indexPath, animated: false) }
            }
        }

        private func expansionChanged(_ id: String, expanded: Bool) {
            guard !applying, let node = nodes[id], node.expanded != expanded else { return }
            model.setSidebarOutlineNode(node, expanded: expanded)
        }

        // MARK: 選択

        func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
            dataSource?.itemIdentifier(for: indexPath).flatMap { nodes[$0]?.destination } != nil
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard !applying, let destination = dataSource?.itemIdentifier(for: indexPath).flatMap({ nodes[$0]?.destination }) else { return }
            model.openSidebarOutline(destination)
            // タスクを開いても選んで見せる行は替わらない（docs/app/home.md「木の形」）。model が変わらなければ描き直しが来ないので、ここで戻す
            applying = true
            syncSelection(model.sidebarOutlineSelection, in: collectionView)
            applying = false
        }

        // MARK: 並べ替え

        func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: any UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
            guard let id = dataSource?.itemIdentifier(for: indexPath), nodes[id]?.reorder != nil else { return [] }
            let item = UIDragItem(itemProvider: NSItemProvider())
            item.localObject = id
            return [item]
        }

        func collectionView(_ collectionView: UICollectionView, dragSessionWillBegin session: any UIDragSession) {
            dragging = true
        }

        func collectionView(_ collectionView: UICollectionView, dragSessionDidEnd session: any UIDragSession) {
            dragging = false
            if let pending {
                self.pending = nil
                apply(roots: pending.roots, selection: pending.selection, scroll: pending.scroll)
            }
        }

        func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: any UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
            guard session.localDragSession != nil, let destinationIndexPath, let id = session.localDragSession?.items.first?.localObject as? String,
                  movable(id, onto: destinationIndexPath)
            else { return UICollectionViewDropProposal(operation: .forbidden) }
            return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
        }

        /// 一覧の中の並べ替えは data source が行い、`didReorder` が model に渡す。ここで行うことは無い
        func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator) {}

        func collectionView(
            _ collectionView: UICollectionView, targetIndexPathForMoveOfItemFromOriginalIndexPath originalIndexPath: IndexPath,
            atCurrentIndexPath currentIndexPath: IndexPath, toProposedIndexPath proposedIndexPath: IndexPath
        ) -> IndexPath {
            guard let id = dataSource?.itemIdentifier(for: originalIndexPath), movable(id, onto: proposedIndexPath) else { return currentIndexPath }
            return proposedIndexPath
        }

        /// 動かす節を、その位置の行の所へ置けるか。置けるのは同じ親の、同じ組の兄弟の行の所だけ（組の外と、ほかの親の子の間には落とさせない）
        private func movable(_ id: String, onto indexPath: IndexPath) -> Bool {
            guard let dataSource, indexPath.section == Section.tree.rawValue, let node = nodes[id], let reorder = node.reorder else { return false }
            let visible = dataSource.snapshot(for: .tree).visibleItems
            guard visible.indices.contains(indexPath.item) else { return false }
            let onto = visible[indexPath.item]
            return onto == id || (nodes[onto]?.reorder == reorder && Self.parentID(of: onto, in: roots) == Self.parentID(of: id, in: roots))
        }

        /// 並べ替えの後の並びから、動かした節の組の中の位置を読み、model の並べ替え（`moveSidebarOutlineNode`）に渡す。
        /// 木はいつも model から組み直す（data source が持つ並べ替えた後の木は使わない）
        private func didReorder(_ transaction: NSDiffableDataSourceTransaction<Section, String>) {
            let order = transaction.finalSnapshot.itemIdentifiers
            let moved = transaction.difference.insertions.compactMap { change -> String? in
                if case .insert(_, let id, _) = change { return id }
                return nil
            }
            let before = roots
            defer {
                // 動かせなかったときも、data source の木を model の木に戻す。handler の中で当て直すと data source が再入を断るので、次の runloop で当てる
                RunLoop.main.perform { [weak self] in
                    guard let self else { return }
                    self.roots = []
                    self.apply(roots: self.model.sidebarOutline(), selection: self.selection, scroll: nil)
                }
            }
            guard moved.count == 1, let id = moved.first, let node = nodes[id], let reorder = node.reorder,
                  let parent = Self.parentID(of: id, in: before)
            else { return }
            let siblings = (parent.flatMap { nodes[$0]?.children } ?? before).filter { $0.reorder == reorder }.map(\.id)
            guard let from = siblings.firstIndex(of: id) else { return }
            let position = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
            let sorted = siblings.sorted { (position[$0] ?? 0) < (position[$1] ?? 0) }
            guard let to = sorted.firstIndex(of: id), to != from else { return }
            // onMove と同じく、動かす前の並びで数えた位置にする
            model.moveSidebarOutlineNode(id, toIndex: to > from ? to + 1 : to, in: before)
        }

        // MARK: 木の形

        private static func sectionSnapshot(_ roots: [SidebarOutlineNode]) -> NSDiffableDataSourceSectionSnapshot<String> {
            var snapshot = NSDiffableDataSourceSectionSnapshot<String>()
            var expanded: [String] = []
            func add(_ nodes: [SidebarOutlineNode], to parent: String?) {
                snapshot.append(nodes.map(\.id), to: parent)
                for node in nodes {
                    if node.expanded == true { expanded.append(node.id) }
                    add(node.children, to: node.id)
                }
            }
            add(roots, to: nil)
            snapshot.expand(expanded)
            return snapshot
        }

        private static func walk(_ nodes: [SidebarOutlineNode], _ body: (SidebarOutlineNode) -> Void) {
            for node in nodes {
                body(node)
                walk(node.children, body)
            }
        }

        /// 節の親の id。ルートの節なら `.some(nil)`、見つからなければ nil
        private static func parentID(of id: String, in nodes: [SidebarOutlineNode], parent: String? = nil) -> String?? {
            for node in nodes {
                if node.id == id { return .some(parent) }
                if let found = parentID(of: id, in: node.children, parent: node.id) { return found }
            }
            return nil
        }

        /// 行の並びと親子（中身は比べない）。形が変わったときだけ全体を組み直す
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

        #if DEBUG
        /// debug の口（`/outline`・`/sidebar/select`・`/sidebar/toggle`・`/sidebar/drag`）が今のサイドバーを引く
        static weak var current: Coordinator?

        /// 画面の上の行（段・開閉・名前・一覧の中の位置・見えているか）と選んでいる行。開閉は model でなく section snapshot から読む
        func debugRows() -> (rows: [[String: Any]], selectedRow: Int) {
            guard let view, let dataSource else { return ([], -1) }
            let snapshot = dataSource.snapshot(for: .tree)
            let ids = snapshot.visibleItems + [Self.settings.id]
            let rows = ids.enumerated().map { index, id -> [String: Any] in
                let node = nodes[id]
                let frame = dataSource.indexPath(for: id).flatMap { view.layoutAttributesForItem(at: $0)?.frame } ?? .zero
                return [
                    "row": index, "id": id, "level": snapshot.contains(id) ? snapshot.level(of: id) : 0,
                    "expandable": node?.expanded != nil, "expanded": snapshot.contains(id) && snapshot.isExpanded(id),
                    "label": node.map(model.sidebarOutlineLabel) ?? "",
                    "frame": ["x": Int(frame.minX), "y": Int(frame.minY), "w": Int(frame.width), "h": Int(frame.height)],
                    "visible": !frame.isEmpty && view.bounds.inset(by: view.adjustedContentInset).contains(frame),
                ]
            }
            let selected = view.indexPathsForSelectedItems?.first.flatMap { dataSource.itemIdentifier(for: $0) }
            return (rows, selected.flatMap { ids.firstIndex(of: $0) } ?? -1)
        }

        /// 行を押したときと同じく、選んでから選択の知らせを通す（programmatic な選択は didSelect を呼ばない）
        func debugSelect(_ id: String) -> String? {
            guard let view, let indexPath = dataSource?.indexPath(for: id) else { return "その行が無い" }
            guard collectionView(view, shouldSelectItemAt: indexPath) else { return "選べない行" }
            view.selectItem(at: indexPath, animated: false, scrollPosition: [])
            collectionView(view, didSelectItemAt: indexPath)
            return nil
        }

        /// 開閉の印を押したときと同じく、data source の木を開閉してから handler と同じ所を通す
        func debugToggle(_ id: String) -> String? {
            guard let dataSource else { return "サイドバーが無い" }
            var snapshot = dataSource.snapshot(for: .tree)
            guard snapshot.contains(id), nodes[id]?.expanded != nil else { return "開閉できる行が無い" }
            let expanded = !snapshot.isExpanded(id)
            expansionChanged(id, expanded: expanded)
            if expanded { snapshot.expand([id]) } else { snapshot.collapse([id]) }
            dataSource.apply(snapshot, to: .tree, animatingDifferences: false)
            return nil
        }

        /// 行を兄弟の行の所まで動かす（指のドラッグは simctl で送れないので、一覧の interactive movement で同じ並べ替えの handler を通す）
        func debugDrag(_ id: String, onto: String) -> String? {
            guard let view, let from = dataSource?.indexPath(for: id), let to = dataSource?.indexPath(for: onto),
                  let target = view.layoutAttributesForItem(at: to)?.center
            else { return "その行が無い" }
            // 指のドラッグと同じく、見えている行どうしでだけ動かす（セルの無い行は UIKit が動かし始めない）
            guard view.cellForItem(at: from) != nil, view.cellForItem(at: to) != nil else { return "動かす行か置く所が一覧の外にある" }
            guard view.beginInteractiveMovementForItem(at: from) else { return "動かせない行" }
            view.updateInteractiveMovementTargetPosition(target)
            view.endInteractiveMovement()
            return nil
        }
        #endif
    }
}

/// 行のセル。中身は hosting の設定 1 つで、組み直すときは同じセルに設定を当て直す（hosting view は使い回される）
final class SidebarCollectionCell: UICollectionViewListCell {
    private(set) var nodeID: String?
    private let count = SidebarCountView()

    override func prepareForReuse() {
        super.prepareForReuse()
        nodeID = nil
    }

    func show(_ node: SidebarOutlineNode, level: Int, model: AppModel) {
        nodeID = node.id
        let countValue = model.sidebarOutlineCount(node)
        contentConfiguration = UIHostingConfiguration {
            SidebarOutlineRow(model: model, node: node)
                .padding(.leading, level > 0 ? ListRowMetrics.sidebarChildInset : 0)
        }
            .minSize(height: ListRowMetrics.sidebarRowMinHeight)
            // 右の accessory との間はセルが取る。hosting の既定の右の余白（16pt）を足すと List より狭くなり、長い案件の名前が切れた
            .margins(.trailing, countValue == nil ? ListRowMetrics.sidebarContentTrailing : 0)
        var accessories: [UICellAccessory] = []
        // 数は List の `.badge` と同じく、開閉の印の左の accessory に置く
        if let value = countValue {
            // 開閉の印のある行は、UIKit の置く数が List より左になるので、その分だけ右に描く（並べ方は変えない）
            count.show(value.value, waiting: value.waiting, shift: node.expanded == nil ? 0 : ListRowMetrics.sidebarCountShift)
            accessories.append(.customView(configuration: .init(customView: count, placement: .trailing(), reservedLayoutWidth: .actual)))
        }
        // 選べない節（マシン・列・組）は行のどこを押しても開閉し、選べる案件の行は印だけで開閉する
        if node.expanded != nil {
            accessories.append(.outlineDisclosure(options: .init(style: node.destination == nil ? .header : .cell, tintColor: .label)))
        }
        self.accessories = accessories
    }
}

/// 行の右の数（`UICellAccessory.label` と同じ文字の形）。UIKit が置いた枠の中で、文字だけを `shift` だけ右に描く
final class SidebarCountView: UIView {
    private let label = UILabel()
    private var shift: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ value: Int, waiting: Bool, shift: CGFloat) {
        label.text = "\(value)"
        label.textColor = waiting ? .systemOrange : .secondaryLabel
        self.shift = shift
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize { label.intrinsicContentSize }

    override func sizeThatFits(_ size: CGSize) -> CGSize { label.sizeThatFits(size) }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.offsetBy(dx: shift, dy: 0)
    }
}
#endif
