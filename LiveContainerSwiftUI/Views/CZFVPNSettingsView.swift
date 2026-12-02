// CZFVPNSettingsView.swift
// 模块页 VPN 分段：原设置页 VPN 区整段搬过来（3.8.328），设置页不再留。
// 状态机一字未动：节点/测速/订阅/核心状态全走 CZFVPNManager.shared（UserDefaults 落盘）+ 本页 @State；
// 搬家后只有这一份，设置页与模块页不再各存一份。
// 布局微调：原 DisclosureGroup 收起包装在专属页里没意义，拆掉——状态行（图标+“单App VPN”+核心状态）
// 留在 Section 顶部当状态行，其余内容原样。

import SwiftUI
import LiveContainerShared
import UniformTypeIdentifiers

struct CZFVPNSettingsView: View {
    @EnvironmentObject private var sharedModel: SharedModel

    // 报错/成功提示（本页自有；设置页那份留在设置页给证书等用）
    @State private var errorShow = false
    @State private var errorInfo = ""
    @State private var successShow = false
    @State private var successInfo = ""

    @State var vpnCoreRunning = false
    @State var vpnStatusMessage: String?
    @State var vpnNewNodeText = ""
    @State var vpnSubURL: String = UserDefaults.standard.string(forKey: "CZFVPNSubscriptionURL") ?? ""
    @State var vpnSubBusy = false
    @State var showSubReplaceConfirm = false
    @State var pendingSubLinks: [String] = []
    @State var vpnNodes: [String] = []
    @State var vpnHostProxy = false
    @AppStorage("CZFVPNAutoRotate") var vpnAutoRotate = true
    @AppStorage("CZFVPNAutoStopMinutes") var vpnAutoStopMinutes = 10
    @State var vpnActiveIndex = 0
    @State var vpnPingResults: [Int: CZFVPNManager.CZFNodePingResult] = [:]
    // 3.8.518（L43）：内存测速结果是按下标记的，vpnPingResultNodes
    // 是记结果时那份节点列表快照；列表在外边被换过时下标已不对号，
    // refreshVPNState 与单测收尾先对快照、不对就清掉重建。
    @State var vpnPingResultNodes: [String] = []
    @State var vpnPingStaleIndices: Set<Int> = []
    @State var vpnSinglePinging = false
    @State var vpnSinglePingIndex: Int?
    @State var showDeleteActiveConfirm = false
    // 节点多选删除：长按行进多选（链接作键，导入换列表不错位），
    // 全选/删除选中/取消在这组状态上跑，删在用节点走已有确认框。
    @State var vpnNodeSelecting = false
    @State var vpnSelectedNodeLinks: Set<String> = []
    @State var pendingDeleteIndices: [Int] = []
    // 节点长按菜单（复制/编辑/别名/多选）+ 手动拖拽排序：
    // 编辑/别名走 textFieldAlert（iOS 15 可用；alert 内
    // TextField 需 iOS 16，部署目标 15.0 不可用）。
    @State var vpnEditNodeIndex: Int? = nil
    @State var vpnEditNodeText = ""
    @State var vpnEditNodeShow = false
    @State var vpnAliasNodeLink: String? = nil
    @State var vpnAliasText = ""
    @State var vpnAliasShow = false
    @State var vpnReordering = false
    // 订阅自动更新：开关 + 上次拉取时间（超 24 小时才拉，
    // 进 VPN 页检查一次，不每次进都拉）。
    @AppStorage("CZFVPNSubAutoUpdate") var vpnSubAutoUpdate = false
    // 清理不通确认框
    @State var showClearFailedConfirm = false
    @State var pendingClearFailedCount = 0
    @State var vpnPinging = false
    @State var vpnPingRejected = false
    // 单测被核心占用拒写过的节点链接（CZF，3.8.237）：
    // 核心在跑时 pingBatch 被 libXray 生命周期锁拒掉，
    // 旧值与·旧都保留、用户在行上看不出任何变化；
    // 用链接集合标记（不用下标，删/排/导都不错位），
    // 行上直接显示“核心占用”，不再让用户猜。
    // 单测成功写回时清该条、整表成功时全清；只存会话，
    // 不落盘、不参与清理/排序判定（绝不冒充测速结果）。
    @State var vpnSingleRejectedLinks: Set<String> = []
    @State var vpnPingDone = 0
    @State var vpnPingTotal = 0
    @State var vpnPingPhase = "测延迟"
    @State private var showVPNHelp = false
    // O-7：查看核心日志（只读展示尾部，脱敏后显示）
    @State var showCoreLog = false
    @State var coreLogText = ""

    /// 任一出现）：批量操作行只在此时才出现，平时不占一行。
    /// 清理只认网络失败——转换失败（不支持）的不算，避免只剩
    /// 不支持节点时出现一行空按钮。
    private var hasVPNBatchActions: Bool {
        // 3.8.900（L586-A1）：读 manager 现值，不读 @State 镜像
        // vpnActiveIndex——自动轮换/坞面板切节点在后台改活动下标、
        // manager 从不发通知，镜像只在进页/回前台/本地操作后才刷新。
        vpnPingResults.contains(where: { $0.value.success && $0.key != CZFVPNManager.shared.activeNodeIndex })
            || vpnPingResults.contains(where: { !$0.value.success && !$0.value.conversionFailed && $0.key != CZFVPNManager.shared.activeNodeIndex })
            || vpnPingResults.count > 1
    }

    // 分流规则入口的状态文案：读 manager 现值，不存镜像。
    private var routeRulesSummary: String {
        guard CZFVPNManager.routeRulesEnabled else { return "关" }
        let count = CZFVPNManager.storedRouteRules().count
        return count == 0 ? "开 · 还没规则" : "开 · \(count) 条"
    }

    // 已开 VPN 的 App 汇总（可见 + 隐藏）：按 CZFVPNManager
    // 的 per-App 开关读，VPN 区里一行显示名字。
    private var vpnEnabledApps: [LCAppModel] {
        (sharedModel.apps + sharedModel.hiddenApps).filter { CZFVPNManager.isEnabled(for: $0.appInfo) }
    }

    // 订阅自动更新上次拉取时间的显示
    private var subAutoUpdateLastText: String {
        let last = UserDefaults.standard.double(forKey: "CZFVPNSubAutoUpdateLast")
        if last <= 0 { return "还没自动更新过，进 VPN 页时检查" }
        return "上次更新：\(Date(timeIntervalSince1970: last).formatted(date: .numeric, time: .shortened))"
    }

    var body: some View {
        // 3.8.686（F1）：点当前 Tab 回到顶部——模块页 VPN 分段，
        // 与文件夹列表各守自己的滚动视图（LCTweaksView 里 if/else
        // 只挂一个，同一时刻只有一个订阅在）；Form 本身可滚，
        // proxy.scrollTo 直接滚首段。
        ScrollViewReader { czfVPNProxy in
        Form {
            vpnSection
                .id("czfVPNTop")
        }
        // 第一百一十三版：间距与设置页/模块文件夹页同一把尺——
        // 行边距上下 10、左右 20 挂在 vpnSection 本段上（容
        // 器级挂 Form 不下传，见 vpnSection 处注释）。改前本
        // 表单全是系统默认。本节只有一段，节间距无对象、不
        // 挂。只动数值，节点/订阅/测速等全部逻辑与行内容一
        // 字未动；进页落点（第一百一十一版定案）不涉及、不
        // 回退。
        // 第一百一十六版：最小行高显式设 40——与模块文件夹列
        // 表同尺、同根（系统默认最小行高把行钉在 52.3，单改边
        // 距压不下去，同构实测定案，见 LCTweaksView 同版注
        // 释）。只改行高下限与边距，进页落点仍只由安全区插层
        // 决定：同构实测偏移恒等于 −adjustedContentInset、两
        // 时刻不动，落点不回退。
        // 第一百二十一版：最小行高 40→46、行边距上下 6→8，
        // 与模块文件夹列表同版同尺放回中间档（见 LCTweaksView
        // 同版注释）；落点口径不变（插层决定、同构实测复核）。
        .environment(\.defaultMinListRowHeight, 46)
        // 第一百二十六版：本 Form 也挂内容顶边距 9pt，与本机
        // 段同尺（第一百二十三版文件夹 List 同款助手）。第
        // 一百二十三版没挂的理由是同构 harness 里 Form 首段
        // 自带约 35pt 段头空档——用户 2026-12-02 18:21 真
        // 机截图证明该空档在真机（iOS 26.0）为零：VPN 卡片
        // 顶死分段条、一点缝没有（harness 的 iOS 27.2 模拟
        // 器段头模型与真机不符，又一次复刻假象）。按真机事
        // 实（段头高为 0）建模复验：挂边距后首格＝安全区顶
        // ＋9，边距并入 adjustedContentInset、静止偏移仍恒
        // 等于其负值（进页落点口径不变、第一百一十一版红
        // 线不回退，量测见本版 harness 记录）。行高 46 与
        // 段级行边距 8/20 不动。
        .czfTopContentMargin(9)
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
                .confirmationDialog("替换全部节点？", isPresented: $showSubReplaceConfirm, titleVisibility: .visible) {
                    Button("替换为订阅的 \(pendingSubLinks.count) 个节点", role: .destructive) {
                        applySubscriptionLinks(pendingSubLinks)
                        pendingSubLinks = []
                    }
                    Button("合并导入（只加新的）") {
                        mergeSubscriptionLinks(pendingSubLinks)
                        pendingSubLinks = []
                    }
                    Button("lc.common.cancel".loc, role: .cancel) {
                        pendingSubLinks = []
                    }
                } message: {
                    Text("替换会把当前 \(vpnNodes.count) 个节点（包括手动添加的）整体换掉，此操作不可恢复；合并只追加订阅里没有的节点，保留手填节点")
                }
        )
        // 3.8.589（L121）：同款——也挪 background 叶子。
        .background(
            EmptyView()
                .alert("删除在用节点？", isPresented: $showDeleteActiveConfirm) {
                    Button("删除并停核心", role: .destructive) {
                        for i in pendingDeleteIndices.sorted(by: >) {
                            CZFVPNManager.shared.removeNode(at: i)
                        }
                        pendingDeleteIndices = []
                        vpnSelectedNodeLinks = []
                        vpnNodeSelecting = false
                        vpnPingResults = [:]
                        refreshVPNState()
                    }
                    Button("lc.common.cancel".loc, role: .cancel) {
                        pendingDeleteIndices = []
                    }
                } message: {
                    Text("删掉在用节点后核心会停掉，不会自动切到别的节点继续跑")
                }
        )
        .textFieldAlert(
            isPresented: $vpnEditNodeShow,
            title: "编辑节点链接",
            text: $vpnEditNodeText,
            placeholder: "vless://…",
            action: { newText in
                if let idx = vpnEditNodeIndex, let text = newText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if CZFVPNManager.shared.updateNode(at: idx, with: text) {
                        vpnPingResults = [:]
                        refreshVPNState()
                    } else {
                        errorInfo = "节点已存在，未重复添加"
                        errorShow = true
                    }
                }
                vpnEditNodeIndex = nil
            },
            actionCancel: { _ in
                vpnEditNodeIndex = nil
            }
        )
        .textFieldAlert(
            isPresented: $vpnAliasShow,
            title: "节点别名",
            text: $vpnAliasText,
            placeholder: "给节点起个名字",
            action: { newText in
                if let link = vpnAliasNodeLink {
                    CZFVPNManager.setNodeAlias(newText, for: link)
                    refreshVPNState()
                }
                vpnAliasNodeLink = nil
            },
            actionCancel: { _ in
                vpnAliasNodeLink = nil
            }
        )
        .onAppear {
            // 3.8.566（L299-2）：订阅地址只在 @State 初始化时从 UserDefaults 读过一次；
            // 模块页是 Tab 内的条件视图，切走不卸载——去设置页恢复/导入设置（订阅地址是
            // CZF* 键，备份/恢复全量写回，见 LCDataManagementView.applySettingsDictionary）
            // 后切回来，onAppear 再跑但 vpnSubURL 仍是恢复前的旧地址：字段显示旧地址，
            // 点“导入订阅”/自动更新都会拉旧订阅。出现时从现值同步一次；只放 onAppear，
            // 不放 refreshVPNState——后者在点节点/拨开关时也跑，会把正在输的地址冲掉。
            vpnSubURL = UserDefaults.standard.string(forKey: "CZFVPNSubscriptionURL") ?? ""
            refreshVPNState()
            autoUpdateSubscriptionIfNeeded()
            // 第一百一十一版：进页故意不做任何回顶。v104 的
            // czfSnapVPNTop（出现/切 Tab 时 scrollTo 首段）经同构
            // 小 App 逐帧实测定罪：Form 进页首帧自己就落在真顶
            // （contentOffset = -adjustedContentInset.top），而
            // scrollTo(anchor:.top) 把偏移拨到比真顶高 35pt 并
            // 就此定住——用户进页错位、手动下拉才回正就是它。
            // 补偿即病因，故整段删除，onAppear 与切 Tab 回归
            // 都不再碰滚动位置；后人勿再加回。F1 点 Tab 回顶
            // 是用户显式手势，不在此列。
        }
        .onChange(of: vpnSubAutoUpdate) { newValue in
            if newValue {
                autoUpdateSubscriptionIfNeeded()
            }
        }
        // 切回前台刷新核心状态：核心在后台被自动停、被别的
        // App 起停后，按钮还是旧状态，下一按钮一刷新才翻出来、
        // 看起来像那个按钮切的；切回前台就刷新，按钮先对上真实状态。
        // 测速中刷新不翻核心按钮（见 refreshVPNState 里的测速中守卫），不会打断测速。
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            refreshVPNState()
        }
        // 3.8.686（F1）：点当前 Tab 回到顶部——只在当前就是
        // 模块页时滚（文件夹列表同款各守自己的 Tab）。
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CZFScrollCurrentTabToTop"))) { output in
            guard (output.object as? LCTabIdentifier) == .tweaks else { return }
            guard sharedModel.selectedTab == .tweaks else { return }
            withAnimation { czfVPNProxy.scrollTo("czfVPNTop", anchor: .top) }
        }
        }
    }


    @ViewBuilder private var vpnSection: some View {
        Section {
            czfVPNSectionHead
            czfVPNNodeList
            czfVPNCoreRow
            czfVPNBatchAndToggles
        } footer: {
        // 原来这里是一整段 400 多字说明，常驻占十几行。
        // 改成默认只剩一行入口，点开才看精简版：关键意思
        // 都还在（切换/删除、订阅替换、测速、开 VPN、
        // 源下载走节点、自动停、最小化不算关），但平时
        // 模块页不再被这段顶下去。
        VStack(alignment: .leading, spacing: 6) {
            Button {
                showVPNHelp.toggle()
            } label: {
                HStack(spacing: LCTheme.Spacing.xs) {
                    Text("VPN 说明")
                    Image(systemName: showVPNHelp ? "chevron.up" : "chevron.down")
                }
            }
            .font(.footnote)
            .buttonStyle(.plain)
            if showVPNHelp {
                Text("点节点行切换（核心在跑时立即生效），左滑删除；订阅导入会整体替换节点列表，更新后重导一次。\n测延迟是真实请求往返毫秒数，不切换核心，通的节点先显示；测延迟会在核心在跑时先停核心、测完重启原来那条；核心没在跑时直接测、不启动。\n给 App 开 VPN：去该 App 设置页打开「VPN 打开（内置节点）」；标记的 App 打开时核心自启，全部关掉后按上面分钟数自停，期间重开会取消这次自停。\n经典模式启动的 App 不走 VPN：核心只活在宿主进程里，经典交接成功即杀掉宿主，客进程从不建核；要 VPN 请用多任务模式启动。\n源和下载走节点只对境外源有用。\n最小化不算关，核心继续跑。\n节点行会显示协议（vless/vmess/trojan/ss/socks/hysteria2/tuic 等）；转换器只认这几类，未列出的链接会标「不支持」——不是网络不通，「清理不通」不会删它们。\n绕法：可以把出站写成原始 Xray JSON 当节点粘贴（转换器会保留其 outbounds），名字会显示成「节点」；测延迟与启动都走同一转换，JSON 节点同样能测。\n节点自动轮换开着时，核心在跑的 App 连续失败就自动按列表顺序换下一个支持的节点并重启核心，一圈都不通就停下来等手动处理。\n分流规则（本页「分流规则」）：自己定哪些域名直连、拦截或走节点；对全部协议的节点都生效（tuic、hysteria2 走 sing-box，其余走 Xray，两核都已接）；规则在核心启动时读取，改完把核心停掉再开一次才生效。")
            }
        }
        }
        // 第一百一十三版：行边距挂本段（上下 10、左右 20，与设
        // 置页同一把尺；Section 级才下传，见 LCSettingsView 注
        // 释）。本 Form 只有这一段，挂这里即全页生效。
        // 第一百一十六版：上下 10→6，与文件夹列表同尺（真杠杆
        // 是 Form 上的最小行高 40，见 body 处同版注释）。
        // 第一百二十一版：上下 6→8（同上，最小行高改 46）。
        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
    }

    // O-14：由 vpnSection 拆出，只拆表达式不改逻辑、不改显示顺序。
    @ViewBuilder private var czfVPNSectionHead: some View {
            HStack {
                // 3.8.282：VPN 栏加美化图标（用户亲令）：跟数据管理、
                // 保活等行一样挂彩色图标，不然整行只有字、太素
                LCSettingsIcon(systemName: "shield.fill", color: .green)
                Text("单App VPN")
                Spacer()
                Text(vpnCoreRunning ? "核心运行中" : "核心未启动")
                    .font(.footnote)
                    .foregroundStyle(.gray)
            }
            HStack {
                TextField("粘贴节点链接（vless://…）", text: $vpnNewNodeText)
                .textInputAutocapitalization(.never)
            Button("添加") {
                // 重复添加不再静默：addNode 返回 false
                // 时提示已存在，输入框留着、不清结果。
                if CZFVPNManager.shared.addNode(vpnNewNodeText) {
                    vpnNewNodeText = ""
                    vpnPingResults = [:]
                    refreshVPNState()
                } else {
                    errorInfo = "节点已存在，未重复添加"
                    errorShow = true
                }
            }
            .disabled(vpnNewNodeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vpnPinging || vpnSinglePinging)
        }
        HStack {
            TextField("粘贴订阅地址（https://…）", text: $vpnSubURL)
                .textInputAutocapitalization(.never)
            Button(vpnSubBusy ? "拉取中…" : "导入订阅") {
                vpnSubBusy = true
                CZFVPNManager.fetchSubscriptionLinks(urlString: vpnSubURL) { result in
                    DispatchQueue.main.async {
                        vpnSubBusy = false
                        switch result {
                        case .success(let links):
                            // 整体替换是破坏性操作：列表里有
                            // 手填节点时先确认再替换（原来点
                            // 一下直接全换，手填的瞬间没了）；
                            // 列表为空没东西可丢，直接导入
                            if vpnNodes.isEmpty {
                                applySubscriptionLinks(links)
                            } else {
                                pendingSubLinks = links
                                showSubReplaceConfirm = true
                            }
                        case .failure(let error):
                            errorInfo = error.localizedDescription
                            errorShow = true
                        }
                    }
                }
            }
            .disabled(vpnSubBusy || vpnSubURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vpnPinging || vpnSinglePinging)
        }
        // 订阅自动更新：开着时进 VPN 页检查，上次拉取超 24
        // 小时才重新拉（只追加新节点，保留手填节点）。
        Toggle(isOn: $vpnSubAutoUpdate) {
            Text("订阅自动更新")
        }
        if vpnSubAutoUpdate {
            Text(subAutoUpdateLastText)
                .font(.footnote)
                .foregroundStyle(.gray)
        }
        // 已开 VPN 的 App 汇总：按 per-App 开关读，只汇总、
        // 不改开关（改开关去各 App 设置页）。
        if vpnEnabledApps.isEmpty {
            Text("暂无 App 开启 VPN")
                .font(.footnote)
                .foregroundStyle(.gray)
        } else {
            Text("已开 VPN 的 App（\(vpnEnabledApps.count)）：\(vpnEnabledApps.map { $0.appInfo.displayName() ?? $0.appInfo.bundleIdentifier() ?? "?" }.joined(separator: "、"))")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // O-14：由 vpnSection 拆出，只拆表达式不改逻辑、不改显示顺序。
    @ViewBuilder private var czfVPNNodeList: some View {
        // 手动拖拽排序：点“排序”出现拖动柄，拖完点“完成”；
        // 活动节点按内容跟随，不重启核心。
        HStack {
            Text("节点")
                .font(.headline)
            Spacer()
            Button(vpnReordering ? "完成" : "排序") {
                vpnReordering.toggle()
            }
            .buttonStyle(.borderless)
        }
        // 空态：节点为空时原来标题下直接空白、没有任何提示；
        // 照同页「暂无 App 开启 VPN」的同款写法（footnote + gray）
        // 补一行，指路用本页现成说法（上方粘贴框添加、订阅行导入）。
        if vpnNodes.isEmpty {
            Text("暂无节点，粘贴链接添加或导入订阅")
                .font(.footnote)
                .foregroundStyle(.gray)
        }
        ForEach(Array(vpnNodes.enumerated()), id: \.offset) { index, link in
            Button {
                if vpnNodeSelecting {
                    if vpnSelectedNodeLinks.contains(link) {
                        vpnSelectedNodeLinks.remove(link)
                    } else {
                        vpnSelectedNodeLinks.insert(link)
                    }
                } else {
                    CZFVPNManager.shared.setActiveNode(at: index)
                    refreshVPNState()
                }
            } label: {
                HStack(spacing: LCTheme.Spacing.s) {
                    if vpnNodeSelecting {
                        Image(systemName: vpnSelectedNodeLinks.contains(link) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(vpnSelectedNodeLinks.contains(link) ? LCThemeColor.accent : Color.secondary)
                    }
                    CZFVPNNodeLabel(
                        link: link,
                        ping: vpnPingResults[index],
                        // 3.8.900（L586-A1）：✓ 按 manager 现值打，不读过期镜像（同上）。
                        isActive: index == CZFVPNManager.shared.activeNodeIndex,
                        coreRunning: vpnCoreRunning,
                        pinging: vpnPinging,
                        isSinglePingTarget: vpnSinglePingIndex == index,
                        isRejected: vpnSingleRejectedLinks.contains(link),
                        isStale: vpnPingStaleIndices.contains(index)
                    )
                }
            }
            // 长按菜单：复制链接/编辑链接/自定义别名/多选。
            // 原来长按直接进多选，菜单里留“多选”同款入口；
            // 复测仍走右滑，不动。
            .contextMenu {
                Button {
                    UIPasteboard.general.string = link
                    successInfo = "节点链接已复制"
                    successShow = true
                } label: {
                    Label("复制链接", systemImage: "doc.on.doc")
                }
                Button {
                    vpnEditNodeIndex = index
                    vpnEditNodeText = link
                    vpnEditNodeShow = true
                } label: {
                    Label("编辑链接", systemImage: "pencil")
                }
                Button {
                    vpnAliasNodeLink = link
                    vpnAliasText = CZFVPNManager.nodeAlias(for: link) ?? ""
                    vpnAliasShow = true
                } label: {
                    Label("自定义别名", systemImage: "tag")
                }
                Button {
                    if !vpnNodeSelecting {
                        vpnNodeSelecting = true
                    }
                    vpnSelectedNodeLinks.insert(link)
                } label: {
                    Label("多选", systemImage: "checkmark.circle")
                }
            }
            // 右滑测速：整表测速太慢时只测这一条，
            // 与原长按复测同一入口；左滑删除不动。
            // allowsFullSwipe 关掉：测速要占 isPinging、
            // 挡核心切换，滑满就触发太容易误触。
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                Button {
                    startSinglePing(index)
                } label: {
                    Label("测延迟", systemImage: "speedometer")
                }
                // 第十四版：原写死蓝改跟随主题色（与第十一版两处同款处理）。
                .tint(LCThemeColor.accent)
                .disabled(vpnPinging || vpnSinglePinging)
            }
            // 3.8.317：左滑删除改走 swipeActions 的删除钮——
            // 原来的 .onDelete 删在用节点时只弹确认框、不删
            // 数据，List 底层 UICollectionView 却已按“删了
            // 1 条”去算（7-1=6），数据源仍是 7 条，直接报
            // Invalid update（用户 2026-11-06 21:42 真机实
            // 证）。swipeActions 的按钮不触发 List 自动删，
            // 点了才由代码删数据，确认框再弹也安全。
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    guard !vpnPinging && !vpnSinglePinging else { return }
                    // 删在用节点先弹确认：manager 侧删在用
                    // 节点已改成停核心不自动切，界面再确认
                    // 一次，免得左滑手误把在用节点删了。
                    // L58-3：别读 @State 镜像 vpnActiveIndex——自动
                    // 轮换/盾牌切节点会静默改 manager 的活动下标，
                    // 视图收不到通知（跳过 34 同类），镜像过期时
                    // 删真在用节点会跳过确认框直接删、核心停掉；
                    // 读 manager 现值。
                    if index == CZFVPNManager.shared.activeNodeIndex {
                        pendingDeleteIndices = [index]
                        showDeleteActiveConfirm = true
                    } else {
                        CZFVPNManager.shared.removeNode(at: index)
                        vpnPingResults = [:]
                        refreshVPNState()
                    }
                } label: {
                    Label("删除", systemImage: "trash")
                }
                .disabled(vpnPinging || vpnSinglePinging)
            }
        }
        // 手动拖拽排序：上面“排序”开着时出拖动柄，
        // 拖完 replaceNodeOrder 写回，活动节点按内容跟随。
        // onMove 必须直接挂在 ForEach 上（3.8.320 构建
        // #370 红字：挂在 .disabled/.environment 之后，
        // 类型变成 some View 就没有 onMove 了）。
        .onMove { source, destination in
            var links = vpnNodes
            links.move(fromOffsets: source, toOffset: destination)
            CZFVPNManager.shared.replaceNodeOrder(links)
            refreshVPNState()
        }
        // 测速中节点行置灰：测速中点节点行只会把勾
        // 先动、核心切换被挡下测完才补跑，看起来
        // 像切了其实还没切；置灰后测速中点不动，
        // 测完再点才是真切。单节点复测同理。
        .disabled(vpnPinging || vpnSinglePinging)
        .environment(\.editMode, vpnReordering ? .constant(.active) : .constant(.inactive))
        // 多选删除操作条：只在长按进多选后出现；全选按链接集合算，
        // 删选中走 deleteSelectedVPNNodeLinks（在用节点走确认框）。
        if vpnNodeSelecting {
            HStack {
                Button(vpnSelectedNodeLinks == Set(vpnNodes) && !vpnNodes.isEmpty ? "取消全选" : "全选") {
                    if vpnSelectedNodeLinks == Set(vpnNodes) {
                        vpnSelectedNodeLinks = []
                    } else {
                        vpnSelectedNodeLinks = Set(vpnNodes)
                    }
                }
                .buttonStyle(.borderless)
                Spacer()
                Button("删除选中（\(vpnSelectedNodeLinks.count)）") {
                    deleteSelectedVPNNodeLinks()
                }
                .disabled(vpnSelectedNodeLinks.isEmpty)
                .foregroundStyle(Color.red)
                .buttonStyle(.borderless)
                Button("取消") {
                    vpnNodeSelecting = false
                    vpnSelectedNodeLinks = []
                }
                .buttonStyle(.borderless)
            }
        }
    }

    // O-14：由 vpnSection 拆出，只拆表达式不改逻辑、不改显示顺序。
    @ViewBuilder private var czfVPNCoreRow: some View {
        HStack {
            Button(vpnCoreRunning ? "停止核心" : "启动核心") {
                // 3.8.900（L574-2）：同 App 页盾牌开关——起/停的决定读
                // manager 现值，别读本页镜像：子窗口里开标 VPN 的
                // App 会把核心起停、镜像收不到通知，过期镜像会让
                // “启动核心”走 start() 抢走钉死 App 的核心。按钮
                // 文案仍按镜像显示，决定只认现值；镜像对上时行为
                // 一字不动。
                let czfCoreRunningNow = CZFVPNManager.shared.isRunning
                // 3.8.900（L595-A #1）：同 App 页盾牌开关——文案与现值分叉时不执行，只把镜像刷成现值（见 App 页）。
                guard vpnCoreRunning == czfCoreRunningNow else {
                    vpnCoreRunning = czfCoreRunningNow
                    return
                }
                CZFVPNManager.shared.noteManualCoreToggle(started: !czfCoreRunningNow)
                // 3.8.900（L577-1）：起/停核心是同步阻塞的 CGoInvoke（转换 + 起核，几秒，见 L567-1），主线程直调会把界面冻住；放 manager 的串行队列跑（点按顺序不变），做完回主线程刷新状态。noteManualCoreToggle 仍同步记（它只动锁下标志、清测速快照，必须在起停之前落定）；起失败的原因走状态行 lastError（refreshVPNState 里读），与原来一致。
                CZFVPNManager.czfCoreStartQueue.async {
                    if czfCoreRunningNow {
                        CZFVPNManager.shared.czfStopFromQueuedToggle() // 3.8.900（L587-A1）：排队停核执行时再验一次，点按后刚开起来的 VPN App 不被悄悄断网（见 V）。
                    } else {
                        _ = CZFVPNManager.shared.czfStartFromQueuedToggle() // 3.8.900（L593-A #1）：排队起核执行时再验一次，点按后刚开起来的钉死 App 不被抢回全局节点（见 V）。
                    }
                    DispatchQueue.main.async { refreshVPNState() }
                }
            }
            // 测速中置灰：测速中亲手起停核心会和测速
            // 的 deferred 逻辑插队，状态容易翻；测速
            // 本身又不切核心，测速中起停没有意义，
            // 测完再点。
            .disabled(vpnPinging || vpnSinglePinging)
            .buttonStyle(.borderless)
            Button(vpnPinging ? (vpnPingTotal > 0 ? "\(vpnPingPhase) \(vpnPingDone)/\(vpnPingTotal)" : "测延迟中…") : "测延迟") {
                startVPNPing()
            }
            .disabled(vpnPinging || vpnSinglePinging || vpnNodes.isEmpty)
            .buttonStyle(.borderless)
            Spacer()
            Text(vpnCoreRunning ? "核心运行中" : (vpnStatusMessage ?? "核心未启动"))
                .font(.footnote)
                .foregroundStyle(.gray)
        }
        .onAppear {
            refreshVPNState()
        }
        // O-7：查看核心日志（只读展示尾部 N 行，脱敏后显示；
        // 日志落盘在 Documents/singbox/sing-box.log 与
        // Documents/xray/，见 CZFVPNManager.coreLogTail）。
        Button("查看核心日志") {
            loadCoreLog()
        }
        .buttonStyle(.borderless)
        .sheet(isPresented: $showCoreLog) {
            NavigationView {
                ScrollView {
                    Text(coreLogText)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .navigationTitle("核心日志")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { showCoreLog = false }
                    }
                }
            }
        }
    }

    // O-14：由 vpnSection 拆出，只拆表达式不改逻辑、不改显示顺序。
    @ViewBuilder private var czfVPNBatchAndToggles: some View {
        // 测完后的批量操作单独放一行：原来启动/测延迟/
        // 切最快/清理/排序/被拒提示/状态全挤在一行，
        // 按钮一多就互相挤压截断；拆开后主操作行永远
        // 只有两个按钮加状态，批量行只在有操作时出现。
        if hasVPNBatchActions {
        HStack {
            // 测完后一键切到最快的（只认测通的节点；
            // 已经是最快时不显示，省得误会）
            // 3.8.900（L586-A1）：按钮显隐按 manager 现值判，不读过期镜像（同上）。
            if let fastest = vpnPingResults.filter({ $0.value.success }).min(by: { $0.value.delay < $1.value.delay }), fastest.key != CZFVPNManager.shared.activeNodeIndex {
                Button("切到最快") {
                    CZFVPNManager.shared.setActiveNode(at: fastest.key)
                    refreshVPNState()
                }
                .disabled(vpnPinging || vpnSinglePinging)
                .buttonStyle(.borderless)
            }
            // 测完后一键清理不通的节点：只删明确测
            // 出网络不通的、且不是当前在用节点的——在用
            // 节点即使某次测速失败也不删（核心在跑且
            // 实际上网是更强的证据，见上面「在用」
            // 的例外）；转换失败（不支持）的也不删——
            // 它们不是网络不通，删了等于删协议，留着等
            // 换协议或走原始 JSON 出站绕法。用
            // replaceAllNodes 一次替换，活动节点按内容
            // 跟随、不重启核心。
            // 3.8.900（L586-A1）：按钮显隐按 manager 现值判，不读过期镜像（同上）。
            if vpnPingResults.contains(where: { !$0.value.success && !$0.value.conversionFailed && $0.key != CZFVPNManager.shared.activeNodeIndex }) {
                Button("清理不通") {
                    // L58-3：个数按 manager 现值算，别读 @State
                    // 镜像——自动轮换后镜像过期，会把真在用节点
                    // 也计进待删数（下面实际删的集合同款按现值）。
                    pendingClearFailedCount = vpnPingResults.filter { !$0.value.success && !$0.value.conversionFailed && $0.key != CZFVPNManager.shared.activeNodeIndex }.count
                    showClearFailedConfirm = true
                }
                // 被拒时不再禁清理：被拒结果已不再覆写
                // 界面和缓存，清理按上次真测结果走；
                // 测速中仍禁，免得按还没重试完的临时
                // 失败删节点。
                .disabled(vpnPinging || vpnSinglePinging)
                .buttonStyle(.borderless)
            }
            // 测完后按延迟从低到高重排节点列表（不通
            // 的沉底、没测到的最后），在用节点固定
            // 在原位置不动、只排其余节点，活动节点
            // 按内容跟随、不重启核心。以前在用节点
            // 测速失败也会按不通沉底，列表顺序变了、
            // 容易误会成在用节点被换了。
            if vpnPingResults.count > 1 {
                Button("按延迟排序") {
                    let links = CZFVPNManager.shared.nodeLinks
                    // L58-3：钉住的在用节点按 manager 现值认，别读
                    // @State 镜像——自动轮换后镜像过期，会把错
                    // 的节点钉在原位、真在用节点被排进其余节点。
                    let activeIdx = CZFVPNManager.shared.activeNodeIndex
                    let activeLink: String? = links.indices.contains(activeIdx) ? links[activeIdx] : nil
                    let rest = links.enumerated().filter { $0.offset != activeIdx }.sorted { a, b in
                        let ka = vpnPingResults[a.offset].map { $0.success ? $0.delay : Int.max - 1 } ?? Int.max
                        let kb = vpnPingResults[b.offset].map { $0.success ? $0.delay : Int.max - 1 } ?? Int.max
                        return ka < kb
                    }.map { $0.element }
                    var sorted = rest
                    if let activeLink {
                        sorted.insert(activeLink, at: min(activeIdx, sorted.count))
                    }
                    CZFVPNManager.shared.replaceNodeOrder(sorted)
                    vpnPingResults = [:]
                    refreshVPNState()
                }
                .disabled(vpnPinging || vpnSinglePinging)
                .buttonStyle(.borderless)
            }
        }
        // 清理不通先确认：删节点不可恢复，点一下就删
        // 太容易手误；确认框里写清删几个、在用与不支持的不删。
        .alert("清理不通的节点？", isPresented: $showClearFailedConfirm) {
            Button("清理 \(pendingClearFailedCount) 个", role: .destructive) {
                // L58-3：实际删的集合同款按 manager 现值算——确认框
                // 弹着时自动轮换也可能刚切过节点，读现值才保证
                // 删的永远不是此刻在用的那条；个数与这里差一
                // 只是框上数字旧一拍，不删错节点。
                let failed = Set(vpnPingResults.filter { !$0.value.success && !$0.value.conversionFailed && $0.key != CZFVPNManager.shared.activeNodeIndex }.map { $0.key })
                let kept = CZFVPNManager.shared.nodeLinks.enumerated().filter { !failed.contains($0.offset) }.map { $0.element }
                // 清理不碰核心：只换列表，核心在跑继续用
                // 在用节点、停着继续停着；再清掉内存结果、
                // 按新列表剪掉已删节点的落盘缓存，最后刷新，
                // 否则旧失败结果还在、清理按钮永远不消失，
                // 看起来像没清理。
                CZFVPNManager.shared.replaceNodesWithoutCoreChange(kept)
                vpnNodes = CZFVPNManager.shared.nodeLinks
                vpnPingResults = [:]
                CZFVPNManager.savePingResults(vpnPingResults, nodes: vpnNodes)
                refreshVPNState()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除 \(pendingClearFailedCount) 个测延迟不通的节点（在用节点与不支持的节点不会删），此操作不可恢复")
        }
        }
        // 被拒提示独立一行：原来它和一串按钮挤在同一行，
        // 长文字把按钮全挤没了；单独一行文字自然换行，
        // 按钮放下面一行，不再抢宽度。
        if vpnPingRejected && !vpnPinging {
            VStack(alignment: .leading, spacing: LCTheme.Spacing.xs) {
                Text("上次测延迟被在跑的核心占用，结果没更新：先停核心再测更准，清理/排序按上次测延迟结果")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                // startVPNPing 已包办停核心→测速→重启，
                // 这里不用再手动 stop（原来两处停逻辑漂移）。
                Button("停核心重测") {
                    startVPNPing()
                }
                .buttonStyle(.borderless)
            }
        }
        Toggle(isOn: $vpnAutoRotate) {
            HStack {
                LCSettingsIcon(systemName: "arrow.triangle.2.circlepath", color: LCThemeColor.accent.opacity(0.85))
                Text("节点自动轮换")
            }
        }
        .onChange(of: vpnAutoRotate) { newValue in
            CZFVPNManager.setAutoRotate(newValue)
            refreshVPNState()
        }
        Toggle(isOn: $vpnHostProxy) {
            HStack {
                // 原来是 arrow.down.circle：带圈轮廓的符号在实心
                // 圆底上显得又小又淡，跟 flame.fill 的实心符号
                // 不是一套。换成无圈的 arrow.down，同样 15pt
                // 白字实心圆底，两行符号粗细、视觉分量一致。
                LCSettingsIcon(systemName: "arrow.down", color: .green.opacity(0.85))
                Text("源和下载也走内置节点")
            }
        }
            .onChange(of: vpnHostProxy) { newValue in
                CZFVPNManager.isHostProxyEnabled = newValue
                if newValue {
                    // 3.8.900（L577-1）：ensureRunningForHost 里起核心是同步阻塞的 CGoInvoke，主线程直调冻界面；放串行队列跑，做完回主线程刷新（开关值本身已同步写回）。关开关那路不碰核心，不动。
                    CZFVPNManager.czfCoreStartQueue.async {
                        CZFVPNManager.shared.ensureRunningForHost()
                        DispatchQueue.main.async { refreshVPNState() }
                    }
                } else {
                    // 3.8.572（L103）：宿主代理关掉也是“没人用核心了”——原来只在
                    // 关窗（removeRunningApp）时才排自动停：最后已标 VPN 的 App 关
                    // 掉时宿主代理开着，自动停根本没排；或关窗时排好的自动停被开
                    // 宿主代理取消掉；之后再关宿主代理，谁也不重排，核心一直跑到
                    // 下次关 App。关开关时与 removeRunningApp 同款口径现算还有没有
                    // 已标的在跑，有就取消待停、没有就按档位重排（checkPendingStop
                    // 到点再逐项重查）。只在虚拟窗模式下算坞列表：原生窗口模式
                    // App 不进坞表，列表空不代表没 App 在跑，那路不在这里算；
                    // iOS 16 以下多任务不存在，同样不排。
                    // 3.8.900（L597-A #1）：原生模式那路不再“保持现状”——L594-A #2 已修原生关窗排停，关宿主代理这路没跟进；原生时传 stillHasFlagged: false 排一次待停，到点 checkPendingStop 的原生复核（V:1715，无模式门）兜底误停。
                    if #available(iOS 16.0, *),
                       (MultitaskMode(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCMultitaskMode")) ?? .virtualWindow) == .virtualWindow {
                        let stillHasFlagged = MultitaskDockManager.shared.apps.contains { app in
                            guard let info = app.appInfo else { return false }
                            return CZFVPNManager.isEnabled(for: info)
                        }
                        CZFVPNManager.shared.noteRunningAppsChanged(stillHasFlagged: stillHasFlagged)
                    } else if #available(iOS 16.0, *) {
                        CZFVPNManager.shared.noteRunningAppsChanged(stillHasFlagged: false)
                    }
                }
                refreshVPNState()
            }
        Picker(selection: $vpnAutoStopMinutes) {
            Text("5 分钟").tag(5)
            Text("10 分钟").tag(10)
            Text("30 分钟").tag(30)
            Text("永不").tag(-1)
        } label: {
            HStack {
                LCSettingsIcon(systemName: "timer", color: .red.opacity(0.85))
                Text("核心关闭后自动停")
            }
        }
        // 分流规则入口（功能③）：状态文案读现值（开关 +
        // 条数），进规则页改完回来本页 onAppear 会刷新一次。
        NavigationLink {
            CZFVPNRouteRulesView()
        } label: {
            HStack {
                LCSettingsIcon(systemName: "arrow.triangle.branch", color: .blue.opacity(0.85))
                Text("分流规则")
                Spacer()
                Text(routeRulesSummary)
                    .font(.footnote)
                    .foregroundStyle(.gray)
            }
        }
    }
    func applySubscriptionLinks(_ links: [String]) {
        // 订阅自身含重复链接时先去重（保序），否则替换后出两行
        // 相同节点、单测按 firstIndex 永远只写第一行。
        var seen = Set<String>()
        let deduped = links
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        CZFVPNManager.shared.replaceAllNodes(deduped)
        UserDefaults.standard.set(vpnSubURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "CZFVPNSubscriptionURL")
        // 订阅导入时直接剪落盘缓存：以前只清内存结果，
        // 被替换掉的节点还留在缓存里，下次存结果时才剪；
        // 先按新列表剪掉，再刷新、再从缓存恢复，恢复的
        // 只会是新列表里还留着的节点。
        CZFVPNManager.writePingCache(CZFVPNManager.readPingCache().filter { deduped.contains($0.key) })
        vpnPingResults = [:]
        refreshVPNState()
        successInfo = "订阅导入完成：共 \(deduped.count) 个节点（节点列表已替换为订阅内容）"
        successShow = true
    }

    /// 订阅合并导入：只追加订阅里没有的节点，保留手填
    /// 节点和活动节点（追加在末尾不移位，活动节点不变，
    /// 核心在跑也不重启）。没有新节点时列表不动。
    func mergeSubscriptionLinks(_ links: [String]) {
        // 先在订阅自身内去重（保序），再对原列表过滤：订阅自带
        // [A, A] 时只追加一个，否则两行相同节点、单测永远只写
        // 第一行，第二行永不更新。
        var seen = Set<String>()
        let cleaned = links
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        let existing = CZFVPNManager.shared.nodeLinks
        let fresh = cleaned.filter { !existing.contains($0) }
        UserDefaults.standard.set(vpnSubURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "CZFVPNSubscriptionURL")
        if fresh.isEmpty {
            successInfo = "订阅里没有新节点，列表未变"
            successShow = true
            return
        }
        // 走清理同款只换列表不碰核心：活动节点按内容找回，
        // 追加在末尾不移位，核心在跑也不重启。
        CZFVPNManager.shared.replaceNodesWithoutCoreChange(existing + fresh)
        CZFVPNManager.writePingCache(CZFVPNManager.readPingCache().filter { (existing + fresh).contains($0.key) })
        vpnPingResults = [:]
        refreshVPNState()
        successInfo = "合并导入完成：新增 \(fresh.count) 个节点，共 \(existing.count + fresh.count) 个"
        successShow = true
    }

    // 测延迟的实际动作（测延迟按钮与被拒时的
    // “停核心重测”共用，免得两处逻辑漂移）：
    // 进度按批回主线程，按钮显示“测速 3/10”/
    // “重试 2/5”，不再只有一句测速中。
    func startVPNPing() {
        // 3.8.554（L223）：入口再守一次重入——按钮挂了
        // .disabled(vpnPinging || vpnSinglePinging)，但快点两下时
        // 第二下可能抢在重渲染禁掉按钮之前进来（L212-1 同款）；
        // 单测 :921 与多选删 :969 都有函数内守卫，只这里漏了。
        // 两轮重叠时先完那轮的 completion 会 restartCoreAfterPing
        // 把核心起回来，后完那轮探针撞“核心占用”、整批结果作废，
        // 还附赠一条误导警告。入口拦住，第二下直接返回。
        guard !vpnPinging && !vpnSinglePinging else { return }
        // 2026-11-24（发热 H-6）：60 秒内不重复全量测（App 页同款）；
        // 放停核心之前——节流拦下时核心不能停，停了就没人重启它。
        // 本页无测速提示通道，静默跳过，上次结果仍在表上。
        guard !CZFVPNManager.shared.czfFullPingThrottled() else { return }
        // 测速期间保留旧结果不清空：原来一开测就清表，
        // 测速中界面是空的、要等整轮测完才回来；现在旧
        // 结果先留着（按钮进度另行显示“测速 3/10”），
        // 测完由 completion 整表替换，被拒也不覆写。
        // 用户 2026-11-03 定的“停止测速启动”：核心在跑时
        // 先停、测完重启原来那条；核心没在跑时直接测、
        // 测完不启动。停核心在测速标志立起来之前做，免得
        // 测速窗口内起停被 deferred 逻辑插队。
        let pingStoppedCore = CZFVPNManager.shared.stopCoreForPing()
        vpnPinging = true
        vpnPingRejected = false
        vpnPingDone = 0
        vpnPingTotal = vpnNodes.count
        vpnPingPhase = "测延迟"
        // 3.8.518（L43）：测速量的是调用时的节点列表；测速中途
        // 订阅替换确认框可能弹出并换掉整个列表（导入请求在测速
        // 前已发出、回包恰撞上测速窗口，确认框按钮没禁测速中），
        // 完成时按原下标合结果、按原下标自动切最快都会对错行——
        // 最坏切错节点重启核心，还把错延迟写进落盘缓存（按内容
        // 存，下次进页“切到最快”继续认错）。起跑时快照列表，
        // 部分结果与完成时先对快照。
        let pingNodes = CZFVPNManager.shared.nodeLinks
        // 3.8.900（L601-A#1）：起跑时快照活动下标——completion 的自动切最快只认列表没变（listUnchanged），点节点行只改下标不改列表，测速窗口内亲手换的节点会被自动切盖掉；快照下标，收尾仅当下标未变才自动切。
        let czfPingStartActiveIndex = CZFVPNManager.shared.activeNodeIndex
        CZFVPNManager.shared.pingAllNodes(onPartial: { partial in
            // 列表中途被换过就别按下标合部分结果（见起跑时快照）。
            guard CZFVPNManager.shared.nodeLinks == pingNodes else { return }
            // 3.8.519（L44）：合入部分结果时一并记快照——L43 只在批量
            // 完成/单测收尾/缓存恢复三处记，onPartial 这个第四写点漏了。
            // 首轮批量测速（快照还是空）中途列表被外边换掉时，已合入的
            // 旧下标部分结果既不被 completion 清（跳过合并分支），也不被
            // refreshVPNState 清（快照为空短路），会继续按旧下标显示在
            // 新列表上；记了快照，收尾 refresh 才能按快照对上清掉。
            vpnPingResultNodes = pingNodes
            // 通的先显示：只合并通的节点，不通的
            // 留空继续显示“测速中”，等最终结果；
            // 不在这里 save，最终结果才落盘。
            // 刚测通的节点同步清掉 stale 标记：别等整表
            // completion，测速中先显示的通节点一直灰色“·旧”
            // 是纯显示问题。
            for (i, r) in partial.enumerated() where r.success {
                vpnPingResults[i] = r
                vpnPingStaleIndices.remove(i)
            }
        }, onProgress: { done, total, phase in
            vpnPingDone = done
            vpnPingTotal = total
            vpnPingPhase = phase
        }) { results, rejected in
            // 3.8.518（L43）：列表中途被换过时下标结果已不对号——
            // 不覆写界面、不落盘、不自动切最快（旧结果已由替换方
            // 清掉，收尾 refresh 会按内容从缓存重建）；停过的核心
            // 照常重启。列表没变时与原来一模一样。
            let listUnchanged = CZFVPNManager.shared.nodeLinks == pingNodes
            if rejected {
                // 被拒那批全是失败，不是节点真不通：
                // 不覆写界面结果、不落盘，免得污染上次
                // 真测结果、清理/排序按假不通走；只出警告，
                // 清理/排序继续用上次真测结果。测速开始
                // 时已不再清空旧表，这里也不清空，直接
                // 保留旧结果即可，不用再靠缓存恢复。
                vpnPingRejected = true
            } else if listUnchanged {
                var map: [Int: CZFVPNManager.CZFNodePingResult] = [:]
                for (i, r) in results.enumerated() { map[i] = r }
                vpnPingResults = map
                vpnPingResultNodes = pingNodes
                vpnPingStaleIndices = []
                vpnSingleRejectedLinks = []
                vpnPingRejected = false
                CZFVPNManager.savePingResults(map, nodes: vpnNodes)
            }
            // 停过的核心测完重启原来那条（没停过就不启动）；
            // 放 refresh 之前，状态行直接显示重启后的状态。
            if pingStoppedCore {
                CZFVPNManager.shared.restartCoreAfterPing()
            }
            // R-3：测完自动切最快，与 App 页盾牌菜单同策略
            // （3.8.306）：只认刚测通的节点、已是最快就不切
            // （省一次重启）；切了就明示，不静默换节点。
            // 被拒那批全是失败，filter 自然找不到最快，不切。
            // 手动"切到最快"按钮还在（按缓存切，不用重测）。
            // 3.8.518（L43）：列表中途被换过时 results 的下标
            // 已不对号，不自动切（见本函数起跑时快照）。
            if listUnchanged, CZFVPNManager.shared.activeNodeIndex == czfPingStartActiveIndex, let best = results.enumerated().filter({ $0.element.success }).min(by: { $0.element.delay < $1.element.delay }),
               best.offset != CZFVPNManager.shared.activeNodeIndex,
               best.offset < CZFVPNManager.shared.nodeLinks.count {
                CZFVPNManager.shared.setActiveNode(at: best.offset)
                let name = CZFVPNManager.nodeDisplay(for: CZFVPNManager.shared.nodeLinks[best.offset]).name
                successInfo = "已切到最快节点：\(name)（\(best.element.delay)ms）"
                successShow = true
            }
            vpnPinging = false
            vpnPingDone = 0
            vpnPingTotal = 0
            refreshVPNState()
        }
    }

    // 单节点复测（长按行菜单）：只测这一条，不清整表。
    // 被拒时不覆写旧结果、只出警告；成功时只更新该节点
    // 的结果与缓存时间戳，其余节点结果不动。按链接内容
    // 对回下标，测速中列表变了也不错位。
    func startSinglePing(_ index: Int) {
        guard vpnNodes.indices.contains(index) else { return }
        // 滑动动作的 .disabled 不一定挡得住 List 行动作
        //（左滑删除已有同款教训、动作里另守一次），
        // 入口再守一次：测速中不叠加开第二轮单测。
        guard !vpnPinging && !vpnSinglePinging else { return }
        let link = vpnNodes[index]
        // 单测与批量同规则（251 只修了批量，行长按复测仍
        // 是老逻辑、核心在跑就拒，TUIC 行一直挂“核心占用”
        // 就是这么来的）：核心在跑先停、测完重启原来那条；
        // 没在跑直接测、测完不启动。停核心在测速标志立
        // 起来之前做，免得测速窗口内起停被 deferred 逻辑插队。
        let pingStoppedCore = CZFVPNManager.shared.stopCoreForPing()
        vpnSinglePingIndex = index
        vpnSinglePinging = true
        CZFVPNManager.shared.pingSingleNode(at: index) { result, rejected in
            vpnSinglePinging = false
            vpnSinglePingIndex = nil
            if rejected {
                vpnPingRejected = true
                vpnSingleRejectedLinks.insert(link)
            } else if let result {
                // 3.8.518（L43）：单测按链接内容对回下标；列表在外边
                // （设置导入/恢复）被换过时旧下标结果已不对号，先清
                // 掉再写这一条（批量测速同款，见 startVPNPing 的
                // pingNodes 快照）；链接已被删就没处可写，直接跳过。
                let currentLinks = CZFVPNManager.shared.nodeLinks
                if !vpnPingResultNodes.isEmpty && vpnPingResultNodes != currentLinks {
                    vpnPingResults = [:]
                    vpnPingStaleIndices = []
                    vpnPingResultNodes = []
                }
                if let currentIndex = currentLinks.firstIndex(of: link) {
                    vpnPingResults[currentIndex] = result
                    vpnPingStaleIndices.remove(currentIndex)
                    vpnSingleRejectedLinks.remove(link)
                    vpnPingResultNodes = currentLinks
                    // 只写该条缓存，别刷全表时间戳（见 savePingResult）。
                    CZFVPNManager.savePingResult(link: link, result: result, nodes: currentLinks)
                }
            }
            // 停过的核心测完重启原来那条（没停过就不启动）；
            // 放 refresh 之前，状态行直接显示重启后的状态。
            if pingStoppedCore {
                CZFVPNManager.shared.restartCoreAfterPing()
            }
            refreshVPNState()
        }
    }

    // 多选删除：按链接换算下标（删时现算，导入换列表不错位）；
    // 含在用节点走已有确认框，确认后退出多选；不含直接删。
    func deleteSelectedVPNNodeLinks() {
        guard !vpnPinging && !vpnSinglePinging else { return }
        let indices = vpnNodes.enumerated().compactMap { vpnSelectedNodeLinks.contains($0.element) ? $0.offset : nil }
        guard !indices.isEmpty else { return }
        // L58-3：在用节点按 manager 现值认，别读 @State 镜像——
        // 自动轮换后镜像过期，删真在用节点会跳过确认框直接删、
        // 核心停掉。
        if indices.contains(CZFVPNManager.shared.activeNodeIndex) {
            pendingDeleteIndices = indices.sorted()
            showDeleteActiveConfirm = true
        } else {
            for i in indices.sorted(by: >) {
                CZFVPNManager.shared.removeNode(at: i)
            }
            vpnSelectedNodeLinks = []
            vpnNodeSelecting = false
            vpnPingResults = [:]
            refreshVPNState()
        }
    }

    // 订阅自动更新：开关开着、填了订阅地址、上次拉取超 24
    // 小时（或从没拉过）时才拉；走 mergeSubscriptionLinks
    // （只追加新节点，保留手填节点），成功/失败都走现有
    // successInfo/errorInfo 弹窗反馈；进 VPN 页检查一次。
    func autoUpdateSubscriptionIfNeeded() {
        guard vpnSubAutoUpdate else { return }
        let url = vpnSubURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !vpnSubBusy else { return }
        let last = UserDefaults.standard.double(forKey: "CZFVPNSubAutoUpdateLast")
        if last > 0 && Date().timeIntervalSince1970 - last < 24 * 3600 { return }
        vpnSubBusy = true
        CZFVPNManager.fetchSubscriptionLinks(urlString: url) { result in
            DispatchQueue.main.async {
                vpnSubBusy = false
                switch result {
                case .success(let links):
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "CZFVPNSubAutoUpdateLast")
                    mergeSubscriptionLinks(links)
                case .failure(let error):
                    // 3.8.900（L563-2）：失败也记时间——原来只在成功时写
                    // CZFVPNSubAutoUpdateLast，订阅地址一失效，每次进 VPN 页
                    //（.onAppear）都重新拉一次、弹一次错；成功路 24 小时一次，
                    // 失败路完全无退避。失败记时间后 24 小时内不再自动拉、也不
                    // 再弹；想立即重试走“导入订阅”手动拉。
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "CZFVPNSubAutoUpdateLast")
                    errorInfo = "订阅自动更新失败：\(error.localizedDescription)"
                    errorShow = true
                }
            }
        }
    }

    // O-7：读核心日志尾部（后台读、主线程显示；只读展示，
    // 不改文件；脱敏在 CZFVPNManager.coreLogTail 里做）。
    func loadCoreLog() {
        showCoreLog = true
        coreLogText = "正在读取…"
        DispatchQueue.global(qos: .userInitiated).async {
            let text = CZFVPNManager.coreLogTail()
            DispatchQueue.main.async { coreLogText = text }
        }
    }

    func refreshVPNState() {
        vpnNodes = CZFVPNManager.shared.nodeLinks
        // 3.8.518（L43）：内存测速结果是按下标记的，列表在外边
        // （设置导入/恢复）被换过时下标已不对号——清掉，下面的
        // restore 会按内容从缓存重建（行上不再显示错行的延迟，
        // “切到最快/清理不通/按延迟排序”也不会按错下标走）；
        // 列表没变、或测速进行中时不动（测速收尾自己对快照）。
        if !vpnPingResults.isEmpty && !vpnPinging && !vpnPingResultNodes.isEmpty && vpnPingResultNodes != vpnNodes {
            vpnPingResults = [:]
            vpnPingStaleIndices = []
            vpnPingResultNodes = []
        }
        // 核心占用标记按当前列表剪枝：删节点/订阅替换后孤儿标记
        // 自动掉，删掉重加同一条不会没测过就显示“核心占用”。
        // 链接集合标记，删/排/导都不错位，剪枝只删不在列表的。
        vpnSingleRejectedLinks = vpnSingleRejectedLinks.filter { vpnNodes.contains($0) }
        vpnActiveIndex = CZFVPNManager.shared.activeNodeIndex
        // 测速中不翻核心按钮：测速期间任何 onAppear/刷新
        // 都不该把按钮从停止翻成启动，核心状态以测速前为准，
        // 测完由 completion 一次性刷新。
        if !vpnPinging {
            vpnCoreRunning = CZFVPNManager.shared.isRunning
        }
        vpnStatusMessage = CZFVPNManager.shared.lastError
        vpnHostProxy = CZFVPNManager.isHostProxyEnabled
        // 内存里的测速结果被清空（增删/导入/排序都会清）时，
        // 从落盘缓存按节点内容重建，没测过的节点不显示
        if vpnPingResults.isEmpty && !vpnPinging {
            let restored = CZFVPNManager.restorePingResults(nodes: vpnNodes)
            if !restored.results.isEmpty {
                vpnPingResults = restored.results
                vpnPingStaleIndices = restored.stale
                vpnPingResultNodes = vpnNodes
            }
        }
    }

    // R-3：测速结果持久化已抽到 CZFVPNManager（共用缓存，
    // 与 App 页同一份 CZFVPNPingCache，同一编解码）；本页
    // 只留调用点，私有读写/编解码/恢复方法已删。

}

// 节点行：原 LCSettingsView.swift 里的 CZFVPNNodeLabel，整段搬过来。
private struct CZFVPNNodeLabel: View {
    let link: String
    let ping: CZFVPNManager.CZFNodePingResult?
    let isActive: Bool
    let coreRunning: Bool
    let pinging: Bool
    let isSinglePingTarget: Bool
    let isRejected: Bool
    let isStale: Bool

    var body: some View {
        // O-18：nodeDisplay 每行只算一次——原来 name/detail 各调
        // 一次（两次解析链接、读别名）；算一次、两次用同一结果。
        let display = CZFVPNManager.nodeDisplay(for: link)
        HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(display.name)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(display.detail)
                        .font(.caption)
                        .foregroundStyle(.gray)
                        .lineLimit(1)
                }
                Spacer()
                // 延迟测试结果（点下面的「测延迟」
                // 后显示）：绿 <300ms、橙 <800ms、
                // 红 ≥800ms；失败显示 超时/不通。
                // 例外：在用节点且核心在跑时，测速失败
                // 不显示不通——核心在跑且实际能上网
                // 是比一次测速样本更强的证据，显示
                // 不通只会逼用户误换 IP（养号大忌）
                if let ping, !ping.success, isActive, coreRunning {
                    Text("在用")
                        .font(.caption)
                        .foregroundStyle(.green)
                } else if (pinging || isSinglePingTarget) && ping == nil {
                    Text("测延迟中")
                        .font(.caption)
                        .foregroundStyle(.gray)
                } else if isSinglePingTarget {
                    Text("测延迟中")
                        .font(.caption)
                        .foregroundStyle(.gray)
                } else if isRejected {
                    // 单测被拒：只剩测速中途核心又被起起来的竞
                    // 态（单测与批量一样先停核心再测，见
                    // startSinglePing）；旧值原样保留，行上直接
                    // 写“核心占用”，别让用户对着不变的数字猜。
                    Text("核心占用")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if ping == nil, !CZFVPNManager.isSupportedNodeScheme(CZFVPNManager.nodeScheme(for: link)) {
                    // 未测到的不支持节点：按转换器清单静态分级，
                    // 直接标“不支持”（橙色，与实测失败的红色区分），
                    // 不等人测完才知道它跑不了。
                    Text("不支持")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if let ping {
                    // 超 24 小时的缓存结果：灰色加“·旧”，
                    // 别按新鲜延迟的颜色误导切节点。
                    if ping.success {
                        Text(isStale ? "\(ping.delay)ms·旧" : "\(ping.delay)ms")
                            .font(.caption)
                            .foregroundStyle(isStale ? .gray : (ping.delay < 300 ? .green : (ping.delay < 800 ? .orange : .red)))
                    } else {
                        // 转换失败与网络失败分开显示：转换器拒收
                        // 是协议不支持，不是网络不通。
                        Text((ping.conversionFailed ? "不支持" : (ping.delay == 11000 ? "超时" : "不通")) + (isStale ? "·旧" : ""))
                            .font(.caption)
                            .foregroundStyle(isStale ? .gray : .red)
                    }
                }
                if isActive {
                    Image(systemName: "checkmark")
                        .foregroundStyle(LCThemeColor.accent)
                }
        }
    }
}

// MARK: - 分流规则（功能③）

/// 分流规则页：全局一套规则，总开关默认关（@State 镜像 +
/// onChange 写回 manager，与本页宿主代理开关同款）。规则拼进
/// 两核配置：sing-box（tuic、hysteria2 节点）与 Xray（其余
/// 协议），全部协议都生效（页脚与 VPN 说明都如实写明）。
/// 核心在启动时读规则，改完要重启核心才生效，页脚有说明。
struct CZFVPNRouteRulesView: View {
    @State private var rules: [CZFUserRouteRule] = CZFVPNManager.storedRouteRules()
    @State private var rulesEnabled = CZFVPNManager.routeRulesEnabled

    var body: some View {
        Form {
            Section {
                Toggle("启用分流规则", isOn: $rulesEnabled)
                    .onChange(of: rulesEnabled) { newValue in
                        CZFVPNManager.routeRulesEnabled = newValue
                    }
                if rulesEnabled && CZFVPNManager.routeRulesStartFellBack {
                    Text("上次启动核心时规则没能生效，已先按全部走节点启动。改动任意一条规则、把核心停掉再开一次，会重新试一次。")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } footer: {
                Text("开启后，命中的域名按规则走；没命中的照旧走当前节点。对全部协议的节点都生效。规则在核心启动时读取：改完把核心停掉再打开一次才生效。")
            }
            CZFVPNRouteRuleListSection(rules: $rules) {
                CZFVPNManager.saveRouteRules(rules)
            }
        }
        .navigationTitle("分流规则")
        .toolbar {
            EditButton()
        }
    }
}

/// 功能③第三阶段：单个 App 的分流规则页。模式二选一——跟随
/// 全局（默认）或用自己的一套；选后者才出现自己的规则列表，
/// 列表与编辑器直接复用全局页的组件（CZFVPNRouteRuleListSection
/// + CZFVPNRouteRuleEditorView），只是存取换成这个 App 的键。
struct CZFVPNAppRouteRulesView: View {
    private let appInfo: LCAppInfo
    @State private var useOwn: Bool
    @State private var rules: [CZFUserRouteRule]

    init(appInfo: LCAppInfo) {
        self.appInfo = appInfo
        _useOwn = State(initialValue: CZFVPNManager.routeRulesUseOwn(for: appInfo))
        _rules = State(initialValue: CZFVPNManager.storedRouteRules(for: appInfo))
    }

    var body: some View {
        Form {
            Section {
                Picker("规则来源", selection: $useOwn) {
                    Text("跟随全局").tag(false)
                    Text("用自己的一套").tag(true)
                }
                .pickerStyle(.segmented)
                .onChange(of: useOwn) { newValue in
                    CZFVPNManager.setRouteRulesUseOwn(newValue, for: appInfo)
                }
                if useOwn && CZFVPNManager.routeRulesStartFellBack {
                    Text("上次启动核心时规则没能生效，已先按全部走节点启动。改动任意一条规则、把核心停掉再开一次，会重新试一次。")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } footer: {
                Text("「跟随全局」用 VPN 设置里的全局分流规则；「用自己的一套」时只认下面这套，全局开关和全局规则都不看。规则在核心启动时读取：改完把核心停掉再打开一次（或重开这个 App）才生效。")
            }
            if useOwn {
                CZFVPNRouteRuleListSection(rules: $rules) {
                    CZFVPNManager.saveRouteRules(rules, for: appInfo)
                }
            }
        }
        .navigationTitle("分流规则")
        .toolbar {
            EditButton()
        }
    }
}

/// 规则列表段（全局页与每 App 页共用）：空态、逐行点改、左滑
/// 删、拖动排序、加一条，改完回调 onChange 落盘——存哪套由
/// 调用方决定，本组件只管列表本身。
struct CZFVPNRouteRuleListSection: View {
    @Binding var rules: [CZFUserRouteRule]
    var onChange: () -> Void
    @State private var editingIndex: Int? = nil
    @State private var showEditor = false
    @State private var showImport = false

    var body: some View {
        Section {
            if rules.isEmpty {
                Text("还没有规则。点下面「加一条规则」，比如把某个域名设成直连，就不用绕节点了。")
                    .font(.footnote)
                    .foregroundStyle(.gray)
            }
            ForEach(rules.indices, id: \.self) { i in
                Button {
                    editingIndex = i
                    showEditor = true
                } label: {
                    CZFVPNRouteRuleRow(rule: rules[i])
                }
                .buttonStyle(.plain)
            }
            .onDelete { offsets in
                rules.remove(atOffsets: offsets)
                onChange()
            }
            .onMove { from, to in
                rules.move(fromOffsets: from, toOffset: to)
                onChange()
            }
            Button("加一条规则") {
                editingIndex = nil
                showEditor = true
            }
            Button("导入规则") {
                showImport = true
            }
            .sheet(isPresented: $showImport) {
                CZFVPNRouteRuleImportView(existingRules: rules) { added in
                    rules.append(contentsOf: added)
                    onChange()
                }
            }
        } header: {
            Text("规则（从上往下匹配，先命中先算）")
        }
        .sheet(isPresented: $showEditor) {
            CZFVPNRouteRuleEditorView(initial: editingIndex.map { rules[$0] }) { saved in
                if let idx = editingIndex, rules.indices.contains(idx) {
                    rules[idx] = saved
                } else {
                    rules.append(saved)
                }
                onChange()
            }
        }
    }
}

/// 单条规则的行展示（域名 + 匹配说明 + 动作）。
struct CZFVPNRouteRuleRow: View {
    let rule: CZFUserRouteRule

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.domain)
                    .foregroundStyle(.primary)
                Text(rule.match == .suffix ? "这个域名和它的子域名" : "仅这个域名")
                    .font(.footnote)
                    .foregroundStyle(.gray)
            }
            Spacer()
            Text(actionText(rule.action))
                .font(.footnote)
                .foregroundStyle(actionColor(rule.action))
        }
    }

    private func actionText(_ action: CZFUserRouteRule.Action) -> String {
        switch action {
        case .proxy: return "走节点"
        case .direct: return "直连"
        case .block: return "拦截"
        }
    }

    private func actionColor(_ action: CZFUserRouteRule.Action) -> Color {
        switch action {
        case .proxy: return .blue
        case .direct: return .green
        case .block: return .red
        }
    }
}

/// 单条规则编辑器：域名（保存时走 CZFRouteRuleSupport 清洗，
/// 粘完整链接也会自动削掉多余部分；清洗不过当场红字提示、不
/// 保存）+ 匹配方式 + 动作。新增与改现有共用，initial 为 nil
/// 是新增。
struct CZFVPNRouteRuleEditorView: View {
    @Environment(\.presentationMode) private var presentationMode
    @State private var domain: String
    @State private var match: CZFUserRouteRule.Match
    @State private var action: CZFUserRouteRule.Action
    @State private var showInvalid = false
    private let isNew: Bool
    private let onSave: (CZFUserRouteRule) -> Void

    init(initial: CZFUserRouteRule?, onSave: @escaping (CZFUserRouteRule) -> Void) {
        _domain = State(initialValue: initial?.domain ?? "")
        _match = State(initialValue: initial?.match ?? .suffix)
        _action = State(initialValue: initial?.action ?? .direct)
        isNew = initial == nil
        self.onSave = onSave
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("域名，如 example.com", text: $domain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    if showInvalid {
                        Text("域名格式不对：只填域名本身（粘完整链接也行，会自动削掉多余部分），不要填 IP 地址。")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text("「仅这个域名」只认它本身；「含子域名」连它的子域名一起算，比如填 example.com 会算上 www.example.com。")
                }
                Section {
                    Picker("匹配方式", selection: $match) {
                        Text("仅这个域名").tag(CZFUserRouteRule.Match.exact)
                        Text("含子域名").tag(CZFUserRouteRule.Match.suffix)
                    }
                    .pickerStyle(.segmented)
                    Picker("动作", selection: $action) {
                        Text("走节点").tag(CZFUserRouteRule.Action.proxy)
                        Text("直连").tag(CZFUserRouteRule.Action.direct)
                        Text("拦截").tag(CZFUserRouteRule.Action.block)
                    }
                    .pickerStyle(.segmented)
                }
            }
            .navigationTitle(isNew ? "加一条规则" : "改这条规则")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if let cleaned = CZFRouteRuleSupport.sanitizedDomain(domain) {
                            onSave(CZFUserRouteRule(domain: cleaned, match: match, action: action))
                            presentationMode.wrappedValue.dismiss()
                        } else {
                            showInvalid = true
                        }
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}

/// 分流规则导入（第九十一版）：像小火箭那样导入规则文件——
/// 文件选择 / 粘贴文本两种来源，后台解析（万行级不卡界面），
/// 先预览计数与跳过样本、点确认才落库；只追加不覆盖，与已有
/// 规则重复的自动跳过，导入的规则与手写规则完全同权。解析与
/// 去重走共享层纯函数 CZFRouteRuleImportSupport。
struct CZFVPNRouteRuleImportView: View {
    @Environment(\.presentationMode) private var presentationMode
    let existingRules: [CZFUserRouteRule]
    var onImport: ([CZFUserRouteRule]) -> Void

    @State private var pasteText = ""
    @State private var showFileImporter = false
    @State private var errorText: String? = nil
    @State private var isParsing = false
    @State private var report: CZFRouteRuleImportSupport.Report? = nil
    @State private var pendingAdded: [CZFUserRouteRule] = []
    @State private var duplicateCount = 0
    @State private var doneText: String? = nil

    private static var fileTypes: [UTType] {
        var types: [UTType] = [.plainText, .text]
        if let conf = UTType(filenameExtension: "conf") { types.append(conf) }
        if let list = UTType(filenameExtension: "list") { types.append(list) }
        return types
    }

    var body: some View {
        NavigationView {
            Form {
                if let done = doneText {
                    Section {
                        Text("导入完成")
                        Text(done)
                            .font(.footnote)
                            .foregroundStyle(.gray)
                    } footer: {
                        Text("新规则已经加到列表末尾，和手写的规则一样能改、能删。规则在核心启动时读取：把核心停掉再打开一次才生效。")
                    }
                } else if let r = report {
                    previewSections(r)
                } else {
                    inputSections
                }
            }
            .navigationTitle("导入规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(doneText == nil ? "取消" : "完成") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: Self.fileTypes) { result in
                handleFile(result)
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    // MARK: 输入阶段

    @ViewBuilder
    private var inputSections: some View {
        Section {
            Button("从文件选择规则文件") {
                showFileImporter = true
            }
        } footer: {
            Text("支持小火箭（Shadowrocket）风格的规则文件：每行一条、逗号分隔，如 DOMAIN-SUFFIX,google.com,PROXY。DIRECT 是直连、REJECT 是拦截、其余策略名都按走节点算。")
        }
        Section {
            TextEditor(text: $pasteText)
                .frame(minHeight: 140)
                .autocorrectionDisabled(true)
            Button("解析粘贴的内容") {
                startParse(pasteText)
            }
            .disabled(isParsing || pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } header: {
            Text("或者粘贴规则文本")
        }
        if isParsing {
            Section {
                HStack {
                    ProgressView()
                    Text("正在解析…")
                        .foregroundStyle(.gray)
                }
            }
        }
        if let error = errorText {
            Section {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    // MARK: 预览阶段

    @ViewBuilder
    private func previewSections(_ r: CZFRouteRuleImportSupport.Report) -> some View {
        Section {
            countRow("规则文本行数", r.totalRuleLines)
            countRow("解析成功", r.rules.count)
            countRow("其中走节点", r.proxyCount)
            countRow("其中直连", r.directCount)
            countRow("其中拦截", r.blockCount)
            countRow("与已有规则重复（跳过）", duplicateCount)
            countRow("实际新增", pendingAdded.count)
        } header: {
            Text("导入预览")
        } footer: {
            if r.rules.isEmpty {
                Text("没有解析出可导入的规则。检查一下是不是小火箭的规则格式：每行一条、逗号分隔。")
            } else {
                Text("导入只会追加到列表末尾，不会覆盖、不会删掉已有的规则。")
            }
        }
        if r.unsupportedCount > 0 {
            Section {
                ForEach(r.unsupportedSamples, id: \.self) { line in
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(.gray)
                        .lineLimit(2)
                }
            } header: {
                Text("不支持、将跳过（\(r.unsupportedCount) 条）")
            } footer: {
                Text("关键词、IP 段这类规则目前没有对应的分流能力，只能跳过，不会硬塞进来。上面是前几条样本。")
            }
        }
        if r.unrecognizedCount > 0 {
            Section {
                ForEach(r.unrecognizedSamples, id: \.self) { line in
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(.gray)
                        .lineLimit(2)
                }
            } header: {
                Text("无法识别、将跳过（\(r.unrecognizedCount) 条）")
            } footer: {
                Text("这些行格式不对或域名不合法，认不出来，只能跳过。上面是前几条样本。")
            }
        }
        Section {
            Button("确认导入") {
                doImport(r)
            }
            .disabled(pendingAdded.isEmpty)
            Button("重新选择") {
                report = nil
                errorText = nil
            }
        }
    }

    private func countRow(_ title: String, _ value: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(value)")
                .foregroundStyle(.gray)
        }
    }

    // MARK: 动作

    private func doImport(_ r: CZFRouteRuleImportSupport.Report) {
        onImport(pendingAdded)
        doneText = "新增 \(pendingAdded.count) 条 · 重复跳过 \(duplicateCount) 条 · 不支持 \(r.unsupportedCount) 条 · 无法识别 \(r.unrecognizedCount) 条"
    }

    private func startParse(_ text: String) {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorText = "内容是空的，没有可导入的规则。"
            return
        }
        errorText = nil
        isParsing = true
        let existing = existingRules
        Task.detached(priority: .userInitiated) {
            let parsed = CZFRouteRuleImportSupport.parse(text)
            let dedup = CZFRouteRuleImportSupport.newRules(from: parsed.rules, existing: existing)
            await MainActor.run {
                report = parsed
                pendingAdded = dedup.added
                duplicateCount = dedup.duplicateCount
                isParsing = false
            }
        }
    }

    private func handleFile(_ result: Result<URL, Error>) {
        switch result {
        case .failure:
            errorText = "没能打开这个文件，请换一个试试。"
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                errorText = "这个文件读不出来，请换一个试试。"
                return
            }
            guard data.count <= 20 * 1024 * 1024 else {
                errorText = "文件太大了（超过 20 MB），不像规则文件。"
                return
            }
            if let text = decodeText(data) {
                startParse(text)
            }
        }
    }

    /// 文本解码：UTF-8 优先、UTF-16 兜底；真二进制与
    /// 空文件当场人话报错，不硬解。
    /// 第九十三版（v92 体检 NOTE-2）：判定顺序调整——旧版无
    /// BOM 时先查前 8192 字节有无 NUL，有就直接判死，结果无
    /// BOM 的 UTF-16（必然满身 NUL）被误杀。新版：带 NUL 先
    /// 试无 BOM 的 UTF-16（见 czfDecodeBareUTF16），解出可读
    /// 文本就按文本走；解码失败或解出大量乱码控制符才判
    /// 「不是文本规则文件」。带 BOM 的 UTF-16 与 UTF-8 两条
    /// 路径的结果与旧版逐字不变。
    private func decodeText(_ data: Data) -> String? {
        if data.isEmpty {
            errorText = "文件是空的，没有可导入的规则。"
            return nil
        }
        let isUTF16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        if isUTF16 {
            if let text = String(data: data, encoding: .utf16) {
                return text
            }
        } else if data.prefix(8192).contains(0) {
            if let text = czfDecodeBareUTF16(data) {
                return text
            }
            errorText = "这个文件不是文本规则文件，读不出来。"
            return nil
        } else {
            if let text = String(data: data, encoding: .utf8) {
                return text
            }
            if let text = String(data: data, encoding: .utf16) {
                return text
            }
        }
        errorText = "这个文件的文字编码认不出来，请换成 UTF-8 的文本文件。"
        return nil
    }

    /// 无 BOM 的 UTF-16 解码（第九十三版）：先按前段字节的
    /// NUL 分布猜字节序——以 ASCII 为主的文本，LE 时奇数位
    /// 多为 0、BE 时偶数位多为 0；猜测顺序外两种字节序都会
    /// 试，解出且通过可读性校验才算数。
    private func czfDecodeBareUTF16(_ data: Data) -> String? {
        let sample = [UInt8](data.prefix(8192))
        let pairCount = sample.count / 2
        var zeroAtEven = 0
        var zeroAtOdd = 0
        for pair in 0..<pairCount {
            if sample[pair * 2] == 0 { zeroAtEven += 1 }
            if sample[pair * 2 + 1] == 0 { zeroAtOdd += 1 }
        }
        let orders: [String.Encoding] = zeroAtOdd >= zeroAtEven
            ? [.utf16LittleEndian, .utf16BigEndian]
            : [.utf16BigEndian, .utf16LittleEndian]
        for encoding in orders {
            guard let text = String(data: data, encoding: encoding) else { continue }
            if czfIsReadableDecodedText(text) { return text }
        }
        return nil
    }

    /// 解码结果可读性校验（第九十三版）：可疑标量 = 控制符
    /// （除制表/换行/回车）+ 私有使用区字符，占比超过 5% 判
    /// 乱码。正常规则文本（含中文域名）这两类都是 0；真二
    /// 进制偶数字节虽多半能解成某些字符，但孤代理项先让解
    /// 码失败、私有区字符也会成片出现，过不了这一关。
    private func czfIsReadableDecodedText(_ text: String) -> Bool {
        if text.isEmpty { return false }
        var suspicious = 0
        var total = 0
        for scalar in text.unicodeScalars {
            total += 1
            let value = scalar.value
            if value == 9 || value == 10 || value == 13 { continue }
            if scalar.properties.generalCategory == .control { suspicious += 1; continue }
            if value >= 0xE000 && value <= 0xF8FF { suspicious += 1 }
        }
        return total > 0 && suspicious * 20 <= total
    }
}
