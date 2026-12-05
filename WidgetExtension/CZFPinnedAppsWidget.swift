//  CZFPinnedAppsWidget.swift
//  WidgetExtension
//
//  3.8.722（F-3）：桌面小组件——显示用户置顶的 App（图标+名字），
//  点图标即在 Live 内启动对应客 App。
//  数据源：主 App 写的 App Group 快照（CZFWidgetSnapshot：
//  CZFWidgetPinnedApps.json + CZFWidgetIcons/*.png）；小组件
//  不读主 App 沙盒、不调主 App 的类、不扫客 App 包。启动深链
//  复用现成 livecontainer://livecontainer-launch?bundle-name=…
//  &container-folder-name=…（接收处理在 LCAppListView:6532）。
//  App Group 发现复用 LCSharedUtils.appGroupPath（ShareExtension
//  同款桥接，扩展进程里 team 拿不到的兜底都在里面）。
//  快照 Entry 与 CZFWidgetSnapshot.Entry 同款 Codable（两边各一份，
//  小组件 target 不依赖主 App target）。
//
//  v164（用户 2026-12-05 亲令）：①修显示——本文件与
//  CZFExpiryWidget 的入口视图 body 根挂
//  containerBackground(for: .widget)：iOS 17 起小组件不适配
//  这个 API，系统只显示 "Please adopt containerBackground API"
//  占位、真内容不渲染（用户真机添加组件页实证）。②显示已安装
//  App——快照口径已由主 App 侧 CZFWidgetSnapshot.sync 改为已装
//  全量（现行顺序、隐藏的除外）；本视图按定版规格排网格：
//  小 3×3＝9、中 7×3＝21、大 7×6＝42，纯图标格。③背景透明——
//  containerBackground 背景用 Color.clear。
//
//  v165 透明口径修正（860 真机验收推翻 v164 的乐观表述）：
//  iOS 26.0 真机默认（全彩）外观下，Color.clear 仍被系统垫上
//  默认底（浅色白、深色黑；iOS 27.2 模拟器同症，采样+目视
//  双证）——默认外观不在苹果文档列明的「系统移除组件背景」
//  场景内（待机、iPad 锁屏、watchOS 智能叠放、macOS 桌面、
//  以及 iOS 26 的透明/着色主屏幕外观）。本版补：图标
//  .widgetAccentedRenderingMode(.fullColor)（透明/着色外观
//  下保全彩）；containerBackgroundRemovable(true) 试过加不
//  上（部署目标 15.0 下分支类型不一致、且默认即可移除、
//  显式 true 为空操作），试错记录见配置处注释。
//  保证用户切到系统「透明」外观时本组件与参照启动器同行为
//  （背景被摘、图标全彩直接排在壁纸/玻璃上）；默认外观下的
//  全透无官方 API，此结论与替代路（壁纸裁图法）评估见
//  v165 报告。860 真机只显示 5 个图标的定性也在本版：快照
//  侧残留旧口径（详 LiveContainerSwiftUIApp 启动期 sync 注），
//  渲染侧改按用户 20:39 参照图的密度口径自适应排布（图标
//  大、间隙小而匀、填满组件，见 czfGridMetrics 注）。
//
//  v166（用户 2026-12-05 20:31–20:32 亲定模式）：画廊材质
//  变体——同一网格组件在添加画廊里出三种背景材质页，左右
//  滑动选、加哪个用哪个（换材质删掉重加）：
//  ①系统默认（kind CZFPinnedAppsWidget，即 v165 本体，老用
//  户已添加的组件不受影响）；②液态玻璃（kind
//  CZFPinnedAppsGlassWidget，containerBackground 走材质底）；
//  ③透明（kind CZFPinnedAppsClearWidget，壁纸裁图法：用户在
//  主 App「设置 › 界面 › 小组件透明背景」传空桌面截图并选好
//  尺寸/位置，主 App 按机型几何裁出对应图存进 App Group，
//  本变体以该图为 containerBackground；没配好时组件内显示
//  一行引导文案，不白屏、不出系统占位字）。
//  三变体共用同一 CZFWidgetProvider 与同一网格视图（材质只
//  是视图的一个参数 + 背景构造不同），快照与深链口径不变。
//  裁片文件名约定（与主 App 侧 CZFWidgetClearBackground 逐
//  字一致，两边各一份、改名须同步）：
//  CZFWidgetClearBG-{small|medium|large}-{light|dark}.png，
//  放在 App Group 根目录；当前外观取不到对应图时退另一外观
//  的图（用户只传了一张时两外观共用）。

import SwiftUI
import WidgetKit

/// 小组件背景材质（v166 画廊变体）。三变体共用 provider 与
/// 网格视图，差异只在 containerBackground 的构造与透明变体
/// 未配置时的引导态。
enum CZFWidgetMaterial {
    /// 系统默认：现状（Color.clear，系统卡由系统合成）。
    case system
    /// 液态玻璃：材质底（磨砂半透，透出程度以系统合成为准）。
    case glass
    /// 透明（裁图）：以 App Group 里的壁纸裁片为背景。
    case clear
}

/// 快照里的一个置顶 App（字段与主 App 侧 CZFWidgetSnapshot.Entry 一一对应）。
struct CZFWidgetPinnedEntry: Codable {
    var key: String
    var displayName: String
    var relativeBundlePath: String
    var folderName: String
    var iconFileName: String
}

/// 小组件内一个 App 的渲染模型（快照项 + 读到的图标 + 拼好的深链）。
struct CZFWidgetApp: Identifiable {
    var id: String { entry.key }
    var entry: CZFWidgetPinnedEntry
    var icon: UIImage?
    var launchURL: URL?
}

struct CZFWidgetTimelineEntry: TimelineEntry {
    var date: Date
    var apps: [CZFWidgetApp]
}

struct CZFWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> CZFWidgetTimelineEntry {
        CZFWidgetTimelineEntry(date: Date(), apps: [])
    }

    func getSnapshot(in context: Context, completion: @escaping (CZFWidgetTimelineEntry) -> Void) {
        completion(loadEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CZFWidgetTimelineEntry>) -> Void) {
        let entry = loadEntry()
        // 快照由主 App 固定/进 App 页时写盘并调 WidgetCenter 刷新；
        // 这里再给 30 分钟兜底轮询，兜住主 App 侧刷新没触发的情况。
        let next = Date().addingTimeInterval(30 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    private func loadEntry() -> CZFWidgetTimelineEntry {
        guard let groupURL = LCSharedUtils.appGroupPath() else {
            return CZFWidgetTimelineEntry(date: Date(), apps: [])
        }
        let file = groupURL.appendingPathComponent("CZFWidgetPinnedApps.json")
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode([CZFWidgetPinnedEntry].self, from: data) else {
            return CZFWidgetTimelineEntry(date: Date(), apps: [])
        }
        let iconsDir = groupURL.appendingPathComponent("CZFWidgetIcons", isDirectory: true)
        let apps = decoded.map { item -> CZFWidgetApp in
            var image: UIImage?
            if !item.iconFileName.isEmpty {
                image = UIImage(contentsOfFile: iconsDir.appendingPathComponent(item.iconFileName).path)
            }
            return CZFWidgetApp(entry: item, icon: image, launchURL: Self.launchURL(for: item))
        }
        return CZFWidgetTimelineEntry(date: Date(), apps: apps)
    }

    /// 深链拼法与 CZFAppGridView.czfCopyLaunchURL 同款：bundle-name
    /// 是相对包路径，container-folder-name 是容器文件夹名；值里
    /// 带 &（如 H&M.app）时接收侧会从 & 处切断，用
    /// czfQueryValueAllowed（排除 &，见 Shared.swift L60-1）编码。
    private static func launchURL(for item: CZFWidgetPinnedEntry) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&")
        guard let bundle = item.relativeBundlePath.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var str = "livecontainer://livecontainer-launch?bundle-name=\(bundle)"
        if !item.folderName.isEmpty,
           let folder = item.folderName.addingPercentEncoding(withAllowedCharacters: allowed) {
            str += "&container-folder-name=\(folder)"
        }
        return URL(string: str)
    }
}

struct CZFPinnedAppsWidgetView: View {
    var entry: CZFWidgetTimelineEntry
    /// v166：材质变体（默认 .system 与 v165 行为逐字一致）。
    var material: CZFWidgetMaterial = .system
    @Environment(\.widgetFamily) var family
    @Environment(\.colorScheme) var colorScheme

    // v164 定版规格（用户 2026-12-05 19:31–19:32 亲定）：小号
    // 3 列×3 行＝9 个、中号 7 列×3 行＝21 个、大号 7 列×6 行＝42 个
    // （大号与中号同宽同密度、高度约两倍）。取快照前 N 个——快照
    // 顺序就是主 App 已装列表的现行顺序（CZFWidgetSnapshot.sync
    // 单趟不重排）；不足 N 个有几个显示几个、空位不补假图；超过
    // N 个只显示前 N 个（格数已由规格定死，不再放旧版「+N」折叠
    // 块）。格面只放图标：参照用户给的启动器组件形态（纯图标
    // 网格），且 7 列/3×3 带名字物理上排不下；名字进无障碍标签，
    // 点按仍经各自深链启动。
    private var czfColumns: Int { family == .systemSmall ? 3 : 7 }
    private var czfRows: Int {
        switch family {
        case .systemSmall, .systemMedium: return 3
        default: return 6
        }
    }
    private var czfCap: Int { czfColumns * czfRows }

    private var czfGridApps: [CZFWidgetApp] {
        Array(entry.apps.prefix(czfCap))
    }

    /// v165 密度口径（用户 2026-12-05 20:39 参照图亲定）：图标
    /// 大、间隙小而匀、贴边少留白、阵列基本填满组件——参照中号
    /// 7 列实测：列距约 51pt、图标约 45pt、净间隙约 6–8pt。
    /// 实现为按内容区实测尺寸自适应：先按间隙下限 7pt 在宽、高
    /// 两维各算能放的最大图标径，取小者（0.5pt 取整）；剩余空间
    /// 均匀摊回间隙（封顶 22pt，超出部分由整体居中吸收）。任何
    /// 画布下都先缩间隙/边距、再缩图标，永不截行截列。860 的
    /// 固定 36/34pt＋弹性列距实测（harness165）：中号图标 34、
    /// 列距 48.3、净间隙 14.3——图标偏小、间隙偏大，与参照口径
    /// 不符，本版按此重排。系统内容边距（约 14pt）是系统统一
    /// 规格、不在本组件可调范围，边距实测值在 harness 报告里
    /// 连同图标径/间隙一并给出。
    private func czfGridMetrics(contentSize: CGSize, appCount: Int)
        -> (icon: CGFloat, gapX: CGFloat, gapY: CGFloat, rows: Int)
    {
        let cols = czfColumns
        let rows = max(1, min(czfRows, (appCount + cols - 1) / cols))
        let minGap: CGFloat = 7
        let byWidth = (contentSize.width - CGFloat(cols - 1) * minGap) / CGFloat(cols)
        let byHeight = (contentSize.height - CGFloat(rows - 1) * minGap) / CGFloat(rows)
        let icon = (min(byWidth, byHeight) * 2).rounded(.down) / 2
        var gapX = cols > 1
            ? (contentSize.width - CGFloat(cols) * icon) / CGFloat(cols - 1) : minGap
        var gapY = rows > 1
            ? (contentSize.height - CGFloat(rows) * icon) / CGFloat(rows - 1) : minGap
        gapX = min(gapX, 22)
        gapY = min(gapY, 22)
        return (icon, gapX, gapY, rows)
    }

    var body: some View {
        // containerBackground 挂在入口视图 body 的根上（苹果模板
        // 位置，harness164 探针实证系统确实提取并应用这个背景：
        // 探针色能改掉组件底色）。背景构造按材质分（v166）。
        if #available(iOS 17.0, *) {
            czfContent
                .containerBackground(for: .widget) {
                    czfBackground
                }
        } else {
            // iOS 15/16 无 containerBackground：三变体都退系统
            // 默认底（材质/裁片在低系统上不呈现，网格照常）。
            czfContent
        }
    }

    /// v166 背景构造：系统默认＝Color.clear（v165 现状）；
    /// 液态玻璃＝材质填充（快照合成时呈磨砂半透）；透明＝
    /// App Group 裁片图拉满整帧（裁片即按本组件帧裁的，宽高
    /// 比与帧一致、直接 resizable 拉伸即像素对位）；透明变体
    /// 没配到裁片时退 Color.clear（系统卡托住引导文案）。
    @ViewBuilder
    private var czfBackground: some View {
        switch material {
        case .system:
            Color.clear
        case .glass:
            Rectangle()
                .fill(.ultraThinMaterial)
        case .clear:
            if let image = czfClearImage {
                Image(uiImage: image)
                    .resizable()
            } else {
                Color.clear
            }
        }
    }

    /// 透明变体的裁片（按本组件尺寸 + 当前外观从 App Group
    /// 读；当前外观没图退另一外观——用户只传一张时共用）。
    /// 文件名约定见文件头 v166 注。
    private var czfClearImage: UIImage? {
        guard material == .clear,
              let groupURL = LCSharedUtils.appGroupPath() else { return nil }
        let fam: String
        switch family {
        case .systemSmall: fam = "small"
        case .systemMedium: fam = "medium"
        default: fam = "large"
        }
        let first = colorScheme == .dark ? "dark" : "light"
        let second = colorScheme == .dark ? "light" : "dark"
        for mode in [first, second] {
            let url = groupURL.appendingPathComponent("CZFWidgetClearBG-\(fam)-\(mode).png")
            if let raw = UIImage(contentsOfFile: url.path), let cg = raw.cgImage {
                // 裁片点尺寸必须与画布同量级：裁片按像素存、
                // contentsOfFile 读回 scale≈1，点尺寸是画布
                // 的数倍时系统合成背景快照失败、组件永久停
                // 在占位（harness166 实测：点宽 6.4 倍画布必
                // 挂、3 倍正常）。按 family 名义宽把 scale 归
                // 一，使点宽≈画布宽，任何来源的裁片都安全。
                let targetW: CGFloat = fam == "small" ? 176 : 378
                let scale = max(raw.scale, CGFloat(cg.width) / targetW)
                return UIImage(cgImage: cg, scale: scale, orientation: .up)
            }
        }
        return nil
    }

    @ViewBuilder
    private var czfContent: some View {
        if material == .clear && czfClearImage == nil {
            // 透明变体未配置（没裁片）：一行引导，不白屏、
            // 不出系统占位字。网格/空态都让位给引导——背景都
            // 还没成立，先把用户领去配置页。
            VStack(spacing: 6) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text("透明背景还没设置")
                    .font(.footnote.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("到 LiveContainer「设置 › 界面 › 小组件透明背景」传一张空桌面截图，这里就会变透明")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .minimumScaleFactor(0.8)
            }
            .padding(10)
        } else if entry.apps.isEmpty {
            Text("在 LiveContainer 内安装 App 后，这里显示一键启动")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
        } else {
            GeometryReader { geo in
                let apps = czfGridApps
                let m = czfGridMetrics(contentSize: geo.size, appCount: apps.count)
                VStack(spacing: m.gapY) {
                    ForEach(0..<m.rows, id: \.self) { row in
                        HStack(spacing: m.gapX) {
                            ForEach(rowApps(apps, row: row)) { app in
                                czfAppTile(app, size: m.icon)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }

    /// 第 row 行的 App（按现行顺序切片，不足行不补位）。
    private func rowApps(_ apps: [CZFWidgetApp], row: Int) -> [CZFWidgetApp] {
        let start = row * czfColumns
        guard start < apps.count else { return [] }
        return Array(apps[start..<min(start + czfColumns, apps.count)])
    }

    /// 一个 App 的 tile：纯图标 + 深链（无深链时只展示），
    /// 名字作无障碍标签。
    @ViewBuilder
    private func czfAppTile(_ app: CZFWidgetApp, size: CGFloat) -> some View {
        if let url = app.launchURL {
            Link(destination: url) {
                czfIcon(for: app, size: size)
            }
            .accessibilityLabel(app.entry.displayName)
        } else {
            czfIcon(for: app, size: size)
                .accessibilityLabel(app.entry.displayName)
        }
    }

    @ViewBuilder
    private func czfIcon(for app: CZFWidgetApp, size: CGFloat = 56) -> some View {
        if let icon = app.icon {
            // v165：iOS 26 的透明/着色主屏幕外观下，系统走 accented
            // 渲染模式，不透明图片默认被压成单色白剪影；给图标图
            // 声明 .fullColor 保全彩（iOS 18+ API），与用户参照的
            // 启动器组件在透明外观下的行为一致（图标全彩、直接
            // 排在壁纸/玻璃上）。默认（全彩）外观下此修饰无影响。
            if #available(iOS 18.0, *) {
                // widgetAccentedRenderingMode 链序（harness165 两轮
                // 实测）：挂 clipShape 后无此成员；紧贴 Image 又断掉
                // resizable。正解是夹在 resizable 之后、其余 View
                // 修饰符之前。
                Image(uiImage: icon)
                    .resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.29))
            } else {
                Image(uiImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.29))
            }
        } else {
            // 无缓存图标时首字母占位（主 App 侧只读缓存、不生成；
            // 用户逛一次 App 页生成图标写盘后，下次同步即有图）。
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.29)
                    .fill(Color.secondary.opacity(0.25))
                Text(String(app.entry.displayName.prefix(1)))
                    .font(.title3.bold())
                    .foregroundStyle(.secondary)
            }
            .frame(width: size, height: size)
        }
    }
}

/// v166：画廊材质变体配置构造（三变体共用一份）。选型
/// 说明：用独立 kind 而不是单 kind + 配置意图——画廊按
/// kind 天然分页，用户在添加时滑动选材质正是亲定模式
/// （参照 App「一页一种材质、换材质重新添加」）；配置意图
/// 的选项藏在「编辑小组件」里，与该模式不符。Widget 协议
/// 要求无参 init()，故三个变体各是一个无参结构体（即
/// kind 声明本身）；配置构造、网格渲染
/// （CZFPinnedAppsWidgetView）与快照（CZFWidgetProvider）
/// 全部共用一份，差异只在 material 参数。
private func czfPinnedAppsConfiguration(
    kind: String,
    material: CZFWidgetMaterial,
    displayName: String,
    summary: String
) -> some WidgetConfiguration {
    // v165 试错记录：本想显式加 containerBackgroundRemovable(true)
    // （iOS 17+），两条路都走不通——if #available 分支写法被
    // 编译器拒（some WidgetConfiguration 两分支类型不一致，
    // harness165 实测报错）；无条件写法要 iOS 17+，本扩展
    // 部署目标 15.0，升目标会让 iOS 15/16 直接没组件，不取。
    // 且按苹果文档《Displaying the right widget background》，
    // 背景经 containerBackground 定义后默认即可被系统移除，
    // containerBackgroundRemovable(false) 才是禁止移除——
    // 显式 true 语义上是空操作。故维持单链：本组件在待机、
    // iPad 锁屏、iOS 26 透明/着色外观等场景下背景可被摘除
    // 的资格已由 containerBackground 本身成立，不缺这行。
    StaticConfiguration(kind: kind, provider: CZFWidgetProvider()) { entry in
        CZFPinnedAppsWidgetView(entry: entry, material: material)
    }
    .configurationDisplayName(displayName)
    .description(summary)
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
}

/// 系统默认变体：kind 与结构体名都与 v165 逐字一致
/// （CZFPinnedAppsWidget），老用户已添加的组件原地升级、
/// 不丢配置。
struct CZFPinnedAppsWidget: Widget {
    var body: some WidgetConfiguration {
        czfPinnedAppsConfiguration(
            kind: "CZFPinnedAppsWidget",
            material: .system,
            displayName: "固定 App",
            summary: "一点即在 LiveContainer 内启动已安装的 App")
    }
}

/// 液态玻璃变体（v166 新增）：背景走 ultraThinMaterial
/// 毛玻璃（调研路线 E）。
struct CZFPinnedAppsGlassWidget: Widget {
    var body: some WidgetConfiguration {
        czfPinnedAppsConfiguration(
            kind: "CZFPinnedAppsGlassWidget",
            material: .glass,
            displayName: "固定 App · 液态玻璃",
            summary: "液态玻璃背景 · 一点即在 LiveContainer 内启动已安装的 App")
    }
}

/// 透明变体（v166 新增）：背景走 App Group 里的壁纸裁图
/// （见 CZFWidgetClearBackground）；未配置时组件内显示
/// 引导文案，不白屏。
struct CZFPinnedAppsClearWidget: Widget {
    var body: some WidgetConfiguration {
        czfPinnedAppsConfiguration(
            kind: "CZFPinnedAppsClearWidget",
            material: .clear,
            displayName: "固定 App · 透明",
            summary: "透明背景（先在设置里传空桌面截图）· 一点即在 LiveContainer 内启动已安装的 App")
    }
}

@main
struct CZFPinnedAppsWidgetBundle: WidgetBundle {
    var body: some Widget {
        CZFPinnedAppsWidget()
        CZFPinnedAppsGlassWidget()
        CZFPinnedAppsClearWidget()
        // 3.8.732（F-3）：第二种小组件——签名快到期，kind 与置顶的不同。
        CZFExpiryWidget()
    }
}
