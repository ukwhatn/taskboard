import Foundation
import GRDB
import TaskboardKit

/// 新しい CLI が自分を `bin/` に入れて daemon を起こし直し、起動しなければ前の版に戻す。
/// daemon とは別の process で動かす（daemon の中で行うと、起動し直した所で終わり、戻す役がいなくなる）。
/// agent host には触らない（会話は止まらない）
public struct UpdateApplier: Sendable {
    let placement: CLIPlacement
    let paths: Paths
    let port: Int
    let label: String
    let log: @Sendable (String) -> Void

    struct Stop: Error {
        var failure: UpdateStatus.Failure
        var detail: String
    }

    /// `app` は確かめ終えたアプリ（`UpdatePaths.download` の下）
    public init(app: URL, paths: Paths, port: Int, label: String, localBin: URL?, log: @escaping @Sendable (String) -> Void) {
        placement = CLIPlacement(app: app, support: paths.directory, localBin: localBin ?? CLIPlacement.defaultLocalBin)
        self.paths = paths
        self.port = port
        self.label = label
        self.log = log
    }

    public func run(to version: String) async -> UpdateResult {
        let update = UpdatePaths(supportDirectory: paths.directory)
        let from = await health()?.daemonVersion ?? "?"
        var result = UpdateResult(from: from, to: version, at: Date())
        let lock = open(update.lock.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if lock >= 0 { close(lock) }
            result.failure = .other
            result.detail = "another update is running"
            return result
        }
        defer { close(lock) }
        do {
            try await apply(version)
        } catch let stop as Stop {
            result.failure = stop.failure
            result.detail = stop.detail
        } catch {
            result.failure = .other
            result.detail = "\(error)"
        }
        do { try result.save(update.result) } catch { log("result not saved: \(error)") }
        return result
    }

    private func apply(_ version: String) async throws {
        // 会話のある host を扱えない版を入れると、daemon が host に drain を送り、会話が全部終わるまで新しい会話を起動できない
        let host = AgentHostProbe.protocolVersion(supportDirectory: paths.directory)
        switch host {
        case .none: log("agent host: not running")
        case .version(let running) where (AgentHostWire.oldestServedVersion...AgentHostWire.protocolVersion).contains(running):
            log("agent host: protocol \(running), served")
        case .version(let running): throw Stop(failure: .hostIncompatible, detail: "agent host protocol \(running)")
        case .unreadable: throw Stop(failure: .hostIncompatible, detail: "agent host did not answer")
        }
        let job = try job()
        log("job: \(job.target)")
        let backup = try Store.backupWithoutMigrating(paths: paths, label: "pre-update")
        log("database backup: \(backup?.lastPathComponent ?? "none")")
        try placement.keepPrevious()
        do {
            try placement.placeNew()
        } catch {
            // 写しかけで止まったら、動いている版と同じ中身に戻す（次に起動し直したときに壊れた組み合わせで動かさない）
            log("placing failed: \(error)")
            try? placement.restorePrevious()
            throw Stop(failure: .other, detail: "could not place the files: \(error)")
        }
        log("placed \(version)")

        _ = launchctl(["kickstart", "-k", job.target])
        if await healthy(version, within: 45) { return log("healthy") }
        // 再起動の後の launchd は、入れ替えた実行ファイルを断ることがある（LaunchdJobRepair）。登録し直すと戻る
        log("not healthy after kickstart; reloading the job")
        await reload(job)
        if await healthy(version, within: 60) { return log("healthy after reload") }

        log("rolling back")
        try await rollBack(job, backup: backup)
        let back = await healthy(nil, within: 60)
        throw Stop(failure: .rolledBack, detail: back ? "restored the previous version" : "the previous version did not answer either")
    }

    private func rollBack(_ job: Job, backup: URL?) async throws {
        _ = launchctl(["bootout", job.target])
        await untilStopped(job)
        try placement.restorePrevious()
        // 新しい版が DB の形を変えていれば、控えに戻す。変えていなければそのまま使う（控えの後の書き込みを失わない）
        if let backup, try Store.appliedMigrations(at: backup) != (try? Store.appliedMigrations(at: paths.databaseFile)) {
            let fm = FileManager.default
            let failed = UpdatePaths(supportDirectory: paths.directory).directory.appending(path: "failed.db")
            for suffix in ["", "-wal", "-shm"] {
                let current = URL(fileURLWithPath: paths.databaseFile.path + suffix)
                let kept = URL(fileURLWithPath: failed.path + suffix)
                try? fm.removeItem(at: kept)
                if fm.fileExists(atPath: current.path) { try fm.moveItem(at: current, to: kept) }
            }
            try fm.copyItem(at: backup, to: paths.databaseFile)
            log("database restored from \(backup.lastPathComponent)")
        }
        _ = launchctl(["bootstrap", job.domain, job.plist])
    }

    // MARK: launchd

    struct Job {
        var domain: String
        var target: String
        var plist: String
    }

    /// 読み込まれている daemon の job。`bin/taskboard` を指していなければ、入れ替えても動くものが替わらないので止まる
    private func job() throws -> Job {
        for domain in ["gui/\(getuid())", "user/\(getuid())"] {
            let printed = launchctl(["print", "\(domain)/\(label)"])
            guard printed.status == 0 else { continue }
            func field(_ name: String) -> String? {
                printed.output.split(separator: "\n").first { $0.hasPrefix("\t\(name) = ") }.map { String($0.dropFirst(name.count + 4)) }
            }
            guard let plist = field("path"), let program = field("program") else { break }
            guard URL(fileURLWithPath: program).resolvingSymlinksInPath() == placement.installed.resolvingSymlinksInPath() else {
                throw Stop(failure: .other, detail: "the job runs \(program), not \(placement.installed.path)")
            }
            return Job(domain: domain, target: "\(domain)/\(label)", plist: plist)
        }
        throw Stop(failure: .other, detail: "the job \(label) is not loaded")
    }

    private func reload(_ job: Job) async {
        _ = launchctl(["bootout", job.target])
        await untilStopped(job)
        let started = launchctl(["bootstrap", job.domain, job.plist])
        if started.status != 0 { log("bootstrap failed: \(started.output)") }
    }

    /// bootout は job の終わりを待たずに戻ることがあり、直後の bootstrap が断られる
    private func untilStopped(_ job: Job) async {
        for _ in 0..<40 where launchctl(["print", job.target]).status == 0 { try? await Task.sleep(for: .milliseconds(250)) }
    }

    private func launchctl(_ arguments: [String]) -> (status: Int32, output: String) {
        ToolProcess.run(URL(fileURLWithPath: "/bin/launchctl"), arguments)
    }

    private func health() async -> HealthInfo? {
        try? await DaemonClient(endpoint: .local(port: port, token: "")).health()
    }

    /// `version` の daemon が答えるまで待つ（nil なら版を問わない）。3 回続けて答えたときだけ動いているとする（起動の直後に落ちる版を通さない）
    private func healthy(_ version: String?, within seconds: Int) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        var streak = 0
        while ContinuousClock.now < deadline {
            if let info = await health(), info.ok, version == nil || info.daemonVersion == version { streak += 1 } else { streak = 0 }
            if streak == 3 { return true }
            try? await Task.sleep(for: .seconds(1))
        }
        return false
    }
}

extension Store {
    /// DB の控えを、migration を当てずに取る（`Store` を開くと、新しい版の migration が当たる）。DB が無ければ nil
    static func backupWithoutMigrating(paths: Paths, label: String) throws -> URL? {
        guard FileManager.default.fileExists(atPath: paths.databaseFile.path) else { return nil }
        try FileManager.default.createDirectory(at: paths.backupDirectory, withIntermediateDirectories: true)
        let url = paths.backupDirectory.appending(path: "taskboard.\(stampFormatter.string(from: Date())).\(label).db")
        let source = try DatabaseQueue(path: paths.databaseFile.path)
        let destination = try DatabaseQueue(path: url.path)
        try source.backup(to: destination)
        try destination.close()
        try source.close()
        try rotateBackups(in: paths.backupDirectory, keep: backupGenerations)
        return url
    }

    static func appliedMigrations(at url: URL) throws -> Set<String> {
        let database = try DatabaseQueue(path: url.path)
        defer {
            try? database.close()
            // 控えを読むと、空の -wal と -shm が隣に残る（古い控えを消すときに .db しか消さない）
            if url.deletingLastPathComponent().lastPathComponent == "backups" {
                let wal = url.path + "-wal"
                if let size = try? FileManager.default.attributesOfItem(atPath: wal)[.size] as? Int, size == 0 {
                    for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
                }
            }
        }
        return try database.read { db in
            try db.tableExists("grdb_migrations") ? Set(String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations")) : []
        }
    }
}
