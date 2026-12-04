import SwiftUI

/// 一覧の行の寸法
enum ListRowMetrics {
    /// 行頭のアイコンの列の幅。種別で幅の違うアイコンを並べても、題の左端が揃う
    static let icon: CGFloat = 24
    /// Mac のサイドバー（`SidebarOutlineView`）の行の中身の上下の余白。List の sidebar の行と同じ高さにする
    static let sidebarRowInset: CGFloat = 6
    /// Mac のサイドバーの 1 行の行の高さ。List の sidebar の行の高さ（実測 32pt）
    static let sidebarRowMinHeight: CGFloat = 32
}
