//
//  LCThemeColorView.swift
//  LiveContainerSwiftUI
//
//  第十四版新增：主题色盘页（设置 → 外观 → 主题色）。
//  一排预置色圆点 + 系统 ColorPicker 自选任意颜色，选中
//  立即生效、全 App 主色跟随，存 App Group 偏好重启保持。
//  解析与派生全在 LCThemeColor，本页只负责选与存。
//  选「紫罗兰」= 恢复默认：清掉存储，主色与横幅底走资产
//  原值，与第十一版逐像素一致。
//

import SwiftUI

struct LCThemeColorView: View {

    @AppStorage("CZFThemeColorHex", store: LCUtils.appGroupUserDefault) private var storedHex = ""
    @State private var customColor: Color = LCThemeColor.color(fromHex: LCThemeColor.defaultHex)

    private var effectiveHex: String {
        LCThemeColor.effectiveHex()
    }

    private var isCustomPicked: Bool {
        LCThemeColor.customHex() != nil && LCThemeColor.effectivePresetName() == nil
    }

    var body: some View {
        List {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 12)], spacing: 16) {
                    ForEach(LCThemeColor.presets, id: \.hex) { preset in
                        swatch(preset)
                    }
                }
                .padding(.vertical, 8)
            } header: {
                Text("预置颜色")
            } footer: {
                Text("紫罗兰是默认色，选它等于恢复默认。")
            }

            Section {
                ColorPicker("自选颜色", selection: $customColor, supportsOpacity: false)
                    .onChange(of: customColor) { newColor in
                        applyCustom(newColor)
                    }
                if isCustomPicked {
                    HStack {
                        Text("当前自选")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Circle()
                            .fill(LCThemeColor.accent)
                            .frame(width: 22, height: 22)
                        Text("#\(effectiveHex)")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("自选颜色")
            } footer: {
                Text("点上面的色块可以调任意颜色，选好立即生效。深色模式下会自动把颜色提亮一档，深底上看得清。")
            }

            if !storedHex.isEmpty {
                Section {
                    Button("恢复默认（紫罗兰）") {
                        storedHex = ""
                        customColor = LCThemeColor.color(fromHex: LCThemeColor.defaultHex)
                    }
                }
            }

            Section {
                Text("主题色只管按钮、链接、选中状态这类主色；删除的红色、成功的绿色、警告的橙色不会跟着变。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("主题色")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            customColor = LCThemeColor.color(fromHex: effectiveHex)
        }
    }

    @ViewBuilder
    private func swatch(_ preset: LCThemeColor.Preset) -> some View {
        let selected = effectiveHex == preset.hex
        Button {
            storedHex = preset.hex == LCThemeColor.defaultHex ? "" : preset.hex
            customColor = LCThemeColor.color(fromHex: preset.hex)
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(LCThemeColor.color(fromHex: preset.hex))
                        .frame(width: 44, height: 44)
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)
                    }
                }
                Text(preset.name)
                    .font(.caption)
                    .foregroundColor(.primary)
            }
        }
        .buttonStyle(.plain)
    }

    /// 自选色落存储：等于默认紫罗兰时清存储（走资产原值）。
    private func applyCustom(_ color: Color) {
        let hex = LCThemeColor.hexString(from: color)
        storedHex = hex == LCThemeColor.defaultHex ? "" : hex
    }
}
