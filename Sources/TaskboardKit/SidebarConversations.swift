import Foundation

/// サイドバーの「会話」の組（全マシン・全案件の会話）。実行中と、最近ターンが終わった会話に分ける（`Fleet.sidebarConversations`）
public struct SidebarConversations: Hashable, Sendable {
    /// 起動中・生成中。ターンの始まりの新しい順
    public var running: [Conversation] = []
    /// 動いていない会話のうち、`window` の間にターンが終わったもの。終わった時刻の新しい順に `limit` 件まで
    public var recent: [Conversation] = []
    /// 中身が時刻で変わる最初の時刻（最近終わった会話が窓から出る）。無ければ nil
    public var validUntil: Date?

    public static let limit = 10
    public static let window: TimeInterval = 24 * 3600

    public init() {}

    public init(_ states: some Sequence<MachineState>, now: Date) {
        var running: [Conversation] = []
        var recent: [Conversation] = []
        for state in states where state.machine != nil {
            for conversation in state.conversations.values {
                // 定期起動の回は毎時のように溜まり、人が起こした会話を押し出す。説明役は記録だけで一覧に出さない
                if conversation.purpose == .schedule || conversation.purpose == .briefing { continue }
                switch conversation.phase {
                case .starting, .running:
                    running.append(conversation)
                case .idle, .waiting, .stopped:
                    if let at = conversation.lastReply?.at, now.timeIntervalSince(at) < Self.window { recent.append(conversation) }
                }
            }
        }
        // 同じ時刻は会話の作った順で決める（決めておかないと、更新のたびに行が入れ替わる）
        func newest(_ time: @escaping (Conversation) -> Date) -> (Conversation, Conversation) -> Bool {
            { a, b in time(a) != time(b) ? time(a) > time(b) : Conversation.listOrder(a, b) }
        }
        self.running = running.sorted(by: newest { $0.turnStartedAt ?? $0.createdAt })
        self.recent = Array(recent.sorted(by: newest { $0.lastReply?.at ?? .distantPast }).prefix(Self.limit))
        validUntil = self.recent.compactMap { $0.lastReply.map { $0.at.addingTimeInterval(Self.window) } }.min()
    }

    public var isEmpty: Bool { running.isEmpty && recent.isEmpty }
}

extension Conversation {
    /// プロセスが無い会話（サイドバーの「会話」の組の行に「終了」と出す）
    public var hasNoProcess: Bool { phase == .stopped || runner == .none }
}
