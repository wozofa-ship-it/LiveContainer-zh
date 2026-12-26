//
//  TabView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Foundation
import SwiftUI
import UIKit

// czf881StatusDrawer: 根部状态栏显隐（iOS 16+ statusBarHidden，
    // 低版本原样）；withAnimation 驱动抽屉式滑入滑出。
private struct CZFStatusBarDrawerRootModifier: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.statusBarHidden(hidden)
        } else {
            content
        }
    }
}

struct LCTabView: View {
    // czf881StatusDrawer: 状态栏抽屉显隐（往下拉藏/往上滑显，
    // 通知来自滚动修饰符与客窗拖动），动画抽屉式滑入滑出。
    @State private var czfStatusBarHidden = false
    @State var errorShow = false
    @State var crashReportShow = false
    @State var errorInfo = ""
    // 第十六版：经典启动失败留痕的冷启动提示（无声没起来时才弹，
    // 有 error 原文时既有崩溃 sheet 已告知、本 alert 不重复弹）。
    @State var czfLaunchFailureShow = false
    @State var czfLaunchFailureInfo = ""
    
    @EnvironmentObject var sharedModel : SharedModel
    @EnvironmentObject var sceneDelegate: SceneDelegate
    @State var shouldToggleMainWindowOpen = false
    @Environment(\.scenePhase) var scenePhase
    @StateObject var downloadHelper = DownloadHelper()
    // 「源」标签的更新红点数字（源页算好写进来的）
    @AppStorage("CZFUpdatableAppCount") var updatableAppCount = 0
    // 第十四版：主题色存储（设置 → 外观 → 主题色）。本页只读
    // 它来让根部 tint 在选色后立即重算，色值解析走 LCThemeColor。
    @AppStorage("CZFThemeColorHex", store: LCUtils.appGroupUserDefault) private var czfThemeColorHex = ""

    /// 根部主色：读一次 czfThemeColorHex 建立依赖，选色后
    /// 本页重渲染、新 tint 随环境传遍全 App 系统控件。
    private var czfThemeTint: Color {
        _ = czfThemeColorHex
        return LCThemeColor.accent
    }
    // 3.8.643（F2）：“App”标签的运行中数量角标（0 即不显示，
    // 与“源”标签的可更新红点同款行为）；初值在 onAppear 里算，
    // 坞表变了由 CZFRunningCountWatcher 回调重算。
    @State private var czfRunningCount = 0

    // v174：底栏自动隐藏的显隐判定收敛到本层（标签栏共同层
    // 级）。870 把显隐只挂 App 页内部：切到不表态的页签，旧
    // 「藏」值外泄、底栏回不来，用户真机被困（设置页无底栏、
    // 又无呼出手势）。本版起判定式只有一个——停在 App 页、
    // 开关开着、不在呼出窗口内才藏；切到任何其他页签结论恒
    // 为显示（切页即恢复），回到 App 页按原逻辑继续（呼出计
    // 时语义不变），不存在「藏着又无手势可呼出」的死状态。
    // 开关读 CZFDockAutoHide（设置页同键，默认开）；呼出态与
    // 计时在本层持有，App 页左滑命中后发 CZFDockRevealRequest
    // 通知、本层接住呼出。四个页签根统一挂同一结论（见 body）。
    @AppStorage("CZFDockAutoHide") private var czfDockAutoHide = false // czf884VideoAlign: 视频底栏常驻，默认关自动隐藏
    @State private var czfDockShown = false
    @State private var czfDockHideTask: Task<Void, Never>? = nil

    /// 底栏是否藏起：本版唯一的显隐判定（见上方注释）。
    private var czfTabBarHidden: Bool {
        sharedModel.selectedTab == .apps && czfDockAutoHide && !czfDockShown
    }

    // v175：折叠小图标的显示条件——与 czfTabBarHidden 互为
    // 镜像：底栏收起时不消失，折叠成一颗液体玻璃小图标浮在
    // 底部居中（CZFDockCollapsedPill），点它或在 App 页左滑
    // 都能呼出。iOS 16 以下底栏不走显隐（修饰符降级常驻），
    // 小图标随之不出现，免得栏还在、图标也浮着叠在一起。
    private var czfDockPillVisible: Bool {
        guard czfTabBarHidden else { return false }
        if #available(iOS 16.0, *) {
            return true
        }
        return false
    }

    // 呼出底栏并重排自动收起计时——呼出后 3.5 秒没有新的呼
    // 出就收起；重复呼出先取消旧计时再排新的（870 语义原样，
    // 只是持有方从 App 页搬到本层）。
    private func czfShowDockTemporarily() {
        czfDockShown = true
        czfDockHideTask?.cancel()
        czfDockHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            czfDockShown = false
        }
    }

    // .toolbar(_:for:) 需 iOS 16+，工程部署目标更低，故经此
    // 修饰符做可用性分流——iOS 16 以下底栏保持常驻（功能降
    // 级、原行为不变），iOS 16+ 才走显隐（870 构建修正，定义
    // 随判定一并搬到本层）。
    // czf885TabShrink: 用户令底栏收缩成一个按钮、看视频软件
    // 怎么收缩照做——视频底栏是 iOS 26 系统标签栏，下滑时
    // 系统把它收缩成只剩当前页签一个按钮、上滑展开。884 误
    // 设 .never 禁了收缩，本版改 .onScrollDown 照系统走；
    // iOS 26 以下无此行为、原样常驻。
    private struct CZFTabBarNeverMinimizeModifier: ViewModifier {
        func body(content: Content) -> some View {
            if #available(iOS 26.0, *) {
                content.tabBarMinimizeBehavior(.onScrollDown)
            } else {
                content
            }
        }
    }

    private struct CZFDockTabBarVisibilityModifier: ViewModifier {
        let hidden: Bool
        func body(content: Content) -> some View {
            if #available(iOS 16.0, *) {
                content.toolbar(hidden ? .hidden : .visible, for: .tabBar)
            } else {
                content
            }
        }
    }

    // v175：折叠态的小液体玻璃图标——小胶囊（54×30）：
    // ultraThinMaterial 底＋线性高光描边＋浅影，与系统玻璃
    // 胶囊同族；图标用 ellipsis（设置行「底栏自动隐藏」用
    // 的是 dock.rectangle，不相撞）。命中区经 contentShape
    // 锁死在胶囊本体上，胶囊之外的区域不吃点按，不挡 App
    // 网格最后一行图标。
    private struct CZFDockCollapsedPill: View {
        var onTap: () -> Void
        var body: some View {
            Button(action: onTap) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 54, height: 30)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.5), Color.white.opacity(0.08)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                    )
                    .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 3)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    let pub = NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)
    
    var body: some View {
        TabView(selection: $sharedModel.selectedTab) {
            if DataManager.shared.model.multiLCStatus != 2 {
                LCSourcesView()
                    .modifier(CZFStatusBarDrawerRootModifier(hidden: czfStatusBarHidden)) // czf883StatusDrawer per-tab
                    .modifier(CZFDockTabBarVisibilityModifier(hidden: czfTabBarHidden))
                    .tabItem {
                        Label("lc.tabView.sources".loc, systemImage: "books.vertical")
                    }
                    .badge(updatableAppCount > 0 ? updatableAppCount : 0)
                    .tag(LCTabIdentifier.sources)
            }
            LCAppListView()
                .modifier(CZFStatusBarDrawerRootModifier(hidden: czfStatusBarHidden)) // czf883StatusDrawer per-tab
                .modifier(CZFDockTabBarVisibilityModifier(hidden: czfTabBarHidden))
                .tabItem {
                    Label("lc.tabView.apps".loc, systemImage: "square.stack.3d.up.fill")
                }
                // 3.8.643（F2）：运行中数量角标——与“源”标签的红点
                // 同款写法（0 即不显示），纯数字、无文案、0 新 key。
                .badge(czfRunningCount > 0 ? czfRunningCount : 0)
                .tag(LCTabIdentifier.apps)
            if DataManager.shared.model.multiLCStatus != 2 {
                LCTweaksView()
                    .modifier(CZFStatusBarDrawerRootModifier(hidden: czfStatusBarHidden)) // czf883StatusDrawer per-tab
                    .modifier(CZFDockTabBarVisibilityModifier(hidden: czfTabBarHidden))
                    .tabItem{
                        Label("lc.tabView.tweaks".loc, systemImage: "wrench.and.screwdriver")
                    }
                    .tag(LCTabIdentifier.tweaks)
            }
            
            LCSettingsView()
                .modifier(CZFStatusBarDrawerRootModifier(hidden: czfStatusBarHidden)) // czf883StatusDrawer per-tab
                .modifier(CZFDockTabBarVisibilityModifier(hidden: czfTabBarHidden))
                .tabItem {
                    Label("lc.tabView.settings".loc, systemImage: "gearshape.fill")
                }
                .tag(LCTabIdentifier.settings)
        }
        // 第十四版：根部统一注入主题色（开关、标签栏、按钮等
        // 系统控件跟随；显式主色引用点走 LCThemeColor.accent）。
        .tint(czfThemeTint)
        .modifier(CZFTabBarNeverMinimizeModifier()) // czf884VideoAlign
        .modifier(CZFStatusBarDrawerRootModifier(hidden: czfStatusBarHidden))
        // czf883StatusDrawer: 根部并行拖动手势通道——内容短
        // 滚不动时（如 App 页只有 10 个 App）滚动偏移累计不到
        // 阈值，手指位移本身累计满 24pt 直接触发：往下拉藏、
        // 往上滑显、停下保持（锁存）。并行手势不拦滚动与点按。
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    if value.translation.height >= 24 {
                        if !czfStatusBarHidden {
                            withAnimation(.easeInOut(duration: 0.28)) { czfStatusBarHidden = true }
                        }
                    } else if value.translation.height <= -24 {
                        if czfStatusBarHidden {
                            withAnimation(.easeInOut(duration: 0.28)) { czfStatusBarHidden = false }
                        }
                    }
                }
        )
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CZFStatusBarDrawer"))) { note in
            guard let hidden = (note.object as? NSNumber)?.boolValue else { return }
            withAnimation(.easeInOut(duration: 0.28)) { czfStatusBarHidden = hidden }
        }
        .overlay(
            VStack {
                Spacer()
            }
        )
        // v175：底栏折叠成的小液体图标——挂在本层 overlay
        // 底部居中（原底栏位置），显示条件与底栏隐藏互为镜
        // 像（czfDockPillVisible）：只在 App 页、开关开、底栏
        // 处于收起态时出现；切到其他页签或关掉开关，底栏常
        // 驻、图标不出现。点它走与 App 页左滑同一个呼出出口
        // （czfShowDockTemporarily，3.5 秒计时照旧）。弹簧＋
        // 缩放淡入做出「折叠/展开」感，不自绘形变。
        .overlay(alignment: .bottom) {
            if czfDockPillVisible {
                CZFDockCollapsedPill {
                    czfShowDockTemporarily()
                }
                .padding(.bottom, 12)
                .transition(.scale(scale: 0.5, anchor: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.82), value: czfDockPillVisible)
        // 3.8.684（F3）：Tab 栏重点击感知桥——TabView 的 selection
        // 重选不触发 onChange，桥挂在 Tab 栏上观察点按（见文件尾
        // CZFTabBarTapObserver），重选当前 Tab 即发回顶通知。
        .background {
            CZFTabBarTapBridgeView(
                currentTab: { self.sharedModel.selectedTab },
                tabOrder: { DataManager.shared.model.multiLCStatus != 2 ? [.sources, .apps, .tweaks, .settings] : [.apps, .settings] }
            )
        }
        .onAppear {
            // czf884VideoAlign: 一次性迁移——旧默认开存下的 true
            // 让底栏折叠成底部「...」小胶囊（用户 02:51 圈图），
            // 视频里底栏是常驻玻璃标签栏。迁移关自动隐藏、
            // 网格改视频同款 4 列；之后用户在设置里改的为准。
            if !UserDefaults.standard.bool(forKey: "CZF884VideoAlign") {
                UserDefaults.standard.set(true, forKey: "CZF884VideoAlign")
                czfDockAutoHide = false
                UserDefaults.standard.set(4, forKey: "CZFAppGridColumns")
            }
            // 3.8.684（F3）：进页即挂一次 Tab 栏观察（桥的 makeUIView
            // 时 Tab 栏可能还没进窗口，onAppear 时再补挂一次）。
            CZFTabBarTapObserver.shared.attachIfNeeded()
            // 提前把多任务管理器建起来：全局手势识别器和 Darwin
            // 监听都在它的 init 里装配，懒到第一个 App 打开才建，
            // 刚进 LiveContainer 在主界面就滑不出面板（用户实测）。
            // 管理器是 iOS 16+ 类型，与 AppDelegate 部署插件同款守卫
            if #available(iOS 16.0, *) {
                _ = MultitaskDockManager.shared
                // 3.8.643（F2）：进页算一次运行中角标初值。
                czfRefreshRunningCount()
            }
            // 每次打开 App 通知源页自动刷新一次（节流在源页那边）
            NotificationCenter.default.post(name: Notification.Name("CZFRefreshSourcesRequest"), object: nil)
            // 定时备份/定时清理的到点检查：原来只挂在数据管理页
            // 的 onAppear 上，不去那页就永远不触发（审计发现）。
            // 改成打开 LiveContainer 就查，到没到点由各自的
            // 日期+时间守卫决定，静默执行不弹窗
            Task {
                await LCDataManagementView.runScheduledBackupIfDue()
                await LCDataManagementView.runScheduledCacheIfDue()
            }
        }
        // 3.8.643（F2）：坞表订阅挂在这里——窗口开关即回调重算角标。
        .background {
            if #available(iOS 16.0, *) {
                CZFRunningCountWatcher { czfRefreshRunningCount() }
            }
        }
        // v174：App 页左滑呼出底栏的通知入口——页签与开关的
        // 判定在本层做（不在 App 页或页签不对时不呼出），App
        // 页只负责认手势。
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CZFDockRevealRequest"))) { _ in
            guard sharedModel.selectedTab == .apps, czfDockAutoHide else { return }
            czfShowDockTemporarily()
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .active {
                // 3.8.684（F3）：回前台也补挂一次 Tab 栏观察（Tab 栏
                // 重建后旧手势跟着旧栏走，新栏要重新挂）。
                CZFTabBarTapObserver.shared.attachIfNeeded()
                // 3.8.643（F2）：切回前台也重算运行中角标——原生窗口
                // 模式下 App 开关不走坞表，watcher 收不到，靠回前台补一次。
                if #available(iOS 16.0, *) {
                    czfRefreshRunningCount()
                }
                // 优5（3.8.277）：定时备份/清理的到点检查原来只在
                // 冷打开时跑（onAppear）；从后台切回也查一次，
                // 恢复/导入改了定时后不用等下次冷打开。开关与
                // 时间都是现读，到没到点由各自的日期去重守卫决定，
                // 冷打开时 onAppear 与这路各跑一次不会重复执行。
                Task {
                    await LCDataManagementView.runScheduledBackupIfDue()
                    await LCDataManagementView.runScheduledCacheIfDue()
                }
            }
        }
        .downloadAlert(helper: downloadHelper)
        .environmentObject(downloadHelper)
        // #27：错误 alert 只在崩溃 sheet 没显示时弹——冷启动
        // crashReportShow 与 errorShow 可同时为真，alert 会被
        // sheet 盖住。派生 Binding：crash sheet 关掉后若
        // errorShow 仍为真，alert 再出现；用户关掉 alert 才清 errorShow。
        .alert("lc.common.error".loc, isPresented: Binding(
            get: { errorShow && !crashReportShow },
            set: { newValue in if !newValue { errorShow = false } }
        )){
            Button("lc.common.ok".loc, action: {
            })
            Button("lc.common.copy".loc, action: {
                copyError()
            })
        } message: {
            Text(errorInfo)
        }
        // 第十六版：经典启动失败提示——只在新收集到「无声没起来」
        // 记录时弹一次（记录本体在错误对照页可回看）；崩溃 sheet
        // 在场时让位（同 #27 口径），sheet 关掉后若还没关，本
        // alert 再出现。
        .alert("上次打开没起来", isPresented: Binding(
            get: { czfLaunchFailureShow && !crashReportShow },
            set: { newValue in if !newValue { czfLaunchFailureShow = false } }
        )) {
            Button("lc.common.ok".loc, action: {
                czfLaunchFailureShow = false
            })
        } message: {
            Text(czfLaunchFailureInfo)
        }
        .sheet(isPresented: $crashReportShow) {
            NavigationView {
                ScrollView {
                    Text(errorInfo)
                        .font(.footnote.monospaced())
                        .fixedSize(horizontal: false, vertical: false)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if #available(iOS 16.0, *) {
                            if let log = UserDefaults.lcShared().url(forKey: "LC32BitTranslationLayerLogFile") {
                                ShareLink(item: log)
                            } else {
                                ShareLink(item: errorInfo)
                            }
                        } else {
                            Button("lc.common.copy".loc) {
                                copyError()
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("lc.common.ok".loc, action: {
                            crashReportShow = false
                        })
                    }
                }
                .navigationTitle("lc.common.error".loc)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        // 3.8.416：坞面板直出设置页（主 App 代弹）——面板宿主是
        // 孤儿控制器，挂它身上的 .sheet 弹不出来（411/412/414
        // 三版全灭），addChild 还会崩；改走 SharedModel 触发器：
        // 面板只写 sharedModel.czfDirectPage/App/LoginOnly，
        // 根 TabView 在这里弹 sheet（根控制器是正经
        // rootViewController，能弹）。内容与面板旧 sheet 同款
        // （NavigationView 包 destinationView，左上“关闭”）。
        // 关 sheet 清触发器（关闭按钮与下滑关行为一致），下次
        // 点按才能再触发（值不变 SwiftUI 不重弹）。
        .sheet(item: $sharedModel.czfDirectPage, onDismiss: {
            sharedModel.czfDirectApp = nil
            sharedModel.czfDirectLoginOnly = nil
        }) { page in
            NavigationView {
                page.destinationView(forDirectBackupApp: sharedModel.czfDirectApp, preselectedLoginOnly: sharedModel.czfDirectLoginOnly)
                    .navigationTitle(page.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") {
                                sharedModel.czfDirectPage = nil
                                sharedModel.czfDirectApp = nil
                                sharedModel.czfDirectLoginOnly = nil
                            }
                        }
                    }
            }
        }
        .task {
            closeDuplicatedWindow()
            checkLastLaunchError()
            checkLaunchFailureRecord()
            checkTeamId()
            checkAndSaveBundleId()
            checkGetTaskAllow()
            checkPrivateContainerBookmark()
        }
        .task {
            // 3.8.666（B-1）：启动自动续——上次下载被杀/失败后留下的
            // 可自动续记录（用户主动取消的不在内），冷启动时续上下去；
            // 每冷启动只试一次（DownloadHelper 内静态旗），正在下载
            // 时不插队。下载弹窗照常弹，进度从断点续爬。
            await downloadHelper.czfAutoResumeInterruptedIfNeeded()
        }
        .onReceive(pub) { out in
            if let scene1 = sceneDelegate.window?.windowScene, let scene2 = out.object as? UIWindowScene, scene1 == scene2 {
                if shouldToggleMainWindowOpen {
                    DataManager.shared.model.mainWindowOpened = false
                }
            }
        }
        .onOpenURL { url in
            dispatchURL(url: url)
        }
    }
    
    func dispatchURL(url: URL) {
        repeat {
            if url.isFileURL {
                sharedModel.selectedTab = .apps
                break
            }
            if url.scheme?.lowercased() == "sidestore" {
                sharedModel.selectedTab = .apps
                break
            }
            
            guard let host = url.host?.lowercased() else {
                // 第三批低 #47：无 host 的链接原来静默丢弃，弹一次提示。
                errorInfo = "无法识别的链接"
                errorShow = true
                return
            }

            // R-5：host 是设置页标识（backupall 等）时直接走
            // czfDirectPage 直出 sheet（与面板 openSettingsPage
            // 同款出口，LCTabView 监听弹 sheet），不写 deepLink；
            // 原先落 default 弹“无法识别的链接”，设置页的
            // deepLinkSettingsPage 分支已死、一并删掉。
            if let page = CZFSettingsPage(rawValue: host) {
                sharedModel.czfDirectPage = page
                return
            }

            switch host {
            case "livecontainer-launch", "install", "open-web-page", "open-url":
                sharedModel.selectedTab = .apps
            case "certificate":
                sharedModel.selectedTab = .settings
            case "source":
                // S-2/R-7：副 LC（multiLCStatus == 2）没有源 Tab，
                // App 页 handleURL 也没有 source 分支，写进 deepLink
                // 只会被静默丢掉；直接弹错，不写 deepLink。
                if DataManager.shared.model.multiLCStatus == 2 {
                    errorInfo = "副 LC 不支持添加源，请在主 LC 里打开"
                    errorShow = true
                    return
                }
                sharedModel.selectedTab = .sources
            default:
                // 第三批低 #47：未知 host 原来静默丢弃，弹一次提示。
                errorInfo = "无法识别的链接：\(url.absoluteString)"
                errorShow = true
                return
            }
            
        } while(false)

        // 第三批低 #53：deepLink 原是单值槽，第二条链接会覆盖
        // 第一条。槽空着直接写，有链接在等就排队；消费方置 nil
        // 时 SharedModel.didSet 递补下一条。
        if sharedModel.deepLink == nil {
            sharedModel.deepLink = url
        } else {
            sharedModel.deepLinkQueue.append(url)
        }
    }
    
    func closeDuplicatedWindow() {
        if let session = sceneDelegate.window?.windowScene?.session, DataManager.shared.model.mainWindowOpened {
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil) { e in
                print(e)
            }
        } else {
            shouldToggleMainWindowOpen = true
        }
        DataManager.shared.model.mainWindowOpened = true
    }
    
    func checkLastLaunchError() {
        var errorStr = UserDefaults.standard.string(forKey: "error")
        
        if errorStr == nil && UserDefaults.standard.bool(forKey: "SigningInProgress") {
            errorStr = "lc.signer.crashDuringSignErr".loc
            UserDefaults.standard.removeObject(forKey: "SigningInProgress")
        }
        
        guard let errorStr else {
            return
        }
        UserDefaults.standard.removeObject(forKey: "error")
        errorInfo = errorStr
        crashReportShow = true
    }

    /// 第十六版：经典模式启动失败留痕的冷启动收集。必须紧跟
    /// checkLastLaunchError 之后跑——errorInfo 此时正是它刚消费
    /// 的 error 原文（后面的 checkTeamId 等也会写 errorInfo，
    /// 晚了就分不清）。待确认标记还在 = 上次经典打开的 App 没
    /// 能进 main：转成一条持久记录（错误对照页顶部可回看、
    /// 可清）。本次已有 error 原文、既有崩溃 sheet 会告知用户
    /// 时只留痕不重复弹；没有原文（无声闪退、以前完全无提示
    /// 的那类）才补一句人话弹窗。
    func checkLaunchFailureRecord() {
        let lastError = errorInfo.isEmpty ? nil : errorInfo
        guard let record = CZFLaunchFailureLog.collectAtHostLaunch(lastError: lastError) else {
            return
        }
        if lastError == nil {
            czfLaunchFailureInfo = CZFLaunchFailureLog.noticeText(for: record)
            czfLaunchFailureShow = true
        }
    }

    
    func copyError() {
        UIPasteboard.general.string = errorInfo
    }
    
    func checkTeamId() {
        if let certificateTeamId = UserDefaults.standard.string(forKey: "LCCertificateTeamId") {
            if DataManager.shared.model.multiLCStatus != 2 {
                return
            }
            
            guard let primaryLCTeamId = Bundle.main.infoDictionary?["PrimaryLiveContainerTeamId"] as? String else {
                print("Unable to find PrimaryLiveContainerTeamId")
                return
            }
            if certificateTeamId != primaryLCTeamId {
                errorInfo = "lc.settings.multiLC.teamIdMismatch".loc
                errorShow = true
                return
            }
            return
        }
        
        guard let currentTeamId = LCSharedUtils.teamIdentifier() else {
            print("Failed to determine team id.")
            return
        }
        
        if DataManager.shared.model.multiLCStatus == 2 {
            guard let primaryLCTeamId = Bundle.main.infoDictionary?["PrimaryLiveContainerTeamId"] as? String else {
                print("Unable to find PrimaryLiveContainerTeamId")
                return
            }
            if currentTeamId != primaryLCTeamId {
                errorInfo = "lc.settings.multiLC.teamIdMismatch".loc
                errorShow = true
                return
            }
        }
        UserDefaults.standard.set(currentTeamId, forKey: "LCCertificateTeamId")
    }
    
    func checkAndSaveBundleId() {
        if DataManager.shared.model.multiLCStatus == 2 {
            let scheme = UserDefaults.lcAppUrlScheme() ?? ""
            LCUtils.appGroupUserDefault.set(Bundle.main.bundleIdentifier, forKey: "LCBundleID.\(scheme)")
        }
        
        if UserDefaults.standard.bool(forKey: "LCBundleIdChecked") {
            return
        }
        
        let task = SecTaskCreateFromSelf(nil)
        guard let value = SecTaskCopyValueForEntitlement(task, "application-identifier" as CFString, nil), let appIdentifier = value.takeRetainedValue() as? String else {
            errorInfo = "无法读取 application-identifier"
            errorShow = true
            return
        }
        
        guard let bundleId = Bundle.main.bundleIdentifier else {
            return
        }
        
        var correctBundleId = ""
        if appIdentifier.count > 11 {
            let startIndex = appIdentifier.index(appIdentifier.startIndex, offsetBy: 11)
            correctBundleId = String(appIdentifier[startIndex...])
        }
        
        if(bundleId != correctBundleId) {
            errorInfo = "lc.settings.bundleIdMismatch %@ %@".localizeWithFormat(bundleId, correctBundleId)
            errorShow = true
        }
        UserDefaults.standard.set(true, forKey: "LCBundleIdChecked")
    }
    
    func checkGetTaskAllow() {
        let task = SecTaskCreateFromSelf(nil)
        guard let value = SecTaskCopyValueForEntitlement(task, "get-task-allow" as CFString, nil), (value.takeRetainedValue() as? NSNumber)?.boolValue ?? false else {
            errorInfo = "lc.settings.notDevCert".loc
            errorShow = true
            return
        }
    }
    
    func checkPrivateContainerBookmark() {
        if sharedModel.multiLCStatus == 2 {
            return
        }
        if LCUtils.appGroupUserDefault.object(forKey: "LCLaunchExtensionPrivateDocBookmark") != nil {
            return
        }
        
        guard let bookmark = LCUtils.bookmark(for: LCPath.docPath) else {
            errorInfo = "无法为 Documents 文件夹创建书签"
            errorShow = true
            return
        }
        LCUtils.appGroupUserDefault.set(bookmark, forKey: "LCLaunchExtensionPrivateDocBookmark")
    }

    // 3.8.643（F2）：运行中数量重算——判据复用 czfIsRunningInDock
    //（坞表 + isUsing 回落），范围是可见 + 隐藏区（Shared.swift
    // :165/167 皆 @Published）；MultitaskDockManager 与判据皆 16+，
    // 本函数标 @available，调用方用 if #available 包（472 同款：
    // 只包调用方不够，被调函数本身也要标）。
    @available(iOS 16.0, *)
    private func czfRefreshRunningCount() {
        czfRunningCount = (sharedModel.apps + sharedModel.hiddenApps).filter { LCAppModel.czfIsRunningInDock(app: $0) }.count
    }
}

// 3.8.643（F2）：“App”标签运行中数量角标的坞表订阅——照抄
// CZFRunningFilterWatcher（LCAppListView.swift:141）：@ObservedObject
// 订 MultitaskDockManager.shared.apps，appUUID 集合一变就回调重算；
// MultitaskDockManager 是 16+ 类型，本结构体标 @available，
// 调用方用 if #available 包（与 CZFRunningDot 同款门控）；
// 16 以下无多任务、无角标，自然缺席。
@available(iOS 16.0, *)
private struct CZFRunningCountWatcher: View {
    @ObservedObject private var dockManager = MultitaskDockManager.shared
    var onRunningChanged: () -> Void

    var body: some View {
        Color.clear
            .onChange(of: dockManager.apps.map { $0.appUUID }) { _ in onRunningChanged() }
    }
}

// 3.8.684（F3）：Tab 栏重点击感知——TabView 的 selection 值重选
// 不触发 onChange，SwiftUI 没有重点击回调；也不替换
// UITabBarController 的 delegate（SwiftUI 自己用它同步 selection，
// 替换会断掉选中同步）。只在 UITabBar 上挂一个观察用的
// UITapGestureRecognizer（cancelsTouchesInView = false，不拦点按、
// 不改选中），按落点算出第几个 Tab，与当前选中比对，一致即发
// CZFScrollCurrentTabToTop 通知（object = 被点的 Tab）；各页收到
// 后自己滚到顶。按钮按 x 排序认位置，认不到按钮时按 items 数等分算。
// iOS 15 可用，无新 API；只读视图层级，不调私有 API。
private final class CZFTabBarTapObserver: NSObject, UIGestureRecognizerDelegate {
    static let shared = CZFTabBarTapObserver()
    var currentTab: () -> LCTabIdentifier = { .apps }
    var tabOrder: () -> [LCTabIdentifier] = { [.sources, .apps, .tweaks, .settings] }
    private var attachedTabBars: [ObjectIdentifier] = []

    func attachIfNeeded() {
        guard let tabBar = Self.findTabBar() else { return }
        let id = ObjectIdentifier(tabBar)
        guard !attachedTabBars.contains(id) else { return }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tabBarTapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        tabBar.addGestureRecognizer(tap)
        attachedTabBars.append(id)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func tabBarTapped(_ gesture: UITapGestureRecognizer) {
        guard let tabBar = gesture.view as? UITabBar else { return }
        let point = gesture.location(in: tabBar)
        let order = tabOrder()
        guard !order.isEmpty else { return }
        let buttons = tabBar.subviews
            .filter { String(describing: type(of: $0)).contains("UITabBarButton") }
            .sorted { $0.frame.minX < $1.frame.minX }
        let index: Int
        if buttons.count == order.count {
            guard let hit = buttons.firstIndex(where: { $0.frame.contains(point) }) else { return }
            index = hit
        } else if let count = tabBar.items?.count, count > 0 {
            index = min(max(Int(point.x / (tabBar.bounds.width / CGFloat(count))), 0), count - 1)
        } else {
            return
        }
        guard order.indices.contains(index), order[index] == currentTab() else { return }
        NotificationCenter.default.post(name: Notification.Name("CZFScrollCurrentTabToTop"), object: order[index])
    }

    private static func findTabBar() -> UITabBar? {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if let bar = findTabBar(in: window) { return bar }
            }
        }
        return nil
    }

    private static func findTabBar(in view: UIView) -> UITabBar? {
        if let bar = view as? UITabBar { return bar }
        for subview in view.subviews {
            if let bar = findTabBar(in: subview) { return bar }
        }
        return nil
    }
}

// 3.8.684（F3）：Tab 栏观察桥——无界面，只在创建/更新时把
// 当前 Tab 与 Tab 顺序交给观察器、补挂手势；Tab 栏重建后由
// LCTabView 的 onAppear / 回前台再补挂。
private struct CZFTabBarTapBridgeView: UIViewRepresentable {
    var currentTab: () -> LCTabIdentifier
    var tabOrder: () -> [LCTabIdentifier]

    func makeUIView(context: Context) -> UIView {
        CZFTabBarTapObserver.shared.currentTab = currentTab
        CZFTabBarTapObserver.shared.tabOrder = tabOrder
        CZFTabBarTapObserver.shared.attachIfNeeded()
        return UIView()
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        CZFTabBarTapObserver.shared.currentTab = currentTab
        CZFTabBarTapObserver.shared.tabOrder = tabOrder
        CZFTabBarTapObserver.shared.attachIfNeeded()
    }
}
