#if os(macOS)
import SwiftUI

/// 設定の［拡張機能］。フォルダに置いた mod を並べ、人がここで有効にしたものだけを動かす
struct ModSettings: View {
    @Environment(AppModel.self) private var model
    @State private var enabling: ModInfo?
    @State private var samples: [ModInfo] = []
    @State private var failure: String?

    var body: some View {
        let mods = model.mods
        Form {
            if mods.isPaused {
                Section {
                    LabeledContent {
                        Button("再開") { mods.resume() }
                    } label: {
                        Text("前回の起動が完了しなかったため、拡張機能を停止しています。")
                    }
                }
            }
            Section {
                if mods.installed.isEmpty {
                    Text("拡張機能はありません").foregroundStyle(.secondary)
                }
                ForEach(mods.installed) { info in row(info) }
            } header: {
                Text("拡張機能")
            } footer: {
                Text("画面の表示を変えたり、操作や画面を追加したりできます。Claude Codeの会話で「Taskboardの拡張機能を作って」と頼むと、フォルダに追加されます。追加した拡張機能は、ここで有効にするまで動きません。")
            }
            ForEach(mods.installed.filter { !$0.settings.isEmpty && mods.isEnabled($0) }) { info in
                Section(info.title) {
                    ForEach(info.settings) { ModOptionField(setting: $0, info: info) }
                }
            }
            if !samples.isEmpty {
                Section {
                    ForEach(samples) { info in
                        LabeledContent {
                            Button("追加") { add(info) }.debugFrame("mod-sample:\(info.name)")
                        } label: {
                            Text(verbatim: info.title)
                            Text(verbatim: info.summary)
                        }
                    }
                } header: {
                    Text("サンプル")
                } footer: {
                    if let failure { Text(verbatim: failure).foregroundStyle(.red) }
                }
            }
            Section {
                LabeledContent("フォルダ") {
                    HStack(spacing: Space.row) {
                        Button("Finderで表示") { if let url = mods.folder?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                        Button("再読み込み") { mods.reload() }
                    }
                }
                .disabled(mods.folder == nil)
            }
        }
        .formStyle(.grouped)
        .settingsContentWidth()
        .onChange(of: mods.installed.map(\.name), initial: true) { samples = mods.folder?.samples(besides: mods.installed) ?? [] }
        .confirmationDialog(
            "拡張機能の有効化", isPresented: Binding(get: { enabling != nil }, set: { if !$0 { enabling = nil } }), presenting: enabling
        ) { info in
            Button("有効にする") { mods.setEnabled(info, true) }
            Button("キャンセル", role: .cancel) {}
        } message: { info in
            Text("「\(info.title)」を有効にしますか？　タスクのタイトル・メモ・リンクと、会話の状態・最後の応答の冒頭を読み取り、タスクと作業項目を追加・変更できるようになります。会話への送信、権限の確認への回答、削除、ファイルの読み書き、外部との通信はできません。有効にした後にファイルが変わると、変わった内容がそのまま動きます。")
        }
    }

    private func add(_ sample: ModInfo) {
        do {
            try model.mods.folder?.addSample(sample.name)
            failure = nil
            model.mods.reload()
        } catch {
            failure = String(localized: "追加できませんでした（\(error.localizedDescription)）")
        }
    }

    private func row(_ info: ModInfo) -> some View {
        let mods = model.mods
        return Toggle(isOn: Binding(get: { mods.isEnabled(info) }, set: { if $0 { enabling = info } else { mods.setEnabled(info, false) } })) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Space.inline) {
                    Text(verbatim: info.title)
                    if !info.version.isEmpty { Text(verbatim: info.version).font(.caption).foregroundStyle(.secondary) }
                }
                if !info.summary.isEmpty { Text(verbatim: info.summary).textRole(.secondary) }
                if let error = mods.errors[info.name] {
                    Label { Text(verbatim: error).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                        .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .debugFrame("mod-row:\(info.name)")
    }
}

/// mod.json の `settings` の 1 つ
private struct ModOptionField: View {
    @Environment(AppModel.self) private var model
    let setting: ModSetting
    let info: ModInfo
    @State private var text = ""

    var body: some View {
        let mods = model.mods
        let value = mods.option(setting, of: info)
        switch setting.kind {
        case .boolean:
            Toggle(setting.title, isOn: Binding(get: { value == .bool(true) }, set: { mods.setOption(.bool($0), for: setting, of: info) }))
        case .choice:
            Picker(setting.title, selection: Binding(get: { plain(value) }, set: { mods.setOption(.string($0), for: setting, of: info) })) {
                ForEach(setting.choices) { Text(verbatim: $0.label).tag($0.value) }
            }
        case .string, .number:
            LabeledContent(setting.title) {
                TextField("", text: $text)
                    .labelsHidden()
                    .onSubmit(save)
                    .onDisappear(perform: save)
                    .onAppear { text = plain(value) }
                    .accessibilityLabel(setting.title)
            }
        }
    }

    private func plain(_ value: ModValue) -> String { ["value": value].text("value") ?? "" }

    private func save() {
        switch setting.kind {
        case .number: if let number = Double(text) { model.mods.setOption(.number(number), for: setting, of: info) }
        default: model.mods.setOption(.string(text), for: setting, of: info)
        }
    }
}
#endif
