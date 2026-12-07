import Foundation
import GRDB
import TaskboardKit

/// lead の印（`task.leadAt`。NULL は lead でない）と、案件ごとの lead への指示（`board.leadInstructions`。空は既定の文だけ）
extension Store {
    static func registerLeadMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v57 lead flag") { db in
            try db.alter(table: "task") { t in
                t.add(column: "leadAt", .datetime)
            }
            try db.alter(table: "board") { t in
                t.add(column: "leadInstructions", .text).notNull().defaults(to: "")
            }
        }
    }

    /// 印を付ける・外す。付いているタスクに付け直しても、付けた時刻（サイドバーの並び）は変えない
    static func apply(lead: Bool, to row: inout TaskRow, now: Date = Date()) {
        if lead {
            if row.leadAt == nil { row.leadAt = now }
        } else {
            row.leadAt = nil
        }
    }
}
