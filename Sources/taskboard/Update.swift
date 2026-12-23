import ArgumentParser
import Foundation
import TaskboardDaemon
import TaskboardKit

/// GitHub の Releases に新しい版があるかを確認し、`--install` でこのマシンの daemon と CLI を入れ替える（docs/daemon/update.md）
struct Update: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: Copy.text("cli.update.configuration"))

    @OptionGroup var common: CommonOptions

    @Flag(name: .long, help: ArgumentHelp(Copy.text("cli.update.check")))
    var check = false

    @Flag(name: .long, help: ArgumentHelp(Copy.text("cli.update.install")))
    var install = false

    @Flag(name: .long, help: ArgumentHelp(Copy.text("cli.update.exitCode")))
    var exitCode = false

    @Option(name: .long, help: ArgumentHelp(Copy.text("cli.update.source"), visibility: .hidden))
    var source: String?

    @Option(name: .long, help: .hidden)
    var label = LaunchdJobRepair.daemonLabel

    @Option(name: .long, help: .hidden)
    var localBin: String?

    func validate() throws {
        guard check != install else { throw ValidationError(Copy.text("cli.update.chooseOne")) }
    }

    func run() async throws {
        let url = try source.map { text in
            guard let url = URL(string: text), url.scheme != nil else { throw ValidationError(Copy.text("cli.update.badSource", ["source": text])) }
            return url
        }
        let release: PublishedRelease
        let latest: ReleaseVersion
        do {
            release = try await PublishedRelease.latest(from: url ?? PublishedRelease.latestURL)
            latest = try release.version
        } catch {
            Self.complain(Copy.text("cli.update.failed", ["error": Self.describe(error)]))
            throw ExitCode(2)
        }
        let availability = UpdateAvailability(installed: BuildVersion.release, latest: latest)
        switch availability {
        case .localBuild: print(Copy.text("cli.update.localBuild", ["latest": latest.description]))
        case .upToDate: print(Copy.text("cli.update.upToDate", ["current": BuildVersion.display, "latest": latest.description]))
        case .newer:
            print(Copy.text("cli.update.newer", ["current": BuildVersion.display, "latest": latest.description, "page": release.page.absoluteString]))
        }
        if check {
            if availability == .newer, exitCode { throw ExitCode(1) }
            return
        }
        // 手元のビルドからは、明示して頼まれたときだけ公開の版に移す（daemon と画面からは移さない）
        guard availability != .upToDate else { return }
        let paths = try Paths(directory: common.supportDirectoryURL)
        print(Copy.text("cli.update.preparing"))
        let staged: UpdatePreparation.Staged
        do {
            staged = try await UpdatePreparation.stage(release, supportDirectory: paths.directory)
        } catch {
            Self.complain(Copy.text("cli.update.notInstalled", ["error": Self.describe(error)]))
            throw ExitCode(2)
        }
        let arguments = staged.arguments(
            supportDirectory: paths.directory, port: common.port, label: label, localBin: localBin.map { URL(fileURLWithPath: $0, isDirectory: true) })
        let process = Process()
        process.executableURL = staged.executable
        process.arguments = Array(arguments.dropFirst())
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ExitCode(process.terminationStatus) }
    }

    static func complain(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case PublishedRelease.Failure.status(let status): "HTTP \(status)"
        case PublishedRelease.Failure.unreadableTag(let tag): Copy.text("cli.update.badTag", ["tag": tag])
        case let error as URLError: error.localizedDescription
        default: String(describing: error)
        }
    }
}

/// `UpdatePreparation` が置いた新しい CLI が、自分を入れる。人は直接使わない
struct UpdateApply: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "update-apply", abstract: Copy.text("cli.updateApply.configuration"), shouldDisplay: false)

    @OptionGroup var common: CommonOptions
    @Option(name: .long, help: .hidden) var label = LaunchdJobRepair.daemonLabel
    @Option(name: .long, help: .hidden) var localBin: String?

    func run() async throws {
        guard let version = BuildVersion.release else { throw ValidationError(Copy.text("cli.updateApply.localBuild")) }
        let paths = try Paths(directory: common.supportDirectoryURL)
        let update = UpdatePaths(supportDirectory: paths.directory)
        let app = update.download.appending(path: "Taskboard.app", directoryHint: .isDirectory)
        // 端末で止めても（⌃C・接続の切断）、入れ替えの途中では終わらない
        for signal in [SIGINT, SIGHUP, SIGPIPE] { Darwin.signal(signal, SIG_IGN) }
        let applier = UpdateApplier(
            app: app, paths: paths, port: common.port, label: label, localBin: localBin.map { URL(fileURLWithPath: $0, isDirectory: true) },
            log: { line in FileHandle.standardError.write(Data("\(Date().formatted(.iso8601)) \(line)\n".utf8)) })
        defer {
            try? FileManager.default.removeItem(at: update.download)
            try? FileManager.default.removeItem(at: update.staged)
        }
        let result = await applier.run(to: version)
        if let failure = result.failure {
            Update.complain(Copy.text("cli.update.notInstalled", ["error": "\(failure.rawValue): \(result.detail ?? "")"]))
            throw ExitCode(1)
        }
        print(Copy.text("cli.update.installed", ["from": result.from, "to": result.to]))
        // 動いている会話の taskboard の MCP を新しい実行ファイルで再接続させる（daemon が host の会話と突き合わせ終えるまで少し待つ）
        try? await Task.sleep(for: .seconds(5))
        if let client = try? ConversationCommand.client(common), let response = try? await client.refreshConversations(ConversationRefreshRequest(note: nil)) {
            print(TaskboardTools.refreshText(response))
        }
    }
}
