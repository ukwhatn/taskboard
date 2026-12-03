import SwiftUI

/// 文書の本文で選んだ所の下に浮かせる［コメント］。下に入らないか、選んだ所が下の帯に隠れていれば上に出す。選んだ所の枠が変わる（スクロール）たびに描き直すので、枠はここでだけ読む
struct FloatingCommentButton: View {
    let web: DocumentWebController
    let start: () -> Void
    @State private var size: CGSize = .zero

    var body: some View {
        GeometryReader { proxy in
            // 帯の上に重ねないよう、本文が見えている下端までを置ける範囲にする
            let limit = min(web.visibleBottom ?? proxy.size.height, proxy.size.height)
            if let rect = web.selectionRect, rect.maxY > 0, rect.minY < proxy.size.height {
                let below = rect.maxY + Space.inline
                let above = rect.minY - Space.inline - size.height
                let y = below + size.height <= limit ? below : min(max(above, 0), max(limit - size.height, 0))
                Button { start() } label: {
                    Label("コメント", systemImage: "plus.bubble")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, Space.row)
                        .frame(minHeight: HitTarget.size)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("選んだ所にコメント")
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                .offset(x: min(max(rect.minX, 0), max(proxy.size.width - size.width, 0)), y: y)
            }
        }
    }
}

/// 本文から引いた文
struct Quote: View {
    let text: String
    var lineLimit = 3

    var body: some View {
        Text(text).font(.callout).italic().foregroundStyle(.secondary).lineLimit(lineLimit)
            .padding(.leading, Space.row)
            .overlay(alignment: .leading) { Rectangle().fill(Color.orange.opacity(0.6)).frame(width: 2) }
    }
}
