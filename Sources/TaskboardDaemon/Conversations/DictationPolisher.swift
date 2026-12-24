import Foundation
import TaskboardKit

/// 音声入力で文字にした文を、会話の文脈を付けて Claude Code（`claude -p`、Sonnet）で 1 回校正する。同時に回すのは `concurrency` 本まで
/// （超えた分は断り、アプリは校正の前の文を残す）。校正した文が元の文から大きく離れていたら、指示に答えたとみなして断る
actor DictationPolisher {
    typealias Run = @Sendable (DictationPolishRequest) async throws -> String

    private let concurrency: Int
    private let run: Run
    private var running = 0

    init(concurrency: Int = 3, run: @escaping Run) {
        self.concurrency = concurrency
        self.run = run
    }

    func polish(_ request: DictationPolishRequest) async throws -> String {
        guard running < concurrency else { throw DictationPolishError.busy }
        running += 1
        defer { running -= 1 }
        let polished = try await run(request).trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.plausible(polished, from: request.text) else { throw DictationPolishError.rejected }
        return polished
    }

    /// 校正は語を直すだけなので、字数は元の半分から 2 倍に収まる（空白を除いて数える）
    static func plausible(_ polished: String, from original: String) -> Bool {
        let count = { (text: String) in text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count }
        let before = count(original)
        let after = count(polished)
        return after > 0 && after * 2 >= before && after <= before * 2
    }
}

enum DictationPolishError: Error, Equatable {
    case busy
    case rejected
}

/// `claude -p` で校正する。user の設定・hook・MCP を読ませず、ツールも持たせない。会話を保存しない。
/// 文は stream-json で渡す（起動を済ませてから文を待てる）
enum ClaudeDictationPolish {
    /// Haiku は同じ文でも回ごとの揺れが大きく、音の近い名前を文脈の語に寄せきれなかった（scripts/voice-eval で CER 8〜14%、Sonnet は 6〜7%。かかる時間は同じ）
    static let model = "sonnet"

    static let schema = #"{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}"#

    static func arguments(model: String) -> [String] {
        [
            "-p", "--model", model, "--no-session-persistence", "--setting-sources", "", "--strict-mcp-config", "--tools", "", "--input-format", "stream-json",
            "--output-format", "stream-json", "--verbose", "--json-schema", schema, "--system-prompt", Copy.prompt("dictation-polish"),
        ]
    }

    /// 標準入力に渡す 1 行（stream-json の発言）
    static func line(_ request: DictationPolishRequest) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["type": "user", "message": ["role": "user", "content": input(request)]]) + Data([0x0A])
    }

    /// 校正する文と文脈
    static func input(_ request: DictationPolishRequest) -> String {
        var task = request.taskTitle ?? ""
        if let number = request.taskNumber { task += (task.isEmpty ? "" : " ") + "#\(number)" }
        return [
            "<task>", task, "</task>",
            "<recent>", request.recent.map { "- " + $0.split(whereSeparator: \.isNewline).joined(separator: " ") }.joined(separator: "\n"), "</recent>",
            "<vocabulary>", request.vocabulary.joined(separator: "\n"), "</vocabulary>",
            "<dictation>", request.text, "</dictation>",
        ].joined(separator: "\n")
    }

    struct Failed: Error, CustomStringConvertible {
        var description: String
    }

    /// 起こしてすぐ文を渡す
    static func run(_ launch: EngineLaunch, _ request: DictationPolishRequest, model: String = ClaudeDictationPolish.model, timeout: Duration) async throws -> String {
        try await DictationPolishProcess(launch, model: model).polish(request, timeout: timeout)
    }
}

/// 校正の `claude -p` を 1 本起こし、文を 1 つだけ渡して結果を受ける（前の文を次の校正に混ぜないよう、使い回さない）。
/// 結果の行が届いたら、終わるのを待たずに返す（CLI の片付けに 1 秒ほどかかる）。daemon が落ちたら、標準入力が閉じて子も終わる
final class DictationPolishProcess: @unchecked Sendable {
    /// `--output-format stream-json` の結果の行
    private struct Line: Decodable {
        struct Output: Decodable { var text: String }
        var type: String
        var is_error: Bool?
        var subtype: String?
        var structured_output: Output?
    }

    private let process = Process()
    private let stdin = Pipe()
    private let stdout = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var result: Result<String, any Error>?
    private var waiter: CheckedContinuation<String, any Error>?

    init(_ launch: EngineLaunch, model: String = ClaudeDictationPolish.model) throws {
        process.executableURL = URL(filePath: launch.executable)
        process.arguments = ClaudeDictationPolish.arguments(model: model)
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.environment = launch.environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        // 読まずに終わった子に書いても、daemon が SIGPIPE で落ちないようにする
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { self?.received(data) }
        }
        process.terminationHandler = { [weak self] process in
            // 結果の行が後から読めることがあるので、少し待ってから失敗にする
            guard let self else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                self.finish(.failure(ClaudeDictationPolish.Failed(description: "結果の前に終わった（終了コード \(process.terminationStatus)）")))
            }
        }
        try process.run()
    }

    var isUsable: Bool { process.isRunning && lock.withLock { result == nil } }

    func polish(_ request: DictationPolishRequest, timeout: Duration) async throws -> String {
        let line = try ClaudeDictationPolish.line(request)
        defer { close() }
        let limit = Task {
            try await Task.sleep(for: timeout)
            finish(.failure(ClaudeDictationPolish.Failed(description: "時間切れ")))
            stop()
        }
        defer { limit.cancel() }
        try stdin.fileHandleForWriting.write(contentsOf: line)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ready: Result<String, any Error>? = lock.withLock {
                    if result == nil { waiter = continuation }
                    return result
                }
                if let ready { continuation.resume(with: ready) }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
            stop()
        }
    }

    /// 使わないまま捨てる
    func stop() {
        close()
        if process.isRunning { process.terminate() }
    }

    private func close() { try? stdin.fileHandleForWriting.close() }

    private func received(_ data: Data) {
        let lines: [Data] = lock.withLock {
            buffer.append(data)
            var lines: [Data] = []
            while let end = buffer.firstIndex(of: 0x0A) {
                lines.append(Data(buffer[buffer.startIndex..<end]))
                buffer = Data(buffer[buffer.index(after: end)...])
            }
            return lines
        }
        for line in lines {
            guard let line = try? JSONDecoder().decode(Line.self, from: line), line.type == "result" else { continue }
            if line.is_error != true, let output = line.structured_output {
                finish(.success(output.text))
            } else {
                finish(.failure(ClaudeDictationPolish.Failed(description: "結果が無い（\(line.subtype ?? "")）")))
            }
        }
    }

    /// 初めの結果だけを残す
    private func finish(_ value: Result<String, any Error>) {
        let waiting: CheckedContinuation<String, any Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = value
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(with: value)
    }
}

/// 起動を済ませて文を待つ校正の `claude -p` を 1 本だけ持つ。聞き始めたときに起こしておき（`prepare`）、文が来たら渡して、すぐ次の 1 本を起こす。
/// 起こしてから文を渡すと 1 回 3〜4 秒、起きているものに渡すと 1 秒ほど（2.1.35x で実測）。`idle` の間使わなければ止める
actor DictationPolishPool {
    private let idle: Duration
    private let timeout: Duration
    private var spare: (launch: EngineLaunch, process: DictationPolishProcess)?
    private var expiry: Task<Void, Never>?

    init(idle: Duration = .seconds(120), timeout: Duration = .seconds(20)) {
        self.idle = idle
        self.timeout = timeout
    }

    func prepare(_ launch: EngineLaunch) {
        if let spare, !spare.process.isUsable || spare.launch != launch { discard() }
        if spare == nil, let process = try? DictationPolishProcess(launch) { spare = (launch, process) }
        expiry?.cancel()
        expiry = Task { [idle] in
            try? await Task.sleep(for: idle)
            guard !Task.isCancelled else { return }
            discard()
        }
    }

    func run(_ launch: EngineLaunch, _ request: DictationPolishRequest) async throws -> String {
        prepare(launch)
        guard let process = spare?.process else { return try await ClaudeDictationPolish.run(launch, request, timeout: timeout) }
        spare = nil
        prepare(launch)
        return try await process.polish(request, timeout: timeout)
    }

    private func discard() {
        spare?.process.stop()
        spare = nil
    }
}
