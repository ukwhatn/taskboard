#if DEBUG
import Foundation
import Network
import SwiftUI
import TaskboardKit

extension DebugServer {
    /// 会話の表示の操作と利用枠
    func respondChat(to request: HTTPRequest, model: AppModel) async -> HTTPResponse? {
        switch (request.method, request.path) {
        case ("POST", "/session/actions"):
            // 表示のメニューの［検索…］［拡大］［縮小］［実際のサイズ］と同じ経路。今の画面が受け口を置いていなければ 409
            guard let actions = model.sessionActions else { return .json(409, ["error": "検索と拡大縮小を受ける画面を開いていない"]) }
            switch request.jsonBody?["action"] as? String {
            case "find": actions.find()
            case "zoomIn": actions.zoomIn()
            case "zoomOut": actions.zoomOut()
            case "zoomReset": actions.zoomReset()
            default: return .json(400, ["error": "action は find / zoomIn / zoomOut / zoomReset"])
            }
            return .json(200, ["ok": true, "chatFontSize": SessionTextSize.current(AppPreferences.chatFontSizeKey, default: SessionTextSize.chatDefault)])
        #if os(macOS)
        case ("GET", "/chat/menu"):
            // 選んでいる会話の一覧の、右クリックで出すメニューの項目（ChatListView.menu(adding:) と同じ組み立て。メニューは開かず、項目も実行しない）
            let lists = NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap { Self.all(ChatListView.self, in: $0) }
            guard let list = lists.first(where: \.hasSelection) else { return .json(404, ["error": "選んでいる会話の一覧が無い", "lists": lists.count]) }
            let items = list.menu(adding: nil)?.items.filter { !$0.isSeparatorItem } ?? []
            return .json(200, ["items": items.map { ["title": $0.title, "enabled": $0.isEnabled] }])
        case ("GET", "/chat/links"):
            // 会話の一覧に置いている文のリンク。text は描いている字、x・y・width・height は頭の枠（/click と同じ画面の座標、左上が原点）
            let lists = NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap { Self.all(ChatListView.self, in: $0) }
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            let links = lists.flatMap { Self.all(ChatTextView.self, in: $0) }.flatMap { view -> [[String: Any]] in
                guard let window = view.window else { return [] }
                return view.linkTargets.map { link in
                    let rect = window.convertToScreen(view.convert(link.rect, to: nil))
                    return ["text": link.text, "url": link.url.absoluteString, "x": rect.minX, "y": top - rect.maxY, "width": rect.width, "height": rect.height]
                }
            }
            return .json(200, ["links": links])
        case ("POST", "/chat/press"):
            // {"x": 100, "y": 200}。/click と同じ座標の会話の文に、押して離すのを直に渡す（リンクを押す確かめ）。
            // 後ろの窓は /click の押下を文に渡さず、/drag の離すも文に届かないため
            guard let x = request.jsonBody?["x"] as? Double, let y = request.jsonBody?["y"] as? Double else { return .json(400, ["error": "x と y が要る"]) }
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            let point = NSPoint(x: x, y: top - y)
            guard let window = DebugServer.window(at: point) else { return .json(404, ["error": "その位置に窓が無い"]) }
            let location = window.convertPoint(fromScreen: point)
            guard let text = (window.contentView?.superview?.hitTest(location) ?? window.contentView?.hitTest(location)) as? ChatTextView else {
                return .json(404, ["error": "その位置に会話の文が無い"])
            }
            let events = [NSEvent.EventType.leftMouseDown, .leftMouseUp].compactMap { type in
                NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            guard events.count == 2 else { return .json(500, ["error": "押下を作れない"]) }
            text.mouseDown(with: events[0])
            text.mouseUp(with: events[1])
            return .json(200, ["ok": true])
        #endif
        case ("GET", "/usage"):
            // マシンごとの表の行（バーと表が出すもの）
            let rows: [[String: Any]] = model.fleet.machines.sorted { $0.key < $1.key }.map { id, state in
                let usage = model.fleet.usage(fleetID: id) ?? UsageSnapshot()
                return [
                    "machine": state.machine?.name ?? id,
                    "forecast": UsageText.forecast(usage) as Any,
                    "rows": UsageText.rows(usage, now: Date()).map {
                        ["group": $0.group, "label": $0.label, "now": $0.now, "projected": $0.projected as Any, "reset": $0.reset]
                    },
                ]
            }
            return .json(200, ["machines": rows])
        default:
            return nil
        }
    }
}
#endif
