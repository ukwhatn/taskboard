import SwiftUI

/// 決めた大きさの面に、線と図形と、位置を決めた部品を置く。図形は 1 枚に描き、部品（`Place`）はその上に置く
struct ModCanvas<Original: View>: View {
    let node: ModNode
    let mod: String
    @ViewBuilder let original: () -> Original

    private struct Placed: Identifiable {
        let id: String
        let node: ModNode
    }

    var body: some View {
        let shapes = node.children.filter { $0.type != "Place" }
        let placed = node.children.enumerated().filter { $0.element.type == "Place" }.map { Placed(id: $0.element.identity(at: $0.offset), node: $0.element) }
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for shape in shapes { Self.draw(shape, in: &context) }
            }
            .allowsHitTesting(false)
            ForEach(placed) { item in
                VStack(alignment: .leading, spacing: 0) { ModChildren(nodes: item.node.children, mod: mod, original: original) }
                    .frame(width: item.node.props.number("width"), height: item.node.props.number("height"), alignment: .topLeading)
                    .offset(x: item.node.props.number("x") ?? 0, y: item.node.props.number("y") ?? 0)
            }
        }
        .frame(width: max(node.props.number("width") ?? 0, 0), height: max(node.props.number("height") ?? 0, 0), alignment: .topLeading)
    }

    private static func draw(_ shape: ModNode, in context: inout GraphicsContext) {
        let props = shape.props
        let path: Path
        switch shape.type {
        case "Line":
            guard let from = point(props["from"]), let to = point(props["to"]) else { return }
            path = Path { path in
                path.move(to: from)
                switch props.text("curve") {
                // 横に出て横に入る曲線（木と流れの図）と、縦の曲線
                case "horizontal":
                    let mid = (from.x + to.x) / 2
                    path.addCurve(to: to, control1: CGPoint(x: mid, y: from.y), control2: CGPoint(x: mid, y: to.y))
                case "vertical":
                    let mid = (from.y + to.y) / 2
                    path.addCurve(to: to, control1: CGPoint(x: from.x, y: mid), control2: CGPoint(x: to.x, y: mid))
                default: path.addLine(to: to)
                }
            }
        case "Path": path = ModPath.parse(props.text("d") ?? "")
        case "Rect":
            let rect = CGRect(x: props.number("x") ?? 0, y: props.number("y") ?? 0, width: props.number("width") ?? 0, height: props.number("height") ?? 0)
            path = Path(roundedRect: rect, cornerRadius: props.number("radius") ?? 0)
        case "Circle":
            let radius = props.number("r") ?? 0
            path = Path(ellipseIn: CGRect(x: (props.number("x") ?? 0) - radius, y: (props.number("y") ?? 0) - radius, width: radius * 2, height: radius * 2))
        default: return
        }
        if let fill = props.color("fill") { context.fill(path, with: .color(fill)) }
        let stroke = props.color("color") ?? (props["fill"] == nil ? .secondary : nil)
        if let stroke {
            context.stroke(
                path, with: .color(stroke),
                style: StrokeStyle(lineWidth: props.number("thickness") ?? 1.5, lineCap: .round, lineJoin: .round, dash: props.flag("dashed") == true ? [5, 3] : []))
        }
    }

    private static func point(_ value: ModValue?) -> CGPoint? {
        guard case .list(let values)? = value, values.count == 2, case .number(let x) = values[0], case .number(let y) = values[1] else { return nil }
        return CGPoint(x: x, y: y)
    }
}

/// SVG の path の `d`。M・L・H・V・C・Q・Z と、その小文字（今の位置からの相対）を読む
enum ModPath {
    static func parse(_ text: String) -> Path {
        var path = Path()
        var scanner = Tokens(text)
        var current = CGPoint.zero
        var start = CGPoint.zero
        var command: Character?
        while true {
            if let next = scanner.command() { command = next } else if !scanner.hasNumber { break }
            guard let command else { break }
            let relative = command.isLowercase
            func point() -> CGPoint? {
                guard let x = scanner.number(), let y = scanner.number() else { return nil }
                return relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
            }
            switch command.uppercased() {
            case "M":
                guard let to = point() else { return path }
                path.move(to: to)
                current = to
                start = to
            case "L":
                guard let to = point() else { return path }
                path.addLine(to: to)
                current = to
            case "H":
                guard let x = scanner.number() else { return path }
                current.x = relative ? current.x + x : x
                path.addLine(to: current)
            case "V":
                guard let y = scanner.number() else { return path }
                current.y = relative ? current.y + y : y
                path.addLine(to: current)
            case "C":
                guard let a = point(), let b = point(), let to = point() else { return path }
                path.addCurve(to: to, control1: a, control2: b)
                current = to
            case "Q":
                guard let a = point(), let to = point() else { return path }
                path.addQuadCurve(to: to, control: a)
                current = to
            case "Z":
                path.closeSubpath()
                current = start
                if !scanner.atCommand { return path }
            default: return path
            }
        }
        return path
    }

    private struct Tokens {
        private var rest: Substring

        init(_ text: String) { rest = text[...] }

        private mutating func skip() { rest = rest.drop { $0 == " " || $0 == "," || $0.isNewline || $0 == "\t" } }

        var atCommand: Bool { rest.first { !($0 == " " || $0 == "," || $0.isNewline) }?.isLetter == true }

        var hasNumber: Bool {
            guard let first = rest.first(where: { !($0 == " " || $0 == "," || $0.isNewline) }) else { return false }
            return first.isNumber || first == "-" || first == "." || first == "+"
        }

        mutating func command() -> Character? {
            skip()
            guard let first = rest.first, first.isLetter else { return nil }
            rest = rest.dropFirst()
            return first
        }

        mutating func number() -> CGFloat? {
            skip()
            var digits = ""
            var dotted = false
            while let next = rest.first {
                let exponentSign = digits.last == "e" && (next == "-" || next == "+")
                if next.isNumber || exponentSign || (digits.isEmpty && (next == "-" || next == "+")) || (next == "." && !dotted) || (next == "e" && !digits.isEmpty) {
                    if next == "." { dotted = true }
                    digits.append(next)
                    rest = rest.dropFirst()
                } else {
                    break
                }
            }
            return Double(digits).map { CGFloat($0) }
        }
    }
}
