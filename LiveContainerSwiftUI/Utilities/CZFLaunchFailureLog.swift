//
//  CZFLaunchFailureLog.swift
//  LiveContainerSwiftUI
//
//  第十六版新增：经典模式 guest 启动失败留痕（借鉴 TreeNB 排障
//  体验第三项）。此前经典模式交接成功、宿主自杀后，guest 若在
//  加载/初始化阶段硬崩（原生崩溃、被系统杀），进程直接消失、
//  什么都没留下，下次打开宿主也无从知道哪个 App 没起来过。
//
//  机制（只加记录与呈现，不改启动链的逻辑、时序与重试）：
//  - 经典交接开始时（LCSharedUtils.launchToGuestAppWithClassicMode
//    入口，ObjC 侧），把「要打开的 App（selected 原值）+ 时间」
//    写进 UserDefaults 待确认标记 CZFPendingClassicLaunch。
//    确认类交互（JIT 确认框）都发生在这一步之前，取消不会误立。
//  - guest 加载完、找到入口、即将跳进自己 main 时（LCBootstrap
//    invokeAppMain 的「Go!」点，ObjC 侧），把标记清掉——
//    清得掉就说明这个 App 起来了。
//  - 下次宿主冷启动时标记还在，说明上次那个 App 没能进 main。
//    collectAtHostLaunch 把标记转成一条持久记录：本次冷启动若
//    恰有 error 键原文被既有通道消费（如交接失败、加载失败），
//    记录详情直接用那段原文；没有原文就是无声没起来，详情用
//    固定人话，绝不猜具体原因。
//  - 记录保留最近 5 条；错误对照页顶部可回看、可清除；第十五版
//    日志导出带上这一段。
//
//  观察不到、不假装能记的（登记）：guest 进 main 之后运行中
//  闪退（标记已清，与正常退出在宿主侧无区别）；多任务模式
//  guest 运行中崩溃（窗口条目消失，无专门留痕）——多任务的
//  启动失败本身宿主活着、走既有即时弹窗，不在本记录范围。
//
//  第一百零五版起，记录详情后多一句打点附注：宿主经典启动在
//  signApp 后留痕「本次是否真重签 + 签名耗时」（CZFClassic
//  SignTrace），guest 在 invokeAppMain 各关键步写时间戳
//  （CZFClassicLoadTrace，ObjC 侧 CZFClassicTraceAdd，仅经典
//  路有待确认标记时才写）；collectAtHostLaunch 转化记录时把
//  两份痕迹并成附注，时间对不上的不用、两键用后即清。
//  存储用 UserDefaults.standard，与 LCBootstrap 的
//  lcUserDefaults 同一存储（guest 与宿主是同一 App 容器，
//  两侧读写的是同一份）；所有写入都是普通键值写，失败最多
//  丢一条记录，不反过来影响启动流程。
//
//  第一百一十七版起，装载段步进多一条文件通道：guest 每步
//  以 open/write/fsync 直写 app-group 容器内的
//  CZFClassicLoadTrace.log（不经 cfprefsd；defaults 数组保
//  留同写），mainEntry 步的 extra 带宿主版本号。收集时优先
//  读文件、解析不出有效步进再回落 defaults 数组；弹窗文案
//  格式不变。
//

import Foundation

enum CZFLaunchFailureLog {

    struct Record: Identifiable {
        let bundleKey: String
        let time: Date
        let detail: String
        var id: String { "\(bundleKey)|\(time.timeIntervalSince1970)" }
    }

    /// 待确认标记键，与 LCSharedUtils.m / LCBootstrap.m 里的
    /// 同名字面量三处对齐，改名须三处一起改。
    static let pendingKey = "CZFPendingClassicLaunch"
    private static let recordsKey = "CZFLaunchFailureRecords"
    private static let maxRecords = 5

    // MARK: 宿主冷启动收集

    /// 标记还在就转成一条记录并清掉标记，返回新记录；没有标记
    /// 返回 nil。lastError 是本次冷启动既有 error 通道刚消费到
    /// 的原文（没有则传 nil）。
    @discardableResult
    static func collectAtHostLaunch(lastError: String?) -> Record? {
        let defaults = UserDefaults.standard
        guard let pending = defaults.dictionary(forKey: pendingKey) else { return nil }
        defaults.removeObject(forKey: pendingKey)
        let bundleKey = pending["bundle"] as? String ?? ""
        let time = (pending["time"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } ?? Date()
        let baseDetail: String
        if let lastError, !lastError.isEmpty {
            baseDetail = lastError
        } else {
            baseDetail = "启动时就闪退了，没有留下错误信息"
        }
        // 第一百零五版：把签名留痕与装载段打点并成一句附注挂在
        // 详情后面（没有打点时附注为空串，详情与原来逐字一致）。
        let detail = baseDetail + czfTraceSummary(defaults: defaults, pendingTime: time)
        let record = Record(bundleKey: bundleKey, time: time, detail: detail)
        var all = loadRecords()
        all.insert(record, at: 0)
        if all.count > maxRecords { all = Array(all.prefix(maxRecords)) }
        saveRecords(all)
        return record
    }

    // MARK: 第一百零五版：经典启动打点（签名留痕 + 装载段步进）

    /// 签名留痕键：宿主经典启动在 signApp 后写（LCAppModel.runApp）。
    private static let signTraceKey = "CZFClassicSignTrace"
    /// 装载段步进键：与 LCSharedUtils.m 里 CZFClassicTraceAdd 的
    /// 字面量对齐，改名须两处一起改。
    private static let loadTraceKey = "CZFClassicLoadTrace"

    /// 宿主经典启动签名结束后留痕：本次是否真重签/重打补丁 +
    /// 签名耗时。与待确认标记同存储（UserDefaults.standard）。
    static func recordSignTrace(resigned: Bool, durationMs: Int) {
        let payload: [String: Any] = [
            "time": Date().timeIntervalSince1970,
            "resigned": resigned,
            "ms": durationMs,
        ]
        UserDefaults.standard.set(payload, forKey: signTraceKey)
    }

    /// 把签名留痕与装载段打点并成一句附注。两个键无论用不用都
    /// 清掉（防旧账串到下一次记录）；时间对不上的不用：签名留
    /// 痕距本次交接超 10 分钟、装载步进早于本次标记的都丢弃。
    private static func czfTraceSummary(defaults: UserDefaults, pendingTime: Date) -> String {
        var notes: [String] = []
        if let sign = defaults.dictionary(forKey: signTraceKey) {
            defaults.removeObject(forKey: signTraceKey)
            if let rawTime = sign["time"] as? NSNumber {
                let gap = pendingTime.timeIntervalSince1970 - rawTime.doubleValue
                if gap >= -5 && gap <= 600 {
                    let resigned = (sign["resigned"] as? NSNumber)?.boolValue ?? false
                    let ms = (sign["ms"] as? NSNumber)?.intValue ?? 0
                    if resigned {
                        notes.append("启动前刚重签/重打补丁，签名耗时 \(ms)ms")
                    } else {
                        notes.append("启动前未重签，签名耗时 \(ms)ms")
                    }
                }
            }
        }
        let pendingMs = Int64(pendingTime.timeIntervalSince1970 * 1000)
        let steps = czfLoadTraceSteps(defaults: defaults, pendingMs: pendingMs)
        if !steps.isEmpty {
            if let first = steps.first {
                var segments: [String] = []
                var prev = first.ms
                for (index, step) in steps.enumerated() {
                    var segment = step.name
                    if index > 0 {
                        segment += " +\(step.ms - prev)ms"
                    }
                    if !step.extra.isEmpty {
                        segment += "（\(step.extra)）"
                    }
                    segments.append(segment)
                    prev = step.ms
                }
                var text = "装载打点：" + segments.joined(separator: " → ")
                if let last = steps.last, last.name != "beforeClear" {
                    text += "；死在 \(last.name) 之后"
                }
                notes.append(text)
            }
        }
        if notes.isEmpty { return "" }
        return "（" + notes.joined(separator: "；") + "）"
    }

    /// 解析打点条目（"epochMs|step|extra"），丢掉早于本次标记
    /// 5 秒以上的旧步进。文件与 defaults 两条通道同格式、同口径。
    private static func czfParseTraceEntries(_ raw: [String], pendingMs: Int64) -> [(ms: Int64, name: String, extra: String)] {
        var steps: [(ms: Int64, name: String, extra: String)] = []
        for entry in raw {
            let parts = entry.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            if parts.count >= 2, let entryMs = Int64(parts[0]), entryMs >= pendingMs - 5000 {
                let extra = parts.count > 2 ? String(parts[2]) : ""
                steps.append((ms: entryMs, name: String(parts[1]), extra: extra))
            }
        }
        return steps
    }

    /// 取装载段步进：第一百一十七版起优先文件通道（app-group
    /// 容器内的 CZFClassicLoadTrace.log，guest 每步 write+fsync
    /// 直写、不经 cfprefsd；文件名与 LCSharedUtils.m 里
    /// CZFClassicTraceFilePrepare 的字面量对齐，改名须两处一起
    /// 改）。文件读后即删（与旧键用后即清同口径）；文件不在、
    /// 读不出或解析不出有效步进时，回落旧 defaults 通道。
    private static func czfLoadTraceSteps(defaults: UserDefaults, pendingMs: Int64) -> [(ms: Int64, name: String, extra: String)] {
        if let groupPath = LCSharedUtils.appGroupPath()?.path {
            let filePath = (groupPath as NSString).appendingPathComponent("CZFClassicLoadTrace.log")
            if let content = try? String(contentsOfFile: filePath, encoding: .utf8) {
                try? FileManager.default.removeItem(atPath: filePath)
                let lines = content.components(separatedBy: "\n").filter { !$0.isEmpty }
                let steps = czfParseTraceEntries(lines, pendingMs: pendingMs)
                if !steps.isEmpty {
                    defaults.removeObject(forKey: loadTraceKey)
                    return steps
                }
            }
        }
        if let raw = defaults.array(forKey: loadTraceKey) as? [String] {
            defaults.removeObject(forKey: loadTraceKey)
            return czfParseTraceEntries(raw, pendingMs: pendingMs)
        }
        return []
    }

    // MARK: 第一百三十七版：多任务场景挂接探针 [MT] 收集

    /// 探针文件名：与 LCSharedUtils.m 里 CZFMTTraceAdd 的字面
    /// 量对齐，改名须两处一起改。宿主、客进程、客侧钩子三侧
    /// 共写这一个文件（行格式 "epochMs|[MT]step|extra"）。
    private static let mtTraceFileName = "CZFMTTrace.log"
    /// 弹窗只拼最后一段步进，防长会话把弹窗撑爆（总数仍报）。
    private static let mtTraceMaxSteps = 80

    /// 探针文件路径：全仓定位这个文件的唯一口径（弹窗读、
    /// 删与第一百五十一版起的日志导出共用这一处，杜绝各拼
    /// 各的路径日后漂移）。internal 而非 private 即为此。
    static func mtTraceFilePath() -> String? {
        guard let groupPath = LCSharedUtils.appGroupPath()?.path else { return nil }
        return (groupPath as NSString).appendingPathComponent(mtTraceFileName)
    }

    /// 导出兜底快照文件名（第一百五十一版加）：consume 时
    /// 删原件前把内容原样复制到同目录的这个文件。背景：
    /// 弹窗在冷启收集时展示即删，而导出动作恒在弹窗之后
    /// 发生——3.8.835 真机按此顺序导出时原件已不存在、
    /// 导出段只剩「无日志文件」。快照让同一份记录活到导
    /// 出手里，弹窗口径（展示即删）一字不变。
    private static let mtTraceSnapshotFileName = "CZFMTTrace.last.log"

    /// 快照文件路径：与原件同一口径（同目录、同拼法）。
    static func mtTraceSnapshotFilePath() -> String? {
        guard let groupPath = LCSharedUtils.appGroupPath()?.path else { return nil }
        return (groupPath as NSString).appendingPathComponent(mtTraceSnapshotFileName)
    }

    /// 读探针文件拼成弹窗文案（不删文件——由调用方确认真正
    /// 展示后调 consumeMTTrace 删除；本次展示不了就留给下次
    /// 冷启）。没有文件或解析不出步进返回 nil。
    static func peekMTTraceText() -> String? {
        guard let filePath = mtTraceFilePath(),
              let content = try? String(contentsOfFile: filePath, encoding: .utf8) else { return nil }
        let lines = content.components(separatedBy: "\n").filter { !$0.isEmpty }
        var steps: [(ms: Int64, name: String, extra: String)] = []
        for entry in lines {
            let parts = entry.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            if parts.count >= 2, let entryMs = Int64(parts[0]) {
                let extra = parts.count > 2 ? String(parts[2]) : ""
                steps.append((ms: entryMs, name: String(parts[1]), extra: extra))
            }
        }
        guard !steps.isEmpty else { return nil }
        let shown = Array(steps.suffix(mtTraceMaxSteps))
        var segments: [String] = []
        var prev = shown[0].ms
        for (index, step) in shown.enumerated() {
            var segment = step.name
            if index > 0 {
                segment += " +\(step.ms - prev)ms"
            }
            if !step.extra.isEmpty {
                segment += "（\(step.extra)）"
            }
            segments.append(segment)
            prev = step.ms
        }
        var text = "多任务探针记录（共 \(steps.count) 步"
        if steps.count > shown.count {
            text += "，只显示最后 \(shown.count) 步"
        }
        text += "）：" + segments.joined(separator: " → ")
        return text
    }

    /// 展示完删探针文件（与经典通道用后即清同口径）。
    /// 第一百五十一版：删原件前先把它复制为同目录快照
    /// （CZFMTTrace.last.log，覆盖旧快照），供日志导出在
    /// 原件已消费时兜底回收同一份记录（见快照名处注释）。
    static func consumeMTTrace() {
        if let filePath = mtTraceFilePath() {
            if let snapshotPath = mtTraceSnapshotFilePath() {
                try? FileManager.default.removeItem(atPath: snapshotPath)
                try? FileManager.default.copyItem(atPath: filePath, toPath: snapshotPath)
            }
            try? FileManager.default.removeItem(atPath: filePath)
        }
    }

    static func allRecords() -> [Record] { loadRecords() }

    static func clearAllRecords() {
        UserDefaults.standard.removeObject(forKey: recordsKey)
    }

    /// bundle 键（selected 原值，可能是相对路径或 bundle id）→
    /// 显示名：在当前 App 列表里按 bundle id / 相对路径两种
    /// 口径找，找不到回原值；列表还没加载完时也回原值。
    static func displayName(forBundleKey key: String) -> String {
        if key.isEmpty { return "某个 App" }
        for app in DataManager.shared.model.apps {
            if app.appInfo.bundleIdentifier() == key || app.appInfo.relativeBundlePath == key {
                return app.appInfo.displayName() ?? key
            }
        }
        return key
    }

    /// 一句人话提示（冷启动弹窗与记录展示共用句式）。
    static func noticeText(for record: Record) -> String {
        "上次打开「\(displayName(forBundleKey: record.bundleKey))」没起来：\(record.detail)"
    }

    /// 日志导出用纯文本（第十五版 LCLogExporter 汇集，逐行脱敏
    /// 在导出侧做，与诊断日志同口径）。
    static func exportText() -> String {
        let records = loadRecords()
        if records.isEmpty { return "（无记录）" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return records.map { record in
            "[\(fmt.string(from: record.time))] \(displayName(forBundleKey: record.bundleKey))（\(record.bundleKey)）：\(record.detail)"
        }.joined(separator: "\n")
    }

    // MARK: 存储（UserDefaults 字典数组，照仓内轻量写法）

    private static func loadRecords() -> [Record] {
        guard let raw = UserDefaults.standard.array(forKey: recordsKey) as? [[String: Any]] else { return [] }
        return raw.compactMap { dict in
            guard let bundle = dict["bundle"] as? String,
                  let timeNum = dict["time"] as? NSNumber,
                  let detail = dict["detail"] as? String else { return nil }
            return Record(bundleKey: bundle, time: Date(timeIntervalSince1970: timeNum.doubleValue), detail: detail)
        }
    }

    private static func saveRecords(_ records: [Record]) {
        let raw: [[String: Any]] = records.map {
            ["bundle": $0.bundleKey, "time": NSNumber(value: $0.time.timeIntervalSince1970), "detail": $0.detail]
        }
        UserDefaults.standard.set(raw, forKey: recordsKey)
    }
}
