import Foundation
import TaskboardKit

/// 届け先の会話 1 つに、まだ入れていない知らせ（`ConversationService.deliver`）。同じ出どころ（`source`）は新しい方だけを持つ。
/// 入れるときは届いた順に 1 つの発言にする。1 件ならその知らせの文と uuid のまま入れ、2 件以上なら中の知らせの uuid を会話が受けたものとして残す
/// （届けた側は、自分の uuid で入れ直して受けたかを確かめる。daemon が起き直しても会話の記録で分かる）
struct NoticeBatch: Sendable {
    struct Item: Sendable {
        /// 知らせの出どころ（委譲先の会話・タスクのリンク・監視・予定・回答）。同じ出どころの前の知らせは新しい方で置き換える
        var source: String
        var uuid: String
        var text: String
        var kind: DeliveryKind
        var at: Date
    }

    private(set) var items: [Item] = []
    /// 2 件以上の発言が待ち行列で取り消された回数。次は別の uuid で入れる（会話は取り消された uuid を受け直さない）
    private(set) var attempt = 0

    var isEmpty: Bool { items.isEmpty }

    /// 届けた側は `busy` のたびに同じ uuid で呼び直すので、待ちの起点（`at`）は前の知らせのものを保つ（保たないと、呼び直すたびに待ちが延びて入らない）
    mutating func put(_ item: Item) {
        var item = item
        if let index = items.firstIndex(where: { $0.uuid == item.uuid }) {
            item.at = items[index].at
            items[index] = item
            items.removeAll { $0.source == item.source && $0.uuid != item.uuid }
            return
        }
        // 一緒にだけ入れるもの（待ちに数えない）の時刻は引き継がない
        if let earlier = items.first(where: { $0.source == item.source }), !earlier.kind.ridesAlong { item.at = min(earlier.at, item.at) }
        items.removeAll { $0.source == item.source }
        items.append(item)
    }

    /// 入れ終えた分を外す（入れている間に届いた分は残す）
    mutating func remove(_ uuids: Set<String>) {
        items.removeAll { uuids.contains($0.uuid) }
    }

    mutating func cancelled() { attempt += 1 }

    /// 入れてよくなる時刻。まとめる種類は最初の知らせから `waitSeconds` 後、待たない種類は届いた時刻。ほかの知らせと一緒にだけ入れるものしか無ければ nil
    func due(_ batching: MachineSettings.NoticeBatching) -> Date? {
        items.filter { !$0.kind.ridesAlong }.map { item in
            guard let kind = item.kind.noticeKind, batching.waits(kind) else { return item.at }
            return item.at.addingTimeInterval(TimeInterval(batching.waitSeconds))
        }.min()
    }

    /// 止まった会話を起こすか。中の知らせのうち、いちばん強く起こすもの（一緒にだけ入れるものは起こさない）
    var wake: ConversationWakePolicy {
        let policies = items.filter { !$0.kind.ridesAlong }.map(\.kind.wake)
        if policies.contains(where: { if case .always = $0 { true } else { false } }) { return .always }
        if policies.contains(where: { if case .unlessStoppedByPerson = $0 { true } else { false } }) { return .unlessStoppedByPerson }
        return .never
    }

    /// 入れる発言。`head` は 2 件以上のときの頭の文（件数を受け取る）
    func message(conversation id: String, head: (Int) -> String) -> (text: String, uuid: String) {
        if items.count == 1 { return (items[0].text, items[0].uuid) }
        let uuid = StableUUID.make("taskboard-batch:\(id):\(attempt):" + items.map(\.uuid).joined(separator: ","))
        return (TaskboardNotice.batched(items.map(\.text), head: head(items.count)), uuid)
    }
}
