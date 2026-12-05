//
//  LCLogExporter.swift
//  LiveContainerSwiftUI
//
//  第十五版新增：日志导出汇集（借鉴 TreeNB 排障体验第二项）。
//  只读汇集仓内已经落盘的日志，拼成一个文本文件走系统分享，
//  方便用户出问题时把日志发出来定位，不用口头描述。
//  不新造任何日志写入：VPN 双核日志与 CZF-HitTest 诊断日志
//  的写入、轮转逻辑一概不碰，本文件只读它们的尾部。
//
//  汇集范围（均为已落盘文件）：
//  - VPN 核心日志：CZFVPNManager.coreLogTail（sing-box.log +
//    Xray error.log，其内部已逐行脱敏）
//  - 核心轮转旧日志：sing-box.log.1 / error.log.1 的尾部
//  - 多任务/启动诊断：Documents/CZF-HitTest.log 的尾部
//    （含 [CZF-Launch] guest 启动诊断行）
//  - 多任务探针记录：app-group 容器内 CZFMTTrace.log 的尾
//    部（第一百五十版追加；宿主/客进程/客侧钩子三侧共写的
//    [MT] 步进全文，与 CZFLaunchFailureLog 弹窗读的是同一
//    个文件——导出带上它，一次导出即得探针全文文本，不
//    必再靠弹窗截图逐段回收）
//    （第一百五十一版修路：定位改走弹窗的同一口径
//    CZFLaunchFailureLog.mtTraceFilePath()，全仓只此一处
//    拼该文件路径；原件若已被弹窗展示即删（consume），
//    回落其删前快照 CZFMTTrace.last.log——835 真机导出
//    为空正是这个时序：导出恒在弹窗消费之后。）
//  - 最近启动失败记录：第十六版 CZFLaunchFailureLog 的持久
//    记录（经典模式没起来过的 App，最多 5 条，逐行同款脱敏）
//  这几类逐行过 CZFVPNManager.sanitizeCoreLogLine 同款脱敏
//  （链接 userinfo、query、password/token/uuid 等凭证、
//  Authorization、IPv4 均抹除）；域名与源地址不在该规则的
//  脱敏范围内，靠入口处的一句话明示提醒用户只发给信任的人。
//

import Foundation
import UIKit

enum LCLogExporter {

    /// 拼好导出文本并写进临时目录，返回文件 URL；写失败返回 nil。
    /// 文件由调用方在分享活动真正结束后删除（照 L27 口径走
    /// ActivityViewController 的 completion，不在 onDismiss 删：
    /// “存储到‘文件’”等活动在 sheet 关掉后才读源文件）。
    static func makeExportFile() -> URL? {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveContainer-logs-\(fmt.string(from: Date())).txt")
        do {
            try buildExportText().write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    private static func buildExportText() -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        var out: [String] = []
        out.append("LiveContainer 日志导出")
        out.append("导出时间：\(fmt.string(from: Date()))")
        out.append("App 版本：\(version)（构建 \(build)）")
        out.append("系统版本：iOS \(UIDevice.current.systemVersion)")
        out.append("说明：以下为 App 内已落盘日志的尾部汇集，已按 App 内既有规则脱敏（链接密码、token、IP 等已抹除）；域名、源地址等仍可能出现，请只发给信任的人。")
        out.append("")
        out.append("====== VPN 核心日志（sing-box / Xray error）======")
        out.append(CZFVPNManager.coreLogTail(maxLinesPerFile: 300))
        out.append("")
        out.append(contentsOf: rotatedSection(
            title: "sing-box 旧日志（轮转 .1）",
            url: URL(fileURLWithPath: CZFVPNManager.singBoxLogURL.path + ".1")))
        out.append("")
        out.append(contentsOf: rotatedSection(
            title: "Xray error 旧日志（轮转 .1）",
            url: URL(fileURLWithPath: CZFVPNManager.xrayErrorLogURL.path + ".1")))
        out.append("")
        out.append("====== 多任务 / 启动诊断日志（CZF-HitTest.log，尾部）======")
        let hitTestURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CZF-HitTest.log")
        if let lines = tailLines(hitTestURL, maxBytes: 256 * 1024, maxLines: 400) {
            out.append(contentsOf: lines.map { CZFVPNManager.sanitizeCoreLogLine($0) })
        } else {
            out.append("（无日志文件）")
        }
        out.append("")
        out.append("====== 多任务探针记录（CZFMTTrace.log，尾部）======")
        // 第一百五十一版修路：定位改走弹窗（CZFLaunchFailureLog）
        // 的同一个 mtTraceFilePath()——全仓只此一处拼这个文件
        // 的路径，导出与弹窗自此同源同口径，不再各拼各的。
        // 835 真机导出为空的根源不在路径（旧写法经 appGroupPath
        // 拼出的也是同一个文件），而在时序：弹窗冷启展示即删
        // 原件（consumeMTTrace），导出恒在其后。故原件不在时
        // 回落消费前快照（CZFMTTrace.last.log，consume 时落
        // 盘），两处都无才报无文件。
        let mtTraceLines = CZFLaunchFailureLog.mtTraceFilePath()
            .flatMap { tailLines(URL(fileURLWithPath: $0), maxBytes: 256 * 1024, maxLines: 400) }
            ?? CZFLaunchFailureLog.mtTraceSnapshotFilePath()
            .flatMap { tailLines(URL(fileURLWithPath: $0), maxBytes: 256 * 1024, maxLines: 400) }
        if let lines = mtTraceLines {
            out.append(contentsOf: lines.map { CZFVPNManager.sanitizeCoreLogLine($0) })
        } else {
            out.append("（无日志文件）")
        }
        out.append("")
        out.append("====== 最近启动失败记录（经典模式）======")
        out.append(contentsOf: CZFLaunchFailureLog.exportText()
            .components(separatedBy: "\n")
            .map { CZFVPNManager.sanitizeCoreLogLine($0) })
        return out.joined(separator: "\n")
    }

    private static func rotatedSection(title: String, url: URL) -> [String] {
        var out = ["====== \(title) ======"]
        if let lines = tailLines(url, maxBytes: 128 * 1024, maxLines: 300) {
            out.append(contentsOf: lines.map { CZFVPNManager.sanitizeCoreLogLine($0) })
        } else {
            out.append("（无日志文件）")
        }
        return out
    }

    /// 只读文件尾部 maxBytes 字节，取最后 maxLines 行；文件不存在/
    /// 为空/全是空白行返回 nil。与 CZFVPNManager 内部的 tailOfFile
    /// 同做法（那个是 private，借不了）：截断点切在行中间时丢掉
    /// 首个不完整行，UTF-8 用 lossy 解码，半个字符不报错。
    private static func tailLines(_ url: URL, maxBytes: Int, maxLines: Int) -> [String]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil,
              let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        if start > 0, let firstNL = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstNL)...])
        }
        let lines = Array(text.components(separatedBy: .newlines).suffix(maxLines))
        if lines.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { return nil }
        return lines
    }
}
