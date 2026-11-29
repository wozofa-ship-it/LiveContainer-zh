//
//  LCThemeColor.swift
//  LiveContainerSwiftUI
//
//  第十四版：主题色盘（用户点单「设置加个主题色盘可以调
//  自己喜欢颜色」）。设置页「外观 → 主题色」选色，全 App
//  主色一处生效。本文件只管主色的存储、解析与派生，不含
//  任何功能逻辑。
//
//  存储：键 CZFThemeColorHex 存 App Group 偏好（与同组的
//  外观设置 dynamicColors / darkModeIcon 同仓），值为 6 位
//  十六进制 sRGB；空 / 等于默认紫罗兰 = 没自选过。
//
//  生效机制（动态色，UIColor dynamicProvider 按界面风格
//  现场解析，provider 每次解析都现读存储）：
//  - accent：没自选 → 直接返回 AccentColor 资产（浅
//    #6C4AE2 / 深 #A494FF），与第十一版逐像素一致；自选
//    → 浅色模式用原色，深色模式 HSB 提亮（饱和 ×0.82、
//    亮度向 1 靠拢 38%），保证深底上看得清。
//  - bannerBackground（横幅底派生）：没自选 → 返回
//    AppBannerBG 资产原值；自选 → 浅色模式主色与白混合
//    90%（淡染）、深色模式与黑混合 70%（暗染）。
//  - 根部注入：LCTabView 根部 .tint(accent)，开关、标签
//    栏、按钮等系统控件跟随；全仓原 LCThemeColor.accent /
//    LCThemeColor.accent 显式引用已全量改指 accent；横幅两处原
//    AppBannerBG 引用改指 bannerBackground。
//
//  语义色红线：删除红、成功绿、警告橙、证书徽标色、设置
//  行分类图标底色都不经这里，永不被主题色覆盖。
//

import SwiftUI
import UIKit

enum LCThemeColor {

    /// 存储键（App Group 偏好）。各处 @AppStorage 须用字面量
    /// 同名键 + store: LCUtils.appGroupUserDefault。
    static let storageKey = "CZFThemeColorHex"

    /// 默认主色 = 第十一版紫罗兰（AccentColor 资产浅色值）。
    static let defaultHex = "6C4AE2"

    // MARK: 预置色

    struct Preset {
        let name: String
        let hex: String
    }

    /// 预置色盘：紫罗兰为默认（选中它等于恢复默认，走资产
    /// 原值）；天蓝是第十一版之前的原主色；其余取系统色值。
    static let presets: [Preset] = [
        Preset(name: "紫罗兰", hex: "6C4AE2"),
        Preset(name: "天蓝", hex: "409EFF"),
        Preset(name: "翠绿", hex: "34C759"),
        Preset(name: "青", hex: "32ADE6"),
        Preset(name: "橙", hex: "FF9500"),
        Preset(name: "红", hex: "FF3B30"),
        Preset(name: "粉", hex: "FF6482"),
        Preset(name: "灰蓝", hex: "5E7A99"),
    ]

    // MARK: 存储解析

    /// 读存储并归一化（去 #、大写、校验 6 位十六进制）。
    /// 没存、存了默认值、或值坏了，一律返回 nil（= 默认）。
    static func customHex() -> String? {
        guard let raw = LCUtils.appGroupUserDefault.string(forKey: storageKey) else { return nil }
        let hex = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "").uppercased()
        guard hex.count == 6, hex.allSatisfy({ $0.isHexDigit }), hex != defaultHex else { return nil }
        return hex
    }

    /// 界面展示用：当前生效的色值（自选优先，否则默认）。
    static func effectiveHex() -> String {
        customHex() ?? defaultHex
    }

    /// 当前生效色对应的预置名；自选了非预置色返回 nil。
    static func effectivePresetName() -> String? {
        let hex = effectiveHex()
        return presets.first(where: { $0.hex == hex })?.name
    }

    // MARK: 主色（动态色）

    static var accentUIColor: UIColor {
        UIColor { traits in
            if let hex = customHex(), let base = UIColor(lcHex: hex) {
                return traits.userInterfaceStyle == .dark ? base.lcBrightenedForDark() : base
            }
            return UIColor(named: "AccentColor") ?? .systemBlue
        }
    }

    static var accent: Color {
        Color(accentUIColor)
    }

    // MARK: 横幅底（派生动态色）

    static var bannerUIColor: UIColor {
        UIColor { traits in
            if let hex = customHex(), let base = UIColor(lcHex: hex) {
                return traits.userInterfaceStyle == .dark
                    ? base.lcMixed(with: UIColor(lcRGB: 0, 0, 0), fraction: 0.70)
                    : base.lcMixed(with: UIColor(lcRGB: 1, 1, 1), fraction: 0.90)
            }
            return UIColor(named: "AppBannerBG") ?? .secondarySystemBackground
        }
    }

    static var bannerBackground: Color {
        Color(bannerUIColor)
    }

    // MARK: 色值互转（色盘页用）

    static func color(fromHex hex: String) -> Color {
        if let ui = UIColor(lcHex: hex) { return Color(ui) }
        return Color(UIColor(named: "AccentColor") ?? .systemBlue)
    }

    /// Color → 6 位十六进制（取不到分量时回默认紫罗兰）。
    static func hexString(from color: Color) -> String {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return defaultHex }
        return String(format: "%02X%02X%02X",
                      Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

// MARK: - UIColor 十六进制 / 派生小工具

extension UIColor {

    convenience init?(lcHex hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "").uppercased()
        guard cleaned.count == 6, cleaned.allSatisfy({ $0.isHexDigit }),
              let value = UInt32(cleaned, radix: 16) else { return nil }
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255,
                  green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255,
                  alpha: 1)
    }

    convenience init(lcRGB r: CGFloat, _ g: CGFloat, _ b: CGFloat) {
        self.init(red: r, green: g, blue: b, alpha: 1)
    }

    /// 深色模式提亮：饱和 ×0.82、亮度向 1 靠拢 38%。
    func lcBrightenedForDark() -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return self }
        return UIColor(hue: h, saturation: s * 0.82, brightness: b + (1 - b) * 0.38, alpha: a)
    }

    /// 与另一色按比例混合（fraction = 对方占比）。
    func lcMixed(with other: UIColor, fraction: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        guard getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
              other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else { return self }
        let f = min(max(fraction, 0), 1)
        return UIColor(red: r1 + (r2 - r1) * f,
                       green: g1 + (g2 - g1) * f,
                       blue: b1 + (b2 - b1) * f,
                       alpha: a1 + (a2 - a1) * f)
    }
}
