import Foundation

/// サイドバーの「会話」の組（全マシン・全案件）。行はタスクの単位で、会話が動いているタスクと、最近ターンが終わったタスクに分ける（`Fleet.sidebarConversations`）。
/// 委譲先の会話は行にせず、そのタスクの状態（動いているか・最後に終わった時刻）に数える。タスクに結ばれていない会話は出さない。
/// 行に出す値だけを持つ。生成中の会話は統計や差分が何度も変わるので、`Conversation` を持つと表示が変わらない更新のたびにサイドバーを組み直す
public struct SidebarConversations: Hashable, Sendable {
    public struct Row: Hashable, Sendable {
        public var task: TaskKey
        public var title: String
        /// タスクの会話がどれもプロセスを持たない（「終了」と出す）
        public var ended: Bool
        /// 実行中はターンの始まりの最も新しいもの、最近終わったはターンの終わりの最も新しいもの
        public var at: Date
    }

    /// 会話が起動中・生成中のタスク。ターンの始まりの新しい順
    public var running: [Row] = []
    /// 動いている会話の無いタスクのうち、`window` の間にターンが終わったもの。終わった時刻の新しい順に `limit` 件まで
    public var recent: [Row] = []
    /// 中身が時刻で変わる最初の時刻（最近終わったタスクが窓から出る）。無ければ nil
    public var validUntil: Date?

    public static let limit = 10
    public static let window: TimeInterval = 24 * 3600

    public init() {}

    public init(_ states: some Sequence<MachineState>, now: Date) {
        var byTask: [TaskKey: [Conversation]] = [:]
        var titles: [TaskKey: String] = [:]
        for state in states where state.machine != nil {
            for conversation in state.conversations.values {
                // 定期起動の回は毎時のように溜まり、人が起こしたタスクを押し出す。説明役は記録だけで一覧に出さない
                if conversation.purpose == .schedule || conversation.purpose == .briefing { continue }
                guard let number = conversation.taskNumber else { continue }
                let key = TaskKey(machine: conversation.machine, number: number)
                guard let task = state.tasks[key] else { continue }
                byTask[key, default: []].append(conversation)
                titles[key] = task.title
            }
        }
        var running: [Row] = []
        var recent: [Row] = []
        for (key, conversations) in byTask {
            let ended = conversations.allSatisfy(\.hasNoProcess)
            let active = conversations.filter { $0.phase == .starting || $0.phase == .running }
            if let started = active.map({ $0.turnStartedAt ?? $0.createdAt }).max() {
                running.append(Row(task: key, title: titles[key] ?? "", ended: false, at: started))
            } else if let at = conversations.compactMap(\.lastReply?.at).max(), now.timeIntervalSince(at) < Self.window {
                recent.append(Row(task: key, title: titles[key] ?? "", ended: ended, at: at))
            }
        }
        // 同じ時刻はタスクの番号で決める（決めておかないと、更新のたびに行が入れ替わる）
        let newest: (Row, Row) -> Bool = { a, b in
            a.at != b.at ? a.at > b.at : (a.task.machine.rawValue, a.task.number) < (b.task.machine.rawValue, b.task.number)
        }
        self.running = running.sorted(by: newest)
        self.recent = Array(recent.sorted(by: newest).prefix(Self.limit))
        validUntil = self.recent.map { $0.at.addingTimeInterval(Self.window) }.min()
    }

    public var isEmpty: Bool { running.isEmpty && recent.isEmpty }
}

extension Conversation {
    /// プロセスが無い会話（サイドバーの「会話」の組の行に「終了」と出す）
    public var hasNoProcess: Bool { phase == .stopped || runner == .none }
}
