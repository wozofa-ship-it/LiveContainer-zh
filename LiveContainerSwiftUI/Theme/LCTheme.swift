//
//  LCTheme.swift
//  LiveContainerSwiftUI
//
//  全 App 统一视觉刻度（UI 换新第一版立）：间距、圆角、图标
//  尺寸与图标圆角比例只在这里定义，各页引用同一套常量，
//  改一处全页生效。刻度取值全部取自各页现行值里占主流的
//  那一档，不是新发明：
//  - 间距 4/8/12/16/20/24（各页 HStack/VStack 现行主流值）
//  - 圆角 8/12/16/18/22（小图标 8、表单卡 12、横幅图标 16、
//    源网格卡 18、横幅卡/搜索快捷卡 22，均为现行值）
//  - 设置行图标 30（LCSettingsIcon 现行值）
//  - App 图标圆角比例 0.2667：IconImageView 现行比例与横幅
//    60pt 图标半径 16（= 60 × 0.2667）两处口径的公约数；
//    此前网格/源页的 App 图标逐处写死半径 14，与同尺寸的
//    横幅图标对不上，本版起全 App 图标统一按边长乘此比例。
//  本文件只立样式常量，不含任何功能逻辑；引用方只换常量
//  来源，行为与文案一律不动（底线：不破坏原功能）。
//

import SwiftUI

enum LCTheme {

    // MARK: 间距刻度

    enum Spacing {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
    }

    // MARK: 圆角刻度

    enum Radius {
        /// 小图标（源组头 28pt 图标现行值）
        static let s: CGFloat = 8
        /// 表单内卡片 / 缩略图（现行值）
        static let m: CGFloat = 12
        /// 大图标（横幅 60pt 图标现行值，与 appIconRadius(60) 同值）
        static let l: CGFloat = 16
        /// 源网格卡片（现行值）
        static let card: CGFloat = 18
        /// 横幅卡片 / 搜索快捷卡（现行值）
        static let xl: CGFloat = 22
    }

    // MARK: 图标尺寸

    enum IconSize {
        /// 设置行图标（LCSettingsIcon 现行值）
        static let settings: CGFloat = 30
        /// 列表 App 图标（横幅 / 源行现行值）
        static let listApp: CGFloat = 60
    }

    // MARK: App 图标圆角

    /// 图标圆角比例：图标边长 × 此比例 = 圆角半径。
    /// 出处：IconImageView 现行 0.2667；横幅 60pt 图标半径
    /// 16pt 恰为 60 × 0.2667，两口径本就一致，以此为准。
    static let appIconCornerRatio: CGFloat = 0.2667

    static func appIconRadius(forSide side: CGFloat) -> CGFloat {
        side * appIconCornerRatio
    }

    // MARK: 语义色（系统色集中别名，将来统一调整只改这里）

    enum ColorToken {
        /// 卡片底（横幅卡 / 搜索快捷卡现行值）
        static let cardBackground = Color(.secondarySystemBackground)
        /// 分组页卡片底（设置 / 数据管理现行值）
        static let groupedCardBackground = Color(.secondarySystemGroupedBackground)
    }
}
