#if os(macOS)
import CryptoKit
import Foundation
import Security

/// Releases の dmg を落とし、署名・公証・版を確かめて、中のアプリを取り出す。daemon の更新（同梱の CLI を使う）とアプリの更新が使う。
/// CLI だけを配らないのは、CLI の隣の bundle（会話へ送る文）に署名が無く、アプリの署名の中にあるときだけ改変を見つけられるため
public struct ReleasePackage: Sendable {
    /// 確かめ終えたアプリ
    public let app: URL
    public let version: ReleaseVersion

    public static let assetName = "Taskboard.dmg"
    public static let appIdentifier = "uk.whatn.taskboard"
    public static let cliIdentifier = "uk.whatn.taskboard.cli"
    /// 作者の Team の Developer ID で署名されていること（中間証明書と末端の証明書の種類・Team ID）
    static let developerID =
        #"anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "94PKPCFVNL""#

    public enum Failure: Error, Equatable, Sendable {
        /// Release に dmg が無い
        case noAsset
        case download(String)
        /// 落としたファイルの SHA-256 が Release の値と違う
        case digest
        case open(String)
        /// 署名か公証が条件に合わない
        case untrusted(String)
        /// 中身の版が Release の版と違う（古い版の差し替えを含む）
        case version(found: String)
    }

    /// `directory` は空にしてから使う
    public static func fetch(_ release: PublishedRelease, into directory: URL, session: URLSession = .shared) async throws -> ReleasePackage {
        let version = try release.version
        guard let asset = release.assets.first(where: { $0.name == assetName }) else { throw Failure.noAsset }
        let fm = FileManager.default
        try? fm.removeItem(at: directory)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let dmg = directory.appending(path: assetName)
        do {
            var request = URLRequest(url: asset.url, timeoutInterval: 60)
            request.setValue("taskboard", forHTTPHeaderField: "User-Agent")
            let (file, response) = try await session.download(for: request)
            if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw Failure.download("HTTP \(status)") }
            try fm.moveItem(at: file, to: dmg)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.download(error.localizedDescription)
        }
        return try await Task.detached { try extract(dmg, digest: asset.digest, version: version, into: directory) }.value
    }

    /// 主スレッドで呼ばない
    static func extract(_ dmg: URL, digest: String?, version: ReleaseVersion, into directory: URL) throws -> ReleasePackage {
        let fm = FileManager.default
        if let digest {
            let actual = try "sha256:" + sha256(dmg)
            guard digest == actual else { throw Failure.digest }
        }
        try verify(dmg, requirement: developerID)
        let mount = directory.appending(path: "mount", directoryHint: .isDirectory)
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
        let attached = ToolProcess.run(hdiutil, ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path])
        guard attached.status == 0 else { throw Failure.open(attached.output) }
        let app = directory.appending(path: "Taskboard.app", directoryHint: .isDirectory)
        let copied = ToolProcess.run(URL(fileURLWithPath: "/usr/bin/ditto"), [mount.appending(path: "Taskboard.app").path, app.path])
        _ = ToolProcess.run(hdiutil, ["detach", "-force", mount.path])
        guard copied.status == 0 else { throw Failure.open(copied.output) }
        // 取り出した後のものを確かめる（確かめた後に差し替わる隙を作らない）
        try verifyApp(app)
        let found = (NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String) ?? ""
        guard ReleaseVersion(found) == version else { throw Failure.version(found: found) }
        try? fm.removeItem(at: dmg)
        try? fm.removeItem(at: mount)
        return ReleasePackage(app: app, version: version)
    }

    /// アプリの署名（中の CLI と、封をした resource を含む）・Team・公証を確かめる
    public static func verifyApp(_ app: URL) throws {
        try verify(app, requirement: "identifier \"\(appIdentifier)\" and \(developerID) and notarized")
        try verify(app.appending(path: "Contents/Helpers/taskboard"), requirement: "identifier \"\(cliIdentifier)\" and \(developerID)")
    }

    static func verify(_ url: URL, requirement text: String) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement
        else { throw Failure.untrusted("\(url.lastPathComponent): unreadable") }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &error)
        guard status == errSecSuccess else {
            let reason = error?.takeRetainedValue().localizedDescription ?? "\(status)"
            throw Failure.untrusted("\(url.lastPathComponent): \(reason)")
        }
    }

    private static func sha256(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
#endif
