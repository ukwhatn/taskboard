#if DEBUG && os(macOS)
import AppKit
import Foundation
import TaskboardKit

extension DebugServer {
    /// 部品と窓の位置。プロセスの中から読むので、アクセシビリティの許可が無いプロセス（taskboard の会話）から回す確認の手順でも位置を取れる
    func respondElements(to request: HTTPRequest, model: AppModel) async -> HTTPResponse? {
        switch (request.method, request.path) {
        case ("GET", "/elements"):
            // ?kind=marker&id=task:&label=…。見えている窓の、目印（`View.debugFrame`。kind が marker、id が目印の名前）と AppKit のボタン（kind が button。
            // SwiftUI が AppKit で描くボタンは名前が空）を、窓の題・名前・値（ボタンの state）と、画面の座標（左上が原点。/click と同じ）の枠で返す。
            // kind と label は完全一致、id は先頭一致。省いた条件は見ない。SwiftUI が描く部品は読み上げの木をプロセスの中から読めない（外の AX クライアントが繋いだときだけ作る）ので、位置の要る部品には目印を付ける
            let kind = request.query["kind"], id = request.query["id"], label = request.query["label"]
            let found = Self.elements().filter { element in
                (kind == nil || element.kind == kind) && (id == nil || element.identifier.hasPrefix(id!)) && (label == nil || element.label == label)
            }
            return .json(200, ["elements": found.map(\.json)])
        case ("GET", "/windows"):
            // 見えている窓の題・番号（/elements と /fields の windowNumber）・枠・中身の枠（題の帯とツールバーを除く contentLayoutRect）・載っている画面の使える枠。どれも画面の座標（左上が原点）。
            // autosave は枠を残す名前（UserDefaults.standard の「NSWindow Frame <名前>」。fixtures と debug の口では空）
            let top = Self.screenTop
            let windows = NSApp.windows.filter(\.isVisible).map { window -> [String: Any] in
                [
                    "title": window.title, "number": window.windowNumber, "main": window.canBecomeMain, "key": window.isKeyWindow, "zoomed": window.isZoomed,
                    "autosave": window.frameAutosaveName, "restorable": window.isRestorable,
                    "frame": Self.topLeft(window.frame, top: top),
                    "contentLayout": Self.topLeft(window.convertToScreen(window.contentLayoutRect), top: top),
                    "screenVisible": window.screen.map { Self.topLeft($0.visibleFrame, top: top) } as Any,
                    "minSize": [window.minSize.width, window.minSize.height], "contentMinSize": [window.contentMinSize.width, window.contentMinSize.height],
                ]
            }
            return .json(200, ["windows": windows])
        default:
            return nil
        }
    }

    struct DebugElement {
        let window: String
        let windowNumber: Int
        /// marker（`View.debugFrame` の目印）か button（AppKit のボタン）
        let kind: String
        let identifier: String
        let label: String
        /// ボタンの state（0・1）。目印は空
        let value: String
        /// 画面の座標（左上が原点）
        let frame: CGRect

        var json: [String: Any] {
            ["window": window, "windowNumber": windowNumber, "kind": kind, "id": identifier, "label": label, "value": value, "x": Int(frame.minX), "y": Int(frame.minY), "w": Int(frame.width), "h": Int(frame.height)]
        }
    }

    static var screenTop: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    static func topLeft(_ rect: CGRect, top: CGFloat) -> [String: Int] {
        ["x": Int(rect.minX), "y": Int(top - rect.maxY), "w": Int(rect.width), "h": Int(rect.height)]
    }

    /// 見えている窓の目印と AppKit のボタンを、窓ごとに NSView の階層の深さ優先で集める（題の帯の閉じる・しまうのボタンも入る）
    static func elements() -> [DebugElement] {
        let top = screenTop
        var found: [DebugElement] = []
        func visit(_ view: NSView, window: NSWindow) {
            if !view.isHiddenOrHasHiddenAncestor, view is DebugFrameView || view is NSButton {
                let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
                let button = view as? NSButton
                found.append(DebugElement(
                    window: window.title, windowNumber: window.windowNumber, kind: view is DebugFrameView ? "marker" : "button", identifier: (view as? DebugFrameView)?.key ?? view.accessibilityIdentifier(),
                    label: [view.accessibilityLabel(), button?.title].compactMap { $0 }.first { !$0.isEmpty } ?? "", value: button.map { "\($0.state.rawValue)" } ?? "",
                    frame: CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)))
            }
            for child in view.subviews { visit(child, window: window) }
        }
        for window in NSApp.windows where window.isVisible {
            if let root = window.contentView?.superview ?? window.contentView { visit(root, window: window) }
        }
        return found
    }
}
#endif
