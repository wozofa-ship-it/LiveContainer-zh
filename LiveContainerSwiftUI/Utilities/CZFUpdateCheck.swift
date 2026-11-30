import Foundation

/// fork update 更新信息：只认 fork 自己的 update release，
/// 不认源里的 apps_nightly.json（它下载地址指向上游 nightly，
/// 装了会丢掉 fork 的功能和 🅥 改动），也不认 source.json 里
/// 上游 3.8.0 那条。查 GitHub 公开 API，不用任何 token，
/// 绝不能把 PAT 写进包里。
struct CZFUpdateInfo {
    /// 短提交号，如 25c5124
    let commit: String
    let publishedAt: Date?
    let downloadURL: URL
    /// 更新说明：release 正文 `**Message:**` 行的第一行内容
    /// （第八十三版加），取不到为 nil；设置页查到新版时小字显示。
    let message: String?
}

enum CZFUpdateCheck {
    private static let apiURL = URL(string: "https://api.github.com/repos/wozofa-ship-it/LiveContainer-zh/releases/tags/update")!
    private static let fallbackIPAURL = URL(string: "https://github.com/wozofa-ship-it/LiveContainer-zh/releases/download/update/LiveContainer.ipa")!

    /// 本机短提交号：包里 LCVersionInfo 是 "Release (main/25c5124)"
    /// 这种格式，构建时的 Run Script 写进去的；解析不到就返回 nil。
    static func currentCommit() -> String? {
        guard let info = Bundle.main.infoDictionary?["LCVersionInfo"] as? String,
              let slash = info.lastIndex(of: "/") else { return nil }
        let tail = info[info.index(after: slash)...]
        let commit = tail.prefix(while: { $0.isLetter || $0.isNumber })
        return commit.isEmpty ? nil : String(commit)
    }

    /// 本机构建日期（UTC）：3.8.637（B3）起 Run Script 把构建日期
    /// 写进 LCVersionInfo 末尾，格式 "Release (main/25c5124)
    /// 2026-11-26T01:40:00Z"。老包没有这一段，解析不到返回 nil，
    /// 调用方回落到只比提交号的旧行为。SHA 本身无序、无法判断新旧，
    /// 只有这个日期能判本地是不是比 update 发布源新。
    static func currentBuildDate() -> Date? {
        guard let info = Bundle.main.infoDictionary?["LCVersionInfo"] as? String,
              let last = info.split(separator: " ").last else { return nil }
        return ISO8601DateFormatter().date(from: String(last))
    }

    /// 查一次 fork update：正文第一行就是 "**Commit:** [完整 SHA](...)"，
    /// 资产里找独立版 LiveContainer.ipa（不是 +SideStore 那个二合一版）。
    static func check(completion: @escaping (Result<CZFUpdateInfo, Error>) -> Void) {
        var request = URLRequest(url: apiURL)
        // 3.8.645（B1）：更新检查请求无超时，弱网下“检查中…”可卡
        // URLSession 默认 60 秒；15 秒超时走现有失败分支
        //（“检查失败，点一下重试”），期间设置行不再一直转。
        request.timeoutInterval = 15
        request.setValue("LiveContainer", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, _, error in
            if let error {
                completion(.failure(error))
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let body = json["body"] as? String,
                  let fullSHA = updateCommitSHA(from: body) else {
                completion(.failure(NSError(domain: "CZFUpdateCheck", code: -1,
                                            userInfo: [NSLocalizedDescriptionKey: "update 信息里没有提交号"])))
                return
            }
            var publishedAt: Date?
            if let publishedString = json["published_at"] as? String {
                publishedAt = ISO8601DateFormatter().date(from: publishedString)
            }
            var downloadURL = fallbackIPAURL
            if let assets = json["assets"] as? [[String: Any]],
               let asset = assets.first(where: { ($0["name"] as? String) == "LiveContainer.ipa" }),
               let urlString = asset["browser_download_url"] as? String,
               let url = URL(string: urlString) {
                downloadURL = url
            }
            completion(.success(CZFUpdateInfo(commit: String(fullSHA.prefix(7)),
                                               publishedAt: publishedAt,
                                               downloadURL: downloadURL,
                                               message: updateMessage(from: body))))
        }.resume()
    }

    private static func updateCommitSHA(from body: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "Commit:\\*\\* \\[([0-9a-f]{40})\\]"),
              let match = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
              let range = Range(match.range(at: 1), in: body) else { return nil }
        return String(body[range])
    }

    /// 更新说明：build.yml 生成的 release 正文第二行固定是
    /// "**Message:** <触发提交的说明>"，只取这一行的内容（提交说明
    /// 本身可能还有后续行，不取）。内容可能很长，截到 200 字加省略号。
    private static func updateMessage(from body: String) -> String? {
        for line in body.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("**Message:**") else { continue }
            var text = String(trimmed.dropFirst("**Message:**".count))
                .trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            if text.count > 200 {
                text = String(text.prefix(200)) + "…"
            }
            return text
        }
        return nil
    }

    // MARK: - 静默检查（第八十五版）

    /// 静默检查缓存：一个 JSON 串存标准库——day 是上次静默检查
    /// 的自然日起点（epoch 秒），found 是那次查到的新版（没查到
    /// 不写 found 键）。设备本地状态，已进设置备份的跳过名单
    /// （LCDataManagementView 的 skip 集，CZFUpdatableAppCount
    /// 同款先例），别让它跟着备份到处跑。
    private static let silentCacheKey = "CZFUpdateSilentCache"

    /// 启动静默检查：每天（自然日）最多查一次，只把结果写进
    /// 缓存，绝不跳转安装、绝不弹窗——跳转只发生在设置页手动
    /// 点「检查更新」的 startUpdateCheck 里，两条路径在此分开。
    /// 先落当天标记再发请求：断网/超时失败也算今天查过，当天
    /// 不再重试、完全无声（上次查到的 found 原样保留）；下次
    /// 启动若已是新的一天，照常再查。
    static func silentCheckIfNeeded() {
        let today = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        let cache = readSilentCache()
        if let cache, cache.day == today { return }
        writeSilentCache(day: today, found: cache?.found)
        check { result in
            guard case .success(let info) = result else { return }
            // 有新版判定与设置页手动路径同一口径：本机提交读
            // 不到不算有、与发布源相同不算有、本地构建日期不
            // 早于发布时间不算有（防无声降级，同 B3）。
            guard let current = currentCommit(), current != info.commit else {
                writeSilentCache(day: today, found: nil)
                return
            }
            if let publishedAt = info.publishedAt,
               let buildDate = currentBuildDate(),
               publishedAt <= buildDate {
                writeSilentCache(day: today, found: nil)
                return
            }
            writeSilentCache(day: today, found: info)
        }
    }

    /// 设置页读静默结果：缓存里有 found、且本机还没升到那个
    /// 提交，才返回；本机提交读不到按手动路径同口径不算有。
    static func silentFoundInfo() -> CZFUpdateInfo? {
        guard let found = readSilentCache()?.found,
              let current = currentCommit(), current != found.commit else { return nil }
        return found
    }

    private static func readSilentCache() -> (day: TimeInterval, found: CZFUpdateInfo?)? {
        guard let raw = UserDefaults.standard.string(forKey: silentCacheKey),
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let day = (dict["day"] as? NSNumber)?.doubleValue else { return nil }
        var found: CZFUpdateInfo?
        if let f = dict["found"] as? [String: Any],
           let commit = f["commit"] as? String,
           let urlString = f["url"] as? String,
           let url = URL(string: urlString) {
            found = CZFUpdateInfo(
                commit: commit,
                publishedAt: (f["publishedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) },
                downloadURL: url,
                message: f["message"] as? String)
        }
        return (day, found)
    }

    private static func writeSilentCache(day: TimeInterval, found: CZFUpdateInfo?) {
        var dict: [String: Any] = ["day": day]
        if let found {
            var f: [String: Any] = ["commit": found.commit, "url": found.downloadURL.absoluteString]
            if let publishedAt = found.publishedAt { f["publishedAt"] = publishedAt.timeIntervalSince1970 }
            if let message = found.message { f["message"] = message }
            dict["found"] = f
        }
        if let data = try? JSONSerialization.data(withJSONObject: dict),
           let raw = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(raw, forKey: silentCacheKey)
        }
    }
}
