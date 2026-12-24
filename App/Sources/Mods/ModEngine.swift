import Foundation
import JavaScriptCore

/// 読み込む mod 1 つ
struct ModSource: Sendable {
    var name: String
    var title: String
    var version: String
    var code: String
    /// 設定の値（mod.json の `settings` の既定に、利用者が選んだ値を重ねたもの）の JSON
    var options: String
    /// 前に残した値の JSON
    var store: String
}

/// エンジンに 1 回で渡す仕事。届いた順に出来事・操作・時刻を処理してから、置き場を描く
struct ModWork: Sendable {
    enum Action: Sendable {
        case command(mod: String, id: String, task: String?, conversation: String?)
        case invoke(handler: String, value: ModArgument)
        case timer(String)
    }

    var snapshot: ModSnapshot?
    var actions: [Action] = []
    /// 出ている画面と帯（札のように数の多い置き場は、エンジンが写しから全部描く）
    var requests: Set<ModRequest> = []

    /// 数の多い置き場（札・列・サイドバー）を描き直す mod。nil は全部。時計だけが動いたとき（と、画面が出入りしただけのとき）は、
    /// その時計の mod の分だけにする（1 秒ごとの時計が 1 つあると、ほかの mod の札まで毎秒描き直し、CPU が 0.9% から 4.6% に上がった）。
    /// 時刻で変わるほかの mod の札は、写しを見直す 30 秒ごとに描き直す
    var scope: Set<String>? {
        guard snapshot == nil else { return nil }
        var names = Set<String>()
        for action in actions {
            guard case .timer(let id) = action, let end = id.lastIndex(of: "#") else { return nil }
            names.insert(String(id[..<end]))
        }
        return names
    }
}

/// 押した・入れた値
enum ModArgument: Encodable, Sendable {
    case none
    case bool(Bool)
    case text(String)
    /// 落としたタスク
    case task(String)

    private enum CodingKeys: String, CodingKey { case task }

    func encode(to encoder: any Encoder) throws {
        switch self {
        case .none:
            var c = encoder.singleValueContainer()
            try c.encodeNil()
        case .bool(let value):
            var c = encoder.singleValueContainer()
            try c.encode(value)
        case .text(let value):
            var c = encoder.singleValueContainer()
            try c.encode(value)
        case .task(let id):
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .task)
        }
    }
}

struct ModOutput: Sendable {
    /// 変わった置き場（nil は、アプリの元の表示に戻す）
    var renders: [String: ModRender?] = [:]
    var manifest: ModManifest?
    var operations: [ModOperation] = []
    var logs: [ModLog] = []
    /// 残す値が変わった mod とその JSON
    var stores: [String: Data] = [:]
    var milliseconds: Double = 0
}

/// mod を動かす JavaScript のエンジン。JSContext をこの actor の専用の列に閉じ込め、主スレッドでは JavaScript を動かさない
/// （mod が重くても固まっても、アプリの画面は止まらない）。画面は、ここで計算し終えた木だけを読む
actor ModEngine {
    /// 1 回の呼び出しに使える時間。超えたら止め、その mod を外す
    private static let limit: Double = 1

    private let queue = DispatchSerialQueue(label: "uk.whatn.taskboard.mods", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var context: JSContext?
    private var api: JSValue?
    /// 直前の呼び出しの例外（`exceptionHandler` が置く）
    private var exception: (text: String, line: Int)?
    private var previous: ModSnapshot?
    private var results: [String: ModRender] = [:]
    private var manifest = ModManifest()
    private var logs: [ModLog] = []

    /// 全部読み込み直す。前の context は捨てる
    func load(_ sources: [ModSource], prelude: String) -> ModOutput {
        results = [:]
        manifest = ModManifest()
        logs = []
        exception = nil
        guard !sources.isEmpty, let context = JSContext() else {
            context = nil
            api = nil
            previous = nil
            return ModOutput(manifest: ModManifest())
        }
        self.context = context
        context.name = "Taskboard mods"
        context.exceptionHandler = { [weak self] _, value in
            let text = value?.toString() ?? ""
            let line = Int(value?.objectForKeyedSubscript("line")?.toInt32() ?? 0)
            self?.assumeIsolated { $0.exception = (text, line) }
        }
        Self.setTimeLimit(context)
        api = context.evaluateScript(prelude, withSourceURL: URL(string: "taskboard:prelude.js"))
        guard let api, !api.isUndefined else {
            return ModOutput(manifest: ModManifest(), logs: [ModLog(mod: "", level: .error, text: "prelude.js: \(exception?.text ?? "")")])
        }
        let parameters = api.objectForKeyedSubscript("parameters")?.toString() ?? ""
        for source in sources {
            exception = nil
            let info = #"{"name":\#(Self.json(source.name)),"title":\#(Self.json(source.title)),"version":\#(Self.json(source.version)),"options":\#(source.options),"store":\#(source.store)}"#
            // 包む関数の始まりを mod の 1 行目と同じ行に置き、誤りの行番号をファイルのとおりにする
            let body = context.evaluateScript("(function(\(parameters)){'use strict';\(source.code)\n})", withSourceURL: URL(string: "taskboard-mod:\(source.name)/mod.js"))
            let failure = exception.map { "\($0.text)\($0.line > 0 ? "（\($0.line)行目）" : "")" }
            call("load", [info, body ?? NSNull(), failure ?? NSNull()], blaming: source.name)
        }
        var output = collect()
        output.manifest = readManifest()
        return output
    }

    func run(_ work: ModWork) -> ModOutput {
        let start = ContinuousClock.now
        guard api != nil else { return ModOutput() }
        let encoder = JSONEncoder()
        if let snapshot = work.snapshot, snapshot != previous {
            let changes = previous.map { ModEvent.changes(from: $0, to: snapshot) } ?? []
            previous = snapshot
            if let text = Self.text(encoder, snapshot) { call("setState", [text]) }
            if !changes.isEmpty, let text = Self.text(encoder, changes) { call("dispatch", [text]) }
        }
        for action in work.actions {
            switch action {
            case .command(let mod, let id, let task, let conversation):
                let fields = ["mod": mod, "id": id, "task": task, "conversation": conversation].compactMapValues { $0 }
                if let text = Self.text(encoder, fields) { call("command", [text]) }
            case .invoke(let handler, let value):
                struct Payload: Encodable { var handler: String; var value: ModArgument }
                if let text = Self.text(encoder, Payload(handler: handler, value: value)) { call("invoke", [text]) }
            case .timer(let id):
                call("timer", [id])
            }
        }
        // 出来事と操作の中の登録（画面・コマンド・見た目）も、描く前に読む
        let current = readManifest()
        var output = ModOutput()
        output.renders = render(work.requests, drawing: work.scope, encoder)
        let collected = collect()
        output.operations = collected.operations
        output.logs = collected.logs
        output.stores = collected.stores
        // 描いている間に外した mod があれば、登録も変わっている
        let after = readManifest()
        if let current, current != manifest { manifest = current; output.manifest = current }
        if let after, after != manifest { manifest = after; output.manifest = after }
        let elapsed = start.duration(to: .now)
        output.milliseconds = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        return output
    }

    // MARK: 描く

    private func render(_ mounted: Set<ModRequest>, drawing scope: Set<String>?, _ encoder: JSONEncoder) -> [String: ModRender?] {
        let now = readManifest() ?? manifest
        var requests = Array(mounted)
        var kept: Set<String> = []
        func draws(_ component: String) -> Bool {
            guard now.hooks(component) else { return false }
            guard let scope, !now.hooks(component, by: scope) else { return true }
            kept.insert(component)
            return false
        }
        if let snapshot = previous {
            if draws("TaskCard") { requests += snapshot.tasks.map { ModRequest(component: "TaskCard", task: $0.id) } }
            if draws("SidebarTask") { requests += snapshot.tasks.map { ModRequest(component: "SidebarTask", task: $0.id) } }
            if draws("ConversationCard") { requests += snapshot.conversations.map { ModRequest(component: "ConversationCard", conversation: $0.id) } }
            if draws("HomeGroup") {
                requests += [("waiting", "cards"), ("running", "auto"), ("unread", "lines"), ("idle", "lines")].map {
                    ModRequest(component: "HomeGroup", id: $0.0, input: ["style": $0.1])
                }
            }
            if draws("BoardColumn") {
                requests += snapshot.boards.flatMap { board in
                    board.columns.map { ModRequest(component: "BoardColumn", id: "\(board.id)/\($0.id)", board: board.id, input: ["column": $0.id, "title": $0.label]) }
                }
            }
        }
        var next: [String: ModRender] = [:]
        if !requests.isEmpty, let text = Self.text(encoder, requests), let answer = call("render", [text])?.toString(),
            let decoded = try? JSONDecoder().decode([String: ModRender?].self, from: Data(answer.utf8))
        {
            next = decoded.compactMapValues { $0 }
        }
        // 描き直さなかった置き場は、前の結果のまま
        for (key, value) in results where kept.contains(String(key.prefix { $0 != "|" })) { next[key] = value }
        var changed: [String: ModRender?] = [:]
        for (key, value) in next where results[key] != value { changed[key] = .some(value) }
        for key in results.keys where next[key] == nil { changed[key] = .some(nil) }
        results = next
        return changed
    }

    // MARK: 呼び出し

    @discardableResult
    private func call(_ name: String, _ arguments: [Any], blaming source: String? = nil) -> JSValue? {
        guard let api else { return nil }
        exception = nil
        let value = api.invokeMethod(name, withArguments: arguments)
        guard let failed = exception else { return value }
        // JavaScript の中で受け止められない例外は、時間切れで止めたときだけ。動いていた mod を外す
        exception = nil
        let culprit = source ?? api.invokeMethod("recover", withArguments: [])?.toString() ?? ""
        api.invokeMethod("recover", withArguments: [])
        if !culprit.isEmpty, culprit != "null" { api.invokeMethod("stop", withArguments: [culprit]) }
        logs.append(ModLog(mod: culprit, level: .error, text: String(localized: "\(Int(Self.limit))秒以内に終わらなかったため停止しました（\(failed.text)）")))
        return nil
    }

    private func readManifest() -> ModManifest? {
        guard let text = call("manifest", [])?.toString() else { return nil }
        return try? JSONDecoder().decode(ModManifest.self, from: Data(text.utf8))
    }

    private func collect() -> ModOutput {
        struct Drain: Decodable {
            var ops: [ModOperation]
            var logs: [ModLog]
            var stores: [String: ModValue]
        }
        var output = ModOutput()
        if let text = call("drain", [])?.toString(), let drain = try? JSONDecoder().decode(Drain.self, from: Data(text.utf8)) {
            output.operations = drain.ops
            output.logs = drain.logs
            output.stores = drain.stores.compactMapValues { try? JSONSerialization.data(withJSONObject: $0.plain, options: [.sortedKeys]) }
        }
        output.logs += logs
        logs = []
        return output
    }

    private static func text(_ encoder: JSONEncoder, _ value: some Encodable) -> String? {
        (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func json(_ text: String) -> String { Self.text(JSONEncoder(), text) ?? "\"\"" }

    /// 時間切れで JavaScript を止める口。公開のヘッダに無いので、名前で探す。無い OS では止めない
    /// （そのときも、止まるのはこのエンジンの列だけで、アプリの画面は動き続ける）
    private static func setTimeLimit(_ context: JSContext) {
        typealias Terminate = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
        typealias SetLimit = @convention(c) (JSContextGroupRef?, Double, Terminate?, UnsafeMutableRawPointer?) -> Void
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit") else { return }
        unsafeBitCast(symbol, to: SetLimit.self)(JSContextGetGroup(context.jsGlobalContextRef), limit, { _, _ in true }, nil)
    }
}
