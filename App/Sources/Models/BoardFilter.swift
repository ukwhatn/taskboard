import SwiftUI
import TaskboardKit

enum BoardFilter: String, CaseIterable, Identifiable {
    case active, all, waiting, running, withPR
    var id: String { rawValue }
    var label: String {
        switch self {
        case .active: String(localized: "会話あり")
        case .all: String(localized: "すべて")
        case .waiting: String(localized: "応答待ち")
        case .running: String(localized: "実行中")
        case .withPR: String(localized: "PRあり")
        }
    }
}

extension AppModel {
    /// 板の絞り込みに合うタスク。応答待ちと実行中はタスクのセッションの集まり（`activity(of:)`）で見る
    func tasks(_ tasks: [BoardTask], matching filter: BoardFilter) -> [BoardTask] {
        switch filter {
        case .active: withConversation(tasks)
        case .all: tasks
        case .waiting: tasks.filter { activity(of: $0).contains(.waiting) }
        case .running: tasks.filter { activity(of: $0).contains(.running) }
        case .withPR: tasks.filter { !$0.pullRequestLinks.isEmpty }
        }
    }

    /// 会話ありはサイドバーの木と同じ条件（終了していない会話か、対応待ちがある）
    private func withConversation(_ tasks: [BoardTask]) -> [BoardTask] {
        let waiting = waitingItemsByTask
        var active: [MachineID: Set<Int>] = [:]
        return tasks.filter { task in
            if waiting[task.id] != nil { return true }
            if active[task.machine] == nil { active[task.machine] = fleet.machineState(for: task.machine).map(sidebarActiveTasks) ?? [] }
            return active[task.machine]?.contains(task.number) == true
        }
    }
}
