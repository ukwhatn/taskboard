import Foundation

/// mod が返した部品の属性の値。関数は、押したときに JavaScript を呼び戻す id にして持つ
enum ModValue: Decodable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case list([ModValue])
    case object([String: ModValue])
    case handler(String)

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([ModValue].self) {
            self = .list(value)
        } else {
            let fields = try container.decode([String: ModValue].self)
            if fields.count == 1, case .string(let id)? = fields["fn"] { self = .handler(id) } else { self = .object(fields) }
        }
    }

    /// `JSONSerialization` と `JSONEncoder` に渡せる形（関数は落とす）
    var plain: Any {
        switch self {
        case .null, .handler: NSNull()
        case .bool(let value): value
        case .number(let value): value
        case .string(let value): value
        case .list(let values): values.map(\.plain)
        case .object(let fields): fields.mapValues(\.plain)
        }
    }
}

typealias ModProps = [String: ModValue]

extension [String: ModValue] {
    func text(_ key: String) -> String? {
        switch self[key] {
        case .string(let value)?: value
        case .number(let value)?: value.formatted(.number.grouping(.never))
        default: nil
        }
    }

    func number(_ key: String) -> CGFloat? {
        if case .number(let value)? = self[key], value.isFinite { CGFloat(value) } else { nil }
    }

    func flag(_ key: String) -> Bool? {
        if case .bool(let value)? = self[key] { value } else { nil }
    }

    func handler(_ key: String) -> String? {
        if case .handler(let id)? = self[key] { id } else { nil }
    }

    func list(_ key: String) -> [ModValue] {
        if case .list(let values)? = self[key] { values } else { [] }
    }

    func object(_ key: String) -> ModProps? {
        if case .object(let fields)? = self[key] { fields } else { nil }
    }
}

/// mod が返した部品の木（`prelude.js` の `serialize`）。値で比べ、同じなら描き直さない
struct ModNode: Decodable, Equatable, Sendable {
    let type: String
    let props: ModProps
    let children: [ModNode]

    private enum CodingKeys: String, CodingKey { case type = "t", props = "p", children = "c" }

    init(type: String, props: ModProps = [:], children: [ModNode] = []) {
        self.type = type
        self.props = props
        self.children = children
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        props = try c.decodeIfPresent(ModProps.self, forKey: .props) ?? [:]
        children = try c.decodeIfPresent([ModNode].self, forKey: .children) ?? []
    }

    /// 一覧の行の id。`key` があればそれ、無ければ位置
    func identity(at index: Int) -> String { props.text("key").map { "k:\($0)" } ?? "i:\(index)" }

    /// 自分でスクロールか大きさを決める部品か（画面の外側のスクロールと余白を付けない）
    var fillsPane: Bool {
        type == "Scroll" || (type == "Native" && ["Orchestrator", "Board", "Conversations", "Conversation"].contains(props.text("name") ?? ""))
    }
}

/// 1 つの置き場の結果。`node` は置き換えた木、`values` は元の表示の値だけを変えたもの
struct ModRender: Decodable, Equatable, Sendable {
    var node: ModNode?
    var values: ModProps?

    private enum CodingKeys: String, CodingKey { case node = "n", values = "v" }
}

/// 描く置き場 1 つの問い合わせ（`prelude.js` の `render`）
struct ModRequest: Encodable, Hashable, Sendable {
    var component: String
    var id: String?
    var task: String?
    var conversation: String?
    var board: String?
    /// 画面（Pane）を持つ mod の名前
    var mod: String?
    var input: [String: String] = [:]

    var key: String { [component, mod ?? "", id ?? "", task ?? "", conversation ?? ""].joined(separator: "|") }

    private enum CodingKeys: String, CodingKey { case key, component, id, task, conversation, board, mod, input }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(component, forKey: .component)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encodeIfPresent(task, forKey: .task)
        try c.encodeIfPresent(conversation, forKey: .conversation)
        try c.encodeIfPresent(board, forKey: .board)
        try c.encodeIfPresent(mod, forKey: .mod)
        try c.encode(input, forKey: .input)
    }
}

/// mod が登録した画面（`$.ui.pane`）
struct ModPane: Decodable, Equatable, Sendable, Identifiable {
    enum Place: String, Decodable, Sendable { case home, side, task, none }

    let mod: String
    let paneID: String
    let title: String
    let icon: String
    let place: Place
    let width: Double
    let padding: Bool
    let scroll: Bool

    var id: String { "\(mod)/\(paneID)" }

    private enum CodingKeys: String, CodingKey { case mod, paneID = "id", title, icon, place, width, padding, scroll }
}

/// mod が登録した操作（`$.command.register`）
struct ModCommand: Decodable, Equatable, Sendable, Identifiable {
    enum Place: String, Sendable { case palette, toolbar, task, conversation }

    let mod: String
    let commandID: String
    let title: String
    let icon: String
    let shortcut: String
    let keywords: [String]
    let places: [String]

    var id: String { "\(mod)/\(commandID)" }

    func shows(in place: Place) -> Bool { places.contains(place.rawValue) }

    private enum CodingKeys: String, CodingKey { case mod, commandID = "id", title, icon, shortcut, keywords, places }
}

/// 今の登録の全部（`prelude.js` の `manifest`）
struct ModManifest: Decodable, Equatable, Sendable {
    struct Entry: Decodable, Equatable, Sendable {
        var name: String
        var alive: Bool
        var errors: Int
        var hooks: Int
        /// この mod が描く置き場
        var components: [String]
    }

    var panes: [ModPane] = []
    var commands: [ModCommand] = []
    var theme: ModProps = [:]
    var components: [String] = []
    var mods: [Entry] = []

    /// その置き場を描き替える mod があるか（条件に置き場を書かない hook は、どの置き場にも当たる）
    func hooks(_ component: String) -> Bool { components.contains(component) || components.contains("*") }

    /// `names` の mod のどれかが、その置き場を描くか
    func hooks(_ component: String, by names: Set<String>) -> Bool {
        mods.contains { names.contains($0.name) && ($0.components.contains(component) || $0.components.contains("*")) }
    }
}

/// mod がアプリに頼んだ操作と、記録に残す文
struct ModOperation: Decodable, Sendable {
    var mod: String
    var op: String
    var args: ModProps
}

struct ModLog: Codable, Equatable, Sendable {
    enum Level: String, Codable, Sendable { case log, error }

    var mod: String
    var level: Level
    var text: String
}
