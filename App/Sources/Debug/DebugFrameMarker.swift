import SwiftUI

extension View {
    /// 確認の手順（scripts/ui）が描かれた位置を読む目印（`GET /elements` が `id` で返す）。SwiftUI の部品は、プロセスの中から読み上げの木でも
    /// NSView の階層でも位置を読めないため。`--debug-port` で起こしたときだけ置くので、普段のアプリには載らない（起動の間は変わらず、同一性も動かない）
    @ViewBuilder
    func debugFrame(_ key: String) -> some View {
        #if DEBUG && os(macOS)
        if DebugServer.isActive {
            background(DebugFrameMarker(key: key).allowsHitTesting(false))
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if DEBUG && os(macOS)
struct DebugFrameMarker: NSViewRepresentable {
    let key: String

    func makeNSView(context: Context) -> DebugFrameView { DebugFrameView() }

    func updateNSView(_ view: DebugFrameView, context: Context) {
        if view.key != key { view.key = key }
    }
}

/// 押下を受けない素の view。枠は目印を付けた部品と同じ
final class DebugFrameView: NSView {
    var key = ""

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
