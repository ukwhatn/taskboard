import Foundation
import TaskboardKit

/// 判断待ち（文書の質問・送る文面・文書のレビュー依頼）を答えずに閉じる。理由（自分で対応した・不要になった）を選べば会話へ届け、
/// 選ばなければ何も送らない（`docs/ux-principles.md`「不要にする」）。
/// 閉じた状態は daemon が持つので、受信箱・判断待ち・文書の欄・サイドバーの札から同時に消える。会話が出し直すと、また出る
enum JudgmentClose: Hashable {
    case ask(Ask)
    case docDraft(DocKey, draft: String)
    case panelDraft(TaskKey, part: String)
    case reviewRequest(TaskKey)

    init?(_ item: InboxItem) {
        switch item.kind {
        case .question(let ask): self = .ask(ask)
        case .docDraft(let doc, let draft): self = .docDraft(doc.id, draft: draft.id)
        case .panelDraft(let panel, let part): self = .panelDraft(panel.id, part: part.id)
        case .reviewRequest(let request): self = .reviewRequest(request.id)
        default: return nil
        }
    }

    var machine: MachineID {
        switch self {
        case .ask(let ask): ask.machine
        case .docDraft(let doc, _): doc.machine
        case .panelDraft(let task, _), .reviewRequest(let task): task.machine
        }
    }
}

extension AppModel {
    /// タスクの閉じられる判断待ち。非表示にしたものも含める（隠しても依頼は残っている）
    func closableJudgments(for task: TaskKey) -> [JudgmentClose] {
        guard let state = fleet.machineState(for: task.machine) else { return [] }
        return state.inboxItems().filter { $0.group == .waiting && $0.taskKey == task }.compactMap(JudgmentClose.init)
    }

    func close(_ judgments: [JudgmentClose], reason: JudgmentCloseReason? = nil) {
        guard !judgments.isEmpty else { return }
        let window = beginAction()
        Task {
            for judgment in judgments {
                do {
                    let source = try requireSource(judgment.machine)
                    switch judgment {
                    case .ask(let ask): try await source.cancelAsk(id: ask.askID, reason: reason)
                    case .docDraft(let doc, let draft): try await source.closeDocDraft(doc: doc.id, draft: draft, reason: reason)
                    case .panelDraft(let task, let part): _ = try await source.closePanelDraft(task: task.number, part: part, reason: reason)
                    case .reviewRequest(let task): try await source.closeReviewRequest(task: task.number, reason: reason)
                    }
                } catch {
                    fail("判断待ちを閉じられませんでした", error, in: window)
                    return
                }
            }
        }
    }
}
