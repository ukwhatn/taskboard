import SwiftUI
import TaskboardKit

/// 移動の欄の、会話の発言の一致（打ち終えてから daemon に引く）。どの語で引いたかも持ち、今の語と違えば使わない
struct PhoneNavigatorHits: Equatable {
    var query = ""
    var entries: [PaletteEntry] = []
    var indexing = false
}

#if os(iOS)
/// 移動の欄の節。空の語では対応待ち・lead・ピン留め・最近見た会話（見出しが開いた直後に見えるよう、行は先頭の 3 件まで）、打つと一致の 1 節
struct PhoneNavigatorSection: Identifiable {
    /// 空の語の節に並べる行の数
    static let startLimit = 3

    let id: String
    let title: String?
    let rows: [PhoneNavigatorRow]
    /// 節の全体の件数（見出しに出す。並べた行より多いことがある）
    var total: Int

    init(id: String, title: String?, rows: [PhoneNavigatorRow], limit: Int? = nil) {
        self.id = id
        self.title = title
        self.rows = limit.map { Array(rows.prefix($0)) } ?? rows
        total = rows.count
    }
}

struct PhoneNavigatorRow: Identifiable {
    enum Target {
        case inbox(InboxItem)
        case problem(ConversationTile)
        case task(BoardTask, TaskRowStatus?)
        /// ⌘K と同じ行（最近見た会話と検索の一致）
        case entry(PaletteEntry)
    }

    /// 節の id を前に付ける（同じものが 2 つの節に出ても重ねない）
    let id: String
    let target: Target

    var title: String {
        switch target {
        case .inbox(let item): item.title
        case .problem(let tile): tile.conversation.displayTitle
        case .task(let task, _): "#\(task.number) \(task.title)"
        case .entry(let entry): entry.title
        }
    }
}

extension AppModel {
    /// 移動の欄に並べる節。打った語の一致は ⌘K と同じ探し方と並び（`PaletteSearch.rank`）で、iPhone の欄はコマンドを出さない
    var phoneNavigatorSections: [PhoneNavigatorSection] {
        let query = phoneNavigatorQuery
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return phoneNavigatorStartSections }
        let ranked = PaletteSearch.rank(paletteEntries.filter { $0.kind != .command }, query: query)
        // 最近見た会話と発言の一致は同じ id になるので、先に出した方だけ残す
        let shown = Set(ranked.map(\.id))
        let hits = phoneNavigatorHits.query == query ? phoneNavigatorHits.entries.filter { !shown.contains($0.id) } : []
        let rows = (ranked + hits).map { PhoneNavigatorRow(id: "results/\($0.id)", target: .entry($0)) }
        return rows.isEmpty ? [] : [PhoneNavigatorSection(id: "results", title: nil, rows: rows)]
    }

    private var phoneNavigatorStartSections: [PhoneNavigatorSection] {
        let waiting = waitingItemsByTask
        let attention = phoneAttentionItems.map { PhoneNavigatorRow(id: "attention/\($0.id)", target: .inbox($0)) }
            + phoneProblemTiles.map { PhoneNavigatorRow(id: "attention/problem/\($0.id.description)", target: .problem($0)) }
        let leads = leadSidebarTasks().map {
            PhoneNavigatorRow(id: "lead/\($0.machine.rawValue)/\($0.number)", target: .task($0, rowStatus(of: $0, waiting: waiting[$0.id] ?? [])))
        }
        let pinned = pinnedSidebarTasks().map {
            PhoneNavigatorRow(id: "pinned/\($0.machine.rawValue)/\($0.number)", target: .task($0, rowStatus(of: $0, waiting: waiting[$0.id] ?? [])))
        }
        let recent = recentConversationEntries.prefix(PaletteSearch.recentLimit).map { PhoneNavigatorRow(id: "recent/\($0.id)", target: .entry($0)) }
        // 4 件目より後は開かない（対応待ちは根の一覧と受信箱、ピン留めは根の一覧で見る）
        let limit = PhoneNavigatorSection.startLimit
        return [
            PhoneNavigatorSection(id: "attention", title: String(localized: "対応待ち"), rows: attention, limit: limit),
            PhoneNavigatorSection(id: "lead", title: String(localized: "lead"), rows: leads, limit: limit),
            PhoneNavigatorSection(id: "pinned", title: String(localized: "ピン留め"), rows: pinned, limit: limit),
            PhoneNavigatorSection(id: "recent", title: String(localized: "最近見た会話"), rows: Array(recent), limit: limit),
        ].filter { !$0.rows.isEmpty }
    }

    /// 右端のなぞりで移動の欄を開けるか。タスクに紐づいた会話の画面では、右端はタスクの詳細の欄が受ける
    var phoneNavigatorEdgeEnabled: Bool {
        guard case .conversation(let key)? = phoneTaskRoutes.last else { return true }
        return fleet.conversation(for: key).flatMap(taskKey(of:)) == nil
    }

    /// 上のバーの［検索］と右端のなぞり。開くたびに語を空にし、タスクの詳細の欄は閉じる
    func showPhoneNavigator() {
        phoneTaskDrawerOpen = false
        phoneNavigatorQuery = ""
        phoneNavigatorOpen = true
    }

    /// 欄の行を押したとき。欄を閉じて、一覧・⌘K の同じ行と同じ関数で開く
    func openPhoneNavigatorRow(_ row: PhoneNavigatorRow) {
        let query = phoneNavigatorQuery
        phoneNavigatorOpen = false
        switch row.target {
        case .inbox(let item): open(inbox: item, from: .attention)
        case .problem(let tile): navigate(to: .conversation(tile.id), from: .attention)
        case .task(let task, _): openFromPhoneList(task)
        case .entry(let entry): runPalette(entry, query: query)
        }
    }
}

extension View {
    /// 右端から左へなぞると移動の欄を引き出す（`phoneDrawerEdge`）。タスクに紐づいた会話の画面では受けない
    func phoneNavigatorEdge(enabled: Bool = true) -> some View {
        modifier(PhoneNavigatorEdge(enabled: enabled))
    }

    /// 上のバーの［検索］。なぞれない場面と VoiceOver の入口
    func phoneNavigatorButton() -> some View {
        modifier(PhoneNavigatorButton())
    }
}

private struct PhoneNavigatorEdge: ViewModifier {
    @Environment(AppModel.self) private var model
    let enabled: Bool

    func body(content: Content) -> some View {
        @Bindable var model = model
        content.phoneDrawerEdge(enabled: enabled && model.phoneNavigatorEdgeEnabled && !model.phoneNavigatorOpen, pull: $model.phoneNavigatorPull) {
            model.showPhoneNavigator()
        }
    }
}

private struct PhoneNavigatorButton: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("検索", systemImage: "magnifyingglass") {
                    withAnimation(.snappy) { model.showPhoneNavigator() }
                }
            }
        }
    }
}

/// 移動の欄の中身。上に検索の欄、下に行き先の一覧。開くと検索の欄に入力できる状態にする
struct PhoneNavigator: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        let sections = model.phoneNavigatorSections
        let searching = !model.phoneNavigatorQuery.trimmingCharacters(in: .whitespaces).isEmpty
        VStack(spacing: 0) {
            HStack(spacing: Space.row) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("タスク・会話・案件・PRを検索", text: $model.phoneNavigatorQuery)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { if let first = sections.first?.rows.first { model.openPhoneNavigatorRow(first) } }
                Button("閉じる", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .hitTarget()
            }
            .padding(.leading, Space.block)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        if let title = section.title {
                            HStack {
                                Text(verbatim: title)
                                Spacer()
                                Text(verbatim: "\(section.total)").monospacedDigit()
                            }
                            .textRole(.caption)
                            .padding(.horizontal, Space.card)
                            .padding(.top, Space.block)
                            .padding(.bottom, Space.inline)
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(section.rows) { row in
                            rowView(row)
                        }
                    }
                }
                .padding(.vertical, Space.inline)
                if searching, model.phoneNavigatorHits.indexing {
                    Text("検索の準備中のため、まだ出ない会話があります")
                        .textRole(.caption)
                        .padding(.horizontal, Space.card)
                        .padding(.bottom, Space.row)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .overlay {
                if sections.isEmpty {
                    Text(searching ? "条件に合う項目はありません" : "最近見た会話はありません").textRole(.secondary)
                }
            }
        }
        .onChange(of: model.phoneNavigatorOpen, initial: true) { _, open in focused = open }
        .task(id: model.phoneNavigatorQuery) {
            // 1 字ごとに daemon を引かない
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let query = model.phoneNavigatorQuery
            let found = await model.paletteConversations(matching: query)
            guard !Task.isCancelled else { return }
            model.phoneNavigatorHits = PhoneNavigatorHits(query: query, entries: found.entries, indexing: found.indexing)
        }
    }

    @ViewBuilder
    private func rowView(_ row: PhoneNavigatorRow) -> some View {
        let open = { model.openPhoneNavigatorRow(row) }
        let machine = { (id: MachineID) in model.orderedMachines.count > 1 ? model.machineName(id) : nil }
        switch row.target {
        case .inbox(let item):
            PhoneAttentionRow(item: item, machine: machine(item.machine), open: open).modifier(PhoneNavigatorRowInset())
        case .problem(let tile):
            PhoneProblemRow(tile: tile, machine: machine(tile.id.machine), open: open).modifier(PhoneNavigatorRowInset())
        case .task(let task, let status):
            PhoneTaskRow(task: task, status: status, open: open).modifier(PhoneNavigatorRowInset())
        case .entry(let entry):
            Button(action: open) { PaletteRow(entry: entry, selected: false) }
                .buttonStyle(.plain)
        }
    }
}

/// 一覧の行（`PhoneTaskRow` など。List の行の余白を前提にしている）に、`PaletteRow` と同じ内側の余白を付ける
private struct PhoneNavigatorRowInset: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Space.card)
            .padding(.vertical, Space.row)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
