//
//  MultitaskAppWindow.swift
//  LiveContainer
//
//  Created by s s on 2025/5/17.
//
import SwiftUI

@available(iOS 16.1, *)
struct MultitaskAppInfo {
    var displayName: String
    var dataUUID: String
    var bundleId: String
    
    init(displayName: String, dataUUID: String, bundleId: String) {
        self.displayName = displayName
        self.dataUUID = dataUUID
        self.bundleId = bundleId
    }
}

@available(iOS 16.1, *)
@objc class MultitaskWindowManager: NSObject {
    @Environment(\.openWindow) static var openWindow
    static var appDict: [String: MultitaskAppInfo] = [:]
    
    @objc class func openAppWindow(displayName: String, dataUUID: String, bundleId: String, pidCallback: ((NSNumber, Error?) -> Void)?) {
        DataManager.shared.model.enableMultipleWindow = true
        if let pidCallback {
            DataManager.shared.model.pidCallbacks[dataUUID] = pidCallback
        }
        appDict[dataUUID] = MultitaskAppInfo(displayName: displayName, dataUUID: dataUUID, bundleId: bundleId)
        openWindow(id: "appView", value: dataUUID)
    }
    
    @objc class func openExistingAppWindow(dataUUID: String) -> Bool {
        for a in appDict {
            if a.value.dataUUID == dataUUID {
                openWindow(id: "appView", value: a.key)
                return true
            }
        }
        return false
    }
}

@available(iOS 16.1, *)
struct AppSceneViewSwiftUI: UIViewControllerRepresentable {
    @Binding var show: Bool
    // czf890BarUnify: 顶栏采样要够到客场景 VC。
    var onSceneVCReady: ((AppSceneViewController) -> Void)? = nil
    let bundleId: String
    let dataUUID: String
    let initSize: CGSize
    let onAppInitialize: (Int32, Error?) -> Void
    
    class Coordinator: NSObject, AppSceneViewControllerDelegate {
        let onExit: () -> Void
        let onAppInitialize: (Int32, Error?) -> Void
        init(onAppInitialize: @escaping (Int32, Error?) -> Void, onExit: @escaping () -> Void) {
            self.onAppInitialize = onAppInitialize
            self.onExit = onExit
        }
        
        func appSceneVCAppDidExit(_: AppSceneViewController!) {
            onExit()
        }
        
        func appSceneVC(_ vc: AppSceneViewController!, didInitializeWithError error: (any Error)!) {
            DispatchQueue.main.async {
                (vc.view.window?.windowScene?.statusBarManager as? LCStatusBarManager)?.nativeWindowViewController = vc
            }
            onAppInitialize(vc.pid, error)
        }
        
        func appSceneVCWillActivateScene(_ vc: AppSceneViewController!) {
            vc.updateSettings { settings in
                guard let settings else { return }
                let defaultInsets = vc.view.window?.safeAreaInsets ?? .zero
                settings.peripheryInsets = defaultInsets
                settings.safeAreaInsetsPortrait = defaultInsets
                settings.deviceOrientation = UIDevice.current.orientation
                settings.setInterfaceOrientation(UIApplication.shared.statusBarOrientation)
                if(settings.interfaceOrientation().isLandscape) {
                    settings.setFrame(CGRect(x: 0, y: 0, width: vc.view.frame.size.height, height: vc.view.frame.size.width))
                } else {
                    settings.setFrame(CGRect(x: 0, y: 0, width: vc.view.frame.size.width, height: vc.view.frame.size.height))
                }
            }
            // fix live resize
            vc.contentView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
        
        func appSceneVC(_ vc: AppSceneViewController!, didUpdateFrom settings: UIMutableApplicationSceneSettings!, transitionContext context: Any!, lifecycleActionType actionType: UInt32) {
            settings.interruptionPolicy = 0
            //settings.peripheryInsets = vc.view.window?.safeAreaInsets ?? .zero
            vc.presenter.scene.updateSettings(settings, withTransitionContext: context, completion: nil)
            // Not sure what actionType 2 is, but it's only set when this scene enters foreground, so we can pass URL scheme here
            if actionType == 2, let launchUrl = UserDefaults.standard.string(forKey: "launchAppUrlScheme") {
                UserDefaults.standard.removeObject(forKey: "launchAppUrlScheme")
                vc.openURLScheme(launchUrl)
            }
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(onAppInitialize: onAppInitialize, onExit: {
            show = false
            // 3.8.555（L228）：客进程退出时也摘条目——场景还活着
            // （终止屏），但 App 已经不在跑；只靠 disconnect 钩子，
            // 条目要残留到用户关场景。removeRunningApp 幂等，两处
            // 各调一次无害。本结构体没有 appInfo，只有 dataUUID。
            MultitaskDockManager.shared.removeRunningApp(dataUUID)
        })
    }
    
    func makeUIViewController(context: Context) -> UIViewController {
        guard let vc = AppSceneViewController(bundleId: bundleId, dataUUID: dataUUID, delegate: context.coordinator) else {
            return UIViewController()
        }
        if let onSceneVCReady {
            DispatchQueue.main.async { onSceneVCReady(vc) }
        }
        return vc
    }
    
    func updateUIViewController(_ vc: UIViewController, context _: Context) {
        if let vc = vc as? AppSceneViewController {
            if !show {
                vc.terminate()
            }
        }
    }
}

@available(iOS 16.1, *)
struct MultitaskAppWindow: View {
    @State var show = true
    @State var pid = 0
    @State var appInfo: MultitaskAppInfo? = nil
    @State var errorMessage: String? = nil
    @State private var hasScheduledAutoClose = false
    @State private var didRequestManualClose = false
    @State private var czfNativeMaximized = true
    @State private var czfNativeBarHidden = false // czf900Fullscreen
    // czf890BarUnify: 原生窗顶栏与客顶同色（886 只修了虚拟窗，
    // 原生窗灰玻璃压深壁纸三层断色，真机截图证）。采样客顶边
    // 色涂状态条+标题栏，采不到用客样式兜底色。
    @State private var czfSceneVC: AppSceneViewController? = nil
    @State private var czfBarColor: Color? = nil
    @State private var czfBarIsLight = false
    @State private var czfBarResumeToken = 0 // czf894Smooth
    @State private var czfBarColorIsReal = false // czf896BarColor
    @EnvironmentObject var sceneDelegate: SceneDelegate
    @Environment(\.openWindow) var openWindow
    @AppStorage("LCMultitaskMode", store: LCUtils.appGroupUserDefault) var multitaskMode: MultitaskMode = .virtualWindow
    @AppStorage("LCSkipTerminatedScreen", store: LCUtils.appGroupUserDefault) var skipTerminatedScreen = false
    let pub = NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)
    // 3.8.555（L228）：原生窗口关窗信号——管理器发、本场景收
    let closePub = NotificationCenter.default.publisher(for: .czfCloseNativeWindow)
    init(id: String) {
        guard let appInfo = MultitaskWindowManager.appDict[id] else {
            return
        }
        _appInfo = State(initialValue: appInfo)
    }
    
    var body: some View {
        let isVirtualWindowMode = multitaskMode == .virtualWindow
        if show, let appInfo {
            GeometryReader { geometry in
                AppSceneViewSwiftUI(show: $show, onSceneVCReady: { vc in czfSceneVC = vc }, bundleId: appInfo.bundleId, dataUUID: appInfo.dataUUID, initSize: geometry.size,
                                    onAppInitialize: { pid, error in
                    DispatchQueue.main.async {
                        if error == nil {
                            self.pid = Int(pid)
                        } else {
                            self.errorMessage = error?.localizedDescription
                        }
                        // 按 dataUUID 取回自己的回调，各回各的 continuation；
                        // 取完即删，免得下次初始化又调到旧的。
                        if let cb = DataManager.shared.model.pidCallbacks.removeValue(forKey: appInfo.dataUUID) {
                            cb(NSNumber(value: pid), error)
                        }
                    }
                })
                .background(.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .ignoresSafeArea(.all, edges: .all)
            // czf879NativeBarSafeArea: 877 顶栏贴屏幕最顶，压在状态栏/
            // 灵动岛底下，三钮点按被状态栏吞；改避开安全区顶距。
            .overlay(alignment: .top) {
                if multitaskMode == .nativeWindow {
                    // czf890BarUnify: 背景盖满状态条+标题栏同涂一色，
                    // 不再状态区壁纸/标题栏灰/客浅底三层断开。
                    // czf900Fullscreen: 藏栏真全屏时只留右上浮钮找回
                    Group {
                    if czfNativeBarHidden {
                        HStack {
                            Spacer()
                            Button { czfNativeBarHidden = false } label: {
                                Image(systemName: "arrow.down.right.and.arrow.up.left.circle")
                                    .font(.system(size: 20, weight: .medium))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("显示窗口栏")
                        }
                        .padding(.top, sceneDelegate.window?.safeAreaInsets.top ?? 0)
                        .padding(.trailing, 10)
                    } else {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: sceneDelegate.window?.safeAreaInsets.top ?? 0)
                        czfNativeWindowBar(appInfo: appInfo)
                    }
                    .background((czfBarColor ?? Color(.systemGroupedBackground)).opacity(0.88)) // czf902TopBar 半透明跟客顶色, 不再实色黑带
                    }
                    }
                    .task(id: czfBarResumeToken) { await czfBarColorLoop() }
                    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                        czfBarResumeToken += 1 // czf894Smooth 回前台续采
                    }
                }
            }
            .navigationTitle(Text("\(appInfo.displayName) - \(String(pid))"))
            .onReceive(pub) { out in
                if let scene1 = sceneDelegate.window?.windowScene, let scene2 = out.object as? UIWindowScene, scene1 == scene2 {
                    show = false
                    // 3.8.555（L228）：场景销毁时摘坞条目——原生条目没有
                    // view，removeRunningApp 仅有的两个调用点（Decorated
                    // 退出回调、C4 死窗清理）都够不到它，条目原来永久残留、
                    // 幽灵图标一直挂着，VPN 自动停也不触发。
                    MultitaskDockManager.shared.removeRunningApp(appInfo.dataUUID)
                }
            }
            .onReceive(closePub) { note in
                // 3.8.555（L228）：管理器关窗信号——原生场景只能自己
                // 销毁（requestSceneDestruction），管理器够不到场景；
                // uuid 对上才关，别家场景不动。关后 disconnect 钩子
                // 摘条目（同上）。语义与虚拟窗 closeWindow 一致。
                guard (note.userInfo?["appUUID"] as? String) == appInfo.dataUUID else { return }
                requestSceneDestruction(isManual: true)
            }
            
        } else if skipTerminatedScreen && isVirtualWindowMode, appInfo != nil {
            Color.clear
                .ignoresSafeArea(.all, edges: .all)
                .onAppear {
                    guard !didRequestManualClose else { return }
                    if let appInfo {
                        MultitaskRelaunchManager.scheduleRelaunchIfNeeded(bundleId: appInfo.bundleId, dataUUID: appInfo.dataUUID, isManualTermination: false)
                    }
                    if !hasScheduledAutoClose {
                        hasScheduledAutoClose = true
                        DispatchQueue.main.async {
                            requestSceneDestruction(isManual: false)
                        }
                    }
                }
        } else {
            VStack {
                Text("lc.multitaskAppWindow.appTerminated".loc)
                    .font(.largeTitle)
                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(.body, design: .monospaced))
                    Button("lc.common.copy".loc) {
                        UIPasteboard.general.string = errorMessage
                        requestSceneDestruction(isManual: true)
                    }
                    .buttonStyle(.bordered)
                }
                Button("lc.common.close".loc) {
                    requestSceneDestruction(isManual: true)
                }
                .buttonStyle(.bordered)
            }.onAppear {
                // appInfo == nil indicates this is the first scene opened in this launch. We don't want this so we open lc's main scene and close this view
                // however lc's main view may already be starting in another scene so we wait a bit before opening the main view
                // also we have to keep the view open for a little bit otherwise lc will be killed by iOS
                if appInfo == nil {
                    if DataManager.shared.model.mainWindowOpened {
                        requestSceneDestruction()
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            if !DataManager.shared.model.mainWindowOpened {
                                openWindow(id: "Main")
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                requestSceneDestruction()
                            }
                        }
                    }
                }
            }
        }
    }
    
    // czf890BarUnify: 1 秒采一次客顶边色（标题栏下方 4pt 处），
    // 色变才落；采不到先落兜底色、之后采到真色再换。
    private func czfBarColorLoop() async {
        // czf891Smooth: 首采延后 0.7s 避开打开动画/客首帧；
        // 前 6 采 1.2s 间隔跟色，之后 6s 低频（890 每 1s 整窗
        // 快照+无条件写 @State 重渲染，打开期抢主线程）。
        try? await Task.sleep(nanoseconds: 700_000_000)
        var samples = 0
        var stable = 0
        while !Task.isCancelled {
            // czf894Smooth: 连续 3 采同色停环（892 每 6 秒永远
            // 整窗快照）；回前台 token 变、task 重跑续采。
            // czf896BarColor: 兜底色不计稳定（同虚拟窗），采到
            // 真色且连稳 3 次才停；总采封顶防永远快照。
            if czfRefreshBarColor() { stable = 0 } else if czfBarColorIsReal { stable += 1 }
            if stable >= 3 || samples >= 40 { return }
            samples += 1
            try? await Task.sleep(nanoseconds: samples < 6 ? 1_200_000_000 : 6_000_000_000)
        }
    }
    @discardableResult
    private func czfRefreshBarColor() -> Bool {
        guard let vc = czfSceneVC else { return false }
        let safeTop = sceneDelegate.window?.safeAreaInsets.top ?? 0
        let sampled = vc.czfSampleGuestTopColor(atWindowY: safeTop + 44 + 4)
        if sampled != nil { czfBarColorIsReal = true }
        let color = sampled ?? (czfBarColor == nil ? vc.czfGuestFallbackBarColor() : nil)
        guard let color else { return false }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        // czf891Smooth: 色未变不写 @State、不刷状态栏（890 每秒
        // 无条件写，整窗 SwiftUI 重渲染一遍）。
        if let old = vc.czfBarUnifiedColor {
            var orr: CGFloat = 0, og: CGFloat = 0, ob: CGFloat = 0, oa: CGFloat = 0
            old.getRed(&orr, green: &og, blue: &ob, alpha: &oa)
            if abs(orr - r) < 0.01 && abs(og - g) < 0.01 && abs(ob - b) < 0.01 { return false }
        }
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        vc.czfBarUnifiedColor = color
        vc.setNeedsStatusBarAppearanceUpdate()
        czfBarIsLight = lum > 0.6
        czfBarColor = Color(color)
        return true
    }

    @ViewBuilder
    private func czfNativeWindowBar(appInfo: MultitaskAppInfo) -> some View {
        let fg: Color = czfBarIsLight ? Color(white: 0.15) : .white
        HStack(spacing: 2) {
            Text(appInfo.displayName).font(.headline).lineLimit(1).foregroundStyle(fg)
            Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(fg.opacity(0.6))
            Spacer()
            czfNativeBarButton("minus.circle", "最小化") {
                // 最小化：回主窗口，客场景留活；App 列表点它走 openExisting 回来。
                openWindow(id: "Main")
            }
            czfNativeBarButton("arrow.up.left.and.arrow.down.right.circle",
                               czfNativeMaximized ? "全屏" : "最大化") {
                // czf900NativeFS: 已最大化再点放大=藏栏真全屏不反还原
                if czfNativeMaximized {
                    czfNativeBarHidden = true
                } else {
                    czfNativeMaximized = true
                    czfRequestNativeGeometry(maximized: true)
                }
            }
            czfNativeBarButton("xmark.circle", "关闭窗口") {
                // czf879StatusTapStale: 关窗即摘状态栏转发目标，不吞回顶。
                (sceneDelegate.window?.windowScene?.statusBarManager as? LCStatusBarManager)?.nativeWindowViewController = nil
                show = false // updateUIViewController 里 terminate 客进程
                MultitaskDockManager.shared.removeRunningApp(appInfo.dataUUID)
                requestSceneDestruction(isManual: true)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        // czf890BarUnify: 背景由外层状态条+标题栏共用实色涂，
        // 这里不再叠灰玻璃材质。
    }

    private func czfNativeBarButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .foregroundStyle(czfBarIsLight ? Color(white: 0.15) : .white)
                .frame(width: 36, height: 44) // czf902TopBar 小紧凑
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private func czfRequestNativeGeometry(maximized: Bool) {
        // 原生窗尺寸归系统管（iPad 可调、iPhone 全屏）：发几何请求，
        // 系统批不批以真机为准，不假装已缩放。
        guard let scene = sceneDelegate.window?.windowScene else { return }
        let screen = scene.screen.bounds.size
        let size = maximized ? screen : CGSize(width: screen.width * 0.72, height: screen.height * 0.72)
        if #available(iOS 16.0, *) {
            let restrictions = scene.sizeRestrictions
            restrictions?.minimumSize = size
            restrictions?.maximumSize = size
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                restrictions?.minimumSize = CGSize(width: 320, height: 320)
                restrictions?.maximumSize = screen
            }
        }
    }

    private func requestSceneDestruction(isManual: Bool = false) {
        if isManual {
            didRequestManualClose = true
        }
        guard let session = sceneDelegate.window?.windowScene?.session else { return }
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil) { error in
            print(error)
        }
    }
}

@objcMembers
class MultitaskRelaunchManager: NSObject {
    private static var pendingKeys: Set<String> = []
    private static let pendingLock = NSLock()
    
    static func scheduleRelaunchIfNeeded(bundleId: String, dataUUID: String, isManualTermination: Bool) {
        let defaults = LCUtils.appGroupUserDefault
        let multitaskMode = MultitaskMode(rawValue: defaults.integer(forKey: "LCMultitaskMode")) ?? .virtualWindow
        guard defaults.bool(forKey: "LCSkipTerminatedScreen"),
              defaults.bool(forKey: "LCRestartTerminatedApp"),
              multitaskMode == .virtualWindow,
              !isManualTermination else { return }
        
        let key = "\(bundleId)#\(dataUUID)"
        // L350-1：先记这次退出——短命运行才算失败（见下面 czfRecordRelaunchExit）。
        czfRecordRelaunchExit(key: key)
        // L350-1 熔断检查——见下面 czfRelaunchBreakerAllows。
        guard czfRelaunchBreakerAllows(key: key) else { return }
        guard markPendingIfNeeded(key: key) else { return }
        
        Task {
            defer { clearPending(key: key) }
            try? await Task.sleep(nanoseconds: 500_000_000)
            await relaunchApp(bundleId: bundleId, dataUUID: dataUUID)
        }
    }
    
    private static func markPendingIfNeeded(key: String) -> Bool {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        if pendingKeys.contains(key) {
            return false
        }
        pendingKeys.insert(key)
        return true
    }
    
    private static func clearPending(key: String) {
        pendingLock.lock()
        pendingKeys.remove(key)
        pendingLock.unlock()
    }

    // 3.8.574（L350-1）：连续失败熔断——runApp 的 continuation 在客端
    // 初始化完成时就恢复（PID 回调在 onAppInitialize 里取走，M:1313/
    // :1363），初始化完、几秒后才崩的客 App，每次重起都记“成功”、
    // 计数永远清零，熔断永不触发；2 秒节流也只拦“刚启动过”的重起
    // （lastLaunched 只在启动成功时才写，M:1394）。唯一能看见循环
    // 的地方是退出点：短命运行（60 秒内退出）记一次，满 3 次停
    // 10 分钟，期间退出不再重起；10 分钟后下次退出再试一次（自愈）；
    // 跑满 60 秒的退出清零。没戳（手动启动的 App）不记不罚，下次
    // 重起成功才开始戳。只在 pendingLock 下碰，与 pendingKeys 同锁。
    private static var failedRelaunchCounts: [String: Int] = [:]
    private static var lastRelaunchFailedAt: [String: Date] = [:]
    private static var lastRelaunchStartedAt: [String: Date] = [:]
    private static let czfRelaunchMaxConsecutiveFailures = 3
    private static let czfRelaunchCooldownSeconds: TimeInterval = 600
    private static let czfRelaunchShortLivedSeconds: TimeInterval = 60

    private static func czfRelaunchBreakerAllows(key: String) -> Bool {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        let count = failedRelaunchCounts[key] ?? 0
        guard count >= czfRelaunchMaxConsecutiveFailures else { return true }
        if let last = lastRelaunchFailedAt[key], Date().timeIntervalSince(last) < czfRelaunchCooldownSeconds {
            return false
        }
        failedRelaunchCounts.removeValue(forKey: key)
        lastRelaunchFailedAt.removeValue(forKey: key)
        return true
    }

    private static func czfRecordRelaunchExit(key: String) {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        guard let startedAt = lastRelaunchStartedAt[key] else { return }
        lastRelaunchStartedAt.removeValue(forKey: key)
        if Date().timeIntervalSince(startedAt) < czfRelaunchShortLivedSeconds {
            failedRelaunchCounts[key] = (failedRelaunchCounts[key] ?? 0) + 1
            lastRelaunchFailedAt[key] = Date()
        } else {
            failedRelaunchCounts.removeValue(forKey: key)
            lastRelaunchFailedAt.removeValue(forKey: key)
        }
    }
    
    private static func relaunchApp(bundleId: String, dataUUID: String) async {
        // 3.8.569（L324-1）：lastLaunched 的 getter 只读 _info（LCAppInfo.m:1034-1035），NSMutableDictionary 不是线程安全的；写方 L72 已收回主线程（M:1394），但这里节流读在裸 Task 执行器上——lookup 只包了 MainActor.run，guard 第二条件在 run 外面算，读-写并发可能崩（L233-1 同款；L72 注释称此处读在 MainActor.run 内是旧数，HEAD 版就已在外面）。一次 MainActor.run 取齐 model + lastLaunched（K2:3188 / M:319 元组同款）。
        guard let (appModel, lastLaunched) = await MainActor.run(body: { () -> (LCAppModel, Date?)? in
            guard let model = lookupAppModel(bundleId: bundleId) else { return nil }
            return (model, model.appInfo.lastLaunched)
        }),
              // 3.8.559（L250-1）：lastLaunched 是没标 nullability 的
              // ObjC 属性（LCAppInfo.h:51），Swift 里是 Date!；getter
              // 只读 _info（LCAppInfo.m:1034-1035），从没成功启动过
              // 的 App 读出来是 nil——runApp 只在末尾 czfDidLaunch
              // 时才写（M:1377-1379），客端初始化失败/30 秒超时抛
              // 错时根本到不了那行。首启失败又开着“跳过终止屏 +
              // 重启已终止”时，这里直接对 nil 解包闪退（L248 第 16
              // 条“每次启动都写、trap 不可达”只对成功路成立）。
              // nil = 没成功启动过、无“刚启动过”可节流，放行重起；
              // 最近启动排序（LCAppSortManager:292/:299）同款认 nil。
              (lastLaunched?.distance(to: .now) ?? .infinity) > 2
        else {
            return
        }
        
        do {
            // 3.8.558（L242-1）：内置 SideStore 走 openSideStore 同款
            // override 再起——见 lookupAppModel 注释；普通 App 不动。
            if appModel.appInfo is BuiltInSideStoreAppInfo {
                try await appModel.runApp(multitask: true, containerFolderName: dataUUID, bundleIdOverride: bundleId)
            } else {
                try await appModel.runApp(multitask: true, containerFolderName: dataUUID)
            }
            // L350-1：重起成功，戳上启动时间——下次退出时算寿命。
            pendingLock.lock()
            defer { pendingLock.unlock() }
            lastRelaunchStartedAt["\(bundleId)#\(dataUUID)"] = Date()
        } catch {
            // L350-1：重起失败（没跑起来、无退出可记），清掉旧戳，
            // 免得下次手动启动的退出被旧戳算成长命而清掉计数。
            // 3.8.900（L567-3）：失败本身也要记一笔熔断计数——
            // 从没起来过的 App 每次重起都走这里，旧戳永远是空、
            // czfRecordRelaunchExit 数不上，熔断永不触发、0.5 秒
            // 一轮无限重起（窗口反复出现又卷走、报错框反复弹、
            // 客进程反复拉起又死、耗电，关窗按钮都停不掉）；与
            // 短命退出同口径记 1 次（同锁、同字段），满 3 次同样
            // 停 10 分钟，10 分钟后下次退出再试一次（自愈同款）。
            pendingLock.lock()
            defer { pendingLock.unlock() }
            lastRelaunchStartedAt.removeValue(forKey: "\(bundleId)#\(dataUUID)")
            failedRelaunchCounts["\(bundleId)#\(dataUUID)"] = (failedRelaunchCounts["\(bundleId)#\(dataUUID)"] ?? 0) + 1
            lastRelaunchFailedAt["\(bundleId)#\(dataUUID)"] = Date()
            print("Failed to restart \(bundleId): \(error)")
        }
    }
    
    @MainActor private static func lookupAppModel(bundleId: String) -> LCAppModel? {
        let sharedModel = DataManager.shared.model
        if let app = sharedModel.apps.first(where: { $0.appInfo.relativeBundlePath == bundleId }) {
            return app
        }
        if let app = sharedModel.hiddenApps.first(where: { $0.appInfo.relativeBundlePath == bundleId }) {
            return app
        }
        // 3.8.558（L242-1）：内置 SideStore 的“重启已终止的 App”从没
        // 生效过——启动时 "selected" 写的是 bundleIdOverride 的
        // "builtinSideStore"（openSideStore，LCUtilsExtensions:967），
        // 这里只按 relativeBundlePath 在 apps/hiddenApps 两表里找；
        // SideStore 是合成模型（不在两表里）、relativeBundlePath
        // 又是 nil（BuiltInSideStoreAppInfo 从不设它），永远找不
        // 到、relaunchApp 在 guard 处静默 return。普通 App 不受
        // 影响（"selected" 就是 relativeBundlePath）。
        if bundleId == "builtinSideStore" {
            return LCAppModel(appInfo: BuiltInSideStoreAppInfo.shared)
        }
        return nil
    }
}
