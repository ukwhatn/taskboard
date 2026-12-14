import Foundation
import TaskboardKit

/// 見張り盤から開いた判断待ちの文書のモーダル（Mac）。タスクの画面を開かずに文書だけを重ね、［前の文書］［次の文書］で判断待ちの文書を順に移る
struct JudgmentDeck: Identifiable, Equatable {
    /// シートの同一性。文書を移ってもシートは閉じ直さない
    let id = UUID()
    /// 出している文書。nil は最後まで進んだ（「判断待ちの文書はありません」）
    var current: DocKey?
    /// 出している文書の、並び（`AppModel.judgmentSequence`）の中の位置。答えて判断待ちでなくなった文書を、同じ位置に残して出すのに使う
    var index = 0
}

/// 判断待ちの文書のモーダルの操作。並びは見張り盤の対応待ちの文書の札の順（`homeTiles.documents`。サイドバーで案件を選んでいればその案件の分）
extension AppModel {
    /// 文書の札を押した: タスクを開かずに、文書をモーダルで開いて最初の質問か文面の欄へ送る
    func openJudgment(_ key: DocKey) {
        cursorTile = .document(key)
        let keys = homeTiles.documents.map(\.id)
        judgmentDeck = JudgmentDeck(current: key, index: keys.firstIndex(of: key) ?? 0)
        focusJudgmentSlot(key)
    }

    /// 出す並び。今の判断待ちの文書に、答えて判断待ちでなくなった今の文書を元の位置に残して足す（開いている間はすぐ閉じたり移したりしない）
    func judgmentSequence(_ deck: JudgmentDeck) -> [DocKey] {
        var keys = homeTiles.documents.map(\.id)
        if let current = deck.current, !keys.contains(current) { keys.insert(current, at: min(max(0, deck.index), keys.count)) }
        return keys
    }

    /// 今の文書がまだ判断待ちか
    func judgmentPending(_ key: DocKey) -> Bool { homeTiles.documents.contains { $0.id == key } }

    /// ［前の文書］を押せるか
    var canStepJudgmentBack: Bool {
        guard let deck = judgmentDeck, let current = deck.current, let index = judgmentSequence(deck).firstIndex(of: current) else { return false }
        return index > 0
    }

    /// ［次の文書］を押せるか。最後の文書でも、ほかに判断待ちがあれば先頭へ戻り、今の文書も答え終えていれば「判断待ちの文書はありません」へ進む
    var canStepJudgmentForward: Bool {
        guard let deck = judgmentDeck, let current = deck.current else { return false }
        let keys = judgmentSequence(deck)
        if let index = keys.firstIndex(of: current), index + 1 < keys.count { return true }
        return keys.contains { $0 != current } || !judgmentPending(current)
    }

    func stepJudgment(forward: Bool) {
        guard var deck = judgmentDeck, let current = deck.current else { return }
        let keys = judgmentSequence(deck)
        guard let index = keys.firstIndex(of: current) else { return }
        let target: DocKey?
        if forward {
            if index + 1 < keys.count {
                target = keys[index + 1]
            } else if let first = keys.first(where: { $0 != current }) {
                target = first
            } else if !judgmentPending(current) {
                target = nil
            } else {
                return
            }
        } else {
            guard index > 0 else { return }
            target = keys[index - 1]
        }
        deck.current = target
        // 移った先の位置は、答え終えた文書を抜いた並びで数える
        deck.index = target.flatMap { homeTiles.documents.map(\.id).firstIndex(of: $0) } ?? 0
        judgmentDeck = deck
        if let target {
            cursorTile = .document(target)
            focusJudgmentSlot(target)
        }
    }

    /// 同じタスクの別の文書へ切り替えた（文書の画面の題のメニューと ⌥⌘↑↓）
    func showJudgment(_ key: DocKey) {
        guard var deck = judgmentDeck else { return }
        deck.current = key
        deck.index = homeTiles.documents.map(\.id).firstIndex(of: key) ?? deck.index
        judgmentDeck = deck
    }

    /// 判断待ちの文書が増えたり減ったりしたとき、今の文書の位置を合わせる（答えて抜けたときに元の位置へ残すため）
    func syncJudgmentIndex() {
        guard let current = judgmentDeck?.current, let index = homeTiles.documents.map(\.id).firstIndex(of: current), judgmentDeck?.index != index else { return }
        judgmentDeck?.index = index
    }

    func closeJudgment() {
        judgmentDeck = nil
    }

    /// モーダルを閉じて、文書をタスクの画面で開き直す
    func openJudgmentInTask() {
        guard let key = judgmentDeck?.current else { return }
        judgmentDeck = nil
        navigate(to: .doc(key), from: .board)
    }

    /// 文書の最初の質問か文面の欄へ送る（札の `firstSlot`）
    private func focusJudgmentSlot(_ key: DocKey) {
        let slot = homeTiles.documents.first { $0.id == key }?.firstSlot
        docFormFocus = slot.map { DocFormFocus(doc: key, slot: $0) }
    }

    /// DebugServer の `/state` の `home.judgment`
    var judgmentDebugDescription: [String: Any]? {
        guard let deck = judgmentDeck else { return nil }
        let keys = judgmentSequence(deck)
        return [
            "current": deck.current?.description as Any, "position": deck.current.flatMap { keys.firstIndex(of: $0) }.map { $0 + 1 } as Any,
            "count": keys.count, "pending": deck.current.map(judgmentPending) as Any, "keys": keys.map(\.description),
            "canBack": canStepJudgmentBack, "canForward": canStepJudgmentForward,
        ]
    }
}
