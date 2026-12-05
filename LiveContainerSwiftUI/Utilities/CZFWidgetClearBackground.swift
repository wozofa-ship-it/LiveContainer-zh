//  CZFWidgetClearBackground.swift
//  LiveContainerSwiftUI
//
//  v166（用户 2026-12-05 亲定）：桌面小组件「透明」变体
//  （CZFPinnedAppsClearWidget）的壁纸裁图存储与几何。
//  原理（裁图法）：iOS 不给小组件真透明、也不给壁纸；本
//  文件按「组件尺寸 × 组件在桌面上的位置」把满屏壁纸图
//  中对应矩形裁出来存进 App Group，透明变体组件以裁片
//  为 containerBackground——裁片与身后真实壁纸像素对齐
//  时，组件看起来不存在。已知缺陷（换壁纸即失效、位置
//  必须钉死、视角缩放/动态壁纸会偏、深浅色壁纸不同要
//  各裁一张）已写进设置页说明，不藏着。
//  裁片只存本机 App Group，不外传、不进备份快照。
//
//  v168：满屏图的来源加一条主路——用户直接选正在用的
//  壁纸原图，本文件按系统放壁纸的规则（居中、等比填满
//  屏幕、超出裁掉）把原图还原成满屏图（fullScreenImage），
//  再走与截图完全相同的裁存管线；产物格式、文件名与组
//  件读取端一律不变。空桌面截图保留为备用路（壁纸经过
//  系统二次处理时截图更准）。
//
//  文件名约定（与 WidgetExtension/CZFPinnedAppsWidget.swift
//  读取端逐字一致，两边各一份、改名须同步）：
//  CZFWidgetClearBG-{small|medium|large}-{light|dark}.png
//  位于 App Group 根目录。每个尺寸只存一份裁片（即一个位
//  置）；同尺寸放两个透明组件时共用同一裁片，只有摆在配置
//  位置上的那个对得齐。

import UIKit
import WidgetKit

enum CZFWidgetClearBackground {
    /// 440×956 标定档的网格顶边（harness166 主屏实测回填：
    /// 洋红标定组件帧上边 y=94.0pt，2026-12-05）。
    private static let calibratedTopY440: CGFloat = 94

    /// 透明变体组件的 kind（保存后按 kind 刷时间线）。
    static let clearWidgetKind = "CZFPinnedAppsClearWidget"

    static func fileName(familyKey: String, dark: Bool) -> String {
        "CZFWidgetClearBG-\(familyKey)-\(dark ? "dark" : "light").png"
    }

    /// 主屏网格几何（pt）。widgetRect 的坐标系是整屏左上角
    /// 原点（与用户截的全屏截图同坐标系）。
    struct Geometry {
        /// 左右边距（中/大号组件的 x、小号左位的 x）。
        var marginX: CGFloat
        var smallSize: CGSize
        var mediumSize: CGSize
        var largeSize: CGSize
        /// 第 1 行格子的顶边 y（状态栏下方网格起点）。
        var gridTopY: CGFloat
        /// 起始行每下移一行，组件顶边下移的距离（图标行距）。
        var cellPitchY: CGFloat
    }

    /// 按屏幕点数取几何。440×956（iPhone 16/17 Pro Max）为
    /// harness166 模拟器实测标定档：标定组件帧在主屏逐格
    /// 实测（marginX 31、左列 x=31/右列 x=232.3、小
    /// 176.67×176.67、中 378×176.67、大 378×394、第 1 行
    /// 顶边 y=94、第 3 行顶边 y=311.3 → 行距
    /// (311.3-94)/2=108.65；大号底边 488 与小号第 3 行底边
    /// 487.97 互洽）。其余尺寸按同比例推算（未逐台实测，
    /// 裁片可能差几 pt，设置页有标注）；认不出档位时同样
    /// 走比例推算。
    static func geometry(screen: CGSize) -> Geometry {
        if screen.width == 440 && screen.height == 956 {
            return Geometry(
                marginX: 31,
                smallSize: CGSize(width: 176.67, height: 176.67),
                mediumSize: CGSize(width: 378, height: 176.67),
                largeSize: CGSize(width: 378, height: 394),
                gridTopY: calibratedTopY440,
                cellPitchY: 108.65)
        }
        // 比例推算档（以 440×956 标定值为基准按屏宽/屏高缩放）。
        let sx = screen.width / 440
        let sy = screen.height / 956
        let marginX = (31 * sx).rounded()
        let mediumW = screen.width - marginX * 2
        let smallW = ((mediumW - 26 * sx) / 2).rounded()
        let smallH = (176.67 * sy).rounded()
        return Geometry(
            marginX: marginX,
            smallSize: CGSize(width: smallW, height: smallH),
            mediumSize: CGSize(width: mediumW, height: smallH),
            largeSize: CGSize(width: mediumW, height: smallH * 2 + (40.66 * sy).rounded()),
            gridTopY: (calibratedTopY440 * sy).rounded(),
            cellPitchY: (108.65 * sy).rounded())
    }

    /// 组件在整屏坐标系里的矩形。startRow 是组件顶边对齐的
    /// 图标行（1 起）；side 只对小号有意义（0 左 / 1 右）。
    static func widgetRect(screen: CGSize, familyKey: String, startRow: Int, side: Int) -> CGRect {
        let g = geometry(screen: screen)
        let y = g.gridTopY + CGFloat(max(1, startRow) - 1) * g.cellPitchY
        switch familyKey {
        case "small":
            let x = side == 1 ? screen.width - g.marginX - g.smallSize.width : g.marginX
            return CGRect(origin: CGPoint(x: x, y: y), size: g.smallSize)
        case "large":
            return CGRect(origin: CGPoint(x: g.marginX, y: y), size: g.largeSize)
        default: // medium
            return CGRect(origin: CGPoint(x: g.marginX, y: y), size: g.mediumSize)
        }
    }

    /// 起始行可选上限（组件底边不超出 6 行网格区）。
    static func maxStartRow(screen: CGSize, familyKey: String) -> Int {
        let g = geometry(screen: screen)
        let h = familyKey == "large" ? g.largeSize.height
            : (familyKey == "small" ? g.smallSize.height : g.mediumSize.height)
        let rows = Int(((g.gridTopY + 6 * g.cellPitchY - h) - g.gridTopY) / g.cellPitchY) + 1
        return max(1, rows)
    }

    /// 把全屏截图按 pt 矩形裁出（截图像素与屏幕点数按宽/高
    /// 分别换算，同宽高比截图下两比例相等）。
    static func makeCrop(screenshot: UIImage, screenPoints: CGSize, rect: CGRect) -> UIImage? {
        guard let cg = screenshot.cgImage else { return nil }
        let sx = CGFloat(cg.width) / screenPoints.width
        let sy = CGFloat(cg.height) / screenPoints.height
        let px = CGRect(
            x: rect.minX * sx, y: rect.minY * sy,
            width: rect.width * sx, height: rect.height * sy).integral
        guard px.width > 0, px.height > 0,
              let cropped = cg.cropping(to: px) else { return nil }
        return UIImage(cgImage: cropped, scale: screenshot.scale, orientation: .up)
    }

    /// 把壁纸原图按系统放壁纸的规则还原成满屏图：等比
    /// 放大到填满屏幕（取宽/高两向比例的大者）、居中、
    /// 超出部分裁掉，输出像素＝屏幕点数 × 本机 scale
    /// （即原生像素）。draw(in:) 按图的方向角渲染，与用
    /// 户在相册里看到的朝向一致。系统实际显示还叠加视
    /// 角缩放/视差（设置页已提示关掉视角缩放）；静态居
    /// 中填满是各裁图工具通行口径，harness168 以坐标编
    /// 码测试图对照解析真值实测（位置误差与色差见该版
    /// 提交说明）。
    static func fullScreenImage(fromWallpaper original: UIImage, screenPoints: CGSize) -> UIImage? {
        let iw = original.size.width
        let ih = original.size.height
        guard iw > 0, ih > 0, screenPoints.width > 0, screenPoints.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: screenPoints, format: format)
        return renderer.image { _ in
            // 原图若有透明区，系统壁纸是压在黑底上显示的。
            UIColor.black.setFill()
            UIRectFill(CGRect(origin: .zero, size: screenPoints))
            let s = max(screenPoints.width / iw, screenPoints.height / ih)
            let dw = iw * s
            let dh = ih * s
            original.draw(in: CGRect(
                x: (screenPoints.width - dw) / 2,
                y: (screenPoints.height - dh) / 2,
                width: dw, height: dh))
        }
    }

    /// 截图长宽比与本机屏幕对得上才像本机全屏截图（容差 3%）。
    static func looksLikeFullScreenshot(_ image: UIImage, screenPoints: CGSize) -> Bool {
        guard let cg = image.cgImage, cg.height > 0, screenPoints.height > 0 else { return false }
        let imgAspect = CGFloat(cg.width) / CGFloat(cg.height)
        let scrAspect = screenPoints.width / screenPoints.height
        return abs(imgAspect - scrAspect) / scrAspect < 0.03
    }

    private static func fileURL(familyKey: String, dark: Bool) -> URL? {
        LCSharedUtils.appGroupPath()?.appendingPathComponent(fileName(familyKey: familyKey, dark: dark))
    }

    /// 裁图并存盘 + 刷透明变体时间线。成功返回 true。
    @discardableResult
    static func saveCrop(screenshot: UIImage, familyKey: String, startRow: Int, side: Int, dark: Bool, screenPoints: CGSize) -> Bool {
        guard let url = fileURL(familyKey: familyKey, dark: dark) else { return false }
        let rect = widgetRect(screen: screenPoints, familyKey: familyKey, startRow: startRow, side: side)
        guard let crop = makeCrop(screenshot: screenshot, screenPoints: screenPoints, rect: rect),
              let png = crop.pngData() else { return false }
        do {
            try png.write(to: url, options: .atomic)
        } catch {
            return false
        }
        WidgetCenter.shared.reloadTimelines(ofKind: clearWidgetKind)
        return true
    }

    /// 选壁纸原图路：先还原满屏图，再走与截图完全相同
    /// 的裁存管线（同几何、同文件名、同刷时间线）。
    @discardableResult
    static func saveCropFromWallpaper(original: UIImage, familyKey: String, startRow: Int, side: Int, dark: Bool, screenPoints: CGSize) -> Bool {
        guard let full = fullScreenImage(fromWallpaper: original, screenPoints: screenPoints) else { return false }
        return saveCrop(screenshot: full, familyKey: familyKey, startRow: startRow, side: side, dark: dark, screenPoints: screenPoints)
    }

    /// 已存的裁片（设置页预览用）。
    static func storedCrop(familyKey: String, dark: Bool) -> UIImage? {
        guard let url = fileURL(familyKey: familyKey, dark: dark) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    /// 删掉某尺寸的裁片（两外观一起）+ 刷时间线。
    static func removeCrops(familyKey: String) {
        for dark in [false, true] {
            if let url = fileURL(familyKey: familyKey, dark: dark) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        WidgetCenter.shared.reloadTimelines(ofKind: clearWidgetKind)
    }

    /// 只删深色裁片：用户重存时只传了浅色图，深色旧片留着
    /// 会在深色模式下被组件优先读到（旧壁纸），必须清掉、
    /// 让组件回退到新浅色片。
    static func removeDarkCrop(familyKey: String) {
        if let url = fileURL(familyKey: familyKey, dark: true) {
            try? FileManager.default.removeItem(at: url)
        }
        WidgetCenter.shared.reloadTimelines(ofKind: clearWidgetKind)
    }
}
