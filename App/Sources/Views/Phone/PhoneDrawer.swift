#if os(iOS)
import SwiftUI

extension View {
    /// iPhone の画面に、右から重ねる欄を付ける（タスクの詳細・移動の欄）。開け閉めは `isOpen`、
    /// 指の動きに付いてくる途中の量は `pull`（右端のなぞり `phoneDrawerEdge` と共有する）。`panel` には閉じる処理を渡す
    func phoneDrawer<Panel: View>(
        isOpen: Binding<Bool>, pull: Binding<CGFloat>, enabled: Bool = true, @ViewBuilder panel: @escaping (_ close: @escaping () -> Void) -> Panel
    ) -> some View {
        modifier(PhoneDrawer(isOpen: isOpen, pull: pull, enabled: enabled, panel: panel))
    }

    /// 右端から左へなぞると欄を引き出す。右端の細い帯で受ける（帯の外の押下と左右のスクロールを妨げない）
    func phoneDrawerEdge(enabled: Bool, pull: Binding<CGFloat>, open: @escaping () -> Void) -> some View {
        modifier(PhoneDrawerEdge(enabled: enabled, pull: pull, open: open))
    }
}

/// 欄の幅。画面の幅の割合で、上限で止める
private func drawerWidth(in width: CGFloat) -> CGFloat {
    min(width * PhoneMetrics.drawerShare, PhoneMetrics.drawerMaxWidth)
}

private struct PhoneDrawerEdge: ViewModifier {
    let enabled: Bool
    @Binding var pull: CGFloat
    let open: () -> Void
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
                                        if reach > drawerWidth(in: width) * PhoneMetrics.drawerSnap { open() }
                                        pull = 0
                                    }
                                })
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct PhoneDrawer<Panel: View>: ViewModifier {
    @Environment(\.displayScale) private var displayScale
    @Binding var isOpen: Bool
    @Binding var pull: CGFloat
    let enabled: Bool
    let panel: (_ close: @escaping () -> Void) -> Panel
    /// 開いた欄を右へ戻している量
    @State private var push: CGFloat = 0

    func body(content: Content) -> some View {
        content.overlay {
            if enabled {
                GeometryReader { geometry in
                    let width = drawerWidth(in: geometry.size.width)
                    let shown = isOpen ? max(0, width - push) : min(pull, width)
                    if shown > 0 {
                        ZStack(alignment: .trailing) {
                            Color.black.opacity(0.3 * shown / width)
                                .ignoresSafeArea()
                                .onTapGesture { close() }
                                .accessibilityHidden(true)
                            chrome(panel(close))
                                .frame(width: width)
                                .offset(x: width - shown)
                                .gesture(
                                    DragGesture(minimumDistance: Space.row)
                                        .onChanged { push = max(0, $0.translation.width) }
                                        .onEnded { value in
                                            let reach = max(value.translation.width, value.predictedEndTranslation.width)
                                            withAnimation(.snappy) {
                                                if reach > width * PhoneMetrics.drawerSnap { isOpen = false }
                                                push = 0
                                            }
                                        })
                        }
                    }
                }
            }
        }
    }

    private func chrome(_ panel: Panel) -> some View {
        panel
            .background(Color(uiColor: .systemBackground))
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: Radius.card, bottomLeadingRadius: Radius.card))
            // 暗い外観では欄の地も薄暗くした下の画面も黒で、影だけでは縁が見えない
            .overlay(
                UnevenRoundedRectangle(topLeadingRadius: Radius.card, bottomLeadingRadius: Radius.card)
                    .strokeBorder(Color(uiColor: .separator), lineWidth: 1 / displayScale)
            )
            .shadow(color: .black.opacity(0.2), radius: 12, x: -2)
            // キーボードの分は空ける（移動の欄の一覧の下がキーボードに隠れないように）
            .ignoresSafeArea(.container, edges: .bottom)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { close() }
    }

    private func close() {
        withAnimation(.snappy) { isOpen = false }
    }
}
#endif
