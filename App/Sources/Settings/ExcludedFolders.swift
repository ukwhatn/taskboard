import SwiftUI
import TaskboardKit

/// 設定の「セッション」の、マシンごとの除外するフォルダ。追加はシート、外すのは行のボタンで、変えたらすぐ送る
struct ExcludedFoldersSection: View {
    @Environment(AppModel.self) private var model
    let machine: MachineID
    /// 2 台以上のときの見出しに付けるマシンの名前
    let name: String?
    let settings: MachineSettings?
    @State private var pending = PendingValue<[String]>()
    @State private var adding = false

    var body: some View {
        // 設定ごと届かない daemon は、上の節が更新を案内する
        if let settings {
            Section {
                if let current = settings.excludedFolders {
                    let folders = Binding<[String]>.pending($pending, current: current) { value in
                        await model.saveSettings(on: machine, MachineSettingsUpdate(excludedFolders: value))
                    }
                    ForEach(folders.wrappedValue, id: \.self) { folder in
                        LabeledContent {
                            Button("除外を解除") { folders.wrappedValue.removeAll { $0 == folder } }
                        } label: {
                            Text(verbatim: folder).textRole(.mono).textSelection(.enabled)
                        }
                    }
                    Button("フォルダを追加…") { adding = true }
                        .sheet(isPresented: $adding) { ExcludedFolderSheet(machine: machine, current: folders.wrappedValue) }
                        .onChange(of: current) { _, _ in pending.settle() }
                } else {
                    Text("接続先のMacのTaskboardが古いため、設定できません。Taskboardを更新してください。")
                        .foregroundStyle(.secondary)
                }
            } header: {
                if let name { Text("除外するフォルダ（\(name)）") } else { Text("除外するフォルダ") }
            } footer: {
                Text("このフォルダとその中で、ターミナルから起動したClaude Codeのセッションを、タスクに紐づけず、PRからのタスクの追加もしません。利用状況にはタイトルとフォルダを表示しません。Taskboardから起動したセッションは対象外です。")
            }
        }
    }
}

private struct ExcludedFolderSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let machine: MachineID
    let current: [String]
    @State private var path = ""
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        SheetScaffold(title: String(localized: "除外するフォルダの追加"), error: error, onCancel: { dismiss() }) {
            WorkdirField(machine: machine, path: $path, label: String(localized: "フォルダ"))
        } actions: {
            Button("追加") { add() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(saving || path.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func add() {
        saving = true
        error = nil
        Task {
            do {
                try await model.updateExcludedFolders(current + [path], on: machine)
                dismiss()
            } catch {
                self.error = UserFacingError("フォルダを追加できませんでした", error: error)?.text
            }
            saving = false
        }
    }
}
