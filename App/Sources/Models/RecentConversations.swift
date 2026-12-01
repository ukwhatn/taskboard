import Foundation
import TaskboardKit

/// この端末で最近画面に出した会話（新しい順、`limit` 件まで）。⌘K の空欄の先頭と［直前の会話へ移動］が使う。
/// 端末をまたいで揃えない（見た順は端末ごとの操作の記録）。`AppDefaults.store` に残し、アプリを開き直しても続きから使う
struct RecentConversations {
    static let limit = 20
    private(set) var keys: [ConversationKey]
    private let store: UserDefaults

    init(store: UserDefaults) {
        self.store = store
        keys = (store.stringArray(forKey: AppPreferences.recentConversationsKey) ?? []).compactMap(Self.key)
    }

    /// 画面に出した。先頭に移す
    mutating func note(_ key: ConversationKey) {
        guard keys.first != key else { return }
        keys.removeAll { $0 == key }
        keys.insert(key, at: 0)
        if keys.count > Self.limit { keys.removeLast(keys.count - Self.limit) }
        store.set(keys.map(Self.stored), forKey: AppPreferences.recentConversationsKey)
    }

    /// 改行で区切る（会話の id とマシンの id は改行を含まない。`UnreadMarks` と同じ形）
    private static func stored(_ key: ConversationKey) -> String { "\(key.machine.rawValue)\n\(key.id)" }

    private static func key(_ stored: String) -> ConversationKey? {
        let parts = stored.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }
        return ConversationKey(machine: MachineID(rawValue: parts[0]), id: parts[1])
    }
}
