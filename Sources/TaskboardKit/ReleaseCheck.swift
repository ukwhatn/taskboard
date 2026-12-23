import Foundation

/// 公開の版の番号（`0.1.18`、tag は `v0.1.18`）。数字と点だけを受け、桁ごとの数で比べる（文字で比べると 0.1.9 が 0.1.18 より新しくなる）
public struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let numbers: [Int]

    public init?(_ text: String) {
        let body = text.hasPrefix("v") ? text.dropFirst() : Substring(text)
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in part.allSatisfy { ("0"..."9").contains($0) } ? Int(part) : nil }
        guard parts.count == 3, numbers.count == 3 else { return nil }
        self.numbers = numbers
    }

    public var description: String { numbers.map(String.init).joined(separator: ".") }

    public static func < (a: Self, b: Self) -> Bool { a.numbers.lexicographicallyPrecedes(b.numbers) }
}

/// GitHub の Releases の最新の版（`GET /repos/{owner}/{repo}/releases/latest`。draft と prerelease は含まれない）
public struct PublishedRelease: Decodable, Sendable {
    public struct Asset: Decodable, Sendable {
        public var name: String
        public var size: Int
        /// `sha256:<hex>`
        public var digest: String?
        public var url: URL

        private enum CodingKeys: String, CodingKey {
            case name, size, digest
            case url = "browser_download_url"
        }
    }

    public var tag: String
    public var page: URL
    public var assets: [Asset]

    private enum CodingKeys: String, CodingKey {
        case tag = "tag_name"
        case page = "html_url"
        case assets
    }

    public static let latestURL = URL(string: "https://api.github.com/repos/ukwhatn/taskboard/releases/latest")!

    public enum Failure: Error, Equatable {
        case status(Int)
        /// tag が `v<数>.<数>.<数>` でない
        case unreadableTag(String)
    }

    public var version: ReleaseVersion {
        get throws {
            guard let version = ReleaseVersion(tag) else { throw Failure.unreadableTag(tag) }
            return version
        }
    }

    /// 認証は付けない（公開の repo。同じ IP から 1 時間に 60 回まで）。このマシンや利用者の情報は送らない
    public static func latest(from url: URL = latestURL, session: URLSession = .shared) async throws -> PublishedRelease {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("taskboard", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw Failure.status(status) }
        return try JSONDecoder().decode(PublishedRelease.self, from: data)
    }
}

/// 今の版と公開の版を比べた結果
public enum UpdateAvailability: Equatable, Sendable {
    /// 手元のビルド（版の番号を持たない）
    case localBuild
    case upToDate
    case newer

    public init(installed: String?, latest: ReleaseVersion) {
        guard let installed = installed.flatMap(ReleaseVersion.init) else { self = .localBuild; return }
        self = installed < latest ? .newer : .upToDate
    }
}
