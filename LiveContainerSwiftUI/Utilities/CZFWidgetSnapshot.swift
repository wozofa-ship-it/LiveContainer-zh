//  CZFWidgetSnapshot.swift
//  LiveContainerSwiftUI
//
//  3.8.722（F-3）：桌面小组件的数据源——主 App 侧把置顶 App 的
//  快照写进 App Group 共享容器，小组件只读快照渲染。
//  v164：快照口径改为已安装 App 全量（现行顺序），见 sync 头注。
//  为什么不能小组件自己扫盘：客 App 的包在主 App 沙盒
//  Documents/Applications（或共享区 LiveContainer/Applications），
//  小组件进程读不到主 App 沙盒；只有 App Group 共享容器两边都
//  可读。快照里只放小组件点启动要用的字段 + 图标小图文件名。
//  图标取法复用 CZFAppIconLoader 的缓存逻辑：客包内本来就有
//  LCAppIconLight.png 磁盘缓存（LCAppInfo.m:185-222），这里只
//  读缓存、不生成——没缓存的项小组件显示首字母占位，等用户逛
//  一次 App 页（网格/列表会后台生成图标写盘）下次同步即有图。
//  v173（3.8.873）：sync 改为没变跳过重编重写、写盘挪后台、
//  图标落盘缩到小组件显示尺寸（≤180px），落盘内容口径不变，
//  见 sync 头注。

import UIKit
import WidgetKit

/// 小组件快照：App 列表 + 图标小图，写在 App Group 共享容器里。
/// v164 起列表口径＝已安装 App 全量（现行顺序、隐藏的除外），
/// 见 sync(apps:) 头注；3.8.722 初版只写置顶项。
enum CZFWidgetSnapshot {
    /// 快照文件名（App Group 根目录下）。
    static let fileName = "CZFWidgetPinnedApps.json"
    /// 图标小图目录名（App Group 根目录下），文件名为“固定键.png”。
    static let iconsDirName = "CZFWidgetIcons"

    struct Entry: Codable {
        /// 固定键（“包名_dataUUID”，与 CZFPinnedAppsStore 同款）。
        var key: String
        /// 显示名。
        var displayName: String
        /// 相对包路径（深链 bundle-name 参数原值）。
        var relativeBundlePath: String
        /// 容器文件夹名（深链 container-folder-name 参数原值）。
        var folderName: String
        /// 图标小图文件名（iconsDirName 下），无缓存图标时为空串。
        var iconFileName: String
    }

    private static func appGroupURL() -> URL? {
        LCSharedUtils.appGroupPath()
    }

    // czf881WidgetGroups: 宿主与小组件扩展各自解析 App Group，
    // 两边候选序/Apps 偏好结果可能不一致（SideStore/AltStore
    // 双组并存时），宿主写 A 组、组件读 B 组＝老是不显示。
    // 快照写进全部可达候选组，组件侧读第一份非空快照。
    private static func czfAllGroupURLs() -> [URL] {
        var urls: [URL] = []
        var seen = Set<String>()
        if let primary = appGroupURL(), seen.insert(primary.path).inserted { urls.append(primary) }
        for group in ["group.com.SideStore.SideStore", "group.com.rileytestut.AltStore"] {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
               seen.insert(url.path).inserted { urls.append(url) }
        }
        return urls
    }

    /// 全量同步：按传入的模型表重建快照与图标。
    /// v164（用户 2026-12-05 亲令「桌面小组件显示已安装 App」，
    /// 19:31 追加定序）：列表口径由「只写置顶项」改为「已安装
    /// App 全量」，且**单趟按模型表现行顺序写、不重排**——小
    /// 组件按规格取快照前 N 个（小 9 / 中 21 / 大 42），取到的
    /// 就是已装列表最前面的 N 个，不新增任何排序逻辑（置顶机制
    /// 与 App 内入口原样保留，只是不再决定组件顺序）。同一实例
    /// （固定键相同）只写一次。隐藏 App 不进小组件（别把藏起来
    /// 的 App 在桌面上显形），但被用户亲手置顶的隐藏 App 照旧
    /// 包含——置顶是明示动作，与初版口径一致（这是过滤、不是
    /// 排序）。无已装 App 时写空数组（小组件显示空态），旧图标
    /// 一并清掉。写完调 WidgetCenter 刷新时间线，小组件当场
    /// 更新，不用等下次系统轮询。
    ///
    /// v173（3.8.873，流畅度第一刀）：落盘内容与口径不变，写盘
    /// 方式三改——①图标按「源文件 stamp」判变：源文件就是
    /// cachedIconOnly 实际读的那份（默认 LCAppIconLight.png、
    /// 自定义图标文件、内置 SideStore 的缓存文件，取法与读序
    /// 逐一对应），其路径+修改时间+大小组成 stamp；stamp 与
    /// 上轮写成功后记下的相同、且目标文件还在，本轮跳过该图标
    /// 的编码与写盘。②快照 JSON 与盘上现有字节逐字节比对，
    /// 没变不重写；图标与 JSON 都没变时，残留清理与
    /// reloadAllTimelines 一并跳过（小组件已在显示这份数据，
    /// 再刷是空转；残留只可能随列表变化出现，而列表变化必
    /// 带动 JSON 变化、清理随该轮执行）。③真要写的活（PNG
    /// 编码、写盘、清理、stamp 落盘）挪到 czfWriteQueue 后台
    /// 串行队列，调用方线程只做列表构建、图标缓存快读与比对。
    /// stamp 表存 App Group 根目录 CZFWidgetSnapshotStamps.json
    /// （仅宿主读写，小组件不读，快照数据结构不变）；stamp 只
    /// 在后台写成功后才记，写失败的项下轮照旧重写；源文件取
    /// 不到 stamp 的项（图标只在内存里等）不跳过、每轮照写，
    /// 与旧版行为一致。④图标落盘尺寸（审计第 4 条宿主侧）：
    /// 源图最长边超过 180px 的先等比缩到 180px 再编码——小
    /// 组件格子图标按 czfGridMetrics 口径最大约 45pt（@3x＝
    /// 135px），180px 留足余量，显示清晰度/尺寸/排列不变；
    /// ≤180px 的源图仍走原样 pngData() 编码，字节与旧版一致。
    // czf894Smooth: 同步合并——启动/进页/置顶/切容器多调用点
    // 原在主线程各跑一遍全量（逐 App 读图标缓存+JSON 比对，
    // 候选组多份重复），连发时叠成间歇卡。0.5s 内只跑最后一
    // 轮，口径不变。
    private static var czfPendingSync: DispatchWorkItem?
    static func sync(apps: [LCAppModel]) {
        czfPendingSync?.cancel()
        let work = DispatchWorkItem {
            for groupURL in czfAllGroupURLs() {
                czfSyncOne(apps: apps, groupURL: groupURL)
            }
        }
        czfPendingSync = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private static func czfSyncOne(apps: [LCAppModel], groupURL: URL) {
        let pinnedKeySet = Set(LCUtils.appGroupUserDefault.stringArray(forKey: "CZFPinnedPanelApps") ?? [])
        var ordered: [LCAppModel] = []
        var seenKeys = Set<String>()
        for app in apps {
            let key = CZFPinnedAppsStore.pinKey(for: app)
            guard seenKeys.insert(key).inserted else { continue }
            // 隐藏 App 不上桌面小组件，被亲手置顶的除外。
            if app.appInfo.isHidden && !pinnedKeySet.contains(key) { continue }
            ordered.append(app)
        }
        let iconsDir = groupURL.appendingPathComponent(iconsDirName, isDirectory: true)
        czfLoadStampsIfNeeded(groupURL: groupURL)
        var entries: [Entry] = []
        var liveIconNames = Set<String>()
        var czfMissingIconApps: [LCAppModel] = [] // czf879BatchHeal
        // 本轮真要落盘的图标（编码+写盘在后台队列做）。
        var pendingIcons: [(name: String, image: UIImage, stamp: String?)] = []
        for app in ordered {
            let key = CZFPinnedAppsStore.pinKey(for: app)
            guard let relativeBundlePath = app.appInfo.relativeBundlePath else { continue }
            let displayName = app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? key
            // 深链的容器参数：当前选中容器优先，取不到退到 dataUUID
            //（容器文件夹名就是 dataUUID，见 CZFAppGridView 复制深链）。
            let folderName = app.uiSelectedContainer?.folderName ?? app.appInfo.dataUUID ?? ""
            var iconFileName = ""
            // czfWidgetIconHeal: 只读磁盘缓存（快路径）；缓存偶发未命中时
            // 保住 App Group 里上一轮的好图标，绝不把好图删成字母占位；
            // 同时后台生成补齐，生成完再同步一次（防重入见 czfHealMissingIcon）。
            // czf894Smooth: stamp 没变且目标图还在时连图标磁盘
            // 读取/解码都跳过（892 每轮先全量读图再判 stamp）。
            let czfStamp = czfIconSourceStamp(for: app.appInfo)
            let czfTarget = iconsDir.appendingPathComponent("\(key).png")
            if czfStamp != nil,
               FileManager.default.fileExists(atPath: czfTarget.path),
               czfRecordedStamp(for: "\(key).png") == czfStamp {
                iconFileName = "\(key).png"
                liveIconNames.insert(iconFileName)
            } else if let icon = CZFAppIconLoader.cachedIconOnly(for: app.appInfo, darkModeIcon: false) {
                iconFileName = "\(key).png"
                liveIconNames.insert(iconFileName)
                pendingIcons.append((name: iconFileName, image: icon, stamp: czfStamp))
            } else if czf879ValidIconFile(iconsDir.appendingPathComponent("\(key).png")) {
                // czfWidgetIconHeal + czf879ValidOldIcon: 上一轮好图标还在
                // 且非空才引用（0 字节残文件引用了照样字母占位）；后台补生成。
                iconFileName = "\(key).png"
                liveIconNames.insert(iconFileName)
                czfMissingIconApps.append(app)
            } else {
                czfMissingIconApps.append(app)
            }
            entries.append(Entry(key: key, displayName: displayName, relativeBundlePath: relativeBundlePath, folderName: folderName, iconFileName: iconFileName))
        }
        if !czfMissingIconApps.isEmpty { czfHealMissingIcons(missing: czfMissingIconApps, apps: apps) }
        let url = groupURL.appendingPathComponent(fileName)
        let jsonData = try? JSONEncoder().encode(entries)
        let existingJSON = try? Data(contentsOf: url)
        let jsonChanged = jsonData != nil && jsonData != existingJSON
        guard jsonChanged || !pendingIcons.isEmpty else {
            // czf881WidgetReload: 内容没变但仍有缺图时也要刷时间线，
            // 否则组件攥着旧字母格归档、宿主这边永远等不到重读。
            if !czfMissingIconApps.isEmpty {
                WidgetCenter.shared.reloadAllTimelines()
            }
            return
        }
        let iconsToWrite = pendingIcons
        let liveNames = liveIconNames
        czfWriteQueue.async {
            let fm = FileManager.default
            var wroteAny = false
            if !iconsToWrite.isEmpty {
                try? fm.createDirectory(at: iconsDir, withIntermediateDirectories: true)
                var newStamps: [String: String] = [:]
                for item in iconsToWrite {
                    let sized = CZFWidgetSnapshot.czfWidgetSizedIcon(item.image)
                    guard let png = sized.pngData() else { continue }
                    do {
                        try png.write(to: iconsDir.appendingPathComponent(item.name), options: .atomic)
                        wroteAny = true
                        if let stamp = item.stamp {
                            newStamps[item.name] = stamp
                        }
                    } catch {
                        // 写失败不记 stamp：下轮同步照旧重写这一项。
                    }
                }
                if !newStamps.isEmpty {
                    CZFWidgetSnapshot.czfRecordStamps(newStamps, liveNames: liveNames, groupURL: groupURL)
                }
            }
            var czfJSONOK = !jsonChanged // czf879CleanupGate
            if jsonChanged, let data = jsonData {
                do {
                    try data.write(to: url, options: .atomic)
                    wroteAny = true
                    czfJSONOK = true
                } catch {
                }
            }
            // czf879CleanupGate: JSON 没写成时旧快照还在被组件读，
            // 此时删残留图标会把旧快照引用的图删成字母格——跳过清理。
            if czfJSONOK, let leftovers = try? fm.contentsOfDirectory(at: iconsDir, includingPropertiesForKeys: nil) {
                for file in leftovers where file.pathExtension.lowercased() == "png" && !liveNames.contains(file.lastPathComponent) {
                    do {
                        try fm.removeItem(at: file)
                        wroteAny = true
                    } catch {
                    }
                }
            }
            if wroteAny {
                // 部署目标 iOS 15，WidgetCenter（iOS 14+）恒可用，无需 #available。
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }

    // czf879BatchHeal: 877 只补一个/轮且生成失败时完成回调重同步
    // 会对同一 App 无限重试（字母格永远等不到后面的 App 被补）。
    // 改批量补齐全部缺图 + 本进程已试集合（失败本进程不再重试，
    // 下次启动再试），锁保护，全部完成只重同步一次。
    private static var czfHealAttempted: [String: Date] = [:] // czf881WidgetRetry
    private static var czfHealing = false
    private static func czf879ValidIconFile(_ url: URL) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        return (size?.int64Value ?? 0) > 0
    }
    private static func czfHealMissingIcons(missing: [LCAppModel], apps: [LCAppModel]) {
        czfStateLock.lock()
        // czf888WidgetHeal: 正在补图时新来的缺图单不能先记
        // attempted 再丢掉（旧码记了账又因 czfHealing 返回，
        // 这批 120 秒内永不补、组件一直字母格）。先判忙再记账。
        if czfHealing { czfStateLock.unlock(); return }
        // czf881WidgetRetry: 生成失败不再本进程永不重试，120 秒后可再试。
        let now = Date()
        let todo = missing.filter { app in
            let key = CZFPinnedAppsStore.pinKey(for: app)
            if let last = czfHealAttempted[key], now.timeIntervalSince(last) < 120 { return false }
            czfHealAttempted[key] = now
            return true
        }
        if todo.isEmpty { czfStateLock.unlock(); return }
        czfHealing = true
        czfStateLock.unlock()
        let group = DispatchGroup()
        for app in todo {
            group.enter()
            CZFAppIconLoader.loadIconAsync(for: app.appInfo, darkModeIcon: false) { _ in group.leave() }
        }
        group.notify(queue: .main) {
            czfStateLock.lock(); czfHealing = false; czfStateLock.unlock()
            sync(apps: apps)
            // czf888WidgetHeal: 补图后仍缺图（生成失败）125 秒后
            // 自动再同步一轮重试，不等用户重进 App 页。
            DispatchQueue.main.asyncAfter(deadline: .now() + 125) { sync(apps: apps) }
        }
    }

    // MARK: - v173 同步优化内部（stamp 判变 + 后台写盘 + 图标尺寸）

    /// stamp 表文件名（App Group 根目录，仅宿主读写）。
    static let stampsFileName = "CZFWidgetSnapshotStamps.json"
    /// 图标落盘的最长边像素上限（小组件显示尺寸口径，见 sync 头注④）。
    static let iconMaxPixelSide: CGFloat = 144 // czfWidgetPNGDef: 144px 落盘，归档轻不退占位（原 v173 的 180 收紧）

    /// 后台写盘串行队列：编码/写盘/清理/stamp 落盘都在这里，
    /// 多轮同步按入队序执行，后一轮的落盘结果盖过前一轮。
    private static let czfWriteQueue = DispatchQueue(label: "czf.widgetSnapshot.write")
    private static let czfStateLock = NSLock()
    private static var czfStampsLoaded = false
    private static var czfIconStamps: [String: String] = [:]

    /// 进程内首次同步时把盘上的 stamp 表读进内存（之后只读内存、
    /// 由写盘队列在写成功后回写）。
    private static func czfLoadStampsIfNeeded(groupURL: URL) {
        czfStateLock.lock()
        defer { czfStateLock.unlock() }
        guard !czfStampsLoaded else { return }
        czfStampsLoaded = true
        let url = groupURL.appendingPathComponent(stampsFileName)
        if let data = try? Data(contentsOf: url),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            czfIconStamps = dict
        }
    }

    private static func czfRecordedStamp(for iconFileName: String) -> String? {
        czfStateLock.lock()
        defer { czfStateLock.unlock() }
        return czfIconStamps[iconFileName]
    }

    /// 记下本轮写成功的 stamp（顺手把已不在 live 集里的旧条目
    /// 剪掉，表不膨胀），并落盘。只在 czfWriteQueue 上调用。
    private static func czfRecordStamps(_ newStamps: [String: String], liveNames: Set<String>, groupURL: URL) {
        czfStateLock.lock()
        for (name, stamp) in newStamps {
            czfIconStamps[name] = stamp
        }
        czfIconStamps = czfIconStamps.filter { liveNames.contains($0.key) }
        let snapshot = czfIconStamps
        czfStateLock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: groupURL.appendingPathComponent(stampsFileName), options: .atomic)
        }
    }

    /// 图标源文件的 stamp：路径+修改时间+大小+落盘尺寸规格。
    /// 源文件的取法与 CZFAppIconLoader.cachedIconOnly 的读序逐一
    /// 对应（sync 恒用浅色口径）：自定义图标（宿主数据区新位置
    /// 优先、包内旧位置兜底，与 LCAppInfo.czfCustomIcon 同序）→
    /// 内置 SideStore 的缓存目录 → 包内 LCAppIconLight.png。
    /// 源文件不存在（图标只在内存缓存里）时返 nil＝不判变、照写。
    private static func czfIconSourceStamp(for appInfo: LCAppInfo) -> String? {
        let fm = FileManager.default
        var sourcePath: String?
        if appInfo.czfCustomIcon() != nil {
            guard let bundlePath = appInfo.bundlePath() else { return nil }
            let parent = (bundlePath as NSString).deletingLastPathComponent
            if (parent as NSString).lastPathComponent == "Applications" {
                let root = (parent as NSString).deletingLastPathComponent
                let fileName = (bundlePath as NSString).lastPathComponent + ".png"
                let storage = ((root as NSString).appendingPathComponent("CZFCustomIcons") as NSString).appendingPathComponent(fileName)
                if fm.fileExists(atPath: storage) {
                    sourcePath = storage
                }
            }
            if sourcePath == nil {
                let legacy = (bundlePath as NSString).appendingPathComponent("CZFCustomIcon.png")
                if fm.fileExists(atPath: legacy) {
                    sourcePath = legacy
                }
            }
        } else if appInfo is BuiltInSideStoreAppInfo {
            let path = LCPath.docPath
                .appendingPathComponent("SideStore/Library/Caches", isDirectory: true)
                .appendingPathComponent("BuiltInSideStoreIconCache", isDirectory: true)
                .appendingPathComponent("LCAppIconLight.png").path
            if fm.fileExists(atPath: path) {
                sourcePath = path
            }
        } else {
            guard let bundlePath = appInfo.bundlePath() else { return nil }
            let path = (bundlePath as NSString).appendingPathComponent("LCAppIconLight.png")
            if fm.fileExists(atPath: path) {
                sourcePath = path
            }
        }
        guard let path = sourcePath,
              let attrs = try? fm.attributesOfItem(atPath: path),
              let mtime = attrs[.modificationDate] as? Date,
              let size = attrs[.size] as? NSNumber else {
            return nil
        }
        return "\(path)|\(mtime.timeIntervalSince1970)|\(size.int64Value)|s\(Int(iconMaxPixelSide))"
    }

    /// 落盘前把图标缩到小组件显示尺寸：最长边超过上限才等比
    /// 缩小（scale=1 渲染，落盘像素＝目标像素）；没超过的原图
    /// 返回，pngData() 字节与旧版一致。
    private static func czfWidgetSizedIcon(_ icon: UIImage) -> UIImage {
        let pixelWidth: CGFloat
        let pixelHeight: CGFloat
        if let cg = icon.cgImage {
            pixelWidth = CGFloat(cg.width)
            pixelHeight = CGFloat(cg.height)
        } else {
            pixelWidth = icon.size.width * icon.scale
            pixelHeight = icon.size.height * icon.scale
        }
        let longest = max(pixelWidth, pixelHeight)
        guard longest > iconMaxPixelSide, longest > 0 else { return icon }
        let ratio = iconMaxPixelSide / longest
        let target = CGSize(width: (pixelWidth * ratio).rounded(), height: (pixelHeight * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { _ in
            icon.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    /// 3.8.732（F-3）：签名快到期快照文件名（App Group 根目录下）。
    static let expiryFileName = "CZFWidgetExpiry.json"

    /// 快照里的一个快到期签名（字段与扩展侧 CZFWidgetExpiryEntry 一一对应）。
    struct ExpiryEntry: Codable {
        /// 显示名。
        var name: String
        /// 剩余天数（负数=已过期）。
        var daysLeft: Int
        /// 到期日短串（如“12月2日”，CZFSignatureExpiry.dateText 同款）。
        var dateText: String
    }

    /// 签名快到期同步：取已按到期日排好序的 loaded 前 4 项写盘，
    /// 写完调 WidgetCenter 刷新时间线。只做 JSON 编码 + 原子写盘，
    /// 不读盘、不自己扫 mobileprovision（loadAll 是后台读盘活，
    /// 调用方 czfRefreshSignatureExpiry 已算好 loaded 数组传进来；
    /// sync() 是主线程调的，里面调 loadAll 会堵界面）。
    /// loaded 为空时写空数组（小组件显示空态，旧快照不残留）。
    /// dateText 读主线程专用的静态格式器——调用方在 MainActor.run
    /// 写回块里调（主线程），安全。
    static func syncExpiry(items: [CZFSignatureExpiry]) {
        guard let groupURL = appGroupURL() else { return }
        let entries = items.prefix(4).map { ExpiryEntry(name: $0.name, daysLeft: $0.daysLeft, dateText: $0.dateText) }
        let url = groupURL.appendingPathComponent(expiryFileName)
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: url, options: .atomic)
        }
        WidgetCenter.shared.reloadAllTimelines()
    }
}
