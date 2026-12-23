import Foundation
import TaskboardKit

/// 新しい版を落として確かめ、入れ替えを行う新しい CLI を置く。何も入れ替えない
public enum UpdatePreparation {
    public struct Staged: Sendable {
        public var executable: URL
        public var version: ReleaseVersion

        /// 新しい CLI に、自分を入れさせる引数（`UpdateApply`）
        public func arguments(supportDirectory: URL, port: Int, label: String, localBin: URL?) -> [String] {
            [executable.path, "update-apply", "--support-dir", supportDirectory.path, "--port", String(port), "--label", label]
                + (localBin.map { ["--local-bin", $0.path] } ?? [])
        }
    }

    /// 断ったときは、落としたものを残さない（展開すると 200MB を超える）
    public static func stage(_ release: PublishedRelease, supportDirectory: URL) async throws -> Staged {
        let paths = UpdatePaths(supportDirectory: supportDirectory)
        try paths.create()
        do {
            return try await prepare(release, supportDirectory: supportDirectory, paths: paths)
        } catch {
            for directory in [paths.download, paths.staged] { try? FileManager.default.removeItem(at: directory) }
            throw error
        }
    }

    private static func prepare(_ release: PublishedRelease, supportDirectory: URL, paths: UpdatePaths) async throws -> Staged {
        let package = try await ReleasePackage.fetch(release, into: paths.download)
        try? FileManager.default.removeItem(at: paths.staged)
        let executable = try CLIPlacement(app: package.app, support: supportDirectory).stage(in: paths.staged)
        // 版は、確かめた実行ファイル自身に言わせる（同梱し忘れ・印の付け忘れを、入れ替える前に見つける）
        let printed = try await Subprocess.capture(executable, ["--version"], timeout: .seconds(20))
        let found = String(decoding: printed.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard printed.status == 0, ReleaseVersion(found) == package.version else { throw ReleasePackage.Failure.version(found: found) }
        return Staged(executable: executable, version: package.version)
    }

    public static func failure(_ error: any Error) -> UpdateStatus.Failure {
        switch error {
        case ReleasePackage.Failure.noAsset, ReleasePackage.Failure.download, ReleasePackage.Failure.open: .download
        case ReleasePackage.Failure.digest, ReleasePackage.Failure.untrusted, ReleasePackage.Failure.version: .untrusted
        default: .other
        }
    }
}
