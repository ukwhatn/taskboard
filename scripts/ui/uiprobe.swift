// 実ウィンドウの確認の道具（docs/ui-system.md「確かめ方」）。scripts/ui/*.sh が swiftc でビルドして使う。
// 窓の一覧（CGWindowList）を読むだけで、アクセシビリティの許可は要らない。カードやボタンの位置はアプリの debug の口（/board/card-frames・/elements）から取る。
//
//   uiprobe window <pid> [題]        窓の番号と位置（screencapture -l に渡す番号、画面座標の x y w h）。題を渡すと、題がそれで始まる窓
import CoreGraphics
import Foundation

let args = CommandLine.arguments
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func window(pid: Int32, title: String? = nil) -> (id: Int, frame: CGRect)? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
        if let title, (w[kCGWindowName as String] as? String)?.hasPrefix(title) != true { continue }
        guard let id = w[kCGWindowNumber as String] as? Int, let bounds = w[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds)
        else { continue }
        return (id, frame)
    }
    return nil
}

switch args.count > 1 ? args[1] : "" {
case "window":
    guard args.count > 2, let pid = Int32(args[2]), let w = window(pid: pid, title: args.count > 3 ? args[3] : nil) else { fail("ウィンドウが見つからない") }
    print(w.id, Int(w.frame.minX), Int(w.frame.minY), Int(w.frame.width), Int(w.frame.height))
default:
    fail("使い方: uiprobe window <pid> [題]")
}
