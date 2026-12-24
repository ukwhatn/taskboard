#if os(macOS)
import CoreServices
import Foundation
import TaskboardKit

/// 設定の画面に出す、mod の選べる値 1 つ（mod.json の `settings`）
struct ModSetting: Equatable, Sendable, Identifiable {
    enum Kind: String, Sendable { case boolean, string, number, choice }

    struct Choice: Equatable, Sendable, Identifiable {
        var value: String
        var label: String
        var id: String { value }
    }

    var key: String
    var title: String
    var kind: Kind
    var initial: ModValue
    var choices: [Choice]
    var id: String { key }

    init?(_ value: ModValue) {
        guard case .object(let fields) = value, let key = fields.text("key"), let title = fields.text("title") else { return nil }
        self.key = key
        self.title = title
        kind = fields.text("type").flatMap(Kind.init(rawValue:)) ?? .string
        choices = fields.list("options").compactMap { option in
            switch option {
            case .string(let text): Choice(value: text, label: text)
            case .object(let fields): fields.text("value").map { Choice(value: $0, label: fields.text("label") ?? $0) }
            default: nil
            }
        }
        initial = fields["default"] ?? (kind == .boolean ? .bool(false) : kind == .number ? .number(0) : .string(choices.first?.value ?? ""))
    }
}

/// フォルダに置いてある mod 1 つ
struct ModInfo: Equatable, Sendable, Identifiable {
    /// フォルダの名前
    var name: String
    var title: String
    var summary: String
    var version: String
    var settings: [ModSetting]
    var code: String
    /// 読めなかった理由（mod.json の書き方の誤り・対応していない API の版）
    var problem: String?
    var id: String { name }
}

/// mod を置くフォルダ（`~/Library/Application Support/taskboard/mods`）。`_` で始まる名前はアプリが使う:
/// `_reference` は API の説明・型・見本（アプリの版と一緒に書き直す）、`_data` は mod が残した値、`_status.json` は読み込みの結果
struct ModFolder: Sendable {
    /// この版のアプリが受ける mod の API の版（mod.json の `api`）
    static let api = 1

    let url: URL

    static func standard() -> ModFolder? {
        (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false))
            .map { ModFolder(url: $0.appending(path: "taskboard/mods", directoryHint: .isDirectory)) }
    }

    private var reference: URL { url.appending(path: "_reference", directoryHint: .isDirectory) }
    private var data: URL { url.appending(path: "_data", directoryHint: .isDirectory) }
    private var status: URL { url.appending(path: "_status.json") }

    static func prelude() -> String? {
        Bundle.main.url(forResource: "prelude", withExtension: "js", subdirectory: "Mods").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// 置いてある mod を名前の順に読む
    func scan() -> [ModInfo] {
        names().map { name in
            let folder = url.appending(path: name, directoryHint: .isDirectory)
            var info = ModInfo(name: name, title: name, summary: "", version: "", settings: [], code: "")
            info.code = (try? String(contentsOf: folder.appending(path: "mod.js"), encoding: .utf8)) ?? ""
            guard let data = try? Data(contentsOf: folder.appending(path: "mod.json")) else { return info }
            do {
                guard case .object(let fields) = try JSONDecoder().decode(ModValue.self, from: data) else { throw CocoaError(.propertyListReadCorrupt) }
                info.title = fields.text("title") ?? name
                info.summary = fields.text("description") ?? ""
                info.version = fields.text("version") ?? ""
                info.settings = fields.list("settings").compactMap(ModSetting.init)
                if let api = fields.number("api"), Int(api) > Self.api {
                    info.problem = String(localized: "このバージョンのTaskboardは対応していません（API \(Int(api))）。Taskboardをアップデートしてください。")
                }
            } catch {
                info.problem = String(localized: "mod.jsonを読み込めませんでした（\(Self.reason(error))）")
            }
            return info
        }
    }

    /// アプリに同梱の見本のうち、まだ置いていないもの
    func samples(besides installed: [ModInfo]) -> [ModInfo] {
        let names = Set(installed.map(\.name))
        return Self.samplesURL.map { ModFolder(url: $0).scan().filter { !names.contains($0.name) } } ?? []
    }

    /// 利用者のフォルダの `_reference/examples` は会話のエージェントも書けるので、アプリの中のものを読む
    private static var samplesURL: URL? { Bundle.main.url(forResource: "examples", withExtension: nil, subdirectory: "Mods") }

    /// 見本を写す。写した後は利用者のもので、アプリが更新しても書き換えない
    func addSample(_ name: String) throws {
        guard let samples = Self.samplesURL else { return }
        try FileManager.default.copyItem(at: samples.appending(path: name), to: url.appending(path: name))
    }

    private static func reason(_ error: any Error) -> String {
        if case DecodingError.dataCorrupted(let context) = error, let underlying = context.underlyingError as NSError? {
            return underlying.userInfo[NSDebugDescriptionErrorKey] as? String ?? underlying.localizedDescription
        }
        return error.localizedDescription
    }

    private func names() -> [String] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).filter { name in
            !name.hasPrefix("_") && !name.hasPrefix(".") && fm.fileExists(atPath: url.appending(path: name).appending(path: "mod.js").path)
        }.sorted()
    }

    /// mod の中の画像。フォルダの外は指せない
    func asset(_ path: String, of mod: String) -> URL? {
        let folder = url.appending(path: mod, directoryHint: .isDirectory).resolvingSymlinksInPath().standardizedFileURL
        let file = folder.appending(path: path).resolvingSymlinksInPath().standardizedFileURL
        return file.path.hasPrefix(folder.path + "/") ? file : nil
    }

    func store(of mod: String) -> String {
        (try? String(contentsOf: data.appending(path: "\(mod).json"), encoding: .utf8)).flatMap { text in
            (try? JSONSerialization.jsonObject(with: Data(text.utf8))) is [String: Any] ? text : nil
        } ?? "{}"
    }

    func save(_ value: Data, of mod: String) {
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try? value.write(to: data.appending(path: "\(mod).json"), options: .atomic)
    }

    /// 読み込みの結果を残す。mod を書く人（会話のエージェントも）が、アプリの画面を見ずに誤りを読めるように
    func writeStatus(_ value: some Encodable) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), data != (try? Data(contentsOf: status)) else { return }
        try? data.write(to: status, options: .atomic)
    }

    /// フォルダを作り、API の説明・型・見本をこのアプリの版のものにする
    func prepare() {
        let fm = FileManager.default
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        guard let bundled = Bundle.main.url(forResource: "Mods", withExtension: nil) else { return }
        let files = Self.files(under: bundled).filter { $0 != "prelude.js" }
        for old in Self.files(under: reference) where !files.contains(old) { try? fm.removeItem(at: reference.appending(path: old)) }
        for path in files {
            let target = reference.appending(path: path)
            guard let data = try? Data(contentsOf: bundled.appending(path: path)), data != (try? Data(contentsOf: target)) else { continue }
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: target, options: .atomic)
        }
    }

    private static func files(under root: URL) -> [String] {
        let base = root.resolvingSymlinksInPath().path + "/"
        guard let all = FileManager.default.enumerator(at: root.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        return all.compactMap { entry in
            guard let file = entry as? URL, (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, file.path.hasPrefix(base) else { return nil }
            return String(file.path.dropFirst(base.count))
        }
    }
}

/// フォルダの変化を知らせる（保存してから 0.3 秒ほど）。何が変わったかは読み直して比べる
final class ModFolderWatch {
    private var stream: FSEventStreamRef?
    private let box: Box

    private final class Box: Sendable {
        let changed: @Sendable () -> Void
        init(_ changed: @escaping @Sendable () -> Void) { self.changed = changed }
    }

    init(_ url: URL, changed: @escaping @Sendable () -> Void) {
        box = Box(changed)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(
            nil, { _, info, _, _, _, _ in info.map { Unmanaged<Box>.fromOpaque($0).takeUnretainedValue().changed() } }, &context, [url.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
#endif
