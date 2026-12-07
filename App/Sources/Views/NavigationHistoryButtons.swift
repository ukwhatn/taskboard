import SwiftUI
import TaskboardKit

/// ツールバーの左上の［戻る］［進む］（Mac・iPad）。押せないときは薄くする
struct NavigationHistoryButtons: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.goBack(from: .history) } label: { Label("戻る", systemImage: "chevron.left") }
            .disabled(!model.history.canGoBack)
            .help("戻る（⌃⌘←）")
            .background { NavigationHistoryRecorder() }
        Button { model.goForward(from: .history) } label: { Label("進む", systemImage: "chevron.right") }
            .disabled(!model.history.canGoForward)
            .help("進む（⌃⌘→）")
    }
}

/// 画面の場所の変化を履歴に渡す。会話の表を読まない値で変化を見る（読むと、会話が届くたびにこの view を描き直す）
private struct NavigationHistoryRecorder: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear
            .onChange(of: NavigationPlace(sidebar: model.sidebar, task: model.selectedTask, doc: model.openDoc, conversation: model.shownConversation), initial: true) { _, _ in
                model.placeChanged()
            }
    }
}
