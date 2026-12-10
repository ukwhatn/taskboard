import ArgumentParser
import Foundation
import TaskboardDaemon
import TaskboardKit

/// `taskboard ssh`: 外から届かない Mac に、中継の daemon を経由して SSH する（`ssh/<名前>.json`）。token と secret は出力・引数に出さない
struct SSH: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ssh",
        abstract: Copy.text("cli.ssh.configuration"),
        subcommands: [Join.self, Proxy.self]
    )

    struct Target: ParsableArguments {
        @Argument(help: ArgumentHelp(Copy.text("cli.ssh.name")))
        var name: String
        @Option(name: .long, help: ArgumentHelp(Copy.text("cli.relay.supportDir")))
        var supportDir: String?

        func file() throws -> URL {
            guard SSHRemote.isValidName(name) else { throw ValidationError(Copy.text("cli.ssh.invalidName")) }
            return try Paths(directory: supportDir.map { URL(fileURLWithPath: $0, isDirectory: true) }).sshRemoteFile(name: name)
        }
    }

    struct Join: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: Copy.text("cli.ssh.join.configuration"), discussion: Copy.text("cli.ssh.join.discussion"))

        @OptionGroup var target: Target
        @Option(name: .long, help: ArgumentHelp(Copy.text("cli.ssh.join.url")))
        var url: String
        @Option(name: .customLong("access-client-id"), help: ArgumentHelp(Copy.text("cli.relay.join.accessClientID")))
        var accessClientID: String?

        func run() async throws {
            let file = try target.file()
            guard let base = URL(string: url), base.scheme != nil else { throw ValidationError(Copy.text("cli.ssh.join.url")) }
            let lines = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let code = lines.first, !code.isEmpty else { throw ValidationError(Copy.text("cli.relay.join.missingCode")) }
            var access: AccessCredential?
            if let accessClientID {
                guard lines.count >= 2, !lines[1].isEmpty else { throw ValidationError(Copy.text("cli.relay.join.missingSecret")) }
                access = AccessCredential(clientID: accessClientID, clientSecret: lines[1])
            }
            let name = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
            let paired = try await DaemonClient.pair(PairRequest(code: code, name: name, platform: .macos), url: base, access: access)
            guard SSHRemote(url: base, token: paired.token, access: access).save(to: file) else {
                throw ValidationError(Copy.text("cli.relay.join.writeFailed", ["path": file.path]))
            }
            print(Copy.text("cli.ssh.join.done", ["path": file.path, "name": target.name]))
        }
    }

    /// ssh の `ProxyCommand`。標準入力と標準出力を、相手の Mac の SSH との WebSocket につなぐ。標準出力には SSH のバイト列だけを書く
    struct Proxy: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: Copy.text("cli.ssh.proxy.configuration"))

        @OptionGroup var target: Target

        func run() async throws {
            let file = try target.file()
            guard let remote = SSHRemote.load(file) else { throw ValidationError(Copy.text("cli.ssh.proxy.missing", ["path": file.path])) }
            let task = DaemonClient(endpoint: remote.endpoint).openSSHTunnel()
            task.maximumMessageSize = 1 << 20
            task.resume()
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    while true {
                        let message: URLSessionWebSocketTask.Message
                        do {
                            message = try await task.receive()
                        } catch {
                            // 相手が理由を付けて閉じたときは、URLSession の汎用のエラーより理由のほうが手がかりになる
                            if let reason = task.closeReason.map({ String(decoding: $0, as: UTF8.self) }), !reason.isEmpty {
                                FileHandle.standardError.write(Data((Copy.text("cli.ssh.proxy.closed", ["reason": reason]) + "\n").utf8))
                                throw ExitCode(1)
                            }
                            throw error
                        }
                        guard case .data(let data) = message else { continue }
                        try FileHandle.standardOutput.write(contentsOf: data)
                    }
                }
                group.addTask {
                    // availableData は読めるまで待つので、協調スレッドを塞がないよう別のスレッドで読む
                    let chunks = AsyncStream<Data> { continuation in
                        Thread.detachNewThread {
                            while true {
                                let data = FileHandle.standardInput.availableData
                                if data.isEmpty { break }
                                continuation.yield(data)
                            }
                            continuation.finish()
                        }
                    }
                    for await data in chunks { try await task.send(.data(data)) }
                }
                defer {
                    group.cancelAll()
                    task.cancel(with: .normalClosure, reason: nil)
                }
                try await group.next()
            }
        }
    }
}
