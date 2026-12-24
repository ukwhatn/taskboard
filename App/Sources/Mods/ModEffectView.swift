import SwiftUI

/// mod が頼んだ効果（`$.ui.effect`）。押せないので、下の操作の邪魔をしない。
/// `confetti` は紙吹雪、`emoji` は絵文字が降る、`banner` は札だけ。どれも `title`・`text`・`icon` を渡すと、真ん中に札を出す。
/// 毎フレームの描画は JavaScript で回せないので、動きはアプリが持つ
struct ModEffectView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let effect = model.mods.effect {
            let seconds = min(max(Double(effect.props.number("seconds") ?? 3), 0.5), 10)
            ZStack {
                if !reduceMotion, effect.kind != "banner" { ModConfetti(effect: effect, seconds: seconds) }
                if effect.props["title"] != nil || effect.props["text"] != nil { card(effect.props) }
            }
            .id(effect.id)
            .allowsHitTesting(false)
            .task(id: effect.id) {
                try? await Task.sleep(for: .seconds(seconds))
                if !Task.isCancelled, model.mods.effect?.id == effect.id { model.mods.effect = nil }
            }
        }
    }

    private func card(_ props: ModProps) -> some View {
        VStack(spacing: Space.row) {
            if let icon = props.text("icon") {
                Image(systemName: icon).font(.system(size: 48)).foregroundStyle(props.color("color") ?? .green)
            }
            if let title = props.text("title") { Text(verbatim: title).font(.title2.weight(.semibold)).multilineTextAlignment(.center) }
            if let text = props.text("text") { Text(verbatim: text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(4) }
        }
        .padding(Space.section)
        .frame(maxWidth: 420)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Radius.composer, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct ModConfetti: View {
    private struct Piece {
        let x, speed, drift, spin, size, delay: Double
        let color: Color
        let glyph: String?
    }

    private let seconds: Double
    private let start = Date()
    private let pieces: [Piece]

    init(effect: ModEffect, seconds: Double) {
        self.seconds = seconds
        let glyphs = effect.kind == "emoji" ? (effect.props.text("emoji") ?? "🎉").map(String.init) : []
        let given = effect.props.list("colors").compactMap { if case .string(let name) = $0 { ModColor.parse(name) } else { nil } }
        let colors: [Color] = given.isEmpty ? [.red, .orange, .yellow, .green, .blue, .purple, .pink, .mint] : given
        let count = Int(min(max(effect.props.number("count") ?? (glyphs.isEmpty ? 140 : 40), 1), 400))
        pieces = (0..<count).map { index in
            Piece(
                x: .random(in: 0...1), speed: .random(in: 0.4...0.9), drift: .random(in: -60...60), spin: .random(in: 2...9), size: .random(in: 6...12),
                delay: .random(in: 0...(seconds * 0.2)), color: colors[index % colors.count], glyph: glyphs.isEmpty ? nil : glyphs[index % glyphs.count])
        }
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSince(start)
            Canvas { context, size in
                let fade = max(0, min(1, (seconds - time) / 0.5))
                for piece in pieces where time > piece.delay {
                    let local = time - piece.delay
                    let y = -20 + local * piece.speed * size.height * 3 / seconds
                    guard y < size.height + 20 else { continue }
                    var copy = context
                    copy.opacity = fade
                    copy.translateBy(x: piece.x * size.width + sin(local * 3 + piece.spin) * piece.drift, y: y)
                    if let glyph = piece.glyph {
                        copy.draw(Text(verbatim: glyph).font(.system(size: piece.size * 2.5)), at: .zero)
                    } else {
                        copy.rotate(by: .radians(local * piece.spin))
                        copy.fill(Path(CGRect(x: -piece.size / 2, y: -piece.size / 4, width: piece.size, height: piece.size / 2)), with: .color(piece.color))
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}
