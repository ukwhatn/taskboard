#if os(iOS)
import SwiftUI
import TaskboardKit

extension View {
    /// iPhone の会話の画面に、タスクの詳細（`TaskDetailBody`）を右から重ねる欄を付ける。開け閉めは `AppModel.phoneTaskDrawerOpen`、
    /// 指の動きに付いてくる途中の量は `pull`（右端のなぞり `phoneTaskDrawerEdge(pull:)` と共有する）
    func phoneTaskDrawer(task: TaskKey?, pull: Binding<CGFloat>) -> some View {
        modifier(PhoneTaskDrawer(task: task, pull: pull))
    }

    /// 右端から左へなぞると欄を引き出す。発言の一覧にだけ付ける（入力欄の送信のボタンと、発言の中の表やコードの左右のスクロールを妨げないよう、右端の細い帯で受ける）
    func phoneTaskDrawerEdge(enabled: Bool, pull: Binding<CGFloat>) -> some View {
        modifier(PhoneTaskDrawerEdge(enabled: enabled, pull: pull))
    }
}

private struct PhoneTaskDrawerEdge: ViewModifier {
    @Environment(AppModel.self) private var model
    let enabled: Bool
    @Binding var pull: CGFloat

    func body(content: Content) -> some View {
        content.phoneDrawerEdge(enabled: enabled, pull: $pull) { model.phoneTaskDrawerOpen = true }
    }
}

private struct PhoneTaskDrawer: ViewModifier {
    @Environment(AppModel.self) private var model
    let task: TaskKey?
    @Binding var pull: CGFloat

    func body(content: Content) -> some View {
        @Bindable var model = model
        let board = task.flatMap(model.fleet.task(for:))
        content
            .phoneDrawer(isOpen: $model.phoneTaskDrawerOpen, pull: $pull, enabled: board != nil) { close in
                if let board { panel(board, close: close) }
            }
            .onChange(of: task) { _, _ in model.phoneTaskDrawerOpen = false }
    }

    private func panel(_ task: BoardTask, close: @escaping () -> Void) -> some View {
        // 会話の画面のスタックの中にあるので、NavigationStack を入れ子にせず、閉じるボタンの行を自前で置く
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: "#\(task.number)").font(.headline).monospacedDigit()
                Spacer()
                Button("閉じる", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .hitTarget()
            }
            .padding(.leading, Space.block)
            Divider()
            TaskDetailBody(task: task) { key in
                close()
                model.phoneTaskItem = key
            }
        }
    }
}
#endif
