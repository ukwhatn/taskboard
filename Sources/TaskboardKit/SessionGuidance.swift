// ui-copy:ignore-file
// このファイルの文は、起動したエージェント（Claude Code・Codex）が読む指示で、画面には出ない（docs/ui-copy.md の対象外）。
// 起動プロンプトの既定は案件の設定に入り、人が設定の画面で書き換えるが、送る先はエージェント
import Foundation

extension PromptTemplate {
    /// 新しく作る案件の既定（タスクの中身だけ。taskboard の使い方は SessionStart hook が差し込む）
    public static let defaultBoardTemplate = Copy.template("board-start")

    /// レビュー依頼の列の既定
    public static let defaultReviewRequestTemplate = Copy.template("review-request-start")

    /// 列 id → 既定のテンプレート（新しい案件に入れる）
    public static let defaultColumnTemplates: [String: String] = ["review_req": defaultReviewRequestTemplate]
}

extension OrchestratorInfo {
    /// オーケストレーターの起動プロンプト。常駐（`OrchestratorKeeper`）と手動の起動（`POST /v1/orchestrator/start` の prompt が空のとき）が送る。
    /// オーケストレーターはタスクに結ばないので SessionStart の案内が届かず、役割はここでしか伝わらない
    public static let startPrompt = Copy.prompt("orchestrator-start")
}

// MARK: - 列の説明

/// 既定の列の説明（案件ごとに直せる）。人と紐づいたセッションが読む文で、daemon の動きは列の id で決める
public enum ColumnGuide {
    public static let defaultDescriptions: [String: String] = [
        "standing": Copy.text("agent.column.standing"),
        "review_req": Copy.text("agent.column.review_req"),
        "todo": Copy.text("agent.column.todo"),
        "planning": Copy.text("agent.column.planning"),
        "working": Copy.text("agent.column.working"),
        "review": Copy.text("agent.column.review"),
        "deploying": Copy.text("agent.column.deploying"),
        "done": Copy.text("agent.column.done"),
        "wontfix": Copy.text("agent.column.wontfix"),
    ]
}

// MARK: - 起動したセッションへの案内

/// タスクに紐づいたセッションへ SessionStart hook が差し込む文（`additionalContext`）と題（`sessionTitle`）。
/// 読むのはエージェントなので、画面の文言の規則の対象外
public enum SessionGuidance {
    /// 今の列と、案件の全部の列の id・名前・説明つきの案内。`machineName` は daemon が動く Mac の呼び名（hook は同じ Mac で動くので「この Mac」）。
    /// SessionStart hook と MCP の `session_guide` が同じ文を返す
    /// `role` は lead の印のあるタスクでの会話の役割（`MachineState.leadRole`）。lead には既定の文と案件の追加の文を、lead の委譲先には問いの送り先を案内する
    /// `boardLead` は同じ案件の lead のタスクの番号（`MachineState.boardLead`）。lead でも lead の委譲先でもない会話に、lead が必要なときの送り方を案内する
    /// `notifiesParent` はターンの終わりが起動した会話に届く会話（記録の `notifyParent`）。その会話にだけ、待つだけのターンの印（`TaskboardNotice.waitingMarker`）を案内する。
    /// MCP の instructions に置いていたときは、すべての会話が読み、委譲先でない会話も印を書いて、会話の画面に印が出ていた（#436）
    public static func text(task: BoardTask, board: Board?, machineName: String, role: LeadRole = .none, boardLead: Int? = nil, notifiesParent: Bool = false) -> String {
        var lines = [Copy.text("agent.guidance.linked", ["number": "\(task.number)", "title": task.title]), Copy.text("agent.guidance.machine", ["machine": machineName])]
        if let board { lines.append(Copy.text("agent.guidance.board", ["board": board.name])) }
        if let current = board?.orderedColumns.first(where: { $0.id == task.columnID }) {
            lines.append(Copy.text("agent.guidance.column", ["column": columnName(current)]))
        }
        lines.append(Copy.text("agent.guidance.update"))
        if case .delegateOfLead(let parent) = role {
            lines.append(Copy.text("agent.guidance.ask.delegate", ["parent": parent]))
        } else {
            lines.append(Copy.text("agent.guidance.ask"))
            if role == .none, let boardLead { lines.append(Copy.text("agent.guidance.ask.boardLead", ["number": "\(boardLead)"])) }
        }
        if notifiesParent { lines.append(Copy.text("agent.guidance.waiting")) }
        if task.title == untitledTaskTitle {
            lines.append(Copy.text("agent.guidance.untitled"))
        }
        if let board {
            lines.append(Copy.text("agent.guidance.columns"))
            lines += board.orderedColumns.map { "  - " + columnLine($0) }
        }
        if role == .lead {
            lines.append(leadInstructions(board: board))
        }
        return lines.joined(separator: "\n")
    }

    /// lead の会話への指示。全案件で同じ既定の文の後ろに、案件の追加の文（`Board.leadInstructions`）を続ける
    public static func leadInstructions(board: Board?) -> String {
        var text = defaultLeadInstructions
        if let board, !board.leadInstructions.isEmpty {
            text += "\n" + Copy.text("agent.guidance.lead.board", ["board": board.name]) + "\n" + board.leadInstructions
        }
        return text
    }

    /// lead の会話への指示の既定の文（全案件で同じ）
    public static let defaultLeadInstructions = Copy.prompt("lead-guidance")

    /// lead の印のあるタスクで会話を起動したときの最初の指示（案件と列の起動プロンプトの代わり。`PromptTemplate.template(for:in:)`）
    public static let leadStartTemplate = Copy.template("lead-start")

    /// `id（名前）`
    public static func columnName(_ column: BoardColumn) -> String { "\(column.id)（\(column.label)）" }

    /// `id（名前）: 説明`。説明が空なら名前まで
    public static func columnLine(_ column: BoardColumn) -> String {
        let summary = column.description.trimmingCharacters(in: .whitespacesAndNewlines)
        return summary.isEmpty ? columnName(column) : columnName(column) + ": " + summary
    }

    /// 会話の題。Claude Code の再開の一覧とアプリの両方で、どのタスクの会話かが分かる
    public static func title(task: BoardTask) -> String { "#\(task.number) \(task.title)" }

    /// 題を空のまま起票したタスクに daemon が付ける題。起動したセッションには、題を付けるよう案内する
    public static let untitledTaskTitle = "無題"

    /// 会話の題を付け直すときの新しい題。題が無いか、hook が付けた形（`#番号 `）のままタスクの題と違うときだけ返す。
    /// `#番号 ` で始まらない題は人が /rename で付けたものとして上書きしない
    public static func retitle(current: String?, task: BoardTask) -> String? {
        let wanted = title(task: task)
        let current = current?.trimmingCharacters(in: .whitespaces) ?? ""
        guard current.isEmpty || (current.hasPrefix("#\(task.number) ") && current != wanted) else { return nil }
        return wanted
    }

    /// MCP server の `instructions`（タスクに紐づかないセッションにも届く、taskboard の使い方の全体）
    public static let mcpInstructions = Copy.prompt("mcp-instructions")
}

