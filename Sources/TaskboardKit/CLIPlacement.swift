#if os(macOS)
import Foundation

/// アプリに同梱した CLI（`Contents/Helpers/taskboard` と、`Contents/Resources/cli/` の resource の bundle）と、写す先の場所。
/// 初回の画面（アプリの `AppSetup`）と `taskboard update`（daemon の更新）が同じ置き方をする。署名はし直さない
public struct CLIPlacement: Sendable {
    public let helper: URL
    public let bundles: URL
    public let support: URL
    public let localBin: URL

    public init(helper: URL, bundles: URL, support: URL, localBin: URL) {
        self.helper = helper
        self.bundles = bundles
        self.support = support
        self.localBin = localBin
    }

    /// アプリの中の CLI を、このマシンの `support` へ写す
    public init(app: URL, support: URL, localBin: URL = Self.defaultLocalBin) {
        self.init(
            helper: app.appending(path: "Contents/Helpers/taskboard"),
            bundles: app.appending(path: "Contents/Resources/cli", directoryHint: .isDirectory), support: support, localBin: localBin)
    }

    public static var defaultLocalBin: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin", directoryHint: .isDirectory)
    }

    public var bin: URL { support.appending(path: "bin", directoryHint: .isDirectory) }
    public var previous: URL { support.appending(path: "bin.prev", directoryHint: .isDirectory) }
    public var installed: URL { bin.appending(path: "taskboard") }
    public var token: URL { support.appending(path: "token") }

    /// 同梱の CLI と bundle を bin/ に写し、前の版を bin.prev/ に残し（`scripts/rollback-mac.sh daemon`）、~/.local/bin に symlink を置く
    public func install() throws {
        try keepPrevious()
        try placeNew()
    }

    /// 今の版を bin.prev/ に写す（入っていなければ何もしない）。写し終えるまで、前に残した版は消さない
    public func keepPrevious() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: installed.path) else { return }
        let staging = support.appending(path: "bin.prev.new", directoryHint: .isDirectory)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try fm.copyItem(at: installed, to: staging.appending(path: "taskboard"))
        for existing in Self.bundles(in: bin) { try fm.copyItem(at: existing, to: staging.appending(path: existing.lastPathComponent)) }
        try? fm.removeItem(at: previous)
        try fm.moveItem(at: staging, to: previous)
    }

    /// 同梱の CLI と bundle を bin/ に置く
    public func placeNew() throws {
        try place(executable: helper, bundles: Self.bundles(in: bundles))
    }

    /// bin.prev/ に残した前の版を bin/ に戻す（bin.prev/ はそのまま残す）
    public func restorePrevious() throws {
        try place(executable: previous.appending(path: "taskboard"), bundles: Self.bundles(in: previous))
    }

    /// 同梱の CLI を、bundle を隣に置いて `directory` に写す（bundle を実行ファイルの隣で探すので、アプリの中では動かない）
    public func stage(in directory: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for bundle in Self.bundles(in: bundles) { try fm.copyItem(at: bundle, to: directory.appending(path: bundle.lastPathComponent)) }
        let executable = directory.appending(path: "taskboard")
        try fm.copyItem(at: helper, to: executable)
        return executable
    }

    private static func bundles(in directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "bundle" }
    }

    private func place(executable: URL, bundles: [URL]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let work = bin.appending(path: ".new.\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        try fm.copyItem(at: executable, to: work.appending(path: "taskboard"))
        for bundle in bundles { try fm.copyItem(at: bundle, to: work.appending(path: bundle.lastPathComponent)) }
        // dmg から入れたアプリの中身は com.apple.quarantine を持ち、copyItem はそれも写す。launchd と Claude Code が起こすたびに
        // Gatekeeper の確認に回らないよう外す
        _ = ToolProcess.run(URL(fileURLWithPath: "/usr/bin/xattr"), ["-dr", "com.apple.quarantine", work.path])
        for bundle in bundles {
            let target = bin.appending(path: bundle.lastPathComponent)
            try? fm.removeItem(at: target)
            try fm.moveItem(at: work.appending(path: bundle.lastPathComponent), to: target)
        }
        // 動いている daemon と host は前の inode を開いたままなので、rename で置き換えても止まらない
        guard rename(work.appending(path: "taskboard").path, installed.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // symlink から起こすと、bundle は symlink の隣を探すので、bundle も symlink で隣に置く（docs/agent-copy.md「置き場」）
        try fm.createDirectory(at: localBin, withIntermediateDirectories: true)
        try Self.link(localBin.appending(path: "taskboard"), to: installed)
        for bundle in bundles {
            try Self.link(localBin.appending(path: bundle.lastPathComponent), to: bin.appending(path: bundle.lastPathComponent))
        }
    }

    /// symlink を `target` に向ける。symlink でない実体があれば止まる（`install-hooks` と同じ）
    private static func link(_ link: URL, to target: URL) throws {
        let fm = FileManager.default
        if let attributes = try? fm.attributesOfItem(atPath: link.path) {
            guard attributes[.type] as? FileAttributeType == .typeSymbolicLink else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: link.path])
            }
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == target.path { return }
            try fm.removeItem(at: link)
        }
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
    }
}

/// 短いコマンドを終わるまで待って、終了コードと出力（stdout と stderr）を返す。呼んだスレッドを塞ぐので、主スレッドで呼ばない
public enum ToolProcess {
    public static func run(_ executable: URL, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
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
#endif
