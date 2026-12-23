import Foundation
import TaskboardKit

/// 更新が使うファイルの置き場（support ディレクトリの `update/`、700）
public struct UpdatePaths: Sendable {
    public let directory: URL

    public init(supportDirectory: URL) {
        directory = supportDirectory.appending(path: "update", directoryHint: .isDirectory)
    }

    /// 落とした dmg と、取り出したアプリ
    public var download: URL { directory.appending(path: "download", directoryHint: .isDirectory) }
    /// 入れ替えを行う新しい CLI（bundle を隣に置いた写し）
    public var staged: URL { directory.appending(path: "staged", directoryHint: .isDirectory) }
    /// 最後の確認の結果（起動し直すたびに確認し直さないため）
    public var check: URL { directory.appending(path: "check.json") }
    /// 最後の入れ替えの結果（入れ替えた側が書き、起動し直した daemon が読む）
    public var result: URL { directory.appending(path: "result.json") }
    public var lock: URL { directory.appending(path: "apply.lock") }
    public var log: URL { directory.appending(path: "apply.log") }

    public func create() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}

/// 入れ替えの結果
public struct UpdateResult: Codable, Equatable, Sendable {
    public var from: String
    public var to: String
    public var at: Date
    /// nil なら入れ替わった
    public var failure: UpdateStatus.Failure?
    public var detail: String?

    static func load(_ url: URL) -> UpdateResult? {
        (try? Data(contentsOf: url)).flatMap { try? WireJSON.decoder().decode(UpdateResult.self, from: $0) }
    }

    func save(_ url: URL) throws { try WireJSON.encoder().encode(self).write(to: url, options: .atomic) }
}
