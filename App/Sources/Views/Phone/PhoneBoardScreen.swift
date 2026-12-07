#if os(iOS)
import SwiftUI
import TaskboardKit

/// iPhone の 1 案件の画面（根に選んだ案件と、通知・一覧から積んだ案件）。上に列の目次（押すとその節へ送る）、続けてこの案件の対応待ちと、列ごとの節を縦に並べる。
/// 終わりの列（完了・見送り）は畳んでおき、見出しを押すと開く。絞り込み中は合うタスクの無い列を出さない。Mac と iPad は全体のボード（`OverviewBoard`）
struct PhoneBoardScreen: View {
    @Environment(AppModel.self) private var model
    let machine: MachineID
    let id: String
    @AppStorage(AppPreferences.phoneBoardFilterKey) private var filter: BoardFilter = .active
    /// 開いた終わりの列
    @State private var expanded: Set<String> = []

    var body: some View {
        if let board = model.fleet.board(id: id, on: machine) {
            content(board)
                .navigationTitle(board.name)
                .navigationBarTitleDisplayModeInline()
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Picker("絞り込み", selection: $filter) {
                                ForEach(BoardFilter.allCases) { f in Text(f.label).tag(f) }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label("絞り込み", systemImage: filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                        }
                        .accessibilityValue(filter.label)
                    }
                }
        } else {
            EmptyState("この案件はありません", symbol: "rectangle.split.3x1", message: "右下のボタンを長押しして、別の案件を選んでください。")
        }
    }

    private func content(_ board: Board) -> some View {
        let tasks = model.fleet.tasks(onBoard: board.id, machine: board.machine)
        let waiting = model.waitingItemsByTask
        let attention = model.inboxItems.filter { item in
            item.group == .waiting && item.taskNumber.flatMap { model.fleet.task(for: TaskKey(machine: item.machine, number: $0)) }?.boardID == board.id
        }
        let columns = board.orderedColumns
        let filtered = model.tasks(tasks, matching: filter)
        // 絞り込み中は、合うタスクの無い列を目次からも節からも外す（0 件の見出しが並ぶと目当てのタスクが探しにくい）
        let shownColumns = filter == .all ? columns : columns.filter { column in filtered.contains { $0.columnID == column.id } }
        return ScrollViewReader { proxy in
            List {
                Section {
                    contents(shownColumns, tasks: filtered) { column in
                        expanded.insert(column.id)
                        withAnimation { proxy.scrollTo(column.id, anchor: .top) }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                .listSectionSpacing(Space.row)
                PhoneAttentionSection(items: attention, problems: [], showsMachine: false)
                if shownColumns.isEmpty, !tasks.isEmpty {
                    Section {
                        Text("条件に合うタスクはありません").foregroundStyle(.secondary)
                    }
                }
                ForEach(shownColumns) { column in
                    let shown = filtered.filter { $0.columnID == column.id }
                    let folded = column.kind == .terminal && !expanded.contains(column.id)
                    Section {
                        if !folded {
                            ForEach(shown) { task in
                                PhoneTaskRow(task: task, status: model.rowStatus(of: task, waiting: waiting[task.id] ?? []))
                            }
                        }
                    } header: {
                        header(column, count: shown.count, folded: folded)
                    }
                    .id(column.id)
                }
            }
        }
    }

    /// 節の見出し。終わりの列は押して開け閉めする
    @ViewBuilder
    private func header(_ column: BoardColumn, count: Int, folded: Bool) -> some View {
        let label = HStack(spacing: Space.inline) {
            if column.kind == .terminal {
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .rotationEffect(folded ? .zero : .degrees(90))
                    .accessibilityHidden(true)
            }
            Text(verbatim: column.label).lineLimit(1)
            Spacer()
            Text(verbatim: "\(count)").monospacedDigit()
        }
        if column.kind == .terminal {
            Button {
                withAnimation { if folded { expanded.insert(column.id) } else { expanded.remove(column.id) } }
            } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(folded ? "閉じています" : "開いています")
        } else {
            label
        }
    }

    /// 列の目次。押すとその節へ送る（畳んだ列は開いてから送る）
    private func contents(_ columns: [BoardColumn], tasks: [BoardTask], jump: @escaping (BoardColumn) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.inline) {
                ForEach(columns) { column in
                    Button {
                        jump(column)
                    } label: {
                        HStack(spacing: Space.inline) {
                            Text(column.label)
                            Text(tasks.filter { $0.columnID == column.id }.count, format: .number).monospacedDigit().opacity(0.7)
                        }
                        .chipStyle(tint: column.kind == .terminal ? .secondary : .accentColor)
                    }
                    .buttonStyle(.plain)
                    .hitTarget()
                    .accessibilityHint("この列の節へ移動します")
                }
            }
        }
    }
}
#endif
