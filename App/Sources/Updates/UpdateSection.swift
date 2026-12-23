import SwiftUI
import TaskboardKit

/// 設定の［接続先］の「アップデート」。公開の版で動いている接続先と、公開の版の Mac アプリを 1 行ずつ出す。どちらも無ければ何も出さない
struct UpdateSection: View {
    @Environment(AppModel.self) private var model
    @State private var error: UserFacingError?
    @State private var checking = false
    /// 押してから、接続先の様子が届くまで
    @State private var starting: Set<String> = []

    var body: some View {
        let machines = model.updatableMachines
        if !machines.isEmpty || showsApp {
            Section {
                if let error {
                    Banner(kind: .error, message: error.text) { self.error = nil }
                }
                #if os(macOS)
                if let app = AppUpdater.shared {
                    UpdateRow(name: String(localized: "このMacのアプリ"), installed: app.installed, available: app.available, status: app.status, starting: false) {
                        Task { await app.install() }
                    }
                }
                #endif
                ForEach(machines, id: \.fleetID) { entry in
                    UpdateRow(
                        name: entry.name, installed: entry.machine.daemonVersion, available: entry.machine.availableUpdate, status: entry.machine.update ?? UpdateStatus(),
                        starting: starting.contains(entry.fleetID)
                    ) { install(entry.fleetID) }
                }
                Button("アップデートを確認") { check() }.disabled(checking)
            } header: {
                Text("アップデート")
            } footer: {
                Text("新しいバージョンは1日1回確認します。接続先のアップデート中は接続が一度切れますが、会話は停止しません。")
            }
        }
    }

    private var showsApp: Bool {
        #if os(macOS)
        AppUpdater.shared != nil
        #else
        false
        #endif
    }

    private func install(_ fleetID: String) {
        error = nil
        starting.insert(fleetID)
        Task {
            defer { starting.remove(fleetID) }
            do {
                try await model.installUpdate(fleetID: fleetID)
            } catch {
                self.error = UserFacingError("アップデートを開始できませんでした", error: error)
            }
        }
    }

    private func check() {
        error = nil
        checking = true
        Task {
            defer { checking = false }
            do {
                try await model.checkForUpdates()
            } catch {
                self.error = UserFacingError("アップデートを確認できませんでした", error: error)
            }
        }
    }
}

/// 名前とバージョン、右に［アップデート］か進行中の印
struct UpdateRow: View {
    let name: String
    let installed: String
    let available: ReleaseVersion?
    let status: UpdateStatus
    let starting: Bool
    let install: () -> Void

    var body: some View {
        LabeledContent {
            if starting || status.phase != .idle {
                ProgressView().controlSize(.small)
            } else if available != nil {
                Button("アップデート", action: install)
                    .accessibilityLabel("\(name)をアップデート")
            }
        } label: {
            VStack(alignment: .leading, spacing: Space.inline) {
                Text(verbatim: name).textRole(.title)
                Text(detail).textRole(.secondary)
                if status.phase == .idle, let failure = status.failure {
                    Text(Self.text(failure)).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var detail: String {
        switch status.phase {
        case .preparing: return String(localized: "ダウンロードしています…")
        case .installing: return String(localized: "アップデートしています…")
        case .idle: break
        }
        if let available { return String(localized: "バージョン\(installed)（\(available.description)にアップデートできます）") }
        return status.checkedAt == nil ? String(localized: "バージョン\(installed)") : String(localized: "バージョン\(installed)（最新）")
    }

    static func text(_ failure: UpdateStatus.Failure) -> String {
        let event: LocalizedStringResource = "アップデートできませんでした"
        return switch failure {
        case .check:
            UserFacingError("アップデートを確認できませんでした", remedy: UserFacingError.checkNetwork).text
        case .download:
            UserFacingError(event, cause: String(localized: "新しいバージョンをダウンロードできませんでした"), remedy: UserFacingError.retry).text
        case .untrusted:
            UserFacingError(event, cause: String(localized: "ダウンロードしたファイルの署名を確認できませんでした"), remedy: UserFacingError.retry).text
        case .hostIncompatible:
            UserFacingError(event, cause: String(localized: "動いている会話が新しいバージョンに対応していません"), remedy: String(localized: "すべての会話を終了してから、もう一度お試しください")).text
        case .rolledBack:
            UserFacingError(event, cause: String(localized: "新しいバージョンが起動しなかったため、前のバージョンに戻しました"), remedy: String(localized: "次のバージョンをお待ちください")).text
        case .other:
            UserFacingError(event, remedy: UserFacingError.retry).text
        }
    }
}
