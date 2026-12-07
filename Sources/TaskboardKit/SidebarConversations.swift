import Foundation

/// サイドバーの「会話」の組（全マシン・全案件の会話）。実行中と、最近ターンが終わった会話に分ける（`Fleet.sidebarConversations`）。
/// 行に出す値だけを持つ。生成中の会話は統計や差分が何度も変わるので、`Conversation` を持つと表示が変わらない更新のたびにサイドバーを組み直す
public struct SidebarConversations: Hashable, Sendable {
    public struct Row: Hashable, Sendable {
        public var key: ConversationKey
        public var title: String?
        public var taskNumber: Int?
        public var taskTitle: String?
        /// プロセスが無い（「終了」と出す）
        public var ended: Bool
        /// 実行中はターンの始まり、最近終わったはターンの終わり
        public var at: Date
    }

    /// 起動中・生成中。ターンの始まりの新しい順
    public var running: [Row] = []
    /// 動いていない会話のうち、`window` の間にターンが終わったもの。終わった時刻の新しい順に `limit` 件まで
    public var recent: [Row] = []
    /// 中身が時刻で変わる最初の時刻（最近終わった会話が窓から出る）。無ければ nil
    public var validUntil: Date?

    public static let limit = 10
    public static let window: TimeInterval = 24 * 3600

    public init() {}

    public init(_ states: some Sequence<MachineState>, now: Date) {
        var running: [(Conversation, Row)] = []
        var recent: [(Conversation, Row)] = []
        for state in states where state.machine != nil {
            for conversation in state.conversations.values {
                // 定期起動の回は毎時のように溜まり、人が起こした会話を押し出す。説明役は記録だけで一覧に出さない
                if conversation.purpose == .schedule || conversation.purpose == .briefing { continue }
                let task = conversation.taskNumber.flatMap { state.tasks[TaskKey(machine: conversation.machine, number: $0)] }
                func row(at: Date) -> Row {
                    Row(key: conversation.key, title: conversation.title, taskNumber: conversation.taskNumber, taskTitle: task?.title,
                        ended: conversation.hasNoProcess, at: at)
                }
                switch conversation.phase {
                case .starting, .running:
                    running.append((conversation, row(at: conversation.turnStartedAt ?? conversation.createdAt)))
                case .idle, .waiting, .stopped:
                    if let at = conversation.lastReply?.at, now.timeIntervalSince(at) < Self.window { recent.append((conversation, row(at: at))) }
                }
            }
        }
        // 同じ時刻は会話の作った順で決める（決めておかないと、更新のたびに行が入れ替わる）
        let newest: ((Conversation, Row), (Conversation, Row)) -> Bool = { a, b in
            a.1.at != b.1.at ? a.1.at > b.1.at : Conversation.listOrder(a.0, b.0)
        }
        self.running = running.sorted(by: newest).map(\.1)
        self.recent = recent.sorted(by: newest).prefix(Self.limit).map(\.1)
        validUntil = self.recent.map { $0.at.addingTimeInterval(Self.window) }.min()
    }

    public var isEmpty: Bool { running.isEmpty && recent.isEmpty }
}

extension Conversation {
    /// プロセスが無い会話（サイドバーの「会話」の組の行に「終了」と出す）
    public var hasNoProcess: Bool { phase == .stopped || runner == .none }
}
