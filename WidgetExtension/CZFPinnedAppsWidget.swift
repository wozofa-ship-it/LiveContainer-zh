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
//  containerBackground 背景用 Color.clear，透出桌面壁纸
//  （用户参考图：整块无底色、图标直接排在壁纸上）。透明限制
//  写明：主屏幕普通模式下成立；画廊预览、待机、着色等场景
//  系统仍可能自垫底色，那是系统行为。

import SwiftUI
import WidgetKit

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
    @Environment(\.widgetFamily) var family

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
    private var czfIconSize: CGFloat { family == .systemSmall ? 36 : 34 }

    private var czfGridApps: [CZFWidgetApp] {
        Array(entry.apps.prefix(czfCap))
    }

    var body: some View {
        // containerBackground 挂在入口视图 body 的根上（苹果模板
        // 位置，harness164 探针实证系统确实提取并应用这个背景：
        // 探针色能改掉组件底色）。背景 Color.clear＝透明。
        if #available(iOS 17.0, *) {
            czfContent
                .containerBackground(for: .widget) {
                    Color.clear
                }
        } else {
            czfContent
        }
    }

    @ViewBuilder
    private var czfContent: some View {
        if entry.apps.isEmpty {
            Text("在 LiveContainer 内安装 App 后，这里显示一键启动")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
        } else {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: czfColumns),
                spacing: 12
            ) {
                ForEach(czfGridApps) { app in
                    czfAppTile(app)
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// 一个 App 的 tile：纯图标 + 深链（无深链时只展示），
    /// 名字作无障碍标签。
    @ViewBuilder
    private func czfAppTile(_ app: CZFWidgetApp) -> some View {
        if let url = app.launchURL {
            Link(destination: url) {
                czfIcon(for: app, size: czfIconSize)
            }
            .accessibilityLabel(app.entry.displayName)
        } else {
            czfIcon(for: app, size: czfIconSize)
                .accessibilityLabel(app.entry.displayName)
        }
    }

    @ViewBuilder
    private func czfIcon(for app: CZFWidgetApp, size: CGFloat = 56) -> some View {
        if let icon = app.icon {
            Image(uiImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 13))
        } else {
            // 无缓存图标时首字母占位（主 App 侧只读缓存、不生成；
            // 用户逛一次 App 页生成图标写盘后，下次同步即有图）。
            ZStack {
                RoundedRectangle(cornerRadius: 13)
                    .fill(Color.secondary.opacity(0.25))
                Text(String(app.entry.displayName.prefix(1)))
                    .font(.title3.bold())
                    .foregroundStyle(.secondary)
            }
            .frame(width: size, height: size)
        }
    }
}

struct CZFPinnedAppsWidget: Widget {
    let kind: String = "CZFPinnedAppsWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CZFWidgetProvider()) { entry in
            CZFPinnedAppsWidgetView(entry: entry)
        }
        .configurationDisplayName("固定 App")
        .description("一点即在 LiveContainer 内启动已安装的 App")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct CZFPinnedAppsWidgetBundle: WidgetBundle {
    var body: some Widget {
        CZFPinnedAppsWidget()
        // 3.8.732（F-3）：第二种小组件——签名快到期，kind 与置顶的不同。
        CZFExpiryWidget()
    }
}
