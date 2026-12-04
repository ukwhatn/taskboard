import SwiftUI

/// 一覧の行の寸法
enum ListRowMetrics {
    /// 行頭のアイコンの列の幅。種別で幅の違うアイコンを並べても、題の左端が揃う
    static let icon: CGFloat = 24
    /// Mac のサイドバー（`SidebarOutlineView`）の行の中身の上下の余白。List の sidebar の行と同じ高さにする
    static let sidebarRowInset: CGFloat = 6
    #if os(macOS)
    /// サイドバーの 1 行の行の高さ。List の sidebar の行の高さ（Mac は実測 32pt、iPad は 52pt）
    static let sidebarRowMinHeight: CGFloat = 32
    #else
    static let sidebarRowMinHeight: CGFloat = 52
    /// iPad のサイドバー（`SidebarCollection`）の、段 1 から下の行の中身の前の空き。List の sidebar は子の行を一覧の字下げより 8pt 深く置く（実測）
    static let sidebarChildInset: CGFloat = 8
    /// iPad のサイドバーの行頭の印の列と題の間。List の sidebar と同じ（実測）
    static let sidebarTitleGap: CGFloat = 10
    #endif
}
