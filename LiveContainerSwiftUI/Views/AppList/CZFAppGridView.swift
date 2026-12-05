//  CZFAppGridView.swift
//  LiveContainerSwiftUI
//
//  App 列表网格模式（3.8.406）：LazyVGrid 大图标 + 名字，
//  列数/图标大小可调；点图标启动、长按出菜单（banner 大菜单的
//  SwiftUI 复刻）、多选模式挂勾选圈。运行中角标没有复用：banner
//  本身就没有运行角标（runControl 只显示签名进度、恒可点），
//  网格也不新发明一个。保存图标没复用：banner 用
//  UIDocumentPickerViewController 从 VC 弹出，SwiftUI 网格没有
//  可弹的 VC，见报告。

import SwiftUI
import UIKit

// O-13：图标加载异步化——body 只同步读内存/磁盘缓存（快路径），
// 磁盘未命中才到后台生成（generateIconForBundleURL + 写盘），
// 生成完回主线程调 completion；不改图标生成的实际逻辑
//（生成仍是原同步 iconIsDarkIcon，内部先重查内存/磁盘、
// 未命中才生成+写盘）。同一 App+明暗在途只生成一次：
// saveCGImage 是直写目标文件（IconServices.m:227），并发
// 写同一文件会互相损坏，须去重（锁 + 待回调用表，同款见
// LCUtilsExtensions.verifiedTweakFoldersLock）。
enum CZFAppIconLoader {
    private static let czfLock = NSLock()
    private static var czfPending: [String: [(UIImage?) -> Void]] = [:]

    private static func czfKey(for appInfo: LCAppInfo, darkModeIcon: Bool) -> String {
        appInfo.bundlePath() + (darkModeIcon ? "|dark" : "|light")
    }

    /// 只读内存/磁盘缓存，不生成图标。磁盘命中时同步返回并
    /// 写内存缓存（与 LCAppInfo.m:203-219 原版对称）。
    /// 磁盘文件名以 LCAppInfo.m:185-222 为准，别另发明。
    static func cachedIconOnly(for appInfo: LCAppInfo, darkModeIcon: Bool) -> UIImage? {
        // 第五十五版：自定义图标优先于实例/磁盘缓存（横幅、网格、
        // 小组件快照都走这里）；没设时 czfCustomIcon 返 nil，
        // 原流程一字不变。内置 SideStore 的 bundlePath 下不会
        // 有这个文件，同样不受影响。
        if let custom = appInfo.czfCustomIcon() {
            return custom
        }
        if darkModeIcon {
            if let icon = appInfo.cachedIconDark { return icon }
        } else if let icon = appInfo.cachedIcon {
            return icon
        }
        if let builtin = appInfo as? BuiltInSideStoreAppInfo {
            return builtin.czfCachedIconOnly(isDarkIcon: darkModeIcon)
        }
        let fileName = darkModeIcon ? "LCAppIconDark.png" : "LCAppIconLight.png"
        let path = (appInfo.bundlePath() as NSString).appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: path),
              let icon = UIImage(contentsOfFile: path) else { return nil }
        if darkModeIcon {
            appInfo.cachedIconDark = icon
        } else {
            appInfo.cachedIcon = icon
        }
        return icon
    }

    /// 后台生成图标；completion 一律回主线程。调用前请先走
    /// cachedIconOnly 快路径——已缓存的不要进这里。
    static func loadIconAsync(for appInfo: LCAppInfo, darkModeIcon: Bool, completion: @escaping (UIImage?) -> Void) {
        let key = czfKey(for: appInfo, darkModeIcon: darkModeIcon)
        czfLock.lock()
        if var list = czfPending[key] {
            list.append(completion)
            czfPending[key] = list
            czfLock.unlock()
            return
        }
        czfPending[key] = [completion]
        czfLock.unlock()
        DispatchQueue.global(qos: .userInitiated).async {
            // 生成逻辑不动：原同步方法内部先重查内存/磁盘，
            // 仍未命中才 generateIconForBundleURL + 写盘。
            let icon: UIImage? = appInfo.iconIsDarkIcon(darkModeIcon)
            DispatchQueue.main.async {
                czfLock.lock()
                let completions = czfPending.removeValue(forKey: key) ?? []
                czfLock.unlock()
                for pendingCompletion in completions {
                    pendingCompletion(icon)
                }
            }
        }
    }

    /// loadIconAsync 的 async/await 包装（供 cell 的 .task 用）。
    static func loadIcon(for appInfo: LCAppInfo, darkModeIcon: Bool) async -> UIImage? {
        await withCheckedContinuation { continuation in
            loadIconAsync(for: appInfo, darkModeIcon: darkModeIcon) { icon in
                continuation.resume(returning: icon)
            }
        }
    }
}

// 网格单元要调的一组动作：启动类走 LCAppListView 已有的方法，
// 删除/插件/VPN 等在 CZFAppGridView 里就地实现（见下）。
struct CZFAppGridActions {
    var isBatchSelected: (LCAppModel) -> Bool
    var onToggleBatchSelection: (LCAppModel) -> Void
    var onLaunch: (LCAppModel) -> Void
    var onLaunchMultitask: (LCAppModel) -> Void
    var onOpenSettings: (LCAppModel) -> Void
    // 下面四项由 CZFAppGridView 就地实现（删除确认框、VPN 开关、
    // 创建 App Clip、保存图标），列表页传 actions 时不用填。
    var onDeleteRequest: (LCAppModel) -> Void = { _ in }
    var onToggleVPN: (LCAppModel) -> Void = { _ in }
    var onCreateAppClip: (LCAppModel) async -> Void = { _ in }
    var onSaveIcon: (LCAppModel) async -> Void = { _ in }
    // 3.8.682（F1）：备份这个 App——列表页接线（置 batchSelectedIDs
    // 单项 + 弹批量备份范围单，复用 batchBackup）；默认空实现，
    // 老调用点不传也能编。
    var onBackupRequest: (LCAppModel) -> Void = { _ in }
    // 3.8.726（F-1）：恢复这个 App——列表页接线（置 batchSelectedIDs
    // 单项 + 弹批量恢复范围单，复用 batchRestore）；默认空实现，
    // 老调用点不传也能编。
    var onRestoreRequest: (LCAppModel) -> Void = { _ in }
    // 3.8.730（B-1）：锁定状态变了要重算可见区过滤——网格长按菜单
    // 调 setLocked 后列表缓存不知道（“仅锁定”开着时锁了/解了 App
    // 列表不变）。列表页接线（czfRefreshFilteredApps），默认空实
    // 现，老调用点不传也能编。
    var onLockChanged: () -> Void = { }
    // 3.8.734（F-1）：查看备份——列表页接线（直进数据管理恢复页，
    // 搜索预填该 App 显示名）；默认空实现，老调用点不传也能编。
    var onViewBackups: (LCAppModel) -> Void = { _ in }
}

// 第一百三十四版：列宽改由网格层按屏宽算好传进格子（见
// czfColumnWidth 注释），格子不再各自挂 GeometryReader 量自己
// （审计线二第 2 名：逐格量测是 3.8.406 起的结构性滚动成本）；
// 网格层实测量宽两通道均经 harness134 实证在本页层级送不到，
// 故网格内不留任何量测件。

struct CZFAppGridView: View {
    var apps: [LCAppModel]
    var hiddenApps: [LCAppModel]
    var hiddenUnlocked: Bool
    var hiddenCount: Int
    var darkModeIcon: Bool
    var batchMode: Bool
    var columns: Int
    var iconSize: Int
    // 搜索中（3.8.428，设置审计 #28）：调用方传搜索是否有词；
    // 默认 false，老调用点不传也能编；有词时空态不显示安装提示。
    // LCAppListView 接线：isSearching: searchContext.debouncedQuery != ""
    var isSearching: Bool = false
    // 3.8.653（B3）：任一筛选开着（仅运行中 / 仅可更新 / 仅无备份）——
    // 调用方传三开关的或；筛选时显示同样是子集，拖拽与搜索同款禁用。
    // 只进拖拽守卫，不进 :410 空态判断（筛空时安装提示是否显示不变）。
    var czfFiltering: Bool = false
    // F1（3.8.635）：签名剩余天数——bundlePath → daysLeft，列表页
    // 后台读盘后传进来；没读到的 App 不显示，不影响别的格子。
    var expiryDays: [String: Int] = [:]
    var actions: CZFAppGridActions
    var onRemoveApp: (LCAppModel) -> Void
    var onAuthenticateHidden: () -> Void
    var promptForGeneratedIconStyle: () async -> GeneratedIconStyle?
    var installMdm: (Data) -> Void

    @State private var czfGridDeleteTarget: LCAppModel?
    @State private var czfGridDeleteConfirm = false
    @State private var czfGridError: String?
    // F-8：保存图标导出 picker 的 delegate——持有临时目录，
    // 三个回调（选完/取消/手势关掉）都清掉它；@State 持有，
    // picker 的 weak delegate 不会中途释放。
    @State private var czfIconExportCoordinator = CZFIconExportCoordinator()
    // 网格拖拽重排（3.8.453）：长按图标拖到另一个图标上松手即换位，
    // 复用列表模式的 LCAppReorderDropDelegate + 同款提交逻辑。
    // 搜索中（显示子集）与批量模式（点按是勾选）不挂拖拽，见下面。
    // 3.8.653（B3）：筛选开着时显示同样是子集，同款不挂拖拽。
    @State private var czfGridDragID: String?

    // 第一百二十九版：逐格名字带亮度——壁纸版本/列数/名版开关
    // 任一变化就按当前布局向 CZFAppBackground 取一份（签名一致
    // 走存量、不一致由 store 按当前布局重算）；格子按自己下标
    // 取本格明暗，取不到（无壁纸/越界）回 128 版全局口径。
    @AppStorage(CZFAppBackground.versionKey) private var czfWallpaperVersion = 0
    @AppStorage("CZFShowAppName") private var czfGridShowName = true
    @AppStorage("CZFShowAppVersion") private var czfGridShowVersion = true
    @State private var czfCellLumas: [Double] = []
    // 第一百三十四版：本版起网格内不再有任何 GeometryReader
    // （量宽方案的取舍见 czfColumnWidth 注释）。

    private func czfRefreshCellLumas() {
        czfCellLumas = CZFAppBackground.cellLumas(columns: columns, showsName: czfGridShowName, showsVersion: czfGridShowVersion, screenSize: UIScreen.main.bounds.size)
    }

    private func czfCellDark(at index: Int) -> Bool? {
        guard index >= 0, index < czfCellLumas.count else { return nil }
        return czfCellLumas[index] < CZFBackgroundStore.czfCellDarkLumaThreshold
    }

    // 网格拖拽提交（3.8.453）：与 LCAppListView.commitDragReorder
    // 同款——按可见顺序重排 customSortOrder、切到自定义排序；
    // 隐藏 App 追加在尾巴，不丢位置。写 customSortOrder 即写回
    // App Group 并刷新设置备份（LCAppSortManager.didSet）。
    private func czfCommitGridDragReorder(draggedID: String, targetApp: LCAppModel) {
        defer { czfGridDragID = nil }
        guard !isSearching && !czfFiltering && !batchMode else { return }
        let manager = LCAppSortManager.shared
        // 可见顺序 = 网格现在显示的 apps（已按排序排好）；隐藏的
        // 追加在尾巴，与列表模式 commitDragReorder 同口径。
        var visibleIDs = apps.compactMap { manager.getUniqueIdentifier(for: $0) }
        guard let from = visibleIDs.firstIndex(of: draggedID),
              let targetID = manager.getUniqueIdentifier(for: targetApp),
              let to = visibleIDs.firstIndex(of: targetID), from != to else { return }
        visibleIDs.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        var newOrder = visibleIDs
        for hidden in hiddenApps {
            guard let id = manager.getUniqueIdentifier(for: hidden), !newOrder.contains(id) else { continue }
            newOrder.append(id)
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            manager.customSortOrder = newOrder
            manager.appSortType = .custom
        }
    }

    private var czfGridColumns: [GridItem] {
        let count = max(3, min(6, columns))
        return Array(repeating: GridItem(.flexible(), spacing: 16), count: count)
    }

    // 第一百三十四版：列宽在网格层算好传进格子——与 LazyVGrid
    // flexible 列的分配口径一致：（总宽 −（列数−1）×列距 16）/
    // 列数。总宽 = 屏宽 − 页面左右 padding 32：本网格只经
    // LCAppListView.czfGridContent 呈现，该处 .padding() 恒
    // 16/侧、网格恒占满整宽，此式与实测同值（且与第一百二
    // 十九版逐格采样用的标称格宽同源同值）。曾试网格层挂
    // GeometryReader 实测（Preference 与 onChange 两通道）：
    // harness134 窄边距对照跑实证量值在本页层级里送不到
    // （图标区不随列宽变窄、仍按整宽溢出），而整宽场景下
    // 计算值与实测逐项一致（12 组帧对照 Δ=0.00），故定稿
    // 纯计算、不留量测件。已知边界：分屏等非整宽窗口下此
    // 式会偏大，届时再议（当前呈现路径不存在该形态）。
    private var czfColumnWidth: CGFloat {
        let count = max(3, min(6, columns))
        let total = UIScreen.main.bounds.width - 32
        return (total - CGFloat(count - 1) * 16) / CGFloat(count)
    }

    // 图标尺寸：大/中/小 = 单元宽度的 1.0 / 0.85 / 0.7。
    private var czfIconFactor: CGFloat {
        switch iconSize {
        case 1: return 0.85
        case 2: return 0.7
        default: return 1.0
        }
    }

    private func czfCellActions() -> CZFAppGridActions {
        CZFAppGridActions(
            isBatchSelected: actions.isBatchSelected,
            onToggleBatchSelection: actions.onToggleBatchSelection,
            onLaunch: actions.onLaunch,
            onLaunchMultitask: actions.onLaunchMultitask,
            onOpenSettings: actions.onOpenSettings,
            onDeleteRequest: { app in
                czfGridDeleteTarget = app
                czfGridDeleteConfirm = true
            },
            onToggleVPN: { app in czfToggleVPN(for: app) },
            onCreateAppClip: { app in await czfCreateAppClip(for: app) },
            onSaveIcon: { app in await czfSaveIcon(for: app) },
            onBackupRequest: actions.onBackupRequest,
            // 3.8.726（F-1）：恢复这个 App——同款转发，漏了格子
            // 菜单点了就静默无事。
            onRestoreRequest: actions.onRestoreRequest,
            // 3.8.730（B-1）：锁定状态变化回列表页重算过滤，同款转发。
            onLockChanged: actions.onLockChanged,
            // 3.8.734（F-1）：查看备份——同款转发，漏了格子菜单点了就静默无事。
            onViewBackups: actions.onViewBackups
        )
    }

    // 单 App VPN 开关（banner makeContextMenu 同款语义）：没开过
    // 就打标记并立刻启动这个 App；已开就摘标记。
    private func czfToggleVPN(for app: LCAppModel) {
        if CZFVPNManager.isEnabled(for: app.appInfo) {
            CZFVPNManager.setEnabled(false, for: app.appInfo)
        } else {
            CZFVPNManager.setEnabled(true, for: app.appInfo)
            actions.onLaunch(app)
        }
    }

    // 保存图标（banner saveIcon 同款，只改呈现出口）：风格先问
    // delegate，图标写临时文件后用 UIDocumentPickerViewController
    // 导出；网格是 SwiftUI，没有 VC 可 present，从前台 scene 的
    // rootVC 弹（LCAppSettingsView 同款写法）；临时目录由
    // coordinator 的三个回调清掉（选完/取消/手势关掉）。
    private func czfSaveIcon(for app: LCAppModel) async {
        guard let style = await promptForGeneratedIconStyle() else { return }
        // 3.8.564（L303-2）：displayName() 读 _info（LCAppInfo.plist 字典），本函数从网格菜单裸 Task 调来、
        // 不在主线程（L38 同款）；L38 只把 UIKit 判窗/present 与 @State 写包进 MainActor.run，漏了这次 _info 读——
        // 锁/隐藏开关、自定义名等主线程写点撞上同一毫秒会崩。入口先回主线程取一次名，后面只用局部量。
        // 横幅卡 saveIcon（LCAppBannerViewController.swift:718）与两处 createAppClip 同款，四处同根同修。
        let rawDisplayName = await MainActor.run { app.appInfo.displayName() ?? app.displayName }
        // 写盘失败时清掉已建的临时目录（banner saveIcon 的 catch
        // 同款清理；导出成功时 coordinator 接管，不走这里）。
        var temporaryDirectory: URL?
        do {
            guard let image = app.appInfo.generateLiveContainerWrappedIcon(with: style),
                  let imageData = image.pngData() else {
                throw CocoaError(.fileWriteUnknown)
            }
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            temporaryDirectory = dir
            let displayName = rawDisplayName.replacingOccurrences(of: "/", with: "_")
            let fileURL = dir.appendingPathComponent("\(displayName) Icon.png")
            try imageData.write(to: fileURL, options: .atomic)
            czfIconExportCoordinator.tempDir = dir
            // 3.8.514（L38）：本函数从网格菜单的裸 Task 调来、不在
            // 主 actor 上——项目 SWIFT_VERSION = 5.0，Swift 5 语言
            // 模式下 Button 的 @escaping action 不继承 body 的
            // @MainActor，Task 走全局执行器（L33 注释“网格那路
            // 是 SwiftUI 主 actor，不动”不成立）；connectedScenes/
            // rootVC 判窗与 present 都是 UIKit 活，必须回主线程
            // 再判、再弹，否则选择器静默弹不出来、临时目录还漏了
            //（L33-3 横幅卡同款）。单跳 MainActor.run 里建
            // picker、判完即弹，中间无挂起；弹不出返回 false
            // 再清临时目录。
            let czfPresented = await MainActor.run { () -> Bool in
                guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                      let rootViewController = windowScene.windows.first?.rootViewController,
                      rootViewController.presentedViewController == nil else {
                    return false
                }
                let picker = UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true)
                picker.delegate = czfIconExportCoordinator
                picker.presentationController?.delegate = czfIconExportCoordinator
                rootViewController.present(picker, animated: true)
                return true
            }
            guard czfPresented else {
                if let dir = temporaryDirectory {
                    try? FileManager.default.removeItem(at: dir)
                }
                temporaryDirectory = nil
                czfIconExportCoordinator.tempDir = nil
                return
            }
        } catch {
            if let dir = temporaryDirectory {
                try? FileManager.default.removeItem(at: dir)
            }
            temporaryDirectory = nil
            czfIconExportCoordinator.tempDir = nil
            // 3.8.514（L38）：同上，本函数不在主 actor 上，
            // czfGridError 是 @State，必须回主线程再写。
            await MainActor.run { czfGridError = error.localizedDescription }
        }
    }

    // 创建 App Clip（banner createAppClip 同款，只改错误出口）：
    // 风格先问 delegate，配好后走 delegate.installMdm。
    private func czfCreateAppClip(for app: LCAppModel) async {
        guard let style = await promptForGeneratedIconStyle() else { return }
        do {
            // 3.8.564（L303-2）：generateWebClipConfig 内部读 displayName ×4 + bundleIdentifier ×1，
            // 全是 _info 读；本函数从网格菜单裸 Task 调来、不在主线程（L38 同款），
            // L38 只包了 installMdm 的 MainActor.run。整段调回主线程再做——
            // uiSelectedContainer（@Published）的读与图标生成（UIKit 活）也一并回主线程。
            // guard 条件里 await MainActor.run 不能跟尾随闭包，写 body: 标签（610 同款）。
            guard let profile = await MainActor.run(body: {
                app.appInfo.generateWebClipConfig(
                    withContainerId: app.uiSelectedContainer?.folderName,
                    iconStyle: style
                )
            }) else {
                throw CocoaError(.propertyListWriteInvalid)
            }
            let data = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
            // 3.8.514（L38）：本函数从网格菜单的裸 Task 调来、不在
            // 主 actor 上（L38-1 同款：Swift 5 语言模式下 Button
            // 的 @escaping action 不继承 body 的 @MainActor），
            // installMdm 写 @State（safariViewURL/safariViewOpened，
            // fullScreenCover 的开关），必须回主线程，否则 App Clip
            // 配置页可能打不开（L33-2 横幅卡同款；L33 注释“网格
            // 那路是 SwiftUI 主 actor”不成立）。
            await MainActor.run {
                installMdm(data)
            }
        } catch {
            // 3.8.514（L38）：同上，本函数不在主 actor 上，
            // czfGridError 是 @State，必须回主线程再写。
            await MainActor.run { czfGridError = error.localizedDescription }
        }
    }

    // 删 App 的文件部分走 banner 的共用静态方法（单个卸载与批量
    // 删除共用这一份）：删 .app 包、从列表移除、可选删数据容器
    // + 钥匙串；确认弹窗是本页的 SwiftUI confirmationDialog。
    private func czfDeleteGridApp(removeDataFolders: Bool) async {
        // 3.8.900（L566-5）：本函数从确认框按钮的 Task 调来、不在主线程；czfGridDeleteTarget/czfGridError 是 @State，取目标与写结果都回主线程。deleteAppFiles 自管线程、删文件在后台，主线程不冻住。
        let app: LCAppModel? = await MainActor.run {
            let target = czfGridDeleteTarget
            czfGridDeleteTarget = nil
            return target
        }
        guard let app else { return }
        await czfDeleteGridApp(app, removeDataFolders: removeDataFolders)
    }

    // 3.8.726（F-3）：删 App 的文件部分（目标已定版）——先备份再
    // 卸载路直接调这里，不用再经过 czfGridDeleteTarget。
    private func czfDeleteGridApp(_ app: LCAppModel, removeDataFolders: Bool) async {
        do {
            let (failedContainers, keptBackupName) = try await LCAppBannerViewController.deleteAppFiles(
                app,
                removeDataFolders: removeDataFolders,
                removeFromList: { model in onRemoveApp(model) }
            )
            var messages: [String] = []
            if !failedContainers.isEmpty {
                messages.append("以下容器删除失败，已保留：\(failedContainers.joined(separator: "、"))")
            }
            if let kept = keptBackupName {
                messages.append("备份「\(kept)」已锁定，已保留")
            }
            if !messages.isEmpty {
                await MainActor.run { czfGridError = messages.joined(separator: "\n") }
            }
        } catch {
            await MainActor.run { czfGridError = error.localizedDescription }
        }
    }

    // 3.8.726（F-3）：先备份再卸载——备份失败报出来、中止删除；
    // 备份成了再删 App 及其数据（备份就是为删数据这路准备的，
    // 保留数据时备份不动，用不着这路）。
    private func czfBackupThenDeleteGridApp() async {
        let app: LCAppModel? = await MainActor.run {
            let target = czfGridDeleteTarget
            czfGridDeleteTarget = nil
            return target
        }
        guard let app else { return }
        do {
            _ = try await LCAppBannerViewController.backupAppBeforeDelete(app)
        } catch {
            await MainActor.run { czfGridError = error.localizedDescription }
            return
        }
        await czfDeleteGridApp(app, removeDataFolders: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: czfGridColumns, spacing: 12) {
            ForEach(apps.indices, id: \.self) { idx in
                let app = apps[idx]
                CZFAppGridCell(
                    app: app,
                    iconFactor: czfIconFactor,
                    czfCellWidth: czfColumnWidth,
                    darkModeIcon: darkModeIcon,
                    batchMode: batchMode,
                    expiryDays: expiryDays,
                    czfCellDark: czfCellDark(at: idx),
                    actions: czfCellActions()
                )
                // 网格拖拽重排（3.8.453）：长按图标拖到另一个图标上松手
                // 即换位，复用列表模式的 DropDelegate + 提交逻辑。
                // 搜索中（子集）与批量模式（点按是勾选）不挂拖拽。
                // 3.8.653（B3）：筛选开着时显示同样是子集，同款不挂拖拽。
                .onDrag {
                    guard !isSearching && !czfFiltering && !batchMode,
                          let id = LCAppSortManager.shared.getUniqueIdentifier(for: app) else {
                        return NSItemProvider()
                    }
                    czfGridDragID = id
                    return NSItemProvider(object: id as NSString)
                }
                .onDrop(of: [.text], delegate: LCAppReorderDropDelegate(
                    targetApp: app,
                    draggedID: { czfGridDragID },
                    commit: { dragged, target in czfCommitGridDragReorder(draggedID: dragged, targetApp: target) }
                ))
            }
            if hiddenUnlocked {
                ForEach(hiddenApps.indices, id: \.self) { idx in
                    let app = hiddenApps[idx]
                    CZFAppGridCell(
                        app: app,
                        iconFactor: czfIconFactor,
                        czfCellWidth: czfColumnWidth,
                        darkModeIcon: darkModeIcon,
                        batchMode: batchMode,
                        expiryDays: expiryDays,
                        czfCellDark: czfCellDark(at: apps.count + idx),
                        actions: czfCellActions()
                    )
                    .onDrag {
                        guard !isSearching && !czfFiltering && !batchMode,
                              let id = LCAppSortManager.shared.getUniqueIdentifier(for: app) else {
                            return NSItemProvider()
                        }
                        czfGridDragID = id
                        return NSItemProvider(object: id as NSString)
                    }
                    .onDrop(of: [.text], delegate: LCAppReorderDropDelegate(
                        targetApp: app,
                        draggedID: { czfGridDragID },
                        commit: { dragged, target in czfCommitGridDragReorder(draggedID: dragged, targetApp: target) }
                    ))
                }
            }
        }
        // 空态（3.8.428，设置审计 #28 / App 页 #2）：网格 0 个 App
        // 时原来只有搜索行、页面全空白；补列表模式同一句安装提示
        //（LCAppListView.swift:1182）。可见为空 = 可见 App 为空，
        // 且隐藏 App 未解锁或也为空；搜索有词时不显示。
        if apps.isEmpty && (!hiddenUnlocked || hiddenApps.isEmpty) && !isSearching {
            Text("lc.appList.installTip".loc)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 24)
        }
        // 未解锁时保留原来的透明长按区（人脸识别唤起），不要删。
        // 3.8.441（用户 13:07 令）：“解锁隐藏 App”按钮去掉，
        // 改成长按 App 页空白处显示隐藏 App——可见按钮会暴露
        // “这里藏了东西”，长按空白处才是隐蔽入口。透明长按
        // 区还在下面，点按不到、长按才弹人脸识别。
        if hiddenCount > 0 && !hiddenUnlocked {
            Color.clear
                .frame(height: LCAppBannerRootView.bannerHeight)
                .contentShape(Rectangle())
                // VoiceOver：透明区无标签、长按手势 VoiceOver 找不到；
                // 加标签与动作，调已有的人脸识别闭包。
                .accessibilityLabel("解锁隐藏 App")
                .accessibilityAction {
                    onAuthenticateHidden()
                }
                .onLongPressGesture {
                    onAuthenticateHidden()
                }
        }
        }
        // 第一百二十九版：逐格亮度在本视图出现时取一次，壁纸
        // 版本/列数/名版开关变化时重取（store 按签名决定走存
        // 量还是重算）；不挂任何弹窗类修饰符，不占 589 的分支。
        .onAppear { czfRefreshCellLumas() }
        .onChange(of: czfWallpaperVersion) { _ in czfRefreshCellLumas() }
        .onChange(of: columns) { _ in czfRefreshCellLumas() }
        .onChange(of: czfGridShowName) { _ in czfRefreshCellLumas() }
        .onChange(of: czfGridShowVersion) { _ in czfRefreshCellLumas() }
        // 3.8.589（L121）：同一视图挂多个 .alert/.confirmationDialog 只有最后一个生效——
        // SwiftUI 同一分支只认最外层一个弹窗（sarunw 实证，L120 同款）。
        // 各挪一个 background 叶子、各占一条分支，宿主链上不再留弹窗类修饰符；触发点与按钮一字不动。
        .background(
            EmptyView()
                .confirmationDialog("删除 App", isPresented: $czfGridDeleteConfirm, titleVisibility: .visible) {
                    Button("删除 App（保留数据）", role: .destructive) {
                        Task { await czfDeleteGridApp(removeDataFolders: false) }
                    }
                    Button("删除 App 及其数据", role: .destructive) {
                        Task { await czfDeleteGridApp(removeDataFolders: true) }
                    }
                    // 3.8.726（F-3）：先备份再卸载——先备一份再删 App
                    // 及其数据（删数据会把未锁定的本地备份一并清掉）；
                    // 备份失败报出来、不删。
                    Button("先备份再卸载", role: .destructive) {
                        Task { await czfBackupThenDeleteGridApp() }
                    }
                    Button("取消", role: .cancel) {
                        czfGridDeleteTarget = nil
                    }
                }
        )
        // 3.8.589（L121）：同款——也挪 background 叶子。
        .background(
            EmptyView()
                .alert("提示", isPresented: Binding(get: { czfGridError != nil }, set: { if !$0 { czfGridError = nil } })) {
                    Button("lc.common.ok".loc, role: .cancel) {
                    }
                } message: {
                    Text(czfGridError ?? "")
                }
        )
    }
}

// 格子点按手势（3.8.428，设置审计 #32 / App 页 #5）：批量与
// 非批量要挂的手势类型不同（普通单击 vs 双击优先），用具名
// ViewModifier 包一层分支——.gesture 一行只能是一种手势类型，
// 本仓零用法的 AnyGesture 不用。非批量保留双击优先（双击进
// 设置、单击启动）；批量只挂普通单击，直接勾选、不等双击超时。
private struct CZFAppGridTapGesture: ViewModifier {
    var batchMode: Bool
    var app: LCAppModel
    var actions: CZFAppGridActions

    @ViewBuilder
    func body(content: Content) -> some View {
        if batchMode {
            content.gesture(
                TapGesture(count: 1)
                    .onEnded {
                        actions.onToggleBatchSelection(app)
                    }
            )
        } else {
            content.gesture(
                TapGesture(count: 2)
                    .onEnded {
                        actions.onOpenSettings(app)
                    }
                    .exclusively(before: TapGesture(count: 1)
                        .onEnded {
                            actions.onLaunch(app)
                        })
            )
        }
    }
}

// F-8：保存图标导出 picker 的 delegate——持有临时目录，选完/
// 取消/手势关掉三个回调都清掉它（banner saveIcon 的三个清理点
// 同款）。picker 的 delegate 是 weak，由 CZFAppGridView 的
// @State 持有，不会中途释放。
private class CZFIconExportCoordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    var tempDir: URL?

    private func cleanup() {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        self.tempDir = nil
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        cleanup()
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        cleanup()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        cleanup()
    }
}

// F3（3.8.635）：运行中角标——图标右上角绿点，无文字。
// 真值是坞表 MultitaskDockManager.shared.apps（@Published，窗口
// 开关即变）；isAppRunning 只在启动过程中为真，启动完即复位，
// 不能当信号。匹配口径走 LCAppModel.czfIsRunningInDock（与
// czfOwnedDockEntry 同款 relativeBundlePath，不限定容器）。
// 侦察员“不用 #available 包业务逻辑”的说法不对：MultitaskDockManager
// 本身带 @available(iOS 16.0, *)（MultitaskDockView.swift:165），
// 16 以下编译期就没有这个符号，直接引用会红（270 构建 #314 同款
// 红字）。本视图标 @available，调用方用 if #available 包；
// 16 以下无多任务、无角标，自然缺席。
@available(iOS 16.0, *)
private struct CZFRunningDot: View {
    @ObservedObject private var dockManager = MultitaskDockManager.shared
    var app: LCAppModel

    var body: some View {
        if LCAppModel.czfIsRunningInDock(app: app) {
            Circle()
                .fill(Color.green)
                .frame(width: 12, height: 12)
                // 白圈（UI 打磨）：深色壁纸/深色图标上绿点也看得清。
                .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
        }
    }
}

// 网格单元：大图标 + 下方单行名字。图标取法与 banner 同款
//（O-13：CZFAppIconLoader 快路径同步读缓存，未命中后台生成）。
// 图标区是边长 = 格宽的正方形，图标宽 = 格宽 × 系数（最小
// 44）；格宽由网格层算好传入（第一百三十四版起，格子不再自
// 己挂 GeometryReader 量宽，见 czfCellWidth）。
struct CZFAppGridCell: View {
    @ObservedObject var app: LCAppModel
    var iconFactor: CGFloat
    // 第一百三十四版：本格列宽（网格层 CZFAppGridView.czfColumnWidth
    // 按屏宽算好传入）；图标区正方形边长与图标边长都由它算，
    // 公式与原逐格 GeometryReader 版逐字一致。
    var czfCellWidth: CGFloat
    var darkModeIcon: Bool
    var batchMode: Bool
    // F1（3.8.635）：签名剩余天数（bundlePath → daysLeft），
    // 列表页传进来；没读到的 App 不显示。
    var expiryDays: [String: Int] = [:]
    // 第一百二十九版：本格名字带的逐格明暗（网格视图按下标
    // 算好传进来）；nil = 无逐格数据（无壁纸/越界），回全局。
    var czfCellDark: Bool? = nil
    var actions: CZFAppGridActions

    @State private var czfCellError: String?
    // 3.8.702（F2）：源页写的最新版本字典 + 可更新 ID 集（App 页读端；
    // 字典含已忽略但有新版的 App，hasUpdate 仍以 ID 集为准）。
    @AppStorage("CZFUpdatableLatestVersions") private var czfUpdatableLatestVersions = ""
    @AppStorage("CZFUpdatableBundleIDs") private var czfUpdatableBundleIDs = ""
    // 图标文字两开关（第八十五版）：关名称藏名字行（连同它的
    // 34pt 预留高一起不渲染，格子只剩图标+副行）、关版本只把
    // 副行里的版本号段摘掉（到期段保留）；默认开 = 现状不变。
    // VoiceOver 标签在下面 .accessibilityLabel(app.displayName)
    // 单独挂，不跟视觉显隐走。
    @AppStorage("CZFShowAppName") private var czfShowAppName = true
    @AppStorage("CZFShowAppVersion") private var czfShowAppVersion = true
    // 3.8.645（F1）：导出 IPA——分享表要分享的 tmp .ipa（nil = 未导出/已分享完）
    // 与导出进行中标志（导出放后台线程，别卡主线程；导出中按钮置灰防重入）。
    @State private var czfExportIPAURL: URL?
    @State private var czfExporting = false
    // O-13：后台生成的图标 + 它属于哪个 App/明暗；cell 复用
    // （滚动/明暗切换）后 key 对不上就不用，避免刷到别的 cell。
    @State private var czfLoadedIcon: UIImage?
    @State private var czfLoadedIconKey: String?
    // 设置 #37：App 名晕影按 colorScheme 换色——浅色白晕影、
    // 深色黑晕影（源格子 CZFSourceGridView.swift:316 同款）。
    @Environment(\.colorScheme) private var colorScheme
    // 第一百二十八版：壁纸明暗判定（CZFBackgroundStore 在设
    // 定/读取壁纸时算好存标准库）——浅色模式＋壁纸开＋深壁纸
    // 时名字/版本转白字黑影（现行黑字＋白晕在深绿山水上发糊，
    // 用户 2026-12-02 19:18 实报）。深色模式本来就是白字，
    // 不进这条；亮壁纸/无壁纸维持现行口径一字不动。
    @AppStorage("CZFAppBackgroundEnabled") private var czfBackgroundEnabled = true
    @AppStorage("CZFAppBackgroundDark") private var czfBackgroundDark = false

    // 第一百二十九版：明暗改逐格——本格名字带亮度低于阈值就
    // 按本格走白字，不再全页跟全图平均一刀切（混合明暗壁纸
    // 上亮区格判黑、暗区格判白）；逐格数据缺失时回 128 版的
    // 全局判定，口径不变。
    private var czfLightTextOnDarkWallpaper: Bool {
        colorScheme == .light && czfBackgroundEnabled && (czfCellDark ?? czfBackgroundDark)
    }
    // 影色开关：深色模式（原有）或深壁纸白字（128 版）都用
    // 黑影，其余用白晕——原 colorScheme 三元的同口径扩展。
    private var czfUseDarkShadow: Bool {
        colorScheme == .dark || czfLightTextOnDarkWallpaper
    }

    // O-13：图标归属键——bundlePath 每个 App 唯一 + 明暗。
    private var czfCurrentIconKey: String {
        app.appInfo.bundlePath() + (darkModeIcon ? "|dark" : "|light")
    }

    // 第九十版：签名到期角标——从副行文字改到图标右下角的小
    // 胶囊（底色与置顶图钉/批量勾选圈同款 systemBackground
    // 0.85，压在任意底图上都读得清）；文案与天数口径走
    // CZFSignatureExpiry.label 同一份，≤7 天或已过期红字
    //（原副行口径）。到期是警告、不读 CZFShowAppVersion：
    // 版本关掉角标照常在（第八十五版口径，不许连带藏掉）。
    // 第九十五版：三位数天数被截成「剩 11…」（用户 22:46
    // 截图）——角标是 overlay，拿到的是图标框的提议尺寸，
    // Text 在 lineLimit(1) 下按提议宽压缩截断。加 fixedSize
    // 让 Text 按理想宽布局、胶囊随内容自适应：一位数与三位
    // 数都完整显示、不许再出省略号；角标本就画在图标外侧
    //（offset 4,4），overlay 不裁剪，变宽只是往左多压一点
    // 图标，不影响相邻格子。
    private func czfExpiryBadge(daysLeft: Int) -> some View {
        Text(CZFSignatureExpiry.label(forDaysLeft: daysLeft))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(daysLeft <= 7 ? Color.red : Color.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color(.systemBackground).opacity(0.85), in: Capsule())
            .offset(x: 4, y: 4)
    }

    // O-13：body 只同步读缓存——先看后台已生成的，再走
    // 内存/磁盘快路径；两处都没有才显示占位，后台任务补。
    private var czfResolvedIcon: UIImage? {
        if let loaded = czfLoadedIcon, czfLoadedIconKey == czfCurrentIconKey {
            return loaded
        }
        return CZFAppIconLoader.cachedIconOnly(for: app.appInfo, darkModeIcon: darkModeIcon)
    }

    // 第一百三十四版：图标边长——公式与原 GeometryReader 版逐字
    // 一致（不小于 44、不超出格宽），只是宽改用网格层传入的
    // czfCellWidth，不再逐格量测。
    private var czfIconSide: CGFloat {
        min(max(czfCellWidth * iconFactor, 44), czfCellWidth)
    }

    var body: some View {
        VStack(spacing: 6) {
            // 第一百三十四版：图标区改固定边长正方形（边长 =
            // 格宽）+ ZStack 居中，与原 GeometryReader +
            // aspectRatio(1) + position 居中的几何逐项等价；
            // 图标本体/占位两分支的帧与圆角、阴影、角标不动。
            ZStack {
                let side = czfIconSide
                // 图标缺失占位（3.8.428，设置审计 #29）：图标取不到
                // 或为空图时，原 ?? UIImage() 是一张 0 尺寸空图，
                // 格子只剩名字；改显示与源格子同款灰底占位
                //（SourceIconView.placeholder：systemGray5 底 +
                // app.fill glyph），灰底铺满整个图标框。
                if let icon = czfResolvedIcon,
                   icon.size.width > 0, icon.size.height > 0 {
                    IconImageView(icon: icon)
                        .frame(width: side, height: side)
                        // 图标圆角（UI 换新第一版）：原写死 14 与
                        // IconImageView 自身的 0.2667 比例对不上
                        // （边长 >52.5 时外层 14 反而更方），改走
                        // LCTheme 统一比例，与横幅/列表同口径。
                        .clipShape(RoundedRectangle(cornerRadius: LCTheme.appIconRadius(forSide: side), style: .continuous))
                        // 图标淡底影（3.8.422，建议第 2 条）：与源格子同款，
                        // 很淡的一层黑影（opacity 0.15），只把图标从亮背景
                        // 上托出来一点；不是 418 撤掉的那种卡片底。
                        .shadow(color: .black.opacity(0.15), radius: 4, x: 0, y: 2)
                        // 第一百五十六版（优化轮 S-01）：图标＋底影整体
                        // 光栅化——.shadow 本身迫使图标子树每次重绘都走
                        // 一次离屏模糊 pass，滚动时按可见格数线性放大；
                        // drawingGroup 把「圆角图标＋同参数底影」烘成一
                        // 张纹理，滚动只剩纹理合成。阴影参数、圆角、帧
                        // 一字未动，纹理内容与原逐像素同源（同一渲染
                        // 管线同参数），观感等价；角标 overlay 在本修
                        // 饰之后、不入组，保持活视图。
                        .drawingGroup()
                        // 第九十版：到期角标挂图标右下角，角标
                        // 跟着图标本体走（第一百三十四版起图标由
                        // 外层 ZStack 居中，overlay 相对图标帧的
                        // 位置与原 .position 版一致）。
                        .overlay(alignment: .bottomTrailing) {
                            if let daysLeft = expiryDays[app.appInfo.bundlePath()] {
                                czfExpiryBadge(daysLeft: daysLeft)
                            }
                        }
                } else {
                    ZStack {
                        Color(uiColor: .systemGray5)
                        Image(systemName: "app.fill")
                            .resizable()
                            .scaledToFit()
                            .padding(12)
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: LCTheme.appIconRadius(forSide: side), style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 4, x: 0, y: 2)
                    // 第一百五十六版（优化轮 S-01）：占位分支同款光栅
                    // 化（理由见真图标分支注释），角标 overlay 在组外。
                    .drawingGroup()
                    // 第九十版：占位图标同款挂到期角标（与真图标分支一致）。
                    .overlay(alignment: .bottomTrailing) {
                        if let daysLeft = expiryDays[app.appInfo.bundlePath()] {
                            czfExpiryBadge(daysLeft: daysLeft)
                        }
                    }
                }
            }
            .frame(width: czfCellWidth, height: czfCellWidth)
            // 第八十五版：名称开关关时整行不渲染——连 minHeight
            // 34 的预留高一起去掉，格子高度随内容收，不留空行；
            // VoiceOver 标签是单独的 .accessibilityLabel，不受影响。
            if czfShowAppName {
                Text(app.displayName)
                    // 名字（3.8.421，建议第 3、4 条）：长名字自动缩小
                    // （minimumScaleFactor 0.7），最多两行、超长仍截断
                    // 加省略号（3.8.428，设置审计 #30：旧注释写“缩到
                    // 两行内显示全、不再截断”，与 .lineLimit(2) 矛盾，
                    // 只改注释、行数行为不动）；晕影按深浅模式换色
                    //（3.8.428，设置审计 #37：源格子同款，深色黑晕影、
                    // 浅色白晕影），黑字压在深色背景图上也能读。
                    .font(.footnote)
                    // 第一百二十八版：深壁纸时名字转白字（影色在
                    // 下两条 shadow 里随 czfUseDarkShadow 切黑）；
                    // 其余情形 .primary 与原默认前景一字不差。
                    .foregroundStyle(czfLightTextOnDarkWallpaper ? Color.white : Color.primary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .top)
                    // 晕影（第九十版曾加宽幅弱影成双层）；
                    // 第一百三十四版砍回单层（审计线二第 1 名）：
                    // 留主层 radius 4 / 0.95——它贴字形边缘、定
                    // 可读性；撤第九十版的宽幅弱影层（radius 8 /
                    // 0.6）——它是最贵的一次离屏模糊，且字色已由
                    // 第一百二十九版逐格明暗先选对（暗格白字、
                    // 亮格黑字），不再靠宽晕兜底。每格名字+版本
                    // 各省一层，25 格约省 50 次离屏模糊。影色随
                    // czfUseDarkShadow 切黑/白的口径不变；无背景
                    // 图时晕影色与系统底同向、观感不变。
                    .shadow(color: czfUseDarkShadow ? .black.opacity(0.95) : .white.opacity(0.95), radius: 4, x: 0, y: 0)
                    // 第一百五十六版（优化轮 S-01）：名字＋晕影整体
                    // 光栅化——晕影的离屏模糊 pass 随文字重绘反复付，
                    // 滚动时与图标影叠加成每格 3 次 pass；烘成纹理
                    // 后只剩合成。字形、影参（radius 4 / 0.95、影色
                    // 随明暗）一字未动，纹理与原渲染同源，观感等价。
                    .drawingGroup()
            }
            // 副行（F2 3.8.639 立）：原来版本号与签名到期拼在同一行
            //（`"版本 · 剩 5 天"`）。第九十版：到期改走图标角标
            //（czfExpiryBadge），副行只放版本号——原来版本关掉后
            // 这行只剩「剩 X 天」孤零零飘在行间（用户 18:38 截图，
            // 像脏东西）。版本开关关或版本号取不到（"?"）时整行
            // 不渲染；`app.version` 是 `LCAppModel` 公开计算属性。
            // 第九十版（可读性）：副行原来裸 .secondary、无阴影，
            // 压在背景图深色区域看不清——补与名字同款晕影。
            // 第九十三版（v92 体检 NOTE-1）：副行当时只补了主层
            // （radius 4），缺名字那层宽幅弱影（radius 8/0.6）——
            // 本版补齐，与名字严格同款双层；晕影色随明暗与系统
            // 底同向，无背景图时观感不变的口径照旧。
            // 第一百三十四版：与名字同版砍回单层主层（radius 4 /
            // 0.95），宽幅弱影层撤除（审计线二第 1 名，理由见
            // 名字处注释）；与名字严格同款的口径改为同款单层。
            let czfCaptionText = (czfShowAppVersion && app.version != "?") ? app.version : ""
            if !czfCaptionText.isEmpty {
                Text(czfCaptionText)
                    .font(.caption2)
                    // 第一百二十八版：深壁纸时版本转浅灰白（白
                    // 0.92，harness 量测后由 0.85 上调保对比度）；
                    // 其余情形 .secondary 与原口径一致。
                    .foregroundStyle(czfLightTextOnDarkWallpaper ? Color.white.opacity(0.92) : Color.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .shadow(color: czfUseDarkShadow ? .black.opacity(0.95) : .white.opacity(0.95), radius: 4, x: 0, y: 0)
                    // 第一百五十六版（优化轮 S-01）：版本行同款光栅
                    // 化（理由见名字处注释），影参与字形不动。
                    .drawingGroup()
            }
        }
        // 去阴影（3.8.418）：417 刚加的 AppBannerBG 卡片底撤掉——
        // 卡片在白底上看着像一层阴影，用户 19:09 报“源有阴影”。
        // App 格子回扁平（裸图标 + 名字），与源页格子一样，
        // 两页都无阴影。417 的去液体（切换行/批量底栏实底）保留。
        .contentShape(Rectangle())
        // VoiceOver：cell 不是 Button，启动/进设置全靠手势，
        // VoiceOver 不可用；合并为一个按钮元素，标签用 App 名，
        // 动作为启动（actions.onLaunch）。手势逻辑本身不动。
        .accessibilityElement(children: .combine)
        .accessibilityLabel(app.displayName)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            actions.onLaunch(app)
        }
        // 单双击（3.8.419）：跟列表 banner 原来一样——单击启动、
        // 双击进设置。批量模式下改普通单击直接勾选，不要双击识别
        //（3.8.428，设置审计 #32 / App 页 #5：原来批量也走双击优先，
        // 单击要等约 0.3 秒双击超时才勾选）；手势分支见下
        // CZFAppGridTapGesture，VoiceOver 的 accessibilityAction
        // 调 onLaunch 不动（427 U8）。
        .modifier(CZFAppGridTapGesture(batchMode: batchMode, app: app, actions: actions))
        .overlay(alignment: .topTrailing) {
            if batchMode {
                Image(systemName: actions.isBatchSelected(app) ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(actions.isBatchSelected(app) ? LCThemeColor.accent : .secondary)
                    .background(Color(.systemBackground).opacity(0.85), in: Circle())
                    // 低 #55：勾选圈向外偏移，别压在图标一角。
                    .offset(x: 6, y: -6)
            }
        }
        .overlay(alignment: .topTrailing) {
            // F3（3.8.635）：运行中角标——图标右上角绿点，无文字；
            // 点图标本身即带回已有窗口（onLaunch 走带回路，不多起）。
            // 批量模式下勾选圈已占右上角，绿点让位，不叠在一起。
            // MultitaskDockManager 是 16+ 类型，见 CZFRunningDot 注释。
            if !batchMode, #available(iOS 16.0, *) {
                CZFRunningDot(app: app)
                    .offset(x: 4, y: -4)
            }
        }
        .overlay(alignment: .topLeading) {
            // 3.8.641（F1 + UI 打磨）：置顶标记——左上角小图钉，置顶的
            // App 一眼认得出（勾选圈与绿点都在右上角，不叠）；切换置顶
            // 即重排，父视图重建时本标记跟着刷，不用另订阅。
            if CZFListPinnedStore.shared.isPinned(app) {
                Image(systemName: "pin.fill")
                    .font(.caption)
                    .foregroundColor(LCThemeColor.accent)
                    .background(Color(.systemBackground).opacity(0.85), in: Circle())
                    .offset(x: -6, y: -6)
            }
        }
        .contextMenu {
            // 低 #9：批量模式下不挂 contextMenu——原来长按仍能调出
            // 删除/隐藏/锁定等破坏性菜单；空内容时不弹菜单。
            if !batchMode {
                czfContextMenu
            }
        }
        .alert("提示", isPresented: Binding(get: { czfCellError != nil }, set: { if !$0 { czfCellError = nil } })) {
            Button("lc.common.ok".loc, role: .cancel) {
            }
        } message: {
            Text(czfCellError ?? "")
        }
        // 3.8.645（F1）：导出完弹系统分享表。分享的 URL 在内容闭包
        // 里当场抓住（LCWebView:147 同款）：state 在 sheet 已开时
        // 再变也不会换掉已建好的活动控制器。清理走 onComplete
        //（ViewExtensions:515 注释）：completion 是活动真正结束
        // 的点，“存储到‘文件’”的 picker 在用户选好目的地后才拷
        // 源文件、第三方分享扩展在扩展进程启动后才读文件，都是
        // sheet 关掉之后；onDismiss 删就分享失败。取消也删——
        // tmp 里的 .ipa 只是导出中转，不留残留。
        .sheet(isPresented: Binding(get: { czfExportIPAURL != nil }, set: { if !$0 { czfExportIPAURL = nil } })) {
            if let exportURL = czfExportIPAURL {
                ActivityViewController(activityItems: [exportURL]) { _, _, _, _ in
                    try? FileManager.default.removeItem(at: exportURL.deletingLastPathComponent())
                    czfExportIPAURL = nil
                }
            }
        }
        // O-13：图标首次生成放后台——快路径已有图标直接返回，
        // 未命中才后台生成，生成完回主线程刷 state；task 的 id
        // 是 App+明暗，cell 复用/滚动走后旧 task 即取消，
        // 取消了就不刷 state，不会刷到已复用的别的 cell。
        .task(id: czfCurrentIconKey) {
            let key = czfCurrentIconKey
            // 第一百二十八版：取不到图时有界重试——刚装完的 App
            // 首次生成可能赶上装机写盘未稳而返 nil（GitVault 实
            // 报），原来一次 nil 就永久占位到 cell 重建；现在每
            // 轮先复查缓存（别路生成好就直接用），再走后台生
            // 成（含 128 版模型层兜底解析），最多 3 轮、间隔
            // 1.2 秒；真没图标的包 3 轮后仍占位，不死循环。
            for attempt in 0..<3 {
                if Task.isCancelled { return }
                if CZFAppIconLoader.cachedIconOnly(for: app.appInfo, darkModeIcon: darkModeIcon) != nil {
                    return
                }
                let icon = await CZFAppIconLoader.loadIcon(for: app.appInfo, darkModeIcon: darkModeIcon)
                guard !Task.isCancelled else { return }
                if let icon {
                    czfLoadedIcon = icon
                    czfLoadedIconKey = key
                    return
                }
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                }
            }
        }
    }

    // 3.8.702（F2）：忽略此版本 / 取消忽略更新——源页行菜单同款
    //（写完发 CZFRecomputeUpdatableCache 只重算不联网）；最新版
    // 从源页写的 CZFUpdatableLatestVersions 字典取（归一 ID →
    // 版本|build），写键用归一 Bundle ID，与 computeUpdatableApps
    // 的读键（源原始包名）同一口径。批量态设防现成：.contextMenu
    // 只在 !batchMode 时挂，不另写门。
    @ViewBuilder
    private var czfIgnoreUpdateMenuItems: some View {
        let czfNormalizedID = czfNormalizedBundleID(app.appInfo.bundleIdentifier() ?? "")
        let czfLatestDict = CZFUpdateIgnore.latestVersionDict(from: czfUpdatableLatestVersions)
        let czfHasUpdate = Set(czfUpdatableBundleIDs.split(separator: ",").map(String.init)).contains(czfNormalizedID)
        if czfHasUpdate, let czfLatestKey = czfLatestDict[czfNormalizedID] {
            Button("忽略此版本", systemImage: "bell.slash") {
                CZFUpdateIgnore.setIgnored(czfLatestKey, for: czfNormalizedID)
                NotificationCenter.default.post(name: Notification.Name("CZFRecomputeUpdatableCache"), object: nil)
            }
        }
        if let czfLatestKey = czfLatestDict[czfNormalizedID],
           let czfStored = CZFUpdateIgnore.ignoredVersion(for: czfNormalizedID) {
            let czfSplit = CZFUpdateIgnore.splitIgnoredKey(czfLatestKey)
            if CZFUpdateIgnore.isIgnoredStored(czfStored, version: czfSplit.version, build: czfSplit.build) {
                Button("取消忽略更新", systemImage: "bell") {
                    CZFUpdateIgnore.setIgnored(nil, for: czfNormalizedID)
                    NotificationCenter.default.post(name: Notification.Name("CZFRecomputeUpdatableCache"), object: nil)
                }
            }
        }
    }

    // 3.8.704（F-3）：更新这个 App——仅有更新时出现；URL 从源页写的
    // CZFUpdatableDownloadURLs 字典取（归一 ID → 下载 URL），三重门
    // 缺一不可：在可更新 ID 集内（已忽略/已跳过/暂停源的 App 天然不
    // 在集内，与“仅可更新”口径一致）+ 字典有该 ID 的 URL + 后缀
    // ipa/tipa（dylib 仍走源页清单的 installTweakIfDylib 路）。
    // 只写待装队列（preview:true，安装前预览确认），App 页
    // onReceive/onAppear 排空，不切 Tab。字典读法走 CZFSkippedUpdate
    // 同款整存整取；ID 集是 @AppStorage，变了即触发本 cell 重算。
    @ViewBuilder
    private var czfUpdateMenuItem: some View {
        let czfNormalizedID = czfNormalizedBundleID(app.appInfo.bundleIdentifier() ?? "")
        let czfHasUpdate = Set(czfUpdatableBundleIDs.split(separator: ",").map(String.init)).contains(czfNormalizedID)
        let czfDownloadURLs = (UserDefaults.standard.dictionary(forKey: "CZFUpdatableDownloadURLs") as? [String: String]) ?? [:]
        if czfHasUpdate, let czfURLString = czfDownloadURLs[czfNormalizedID], let czfURL = URL(string: czfURLString), ["ipa", "tipa"].contains(czfURL.pathExtension.lowercased()) {
            Button("更新这个 App", systemImage: "arrow.down.circle") {
                CZFSourcePendingInstall.append(CZFSourcePendingInstallItem(url: czfURL, autoReplace: false, preview: true, forceAsNew: false))
            }
        }
    }

    // 长按菜单：banner makeContextMenu() 的 SwiftUI 复刻（顶层项
    // 逐项接现有方法）。banner 里没有“置顶”这一项，网格也不编。
    @ViewBuilder
    private var czfContextMenu: some View {
        // 1. Containers：多容器时才出现；三个一起改（选中、默认
        // 文件夹、dataUUID），与 banner 注释同款，免得重载丢选。
        if app.uiContainers.count > 1 {
            Menu("容器") {
                ForEach(app.uiContainers, id: \.self) { container in
                    Button {
                        app.uiSelectedContainer = container
                        app.uiDefaultDataFolder = container.folderName
                        app.appInfo.dataUUID = container.folderName
                        // 3.8.728（B-2）：切容器后同步小组件快照——快照的
                        // folderName 取 uiSelectedContainer，不刷小组件仍指
                        // 旧容器、点启动进旧分身；模型表从 DataManager 现取
                        //（固定切换同款，见 MultitaskDockView czfSyncWidgetSnapshot）。
                        CZFWidgetSnapshot.sync(apps: DataManager.shared.model.apps + DataManager.shared.model.hiddenApps + DataManager.shared.model.arm32EmuApps)
                    } label: {
                        if container == app.uiSelectedContainer {
                            Label(container.name, systemImage: "checkmark")
                        } else {
                            Text(container.name)
                        }
                    }
                }
            }
        }
        // 2. 打开数据文件夹（banner openDataFolder 同款拼 URL）。
        if !app.uiIsShared, app.uiSelectedContainer != nil {
            Button("lc.appBanner.openDataFolder".loc, systemImage: "folder") {
                czfOpenDataFolder(for: app)
            }
        }
        // 多任务切换（banner 同款：标题按当前偏好翻）。
        if #available(iOS 16.0, *) {
            Button(
                app.shouldLaunchInMultitaskMode ? "lc.appBanner.run".loc : "lc.appBanner.multitask".loc,
                systemImage: app.shouldLaunchInMultitaskMode ? "play.fill" : "macwindow.badge.plus"
            ) {
                actions.onLaunchMultitask(app)
            }
        }
        // 添加到主屏幕：复制启动链接 + 保存图标 + 创建 App Clip（banner 同款三项）。
        Menu("lc.appBanner.addToHomeScreen".loc, systemImage: "plus.app") {
            Button("lc.appBanner.copyLaunchUrl".loc, systemImage: "link") {
                czfCopyLaunchURL(for: app)
            }
            Button("lc.appBanner.saveAppIcon".loc, systemImage: "square.and.arrow.down") {
                Task { await actions.onSaveIcon(app) }
            }
            Button("lc.appBanner.createAppClip".loc, systemImage: "appclip") {
                Task { await actions.onCreateAppClip(app) }
            }
        }
        Button("lc.tabView.settings".loc, systemImage: "gear") {
            actions.onOpenSettings(app)
        }
        // 3.8.639（F3）：复制 Bundle ID——排续签/双图标问题时常要报
        // Bundle ID，原来只能进设置页长按选中信息区那行文本复制；
        // 标题硬编码中文，沿用本菜单“隐藏/锁定/恢复显示”硬编码先例。
        Button("复制 Bundle ID", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = app.appInfo.bundleIdentifier() ?? ""
        }
        // 3.8.647（F2）：复制版本号——与“复制 Bundle ID”同款硬编码中文；
        // version 是 "?"（读不到）时不显示，照抄版本行 app.version == "?" 的判法。
        if app.version != "?" {
            Button("复制版本号", systemImage: "doc.on.doc") {
                // 3.8.704（B-1）：复制带 build 的版本号，与显示一致——
                // 只升 build 的更新原来复制出来与已装版无异；build 缺省
                // "0" 时只复制短版本（LCAppListView :1684 同款守卫）。
                let czfBuild = app.appInfo.buildVersion() ?? ""
                UIPasteboard.general.string = czfBuild != "0" && !czfBuild.isEmpty ? "\(app.version) (\(czfBuild))" : app.version
            }
        }
        // 3.8.645（F1）：导出 IPA——把已装 App 的 .app 原样打成标准
        // Payload/*.app 的 .ipa 走系统分享表（存文件/发给别人/导入
        // SideInstaller）。链接装的 App 不进文件库、续签也要先把 IPA
        // 导入文件库，导出即备份。标题硬编码中文，沿用本菜单“复制
        // Bundle ID”硬编码先例。
        Button(czfExporting ? "正在导出…" : "导出 IPA", systemImage: "square.and.arrow.up") {
            czfExportIPA()
        }
        .disabled(czfExporting)
        // 3.8.682（F1）：备份这个 App——单项进批量备份范围单（复用
        // batchBackup：人脸门、busy 标志与回执全在那路）；标题硬编码
        // 中文，沿用本菜单“复制 Bundle ID”硬编码先例。
        Button("备份这个 App", systemImage: "square.and.arrow.down") {
            actions.onBackupRequest(app)
        }
        // 3.8.726（F-1）：恢复这个 App——单项进批量恢复范围单（复用
        // batchRestore：人脸门、busy 标志与回执全在那路）；标题硬编码
        // 中文，沿用本菜单“复制 Bundle ID”硬编码先例。
        Button("恢复这个 App", systemImage: "arrow.counterclockwise") {
            actions.onRestoreRequest(app)
        }
        // 3.8.734（F-1）：查看备份——直进数据管理恢复页（搜索预填该 App
        // 显示名）；标题硬编码中文，沿用本菜单“复制 Bundle ID”硬编码先例。
        Button("查看备份", systemImage: "externaldrive") {
            actions.onViewBackups(app)
        }
        // 3.8.641（F1）：置顶/取消置顶——列表置顶（CZFListPinnedApps 键，
        // 与坞固定区无关）；切换后重排，八种排序下置顶组都固定在前。
        // 标题硬编码中文，沿用本菜单“复制 Bundle ID”硬编码先例。
        Button(CZFListPinnedStore.shared.isPinned(app) ? "取消置顶" : "置顶", systemImage: CZFListPinnedStore.shared.isPinned(app) ? "pin.fill" : "pin") {
            CZFListPinnedStore.shared.toggle(app)
            LCAppSortManager.shared.czfResortAfterPinChange()
        }
        // 3.8.700（F1）：固定到面板/取消固定——与“置顶”不同：置顶是
        // 列表内排前，固定是进坞固定区（CZFPinnedAppsStore，坞面板行
        // 菜单/源页菜单同款）；文案按固定态翻，协调员定“固定到面板”。
        // 标题硬编码中文，沿用本菜单“复制 Bundle ID”硬编码先例。
        Button(CZFPinnedAppsStore.shared.isPinned(app) ? "取消固定" : "固定到面板", systemImage: CZFPinnedAppsStore.shared.isPinned(app) ? "pin.slash" : "pin") {
            CZFPinnedAppsStore.shared.toggle(app)
        }
        // 3.8.702（F2）：忽略此版本 / 取消忽略更新（见 czfIgnoreUpdateMenuItems）。
        czfIgnoreUpdateMenuItems
        // 3.8.704（F3）：更新这个 App（见 czfUpdateMenuItem），仅有更新时出现。
        czfUpdateMenuItem
        // 单 App VPN（banner 同款文案与开关语义）。
        Button(
            CZFVPNManager.isEnabled(for: app.appInfo) ? "关闭 VPN 打开" : "用 VPN 打开",
            systemImage: "globe"
        ) {
            actions.onToggleVPN(app)
        }
        // 插件文件夹多选（banner 同款：“无”清空，点一下勾/取消）。
        Menu("lc.appSettings.tweakFolder".loc, systemImage: "wrench.and.screwdriver") {
            Button("lc.common.none".loc) {
                app.uiTweakFolder = nil
            }
            ForEach(DataManager.shared.model.tweakFolderNames, id: \.self) { folderName in
                Button {
                    app.toggleTweakFolder(folderName)
                } label: {
                    if LCAppModel.czfSplitTweakFolders(app.uiTweakFolder).contains(folderName) {
                        Label(folderName, systemImage: "checkmark")
                    } else {
                        Text(folderName)
                    }
                }
            }
        }
        // 隐藏 / 恢复显示、锁定 / 解锁：banner 菜单里没有这两项，
        // 是网格多加的（调的都是 LCAppModel 已有方法，见报告）。
        Button(app.appInfo.isHidden ? "恢复显示" : "隐藏", systemImage: app.appInfo.isHidden ? "eye" : "eye.slash") {
            Task { await app.toggleHidden() }
        }
        Button(app.appInfo.isLocked ? "解锁" : "锁定", systemImage: app.appInfo.isLocked ? "lock.open" : "lock") {
            // 3.8.556（L233）：同横幅卡——!app.appInfo.isLocked 在裸 Task 里算就是离主线程读 _info；整段放主 actor 上算（按钮标题那两处读在 body 求值时、主线程，安全不动）。
            // 3.8.730（B-1）：锁完回列表页重算可见区过滤——“仅锁定”开着时刚锁/解的 App 立即进出列表，否则缓存不知道。
            Task { @MainActor in
                await app.setLocked(newLockState: !app.appInfo.isLocked)
                actions.onLockChanged()
            }
        }
        if !app.uiIsShared {
            // 3.8.645（UI 打磨）：卸载是唯一的 destructive 项，与上面
            // 一组普通项之间加一条分隔线，误删少一点。
            Divider()
            Button("lc.appBanner.uninstall".loc, systemImage: "trash", role: .destructive) {
                actions.onDeleteRequest(app)
            }
        }
    }

    // 3.8.645（F1）：导出 IPA——后台线程拷包 + 打包（大包压缩别卡
    // 主线程），完事回主线程弹分享表/报错。bundlePath 与导出中标志
    // 都在主线程上取/置（按钮回调在主 actor 上）；Task.detached
    // 里只用已取出的本地字符串，不碰 @State 与 _info。
    private func czfExportIPA() {
        guard !czfExporting else { return }
        guard let bundlePath = app.appInfo.bundlePath() else {
            czfCellError = "找不到 App 包路径"
            return
        }
        czfExporting = true
        Task.detached(priority: .userInitiated) {
            do {
                let url = try LCUtils.czfExportIPA(forBundlePath: bundlePath)
                await MainActor.run {
                    czfExporting = false
                    czfExportIPAURL = url
                }
            } catch {
                await MainActor.run {
                    czfExporting = false
                    czfCellError = error.localizedDescription
                }
            }
        }
    }

    // banner openDataFolder 同款：容器名先 percent-encoding 再拼
    // shareddocuments://，拼不出弹提示而不是静默 return。
    // 3.8.900（L572-5）：外置容器（选中容器带 storageBookMark）的数据不住在
    // dataPath 下，原来无条件拼 shareddocuments://dataPath/<夹名>，文件 App
    // 打开的是不存在的本地路径（横幅卡/容器设置页同款已修）。外置容器直接开
    // 解析出的 URL（D:7322 外部备份文件夹同款）；书签已死时弹现有提示，不开错路。
    private func czfOpenDataFolder(for app: LCAppModel) {
        if let selected = app.uiSelectedContainer, selected.storageBookMark != nil {
            if selected.bookmarkResolved, let resolvedURL = selected.resolvedContainerURL {
                UIApplication.shared.open(resolvedURL)
            } else {
                czfCellError = "无法打开数据文件夹"
            }
            return
        }
        guard let folderName = app.uiSelectedContainer?.folderName,
              let encodedName = folderName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "shareddocuments://\(LCPath.dataPath.path)/\(encodedName)") else {
            czfCellError = "无法打开数据文件夹"
            return
        }
        UIApplication.shared.open(url)
    }

    // banner copyLaunchUrl 同款。
    private func czfCopyLaunchURL(for app: LCAppModel) {
        guard let relativeBundlePath = app.appInfo.relativeBundlePath else { return }
        // L60-1：值里带 & 时 urlQueryAllowed 会放行它、接收侧从 &
        // 处切断，改走 czfQueryValueAllowed（排除 &）。
        let encodedBundlePath = relativeBundlePath.addingPercentEncoding(withAllowedCharacters: .czfQueryValueAllowed) ?? relativeBundlePath
        if let folderName = app.uiSelectedContainer?.folderName {
            let encodedFolder = folderName.addingPercentEncoding(withAllowedCharacters: .czfQueryValueAllowed) ?? folderName
            UIPasteboard.general.string = "livecontainer://livecontainer-launch?bundle-name=\(encodedBundlePath)&container-folder-name=\(encodedFolder)"
        } else {
            UIPasteboard.general.string = "livecontainer://livecontainer-launch?bundle-name=\(encodedBundlePath)"
        }
    }
}

// 网格设置 sheet：列数/图标大小改完立即生效（@AppStorage 双向
// 绑定）；底部“恢复原来模式”切回列表并 dismiss。
// MARK: - App 页自定义背景（3.8.413）
// 图片存 Documents/CZFAppBackground.jpg（等比缩到最长边 1600 再存，
// 原图几 MB 不直接落盘）；版本号放 @AppStorage，选图/清除时 +1，
// LCAppListView 监听版本号重读图片。部署目标 iOS 15 没有 PhotosPicker，
// 用 UIImagePickerController（iOS 15 可用）包一层。
// 壁纸存储共享实现（D2）：App 页与源页壁纸只有 versionKey/fileName
// 不同，load/save/clear/hasImage + O-31 缓存逐字相同。
// 两 enum 各持一个实例，缓存分开（App 图与源图是两张），
// 对外 API（versionKey/loadImage/save/clear/hasImage）不变。
final class CZFBackgroundStore {
    let versionKey: String
    let fileName: String
    var fileURL: URL { LCPath.docPath.appendingPathComponent(fileName) }
    // 第一百二十八版：壁纸明暗判定——save/load 时算一次平均亮
    // 度（降采样 48×48、逐像素 0.299/0.587/0.114 加权，量纲为
    // 0–1 的 sRGB 平均亮度），判定存标准库：darkKey 存 Bool
    // （深壁纸与否）、lumaKey 存原值备查。阈值 0.52：用户两张
    // 真壁纸按截图采样推算原图——亮天佛像 ≈0.58、深绿山水
    // ≈0.45，两侧各留余量。格子文字据此在黑字白晕/白字黑影
    // 间切换（CZFAppGridCell）；压暗滑杆等既有语义不动。
    var darkKey: String { versionKey.replacingOccurrences(of: "Version", with: "Dark") }
    private var lumaKey: String { darkKey + "Luma" }
    static let czfDarkLumaThreshold = 0.52
    // 第一百二十九版：逐格判定单独用 0.48（全局口径不动）——
    // harness129 实测：平底对比度的黑白交叉点在 sRGB 亮度
    // ≈0.46；亮度 0.496 的格子走白字时簇环绕 p10 只有 4.15
    // （<4.5），走黑字平底 ≈5.2。0.48 落在交叉点与原阈值之
    // 间：用户两张真壁纸的逐格亮度分布在此区间内没有其他格
    // 子（佛像暗格 0.357/0.246、最近亮格 0.580；山水仅该格
    // 0.496 被翻到黑字，其余格判定不变）。
    static let czfCellDarkLumaThreshold = 0.48
    // 第一百二十九版：逐格判定只挂 App 页壁纸（源页无网格文字）。
    let czfForAppGrid: Bool
    private var cellLumaKey: String { darkKey + "CellLumas" }
    private var cellSigKey: String { darkKey + "CellSig" }

    static func czfMeanLuma(of image: UIImage) -> Double? {
        let side = 48
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cg = image.cgImage,
              let ctx = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var sum = 0.0
        var count = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3]) / 255.0
            // 读数是预乘值，先除 alpha 还原（壁纸全不透明时 a=1、无影响）。
            let r = a > 0 ? Double(pixels[i]) / a : 0
            let g = a > 0 ? Double(pixels[i + 1]) / a : 0
            let b = a > 0 ? Double(pixels[i + 2]) / a : 0
            sum += 0.299 * r + 0.587 * g + 0.114 * b
            count += 1
        }
        guard count > 0 else { return nil }
        return sum / Double(count) / 255.0
    }

    private func czfRefreshDarkDecision(from image: UIImage) {
        guard let luma = Self.czfMeanLuma(of: image) else { return }
        UserDefaults.standard.set(luma, forKey: lumaKey)
        UserDefaults.standard.set(luma < Self.czfDarkLumaThreshold, forKey: darkKey)
        czfRefreshCellLumas(from: image)
    }

    // 第一百二十九版：逐格名字带亮度——128 版全图平均一刀切在
    // 混合明暗壁纸上判错格（用户 21:45 佛像图：全图 ≈0.58 判亮、
    // 全员黑字，但最下排 Mori/twoyi 的名字压在莲座暗部上，77 按
    // 真机截图逐格量：其余格 ≥0.6、这两格 ≈0.44/0.34）。本版在
    // 壁纸设定/读取时按网格标称几何逐格采样名字带局部平均亮度，
    // 存 [Double]（行优先）+ 布局签名（列数|名版开关|屏尺寸）；
    // 签名不符（改列数/开关/换机）由读取端按当前布局重算。
    // 全局 darkKey 口径保留不动，其他消费方不受影响。
    static func czfCellSignature(columns: Int, showsName: Bool, showsVersion: Bool, screenSize: CGSize) -> String {
        "\(max(3, min(6, columns)))|\(showsName ? 1 : 0)\(showsVersion ? 1 : 0)|\(Int(screenSize.width.rounded()))x\(Int(screenSize.height.rounded()))"
    }

    // 采样几何与真机标定（用户 21:45 截图 440×956pt 逐点量）：
    // 边距 16、列距 16、行距 12；格宽 =(屏宽−32−(列−1)×16)/列；
    // 文字区高：名+版 59（间距 6＋名框 34＋间距 6＋版行 ≈13）、
    // 仅名 40、仅版 19；首行格顶 212pt（该机实测：搜索抽屉与分
    // 段条之下的内容起点；±数 pt 只让采样带在文字带内微移，带
    // 高约 38pt、容差足够）。采样带 = 格顶＋格宽＋4 到格底−1、
    // 左右各内收 2pt，落在名字/版本号文字带上。图按
    // scaledToFill 铺满屏的映射渲进 2× 点尺寸位图采样；
    // 位图内存首行即所绘图顶行（harness129 合成图实测：上白
    // 下黑图按自顶向下行序读回一致；曾按自底向上翻转读过，
    // 合成自检当场判反——勿再翻）。
    static func czfCellBandLumas(of image: UIImage, columns: Int, showsName: Bool, showsVersion: Bool, screenSize: CGSize) -> [Double] {
        guard screenSize.width > 0, screenSize.height > 0, let cg = image.cgImage else { return [] }
        let cols = max(3, min(6, columns))
        let scale: CGFloat = 2
        let bufW = Int((screenSize.width * scale).rounded())
        let bufH = Int((screenSize.height * scale).rounded())
        guard bufW > 0, bufH > 0 else { return [] }
        var pixels = [UInt8](repeating: 0, count: bufW * bufH * 4)
        guard let ctx = CGContext(data: &pixels, width: bufW, height: bufH, bitsPerComponent: 8, bytesPerRow: bufW * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        let iw = CGFloat(cg.width)
        let ih = CGFloat(cg.height)
        let fill = max(screenSize.width / iw, screenSize.height / ih)
        let dw = iw * fill * scale
        let dh = ih * fill * scale
        ctx.draw(cg, in: CGRect(x: (CGFloat(bufW) - dw) / 2, y: (CGFloat(bufH) - dh) / 2, width: dw, height: dh))
        let cellW = (screenSize.width - 32 - CGFloat(cols - 1) * 16) / CGFloat(cols)
        let textZone: CGFloat = (showsName && showsVersion) ? 59 : (showsName ? 40 : (showsVersion ? 19 : 0))
        let cellH = cellW + textZone
        let pitch = cellH + 12
        let gridTop: CGFloat = 212
        var result: [Double] = []
        var row = 0
        while row < 12 {
            let cellTop = gridTop + pitch * CGFloat(row)
            let bandTop = cellTop + cellW + 4
            if bandTop > screenSize.height - 16 { break }
            let bandBottom = min(cellTop + cellH - 1, screenSize.height)
            for col in 0..<cols {
                let cellX = 16 + CGFloat(col) * (cellW + 16)
                let px0 = max(0, Int(((cellX + 2) * scale).rounded()))
                let px1 = min(bufW, Int(((cellX + cellW - 2) * scale).rounded()))
                let pyTop = max(0, Int((bandTop * scale).rounded()))
                let pyBot = min(bufH, Int((bandBottom * scale).rounded()))
                guard px1 > px0, pyBot > pyTop else { result.append(1); continue }
                var sum = 0.0
                var count = 0
                for py in pyTop..<pyBot {
                    var idx = (py * bufW + px0) * 4
                    for _ in px0..<px1 {
                        let a = Double(pixels[idx + 3]) / 255.0
                        let r = a > 0 ? Double(pixels[idx]) / a : 0
                        let g = a > 0 ? Double(pixels[idx + 1]) / a : 0
                        let b = a > 0 ? Double(pixels[idx + 2]) / a : 0
                        sum += 0.299 * r + 0.587 * g + 0.114 * b
                        count += 1
                        idx += 4
                    }
                }
                result.append(count > 0 ? sum / Double(count) / 255.0 : 1)
            }
            row += 1
        }
        return result
    }

    // 按当前布局（标准库里的列数/名版开关 + 当前屏尺寸）采样并
    // 存逐格亮度 + 签名；仅 App 页 store 执行（源页直接返回）。
    private func czfRefreshCellLumas(from image: UIImage) {
        guard czfForAppGrid else { return }
        let d = UserDefaults.standard
        let columns = (d.object(forKey: "CZFAppGridColumns") as? Int) ?? 5
        let showsName = (d.object(forKey: "CZFShowAppName") as? Bool) ?? true
        let showsVersion = (d.object(forKey: "CZFShowAppVersion") as? Bool) ?? true
        let size = UIScreen.main.bounds.size
        let lumas = Self.czfCellBandLumas(of: image, columns: columns, showsName: showsName, showsVersion: showsVersion, screenSize: size)
        guard !lumas.isEmpty else { return }
        d.set(lumas, forKey: cellLumaKey)
        d.set(Self.czfCellSignature(columns: columns, showsName: showsName, showsVersion: showsVersion, screenSize: size), forKey: cellSigKey)
    }

    // 读取端（网格视图）：签名与当前布局一致直接用存量；不一致
    // （改过列数/开关、或 128 版老壁纸还没逐格数据）按当前布局
    // 从存盘壁纸重算并回存。无壁纸返回空数组，格子回全局口径。
    func czfCellLumas(columns: Int, showsName: Bool, showsVersion: Bool, screenSize: CGSize) -> [Double] {
        guard czfForAppGrid else { return [] }
        let sig = Self.czfCellSignature(columns: columns, showsName: showsName, showsVersion: showsVersion, screenSize: screenSize)
        if UserDefaults.standard.string(forKey: cellSigKey) == sig {
            let stored = (UserDefaults.standard.array(forKey: cellLumaKey) ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
            if !stored.isEmpty { return stored }
        }
        guard let image = loadImage() else { return [] }
        let lumas = Self.czfCellBandLumas(of: image, columns: columns, showsName: showsName, showsVersion: showsVersion, screenSize: screenSize)
        if !lumas.isEmpty {
            UserDefaults.standard.set(lumas, forKey: cellLumaKey)
            UserDefaults.standard.set(sig, forKey: cellSigKey)
        }
        return lumas
    }
    // O-31 壁纸缓存：解码后的图放内存里，版本号没变就直接
    // 用，不再每次进页都从磁盘重读重解一张 1600px 的 JPEG
    //（切 Tab 一次就解一次）。版本键是选图/清除时 +1 的
    // 唯一失效信号；save()/clear() 里也清缓存，双保险。
    private var cachedImage: UIImage?
    private var cachedVersion: Int = -1
    init(versionKey: String, fileName: String, czfForAppGrid: Bool = false) {
        self.versionKey = versionKey
        self.fileName = fileName
        self.czfForAppGrid = czfForAppGrid
    }
    func loadImage() -> UIImage? {
        let version = UserDefaults.standard.integer(forKey: versionKey)
        if let cached = cachedImage, cachedVersion == version {
            return cached
        }
        let image = UIImage(contentsOfFile: fileURL.path)
        cachedImage = image
        cachedVersion = version
        // 第一百二十八版：旧版本存的壁纸没有明暗判定——首次读
        // 到时补算一次并存下，之后不再重算（save/clear 维护）。
        // 第一百二十九版：已有全局判定但没逐格数据的（128 版
        // 老壁纸），逐格一份单独补算。
        if let image {
            if UserDefaults.standard.object(forKey: darkKey) == nil {
                czfRefreshDarkDecision(from: image)
            } else if czfForAppGrid, UserDefaults.standard.object(forKey: cellLumaKey) == nil {
                czfRefreshCellLumas(from: image)
            }
        }
        return image
    }
    func save(_ image: UIImage) {
        let maxSide: CGFloat = 1600
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        UIGraphicsBeginImageContextWithOptions(target, true, 1)
        image.draw(in: CGRect(origin: .zero, size: target))
        let scaled = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        guard let data = (scaled ?? image).jpegData(compressionQuality: 0.85) else { return }
        try? data.write(to: fileURL, options: .atomic)
        cachedImage = nil
        // 第一百二十八版：新壁纸存好即算明暗判定（用缩放后的
        // 图算，与实际存盘内容一致）。
        czfRefreshDarkDecision(from: scaled ?? image)
    }
    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        cachedImage = nil
        // 第一百二十八版：图清了判定一并清，免得残留判定让
        // 无壁纸时文字还按深壁纸走。
        UserDefaults.standard.removeObject(forKey: darkKey)
        UserDefaults.standard.removeObject(forKey: lumaKey)
        // 第一百二十九版：逐格亮度与签名一并清。
        UserDefaults.standard.removeObject(forKey: cellLumaKey)
        UserDefaults.standard.removeObject(forKey: cellSigKey)
    }
    var hasImage: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }
}

enum CZFAppBackground {
    private static let store = CZFBackgroundStore(versionKey: "CZFAppBackgroundVersion", fileName: "CZFAppBackground.jpg", czfForAppGrid: true)
    static var versionKey: String { store.versionKey }
    static var fileName: String { store.fileName }
    static var fileURL: URL { store.fileURL }
    static func loadImage() -> UIImage? { store.loadImage() }
    static func save(_ image: UIImage) { store.save(image) }
    static func clear() { store.clear() }
    static var hasImage: Bool { store.hasImage }
    // 第一百二十九版：逐格名字带亮度（网格视图按当前布局取）。
    static func cellLumas(columns: Int, showsName: Bool, showsVersion: Bool, screenSize: CGSize) -> [Double] {
        store.czfCellLumas(columns: columns, showsName: showsName, showsVersion: showsVersion, screenSize: screenSize)
    }
}

// MARK: - 源页自定义背景（3.8.453）：与 App 页分开存。
// 用户要“源是源壁纸、App 是 App 壁纸”——之前两页共用同一张
// CZFAppBackground.jpg，源页设的图会盖掉 App 页的、反之亦然，
// 各以为是自己的。分开：源页存 CZFSourceBackground.jpg，
// 版本键 CZFSourceBackgroundVersion；App 页不动。
enum CZFSourceBackground {
    private static let store = CZFBackgroundStore(versionKey: "CZFSourceBackgroundVersion", fileName: "CZFSourceBackground.jpg")
    static var versionKey: String { store.versionKey }
    static var fileName: String { store.fileName }
    static var fileURL: URL { store.fileURL }
    static func loadImage() -> UIImage? { store.loadImage() }
    static func save(_ image: UIImage) { store.save(image) }
    static func clear() { store.clear() }
    static var hasImage: Bool { store.hasImage }
}

// 全屏壁纸（第一百零六版，用户 14:56 令「全屏壁纸也没弄好」）：
// App/源两页共用一份实现。之前两页各把图挂在 ScrollView 的
// .background 里——ScrollView 的框在导航栏/搜索/分段控件下方，
// 图的 .ignoresSafeArea() 顶不到那一带：App 页顶部标题/搜索
// 一带是纯色带、照片从搜索框下才开始；源页照片从页面中部才
// 露出、上沿一道硬边。106 版曾改挂页面根（NavigationView
// 本体）的 .background——第一百零七版订正：那个挂点在真机上
// 被导航容器的不透明底整幅盖死、两页纯白（用户 17:20 实报，
// 同构小 App 模拟器同症复现）；正确挂点是 NavigationView
// 里面的内容根（与标题/顶栏同层的内容本体）：图的全幅就是
// 整屏，向上沉到状态栏与导航/搜索区之后、向下沉到悬浮底栏
// 之后，无纯色带、无硬边。第一百零九版订正顶栏渲染：超薄
// 材质把头部一带的照片纹理糊平（头部区纹理方差 2 vs 内容
// 区 4417），真机上顶栏带就是纯色带加一道分界——顶栏背景
// 改全透明（czfWallpaperToolbarBackground），头部区与内容
// 区同为照片原样渲染；本视图挂点与铺法不变。
// 不包 ZStack（3.8.413 血泪：会把大标题/搜索栏/切换行叠到
// 一块），background 不动视图层级。开关与压暗仍由两页各自
// 在调用点按原口径算好传进来（App 页 CZFAppBackgroundEnabled
// 门 + CZFAppBackgroundDimPercent；源页无开关门、压暗读同一
// 把 DimPercent），本视图只负责铺。
struct CZFPageWallpaperBackground: View {
    let image: UIImage?
    let dimColor: Color
    let dimOpacity: Double

    var body: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .ignoresSafeArea()
                .overlay(dimColor.opacity(dimOpacity))
        }
    }
}

struct CZFAppBackgroundPicker: UIViewControllerRepresentable {
    var onPick: (UIImage) -> Void
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }
    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var onPick: (UIImage) -> Void
        init(onPick: @escaping (UIImage) -> Void) { self.onPick = onPick }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { onPick(image) }
            picker.dismiss(animated: true)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            picker.dismiss(animated: true)
        }
    }
}

struct CZFAppGridSettingsView: View {
    @Binding var columns: Int
    @Binding var iconSize: Int
    @Binding var gridMode: Bool
    // 排序入口只属于 App 页（3.8.431）：LCCustomSortView 排的是
    // 已安装 App。源页也共用这个设置页，之前没区分，源页点
    // “编辑排序”会打开 App 面板的排序页（用户 01:59 报
    // “编辑排序怎么编辑 APP 面板的了”）。源页传 false 藏掉。
    var showSort: Bool = true
    // 壁纸分家（3.8.453）：源页传 true，背景段读写
    // CZFSourceBackground；App 页默认 false，走 CZFAppBackground。
    var isSource: Bool = false
    @Environment(\.dismiss) private var dismiss
    // 自定义背景：版本号与列表页共用，选图/清除时 +1 触发列表页重读。
    // 两页各一把键，isSource 决定 bump 哪一把（见下面 helper）。
    @AppStorage(CZFAppBackground.versionKey) private var appBackgroundVersion = 0
    @AppStorage(CZFSourceBackground.versionKey) private var sourceBackgroundVersion = 0
    @State private var showBackgroundPicker = false
    @State private var backgroundThumb: UIImage?

    // 壁纸分家 helper（3.8.453）：背景段一律走这里，不直接碰
    // 某一页的存储，免得源页误写 App 的图。
    private func loadBackgroundThumb() -> UIImage? {
        isSource ? CZFSourceBackground.loadImage() : CZFAppBackground.loadImage()
    }
    private func saveBackground(_ image: UIImage) {
        if isSource { CZFSourceBackground.save(image) } else { CZFAppBackground.save(image) }
    }
    private func clearBackground() {
        if isSource { CZFSourceBackground.clear() } else { CZFAppBackground.clear() }
    }
    private var hasBackgroundImage: Bool {
        isSource ? CZFSourceBackground.hasImage : CZFAppBackground.hasImage
    }
    private func bumpBackgroundVersion() {
        if isSource { sourceBackgroundVersion += 1 } else { appBackgroundVersion += 1 }
    }
    // 自定义排序页（3.8.428，App 页 #6）：网格没有拖拽排序，
    // 从设置页进；与 LCAppListView 的排序菜单同款 sheet。
    @State private var showCustomSort = false
    // 图标文字两开关（第八十五版）：App 列表格子/横幅图标下
    // （旁）的名称与版本号显隐；标准库 CZF 键，进设置备份。
    // 格子（CZFAppGridCell）与横幅（LCAppBannerRootView）各自
    // 读同一键，默认开 = 现状逐字不变。
    @AppStorage("CZFShowAppName") private var czfShowAppName = true
    @AppStorage("CZFShowAppVersion") private var czfShowAppVersion = true
    // 背景开关与遮罩强度（第八十九版）：只对 App 页（源页背景
    // 是另一份存储，本版不动）。开关默认开 = 现状不变，关掉
    // 只隐藏不删图；遮罩强度 0–100（%），默认 12 = 原写死
    // 0.12。与 LCAppListView 共用同一把键，CZF 前缀进备份。
    @AppStorage("CZFAppBackgroundEnabled") private var czfBackgroundEnabled = true
    @AppStorage("CZFAppBackgroundDimPercent") private var czfBackgroundDimPercent = 12
    // 显示用钳位值（第九十三版，v92 体检 NOTE-3）：备份恢复可能
    // 带入越界存量值（如 150），渲染侧本来就钳 0–100，但标签与
    // 滑杆原先照原值显示——标签写「150%」、滑杆顶格，与实际
    // 效果不一致。这里只钳显示：标签与滑杆绑定 get 都走钳位
    // 值；set 不经钳位层回写存量，用户真拖动滑杆时才以 0–100
    // 内的新值写回。
    private var czfBackgroundDimClamped: Int {
        min(100, max(0, czfBackgroundDimPercent))
    }
    // Slider 要 Double 绑定，键存 Int 百分比，中间转一层。
    private var czfBackgroundDimBinding: Binding<Double> {
        Binding(
            get: { Double(czfBackgroundDimClamped) },
            set: { czfBackgroundDimPercent = Int($0.rounded()) }
        )
    }

    var body: some View {
        NavigationView {
            Form {
                // 显示模式（3.8.419）：切换行收进设置（建议第 3 条）——
                // 列表/网格切换不再常驻占一行，改在这里切；改完
                // 立即生效（gridMode 是 Binding），点“完成”收起。
                Section("显示模式") {
                    Picker("显示模式", selection: $gridMode) {
                        Text("网格模式").tag(true)
                        Text("列表模式").tag(false)
                    }
                    .pickerStyle(.segmented)
                }
                // 图标文字（第八十五版）：只对 App 页——源页格子
                // 显示的是源里的 App、不读这两把键，照排序段的
                // showSort 口径在源页藏掉整段免得误导。关掉名称
                // 只藏格子/横幅上的文字，VoiceOver 标签照旧。
                if showSort {
                    Section("图标文字") {
                        Toggle("显示 App 名称", isOn: $czfShowAppName)
                        Toggle("显示 App 版本号", isOn: $czfShowAppVersion)
                    }
                }
                // 排序入口（3.8.428，App 页 #6）：网格不能拖动排序
                //（LazyVGrid 拖拽重排风险大，这批只做设置入口），
                // 在设置页放显眼入口进自定义排序页；文案/图标照抄
                // App 页排序菜单里的“编辑排序”项
                //（LCAppListView.swift:606）。LCCustomSortView 保存时
                // 自己置排序类型为自定义，与菜单入口同款。
                // 3.8.431：源页不显示（showSort=false 时藏掉），
                // 否则源页点它会打开 App 面板的排序页。
                if showSort {
                    Section("排序") {
                        Button {
                            showCustomSort = true
                        } label: {
                            Label("lc.appList.sort.customManage".loc, systemImage: "slider.horizontal.3")
                        }
                    }
                }
                Section("列数") {
                    Picker("列数", selection: $columns) {
                        ForEach([3, 4, 5, 6], id: \.self) { count in
                            Text("\(count) 列").tag(count)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section("图标大小") {
                    Picker("图标大小", selection: $iconSize) {
                        Text("大").tag(0)
                        Text("中").tag(1)
                        Text("小").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
                Section("背景") {
                    if let thumb = backgroundThumb {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(height: 120)
                            .clipShape(RoundedRectangle(cornerRadius: LCTheme.Radius.m))
                    }
                    Button("选择背景图片") {
                        showBackgroundPicker = true
                    }
                    // 背景开关与遮罩滑杆（第八十九版）：只 App 页、
                    // 只在已有背景图时出现——没图先选图，不出
                    // 摆设控件；关掉开关只隐藏、图还在，随时能
                    // 开回来。源页背景是另一份存储，本版不动，
                    // 不露这两件。
                    if !isSource && hasBackgroundImage {
                        Toggle("显示背景图", isOn: $czfBackgroundEnabled)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("遮罩强度")
                                Spacer()
                                Text("\(czfBackgroundDimClamped)%")
                                    .foregroundColor(.secondary)
                            }
                            Slider(value: czfBackgroundDimBinding, in: 0...100, step: 1)
                        }
                    }
                    if hasBackgroundImage {
                        Button("清除背景", role: .destructive) {
                            clearBackground()
                            backgroundThumb = nil
                            bumpBackgroundVersion()
                        }
                    }
                }
                // “恢复原来模式”已并入上面的显示模式 Picker（选列表
                // 模式即恢复原来），不再单设一行。
            }
            .navigationTitle("网格设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                backgroundThumb = loadBackgroundThumb()
            }
            .sheet(isPresented: $showBackgroundPicker) {
                CZFAppBackgroundPicker { image in
                    saveBackground(image)
                    backgroundThumb = loadBackgroundThumb()
                    bumpBackgroundVersion()
                }
            }
            .sheet(isPresented: $showCustomSort) {
                LCCustomSortView()
            }
        }
    }
}
