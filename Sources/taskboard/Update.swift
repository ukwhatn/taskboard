import ArgumentParser
import Foundation
import TaskboardKit

/// GitHub の Releases に新しい版があるかを確認する。今は確認だけで、何も書き換えない
struct Update: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: Copy.text("cli.update.configuration"))

    @Flag(name: .long, help: ArgumentHelp(Copy.text("cli.update.check")))
    var check = false

    @Flag(name: .long, help: ArgumentHelp(Copy.text("cli.update.exitCode")))
    var exitCode = false

    @Option(name: .long, help: ArgumentHelp(Copy.text("cli.update.source"), visibility: .hidden))
    var source: String?

    func validate() throws {
        guard check else { throw ValidationError(Copy.text("cli.update.checkOnly")) }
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
            FileHandle.standardError.write(Data((Copy.text("cli.update.failed", ["error": Self.describe(error)]) + "\n").utf8))
            throw ExitCode(2)
        }
        let values = ["current": BuildVersion.display, "latest": latest.description, "page": release.page.absoluteString]
        switch UpdateAvailability(installed: BuildVersion.release, latest: latest) {
        case .localBuild: print(Copy.text("cli.update.localBuild", ["latest": latest.description]))
        case .upToDate: print(Copy.text("cli.update.upToDate", ["current": BuildVersion.display, "latest": latest.description]))
        case .newer:
            print(Copy.text("cli.update.newer", values))
            if exitCode { throw ExitCode(1) }
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case PublishedRelease.Failure.status(let status): "HTTP \(status)"
        case PublishedRelease.Failure.unreadableTag(let tag): Copy.text("cli.update.badTag", ["tag": tag])
        case let error as URLError: error.localizedDescription
        default: String(describing: error)
        }
    }
}
