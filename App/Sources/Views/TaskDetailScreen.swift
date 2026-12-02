import SwiftUI
import TaskboardKit

/// iPhone のタスクの画面（会話の無いタスク）。中身は会話の画面の右から引き出す欄と同じ（`TaskDetailBody`）。
/// 上のバーに［起動］と削除。Mac と iPad はパネル（`TaskPanel`）
struct TaskDetailScreen: View {
    @Environment(AppModel.self) private var model
    let key: TaskKey
    @State private var deleting: BoardTask?

    var body: some View {
        if let task = model.fleet.task(for: key) {
            TaskDetailBody(task: task) { model.phoneTaskItem = $0 }
                .navigationTitle("#\(task.number)")
                .navigationBarTitleDisplayModeInline()
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("起動", systemImage: "play.fill") { model.launchSheet = model.launchDraft(for: task) }
                            .disabled(!model.canWrite(key.machine))
                    }
                    if model.canWrite(task.machine) {
                        ToolbarItem(placement: .secondaryAction) {
                            TaskDeleteButton(task: task, target: $deleting)
                        }
                    }
                }
                .taskDeleteDialog($deleting)
        } else {
            EmptyState("このタスクはありません", symbol: "questionmark.square.dashed", message: "削除されたか、接続していないMacのタスクです。")
        }
    }
}

/// iPhone のタスクの詳細。題と待ち理由（会話が帯に置いた計器を含む）、会話が会話の頭に置いた部品、会話（委譲先を含む）、
/// 右の欄と同じ切り替え（文書・作業項目・状態・差分と、右の欄の部品）を縦に並べる。題とメモは押してその場で直し、リンクはチップの並びの＋で足す。
/// リンクを外すのは長押し。会話を押すと `openConversation`
struct TaskDetailBody: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageInset) private var inset
    let task: BoardTask
    let openConversation: (ConversationKey) -> Void
    @State private var editing: TaskEditSheet?

    var body: some View {
        let conversations = model.taskSessions(for: task).conversations
        let canEdit = model.canWrite(task.machine)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                TaskHeader(task: task, signals: model.cardSignals(for: task), showsNote: false, editable: canEdit)
                VStack(alignment: .leading, spacing: Space.section) {
                    // 会話が会話の頭に置いた部品（初めは折りたたむ）
                    PanelHead(task: task.id, divided: false)
                        .environment(\.pageInset, 0)
                    if !conversations.isEmpty || canEdit {
                        PageSection("会話") {
                            VStack(alignment: .leading, spacing: Space.row) {
                                ForEach(conversations) { conversation in
                                    Button {
                                        openConversation(conversation.key)
                                    } label: {
                                        ConversationLinkRow(conversation: conversation, current: conversation.key == model.phoneTaskItem)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu { ConversationMenuItems(conversation: conversation) }
                                }
                                if canEdit {
                                    Button("セッションを紐づける…", systemImage: "link") { editing = .sessions }
                                        .buttonStyle(.borderless)
                                        .hitTarget()
                                }
                            }
                        }
                    }
                    TaskSidePane(task: task, editable: canEdit, openConversation: openConversation)
                        .environment(\.pageInset, 0)
                }
                .padding(.horizontal, inset)
            }
        }
        .contentMargins(.vertical, Space.block, for: .scrollContent)
        .taskSessionSheets(task: task, launch: Binding(get: { model.launchSheet }, set: { model.launchSheet = $0 }), editing: $editing)
    }
}

/// iPhone の文書のシートの中身。開いている文書が変わると、シートを開いたまま差し替える
struct DocumentSheetContent: View {
    @Environment(AppModel.self) private var model
    let task: TaskKey
    /// 閉じる途中（`openDoc` が nil になった後）も最後の文書を描く
    @State private var last: DocKey?

    var body: some View {
        let key = model.openDoc(in: task) ?? last
        Group {
            if let key {
                DocumentScreen(key: key, inSheet: true).id(key)
            }
        }
        .onChange(of: model.openDoc(in: task), initial: true) { _, shown in
            if let shown { last = shown }
        }
    }
}

/// 会話の 1 行（iPhone のタスクの詳細、タスクなしの画面、紐づけのシート）。状態・題。`current` は今出している会話（右の矢印の代わりに印）
struct ConversationLinkRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.today) private var today
    let conversation: Conversation
    var current = false

    var body: some View {
        HStack(spacing: Space.row) {
            StatusGlyph(conversation: conversation)
            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.displayTitle).font(.body).lineLimit(1)
                HStack(spacing: Space.inline) {
                    Text(model.statusText(of: conversation, now: today)).textRole(.caption)
                    BackgroundTasksGlyph(conversation: conversation)
                }
            }
            Spacer(minLength: 0)
            if current {
                Text("表示中").textRole(.caption)
            } else {
                Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
        .frame(minHeight: HitTarget.size)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

extension View {
    /// iPhone と iPad のナビゲーションバーの題を小さく出す（Mac では何もしない）
    func navigationBarTitleDisplayModeInline() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}
