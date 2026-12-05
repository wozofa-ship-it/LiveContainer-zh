//  CZFWidgetClearBackgroundView.swift
//  LiveContainerSwiftUI
//
//  v166：「固定 App · 透明」小组件的背景配置页（设置 ›
//  界面进入）。主 App 按机型几何裁出对应区域存进 App
//  Group（见 CZFWidgetClearBackground），透明变体组件
//  拿裁片当背景。裁图法的先天缺陷（换壁纸失效、位置
//  钉死、视角缩放会偏）在说明区如实写明，不藏着。
//  v168：满屏图来源改主路——选正在用的壁纸原图（浅色
//  必选、深色可选），App 按系统放壁纸的规则还原满屏图
//  再裁；v166 的传空桌面截图保留为备用路（同一页切换，
//  壁纸经过系统二次处理时截图更准）。

import SwiftUI
import PhotosUI
import UIKit

struct CZFWidgetClearBackgroundView: View {
    /// 选图目标（壁纸原图/桌面截图 × 浅色/深色，各走一次
    /// 选择器）。
    private enum PickerTarget: Int, Identifiable {
        case wpLight, wpDark, light, dark
        var id: Int { rawValue }
    }

    /// 满屏图来源：壁纸原图（v168 主路）/ 桌面截图（备用）。
    private enum SourceMode {
        case wallpaper, screenshot
    }

    @State private var sourceMode: SourceMode = .wallpaper
    @State private var wpLightImage: UIImage?
    @State private var wpDarkImage: UIImage?
    @State private var lightImage: UIImage?
    @State private var darkImage: UIImage?
    @State private var familyKey = "small"
    @State private var startRow = 1
    @State private var side = 0
    @State private var pickerTarget: PickerTarget?
    @State private var note: String?
    @State private var noteIsError = false
    /// 保存/清除后递增，强制重读已存裁片预览。
    @State private var storeStamp = 0

    private var screenPoints: CGSize { UIScreen.main.bounds.size }

    private var maxRow: Int {
        CZFWidgetClearBackground.maxStartRow(screen: screenPoints, familyKey: familyKey)
    }

    var body: some View {
        List {
            introSection
            sourceSection
            if sourceMode == .wallpaper {
                wallpaperSection
            } else {
                screenshotSection
            }
            positionSection
            saveSection
            storedSection
        }
        .navigationTitle("小组件透明背景")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $pickerTarget) { target in
            CZFWidgetPhotoPicker { image in
                switch target {
                case .wpLight:
                    wpLightImage = image ?? wpLightImage
                case .wpDark:
                    wpDarkImage = image ?? wpDarkImage
                case .light:
                    lightImage = image ?? lightImage
                case .dark:
                    darkImage = image ?? darkImage
                }
            }
        }
        .onChange(of: familyKey) { _ in
            if startRow > maxRow { startRow = maxRow }
        }
    }

    // MARK: - 说明

    private var introSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("「固定 App · 透明」组件没有系统给的真透明背景，它靠一张裁好的壁纸图冒充透明：把组件摆的那个位置的壁纸裁出来给它当背景，对齐了就像不存在。")
                Text("步骤：① 选你正在用的壁纸原图，选好组件尺寸和摆放位置；② 点保存；③ 桌面添加「固定 App · 透明」，把它摆到你选的位置。")
                Text("注意：换壁纸、挪组件位置都会对不上，要回来重裁；壁纸「视角缩放」请关掉，不然会偏；主屏图标如果是「大图标」模式，位置会对不齐。深色模式壁纸不同的话，再选一张深色的壁纸原图。选原图对不准时，下面可切换到备用的截图解法。")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        } header: {
            Text("怎么用")
        }
    }

    // MARK: - 来源

    private var sourceSection: some View {
        Section {
            Picker("背景来源", selection: $sourceMode) {
                Text("壁纸原图").tag(SourceMode.wallpaper)
                Text("桌面截图").tag(SourceMode.screenshot)
            }
            .pickerStyle(.segmented)
            Text(sourceMode == .wallpaper
                 ? "选你正在用的壁纸原图即可，不用截桌面。"
                 : "备用方式：壁纸是动态壁纸、或经过系统二次处理（视差等）时，用空桌面截图裁得更准。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("背景来源")
        }
    }

    // MARK: - 选图行

    @ViewBuilder
    private func shotRow(title: String, image: UIImage?, target: PickerTarget, hint: String) -> some View {
        HStack(spacing: 12) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 72)
                    .clipped()
                    .cornerRadius(6)
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: 40, height: 72)
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(image == nil ? hint : "已选，点右侧可换一张")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("选择") { pickerTarget = target }
                .buttonStyle(.bordered)
        }
    }

    private var wallpaperSection: some View {
        Section {
            shotRow(title: "浅色壁纸", image: wpLightImage, target: .wpLight, hint: "还没选（选你正在用的壁纸原图）")
            shotRow(title: "深色壁纸", image: wpDarkImage, target: .wpDark, hint: "可不选（深色模式先用浅色图）")
        } header: {
            Text("壁纸原图")
        }
    }

    private var screenshotSection: some View {
        Section {
            shotRow(title: "浅色截图", image: lightImage, target: .light, hint: "还没传")
            shotRow(title: "深色截图", image: darkImage, target: .dark, hint: "可不传（深色模式先用浅色图）")
            Text("截图办法：桌面滑到一页空白页（或长按拖出空白页）截一张全屏图；截前关掉壁纸「视角缩放」。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("空桌面截图（备用）")
        }
    }

    // MARK: - 位置

    private var positionSection: some View {
        Section {
            Picker("组件尺寸", selection: $familyKey) {
                Text("小").tag("small")
                Text("中").tag("medium")
                Text("大").tag("large")
            }
            .pickerStyle(.segmented)
            Picker("起始行", selection: $startRow) {
                ForEach(1...maxRow, id: \.self) { row in
                    Text("第 \(row) 行").tag(row)
                }
            }
            if familyKey == "small" {
                Picker("左右", selection: $side) {
                    Text("左").tag(0)
                    Text("右").tag(1)
                }
                .pickerStyle(.segmented)
            }
            Text("起始行＝组件顶边对齐的图标行：组件摆在桌面第几行开始，就选第几行。每个尺寸只存一个位置；同尺寸摆两个透明组件，只有这个位置上的对得齐。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("组件位置")
        }
    }

    // MARK: - 保存

    private var saveSection: some View {
        Section {
            Button {
                save()
            } label: {
                HStack {
                    Spacer()
                    Text("裁好并保存")
                        .bold()
                    Spacer()
                }
            }
            .disabled(sourceMode == .wallpaper ? wpLightImage == nil : lightImage == nil)
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(noteIsError ? .red : .secondary)
            }
        }
    }

    private func save() {
        if sourceMode == .wallpaper {
            saveFromWallpaper()
        } else {
            saveFromScreenshot()
        }
    }

    /// 壁纸原图路（v168 主路）：原图任意尺寸/长宽比都收，
    /// 由 CZFWidgetClearBackground 按系统填充规则还原满
    /// 屏图再裁，不做截图式长宽比校验。
    private func saveFromWallpaper() {
        guard let light = wpLightImage else { return }
        let okLight = CZFWidgetClearBackground.saveCropFromWallpaper(
            original: light, familyKey: familyKey, startRow: startRow,
            side: side, dark: false, screenPoints: screenPoints)
        var okDark = true
        if let dark = wpDarkImage {
            okDark = CZFWidgetClearBackground.saveCropFromWallpaper(
                original: dark, familyKey: familyKey, startRow: startRow,
                side: side, dark: true, screenPoints: screenPoints)
        } else {
            // 只选浅色：清掉旧深色裁片，让深色模式回退到新浅色片。
            CZFWidgetClearBackground.removeDarkCrop(familyKey: familyKey)
        }
        storeStamp += 1
        if okLight && okDark {
            note = "已保存。去桌面把「固定 App · 透明」摆到刚选的位置上看效果；已经摆好的会自动刷新。"
            noteIsError = false
        } else if okLight {
            note = "浅色已保存；深色那张没存上，深色模式先用浅色片。"
            noteIsError = true
        } else {
            note = "保存失败，再试一次。"
            noteIsError = true
        }
    }

    private func saveFromScreenshot() {
        guard let light = lightImage else { return }
        guard CZFWidgetClearBackground.looksLikeFullScreenshot(light, screenPoints: screenPoints) else {
            note = "浅色这张不像本机全屏截图（长宽比对不上），换一张桌面截图试试。"
            noteIsError = true
            return
        }
        let okLight = CZFWidgetClearBackground.saveCrop(
            screenshot: light, familyKey: familyKey, startRow: startRow,
            side: side, dark: false, screenPoints: screenPoints)
        var okDark = true
        if let dark = darkImage {
            if CZFWidgetClearBackground.looksLikeFullScreenshot(dark, screenPoints: screenPoints) {
                okDark = CZFWidgetClearBackground.saveCrop(
                    screenshot: dark, familyKey: familyKey, startRow: startRow,
                    side: side, dark: true, screenPoints: screenPoints)
            } else {
                okDark = false
            }
        } else {
            // 只传浅色：清掉旧深色裁片，让深色模式回退到新浅色片。
            CZFWidgetClearBackground.removeDarkCrop(familyKey: familyKey)
        }
        storeStamp += 1
        if okLight && okDark {
            note = "已保存。去桌面把「固定 App · 透明」摆到刚选的位置上看效果；已经摆好的会自动刷新。"
            noteIsError = false
        } else if okLight {
            note = "浅色已保存；深色那张没存上（不像全屏截图或裁图失败），深色模式先用浅色片。"
            noteIsError = true
        } else {
            note = "保存失败，再试一次。"
            noteIsError = true
        }
    }

    // MARK: - 已存裁片

    private var storedSection: some View {
        Section {
            let famName = familyKey == "small" ? "小" : (familyKey == "large" ? "大" : "中")
            if let light = CZFWidgetClearBackground.storedCrop(familyKey: familyKey, dark: false) {
                HStack(spacing: 12) {
                    Image(uiImage: light)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 54)
                        .cornerRadius(6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(famName)号 · 浅色裁片已存")
                        if CZFWidgetClearBackground.storedCrop(familyKey: familyKey, dark: true) != nil {
                            Text("深色裁片也已存")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .id(storeStamp)
                Button("清除本尺寸裁片", role: .destructive) {
                    CZFWidgetClearBackground.removeCrops(familyKey: familyKey)
                    storeStamp += 1
                    note = "已清除。透明组件会回到未设置状态。"
                    noteIsError = false
                }
            } else {
                Text("\(famName)号还没存裁片")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("当前裁片")
        }
    }
}

/// PHPicker 单选图片（部署目标 iOS 15，用 UIKit 桥接，
/// 不依赖 iOS 16 的 PhotosPicker）。
private struct CZFWidgetPhotoPicker: UIViewControllerRepresentable {
    var onPick: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let vc = PHPickerViewController(configuration: config)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: (UIImage?) -> Void
        init(onPick: @escaping (UIImage?) -> Void) { self.onPick = onPick }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self) else {
                onPick(nil)
                return
            }
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                let image = object as? UIImage
                DispatchQueue.main.async { self.onPick(image) }
            }
        }
    }
}
