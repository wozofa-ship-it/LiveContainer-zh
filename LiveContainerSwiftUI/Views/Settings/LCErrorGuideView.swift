//
//  LCErrorGuideView.swift
//  LiveContainerSwiftUI
//
//  第十二版新增：内置「错误对照与自助排查」页（借鉴 TreeNB
//  的排障体验）。把全 App 真实存在的用户可见报错收成对照表：
//  报错原文 → 人话解释 → 处理步骤。纯静态呈现，离线可用，
//  不联网、不读用户数据，不碰任何现有功能逻辑。
//  条目来源（均为现行代码里的真实报错，逐条核过）：
//  - 证书/签名：LCAppModel.swift:1802、LCAppListView.swift:4863、
//    LCTweaksView.swift:159、CZFSignatureExpiry.swift:30-31/211-212
//  - 安装/导入：LCAppListView.swift:4435/4461/4504/4523/4529、
//    LCTweaksView.swift:976、CZFLocalIpaFolderView.swift:300
//  - 源/下载：LCAltStoreSourcesView.swift:1833/1998/607、
//    LCAppListView.swift:5324、LCDownloadView.swift:1178
//  - 启动/JIT：LCAppModel.swift:1073、LCAppListView.swift:6869 起
//  - VPN：CZFVPNManager.swift:416/421/449/481/1962/2044/2092/2418、
//    CZFVPNSettingsView.swift:1167/1194
//  - 备份/恢复：LCDataManagementView.swift:1454/3505/3822/4204/5739/5864
//  - 更新：LCSettingsView.swift:149
//

import SwiftUI

struct LCErrorGuideView: View {

    // 第十五版：日志导出的待分享文件（非 nil 时弹系统分享表）。
    @State private var czfLogExportURL: URL?

    // 第十六版：经典模式启动失败记录（CZFLaunchFailureLog，进页
    // 时取当下值；清除后本地同步置空、整段随之消失）。
    @State private var czfFailureRecords: [CZFLaunchFailureLog.Record] = CZFLaunchFailureLog.allRecords()

    private func czfRecordTimeText(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt.string(from: date)
    }

    private struct Entry: Identifiable {
        let id = UUID()
        /// 现象 / 报错原文（与 App 里实际显示的文案一致）
        let title: String
        /// 人话解释
        let explain: String
        /// 处理步骤（App 内真实可走的路径）
        let steps: String
    }

    private struct Group: Identifiable {
        let id = UUID()
        let name: String
        let entries: [Entry]
    }

    private let groups: [Group] = [
        Group(name: "证书与签名", entries: [
            Entry(
                title: "「证书缺失，模块无法签名：请到设置 → 证书里重新导入证书，再打开 App」",
                explain: "免JIT模式打开 App 前，要先用你导入的证书给 App 签名；证书不在了就签不了，App 打不开。",
                steps: "1. 设置页「免JIT模式」分组里点「导入证书」，选你的证书文件；\n2. 当初从 SideStore / AltStore 装的，也可以点「从 SideStore / AltStore 导入证书」那一行；\n3. 导好后回 App 页重新打开。"
            ),
            Entry(
                title: "「签名失败，请重试」",
                explain: "签名这一步出错了。常见原因：证书密码不对、证书已过期，或者证书文件本身不完整。",
                steps: "1. 先直接重试一次；\n2. 还失败，去设置页「免JIT模式」看证书还在不在；\n3. 证书有密码的，确认密码没填错；\n4. 都不行就删掉证书重新导入。"
            ),
            Entry(
                title: "「未设置证书密码，无法签名模块：去设置页导入证书并设置密码」",
                explain: "模块签名需要证书和它的密码，两样缺一样都签不了。",
                steps: "设置页「免JIT模式」里导入证书并设置好证书密码，再回模块页重试。"
            ),
            Entry(
                title: "通知「签名快到期 / 今天到期」，或证书显示「已过期 X 天」",
                explain: "给 App 签名的证书快到期或已经过期；过期后已装的 App 会打不开，尽量在到期前处理。",
                steps: "用当初装 LiveContainer 的方式重新签装一次（比如用 SideInstaller、Seal 更新，或重新导入新证书），装好后 App 就能继续用。"
            ),
        ]),
        Group(name: "安装与导入", entries: [
            Entry(
                title: "「这个 IPA 还没下载完（iCloud 文件），请先在「文件」里点一下它、等下载完成再安装」",
                explain: "这个文件还只在 iCloud 云端，本机没有完整文件，所以装不了。",
                steps: "打开系统「文件」App，点一下这个 IPA，等它下载完成，再回 LiveContainer 安装。"
            ),
            Entry(
                title: "「存储空间不足：安装这个 App 约需 … 空闲空间，当前只剩 …」",
                explain: "手机剩余空间不够装这个 App，报错里写了需要多少、还剩多少。",
                steps: "设置页「存储管理」里清掉不用的 App 数据或缓存，腾出足够空间再装。"
            ),
            Entry(
                title: "「这个 IPA 已损坏或下载不完整，请重新下载」",
                explain: "文件下坏了或没下完，内容不完整，没法安装。",
                steps: "删掉这个 IPA 重新下载；从源里装的，回源页刷新后重新下载。"
            ),
            Entry(
                title: "「这个 App 是加密的（App Store 原包），装不了，请换解密后的 IPA 再装」/「XXX requires a decrypted arm64 executable」",
                explain: "这个 IPA 是从 App Store 直接下载的原包，主程序被苹果加密（FairPlay），LiveContainer 解不开、签不了；第二句英文是包里的扩展（键盘、Widget 这类）被加密或没有 arm64 版本时报的，意思一样。加密是在装到签名那一步才查出来的，安装预览里看不出来。",
                steps: "1. 删掉这个 IPA；\n2. 换一份解密后的 IPA（解密包、砸壳包）重新下载再装；\n3. 没有解密版的话，这个 App 暂时装不了。"
            ),
            Entry(
                title: "「这个文件里没有 App 包，不是完整的 IPA，请重新下载或换一个文件」/「这个 IPA 的 Info.plist 缺失或已损坏，读不出 App 信息，请重新下载」",
                explain: "选的文件不是一个完整的 IPA，或者包里的关键文件读不出来，多半是文件下坏了或选错了文件。",
                steps: "1. 确认选的是 .ipa 文件；\n2. 重新下载一份再装。"
            ),
            Entry(
                title: "模块导入后提示「以下 X 个导入失败：…」",
                explain: "这几个文件没导进去，一般是文件格式不对（模块只认支持的格式）或文件已损坏；成功的那些已经导入，不受影响。",
                steps: "确认失败的文件是支持的模块文件；重新下载后再导入一次。"
            ),
            Entry(
                title: "「读取文件夹失败：…」",
                explain: "本地 IPA 文件夹的访问授权失效，或者文件夹被移动、删除了。",
                steps: "在文件夹页点「重新选择文件夹」，重新选一次并授权，就能读了。"
            ),
        ]),
        Group(name: "源与下载", entries: [
            Entry(
                title: "「X 个源刷新失败：…」，弹窗里有「重试失败的源」",
                explain: "这几个源的服务器没连上，或者源地址已经失效。",
                steps: "1. 先检查网络；\n2. 点「重试失败的源」再试一次；\n3. 一直失败的，核对源地址有没有填错，或者删掉重新添加。"
            ),
            Entry(
                title: "「源文件无效。」",
                explain: "源地址返回的内容不是有效的源文件——地址填错了，或者源站本身出问题了。",
                steps: "核对源地址；过段时间再刷新；还不行就换一个源。"
            ),
            Entry(
                title: "「下载失败，服务器返回 XXX」/「下载失败，服务器返回了无效文件」",
                explain: "服务器没把文件给全：返回 404 一般是源里的下载地址失效了；「无效文件」是下回来的内容不对。",
                steps: "1. 检查网络后重新下载；\n2. 还是失败，回源页先刷新源再下；\n3. 也可以换个源装同一个 App。"
            ),
        ]),
        Group(name: "打开 App 与 JIT", entries: [
            Entry(
                title: "「正在搬移数据，请稍后再打开」",
                explain: "这个 App 的容器数据正在搬移中，这时候打开会出问题，所以先拦住。",
                steps: "等搬移完成后再打开，期间不要反复点。"
            ),
            Entry(
                title: "点开 App 后 JIT 工具打不开、弹出错误（StikJIT / StosDebug）",
                explain: "JIT 启用工具没能打开，JIT 没启用上，App 可能开不了或部分功能用不了。",
                steps: "1. 确认 StikJIT / StosDebug 已经装好；\n2. 到设置页「JIT」分组，核对启用工具选得对不对、地址填得对不对；\n3. 再重新打开 App。"
            ),
        ]),
        Group(name: "VPN 与节点", entries: [
            Entry(
                title: "「订阅拉取失败，服务器返回 XXX」/「订阅地址不对」/「订阅里没找到节点链接」/「sub:// 订阅链接解不出来」",
                explain: "订阅没拉成功：地址错了、订阅过期了，或者拉回来的内容里没有节点。",
                steps: "1. 核对订阅地址有没有粘错、少字；\n2. 确认订阅没过期；\n3. 换个网络再点「导入订阅」（拉取失败时 App 会自动直连重试一次）；\n4. 还不行，把订阅链接在浏览器里打开看看能不能打开。"
            ),
            Entry(
                title: "「核心启动失败：…」/「sing-box 启动失败：…」/「节点链接解析失败：…」",
                explain: "VPN 核心没起来：节点链接格式有问题，或者这个节点核心不认。",
                steps: "1. 换一个节点点启动试试；\n2. 新粘的链接检查有没有粘全；\n3. JSON 节点确认内容完整再试。"
            ),
            Entry(
                title: "节点行标「不支持」（橙色）/ 测延迟显示「超时 / 不通」",
                explain: "「不支持」是协议不被转换器认（只认 vless / vmess / trojan / ss / socks / hysteria2 / tuic 等），不是网络问题；「超时 / 不通」才是连不上。",
                steps: "不支持的节点换支持的协议；不通的先点「测延迟」确认，再换节点，或者用「清理不通」清掉。"
            ),
            Entry(
                title: "「节点自动轮换一圈都不通，已停止轮换，手动换节点或检查订阅」",
                explain: "列表里的节点挨个试完都没连上，自动轮换停下来了。",
                steps: "1. 更新一次订阅（订阅可能过期了）；\n2. 手动挑一个测延迟通的节点；\n3. 检查当前网络是否正常。"
            ),
        ]),
        Group(name: "备份与恢复", entries: [
            Entry(
                title: "「备份失败，一个都没备份上：…」",
                explain: "备份一个都没成功，常见原因是存储空间不够，或者备份文件夹的授权失效了。",
                steps: "1. 先看手机剩余空间够不够；\n2. 到设置页「数据管理」里重新选择一次备份文件夹；\n3. 再重新备份。"
            ),
            Entry(
                title: "数据管理页里显示「上次定时备份失败：…」",
                explain: "最近一次定时备份没成功，失败原因写在冒号后面。",
                steps: "按提示处理（多半是空间或文件夹授权问题），处理后手动备份一次，确认能成功。"
            ),
            Entry(
                title: "「备份已锁定」/「备份校验未通过（…），已保留上次备份」",
                explain: "「已锁定」是正有备份在进行中；「校验未通过」是新备份文件有问题，所以没有覆盖它，上次的备份还在、没丢。",
                steps: "已锁定就等当前备份结束再试；校验未通过就重新备份一次；恢复时选上次的备份也能用。"
            ),
            Entry(
                title: "恢复完成后提示「恢复失败的 App（已跳过，继续恢复了后面的）」",
                explain: "这几个 App 没恢复成功，已经跳过，其他 App 照常恢复了；组容器恢复失败的，旧数据保留着没丢。",
                steps: "1. 看失败名单和括号里的原因；\n2. 空间不足先清空间，再单独恢复这几个；\n3. 还失败就换一份备份试。"
            ),
        ]),
        Group(name: "更新", entries: [
            Entry(
                title: "设置页「检查更新」一行显示「检查失败，点一下重试」",
                explain: "更新源没连上，多半是网络问题。",
                steps: "检查网络后，点这一行重新检查。"
            ),
        ]),
    ]

    var body: some View {
        List {
            // 第十六版：最近启动失败记录（动态段，有记录才显示）——
            // 经典模式打开 App 没起来时留下的痕，与下面静态对照
            // 条目无关；只留最近 5 条，可整段清除。
            if !czfFailureRecords.isEmpty {
                Section(header: Text("最近启动失败")) {
                    ForEach(czfFailureRecords) { record in
                        VStack(alignment: .leading, spacing: LCTheme.Spacing.xs) {
                            Text(CZFLaunchFailureLog.displayName(forBundleKey: record.bundleKey))
                                .font(.subheadline.weight(.semibold))
                            Text(record.detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text(czfRecordTimeText(record.time))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, LCTheme.Spacing.xs)
                    }
                    Button(role: .destructive) {
                        CZFLaunchFailureLog.clearAllRecords()
                        czfFailureRecords = []
                    } label: {
                        Text("清除启动失败记录")
                    }
                }
            }
            Section {
                Text("遇到报错，先在这里按报错原文找：每条都写了是什么意思、按什么步骤处理。本页离线可用；这里没有的报错，可以去 App 页打开在线帮助页看常见问题。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(groups) { group in
                Section(header: Text(group.name)) {
                    ForEach(group.entries) { entry in
                        VStack(alignment: .leading, spacing: LCTheme.Spacing.xs) {
                            Text(entry.title)
                                .font(.subheadline.weight(.semibold))
                            Text(entry.explain)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text(entry.steps)
                                .font(.footnote)
                        }
                        .padding(.vertical, LCTheme.Spacing.xs)
                    }
                }
            }
            // 第十五版：页尾追加一段「导出日志」入口（借鉴 TreeNB
            // 排障体验第二项，只加入口行，不改上面任何条目内容）。
            // LCLogExporter 只读汇集已落盘日志拼成文本文件走系统
            // 分享；分享文件在活动真正结束后才删（L27 口径）。
            Section(header: Text("还是解决不了")) {
                Button {
                    czfLogExportURL = LCLogExporter.makeExportFile()
                } label: {
                    HStack {
                        Image(systemName: "square.and.arrow.up")
                        Text("导出日志")
                    }
                }
                Text("把运行日志汇成一个文件发出来，方便定位问题。日志里可能含源地址等信息（密码、token 已自动抹掉），请只发给信任的人。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("错误对照与自助排查")
        .sheet(isPresented: Binding(get: { czfLogExportURL != nil }, set: { if !$0 { czfLogExportURL = nil } })) {
            if let exportURL = czfLogExportURL {
                ActivityViewController(activityItems: [exportURL]) { _, _, _, _ in
                    try? FileManager.default.removeItem(at: exportURL)
                    czfLogExportURL = nil
                }
            }
        }
    }
}
