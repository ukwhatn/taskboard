import SwiftUI
import TaskboardKit

/// エージェント、モデル、effort を選ぶ欄。Form の中に置く。Claude Code と Codex で同じ形にする（docs/ui-system.md「選択の形」）:
/// モデルは系統ごとの最新を横並びにし、残りは［ほかのモデル］のメニューに置く。effort はモデルが受ける段階だけを横並びにする。
/// 「デフォルトのモデル」は無い。名前の無い値は taskboard の既定（`LaunchChoice.standard(for:)`）で埋める。それでも名前の無い Codex の値（一覧に無い版の daemon）は codex の既定に印を付ける。
/// 引数がこの形に合わないもの（MCP から作った定期起動など）は「カスタムの引数」にして引数を出し、選び直すまで引数を変えない。
/// Codex のモデルの一覧が読めないマシンでは、モデルと effort の欄を出さずに codex の既定に任せる
struct LaunchChoiceFields: View {
    @Environment(AppModel.self) private var model
    @Binding var choice: LaunchChoice
    /// モデルの一覧を引くマシン
    let machine: MachineID
    /// 選べるエージェント。1 つならエージェントの行を出さない（オーケストレーターは Claude Code だけ）
    var agents: [AgentKind] = AgentKind.allCases

    var body: some View {
        // 一覧を読む .task は、いつも出ている行に付ける（一覧がまだ無い Codex では、モデルの行が無く、空の Group に付けた .task は走らなかった）。
        // エージェントの行が無いのは Claude Code だけの欄で、控えの一覧があるのでモデルの行はいつも出る
        if agents.count > 1 {
            LabeledSegmentedPicker("エージェント", selection: Binding(get: { choice.kind }, set: { choice.select(kind: $0) })) {
                ForEach(agents, id: \.self) { Text($0.label).tag($0) }
            }
            .task(id: LoadKey(machine: machine, kind: choice.kind)) { await loadModels() }
        }
        if let options {
            modelRows(options)
            effortRow(options)
        }
        if let custom = choice.custom {
            LabeledContent("カスタムの引数") {
                Text(verbatim: custom.joined(separator: " ")).textRole(.mono).textSelection(.enabled)
            }
        }
    }

    private func loadModels() async {
        switch choice.kind {
        case .claude: await model.loadClaudeModels(machine)
        case .codex: await model.loadCodexModels(machine)
        }
    }

    private struct LoadKey: Hashable {
        let machine: MachineID
        let kind: AgentKind
    }

    private var options: ConversationModelOptions? {
        let state = model.fleet.machineState(for: machine)
        switch choice.kind {
        case .claude: return ConversationModelOptions.of(.claude, codex: nil, claude: state?.claude)
        case .codex: return ConversationModelOptions.of(.codex, codex: state?.codex, claude: nil)
        }
    }

    /// 選んでいるモデルの名前（引数に書いた名前のまま）
    private var chosenModel: String? { choice.kind == .claude ? choice.model : choice.codexModel }

    /// 横並びに系統ごとの最新を出し、［ほかのモデル］から選んだものと一覧に無い名前（前に選んだ古いモデル）は横並びの終わりに足して印を付ける
    @ViewBuilder
    private func modelRows(_ options: ConversationModelOptions) -> some View {
        let current = choice.isCustom ? nil : options.selected(chosenModel)
        let unlisted = choice.isCustom || current != nil ? nil : chosenModel
        let other = options.otherModels.first { $0.value == current }
        let shown = options.models + [other, unlisted.map { ConversationModelOptions.Option(value: $0, label: $0) }].compactMap { $0 }
        LabeledSegmentedPicker("モデル", selection: Binding<String?>(get: { current ?? unlisted }, set: { if let value = $0 { select(value, in: options) } })) {
            ForEach(shown, id: \.value) { Text(verbatim: $0.label).tag(String?.some($0.value)) }
        }
        .task(id: agents.count > 1 ? nil : LoadKey(machine: machine, kind: choice.kind)) {
            if agents.count <= 1 { await loadModels() }
        }
        if !options.otherModels.isEmpty {
            LabeledContent("ほかのモデル") {
                Menu {
                    ForEach(options.otherModels, id: \.value) { option in
                        Button(option.label) { select(option.value, in: options) }
                    }
                } label: {
                    Text(verbatim: other?.label ?? String(localized: "一覧から選ぶ"))
                }
                .fixedSize()
            }
        }
    }

    @ViewBuilder
    private func effortRow(_ options: ConversationModelOptions) -> some View {
        let efforts = options.efforts(for: chosenModel)
        if !efforts.isEmpty {
            let current = choice.isCustom ? nil : choice.kind == .claude ? choice.effort?.rawValue : options.selectedEffort(choice.codexEffort, model: choice.codexModel)
            let selection = Binding<String?>(get: { current }, set: { if let value = $0 { select(effort: value) } })
            // 6 段以上（Codex の low〜persistent）は横並びに入り切らないのでメニュー（docs/ui-system.md「選択の形」）
            if efforts.count > ModelFamilies.limit {
                Picker("エフォート", selection: selection) {
                    ForEach(efforts, id: \.value) { Text(verbatim: $0.label).tag(String?.some($0.value)) }
                }
                .pickerStyle(.menu)
            } else {
                LabeledSegmentedPicker("エフォート", selection: selection) {
                    ForEach(efforts, id: \.value) { Text(verbatim: $0.label).tag(String?.some($0.value)) }
                }
            }
        }
    }

    /// 選んだモデルが受けない effort は外す（effort の無いモデルでは effort を渡さない）
    private func select(_ value: String, in options: ConversationModelOptions) {
        let efforts = options.efforts(for: value).map(\.value)
        switch choice.kind {
        case .claude:
            choice.select(model: value)
            if let effort = choice.effort, !efforts.contains(effort.rawValue) { choice.effort = nil }
        case .codex:
            choice.select(codexModel: value)
            if let effort = choice.codexEffort, !efforts.contains(effort) { choice.select(codexEffort: nil) }
        }
    }

    private func select(effort value: String) {
        switch choice.kind {
        case .claude: if let effort = Effort(rawValue: value) { choice.select(effort: effort) }
        case .codex: choice.select(codexEffort: value)
        }
    }
}
