import Foundation

// CZFSingBoxConfig.swift
//
// 职责：sing-box 分流判定 + TUIC / Hysteria2 配置 JSON 生成
// （TUIC 245 起，Hysteria2 3.8.434 起；sing-box 只跑这两
// 种出站，其余协议一律走 245 原有的 Xray 路径）。
// 只含纯函数与静态方法：不调用任何 Libbox/CGo 函数，不碰 UserDefaults，
// 不读写文件、不联网。配置一律用 JSONSerialization 拼（不许字符串插值），
// 密码/密钥里含引号、反斜杠也不会打断 JSON。
//
// 与 CZFVPNManager 的衔接：
// CZFVPNManager.nodeScheme / isSupportedNodeScheme 是协议清单
// （Xray 转换器清单 + TUIC + Hysteria2）。
// 本文件的 coreKind 是在其之上的第二层分流：tuic / hysteria2 /
// hy2 走 sing-box，其余一律走 Xray（245 原有路径）。调用顺序：
// 先查 coreKind，sing-box 时生成 sing-box 配置并起 sing-box
// 核心；非 sing-box 时走 245 的 Xray 转换与启动，原样不动。
// 本地无 Swift 工具链：括号平衡 ≠ 编译通过，需 CI 验证。

/// 核心分流结果。xray = 走 Xray（含“不走 sing-box”的一切情况）。
public enum CZFCoreKind {
    case xray
    case singBox
}

/// 配置生成错误。所有 case 只带字段名或 scheme 名，绝不带密码、
// 密钥、uuid、私钥等任何凭证值（调用方打印错误也不会泄漏）。
public enum CZFSingBoxConfigError: Error {
    case missingField(String)
    case invalidValue(String)
    case unsupportedScheme(String)
    case notSingBoxNode
    case encodingFailed
}

extension CZFSingBoxConfigError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .missingField(let field): return "缺少 \(field)"
        case .invalidValue(let field): return "\(field) 不合法"
        case .unsupportedScheme(let scheme): return "不支持的协议：\(scheme)"
        case .notSingBoxNode: return "该节点不走 sing-box，不由本文件生成配置"
        case .encodingFailed: return "配置 JSON 编码失败"
        }
    }
}

// MARK: - 分流判定

public enum CZFSingBoxRouting {

    /// 节点出站的统一 tag。
    public static let nodeTag = "node-out"

    // MARK: scheme 与 query 解析（与 CZFVPNManager.nodeScheme 同语义）

    /// scheme（小写；原始 JSON 出站记为 json；无 :// 的纯文本记为空串）。
    static func scheme(of link: String) -> String {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") { return "json" }
        guard let range = trimmed.range(of: "://") else { return "" }
        return String(trimmed[..<range.lowerBound]).lowercased()
    }

    /// query 参数表（同一参数多次出现时保留全部值）。
    /// URLComponents 已经做过一次 percent-decode，这里绝不再
    /// removingPercentEncoding：密码里若含 %XX 字样，二次解码会
    /// 把它改写成别的字符，等于改了密码（TUICLink 的教训，照抄）。
    static func queryMap(of link: String) -> [String: [String]] {
        guard let comps = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return [:]
        }
        var map: [String: [String]] = [:]
        for item in comps.queryItems ?? [] {
            guard let value = item.value else { continue }
            map[item.name, default: []].append(value)
        }
        return map
    }

    /// 按顺序取第一个非空 query 值。
    static func firstQuery(_ map: [String: [String]], _ names: String...) -> String? {
        for name in names {
            if let value = map[name]?.first, !value.isEmpty { return value }
        }
        return nil
    }

    /// 布尔型 query 参数：1 / true / yes（不区分大小写）即真。
    /// 同 splitList 的原因，不能把 [String] 转发给 variadic，
    /// 这里自己循环取首个非空值。
    static func boolQuery(_ map: [String: [String]], _ names: String...) -> Bool {
        var raw: String?
        for name in names {
            if let value = map[name]?.first, !value.isEmpty { raw = value; break }
        }
        guard let raw = raw else { return false }
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return v == "1" || v == "true" || v == "yes"
    }

    /// 是否含“跳过证书验证”参数（allow_insecure / insecure /
    /// skip-cert-verify 任一为 1/true/yes）。无 :// 的纯文本与
    /// JSON 出站返回 false。
    public static func isInsecureNode(_ link: String) -> Bool {
        let scheme = scheme(of: link)
        if scheme.isEmpty || scheme == "json" { return false }
        let map = queryMap(of: link)
        return boolQuery(map, "allow_insecure", "insecure", "skip-cert-verify")
    }

    // MARK: 对外接口

    /// 分流主入口：tuic / hysteria2 / hy2 走 sing-box，其余一律
    /// 走 Xray。hysteria2 本来也在 Xray 转换器清单里，但实测
    /// 转换器转不动（用户 2026-11-12 报全部 hysteria2 节点
    /// “不支持”）；sing-box v1.14.4 内置 hysteria2 出站，改走
    /// sing-box 才能连上。Xray 转换器认不认由转换器自己决定，
    /// 这里不替它背书，也不替它拒收。
    public static func coreKind(for link: String) -> CZFCoreKind {
        switch scheme(of: link) {
        case "tuic", "hysteria2", "hy2": return .singBox
        default: return .xray
        }
    }

    /// 行内“不验证书”标记判定：tuic / hysteria2 且跳过证书验证
    /// 时标。hysteria2 带 pinSHA256 时也标（sing-box 无法钉扎，
    /// 见 hysteria2Outbound，只能跳过验证，同样是不验证书）。
    /// 调用方是 CZFVPNManager.nodeDisplay（行内 scheme 显示处）。
    public static func showsInsecureMark(for link: String) -> Bool {
        let s = scheme(of: link)
        guard s == "tuic" || s == "hysteria2" || s == "hy2" else { return false }
        if isInsecureNode(link) { return true }
        if s != "tuic" {
            let map = queryMap(of: link)
            if firstQuery(map, "pinSHA256", "pinsha256") != nil { return true }
        }
        return false
    }
}

// MARK: - 用户分流规则（功能③）

/// 用户自定义分流规则一条：域名 + 匹配方式 + 动作。存储与编辑在
/// 宿主侧（CZFVPNManager 落 UserDefaults、设置页编辑），本文件
/// 负责清洗、拼进 sing-box 配置与翻译成 Xray 路由规则——保持
/// 本文件纯函数口径：不读 UserDefaults、不碰文件、不联网。
public struct CZFUserRouteRule: Equatable {
    public enum Match: String {
        case exact   // 只匹配这个域名本身 → sing-box domain
        case suffix  // 匹配这个域名及其子域名 → sing-box domain_suffix
    }
    public enum Action: String {
        case proxy   // 走节点（出站 node-out）
        case direct  // 直连（出站 direct，生成配置时按需补）
        case block   // 拦截（路由规则 action=reject，见 singBoxRouteRules 说明）
    }
    public var domain: String
    public var match: Match
    public var action: Action
    public init(domain: String, match: Match, action: Action) {
        self.domain = domain
        self.match = match
        self.action = action
    }
}

public enum CZFRouteRuleSupport {

    /// 域名清洗：把用户随手粘的写法削回纯域名再逐段校验，不合法
    /// 返回 nil。削法：去首尾空白、转小写、带 :// 时只取其后部分、
    /// 砍掉第一个 / 后的路径、砍掉 : 后的端口、剥 *. 前缀与首尾点。
    /// 校验：总长 ≤253；每段 1...63 字符、只许 ASCII 字母/数字/
    /// 连字符（punycode 的 xn-- 天然在集内）、不以连字符开头结尾；
    /// 全段皆数字的 IPv4 写法拒绝——本阶段只做域名规则，IP 拼进
    /// sing-box 的 domain 字段永远命不中，只会误导用户。
    public static func sanitizedDomain(_ raw: String) -> String? {
        var d = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = d.range(of: "://") { d = String(d[r.upperBound...]) }
        if let i = d.firstIndex(of: "/") { d = String(d[..<i]) }
        if let i = d.firstIndex(of: ":") { d = String(d[..<i]) }
        if d.hasPrefix("*.") { d = String(d.dropFirst(2)) }
        while d.hasPrefix(".") { d.removeFirst() }
        while d.hasSuffix(".") { d.removeLast() }
        guard !d.isEmpty, d.count <= 253 else { return nil }
        let labels = d.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return nil }
        var allNumeric = true
        for label in labels {
            guard (1...63).contains(label.count),
                  !label.hasPrefix("-"), !label.hasSuffix("-"),
                  label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            else { return nil }
            if !label.allSatisfy({ $0.isNumber }) { allNumeric = false }
        }
        if allNumeric { return nil }
        return d
    }

    /// 把用户分流规则翻成 Xray 路由规则（功能③第二阶段，Xray
    /// 一核接入）。数组顺序与 sing-box 侧完全一致：与存储同序，
    /// Xray 从上往下先命中先算，调用方把这批规则排在原有的
    /// inboundTag → node 兜底规则之前。逐条再清洗一次（与
    /// singBoxRouteRules 同款防御纵深：脏条目在这里丢弃，绝不
    /// 进配置）；清洗后一条不剩时返回空数组，调用方据此生成
    /// 与现状逐字相同的配置。域名语法按 Xray 官方语义：exact
    /// → "full:域名"（只匹配该域名本身）；suffix → "domain:域名"
    /// （匹配该域名及其全部子域名）；无前缀的裸域名是子串匹配，
    /// 绝不用。动作映射到 CZFVPNManager 的 Xray 配置里恒存在的
    /// 三个出站 tag：proxy → "node"（转换出的节点出站，启动时
    /// 钉死此 tag）、direct → "direct"（freedom）、block →
    /// "block"（blackhole）——三个出站是硬编码恒在的，不需要
    /// 按需补。规则不带 inboundTag：Xray 配置里只有 socks-in /
    /// http-in 两个入站，域名规则对全部入站流量生效，与
    /// sing-box 侧（规则挂在 route 层、不分入站）同口径。
    public static func xrayRoutingRules(from userRules: [CZFUserRouteRule]) -> [[String: Any]] {
        var rules: [[String: Any]] = []
        for rule in userRules {
            guard let domain = sanitizedDomain(rule.domain) else { continue }
            let pattern: String
            switch rule.match {
            case .exact: pattern = "full:\(domain)"
            case .suffix: pattern = "domain:\(domain)"
            }
            let tag: String
            switch rule.action {
            case .proxy: tag = "node"
            case .direct: tag = "direct"
            case .block: tag = "block"
            }
            rules.append(["type": "field", "domain": [pattern], "outboundTag": tag])
        }
        return rules
    }
}

// MARK: - 分流规则导入（功能③第四阶段）

/// Shadowrocket / Surge 风格规则文本的导入解析（纯函数，不读
/// 存储、不碰文件）。本模型只有域名规则（精确 / 含子域名）与
/// 三种动作，翻不动的行如实分两类计数并留样本，绝不硬塞：
/// 「不支持」= 认得出的规则类型但本模型没有对应能力
/// （DOMAIN-KEYWORD、IP-CIDR、GEOIP、FINAL 等）；「无法识别」
/// = 格式不成行或域名不合法的坏行。
public enum CZFRouteRuleImportSupport {

    public struct Report {
        /// 非空、非注释、非分节头（[Rule] 这类）的行数。
        public var totalRuleLines = 0
        /// 解析成功的规则（未去重、与文本同序）。
        public var rules: [CZFUserRouteRule] = []
        public var unsupportedCount = 0
        public var unsupportedSamples: [String] = []
        public var unrecognizedCount = 0
        public var unrecognizedSamples: [String] = []

        public init() {}

        public var proxyCount: Int { rules.filter { $0.action == .proxy }.count }
        public var directCount: Int { rules.filter { $0.action == .direct }.count }
        public var blockCount: Int { rules.filter { $0.action == .block }.count }

        mutating func noteUnsupported(_ line: String) {
            unsupportedCount += 1
            if unsupportedSamples.count < 5 { unsupportedSamples.append(line) }
        }

        mutating func noteUnrecognized(_ line: String) {
            unrecognizedCount += 1
            if unrecognizedSamples.count < 5 { unrecognizedSamples.append(line) }
        }
    }

    /// 策略名 → 动作：DIRECT 直连、REJECT 开头（REJECT /
    /// REJECT-DROP 等）拦截、其余一律走节点——PROXY 本身、节点
    /// 名、策略组名在本模型里都只能落到走节点，不自创动作；
    /// 缺第三段（规则清单文件常见，只写类型与域名）默认走节点。
    static func actionFromPolicy(_ raw: String?) -> CZFUserRouteRule.Action {
        guard let raw = raw else { return .proxy }
        let p = raw.trimmingCharacters(in: .whitespaces).uppercased()
        if p.isEmpty { return .proxy }
        if p == "DIRECT" { return .direct }
        if p.hasPrefix("REJECT") { return .block }
        return .proxy
    }

    /// 行首类型词是否长得像个规则类型（大写字母 / 数字 / 连字符
    /// 且含字母）：像、但不是 DOMAIN 系的，归「不支持」；连类型
    /// 词都不成形的行归「无法识别」。
    static func isRuleTypeToken(_ token: String) -> Bool {
        guard !token.isEmpty else { return false }
        var hasLetter = false
        for ch in token {
            if ch.isLetter { hasLetter = true }
            guard ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-") else { return false }
        }
        return hasLetter
    }

    public static func parse(_ text: String) -> Report {
        var report = Report()
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("#") || line.hasPrefix("//") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") { continue }
            report.totalRuleLines += 1
            let parts = line.components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let type = (parts.first ?? "").uppercased()
            switch type {
            case "DOMAIN", "DOMAIN-SUFFIX":
                guard parts.count >= 2,
                      let domain = CZFRouteRuleSupport.sanitizedDomain(parts[1]) else {
                    report.noteUnrecognized(line)
                    continue
                }
                let action = actionFromPolicy(parts.count >= 3 ? parts[2] : nil)
                let match: CZFUserRouteRule.Match = type == "DOMAIN" ? .exact : .suffix
                report.rules.append(CZFUserRouteRule(domain: domain, match: match, action: action))
            default:
                if parts.count >= 2 && isRuleTypeToken(type) {
                    report.noteUnsupported(line)
                } else {
                    report.noteUnrecognized(line)
                }
            }
        }
        return report
    }

    /// 导入落库口径：只追加、绝不覆盖。与已有规则重复（域名 +
    /// 匹配方式 + 动作全同）的跳过，导入文本内部自己重复的同
    /// 样只留第一条；返回实际新增与重复跳过条数。
    public static func newRules(from parsed: [CZFUserRouteRule],
                                existing: [CZFUserRouteRule]) -> (added: [CZFUserRouteRule], duplicateCount: Int) {
        func key(_ r: CZFUserRouteRule) -> String {
            r.domain + "|" + r.match.rawValue + "|" + r.action.rawValue
        }
        var seen = Set(existing.map(key))
        var added: [CZFUserRouteRule] = []
        var duplicateCount = 0
        for rule in parsed {
            let k = key(rule)
            if seen.contains(k) {
                duplicateCount += 1
            } else {
                seen.insert(k)
                added.append(rule)
            }
        }
        return (added, duplicateCount)
    }
}

// MARK: - 配置生成

public enum CZFSingBoxConfig {

    // MARK: 通用解析工具（全部只抛“缺什么/哪项不合法”，绝不带凭证值）

    /// URLComponents（trim 后解析；解析失败返回 nil，调用方按缺字段抛错）。
    static func components(of link: String) -> URLComponents? {
        return URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// host 非空校验（空 host 一律 throw，不区分协议）。
    static func requireHost(_ comps: URLComponents?) throws -> String {
        guard let host = comps?.host, !host.isEmpty else {
            throw CZFSingBoxConfigError.missingField("server")
        }
        return host
    }

    /// 端口校验：缺端口 throw，超出 1...65535 throw。
    static func requirePort(_ comps: URLComponents?) throws -> Int {
        guard let port = comps?.port else {
            throw CZFSingBoxConfigError.missingField("server_port")
        }
        guard (1...65535).contains(port) else {
            throw CZFSingBoxConfigError.invalidValue("server_port")
        }
        return port
    }

    /// alpn：逗号分隔或重复 query 项都认（照抄 TUICLink 的 alpn 处理）。
    static func alpnList(_ map: [String: [String]]) -> [String] {
        return (map["alpn"] ?? [])
            .flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            .filter { !$0.isEmpty }
    }

    /// 出站 tls 块（官方 shared/tls 出站字段：enabled / server_name /
    /// insecure / alpn）。server_name 与 alpn 为空时省略，不写空值。
    /// 注意：uTLS 指纹（fp / fingerprint 参数）本期一律丢弃不传——
    /// 因为不构建 with_utls 的 sing-box，传了 utls 块也跑不起来；
    /// 这是有意取舍，不是漏传（见交付汇报）。
    static func tlsBlock(serverName: String?, alpn: [String], insecure: Bool, enabled: Bool = true) -> [String: Any] {
        var tls: [String: Any] = ["enabled": enabled, "insecure": insecure]
        if let name = serverName, !name.isEmpty { tls["server_name"] = name }
        if !alpn.isEmpty { tls["alpn"] = alpn }
        return tls
    }

    /// sni/server_name + allowInsecure/insecure/skip-cert-verify 的统一取法。
    static func tlsParams(_ map: [String: [String]]) -> (serverName: String?, alpn: [String], insecure: Bool) {
        let serverName = CZFSingBoxRouting.firstQuery(map, "sni", "server_name")
        let insecure = CZFSingBoxRouting.boolQuery(map, "allow_insecure", "insecure", "skip-cert-verify")
        return (serverName, alpnList(map), insecure)
    }

    // MARK: TUIC 出站（字段名后都注了文档依据）

    /// tuic：照抄 TUICLink 语义（官方 outbound/tuic：server /
    /// server_port 必填，uuid 必填，password，congestion_control
    /// ∈ cubic/new_reno/bbr，udp_relay_mode ∈ native/quic，tls 必填）。
    /// tag 默认 node-out；多出站测速时调用方传 node-out-<i>。
    static func tuicOutbound(link: String, tag: String = CZFSingBoxRouting.nodeTag) throws -> [String: Any] {
        guard let comps = components(of: link), comps.scheme?.lowercased() == "tuic" else {
            throw CZFSingBoxConfigError.unsupportedScheme("tuic")
        }
        // user/password 是 URLComponents 一次解码后的值，不二次解码。
        guard let uuid = comps.user, !uuid.isEmpty else {
            throw CZFSingBoxConfigError.missingField("uuid")
        }
        guard UUID(uuidString: uuid) != nil else {
            throw CZFSingBoxConfigError.invalidValue("uuid")
        }
        // L14-5：原来只判 password 为 nil 不判空串，tuic://uuid:@host:port
        // 会生成带空密码的配置，核心起不来才报错；与同文件 hysteria2Outbound
        //（空密码抛 missingField）不一致，TUIC 协议要求密码，空密码恒非法。
        // 3.8.495（L14）
        guard let password = comps.password, !password.isEmpty else {
            throw CZFSingBoxConfigError.missingField("password")
        }
        let server = try requireHost(comps)
        let port = try requirePort(comps)
        let map = CZFSingBoxRouting.queryMap(of: link)
        let tlsP = tlsParams(map)
        var out: [String: Any] = [
            "type": "tuic",
            "tag": tag,
            "server": server,
            "server_port": port,
            "uuid": uuid,
            "password": password,
        ]
        if let cc = CZFSingBoxRouting.firstQuery(map, "congestion_control"), !cc.isEmpty {
            // 3.8.582（VPN-2）：congestion_control 只认 cubic/new_reno/bbr——原来原样直通，非法值进配置后 LibboxCheckConfig 失败、节点起不来；先 trim+lowercased 再校验，非法直接抛 invalidValue，让节点在测速/启动前就显示“不支持”，不写该键的仍是空串（firstQuery 空值返回 nil）。
            let kind = cc.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["cubic", "new_reno", "bbr"].contains(kind) else {
                throw CZFSingBoxConfigError.invalidValue("congestion_control")
            }
            out["congestion_control"] = kind
        }
        if let mode = CZFSingBoxRouting.firstQuery(map, "udp_relay_mode"), !mode.isEmpty {
            // 3.8.582（VPN-2）：udp_relay_mode 只认 native/quic，同款——非法值原样直通会让 CheckConfig 失败、节点起不来；非法直接抛 invalidValue。
            let relayMode = mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard relayMode == "native" || relayMode == "quic" else {
                throw CZFSingBoxConfigError.invalidValue("udp_relay_mode")
            }
            out["udp_relay_mode"] = relayMode
        }
        out["tls"] = tlsBlock(serverName: tlsP.serverName, alpn: tlsP.alpn, insecure: tlsP.insecure)
        return out
    }

    // MARK: Hysteria2 出站（字段名后都注了文档依据）

    /// hysteria2：sing-box outbound/hysteria2（v1.14.4 内置）：
    /// server / server_port / password 必填，tls 必填（Hysteria2
    /// 强制 TLS，enabled 恒 true）；server_ports 端口跳跃（1.11+
    /// 才认，本工程 1.14.4）；obfs 只认 salamander / gecko
    /// （sing-box 1.14 起 gecko 同款 type+password；其它值直接
    /// 抛 invalidValue("obfs")，不静默丢弃——O-6：以前非
    /// salamander 的值既不进配置也不报错，节点假装能连）。
    /// 链接格式 hysteria2://PASSWORD@host:port?sni=&insecure=&
    /// pinSHA256=&mport=61000-62000#名，hy2 是同协议别名。
    /// password 在 userinfo：user 即密码，含冒号时整串
    /// user:password 都是密码（照抄 tuic 的“不二次解码”）。
    /// pinSHA256：sing-box 出站 TLS 没有证书钉扎字段（转换器
    /// 圈子公认：钉扎无等价字段，丢了等于降级）；链接带钉扎说
    /// 明服务端证书不是公开可验的，留 insecure=false 会握手
    /// 失败，只能跳过验证才能连上——宁可连上也不让节点继续
    /// 显示“不支持”。mport=61000-62000 → server_ports=
    /// ["61000-62000"]（分隔符就是 hyphen；sing-box v1.14.4
    /// 的 server_ports 只认端口或 hyphen 区间，见
    /// option/hysteria2.go；格式不对就跳过，只用主端口）。
    /// tag 默认 node-out；多出站测速时调用方传 node-out-<i>。
    static func hysteria2Outbound(link: String, tag: String = CZFSingBoxRouting.nodeTag) throws -> [String: Any] {
        guard let comps = components(of: link), ["hysteria2", "hy2"].contains(comps.scheme?.lowercased() ?? "") else {
            throw CZFSingBoxConfigError.unsupportedScheme("hysteria2")
        }
        var passwordParts: [String] = []
        if let user = comps.user, !user.isEmpty { passwordParts.append(user) }
        if let pwd = comps.password, !pwd.isEmpty { passwordParts.append(pwd) }
        let password = passwordParts.joined(separator: ":")
        guard !password.isEmpty else {
            throw CZFSingBoxConfigError.missingField("password")
        }
        let server = try requireHost(comps)
        let port = try requirePort(comps)
        let map = CZFSingBoxRouting.queryMap(of: link)
        let tlsP = tlsParams(map)
        let hasPin = CZFSingBoxRouting.firstQuery(map, "pinSHA256", "pinsha256") != nil
        let insecure = tlsP.insecure || hasPin
        var out: [String: Any] = [
            "type": "hysteria2",
            "tag": tag,
            "server": server,
            "server_port": port,
            "password": password,
        ]
        if let mport = CZFSingBoxRouting.firstQuery(map, "mport"), !mport.isEmpty {
            let parts = mport.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, let lo = Int(parts[0]), let hi = Int(parts[1]),
               (1...65535).contains(lo), (1...65535).contains(hi), lo <= hi {
                // 3.8.573（L343-1）：server_ports 的区间分隔符是 hyphen 不是 colon——原来写 "\(lo):\(hi)"，sing-box v1.14.4 的 server_ports 只认端口或 hyphen 区间（option/hysteria2.go，例 "20000-20100"），冒号版过不了 LibboxCheckConfig，带 mport 的 hysteria2 节点起不来、测速也全记超时；主端口本身没错，错的只是这一处分隔符。
                out["server_ports"] = ["\(lo)-\(hi)"]
            }
        }
        if let obfs = CZFSingBoxRouting.firstQuery(map, "obfs") {
            // O-6：obfs 只认 salamander / gecko（gecko 与
            // salamander 同款 type+password）；其它值直接抛错，
            // 让节点在测速/启动前就显示“不支持”，而不是生成
            // 一个没 obfs 块的配置假装能连。
            // 3.8.582（VPN-2）：salamander / gecko 没给 obfs-password 时不再静默跳过——服务端要求 obfs 时，没 obfs 块的配置握手失败、核心“起来了但没流量”；有 obfs 值、无密码直接抛 invalidValue("obfs-password")。obfs 键本身不存在时上面 if let 就不进，不抛。
            let kind = obfs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard kind == "salamander" || kind == "gecko" else {
                throw CZFSingBoxConfigError.invalidValue("obfs")
            }
            guard let obfsPwd = CZFSingBoxRouting.firstQuery(map, "obfs-password", "obfs_password"), !obfsPwd.isEmpty else {
                throw CZFSingBoxConfigError.invalidValue("obfs-password")
            }
            out["obfs"] = ["type": kind, "password": obfsPwd] as [String: Any]
        }
        if let up = CZFSingBoxRouting.firstQuery(map, "up_mbps", "up"), let upInt = Int(up) {
            out["up_mbps"] = upInt
        }
        if let down = CZFSingBoxRouting.firstQuery(map, "down_mbps", "down"), let downInt = Int(down) {
            out["down_mbps"] = downInt
        }
        out["tls"] = tlsBlock(serverName: tlsP.serverName, alpn: tlsP.alpn, insecure: insecure)
        return out
    }

    /// 按 scheme 分发到对应的出站生成器（tuic / hysteria2 / hy2）。
    /// 其余 scheme 一律 throw notSingBoxNode（调用方先按 coreKind
    /// 分流，只把 sing-box 链接传进来）。
    /// 3.8.603（O-11）：公开，测速轮内缓存出站字典用——校验步
    /// 解析一次，探针拼配置时复用，不再每轮重解析。
    public static func outbound(for link: String, tag: String = CZFSingBoxRouting.nodeTag) throws -> [String: Any] {
        switch CZFSingBoxRouting.scheme(of: link) {
        case "tuic": return try tuicOutbound(link: link, tag: tag)
        case "hysteria2", "hy2": return try hysteria2Outbound(link: link, tag: tag)
        default: throw CZFSingBoxConfigError.notSingBoxNode
        }
    }

    // MARK: 对外接口

    /// sing-box 日志落盘路径（O-7）：Documents/singbox/sing-box.log
    /// 的绝对路径。只算路径字符串，不读写文件。必须用绝对路径：
    /// 相对路径由进程 cwd 解析，iOS 上 cwd 不保证是沙盒根，
    /// 写 "Documents/..." 相对路径可能落到 /Documents 去、甚至
    /// 让核心启动失败；绝对路径一定落在 Documents/singbox 下。
    /// 目录由 CZFSingBoxCore.setupIfNeeded 在 start 前建好。
    public static var singBoxLogPath: String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("singbox/sing-box.log").path
    }

    /// 把用户分流规则拼成 sing-box 路由规则（数组顺序即优先级，
    /// sing-box 从上往下先命中先算，与设置页列表同序）。逐条再
    /// 清洗一次（防御纵深：存储侧漏进来的脏条目在这里丢弃，绝不
    /// 进配置）；清洗后一条不剩时 rules 为空，调用方据此生成与
    /// 现状逐字相同的配置。needsDirect = 有直连规则，调用方要补
    /// 一个 direct 出站。三态映射的实证：本仓 sing-box 侧原本只有
    /// 节点出站 node-out，没有 direct/block 出站（Xray 侧的
    /// direct=freedom / block=blackhole 是 Xray 协议名，sing-box
    /// 不认）；direct 出站是 sing-box 原生 type，tag 沿用 Xray 侧
    /// 同名 "direct"；拦截用路由规则 action=reject——捆绑的
    /// sing-box v1.14.4 已移除 block 出站，reject 是唯一写法
    /// （1.11 起支持）。代理规则也要显式拼：final 虽然就是
    /// node-out，但规则是先命中先算，代理规则排在更宽的拦截/
    /// 直连规则上面时是给特定域名留的例外口子，不能省。
    static func singBoxRouteRules(from userRules: [CZFUserRouteRule]) -> (rules: [[String: Any]], needsDirect: Bool) {
        var rules: [[String: Any]] = []
        var needsDirect = false
        for rule in userRules {
            guard let domain = CZFRouteRuleSupport.sanitizedDomain(rule.domain) else { continue }
            var dict: [String: Any] = [:]
            switch rule.match {
            case .exact: dict["domain"] = [domain]
            case .suffix: dict["domain_suffix"] = [domain]
            }
            switch rule.action {
            case .proxy: dict["outbound"] = CZFSingBoxRouting.nodeTag
            case .direct:
                dict["outbound"] = "direct"
                needsDirect = true
            case .block: dict["action"] = "reject"
            }
            rules.append(dict)
        }
        return (rules, needsDirect)
    }

    /// 生成完整 sing-box 配置 JSON（JSONSerialization，sortedKeys）。
    /// 固定骨架：log.level=warning + log.output 落盘到
    /// Documents/singbox/sing-box.log（O-7；原来是 warning 且
    /// 不写文件，节点断流时无据可查；2026-11-24 发热 H-5：
    /// level 由 info 降回 warning，降持续写盘量——sing-box
    /// 的连接日志也受 level 控，warning 下不再逐连接记，
    /// 只留警告与错误；Xray 侧 access.log 不受 loglevel
    /// 影响（3.8.635 发热 H1：配表直接删 access 键，
    /// Xray 即不写 access 日志）；
    /// dns.servers=[{tag:local,type:local}] + final=local；
    /// inbounds：mixed（listen 127.0.0.1，listen_port=socksPort），
    /// httpPort 非 nil 时再加一个 http 入站（listen_port=httpPort）；
    /// route.final=node-out；outbounds=[tuic / hysteria2 出站]。
    /// 非 sing-box 节点一律 throw notSingBoxNode（调用方先按
    /// coreKind 分流，只在 sing-box 时调用）。
    /// 主用例：socksPort=10827、httpPort=10828；测速临时实例：
    /// socksPort=10927、httpPort=nil（不建 http 入站）。
    /// userRules（功能③第一阶段）：用户分流规则，默认空——测速等
    /// 老调用方不传，生成的配置与从前逐字相同；主核心启动传清洗
    /// 后的规则，拼进 route.rules，有直连规则时再补 direct 出站。
    /// 规则为空（或全被清洗掉）时 route/outbounds 与从前逐字相同。
    public static func configJSON(for link: String, socksPort: Int, httpPort: Int?, userRules: [CZFUserRouteRule] = []) throws -> String {
        guard (1...65535).contains(socksPort) else {
            throw CZFSingBoxConfigError.invalidValue("socksPort")
        }
        if let httpPort = httpPort {
            guard (1...65535).contains(httpPort) else {
                throw CZFSingBoxConfigError.invalidValue("httpPort")
            }
        }
        let outbound = try outbound(for: link)

        var inbounds: [[String: Any]] = [[
            "type": "mixed",
            "tag": "mixed-in",
            "listen": "127.0.0.1",
            "listen_port": socksPort,
        ]]
        if let httpPort = httpPort {
            inbounds.append([
                "type": "http",
                "tag": "http-in",
                "listen": "127.0.0.1",
                "listen_port": httpPort,
            ])
        }

        let built = singBoxRouteRules(from: userRules)
        var route: [String: Any] = ["final": CZFSingBoxRouting.nodeTag]
        if !built.rules.isEmpty { route["rules"] = built.rules }

        var root: [String: Any] = [
            "log": ["level": "warning", "output": singBoxLogPath],
            "dns": [
                "servers": [["tag": "local", "type": "local"]],
                "final": "local",
            ],
            "inbounds": inbounds,
            "route": route,
        ]
        // 注意：不能把 Optional 直接塞进 JSON（JSONSerialization
        // 不认 Optional，必抛错），这里先解包再放进数组。
        var outbounds: [[String: Any]] = [outbound]
        if built.needsDirect {
            outbounds.append(["type": "direct", "tag": "direct"])
        }
        root["outbounds"] = outbounds

        let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        guard let json = String(data: data, encoding: .utf8) else {
            throw CZFSingBoxConfigError.encodingFailed
        }
        return json
    }

    /// 生成多 sing-box 出站的 sing-box 配置 JSON（测速用，3.8.306）：
    /// 一个临时实例带 N 个出站（tag node-out-<i>）+ N 个
    /// mixed 入站（端口 basePort...basePort+N-1），路由规则把每个
    /// 入站钉到对应的出站，N 个探针并行跑，总耗时 ≈ 最慢的一个
    /// （原来是每节点起一个实例串行测，N 个节点要 N 倍时间）。
    /// 与单节点版同款骨架（log/dns），只是出站/入站/路由按节点数
    /// 展开。links 为空或 basePort + 数量越界时 throw。
    /// 非 sing-box 链接一律 throw notSingBoxNode（调用方先按 coreKind
    /// 分流，只把 sing-box 链接传进来）。
    public static func configJSON(for links: [String], basePort: Int) throws -> String {
        guard !links.isEmpty else {
            throw CZFSingBoxConfigError.missingField("links")
        }
        guard (1...65535).contains(basePort), basePort + links.count - 1 <= 65535 else {
            throw CZFSingBoxConfigError.invalidValue("basePort")
        }
        var outbounds: [[String: Any]] = []
        for (i, link) in links.enumerated() {
            outbounds.append(try outbound(for: link, tag: "node-out-\(i)"))
        }
        return try configJSON(forOutbounds: outbounds, basePort: basePort)
    }

    /// 生成多出站配置 JSON（测速用）：出站字典由调用方事先备好
    /// （tag 已按 node-out-<i> 写好），只负责入站/路由/骨架拼装。
    /// 与 configJSON(for:links:) 同款骨架——links 版先逐链接调
    /// outbound(for:tag:) 再调本函数，输出逐字节相同；路由规则
    /// 的出站取各出站字典自身的 tag（无 tag 时回落 node-out-<i>）。
    /// 3.8.603（O-11）：测速轮内复用已解析的出站，不再每轮重解析。
    public static func configJSON(forOutbounds outbounds: [[String: Any]], basePort: Int) throws -> String {
        guard !outbounds.isEmpty else {
            throw CZFSingBoxConfigError.missingField("links")
        }
        guard (1...65535).contains(basePort), basePort + outbounds.count - 1 <= 65535 else {
            throw CZFSingBoxConfigError.invalidValue("basePort")
        }
        var inbounds: [[String: Any]] = []
        var rules: [[String: Any]] = []
        for i in outbounds.indices {
            let inboundTag = "mixed-in-\(i)"
            let outboundTag = outbounds[i]["tag"] as? String ?? "node-out-\(i)"
            inbounds.append([
                "type": "mixed",
                "tag": inboundTag,
                "listen": "127.0.0.1",
                "listen_port": basePort + i,
            ])
            rules.append([
                "inbound": [inboundTag],
                "outbound": outboundTag,
            ])
        }
        var root: [String: Any] = [
            "log": ["level": "warning", "output": singBoxLogPath],
            "dns": [
                "servers": [["tag": "local", "type": "local"]],
                "final": "local",
            ],
            "inbounds": inbounds,
            "route": [
                "rules": rules,
                "final": "node-out-0",
            ],
        ]
        root["outbounds"] = outbounds
        let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        guard let json = String(data: data, encoding: .utf8) else {
            throw CZFSingBoxConfigError.encodingFailed
        }
        return json
    }
}
