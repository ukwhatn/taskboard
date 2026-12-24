import SwiftUI
import TaskboardKit

/// mod が返した部品の木を描く。`original` は、包んだときに中へ入れるアプリの元の表示（`next(e)` の結果）
struct ModNodeView<Original: View>: View {
    let node: ModNode
    /// 画像を探す mod の名前
    var mod: String = ""
    @ViewBuilder let original: () -> Original

    var body: some View {
        ModElement(node: node, mod: mod, original: original).modifier(ModBoxStyle(node: node, isCard: node.type == "Card"))
    }
}

extension ModNodeView where Original == EmptyView {
    init(node: ModNode, mod: String = "") {
        self.init(node: node, mod: mod) { EmptyView() }
    }
}

/// 子の並び。`key` を付けた子は、並びが変わっても同じものとして扱う
struct ModChildren<Original: View>: View {
    let nodes: [ModNode]
    let mod: String
    @ViewBuilder let original: () -> Original

    private struct Item: Identifiable {
        let id: String
        let node: ModNode
    }

    var body: some View {
        // 同じ key が 2 つあると SwiftUI の並びが壊れるので、2 つ目からは位置で見分ける
        var seen = Set<String>()
        let items = nodes.enumerated().map { index, node in
            let id = node.identity(at: index)
            return Item(id: seen.insert(id).inserted ? id : "i:\(index)", node: node)
        }
        ForEach(items) { ModNodeView(node: $0.node, mod: mod, original: original) }
    }
}

private struct ModElement<Original: View>: View {
    @Environment(AppModel.self) private var model
    let node: ModNode
    let mod: String
    @ViewBuilder let original: () -> Original

    private var props: ModProps { node.props }
    private var children: ModChildren<Original> { ModChildren(nodes: node.children, mod: mod, original: original) }

    var body: some View {
        switch node.type {
        case "Row":
            HStack(alignment: ModLayout.vertical(props.text("align")), spacing: ModLayout.gap(props, Space.row)) { children }
        case "Column", "Box", "Card":
            VStack(alignment: ModLayout.horizontal(props.text("align")), spacing: ModLayout.gap(props, node.type == "Column" ? Space.row : Space.inline)) { children }
        case "Layer":
            ZStack(alignment: ModLayout.alignment(props.text("align"))) { children }
        case "Grid":
            let gap = ModLayout.gap(props, Space.block)
            let item = GridItem(.flexible(), spacing: gap, alignment: .topLeading)
            LazyVGrid(
                columns: props.number("columns").map { Array(repeating: item, count: Int(min(max($0, 1), 24))) }
                    ?? [GridItem(.adaptive(minimum: max(props.number("minColumn") ?? BoardMetrics.columnWidth, 40)), spacing: gap, alignment: .topLeading)],
                alignment: .leading, spacing: gap
            ) { children }
        case "Flow":
            FlowRow(spacing: ModLayout.gap(props, Space.inline), lineSpacing: ModLayout.gap(props, Space.inline)) { children }
        case "Scroll": scroll
        case "Spacer": Spacer(minLength: props.number("min") ?? 0)
        case "Divider": Divider()
        case "Text": ModText(props: props)
        case "Icon":
            Image(systemName: props.text("name") ?? "questionmark.square.dashed")
                .font(.system(size: props.number("size") ?? 13))
                .foregroundStyle(props.color("color") ?? .primary)
                .accessibilityHidden(props.text("tooltip") == nil)
        case "Image": ModImage(props: props, mod: mod)
        case "Badge": Chip(text: props.text("text") ?? "", symbol: props.text("icon"), tint: props.color("color") ?? .secondary)
        case "Button": button
        case "Toggle": ModToggle(props: props)
        case "Input": ModInput(props: props)
        case "Picker": ModPicker(props: props)
        case "Menu":
            Menu { children } label: {
                if let icon = props.text("icon") { Label(props.text("title") ?? "", systemImage: icon) } else { Text(verbatim: props.text("title") ?? "") }
            }
            .fixedSize()
        case "Progress": ModProgress(props: props)
        case "Chart": ModChart(props: props)
        case "Html":
            let html = props.text("html") ?? ""
            if PanelHTMLCheck.isAllowed(html) {
                PanelHTMLView(html: html, webLinksOnly: true)
            } else {
                Text("scriptか外部の読み込みを含むHTMLは表示できません").textRole(.secondary)
            }
        case "Native": ModNative(props: props, original: original)
        case "Canvas": ModCanvas(node: node, mod: mod, original: original)
        case "Time":
            if let time = props.number("at") {
                LiveClock(every: 60) { now in
                    Text(verbatim: RelativeTime.text(Date(timeIntervalSince1970: Double(time) / 1000), now: now)).modifier(ModTextStyle(props: props))
                }
            }
        default:
            // Canvas の外に置いた図形など。描けないものは出さない
            EmptyView()
        }
    }

    @ViewBuilder
    private var scroll: some View {
        let axis = props.text("axis") ?? "vertical"
        let axes: Axis.Set = axis == "both" ? [.horizontal, .vertical] : axis == "horizontal" ? .horizontal : .vertical
        ScrollView(axes) {
            VStack(alignment: .leading, spacing: ModLayout.gap(props, Space.row)) { children }
                .padding(ModLayout.insets(props["contentPadding"]))
                .frame(maxWidth: axis == "vertical" ? .infinity : nil, alignment: .topLeading)
        }
        // 2 方向のスクロールでは、面より小さい中身が真ん中に置かれる。上と左に寄せる
        .defaultScrollAnchor(.topLeading)
    }

    @ViewBuilder
    private var button: some View {
        let title = props.text("title") ?? ""
        let button = Button(role: props.flag("destructive") == true ? .destructive : nil) {
            if let handler = props.handler("onPress") { model.mods.invoke(handler) }
        } label: {
            if !node.children.isEmpty {
                HStack(spacing: Space.inline) { children }
            } else if let icon = props.text("icon"), title.isEmpty {
                Image(systemName: icon)
            } else if let icon = props.text("icon") {
                Label(title, systemImage: icon)
            } else {
                Text(verbatim: title)
            }
        }
        .disabled(props.flag("disabled") == true)
        switch props.text("style") {
        case "primary": button.buttonStyle(.borderedProminent)
        case "plain": button.buttonStyle(.plain).hitTarget()
        case "link": button.buttonStyle(.borderless)
        default: button.buttonStyle(.bordered)
        }
    }
}

// MARK: 並べ方

enum ModLayout {
    /// `inline`・`row`・`block`・`section`（アプリの余白の役割。`Space`）か数
    static func space(_ value: ModValue?) -> CGFloat? {
        switch value {
        case .number(let number)?: CGFloat(min(max(number, 0), 400))
        case .string("none")?: 0
        case .string("inline")?: Space.inline
        case .string("row")?: Space.row
        case .string("block")?: Space.block
        case .string("section")?: Space.section
        default: nil
        }
    }

    static func gap(_ props: ModProps, _ standard: CGFloat) -> CGFloat { space(props["gap"]) ?? standard }

    /// 1 つの値か、`{ x, y, top, bottom, left, right }`
    static func insets(_ value: ModValue?) -> EdgeInsets {
        if let all = space(value) { return EdgeInsets(top: all, leading: all, bottom: all, trailing: all) }
        guard case .object(let sides)? = value else { return EdgeInsets() }
        let x = space(sides["x"]) ?? 0, y = space(sides["y"]) ?? 0
        return EdgeInsets(
            top: space(sides["top"]) ?? y, leading: space(sides["left"]) ?? x, bottom: space(sides["bottom"]) ?? y, trailing: space(sides["right"]) ?? x)
    }

    static func horizontal(_ name: String?) -> HorizontalAlignment {
        switch name {
        case "center": .center
        case "right": .trailing
        default: .leading
        }
    }

    static func vertical(_ name: String?) -> VerticalAlignment {
        switch name {
        case "top": .top
        case "bottom": .bottom
        case "baseline": .firstTextBaseline
        default: .center
        }
    }

    static func alignment(_ name: String?) -> Alignment {
        switch name {
        case "center": .center
        case "top": .top
        case "bottom": .bottom
        case "left": .leading
        case "right": .trailing
        case "topRight": .topTrailing
        case "bottomLeft": .bottomLeading
        case "bottomRight": .bottomTrailing
        default: .topLeading
        }
    }
}

/// どの部品にも付けられる枠・地・余白・押す・ドラッグ
private struct ModBoxStyle: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.modTheme) private var theme
    let node: ModNode
    let isCard: Bool

    private var props: ModProps { node.props }

    func body(content: Content) -> some View {
        let press = node.type == "Button" ? nil : props.handler("onPress")
        let drop = props.handler("onDropTask")
        let task = props.text("draggable")
        if press == nil, drop == nil, task == nil {
            box(content)
        } else {
            box(content)
                .contentShape(Rectangle())
                .modifier(ModPress(handler: press))
                .modifier(ModDrag(task: task))
                .modifier(ModDrop(handler: drop))
        }
    }

    private func box(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: props.number("radius") ?? (isCard ? theme.cardRadius ?? Radius.card : 0), style: .continuous)
        let fill = props.color("background") ?? (isCard ? theme.cardColor ?? Color.primary.opacity(0.06) : .clear)
        let grows = props.text("width") == "fill" || isCard && props["width"] == nil
        let align = ModLayout.alignment(props.text("align"))
        return content
            .padding(props["padding"].map { ModLayout.insets(.some($0)) } ?? (isCard ? ModLayout.insets(.number(Double(Space.card))) : EdgeInsets()))
            .frame(width: props.number("width"), height: props.number("height"), alignment: align)
            .frame(
                minWidth: props.number("minWidth"), maxWidth: grows ? .infinity : props.number("maxWidth"), minHeight: props.number("minHeight"),
                maxHeight: props.text("height") == "fill" ? .infinity : props.number("maxHeight"), alignment: align)
            .background(shape.fill(fill))
            .overlay {
                shape.strokeBorder(
                    props.color("border") ?? .clear,
                    style: StrokeStyle(lineWidth: props.number("borderWidth") ?? 1, dash: props.flag("dashed") == true ? [5, 3] : []))
                    .allowsHitTesting(false)
            }
            .clipShape(ModClip(radius: props.flag("clip") == true ? props.number("radius") ?? 0 : nil))
            .opacity(props.number("opacity").map(Double.init) ?? 1)
            .help(props.text("tooltip") ?? "")
    }
}

/// 切り抜かないときは、はみ出した分もそのまま出す
private struct ModClip: Shape {
    let radius: CGFloat?

    func path(in rect: CGRect) -> Path {
        guard let radius else { return Path(rect.insetBy(dx: -10_000, dy: -10_000)) }
        return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
    }
}

private struct ModPress: ViewModifier {
    @Environment(AppModel.self) private var model
    let handler: String?

    func body(content: Content) -> some View {
        if let handler {
            content.onTapGesture { model.mods.invoke(handler) }.accessibilityAddTraits(.isButton).accessibilityAction { model.mods.invoke(handler) }
        } else {
            content
        }
    }
}

private struct ModDrag: ViewModifier {
    @Environment(AppModel.self) private var model
    let task: String?

    func body(content: Content) -> some View {
        if let task, let key = model.modTaskKey(task) { content.draggable(TaskDrag.payload(key)) } else { content }
    }
}

private struct ModDrop: ViewModifier {
    @Environment(AppModel.self) private var model
    let handler: String?
    @State private var targeted = false

    func body(content: Content) -> some View {
        if let handler {
            content
                .background(targeted ? AnyShapeStyle(.tint.opacity(0.08)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .dropDestination(for: String.self) { payloads, _ in
                    let keys = payloads.compactMap(TaskDrag.key(from:))
                    for key in keys { model.mods.invoke(handler, .task(AppModel.modID(key))) }
                    return !keys.isEmpty
                } isTargeted: { targeted = $0 }
        } else {
            content
        }
    }
}

// MARK: 文字と画像

private struct ModText: View {
    @Environment(AppModel.self) private var model
    let props: ModProps

    var body: some View {
        let text = props.text("text") ?? ""
        Group {
            if props.flag("markdown") == true,
                let rich = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            {
                Text(rich).environment(\.openURL, OpenURLAction { url in
                    if url.scheme?.lowercased() == "taskboard" { model.open(url, from: .app) } else if ExternalLinks.isWeb(url) { ExternalLinks.open(url) }
                    return .handled
                })
            } else {
                Text(verbatim: text)
            }
        }
        .modifier(ModTextStyle(props: props))
        .modifier(ModSelectable(on: props.flag("selectable") == true))
    }
}

private struct ModSelectable: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on { content.textSelection(.enabled) } else { content }
    }
}

private struct ModTextStyle: ViewModifier {
    let props: ModProps

    func body(content: Content) -> some View {
        let lines = props.number("lines").map { Int(max($0, 1)) }
        content
            .font(font)
            .italic(props.flag("italic") == true)
            .strikethrough(props.flag("strike") == true)
            .foregroundStyle(props.color("color") ?? .primary)
            .lineLimit(lines)
            .truncationMode(props.text("truncate") == "middle" ? .middle : .tail)
            .multilineTextAlignment(props.text("align") == "center" ? .center : props.text("align") == "right" ? .trailing : .leading)
    }

    private var font: Font {
        let base: Font =
            switch props["size"] {
            case .number(let points)?: .system(size: CGFloat(min(max(points, 6), 200)))
            case .string("caption")?: .caption
            case .string("small")?: .callout
            case .string("headline")?: .headline
            case .string("title")?: .title2.weight(.semibold)
            case .string("large")?: .largeTitle.weight(.semibold)
            default: .body
            }
        let weighted =
            switch props.text("weight") {
            case "medium": base.weight(.medium)
            case "semibold": base.weight(.semibold)
            case "bold": base.weight(.bold)
            case "light": base.weight(.light)
            default: base
            }
        return props.flag("mono") == true ? weighted.monospaced() : props.flag("digits") == true ? weighted.monospacedDigit() : weighted
    }
}

/// mod のフォルダの中の画像。外の URL は読まない
private struct ModImage: View {
    @Environment(AppModel.self) private var model
    let props: ModProps
    let mod: String

    var body: some View {
        #if os(macOS)
        if let url = model.mods.folder?.asset(props.text("file") ?? "", of: mod), let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: props.text("fit") == "fill" ? .fill : .fit)
        } else {
            Image(systemName: "photo").foregroundStyle(.secondary)
        }
        #endif
    }
}

// MARK: 入力

/// 押した値を先に出し、mod が描き直した値が届いたらそれに合わせる
private struct ModToggle: View {
    @Environment(AppModel.self) private var model
    let props: ModProps
    @State private var on = false

    var body: some View {
        let given = props.flag("value") == true
        Toggle(props.text("title") ?? "", isOn: Binding(get: { on }, set: { value in
            on = value
            if let handler = props.handler("onChange") { model.mods.invoke(handler, .bool(value)) }
        }))
        .onChange(of: given, initial: true) { _, value in on = value }
    }
}

private struct ModInput: View {
    @Environment(AppModel.self) private var model
    let props: ModProps
    @State private var text = ""
    @State private var report: Task<Void, Never>?

    var body: some View {
        let given = props.text("value") ?? ""
        TextField(props.text("placeholder") ?? "", text: $text, axis: props.flag("multiline") == true ? .vertical : .horizontal)
            .textFieldStyle(.roundedBorder)
            .onChange(of: given, initial: true) { _, value in if value != text { text = value } }
            .onChange(of: text) { _, value in
                // 1 字ごとに JavaScript を呼ばず、打つのが止まってから渡す
                guard value != given, let handler = props.handler("onChange") else { return }
                report?.cancel()
                report = Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    model.mods.invoke(handler, .text(value))
                }
            }
            .onSubmit {
                report?.cancel()
                guard let handler = props.handler("onSubmit") else { return }
                model.mods.invoke(handler, .text(text))
                if props.flag("clearOnSubmit") == true { text = "" }
            }
    }
}

private struct ModPicker: View {
    @Environment(AppModel.self) private var model
    let props: ModProps
    @State private var picked = ""

    private struct Option: Identifiable {
        let id: String
        let label: String
    }

    var body: some View {
        let given = props.text("value") ?? ""
        let options = props.list("options").compactMap { option -> Option? in
            switch option {
            case .string(let text): Option(id: text, label: text)
            case .object(let fields): fields.text("value").map { Option(id: $0, label: fields.text("label") ?? $0) }
            default: nil
            }
        }
        Group {
            if props.text("style") == "chips" {
                FlowRow(spacing: Space.inline, lineSpacing: Space.inline) {
                    ForEach(options) { option in ChipButton(text: option.label, selected: picked == option.id) { pick(option.id) } }
                }
            } else {
                Picker(props.text("title") ?? "", selection: Binding(get: { picked }, set: pick)) {
                    ForEach(options) { Text(verbatim: $0.label).tag($0.id) }
                }
                .fixedSize()
            }
        }
        .onChange(of: given, initial: true) { _, value in picked = value }
    }

    private func pick(_ value: String) {
        picked = value
        if let handler = props.handler("onChange") { model.mods.invoke(handler, .text(value)) }
    }
}

// MARK: 量とグラフ

private struct ModProgress: View {
    let props: ModProps

    var body: some View {
        let value = min(max(Double(props.number("value") ?? 0), 0), 1)
        // ProgressView は色と太さを変えられないので、帯で描く
        Capsule().fill(Color.primary.opacity(0.1))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in Capsule().fill(props.color("color") ?? .accentColor).frame(width: proxy.size.width * value) }
            }
            .frame(height: props.number("thickness") ?? OverviewMetrics.barHeight)
            .frame(maxWidth: .infinity)
            .accessibilityElement()
            .accessibilityValue(Text(verbatim: "\(Int(value * 100))%"))
    }
}

private struct ModChart: View {
    let props: ModProps

    var body: some View {
        let series = props.list("series").compactMap { value -> PanelSeries? in
            guard case .object(let fields) = value else { return nil }
            let points = fields.list("points").compactMap { point -> PanelPoint? in
                guard case .object(let fields) = point, let y = fields.number("y") else { return nil }
                return PanelPoint(x: fields.text("x") ?? "", y: Double(y))
            }
            return PanelSeries(name: fields.text("name") ?? "", points: points)
        }
        PanelChartView(
            chart: PanelChart(
                style: props.text("kind") == "line" ? .line : .bar, unit: props.text("unit") ?? "", series: series, target: props.number("target").map(Double.init),
                targetLabel: props.text("targetLabel") ?? ""))
    }
}

// MARK: アプリの画面を埋める

private struct ModNative<Original: View>: View {
    @Environment(AppModel.self) private var model
    let props: ModProps
    @ViewBuilder let original: () -> Original

    var body: some View {
        switch props.text("name") {
        case "Original": original()
        case "Orchestrator":
            if let machine = props.text("machine").map(MachineID.init(rawValue:)) ?? model.orchestratorMachine {
                // 同じ会話を 2 か所で開かない（中央でオーケストレーターを開いている間）
                if case .orchestrator(let shown) = model.sidebar, shown == machine {
                    Text("オーケストレーターは中央に表示しています").textRole(.secondary).padding(Space.block)
                } else {
                    OrchestratorScreen(machine: machine, embedded: true).id(machine)
                }
            } else {
                Text("オーケストレーターはありません").textRole(.secondary).padding(Space.block)
            }
        case "Board": OverviewBoard()
        case "Conversations": ConversationBoard()
        case "Conversation":
            if let key = props.text("conversation").flatMap(model.modConversationKey), let conversation = model.fleet.conversation(for: key) {
                ConversationStage(conversation: conversation)
            }
        case "TaskCard":
            if let task = model.modTask(props) {
                TaskCardButton(task: task, signals: model.cardSignals(for: task), scheduleName: model.schedule(forTask: task.id)?.name).equatable()
            }
        case "ConversationCard":
            if let key = props.text("conversation").flatMap(model.modConversationKey),
                let tile = ConversationTileGroup.allCases.lazy.flatMap({ model.fleet.conversationTiles[$0] }).first(where: { $0.id == key })
            {
                ConversationTileView(tile: tile, detail: model.tileDetail(tile, links: true)).equatable()
            }
        default: EmptyView()
        }
    }
}
