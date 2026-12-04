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
    /// iPad のサイドバーの、右に数の無い行（マシン・タスク）の中身の右の余白。List の sidebar と同じ所でマシンの行の右の印と利用枠が終わる（実測）
    static let sidebarContentTrailing: CGFloat = 4
    /// iPad のサイドバーの開閉の印の左の数を、UIKit が置く位置から右へ描く量。List の sidebar の数と同じ位置にし、題に使える幅を揃える（実測）。
    /// UIKit は開閉の印を List より 1.5pt 左に置き、数と印の間も 2pt 広く取る
    static let sidebarCountShift: CGFloat = 3.5
    #endif
}
