//
//  LCEnvironmentCheckView.swift
//  LiveContainerSwiftUI
//
//  第十七版新增：环境自检页（借鉴 TreeNB 排障体验第四项）。
//  把原来只有免JIT诊断页（LCJITLessDiagnoseView）才看得到的
//  关键状态，加上几处只读探针，收成一页红绿勾自检：出问题
//  时先在这里看哪一项红了，再按指引去对应的地方处理。
//
//  与诊断页的关系：原页保留、检查项与结论一字未改，仍在
//  「设置 → 免JIT模式 → 诊断」。本页是汇总速览：证书那几项
//  读的是与诊断页同一批现成接口（LCUtils.certificateData、
//  LCSharedUtils.certificatePassword、LCUtils.validateCertificate、
//  LCSharedUtils.appGroupPath），结论口径与诊断页一致——证书
//  校验状态 0=有效、1=已吊销、其余=未通过，与诊断页
//  getStatusText 同一套判定。
//
//  检查项与读取来源（全只读）：
//  - 版本信息：Bundle.main.infoDictionary + UIDevice 系统版本
//  - 安装来源：LCUtils.store()（诊断页同款）
//  - 宿主签名到期：CZFSignatureExpiryReader.expiryInfo 读宿主
//    embedded.mobileprovision 的 ExpirationDate（纯本地解析）
//  - App 分组可访问：LCSharedUtils.appGroupPath() != nil
//    （诊断页同款）
//  - 数据目录可写：FileManager.isWritableFile 只看属性不落盘
//    （新探针，唯一的写入式检查被排除在外——不真写文件）
//  - 免JIT证书已导入 / 证书校验：见上，诊断页同款
//  - VPN 组件文件：Xray / sing-box 双核是静态链进主二进制的
//    （无散文件可探，App 能打开即在）；包内唯一的散装组件是
//    出网代理 CZFProxy.dylib（CZFVPNManager 同款读法
//    Bundle.main.url(forResource:)），探它在不在
//  - 最近启动失败：CZFLaunchFailureLog.allRecords()（第十六版）
//
//  灰色口径：拿不到 / 不适用的项一律灰色「未检测」并写明
//  原因（如没导入证书时证书校验不适用、读不到安装来源
//  标记），不硬凑红绿。全部检查只读：不触发任何修复动作，
//  不改任何状态。
//
//  第二十二版追加「一键处理」：非正常项行下加按钮，只做
//  三件事——跳现成页面（诊断页 / 错误对照页 / 返回设置页
//  的证书分组）、打开该项专属「处理办法」说明页（签名到期、
//  VPN 组件缺失、安装来源读不到这类 App 内修不了的，说明
//  里带备份跳转）、无其他动作。逐项核查过：数据目录不可写
//  与分组不可访问的根源都在签名 / 分组权限，App 内没有
//  现成安全修复路径，故不设一键修复、不臆造修复动作。
//  检查项的判定逻辑与口径一字未改。
//

import SwiftUI
import UIKit

struct LCEnvironmentCheckView: View {

    enum Status {
        case ok, bad, unknown
    }

    // 「一键处理」按钮的落点（第二十二版）：只导航与说明，
    // 不执行任何修复动作。
    enum Action {
        case diagnose       // 跳免JIT诊断页（同栈现成页）
        case errorGuide     // 跳错误对照页（启动失败记录在那页）
        case backToSettings // 返回设置页（证书导入/删除在上一层）
        case fixGuide       // 打开本项专属「处理办法」说明页
    }

    struct Item: Identifiable {
        let key: String
        var id: String { key }
        let name: String
        var status: Status
        var conclusion: String
        var guidance: String?
        var action: Action? = nil
    }

    @Environment(\.dismiss) private var dismiss
    @State private var items: [Item] = []
    @State private var loaded = false

    var body: some View {
        Form {
            if loaded {
                Section {
                    Text(summaryText)
                        .font(.headline)
                }
                Section {
                    ForEach(items) { item in
                        HStack(alignment: .top, spacing: 10) {
                            statusIcon(item.status)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name)
                                Text(item.conclusion)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                if let guidance = item.guidance {
                                    Text(guidance)
                                        .font(.footnote)
                                        .foregroundStyle(.orange)
                                }
                                if let action = item.action {
                                    actionButton(item: item, action: action)
                                        .padding(.top, 2)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } footer: {
                    Text("自检只是把现有状态读出来看一遍，不会改任何东西。带按钮的项点一下就能直达处理的地方。证书那几项想看更细的（团队 ID、有效期原文），去「设置 → 免JIT模式 → 诊断」。")
                }
            }
        }
        .navigationTitle("环境自检")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    runChecks()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .onAppear {
            if !loaded {
                runChecks()
            }
        }
    }

    private var summaryText: String {
        let okCount = items.filter { $0.status == .ok }.count
        let badCount = items.filter { $0.status == .bad }.count
        let unknownCount = items.filter { $0.status == .unknown }.count
        var parts = ["\(okCount) 项正常"]
        if badCount > 0 { parts.append("\(badCount) 项要处理") }
        if unknownCount > 0 { parts.append("\(unknownCount) 项未检测") }
        return parts.joined(separator: " · ")
    }

    // 「一键处理」按钮（第二十二版）：文案与落点按归类——
    // 能跳现成页面的叫「去处理」，App 内修不了的叫
    // 「处理办法」打开专属说明页。
    @ViewBuilder
    private func actionButton(item: Item, action: Action) -> some View {
        switch action {
        case .diagnose:
            NavigationLink {
                LCJITLessDiagnoseView()
            } label: {
                Text("去处理")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .errorGuide:
            NavigationLink {
                LCErrorGuideView()
            } label: {
                Text("去处理")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .backToSettings:
            Button {
                dismiss()
            } label: {
                Text("去处理")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .fixGuide:
            NavigationLink {
                LCEnvironmentFixGuideView(itemKey: item.key, itemName: item.name)
            } label: {
                Text("处理办法")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func statusIcon(_ status: Status) -> some View {
        switch status {
        case .ok:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .bad:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        case .unknown:
            Image(systemName: "questionmark.circle.fill")
                .foregroundStyle(.gray)
        }
    }

    // MARK: 检查（全只读）

    private func runChecks() {
        var list: [Item] = []
        let fm = FileManager.default

        // 版本信息（现成只读：Bundle 信息 + 系统版本）
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "未知"
        let build = info?["CFBundleVersion"] as? String ?? "未知"
        list.append(Item(
            key: "version", name: "版本信息", status: .ok,
            conclusion: "LiveContainer \(version)（构建 \(build)）· iOS \(UIDevice.current.systemVersion)"))

        // 安装来源（诊断页同款 LCUtils.store()）
        let store = LCUtils.store()
        if store == .Unknown {
            list.append(Item(
                key: "store", name: "安装来源", status: .unknown,
                conclusion: "未检测：读不到安装来源标记（不影响日常使用）",
                action: .fixGuide))
        } else {
            list.append(Item(
                key: "store", name: "安装来源", status: .ok,
                conclusion: LCUtils.getStoreName()))
        }

        // 宿主签名到期（现成只读：CZFSignatureExpiryReader 解析
        // 宿主 embedded.mobileprovision；天数口径与
        // CZFSignatureExpiry.daysLeft 同式：起止都取当天零点）
        if let provisionPath = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
           let expiryDate = CZFSignatureExpiryReader.expiryInfo(inFile: provisionPath).date {
            let cal = Calendar.current
            let daysLeft = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: expiryDate)).day ?? 0
            // 日期文案与 CZFSignatureExpiry.dateText 同格式（M月d日）
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "M月d日"
            let dateText = dateFormatter.string(from: expiryDate)
            if daysLeft < 0 {
                list.append(Item(
                    key: "hostExpiry", name: "宿主签名到期", status: .bad,
                    conclusion: "已过期 \(-daysLeft) 天（\(dateText)到期）",
                    guidance: "用当初装 LiveContainer 的办法重新签名安装一次就能续上；「错误对照与自助排查」里「签名快到期」一条有详细说明。",
                    action: .fixGuide))
            } else if daysLeft == 0 {
                list.append(Item(
                    key: "hostExpiry", name: "宿主签名到期", status: .bad,
                    conclusion: "今天到期",
                    guidance: "用当初装 LiveContainer 的办法重新签名安装一次就能续上；「错误对照与自助排查」里「签名快到期」一条有详细说明。",
                    action: .fixGuide))
            } else if daysLeft <= 7 {
                list.append(Item(
                    key: "hostExpiry", name: "宿主签名到期", status: .bad,
                    conclusion: "只剩 \(daysLeft) 天（\(dateText)到期）",
                    guidance: "尽快用当初装 LiveContainer 的办法重新签名安装一次续上，别等过期了 App 打不开。",
                    action: .fixGuide))
            } else {
                list.append(Item(
                    key: "hostExpiry", name: "宿主签名到期", status: .ok,
                    conclusion: "剩 \(daysLeft) 天（\(dateText)到期）"))
            }
        } else {
            list.append(Item(
                key: "hostExpiry", name: "宿主签名到期", status: .unknown,
                conclusion: "未检测：这个安装包里读不到签名到期日",
                action: .fixGuide))
        }

        // App 分组可访问（诊断页同款 LCSharedUtils.appGroupPath()）
        let groupURL = LCSharedUtils.appGroupPath()
        if groupURL != nil {
            list.append(Item(
                key: "appGroup", name: "App 分组", status: .ok,
                conclusion: "可以访问"))
        } else {
            list.append(Item(
                key: "appGroup", name: "App 分组", status: .bad,
                conclusion: "访问不了数据目录",
                guidance: "多半是签名时 App 分组没配对。去「设置 → 免JIT模式 → 诊断」看分组那几项，或重新签名安装时确认分组还在。",
                action: .diagnose))
        }

        // 数据目录可写（新只读探针：isWritableFile 只看属性，
        // 不真写文件；分组拿不到时本项无从测起，走灰色）
        if let groupURL {
            if fm.isWritableFile(atPath: groupURL.path) {
                list.append(Item(
                    key: "dataWritable", name: "数据目录可写", status: .ok,
                    conclusion: "可写"))
            } else {
                list.append(Item(
                    key: "dataWritable", name: "数据目录可写", status: .bad,
                    conclusion: "不可写，存不了数据",
                    guidance: "先把 App 完全关掉重开再看；还不行多半是签名 / 分组问题，去「设置 → 免JIT模式 → 诊断」看分组那几项。",
                    action: .diagnose))
            }
        } else {
            list.append(Item(
                key: "dataWritable", name: "数据目录可写", status: .unknown,
                conclusion: "未检测：先要能拿到数据目录（见上一项）",
                action: .diagnose))
        }

        // 免JIT证书（诊断页同款两个现成读点）
        let certFound = LCUtils.certificateData() != nil
        let certPassFound = LCSharedUtils.certificatePassword() != nil
        if certFound && certPassFound {
            list.append(Item(
                key: "certImported", name: "免JIT证书", status: .ok,
                conclusion: "已导入（证书和密码都在）"))
        } else {
            list.append(Item(
                key: "certImported", name: "免JIT证书", status: .unknown,
                conclusion: "未检测：还没导入证书（不用免JIT模式打开 App 的话不需要导）",
                guidance: "要用免JIT模式的话：设置 → 免JIT模式 → 导入证书。",
                action: .backToSettings))
        }

        // 免JIT证书校验（诊断页同款 LCUtils.validateCertificate，
        // 异步回填；没证书时不适用，走灰色）
        if certFound {
            list.append(Item(
                key: "certValid", name: "免JIT证书校验", status: .unknown,
                conclusion: "正在校验…"))
        } else {
            list.append(Item(
                key: "certValid", name: "免JIT证书校验", status: .unknown,
                conclusion: "未检测：还没导入证书",
                action: .backToSettings))
        }

        // VPN 组件文件（新只读探针：双核静态链入主二进制无散
        // 文件可探；散装组件只有出网代理 CZFProxy.dylib，
        // CZFVPNManager 1227/1247 行同款读法）
        if Bundle.main.url(forResource: "CZFProxy", withExtension: "dylib") != nil {
            list.append(Item(
                key: "vpnCore", name: "VPN 组件文件", status: .ok,
                conclusion: "Xray / sing-box 双核已内置在安装包里，代理组件文件也在"))
        } else {
            list.append(Item(
                key: "vpnCore", name: "VPN 组件文件", status: .bad,
                conclusion: "代理组件文件缺失，安装包不完整",
                guidance: "重新下载完整的安装包再装一次。",
                action: .fixGuide))
        }

        // 最近启动失败（第十六版 CZFLaunchFailureLog 现成只读）
        let failureRecords = CZFLaunchFailureLog.allRecords()
        if failureRecords.isEmpty {
            list.append(Item(
                key: "launchFailure", name: "最近启动失败", status: .ok,
                conclusion: "最近没有启动失败记录"))
        } else {
            let latest = failureRecords[0]
            list.append(Item(
                key: "launchFailure", name: "最近启动失败", status: .bad,
                conclusion: "有 \(failureRecords.count) 条记录。最近一次：\(CZFLaunchFailureLog.noticeText(for: latest))",
                guidance: "「错误对照与自助排查」页顶部能回看全部记录，也能在那里清掉。",
                action: .errorGuide))
        }

        items = list
        loaded = true

        // 证书校验异步回填（与诊断页 onAppear 同一调用、同一
        // 判定：0=有效、1=已吊销、出错=未通过）
        if certFound {
            LCUtils.validateCertificate { status, date, _, error in
                var conclusion: String
                var itemStatus: Status
                var guidance: String?
                var itemAction: Action?
                if error != nil {
                    itemStatus = .bad
                    conclusion = "校验未通过"
                    guidance = "去「设置 → 免JIT模式 → 诊断」看证书那几项的原文。"
                    itemAction = .diagnose
                } else if status == 0 {
                    itemStatus = .ok
                    if let date {
                        let formatter = DateFormatter()
                        formatter.dateStyle = .short
                        formatter.timeStyle = .medium
                        conclusion = "证书有效，到期 \(formatter.string(from: date))"
                    } else {
                        conclusion = "证书有效"
                    }
                } else if status == 1 {
                    itemStatus = .bad
                    conclusion = "证书已被吊销"
                    guidance = "删掉旧证书、重新导入一张：设置 → 免JIT模式 → 删除证书 / 导入证书。"
                    itemAction = .backToSettings
                } else {
                    itemStatus = .bad
                    conclusion = "校验未通过"
                    guidance = "去「设置 → 免JIT模式 → 诊断」看证书那几项的原文。"
                    itemAction = .diagnose
                }
                if let idx = items.firstIndex(where: { $0.key == "certValid" }) {
                    items[idx].status = itemStatus
                    items[idx].conclusion = conclusion
                    items[idx].guidance = guidance
                    items[idx].action = itemAction
                }
            }
        }
    }
}

// MARK: - 「处理办法」说明页（第二十二版）
//
// App 内修不了的项（签名到期、组件缺失）与无需处理的项
// （安装来源读不到）的专属最短路径说明。步骤只引用 App
// 现有功能：备份在数据管理页、详细条目在错误对照页；
// 说明里的跳转都是同栈现成页。
struct LCEnvironmentFixGuideView: View {
    let itemKey: String
    let itemName: String

    var body: some View {
        Form {
            Section {
                Text(bodyText)
            }
            if itemKey == "hostExpiry" || itemKey == "vpnCore" {
                Section {
                    NavigationLink {
                        LCDataManagementView()
                    } label: {
                        Text("去数据管理备份")
                    }
                    if itemKey == "hostExpiry" {
                        NavigationLink {
                            LCErrorGuideView()
                        } label: {
                            Text("看「错误对照与自助排查」")
                        }
                    }
                }
            }
        }
        .navigationTitle("处理办法")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var bodyText: String {
        switch itemKey {
        case "hostExpiry":
            return "给 App 签名的证书到期后，系统就不让打开了；这一项读不到到期日时，多半是签名方式没带到期信息。App 没法给自己重新签名，只能在外面续，按下面三步走最稳妥：\n\n1. 先备份：点下面「去数据管理备份」，把数据备份一份留着。\n2. 用当初装 LiveContainer 的办法（同一个签名工具），把最新版安装包覆盖安装一次——覆盖装不清数据，签名会重新算时间。\n3. 装完回到自检页点右上角刷新，确认这一项变绿。\n\n「错误对照与自助排查」里「签名快到期」一条也是同样的说明。"
        case "vpnCore":
            return "出网代理组件文件在安装包里缺了一份，App 内没法补出来，只能重装完整的包：\n\n1. 先备份：点下面「去数据管理备份」，把数据备份一份留着。\n2. 重新下载完整的安装包，用当初装 LiveContainer 的办法覆盖安装一次。\n3. 装完回到自检页点右上角刷新，确认这一项变绿。"
        case "store":
            return "读不到安装来源标记，是因为这种签名 / 安装方式没有在包里留下来源标记。这一项不影响日常使用，不用处理；其他项都正常就可以放心用。"
        default:
            return "这一项暂时没有专门的处理办法，按自检页上的橙色提示处理即可。"
        }
    }
}
