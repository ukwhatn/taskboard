import SwiftUI
import TaskboardKit

/// タスクの開いている質問と承認を待つ送る文面（右の欄の「文書」の節の先頭）。押すと文書を開き、本文の中のその欄まで送る
struct DocumentJudgments: View {
    @Environment(AppModel.self) private var model
    let task: BoardTask
    let documents: [Document]

    struct Item: Identifiable {
        var id: String
        var doc: Document
        var slot: String
        var symbol: String
        var title: String
        var detail: String
        var close: JudgmentClose
        /// ［閉じる］の名前。質問は束ごと閉じる
        var closeLabel: String
    }

    /// 文書の新しい順に、質問（束の中は並び順）、送る文面の順
    static func items(documents: [Document], asks: [Ask]) -> [Item] {
        documents.flatMap { doc -> [Item] in
            let questions = asks.filter { $0.docID == doc.docID && $0.status == .open }.flatMap { ask in
                ask.questions.map { q in
                    let recommended = q.options.first(where: \.isRecommended).map { String(localized: "推奨：\($0.displayLabel)") }
                    return Item(
                        id: "ask/\(ask.askID)/\(q.id)", doc: doc, slot: AppModel.formSlot(for: ask, question: q.id), symbol: "questionmark.bubble",
                        title: q.question, detail: [doc.displayTitle, recommended].compactMap { $0 }.joined(separator: "・"), close: .ask(ask),
                        closeLabel: String(localized: "質問を閉じる"))
                }
            }
            let drafts = doc.openDrafts.map { draft in
                Item(
                    id: "draft/\(doc.docID)/\(draft.id)", doc: doc, slot: DocMarker(kind: .draft, id: draft.id).slot, symbol: "paperplane",
                    title: draft.draft.title.isEmpty ? String(localized: "送る文面の承認") : draft.draft.title,
                    detail: [String(localized: "宛先：\(draft.draft.to)"), doc.displayTitle].joined(separator: "・"),
                    close: .docDraft(doc.id, draft: draft.id), closeLabel: String(localized: "文面を閉じる"))
            }
            return questions + drafts
        }
    }

    var body: some View {
        let state = model.fleet.machineState(for: task.machine)
        // 終わったタスクの待ちは古い記録なので出さない（受信箱と同じ）
        let terminal = state?.isTerminal(task) ?? false
        let items = terminal ? [] : Self.items(documents: documents, asks: state.map { Array($0.asks.values) } ?? [])
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Space.inline) {
                Text("判断待ち").textRole(.sectionTitle)
                ForEach(items) { item in
                    JudgmentRow(item: item, canClose: model.canWrite(task.machine))
                }
            }
            .padding(.bottom, Space.block)
        }
    }
}

/// 判断待ちの 1 行。押すと本文の欄へ移る。Mac は載せている間だけ右端に［閉じる］の印を出し、どの端末も右クリック（長押し）で閉じられる
private struct JudgmentRow: View {
    @Environment(AppModel.self) private var model
    let item: DocumentJudgments.Item
    let canClose: Bool
    @State private var hovering = false

    var body: some View {
        Button {
            model.openDocument(item.doc.id, at: item.slot, from: .link)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.row) {
                Image(systemName: item.symbol).foregroundStyle(.orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.callout).lineLimit(1).truncationMode(.tail)
                    Text(item.detail).textRole(.caption).lineLimit(1).truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // 載せている間だけ印の幅を空け、ほかのときは題に全幅を使わせる
                .padding(.trailing, showsCloseButton && hovering ? Self.buttonWidth : 0)
            }
            .padding(.vertical, Space.inline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .help(item.title)
        .overlay(alignment: .trailing) {
            if showsCloseButton {
                Menu {
                    JudgmentCloseItems(judgments: [item.close])
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                        .frame(width: Self.buttonWidth)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .opacity(hovering ? 1 : 0)
                .help(item.closeLabel)
                .accessibilityLabel(item.closeLabel)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            if canClose {
                Menu(item.closeLabel, systemImage: "xmark.circle") { JudgmentCloseItems(judgments: [item.close]) }
            }
        }
    }

    private var showsCloseButton: Bool {
        #if os(macOS)
        canClose
        #else
        false
        #endif
    }

    /// 押せる範囲の最小より広く取る（文書の一覧の目の印と同じ幅）
    private static let buttonWidth = HitTarget.size + Space.block
}

/// 判断待ちを閉じるメニューの項目。理由を選ぶと閉じた理由を会話へ届け、［会話に伝えずに閉じる］は何も届けない
struct JudgmentCloseItems: View {
    @Environment(AppModel.self) private var model
    let judgments: [JudgmentClose]

    var body: some View {
        Button("自分で対応した") { model.close(judgments, reason: .handled) }
        Button("不要になった") { model.close(judgments, reason: .unneeded) }
        Divider()
        Button("会話に伝えずに閉じる") { model.close(judgments) }
    }
}
