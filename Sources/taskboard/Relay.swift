import ArgumentParser
import Foundation
import TaskboardDaemon
import TaskboardKit

/// `taskboard relay`: 外から届かない Mac を中継の daemon に繋ぐ設定（`relay.json`）。token と secret は出力・引数に出さない
struct Relay: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "relay",
        abstract: Copy.text("cli.relay.configuration"),
        subcommands: [Join.self, Status.self, Leave.self]
    )

    struct SupportOption: ParsableArguments {
        @Option(name: .long, help: ArgumentHelp(Copy.text("cli.relay.supportDir")))
        var supportDir: String?

        func configFile() throws -> URL {
            try Paths(directory: supportDir.map { URL(fileURLWithPath: $0, isDirectory: true) }).relayConfigFile
        }
    }

    struct Join: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: Copy.text("cli.relay.join.configuration"), discussion: Copy.text("cli.relay.join.discussion"))

        @Option(name: .long, help: ArgumentHelp(Copy.text("cli.relay.join.url")))
        var url: String
        @Option(name: .long, help: ArgumentHelp(Copy.text("cli.relay.join.name")))
        var name: String = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        @Option(name: .customLong("access-client-id"), help: ArgumentHelp(Copy.text("cli.relay.join.accessClientID")))
        var accessClientID: String?
        @OptionGroup var support: SupportOption

        func run() async throws {
            guard let base = URL(string: url), base.scheme != nil else { throw ValidationError(Copy.text("cli.relay.join.url")) }
            let lines = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let code = lines.first, !code.isEmpty else { throw ValidationError(Copy.text("cli.relay.join.missingCode")) }
            var access: AccessCredential?
            if let accessClientID {
                guard lines.count >= 2, !lines[1].isEmpty else { throw ValidationError(Copy.text("cli.relay.join.missingSecret")) }
                access = AccessCredential(clientID: accessClientID, clientSecret: lines[1])
            }
            let paired = try await DaemonClient.pair(PairRequest(code: code, name: name, platform: .macos), url: base, access: access)
            let config = RelayConfig(url: base, deviceID: paired.deviceID, token: paired.token, access: access)
            let file = try support.configFile()
            guard config.save(to: file) else { throw ValidationError(Copy.text("cli.relay.join.writeFailed", ["path": file.path])) }
            print(Copy.text("cli.relay.join.done", ["path": file.path]))
            print(Copy.text("cli.relay.relayedURL", ["url": config.relayedURL.absoluteString]))
        }
    }

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: Copy.text("cli.relay.status.configuration"))
        @OptionGroup var support: SupportOption

        func run() async throws {
            let file = try support.configFile()
            guard let config = RelayConfig.load(file) else {
                print(Copy.text("cli.relay.status.none", ["path": file.path]))
                return
            }
            print(Copy.text("cli.relay.status.url", ["url": config.url.absoluteString]))
            print(Copy.text("cli.relay.status.device", ["id": config.deviceID]))
            if let access = config.access { print(Copy.text("cli.relay.status.access", ["id": access.clientID])) }
            print(Copy.text("cli.relay.relayedURL", ["url": config.relayedURL.absoluteString]))
        }
    }

    struct Leave: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: Copy.text("cli.relay.leave.configuration"))
        @OptionGroup var support: SupportOption

        func run() async throws {
            let file = try support.configFile()
            guard FileManager.default.fileExists(atPath: file.path) else {
                print(Copy.text("cli.relay.status.none", ["path": file.path]))
                return
            }
            try FileManager.default.removeItem(at: file)
            print(Copy.text("cli.relay.leave.done", ["path": file.path]))
        }
    }
}
