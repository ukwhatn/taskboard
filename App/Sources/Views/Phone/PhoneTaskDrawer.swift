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

/// 欄の幅。画面の幅の割合で、上限で止める
private func drawerWidth(in width: CGFloat) -> CGFloat {
    min(width * PhoneMetrics.drawerShare, PhoneMetrics.drawerMaxWidth)
}

private struct PhoneTaskDrawerEdge: ViewModifier {
    @Environment(AppModel.self) private var model
    let enabled: Bool
    @Binding var pull: CGFloat
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay(alignment: .trailing) {
                if enabled {
                    Color.clear
                        .frame(width: PhoneMetrics.edgeGrip)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: Space.row)
                                .onChanged { pull = max(0, -$0.translation.width) }
                                .onEnded { value in
                                    let reach = max(-value.translation.width, -value.predictedEndTranslation.width)
                                    withAnimation(.snappy) {
                                        if reach > drawerWidth(in: width) * PhoneMetrics.drawerSnap { model.phoneTaskDrawerOpen = true }
                                        pull = 0
                                    }
                                })
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct PhoneTaskDrawer: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    let task: TaskKey?
    @Binding var pull: CGFloat
    /// 開いた欄を右へ戻している量
    @State private var push: CGFloat = 0

    func body(content: Content) -> some View {
        content.overlay {
            if let task, let board = model.fleet.task(for: task) {
                GeometryReader { geometry in
                    let width = drawerWidth(in: geometry.size.width)
                    let shown = model.phoneTaskDrawerOpen ? max(0, width - push) : min(pull, width)
                    if shown > 0 {
                        ZStack(alignment: .trailing) {
                            Color.black.opacity(0.3 * shown / width)
                                .ignoresSafeArea()
                                .onTapGesture { close() }
                                .accessibilityHidden(true)
                            panel(board)
                                .frame(width: width)
                                .offset(x: width - shown)
                                .gesture(
                                    DragGesture(minimumDistance: Space.row)
                                        .onChanged { push = max(0, $0.translation.width) }
                                        .onEnded { value in
                                            let reach = max(value.translation.width, value.predictedEndTranslation.width)
                                            withAnimation(.snappy) {
                                                if reach > width * PhoneMetrics.drawerSnap { model.phoneTaskDrawerOpen = false }
                                                push = 0
                                            }
                                        })
                        }
                    }
                }
            }
        }
        .onChange(of: task) { _, _ in model.phoneTaskDrawerOpen = false }
    }

    private func panel(_ task: BoardTask) -> some View {
        // 会話の画面のスタックの中にあるので、NavigationStack を入れ子にせず、閉じるボタンの行を自前で置く
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: "#\(task.number)").font(.headline).monospacedDigit()
                Spacer()
                Button("閉じる", systemImage: "xmark") { close() }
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
        .background(Color(uiColor: .systemBackground))
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: Radius.card, bottomLeadingRadius: Radius.card))
        // 暗い外観では欄の地も薄暗くした会話も黒で、影だけでは縁が見えない
        .overlay(
            UnevenRoundedRectangle(topLeadingRadius: Radius.card, bottomLeadingRadius: Radius.card)
                .strokeBorder(Color(uiColor: .separator), lineWidth: 1 / displayScale)
        )
        .shadow(color: .black.opacity(0.2), radius: 12, x: -2)
        .ignoresSafeArea(edges: .bottom)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
    }

    private func close() {
        withAnimation(.snappy) { model.phoneTaskDrawerOpen = false }
    }
}
#endif
