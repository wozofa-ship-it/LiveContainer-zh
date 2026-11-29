//
//  LCAppSettingsView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/9/16.
//

import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LCAppSettingsView: View {
    @State private var documentPickerCoordinator = DocumentPickerCoordinator()

    private class DocumentPickerCoordinator: NSObject, UIDocumentPickerDelegate {
        var onDocumentPicked: ((URL) -> Void)?

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onDocumentPicked?(url)
        }
    }
    
    private var appInfo : LCAppInfo
    
    @ObservedObject private var model : LCAppModel
    

    @StateObject private var renameFolderInput = InputHelper()
    @StateObject private var moveToAppGroupAlert = YesNoHelper()
    @StateObject private var moveToPrivateDocAlert = YesNoHelper()
    @StateObject private var signUnsignedAlert = YesNoHelper()
    @StateObject private var addExternalNonLocalContainerWarningAlert = YesNoHelper()
    @State var choosingStorage = false
    
    @State private var errorShow = false
    @State private var errorInfo = ""
    // 3.8.900（L567-6）：共享/私人转换进行中——两个转换函数都没
    // 有重入守卫，按钮也不 disabled；确认第一路后、第一路搬完
    // 前再点一次并再确认，第二路在 preflight（源已搬走/目标已
    // 在）抛错、弹一条假报错（转换其实成功了）。两位共用（同一
    // 时刻只显示其中一个按钮），进函数先判位、置位，结束清位。
    @State private var czfConvertingShared = false
    // 3.8.647（B3）：已为偏好设置持有外置容器访问权的容器 URL
    //（键见 czfPreferenceAccessKey）。原来键是裸 folderName，
    // 两个 App 各导一个同名外置夹（如都叫 MyData）时第二家因
    // contains 为真跳过 startAccessing，却在无 scope 的 URL 上
    // 建目录而失败；同名还分私人/共享两棵树，(isShared,
    // folderName) 仍撞（两家都私人树同名外置夹）。containerURL
    //（外置夹是解析出的真实路径）天然区分。持有只在偏好页访问
    // 期间：AppPreferenceView 离开时放（见 LCAppPreferenceView，
    // 子页在访时有可见计数挡着不放）；L573-7 的“进程内保持”
    // 是旧形——每开一次偏好页就永久多一份访问权。
    private static var czfHeldPreferenceAccess: Set<String> = []
    // 3.8.647（B3）：当前正显示的偏好页（根页与子页）按容器 URL
    // 计的可见数——进子页时父页消失也会调释放，这里的计数挡住
    // 那次释放（子页还在读写同一容器的偏好，L573-7：偏好读写
    // 贯穿整页访问）；计数归零才是偏好访问真正结束。
    private static var czfVisiblePreferencePageCounts: [String: Int] = [:]

    // 3.8.647（B3）：偏好访问的键——containerURL 标准化后的路径。
    static func czfPreferenceAccessKey(for containerURL: URL) -> String {
        containerURL.standardizedFileURL.path
    }

    // 3.8.647（B3）：为偏好访问拿一次 scope——已持有是空操作
    //（Set 语义：同一容器反复进页不重复起）；拿不到（本地容器
    // 或死书签）不记，释放时就是空操作。
    static func czfAcquirePreferenceAccess(for containerURL: URL) {
        let key = czfPreferenceAccessKey(for: containerURL)
        guard !czfHeldPreferenceAccess.contains(key) else { return }
        if containerURL.startAccessingSecurityScopedResource() {
            czfHeldPreferenceAccess.insert(key)
        }
    }

    // 3.8.647（B3）：偏好页离开时放一次 scope——有偏好页还在
    // 显示该容器（进子页）时不放；计数归零才算访问真正结束。
    static func czfReleasePreferenceAccess(for containerURL: URL) {
        let key = czfPreferenceAccessKey(for: containerURL)
        guard czfVisiblePreferencePageCounts[key] == nil else { return }
        guard czfHeldPreferenceAccess.remove(key) != nil else { return }
        containerURL.stopAccessingSecurityScopedResource()
    }

    // 3.8.647（B3）：偏好页出现/消失时登记/注销可见计数（与
    // czfReleasePreferenceAccess 配对，同一容器多页叠加时计数叠加）。
    static func czfPreferencePageAppeared(for containerURL: URL) {
        let key = czfPreferenceAccessKey(for: containerURL)
        czfVisiblePreferencePageCounts[key, default: 0] += 1
    }

    static func czfPreferencePageDisappeared(for containerURL: URL) {
        let key = czfPreferenceAccessKey(for: containerURL)
        if let count = czfVisiblePreferencePageCounts[key], count > 1 {
            czfVisiblePreferencePageCounts[key] = count - 1
        } else {
            czfVisiblePreferencePageCounts.removeValue(forKey: key)
        }
    }
    // #13：隐藏确认框；#18：语言列表加载失败态
    @State private var hideConfirmShow = false
    @State private var languageLoadFailed = false
    // 修复区默认折叠（平时不常用，页面先短一截）
    @State private var fixesExpanded = false
    @State private var selectUnusedContainerSheetShow = false
    // 3.8.637（A2）：本 App 总占用（包 + 容器），nil = 还在算；
    // 只读显示，算在后台（LCStorageManagementModel.czfTotalSize）。
    @State private var czfTotalSize: Int64?
    // 3.8.653（F3）：签名到期信息——后台读盘后填；读不到 mobileprovision
    // 的 App 为 nil，该行直接不渲染（列表徽章“读不到不列入”同口径）。
    @State private var czfExpiry: CZFSignatureExpiry?
    // 3.8.647（F1）：各容器占用大小（键见 czfContainerSizeKey），
    // 后台算、回主线程写（总占用行同款 .task 模式）；缺失 = 还在算。
    @State private var czfContainerSizes: [String: Int64] = [:]
    @State private var schedMinEnabled = false
    @State private var schedMinTime = Date()
    // 第五十五版：自定义图标选图 sheet 与刷新计数（设/清后 +1，
    // 预览行靠 .id 重建重读图标）。
    @State private var czfCustomIconPickerShow = false
    @State private var czfCustomIconTick = 0
    /// 单 App VPN 指定节点改动后自增，逼设置页重读一遍节点行。
    @State private var vpnNodeTick = 0

    /// 每 App 保活开关：白名单文件不存在 = 全保，开关显示开；
    /// 文件存在 = 只有名单里的 App 保活。改完需重开该 App 生效
    /// （白名单在游客启动时构造器里读一次）。
    @State private var keepAliveOn = true
    
    @EnvironmentObject private var sharedModel : SharedModel
    
    // 3.8.734（F-1）：备份状态——列表页 backupStatusByID 表里的那行
    //（“已备份 · 日期”/“无备份”），由调用方传入；nil = 调用方没传，不渲染本行。
    private let czfBackupStatus: String?

    init(model: LCAppModel, backupStatus: String? = nil) {
        self.appInfo = model.appInfo
        self._model = ObservedObject(wrappedValue: model)
        self.czfBackupStatus = backupStatus
    }

    // 定时最小化打开：开关与时间按实例稳定键（`relativeBundlePath`，
    // 3.8.639 B2）存 UserDefaults，换队重签不丢；由 MultitaskDockManager
    // 的轮询到点执行（键名前缀 CZFSchedMin）。
    private var schedMinBundleId: String {
        czfStableSettingsKey(for: appInfo)
    }

    private func loadSchedMinSettings() {
        let defaults = UserDefaults.standard
        // 3.8.639（B2）：`czfSchedMinKey` 返稳定键并顺带把旧 bid 键的
        // 值搬过去（Enabled/Minutes/LastDate 三枚；重签后旧 bid 已
        // 不可知，丢了的追不回来）。
        let bid = czfSchedMinKey(for: appInfo)
        schedMinEnabled = defaults.bool(forKey: "CZFSchedMinEnabled-\(bid)")
        let minutes: Int
        if defaults.object(forKey: "CZFSchedMinMinutes-\(bid)") == nil {
            minutes = 8 * 60
        } else {
            minutes = defaults.integer(forKey: "CZFSchedMinMinutes-\(bid)")
        }
        var comps = DateComponents()
        comps.hour = minutes / 60
        comps.minute = minutes % 60
        schedMinTime = Calendar.current.date(from: comps) ?? Date()
    }

    /// 保活总开关（没存过 = 默认开，跟启动同步同一读法）
    private var globalKeepAliveOn: Bool {
        UserDefaults.standard.object(forKey: "LCKeepAliveEnabled") as? Bool ?? true
    }

    // 每 App 保活：白名单文件 CZFKeepAliveApps.txt 跟 dylib 同目录，
    // dylib 拷在两个全局夹，写两份保持一致（构造器用 dladdr 读自己那份）。
    private func keepAliveListURLs() -> [URL] {
        [LCPath.tweakPath, LCPath.lcGroupTweakPath].map { $0.appendingPathComponent("CZFKeepAliveApps.txt") }
    }

    /// 白名单：nil = 两夹文件都不存在（全保）；否则为名单内容
    private func readKeepAliveList() -> [String]? {
        for url in keepAliveListURLs() {
            if let content = try? String(contentsOf: url, encoding: .utf8) {
                return content.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
        }
        return nil
    }

    private func writeKeepAliveList(_ list: [String]) throws {
        let content = list.isEmpty ? "" : list.joined(separator: "\n") + "\n"
        let fm = FileManager()
        for url in keepAliveListURLs() {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func loadKeepAliveSetting() {
        // 3.8.639（B2）：白名单条目改按实例稳定键（`relativeBundlePath`，
        // 换队重签不改）；读时旧 bid 条目也认（未迁移的旧名单不断保），
        // 认到旧条目就顺带迁成稳定键写回去。
        let key = czfStableSettingsKey(for: appInfo)
        let oldBid = appInfo.bundleIdentifier() ?? ""
        if let list = readKeepAliveList() {
            keepAliveOn = list.contains(key) || (!oldBid.isEmpty && oldBid != key && list.contains(oldBid))
            if !key.isEmpty, !list.contains(key), !oldBid.isEmpty, oldBid != key, list.contains(oldBid) {
                try? writeKeepAliveList(list.map { $0 == oldBid ? key : $0 })
            }
        } else {
            keepAliveOn = true
        }
    }

    private func setKeepAlive(_ on: Bool) {
        let key = czfStableSettingsKey(for: appInfo)
        guard !key.isEmpty else { return }
        let oldBid = appInfo.bundleIdentifier() ?? ""
        do {
            if on {
                if var list = readKeepAliveList() {
                    if !list.contains(key) {
                        if !oldBid.isEmpty, oldBid != key {
                            list.removeAll { $0 == oldBid }
                        }
                        list.append(key)
                        try writeKeepAliveList(list)
                    }
                }
                // 文件不存在 = 本来就全保，不用写
            } else {
                if var list = readKeepAliveList() {
                    list.removeAll { $0 == key || (!oldBid.isEmpty && oldBid != key && $0 == oldBid) }
                    try writeKeepAliveList(list)
                } else {
                    // 首次关：用全部 App 名单种子，只去掉这个 App。
                    // 只装 1 个 App 时 all 为空也照写：空文件就是合法的
                    // “无人保活”态（readKeepAliveList 返 []），原来 guard
                    // 拒掉空名单，开关关不掉。
                    let all = (sharedModel.apps + sharedModel.hiddenApps).map { czfStableSettingsKey(for: $0.appInfo) }.filter { !$0.isEmpty && $0 != key }
                    try writeKeepAliveList(all)
                }
            }
            keepAliveOn = on
            // 宿主保活按白名单（CZF）：白名单文件一改，宿主侧立即重算，
            // 在跑游客全都不在名单里时宿主音频立刻停，不用等下次切后台。
            // 游客侧自己的保活仍需重开该 App 才生效（构造器里只读一次，
            // 见本文件顶部注释），宿主侧立即生效不等于游客侧也立即停。
            CZFHostKeepAlive.shared.refresh()
        } catch {
            errorShow = true
            errorInfo = error.localizedDescription
        }
    }

    /// 单 App VPN 的节点行：跟随全局或给这个 App 单独指定一个
    /// 节点（延迟敏感的 App 指到最快的那个）。核心只有一个，
    /// 打开这个 App 时若核心正跑在别的节点上会按它的节点重启。
    private var vpnNodeRow: some View {
        let links = CZFVPNManager.shared.nodeLinks
        let current = CZFVPNManager.nodeOverride(for: model.appInfo)
        let _ = vpnNodeTick
        return Menu {
            Button {
                CZFVPNManager.setNodeOverride(nil, for: model.appInfo)
                vpnNodeTick += 1
            } label: {
                if current == nil {
                    Label("跟随全局", systemImage: "checkmark")
                } else {
                    Text("跟随全局")
                }
            }
            ForEach(links, id: \.self) { link in
                Button {
                    CZFVPNManager.setNodeOverride(link, for: model.appInfo)
                    vpnNodeTick += 1
                } label: {
                    let d = CZFVPNManager.nodeDisplay(for: link)
                    if current == link {
                        Label(d.detail.isEmpty ? d.name : "\(d.name)（\(d.detail)）", systemImage: "checkmark")
                    } else {
                        Text(d.detail.isEmpty ? d.name : "\(d.name)（\(d.detail)）")
                    }
                }
            }
        } label: {
            HStack {
                LCSettingsIcon(systemName: "server.rack", color: LCThemeColor.accent)
                Text("使用节点")
                Spacer()
                Text(current.map { CZFVPNManager.nodeDisplay(for: $0).name } ?? "跟随全局")
                    .foregroundStyle(.gray)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.gray)
            }
        }
    }

    private func saveSchedMinSettings() {
        let bid = schedMinBundleId
        guard !bid.isEmpty else { return }
        let defaults = UserDefaults.standard
        defaults.set(schedMinEnabled, forKey: "CZFSchedMinEnabled-\(bid)")
        let cal = Calendar.current
        let minutes = cal.component(.hour, from: schedMinTime) * 60 + cal.component(.minute, from: schedMinTime)
        defaults.set(minutes, forKey: "CZFSchedMinMinutes-\(bid)")
        // 改设置后清掉今日已开标记，让新时间今天就能生效
        defaults.removeObject(forKey: "CZFSchedMinLastDate-\(bid)")
        // 定时器只在有定时任务时跑：开定时后把它踢起来，
        // 否则之前停掉的表不会自己恢复；关定时不踢，下一轮
        // 检查发现无定时会自己停表。MultitaskDockManager
        // 带 @available(iOS 16.0, *)，必须包 #available，
        // 否则整批编译报 'only available in iOS 16.0 or newer'
        //（98bd25e 构建 #230 唯一红字，照抄 LCAppModel /
        // CZFHostKeepAlive 的包法）；iOS 16 以下多任务本就
        // 不存在，跳过是正确行为。
        if schedMinEnabled, #available(iOS 16.0, *) {
            MultitaskDockManager.shared.czfKickSchedMinTimer()
        }
    }
    
    var body: some View {
        Form {
            czfAppSettingsInfo
            czfAppSettingsCustomIcon
            czfAppSettingsJIT
            czfAppSettingsMultitaskLang
            czfAppSettingsVPN
            czfAppSettingsFixes
            czfAppSettingsHide
            czfAppSettingsActions
        }
        .navigationTitle(appInfo.displayName())
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadSchedMinSettings(); loadKeepAliveSetting(); vpnNodeTick += 1 }
        // #17：从后台切回前台时重读一次（别处改了同一批键后本页不再显示旧值）
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            loadSchedMinSettings()
            loadKeepAliveSetting()
        }
        // 3.8.589（L121）：同一视图挂多个 .alert/.confirmationDialog 只有最后一个生效——
        // SwiftUI 同一分支只认最外层一个弹窗（sarunw 实证，L120 同款）。
        // 各挪一个 background 叶子、各占一条分支，宿主链上不再留弹窗类修饰符；触发点与按钮一字不动。
        .background(
            EmptyView()
                .alert("lc.common.error".loc, isPresented: $errorShow) {
                    Button("lc.common.ok".loc, action: {
                    })
                } message: {
                    Text(errorInfo)
                }
        )
        // #13：隐藏确认框
        // 3.8.589（L121）：同款——也挪 background 叶子。
        .background(
            EmptyView()
                .alert("lc.appSettings.hideApp".loc, isPresented: $hideConfirmShow) {
                    Button("lc.appSettings.hideApp".loc) {
                        Task { await toggleHidden() }
                    }
                    Button("lc.common.cancel".loc, role: .cancel) {
                    }
                } message: {
                    Text("隐藏后将返回 App 列表。")
                }
        )
        
        .textFieldAlert(
            isPresented: $renameFolderInput.show,
            title: "lc.common.enterNewFolderName".loc,
            text: $renameFolderInput.initVal,
            placeholder: "",
            action: { newText in
                renameFolderInput.close(result: newText!)
            },
            actionCancel: {_ in
                renameFolderInput.close(result: "")
            }
        )
        // 3.8.589（L121）：同款——也挪 background 叶子。
        .background(
            EmptyView()
                .alert("lc.appSettings.toSharedApp".loc, isPresented: $moveToAppGroupAlert.show) {
                    Button {
                        self.moveToAppGroupAlert.close(result: true)
                    } label: {
                        Text("lc.common.move".loc)
                    }
                    Button("lc.common.cancel".loc, role: .cancel) {
                        self.moveToAppGroupAlert.close(result: false)
                    }
                } message: {
                    Text("lc.appSettings.toSharedAppDesc".loc)
                }
        )
        // 3.8.589（L121）：同款——也挪 background 叶子。
        .background(
            EmptyView()
                .alert("lc.appSettings.toPrivateApp".loc, isPresented: $moveToPrivateDocAlert.show) {
                    Button {
                        self.moveToPrivateDocAlert.close(result: true)
                    } label: {
                        Text("lc.common.move".loc)
                    }
                    Button("lc.common.cancel".loc, role: .cancel) {
                        self.moveToPrivateDocAlert.close(result: false)
                    }
                } message: {
                    Text("lc.appSettings.toPrivateAppDesc".loc)
                }
        )
        // 3.8.589（L121）：同款——也挪 background 叶子。
        .background(
            EmptyView()
                .alert("lc.appSettings.forceSign".loc, isPresented: $signUnsignedAlert.show) {
                    Button {
                        self.signUnsignedAlert.close(result: true)
                    } label: {
                        Text("lc.common.ok".loc)
                    }
                    Button("lc.common.cancel".loc, role: .cancel) {
                        self.signUnsignedAlert.close(result: false)
                    }
                } message: {
                    Text("lc.appSettings.signUnsignedDesc".loc)
                }
        )
        // 3.8.589（L121）：同款——也挪 background 叶子。
        .background(
            EmptyView()
                .alert("lc.appSettings.addExternalNonLocalContainer".loc, isPresented: $addExternalNonLocalContainerWarningAlert.show) {
                    Button {
                        self.addExternalNonLocalContainerWarningAlert.close(result: true)
                    } label: {
                        Text("lc.common.continue".loc)
                    }
                    Button("lc.common.cancel".loc, role: .cancel) {
                        self.addExternalNonLocalContainerWarningAlert.close(result: false)
                    }
                } message: {
                    Text("lc.appSettings.addExternalNonLocalContainerWarningAlert".loc)
                }
        )
        .sheet(isPresented: $selectUnusedContainerSheetShow) {
            LCSelectContainerView(isPresent: $selectUnusedContainerSheetShow, delegate: self)
        }
        .fileImporter(isPresented: $choosingStorage, allowedContentTypes: [.folder]) { result in
            Task { await importDataStorage(result: result) }
        }
    }

    // 第五十五版：自定义图标——从相册选图覆盖这个 App 的显示
    // 图标（多开分清分身用）。存储与出图口径在 LCAppInfo
    //（czfCustomIcon 系列，各列表面/坞/小组件都先查它）；
    // 这里只管选图、恢复默认与本页预览。设/清后同步清坞的
    // 图标缓存并刷一次小组件快照，列表回页时走快路径自会
    // 读到新图。文案硬编码中文，沿用本页“显示名/版本”先例。
    @ViewBuilder private var czfAppSettingsCustomIcon: some View {
        Section {
            HStack(spacing: 12) {
                if let czfPreview = appInfo.czfCustomIcon() ?? appInfo.iconIsDarkIcon(false) {
                    Image(uiImage: czfPreview)
                        .resizable()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(appInfo.czfHasCustomIcon() ? "正在用自定义图标" : "正在用 App 原图标")
                    Text("换一张自己的图，多开时一眼分清")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .id(czfCustomIconTick)
            Button {
                czfCustomIconPickerShow = true
            } label: {
                HStack {
                    LCSettingsIcon(systemName: "photo", color: LCThemeColor.accent)
                    Text("从相册选一张")
                        .foregroundColor(.primary)
                }
            }
            if appInfo.czfHasCustomIcon() {
                Button(role: .destructive) {
                    appInfo.czfRemoveCustomIcon()
                    czfRefreshAfterCustomIconChange()
                } label: {
                    Text("恢复默认图标")
                }
            }
        } header: {
            Text("自定义图标")
        } footer: {
            Text("只换 LiveContainer 里显示的图标，不改 App 本体。")
        }
        .sheet(isPresented: $czfCustomIconPickerShow) {
            CZFAppBackgroundPicker { image in
                if appInfo.czfSetCustomIcon(with: image) {
                    czfRefreshAfterCustomIconChange()
                }
            }
        }
    }

    // 第五十五版：自定义图标设/清后的全场失效——坞的
    // IconCacheManager 是独立内存缓存（键不带图标版本），
    // 整个清掉让它下次按新图重解；小组件快照立即重同步
    // 一次，不等下次进列表页。列表/网格/横幅走 LCAppInfo
    // 缓存链，czfSet/Remove 内部已逐出，无需在此处理。
    private func czfRefreshAfterCustomIconChange() {
        IconCacheManager.shared.clearCache()
        CZFWidgetSnapshot.sync(apps: sharedModel.apps + sharedModel.hiddenApps)
        czfCustomIconTick += 1
    }

    // O-14：由 LCAppSettingsView.body 拆出，只拆表达式不改逻辑、不改显示顺序。
    @ViewBuilder private var czfAppSettingsInfo: some View {
            Section {
                HStack {
                    Text("lc.appSettings.bundleId".loc)
                    Spacer()
                    Text(appInfo.bundleIdentifier() ?? "")
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                HStack {
                    Text("相对路径")
                    Spacer()
                    Text(appInfo.relativeBundlePath ?? "")
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                HStack {
                    Text("lc.appSettings.remark".loc)
                    Spacer()
                    TextField("lc.appSettings.remarkPlaceholder".loc, text: $model.uiRemark)
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.trailing)
                }
                // 多开分清用：已装的同款 App 在这里也能改名，
                // 列表和之后备份的文件夹名跟着变，清空回到原名。
                HStack {
                    Text("显示名")
                    Spacer()
                    TextField("留空用原名", text: $model.uiCustomDisplayName)
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.trailing)
                }
                // 3.8.641（F3）：版本 / 构建号只读行——信息区已有 Bundle ID /
                // 相对路径 / 备注 / 显示名，唯独无版本行；version() 缺省回
                // "Unknown"、buildVersion() 缺省回 "0"，不会出现 nil。
                // 标签硬编码“版本”，沿用同区“相对路径/显示名”先例。
                HStack {
                    Text("版本")
                    Spacer()
                    Text("\(appInfo.version() ?? "?") (\(appInfo.buildVersion() ?? "0"))")
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                // 第二十五版：最低系统只读行——LCAppInfo 已解析的
                // Info.plist 现成持有 MinimumOSVersion（与装前预览
                // 同键同源），新增只读访问器直接取用；字段缺失
                // 整行不显。高于本机系统时橙字加注，与装前预览
                // 警告同义；比较复用 czfIsVersion 纯函数，纯呈现
                // 追加，不动任何判定与流程。
                if let minOS = appInfo.minimumOSVersion() {
                    let czfTooHigh = czfIsVersion(minOS, newerThan: UIDevice.current.systemVersion)
                    HStack {
                        Text("最低系统")
                        Spacer()
                        Text(czfTooHigh ? "iOS \(minOS)（高于本机系统，可能打不开）" : "iOS \(minOS)")
                            .foregroundColor(czfTooHigh ? .orange : .gray)
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                }
                if !model.uiIsShared {
                    Menu {
                        Button {
                            model.uiTweakFolder = nil
                        } label: {
                            Text(model.uiTweakFolders.isEmpty ? "✓ \("lc.common.none".loc)" : "lc.common.none".loc)
                        }
                        ForEach(sharedModel.tweakFolderNames, id:\.self) { folderName in
                            Button {
                                model.toggleTweakFolder(folderName)
                            } label: {
                                Text(model.uiTweakFolders.contains(folderName) ? "✓ \(folderName)" : folderName)
                            }
                        }
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "folder.fill", color: LCThemeColor.accent)
                            Text("lc.appSettings.tweakFolder".loc)
                                .foregroundColor(.primary)
                            Spacer()
                            Text(model.uiTweakFolders.isEmpty ? "lc.common.none".loc : (model.uiTweakFolders.count == 1 ? model.uiTweakFolders[0] : "\(model.uiTweakFolders.count) 个"))
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    
                    
                } else {
                    HStack {
                        Text("lc.appSettings.tweakFolder".loc)
                            .foregroundColor(.primary)
                        Spacer()
                        Text(model.uiTweakFolders.isEmpty ? "lc.common.none".loc : model.uiTweakFolders.joined(separator: "、"))
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.trailing)
                    }
                }
                
                if !model.uiIsShared {
                    if LCUtils.isAppGroupAltStoreLike() || LCUtils.store() == .ADP {
                        Button {
                            Task { await moveToAppGroup()}
                        } label: {
                            HStack {
                                LCSettingsIcon(systemName: "person.2.fill", color: LCThemeColor.accent)
                                Text("lc.appSettings.toSharedApp".loc)
                            }
                        }
                        // 3.8.900（L567-6）：转换进行中禁用（函数入口
                        // 另有判位兜底，按钮灰掉是第一道防线）。
                        .disabled(czfConvertingShared)
                    }
                } else if sharedModel.multiLCStatus != 2 {
                    Button {
                        Task { await movePrivateDoc() }
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "person.fill", color: .gray)
                            Text("lc.appSettings.toPrivateApp".loc)
                        }
                    }
                    // 3.8.900（L567-6）：同上。
                    .disabled(czfConvertingShared)
                }
            } header: {
                Text("lc.common.data".loc)
            }
            
            Section {
                List{
                    if model.uiContainers.isEmpty {
                        Text("暂无数据文件夹，可新建一个。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.uiContainers.indices, id:\.self) { i in
                        NavigationLink {
                            LCContainerView(container: model.uiContainers[i], uiDefaultDataFolder: $model.uiDefaultDataFolder, delegate: self, owningApp: model)
                        } label: {
                            HStack {
                                Text(model.uiContainers[i].name)
                                Spacer()
                                // 3.8.647（F1）：容器占用大小——哪个分身最占地方在
                                // 这里一眼看到，不用再去存储页；算好前显示“计算中…”。
                                if let containerSize = czfContainerSizes[czfContainerSizeKey(for: model.uiContainers[i])] {
                                    Text(ByteCountFormatter.string(fromByteCount: containerSize, countStyle: .file))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("lc.storage.calculating".loc)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                if model.uiContainers[i].folderName == model.uiDefaultDataFolder {
                                    Text("默认")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                if model.uiSelectedContainer?.folderName == model.uiContainers[i].folderName {
                                    Text("当前")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .task {
                            // 3.8.647（F1）：后台算、回主线程写（总占用行
                            // 同款 .task 模式，LCDataManagementView.folderSize
                            // 是同步枚举、必须放 Task.detached 里）；只算
                            // 未缓存的，行重现时不重复枚举。
                            guard model.uiContainers.indices.contains(i) else { return }
                            let container = model.uiContainers[i]
                            let key = czfContainerSizeKey(for: container)
                            guard czfContainerSizes[key] == nil else { return }
                            let containerURL = container.containerURL
                            let size = await Task.detached(priority: .utility) { LCDataManagementView.folderSize(containerURL) }.value
                            await MainActor.run { czfContainerSizes[key] = size }
                        }
                    }
                }
                // 第三批低 #46：满 128 个时按钮不再凭空消失，保留
                // 并置灰，注明上限（实际很难触达，仅作边界记录）。
                let containerLimitReached = model.uiContainers.count >= SharedModel.keychainAccessGroupCount
                Button {
                    Task{ await createFolder() }
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "folder.badge.plus", color: LCThemeColor.accent)
                        Text("lc.appSettings.newDataFolder".loc)
                    }
                }
                .disabled(containerLimitReached)
                Button {
                    choosingStorage = true
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "externaldrive.fill", color: .gray)
                        Text("lc.appSettings.selectExternalStorage".loc)
                    }
                }
                .disabled(containerLimitReached)
                // 3.8.637（B2）：入口对共享 App 也开放——原来只在
                // !uiIsShared 时显示，共享 App 全程没有“添加已有容器”，
                // 共享树的旧数据夹接不回去。
                Button {
                    selectUnusedContainerSheetShow = true
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "archivebox.fill", color: .gray)
                        Text("lc.container.selectUnused".loc)
                    }
                }
                .disabled(containerLimitReached)
                if containerLimitReached {
                    Text("数据文件夹已达上限（\(SharedModel.keychainAccessGroupCount) 个）。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                
            } header: {
                Text("lc.common.container".loc)
            }
    }

    // O-14：由 LCAppSettingsView.body 拆出，只拆表达式不改逻辑、不改显示顺序。
    @ViewBuilder private var czfAppSettingsJIT: some View {
            Section {
                Toggle(isOn: $model.uiHelperProcessesSupport) {
                    Text("lc.appSettings.helperProcessesSupport".loc)
                }
                .disabled(model.uiIs32bit)
                Toggle(isOn: $model.uiIsJITNeeded) {
                    HStack {
                        LCSettingsIcon(systemName: "bolt.fill", color: .orange)
                        Text("lc.appSettings.launchWithJit".loc)
                    }
                }
                .disabled(model.uiIs32bit)
                // 第三批低 #42：32 位 App 时上面两开关置灰，加一句原因。
                if model.uiIs32bit {
                    Text("32 位 App 不支持辅助进程与 JIT 启动。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if #available(iOS 26.0, *), model.uiIsJITNeeded, !model.uiIs32bit {
                    HStack {
                        Text("lc.appSettings.jit26.script".loc)
                        Spacer()
                        if let base64String = model.jitLaunchScriptJs, !base64String.isEmpty {
                            // Show a generic name since we're not storing the filename
                            Text("lc.appSettings.jit26.scriptLoaded".loc)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundColor(.primary)

                            Button(action: {
                                model.jitLaunchScriptJs = nil
                            }) {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.gray)
                            }
                            .buttonStyle(BorderlessButtonStyle())
                        } else {
                            Text("未选择文件")
                                .foregroundColor(.gray)
                        }
                        Button(action: {
                            // This will trigger the file picker
                            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.javaScript], asCopy: true)
                            picker.allowsMultipleSelection = false
                            documentPickerCoordinator.onDocumentPicked = { url in
                                do {
                                    let data = try Data(contentsOf: url)
                                    // Store the Base64-encoded string of the file content
                                    model.jitLaunchScriptJs = data.base64EncodedString()
                                } catch {
                                    errorInfo = "读取文件失败：\(error.localizedDescription)"
                                    errorShow = true
                                }
                            }
                            picker.delegate = documentPickerCoordinator

                            if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                               let rootViewController = windowScene.windows.first?.rootViewController {
                                rootViewController.present(picker, animated: true)
                            }
                        }) {
                            Text("lc.common.select".loc)
                        }
                    }
                }
                if model.uiIs32bit {
                    Picker(selection: $model.uiSelected32BitEmulator) {
                        Text("lc.common.default".loc).tag("")
                        ForEach(sharedModel.arm32EmuApps, id: \.self) { app in
                            Text(app.appInfo.displayName()).tag(app.appInfo.relativeBundlePath ?? "")
                        }
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "cpu.fill", color: .gray)
                            Text("lc.appSettings.selected32BitEmulator".loc)
                        }
                    }
                    // #16：单 App 优先于全局（LCBootstrap.m:636 先读单 App 的值）
                    Text("单 App 设置优先于全局设置")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                    if #available(iOS 26.0, *), model.uiIsJITNeeded, !model.uiIs32bit {
                        Text("lc.appSettings.launchWithJitDesc".loc + "\n" + "lc.appSettings.jit26.scriptDesc".loc)

                    } else {
                        Text("lc.appSettings.launchWithJitDesc".loc)
                    }
            }

            Section {
                Toggle(isOn: $model.uiIsLocked) {
                    HStack {
                        LCSettingsIcon(systemName: "lock.fill", color: .red)
                        Text("lc.appSettings.lockApp".loc)
                    }
                }
                .onChange(of: model.uiIsLocked, perform: { newValue in
                    Task { await model.setLocked(newLockState: newValue) }
                })

                if model.uiIsLocked {
                    // #13：拨开先弹确认（说明隐藏后返回列表），确认才
                    // 调 toggleHidden（它会关页面）；取消则什么都不做。
                    // 直接绑 $model.uiIsHidden + onChange 会在拨开瞬间
                    // 就关页面，看起来像闪退，所以用自定义 Binding 拦截。
                    Toggle(isOn: Binding(
                        get: { model.uiIsHidden },
                        set: { newValue in
                            if newValue {
                                hideConfirmShow = true
                            } else {
                                Task { await toggleHidden() }
                            }
                        }
                    )) {
                        HStack {
                            LCSettingsIcon(systemName: "eye.slash.fill", color: .gray)
                            Text("lc.appSettings.hideApp".loc)
                        }
                    }
                    .transition(.opacity.combined(with: .slide))
                }
            } footer: {
                if model.uiIsLocked {
                    Text("lc.appSettings.hideAppDesc".loc)
                        .transition(.opacity.combined(with: .slide))
                }
            }
    }

    // O-14：由 LCAppSettingsView.body 拆出，只拆表达式不改逻辑、不改显示顺序。
    @ViewBuilder private var czfAppSettingsMultitaskLang: some View {
            if #available(iOS 16.0, *) {
                Section {
                    Picker(selection: $model.uiIsMultitaskModeSpecificed) {
                        Text("lc.common.default".loc).tag(MultitaskSpecified.default)
                        Text("lc.common.no".loc).tag(MultitaskSpecified.no)
                        Text("lc.common.yes".loc).tag(MultitaskSpecified.yes)
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "rectangle.stack", color: .purple)
                            Text("lc.appBanner.multitask".loc)
                        }
                    }
                }
            } else {
                // 第二十九版（兼容性）：低系统上这一段原来整段
                // 消失，用户以为多任务设置丢了；同位置改显说明
                // 行（与第二十八版同款式：图标 + 标题 + 行下小
                // 字，图标转灰），系统版本取本机真实值动态拼、
                // 不写死。只加呈现，16.0 门控与功能判定一字不动。
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            LCSettingsIcon(systemName: "rectangle.stack", color: .gray)
                            Text("lc.appBanner.multitask".loc)
                        }
                        Text("多任务需要 iOS 16 及以上系统，当前系统为 iOS \(UIDevice.current.systemVersion)，本机暂不可用")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            
            Section {
                NavigationLink {
                    if let supportedLanguage = model.supportedLanguages {
                        Form {
                            Picker(selection: $model.uiSelectedLanguage) {
                                Text("lc.common.auto".loc).tag("")
                                
                                ForEach(supportedLanguage, id:\.self) { language in
                                    if language != "Base" {
                                        VStack(alignment: .leading) {
                                            Text(Locale(identifier: language).localizedString(forIdentifier: language) ?? language)
                                            Text("\(Locale.current.localizedString(forIdentifier: language) ?? "") - \(language)")
                                                .font(.footnote)
                                                .foregroundStyle(.gray)
                                        }
                                        .tag(language)
                                    }

                                }
                            } label: {
                                Text("lc.common.language".loc)
                            }
                            .pickerStyle(.inline)
                        }

                    } else if languageLoadFailed {
                        // #18：加载失败不在这里只显示“加载中”，给错误加重试
                        VStack(alignment: .leading, spacing: 8) {
                            Text("语言列表加载失败")
                                .foregroundStyle(.secondary)
                            Button("重试") {
                                languageLoadFailed = false
                                Task { await loadSupportedLanguages() }
                            }
                        }
                    } else {
                        Text("lc.common.loading".loc)
                            .onAppear() {
                                Task{ await loadSupportedLanguages() }
                            }
                    }
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "globe", color: LCThemeColor.accent)
                        Text("lc.common.language".loc)
                        Spacer()
                        if model.uiSelectedLanguage == "" {
                            Text("lc.common.auto".loc)
                                .foregroundStyle(.gray)
                        } else {
                            Text(Locale.current.localizedString(forIdentifier: model.uiSelectedLanguage) ?? model.uiSelectedLanguage)
                                .foregroundStyle(.gray)
                        }
                    }
                    
                }
            }
    }

    // O-14：由 LCAppSettingsView.body 拆出，只拆表达式不改逻辑、不改显示顺序。
    @ViewBuilder private var czfAppSettingsVPN: some View {
            Section {
                Toggle(isOn: Binding(
                    get: { CZFVPNManager.isEnabled(for: model.appInfo) },
                    set: { CZFVPNManager.setEnabled($0, for: model.appInfo) }
                )) {
                    HStack {
                        LCSettingsIcon(systemName: "shield.fill", color: .green)
                        Text("VPN 打开（内置节点）")
                    }
                }
                if CZFVPNManager.isEnabled(for: model.appInfo) {
                    vpnNodeRow
                    // 功能③第三阶段：这个 App 的分流规则（跟随
                    // 全局或用自己的一套）。状态文案靠 vpnNodeTick
                    // 在回到本页时重读（onAppear 里自增，与节点行
                    // 同一个刷新口径）。
                    NavigationLink {
                        CZFVPNAppRouteRulesView(appInfo: model.appInfo)
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "arrow.triangle.branch", color: LCThemeColor.accent)
                            Text("分流规则")
                            Spacer()
                            Text(CZFVPNManager.routeRulesUseOwn(for: model.appInfo) ? "用自己的一套" : "跟随全局")
                                .foregroundStyle(.gray)
                        }
                    }
                }
                if let stats = CZFVPNManager.proxyStatsText(for: model.appInfo) {
                    Text(stats)
                        .font(.caption)
                        .foregroundStyle(.gray)
                    if CZFVPNManager.proxySelfTestFailed(for: model.appInfo) {
                        Text("自检 0：代理钩子没装上，流量没走节点，重开 App 再看。")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            } header: {
                Text("单App VPN")
            } footer: {
                Text("开启后这个 App 的流量走内置节点出网（节点链接在「模块 → VPN」里填）。没有专属模块目录时会自动建一个名为 CZFVPN 的目录。改完需重开该 App 生效。")
            }

            Section {
                Toggle(isOn: Binding(
                    get: { keepAliveOn },
                    set: { setKeepAlive($0) }
                )) {
                    HStack {
                        LCSettingsIcon(systemName: "heart.fill", color: .red)
                        Text("保活（仅这个 App）")
                    }
                }
                .disabled(!globalKeepAliveOn)
            } header: {
                Text("后台保活")
            } footer: {
                Text("需先在设置里打开保活总开关，否则这里不可选。开着时这个 App 切后台进音频保活档位；关掉后它不再保活，且名单一旦建立、没勾的 App 也不保活。改完需重开该 App 生效。")
            }

            Section {
                Toggle(isOn: $schedMinEnabled) {
                    HStack {
                        LCSettingsIcon(systemName: "clock.fill", color: .orange)
                        Text("定时最小化打开")
                    }
                }
                .onChange(of: schedMinEnabled) { _ in
                    saveSchedMinSettings()
                }
                if schedMinEnabled {
                    DatePicker(selection: $schedMinTime, displayedComponents: .hourAndMinute) {
                        HStack {
                            LCSettingsIcon(systemName: "alarm.fill", color: .orange)
                            Text("打开时间")
                        }
                    }
                        .onChange(of: schedMinTime) { _ in
                            saveSchedMinSettings()
                        }
                }
            } header: {
                Text("定时打开")
            } footer: {
                Text("每天到设定时间，自动把这个 App 以最小化方式打开。需要 LiveContainer 保持运行（在前台，或开着保活挂在后台）；如果到点时 LiveContainer 被彻底关掉了，下次打开它时会补开。这个 App 需要先手动打开过一次。")
            }
    }

    // O-14：由 LCAppSettingsView.body 拆出，只拆表达式不改逻辑、不改显示顺序。
    @ViewBuilder private var czfAppSettingsFixes: some View {
            Section {
                DisclosureGroup(isExpanded: $fixesExpanded) {
                    Toggle(isOn: $model.uiFixFilePickerNew) {
                        HStack {
                            LCSettingsIcon(systemName: "folder.fill", color: LCThemeColor.accent)
                            Text("lc.appSettings.fixFilePickerNew".loc)
                        }
                    }
                    Toggle(isOn: $model.uiFixLocalNotification) {
                        HStack {
                            LCSettingsIcon(systemName: "bell.fill", color: .orange)
                            Text("lc.appSettings.fixLocalNotification".loc)
                        }
                    }
                    if #available(iOS 26.0, *) {
                        Toggle(isOn: $model.uiFixBackgroundTaskIdentifiers) {
                            Text("lc.appSettings.fixBackgroundTaskIdentifiers".loc)
                        }
                    }
                    Toggle(isOn: $model.uiUseLCBundleId) {
                        HStack {
                            LCSettingsIcon(systemName: "app.badge", color: LCThemeColor.accent)
                            Text("lc.appSettings.useLCBundleId".loc)
                        }
                    }
                    Text("lc.appSettings.useLCBundleIdDesc".loc)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "wrench.and.screwdriver.fill", color: .gray)
                        Text("lc.appSettings.fixes".loc)
                    }
                }
            }
            
            if SharedModel.isPhone {
                Section {
                    Picker(selection: $model.uiOrientationLock) {
                        Text("lc.common.disabled".loc).tag(LCOrientationLock.Disabled)
                        Text("lc.apppSettings.orientationLock.landscape".loc).tag(LCOrientationLock.Landscape)
                        Text("lc.apppSettings.orientationLock.portrait".loc).tag(LCOrientationLock.Portrait)
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "iphone", color: .gray)
                            Text("lc.apppSettings.orientationLock".loc)
                        }
                    }
                }
            }
    }

    // O-14：由 LCAppSettingsView.body 拆出，只拆表达式不改逻辑、不改显示顺序。
    @ViewBuilder private var czfAppSettingsHide: some View {
            Section {
                Toggle(isOn: $model.uiHideLiveContainer) {
                    HStack {
                        LCSettingsIcon(systemName: "eye.slash", color: .gray)
                        Text("lc.appSettings.hideLiveContainer".loc)
                    }
                }

                Toggle(isOn: $model.uiDontInjectTweakLoader) {
                    HStack {
                        LCSettingsIcon(systemName: "nosign", color: .red)
                        Text("lc.appSettings.dontInjectTweakLoader".loc)
                    }
                }.disabled(model.uiTweakLoaderInjectFailed)
                // 第三批低 #42：注入失败时该开关置灰，加一句原因。
                if model.uiTweakLoaderInjectFailed {
                    Text("注入失败，该开关已不可用。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                
                if model.uiDontInjectTweakLoader {
                    Toggle(isOn: $model.uiDontLoadTweakLoader) {
                        HStack {
                            LCSettingsIcon(systemName: "square.slash.fill", color: .gray)
                            Text("lc.appSettings.dontLoadTweakLoader".loc)
                        }
                    }
                }
                
            } footer: {
                Text("lc.appSettings.hideLiveContainerDesc".loc)
            }
            
            if #available(iOS 16.0, *) {
                Section {
                    Toggle(isOn: $model.uiClassicMode) {
                        HStack {
                            LCSettingsIcon(systemName: "rectangle.on.rectangle", color: .gray)
                            Text("lc.appSettings.classicMode".loc)
                        }
                    }
                } footer: {
                    Text("lc.appSettings.classicModeDesc".loc)
                }
            } else {
                // 第二十九版（兼容性）：兼容模式与多任务同源
                // （走同一套窗口机制、共用同一个 16.0 门槛，不
                // 是另一道独立门槛），低系统上这一段原来整段消
                // 失；同位置改显说明行，款式与文案骨架同上面多
                // 任务段，系统版本取本机真实值动态拼。只加呈
                // 现，16.0 门控与功能判定一字不动。
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            LCSettingsIcon(systemName: "rectangle.on.rectangle", color: .gray)
                            Text("lc.appSettings.classicMode".loc)
                        }
                        Text("兼容模式是多任务的一部分，同样需要 iOS 16 及以上系统，当前系统为 iOS \(UIDevice.current.systemVersion)，本机暂不可用")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            
            Section {
                Toggle(isOn: $model.uiSpoofSDKVersion) {
                    HStack {
                        LCSettingsIcon(systemName: "hammer.fill", color: .gray)
                        Text("lc.appSettings.spoofSDKVersion".loc)
                    }
                }
            } footer: {
                Text("lc.appSettings.fspoofSDKVersionDesc".loc)
            }

            
            Section {
                Toggle(isOn: $model.uiDoSymlinkInbox) {
                    HStack {
                        LCSettingsIcon(systemName: "link", color: LCThemeColor.accent)
                        Text("lc.appSettings.fixFilePicker".loc)
                    }
                }
            } footer: {
                Text("lc.appSettings.fixFilePickerDesc".loc)
            }
    }

    // O-14：由 LCAppSettingsView.body 拆出，只拆表达式不改逻辑、不改显示顺序。
    @ViewBuilder private var czfAppSettingsActions: some View {
            Section {
                Button {
                    Task { await forceResign() }
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "signature", color: LCThemeColor.accent)
                        Text("lc.appSettings.forceSign".loc)
                    }
                }
                .disabled(model.isAppRunning)
                // 第三批低 #42：App 运行时该按钮置灰，加一句原因。
                if model.isAppRunning {
                    Text("App 正在运行，退出后再强制重新签名。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("lc.appSettings.forceSignDesc".loc)
            }
            
            Section {
                HStack {
                    Text("lc.appList.sort.lastLaunched".loc)
                    Spacer()
                    Text(formatDate(date: appInfo.lastLaunched))
                        .foregroundStyle(.gray)
                }
                HStack {
                    Text("lc.appList.sort.installationDate".loc)
                    Spacer()
                    Text(formatDate(date: appInfo.installationDate))
                        .foregroundStyle(.gray)
                }
                // 3.8.637（A2）：总占用只读行——存储管理页已算好的
                // totalSize（包 + 容器）在这里也能看到；文案复用
                // 存储管理页的 lc.storage.totalStorage，0 新 key。
                HStack {
                    Text("lc.storage.totalStorage".loc)
                    Spacer()
                    if let totalSize = czfTotalSize {
                        Text(ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file))
                            .foregroundStyle(.gray)
                    } else {
                        Text("lc.storage.calculating".loc)
                            .foregroundStyle(.gray)
                    }
                }
                // 3.8.653（F3）：签名到期日只读行——标签硬编码“签名到期”，
                // 沿用同区“相对路径/显示名/版本”先例，0 新 key；日期+剩天数
                // 复用 CZFSignatureExpiry.dateText 与 label(forDaysLeft:)。
                // 读不到到期日的 App 不渲染本行。
                if let czfExpiry {
                    HStack {
                        Text("签名到期")
                        Spacer()
                        Text("\(czfExpiry.dateText)（\(czfExpiry.label)）")
                            .foregroundStyle(.gray)
                    }
                    // 3.8.660（F3）：签名团队只读行——数据源复用同一份
                    // czfExpiry，不新增读盘；TeamName 缺失时显示 10 位
                    // 队号（TeamIdentifier[0]，见 CZFSignatureExpiry），
                    // 读不到 mobileprovision 的 App 本行与到期行一起不显示。
                    if let team = czfExpiry.teamName {
                        HStack {
                            Text("签名团队")
                            Spacer()
                            Text(team)
                                .foregroundStyle(.gray)
                                .lineLimit(1)
                        }
                    }
                }
                // 3.8.734（F-1）：备份状态只读行——数据源是列表页 backupStatusByID
                // 表（“已备份 · 日期”/“无备份”，与行下小字同口径）；调用方没传
                // 时不渲染本行，不另扫盘。
                if let czfBackupStatus {
                    HStack {
                        Text("备份状态")
                        Spacer()
                        Text(czfBackupStatus)
                            .foregroundStyle(.gray)
                    }
                }
            } header: {
                Text("lc.common.statistics")
            }
            .task {
                // 算大小在后台；回主线程再写 @State（.task 闭包
                // 不保证落在主 actor，显式回主线程，见 L40 同款）。
                let size = await LCStorageManagementModel.czfTotalSize(for: model)
                await MainActor.run { czfTotalSize = size }
                // 3.8.653（F3）：到期日顺手算——公开的 loadAll 单条目，
                // 不动 private 的 cachedExpiryInfo、不动 reader 签名；
                // 快照在当前上下文取（bundlePath/displayName 纯读），
                // 读盘放 detached（loadAll 自带 mtime+size 缓存）。
                // 3.8.660（F3）：签名团队同条目一起回来（loadAll 已透传），
                // 这里不新增读盘。
                let czfExpiryEntries: [(name: String, bundlePath: String)] = {
                    guard let bundlePath = model.appInfo.bundlePath() else { return [] }
                    let name = model.appInfo.displayName() ?? model.appInfo.bundleIdentifier() ?? ""
                    return [(name: name, bundlePath: bundlePath)]
                }()
                let czfExpiryLoaded = await Task.detached(priority: .utility) {
                    CZFSignatureExpiryReader.loadAll(entries: czfExpiryEntries).first
                }.value
                await MainActor.run { czfExpiry = czfExpiryLoaded }
            }
    }

    // 3.8.647（F1）：容器行大小缓存键——(isShared, folderName)，
    // 与 LCSelectContainerView.czfContainerKey 同形；私人/共享
    // 同名夹是两个容器，只比 folderName 会串。
    private func czfContainerSizeKey(for container: LCContainer) -> String {
        "\(container.isShared ? "shared" : "private")\0\(container.folderName)"
    }

    func createFolder() async {
        let newName = NSUUID().uuidString
        guard let displayName = await renameFolderInput.open(initVal: "未命名"), displayName != "" else {
            return
        }
        let fm = FileManager()
        // 3.8.570（L326-1）：uiIsShared 是 @Published（M:478），本函数在裸 Task 上读了两次（下行定 dest、末尾定新容器 isShared），中间 :1008 的 await MainActor.run 是挂起点——搬移 Task 的尾部记账（moveToAppGroup :1242 / movePrivateDoc :1323）正好落在这里时，两读取到不同值：dest 按旧值算根目录、新容器按新值记 isShared，记录与磁盘位置错位（共享旗的夹落在私人根、或反过来）。三个 alert 是三个独立 AlertHelper 实例（renameFolderInput / moveToAppGroupAlert / moveToPrivateDocAlert），L312-1 的单槽守卫只拦同一实例双开，拦不住搬移在途时再开新建；搬移 Task 在 alert 返回后还做磁盘搬移、尾部才翻值（L325 判了不修第 3 项的“模态 alert 互斥、不可能同时在途”不成立）。主线程取一次快照、两处同值用；取后只用本地量，中间挂起点不影响。
        let czfIsShared = await MainActor.run { model.uiIsShared }
        let dest : URL
        if czfIsShared {
            dest = LCPath.lcGroupDataPath.appendingPathComponent(newName)
        } else {
            dest = LCPath.dataPath.appendingPathComponent(newName)
        }
        
        do {
            try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        } catch {
            // 3.8.516（L40）：本函数从按钮的裸 Task 调来、不在主
            // actor 上（L40-1 同款），errorInfo/errorShow 是 @State，
            // 回主线程再写。
            await MainActor.run {
                errorShow = true
                errorInfo = error.localizedDescription
            }
            return
        }
        
        // 3.8.516（L40）：appDataFolderNames 是 SharedModel 的
        // @Published，离主线程写报 Publishing changes，回主线
        // 程再写；顺序照原样（guard 之前就登记名字）。
        await MainActor.run {
            sharedModel.appDataFolderNames.append(newName)
        }
        let newContainer = LCContainer(folderName: newName, name: displayName, isShared: czfIsShared)
        // 3.8.900（L594-C #1）：组号走全局分配器——手写集合只排本 App 容器，别的 App 占着的组号也能抽中，两容器共用一组串登录态；czfFreeKeychainGroup 三表全扫（L213-1）。本函数从按钮的裸 Task 调来，分配器在 MainActor.run 里跑（读 @Published 数组）。分配器永不返回 nil（128 组全占满时回落盲随机，与 M:859/:971 同款），notEnoughKeychainGroup 报错分支随之去掉。
        let freeKeyChainGroup = await MainActor.run { model.czfFreeKeychainGroup(excluding: newContainer) }
        
        // 3.8.516（L40）：同上，uiContainers/uiSelectedContainer/
        // uiDefaultDataFolder 是 LCAppModel 的 @Published，离主线
        // 程写报 Publishing changes、容器列表可能不刷新（L37-2
        // 同款）；读改写包进 MainActor.run。写盘
        //（makeLCContainerInfoPlist）仍在外面。
        await MainActor.run {
            model.uiContainers.append(newContainer)
            if model.uiSelectedContainer == nil {
                model.uiSelectedContainer = newContainer;
            }
            if model.uiDefaultDataFolder == nil {
                model.uiDefaultDataFolder = newName
                appInfo.dataUUID = newName
            }
            appInfo.containers = model.uiContainers;
        }
        // 3.8.569（L325-2）：bundleIdentifier() 读 _info（doUseLCBundleId 时读 LCOrignalBundleIdentifier，LCAppInfo.m:188；L75 的 V:767 helper 就是为它建的），这里在裸 Task 上离主线程读；主线程取一次再用（bundleIdentifier 永不返 nil，! 安全）。
        let czfBid = await MainActor.run { appInfo.bundleIdentifier()! }
        newContainer.makeLCContainerInfoPlist(appIdentifier: czfBid, keychainGroupId: freeKeyChainGroup)
    }
    
    func importDataStorage(result: Result<URL, any Error>) async {
        do {
            let url = try result.get()
            guard url.startAccessingSecurityScopedResource() else {
                // 3.8.516（L40）：本函数从 fileImporter 的裸 Task
                // 调来、不在主 actor 上（L40-1 同款），errorInfo/
                // errorShow 是 @State，回主线程再写。
                await MainActor.run {
                    errorInfo = "无法访问所选目录"
                    errorShow = true
                }
                return
            }
            // 第三批低 #40：用完释放安全域访问，否则一直不释放。
            // 书签已在下面生成（LCUtils.bookmark），后续访问走书签。
            defer { url.stopAccessingSecurityScopedResource() }
            let path = url.path
            let fm = FileManager.default
            let _ = try fm.contentsOfDirectory(atPath: path)

            let v = try url.resourceValues(forKeys: [
                .volumeIsLocalKey,
                .volumeIsInternalKey,
            ])
            if !(v.volumeIsLocal == true && v.volumeIsInternal == true) {
                guard let doAdd = await addExternalNonLocalContainerWarningAlert.open(), doAdd else {
                    return
                }
            }
            
            guard let bookmark = LCUtils.bookmark(for: url) else {
                await MainActor.run {
                    errorInfo = "无法为所选目录生成书签"
                    errorShow = true
                }
                return
            }
            
            // 3.8.900（L600-C #1）：重复导入已登记在本 App 的文件夹——L596-C #1 第二道只拦“已登记给别家”（$0 !== model），本 App 自己的容器重导入无拦：plist 分支里 czfIsKeychainGroupUsed 会把原容器占着的组判成“被占”，撞组重分就把磁盘 plist 的组号改成新组，客端下次按新组读、旧组令牌全变孤儿，登录直接丢；还会多登记一条同名容器。已解绑后重导入不在此列（已不在 uiContainers 里，放行）。
            let czfAlreadyOwnContainer = await MainActor.run { model.uiContainers.contains { $0.folderName == url.lastPathComponent } }
            if czfAlreadyOwnContainer {
                await MainActor.run {
                    errorInfo = "该文件夹已是本 App 的数据容器，不能重复导入。"
                    errorShow = true
                }
                return
            }
            var container: LCContainer? = nil
            if fm.fileExists(atPath: url.appendingPathComponent("LCContainerInfo.plist").path) {
                // 3.8.502（L24）：用户挑的文件夹可能在 iCloud Drive、plist 未下载——
                // Data(contentsOf:) 会触发隐式下载堵主线程（493 manifest 同款）。
                // 读字节放 Task.detached；读不到按旧行为抛错、走外层 catch。
                // 安全域在函数入口已持有、defer 到函数返回才释放，detached 读在作用域内。
                let plistData = try await Task.detached {
                    try Data(contentsOf: url.appendingPathComponent("LCContainerInfo.plist"))
                }.value
                let plistInfo = try PropertyListSerialization.propertyList(from: plistData, format: nil)
                if let plistInfo = plistInfo as? [String : Any] {
                    let name = plistInfo["folderName"] as? String ?? url.lastPathComponent
                    container = LCContainer(infoDict: ["folderName": url.lastPathComponent, "name": name, "bookmarkData":bookmark], isShared: false)
                    // 3.8.900（L594-C #2）：plist 里的组号要验——撞组或缺组（-1）时重分，否则原样保留（旧文件夹与钥匙串的对应关系不断）；重分走恢复侧同款 makeLCContainerInfoPlist（D:6003）。await 不进 if 条件，先算好再判（607 教训）。
                    // 3.8.900（L596-C #1）：先验 plist 的归属再验组号——只验组号时，误挑别家 App 的容器文件夹（文件夹名全是 UUID，分辨不出）会把对方的数据和登录态登进本 App；撞组时下面还会用本 App 包名重写对方磁盘上的 plist，改了对方归属、对方下次启动组号变了就掉登录。appIdentifier 与本 App 包名不一致（且非空）就拒登、不写盘、不登记；缺 appIdentifier 的老 plist 按现行逻辑放行（兼容）。同包名的多开分身靠下一条“已登记给别家”拦。
                    let czfImportedOwner = plistInfo["appIdentifier"] as? String
                    let czfMyBid = await MainActor.run { appInfo.bundleIdentifier() }
                    if let czfImportedOwner, !czfImportedOwner.isEmpty, let czfMyBid, czfImportedOwner != czfMyBid {
                        await MainActor.run {
                            errorInfo = "该文件夹属于其他 App（\(czfImportedOwner)），不能导入到本 App。"
                            errorShow = true
                        }
                        return
                    }
                    // 3.8.900（L596-C #1）：再拦“已登记给别家”——同包名多开分身的 appIdentifier 相同，上面一条拦不住；文件夹已是别家 App 的容器时，登进来就是两 App 共用同一数据夹与同一钥匙串组（L595-C #1 同款伤害），撞组重分还会改掉对方的组号、丢对方登录。本 App 自己的容器不在此列（重导入走原逻辑）。
                    let czfFolderTakenByOther = await MainActor.run { (sharedModel.apps + sharedModel.hiddenApps).contains { $0 !== model && $0.uiContainers.contains { $0.folderName == url.lastPathComponent } } }
                    if czfFolderTakenByOther {
                        await MainActor.run {
                            errorInfo = "该文件夹已是其他 App 的数据容器，不能导入到本 App。"
                            errorShow = true
                        }
                        return
                    }
                    let czfImportedContainer = container!
                    let czfImportedGroup = czfImportedContainer.keychainGroupId
                    let czfGroupTaken = await MainActor.run { model.czfIsKeychainGroupUsed(czfImportedGroup, excluding: czfImportedContainer) }
                    if czfImportedGroup < 0 || czfGroupTaken {
                        let czfFreshGroup = await MainActor.run { model.czfFreeKeychainGroup(excluding: czfImportedContainer) }
                        if czfImportedContainer.bookmarkResolved {
                            let czfBid = await MainActor.run { appInfo.bundleIdentifier()! }
                            czfImportedContainer.makeLCContainerInfoPlist(appIdentifier: czfBid, keychainGroupId: czfFreshGroup)
                        }
                    }
                }
            }
            if container == nil {
                // it's an empty folder, we assign a new keychain group to it.
                container = LCContainer(infoDict: ["folderName": url.lastPathComponent, "name": url.lastPathComponent, "bookmarkData": bookmark], isShared: false)
                // 3.8.900（L594-C #1）：组号走全局分配器（同 createFolder；本函数从 fileImporter 的裸 Task 调来，分配器在 MainActor.run 里跑）。
                let freeKeyChainGroup = await MainActor.run { model.czfFreeKeychainGroup(excluding: container!) }
                
//                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    if container!.bookmarkResolved {
                        // 3.8.569（L325-2）：同上，bundleIdentifier() 离主线程读 _info；主线程取一次再用（永不返 nil，! 安全）。
                        let czfBid = await MainActor.run { appInfo.bundleIdentifier()! }
                        container!.makeLCContainerInfoPlist(appIdentifier: czfBid, keychainGroupId: freeKeyChainGroup)
                    }
//                }
            }
            // 3.8.516（L40）：同上，uiContainers/uiSelectedContainer/
            // uiDefaultDataFolder 是 LCAppModel 的 @Published（类本
            // 身非 @MainActor），离主线程写报 Publishing changes、
            // 容器列表可能不刷新（L37-2 restoreOneApp 同款）；读
            // 改写包进 MainActor.run。写盘（makeLCContainerInfoPlist）
            // 仍在外面。
            await MainActor.run {
                model.uiContainers.append(container!)
                appInfo.containers = model.uiContainers;
                if model.uiSelectedContainer == nil {
                    model.uiSelectedContainer = container;
                }
                if model.uiDefaultDataFolder == nil {
                    model.uiDefaultDataFolder = url.lastPathComponent
                    appInfo.dataUUID = url.lastPathComponent
                }
            }

        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
        }
    }

    func moveToAppGroup() async {
        // 3.8.569（L325-1）：本函数从按钮的裸 Task 调来、不在主 actor 上（L40 同款）；containers 的 getter 读 _info 两次（dataUUID + LCContainers，LCContainer.swift:414，旧格式升级路径还会写 _info + 落盘）、tweakFolder 读 _info（LCAppInfo.m:209），uiContainers 是 @Published（M:480）——三处都在 MainActor.run 外面读，主线程每启动一次 App 就写 lastLaunched（M:1394）、同页隐藏/锁定开关也写 _info，读-写并发可能崩（L233-1/L303-2/L307-1 同款；L40 只包了尾部记账，前面这两处读漏了）。快照与使用之间无挂起点，值不会变，语义不变。
        let containers = await MainActor.run { appInfo.containers }
        for container in containers {
            if let runningLC = LCSharedUtils.getContainerUsingLCScheme(withFolderName: container.folderName) {
                // 3.8.516（L40）：本函数从按钮的裸 Task 调来、不在
                // 主 actor 上（L40-1 同款），errorInfo/errorShow
                // 是 @State，回主线程再写。
                await MainActor.run {
                    errorInfo = "lc.appSettings.appOpenInOtherLc %@ %@".localizeWithFormat(runningLC, runningLC)
                    errorShow = true
                }
                return
            }
        }
        
        // 3.8.900（L567-6）：判位 + 置位一次回主线程做（@State；
        // 查与置之间无挂起点，是同一 Task 的同步前缀，不会被另
        // 一路插队——AlertHelper.open() 单槽守卫同款写法）。已在
        // 途就静默返回（不弹错：第一路正在搬，报错是假的）。
        let czfAlreadyConverting = await MainActor.run {
            if czfConvertingShared { return true }
            czfConvertingShared = true
            model.czfDataMoveInFlight = true
            return false
        }
        guard !czfAlreadyConverting else { return }

        guard let result = await moveToAppGroupAlert.open(), result else {
            await MainActor.run {
                czfConvertingShared = false
                model.czfDataMoveInFlight = false
            }
            return
        }
        
        do {
            try LCPath.ensureAppGroupPaths()

            // 3.8.569（L325-1）：同上，moves 清单用的 uiContainers + tweakFolder 也在 run 外面读；一次 MainActor.run 取齐（K2:3188 / M:319 元组同款）。bundlePath/relativeBundlePath 只是初始化后不再变的 ivar 指针读（setBundlePath 只在这两函数尾部记账里调），不动。
            let (uiContainers, tweakFolder) = await MainActor.run { (model.uiContainers, appInfo.tweakFolder) }
            var moves: [(URL, URL)] = [];
            moves.append((
                URL(fileURLWithPath: appInfo.bundlePath()),
                LCPath.lcGroupBundlePath.appendingPathComponent(appInfo.relativeBundlePath)
            ))
            for container in uiContainers {
                if container.storageBookMark != nil {
                    continue
                }
                
                moves.append((
                    LCPath.dataPath.appendingPathComponent(container.folderName),
                    LCPath.lcGroupDataPath.appendingPathComponent(container.folderName)
                ))
            }
            // 模块文件夹是 | 拼的多选：必须逐个搬，整串当一个路径搬
            // 必然撞上 sourceDoesNotExist，整个转换直接失败。
            // 磁盘上没有的目录（比如还没落盘的 CZFVPN）直接跳过，
            // 有东西的才搬，不丢、不报错；.disabled 的停用态也一起搬。
            if let tweakFolder = tweakFolder, tweakFolder.count > 0 {
                for name in LCAppModel.czfSplitTweakFolders(tweakFolder) {
                    for candidate in [name, name + ".disabled"] {
                        let src = LCPath.tweakPath.appendingPathComponent(candidate)
                        if FileManager.default.fileExists(atPath: src.path) {
                            moves.append((src, LCPath.lcGroupTweakPath.appendingPathComponent(candidate)))
                        }
                    }
                }
            }
            
            try LCUtils.moveFilesAtomicallyAfterPreflight(moves)
            
            // 3.8.516（L40）：同上，appDataFolderNames/tweakFolderNames
            // 是 SharedModel 的 @Published、container.isShared 是
            // LCContainer 的 @Published、model.uiIsShared 是 LCAppModel
            // 的 @Published，离主线程写报 Publishing changes；搬完
            // 后的记账包进 MainActor.run。搬文件仍在外面。
            await MainActor.run {
                // 3.8.576（L361-1）：尾部记账不能再读 live 的 model.uiContainers——moves 清单是搬前快照 uiContainers，搬文件要几秒、页面不锁（按钮只发裸 Task，:432），用户这时新建容器（createFolder 直接 append 进 model.uiContainers，L326-1 注释已证实搬移尾部记账能落进新建流程）会让没搬过的夹也被记成 shared：夹还在私人根、名已从 appDataFolderNames 删掉，App 按共享根找、数据看不见；删了这个“空”夹就真丢数据。只记账快照里那批（同 moves 的 storageBookMark 跳过口径），中途新建的夹保持原状。
                for container in uiContainers {
                    if container.storageBookMark != nil {
                        continue
                    }
                    sharedModel.appDataFolderNames.removeAll(where: { s in
                        return s == container.folderName
                    })
                    container.isShared = true
                }
                
                // 3.8.562（L315-1）：搬共享不删 tweakFolderNames——夹只是从本机根
                // 挪到共享根，名字仍有效、运行期仍按 App 的 isShared 解析
                // （signApp 按 isShared 拼共享根）；冷启动扫描（L96）明文把共享夹
                // 也扫进注册表，搬共享的删除与之直接冲突。本次启动内设置选单
                // （:399）/网格菜单/横幅菜单全读这张表，删了就看不到这个夹、
                // 挂不上去，要等下次冷启动才回来；搬回本机那路（movePrivateDoc）
                // 又会补回来，更加证明删除是错的。appDataFolderNames 的删除不动——
                // 那张表只记本机数据夹（冷启动只扫 dataPath），语义不同。
                appInfo.setBundlePath(LCPath.lcGroupBundlePath.appendingPathComponent(appInfo.relativeBundlePath).path)
                appInfo.isShared = true
                model.uiIsShared = true
            }
        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
        }
        // 3.8.900（L567-6）：收尾清位（成功与失败都走这里；取消
        // 路在上面 alert 处已清，运行中检查路在置位前就返回了）。
        await MainActor.run {
            czfConvertingShared = false
            model.czfDataMoveInFlight = false
        }
        
    }
    
    func movePrivateDoc() async {
        // 3.8.569（L325-1）：与 moveToAppGroup 同根——裸 Task 上读 containers（_info 两次 + 升级写）/ uiContainers（@Published）/ tweakFolder（_info），L40 只包了尾部记账；快照与使用之间无挂起点，语义不变。
        let containers = await MainActor.run { appInfo.containers }
        for container in containers {
            if let runningLC = LCSharedUtils.getContainerUsingLCScheme(withFolderName: container.folderName) {                
                await MainActor.run {
                    errorInfo = "lc.appSettings.appOpenInOtherLc %@ %@".localizeWithFormat(runningLC, runningLC)
                    errorShow = true
                }
                return
            }
        }

        // 3.8.900（L567-6）：同 moveToAppGroup（两位共用）。
        let czfAlreadyConverting = await MainActor.run {
            if czfConvertingShared { return true }
            czfConvertingShared = true
            model.czfDataMoveInFlight = true
            return false
        }
        guard !czfAlreadyConverting else { return }

        guard let result = await moveToPrivateDocAlert.open(), result else {
            await MainActor.run {
                czfConvertingShared = false
                model.czfDataMoveInFlight = false
            }
            return
        }
        
        do {
            // 3.8.569（L325-1）：同上，moves 清单用的 uiContainers + tweakFolder 也在 run 外面读；一次 MainActor.run 取齐（K2:3188 / M:319 元组同款）。
            let (uiContainers, tweakFolder) = await MainActor.run { (model.uiContainers, appInfo.tweakFolder) }
            var moves: [(URL, URL)] = [];
            moves.append((
                URL(fileURLWithPath: appInfo.bundlePath()),
                LCPath.bundlePath.appendingPathComponent(appInfo.relativeBundlePath)
            ))
            for container in uiContainers {
                if container.storageBookMark != nil {
                    continue
                }
                moves.append((
                    LCPath.lcGroupDataPath.appendingPathComponent(container.folderName),
                    LCPath.dataPath.appendingPathComponent(container.folderName)
                ))
            }
            // 回搬同样逐个搬，磁盘上没有的目录跳过，.disabled 停用态一起搬。
            if let tweakFolder = tweakFolder, tweakFolder.count > 0 {
                for name in LCAppModel.czfSplitTweakFolders(tweakFolder) {
                    for candidate in [name, name + ".disabled"] {
                        let src = LCPath.lcGroupTweakPath.appendingPathComponent(candidate)
                        if FileManager.default.fileExists(atPath: src.path) {
                            moves.append((src, LCPath.tweakPath.appendingPathComponent(candidate)))
                        }
                    }
                }
            }
            
            try LCUtils.moveFilesAtomicallyAfterPreflight(moves)
            
            // 3.8.516（L40）：同上，appDataFolderNames/tweakFolderNames
            // 是 SharedModel 的 @Published、model.uiTweakFolder/
            // model.uiIsShared 是 LCAppModel 的 @Published、
            // container.isShared 是 LCContainer 的 @Published，
            // 离主线程写报 Publishing changes；搬完后的记账包进
            // MainActor.run。搬文件仍在外面。
            await MainActor.run {
                // 3.8.576（L361-1）：同 moveToAppGroup——尾部记账按搬前快照 uiContainers，不读 live 列表；中途新建的夹本就在私人根、不用补记（createFolder 自己已登记），live 列表会把它重复登记进 appDataFolderNames；中途删掉的夹名仍在表里（unbind 不清名），用 contains 守卫防重（下行 tweakFolder 循环同款口径）。
                for container in uiContainers {
                    if container.storageBookMark != nil {
                        continue
                    }
                    if !sharedModel.appDataFolderNames.contains(container.folderName) {
                        sharedModel.appDataFolderNames.append(container.folderName)
                    }
                }
                if let tweakFolder = appInfo.tweakFolder, tweakFolder.count > 0 {
                    for name in LCAppModel.czfSplitTweakFolders(tweakFolder) where !sharedModel.tweakFolderNames.contains(name) {
                        sharedModel.tweakFolderNames.append(name)
                    }
                    model.uiTweakFolder = tweakFolder
                }
                
                appInfo.setBundlePath(LCPath.bundlePath.appendingPathComponent(appInfo.relativeBundlePath).path)
                appInfo.isShared = false
                model.uiIsShared = false
                for container in uiContainers {
                    container.isShared = false
                }
            }
        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
        }
        // 3.8.900（L567-6）：收尾清位（同 moveToAppGroup）。
        await MainActor.run {
            czfConvertingShared = false
            model.czfDataMoveInFlight = false
        }
        
    }
    
    // 3.8.516（L40）：本函数从按钮/视图的裸 Task 调来、不在主
    // actor 上（L40-1 同款），且模型方法 loadSupportedLanguages
    // 内部也在写 supportedLanguages（@Published，LCAppModel:540）
    // ——整段包进 MainActor.run；读盘只是扫包内 .lproj 目录，
    // 很小，在主线程做无妨。
    func loadSupportedLanguages() async {
        await MainActor.run {
            do {
                try model.loadSupportedLanguages()
                languageLoadFailed = false
            } catch {
                // #18：model 里失败时 supportedLanguages 已被置成 []，
                // 不重置回 nil 的话页面会进“有语言”分支（空 Picker），
                // 永远看不到失败态；重置后走 else if 分支显示重试。
                // 这里不弹全局 error 弹窗，错误就显示在语言页内。
                model.supportedLanguages = nil
                languageLoadFailed = true
                return
            }
        }
    }
    
    func toggleHidden() async {
        await model.toggleHidden()
    }
    
    func forceResign() async {
        // 3.8.573（L104）：L40 只包了下面的写，入口的读还留在裸
        // Task 上——uiDontSign 是 @Published（LCAppModel:496），
        // 离主线程读是 L70 同款（L81 在 LCAppListView:2838 修过
        // 同款读）；先在主线程取齐再判。
        let dontSign = await MainActor.run { model.uiDontSign }
        if dontSign {
            guard let result = await signUnsignedAlert.open(), result else {
                return
            }
            // 3.8.516（L40）：本函数从按钮的裸 Task 调来、不在主
            // actor 上（L40-1 同款），uiDontSign 是 LCAppModel 的
            // @Published，回主线程再写（模型方法 forceResign 内部
            // 的 isAppRunning 已由 L31 包过，这里是视图层漏的一处）。
            await MainActor.run {
                model.uiDontSign = false
            }
        }
        
        do {
            try await model.forceResign()
        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
        }
    }
    
    func formatDate(date: Date?) -> String {
        guard let date else {
            return "lc.common.unknown".loc
        }
        
        let formatter1 = DateFormatter()
        formatter1.dateStyle = .short
        formatter1.timeStyle = .medium
        return formatter1.string(from: date)
    
    }
}



extension LCAppSettingsView : LCContainerViewDelegate {
    func getBundleId() -> String {
        return model.appInfo.bundleIdentifier()!
    }
    
    func unbindContainer(container: LCContainer) {
        model.uiContainers.removeAll { c in
            c === container
        }
        
        // if the deleted container is the default one, we change to another one
        if container.folderName == model.uiDefaultDataFolder && !model.uiContainers.isEmpty{
            setDefaultContainer(container: model.uiContainers[0])
        }
        // if the deleted container is the selected one, we change to the default one
        if model.uiSelectedContainer === container && !model.uiContainers.isEmpty {
            // 3.8.573（L104）：默认文件夹名可能已过期（冷启动时
            // dataUUID 指的文件夹已被外部删掉、init 里没配上选中
            // 容器，之后新建/导入容器只设选中、不补默认），循环
            // 找不到匹配就留下一个已删容器的悬空选中，下次启动
            // 按它重建文件夹、刚删掉的容器悄悄回来；找不到默认
            // 时回落第一个容器，有匹配时行为与原来一字不差。
            model.uiSelectedContainer = model.uiContainers.first(where: { $0.folderName == model.uiDefaultDataFolder }) ?? model.uiContainers[0]
        }
        
        if model.uiContainers.isEmpty {
            model.uiSelectedContainer = nil
            model.uiDefaultDataFolder = nil
            appInfo.dataUUID = nil
        }
        appInfo.containers = model.uiContainers
    }
    
    func setDefaultContainer(container newDefaultContainer: LCContainer ) {
        if model.uiSelectedContainer?.folderName == model.uiDefaultDataFolder {
            model.uiSelectedContainer = newDefaultContainer
        }
        
        appInfo.dataUUID = newDefaultContainer.folderName
        model.uiDefaultDataFolder = newDefaultContainer.folderName
    }
    
    func saveContainer(container: LCContainer) {
        container.makeLCContainerInfoPlist(appIdentifier: appInfo.bundleIdentifier()!, keychainGroupId: container.keychainGroupId)
        appInfo.containers = model.uiContainers
        model.objectWillChange.send()
    }
    
    func getSettingsBundle() -> Bundle? {
        return Bundle(url: URL(fileURLWithPath: appInfo.bundlePath()).appendingPathComponent("Settings.bundle"))
    }
    
    func getContainerURL(container: LCContainer) -> URL {
        // 3.8.900（L573-7）：外置容器的偏好目录在 containerURL
        // 下，建目录也要先 startAccessing（deleteData 的
        // L568-16 同款：同一 URL 不拿 scope 就操作失败）。原来
        // 裸调 createDirectory，外置容器点“偏好设置”就弹
        // “Cannot create Library/Preferences folder!”、偏好
        // 目录也建不出来；本地容器与死书签不动。
        // 3.8.647（B3）：键改用 containerURL（见 czfPreferenceAccessKey），
        // 拿 scope 走共用助手；持有在偏好页离开时放，不再永久持有。
        let containerURL = container.containerURL
        if container.storageBookMark != nil, container.bookmarkResolved {
            Self.czfAcquirePreferenceAccess(for: containerURL)
        }
        let preferencesFolderUrl = containerURL.appendingPathComponent("Library/Preferences")
        let fm = FileManager.default
        do {
            let doExist = fm.fileExists(atPath: preferencesFolderUrl.path)
            if !doExist {
                try fm.createDirectory(at: preferencesFolderUrl, withIntermediateDirectories: true)
            }

        } catch {
            errorInfo = "Cannot create Library/Preferences folder!".loc
            errorShow = true
        }
        return container.containerURL
    }
    
}

extension LCAppSettingsView : LCSelectContainerViewDelegate {
    func addContainers(containers: Set<LCContainer>) {
        if containers.count + model.uiContainers.count > SharedModel.keychainAccessGroupCount {
            errorInfo = "lc.container.tooMuchContainers".loc
            errorShow = true
            return
        }
        
        for newContainer in containers {
            let folderName = newContainer.folderName
            // 3.8.900（L601-C#1）：同名容器已在表里时跳过——重导入
            // 同一文件夹会再 append 一份，列表多一条重复记录
            //（登录态丢的那半见 L600-C#1 的同名门）。
            // 3.8.637（B2）：去重按（folderName, isShared）——私人树
            // 与共享树的同名夹是两个容器，只比 folderName 会把
            // 共享夹当成已有的私人夹拦掉。
            if model.uiContainers.contains(where: { $0.folderName == folderName && $0.isShared == newContainer.isShared }) {
                continue
            }
            // 3.8.637（B2）：直接用选择页传来的容器——它已按自己的
            // isShared 挂对了根目录、loadName 也读过了。原来这里写死
            // isShared: false 重建，共享夹会被挂到不存在的私人路径下。
            newContainer.loadName()
            if newContainer.keychainGroupId == -1 || model.czfIsKeychainGroupUsed(newContainer.keychainGroupId, excluding: newContainer) {
                // 3.8.900（L594-C #1 + L601-C#1）：组号走全局分配器（同 createFolder；本函数在主线程按钮回调里，直接调）。
                // -1（未分配）或该组已被别的容器占了，都重抽——
                // 否则两个容器共用一组，登录态会串（L594-C#2 的漏网）。
                let freeKeyChainGroup = model.czfFreeKeychainGroup(excluding: newContainer)
                newContainer.makeLCContainerInfoPlist(appIdentifier: appInfo.bundleIdentifier()!, keychainGroupId: freeKeyChainGroup)
            }

            
            model.uiContainers.append(newContainer)
            if model.uiSelectedContainer == nil {
                model.uiSelectedContainer = newContainer;
            }
            if model.uiDefaultDataFolder == nil {
                model.uiDefaultDataFolder = folderName
                appInfo.dataUUID = folderName
            }


        }
        appInfo.containers = model.uiContainers;

    }
}
