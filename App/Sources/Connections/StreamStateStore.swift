import CryptoKit
import Foundation
import TaskboardKit

/// 接続先ごとの状態と続きの番号（`SavedStream`）を Caches のファイルに書き、次の起動で繋がる前に表示する。
/// 読み書きは専用の直列キューで行う（Studio の全体は 4MB あり、メインスレッドで decode すると起動が止まる）
final class StreamStateStore: Sendable {
    private let directory: URL
    private let queue = DispatchQueue(label: "uk.whatn.taskboard.stream-state", qos: .utility)

    init(directory: URL) {
        self.directory = directory
    }

    /// fixtures・test host・snapshot test（`AppDefaults.isScratch`）は持たない。確かめた分の状態で、ユーザーのアプリの表示を上書きしないため
    static func standard() -> StreamStateStore? {
        guard !AppDefaults.isScratch,
            let caches = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        else { return nil }
        let bundle = Bundle.main.bundleIdentifier ?? "uk.whatn.taskboard"
        return StreamStateStore(directory: caches.appending(path: "\(bundle)/stream", directoryHint: .isDirectory))
    }

    /// 読めない・形の合わないファイルは nil（全体を受け直すだけで済む）
    func load(fleetID: String) async -> SavedStream? {
        let file = file(fleetID)
        return await withCheckedContinuation { continuation in
            queue.async {
                let saved = (try? Data(contentsOf: file)).flatMap { try? WireJSON.decoder().decode(SavedStream.self, from: $0) }
                continuation.resume(returning: saved)
            }
        }
    }

    /// `done` は書き終えたら（失敗しても）呼ぶ（iOS の背面での書き込みの猶予を返す）
    func save(_ saved: SavedStream, fleetID: String, done: (@Sendable () -> Void)? = nil) {
        let file = file(fleetID)
        let directory = directory
        queue.async {
            defer { done?() }
            guard let data = try? WireJSON.encoder().encode(saved) else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            #if os(iOS)
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #endif
        }
    }

    func delete(fleetID: String) {
        let file = file(fleetID)
        queue.async { try? FileManager.default.removeItem(at: file) }
    }

    /// 接続先の id は URL のことがあるので、ファイル名にはハッシュを使う
    private func file(_ fleetID: String) -> URL {
        let digest = SHA256.hash(data: Data(fleetID.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "\(digest).json")
    }
}
