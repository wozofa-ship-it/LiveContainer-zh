//
//  LCSettingsView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Foundation
import SwiftUI
import UserNotifications

enum JITEnablerType : Int, CaseIterable, Identifiable {
    var id: Int { rawValue }
    case SideJITServer = 0
    case StikJIT = 1
    case JITStreamerEBLegacy = 2
    case StikJITLC = 3
    case SideStore = 4
    case StosDebug = 5
    case StosDebugLC = 6
    
    var displayName: String {
        switch self {
        case .StikJIT: "StikDebug"
        case .StikJITLC: "StikDebug (Another LiveContainer/Multitask)"
        case .StosDebug: "StosDebug"
        case .StosDebugLC: "StosDebug (Another LiveContainer/Multitask)"
        case .SideStore: "SideStore"
        case .JITStreamerEBLegacy: "JitStreamer-EB (Relaunch)"
        case .SideJITServer: "SideJITServer/JITStreamer 2.0"
        }
    }
}

/// 设置行图标（参考 Minis 设置页语言）：白 glyph + 彩色圆角底
/// 30pt，跟行高走，Form 里图标列自然对齐。只加在单行简单行上
/// （按钮/链接/开关/选择器），多行自定义布局（节点列表、签名
/// 到期行、订阅行）不动，免得挤坏原有排版。二级页面共用此组件。
/// 第十一版：底形由正圆改圆角方（半径走 App 图标同比例
/// appIconRadius(30) = 8），与全 App 图标语言对齐。
struct LCSettingsIcon: View {
    let systemName: String
    let color: Color
    var body: some View {
        Image(systemName: systemName)
            // 第三批低 #62：字号改相对字号（subheadline 约 15pt，
            // 与原来一致），跟随动态类型；框仍 30×30。
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.white)
            .frame(width: LCTheme.IconSize.settings, height: LCTheme.IconSize.settings)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: LCTheme.appIconRadius(forSide: LCTheme.IconSize.settings), style: .continuous))
    }
}

struct LCSettingsView: View {
    @State var errorShow = false
    @State var errorInfo = ""
    @State var successShow = false
    @State var successInfo = ""

    @State private var certificateDataFound = false

    // 3.8.690（F3）：设置搜索字——与插件页同款（.searchable +
    // 关键字过滤，LCTweaksView.swift:288）；czfMiscExpanded 是
    // “更多设置”折叠组的手动展开态，搜索时由绑定强制展开（见
    // miscSection），搜完恢复手动态。
    @State private var czfSearchText = ""
    @State private var czfMiscExpanded = false

    // 续签区已整段删掉（2026-10-29 用户亲定“没什么用”）：
    // 一键续签只是跳 SideInstaller 🅥 走 refresh-all，企业证书
    // 的 App 本来就会被跳过续不到，到期日列表也只是只读展示。
    // CZFSignatureExpiry 工具文件还在仓里、未被引用，之后要
    // 恢复续签区时可直接复用，不用重写读取逻辑。

    @StateObject private var certificateImportAlert = YesNoHelper()
    @StateObject private var certificateImportFromBuiltInSideStoreAlert = YesNoHelper()
    @StateObject private var certificateRemoveAlert = YesNoHelper()
    @StateObject private var nukeSideStoreAlert = YesNoHelper()
    @StateObject private var certificateImportFileAlert = AlertHelper<URL>()
    @StateObject private var certificateImportPasswordAlert = InputHelper()
    
    @AppStorage("LCFrameShortcutIcons") var frameShortIcon = false
    @AppStorage("LCSwitchAppWithoutAsking") var silentSwitchApp = false
    @AppStorage("LCOpenWebPageWithoutAsking") var silentOpenWebPage = false
    @AppStorage("LCDontSignApp", store: LCUtils.appGroupUserDefault) var dontSignApp = false
    @AppStorage("LCStrictHiding", store: LCUtils.appGroupUserDefault) var strictHiding = false
    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) var dynamicColors = true
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) var darkModeIcon = false
    // 3.8.670（F-3）：仅 Wi-Fi 下载——默认关；CZFVPNManager
    // .hostDownloadConfiguration 读同一键（标准 UserDefaults），
    // 新起的下载会话不走蜂窝；开关状态随 App 重开保留。
    @AppStorage("CZFDownloadWiFiOnly") var czfDownloadWiFiOnly = false
    // 第十四版：主题色存储（外观 → 主题色一行展示当前色名用，
    // 并让选色返回本页时该行立即刷新）。
    @AppStorage("CZFThemeColorHex", store: LCUtils.appGroupUserDefault) var czfThemeColorHex = ""
    // 3.8.672（F-2）：下载完成后自动安装——默认关；源页
    // czfDownloadVersionTo 读同一键（标准 UserDefaults），
    // 开时下完直接进安装预览、不弹三选框；dylib 永远不自动安装。
    @AppStorage("CZFDownloadAutoInstall") var czfDownloadAutoInstall = false
    
    @AppStorage("LCSideJITServerAddress", store: LCUtils.appGroupUserDefault) var sideJITServerAddress : String = ""
    @AppStorage("LCDeviceUDID", store: LCUtils.appGroupUserDefault) var deviceUDID: String = ""
    @AppStorage("LCJITEnablerType", store: LCUtils.appGroupUserDefault) var JITEnabler: JITEnablerType = .SideJITServer
    // 3.8.658（F1）：到期提醒首档提前天数（默认 3 天）——设置页
    // Picker 可调；CZFExpiryReminder.schedule 读同一键拼档位。
    // 存 Int 天数，不存 Date（第十轮教训）。CZF 前缀，进设置备份。
    @AppStorage("CZFExpiryRemindFirstDays") private var czfExpiryRemindFirstDays = 3
    
    @State var store : Store = .Unknown
    
    @AppStorage("LCLoadTweaksToSelf") var injectToLCItelf = false
    @AppStorage("LCIgnoreJITOnLaunch") var ignoreJITOnLaunch = false
    @AppStorage("LCSelected32BitEmulator", store: LCUtils.appGroupUserDefault) var selected32BitEmulator : String = ""
    @AppStorage("LCKeepSelectedWhenQuit") var keepSelectedWhenQuit = false
    @AppStorage("LCWaitForDebugger") var waitForDebugger = false
    // 保活默认开：掉线根因——开关存在 UserDefaults 里，删了
    // 重装就归零；以前开着时全局注入、切后台不掉线，重装后
    // 开关回到关、打开设置页时 onAppear 还会把 dylib 删掉，
    // 之后一切换后台就被系统挂起断网。默认开 + 启动同步，
    // 重装后第一次启动即恢复保活；不想保活再手动关
    @AppStorage("LCKeepAliveEnabled") var keepAliveEnabled = true
    // 宿主通知授权状态（CZF，2026-10-29 通知恢复）：
    // 游客通知以宿主身份发出，系统里 LiveContainer 没授权，
    // 通知就会静默丢掉；这行就是让用户一眼看到授权状态、
    // 点一下补申请或跳系统设置。
    @State private var notificationAuthStatus: UNAuthorizationStatus = .notDetermined
    // App 内更新检查（CZF，2026-10-29）：查 fork 自己的 update release
    // release，对比本机 LCVersionInfo 里的短提交号；有新版不
    // 自己下载安装（侧载 App 换不了自己的包），而是跳
    // sideinstaller://install?url=，由 SideInstaller 🅥 下载、
    // 签名、覆盖安装，SideInstaller 那边还会再弹一次确认。
    @State private var updateStatusText = "点一下检查"
    @State private var updateChecking = false
    @State private var updateInfo: CZFUpdateInfo?
    // 第八十七版：宿主签名快到期提醒横幅——只读环境自检同款
    // 数据（CZFSignatureExpiryReader 解析宿主 embedded.mobile-
    // provision 的 ExpirationDate），设置页出现时读一次存进
    // State（解析不进 body 渲染）；读不到到期日保持 nil、横幅
    // 整条不出现。纯显示：不触发重签、不写任何签名数据。
    @State private var czfHostExpiryDate: Date?
    // 关闭本次提醒：存被关掉那次的到期时刻（timeIntervalSince-
    // 1970 的 Double；@AppStorage 的 Date 只在 iOS 18+ 可用，
    // CZFSignatureExpiry 注释里的既有教训）。续签后到期日变了
    // 就对不上、进入 7 天窗口会重新提醒。本机安装本地状态，
    // 已加进设置备份 skip 集（LCDataManagementView）。
    @AppStorage("CZFHostExpiryBannerDismissedExpiry") private var czfHostExpiryDismissedFor: Double = 0
    // 3.8.450：点版本页脚出作者信息——单击出作者 sheet，5 下进开发者模式；
    // 单击要等 0.35 秒确认不是连点，避免 sheet 弹出来挡住后 4 下。
    @State private var czfShowAuthorSheet = false
    @State private var czfVersionTapCount = 0
    @State private var czfVersionTapWorkItem: DispatchWorkItem?
    // 第十五版的日志导出待分享文件 State（czfLogExportURL）
    // 已随导出日志入口在第八十八版迁入 CZFSettingsTroubleshootView。
    private func startUpdateCheck() {
        guard !updateChecking else { return }
        updateChecking = true
        updateStatusText = "检查中…"
        CZFUpdateCheck.check { result in
            DispatchQueue.main.async {
                updateChecking = false
                switch result {
                case .failure:
                    updateInfo = nil
                    updateStatusText = "检查失败，点一下重试"
                case .success(let info):
                    // #14：current 为 nil 时不要断言有新版
                    if let current = CZFUpdateCheck.currentCommit() {
                        if current == info.commit {
                            updateInfo = nil
                            updateStatusText = "已是最新（\(current)）"
                        } else if let publishedAt = info.publishedAt,
                                  let buildDate = CZFUpdateCheck.currentBuildDate(),
                                  publishedAt <= buildDate {
                            // 3.8.637（B3）：本地比 update 发布源新——
                            // update 标签由 CI 在 push 后发布，包是 CI
                            // 产物先行交付的；标签发布前、或标签发布
                            // 失败而构建成功时，本地提交就比标签新。
                            // 此时按旧逻辑会判“有新版”并自动跳去装旧版，
                            // 无声降级。只显示、不自动跳。
                            updateInfo = nil
                            updateStatusText = "本地已比更新源新（\(current)）"
                        } else {
                            updateInfo = info
                            // 第八十三版：副文案只报「有新版 · 日期」，
                            // 更新说明另在下方小字显示（见 aboutSection）。
                            var text = "有新版"
                            if let date = info.publishedAt {
                                let formatter = DateFormatter()
                                formatter.dateFormat = "yyyy-MM-dd"
                                text += " · \(formatter.string(from: date))"
                            }
                            updateStatusText = text
                            // 3.8.445（用户 13:53 令“点击检查更新
                            // 自动更新”）：查到新版直接跳 SideInstaller
                            // 安装，不用再点“去 SideInstaller 更新”。
                            // SideInstaller 没装时 open 回调报失败、
                            // 弹提示，下面两行跳转按钮还在，可手动点
                            // Seal。
                            openSideInstallerInstall()
                        }
                    } else {
                        updateInfo = nil
                        updateStatusText = "无法确认当前版本"
                    }
                }
            }
        }
    }
    private func openSideInstallerInstall() {
        guard let info = updateInfo else { return }
        var components = URLComponents()
        components.scheme = "sideinstaller"
        components.host = "install"
        components.queryItems = [URLQueryItem(name: "url", value: info.downloadURL.absoluteString)]
        guard let url = components.url else { return }
        UIApplication.shared.open(url, options: [:]) { success in
            // 3.8.528（L55）：open 的 completion 不保证回主线程
            //（LCAppListView:4111/:4156 同款已写“回调里回主线
            // 程写提示”），errorInfo/errorShow 是 @State，回调
            // 里直接写会报 Publishing changes、提示可能不弹；
            // 本函数是同步函数不能 await，用 main.async。
            if !success {
                DispatchQueue.main.async {
                    errorInfo = "没能打开 SideInstaller 🅥，请确认它已安装"
                    errorShow = true
                }
            }
        }
    }
    // 去 Seal 更新：照抄 openSideInstallerInstall，只换 scheme。
    // Seal 注册了 seal 和 sidestore 两个 scheme，用户定用
    // sidestore://install?url= 这个格式，不要自创 seal://。
    private func openSealInstall() {
        guard let info = updateInfo else { return }
        var components = URLComponents()
        components.scheme = "sidestore"
        components.host = "install"
        components.queryItems = [URLQueryItem(name: "url", value: info.downloadURL.absoluteString)]
        guard let url = components.url else { return }
        UIApplication.shared.open(url, options: [:]) { success in
            // 3.8.528（L55）：同 openSideInstallerInstall，
            // completion 不保证回主线程，@State 写放 main.async。
            if !success {
                DispatchQueue.main.async {
                    errorInfo = "没能打开 Seal，请确认它已安装"
                    errorShow = true
                }
            }
        }
    }
    // 复制安装链接：把新版 IPA 直链拷到剪贴板，粘到浏览器就能下载安装。
    private func copyInstallLink() {
        guard let info = updateInfo else { return }
        UIPasteboard.general.string = info.downloadURL.absoluteString
        successInfo = "安装链接已复制，粘贴到浏览器即可下载安装"
        successShow = true
    }
    private var notificationAuthText: String {
        switch notificationAuthStatus {
        case .authorized: return "已开启"
        case .denied: return "已关闭"
        case .notDetermined: return "未申请"
        case .provisional: return "临时授权"
        case .ephemeral: return "临时"
        @unknown default: return "未知"
        }
    }
    private func refreshNotificationAuth() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async { notificationAuthStatus = settings.authorizationStatus }
        }
    }
    @AppStorage("LCSharePrivateDataWithLiveProcess") var sharePrivateDataWithLiveProcess = false
    
    @EnvironmentObject private var sharedModel : SharedModel
    
    @State private var isViewAppeared = false

    let storeName = LCUtils.getStoreName()
    
    init() {
        _certificateDataFound = State(initialValue: LCSharedUtils.certificatePassword() != nil)
        _store = State(initialValue: LCUtils.store())
    }
    

    var body: some View {
        NavigationView {
            // 3.8.686（F1）：点当前 Tab 回到顶部——与 App/源页同款
            // （ScrollViewReader + 锚点 id + CZFScrollCurrentTabToTop
            // 订阅）；Form 本身可滚，proxy.scrollTo 直接滚首段。
            ScrollViewReader { czfSettingsProxy in
            Form {
                // 第八十七版：宿主签名快到期提醒置顶（在所有设置
                // 分段之前）；不在窗口内/已关闭/读不到到期日时
                // 整段不渲染、不留空行。
                czfHostExpiryBannerSection
                czfFilteredSettingsSections
                    .id("czfSettingsTop")
                versionFooter
            }
            .navigationBarTitle("lc.tabView.settings".loc)
            // 3.8.690（F3）：设置搜索——挂 Form 链上（插件页同款挂法，
            // LCTweaksView.swift:288）；prompt 硬编码中文，0 新 key。
            .searchable(text: $czfSearchText, prompt: "搜索设置")
            // 3.8.692（B2）：搜索后滚列表收键盘——源页/App 页 3.8.688
            // 已覆盖，设置页漏了；现成助手一行，iOS 15 下是 no-op。
            .czfScrollDismissesKeyboard()
            // B-12：32 位 App 全删光、段隐藏时，残留的
            // selected32BitEmulator 选值在 UI 上没处清。
            // arm32EmuApps 变空就清掉，日后装回 32 位 App
            // 时段重现、Picker 从“无”开始，不读旧值报错。
            .onChange(of: sharedModel.arm32EmuApps.isEmpty) { isEmpty in
                if isEmpty {
                    selected32BitEmulator = ""
                }
            }
            // 3.8.589（L121）：同一视图挂多个 .alert/.confirmationDialog 只有最后一个生效——
            // SwiftUI 同一分支只认最外层一个弹窗（sarunw 实证，L120 同款）。
            // 各挪一个 background 叶子、各占一条分支，宿主链上不再留弹窗类修饰符；触发点与按钮一字不动。
            .background(
                EmptyView()
                    .alert("lc.common.error".loc, isPresented: $errorShow){
                    } message: {
                        Text(errorInfo)
                    }
            )
            // 3.8.589（L121）：同款——也挪 background 叶子。
            .background(
                EmptyView()
                    .alert("lc.common.success".loc, isPresented: $successShow){
                    } message: {
                        Text(successInfo)
                    }
            )
            // 3.8.589（L121）：同款——也挪 background 叶子。
            .background(
                EmptyView()
                    .alert("lc.settings.importCertificate".loc, isPresented: $certificateImportAlert.show) {
                        Button {
                            certificateImportAlert.close(result: true)
                        } label: {
                            Text("lc.common.ok".loc)
                        }

                        Button("lc.common.cancel".loc, role: .cancel) {
                            certificateImportAlert.close(result: false)
                        }
                    } message: {
                        Text("lc.settings.importCertificateDesc".loc)
                    }
            )
            // 3.8.589（L121）：同款——也挪 background 叶子。
            .background(
                EmptyView()
                    .alert("lc.settings.removeCertificate".loc, isPresented: $certificateRemoveAlert.show) {
                        Button(role: .destructive) {
                            certificateRemoveAlert.close(result: true)
                        } label: {
                            Text("lc.common.ok".loc)
                        }

                        Button("lc.common.cancel".loc, role: .cancel) {
                            certificateRemoveAlert.close(result: false)
                        }
                    } message: {
                        Text("lc.settings.removeCertificateDesc".loc)
                    }
            )
            // 3.8.589（L121）：同款——也挪 background 叶子。
            .background(
                EmptyView()
                    .alert("lc.settings.nukeSideStore".loc, isPresented: $nukeSideStoreAlert.show) {
                        Button(role: .destructive) {
                            nukeSideStoreAlert.close(result: true)
                        } label: {
                            Text("lc.common.ok".loc)
                        }

                        Button("lc.common.cancel".loc, role: .cancel) {
                            nukeSideStoreAlert.close(result: false)
                        }
                    } message: {
                        Text("将删除 SideStore 的 Database 与 Apps 目录，此操作不可恢复，要继续吗？")
                    }
            )
            // 3.8.589（L121）：同款——也挪 background 叶子。
            .background(
                EmptyView()
                    .alert("lc.settings.importCertFromBuiltinSideStore".loc, isPresented: $certificateImportFromBuiltInSideStoreAlert.show) {
                        Button {
                            certificateImportFromBuiltInSideStoreAlert.close(result: true)
                        } label: {
                            Text("lc.common.ok".loc)
                        }
                        Button("lc.common.cancel".loc, role: .cancel) {
                            certificateImportFromBuiltInSideStoreAlert.close(result: false)
                        }
                    } message: {
                        Text("lc.settings.importCertFromBuiltinSideStoreDesc".loc)
                    }
            )
            .betterFileImporter(isPresented: $certificateImportFileAlert.show, types: [.p12], multiple: false, callback: { fileUrls in
                certificateImportFileAlert.close(result: fileUrls[0])
            }, onDismiss: {
                certificateImportFileAlert.close(result: nil)
            })
            .textFieldAlert(
                isPresented: $certificateImportPasswordAlert.show,
                title: "lc.settings.importCertificateInputPassword".loc,
                text: $certificateImportPasswordAlert.initVal,
                placeholder: "",
                action: { newText in
                    certificateImportPasswordAlert.close(result: newText)
                },
                actionCancel: {_ in
                    certificateImportPasswordAlert.close(result: nil)
                    certificateImportPasswordAlert.show = false
                }
            )
            // 3.8.686（F1）：点当前 Tab 回到顶部——只在当前就是
            // 设置页时滚（App/源页同款各守自己的 Tab）。
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CZFScrollCurrentTabToTop"))) { output in
                guard (output.object as? LCTabIdentifier) == .settings else { return }
                guard sharedModel.selectedTab == .settings else { return }
                withAnimation { czfSettingsProxy.scrollTo("czfSettingsTop", anchor: .top) }
            }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .onAppear() {
            if !isViewAppeared {
                guard sharedModel.selectedTab == .settings, let link = sharedModel.deepLink else { return }
                sharedModel.deepLink = nil
                handleURL(url: link)
                isViewAppeared = true
            }
        }
        .onAppear {
            // 第八十五版：静默检查命中的新版预填——只在用户还没
            // 手动查过（updateInfo 仍空、文案仍是初始值）时接管
            // 呈现，文案与手动查到新版同款（有新版 · 日期，下方
            // 小字与三个安装入口随 updateInfo 一起出现）；自动跳
            // 安装只在 startUpdateCheck 的回调里发生，这里不跳。
            if updateInfo == nil, updateStatusText == "点一下检查",
               let silent = CZFUpdateCheck.silentFoundInfo() {
                updateInfo = silent
                var text = "有新版"
                if let date = silent.publishedAt {
                    let formatter = DateFormatter()
                    formatter.dateFormat = "yyyy-MM-dd"
                    text += " · \(formatter.string(from: date))"
                }
                updateStatusText = text
            }
        }
        .onAppear {
            // 第八十七版：读一次宿主签名到期日（环境自检同款
            // 只读路径）；读不到保持 nil，横幅不出现、不报错。
            czfRefreshHostExpiry()
        }
        .onChange(of: sharedModel.deepLink) { link in
            guard sharedModel.selectedTab == .settings, let link else { return }
            sharedModel.deepLink = nil
            handleURL(url: link)
        }
    }

    // MARK: - 设置页分段（纯拆分：各段原样出自 body，行为不动）
    // 3.8.690（F3）：设置搜索——按查询关键字过滤各区显示；空查询
    // 全显。匹配口径与插件页同款（可见文案子串，大小写不敏感）；
    // 关键字走各区可见文案的硬编码中文（段名/行文案的中文值已逐
    // 项对过 xcstrings），3.8.724（F-2）补英文别名（仍硬编码），
    // 0 新 key。只做显隐过滤，各区内容一字不动（keepAliveSection
    // 尤其只显隐，保活默认与档位不动，H-1 等用户定）。
    // 3.8.724（F-2）：多词分词 + 英文别名 + WiFi 归一——查询按空
    // 白分词、多词 AND 匹配（单 token 时退化为现状，无回归）；
    // 查询侧与关键词侧都转小写并去掉连字符（WiFi ≡ Wi-Fi）；
    // 英文别名见下面两处关键词表（同步改，一字不差）。0 新 key。
    private func czfSettingsSectionMatches(_ keywords: String) -> Bool {
        let q = czfSearchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        let normalizedKeywords = keywords.lowercased().replacingOccurrences(of: "-", with: "")
        return q.split(whereSeparator: { $0.isWhitespace }).allSatisfy { token in
            normalizedKeywords.contains(token.lowercased().replacingOccurrences(of: "-", with: ""))
        }
    }

    // 3.8.694（B1）：搜不到时空态——查询非空且各区全不匹配时，
    // 各区全被过滤门藏掉、只剩版本页脚，看着像页面坏了；补一行
    // footnote 空态文案（硬编码中文，本地文件夹“没有匹配的 IPA”、
    // 插件页“没有找到匹配的插件”同款先例，0 新 key）。关键词表
    // 与下面 czfFilteredSettingsSections 同一份，改一处两处同步。
    private var czfNoSettingsSectionMatches: Bool {
        let q = czfSearchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return false }
        return !czfSettingsSectionMatches("免JIT模式 证书 导入证书 删除证书 诊断 多LiveContainer 多开 分身 JIT 启用工具 地址 UDID StikDebug SideJITServer")
            && !czfSettingsSectionMatches("模拟器 32位 emulator")
            && !czfSettingsSectionMatches("外观 界面 动态颜色 深色模式图标 主题色 颜色 色盘 dark mode appearance theme color")
            && !czfSettingsSectionMatches("杂项设置 多任务 更多设置 快捷图标 边框 静默切换App 打开链接 严格隐藏模式 不签名新App 下载 仅Wi-Fi下载 自动安装 Wi-Fi WiFi download")
            && !czfSettingsSectionMatches("通知 清除通知 通知权限 证书到期提醒 首档提前提醒 notification")
            && !czfSettingsSectionMatches("存储管理 数据管理 存储 数据 备份 恢复 定时备份 选择备份 backup storage")
            && !czfSettingsSectionMatches("后台保活 保活 白名单")
            && !czfSettingsSectionMatches("关于 检查更新 更新 SideInstaller Seal 复制安装链接 错误 对照 排查 报错 日志 自检 体检 环境")
            && !czfSettingsSectionMatches("开发者模式 注入 JIT 调试器 证书 导出")
    }

    // 3.8.690（F3）：12 个区先拆到这个子 builder 里再挂过滤门——
    // body 的 Form 只剩两行（3.8.688 体检查超时的教训：表达式
    // 撑大前先拆子 builder）；versionFooter 常驻，不进过滤。
    @ViewBuilder private var czfFilteredSettingsSections: some View {
        // 第九十四版：免JIT/多开/JIT 三节已归并为一节（runModeSection），
        // 搜索关键词取原三串并集（逐词保留），两处关键词表同步。
        if czfSettingsSectionMatches("免JIT模式 证书 导入证书 删除证书 诊断 多LiveContainer 多开 分身 JIT 启用工具 地址 UDID StikDebug SideJITServer") { runModeSection }
        if czfSettingsSectionMatches("模拟器 32位 emulator") { emulatorSection }
        if czfSettingsSectionMatches("外观 界面 动态颜色 深色模式图标 主题色 颜色 色盘 dark mode appearance theme color") { interfaceSection }
        if czfSettingsSectionMatches("杂项设置 多任务 更多设置 快捷图标 边框 静默切换App 打开链接 严格隐藏模式 不签名新App 下载 仅Wi-Fi下载 自动安装 Wi-Fi WiFi download") { miscSection }
        if czfSettingsSectionMatches("通知 清除通知 通知权限 证书到期提醒 首档提前提醒 notification") { notificationSection }
        if czfSettingsSectionMatches("存储管理 数据管理 存储 数据 备份 恢复 定时备份 选择备份 backup storage") { storageSection }
        if czfSettingsSectionMatches("后台保活 保活 白名单") { keepAliveSection }
        if czfSettingsSectionMatches("关于 检查更新 更新 SideInstaller Seal 复制安装链接 错误 对照 排查 报错 日志 自检 体检 环境") { aboutSection }
        if czfSettingsSectionMatches("开发者模式 注入 JIT 调试器 证书 导出") { developerSection }
        // 3.8.694（B1）：12 区全不匹配时补空态文案，只加显示，
        // 不动各区内容与过滤门；保活区尤其只显隐（H-1 不动）。
        if czfNoSettingsSectionMatches {
            Section {
                Text("没有匹配的设置")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // 第九十四版：免JIT / 多开 / JIT 三节归并为一节——三组各带
    // 小标题行与说明小字行（原各节 header/footer 文案挪进来，一
    // 字不改）；每组的显隐条件、每行的键/默认值/动作与归并前逐
    // 字一致，只动排布。跨节联动原样保留：multiLCStatus==2 时
    // 免JIT整组消失、诊断行改在多开组出现（互斥，不是重复）。
    @ViewBuilder private var runModeSection: some View {
        Section {
            // —— 免JIT组（原免JIT节）——
            if sharedModel.multiLCStatus != 2 {
                czfRunGroupTitle("lc.settings.jitLess".loc)
                if !certificateDataFound {
                    Button {
                        Task{ await importCertificate() }
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "square.and.arrow.down", color: LCThemeColor.accent)
                            Text("lc.settings.importCertificate".loc)
                        }
                    }
                } else {
                    Button {
                        Task{ await removeCertificate() }
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "trash", color: .red)
                            Text("lc.settings.removeCertificate".loc)
                        }
                    }
                }
                if store == .AltStore || store == .SideStore {
                    Button {
                        Task{ await importCertificateFromSideStore() }
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "arrow.clockwise", color: LCThemeColor.accent)
                            if certificateDataFound {
                                Text("lc.settings.refreshCertificateFromStore %@".localizeWithFormat(storeName))
                            } else {
                                Text("lc.settings.importCertificateFromStore %@".localizeWithFormat(storeName))
                            }
                        }
                    }
                }

                NavigationLink {
                    LCJITLessDiagnoseView()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "wrench.and.screwdriver", color: .gray)
                        Text("lc.settings.jitlessDiagnose".loc)
                    }
                }
                czfRunGroupDesc("lc.settings.jitLessDesc".loc)
            }

            // —— 多开组（原多开节；原节无 header，小标题用首行同名键）——
            if (store != .Unknown && store != .ADP) || LCUtils.isAppGroupAltStoreLike() {
                czfRunGroupTitle("lc.settings.multiLC".loc)
                NavigationLink {
                    LCMultiLCManagementView()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "apps.iphone", color: LCThemeColor.accent)
                        if sharedModel.multiLCStatus == 0 {
                            Text("lc.settings.multiLC".loc)
                        } else if sharedModel.multiLCStatus == 2 {
                            Text("lc.settings.multiLCIsSecond".loc)
                        }
                    }
                }
                .disabled(sharedModel.multiLCStatus == 2)

                if(sharedModel.multiLCStatus == 2) {
                    NavigationLink {
                        LCJITLessDiagnoseView()
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "wrench.and.screwdriver", color: .gray)
                            Text("lc.settings.jitlessDiagnose".loc)
                        }
                    }
                }
                czfRunGroupDesc("lc.settings.multiLCDesc".loc)
            }

            // —— JIT组（原JIT节）——
            czfRunGroupTitle("JIT")
            if JITEnabler == .SideJITServer || JITEnabler == .JITStreamerEBLegacy {
                HStack {
                    LCSettingsIcon(systemName: "globe", color: LCThemeColor.accent)
                    Text("lc.settings.JitAddress".loc)
                    Spacer()
                    TextField(JITEnabler == .SideJITServer ? "http://x.x.x.x:8080" : "http://[fd00::]:9172", text: $sideJITServerAddress)
                        .multilineTextAlignment(.trailing)
                }
            }
            if JITEnabler == .SideJITServer {
                HStack {
                    LCSettingsIcon(systemName: "iphone", color: .gray)
                    Text("lc.settings.JitUDID".loc)
                    Spacer()
                    TextField("lc.settings.JitUDID".loc, text: $deviceUDID)
                        .multilineTextAlignment(.trailing)
                }
            }
            Picker(selection: $JITEnabler) {
                ForEach(JITEnablerType.allCases) { enablerType in
                    Text(enablerType.displayName).tag(enablerType)
                }
            } label: {
                HStack {
                    LCSettingsIcon(systemName: "bolt.fill", color: .orange)
                    Text("lc.settings.jitEnabler".loc)
                }
            }
            czfRunGroupDesc("lc.settings.JitDesc".loc)
        }
    }

    // 第九十四版：归并节内的小标题行与说明小字行（样式对齐界面
    // 区“说明挪到行下小字”的既有做法）。
    private func czfRunGroupTitle(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func czfRunGroupDesc(_ desc: String) -> some View {
        Text(desc)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private var emulatorSection: some View {
        // 精简（7）：没有 32 位 App 时不显示——选择器里只剩
        // “无”，占一整段没意义；有 32 位 App 时再出现。
        if !sharedModel.arm32EmuApps.isEmpty {
            Section {
                Picker(selection: $selected32BitEmulator) {
                    Text("lc.common.none".loc).tag("")
                    ForEach(sharedModel.arm32EmuApps, id: \.self) { app in
                        Text(app.appInfo.displayName()).tag(app.appInfo.relativeBundlePath ?? "")
                    }
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "cpu", color: .purple)
                        Text("lc.settings.selected32BitEmulator".loc)
                    }
                }
            } header: {
                Text("模拟器")
            } footer: {
                // #16：单 App 优先于全局（LCBootstrap.m:636 先读单 App 的值）
                Text("单 App 设置优先于全局设置")
            }
        }
    }

    /// 第十四版：主题色一行右侧的当前色名（预置名 / 自选 / 默认）。
    private var czfThemeColorDisplayName: String {
        _ = czfThemeColorHex
        if LCThemeColor.customHex() == nil { return "紫罗兰（默认）" }
        return LCThemeColor.effectivePresetName() ?? "自选颜色"
    }

    @ViewBuilder private var interfaceSection: some View {
        // 界面区：说明从 footer 挪到各行下面的小字，
        // 深色图标那行原来没有说明（footer 只讲动态颜色），
        // 现在补上“横幅用 App 的深色图标”，两行说明各对各行。
        Section{
            Toggle(isOn: $dynamicColors) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        LCSettingsIcon(systemName: "paintpalette.fill", color: .purple)
                        Text("lc.settings.dynamicColors".loc)
                    }
                    Text("lc.settings.dynamicColors.desc".loc)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if #available(iOS 18.0, *) {
                Toggle(isOn: $darkModeIcon) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            LCSettingsIcon(systemName: "moon.fill", color: .indigo)
                            Text("lc.settings.darkModeIcon".loc)
                        }
                        Text("App 横幅用 App 的深色图标")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                // 第三十二版（兼容性）：低系统上这一行原来整行
                // 消失，用户以为深色图标功能丢了；同位置改显说明
                // 行（与本段其他行同款式：图标 + 标题 + 行下小
                // 字，图标转灰），系统版本取本机真实值动态拼、
                // 不写死。只加呈现，18.0 门控与功能判定一字不动。
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        LCSettingsIcon(systemName: "moon.fill", color: .gray)
                        Text("lc.settings.darkModeIcon".loc)
                    }
                    Text("深色图标需要 iOS 18 及以上系统，当前系统为 iOS \(UIDevice.current.systemVersion)，本机暂不可用")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            // 第十四版：外观组末尾追加「主题色」入口（色盘页
            // LCThemeColorView）。只追加，不动上面现有两行。
            NavigationLink {
                LCThemeColorView()
            } label: {
                HStack {
                    LCSettingsIcon(systemName: "paintbrush.fill", color: LCThemeColor.accent)
                    Text("主题色")
                    Spacer()
                    Circle()
                        .fill(LCThemeColor.accent)
                        .frame(width: 22, height: 22)
                    Text(czfThemeColorDisplayName)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("lc.settings.interface".loc)
        }
    }

    // 第八十八版（化繁为简）：原「下载」段（仅 Wi-Fi 下载 /
    // 下载后自动安装 2 个开关）已并入杂项段「更多设置」折叠
    // 组（见 miscSection），本段删除；两开关本体与绑定键逐字
    // 未动，搜索关键词已并入杂项段关键词表（两处同步）。

    @ViewBuilder private var miscSection: some View {
        // 杂项区：原来 5 个开关各占一个 Section、每段带一段
        // footer 说明，竖着占 5 段；并成一段，说明挪到各行
        // 下面的小字，意思一句不少。“清除通知”原来也单独
        // 占一段，顺手并进这一段的末尾。#20：严格隐藏那行
        // 锁定状态下也显示（置灰并注明需先解锁），不再消失。
        // 3.8.450（用户 23:40 令“杂项改成杂项设置，折叠起来只
        // 显示多任务一个”）：段名改“杂项设置”，5 个开关收进
        // “更多设置”折叠组默认合上，只留多任务一行；多任务
        // 仍是直达链接，点进多任务设置页。
        Section{
            // 多任务：折叠后唯一可见的一行，直达多任务设置页。
            // 精简（7）：多任务设置原来单独占一段（一个链接 +
            // 一段 footer），并进杂项当一行，说明挪到行下小字。
            if #available(iOS 16.1, *) {
                NavigationLink {
                    LCMultitaskSettingView()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            LCSettingsIcon(systemName: "rectangle.stack", color: .purple)
                            Text("lc.appBanner.multitask".loc)
                        }
                        Text("lc.settings.multitaskDesc".loc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                // 第二十八版（兼容性）：低系统上这一行原来整行
                // 消失，用户以为多任务功能丢了；同位置改显说明
                // 行（与本段其他行同款式：图标 + 标题 + 行下小
                // 字），系统版本取本机真实值动态拼、不写死。
                // 只加呈现，16.1 门控与功能判定一字不动。
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        LCSettingsIcon(systemName: "rectangle.stack", color: .gray)
                        Text("lc.appBanner.multitask".loc)
                    }
                    Text("多任务需要 iOS 16.1 及以上系统，当前系统为 iOS \(UIDevice.current.systemVersion)，本机暂不可用")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            // 3.8.690（F3）：搜索时强制展开——要搜的 5 个开关都在这
            // 个折叠组里，组不展开搜到了也看不见；有查询字时 get
            // 恒真，搜完恢复手动展开态。
            DisclosureGroup("更多设置", isExpanded: Binding(
                get: { czfMiscExpanded || !czfSearchText.trimmingCharacters(in: .whitespaces).isEmpty },
                set: { czfMiscExpanded = $0 }
            )) {
                Toggle(isOn: $frameShortIcon) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            LCSettingsIcon(systemName: "plus.app", color: .green)
                            Text("lc.settings.FrameIcon".loc)
                        }
                        Text("lc.settings.FrameIconDesc".loc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $silentSwitchApp) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            LCSettingsIcon(systemName: "eye.slash", color: .gray)
                            Text("lc.settings.silentSwitchApp".loc)
                        }
                        Text("lc.settings.silentSwitchAppDesc".loc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $silentOpenWebPage) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            LCSettingsIcon(systemName: "globe", color: .teal)
                            Text("lc.settings.silentOpenWebPage".loc)
                        }
                        Text("lc.settings.silentOpenWebPageDesc".loc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                // #20：锁定状态下也显示该行（置灰并注明需先解锁），
                // 否则重新锁定后开关消失、无法关掉已开启的严格隐藏。
                Toggle(isOn: $strictHiding) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            LCSettingsIcon(systemName: "hand.raised.fill", color: .red)
                            Text("lc.settings.strictHiding".loc)
                        }
                        Text("lc.settings.strictHidingDesc".loc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if !sharedModel.isHiddenAppUnlocked {
                            Text("需先解锁隐藏 App 才能更改")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(!sharedModel.isHiddenAppUnlocked)
                Toggle(isOn: $dontSignApp) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            LCSettingsIcon(systemName: "signature", color: .orange)
                            Text("lc.settings.dontSign".loc)
                        }
                        Text("lc.settings.dontSignDesc".loc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                // 第八十八版（化繁为简）：下载段原来单独占一段
                // （只有 2 个开关），并进这个折叠组——两个开关
                // 本就是设一次很少再动的低频项。Toggle 本体、
                // 绑定键（CZFDownloadWiFiOnly/CZFDownloadAutoInstall）
                // 与说明文案逐字未动，只是换了摆放位置；原下载
                // 段的搜索关键词已并入杂项段关键词（两处表同步），
                // 搜“下载/Wi-Fi/自动安装”照样定位到本段、折叠组
                // 搜索时自动展开。
                Toggle(isOn: $czfDownloadWiFiOnly) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            LCSettingsIcon(systemName: "wifi", color: LCThemeColor.accent)
                            Text("lc.settings.downloadWiFiOnly".loc)
                        }
                        Text("lc.settings.downloadWiFiOnly.desc".loc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $czfDownloadAutoInstall) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            LCSettingsIcon(systemName: "square.and.arrow.down", color: .green)
                            Text("lc.settings.downloadAutoInstall".loc)
                        }
                        Text("lc.settings.downloadAutoInstall.desc".loc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("杂项设置")
        }
    }

    // 设置页整齐化（3.8.440，用户 12:49 令“太乱”）：杂项
    // 原来 8 行混在一起（5 个开关 + 清除通知 + 通知权限 +
    // 多任务），一屏装不下、看着像杂物堆。通知两行单拎
    // 出来成段，杂项只剩 App 行为开关 + 多任务。
    @ViewBuilder private var notificationSection: some View {
        Section {
            Button {
                clearNotifications()
            } label: {
                HStack {
                    LCSettingsIcon(systemName: "bell.slash.fill", color: .red)
                    Text("lc.settings.clearNotifications".loc)
                }
            }
            // 通知权限行：状态从系统实时读；未申请点一下
            // 直接申请，已拒绝点一下跳系统设置，已开启不
            // 显示按钮。从系统设置回来时刷新一次状态。
            HStack {
                LCSettingsIcon(systemName: "bell.fill", color: .orange)
                Text("通知权限")
                Spacer()
                Text(notificationAuthText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                // 第三批低 #44：临时授权时再点“开启”无变化（已是
                // 临时授权，再申请也不会变），改成“去设置”，让
                // 用户去系统设置改；只有未申请时才显示“开启”。
                if notificationAuthStatus == .notDetermined {
                    Button("开启") {
                        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
                            refreshNotificationAuth()
                        }
                    }
                    .buttonStyle(.borderless)
                } else if notificationAuthStatus == .denied || notificationAuthStatus == .provisional || notificationAuthStatus == .ephemeral {
                    Button("去设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .buttonStyle(.borderless)
                }
            }
            // 3.8.639（UI 打磨）：证书到期提醒说明行——首档 / 1 天 /
            // 当天 09:00 各推一条；3.8.658（F1）：首档天数可调，
            // 下面 Picker 改档位，文案跟当前档位走（首档=1 时
            // 不重复写两遍 1 天）。改档位后当场不重排，下次进
            // App 列表才按新档位排，行文案写明。
            HStack {
                LCSettingsIcon(systemName: "bell.badge", color: .orange)
                Text("证书到期提醒")
                Spacer()
                Text(czfExpiryRemindFirstDays == 1 ? "到期前 1 天 / 当天 09:00" : "到期前 \(czfExpiryRemindFirstDays) 天 / 1 天 / 当天 09:00")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            // 3.8.658（F1）：首档提前天数 Picker——默认 3 天；
            // Int 天数，不存 Date（第十轮教训）。
            Picker(selection: $czfExpiryRemindFirstDays) {
                ForEach(CZFExpiryReminder.firstDaysOptions, id: \.self) { days in
                    Text("\(days) 天").tag(days)
                }
            } label: {
                HStack {
                    LCSettingsIcon(systemName: "calendar.badge.clock", color: .orange)
                    Text("首档提前提醒")
                }
            }
            .pickerStyle(.menu)
            Text("改动后下次进入 App 列表时按新档位重排提醒")
                .font(.footnote)
                .foregroundStyle(.secondary)
            .onAppear { refreshNotificationAuth() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                refreshNotificationAuth()
            }
        } header: {
            Text("通知")
        }
    }

    @ViewBuilder private var storageSection: some View {
        // 第八十八版（化繁为简）：本段原来没有段名，两行链接
        // 裸夹在通知段与保活段之间、看着像通知段的尾巴；补
        // 段名「存储与数据」把分组边界立起来。两行链接本体、
        // 目标页与显隐条件逐字未动，只加段名。
        Section {
            if sharedModel.multiLCStatus != 2 {
                NavigationLink {
                    LCStorageManagementView()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "externaldrive.fill", color: LCThemeColor.accent)
                        Text("lc.settings.storageManagement".loc)
                    }
                }
            }
            NavigationLink {
                LCDataManagementView()
            } label: {
                HStack {
                    LCSettingsIcon(systemName: "folder.fill", color: .green)
                    Text("lc.settings.dataManagement".loc)
                }
            }
        } header: {
            Text("存储与数据")
        }
    }

    @ViewBuilder private var keepAliveSection: some View {
        Section(header: Text("后台保活"), footer: Text("总开关：关掉后所有 App 都不保活。单 App 页可单独设置保活白名单（只有名单里的 App 保活）；改完需重开 App 生效。")) {
            Toggle(isOn: $keepAliveEnabled) {
                HStack {
                    LCSettingsIcon(systemName: "heart.fill", color: .red)
                    Text("保活（无声音频）")
                }
            }
            .onChange(of: keepAliveEnabled) { newValue in
                // R-10：写键 + 同步 + 刷新走共用 setKeepAlive。
                Self.setKeepAlive(newValue)
            }
            .onAppear {
                // R-10：同款（进页补齐/更新一次）。
                Self.setKeepAlive(keepAliveEnabled)
            }
        }
    }



    // 第八十七版：宿主签名到期读取——与 LCEnvironmentCheckView 的
    // hostExpiry 项同一读法（Bundle.main 的 embedded.mobileprovision
    // 交 CZFSignatureExpiryReader.expiryInfo 解析 ExpirationDate）；
    // 读不到就保持 nil，横幅整条不出现、不猜不报错。
    private func czfRefreshHostExpiry() {
        guard let provisionPath = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let date = CZFSignatureExpiryReader.expiryInfo(inFile: provisionPath).date else {
            czfHostExpiryDate = nil
            return
        }
        czfHostExpiryDate = date
    }

    // 剩余天数与 CZFSignatureExpiry.daysLeft 同式：起止都取当天
    // 零点（自然日口径，不是满 24 小时）。
    private var czfHostExpiryDaysLeft: Int? {
        guard let date = czfHostExpiryDate else { return nil }
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: date)).day
    }

    // 日期文案与 CZFSignatureExpiry.dateText 同格式（M月d日）。
    private func czfHostExpiryDateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        return formatter.string(from: date)
    }

    private func czfHostExpiryBannerTitle(daysLeft: Int) -> String {
        if daysLeft < 0 { return "宿主签名已过期" }
        if daysLeft == 0 { return "宿主签名今天到期" }
        return "宿主签名快到期"
    }

    private func czfHostExpiryBannerSubtitle(daysLeft: Int, dateText: String) -> String {
        if daysLeft < 0 { return "已过期 \(-daysLeft) 天（\(dateText)到期），点这里看处理办法" }
        if daysLeft == 0 { return "今天到期（\(dateText)），过期后 App 打不开，点这里看处理办法" }
        return "还剩 \(daysLeft) 天（\(dateText)到期），点这里看处理办法"
    }

    // 第八十七版：提醒横幅——只在距到期 ≤7 天（自然日）且没被
    // 关掉本次时渲染；点行跳环境自检（与关于段同款 Navigation-
    // Link 直推 LCEnvironmentCheckView，不新造路由）；已过期
    // 红字+红图标更醒目。没风险/已关闭/读不到时整段不渲染。
    @ViewBuilder private var czfHostExpiryBannerSection: some View {
        if let expiryDate = czfHostExpiryDate,
           let daysLeft = czfHostExpiryDaysLeft,
           daysLeft <= 7,
           czfHostExpiryDismissedFor != expiryDate.timeIntervalSince1970 {
            Section {
                NavigationLink {
                    LCEnvironmentCheckView()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "exclamationmark.triangle.fill", color: daysLeft < 0 ? .red : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(czfHostExpiryBannerTitle(daysLeft: daysLeft))
                                .foregroundStyle(daysLeft < 0 ? Color.red : Color.primary)
                            Text(czfHostExpiryBannerSubtitle(daysLeft: daysLeft, dateText: czfHostExpiryDateText(expiryDate)))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Button {
                    czfHostExpiryDismissedFor = expiryDate.timeIntervalSince1970
                } label: {
                    Text("关闭本次提醒")
                        .font(.footnote)
                }
            }
        }
    }

    @ViewBuilder private var aboutSection: some View {
        Section {
            // 3.8.456（用户 21:34 令“关于作者隐藏到更新里面”）：
            // 关于段平时只显示“检查更新”一行；点检查更新后有新版
            // 时，下面两行跳转按钮一起出现，没新版时不显示。
            // 3.8.450：三条作者链接已搬到版本页脚（点版本号出 sheet）。
            Button {
                startUpdateCheck()
            } label: {
                HStack {
                    LCSettingsIcon(systemName: "arrow.down.circle", color: LCThemeColor.accent)
                    Text("检查更新")
                    Spacer()
                    Text(updateStatusText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    // 第八十五版：有新版小红点——updateInfo 非空
                    //（静默命中预填或手动查到）就亮，升完/无新版
                    // 自然不亮；只加呈现，不动检查与跳转行为。
                    if updateInfo != nil {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 8, height: 8)
                    }
                }
            }
            .disabled(updateChecking)
            if updateInfo != nil {
                // 第八十三版：先小字显示这版的更新说明（release 正文
                // 的 Message 行，CZFUpdateCheck 已截好长度），再是下面
                // 三个更新入口；没有说明就不显示这一行。
                if let updateMessage = updateInfo?.message, !updateMessage.isEmpty {
                    Text(updateMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                Button {
                    openSideInstallerInstall()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "arrow.clockwise.circle", color: .green)
                        Text("去 SideInstaller 更新")
                    }
                }
                Button {
                    openSealInstall()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "arrow.clockwise.circle", color: .green)
                        Text("去 Seal 更新")
                    }
                }
                Button {
                    copyInstallLink()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "doc.on.doc", color: LCThemeColor.accent)
                        Text("复制安装链接")
                    }
                }
                Text("点更新会跳到 SideInstaller 🅥 下载安装，安装时会关闭 LiveContainer，装好后重新打开；更新前建议先在数据管理里备份一次。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                // 3.8.450：三条作者链接搬到版本页脚——点“解剖自我 🅥
                // LiveContainer 版本号”弹出作者 sheet，不再藏在更新里。
            }
            // 第八十八版（化繁为简）：错误对照 / 导出日志 /
            // 环境自检三件排障工具原来平铺在关于段（3 行 + 1 行
            // 说明文字），收进二级页「排障工具」，关于段只剩
            // 检查更新与这一行入口。三件工具本体在下面
            // CZFSettingsTroubleshootView 里逐字保留（目标页、
            // 导出动作与分享口径全未动）；关于段搜索关键词仍
            // 保留错误/日志/自检等词，搜得到本段、点一行就进。
            NavigationLink {
                CZFSettingsTroubleshootView()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        LCSettingsIcon(systemName: "cross.case", color: LCThemeColor.accent)
                        Text("排障工具")
                    }
                    Text("错误对照、导出日志、环境自检")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("lc.settings.about".loc)
        } footer: {
            Text("lc.settings.warning".loc)
        }
    }

    @ViewBuilder private var versionFooter: some View {
        // 3.8.322 液体化繁为简：VStack + systemGroupedBackground
        // 是多余的——Form 本来就是分组底色，再套一层没意义；
        // 只留文字，居中、灰字、点 5 下进开发者模式，一字不动。
        // 3.8.450：单击出作者 sheet（三条作者链接搬到这里），5 下
        // 进开发者模式——单击等 0.35 秒确认不是连点，免得 sheet
        // 弹出来挡住后 4 下；5 下连点直接进开发者模式不出 sheet。
        Text(LCUtils.getVersionInfo())
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .onTapGesture {
                czfVersionTapCount += 1
                czfVersionTapWorkItem?.cancel()
                if czfVersionTapCount >= 5 {
                    czfVersionTapCount = 0
                    czfVersionTapWorkItem = nil
                    sharedModel.developerMode = true
                } else {
                    let workItem = DispatchWorkItem {
                        czfVersionTapCount = 0
                        czfShowAuthorSheet = true
                    }
                    czfVersionTapWorkItem = workItem
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
                }
            }
            // 第三批低 #57：点 5 下进开发者模式没有无障碍入口，
            // VoiceOver 用户无法触发，补一个 accessibilityAction。
            .accessibilityAction {
                sharedModel.developerMode = true
            }
            .listRowInsets(EdgeInsets())
            .sheet(isPresented: $czfShowAuthorSheet) {
                czfAuthorSheet
            }
    }

    @ViewBuilder private var czfAuthorSheet: some View {
        // 3.8.450：作者信息 sheet——点版本页脚弹出，三条链接
        // 原样从 aboutSection 的“关于作者”搬过来。
        NavigationView {
            List {
                Button {
                    openGitHub()
                } label: {
                    HStack {
                        // 图标圆角（UI 换新第二版）：原写死 7，不在
                        // LCTheme 刻度上；30pt 图标对齐 Radius.s(8)。
                        Image("GitHub")
                            .resizable()
                            .frame(width: LCTheme.IconSize.settings, height: LCTheme.IconSize.settings)
                            .clipShape(RoundedRectangle(cornerRadius: LCTheme.Radius.s))
                        Text("LiveContainer/LiveContainer")
                    }
                }
                Button {
                    openTwitter()
                } label: {
                    HStack {
                        Image("Twitter")
                            .resizable()
                            .frame(width: LCTheme.IconSize.settings, height: LCTheme.IconSize.settings)
                            .clipShape(RoundedRectangle(cornerRadius: LCTheme.Radius.s))
                        Text("khanhduytran0")
                    }
                }
                Button {
                    openGitHub2()
                } label: {
                    HStack {
                        Image("GitHub")
                            .resizable()
                            .frame(width: LCTheme.IconSize.settings, height: LCTheme.IconSize.settings)
                            .clipShape(RoundedRectangle(cornerRadius: LCTheme.Radius.s))
                        Text("Huge_Black")
                    }
                }
            }
            .navigationTitle("关于作者")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") {
                        czfShowAuthorSheet = false
                    }
                }
            }
        }
    }

    @ViewBuilder private var developerSection: some View {
        if sharedModel.developerMode {
            Section {
                // 第三批低 #43：退出开发者模式的开关。开着表示
                // 正在开发者模式，关掉即退出（本区随之收起）。
                Toggle(isOn: $sharedModel.developerMode) {
                    HStack {
                        LCSettingsIcon(systemName: "wrench.fill", color: .gray)
                        Text("开发者模式")
                    }
                }
                Toggle(isOn: $injectToLCItelf) {
                    HStack {
                        LCSettingsIcon(systemName: "wrench.and.screwdriver", color: .gray)
                        Text("lc.settings.injectLCItself".loc)
                    }
                }
                Toggle(isOn: $ignoreJITOnLaunch) {
                    HStack {
                        LCSettingsIcon(systemName: "bolt.slash.fill", color: .orange)
                        Text("lc.settings.ignoreJITOnLaunch".loc)
                    }
                }
                Toggle(isOn: $keepSelectedWhenQuit) {
                    HStack {
                        LCSettingsIcon(systemName: "pin.fill", color: LCThemeColor.accent)
                        Text("lc.settings.keepSelectedAppOnQuit".loc)
                    }
                }
                Toggle(isOn: $waitForDebugger) {
                    HStack {
                        LCSettingsIcon(systemName: "eye.fill", color: .gray)
                        Text("lc.settings.waitForDebugger".loc)
                    }
                }
                Toggle(isOn: $sharePrivateDataWithLiveProcess) {
                    HStack {
                        LCSettingsIcon(systemName: "lock.fill", color: .red)
                        Text("lc.settings.allowPrivateDataAccess".loc)
                    }
                }
                Button {
                    export()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "key.fill", color: LCThemeColor.accent)
                        Text("lc.settings.exportCert".loc)
                    }
                }
                Button {
                    exportDyld()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "doc.fill", color: .gray)
                        Text("lc.settings.exportDyld".loc)
                    }
                }
                Button {
                    Task { await nukeSideStore() }
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "trash", color: .red)
                        Text("lc.settings.nukeSideStore".loc)
                    }
                }
                Button {
                    exportMainBundle()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "doc.on.doc", color: LCThemeColor.accent)
                        Text("lc.settings.exportMainBundle".loc)
                    }
                }
                Button {
                    resetSymbolOffsets()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "arrow.clockwise", color: .orange)
                        Text("lc.settings.resetSymbolOffsets".loc)
                    }
                }
                // FLEX 行原来是没装也显示、只是置灰点不动；
                // 没装 FLEX 的机器上这行永远用不上，改成没装
                // 就不显示这行，有装才出现。注意：只是这一行
                // 隐藏，开发者区其他按钮不受影响。
                if NSClassFromString("FLEXManager") != nil {
                    Button {
                        presentFLEXOverlay()
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "magnifyingglass", color: .purple)
                            Text("lc.settings.showFlexOverlay".loc)
                        }
                    }
                }
            } header: {
                Text("lc.settings.developerSettings".loc)
            } footer: {
                Text("lc.settings.injectLCItselfDesc".loc)
            }
        }
    }
    
    // 保活开关同步：开 → 把内置保活 dylib 放入全局 Tweaks 根目录并签名（没签名游客进程加载不了）；
    // 关 → 移出。onAppear 时也会调用一次，补齐/更新文件。
    // 静态版供 App 启动时同步：只靠设置页 onAppear 的话，
    // 重装后用户不打开设置页、保活就一直没部署。
    // 设置页不再强制重签：走 forceSign: false + 按 Team 分键
    // 指纹表（见静态版注释），已验且队没换就跳过。
    func syncKeepAliveTweak(enabled: Bool) {
        Self.syncKeepAliveTweak(enabled: enabled, forceSign: false)
    }

    // R-10：保活总开关三处共用——写键 + 同步 dylib + 刷新保活。
    // 设置页 Toggle、Dock 快捷行按钮、保活快捷页 Toggle 三处只调
    // 它，不再各写一遍（开关本身仍是各处的 @AppStorage，同一把
    // 键，写 UserDefaults 即同步到三处）。
    static func setKeepAlive(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "LCKeepAliveEnabled")
        syncKeepAliveTweak(enabled: enabled, forceSign: false)
        CZFHostKeepAlive.shared.refresh()
    }

    static func syncKeepAliveTweak(enabled: Bool, forceSign: Bool) {
        let fm = FileManager.default
        guard let src = Bundle.main.url(forResource: "CZFKeepAlive", withExtension: "dylib") else { return }
        var copied = false
        for folder in [LCPath.tweakPath, LCPath.lcGroupTweakPath] {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let dest = folder.appendingPathComponent("CZFKeepAlive.dylib")
            if enabled {
                // 同手势插件部署：比内容不比大小，防同体积新构建部署不出去
                let srcData = try? Data(contentsOf: src)
                let destData = try? Data(contentsOf: dest)
                if destData != srcData {
                    // 3.8.525（L52）：先拷到临时文件、再换位——原来先删
                    // 旧 dylib 再拷新，拷失败（磁盘满）时旧的已没了、
                    // 保活 dylib 失效，游客保活悄悄停掉（与
                    // CZFVPNManager.syncProxyTweak 的 L51-14 同款）。
                    // 临时文件拷失败时旧 dylib 原样保留；换位是同目录
                    // move，拷成功后基本不会失败，失败也清临时文件。
                    let tmpDest = dest.appendingPathExtension("czf-tmp")
                    try? fm.removeItem(at: tmpDest)
                    if (try? fm.copyItem(at: src, to: tmpDest)) != nil {
                        try? fm.removeItem(at: dest)
                        if (try? fm.moveItem(at: tmpDest, to: dest)) != nil {
                            copied = true
                        } else {
                            try? fm.removeItem(at: tmpDest)
                        }
                    }
                }
            } else {
                try? fm.removeItem(at: dest)
            }
        }
        if enabled {
            // 签名决策（forceSign: false 时走指纹表，不再逢来必签）：
            // forceSign=true（旧强制路）或刚拷了新文件 → force:true
            // 实签（新文件必须签，in-run 已验集不能挡它）；
            // forceSign=false 且文件未变 → force:false，交给
            // signTweaksImpl 的按 Team 分键指纹表
            // （LCVerifiedTweakFingerprints_<teamId>_v2，文件
            // 大小+修改时间）：只有当前 Team 的指纹对上才跳过，
            // 队换/指纹缺失/Team 取不到一律实签并记到当前 Team
            // 的表里。绝不用通用验签当本 Team 签过（见
            // signTweaksImpl 注释）；启动同步同函数受益：队换后
            // 文件未变也会重签（旧队残留自愈），已验且未变时
            // 仍跳过，不拖启动。
            let force = forceSign || copied
            Task {
                try? await LCUtils.signTweaks(tweakFolderUrl: LCPath.tweakPath, force: force)
                try? await LCUtils.signTweaks(tweakFolderUrl: LCPath.lcGroupTweakPath, force: force)
            }
        }
    }

    /// 启动同步保活：读开关（没存过 = 默认开），部署/移除
    /// dylib。App 启动即做，不等用户打开设置页
    static func syncKeepAliveAtLaunch() {
        let enabled = UserDefaults.standard.object(forKey: "LCKeepAliveEnabled") as? Bool ?? true
        syncKeepAliveTweak(enabled: enabled, forceSign: false)
    }

    func openGitHub() {
        UIApplication.shared.open(URL(string: "https://github.com/LiveContainer/LiveContainer")!)
    }

    func openGitHub2() {
        UIApplication.shared.open(URL(string: "https://github.com/hugeBlack")!)
    }

    func openTwitter() {
        UIApplication.shared.open(URL(string: "https://twitter.com/khanhduytran0")!)
    }

    func clearNotifications() {
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.removeAllDeliveredNotifications()
        // 3.8.643（B3）：只清非到期提醒的待发——原来 removeAllPending
        // 把 CZFExpiry- 三档到期提醒一并清掉，之后要等下次进 App 列表
        // （czfRefreshSignatureExpiry 重排）才恢复，中间证书到期就
        // 没提醒了。到期提醒按前缀保留，其余待发（批量安装完成通知等）
        // 照常清除，行为不变。
        notificationCenter.getPendingNotificationRequests { pending in
            let ids = pending.map(\.identifier).filter { !$0.hasPrefix("CZFExpiry-") }
            guard !ids.isEmpty else { return }
            notificationCenter.removePendingNotificationRequests(withIdentifiers: ids)
        }
        if #available(iOS 16.0, *) {
            notificationCenter.setBadgeCount(0)
        } else {
            UIApplication.shared.applicationIconBadgeNumber = 0
        }
        successInfo = "通知已清除"
        successShow = true
    }

    func export() {
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        var failures: [String] = []

        // 1. Copy embedded.mobileprovision from the main bundle to Documents
        if let embeddedURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") {
            let destinationURL = documentsURL.appendingPathComponent("embedded.mobileprovision")
            do {
                // #21：写前先删已存在的目标文件，否则第二次导出 copyItem 必抛错
                if fileManager.fileExists(atPath: destinationURL.path) {
                    try fileManager.removeItem(at: destinationURL)
                }
                try fileManager.copyItem(at: embeddedURL, to: destinationURL)
                print("Successfully copied embedded.mobileprovision to Documents.")
            } catch {
                print("Error copying embedded.mobileprovision: \(error)")
                failures.append("签名描述文件复制失败：\(error.localizedDescription)")
            }
        } else {
            print("embedded.mobileprovision not found in the main bundle.")
            failures.append("没找到签名描述文件（embedded.mobileprovision）")
        }

        // 2. Read "certData" from UserDefaults and save to cert.p12 in Documents
        if let certData = LCUtils.certificateData() {
            let certFileURL = documentsURL.appendingPathComponent("cert.p12")
            do {
                try certData.write(to: certFileURL)
                print("Successfully wrote certData to cert.p12 in Documents.")
            } catch {
                print("Error writing certData to cert.p12: \(error)")
                failures.append("证书文件（cert.p12）写入失败：\(error.localizedDescription)")
            }
        } else {
            print("certData not found in UserDefaults.")
            failures.append("证书数据未找到")
        }

        // 3. Read "certPassword" from UserDefaults and save to pass.txt in Documents
        if let certPassword = LCSharedUtils.certificatePassword() {
            let passwordFileURL = documentsURL.appendingPathComponent("pass.txt")
            do {
                try certPassword.write(to: passwordFileURL, atomically: true, encoding: .utf8)
                print("Successfully wrote certPassword to pass.txt in Documents.")
            } catch {
                print("Error writing certPassword to pass.txt: \(error)")
                failures.append("密码文件（pass.txt）写入失败：\(error.localizedDescription)")
            }
        } else {
            print("certPassword not found in UserDefaults.")
            failures.append("证书密码未找到")
        }

        if failures.isEmpty {
            successInfo = "证书已导出到文稿（Documents）"
            successShow = true
        } else {
            errorInfo = failures.joined(separator: "\n")
            errorShow = true
        }
    }
    
    func exportMainBundle() {
        let url = Bundle.main.bundleURL
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        do {
            let destinationURL = documentsURL.appendingPathComponent(url.lastPathComponent)
            // #21：写前先删已存在的目标文件，否则第二次导出 copyItem 必抛错
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.copyItem(at: url, to: destinationURL)
            print("Successfully copied main bundle to Documents.")
            successInfo = "主包已导出到文稿（Documents）"
            successShow = true
        } catch {
            print("Error copying main bundle \(error)")
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }

    func resetSymbolOffsets() {
        LCUtils.appGroupUserDefault.removeObject(forKey: "symbolOffsetCache")
        successInfo = "符号偏移已重置"
        successShow = true
    }
    
    func presentFLEXOverlay() {
        let manager = (NSClassFromString("FLEXManager") as? NSObject.Type)?.perform(NSSelectorFromString("sharedManager"))
            .takeUnretainedValue() as? NSObject
        manager?.perform(NSSelectorFromString("showExplorer"))
    }
    
    func importCertificate() async {
        guard let doImport = await certificateImportAlert.open(), doImport else {
            return
        }
        // 3.8.590（L122）：等上一个确认框消失完再弹文件选择器——
        // 上一个框的消失动画（约 0.35 秒）还没跑完时 root 上仍挂着它，
        // DocModifier 的 czfIdleRootViewController 见 root 正忙就直接
        // 丢掉本次 present、把 isPresented 置回 false，而 open() 的
        // continuation 只有弹出来的框调 close() 才能恢复——框没出来
        // = Task 永挂、导入悄悄卡死。500ms > 动画时长，够它消失完。
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard let certificateURL = await certificateImportFileAlert.open() else {
            return
        }
        // 3.8.590（L122）：同款——等文件选择器消失完再弹密码输入框，
        // 否则 TextFieldAlertModifier 同样以 root 正忙丢掉、Task 永挂。
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard let certificatePassword = await certificateImportPasswordAlert.open() else {
            return
        }
        let certificateData : Data
        do {
            certificateData = try Data(contentsOf: certificateURL)
        } catch {
            // 3.8.516（L40）：本函数从按钮的裸 Task 调来、不在
            // 主 actor 上（L32/L38/L39 同款：Swift 5 语言模式下
            // Button 的 @escaping action 不继承 body 的 @MainActor），
            // errorInfo/errorShow 是 @State，离主线程写报
            // Publishing changes、报错弹窗可能不弹；回主线程再写。
            // 第十八版（导入失败细分）：读证书文件失败走
            // czfFriendlyError 分类（文件不存在/空间不足给人话，
            // 余者仍是原 localizedDescription）；只改呈现。
            await MainActor.run {
                errorInfo = LCUtils.czfFriendlyError(error)
                errorShow = true
            }
            return
        }

        guard let _ = LCUtils.getCertTeamId(withKeyData: certificateData, password: certificatePassword) else {
            await MainActor.run {
                errorInfo = "lc.settings.invalidCertError".loc
                errorShow = true
            }
            return
        }

        LCUtils.appGroupUserDefault.set(certificateData, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(certificatePassword, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(NSDate.now, forKey: "LCCertificateUpdateDate")
        // 3.8.516（L40）：同上，certificateDataFound 是 @State。
        await MainActor.run {
            certificateDataFound = true
        }
        // 证书换了团队：内存里“已验过”的插件夹要作废，否则同进程
        // 内下次启动直接短路跳过重签，插件留着旧团队签名、游客里
        // dlopen 报签名无效（直到重启 App 才自愈）。
        LCUtils.czfInvalidateVerifiedTweakFolders()

        UserDefaults.standard.set(LCSharedUtils.appGroupID(), forKey: "LCAppGroupID")
    }
    
    func importCertificateFromSideStore() async {
        if UserDefaults.sideStoreExist() {
            if let ans = await certificateImportFromBuiltInSideStoreAlert.open(), ans {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrAccount as String: "signingCertificate",
                    kSecReturnData as String: true,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                    kSecAttrService as String: "com.kdt.livecontainer",
                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
                ]
                
                var item: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &item)
                
                guard status == errSecSuccess else {
                    if status == errSecItemNotFound {
                        // 3.8.516（L40）：本函数从按钮的裸 Task 调来、
                        // 不在主 actor 上（L40-1 同款），errorInfo/
                        // errorShow 是 @State，回主线程再写。
                        await MainActor.run {
                            errorInfo = "lc.settings.importCertFromBuiltinSideStore.certNotFounndErr".loc
                            errorShow = true
                        }
                    } else {
                        await MainActor.run {
                            errorInfo = "读取钥匙串失败：\(status)"
                            errorShow = true
                        }
                    }
                    return
                }
                
                guard let data = item as? Data else {
                    await MainActor.run {
                        errorInfo = "证书数据解码失败"
                        errorShow = true
                    }
                    return
                }
                
                let passwordQuery: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrAccount as String: "signingCertificatePassword",
                    kSecReturnData as String: true,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                    kSecAttrService as String: "com.kdt.livecontainer",
                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
                ]
                
                var passwordItem: CFTypeRef?
                let passwordStatus = SecItemCopyMatching(passwordQuery as CFDictionary, &passwordItem)
                var password = ""
                if passwordStatus == errSecSuccess,
                   let passwordData = passwordItem as? Data,
                   let pwd = String(data: passwordData, encoding: .utf8) {
                    password = pwd
                }
                
                onSideStoreCertificateCallback(certificateData: data, password: password)
                
                return
            }
        }
        
        let storeScheme : String
        if store == .AltStore {
            storeScheme = "altstore-classic"
        } else {
            storeScheme = "sidestore"
        }
        
        guard let url = URL(string: "\(storeScheme.lowercased())://certificate?callback_template=livecontainer%3A%2F%2Fcertificate%3Fcert%3D%24%28BASE64_CERT%29%26password%3D%24%28PASSWORD%29") else {
            // 3.8.528（L55）：本函数从按钮的裸 Task 调来、不在主
            // actor 上（L40 同款），@State 写回主线程再写；这
            // 个 URL 是常量、实际走不到这支，顺手与同函数其余
            // 路口径一致。
            await MainActor.run {
                errorInfo = "证书导入链接生成失败"
                errorShow = true
            }
            return
        }
        // 商店 App 没装时 open 回 false，原来静默无事、用户以为点了没反应。
        let opened = await UIApplication.shared.open(url)
        if !opened {
            // 3.8.516（L40）：同上，@State 写回主线程再写。
            await MainActor.run {
                errorInfo = "没能打开 \(storeName)，请确认它已安装"
                errorShow = true
            }
        }
    }
    func onSideStoreCertificateCallback(certificateData: Data, password: String) {
        // 与文件导入同款校验：证书坏了或密码不对就别存，否则静默存下、
        // 签名时才报错，用户根本不知道是导入这步坏的。钥匙串那路密
        // 码读不到时传的是 ""，错密码同样在这里拦住。
        guard LCUtils.getCertTeamId(withKeyData: certificateData, password: password) != nil else {
            // 3.8.516（L40）：本回调两路调用方——商店导入的裸 Task
            //（离主线程）与证书 deep link 的 onChange（主线程），
            // @State 写统一回主线程再写，两路都对。本函数是同步
            // 函数不能 await，用 DispatchQueue.main.async（写完
            // 不用等，调用方随后不读这两个状态）。
            DispatchQueue.main.async {
                errorInfo = "lc.settings.invalidCertError".loc
                errorShow = true
            }
            return
        }
        LCUtils.appGroupUserDefault.set(certificateData, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(password, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(NSDate.now, forKey: "LCCertificateUpdateDate")
        DispatchQueue.main.async {
            certificateDataFound = true
        }
        // 与文件导入同款：证书换了团队就作废内存里“已验过”的插件夹，
        // 否则同进程内下次启动直接短路跳过重签（见 importCertificate）。
        LCUtils.czfInvalidateVerifiedTweakFolders()
    }
    
    func removeCertificate() async {
        guard let doRemove = await certificateRemoveAlert.open(), doRemove else {
            return
        }

        LCUtils.appGroupUserDefault.set(nil, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(nil, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(nil, forKey: "LCCertificateUpdateDate")
        // 3.8.516（L40）：本函数从按钮的裸 Task 调来、不在主
        // actor 上（L40-1 同款），certificateDataFound 是 @State。
        await MainActor.run {
            certificateDataFound = false
        }

        UserDefaults.standard.set(nil, forKey: "LCAppGroupID")
    }
    
    func nukeSideStore() async {
        guard let doRemove = await nukeSideStoreAlert.open(), doRemove else {
            return
        }
        do {
            let fm = FileManager.default
            let sidestoreAppGroupURL = LCPath.lcGroupDocPath.deletingLastPathComponent()
            try fm.removeItem(at: sidestoreAppGroupURL.appendingPathComponent("Database"))
            try fm.removeItem(at: sidestoreAppGroupURL.appendingPathComponent("Apps"))
            // 3.8.516（L40）：本函数从按钮的裸 Task 调来、不在
            // 主 actor 上（L40-1 同款），successInfo/successShow
            // 是 @State，回主线程再写（只修线程，不动“部分失败
            // 误报”那个已知待定项）。
            await MainActor.run {
                successInfo = "SideStore 数据已清除"
                successShow = true
            }
        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
        }
    }
    
    func exportDyld() {
        let url = URL(fileURLWithPath: "/usr/lib/dyld")
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        do {
            let destinationURL = documentsURL.appendingPathComponent(url.lastPathComponent)
            // #21：写前先删已存在的目标文件，否则第二次导出 copyItem 必抛错
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.copyItem(at: url, to: destinationURL)
            print("Successfully copied dyld to Documents.")
            successInfo = "dyld 已导出到文稿（Documents）"
            successShow = true
        } catch {
            print("Error copying dyld \(error)")
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }
    
    func handleURL(url: URL) {
        if url.host == "certificate" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                let queryItems = components.queryItems?.reduce(into: [String: String]()) { $0[$1.name.lowercased()] = $1.value } ?? [:]
                guard let encodedCert = queryItems["cert"]?.removingPercentEncoding,
                      let password = queryItems["password"],
                      let certData = Data(base64Encoded: encodedCert)
                else {
                    // #19：证书 deep link 参数缺失/非法时不再静默 return，弹错误提示
                    errorInfo = "证书链接无效，请检查链接参数后重试"
                    errorShow = true
                    return
                }
                
                onSideStoreCertificateCallback(certificateData: certData, password: password)

            } else {
                // #19：URLComponents 解析失败同样提示
                errorInfo = "证书链接无效，请检查链接参数后重试"
                errorShow = true
            }
        }
    }
}

// 第八十八版（化繁为简）：排障工具二级页——承接原关于段平铺
// 的三件工具（第十二版错误对照、第十五版导出日志、第十七版
// 环境自检），三件本体逐字搬入：目标页、导出动作
// （LCLogExporter.makeExportFile）、分享表与删文件口径
// （ActivityViewController completion 里删、L27 口径）全未动；
// 只是从关于段平铺改为从「排障工具」一行点入。页面用 Form
// 与设置页同款分组观感，标题走导航栏。
struct CZFSettingsTroubleshootView: View {
    // 第十五版：日志导出的待分享文件（非 nil 时弹系统分享表），
    // 随导出日志入口从 LCSettingsView 迁入本页。
    @State private var czfLogExportURL: URL?

    var body: some View {
        Form {
            Section {
                // 第十二版：错误对照与自助排查（内置离线页
                // LCErrorGuideView），原关于段入口逐字搬入。
                NavigationLink {
                    LCErrorGuideView()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "cross.case", color: LCThemeColor.accent)
                        Text("错误对照与自助排查")
                    }
                }
                // 第十五版：导出日志（借鉴 TreeNB 排障体验
                // 第二项）。LCLogExporter 只读汇集已落盘日志
                // 拼成文本文件，走系统分享发出来定位问题；
                // 分享文件在活动真正结束后才删（L27 口径，
                // 走 ActivityViewController 的 completion）。
                Button {
                    czfLogExportURL = LCLogExporter.makeExportFile()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "square.and.arrow.up", color: LCThemeColor.accent)
                        Text("导出日志")
                    }
                }
                .sheet(isPresented: Binding(get: { czfLogExportURL != nil }, set: { if !$0 { czfLogExportURL = nil } })) {
                    if let exportURL = czfLogExportURL {
                        ActivityViewController(activityItems: [exportURL]) { _, _, _, _ in
                            try? FileManager.default.removeItem(at: exportURL)
                            czfLogExportURL = nil
                        }
                    }
                }
                Text("把运行日志汇成一个文件发出来，方便定位问题。日志里可能含源地址等信息（密码、token 已自动抹掉），请只发给信任的人。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                // 第十七版：环境自检（LCEnvironmentCheckView，
                // 借鉴 TreeNB 排障体验第四项），原关于段入口
                // 逐字搬入；第八十七版横幅仍直推本页、不经此处。
                NavigationLink {
                    LCEnvironmentCheckView()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "checklist", color: .green)
                        Text("环境自检")
                    }
                }
            }
        }
        .navigationTitle("排障工具")
        .navigationBarTitleDisplayMode(.inline)
    }
}
