#if os(macOS)
import AppKit
import Observation
import TaskboardKit

/// 公開の版の Mac アプリのアップデート。1 日 1 回 GitHub の Releases を確認し、［アップデート］を押すと、落として確かめたアプリに置き換えて開き直す。
/// 手元のビルド（`BuildVersion.release` が nil）では作らない
@MainActor @Observable
final class AppUpdater {
    static let shared: AppUpdater? = BuildVersion.release.map { AppUpdater(installed: $0, target: Bundle.main.bundleURL) }

    let installed: String
    private(set) var status = UpdateStatus()
    private let target: URL
    private let source: URL
    private var loop: Task<Void, Never>?

    init(installed: String, target: URL, source: URL = PublishedRelease.latestURL) {
        self.installed = installed
        self.target = target
        self.source = source
    }

    var available: ReleaseVersion? {
        guard let latest = status.latest.flatMap(ReleaseVersion.init), UpdateAvailability(installed: installed, latest: latest) == .newer else { return nil }
        return latest
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: .seconds(24 * 3600))
            }
        }
    }

    func check() async {
        guard status.phase == .idle else { return }
        do {
            let release = try await PublishedRelease.latest(from: source)
            status = UpdateStatus(latest: try release.version.description, page: release.page, checkedAt: Date())
        } catch {
            status.failure = .check
        }
    }

    func install() async {
        guard status.phase == .idle else { return }
        status.phase = .preparing
        status.failure = nil
        do {
            let release = try await PublishedRelease.latest(from: source)
            status.latest = try release.version.description
            guard available != nil else { status.phase = .idle; return }
            // 置き換えは同じボリュームの中の移動で済ませる（途中で止まって、半端なアプリが残らないように）
            let scratch = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let package = try await ReleasePackage.fetch(release, into: scratch.appending(path: "release", directoryHint: .isDirectory))
            status.phase = .installing
            _ = try FileManager.default.replaceItemAt(target, withItemAt: package.app)
            reopen()
        } catch {
            status.phase = .idle
            status.failure =
                switch error {
                case is URLError, is PublishedRelease.Failure: .check
                case ReleasePackage.Failure.noAsset, ReleasePackage.Failure.download, ReleasePackage.Failure.open: .download
                case is ReleasePackage.Failure: .untrusted
                default: .other
                }
        }
    }

    /// 終わるのを待って開き直す（動いている間に開くと、前のアプリが前面に出るだけになる）
    private func reopen() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open "$2""#, "sh", "\(getpid())", target.path]
        do { try process.run() } catch { return }
        NSApp.terminate(nil)
    }
}
#endif
