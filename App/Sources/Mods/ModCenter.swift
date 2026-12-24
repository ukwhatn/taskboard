import Foundation
import Observation
import SwiftUI
import TaskboardKit

/// 置き場 1 つの結果の箱。読む画面は、その置き場が変わったときだけ描き直される
@MainActor @Observable
final class ModBox {
    fileprivate(set) var value: ModRender?
    fileprivate init(_ value: ModRender?) { self.value = value }
}

/// 出している効果（`$.ui.effect`）
struct ModEffect: Identifiable, Equatable {
    let id = UUID()
    var kind: String
    var props: ModProps
}

/// 拡張機能（mod）の管理。フォルダを読み、人が有効にしたものだけをエンジンに載せ、状態の変化を渡し、描いた結果を画面に配る。
/// フォルダを持つのは Mac だけで、iPhone・iPad では何も動かない（`isActive` が false のまま）
@MainActor @Observable
final class ModCenter {
    private(set) var manifest = ModManifest()
    private(set) var theme = ModTheme()
    /// 動いている mod があるか。無ければ、画面は mod の結果を引かない
    private(set) var isActive = false
    /// 前の起動が終わりまで進まなかったので、mod を読まずに起動した
    private(set) var isPaused = false
    /// 読み込みと実行の誤りの最後の 1 つ（mod の名前 → 文）
    private(set) var errors: [String: String] = [:]
    var effect: ModEffect?
    /// シートで出している画面
    var sheet: ModPane?
    /// 別ウインドウで開く画面の id（窓が受けたら nil に戻す）
    var windowRequest: String?
    #if os(macOS)
    private(set) var installed: [ModInfo] = []
    private(set) var folder: ModFolder?
    @ObservationIgnored private var watch: ModFolderWatch?
    #endif

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let engine = ModEngine()
    @ObservationIgnored private var boxes: [String: ModBox] = [:]
    @ObservationIgnored private var results: [String: ModRender] = [:]
    @ObservationIgnored private var mounted: [ModRequest: Int] = [:]
    @ObservationIgnored private var pending = ModWork()
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var needsLoad = false
    @ObservationIgnored private var pumping = false
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var timers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var refresh: Task<Void, Never>?
    /// 確かめ用に指定したフォルダ（`--mods-dir`）。人の承認なしに全部動かし、値は保存先に残さない
    @ObservationIgnored private var trustsFolder = false
    @ObservationIgnored private(set) var logs: [ModLog] = []
    /// 計測（debug の `/mods`）。写しを作る主スレッドの時間と、エンジンの 1 回の時間
    @ObservationIgnored private(set) var snapshotMilliseconds: Double = 0
    @ObservationIgnored private(set) var engineMilliseconds: Double = 0

    // MARK: 起動

    /// `--no-mods` と、フォルダを指定しない確かめ用の起動（fixtures・debug の口・test host）では、利用者の mod を読まない
    func start(_ model: AppModel, options: LaunchOptions) {
        self.model = model
        #if os(macOS)
        guard !options.noMods, !options.offline else { return }
        if let path = options.modsDirectory {
            trustsFolder = !options.modsNeedApproval
            folder = ModFolder(url: URL(fileURLWithPath: NSString(string: path).expandingTildeInPath, isDirectory: true))
        } else if !AppDefaults.isScratch {
            folder = ModFolder.standard()
        }
        guard let folder else { return }
        folder.prepare()
        if !trustsFolder { isPaused = AppDefaults.store.bool(forKey: AppPreferences.modsLoadingKey) }
        installed = folder.scan()
        watch = ModFolderWatch(folder.url) { [weak self] in MainActor.assumeIsolated { self?.folderChanged() } }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.markLoaded() }
        }
        reload()
        #endif
    }

    #if os(macOS)
    private var enabledNames: Set<String> {
        trustsFolder ? Set(installed.map(\.name)) : Set(AppDefaults.store.stringArray(forKey: AppPreferences.modsEnabledKey) ?? [])
    }

    func isEnabled(_ info: ModInfo) -> Bool { enabledNames.contains(info.name) }

    /// 有効にするのは人の操作だけ。フォルダに置かれただけの mod は動かさない（会話のエージェントもフォルダに書けるため）
    func setEnabled(_ info: ModInfo, _ enabled: Bool) {
        var names = enabledNames
        if enabled { names.insert(info.name) } else { names.remove(info.name) }
        AppDefaults.store.set(names.sorted(), forKey: AppPreferences.modsEnabledKey)
        reload()
    }

    /// 前の起動が終わらなかったので止めていた mod を、もう一度読み込む
    func resume() {
        markLoaded()
        isPaused = false
        reload()
    }

    func reload() {
        guard let folder else { return }
        installed = folder.scan()
        errors = installed.reduce(into: [:]) { $0[$1.name] = $1.problem }
        needsLoad = true
        pump()
    }

    private func folderChanged() {
        guard let folder, folder.scan() != installed else { return }
        reload()
    }

    private func markLoaded() {
        guard !trustsFolder else { return }
        AppDefaults.store.removeObject(forKey: AppPreferences.modsLoadingKey)
    }

    // MARK: 設定の値

    func option(_ setting: ModSetting, of info: ModInfo) -> ModValue { stored(info.name)[setting.key] ?? setting.initial }

    func setOption(_ value: ModValue, for setting: ModSetting, of info: ModInfo) {
        var all = stored(info.name)
        guard all[setting.key] ?? setting.initial != value else { return }
        all[setting.key] = value
        AppDefaults.store.set(all.mapValues(\.plain), forKey: AppPreferences.modsOptionsKey(info.name))
        needsLoad = true
        pump()
    }

    private func stored(_ name: String) -> ModProps {
        guard let saved = AppDefaults.store.dictionary(forKey: AppPreferences.modsOptionsKey(name)), let data = try? JSONSerialization.data(withJSONObject: saved)
        else { return [:] }
        return (try? JSONDecoder().decode(ModProps.self, from: data)) ?? [:]
    }

    private func sources() -> [ModSource] {
        guard let folder, !isPaused else { return [] }
        let enabled = enabledNames
        return installed.filter { enabled.contains($0.name) && $0.problem == nil }.map { info in
            let values = Dictionary(uniqueKeysWithValues: info.settings.map { ($0.key, option($0, of: info).plain) })
            let options = (try? JSONSerialization.data(withJSONObject: values)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return ModSource(name: info.name, title: info.title, version: info.version, code: info.code, options: options, store: folder.store(of: info.name))
        }
    }

    /// 起動の途中で落ちたら次は mod なしで起動するよう、読み込む前に印を置き、10 秒動き続けたら外す
    private func markLoading() {
        guard !trustsFolder else { return }
        AppDefaults.store.set(true, forKey: AppPreferences.modsLoadingKey)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            self?.markLoaded()
        }
    }
    #endif

    // MARK: 画面から引く

    /// 置き場の結果。mod が触っていなければ nil（アプリの元の表示）
    func render(_ request: ModRequest) -> ModRender? {
        guard isActive, manifest.hooks(request.component) else { return nil }
        let key = request.key
        if let box = boxes[key] { return box.value }
        let box = ModBox(results[key])
        boxes[key] = box
        return box.value
    }

    func panes(_ place: ModPane.Place) -> [ModPane] { manifest.panes.filter { $0.place == place } }

    func commands(in place: ModCommand.Place) -> [ModCommand] { manifest.commands.filter { $0.shows(in: place) } }

    /// 画面と帯は、出ている間だけ描く
    func mount(_ request: ModRequest) {
        mounted[request, default: 0] += 1
        if mounted[request] == 1 { needsRun() }
    }

    func unmount(_ request: ModRequest) {
        guard let count = mounted[request] else { return }
        mounted[request] = count > 1 ? count - 1 : nil
        if count == 1 { needsRun() }
    }

    func invoke(_ handler: String, _ value: ModArgument = .none) {
        pending.actions.append(.invoke(handler: handler, value: value))
        needsRun()
    }

    func run(_ command: ModCommand, task: TaskKey? = nil, conversation: ConversationKey? = nil) {
        pending.actions.append(
            .command(mod: command.mod, id: command.commandID, task: task.map(AppModel.modID), conversation: conversation.map(AppModel.modID)))
        needsRun()
    }

    // MARK: 動かす

    private func needsRun() {
        guard isActive else { return }
        dirty = true
        pump()
    }

    /// 仕事を 1 つずつエンジンに渡す。渡している間に届いた分は溜めて、次の 1 回にまとめる
    private func pump() {
        guard !pumping, needsLoad || dirty else { return }
        pumping = true
        Task {
            while needsLoad || dirty {
                if needsLoad { await load() }
                guard isActive else {
                    pending = ModWork()
                    dirty = false
                    continue
                }
                dirty = false
                var work = pending
                pending = ModWork()
                work.requests = Set(mounted.keys)
                apply(await engine.run(work))
            }
            pumping = false
        }
    }

    private func load() async {
        needsLoad = false
        #if os(macOS)
        timers.values.forEach { $0.cancel() }
        timers = [:]
        let sources = sources()
        guard !sources.isEmpty || isActive else { return writeStatus() }
        guard sources.isEmpty || ModFolder.prelude() != nil else { return }
        if !sources.isEmpty { markLoading() }
        let output = await engine.load(sources, prelude: ModFolder.prelude() ?? "")
        for source in sources where installed.first(where: { $0.name == source.name })?.problem == nil { errors[source.name] = nil }
        for box in boxes.values where box.value != nil { box.value = nil }
        results = [:]
        isActive = !sources.isEmpty
        apply(output)
        if isActive {
            startObserving()
            snapshot()
        } else {
            refresh?.cancel()
            refresh = nil
        }
        #endif
    }

    private func apply(_ output: ModOutput) {
        for (key, value) in output.renders {
            results[key] = value
            if let box = boxes[key], box.value != value { box.value = value }
        }
        if let next = output.manifest, next != manifest {
            manifest = next
            let theme = ModTheme(next.theme)
            if theme != self.theme { self.theme = theme }
        }
        if output.milliseconds > 0 { engineMilliseconds = output.milliseconds }
        for log in output.logs {
            logs.append(log)
            if log.level == .error, errors[log.mod] != log.text { errors[log.mod] = log.text }
        }
        if logs.count > 200 { logs.removeFirst(logs.count - 200) }
        #if os(macOS)
        for (name, data) in output.stores { folder?.save(data, of: name) }
        #endif
        for operation in output.operations { perform(operation) }
        if output.manifest != nil || !output.logs.isEmpty { writeStatus() }
    }

    private func perform(_ operation: ModOperation) {
        switch operation.op {
        case "timer.start":
            guard let id = operation.args.text("id"), let seconds = operation.args.number("seconds") else { return }
            let repeats = operation.args.flag("repeat") == true
            timers[id]?.cancel()
            timers[id] = Task { [weak self] in
                repeat {
                    try? await Task.sleep(for: .seconds(Double(seconds)))
                    guard !Task.isCancelled, let self else { return }
                    self.pending.actions.append(.timer(id))
                    self.needsRun()
                } while repeats
            }
        case "timer.stop":
            if let id = operation.args.text("id") { timers.removeValue(forKey: id)?.cancel() }
        default:
            model?.perform(operation)
        }
    }

    // MARK: 状態を渡す

    private func startObserving() {
        guard refresh == nil else { return }
        refresh = Task { [weak self] in
            // 利用枠と、時刻で変わる値（期日までの日数など）は、変化の知らせでなく 30 秒ごとに見直す
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                self?.scheduleSnapshot()
            }
        }
    }

    /// 今の状態を写してエンジンに渡し、次の変化を待つ
    private func snapshot() {
        guard let model, isActive else { return }
        observing = true
        let start = ContinuousClock.now
        var value = withObservationTracking {
            model.modSnapshot()
        } onChange: { [weak self] in
            Task { @MainActor in self?.scheduleSnapshot() }
        }
        value.usage = model.modUsage()
        let elapsed = start.duration(to: .now)
        snapshotMilliseconds = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        pending.snapshot = value
        dirty = true
        pump()
    }

    /// 続けて届く変化を 0.3 秒ごとにまとめる
    private func scheduleSnapshot() {
        guard observing, isActive else { return }
        observing = false
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.snapshot()
        }
    }

    // MARK: 記録

    private struct Status: Encodable {
        struct Entry: Encodable {
            var name: String
            var enabled: Bool
            var running: Bool
            var hooks: Int
            var error: String?
        }

        var api: Int
        var app: String
        var paused: Bool
        var mods: [Entry]
        var panes: [String]
        var commands: [String]
        var logs: [ModLog]
    }

    private func writeStatus() {
        #if os(macOS)
        guard let folder else { return }
        folder.writeStatus(status())
        #endif
    }

    #if os(macOS)
    private func status() -> Status {
        let running = Dictionary(uniqueKeysWithValues: manifest.mods.map { ($0.name, $0) })
        return Status(
            api: ModFolder.api, app: BuildVersion.release ?? "local", paused: isPaused,
            mods: installed.map { info in
                let entry = running[info.name]
                return Status.Entry(name: info.name, enabled: isEnabled(info), running: entry?.alive == true, hooks: entry?.hooks ?? 0, error: errors[info.name])
            },
            panes: manifest.panes.map(\.id), commands: manifest.commands.map(\.id), logs: Array(logs.suffix(50)))
    }
    #endif

    /// debug の `/mods`
    var debugDescription: [String: Any] {
        [
            "active": isActive, "paused": isPaused, "components": manifest.components, "panes": manifest.panes.map(\.id), "commands": manifest.commands.map(\.id),
            "mods": manifest.mods.map { ["name": $0.name, "alive": $0.alive, "errors": $0.errors, "hooks": $0.hooks] as [String: Any] },
            "errors": errors, "logs": logs.map { "\($0.mod) \($0.level.rawValue): \($0.text)" }, "rendered": results.keys.sorted(),
            "mounted": mounted.keys.map(\.key).sorted(), "snapshotMS": snapshotMilliseconds, "engineMS": engineMilliseconds,
        ]
    }

    /// 描いた結果の中身（debug の `/mods/node`）
    func debugNode(_ key: String) -> ModRender? { results[key] }
}
