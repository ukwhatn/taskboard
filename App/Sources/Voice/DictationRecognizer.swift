import Foundation

/// 端末の中で音を日本語の文にする部品。音は端末の外に出さない。Mac（Apple silicon）は `HaasRecognizer`、ほかは `WhisperRecognizer`（`DictationEngine`）
protocol DictationRecognizer: Sendable {
    /// モデルを取得し終えていれば true（読み込み済みかは問わない）
    var isDownloaded: Bool { get async }
    /// モデルを使える状態にする。取得と読み込みの段階を `stage` に渡す。同時に呼ばれたら同じ準備を待つ
    func prepare(stage: @escaping @Sendable (DictationModelStage) -> Void) async throws
    /// 16kHz・モノラルの音を文にする。`vocabulary` は会話に出た語で、綴りを寄せるのに使える部品だけが使う。`prepare` の後に呼ぶ
    func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String
    /// 読み込んだモデルを手放す（次に `prepare` したときに読み込み直す）
    func unload() async
}

enum DictationModelStage: Sendable, Equatable {
    /// 取得している。割合が分からなければ nil
    case downloading(Double?)
    /// 読み込んでいる（初めての読み込みは時間がかかる）
    case loading
}

enum DictationRecognizerError: Error {
    case notPrepared
    case unexpectedFolder(String)
    case download(String)
    /// speech.cpp の失敗（関数と理由）
    case engine(String)
}

/// 音声認識に使うモデル。Mac（Apple silicon）だけが選べ、ほかの端末は Whisper に決まっている
enum DictationEngine: String, CaseIterable, Identifiable {
    case haas
    case whisper

    var id: Self { self }

    /// この端末で使えるもの（先頭が既定）
    static var available: [DictationEngine] {
        #if os(macOS) && arch(arm64)
        [.haas, .whisper]
        #else
        [.whisper]
        #endif
    }

    /// 設定の値。使えないものや知らない値なら既定
    static func resolved(_ rawValue: String?) -> DictationEngine {
        rawValue.flatMap(DictationEngine.init(rawValue:)).flatMap { available.contains($0) ? $0 : nil } ?? available[0]
    }

    /// 製品の名前なので訳さない
    var label: String {
        switch self {
        case .haas: "Haas"
        case .whisper: "Whisper"
        }
    }

    var recognizer: any DictationRecognizer {
        switch self {
        #if os(macOS) && arch(arm64)
        case .haas: HaasRecognizer.shared
        #else
        case .haas: WhisperRecognizer.shared
        #endif
        case .whisper: WhisperRecognizer.shared
        }
    }
}
