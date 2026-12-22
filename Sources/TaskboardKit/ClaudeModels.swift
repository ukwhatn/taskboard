import Foundation

/// そのマシンの Claude Code で選べるモデル（`GET /v1/claude`）。daemon が CLI の initialize の答えの `models` から覚えた値
public struct ClaudeMachineInfo: Codable, Hashable, Sendable {
    /// initialize の `models` の 1 件（`default` は daemon が落とす。`--model` を渡さないのと同じなので）
    public struct Model: Codable, Hashable, Sendable, Identifiable {
        /// CLI の名前（別名の `opus`、版つきの `claude-opus-4-8`）
        public var value: String
        /// CLI が解決した名前（`claude-opus-5-6`）
        public var resolvedModel: String
        public var displayName: String
        public var description: String?
        /// 選べる effort の段階。nil は effort を選べないモデル
        public var efforts: [String]?

        public var id: String { value }

        public init(value: String, resolvedModel: String, displayName: String, description: String? = nil, efforts: [String]?) {
            self.value = value
            self.resolvedModel = resolvedModel
            self.displayName = displayName
            self.description = description
            self.efforts = efforts
        }
    }

    /// nil は、まだ CLI から受けていない
    public var models: [Model]?
    /// 一覧を受けた CLI の版
    public var version: String?
    public var readAt: Date?

    public init(models: [Model]?, version: String? = nil, readAt: Date? = nil) {
        self.models = models
        self.version = version
        self.readAt = readAt
    }
}

/// モデルの名前の引き方（daemon・MCP・アプリが同じものを使う）。マシンの一覧が無ければ控えの一覧で引く
public struct ClaudeModels: Hashable, Sendable {
    public typealias Model = ClaudeMachineInfo.Model

    public let models: [Model]

    public init(_ info: ClaudeMachineInfo?) {
        if let listed = info?.models, !listed.isEmpty {
            models = listed
        } else {
            models = Self.fallback
        }
    }

    /// 一覧を返さない daemon と、まだ CLI から一覧を受けていない daemon の分。この版より前の daemon が受け付けた名前と同じにする
    public static let fallback: [Model] = {
        let all = Effort.allCases.map(\.rawValue)
        return [
            Model(value: "opus", resolvedModel: "claude-opus-5-5", displayName: "Opus 5.5", efforts: all),
            Model(value: "sonnet", resolvedModel: "claude-sonnet-5", displayName: "Sonnet 5", efforts: all),
            Model(value: "fable", resolvedModel: "claude-fable-5-1", displayName: "Fable 5.1", efforts: all),
            Model(value: "haiku", resolvedModel: "claude-haiku-5-5", displayName: "Haiku 5.5", efforts: all),
            Model(value: "claude-sonnet-5-5", resolvedModel: "claude-sonnet-5-5", displayName: "Sonnet 5.5", efforts: all),
        ]
    }()

    /// CLI の別名。`model(named:)` は、一覧に別名の行が無いとき解決した名前の系統（`claude-<別名>-`）で引く
    static let aliases: Set<String> = ["opus", "sonnet", "haiku", "fable"]

    /// 横並びに出す主なモデル: 系統（opus・sonnet・fable・haiku）ごとの最新。CLI は別名の行を版つきの名前で返すことがある
    /// （2.1.354 は `opus` の行が無く Opus 5.6 が `claude-opus-5-6` で来た）ので、別名かどうかでなく解決した名前の系統で分ける
    public var primary: [Model] { ModelFamilies.split(models, family: Self.family).primary }
    /// 主なモデルに入らないもの（同じ系統の古い版）
    public var others: [Model] { ModelFamilies.split(models, family: Self.family).others }

    /// 系統の最新の Opus（`LaunchChoice.standard` の `opus` が指す先）
    public var standard: Model? { model(named: "opus") }

    /// 別名・版つきの名前・解決した名前（`[1m]` の有無を問わない）から引く。
    /// 別名の行が一覧に無ければ（CLI は起動のたびに一覧を返し、別名の行が版つきの名前で来ることがある）、その系統の一覧で先のものを引く
    public func model(named name: String) -> Model? {
        if let exact = models.first(where: { $0.value == name }) { return exact }
        let base = Self.base(name)
        if let resolved = models.first(where: { Self.base($0.resolvedModel) == base }) { return resolved }
        guard Self.aliases.contains(name) else { return nil }
        return models.first { Self.base($0.resolvedModel).hasPrefix("claude-\(name)-") }
    }

    /// `--model` に渡す値。一覧に無い名前は nil
    public func argument(for name: String) -> String? {
        model(named: name).map(Self.argument)
    }

    /// 解決した名前。`[1m]` は付けない（2.1.316・2.1.354 とも、付けなくても Opus・Fable・Sonnet・Haiku は 1M で起きると実測、2026-12-22）
    public static func argument(_ model: Model) -> String {
        base(model.resolvedModel)
    }

    /// 画面と MCP の応答に出す名前。一覧に無い名前はそのまま
    public func label(_ name: String) -> String {
        model(named: name)?.displayName ?? name
    }

    /// 選べる effort。nil（既定のモデル）と一覧に無いモデルは全部、effort を選べないモデルは空。`Effort` に無い段階は落とす
    public func efforts(for name: String?) -> [Effort] {
        guard let name, let model = model(named: name) else { return Effort.allCases }
        guard let efforts = model.efforts else { return [] }
        return Effort.allCases.filter { efforts.contains($0.rawValue) }
    }

    /// 断りの文に並べる名前
    public var names: [String] { models.map(\.value) }

    /// `claude-<系統>-…` の系統
    private static func family(_ model: Model) -> String? {
        let parts = base(model.resolvedModel).split(separator: "-")
        return parts.count > 1 && parts[0] == "claude" ? String(parts[1]) : nil
    }

    private static func base(_ name: String) -> String {
        name.hasSuffix("[1m]") ? String(name.dropLast(4)) : name
    }
}

/// モデルの一覧を、系統ごとの最新（横並びに出す）と残り（［ほかのモデル］）に分ける。一覧は新しい順に来るので、系統ごとの先頭を取る。
/// 横並びは 5 個まで（docs/ui-system.md「選択の形」）なので、系統が 6 つ以上あれば先に来た 5 個にする。系統の分からないものは残りに置く
public enum ModelFamilies {
    public static let limit = 5

    public static func split<T>(_ items: [T], family: (T) -> String?) -> (primary: [T], others: [T]) {
        var seen: Set<String> = []
        var primary: [T] = []
        var others: [T] = []
        for item in items {
            if let name = family(item), primary.count < limit, seen.insert(name).inserted {
                primary.append(item)
            } else {
                others.append(item)
            }
        }
        return (primary, others)
    }
}
