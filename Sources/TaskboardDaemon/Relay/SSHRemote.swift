import Foundation
import TaskboardKit

/// 中継越しに SSH する Mac への接続（support ディレクトリの `ssh/<名前>.json`、600）。`taskboard ssh join` が作り、`taskboard ssh proxy` が読む
public struct SSHRemote: Codable, Equatable, Sendable {
    /// 相手の Mac の daemon の URL（中継の URL `https://<中継>/relay/<端末の id>`）
    public var url: URL
    /// 相手の daemon がこの Mac に発行した端末の token
    public var token: String
    public var access: AccessCredential?

    public init(url: URL, token: String, access: AccessCredential?) {
        self.url = url
        self.token = token
        self.access = access
    }

    public var endpoint: DaemonEndpoint { DaemonEndpoint(baseURL: url, token: token, access: access) }

    /// ファイルの名前に使うので、英数字と `.`・`_`・`-` だけにする
    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    public static func load(_ file: URL) -> SSHRemote? {
        guard let data = FileManager.default.contents(atPath: file.path) else { return nil }
        return try? JSONDecoder().decode(SSHRemote.self, from: data)
    }

    /// 700 のディレクトリに 600 で置き換える。書けなければ false
    public func save(to file: URL) -> Bool {
        let directory = file.deletingLastPathComponent()
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
              let data = try? JSONEncoder().encode(self)
        else { return false }
        return SecretFile.write(data, to: file)
    }
}
