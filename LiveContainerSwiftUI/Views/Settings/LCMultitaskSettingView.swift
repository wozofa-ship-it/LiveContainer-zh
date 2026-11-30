//
//  LCMultitaskSettingView.swift
//  LiveContainer
//
//  Created by s s on 2026/3/21.
//

import SwiftUI

struct LCMultitaskSettingView: View {
    @AppStorage("LCMultitaskMode", store: LCUtils.appGroupUserDefault) var multitaskMode: MultitaskMode = .virtualWindow
    @AppStorage("LCLaunchInMultitaskMode") var launchInMultitaskMode = false
    @AppStorage("LCLaunchMultitaskMaximized") var launchMultitaskMaximized = true  // 3.8.588（OPENMAX-2）：默认打开直接全屏
    @AppStorage("LCMultitaskBottomWindowBar", store: LCUtils.appGroupUserDefault) var bottomWindowBar = false
    @AppStorage("LCAutoEndPiP", store: LCUtils.appGroupUserDefault) var autoEndPiP = false
    @AppStorage("LCSkipTerminatedScreen", store: LCUtils.appGroupUserDefault) var skipTerminatedScreen = false
    @AppStorage("LCRestartTerminatedApp", store: LCUtils.appGroupUserDefault) var restartTerminatedApp = false
    @AppStorage("LCMaxOneAppOnStage", store: LCUtils.appGroupUserDefault) var onlyOneAppOnStage = false
    @AppStorage("LCDockWidth", store: LCUtils.appGroupUserDefault) var dockWidth: Double = 80
    // 快捷栏位置（CZF，第六十八版）：0...1 = 栏在可移动范围内的
    // 相对高度（0 最上、1 最下）；-1 = 没设过（保持旧行为：首次
    // 居中、之后停在拖到的位置）。拖栏落点也会回写这个键。
    @AppStorage("LCDockVerticalPosition", store: LCUtils.appGroupUserDefault) var dockVerticalPosition: Double = -1
    @AppStorage("LCHideCollapsedDock", store: LCUtils.appGroupUserDefault) var hideCollapsedDock: Bool = false
    // 隐藏快捷栏（CZF）：整条竖栏都不显示，有手势就够了；
    // 默认关（保持现有行为），开后快捷栏不再弹出
    @AppStorage("LCHideDock", store: LCUtils.appGroupUserDefault) var hideDock: Bool = false
    @AppStorage("LCRedirectURLToHost", store: LCUtils.appGroupUserDefault) var redirectURLToHost = false
    // 窗口状态还原（CZF）：关窗时记下窗口大小/位置/全屏状态，
    // 下次打开自动还原（DecoratedAppSceneViewController 读写，
    // 标准 UserDefaults，与那边 lcUserDefaults 同一本）
    @AppStorage("CZFRestoreWindowState") var restoreWindowState = true
    // 边缘手势（CZF）：总开关 + 灵敏度三档，宿主判定侧读取
    @AppStorage("CZFEdgeGesturesEnabled") var edgeGesturesEnabled = true
    @AppStorage("CZFEdgeSensitivity") var edgeSensitivity = 1
    // 启用带位置（CZF，第七十一版）：启用带整体平移量（占屏高
    // 比例，负 = 上移）；0 = 默认位置（屏幕底部一带），与旧版
    // 一致。键在 App Group：宿主判定与客侧 TweakLoader 读同一
    // 个键、同款公式算带，两边恒同值。带宽仍由灵敏度档决定。
    @AppStorage("CZFEdgeBandOffset", store: LCUtils.appGroupUserDefault) var edgeBandOffset: Double = 0
    // 启用带高度/宽度（CZF，第七十四版，用户点单「手势宽高」）：
    // 高度 = 带跨度缩放倍数（1 = 默认，以带中心对称缩放，三档
    // 各自缩放）；宽度 = 起手离屏幕边多近才算数（20pt = 默认）。
    // 键在 App Group，与位置同口径：宿主与 TweakLoader 两边同读。
    @AppStorage("CZFEdgeBandHeightScale", store: LCUtils.appGroupUserDefault) var edgeBandHeightScale: Double = 1
    @AppStorage("CZFEdgeBandWidth", store: LCUtils.appGroupUserDefault) var edgeBandWidth: Double = 20
    // 最小化省电（CZF）：两条都有开关，默认都开，关了即回旧行为。
    // 键在 appGroup，ObjC 侧（Decorated）和 Swift 侧（DockManager）
    // 按“键不存在 = 开”同款读法，@AppStorage 初始值 true 与之对齐。
    @AppStorage("CZFMinPowerSavingEnabled", store: LCUtils.appGroupUserDefault) var minPowerSavingEnabled = true
    @AppStorage("CZFMinAutoCloseEnabled", store: LCUtils.appGroupUserDefault) var minAutoCloseEnabled = true
    // 最小化自动关时长（CZF，可调）：10 / 30 / 60 分钟，默认 30
    // 分钟（以前写死 30 分钟）。Dock 侧按“键不存在 = 30”同款读法。
    @AppStorage("CZFMinAutoCloseMinutes", store: LCUtils.appGroupUserDefault) var minAutoCloseMinutes = 30

    var body: some View {
        List {
            Section {
                if(UIApplication.shared.supportsMultipleScenes) {
                    Picker(selection: $multitaskMode) {
                        Text("lc.settings.multitaskMode.virtualWindow".loc).tag(MultitaskMode.virtualWindow)
                        Text("lc.settings.multitaskMode.nativeWindow".loc).tag(MultitaskMode.nativeWindow)
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "rectangle.stack", color: .purple)
                            Text("lc.settings.multitaskMode".loc)
                        }
                    }
                }
                Toggle(isOn: $launchInMultitaskMode) {
                    HStack {
                        LCSettingsIcon(systemName: "play.fill", color: .green)
                        Text("lc.settings.autoLaunchInMultitaskMode".loc)
                    }
                }
                
                if multitaskMode == .virtualWindow {
                    Toggle(isOn: $launchMultitaskMaximized) {
                        HStack {
                            LCSettingsIcon(systemName: "arrow.up.left.and.arrow.down.right", color: LCThemeColor.accent)
                            Text("lc.settings.launchMultitaskMaximized".loc)
                        }
                    }
                    if launchMultitaskMaximized {
                        Toggle(isOn: $onlyOneAppOnStage) {
                            HStack {
                                LCSettingsIcon(systemName: "square.stack", color: .purple)
                                Text("lc.settings.onlyOneAppOnStage".loc)
                            }
                        }
                    }
                    Toggle(isOn: $autoEndPiP) {
                        HStack {
                            LCSettingsIcon(systemName: "pip", color: .gray)
                            Text("lc.settings.autoEndPiP".loc)
                        }
                    }
                    Toggle(isOn: $skipTerminatedScreen) {
                        HStack {
                            LCSettingsIcon(systemName: "forward.fill", color: .gray)
                            Text("lc.settings.skipTerminatedScreen".loc)
                        }
                    }
                    if skipTerminatedScreen {
                        Toggle(isOn: $restartTerminatedApp) {
                            HStack {
                                LCSettingsIcon(systemName: "arrow.clockwise", color: .green)
                                Text("lc.settings.restartTerminatedApp".loc)
                            }
                        }
                    }
                    Toggle(isOn: $bottomWindowBar) {
                        HStack {
                            LCSettingsIcon(systemName: "menubar.rectangle", color: .gray)
                            Text("lc.settings.bottomWindowBar".loc)
                        }
                    }
                    Toggle(isOn: $redirectURLToHost) {
                        HStack {
                            LCSettingsIcon(systemName: "link", color: LCThemeColor.accent)
                            Text("lc.settings.redirectURLToHost".loc)
                        }
                    }

                }
            }
            
            Section {
                VStack(alignment: .leading, spacing: LCTheme.Spacing.m) {
                    HStack {
                        LCSettingsIcon(systemName: "rectangle.expand.horizontal", color: LCThemeColor.accent)
                        Text("lc.settings.dockWidth".loc)
                            .foregroundColor(.primary)
                        Spacer()
                        Text("\(Int(dockWidth))px")
                            .foregroundColor(.secondary)
                            .font(.caption)
                    }
                    Slider(value: $dockWidth, in: 20...120) {
                        Text("lc.settings.dockWidth".loc)
                    }
                    .tint(LCThemeColor.accent)
                }
                .padding(.vertical, 4)
                VStack(alignment: .leading, spacing: LCTheme.Spacing.m) {
                    HStack {
                        LCSettingsIcon(systemName: "rectangle.expand.vertical", color: LCThemeColor.accent)
                        Text("快捷栏位置")
                            .foregroundColor(.primary)
                        Spacer()
                        Text(dockVerticalPosition < 0 ? "居中" : "\(Int(dockVerticalPosition * 100))%")
                            .foregroundColor(.secondary)
                            .font(.caption)
                    }
                    Slider(value: Binding(
                        get: { dockVerticalPosition < 0 ? 0.5 : dockVerticalPosition },
                        set: { dockVerticalPosition = $0 }
                    ), in: 0...1, step: 0.01) {
                        Text("快捷栏位置")
                    }
                    .tint(LCThemeColor.accent)
                    if dockVerticalPosition >= 0 {
                        // 恢复默认（第七十四版）：删键回未设状态
                        //（显示「居中」、行为回第六十八版未设口径）；
                        // @AppStorage 订阅了 defaults 变更，删键后本
                        // 变量自动回落 -1、按钮随之消失。未设时不显示。
                        Button("恢复默认") {
                            LCUtils.appGroupUserDefault.removeObject(forKey: "LCDockVerticalPosition")
                        }
                        .font(.caption)
                    }
                }
                .padding(.vertical, 4)
                Toggle(isOn: $hideCollapsedDock) {
                    HStack {
                        LCSettingsIcon(systemName: "eye.slash", color: .gray)
                        Text("lc.settings.hideCollapsedDock".loc)
                    }
                }
                Toggle(isOn: $hideDock) {
                    HStack {
                        LCSettingsIcon(systemName: "eye.slash.fill", color: .red)
                        Text("隐藏快捷栏")
                    }
                }
            }

            Section {
                Toggle(isOn: $minPowerSavingEnabled) {
                    HStack {
                        LCSettingsIcon(systemName: "moon.fill", color: .indigo)
                        Text("最小化进后台省电")
                    }
                }
                Toggle(isOn: $minAutoCloseEnabled) {
                    HStack {
                        LCSettingsIcon(systemName: "timer", color: .red)
                        Text("最小化自动关")
                    }
                }
                if minAutoCloseEnabled {
                    Picker(selection: $minAutoCloseMinutes) {
                        // 3.8.282：加“不关闭”（用户亲令）：开关在上
                        // 一行，时间这里也要能直接选不关
                        Text("不关闭").tag(0)
                        Text("10 分钟").tag(10)
                        Text("30 分钟").tag(30)
                        Text("60 分钟").tag(60)
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "clock.fill", color: .orange)
                            Text("自动关时间")
                        }
                    }
                }
            } header: {
                Text("最小化省电")
            } footer: {
                Text("最小化进后台：窗口最小化后把它的场景置为后台，让它自己停渲染、停视频、停定时器，叫回台前自动恢复前台；画中画不受影响。自动关：最小化满上面选的分钟数还没叫回来就直接关窗，彻底停掉（选「不关闭」或关掉上面开关都永不自动关）；恢复可见后重新计时间，画中画和保活白名单里的 App 豁免。两条关了都回旧行为：最小化只藏视图、一直以前台跑。")
            }

            Section {
                Toggle(isOn: $restoreWindowState) {
                    HStack {
                        LCSettingsIcon(systemName: "clock.fill", color: .orange)
                        Text("记住窗口位置")
                    }
                }
                Toggle(isOn: $edgeGesturesEnabled) {
                    HStack {
                        LCSettingsIcon(systemName: "hand.draw.fill", color: LCThemeColor.accent)
                        Text("边缘手势")
                    }
                }
                if edgeGesturesEnabled {
                    Picker(selection: $edgeSensitivity) {
                        Text("低").tag(0)
                        Text("中").tag(1)
                        Text("高").tag(2)
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "slider.horizontal.3", color: .purple)
                            Text("手势灵敏度")
                        }
                    }
                    VStack(alignment: .leading, spacing: LCTheme.Spacing.m) {
                        HStack {
                            LCSettingsIcon(systemName: "arrow.up.and.down", color: LCThemeColor.accent)
                            Text("启用带位置")
                                .foregroundColor(.primary)
                            Spacer()
                            Text(edgeBandOffset == 0 ? "默认" : (edgeBandOffset < 0 ? "上移 \(Int(-edgeBandOffset * 100))%" : "下移 \(Int(edgeBandOffset * 100))%"))
                                .foregroundColor(.secondary)
                                .font(.caption)
                        }
                        Slider(value: $edgeBandOffset, in: -0.60...0.02, step: 0.01) {
                            Text("启用带位置")
                        }
                        .tint(LCThemeColor.accent)
                    }
                    .padding(.vertical, 4)
                    VStack(alignment: .leading, spacing: LCTheme.Spacing.m) {
                        HStack {
                            LCSettingsIcon(systemName: "arrow.up.and.down.square", color: LCThemeColor.accent)
                            Text("启用带高度")
                                .foregroundColor(.primary)
                            Spacer()
                            Text(edgeBandHeightScale == 1 ? "默认" : "\(Int(edgeBandHeightScale * 100))%")
                                .foregroundColor(.secondary)
                                .font(.caption)
                        }
                        Slider(value: $edgeBandHeightScale, in: 0.4...2.0, step: 0.05) {
                            Text("启用带高度")
                        }
                        .tint(LCThemeColor.accent)
                    }
                    .padding(.vertical, 4)
                    VStack(alignment: .leading, spacing: LCTheme.Spacing.m) {
                        HStack {
                            LCSettingsIcon(systemName: "arrow.left.and.right.square", color: LCThemeColor.accent)
                            Text("启用带宽度")
                                .foregroundColor(.primary)
                            Spacer()
                            Text(edgeBandWidth == 20 ? "默认" : "\(Int(edgeBandWidth))pt")
                                .foregroundColor(.secondary)
                                .font(.caption)
                        }
                        Slider(value: $edgeBandWidth, in: 8...60, step: 1) {
                            Text("启用带宽度")
                        }
                        .tint(LCThemeColor.accent)
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("窗口与手势")
            } footer: {
                Text("记住窗口位置：关掉 App 窗口时记下它的大小、位置和全屏状态，下次打开自动还原。手势灵敏度影响宿主侧的边缘启用范围和触发距离；低档更防误触，高档更好触发。启用带位置把边缘手势的起手范围整体上下挪，默认在屏幕底部一带；往上移可以避开 App 自己的底部按钮。启用带高度调起手范围的宽窄（绕带中心缩放，100% 是默认宽窄，灵敏度档的相对关系不变）；启用带宽度调起手要离屏幕左右边缘多近才算数（默认 20pt，调宽更好触发、也更容易误触到 App 自己的边缘滑动）。")
            }
        }
        .navigationTitle("lc.appBanner.multitask".loc)
        .navigationBarTitleDisplayMode(.inline)
    }
}
