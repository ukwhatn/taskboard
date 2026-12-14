#if os(macOS)
import SwiftUI
import TaskboardKit

/// 見張り盤から開く判断待ちの文書のモーダル（Mac）。タスクの画面を開かずに、文書の画面（`DocumentScreen`）だけを窓の上に重ねる。
/// 上の帯にタスク、並びの中の位置、［前の文書］［次の文書］、［タスクで開く］、閉じるを置き、戻らずに次の判断へ移れるようにする。
/// 答えて判断待ちでなくなった文書は、移るまでそのまま出す（`AppModel.judgmentSequence`）。入力を持つので、外を押しても閉じない
struct JudgmentSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageInset) private var inset
    /// 文書の画面に送っていない入力があるか（`DocumentPendingInputKey`）。帯にフォーカスがあるときの Esc で見る
    @State private var pendingInput = false

    var body: some View {
        VStack(spacing: 0) {
            if let deck = model.judgmentDeck {
                bar(deck)
                Divider()
                if let key = deck.current {
                    // 文書ごとに作り直す（TaskPanel と同じ）。使い回すと、最初に開いた文書の質問・文面のまま本文の欄の答えを送っていた
                    DocumentScreen(key: key, switchTo: { model.showJudgment($0) }, modalClose: { model.closeJudgment() })
                        .id(key)
                } else {
                    EmptyState(title: "判断待ちの文書はありません", symbol: "checkmark.circle") {
                        Button("閉じる") { model.closeJudgment() }
                            .keyboardShortcut(.cancelAction)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(
            minWidth: SheetMetrics.judgment.width, idealWidth: SheetMetrics.judgmentIdeal.width, maxWidth: SheetMetrics.judgmentMax.width,
            minHeight: SheetMetrics.judgment.height, idealHeight: SheetMetrics.judgmentIdeal.height, maxHeight: SheetMetrics.judgmentMax.height)
        .onChange(of: model.homeTiles.documents.map(\.id)) { _, _ in model.syncJudgmentIndex() }
        .onPreferenceChange(DocumentPendingInputKey.self) { pendingInput = $0 }
        // 本文にフォーカスがあれば文書の画面の Esc（書きかけを見て閉じる）が先に受ける。帯にあるときはここで受け、書きかけがあれば閉じない
        .onExitCommand { if !pendingInput { model.closeJudgment() } }
    }

    /// 上の帯: タスク（文書の題は下の文書の帯）、位置、前後、タスクで開く、閉じる
    private func bar(_ deck: JudgmentDeck) -> some View {
        let keys = model.judgmentSequence(deck)
        let position = deck.current.flatMap { keys.firstIndex(of: $0) }
        let doc = deck.current.flatMap { model.fleet.document(for: $0) }
        let task = doc.flatMap { model.fleet.task(for: TaskKey(machine: $0.machine, number: $0.taskNumber)) }
        return HStack(spacing: Space.row) {
            VStack(alignment: .leading, spacing: 0) {
                Text("判断待ちの文書").textRole(.sectionTitle)
                if let task {
                    Text("#\(task.number) \(task.title)・\(model.machineName(task.machine))").textRole(.caption).help("#\(task.number) \(task.title)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let position {
                Text("\(position + 1) / \(keys.count)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(keys.count)件中\(position + 1)件目")
            }
            if let current = deck.current, !model.judgmentPending(current) {
                Text("判断済み").font(.caption).foregroundStyle(.secondary)
            }
            Button("前の文書", systemImage: "chevron.left") { model.stepJudgment(forward: false) }
                .disabled(!model.canStepJudgmentBack)
                .help("前の判断待ちの文書")
            Button("次の文書", systemImage: "chevron.right") { model.stepJudgment(forward: true) }
                .disabled(!model.canStepJudgmentForward)
                .help("次の判断待ちの文書")
            if deck.current != nil {
                Button("タスクで開く") { model.openJudgmentInTask() }
                    .buttonStyle(.borderless)
                    .help("文書をタスクの画面で開く")
            }
            Button("閉じる", systemImage: "xmark") { model.closeJudgment() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .hitTarget()
                .help("閉じる（Esc）")
        }
        .padding(.horizontal, inset)
        .padding(.vertical, Space.row)
    }
}
#endif
