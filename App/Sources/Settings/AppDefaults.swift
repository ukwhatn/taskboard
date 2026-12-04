import Foundation
#if os(macOS)
import AppKit
import ObjectiveC
#endif

/// この端末の設定（UserDefaults）の保存先。`UserDefaults.standard` を直接使わず、ここを通す。
///
/// fixtures か debug の口（`--debug-port`）で起動したアプリ（`scripts/ui` の確かめ方）と snapshot test は、ユーザーのアプリと同じ bundle ID の保存先を共有する。
/// 分けないと、確かめるたびにユーザーのアプリの開き方やパネルの幅が書き換わり、並べて動かした確かめ方どうしも互いの値を上書きする
/// （開き方を変えた直後の snapshot test が、前の回と違う開き方で描いて失敗した）。そこで fixtures と debug の口のときは、別の領域を起動のたびに空から使う
enum AppDefaults {
    nonisolated(unsafe) private(set) static var store: UserDefaults = .standard

    /// fixtures・debug の口・test host で、ユーザーの設定と別の保存先を使っているか
    static var isScratch: Bool { store !== UserDefaults.standard }

    /// 保存先を空の別の領域にする。同時に動くものどうしは `name` を分ける（debug の口のポートなど）
    /// `seed` は初めに入れる値（`defaults export` で写したユーザーの設定など。ユーザーのアプリと同じ開き方で確かめる）
    static func useScratch(_ name: String, seed: [String: Any]? = nil) {
        let suite = "uk.whatn.taskboard.scratch.\(name)"
        guard let defaults = UserDefaults(suiteName: suite) else { return }
        defaults.removePersistentDomain(forName: suite)
        if let seed { defaults.setPersistentDomain(seed, forName: suite) }
        store = defaults
        #if os(macOS)
        _ = isolateWindowFrames
        #endif
    }

    #if os(macOS)
    /// SwiftUI が窓の枠とサイドバーの分割の位置を読み書きする `UserDefaults.standard` の「NSWindow Frame <名前>」「NSSplitView Subview Frames <名前>」（ユーザーのアプリと共有）に、
    /// このプロセスから触らせない。最初の窓ができる前に 1 回だけ当てる。
    /// 読む方は、argument domain（このプロセスだけの揮発の領域で、保存した値より先に読まれる）に空を置き、AppKit に保存値が無いものとして既定の大きさで開かせる
    private static let isolateWindowFrames: Void = {
        let standard = UserDefaults.standard
        var arguments = standard.volatileDomain(forName: UserDefaults.argumentDomain)
        for key in standard.dictionaryRepresentation().keys where key.hasPrefix("NSWindow Frame ") || key.hasPrefix("NSSplitView Subview Frames ") { arguments[key] = "" }
        standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        // 書く方は、名前を付ける・名前で残す呼び出しを何もしないものに差し替える。SwiftUI は自動保存の名前を付けたのと同じ runloop で既定の枠を書き、
        // 窓がキーになるたびに名前を指して saveFrame(usingName:) も呼ぶので、付いた名前を後から外すのでは間に合わない
        let name: @convention(block) (NSWindow, NSString) -> Bool = { _, _ in true }
        let save: @convention(block) (NSWindow, NSString) -> Void = { _, _ in }
        let splitName: @convention(block) (NSSplitView, NSString?) -> Void = { _, _ in }
        ignore(#selector(NSWindow.setFrameAutosaveName(_:)), of: NSWindow.self, with: name)
        ignore(#selector(NSWindow.saveFrame(usingName:)), of: NSWindow.self, with: save)
        ignore(#selector(setter: NSSplitView.autosaveName), of: NSSplitView.self, with: splitName)
    }()

    private static func ignore(_ selector: Selector, of type: AnyClass, with block: Any) {
        guard let method = class_getInstanceMethod(type, selector) else { return }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
    #endif
}
