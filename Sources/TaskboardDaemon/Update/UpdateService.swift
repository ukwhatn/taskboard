import Foundation
import Logging
import TaskboardKit

/// 公開の版の daemon が、GitHub の Releases に新しい版があるかを 1 日 1 回確認し、`MachineInfo.update` に出す。
/// 入れ替えるのは画面で［アップデート］を押したときだけ。手元のビルドでは作らない（版の新旧を決められない）
actor UpdateService {
    static let firstDelay: Duration = .seconds(60)
    static let interval: TimeInterval = 24 * 3600
    /// 確認が要るかを見る間隔（眠っていた Mac でも、起きてから 1 時間以内に確認する）
    static let tick: Duration = .seconds(3600)
    /// 確認の失敗の後、次に試すまで
    static let retryAfter: TimeInterval = 6 * 3600
    /// 確認先を替える環境変数（動作確認用。落としたものの署名は同じように確かめる）
    static let sourceVariable = "TASKBOARD_UPDATE_SOURCE"
    static let localBinVariable = "TASKBOARD_UPDATE_LOCAL_BIN"

    private let state: DaemonState
    private let supportDirectory: URL
    private let port: Int
    private let paths: UpdatePaths
    private let source: URL
    private let logger = Logger(label: "uk.whatn.taskboardd.update")
    private var status = UpdateStatus()
    private var attemptedAt: Date?
    private var checking: Task<Void, Never>?

    init(state: DaemonState, supportDirectory: URL, port: Int) {
        self.state = state
        self.supportDirectory = supportDirectory
        self.port = port
        paths = UpdatePaths(supportDirectory: supportDirectory)
        source = ProcessInfo.processInfo.environment[Self.sourceVariable].flatMap(URL.init(string:)) ?? PublishedRelease.latestURL
    }

    /// 前の確認の結果と、前の入れ替えの失敗を載せる
    func restore() async {
        if let data = try? Data(contentsOf: paths.check), let saved = try? WireJSON.decoder().decode(UpdateStatus.self, from: data) {
            status = UpdateStatus(latest: saved.latest, page: saved.page, foundAt: saved.foundAt, checkedAt: saved.checkedAt)
        }
        if let result = UpdateResult.load(paths.result), let failure = result.failure, result.from == BuildVersion.release, result.to == status.latest {
            status.failure = failure
        }
        await publish()
    }

    func run() async {
        try? await Task.sleep(for: Self.firstDelay)
        while !Task.isCancelled {
            let now = Date()
            let due = status.checkedAt.map { now.timeIntervalSince($0) >= Self.interval } ?? true
            let waiting = attemptedAt.map { now.timeIntervalSince($0) < Self.retryAfter } ?? false
            if due, !waiting { await check() }
            try? await Task.sleep(for: Self.tick)
        }
    }

    /// 今の最新を確認する。確認中に重ねて呼ばれたら、同じ確認を待つ
    @discardableResult
    func check() async -> UpdateStatus {
        if let checking {
            await checking.value
            return status
        }
        let task = Task { await fetchLatest() }
        checking = task
        await task.value
        checking = nil
        return status
    }

    private func fetchLatest() async {
        attemptedAt = Date()
        do {
            apply(try await PublishedRelease.latest(from: source))
        } catch {
            logger.warning("update check failed", metadata: ["error": .string("\(error)")])
            if status.phase == .idle { status.failure = .check }
        }
        await publish()
    }

    private func apply(_ release: PublishedRelease) {
        guard let version = try? release.version.description else {
            logger.warning("release tag is not a version", metadata: ["tag": .string(release.tag)])
            if status.phase == .idle { status.failure = .check }
            return
        }
        if status.latest != version {
            status.latest = version
            status.foundAt = Date()
            status.failure = nil
        } else if status.failure == .check {
            status.failure = nil
        }
        status.page = release.page
        status.checkedAt = Date()
        do {
            try paths.create()
            try WireJSON.encoder().encode(status).write(to: paths.check, options: .atomic)
        } catch {
            logger.warning("update check not saved", metadata: ["error": .string("\(error)")])
        }
    }

    /// 最新の版に入れ替え始める。すぐ戻り、進みは `MachineInfo.update` に出す。入れ替わると、この daemon は終わる
    func install() async -> UpdateStatus {
        guard status.phase == .idle else { return status }
        status.phase = .preparing
        status.failure = nil
        await publish()
        Task { await installLatest() }
        return status
    }

    private func installLatest() async {
        do {
            // 見つけた後にさらに新しい版が出ていれば、そちらを入れる
            let release = try await PublishedRelease.latest(from: source)
            apply(release)
            guard try UpdateAvailability(installed: BuildVersion.release, latest: release.version) == .newer else { return await finish(nil) }
            let staged = try await UpdatePreparation.stage(release, supportDirectory: supportDirectory)
            // 手で動かした daemon は、入れ替えても起こし直す者がいない
            guard let label = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"], label != "0" else {
                logger.warning("update needs the launchd job")
                return await finish(.other)
            }
            status.phase = .installing
            await publish()
            let localBin = ProcessInfo.processInfo.environment[Self.localBinVariable].map { URL(fileURLWithPath: $0, isDirectory: true) }
            let command = staged.arguments(supportDirectory: supportDirectory, port: port, label: label, localBin: localBin)
            logger.notice("installing update", metadata: ["version": .string(staged.version.description)])
            // 自分の process group の頭にするので、この daemon の job が止められても残る。daemon が終わると pipe が切れるので、出力はファイルへ向ける
            let child = try AgentHostProcess.spawn(
                argv: ["/bin/sh", "-c", #"log=$1; shift; exec "$@" </dev/null >>"$log" 2>&1"#, "sh", paths.log.path] + command,
                environment: ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"], cwd: "/")
            for fd in [child.input, child.output, child.errors] { close(fd) }
            let started = Date()
            // ここから先に進むのは、入れ替える前に断られたとき（入れ替わればこの daemon は終わっている）
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                Thread.detachNewThread {
                    _ = AgentHostProcess.waitForExit(child.pid)
                    done.resume()
                }
            }
            let result = UpdateResult.load(paths.result).flatMap { $0.at >= started.addingTimeInterval(-1) ? $0 : nil }
            logger.warning("update ended without a restart", metadata: ["detail": .string(result?.detail ?? "no result")])
            await finish(result?.failure ?? .other)
        } catch {
            logger.warning("update failed", metadata: ["error": .string("\(error)")])
            await finish(error is URLError || error is PublishedRelease.Failure ? .check : UpdatePreparation.failure(error))
        }
    }

    private func finish(_ failure: UpdateStatus.Failure?) async {
        status.phase = .idle
        status.failure = failure
        await publish()
    }

    private func publish() async { await state.setUpdate(status) }
}
