import Foundation
import TaskboardKit

/// 届けるものの種類と、届け先が止まっているときの扱い（1 つの表）。届け先は頼んだ会話か、タスクの lead（`TaskDeliveryTarget`）
enum DeliveryKind: Hashable, Sendable {
    /// 質問の回答・レビュー・問いの説明の求め（人が答えた・頼んだ）
    case feedback
    /// 利用者が理由を選んで判断待ちを閉じた知らせだけ。会話に次の作業を作らないので、止まった会話は起こさず、次に動いたときに渡す
    case closedJudgment
    /// 委譲先の会話の知らせ（起こした側へ）。`waiting` は、委譲先が外の処理（CI・レビュー）を待つだけでターンを終えた（返事の印 `TaskboardNotice.waitingMarker`）
    case delegateNotice(waiting: Bool)
    /// リンクした PR・issue の知らせ。`actionable` は対応が要る知らせ（`LinkNotice.needsAction`）を含むか
    case linkNotice(actionable: Bool)
    /// 利用枠の上限の後の続き（会話そのものへ）
    case limitResume
    /// 決めた時刻に起こす予定（`WakeService`）。起こすために仕掛けたので、人が止めた・終了した会話も起こす
    case wake
    /// 見張った issue・PR の出来事（`WatchNotices`）。起こすために仕掛けたので、人が止めた・終了した会話も起こす
    case watch

    /// 止まった会話を起こすか。人が止めた会話を起こさないものは、人が戻すまで残す
    var wake: ConversationWakePolicy {
        switch self {
        case .feedback, .limitResume, .wake, .watch: .always
        case .delegateNotice(let waiting): waiting ? .never : .unlessStoppedByPerson
        case .linkNotice(let actionable): actionable ? .unlessStoppedByPerson : .never
        case .closedJudgment: .never
        }
    }

    /// 止まった TUI の lead を会話で戻して届けるか（`ConversationService.resumeStoppedLead`）。戻さないものは、次に動いたときに渡す
    var resumesStoppedTerminal: Bool {
        switch self {
        case .feedback, .wake, .watch: true
        case .linkNotice(let actionable): actionable
        case .delegateNotice, .limitResume, .closedJudgment: false
        }
    }

    /// まとめ方の設定（`MachineSettings.NoticeBatching`）で選ぶ種類。nil は待たずに届ける（人が答えた・頼んだもの）
    var noticeKind: MachineSettings.NoticeKind? {
        switch self {
        case .delegateNotice: .delegate
        case .linkNotice: .link
        case .watch: .watch
        case .wake: .wake
        case .feedback, .closedJudgment, .limitResume: nil
        }
    }

    /// 自分では発言を起こさず、ほかの知らせを届けるときに同じ発言に入れる
    var ridesAlong: Bool {
        if case .delegateNotice(waiting: true) = self { return true }
        return false
    }
}
