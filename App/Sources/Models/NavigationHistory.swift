import Foundation
import TaskboardKit

/// 戻る・進むで行き来する画面の場所。サイドバーの選択、開いているタスクと文書、最後に出した会話
struct NavigationPlace: Hashable {
    var sidebar: SidebarItem
    var task: TaskKey?
    var doc: DocKey?
    var conversation: ConversationKey?

    /// `other` の会話だけが後から決まった場所か（タスクを開いた後に、札が主の会話を選んだ）
    func refines(_ other: NavigationPlace) -> Bool {
        other.conversation == nil && conversation != nil && sidebar == other.sidebar && task == other.task && doc == other.doc
    }
}

/// この端末の画面の移動の履歴。ブラウザの戻る・進むと同じ積み方で、アプリを開き直すと空から始める
struct NavigationHistory {
    static let limit = 50
    private(set) var current: NavigationPlace?
    private(set) var back: [NavigationPlace] = []
    private(set) var forward: [NavigationPlace] = []

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    /// 画面の場所が変わった。前の場所を戻る側に積み、進む側を空にする
    mutating func record(_ place: NavigationPlace) {
        guard let current, place != current else {
            current = current ?? place
            return
        }
        if place.refines(current) {
            self.current = place
            return
        }
        back.append(current)
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
        forward.removeAll()
        self.current = place
    }

    /// 戻る・進むで移った後に画面が決めた細部（選んだ会話・サイドバーの選択）を、積まずに今の場所にする
    mutating func settle(_ place: NavigationPlace) {
        current = place
    }

    /// 戻る先。`isReachable` が false の場所（消えたタスク・案件）は飛ばして捨てる
    mutating func goBack(where isReachable: (NavigationPlace) -> Bool) -> NavigationPlace? {
        step(backward: true, where: isReachable)
    }

    mutating func goForward(where isReachable: (NavigationPlace) -> Bool) -> NavigationPlace? {
        step(backward: false, where: isReachable)
    }

    private mutating func step(backward: Bool, where isReachable: (NavigationPlace) -> Bool) -> NavigationPlace? {
        while let place = backward ? back.popLast() : forward.popLast() {
            guard isReachable(place) else { continue }
            if let current {
                if backward { forward.append(current) } else { back.append(current) }
            }
            current = place
            return place
        }
        return nil
    }
}
