//
//  LCTweaksView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct LCTweakItem : Hashable {
    let fileUrl: URL
    let isFolder: Bool
    let isFramework: Bool
    let isTweak: Bool
    let isEnabled: Bool

    var displayName: String {
        let name = fileUrl.lastPathComponent
        return isEnabled ? name : String(name.dropLast(LCTweakItem.disabledSuffix.count))
    }

    static let disabledSuffix = ".disabled"
}

struct LCTweakFolderView : View {
    @State var baseUrl : URL
    @State var tweakItems : [LCTweakItem]
    private var isRoot : Bool
    // 第一百一十三版：根目录列表内容变化时通知父级（模块页
    // LCTweaksView）——共享段的显隐由共享区内容决定，删/导入/
    // 重扫改了根列表就要让父级重判一次。只有根实例由父级传入，
    // 子文件夹实例为 nil、不通知。
    private var onRootItemsChanged : (() -> Void)?
    @EnvironmentObject private var sharedModel: SharedModel
    
    @State private var errorShow = false
    @State private var errorInfo = ""
    
    // 待确认删除：presentConfirmation 是 UIViewController 扩展，
    // 插件页是纯 SwiftUI View 挂不上，改用普通 alert（单删带名，
    // 左滑批量带数量），确认后才调 deleteTweakItem。
    @State private var pendingDeleteItem: LCTweakItem?
    @State private var showDeleteItemConfirm = false

    @StateObject private var newFolderInput = InputHelper()
    
    // 3.8.688（F1）：插件搜索字——插件多了一行行翻，搜名字直达；
    // 与 App/源页同款（.searchable + displayName 过滤），根 Tab
    // 与子文件夹两级同受益（同一 struct），不新造搜索组件。
    @State private var czfSearchText = ""

    @StateObject private var renameFileInput = InputHelper()
    
    @State private var choosingTweak = false
    
    @State private var isTweakSigning = false

    // 导入插件进行中：点完导入没反馈就是缺这个（签名的转圈
    // 是现成的，导入照抄一套）
    @State private var isTweakInstalling = false

    // 导出分享表：长按菜单“导出”点开后要分享的文件
    @State private var exportItems: [URL] = []
    @State private var showExportSheet = false
    
    init(baseUrl: URL, isRoot: Bool = false, onRootItemsChanged: (() -> Void)? = nil) {
        _baseUrl = State(initialValue: baseUrl)
        self.isRoot = isRoot
        self.onRootItemsChanged = onRootItemsChanged
        switch Self.scanTweakItems(at: baseUrl) {
        case .success(let items):
            _tweakItems = State(initialValue: items)
        case .failure(let error):
            _errorShow = State(initialValue: true)
            _errorInfo = State(initialValue: error.localizedDescription)
            _tweakItems = State(initialValue: [])
        }
    }

    // 3.8.571（L102）：目录扫描抽出来——init 只扫一次，源页/
    // 面板装插件是外部写盘（installTweak 写 Tweaks/<名>-<包名>
    // 文件夹），切走再切回时列表还停在旧数，新装的插件看不到，
    // 要重进模块才出现；onAppear 每现一次就重扫一遍。
    private static func scanTweakItems(at baseUrl: URL) -> Result<[LCTweakItem], Error> {
        let fm = FileManager()
        // 3.8.565（L294-1）：共享区目录只在分享流程里由 ensureAppGroupPaths 建——
        // 从没分享过的用户点“共享”分段时这里根本没目录，contentsOfDirectory
        // 直接抛 Cocoa 260、init 把 _errorShow 置真，弹一条系统原样错
        //（L288-1 同款，数据页“移回闲置文件夹”那路）；目录不存在就是
        // “还没有插件”，空表是正确语义。子文件夹视图只从已存在的行点进去，
        // 目录必存在，这道守卫只改缺目录的根分段。
        guard fm.fileExists(atPath: baseUrl.path) else { return .success([]) }
        do {
            let files = try fm.contentsOfDirectory(atPath: baseUrl.path)
            var items: [LCTweakItem] = []
            for fileName in files {
                let fileUrl = baseUrl.appendingPathComponent(fileName)
                var isFolder : ObjCBool = false
                fm.fileExists(atPath: fileUrl.path, isDirectory: &isFolder)
                let isEnabled = !fileName.hasSuffix(LCTweakItem.disabledSuffix)
                let baseName = isEnabled ? fileName : String(fileName.dropLast(LCTweakItem.disabledSuffix.count))
                let isFramework = isFolder.boolValue && baseName.hasSuffix(".framework")
                let isTweak = !isFolder.boolValue && baseName.hasSuffix(".dylib")
                // 插件列表只显示能注入的东西（文件夹/.framework/.dylib）：
                // 散文件（VPN 统计 .txt 等）只是插件写的数据，开关
                // 对它们没意义，还把列表撑得像一堆插件（用户点名）；
                // 文件本身留着，宿主设置页还在读统计，不删
                if !isFolder.boolValue && !isTweak {
                    continue
                }
                items.append(LCTweakItem(fileUrl: fileUrl, isFolder: isFolder.boolValue, isFramework: isFramework, isTweak: isTweak, isEnabled: isEnabled))
            }
            return .success(items)
        } catch {
            NSLog("[LC] failed to load tweaks \(error.localizedDescription)")
            return .failure(error)
        }
    }

    // 3.8.688（F1）：搜索过滤——按 displayName（文件名去
    // .disabled 后缀）比，空输入不过滤；搜不到时列表区只留
    // 下面那行“没有找到匹配的插件”，不留空白。
    private var czfVisibleTweakItems: [LCTweakItem] {
        let q = czfSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return tweakItems }
        return tweakItems.filter { $0.displayName.localizedCaseInsensitiveContains(q) }
    }

    private func czfReloadTweakItems() {
        if case .success(let items) = Self.scanTweakItems(at: baseUrl) {
            tweakItems = items
        }
    }

    // 3.8.584（L116）：`.disabled` 是开关状态后缀、不是名字本身——
    // 用户在改名/新建框里敲了它，文件侧会造出双后缀（`Y.disabled.
    // disabled`）：扫描按去一次后缀的 baseName 认 .dylib，双后缀
    // 的 baseName 还带 `.disabled`、isTweak=false、不是文件夹，
    // 直接从列表消失、磁盘上还留着；启用的改成它则行显示启用、
    // 盘上是停用，开关撒谎。L96 只给注册表去了，文件侧漏了；
    // 输入与基名统一先去干净，下面的 enabled 分支该加才加。
    private static func czfCleanTweakName(_ name: String) -> String {
        var result = name
        while result.hasSuffix(LCTweakItem.disabledSuffix) {
            result = String(result.dropLast(LCTweakItem.disabledSuffix.count))
        }
        return result
    }

    var body: some View {
        // 3.8.686（F1）：点当前 Tab 回到顶部——与 App/源页同款
        // （ScrollViewReader + 锚点 id + CZFScrollCurrentTabToTop
        // 订阅）；List 本身可滚，proxy.scrollTo 直接滚首段。
        // 子文件夹视图同是本 struct，挂上去的实例各滚各的列表，
        // 可见的那层滚到顶。
        ScrollViewReader { czfTweakProxy in
        List {
            // 无证书密码时工具栏签名按钮直接消失、用户不知道缺什么：
            // 这里留一行提示（按钮本身不动，只加提示一种），指到
            // 设置页导入证书。证书密码在设置页导入证书时一并设置。
            if LCSharedUtils.certificatePassword() == nil {
                Section {
                    Text("未设置证书密码，无法签名模块：去设置页导入证书并设置密码")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // 第一百一十三版：行边距挂 Section 级（容器级不
                // 下传，见 LCSettingsView 同版注释）——上下 10、
                // 左右 20，与设置页同一把尺。
                // 第一百一十六版：上下 10→6（与主列表段同改，见
                // List 链上同版注释：真杠杆是最小行高 40）。
                // 第一百二十一版：上下 6→8（见 List 链同版注释）。
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
            }
            if tweakItems.isEmpty {
                // 空态：照源页格式（图标 + 一句文案）；
                // 工具栏的导入/新建入口挂在 List 上，不受影响。
                Section {
                    VStack(spacing: LCTheme.Spacing.m) {
                        Image(systemName: "building.columns.fill")
                            .font(.system(size: 48))
                            .foregroundColor(.secondary)
                        Text("暂无模块")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                // 第一百一十三版：行边距同主列表段（Section 级）。
                // 第一百一十六版：上下 10→6，同主列表段。
                // 第一百二十一版：上下 6→8，同主列表段。
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
            }
            Section {
                // 3.8.688（F1）：搜不到的空态——上面“暂无插件”只管
                // 文件夹本身为空，搜索无匹配走这里；文件夹本身为空
                // 时不重复再贴一行。
                if !tweakItems.isEmpty && !czfSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && czfVisibleTweakItems.isEmpty {
                    Text("没有找到匹配的模块")
                        .foregroundStyle(.secondary)
                }
                ForEach(czfVisibleTweakItems, id:\.self) { tweakItem in
                    HStack {
                        Group {
                            if tweakItem.isFolder && !tweakItem.isFramework {
                                // hidden link so the row navigates without the toggle triggering it
                                ZStack {
                                    NavigationLink {
                                        LCTweakFolderView(baseUrl: tweakItem.fileUrl, isRoot: false)
                                    } label: {
                                        EmptyView()
                                    }
                                    .opacity(0)
                                    HStack {
                                        Label(tweakItem.displayName, systemImage: "folder.fill")
                                        Spacer()
                                        Image(systemName: "chevron.forward")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundColor(.secondary)
                                    }
                                }
                            } else if tweakItem.isFramework {
                                Label(tweakItem.displayName, systemImage: "shippingbox.fill")
                                Spacer()
                            } else if tweakItem.isTweak {
                                Label(tweakItem.displayName, systemImage: "building.columns.fill")
                                Spacer()
                            } else {
                                Label(tweakItem.displayName, systemImage: "document.fill")
                                Spacer()
                            }
                        }
                        .opacity(tweakItem.isEnabled ? 1 : 0.4)
                        if tweakItem.displayName != "TweakLoader.dylib" {
                            Toggle("", isOn: Binding(
                                get: { tweakItem.isEnabled },
                                set: { setTweakEnabled(tweakItem: tweakItem, enabled: $0) }
                            ))
                            .labelsHidden()
                        }
                    }
                    .contextMenu {
                        Button {
                            Task { await renameTweakItem(tweakItem: tweakItem)}
                        } label: {
                            Label("lc.common.rename".loc, systemImage: "pencil")
                        }

                        Button {
                            exportTweakItem(tweakItem: tweakItem)
                        } label: {
                            Label("lc.common.export".loc, systemImage: "square.and.arrow.up")
                        }

                        Button(role: .destructive) {
                            pendingDeleteItem = tweakItem
                            showDeleteItemConfirm = true
                        } label: {
                            Label("lc.common.delete".loc, systemImage: "trash")
                        }
                    }

                    // 3.8.317：左滑删除改走 swipeActions——原来的
                    // .onDelete 只弹确认框、不删数据，List 底层
                    // UICollectionView 已按“删了 1 条”算，数据源
                    // 仍是旧数，直接报 Invalid update（设置页 VPN
                    // 节点删在用节点同款真机实证）。swipeActions
                    // 的按钮不触发 List 自动删，点了才由代码删。
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingDeleteItem = tweakItem
                            showDeleteItemConfirm = true
                        } label: {
                            Label("lc.common.delete".loc, systemImage: "trash")
                        }
                    }
                }
            } footer: {
                if isRoot {
                    Text("lc.tweakView.globalFolderDesc".loc)
                        .foregroundStyle(.gray)
                        .font(.system(size: 12))
                } else {
                    Text("lc.tweakView.appFolderDesc".loc)
                        .foregroundStyle(.gray)
                        .font(.system(size: 12))
                }
            }
            // 3.8.686（F1）：回到顶部锚点——点当前“模块” Tab 即滚到这里。
            .id("czfTweakFolderTop")
            // 第一百一十三版：行边距挂本段（上下 10、左右 20，
            // 与设置页同一把尺；Section 级才下传，见设置页注释）。
            // 第一百一十六版：上下 10→6（见 List 链上同版注释）。
            // 第一百二十一版：上下 6→8（同上）。
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
        }
        // 3.8.571（L102）：外部写盘后列表要跟上——源页/面板装
        // 插件直接写磁盘，不经过本视图的 tweakItems；切 Tab
        // 回来、从子文件夹返回时重扫一遍，新装的才出现。
        // 列表状态全由磁盘派生（开关/类型/名字都看文件名），
        // 重扫不会丢本视图自己的改动。
        .onAppear {
            czfReloadTweakItems()
        }
        // 第一百一十三版：根列表内容一变（删/导入/启停改名/重扫）
        // 就通知父级重判共享段显隐——共享段删空到只剩内置件时
        // 父级要立刻藏段并把选中段落回本机，等下次进页才刷新
        // 会留一截能点进空共享页的窗口。子文件夹实例不通知。
        .onChange(of: tweakItems) { _ in
            if isRoot {
                onRootItemsChanged?()
            }
        }
        // 第一百一十三版：间距收紧（与设置页同一把尺）——行边
        // 距上下 10、左右 20 挂在三个 Section 上（见各段注释：
        // 同构小 App 实测容器级挂法不往行下传、Section 级落
        // 地，行距 58.0→52.3pt）。节间距不钉：本页系统默认约
        // 17pt 本就小于设置页收紧后的 36，同构实测钉 36 反而
        // 把节间距放大约 19pt、与收紧方向相反，故保持默认。
        // 只动数值，列表内容、顺序与动作一字未动。
        // （第一百一十六版续改：上下 10→6 并加最小行高 40，见
        // 下方 searchable 后的同版注释。）
        // （第一百二十一版再放回中间档：上下 6→8、最小行高
        // 40→46，见下方 searchable 后的同版注释。）
        // 3.8.688（F1）：插件搜索——挂 List 链上（NavigationView 内，
        // 与 App/源页同款挂法）；prompt 硬编码中文，0 新 key。
        .searchable(text: $czfSearchText, prompt: "搜索模块")
        // 第一百一十六版：模块页间距二轮（用户 2026-12-02 00:51
        // 真机截图点单——v113 收紧后仍判松、卡片上方几段空档不
        // 齐）。同构小 App 先行定案：本页行高被系统默认最小行
        // 高钉死在 52.3——开关行内容 28、无开关行 20.3，内容＋
        // 上下边距低于 52.3 时全被下限顶住（实测边距 0/5/10 三
        // 档行高都是 52.3、加到 20 才涨）——这也是 v113 边距
        // 10 落地后观感仍松的根。真杠杆是最小行高：显式设 40，
        // 再配上下边距 6，每行整 40.0（52.3→40.0，−24%），留
        // 缝不贴死。只挂本 List（子文件夹页同一 struct 同尺），
        // 设置页与 App/源页不碰。
        // 第一百二十一版：放回中间档（用户 2026-12-02 11:23
        // 真机截图判「模块没间距、顶到本机」——40 行高把行贴
        // 死、分段条与首卡只剩约 3pt）。对齐设置页现行口径
        // （第一百二十版真机单行 46pt）：最小行高 40→46、段
        // 级行边距上下 6→8，每行整 46.0；分段条下边距另在插
        // 层处由 4 增至 10、条与首卡空档回到约 9pt（见插层
        // 处同版注释）。VPN 页同尺（CZFVPNSettingsView 同改）。
        // （第一百二十三版更正：上句「空档回到约 9pt」在真机
        // 上没兑现——插层下边距是条带内部的白边、看不见；
        // 空档改由下方 czfTopContentMargin 给出，见其注释。）
        .environment(\.defaultMinListRowHeight, 46)
        // 第一百二十三版：滚动内容顶边距 9pt——分段条与首卡
        // 之间的空档放这里（页底色在安全区顶与首格之间透
        // 出）：真结构同构实测（TabView 外壳＋真 List 整段
        // 搬入）首格恒在安全区顶＋9pt，分段条底→首卡顶的
        // 可见底色空档 0→约 8–9pt；静止偏移仍恒等于
        // −adjustedContentInset、两时刻不动，无滚动干预。
        // 子文件夹页同一 struct 同尺（页顶同样留这 9pt）。
        // VPN 页（Form、分组样式）首段自带约 35pt 段头空
        // 档、不缺空档，不挂本边距（同构实测：给 Form 挂
        // 上反而把它的段头空档压没，不取）。
        // （第一百二十六版更正：上句的 35pt 段头空档是模
        // 拟器（iOS 27.2）的段头模型，用户 2026-12-02
        // 18:21 真机（iOS 26.0）截图里 VPN 卡片顶死分段
        // 条、空档为零——VPN 页本版起同挂 9pt 内容顶边
        // 距，见 CZFVPNSettingsView 同版注释。本机段本边
        // 距维持 9pt 不变。）
        .czfTopContentMargin(9)
        // 3.8.692（B2）：搜索后滚列表收键盘——源页/App 页 3.8.688
        // 已覆盖，插件页漏了；现成助手一行，iOS 15 下是 no-op。
        .czfScrollDismissesKeyboard()
        .navigationTitle(isRoot ? "lc.tabView.tweaks".loc : baseUrl.lastPathComponent)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !isTweakSigning && !isTweakInstalling && LCSharedUtils.certificatePassword() != nil {
                    Button {
                        Task { await signAllTweaks() }
                    } label: {
                        Label("sign".loc, systemImage: "signature")
                    }
                }

            }
            ToolbarItem(placement: .topBarTrailing) {
                if !isTweakSigning && !isTweakInstalling {
                    Menu {
                        Button {
                            if choosingTweak {
                                choosingTweak = false
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: {
                                    choosingTweak = true
                                })
                            } else {
                                choosingTweak = true
                            }
                        } label: {
                            Label("lc.tweakView.importTweak".loc, systemImage: "square.and.arrow.down")
                        }
                        
                        Button {
                            Task { await createNewFolder() }
                        } label: {
                            Label("lc.tweakView.newFolder".loc, systemImage: "folder.badge.plus")
                        }
                    } label: {
                        Label("add", systemImage: "plus")
                    }
                } else {
                    ProgressView().progressViewStyle(.circular)
                }

            }
        }
        // 3.8.588（L120）：同一视图挂两个 .alert 只有最后一个生效——
        // SwiftUI 同一分支只认最外层一个弹窗（sarunw 实证：多 .alert
        // 同视图/同分支时只剩最后一个能弹）。原来错误弹窗被下面的
        // 删除确认盖掉，插件安装/签名/删除/导出失败全程静默。两个
        // 弹窗各挪一个 background 叶子、各占一条分支，宿主 List 上
        // 不再留 .alert；触发点与按钮一字不动。
        .background(
            EmptyView()
                .alert("lc.common.error".loc, isPresented: $errorShow) {
                    Button("lc.common.ok".loc, action: {
                    })
                } message: {
                    Text(errorInfo)
                }
        )
        // 单删确认：沙盒删除不进废纸篓，插件很可能只有这一份。
        // 3.8.588（L120）：同款——删除确认也挪叶子，与错误弹窗各占一条分支。
        .background(
            EmptyView()
                .alert("删除模块？", isPresented: $showDeleteItemConfirm) {
                    Button("lc.common.delete".loc, role: .destructive) {
                        if let item = pendingDeleteItem { deleteTweakItem(tweakItem: item) }
                        pendingDeleteItem = nil
                    }
                    Button("lc.common.cancel".loc, role: .cancel) { pendingDeleteItem = nil }
                } message: {
                    Text("删除后不可恢复")
                }
        )
        .sheet(isPresented: $showExportSheet) {
            if !exportItems.isEmpty {
                ActivityViewController(activityItems: exportItems)
            }
        }
        .textFieldAlert(
            isPresented: $newFolderInput.show,
            title: "lc.common.enterNewFolderName".loc,
            text: $newFolderInput.initVal,
            placeholder: "",
            action: { newText in
                newFolderInput.close(result: newText)
            },
            actionCancel: {_ in
                newFolderInput.close(result: "")
            }
        )
        .textFieldAlert(
            isPresented: $renameFileInput.show,
            title: "lc.common.enterNewName".loc,
            text: $renameFileInput.initVal,
            placeholder: "",
            action: { newText in
                renameFileInput.close(result: newText)
            },
            actionCancel: {_ in
                renameFileInput.close(result: "")
            }
        )
        .betterFileImporter(isPresented: $choosingTweak, types: [.dylib, .lcFramework, /*.deb*/], multiple: true, callback: { fileUrls in
            Task { await startInstallTweak(fileUrls) }
        }, onDismiss: {
            choosingTweak = false
        })
        // 3.8.686（F1）：点当前 Tab 回到顶部——只在当前就是
        // 模块页时滚（App/源/设置页同款各守自己的 Tab）。
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CZFScrollCurrentTabToTop"))) { output in
            guard (output.object as? LCTabIdentifier) == .tweaks else { return }
            guard sharedModel.selectedTab == .tweaks else { return }
            withAnimation { czfTweakProxy.scrollTo("czfTweakFolderTop", anchor: .top) }
        }
        }
    }
    
    func setTweakEnabled(tweakItem: LCTweakItem, enabled: Bool) {
        if tweakItem.isEnabled == enabled {
            return
        }
        // 3.8.584（L116）：基名先去干净（见 czfCleanTweakName）——
        // 旧版改名框留下的行盘错位（行显示启用、盘上已停用），
        // displayName 只去一次后缀、enable 算出的目标名就是原
        // 文件名本身；目标名与原文件相同时不挪文件、只把行的开
        // 关状态纠回与盘上一致，挪到自身会抛错、行永远纠不过来。
        let baseName = Self.czfCleanTweakName(tweakItem.displayName)
        let newName = enabled ? baseName : baseName + LCTweakItem.disabledSuffix
        let newUrl = baseUrl.appendingPathComponent(newName)
        let fm = FileManager()
        if newUrl != tweakItem.fileUrl {
            do {
                try fm.moveItem(at: tweakItem.fileUrl, to: newUrl)
            } catch {
                errorShow = true
                errorInfo = error.localizedDescription
                return
            }
        }
        guard let index = tweakItems.firstIndex(of: tweakItem) else {
            return
        }
        tweakItems[index] = LCTweakItem(fileUrl: newUrl, isFolder: tweakItem.isFolder, isFramework: tweakItem.isFramework, isTweak: tweakItem.isTweak, isEnabled: enabled)
    }

    func deleteTweakItem(indexSet: IndexSet) {
        var indexToRemove : [Int] = []
        let fm = FileManager()
        do {
            for i in indexSet {
                let tweakItem = tweakItems[i]
                try fm.removeItem(at: tweakItem.fileUrl)
                indexToRemove.append(i)
            }
        } catch {
            errorShow = true
            errorInfo = error.localizedDescription
            // 删了一半才报错也别直接 return：已删掉的项要从列表里
            // 去掉，不然列表里留着磁盘上已不存在的僵尸条目，点它
            // 还会再报错；没删成的那几项留在列表里不动。
        }
        if isRoot {
            for iToRemove in indexToRemove {
                sharedModel.tweakFolderNames.removeAll(where: { s in
                    return s == tweakItems[iToRemove].displayName
                })
            }
        }

        tweakItems.remove(atOffsets: IndexSet(indexToRemove))
    }

    func deleteTweakItem(tweakItem: LCTweakItem) {
        var indexToRemove : Int?
        let fm = FileManager()
        do {

            try fm.removeItem(at: tweakItem.fileUrl)
            indexToRemove = tweakItems.firstIndex(where: { s in
                return s == tweakItem
            })
        } catch {
            // 3.8.583（L114）：磁盘上已没了（外部删/同步清掉）——
            // 要删的终态本来就是“盘上无、表里无”，别报错、直接把
            // 行与注册表清掉，不然这行永远删不掉、每点一次报一次
            // 错（indexSet 版同款口径：不留僵尸条目）；盘上还在
            // 才是真删失败，照旧报错。
            if !fm.fileExists(atPath: tweakItem.fileUrl.path) {
                if let index = tweakItems.firstIndex(of: tweakItem) {
                    tweakItems.remove(at: index)
                }
                if isRoot {
                    sharedModel.tweakFolderNames.removeAll(where: { $0 == tweakItem.displayName })
                }
                return
            }
            errorShow = true
            errorInfo = error.localizedDescription
            return
        }

        guard let indexToRemove = indexToRemove else {
            return
        }
        tweakItems.remove(at: indexToRemove)
        if isRoot {
            sharedModel.tweakFolderNames.removeAll(where: { s in
                return s == tweakItem.displayName
            })
        }
    }

    // 导出：长按菜单的备份口。dylib 行直接给文件；文件夹行递归收里面的
    // .dylib（加载器同样递归、同样跳过 .disabled）；.framework 行给整个包。
    // 已停用的 .dylib 文件名带 .disabled 后缀，分享表存出去要恢复成 .dylib
    // 才能再导入，所以先拷一份去临时目录再分享（临时目录系统会清）。
    func exportTweakItem(tweakItem: LCTweakItem) {
        let fm = FileManager()
        var urls: [URL] = []
        if tweakItem.isTweak {
            if tweakItem.isEnabled {
                urls = [tweakItem.fileUrl]
            } else {
                do {
                    let tmpDir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                    let cleanUrl = tmpDir.appendingPathComponent(tweakItem.displayName)
                    try fm.copyItem(at: tweakItem.fileUrl, to: cleanUrl)
                    urls = [cleanUrl]
                } catch {
                    errorShow = true
                    errorInfo = error.localizedDescription
                    return
                }
            }
        } else if tweakItem.isFramework {
            // 3.8.569（L100）：已停用的 .framework 不能直接分享带
            // .disabled 后缀的目录——接收方用插件导入器导不回去
            //（导入器只认 .framework 后缀的包，.disabled 结尾的
            // 目录不在候选里）；与已停用 dylib 分享前先拷临时目录
            // 去后缀同款。启用的直接给原包，不动。
            if tweakItem.isEnabled {
                urls = [tweakItem.fileUrl]
            } else {
                do {
                    let tmpDir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                    let cleanUrl = tmpDir.appendingPathComponent(tweakItem.displayName)
                    try fm.copyItem(at: tweakItem.fileUrl, to: cleanUrl)
                    urls = [cleanUrl]
                } catch {
                    errorShow = true
                    errorInfo = error.localizedDescription
                    return
                }
            }
        } else if tweakItem.isFolder {
            guard let enumerator = fm.enumerator(at: tweakItem.fileUrl, includingPropertiesForKeys: nil) else {
                errorShow = true
                errorInfo = "lc.tweakView.noDylibToExport".loc
                return
            }
            // 停用的 .dylib 也导出：单条导出会拷一份去临时目录、
            // 去掉 .disabled 后缀再分享；文件夹导出原来直接跳过，
            // 备份会丢已停用的插件，恢复后用户得重下。
            var tmpDir: URL?
            // 3.8.534（L61-5）：不同子文件夹里同名的已停用 dylib 去
            // .disabled 后缀后同名，拷进同一临时目录会撞名抛错、
            // 整个文件夹导出直接 abort（已收集的也一并丢掉）；重名
            // 加 -2/-3 去重。单条导出与已启用 dylib 不走临时目录，
            // 不受影响。
            // 3.8.567（L98）：先收全表、去重池先装已启用的 dylib
            // 名——原来只记已停用的干净名，`subA/X.dylib`（启用）+
            // `subB/X.dylib.disabled`（停用）同夹导出时会出两个
            // 都叫 `X.dylib` 的分享项；启用名先进池，停用的同名
            // 干净名就走 -2/-3。启用项本身直接给原文件，不动。
            let entries = enumerator.compactMap { $0 as? URL }
            var usedCleanNames = Set(entries.filter { $0.lastPathComponent.hasSuffix(".dylib") }.map { $0.lastPathComponent })
            // 3.8.568（L99）：已启用同名也记一本账——`subA/X.dylib` +
            // `subB/X.dylib` 两个都启用时上面只给原文件，分享表里
            // 出两个都叫 `X.dylib` 的项（L98 只修了启用-停用撞名）；
            // 第一个照旧给原文件，重复出现的才拷临时目录改 -2 名。
            var seenEnabledNames = Set<String>()
            // 3.8.575（L106）：夹里还有 .framework——加载器递归进子
            // 文件夹、.framework 当单个插件加载（TweakLoader.m
            // loadTweaksRecursively），但导出循环只收 .dylib/
            // .dylib.disabled；夹里的 framework 导出时丢了，恢复
            // 后插件就没了。池子与 dylib 分开记（后缀命名空间
            // 不同），去重口径与 dylib 同款：启用的名先进池。
            var usedFrameworkNames = Set(entries.filter { $0.lastPathComponent.hasSuffix(".framework") }.map { $0.lastPathComponent })
            var seenEnabledFrameworkNames = Set<String>()
            for entryURL in entries {
                let last = entryURL.lastPathComponent
                if last.hasSuffix(".dylib") {
                    if seenEnabledNames.contains(last) {
                        do {
                            if tmpDir == nil {
                                tmpDir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                                try fm.createDirectory(at: tmpDir!, withIntermediateDirectories: true)
                            }
                            var cleanName = last
                            if usedCleanNames.contains(cleanName) {
                                let base = String(cleanName.dropLast(".dylib".count))
                                var n = 2
                                var cand = cleanName
                                while usedCleanNames.contains(cand) {
                                    cand = "\(base)-\(n).dylib"
                                    n += 1
                                }
                                cleanName = cand
                            }
                            usedCleanNames.insert(cleanName)
                            let cleanUrl = tmpDir!.appendingPathComponent(cleanName)
                            try fm.copyItem(at: entryURL, to: cleanUrl)
                            urls.append(cleanUrl)
                        } catch {
                            errorShow = true
                            errorInfo = error.localizedDescription
                            return
                        }
                    } else {
                        seenEnabledNames.insert(last)
                        urls.append(entryURL)
                    }
                } else if last.hasSuffix(".dylib" + LCTweakItem.disabledSuffix) {
                    do {
                        if tmpDir == nil {
                            tmpDir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                            try fm.createDirectory(at: tmpDir!, withIntermediateDirectories: true)
                        }
                        var cleanName = String(last.dropLast(LCTweakItem.disabledSuffix.count))
                        if usedCleanNames.contains(cleanName) {
                            let base = String(cleanName.dropLast(".dylib".count))
                            var n = 2
                            var cand = cleanName
                            while usedCleanNames.contains(cand) {
                                cand = "\(base)-\(n).dylib"
                                n += 1
                            }
                            cleanName = cand
                        }
                        usedCleanNames.insert(cleanName)
                        let cleanUrl = tmpDir!.appendingPathComponent(cleanName)
                        try fm.copyItem(at: entryURL, to: cleanUrl)
                        urls.append(cleanUrl)
                    } catch {
                        errorShow = true
                        errorInfo = error.localizedDescription
                        return
                    }
                } else if last.hasSuffix(".framework") {
                    // 3.8.575（L106）：启用的 .framework——第一个给原包，
                    // 重复的拷临时目录改 -2/-3 名（与 dylib 同款去重；
                    // 改名不影响加载，加载器按 Info.plist 找主二进制）。
                    if seenEnabledFrameworkNames.contains(last) {
                        do {
                            if tmpDir == nil {
                                tmpDir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                                try fm.createDirectory(at: tmpDir!, withIntermediateDirectories: true)
                            }
                            var cleanName = last
                            if usedFrameworkNames.contains(cleanName) {
                                let base = String(cleanName.dropLast(".framework".count))
                                var n = 2
                                var cand = cleanName
                                while usedFrameworkNames.contains(cand) {
                                    cand = "\(base)-\(n).framework"
                                    n += 1
                                }
                                cleanName = cand
                            }
                            usedFrameworkNames.insert(cleanName)
                            let cleanUrl = tmpDir!.appendingPathComponent(cleanName)
                            try fm.copyItem(at: entryURL, to: cleanUrl)
                            urls.append(cleanUrl)
                        } catch {
                            errorShow = true
                            errorInfo = error.localizedDescription
                            return
                        }
                    } else {
                        seenEnabledFrameworkNames.insert(last)
                        urls.append(entryURL)
                    }
                } else if last.hasSuffix(".framework" + LCTweakItem.disabledSuffix) {
                    // 3.8.575（L106）：停用的 .framework——与单条导出
                    // 的 L100 同款，拷临时目录去 .disabled 后缀再分
                    // 享，同名走 -2/-3。
                    do {
                        if tmpDir == nil {
                            tmpDir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                            try fm.createDirectory(at: tmpDir!, withIntermediateDirectories: true)
                        }
                        var cleanName = String(last.dropLast(LCTweakItem.disabledSuffix.count))
                        if usedFrameworkNames.contains(cleanName) {
                            let base = String(cleanName.dropLast(".framework".count))
                            var n = 2
                            var cand = cleanName
                            while usedFrameworkNames.contains(cand) {
                                cand = "\(base)-\(n).framework"
                                n += 1
                            }
                            cleanName = cand
                        }
                        usedFrameworkNames.insert(cleanName)
                        let cleanUrl = tmpDir!.appendingPathComponent(cleanName)
                        try fm.copyItem(at: entryURL, to: cleanUrl)
                        urls.append(cleanUrl)
                    } catch {
                        errorShow = true
                        errorInfo = error.localizedDescription
                        return
                    }
                }
            }
            if urls.isEmpty {
                errorShow = true
                errorInfo = "lc.tweakView.noDylibToExport".loc
                return
            }
        } else {
            return
        }
        exportItems = urls
        showExportSheet = true
    }
    
    func renameTweakItem(tweakItem: LCTweakItem) async {
        guard let newName = await renameFileInput.open(initVal: tweakItem.displayName), newName != "" else {
            return
        }
        // 3.8.584（L116）：输入先去 `.disabled` 后缀（见
        // czfCleanTweakName），只剩后缀时当取消；不然改名会造出
        // 双后缀文件、从列表消失。
        let cleanName = Self.czfCleanTweakName(newName)
        guard cleanName != "" else {
            return
        }

        // 3.8.534（L61-2）：本函数从长按菜单按钮的裸 Task 调来、不在
        // 主 actor 上（L40 同款），tweakItems/sharedModel.
        // tweakFolderNames/errorInfo/errorShow 回主线程再读写；
        // 文件改名本身仍在外面做。
        let indexToRename = await MainActor.run {
            tweakItems.firstIndex(where: { s in
                return s == tweakItem
            })
        }
        guard let indexToRename = indexToRename else {
            return
        }
        let newFileName = tweakItem.isEnabled ? cleanName : cleanName + LCTweakItem.disabledSuffix
        let newUrl = self.baseUrl.appendingPathComponent(newFileName)

        // 3.8.541（L154）：改成原名时不挪文件——moveItem 挪到自身会抛错、
        // 弹一条“已存在”报错；改名框默认填的就是原名，不改直接点确定
        // 是正常操作，不是错。setTweakEnabled（L116）同款守卫在位。
        guard newUrl != tweakItem.fileUrl else { return }

        let fm = FileManager()
        do {
            try fm.moveItem(at: tweakItem.fileUrl, to: newUrl)
        } catch {
            await MainActor.run {
                errorShow = true
                errorInfo = error.localizedDescription
            }
            return
        }
        await MainActor.run {
            // 3.8.595（L128）：下标不能用改名前取的——改名在裸 Task
            // 里落盘，落盘与回写之间 tweakItems 可能变（开关原位替
            // 换不移位、导入在尾部追加不移位，但删行会让后面的下标
            // 全前移一位、切页重扫会整表换序），旧下标指向的可能
            // 已是另一行，remove(at:) 会删错行；回写时按原 fileUrl
            // 再找一次，找不到说明行已不在（外部删了），只留盘上
            // 新名、下次 onAppear 重扫收进来，不动别的行。
            guard let idx = tweakItems.firstIndex(where: { $0.fileUrl == tweakItem.fileUrl }) else { return }
            tweakItems.remove(at: idx)
            let newTweakItem = LCTweakItem(fileUrl: newUrl, isFolder: tweakItem.isFolder, isFramework: tweakItem.isFramework, isTweak: tweakItem.isTweak, isEnabled: tweakItem.isEnabled)
            tweakItems.insert(newTweakItem, at: idx)

            if isRoot {
                // 3.8.565（L96）：注册表里只存去后缀的名（冷启动
                // 扫描同款口径）——原来直接插用户敲的新名，改成
                // `X.disabled` 会进一条带后缀的键，下次开 App 设
                // 置的菜单里 `X` 与 `X.disabled` 各一条；新名去
                // 后缀后若已在表里（磁盘上已有 `X.disabled`），
                // 不再插第二条，ForEach(id: \.self) 不撞重名。
                let registryName = cleanName.hasSuffix(LCTweakItem.disabledSuffix) ? String(cleanName.dropLast(LCTweakItem.disabledSuffix.count)) : cleanName
                // 3.8.564（L316-1）：旧名不在表里时别直接 return——
                // 本机/共享根目录下外部新建（文件 App、iCloud 同步）
                // 的夹，冷启动扫描只在启动时记一次，会话中途建的旧
                // 名根本不在 tweakFolderNames 里；改名后新名也跟着
                // 丢，App 设置/网格/横幅菜单要等下次冷启动才看得到
                // 改名后的夹（L302-1/L303-1/L306-1 同款注册表漏）。
                // 找得到就原位替换，找不到就按 L96 口径补一条；
                // .dylib 不是文件夹、不进注册表（冷启动扫描只记目录）。
                // 刚导入的 .framework 行里 isFolder 恒 false（导入
                // 追加处写死），须另认 isFramework。
                if let indexToRename2 = sharedModel.tweakFolderNames.firstIndex(of: tweakItem.displayName) {
                    sharedModel.tweakFolderNames.remove(at: indexToRename2)
                    if !sharedModel.tweakFolderNames.contains(registryName) {
                        sharedModel.tweakFolderNames.insert(registryName, at: indexToRename2)
                    }
                } else if (tweakItem.isFolder || tweakItem.isFramework) && !sharedModel.tweakFolderNames.contains(registryName) {
                    sharedModel.tweakFolderNames.append(registryName)
                }
            }
        }
    }
    
    func signAllTweaks() async {
        // 3.8.534（L61-2）：本函数从工具栏按钮的裸 Task 调来、不在
        // 主 actor 上（L40 同款：Swift 5 语言模式下 Button 的 @escaping
        // action 不继承 body 的 @MainActor）；isTweakSigning/errorInfo/
        // errorShow 是 @State，回主线程再写。进度回调更跑在签名串行
        // 队列起的后台 Task 里（LCUtilsExtensions signTweaksImpl
        // :298/:336 同步调 progressHandler），同步闭包里不能 await，
        // 用 Task { @MainActor in }（AGENTS.md 既定修法）。defer 里
        // 不能 await，改尾部两路同跳清（L44 batchHide 同款）。
        // L33 曾判“4 处 Task 在 View 内、主 actor 继承”——不成立，
        // 见上，进度回调那路与 Button 语义无关、必在后台线程。
        do {
            try await LCUtils.signTweaks(tweakFolderUrl: self.baseUrl, force: true) { p in
                Task { @MainActor in isTweakSigning = true }
            }
            await MainActor.run { isTweakSigning = false }
        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
                isTweakSigning = false
            }
            return
        }
    }
    
    func createNewFolder() async {
        // 3.8.559（L90）：原来调的是 renameFileInput——新建文件夹弹的是改名框（标题“输入新名称”），newFolderInput 专用的新建框（标题“输入新文件夹名称”）从来没人打开；改调它。两 helper 的 open() 都是无参清 initVal 再弹，行为除标题外不变。
        guard let newName = await newFolderInput.open(), newName != "" else {
            return
        }
        // 3.8.584（L116）：输入先去 `.disabled` 后缀（见
        // czfCleanTweakName），只剩后缀时当取消；不然新建的夹名
        // 字带后缀、加载器直接按停用跳过，行却显示启用。
        let cleanName = Self.czfCleanTweakName(newName)
        guard cleanName != "" else {
            return
        }
        // 3.8.534（L61-2）：本函数从菜单按钮的裸 Task 调来、不在
        // 主 actor 上（L40 同款），tweakItems/sharedModel.
        // tweakFolderNames/errorInfo/errorShow 回主线程再写；
        // 建目录本身仍在外面做。
        let fm = FileManager()
        // 3.8.566（L298-1）：共享区目录只在分享流程里建——从没分享过的用户点“共享”分段进新建文件夹时 baseUrl 根本不存在，createDirectory（withIntermediateDirectories: false）直接抛 Cocoa 4、弹系统原样错（L294-1 同款，读路修了、写路漏了）；写路先把 baseUrl 建出来（只建 baseUrl 这一级链，dest 本身仍用 false、带“/”的名字照旧报错，建不出时下面照旧报）。
        try? fm.createDirectory(at: baseUrl, withIntermediateDirectories: true)
        let dest = baseUrl.appendingPathComponent(cleanName)
        do {
            try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        } catch {
            await MainActor.run {
                errorShow = true
                errorInfo = error.localizedDescription
            }
            return
        }
        await MainActor.run {
            tweakItems.append(LCTweakItem(fileUrl: dest, isFolder: true, isFramework: false, isTweak: false, isEnabled: true))
            if isRoot {
                // 3.8.565（L96）：新建也只记去后缀的名、且表里
                // 没有才加——开关关掉 `X`（磁盘 `X.disabled`、
                // 表里还是 `X`）后又新建同名 `X`，原来直接 append
                // 就造出两个 `X`，App 设置/网格两处 ForEach(id:
                // \.self) 撞重名；名字本身带 `.disabled` 也一样
                // 去后缀再记，与冷启动扫描同口径。
                let registryName = cleanName.hasSuffix(LCTweakItem.disabledSuffix) ? String(cleanName.dropLast(LCTweakItem.disabledSuffix.count)) : cleanName
                if !sharedModel.tweakFolderNames.contains(registryName) {
                    sharedModel.tweakFolderNames.append(registryName)
                }
            }
        }
    }
    
    func startInstallTweak(_ urls: [URL]) async {
        // 3.8.534（L61-2）：本函数从文件导入回调的裸 Task 调来、不在
        // 主 actor 上（L40 同款；回调方是 DocModifier 的 Coordinator，
        // 普通 NSObject 方法）；isTweakInstalling/tweakItems/errorInfo/
        // errorShow 是 @State，回主线程再写。
        // 3.8.557（L236-1）：逐个 try——原来整个循环共用外层一个 try，
        // 导入器是多选（:350 multiple: true），中间一个文件重名
        // moveItem 抛错就进 catch、后面的文件一个都不装，还只报第
        // 一个错（L150/L152 同款共用 try 中断）；各记各的失败、装
        // 完再汇总报，前面装好的不受影响。
        await MainActor.run { isTweakInstalling = true }
        let fm = FileManager()
        // 3.8.566（L298-1）：同上——共享区没目录时 moveItem 到 baseUrl 下直接抛，整批导入全报失败；先把 baseUrl 建出来，建不出时逐项 moveItem 照旧报错，不静默吞掉。
        try? fm.createDirectory(at: self.baseUrl, withIntermediateDirectories: true)
        // we will sign later before app launch
        var failedNames: [String] = []
        var firstError: String? = nil
        for fileUrl in urls {
            do {
                // handle deb file
                if(!fileUrl.isFileURL) {
                    throw "lc.tweakView.notFileError %@".localizeWithFormat(fileUrl.lastPathComponent)
                }
                let toPath = self.baseUrl.appendingPathComponent(fileUrl.lastPathComponent)
                // 3.8.573（L348-1）：同名文件已在夹里时 moveItem 直接抛 Cocoa 516，整项报导入失败——
                // 源页（S:1788）与坞面板（K:4969）走 czfReplaceTweakFile（旧文件挪 .bak、失败回滚），
                // 模块页这里是唯一裸 moveItem 的导入路，重导新版插件必须先手动删旧的。照同款做备份换：
                // 旧的先挪 .bak（.bak 不以 .dylib/.framework 结尾，signTweaks 枚举不会把它也签了），
                // 移入失败就把旧的挪回来再抛（外层 catch 记失败，旧文件还在）；成功再删备份。签名仍按
                // 本函数原口径留到启动时——不像 czfReplaceTweakFile 那样当场 force 全签，批量导入每件
                // 都全签一遍太贵；L328-1 的清表已保证下次启动只签新文件（新文件指纹与旧表对不上，枚举
                // 一定把它放进待签表，L346-1 已核）。
                let backupURL = toPath.appendingPathExtension("bak")
                var oldBackedUp = false
                if fm.fileExists(atPath: toPath.path) {
                    try? fm.removeItem(at: backupURL)
                    try fm.moveItem(at: toPath, to: backupURL)
                    oldBackedUp = true
                }
                do {
                    try fm.moveItem(at: fileUrl, to: toPath)
                } catch {
                    try? fm.removeItem(at: toPath)
                    if oldBackedUp {
                        try? fm.moveItem(at: backupURL, to: toPath)
                    }
                    throw error
                }
                try? fm.removeItem(at: backupURL)

                let isFramework = toPath.lastPathComponent.hasSuffix(".framework")
                let isTweak = toPath.lastPathComponent.hasSuffix(".dylib")
                // 3.8.575（L106）：.framework 是目录，LCParseMachO
                // 在目录上 open(O_RDWR) 直接 EISDIR 失败、rpath
                // 补丁悄悄跳过，导进来的 framework 主二进制永远没
                // 打上与 dylib 同款的 rpath，链了同夹 dylib 的加
                // 载时 dlopen 找不到。按签名侧同款
                // （LCUtilsExtensions signTweakImpl）用 Bundle
                // 取主二进制再打；取不到就不打，导入本身照常成功。
                if isFramework {
                    if let executableURL = Bundle(url: toPath)?.executableURL {
                        LCParseMachO((executableURL.path as NSString).utf8String, false) { path, header, _, _ in
                            LCPatchAddRPath(path, header)
                        }
                    }
                } else {
                    LCParseMachO((toPath.path as NSString).utf8String, false) { path, header, _, _ in
                        LCPatchAddRPath(path, header);
                    }
                }
                // 3.8.571（L102）：导入中途切走再切回时 onAppear
                // 重扫已把刚移好的文件收进列表，追加前先判重，
                // 不然同一文件两行、ForEach(id: \.self) 撞重名。
                await MainActor.run {
                    if !self.tweakItems.contains(where: { $0.fileUrl == toPath }) {
                        self.tweakItems.append(LCTweakItem(fileUrl: toPath, isFolder: false, isFramework: isFramework, isTweak: isTweak, isEnabled: true))
                    }
                    if isRoot && isFramework {
                        // 3.8.557（L306-1）：模块页导入 .framework 只 moveItem、不进 tweakFolderNames 注册表——
                        // 注册表只在冷启动扫描与模块页新建/改名时维护；源页（S:1753）与面板（K:4936）
                        // 同款漏了，L303-1/L302-1 已修，模块页导入这里也漏了。本次启动内 App 设置
                        // （LCAppSettingsView.swift:399）/网格（CZFAppGridView.swift:728）/横幅菜单
                        // （LCAppBannerViewController.swift:477）看不到刚导入的 framework、挂不上去，
                        // 重启才出现。按 L96 口径（去 .disabled 后缀、表里没有才加）登记；子文件夹
                        // 不记、.dylib 不记；失败走 catch，不登记。
                        let folderName = toPath.lastPathComponent
                        let registryName = folderName.hasSuffix(LCTweakItem.disabledSuffix) ? String(folderName.dropLast(LCTweakItem.disabledSuffix.count)) : folderName
                        if !sharedModel.tweakFolderNames.contains(registryName) {
                            sharedModel.tweakFolderNames.append(registryName)
                        }
                    }
                }
            } catch {
                failedNames.append(fileUrl.lastPathComponent)
                // 第十八版（导入失败细分）：首个失败原因走
                // czfFriendlyError 分类（空间不足/文件不存在给
                // 人话，余者仍是原 localizedDescription）；只改
                // 汇总文案里的原因呈现，导入判定不动。
                if firstError == nil { firstError = LCUtils.czfFriendlyError(error) }
            }
        }
        // 3.8.570（L328-1）：新文件进夹后内存“已验过”要作废——正常启动 signApp(force:false)，signTweaks 见已验过直接 return（LCUtilsExtensions:148），本轮内已验过的夹再起 App 时新文件不签、游客 dlopen 报签名无效（TweakLoader.m:61；CZFVPN 单签同款先例 M:1591）。导入成功才清表，下次启动指纹逐文件重验、只签新文件。
        if failedNames.count < urls.count { LCUtils.czfInvalidateVerifiedTweakFolders() }
        await MainActor.run {
            isTweakInstalling = false
            if !failedNames.isEmpty {
                var text = "已导入 \(urls.count - failedNames.count) 个模块，以下 \(failedNames.count) 个导入失败：\(failedNames.joined(separator: "、"))"
                if let firstError {
                    text += "（\(firstError)）"
                }
                errorInfo = text
                errorShow = true
            }
        }
    }
}

struct LCTweaksView: View {
    // 模块分三处：本机（Documents/Tweaks）、共享（App Group）、VPN。
    // 转共享后文件夹搬去了共享处，不切过去就永远看不到、也开不回来。
    // VPN 分段是原设置页 VPN 区整段搬过来（3.8.328），设置页不再留；
    // CZFVPN 那行开关不动（它只是模块开关，VPN 设置是另一回事）。
    // 第一百一十三版：共享段改动态显隐（用户 2026-12-01 21:35
    // 令「能不能去掉、不破坏功能」）——整段删掉会困住已转共享
    // 的文件夹（见上行），不做；改为：共享区除两个内置件
    // （CZFKeepAlive.dylib / CZFKeychainBridge.dylib，本机段同
    // 样列得出、管得了）外别无他物时不显示「共享」段，一旦有
    // 用户内容（文件夹/.framework/.dylib，与列表同一可见口径）
    // 自动出现、清空回只剩内置件时再藏；藏的瞬间正停在共享段
    // 就把选中段落回本机，不留空白页。
    private enum TweakTab: Hashable {
        case local, shared
    }
    @State private var selectedTab: TweakTab = .local
    @State private var czfShowSharedTab: Bool = LCTweaksView.czfSharedHasUserContent()

    // 共享区是否有「用户内容」：按列表的可见口径扫共享根——
    // 文件夹（含 .framework）与 .dylib 算数，散文件（.txt 等
    // 统计数据）不算（列表里本来也不显示）；两个内置件按基名
    // （去 .disabled 后缀）排除。目录不存在 = 从没分享过 = 无。
    private static let czfSharedBuiltInNames: Set<String> = ["CZFKeepAlive.dylib", "CZFKeychainBridge.dylib"]
    private static func czfSharedHasUserContent() -> Bool {
        let fm = FileManager()
        let base = LCPath.lcGroupTweakPath
        guard fm.fileExists(atPath: base.path),
              let files = try? fm.contentsOfDirectory(atPath: base.path) else {
            return false
        }
        for fileName in files {
            var baseName = fileName
            while baseName.hasSuffix(LCTweakItem.disabledSuffix) {
                baseName = String(baseName.dropLast(LCTweakItem.disabledSuffix.count))
            }
            if czfSharedBuiltInNames.contains(baseName) {
                continue
            }
            var isFolder: ObjCBool = false
            fm.fileExists(atPath: base.appendingPathComponent(fileName).path, isDirectory: &isFolder)
            if isFolder.boolValue {
                return true
            }
            if baseName.hasSuffix(".dylib") {
                return true
            }
        }
        return false
    }

    // 重判共享段显隐；正停在共享段而它该藏时落回本机。
    private func czfRefreshSharedTabVisibility() {
        let has = Self.czfSharedHasUserContent()
        if has != czfShowSharedTab {
            czfShowSharedTab = has
        }
        if !has && selectedTab == .shared {
            selectedTab = .local
        }
    }
    // R-1（3.8.453 修 453 红字）：.onChange 要读 sharedModel，
    // 但 LCTweaksView 本来没有这把 @EnvironmentObject——
    // 有它的是子视图 LCTweakFolderView。补上，TabView 层已注入
    // SharedModel（LCTabView:16 同款），环境里有，不会崩。
    @EnvironmentObject private var sharedModel: SharedModel

    // v174：根文件夹视图抽成一份——分段条在/不在两形态共
    // 用同一份，别抄两遍漂移。
    private var czfRootFolderView: some View {
        // 第一百一十三版：共享段被藏时即使 selectedTab
        // 还停在 .shared（重判落回本机前的瞬态），内容
        // 也按本机根渲染，绝不出现空白页。
        LCTweakFolderView(baseUrl: (selectedTab == .shared && czfShowSharedTab) ? LCPath.lcGroupTweakPath : LCPath.tweakPath, isRoot: true, onRootItemsChanged: {
            czfRefreshSharedTabVisibility()
        })
            .id(selectedTab)
    }

    // v174：分段条本体（v104 起挂顶部安全区插层，理由见
    // body 上方原注释）——本版起只在共享段真出现时才被挂
    // 载，只剩本机一段时不挂、列表直出。条本体一字未动。
    private var czfSegmentBar: some View {
        // 3.8.413：标题放这层，三个分段都有——原来只在
        // LCTweakFolderView 里设，切到 VPN 分段时
        // CZFVPNSettingsView 没设标题，导航栏空了、
        // 分段顶到屏顶、Form 满屏敞开（用户 11-11 截图）。
        // 文件夹页自己的标题（子文件夹名）更深，会盖掉这层，
        // 根目录与 VPN 都显示“模块”。
        Picker("", selection: $selectedTab) {
            Text("本机").tag(TweakTab.local)
            // 第一百一十三版：共享段按共享区内容动态显隐
            // （见 czfShowSharedTab）；藏时分段器只剩两段。
            if czfShowSharedTab {
                Text("共享").tag(TweakTab.shared)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal)
        // 第一百一十六版：纵向内边距 8→4（Spacing.xs）：
        // 白带 48→40，分段条与搜索框、与首卡的空档各近
        // 4pt（同构实测 8→4、7→3）。VPN 段落点不回退：
        // 插层变矮后 Form 的 adjustedContentInset 同步变
        // 小、首帧偏移仍恒等其负值（同构实测 −163→−155、
        // 两时刻不动），无任何滚动干预（v111 红线）。
        // 第一百二十一版：下边距曾 4→10 想补空档——
        // 第一百二十三版更正：那 6pt 加在白色条带内部、
        // 与卡片同色，真机上看不见（用户 2026-12-02
        // 14:56 截图实测：条带底 161.0pt、首格约 160pt，
        // 底色空档为 0；v121 复刻页无 TabView 外壳、搜
        // 索框落位不同，量出的 9pt 是复刻假象）。本版
        // 下边距回到 xs=4（条带贴紧控件、条顶不变、带
        // 高回到 40），空档改由列表侧的内容顶边距给
        // 出（见 LCTweakFolderView 的 czfTopContentMargin
        // 注释）；VPN 进页偏移仍恒等其负值（真结构同
        // 构实测，v111 落点不回退）。
        .padding(.top, LCTheme.Spacing.xs)
        .padding(.bottom, LCTheme.Spacing.xs)
        .frame(maxWidth: .infinity)
        .background(Color(.systemBackground))
    }

    var body: some View {
        NavigationView {
            // 第一百零四版：分段控件从 VStack 流内挪到内容顶部
            // 安全区插层（safeAreaInset）——原先 VStack{Picker; 滚动
            // 视图} 里，滚动视图首帧布局未定时帧高按整块算、偏移
            // 跟着错位：真机录屏逐帧实测，进模块页（切 Tab 回来
            // 与切分段进来都是）VPN 页内容整体比真顶部高约 32pt
            // （正好分段控件的高度），第一张卡贴控件过近；用户
            // 第一次滚动后才弹回真顶部、上下留白才对（行与行
            // 间距本身不变，错的只是整页纵向偏移）。改插层后
            // 滚动视图从第一帧就是最终帧高、顶部留白由安全区
            // 一次给准，进入即最终位置、不再跳。控件本体与
            // 内边距一字未动，底色条照旧（白色 systemBackground，
            // 与原条带实测一致），滚动时内容从条带下方过、不透出。
            // v174：分段条改条件挂载——只剩本机一段时整条撤掉、
            // 列表直出（用户 2026-12-06 点名「直接显示模块就行
            // 了」）；共享段有用户内容时（v113 口径）分段条回
            // 来、两根可切，不困住已转共享的文件夹。列表顶部
            // 空档由 LCTweakFolderView 的 czfTopContentMargin
            // 给出、与本条无关，撤条不塌间距。分段条本体与根
            // 文件夹视图抽在 body 上方（czfSegmentBar /
            // czfRootFolderView），两形态共用同一份、不抄两遍。
            Group {
                if czfShowSharedTab {
                    czfRootFolderView
                        .safeAreaInset(edge: .top, spacing: 0) {
                            czfSegmentBar
                        }
                } else {
                    czfRootFolderView
                }
            }
            .navigationTitle("lc.tabView.tweaks".loc)
            // 第一百零七版：补标题显示模式 .inline——本页是四个
            // Tab 页里唯一漏设的（设置页第一百零三版同病已修、
            // 用户真机确认）：不设时导航容器按大标题模式预留
            // 约 52pt 的标题行高、标题本身又不渲染成分段条上方
            // 一大截死空白。用户 2026-12-01 17:23 截图量过：
            // 分段条顶在 177pt（平灰空白从屏顶连到 168pt），
            // 同构小 App 模拟器复现同数（无 .inline 时分段条顶
            // 181pt、补后 129pt，整整差 52pt）；104 版的 Form
            // 回顶在无 .inline 时被这截预留抵消（模拟器四变体
            // 实测：无 .inline 时回顶前后卡片位置不变、补
            // .inline 后回顶再把卡片拨正约 35pt），两处叠加
            // 才是真机进页位置的全貌。本行只动标题显示模式，
            // 分段控件、插层与 VPN 逻辑一字未动。
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(StackNavigationViewStyle())
        // 第一百一十三版：每次进模块页先重判共享段显隐——「转
        // 共享/移回本机」发生在 App 设置页与数据管理页（本视图
        // 之外写盘），切 Tab 回来时靠这一下跟上：搬入了该段即
        // 现、搬空了即藏。页内删/导入走文件夹视图的回调即时判。
        .onAppear {
            czfRefreshSharedTabVisibility()
        }

    }
}
