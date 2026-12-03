//  CZFSourceGridView.swift
//  LiveContainerSwiftUI
//
//  源页网格模式（3.8.409）：按源分组直接显示 App——每个源一个组，
//  组头照抄列表 section 头部样式（图标 36 + 源名 + 刷新/复制/
//  删除 Menu），标题点进源详情页；组头下面是该源 App 的 LazyVGrid。
//  点 App 格子打开应用详情 sheet（与列表点行一致），安装/下载
//  走长按菜单和详情页里的按钮。列数/图标大小复用 App 页同一套
//  @AppStorage 键。

import SwiftUI
import UIKit

// 3.8.604（O-18）：已装查找表——父级一次算好，cell 只查表。
// 原来每个源 cell 各扫一遍已装列表：isInstalled 一遍、hasUpdate
// 又一遍（每遍调一次 ObjC bundleIdentifier()），插件再加两次
// fileExists；源里几十个格子 × 已装几百个 App，每刷表一次就
// 是几万次比对。查表后每格子 O(1)，行为不变：modelsByBundleID
// 保持 apps 在前、hiddenApps 在后的顺序；插件两条候选路径（新“名-包名”
// 文件夹、老只有名的文件夹）与原来 isPluginInstalled 同款。
// 3.8.649（B2）：installedModel 不再取首个——首个由扫描顺序定，
// 同包名两队各签一版、版本不同时，首个新、旧分身的更新永不检出；
// 改取最旧实例（版本 + build 最小），任一实例低于源最新版即算
// 有更新。installedModel 只有两处调用方，都是 hasUpdate 版本
// 比较（格子与 banner），启动路不走它。
struct CZFInstalledLookup {
    private let modelsByBundleID: [String: [LCAppModel]]
    private let pluginInstalledByPath: [String: Bool]

    init(apps: [LCAppModel], hiddenApps: [LCAppModel], pluginPaths: [String]) {
        var byID: [String: [LCAppModel]] = [:]
        byID.reserveCapacity(apps.count + hiddenApps.count)
        for app in apps + hiddenApps {
            guard let bid = app.appInfo.bundleIdentifier(), !bid.isEmpty else { continue }
            byID[bid, default: []].append(app)
            // 3.8.637（B1）：个人 ID 签名把 ID 改写成 `原ID.团队ID`，
            // 源里的原始 ID 按精确键查不到已装。归一键（去 10 位队尾段）
            // 再索引一份；归一键与全 ID 相同时只记一次，同一模型在
            // 同一键下不重复。installedModels 返回全部命中——两队各
            // 签一版是两个实例，都要返回（多开选实例用）。
            let normalized = czfNormalizedBundleID(bid)
            if normalized != bid {
                byID[normalized, default: []].append(app)
            }
        }
        modelsByBundleID = byID
        var plugins: [String: Bool] = [:]
        plugins.reserveCapacity(pluginPaths.count)
        for path in pluginPaths {
            plugins[path] = FileManager.default.fileExists(atPath: path)
        }
        pluginInstalledByPath = plugins
    }

    func isInstalled(bundleIdentifier: String) -> Bool {
        modelsByBundleID[bundleIdentifier] != nil
    }

    func installedModel(bundleIdentifier: String) -> LCAppModel? {
        // 3.8.649（B2）：取最旧实例——min(by:) 的谓词“a 在 b 前”
        // 当且仅当 b 比 a 新，即 a 更旧；版本相等时比 build。
        modelsByBundleID[bundleIdentifier]?.min(by: { a, b in
            czfIsNewerVersion(b.appInfo.version() ?? "", build: b.appInfo.buildVersion(), newerThan: a.appInfo.version() ?? "", installedBuild: a.appInfo.buildVersion())
        })
    }

    func installedModels(bundleIdentifier: String) -> [LCAppModel] {
        modelsByBundleID[bundleIdentifier] ?? []
    }

    func isPluginInstalled(path: String) -> Bool {
        pluginInstalledByPath[path] ?? false
    }
}

struct CZFSourceGridView: View {
    var items: [AltStoreSourcesViewModel.SourceItem]
    // S-4：详情页删源后自动 pop——详情页要活的 sources 判 item
    // 还在不在，viewModel 从源页一路递进来（只传引用、不新造）。
    var viewModel: AltStoreSourcesViewModel
    var columns: Int
    var iconSize: Int
    var filteredApps: (AltStoreSourcesViewModel.SourceItem) -> [AltStoreSourceApp]
    var isFiltering: Bool
    // 3.8.664（B2）：搜索词——czfVisibleItems 保留 source == nil 的组时
    // 按源名匹配判断（列表路 czfVisibleListEntries 同款）。
    var searchQuery: String
    var onRefresh: (AltStoreSourcesViewModel.SourceItem) -> Void
    var onInstall: (AltStoreSourceApp) -> Void
    var onInstallAsNew: (AltStoreSourceApp) -> Void
    var onDownload: (AltStoreSourceApp) -> Void
    var onDownloadVersion: (URL) -> Void
    var onRemove: (AltStoreSourcesViewModel.SourceItem) -> Void
    var isBatchMode: Bool
    var selectedIDs: Set<String>
    // S-13：详情页批量安装按钮——复用主页面板的 batchInstallSelected。
    var onBatchInstall: () -> Void
    // U10：勾选回调带源 feed URL——同一 App 在两个源里是两条
    // 记录，回调只给 app 时父视图分不清勾的是哪一个源的。
    var onToggleSelect: (URL, AltStoreSourceApp) -> Void
    // 3.8.672（B-1）：插件在途安装键集——往组头/详情页传，复用的
    // 列表行在途时变转圈；带默认值，旧调用点不传时按无在途处理。
    var dylibInstallingIDs: Set<String> = []
    // 3.8.696（F1）：本源可更新子集的算子 + 批量安装回调——往组头传，
    // 组头按本源 apps 取子集；带默认值，旧调用点不传时按无可更新处理。
    var updatableAppsForSource: ([AltStoreSourceApp]) -> [AltStoreSourceApp] = { _ in [] }
    var onUpdateSourceApps: ([AltStoreSourceApp]) -> Void = { _ in }
    // 第一百三十五版：源页手风琴——当前展开的源（nil = 全收起），
    // 与列表模式共用父级同一份展开集；带默认值，旧调用点不传时
    // expandedSourceID 为 nil。收起的源只渲染组头，内容视图
    // （CZFSourceGridGroupContentView）不实例化——格子不存在，
    // 图标请求（SourceIconView 的 .task）就不会发出，这是本版
    // 的性能本意（用户 2026-12-03 20:12：多源全铺开、几十个
    // 图标一起现加载直接卡）。过滤中与列表模式 S1 同口径：
    // 可见组一律展开显示匹配结果，不受手风琴门控。
    var expandedSourceID: URL? = nil
    var onToggleExpand: (URL) -> Void = { _ in }

    // 3.8.604（O-18）：已装查找表在父级一次算好，往下传给组
    // 内容与格子（见 CZFInstalledLookup）。sharedModel 来自
    // LCAltStoreSourcesView 同层环境（格子原来自己读它）。
    @EnvironmentObject private var sharedModel: SharedModel

    private var czfInstalledLookup: CZFInstalledLookup {
        // 插件候选路径只对源里带 dylib 最新版的 App 算（其余
        // App 不会走到 fileExists）；用源原始 apps，不复用
        // czfVisibleItems——那会把搜索过滤再跑一遍。
        let pluginPaths: [String] = items.flatMap { item in
            (item.source?.apps ?? []).flatMap { app -> [String] in
                guard let downloadURL = app.latestVersion?.downloadURL,
                      downloadURL.pathExtension.lowercased() == "dylib" else { return [] }
                let file = downloadURL.lastPathComponent
                return [
                    LCPath.tweakPath.appendingPathComponent("\(app.name)-\(app.bundleIdentifier)").appendingPathComponent(file).path,
                    LCPath.tweakPath.appendingPathComponent(app.name).appendingPathComponent(file).path
                ]
            }
        }
        return CZFInstalledLookup(apps: sharedModel.apps, hiddenApps: sharedModel.hiddenApps, pluginPaths: pluginPaths)
    }

    private var czfGridColumns: [GridItem] {
        let count = max(3, min(6, columns))
        return Array(repeating: GridItem(.flexible(), spacing: 16), count: count)
    }

    // 图标尺寸：大/中/小 = 单元宽度的 1.0 / 0.85 / 0.7（App 页同款）。
    private var czfIconFactor: CGFloat {
        switch iconSize {
        case 1: return 0.85
        case 2: return 0.7
        default: return 1.0
        }
    }

    // 低 #11：filteredApps 每源每轮算一次存起来——原来组头调一次、
    // 组内容调一次，搜索时 czfVisibleItems 的过滤又调一次（每源
    // 3 遍）；改成一次 map 出 (item, apps)，三处共用。
    private var czfVisibleItems: [(item: AltStoreSourcesViewModel.SourceItem, apps: [AltStoreSourceApp])] {
        let computed = items.map { (item: $0, apps: filteredApps($0)) }
        guard isFiltering else { return computed }
        // 3.8.664（B2）：source == nil（仍在加载/加载失败）的组，
        // 源名命中搜索词时也保留（列表路 czfVisibleListEntries 同款）——
        // 组头 + 加载中/错误块照常显示；名字不命中仍丢掉。
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return computed.filter { !$0.apps.isEmpty || ($0.item.source == nil && !query.isEmpty && $0.item.displayName.localizedCaseInsensitiveContains(query)) }
    }

    var body: some View {
        // 3.8.429 组头丢了（用户 00:51 截图实证：428 整页只有
        // 底部一个“解剖自我”组头，其余组头全没了、App 混成
        // 一大片连续网格）：428 把 Section 换成每源 VStack，
        // 但外层仍是 LazyVStack——ScrollView > LazyVStack
        // （父）> CZFSourceGridView > LazyVStack（本层）> 每源
        // VStack > 组头 + LazyVGrid，嵌套懒栈。懒栈只按需
        // 布子视图，组头这种小视图在嵌套里高度算不准/丢了，
        // 只剩网格露出来；426 的 Section 版是组头横排一行的
        // 同款毛病。修法：外层改普通 VStack（非懒），全部
        // 组头立即定高排布，确定性布局；每组内容仍是 LazyVGrid
        // （格子懒加载还在，性能不丢）。组头跟着内容一起滑走，
        // 不钉住。
        // 3.8.673 修法（红字 1-3）：ForEach 用元组 keypath
        // \.item.id 在本文件里推不出根类型（报成 Binding<C>），
        // 改按下标迭代，行身份用下标；visibleItems 只算一次。
        // 第二轮补：不用 .indices（会被解析成 indices(where:)
        // 方法），改用 0..<count（同文件 :399 已有先例）。
        let visibleItems = czfVisibleItems
        return VStack(alignment: .leading, spacing: 16) {
            ForEach(0..<visibleItems.count, id: \.self) { (index: Int) in
                let entry = visibleItems[index]
                let item = entry.item
                let apps = entry.apps
                // 第一百零六版：组内竖向间距 8→12，与 App 页
                // 竖向节奏（czfGridContent 与网格行距都是 12）
                // 统一；组头原另带 .vertical 4 的 padding，
                // 一并去掉，组头到网格正好 12、组与组之间
                // 正好外层 16，不再叠数。
                // 第一百三十五版：手风琴门控——过滤中一律展开
                // （列表模式 S1 同口径）；平时只有 expandedSourceID
                // 命中的源展开。收起时内容视图不实例化（见声明处
                // 注释），组头单独成行（源名 + 上次检查 + 展开箭头）。
                let czfIsOpen = isFiltering || expandedSourceID == item.id
                VStack(alignment: .leading, spacing: 12) {
                    CZFSourceGridGroupHeaderView(
                        item: item,
                        viewModel: viewModel,
                        apps: apps,
                        isFiltering: isFiltering,
                        onRefresh: { onRefresh(item) },
                        onInstall: onInstall,
                        onInstallAsNew: onInstallAsNew,
                        onDownload: onDownload,
                        onDownloadVersion: onDownloadVersion,
                        onRemove: { onRemove(item) },
                        isBatchMode: isBatchMode,
                        selectedIDs: selectedIDs,
                        onBatchInstall: onBatchInstall,
                        onToggleSelect: onToggleSelect,
                        dylibInstallingIDs: dylibInstallingIDs,
                        // 3.8.696（F1）：组头“更新本源全部 App”——
                        // 本源可更新子集（算子按本源 apps 取交集）+
                        // 批量安装回调；实参按声明顺序，在
                        // dylibInstallingIDs 之后。
                        updateSourceApps: updatableAppsForSource(apps),
                        onUpdateSourceApps: onUpdateSourceApps,
                        // 第一百三十五版：手风琴箭头——实参按声明
                        // 顺序，在 onUpdateSourceApps 之后。
                        isExpanded: czfIsOpen,
                        onToggleExpand: { onToggleExpand(item.id) }
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if czfIsOpen {
                        CZFSourceGridGroupContentView(
                            item: item,
                            apps: apps,
                            isFiltering: isFiltering,
                            // 3.8.604（O-18）：已装查找表往下传，格子只查表。
                            installedLookup: czfInstalledLookup,
                            columns: czfGridColumns,
                            iconFactor: czfIconFactor,
                            onRefresh: { onRefresh(item) },
                            onInstall: onInstall,
                            onInstallAsNew: onInstallAsNew,
                            onDownload: onDownload,
                            onDownloadVersion: onDownloadVersion,
                            onRemove: { onRemove(item) },
                            isBatchMode: isBatchMode,
                            selectedIDs: selectedIDs,
                            onToggleSelect: onToggleSelect
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// 一个源的组头（标题推入源详情页）：独立出来，供每源 VStack
// （组头 + 内容）用。样式照抄 AltStoreSourceSectionView。
struct CZFSourceGridGroupHeaderView: View {
    let item: AltStoreSourcesViewModel.SourceItem
    // S-4：只往详情页传，不在组头用。
    let viewModel: AltStoreSourcesViewModel
    let apps: [AltStoreSourceApp]
    let isFiltering: Bool
    let onRefresh: () -> Void
    let onInstall: (AltStoreSourceApp) -> Void
    let onInstallAsNew: (AltStoreSourceApp) -> Void
    let onDownload: (AltStoreSourceApp) -> Void
    let onDownloadVersion: (URL) -> Void
    let onRemove: () -> Void
    let isBatchMode: Bool
    let selectedIDs: Set<String>
    // S-13：只往详情页传，不在组头用。
    let onBatchInstall: () -> Void
    let onToggleSelect: (URL, AltStoreSourceApp) -> Void
    // 3.8.672（B-1）：插件在途安装键集——只往详情页传，不在组头用。
    let dylibInstallingIDs: Set<String>
    // 3.8.696（F1）：本源可更新子集 + 批量安装回调——父级按
    // czfStableID 与该源 apps 取交集算好；空即无菜单项。
    let updateSourceApps: [AltStoreSourceApp]
    let onUpdateSourceApps: ([AltStoreSourceApp]) -> Void
    // 第一百三十五版：手风琴展开态 + 箭头回调——带默认值，旧
    // 调用点不传时按展开处理（箭头点了无反应，不改变旧观感
    // 之外的任何行为）；源页调用点必传。
    let isExpanded: Bool
    let onToggleExpand: () -> Void

    // 第一百零六版：组头文字晕影用（见下面源名/角标/上次检查
    // 三处 .shadow；第一百三十五版已随 App 页同口径砍成单层）。
    @Environment(\.colorScheme) private var colorScheme

    // 3.8.673 修法（第四轮红字 1）：显式 init——带默认值的
    // dylibInstallingIDs 在 memberwise init 下调用点报
    // extra argument，显式声明兜底；参数顺序与声明一致，
    // dylibInstallingIDs 仍带默认值，旧调用点可省。
    init(item: AltStoreSourcesViewModel.SourceItem, viewModel: AltStoreSourcesViewModel, apps: [AltStoreSourceApp], isFiltering: Bool, onRefresh: @escaping () -> Void, onInstall: @escaping (AltStoreSourceApp) -> Void, onInstallAsNew: @escaping (AltStoreSourceApp) -> Void, onDownload: @escaping (AltStoreSourceApp) -> Void, onDownloadVersion: @escaping (URL) -> Void, onRemove: @escaping () -> Void, isBatchMode: Bool, selectedIDs: Set<String>, onBatchInstall: @escaping () -> Void, onToggleSelect: @escaping (URL, AltStoreSourceApp) -> Void, dylibInstallingIDs: Set<String> = [], updateSourceApps: [AltStoreSourceApp] = [], onUpdateSourceApps: @escaping ([AltStoreSourceApp]) -> Void = { _ in }, isExpanded: Bool = true, onToggleExpand: @escaping () -> Void = {}) {
        self.item = item
        self.viewModel = viewModel
        self.apps = apps
        self.isFiltering = isFiltering
        self.onRefresh = onRefresh
        self.onInstall = onInstall
        self.onInstallAsNew = onInstallAsNew
        self.onDownload = onDownload
        self.onDownloadVersion = onDownloadVersion
        self.onRemove = onRemove
        self.isBatchMode = isBatchMode
        self.selectedIDs = selectedIDs
        self.onBatchInstall = onBatchInstall
        self.onToggleSelect = onToggleSelect
        self.dylibInstallingIDs = dylibInstallingIDs
        self.updateSourceApps = updateSourceApps
        self.onUpdateSourceApps = onUpdateSourceApps
        self.isExpanded = isExpanded
        self.onToggleExpand = onToggleExpand
    }

    var body: some View {
        // 3.8.660（F2）：各源上次成功检查时间——标题下一行 footnote，
        // 与列表组头同款文案（viewModel.czfLastCheckedText，从未成功
        // 过为“尚未检查”）；组头原来只有标题一行，时间行与标题行距 2pt。
        VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .center, spacing: 12) {
            // 第一百三十五版：手风琴展开箭头——位置与列表组头
            // 同款（标题行最左）；标题本体仍是推入详情页的
            // NavigationLink，导航行为一字未动，箭头是独立按钮。
            Button(action: onToggleExpand) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "收起" : "展开")
            NavigationLink {
                CZFSourceDetailView(
                    item: item,
                    viewModel: viewModel,
                    filteredApps: apps,
                    isFiltering: isFiltering,
                    onRefresh: onRefresh,
                    onInstall: onInstall,
                    onInstallAsNew: onInstallAsNew,
                    onDownload: onDownload,
                    onDownloadVersion: onDownloadVersion,
                    onRemove: onRemove,
                    isBatchMode: isBatchMode,
                    selectedIDs: selectedIDs,
                    onBatchInstall: onBatchInstall,
                    onToggleSelect: onToggleSelect,
                    dylibInstallingIDs: dylibInstallingIDs,
                    // 3.8.700（F3）：详情页头菜单也要“更新本源全部
                    // App”——27 轮 F1 只进了组头菜单，组头推入的详情
                    // 页没往下传；两参原样转发。
                    updateSourceApps: updateSourceApps,
                    onUpdateSourceApps: onUpdateSourceApps
                )
            } label: {
                HStack(spacing: 10) {
                    SourceIconView(url: item.primaryIconURL)
                        // 组头瘦身（3.8.419，建议第 4 条）：图标 36→28、
                        // 标题 title2→title3（小一号），组头少占地方。
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: LCTheme.appIconRadius(forSide: 28), style: .continuous))
                    Text(item.source?.name ?? item.displayName)
                        .font(.system(.title3).bold())
                        // 低 #64：源名加 lineLimit(1)，超长源名截断、
                        // 不挤占右侧 Menu（超大字体下也不挤）。
                        .lineLimit(1)
                        // 第一百零六版：壁纸全屏后组头直接压在
                        // 照片上，源名补 App 页格子名字同款晕影
                        // （第九十/九十三版口径），深浅区域都读
                        // 得清；无背景图时晕影色与系统底同向、
                        // 观感不变。
                        // 第一百三十五版：双层砍单层——与 App 页
                        // 第一百三十四版同口径，删 radius 8 宽晕
                        // 层（离屏模糊最贵），留 radius 4 主层。
                        .shadow(color: colorScheme == .dark ? .black.opacity(0.95) : .white.opacity(0.95), radius: 4, x: 0, y: 0)
                    // 3.8.718（F-1）：组头常显“n 个可更新”角标——
                    // 与菜单“更新本源全部 App（n）”同一份
                    // updateSourceApps（暂停源子集天然为 0）；无更
                    // 新不显示。lineLimit + fixedSize，不挤竖排。
                    if !updateSourceApps.isEmpty {
                        Text("\(updateSourceApps.count) 个可更新")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            // 第一百零六版：与源名同款晕影；
                            // 第一百三十五版同砍单层（见源名处）。
                            .shadow(color: colorScheme == .dark ? .black.opacity(0.95) : .white.opacity(0.95), radius: 4, x: 0, y: 0)
                    }
                }
            }
            .buttonStyle(.plain)
            // 3.8.658（F2）：停用后组头补“已暂停”小字。
            if viewModel.isSourcePaused(item.url) {
                Text("已暂停")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            // 第一百三十五版：收起时刷新失败无处显示（错误块在
            // 未展开的内容里）——与列表组头同款补小黄三角，展开
            // 看原因；展开/过滤/加载中不重复显示。
            if item.error != nil && !isExpanded && !isFiltering && !item.isLoading {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundColor(.orange)
            }
            if item.isLoading {
                ProgressView()
            } else {
                Menu {
                    Button("lc.sources.refresh".loc, systemImage: "arrow.clockwise", action: onRefresh)
                    // 3.8.658（F2）：暂停检查更新（与列表组头同款）。
                    Button(viewModel.isSourcePaused(item.url) ? "lc.sources.resumeUpdates".loc : "lc.sources.pauseUpdates".loc, systemImage: viewModel.isSourcePaused(item.url) ? "play.fill" : "pause.fill") {
                        viewModel.togglePauseSource(item.url)
                    }
                    Button("复制源链接", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = item.url.absoluteString
                    }
                    // 3.8.696（F1）：更新本源全部 App——与列表组头同款
                    //（本源可更新子集，无子集不出现，暂停源子集天然
                    // 为 0）；批量态下不给（删源同款口径）。
                    if !isBatchMode, !updateSourceApps.isEmpty {
                        Button("更新本源全部 App（\(updateSourceApps.count)）", systemImage: "arrow.down.circle") {
                            onUpdateSourceApps(updateSourceApps)
                        }
                    }
                    // 3.8.686（B1）：批量态下不给“删除源”——与列表组头
                    // 同款（LCAltStoreSourcesView）：删源不碰视图层
                    // selectedIDs，删完选中集变幽灵、顶栏“安装”仍亮、
                    // 点下去静默空跑；刷新/暂停/复制照常留（只读）。
                    if !isBatchMode {
                        Button("lc.sources.removeSource".loc, systemImage: "trash", role: .destructive, action: onRemove)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .imageScale(.large)
                        .foregroundColor(.secondary)
                        // 低 #63：Menu label 补无障碍标签，VoiceOver
                        // 能读出“更多操作”。
                        .accessibilityLabel("更多操作")
                }
            }
        }
            Text(viewModel.czfLastCheckedText(for: item.url))
                .font(.footnote)
                .foregroundStyle(.secondary)
                // 第一百零六版：与源名同款晕影（压在照片上
                // 读得清，口径见上）；第一百三十五版同砍单层。
                .shadow(color: colorScheme == .dark ? .black.opacity(0.95) : .white.opacity(0.95), radius: 4, x: 0, y: 0)
        }
    }
}

// 一个源的组：组头（标题推入源详情页）+ 该源 App 的网格 / 空态 /
// 错误块 / 加载态。组头样式照抄 AltStoreSourceSectionView。
// 一组的内容（错误/空提示/App 网格/加载中）：3.8.428 起由
// CZFSourceGridView 的每源 VStack 直接拼组头 + 本视图，
// 不再走 Section（组头横排 bug，见 body 注释）。
struct CZFSourceGridGroupContentView: View {
    let item: AltStoreSourcesViewModel.SourceItem
    let apps: [AltStoreSourceApp]
    let isFiltering: Bool
    // 3.8.604（O-18）：父级一次算好的已装查找表，往下传给格子。
    let installedLookup: CZFInstalledLookup
    let columns: [GridItem]
    let iconFactor: CGFloat
    let onRefresh: () -> Void
    let onInstall: (AltStoreSourceApp) -> Void
    let onInstallAsNew: (AltStoreSourceApp) -> Void
    let onDownload: (AltStoreSourceApp) -> Void
    let onDownloadVersion: (URL) -> Void
    let onRemove: () -> Void
    let isBatchMode: Bool
    let selectedIDs: Set<String>
    let onToggleSelect: (URL, AltStoreSourceApp) -> Void

    // 第一百三十五版：单元宽在组内容层按屏宽纯计算、传进格子，
    // 格子不再逐格挂 GeometryReader 量测——与 App 页第一百三十
    // 四版同款定稿。总宽 = 屏宽 − 页面左右 padding 32（源页对
    // CZFSourceGridView 恒 .padding(.horizontal) 16/侧、整宽呈
    // 现），列距 = 行内 HStack 间距 16：单元宽 =（总宽 −（列
    // 数−1）×16）/ 列数，与 flexible 排布的实测同值。已知边界
    // 与 134 版同：分屏等非整宽窗口下此式偏大，当前呈现路径
    // 无此形态，届时再议。
    private var czfCellWidth: CGFloat {
        let count = max(1, columns.count)
        let total = UIScreen.main.bounds.width - 32
        return (total - CGFloat(count - 1) * 16) / CGFloat(count)
    }

    var body: some View {
        // 组头瘦身（3.8.419，建议第 4 条）：副标题/host 行删掉，
        // 收到详情页里（CZFSourceDetailView 本来就显示 subtitle），
        // 组头只剩标题一行，少占地方。
        Group {
            // S1：有缓存 source 时先显示 App 网格，刷新失败只在
            // 网格上方贴一行小提示；无缓存时仍走下面的大错误块。
            if let source = item.source {
                VStack(alignment: .leading, spacing: 12) {
                    if let error = item.error {
                        CZFSourceRefreshErrorRow(error: error, onRefresh: onRefresh)
                    }
                    if apps.isEmpty {
                        Text("lc.sources.section.noApps".loc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        // 3.8.433 滑动闪烁（用户 09:57 报：组显示出来了，
                        // 但滑动时有时显示有时不显示）：每组内容是
                        // LazyVGrid，懒格子在 ScrollView 里高度按可
                        // 见行算，滑着滑着高度变、下面的组头跟着跳，
                        // 看着像时有时无。改成实格子：按列数切行，
                        // VStack + HStack 全量渲染，高度一开始就定
                        // 死，滑动不再跳。组里最多几十个格子，全量
                        // 渲染没压力。
                        let czfColCount = max(1, columns.count)
                        let czfRows = stride(from: 0, to: apps.count, by: czfColCount).map { czfStart in
                            Array(apps[czfStart..<min(czfStart + czfColCount, apps.count)])
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(czfRows.indices, id: \.self) { czfRowIndex in
                                HStack(spacing: 16) {
                                    ForEach(czfRows[czfRowIndex], id: \.czfStableID) { app in
                                        CZFSourceAppGridCell(
                                            app: app,
                                            source: source,
                                            iconFactor: iconFactor,
                                            // 第一百三十五版：单元宽由组
                                            // 内容层算好传入（见 czfCellWidth）。
                                            cellWidth: czfCellWidth,
                                            isBatchMode: isBatchMode,
                                            // U10：勾选键 = 源 feed URL + czfStableID
                                            //（包名 + 名字），同一 App 在两个源里不再
                                            // 两边同打勾，同源双变体也不再共用一个键。
                                            isSelected: selectedIDs.contains(czfSourceSelectionKey(sourceURL: item.url, app: app)),
                                            onToggleSelect: { onToggleSelect(item.url, app) },
                                            onInstall: onInstall,
                                            onInstallAsNew: onInstallAsNew,
                                            onDownload: onDownload,
                                            onDownloadVersion: onDownloadVersion,
                                            // 3.8.604 修法：成员初始化实参须按声明顺序——
                                            // installedLookup 在声明里是末位，放末尾。
                                            installedLookup: installedLookup
                                        )
                                        .frame(maxWidth: .infinity)
                                    }
                                    // 末行不满时补透明占位，格子宽度与满行一致。
                                    ForEach(0..<(czfColCount - czfRows[czfRowIndex].count), id: \.self) { _ in
                                        Color.clear.frame(maxWidth: .infinity)
                                    }
                                }
                            }
                        }
                    }
                }
            } else if let error = item.error {
                CZFSourceGridErrorView(error: error, onRefresh: onRefresh)
            } else if item.isLoading {
                ProgressView("lc.sources.loading".loc)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // 设置 #33：error 与 source 同时为 nil 且不在加载
                // 时（如加载结束无源无错），之前整个 Group 渲染
                // 为空、只剩组头；补空态文案。
                Text("lc.sources.section.noApps".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// 错误块：照抄列表 section 的错误块样式。
struct CZFSourceGridErrorView: View {
    let error: String
    let onRefresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("lc.sources.section.error".loc)
                .font(.subheadline)
                .bold()
            Text(error)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("lc.sources.refresh".loc, action: onRefresh)
                .font(.footnote)
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: LCTheme.Radius.card)
                .fill(Color(uiColor: UIColor.secondarySystemBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: LCTheme.Radius.card)
                        .strokeBorder(LCTheme.ColorToken.cardStroke, lineWidth: 1)
                )
        )
    }
}

// S1 刷新失败一行小提示（有缓存时用）：只占一行，不盖住已缓存
// 的 App 网格/列表；无缓存时仍走上面的 CZFSourceGridErrorView
// 大块。文案走现成 .loc key（lc.sources.section.error /
// lc.sources.refresh），无中文写死。
struct CZFSourceRefreshErrorRow: View {
    let error: String
    let onRefresh: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
            // O-17：之前只渲染通用标题，error 参数根本没用，
            // 失败原因看不到。同一行内把原因接在标题后面，
            // 仍一行（lineLimit 1，超长截断），不改布局结构。
            Text("\("lc.sources.section.error".loc)：\(error)")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button("lc.sources.refresh".loc, action: onRefresh)
                .font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// App 格子：大图标 + 下方单行 App 名，图标宽 = 单元宽 × 系数，
// 最小 44，圆角走 LCTheme 比例。单元宽由组内容层按屏宽纯计算
// 传入（第一百三十五版撤逐格 GeometryReader，见 cellWidth）。
// 点格子：批量模式切勾选，非批量打开应用详情 sheet（与列表
// 点行一致）；长按菜单：安装 / 多开安装 / 下载 / 应用详情，
// 历史版本下载在详情 sheet 的“版本信息”里。
struct CZFSourceAppGridCell: View {
    let app: AltStoreSourceApp
    let source: AltStoreSource
    var iconFactor: CGFloat
    // 第一百三十五版：本格单元宽（组内容层 CZFSourceGridGroup-
    // ContentView.czfCellWidth 按屏宽算好传入）；图标区正方形
    // 边长与图标边长都由它算，格子不再自量。
    var cellWidth: CGFloat
    var isBatchMode: Bool
    var isSelected: Bool
    var onToggleSelect: () -> Void
    var onInstall: (AltStoreSourceApp) -> Void
    var onInstallAsNew: (AltStoreSourceApp) -> Void
    var onDownload: (AltStoreSourceApp) -> Void
    var onDownloadVersion: (URL) -> Void
    // 3.8.604（O-18）：父级一次算好的已装查找表，格子只查表。
    let installedLookup: CZFInstalledLookup

    @State private var showDetail = false

    // 3.8.694（F1）：忽略后本地刷新触发——与列表行 @State
    // ignoreRefresh 同款（LCAltStoreSourcesView :3461）。
    @State private var ignoreRefresh = false

    // 3.8.700（B2）：长按菜单“打开”的多实例选择器 + 启动失败提示——
    // 照抄详情页骨架（LCAltStoreSourcesView :4139 起，25 轮 F2 同款
    // 口径）：行私有 state 够不着，只能照抄，不是复用。
    @State private var czfShowInstancePicker = false
    @State private var czfLaunchError: String?

    // 已安装标记（用户 12:03 令）：源里已装的 App，图标右上角打
    // 绿勾，免得重复装。App 部分判据与 LCSourceAppBanner.isInstalled
    // 同款：已装 + 隐藏 App 里按 bundleIdentifier 匹配；插件
    // 再加 isPluginInstalled 磁盘检查（见下面）。
    private var isInstalled: Bool {
        if installedLookup.isInstalled(bundleIdentifier: app.bundleIdentifier) {
            return true
        }
        // 已装插件也打绿勾：格子没有列表行那种“已安装”绿字
        // 牌（LCSourceAppBanner 的 dylib 分支），绿勾就是格
        // 子里唯一的已装标记，不认插件会让已装插件看着像没
        // 装。判据与 installTweak 同款：tweak 文件夹里有该
        // 插件文件（“名-包名”新文件夹，老版只有名的也认）。
        // 注：旧注释写反了（写着“不打勾”却返回 isPluginInstalled），
        // 以代码为准，注释按代码改过来。
        return isPluginInstalled
    }

    private var isPluginInstalled: Bool {
        guard let downloadURL = app.latestVersion?.downloadURL,
              downloadURL.pathExtension.lowercased() == "dylib" else { return false }
        // 文件夹名与 installTweak 同款“名-包名”；老版只有
        // app.name 的文件夹也认（已装的插件不用重装）。
        // 3.8.604（O-18）：fileExists 只在父级算一次、结果放
        // 表里（见 CZFInstalledLookup），这里只查表，不再每
        // 渲染调两次磁盘 stat。
        let file = downloadURL.lastPathComponent
        let newPath = LCPath.tweakPath.appendingPathComponent("\(app.name)-\(app.bundleIdentifier)").appendingPathComponent(file).path
        if installedLookup.isPluginInstalled(path: newPath) { return true }
        let oldPath = LCPath.tweakPath.appendingPathComponent(app.name).appendingPathComponent(file).path
        return installedLookup.isPluginInstalled(path: oldPath)
    }

    // 有更新角标（用户 17:49 令“源有更新也显示下角标”）：
    // 源里版本比已装新 → 图标右上角打更新角标。判据与
    // LCSourceAppBanner.hasUpdate 同款（已装版本比较 +
    // 忽略的版本不算）。列表行早就有橙色“更新”按钮，网格
    // 格子一直只有绿勾、看不出哪个有更新。有更新就说明
    // 已装，角标代替绿勾（不叠两层）；批量模式下勾选圈优先。
    private var hasUpdate: Bool {
        _ = ignoreRefresh
        // latest 先解包：latestVersion?.buildVersion 是 String??（双层
        // 可选），直接传给 String? 参数编不过；解包后 buildVersion
        // 是 String?，单层。
        // 3.8.604（O-18）：已装模型改查表——原来又扫一遍已装
        // 列表（与 isInstalled 各一遍）；版本比较逻辑不动。
        guard let latest = app.latestVersion,
              let installed = installedLookup.installedModel(bundleIdentifier: app.bundleIdentifier) else { return false }
        let sourceVersion = latest.version
        if CZFUpdateIgnore.isIgnoredStored(CZFUpdateIgnore.ignoredVersion(for: app.bundleIdentifier), version: sourceVersion, build: latest.buildVersion) { return false }
        return czfIsNewerVersion(sourceVersion, build: latest.buildVersion, newerThan: installed.appInfo.version(), installedBuild: installed.appInfo.buildVersion())
    }

    // 3.8.700（B2）：长按菜单“打开”判据——与详情页 czfDetailShowOpen
    // 同款（非 dylib、已装、无更新）；hasUpdate 已含忽略口径。
    private var czfGridIsDylib: Bool {
        app.latestVersion?.downloadURL.pathExtension.lowercased() == "dylib"
    }
    private var czfGridShowOpen: Bool {
        !czfGridIsDylib && isInstalled && !hasUpdate
    }

    // 3.8.700（B2）：格子内“打开”——照抄详情页 czfOpenInstalled
    // 骨架（LCAltStoreSourcesView :4139 起）：单实例先过锁守卫再
    // runApp，失败写本格 czfLaunchError 弹；多实例弹本格实例选择器
    //（挂在格子自己身上，见 body 末尾；列表行两 sheet 同链先例）。
    private func czfOpenInstalled() {
        let matches = installedLookup.installedModels(bundleIdentifier: app.bundleIdentifier)
        if matches.count == 1, let only = matches.first {
            Task {
                guard await only.czfAuthenticateIfLocked() else { return }
                do {
                    try await only.runApp()
                } catch {
                    await MainActor.run { czfLaunchError = error.localizedDescription }
                }
            }
        } else if matches.count > 1 {
            czfShowInstancePicker = true
        }
    }

    // 3.8.700（B2）：实例选择器单抽一个 builder——body 已大，sheet
    // 内容不直接塞进 body 表达式（3.8.688 体检查超时教训）。内容
    // 照抄详情页那份（LCAltStoreSourcesView :4161 起）。
    @ViewBuilder
    private var czfInstancePickerSheet: some View {
        NavigationView {
            List(installedLookup.installedModels(bundleIdentifier: app.bundleIdentifier), id: \.self) { model in
                Button {
                    czfShowInstancePicker = false
                    Task {
                        guard await model.czfAuthenticateIfLocked() else { return }
                        do {
                            try await model.runApp()
                        } catch {
                            await MainActor.run { czfLaunchError = error.localizedDescription }
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.appInfo.displayName())
                            .font(.system(size: 15)).bold()
                        Text("容器 \(model.uiSelectedContainer?.name ?? model.uiSelectedContainer?.folderName ?? "") · 版本 \(model.appInfo.version())")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("选择要打开的实例")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { czfShowInstancePicker = false }
                }
            }
        }
    }

    // 设置 #37：App 名晕影按 colorScheme 换色——浅色白晕影、
    // 深色黑晕影；原来写死白晕影，深色模式下白字 + 白晕影
    // 配浅色背景看不清。
    @Environment(\.colorScheme) private var colorScheme

    // 3.8.694（F1）：格子长按菜单单抽一个 builder——body 体检查
    // 超时的教训（3.8.688/692 同款拆法）：菜单内容一字不动，只换
    // 宿主；新增忽略两项一并放在这里，不再撑大 body。
    @ViewBuilder
    private var czfGridContextMenu: some View {
            // 3.8.684（B3）：批量态下只留“应用详情”（只读开单）——
            // 点按/双击已设防，长按再点“安装”会绕过批量队列当场
            // 单装，底栏已选数与实际安装脱节；App 页网格同款
            // （低 #9：批量态下不挂菜单，这里留详情不断路）。
            if isBatchMode {
                Button("应用详情", systemImage: "info.circle") {
                    showDetail = true
                }
            } else {
                // 3.8.684（F2）：固定到面板——与列表行菜单同款
                // （LCSourceAppBanner），文案按固定态翻，0 新 key。
                Button {
                    CZFPinnedAppsStore.shared.toggleSourcePin(app)
                } label: {
                    Label(CZFPinnedAppsStore.shared.isSourcePinned(app) ? "取消固定" : "固定到面板", systemImage: CZFPinnedAppsStore.shared.isSourcePinned(app) ? "pin.slash" : "pin")
                }
                // 3.8.694（F1）：忽略此版本 / 取消忽略更新——与列表行
                // 菜单同款（LCAltStoreSourcesView czfBannerContextMenu）；
                // 格子看得到更新角标却没法忽略，必须切回列表模式。
                // 批量态下不提供（点按已设防，长按改忽略名单会绕过
                // 批量流程）；复制两项照常留（只读）。
                if hasUpdate, let latest = app.latestVersion {
                    Button {
                        CZFUpdateIgnore.setIgnored(CZFUpdateIgnore.ignoredKey(version: latest.version, build: latest.buildVersion), for: app.bundleIdentifier)
                        ignoreRefresh.toggle()
                        NotificationCenter.default.post(name: Notification.Name("CZFRecomputeUpdatableCache"), object: nil)
                    } label: {
                        Label("忽略此版本", systemImage: "bell.slash")
                    }
                }
                if CZFUpdateIgnore.isIgnored(app) {
                    Button {
                        CZFUpdateIgnore.setIgnored(nil, for: app.bundleIdentifier)
                        ignoreRefresh.toggle()
                        NotificationCenter.default.post(name: Notification.Name("CZFRecomputeUpdatableCache"), object: nil)
                    } label: {
                        Label("取消忽略更新", systemImage: "bell")
                    }
                }
                // 3.8.700（B2）：已装最新版时“安装”变“打开”——与详情页
                // 顶部按钮、列表行绿色“打开”同款判据（czfGridShowOpen）；
                // 有更新/未装/dylib 时仍是“安装”，老行为。
                if czfGridShowOpen {
                    Button("lc.common.open".loc, systemImage: "play.fill") {
                        czfOpenInstalled()
                    }
                } else {
                    Button("lc.common.install".loc, systemImage: "square.and.arrow.down") {
                        onInstall(app)
                    }
                }
                Button("新建", systemImage: "plus.square.on.square") {
                    onInstallAsNew(app)
                }
                Button("lc.common.download".loc, systemImage: "arrow.down.circle") {
                    onDownload(app)
                }
                Button("应用详情", systemImage: "info.circle") {
                    showDetail = true
                }
            }
            // 3.8.686（F2）：复制版本号 / 复制 Bundle ID——与列表行
            // 菜单同款（LCAltStoreSourcesView :3540-3558，3.8.682）；
            // 版本号读不到或为 "?" 时不显示；只读，不碰批量队列，
            // 批量态下照常留（行菜单 B2 同款口径）。标题硬编码中文。
            // 0 新 key。
            if let version = app.latestVersion?.version, version != "?" {
                Button {
                    // 3.8.704（B-1）：复制带 build 的版本号，与详情页
                    // 版本行文案（czfVersionWithBuild）同一值。
                    UIPasteboard.general.string = app.latestVersion?.czfVersionWithBuild
                } label: {
                    Label("复制版本号", systemImage: "doc.on.doc")
                }
            }
            Button {
                UIPasteboard.general.string = app.bundleIdentifier
            } label: {
                Label("复制 Bundle ID", systemImage: "doc.on.doc")
            }
            // 3.8.698（F3）：复制下载链接——格子是唯一复制不到下载
            // 链接的入口（列表行卡片与详情页顶部都有复制）。放复制
            // 两项所在的批量态分支之外，批量态下照常留（只读，不碰
            // 批量队列）；无最新版下载链接时不显示。
            if let downloadURL = app.latestVersion?.downloadURL {
                Button {
                    UIPasteboard.general.string = downloadURL.absoluteString
                } label: {
                    Label("复制下载链接", systemImage: "doc.on.doc")
                }
            }
    }

    var body: some View {
        VStack(spacing: 6) {
            // 第一百三十五版：逐格 GeometryReader 归零（App 页
            // 第一百三十四版同款）——图标区改固定边长正方形
            // （边长 = 传入的单元宽），图标在帧内居中（原靠
            // .position 居中于量到的格宽正方形，视觉等价）。
            // U11 钳制公式逐字保留：边长不小于 44、但不许超出
            // 单元宽（屏宽 ≤375pt 时单元不足 44pt，旧写法图标
            // 比格子宽、盖住相邻格子）；iconFactor 逻辑不动。
            let czfIconSide = min(max(cellWidth * iconFactor, 44), cellWidth)
            SourceIconView(url: app.iconURL)
                .frame(width: czfIconSide, height: czfIconSide)
                // 图标圆角（UI 换新第一版）：原写死 14，改走
                // LCTheme 统一比例，与 App 页三态同口径。
                .clipShape(RoundedRectangle(cornerRadius: LCTheme.appIconRadius(forSide: czfIconSide), style: .continuous))
                // 图标淡底影（3.8.422，建议第 2 条）：很淡的一层黑影
                // （opacity 0.15），只把图标从亮背景（天空/云）上托
                // 出来一点；不是 418 撤掉的那种卡片底，别回去了。
                .shadow(color: .black.opacity(0.15), radius: 4, x: 0, y: 2)
                .frame(width: cellWidth, height: cellWidth)
            Text(app.name)
                // 名字（3.8.421，建议第 3、4 条）：原两行口径——
                // 长名字自动缩小（minimumScaleFactor 0.7）、最多
                // 两行、超长截断加省略号；白晕影加粗（opacity
                // 0.85→0.95、radius 3→4），黑字压在黑佛像上也
                // 能读；深色模式用黑晕影（设置 #37）。
                // 第一百零二版：用户 09:41 截图实报英文名在格子
                // 里断词折行（LiveContai/ner、SideInstall/er、
                // IPALocaliz/er、PancakeSt/ore）很难看——改单
                // 行：放不下尾部省略，绝不断词折行；缩字号
                // （minimumScaleFactor）一并去掉，免得先缩后截
                // 口径含糊；名字行高随单行由 34 收回 18。晕影
                // 不动。
                .font(.footnote)
                .lineLimit(1)
                .truncationMode(.tail)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 18, alignment: .top)
                // 第一百零六版：补宽幅弱影层——App 页格子名字
                // 是双层晕影（第九十三版补齐），源格子此前只有
                // 主层，压在照片深色区域糊；补成同款双层。
                // 第一百三十五版：与 App 页第一百三十四版同口径
                // 砍回单层（删 radius 8 宽晕层，留 radius 4 主层）。
                .shadow(color: colorScheme == .dark ? .black.opacity(0.95) : .white.opacity(0.95), radius: 4, x: 0, y: 0)
        }
        // 去阴影（3.8.418）：格子上的 AppBannerBG 卡片底撤掉——
        // 416 加的卡片在白底上看着像一层阴影，用户 19:09 报
        // “源有阴影”。源页格子回扁平（裸图标 + 名字），与 App
        // 页格子一样，两页都无阴影。
        .contentShape(Rectangle())
        .onTapGesture {
            if isBatchMode {
                onToggleSelect()
            } else {
                showDetail = true
            }
        }
        // 低 #54：补双击进详情，与 App 格子“单击启动、双击进设置”
        // 的手势结构一致。双击与单击同动作（都开详情），不用
        // exclusively——单点不用等双击超时、立即开详情；双击时
        // 单点先触发一次、再触发双击，showDetail 置 true 幂等，
        // sheet 只开一次。批量模式下双击不做事（单点已勾选）。
        .onTapGesture(count: 2) {
            if !isBatchMode {
                showDetail = true
            }
        }
        // 低 #63：格子是 onTapGesture 触发，VoiceOver 能触发但无
        // 按钮 traits；补 .isButton（名字 Text 由 VoiceOver 读出）。
        .accessibilityAddTraits(.isButton)
        .overlay(alignment: .topTrailing) {
            if isBatchMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(isSelected ? LCThemeColor.accent : .secondary)
                    .background(Color(.systemBackground).opacity(0.85), in: Circle())
                    // 低 #55：勾选圈向外偏移，别压在图标一角。
                    .offset(x: 6, y: -6)
            } else if hasUpdate {
                // 3.8.700（F2）：有更新角标可点——一点即更新（列表行橙色
                // “更新”按钮同款动作，onInstall 双路都处理）；图标不变。
                // 点按钮不开详情：按钮嵌在带 onTapGesture 的格子里，
                // 点按钮只走按钮（列表行同款先例）。padding 把可点框
                // 撑到 44pt，offset 反向补 12pt 回来，图标视觉位置
                // 与原来一致（44 框居中会把图标往里推 12pt）。
                Button {
                    onInstall(app)
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundColor(.red)
                        .background(Color(.systemBackground).opacity(0.85), in: Circle())
                        .padding(12)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                // 无障碍：纯图标按钮补标签，文案沿用列表行同款
                // 动作的按钮标题“更新”。
                .accessibilityLabel("更新")
                .offset(x: 18, y: -18)
            } else if isInstalled {
                // 已安装标记（用户 12:03 令）：绿勾打在图标右上角，
                // 与批量勾选圈同位置同偏移；批量模式下勾选圈优先，
                // 已安装标记不抢位置。
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundColor(.green)
                    .background(Color(.systemBackground).opacity(0.85), in: Circle())
                    .offset(x: 6, y: -6)
                    // 无障碍：纯图标状态徽标补标签，文案沿用列表行
                    // 的“已安装”绿字（格子没有那行字，靠徽标传达）。
                    .accessibilityLabel("已安装")
            }
        }
        .contextMenu { czfGridContextMenu }
        .sheet(isPresented: $showDetail) {
            LCSourceAppDetailView(app: app, source: source, onDownloadVersion: onDownloadVersion, onInstall: onInstall, onInstallAsNew: onInstallAsNew, installedLookup: installedLookup)
        }
        // 3.8.700（B2）：实例选择器 + 启动失败本地弹——挂在本格上
        //（列表行两 sheet 同链先例：showDetail 后再挂一个 sheet，
        // 两单不同时开；launchError 挂本格，父级够不着也不经过它）。
        .sheet(isPresented: $czfShowInstancePicker) {
            czfInstancePickerSheet
        }
        .alert("lc.common.error".loc, isPresented: Binding(get: { czfLaunchError != nil }, set: { if !$0 { czfLaunchError = nil } })) {
            Button("lc.common.ok".loc, role: .cancel) { czfLaunchError = nil }
        } message: {
            Text(czfLaunchError ?? "")
        }
    }
}

// 源详情页（组头标题推入）：头部（图标 + 源名 + 刷新/复制/
// 删除 Menu）+ subtitle/host + 错误块 + App 列表，App 列表
// 复用 CZFSourceAppListView，与列表 section 展开后同一份。
struct CZFSourceDetailView: View {
    let item: AltStoreSourcesViewModel.SourceItem
    // S-4：源被删后详情页自动 pop——observe 活的 sources，
    // item.id 不在即 dismiss（刷新只改字段不删 id，不会误 pop）。
    @ObservedObject var viewModel: AltStoreSourcesViewModel
    @Environment(\.dismiss) private var dismiss
    let filteredApps: [AltStoreSourceApp]
    let isFiltering: Bool
    let onRefresh: () -> Void
    let onInstall: (AltStoreSourceApp) -> Void
    let onInstallAsNew: (AltStoreSourceApp) -> Void
    let onDownload: (AltStoreSourceApp) -> Void
    let onDownloadVersion: (URL) -> Void
    let onRemove: () -> Void
    let isBatchMode: Bool
    let selectedIDs: Set<String>
    // S-13：详情页批量安装按钮——复用主页面板的 batchInstallSelected。
    let onBatchInstall: () -> Void
    let onToggleSelect: (URL, AltStoreSourceApp) -> Void
    // 3.8.672（B-1）：插件在途安装键集——往复用的列表行传。
    let dylibInstallingIDs: Set<String>
    // 3.8.700（F3）：本源可更新子集 + 批量安装回调——组头 NavigationLink
    // 转发进来，只往详情头菜单用；空即无菜单项。默认值走 init 参数
    //（3.8.673 同款显式 init 写法），旧调用点不用改。
    let updateSourceApps: [AltStoreSourceApp]
    let onUpdateSourceApps: ([AltStoreSourceApp]) -> Void

    // 3.8.673 修法（红字 4）：显式 init——带默认值的
    // dylibInstallingIDs 在 memberwise init 下调用点报
    // extra argument，显式声明兜底；参数顺序与声明一致，
    // dylibInstallingIDs 仍带默认值，旧调用点可省。
    init(item: AltStoreSourcesViewModel.SourceItem, viewModel: AltStoreSourcesViewModel, filteredApps: [AltStoreSourceApp], isFiltering: Bool, onRefresh: @escaping () -> Void, onInstall: @escaping (AltStoreSourceApp) -> Void, onInstallAsNew: @escaping (AltStoreSourceApp) -> Void, onDownload: @escaping (AltStoreSourceApp) -> Void, onDownloadVersion: @escaping (URL) -> Void, onRemove: @escaping () -> Void, isBatchMode: Bool, selectedIDs: Set<String>, onBatchInstall: @escaping () -> Void, onToggleSelect: @escaping (URL, AltStoreSourceApp) -> Void, dylibInstallingIDs: Set<String> = [], updateSourceApps: [AltStoreSourceApp] = [], onUpdateSourceApps: @escaping ([AltStoreSourceApp]) -> Void = { _ in }) {
        self.item = item
        self.viewModel = viewModel
        self.filteredApps = filteredApps
        self.isFiltering = isFiltering
        self.onRefresh = onRefresh
        self.onInstall = onInstall
        self.onInstallAsNew = onInstallAsNew
        self.onDownload = onDownload
        self.onDownloadVersion = onDownloadVersion
        self.onRemove = onRemove
        self.isBatchMode = isBatchMode
        self.selectedIDs = selectedIDs
        self.onBatchInstall = onBatchInstall
        self.onToggleSelect = onToggleSelect
        self.dylibInstallingIDs = dylibInstallingIDs
        self.updateSourceApps = updateSourceApps
        self.onUpdateSourceApps = onUpdateSourceApps
    }

    // S-13：toolbar 按钮装的是全部已勾（onBatchInstall 是主页面板
    // 的 batchInstallSelected，跨源全装、不认搜索过滤），数字必须
    // 跟动作一致。原来数的是本源搜索过滤后的已勾：搜索开着时数字
    // 比实际装的少；本源没勾但别源有勾时按钮还会被禁用。改数全部
    // 已勾（selectedIDs 本身就是跨源全集，不认搜索），再按
    // batchInstallSelected 同口径跨源同 czfStableID 去重——同一 App 在
    // 两个源里各勾一次只装一次，只数 selectedIDs 会多算。
    private var czfSelectedCountTotal: Int {
        // 3.8.664（B3）：去重键由 bundleIdentifier 改 czfStableID，
        // 同源双变体（汉化版/原版）各算一个；计数逻辑抽共用
        // czfDedupedSelectedCount，与主页面板底栏同口径。
        czfDedupedSelectedCount(sources: viewModel.sources, selectedIDs: selectedIDs)
    }

    // 3.8.673 修法（红字 5）：body 表达式超时——头与内容
    // 各抽一个 @ViewBuilder 子表达式，body 只剩组装；
    // 逻辑与文案一字不动，只挪位置。
    @ViewBuilder
    private var czfDetailHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            SourceIconView(url: item.primaryIconURL)
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: LCTheme.appIconRadius(forSide: 36), style: .continuous))
            Text(item.source?.name ?? item.displayName)
                .font(.system(.title2).bold())
            // 3.8.658（F2）：停用后补“已暂停”小字。
            if viewModel.isSourcePaused(item.url) {
                Text("已暂停")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if item.isLoading {
                ProgressView()
            } else {
                Menu {
                    Button("lc.sources.refresh".loc, systemImage: "arrow.clockwise", action: onRefresh)
                    // 3.8.658（F2）：暂停检查更新（与组头同款）。
                    Button(viewModel.isSourcePaused(item.url) ? "lc.sources.resumeUpdates".loc : "lc.sources.pauseUpdates".loc, systemImage: viewModel.isSourcePaused(item.url) ? "play.fill" : "pause.fill") {
                        viewModel.togglePauseSource(item.url)
                    }
                    Button("复制源链接", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = item.url.absoluteString
                    }
                    // 3.8.700（F3）：更新本源全部 App——与组头菜单同款
                    //（本源可更新子集，无子集不出现，暂停源子集天然
                    // 为 0）；批量态下不给（删源同款口径）。
                    if !isBatchMode, !updateSourceApps.isEmpty {
                        Button("更新本源全部 App（\(updateSourceApps.count)）", systemImage: "arrow.down.circle") {
                            onUpdateSourceApps(updateSourceApps)
                        }
                    }
                    // 3.8.686（B1）：批量态下不给“删除源”——与组头同款：
                    // 详情页删源同样不碰视图层 selectedIDs，删完选中集
                    // 变幽灵、顶栏“安装”仍亮、点下去静默空跑。
                    if !isBatchMode {
                        Button("lc.sources.removeSource".loc, systemImage: "trash", role: .destructive, action: onRemove)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .imageScale(.large)
                        .foregroundColor(.secondary)
                        // 低 #63：同组头，Menu label 补无障碍标签。
                        .accessibilityLabel("更多操作")
                }
            }
        }
    }

    @ViewBuilder
    private var czfDetailContent: some View {
        if let subtitle = item.source?.subtitle, !subtitle.isEmpty {
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if item.source == nil, let host = item.url.host {
            Text(host)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        // S1：有缓存 source 时先显示 App 列表，刷新失败只在
        // 列表上方贴一行小提示；无缓存时仍走下面的大错误块。
        if let source = item.source {
            VStack(alignment: .leading, spacing: 12) {
                if let error = item.error {
                    CZFSourceRefreshErrorRow(error: error, onRefresh: onRefresh)
                }
                CZFSourceAppListView(
                    source: source,
                    sourceURL: item.url,
                    filteredApps: filteredApps,
                    isFiltering: isFiltering,
                    onInstall: onInstall,
                    onInstallAsNew: onInstallAsNew,
                    onDownload: onDownload,
                    onDownloadVersion: onDownloadVersion,
                    isBatchMode: isBatchMode,
                    selectedIDs: selectedIDs,
                    onToggleSelect: onToggleSelect,
                    dylibInstallingIDs: dylibInstallingIDs
                )
            }
        } else if let error = item.error {
            VStack(alignment: .leading, spacing: 6) {
                Text("lc.sources.section.error".loc)
                    .font(.subheadline)
                    .bold()
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("lc.sources.refresh".loc, action: onRefresh)
                    .font(.footnote)
            }
            .padding()
            .background(
                RoundedRectangle(cornerRadius: LCTheme.Radius.card)
                    .fill(Color(uiColor: UIColor.secondarySystemBackground))
                    .overlay(
                        RoundedRectangle(cornerRadius: LCTheme.Radius.card)
                            .strokeBorder(LCTheme.ColorToken.cardStroke, lineWidth: 1)
                    )
            )
        } else if item.isLoading {
            ProgressView("lc.sources.loading".loc)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // 设置 #33：同款缺口——error 与 source 同时为
            // nil 且不在加载时，之前这里渲染为空；补空态文案。
            Text("lc.sources.section.noApps".loc)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                czfDetailHeader
                czfDetailContent
            }
            .padding()
        }
        .navigationTitle(item.source?.name ?? item.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // S-13：批量模式下详情页内也能执行批量安装（与主页面板
            // 同一个 batchInstallSelected，装全部已勾、去重、清勾选）；
            // n 是本源已勾数，0 个时禁用。ToolbarContentBuilder 在
            // iOS 15 上只认 buildBlock，if 要 iOS 16+——if 下沉到
            // ToolbarItem 内容里（@ViewBuilder，iOS 13+ 就有；3.8.334
            // 同款修法），内容为空时 ToolbarItem 不占位。
            ToolbarItem(placement: .topBarTrailing) {
                if isBatchMode {
                    Button("安装（\(czfSelectedCountTotal)）") {
                        onBatchInstall()
                    }
                    .disabled(czfSelectedCountTotal == 0)
                }
            }
        }
        // S-4：源被删后详情页自动 pop，不留孤儿页（刷新/安装按钮
        // 全是已删源的快照，刷新静默无反应、安装还能按 URL 装）。
        .onChange(of: viewModel.sources) { sources in
            if !sources.contains(where: { $0.id == item.id }) {
                dismiss()
            }
        }
    }
}
