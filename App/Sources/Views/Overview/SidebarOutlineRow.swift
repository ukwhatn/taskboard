import SwiftUI
import TaskboardKit

/// サイドバーの行の中身。Mac の `SidebarOutlineView` と iPad の `SidebarCollection` のセルが hosting view に載せる
struct SidebarOutlineRow: View {
    let model: AppModel
    let node: SidebarOutlineNode

    var body: some View {
        SidebarOutlineRowContent(node: node)
            .labelStyle(SidebarRowLabelStyle())
            #if os(macOS)
            .imageScale(.large)
            #endif
            // 行の中身の差し替えに動きを付けない。開閉の動きの途中で差し替わると、増えた部品（畳んだ行の対応待ちの印）が
            // 透明から出る動きを持ち、後ろの窓では動きが進まず描かれないまま残った（窓の大きさを変えるまで出なかった）
            .transaction { $0.animation = nil }
            .environment(model)
    }
}

/// List の sidebar と同じく、行頭の印を決まった幅の列に置いて題の左端を揃える
private struct SidebarRowLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if os(macOS)
        HStack(alignment: .firstTextBaseline, spacing: Space.inline) {
            configuration.icon.frame(width: ListRowMetrics.icon)
            configuration.title
        }
        #else
        // iPad の List の sidebar は、行頭の印を大きく accent の色で描き、題の中の印（対応待ちの数）は大きくしない
        HStack(alignment: .firstTextBaseline, spacing: ListRowMetrics.sidebarTitleGap) {
            configuration.icon.imageScale(.large).foregroundStyle(.tint).frame(width: ListRowMetrics.icon)
            configuration.title
        }
        #endif
    }
}

private struct SidebarOutlineRowContent: View {
    @Environment(AppModel.self) private var model
    let node: SidebarOutlineNode

    var body: some View {
        switch node.kind {
        case .overview:
            HStack(spacing: Space.inline) {
                Label("すべての案件", systemImage: "square.grid.2x2")
                // 対応待ちの数（Dock のバッジと同じ数）
                SidebarCount(node: node)
            }
        case .lead:
            SidebarGroupLabel(label: String(localized: "lead"), node: node)
        case .pinned:
            SidebarGroupLabel(label: String(localized: "ピン留め"), node: node)
        case .machine(let fleetID):
            if let state = model.fleet.machines[fleetID] {
                let machine = state.machine?.id
                // 対応待ちの数は畳んでいるときだけ（`SidebarOutlineNode.waitingMark`）
                MachineHeaderLabel(fleetID: fleetID, machine: state.machine, connected: state.connected, waiting: node.waitingMark)
                    .contextMenu { MachineMenuItems(fleetID: fleetID, machine: machine) }
            }
        case .board(let machine, let id):
            if let board = model.fleet.board(id: id, on: machine) {
                HStack(spacing: Space.inline) {
                    BoardRowLabel(board: board, waiting: node.waitingMark)
                    // 数は進行中のタスク
                    SidebarCount(node: node)
                }
            }
        case .column(let label, _), .group(let label, _):
            SidebarGroupLabel(label: label, node: node)
        case .task(let key, let status):
            if let task = model.fleet.task(for: key) {
                TaskTreeRow(task: task, status: status)
            }
        case .note(let text):
            Text(text).foregroundStyle(.secondary)
        case .unassigned:
            HStack(spacing: Space.inline) {
                Label {
                    Text("タスクなし")
                } icon: {
                    // 行頭の印の accent の薄い色にせず、灰色にする
                    Image(systemName: "tray").foregroundStyle(Color.secondary)
                }
                SidebarCount(node: node)
            }
        case .noMachine:
            NoMachineRow()
        case .settings:
            Label("設定", systemImage: "gearshape")
        }
    }
}

/// 列・組の見出し（lead・ピン留めと、その中のマシンと案件の段・状態で分けた組）
private struct SidebarGroupLabel: View {
    let label: String
    let node: SidebarOutlineNode

    var body: some View {
        HStack(spacing: Space.inline) {
            Text(label).foregroundStyle(.secondary).lineLimit(1)
            // lead・ピン留めの組の中のマシンと案件の段を畳んでいるとき（ほかの見出しは数を持たず 0）
            SidebarWaitingMark(count: node.waitingMark)
            SidebarCount(node: node)
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// 題の後ろの空きと、行の右の数（`AppModel.sidebarOutlineCount`）。List の `.badge` と同じ置き方。
/// iPad は数をセルの label accessory に置き、空きを詰める（中身に置くと List より幅が数 pt 狭くなり、長い案件の名前が切れた）
private struct SidebarCount: View {
    @Environment(AppModel.self) private var model
    let node: SidebarOutlineNode

    var body: some View {
        #if os(macOS)
        Spacer(minLength: Space.row)
        if let count = model.sidebarOutlineCount(node) {
            Text(verbatim: "\(count.value)").font(.subheadline).monospacedDigit().foregroundStyle(count.waiting ? Color.orange : Color.secondary)
        }
        #else
        Spacer(minLength: 0)
        #endif
    }
}
