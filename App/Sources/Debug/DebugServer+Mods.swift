#if DEBUG
import Foundation
import TaskboardKit

/// 拡張機能（mod）の確かめ方
extension DebugServer {
    func respondMods(to request: HTTPRequest, model: AppModel) async -> HTTPResponse? {
        switch (request.method, request.path) {
        case ("GET", "/mods"):
            return .json(200, model.mods.debugDescription)
        case ("POST", "/mods/node"):
            // {"key": …}。描いた結果の木（鍵は GET /mods の rendered）
            guard let render = model.mods.debugNode(request.jsonBody?["key"] as? String ?? "") else { return .json(404, ["error": "描いていない"]) }
            return .json(200, ["values": render.values.map { $0.mapValues(\.plain) } as Any, "node": render.node.map(Self.describe) as Any])
        case ("POST", "/mods/enable"):
            // {"name", "enabled"?}。設定の切り替えで［オンにする］まで押したのと同じ
            #if os(macOS)
            let body = request.jsonBody ?? [:]
            guard let info = model.mods.installed.first(where: { $0.name == body["name"] as? String }) else { return .json(404, ["error": "その拡張機能は無い"]) }
            model.mods.setEnabled(info, body["enabled"] as? Bool ?? true)
            #endif
            return .json(200, ["ok": true])
        case ("POST", "/mods/resume"):
            #if os(macOS)
            model.mods.resume()
            #endif
            return .json(200, ["ok": true])
        case ("POST", "/mods/command"):
            // {"id": "mod/command", "number"?}。メニュー・⌘K と同じ関数を呼ぶ
            let body = request.jsonBody ?? [:]
            guard let command = model.mods.manifest.commands.first(where: { $0.id == body["id"] as? String }) else { return .json(404, ["error": "その操作は無い"]) }
            model.mods.run(command, task: taskFor(body, model)?.id)
            return .json(200, ["ran": command.id])
        case ("POST", "/mods/press"):
            // {"handler": …, "value"?: 文字列か真偽}。描いた部品を押す・入れるのと同じ関数を呼ぶ（SwiftUI の部品は /click で押せない）
            let body = request.jsonBody ?? [:]
            guard let handler = body["handler"] as? String else { return .json(400, ["error": "handler が無い"]) }
            let value: ModArgument = (body["value"] as? String).map(ModArgument.text) ?? (body["value"] as? Bool).map(ModArgument.bool) ?? .none
            model.mods.invoke(handler, value)
            return .json(200, ["pressed": handler])
        case ("POST", "/mods/open"):
            // {"id": "mod/pane", "as"?}
            let body = request.jsonBody ?? [:]
            guard let pane = model.mods.manifest.panes.first(where: { $0.id == body["id"] as? String }) else { return .json(404, ["error": "その画面は無い"]) }
            model.openPane(pane, as: body["as"] as? String ?? "auto")
            return .json(200, ["opened": pane.id])
        default:
            return nil
        }
    }

    private static func describe(_ node: ModNode) -> [String: Any] {
        ["type": node.type, "props": node.props.mapValues { value in if case .handler(let id) = value { ["handler": id] } else { value.plain } }, "children": node.children.map(describe)]
    }
}
#endif
