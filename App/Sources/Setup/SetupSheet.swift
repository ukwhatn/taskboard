#if os(macOS)
import SwiftUI

/// 初回の画面（docs/app/setup.md）。同梱の CLI で、このMacにTaskboard（daemon と agent host）・Claude Code のフックとコネクタを入れ、
/// 会話に使う Claude Code・Codex を確認する。フックは `~/.claude/settings.json` を書き換えるので、変更の内容を見せて承認を取る
struct SetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    let setup: AppSetup

    /// プラグインを入れる 2 行（marketplace は repo の `.claude-plugin/marketplace.json`。docs/development.md「プラグインのスキル」）
    static let pluginCommands = ["/plugin marketplace add ukwhatn/taskboard", "/plugin install taskboard@taskboard"]

    var body: some View {
        SheetScaffold(
            title: setup.mode == .install ? String(localized: "Taskboardのインストール") : String(localized: "Taskboardのアップデート"),
            error: setup.error, notice: notice, width: 600, onCancel: cancel
        ) {
            Section {
                ForEach(AppSetup.Step.allCases) { step in
                    SetupStepRow(step: step, state: setup.state(of: step))
                }
            } header: {
                Text(setup.mode == .install ? "このMacにインストールするもの" : "このMacでアップデートするもの")
            }
            if case .reviewingHooks(let preview, let customized) = setup.phase {
                Section {
                    if customized {
                        Label("手で変更したフックがあります。［フックを追加］を選ぶと、変更した部分は消えます。特定のフォルダを除外するために変更した場合は、［追加しない］を選び、［設定］>［セッション］で除外するフォルダを追加してください。その後にターミナルで「taskboard install-hooks」を実行すると、フックを更新できます。", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(verbatim: preview)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } header: {
                    Text("フックの変更内容")
                } footer: {
                    Text("Claude Codeの設定ファイル（~/.claude/settings.json）に、上のフックを追加します。変更する前のファイルはバックアップに残ります。")
                }
            }
            Section {
                ForEach(Self.pluginCommands, id: \.self) { command in
                    LabeledContent {
                        Button("コピー") { Pasteboard.copy(command) }
                    } label: {
                        Text(verbatim: command).textRole(.mono).textSelection(.enabled)
                    }
                }
            } header: {
                Text("スキル")
            } footer: {
                Text("Claude Codeでこの2つのコマンドを順に実行すると、Taskboardのスキルをインストールできます。")
            }
        } actions: {
            actions
        }
        .interactiveDismissDisabled(setup.phase != .ready && setup.phase != .finished && setup.phase != .failed)
    }

    @ViewBuilder
    private var actions: some View {
        switch setup.phase {
        case .ready:
            Button(setup.mode == .install ? "インストール" : "アップデート") { setup.start() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        case .running:
            ProgressView().controlSize(.small)
        case .reviewingHooks(_, let customized):
            // 手で変更したフックを、↩ だけで差し替えない。強調も［追加しない］に移す
            if customized {
                Button("フックを追加") { setup.decideHooks(true) }
                Button("追加しない") { setup.decideHooks(false) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("追加しない") { setup.decideHooks(false) }
                Button("フックを追加") { setup.decideHooks(true) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        case .failed:
            if let output = setup.failureOutput {
                Button("出力をコピー") { Pasteboard.copy(output) }
            }
            Button("もう一度実行") { setup.start() }
                .buttonStyle(.borderedProminent)
        case .finished:
            Button("閉じる") { dismiss() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
    }

    /// 動いている間と承認を待つ間は閉じさせない（承認は［追加しない］で断る）
    private var cancel: (() -> Void)? {
        switch setup.phase {
        case .ready, .failed: { setup.cancel(); dismiss() }
        case .running, .reviewingHooks, .finished: nil
        }
    }

    private var notice: String? {
        switch setup.phase {
        case .finished: setup.mode == .install ? String(localized: "インストールしました。") : String(localized: "アップデートしました。")
        default: nil
        }
    }
}

/// 入れるものの 1 行。左に何をするか、右に今の様子
private struct SetupStepRow: View {
    let step: AppSetup.Step
    let state: AppSetup.StepState

    var body: some View {
        LabeledContent {
            status
        } label: {
            VStack(alignment: .leading, spacing: Space.inline) {
                Text(title).textRole(.title)
                Text(detail).textRole(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        switch step {
        case .daemon: String(localized: "このMacのTaskboard")
        case .hooks: String(localized: "Claude Codeのフック")
        case .connector: String(localized: "Claude Codeのコネクタ")
        case .check: String(localized: "会話に使うバージョンの確認")
        }
    }

    private var detail: String {
        switch step {
        case .daemon: String(localized: "ログインのたびにバックグラウンドで起動し、会話とボードを保存します。")
        case .hooks: String(localized: "ターミナルで起動したClaude Codeのセッションを、ボードに表示します。")
        case .connector: String(localized: "セッションから、タスクと作業項目を操作できるようにします。")
        case .check: String(localized: "Claude Code・Codexで会話を起動できるかを、短い会話で確認します。")
        }
    }

    @ViewBuilder
    private var status: some View {
        switch state {
        case .waiting:
            EmptyView()
        case .running:
            ProgressView().controlSize(.small)
        case .done:
            Label("完了", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
        case .skipped(let reason):
            Text(reason).textRole(.caption).foregroundStyle(.secondary)
        case .failed(let event):
            Label(event, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textRole(.caption)
        }
    }
}
#endif
