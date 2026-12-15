import ArgumentParser
import Foundation
import TaskboardDaemon
import TaskboardKit

/// Claude Code に taskboard の MCP サーバー（`~/.local/bin/taskboard mcp`）を user の scope で登録する。登録済みなら何もしない。
/// アプリの初回の画面が呼ぶ。アプリの環境の PATH には `claude` が無いので、ログインシェルの PATH で探し、その PATH で起こす
struct InstallMCP: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install-mcp",
        abstract: Copy.text("cli.installMCP.configuration"))

    @Flag(name: .long, help: ArgumentHelp(Copy.text("cli.installMCP.dryRun")))
    var dryRun = false

    static let serverName = "taskboard"
    static let noClaudeStatus: Int32 = 3

    func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        let loginPath = await LoginShellEnvironment.capture(shell: LoginShell.path ?? "/bin/zsh", timeout: .seconds(30))?["PATH"]
        let path = loginPath ?? environment["PATH"] ?? "/usr/bin:/bin"
        // Claude Code が無いことは失敗と分けて終了コード 3 で返す（アプリの初回の画面は、この段を飛ばしたものとして出す）
        guard let claude = Self.find("claude", in: path) else {
            FileHandle.standardError.write(Data((Copy.text("cli.installMCP.noClaude") + "\n").utf8))
            throw ExitCode(Self.noClaudeStatus)
        }
        var childEnvironment = environment
        childEnvironment["PATH"] = path
        if Self.run(claude, ["mcp", "get", Self.serverName], environment: childEnvironment).status == 0 {
            print(Copy.text("cli.installMCP.exists"))
            return
        }
        let link = URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".local/bin/taskboard").path
        let arguments = ["mcp", "add", "--scope", "user", "--transport", "stdio", Self.serverName, "--", link, "mcp"]
        if dryRun {
            print(Copy.text("cli.installMCP.wouldAdd", ["command": ([claude] + arguments).joined(separator: " ")]))
            return
        }
        let added = Self.run(claude, arguments, environment: childEnvironment)
        guard added.status == 0 else {
            throw ValidationError(Copy.text("cli.installMCP.failed", ["status": "\(added.status)", "output": added.output]))
        }
        print(Copy.text("cli.installMCP.added"))
    }

    static func find(_ tool: String, in path: String) -> String? {
        for dir in path.split(separator: ":") where !dir.isEmpty {
            let candidate = "\(dir)/\(tool)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    static func run(_ launchPath: String, _ args: [String], environment: [String: String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = args
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (-1, String(describing: error))
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
