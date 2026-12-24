#if os(macOS) && arch(arm64)
import AppKit
import CryptoKit
import Foundation
import OSLog
import SpeechCpp
import Synchronization
import TaskboardKit

/// Haas-ja-v1.5（Third Intelligence の日本語の音声認識。Apache-2.0）を speech.cpp で動かす。
/// モデルは初めて使うときに Hugging Face から `directory` に取得し、ハッシュを確かめてから置く（置いてあれば取得し終えている）。
/// 読み込んだモデルはプロセスの中で持ち続ける。持ったままプロセスを終えると ggml が SIGABRT で落とすので、アプリの終了で手放す（`shutdown`）
actor HaasRecognizer: DictationRecognizer {
    static let shared: HaasRecognizer = {
        let recognizer = HaasRecognizer(directory: standardDirectory)
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in recognizer.shutdown() }
        return recognizer
    }()

    /// 取得元（版を commit で固定する）と、中身の大きさ・ハッシュ
    static let file = "Haas-629M-ja-v1.5-Q8_0.gguf"
    private static let source = URL(string: "https://huggingface.co/sakasegawa/Haas-ja-v1.5-GGUF/resolve/ddee7137f2df76c246607664c136d2a29aba30a2/\(file)")!
    private static let sha256 = "33e969d6609e7f511b2bdadbbe32630ce86ec68f179c9d8ee51639d07aea294b"

    nonisolated let directory: URL
    /// 認識と読み込みは呼び出したスレッドを塞ぐので、専用の queue で動かす（Swift の並行処理のスレッドを塞がない）
    private nonisolated let queue = DispatchSerialQueue(label: "uk.whatn.taskboard.haas", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var model: OpaquePointer?
    /// アプリが終わるところ。この後に準備が終わっても読み込まない
    private var closed = false
    private var preparing: Task<Void, any Error>?
    private var current: DictationModelStage?
    private var observers: [@Sendable (DictationModelStage) -> Void] = []
    private static let logger = Logger(subsystem: "uk.whatn.taskboard", category: "dictation")

    init(directory: URL) { self.directory = directory }

    /// daemon と同じ support ディレクトリの `haas/`
    static var standardDirectory: URL { URL.applicationSupportDirectory.appending(path: "taskboard/haas", directoryHint: .isDirectory) }

    private nonisolated var modelFile: URL { directory.appending(path: Self.file) }

    nonisolated var isDownloaded: Bool { FileManager.default.fileExists(atPath: modelFile.path) }

    func prepare(stage: @escaping @Sendable (DictationModelStage) -> Void) async throws {
        if model != nil { return }
        observers.append(stage)
        if let current { stage(current) }
        if let preparing { return try await preparing.value }
        let task = Task {
            if !isDownloaded { try await download() }
            try load()
        }
        preparing = task
        defer {
            preparing = nil
            current = nil
            observers = []
        }
        try await task.value
    }

    private func report(_ stage: DictationModelStage) {
        current = stage
        for observer in observers { observer(stage) }
    }

    private func download() async throws {
        report(.downloading(nil))
        Self.logger.notice("Haas のモデルを取得する")
        let started = Date()
        let progress = DownloadProgress { [weak self] fraction in Task { await self?.report(.downloading(fraction)) } }
        let (temporary, response) = try await URLSession.shared.download(from: Self.source, delegate: progress)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw DictationRecognizerError.download("HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        let digest = try Self.digest(of: temporary)
        guard digest == Self.sha256 else { throw DictationRecognizerError.download("ハッシュが違う: \(digest)") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: temporary, to: modelFile)
        Self.logger.notice("Haas のモデルを取得した: \(Date().timeIntervalSince(started), format: .fixed(precision: 1), privacy: .public) 秒")
    }

    private static func digest(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func load() throws {
        guard !closed, model == nil else { return }
        report(.loading)
        let started = Date()
        var params: OpaquePointer?
        try check(speech_load_params_new(&params), "speech_load_params_new")
        defer { speech_load_params_free(params) }
        // GPU の処理の準備を読み込みのうちに済ませ、初めての認識を待たせない
        try check(speech_load_params_set_warmup(params, 1), "speech_load_params_set_warmup")
        var loaded: OpaquePointer?
        try check(speech_model_load(modelFile.path, params, &loaded), "speech_model_load")
        model = loaded
        Self.logger.notice("Haas のモデルを読み込んだ: \(Date().timeIntervalSince(started), format: .fixed(precision: 1), privacy: .public) 秒")
    }

    /// `vocabulary` は使わない。Haas は英語の語をカタカナで書くので、読みの無い語を `keywords` に渡すと渡さないより誤りが増えた。綴りは校正が会話の文脈で直す
    /// （比べた結果は scripts/voice-eval/README.md）
    func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String { try transcribe(samples, keywords: []) }

    /// `keywords` は speech.cpp の書き方の行（`書く形=読み,読み`）。scripts/voice-eval が渡し方を比べるために使う
    func transcribe(_ samples: [Float], keywords: [String]) throws -> String {
        guard let model else { throw DictationRecognizerError.notPrepared }
        guard !samples.isEmpty else { return "" }
        var request: OpaquePointer?
        try check(speech_request_new(model, &request), "speech_request_new")
        defer { speech_request_free(request) }
        // 声のすぐ後で音が終わると末尾を落とす（「いいえ」が「いい」になる）ので、後ろに無音を足して渡す
        let padded = samples + [Float](repeating: 0, count: DictationSignal.sampleRate / 2)
        try check(speech_request_set_audio(request, padded, padded.count, Int32(DictationSignal.sampleRate)), "speech_request_set_audio")
        // 言い淀み（えーと、あの）と言い直しを落とした文にする
        try check(speech_request_set_string(request, SPEECH_OPT_TRANSCRIPT_MODE, "intended"), "transcript_mode")
        if !keywords.isEmpty {
            try check(speech_request_set_string(request, SPEECH_OPT_KEYWORDS, keywords.joined(separator: "\n")), "keywords")
        }
        try check(speech_transcribe(request), "speech_transcribe")
        guard let text = speech_result_text(speech_request_result(request)) else { return "" }
        return String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func unload() { free() }

    private func free() {
        speech_model_free(model)
        model = nil
    }

    /// アプリが終わる前に、動いている認識を待ってモデルを手放す（main から同期で呼ぶ）
    nonisolated func shutdown() {
        queue.sync {
            assumeIsolated {
                $0.closed = true
                $0.free()
            }
        }
    }

    private func check(_ status: speech_status, _ call: String) throws {
        guard status.rawValue < 0 else { return }
        throw DictationRecognizerError.engine("\(call): \(String(cString: speech_status_name(status))) \(String(cString: speech_last_error()))")
    }
}

/// 取得の割合を、1% 進むごとに知らせる（async の `download` は `didWriteData` を呼ばないので、task の `progress` を見る）
private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = report
        let last = Mutex(-1)
        observation = task.progress.observe(\.fractionCompleted) { progress, _ in
            let percent = Int(progress.fractionCompleted * 100)
            guard last.withLock({ let changed = percent > $0; $0 = max($0, percent); return changed }), percent > 0 else { return }
            report(progress.fractionCompleted)
        }
    }
}
#endif
