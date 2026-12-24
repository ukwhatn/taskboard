#if os(macOS)
import CryptoKit
import Foundation
import Observation
import TaskboardKit

/// 公開の版のアプリに同梱した CLI（`Contents/Helpers/taskboard` と、`Contents/Resources/cli/` の resource の bundle）で、
/// このMacに daemon・agent host・フック・MCP を入れる初回の画面の中身（docs/app/setup.md）。
/// 同梱するのは `.github/workflows/release.yml` だけで、`scripts/build-mac.sh` のビルドには無いので、その版では何も出さない。
/// 同梱の CLI はその場では動かさない（resource の bundle を実行ファイルの隣でしか探さず、起動の直後に落ちる）。
/// support ディレクトリの bin/ に写してから、写した方を動かす（`scripts/install-cli.sh` と同じ置き方）
@MainActor @Observable
final class AppSetup: Identifiable {
    enum Mode: Equatable {
        /// daemon が入っていない（token が無い）
        case install
        /// 入っている CLI が同梱のものと違う（新しい版のアプリを入れた）
        case update
    }

    enum Step: CaseIterable, Identifiable {
        case daemon, hooks, connector, check
        var id: Self { self }
    }

    enum StepState: Equatable {
        case waiting, running, done
        case skipped(String)
        case failed(String)
    }

    enum Phase: Equatable {
        case ready, running, finished, failed
        /// フックの変更の承認を待っている（`install-hooks --dry-run` の出力）
        /// `customized` は、手で変更したフックを差し替える（変更した部分が消える）
        case reviewingHooks(String, customized: Bool)
    }

    let id = UUID()
    let mode: Mode
    let paths: CLIPlacement
    private(set) var phase: Phase = .ready
    private(set) var states: [Step: StepState] = [:]
    private(set) var error: String?
    /// 失敗した段の CLI の出力。画面には出さず、［出力をコピー］で写す（docs/ui-copy.md「エラー」）
    private(set) var failureOutput: String?
    /// 終わったら呼ぶ（入れたときは同じ Mac の daemon に繋ぐ）
    var onFinished: ((Mode) -> Void)?
    private var hooksDecision: CheckedContinuation<Bool, Never>?
    private var notified = false
    /// 確かめ方の見本（`preview`）。CLI を動かさない
    private var previewOnly = false

    init(mode: Mode, paths: CLIPlacement) {
        self.mode = mode
        self.paths = paths
    }

    func state(of step: Step) -> StepState { states[step] ?? .waiting }

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    func start() {
        guard !previewOnly, phase == .ready || phase == .failed else { return }
        phase = .running
        error = nil
        failureOutput = nil
        states = [:]
        Task { await runSteps() }
    }

    #if DEBUG
    /// 確かめ方（scripts/ui/check-setup.sh）が撮る形。CLI を動かさずに、段の様子だけを置く
    static func preview(_ name: String) -> AppSetup {
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let setup = AppSetup(
            mode: name == "update" ? .update : .install,
            paths: CLIPlacement(helper: scratch, bundles: scratch, support: scratch, localBin: scratch))
        setup.previewOnly = true
        switch name {
        case "review", "review-customized":
            setup.states = [.daemon: .done, .hooks: .running]
            setup.phase = .reviewingHooks(
                [
                    #"SessionStart: `if [ -x "$HOME/.local/bin/taskboard" ]; then "$HOME/.local/bin/taskboard" hook session; else exit 0; fi` を足す（timeout 10）"#,
                    #"Stop: `if [ -x "$HOME/.local/bin/taskboard" ]; then "$HOME/.local/bin/taskboard" hook stop; else exit 0; fi` を足す（timeout 3900, asyncRewake）"#,
                ].joined(separator: "\n"), customized: name == "review-customized")
        case "failed":
            setup.states = [.daemon: .done, .hooks: .done]
            setup.fail(.connector, String(localized: "コネクタを追加できませんでした"), output: "claude mcp add が 1 で終わった")
        case "finished":
            setup.states = [.daemon: .done, .hooks: .done, .connector: .done, .check: .skipped(String(localized: "Claude Code・Codexがインストールされていません"))]
            setup.phase = .finished
        default:
            break
        }
        return setup
    }
    #endif

    /// フックの変更を承認したか（承認しなければ、その段を飛ばして続ける）
    func decideHooks(_ approved: Bool) {
        hooksDecision?.resume(returning: approved)
        hooksDecision = nil
    }

    /// シートを閉じる前に呼ぶ。承認を待っている段があれば、承認しなかったものとして終わらせる
    func cancel() { decideHooks(false) }

    private func runSteps() async {
        let paths = paths
        let cli = paths.installed

        states[.daemon] = .running
        do {
            try await Task.detached { try paths.install() }.value
        } catch {
            return fail(.daemon, String(localized: "ファイルをコピーできませんでした"), output: String(describing: error))
        }
        let launchd = await Self.run(cli, ["install-launchd"])
        guard launchd.status == 0 else {
            return fail(.daemon, String(localized: "このMacのTaskboardを起動できませんでした"), output: launchd.output)
        }
        states[.daemon] = .done

        states[.hooks] = .running
        let preview = await Self.run(cli, ["install-hooks", "--dry-run", "--exit-code"])
        switch preview.status {
        case 0:
            states[.hooks] = .skipped(String(localized: "追加済みです"))
        case 1, 2:
            phase = .reviewingHooks(preview.output.trimmingCharacters(in: .whitespacesAndNewlines), customized: preview.status == 2)
            let approved = await withCheckedContinuation { hooksDecision = $0 }
            phase = .running
            if approved {
                let applied = await Self.run(cli, ["install-hooks"])
                guard applied.status == 0 else {
                    return fail(.hooks, String(localized: "フックを追加できませんでした"), output: applied.output)
                }
                states[.hooks] = .done
            } else {
                states[.hooks] = .skipped(String(localized: "追加しませんでした"))
            }
        default:
            return fail(.hooks, String(localized: "Claude Codeの設定ファイルを読み込めませんでした"), output: preview.output)
        }

        states[.connector] = .running
        let connector = await Self.run(cli, ["install-mcp"])
        switch connector.status {
        case 0: states[.connector] = .done
        case Self.noClaudeStatus: states[.connector] = .skipped(String(localized: "Claude Codeがインストールされていません"))
        default: return fail(.connector, String(localized: "コネクタを追加できませんでした"), output: connector.output)
        }

        // 会話に使う版の確認は、~/.local/bin の CLI だけを見る（`conversation check` の既定。daemon も 1 時間ごとに確認する）
        states[.check] = .running
        var passed = 0
        var failure: String?
        for engine in ["claude", "codex"] where FileManager.default.isExecutableFile(atPath: paths.localBin.appending(path: engine).path) {
            let checked = await Self.run(cli, ["conversation", "check", "--engine", engine])
            if checked.status == 0 { passed += 1 } else { failure = checked.output }
        }
        if let failure {
            return fail(.check, String(localized: "会話に使うバージョンを確認できませんでした"), output: failure)
        }
        states[.check] = passed == 0 ? .skipped(String(localized: "Claude Code・Codexがインストールされていません")) : .done
        phase = .finished
        notifyFinished()
    }

    /// daemon が動き出したことを 1 回だけ伝える（失敗の後にもう一度実行しても、繋ぎ直さない）
    private func notifyFinished() {
        guard !notified else { return }
        notified = true
        onFinished?(mode)
    }

    private func fail(_ step: Step, _ event: String, output: String) {
        states[step] = .failed(event)
        failureOutput = output
        phase = .failed
        error = UserFacingError(
            mode == .install ? "インストールできませんでした" : "アップデートできませんでした", cause: event,
            remedy: String(localized: "［出力をコピー］で内容を確認してから、もう一度お試しください")
        ).text
        // daemon の段より後で止まっても、daemon は動いているので繋ぐ
        if step != .daemon { notifyFinished() }
    }
}

extension CLIPlacement {
    /// このアプリに CLI が同梱されていなければ nil
    static func current() -> CLIPlacement? {
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false) else { return nil }
        let placement = CLIPlacement(app: Bundle.main.bundleURL, support: support.appending(path: "taskboard", directoryHint: .isDirectory))
        return FileManager.default.isExecutableFile(atPath: placement.helper.path) ? placement : nil
    }
}

extension AppSetup {
    /// `install-mcp` が「claude が無い」で返す終了コード（`InstallMCP.noClaudeStatus`）
    nonisolated static let noClaudeStatus: Int32 = 3

    /// 入れるか・入れ替えるかを決める。同梱が無い・入れたものと同じなら nil。実行ファイルを読むので主スレッドで呼ばない。
    /// daemon は自分で更新できるので（［設定］>［接続先］）、入っている方が新しければ、同梱の古い版には戻さない
    nonisolated static func neededMode(_ paths: CLIPlacement) -> Mode? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.token.path), fm.fileExists(atPath: paths.installed.path) else { return .install }
        if sameContents(paths.helper, paths.installed) { return nil }
        let installed = ToolProcess.run(paths.installed, ["--version"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        if let bundled = BuildVersion.release.flatMap(ReleaseVersion.init), let installed = ReleaseVersion(installed), installed > bundled { return nil }
        return .update
    }

    nonisolated static func sameContents(_ a: URL, _ b: URL) -> Bool {
        guard let left = try? Data(contentsOf: a, options: .mappedIfSafe), let right = try? Data(contentsOf: b, options: .mappedIfSafe),
            left.count == right.count
        else { return false }
        return SHA256.hash(data: left) == SHA256.hash(data: right)
    }

    /// CLI を動かして終了コードと出力（stdout と stderr）を返す。主スレッドを塞がない
    nonisolated static func run(_ executable: URL, _ arguments: [String]) async -> (status: Int32, output: String) {
        await Task.detached { ToolProcess.run(executable, arguments) }.value
    }
}
#endif
