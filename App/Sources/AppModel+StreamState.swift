import Foundation
import TaskboardKit

#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 接続先の状態の書き出しと読み込み（`StreamStateStore`）。起動したら前回の状態を表示し、続きの差分だけを受ける
extension AppModel {
    /// daemon の接続先を追加する。前の起動で書き出した状態があれば、読み終えてから追加する
    func addDaemon(id: String, endpoint: DaemonEndpoint) {
        streamLoads.removeValue(forKey: id)?.cancel()
        let source = DaemonClient(endpoint: endpoint)
        guard let streamStore else {
            fleet.add(id: id, source: source)
            return
        }
        streamLoads[id] = Task { [weak self] in
            let saved = await streamStore.load(fleetID: id)
            guard !Task.isCancelled, let self else { return }
            streamLoads.removeValue(forKey: id)
            fleet.add(id: id, source: source, saved: saved)
        }
    }

    /// 接続先を外す。書き出した状態も削除する（別の daemon に差し替えたとき、前の daemon の内容を出さない）
    func removeDaemon(id: String) {
        streamLoads.removeValue(forKey: id)?.cancel()
        fleet.remove(id: id)
        streamStore?.delete(fleetID: id)
    }

    func saveStream(_ id: String, done: (@Sendable () -> Void)? = nil) {
        guard let streamStore, let saved = fleet.savedStream(id: id) else {
            done?()
            return
        }
        streamStore.save(saved, fleetID: id, done: done)
    }

    /// 全体を受けたとき（`Fleet.onStreamStage` の `applied`）と、背面に移るとき・終了するときに書き出す
    func observeStreamSaving() {
        guard streamStore != nil else { return }
        let center = NotificationCenter.default
        #if os(iOS)
        let names = [UIApplication.didEnterBackgroundNotification]
        #else
        let names = [NSApplication.willTerminateNotification]
        #endif
        streamSaveObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveAllStreams() }
            }
        }
    }

    private func saveAllStreams() {
        let group = DispatchGroup()
        for id in fleet.allMachines.keys {
            group.enter()
            saveStream(id) { group.leave() }
        }
        #if os(iOS)
        // 背面に移ると数秒で止まるので、書き終えるまでの猶予をもらう
        let application = UIApplication.shared
        let task = application.beginBackgroundTask(withName: "stream-state", expirationHandler: nil)
        group.notify(queue: .main) { application.endBackgroundTask(task) }
        #else
        // 終了の通知の後はキューの処理を待たずにプロセスが終わるので、書き終えるまで待つ
        _ = group.wait(timeout: .now() + 2)
        #endif
    }
}
