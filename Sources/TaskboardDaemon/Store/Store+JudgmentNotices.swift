import Foundation
import GRDB
import TaskboardKit

/// 判断待ちについて利用者から会話へ届ける知らせ（理由を選んで閉じた・問いの説明を求めた）。未受領の束（`FeedbackBundle.judgments`）として、
/// 回答と同じく `FeedbackService` が届け、受領・再試行も同じ列（`deliveredAt`・`deliveryAttempts`）で扱う。
/// 閉じた元の行（質問・文面・レビュー依頼）は消えたり書き換わったりするので、届ける文に要る題と届け先はここに写しておく
extension Store {
    static func registerJudgmentNoticeMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v56 judgment notices") { db in
            try db.create(table: "judgmentNotice") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("taskNumber", .integer).notNull().references("task", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("reason", .text)
                t.column("target", .text).notNull()
                // 問いの文・文面の題の JSON の配列
                t.column("subjects", .text).notNull()
                t.column("docName", .text)
                t.column("askId", .integer)
                t.column("questionId", .text)
                t.column("requesterSessionId", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("deliveredAt", .datetime)
                t.column("deliveryAttempts", .integer).notNull().defaults(to: 0)
            }
            try db.create(index: "judgmentNotice_undelivered", on: "judgmentNotice", columns: ["taskNumber", "deliveredAt"])
        }
    }

    struct JudgmentNoticeRow: Codable, FetchableRecord, MutablePersistableRecord {
        static let databaseTableName = "judgmentNotice"
        var id: Int64?
        var taskNumber: Int
        var kind: String
        var reason: String?
        var target: String
        var subjects: String
        var docName: String?
        var askId: Int64?
        var questionId: String?
        var requesterSessionId: String?
        var createdAt: Date
        var deliveredAt: Date?
        var deliveryAttempts: Int = 0

        mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
    }

    /// 閉じた知らせを書く（閉じる処理と同じ transaction の中で呼ぶ）。理由が無ければ書かない
    static func recordClosed(
        _ db: Database, reason: JudgmentCloseReason?, task number: Int, target: JudgmentNotice.Target, subjects: [String], docName: String?,
        askID: Int64? = nil, requester: String?, at now: Date
    ) throws {
        guard let reason else { return }
        var row = JudgmentNoticeRow(
            taskNumber: number, kind: JudgmentNotice.Kind.closed.rawValue, reason: reason.rawValue, target: target.rawValue,
            subjects: encodeJSON(subjects), docName: docName, askId: askID, requesterSessionId: requester, createdAt: now)
        try row.insert(db)
    }

    /// 問いの説明の求めを書く。同じ問いの未受領の求めがあれば書き足さない（2 回押しても会話に 1 回だけ届ける）。書いたら true
    static func recordExplain(
        _ db: Database, task number: Int, askID: Int64, questionID: String, question: String, docName: String?, requester: String?, at now: Date
    ) throws -> Bool {
        let pending = try JudgmentNoticeRow.filter(
            Column("askId") == askID && Column("questionId") == questionID && Column("kind") == JudgmentNotice.Kind.explain.rawValue
                && Column("deliveredAt") == nil
        ).fetchCount(db)
        guard pending == 0 else { return false }
        var row = JudgmentNoticeRow(
            taskNumber: number, kind: JudgmentNotice.Kind.explain.rawValue, reason: nil, target: JudgmentNotice.Target.question.rawValue,
            subjects: encodeJSON([question]), docName: docName, askId: askID, questionId: questionID, requesterSessionId: requester, createdAt: now)
        try row.insert(db)
        return true
    }

    static func docName(_ db: Database, doc docID: Int64?) throws -> String? {
        guard let docID else { return nil }
        return try String.fetchOne(db, sql: "SELECT name FROM doc WHERE id = ?", arguments: [docID])
    }

    static let undeliveredJudgmentSQL = "SELECT taskNumber FROM judgmentNotice WHERE deliveredAt IS NULL"

    static func undeliveredJudgmentRows(_ db: Database, task number: Int) throws -> [JudgmentNoticeRow] {
        try JudgmentNoticeRow.filter(Column("taskNumber") == number && Column("deliveredAt") == nil).order(Column("createdAt"), Column("id")).fetchAll(db)
    }

    static func judgmentNotice(from row: JudgmentNoticeRow) -> JudgmentNotice {
        JudgmentNotice(
            noticeID: row.id!, taskNumber: row.taskNumber, kind: JudgmentNotice.Kind(rawValue: row.kind) ?? .closed,
            reason: row.reason.flatMap(JudgmentCloseReason.init(rawValue:)), target: JudgmentNotice.Target(rawValue: row.target) ?? .question,
            subjects: decodeJSON([String].self, row.subjects) ?? [], docName: row.docName, askID: row.askId, createdAt: row.createdAt)
    }
}

extension Store {
    /// 閉じた知らせに載せる文面の呼び名（題、無ければ宛先、それも読めなければ id）
    static func draftSubject(id: String, _ draft: PanelDraft?) -> String {
        guard let draft else { return id }
        if !draft.title.isEmpty { return draft.title }
        return draft.to.isEmpty ? id : Copy.text("agent.notice.judgment.draftTo", ["to": draft.to])
    }
}
