import Foundation
import TaskboardKit

/// 会話のモデルと effort の選び方。Claude Code はマシンの一覧（読めていなければ Kit の控え）、Codex はマシンの `model/list`（隠すモデルは出さない）。
/// どちらも系統ごとの最新を主なモデルにし、残りは「ほかのモデル」に畳む（`ModelFamilies`）。Codex の一覧がまだ無いマシン（読めていない・古い daemon・codex が無い）は nil にし、
/// 欄を出さずに daemon の既定に任せる
struct ConversationModelOptions {
    struct Option: Hashable {
        let value: String
        let label: String
    }

    let models: [Option]
    /// 畳んで出すモデル（同じ系統の古い版）
    let otherModels: [Option]
    private let claude: ClaudeModels?
    /// Codex のモデルごとの effort の候補
    private let codexModels: [CodexMachineInfo.Model]?

    static func of(_ engine: Conversation.Engine, codex: CodexMachineInfo?, claude: ClaudeMachineInfo?) -> ConversationModelOptions? {
        switch engine {
        case .claude:
            let models = ClaudeModels(claude)
            return ConversationModelOptions(models: models.primary.map(option), otherModels: models.others.map(option), claude: models, codexModels: nil)
        case .codex:
            guard let listed = codex?.models?.filter({ !$0.hidden }), !listed.isEmpty else { return nil }
            let split = ModelFamilies.split(listed, family: Self.codexFamily)
            let option = { (model: CodexMachineInfo.Model) in Option(value: model.id, label: model.displayName) }
            return ConversationModelOptions(models: split.primary.map(option), otherModels: split.others.map(option), claude: nil, codexModels: listed)
        case .unknown:
            return nil
        }
    }

    /// 値は `--model` に渡す名前（`ClaudeModels.argument`）
    static func option(_ model: ClaudeMachineInfo.Model) -> Option {
        Option(value: ClaudeModels.argument(model), label: model.displayName)
    }

    /// codex の系統（`gpt-6.3-astra` の `astra`）。区切りの無い名前は系統なし
    static func codexFamily(_ model: CodexMachineInfo.Model) -> String? {
        let parts = model.id.split(separator: "-")
        return parts.count > 1 ? String(parts[parts.count - 1]) : nil
    }

    /// 名前を指定しなかったときに使うモデル。Claude Code は taskboard の既定（`LaunchChoice.standard`）、Codex は codex の既定
    var standardModel: String? {
        if let claude { return claude.standard.map(ClaudeModels.argument) }
        return (codexModels?.first(where: \.isDefault) ?? codexModels?.first)?.id
    }

    /// 欄に出す名前。nil（名前を指定せずに起こした会話）は engine が解決した名前、それも無ければ既定のモデル。一覧に無いモデルは名前のまま
    func label(_ model: String?, resolved: String? = nil) -> String {
        guard let model = model ?? resolved ?? standardModel else { return "-" }
        if let claude { return claude.label(model) }
        return codexModels?.first { $0.id == model }?.displayName ?? model
    }

    /// 一覧で印を付ける値。Claude Code は別名と `[1m]` などの書き方の違いをそろえる。nil は `label` と同じ順で引く
    func selected(_ model: String?, resolved: String? = nil) -> String? {
        guard let model = model ?? resolved ?? standardModel else { return nil }
        if let claude { return claude.argument(for: model) }
        return codexModels?.contains { $0.id == model } == true ? model : nil
    }

    /// effort の印を付ける値。Codex で未設定ならモデルの既定の effort
    func selectedEffort(_ effort: String?, model: String?) -> String? {
        if let effort { return effort }
        guard claude == nil else { return nil }
        return codexModel(model)?.defaultEffort
    }

    private func codexModel(_ model: String?) -> CodexMachineInfo.Model? {
        codexModels?.first { $0.id == model } ?? codexModels?.first(where: \.isDefault) ?? codexModels?.first
    }

    /// effort の候補。選んでいるモデル（既定なら Claude Code は全部、Codex は既定のモデル）の段階。effort の無いモデルは空
    func efforts(for model: String?) -> [Option] {
        if let claude { return claude.efforts(for: model).map { Option(value: $0.rawValue, label: $0.label) } }
        return (codexModel(model)?.efforts ?? []).map { Option(value: $0, label: Effort(rawValue: $0)?.label ?? $0) }
    }
}

extension AppModel {
    /// 会話のモデルと effort の選び方（`ConversationModelOptions.of`）
    func modelOptions(for conversation: Conversation) -> ConversationModelOptions? {
        let engines = fleet.engines(on: conversation.machine)
        return ConversationModelOptions.of(conversation.engine, codex: engines.codex, claude: engines.claude)
    }

    /// そのマシンの Claude Code のモデルの一覧（まだ読めていなければ控え）
    func claudeModels(on machine: MachineID) -> ClaudeModels {
        ClaudeModels(fleet.engines(on: machine).claude)
    }

    /// Claude Code の欄が使うモデルの一覧を、欄を出すたびに読み直す（daemon が新しい版の CLI から受けた一覧に替える。読むのは daemon のファイル 1 つ）。
    /// 読めなければ（口の無い古い daemon）前の一覧か控えのまま
    func loadClaudeModels(_ machine: MachineID) async {
        if scenario != nil {
            if let info = fixtureExtras.claude { fleet.setClaudeMachine(info, for: machine) }
            return
        }
        guard let source = fleet.terminalSource(for: machine), let info = try? await source.claudeMachine() else { return }
        // 同じ値は入れない（マシンの状態を読む画面がすべて描き直される）
        guard fleet.machineState(for: machine)?.claude != info else { return }
        fleet.setClaudeMachine(info, for: machine)
    }

    /// engine にはあるが、この画面では開けない欄（Codex でモデルの一覧が読めていない間のモデルと effort）。`/` は［端末で開く］に回す
    func unavailableFields(for conversation: Conversation) -> Set<ConversationControlField> {
        conversation.engine.supports(field: .model) && modelOptions(for: conversation) == nil ? [.model, .effort] : []
    }
}
