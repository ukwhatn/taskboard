import Foundation
import Logging
import TaskboardKit

/// 指示の反映（`POST /v1/conversations/refresh`）。このマシンの会話を止めずに、taskboard の MCP を今の実行ファイルで起動し直させ、
/// 通知の文があれば Claude Code のセッションの次の発言かツールの使用の文脈に入れる（会話に発言は送らない）。
/// - 動いていて静かな会話はすぐ繋ぎ直し、生成中・問いの途中の会話は入力待ちに入ったとき（`conversationIdle`）に繋ぎ直す
/// - 止まった会話には何もしない（再開すると MCP も新しい実行ファイルで起動する）
/// - 通知の文を入れるのは、動いている Claude Code の host の会話と、終わっていないタスクに結ばれた端末の Claude Code のセッション
/// 繋ぎ直しを待つ会話は daemon の記憶だけに持つ（反映は daemon を入れ替えた後に呼ぶので、起こし直しで失っても困らない）
actor InstructionRefresh {
    static let serverName = "taskboard"

    private let conversations: ConversationService
    private let hooks: HookService
    private let state: DaemonState
    private let logger: Logger
    private var waiting: Set<String> = []

    init(conversations: ConversationService, hooks: HookService, state: DaemonState, logger: Logger) {
        self.conversations = conversations
        self.hooks = hooks
        self.state = state
        self.logger = logger
    }

    func refresh(note: String?) async -> ConversationRefreshResponse {
        let live = await conversations.liveSummaries()
        var reconnected = 0
        var deferred = 0
        var failed = 0
        for conversation in live {
            switch await reconnect(conversation.id) {
            case .done: reconnected += 1
            case .busy:
                waiting.insert(conversation.id)
                deferred += 1
            case .failed: failed += 1
            }
        }
        var noted = 0
        if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            let hostSessions = live.filter(\.isClaude).map(\.agentSessionID).filter { !$0.isEmpty }
            let terminalSessions = await terminalSessions(excluding: Set(hostSessions))
            await hooks.holdRefreshNote(note, hostSessions: hostSessions, terminalSessions: terminalSessions)
            noted = hostSessions.count + terminalSessions.count
        }
        if deferred > 0 { scheduleRetry() }
        logger.info(
            "instruction refresh",
            metadata: ["reconnected": "\(reconnected)", "deferred": "\(deferred)", "failed": "\(failed)", "noted": "\(noted)"])
        return ConversationRefreshResponse(reconnected: reconnected, deferred: deferred, failed: failed, noted: noted)
    }

    /// 会話が入力待ちに入った（`ConversationService.onIdle`）。ほかの受け手が回答を入れて次のターンを始めていれば、また待つ
    func conversationIdle(_ id: String) async {
        guard waiting.contains(id) else { return }
        if await reconnect(id) != .busy { waiting.remove(id) }
    }

    /// daemon を入れ替えた直後の会話は、記録を読み直し終えるまで静かと判定されず、入力待ちのままだと次のターンの終わりまで繋ぎ直せない。少し後に 1 回だけ試し直す
    static let retryDelay: Duration = .seconds(30)

    private func scheduleRetry() {
        Task {
            try? await Task.sleep(for: Self.retryDelay)
            await retryWaiting()
        }
    }

    private func retryWaiting() async {
        for id in waiting where await reconnect(id) != .busy { waiting.remove(id) }
    }

    private enum Outcome { case done, busy, failed }

    private func reconnect(_ id: String) async -> Outcome {
        do {
            return try await conversations.reconnectMCPIfResting(id, server: Self.serverName) ? .done : .busy
        } catch {
            logger.warning("mcp reconnect failed", metadata: ["conversation": .string(id), "error": "\(error)"])
            return .failed
        }
    }

    /// 完了・見送りでないタスクに結ばれた Claude Code のセッション。端末で動いているかは daemon に分からないので、終わったセッションにも印が残る
    private func terminalSessions(excluding host: Set<String>) async -> [String] {
        let terminalColumns = Set(await state.allBoards().flatMap { board in board.columns.filter { $0.kind == .terminal }.map { "\(board.id)/\($0.id)" } })
        var sessions: [String] = []
        for task in await state.allTasks() where !terminalColumns.contains("\(task.boardID)/\(task.columnID)") {
            for session in task.sessions where session.agent == "claude" && !host.contains(session.sessionID) && !sessions.contains(session.sessionID) {
                sessions.append(session.sessionID)
            }
        }
        return sessions
    }
}
