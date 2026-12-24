import SwiftUI

/// mod が変えられる見た目の値（`$.theme.set`）。nil はアプリの既定
struct ModTheme: Equatable {
    var accent: Color?
    var cardColor: Color?
    var cardRadius: CGFloat?
    var columnWidth: CGFloat?
    var tileWidth: CGFloat?
    var cardLimit: Int?

    init() {}

    init(_ props: ModProps) {
        accent = props.color("accent")
        cardColor = props.color("cardColor")
        cardRadius = props.number("cardRadius").map { min(max($0, 0), 30) }
        columnWidth = props.number("columnWidth").map { min(max($0, 180), 600) }
        tileWidth = props.number("tileWidth").map { min(max($0, 180), 800) }
        cardLimit = props.number("cardLimit").map { Int(min(max($0, 1), 200)) }
    }
}

extension EnvironmentValues {
    @Entry var modTheme = ModTheme()
}

extension [String: ModValue] {
    /// `red`・`accent`・`secondary` などの名前か `#RRGGBB`。`purple/0.2` のように濃さを付けられる
    func color(_ key: String) -> Color? { text(key).flatMap(ModColor.parse) }
}

enum ModColor {
    private static let names: [String: Color] = [
        "primary": .primary, "secondary": .secondary, "accent": .accentColor, "red": .red, "orange": .orange, "yellow": .yellow, "green": .green, "mint": .mint,
        "teal": .teal, "cyan": .cyan, "blue": .blue, "indigo": .indigo, "purple": .purple, "pink": .pink, "brown": .brown, "gray": .gray, "white": .white,
        "black": .black, "clear": .clear, "fill": Color.primary.opacity(0.06), "separator": Color.primary.opacity(0.12),
    ]

    static func parse(_ text: String) -> Color? {
        let parts = text.split(separator: "/", maxSplits: 1).map(String.init)
        guard let name = parts.first else { return nil }
        let opacity = parts.count > 1 ? Double(parts[1]) ?? 1 : 1
        return (names[name] ?? hex(name))?.opacity(opacity)
    }

    private static func hex(_ text: String) -> Color? {
        guard text.hasPrefix("#"), text.count == 7, let value = UInt32(text.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}
