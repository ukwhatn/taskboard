import Foundation

/// 動いている Claude Code のセッション。CLI は動いている間だけ `<設定の置き場>/sessions/<pid>.json` を置き、終わるときに消す
/// （端末・デスクトップアプリ・stream-json のどれでも。2.1.353・2.1.354 で実測）。
/// 落ちて残ったファイルを取り違えないよう、pid のプロセスが在り、その開始がファイルの `startedAt` より後でない（pid の使い回しでない）ことを確かめる
enum ClaudeLiveSessions {
    private struct Entry: Decodable {
        var pid: Int32
        var sessionId: String
        /// ミリ秒
        var startedAt: Double
    }

    static func isRunning(_ agentSessionID: String, config: URL) -> Bool {
        let directory = config.appending(path: "sessions", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.contains { file in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file), let entry = try? JSONDecoder().decode(Entry.self, from: data),
                entry.sessionId == agentSessionID, let process = ProcessTable.process(entry.pid)
            else { return false }
            return Double(process.startedAt) / 1000 <= entry.startedAt
        }
    }
}
