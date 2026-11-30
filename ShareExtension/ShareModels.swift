import Combine
import Foundation
import UniformTypeIdentifiers

final class SharePayload: ObservableObject {
    enum Kind {
        case loading
        case url(URL)
        case file(URL)
        case empty
        case failed(String)
    }

    @Published var kind: Kind = .loading

    var sharedURL: URL? {
        if case .url(let url) = kind {
            return url
        }
        return nil
    }
    
    static func load(from context: NSExtensionContext?) async throws -> SharePayload.Kind {
        guard let items = context?.inputItems as? [NSExtensionItem] else {
            return .empty
        }

        let providers = items.flatMap { $0.attachments ?? [] }
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                let item = try await provider.loadItem(forTypeIdentifier: UTType.url.identifier)
                if let url = item as? URL {
                    return url.isFileURL ? .file(url) : .url(url)
                }
                if let data = item as? Data, let string = String(data: data, encoding: .utf8), let url = URL(string: string) {
                    return url.isFileURL ? .file(url) : .url(url)
                }
                if let string = item as? String, let url = URL(string: string) {
                    return url.isFileURL ? .file(url) : .url(url)
                }
            }
        }
        // 第九十六版：文件数据兜底。有些宿主 App 分享 IPA 时只给
        // 文件数据（UTType.data 家族，如 public.data / 文件表示），
        // 注册类型里根本没有 public.url——上面 URL 循环漏、下面
        // 文本循环也漏，直接落 .empty，安装入口永不出现（上游
        // 拆分进仓时就是这样，非本仓回归）。这里在 URL 之后、
        // 文本之前补一路：名字带扩展名且不是 ipa/tipa 的明确
        // 跳过（图片/视频不白拷贝）；其余把文件表示拷进 App
        // Group 暂存区（loadFileRepresentation 的临时文件在回调
        // 返回后即被系统删，必须在回调内先拷走），落地验扩展名
        // 是 ipa/tipa 才认 .file。兜底路读失败不抛错、继续往下。
        if let stagingDir = Self.shareInboxFilesDirectoryURL {
            Self.sweepStaleStagedFiles(in: stagingDir)
            for provider in providers {
                let suggested = provider.suggestedName ?? ""
                if !suggested.isEmpty {
                    let suggestedExt = (suggested as NSString).pathExtension.lowercased()
                    if !suggestedExt.isEmpty && suggestedExt != "ipa" && suggestedExt != "tipa" {
                        continue
                    }
                }
                guard provider.hasItemConformingToTypeIdentifier(UTType.data.identifier) else {
                    continue
                }
                let typeIDs = provider.registeredTypeIdentifiers.filter { identifier in
                    UTType(identifier)?.conforms(to: .data) == true
                }
                for typeID in typeIDs {
                    guard let staged = await Self.loadFileRepresentationCopy(provider: provider, typeIdentifier: typeID, stagingDir: stagingDir) else {
                        continue
                    }
                    let ext = staged.pathExtension.lowercased()
                    if ext == "ipa" || ext == "tipa" {
                        return .file(staged)
                    }
                    try? FileManager.default.removeItem(at: staged)
                    break
                }
            }
        }
        // L8：激活规则是 TRUEPREDICATE，纯文本分享也会进扩展（某些
        // App 只给 UTType.plainText）；旧代码只认 UTType.url，文本里
        // 的链接直接丢成 .empty、推荐为空。URL 项优先；没有时再从
        // 文本里抠第一个链接（NSDataDetector），抠不到才算空。
        // 文本是兜底路，读失败不抛错、直接落到 .empty。
        for provider in providers {
            guard provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) else {
                continue
            }
            guard let item = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) else {
                continue
            }
            let text: String?
            if let string = item as? String {
                text = string
            } else if let data = item as? Data {
                text = String(data: data, encoding: .utf8)
            } else {
                text = nil
            }
            if let text,
               let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue),
               let match = detector.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)),
               let url = match.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                return .url(url)
            }
        }
        return .empty
    }

    // 第九十六版：文件数据兜底的暂存区——<AppGroup>/LiveContainer/
    // ShareInboxFiles/，与收件箱 ShareInbox 同根；主 App 与扩展
    // 同组可直读，暂存文件随收件箱条目的 fileURLString 被认领。
    static var shareInboxFilesDirectoryURL: URL? {
        LCSharedUtils.appGroupPath()?
            .appendingPathComponent("LiveContainer", isDirectory: true)
            .appendingPathComponent("ShareInboxFiles", isDirectory: true)
    }

    /// loadFileRepresentation 的临时文件只在回调执行期间有效，
    /// 在回调内同步拷进暂存区再返回；拷失败返回 nil（兜底路不抛错）。
    private static func loadFileRepresentationCopy(provider: NSItemProvider, typeIdentifier: String, stagingDir: URL) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { tempURL, _ in
                guard let tempURL else {
                    continuation.resume(returning: nil)
                    return
                }
                let dest = stagingDir.appendingPathComponent(UUID().uuidString + "-" + tempURL.lastPathComponent)
                do {
                    try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: tempURL, to: dest)
                    continuation.resume(returning: dest)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// 暂存区清扫：删 7 天前的暂存文件（认领在主 App 下次进前台
    /// 就发生，留一周足够；防分享过又一直不开 App 时囤积大文件）。
    private static func sweepStaleStagedFiles(in dir: URL) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-604800)
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff {
                try? fm.removeItem(at: file)
            }
        }
    }
}

struct ShareContainer: Identifiable, Hashable {
    let id: String
    let folderName: String
    let name: String
    let isShared: Bool
}

struct ShareApp: Identifiable, Hashable {
    let id: String
    let relativeBundlePath: String
    let displayName: String
    let bundleIdentifier: String
    let isShared: Bool
    let isHidden: Bool
    let isLocked: Bool
    let isJITNeeded: Bool
    let containers: [ShareContainer]
    let iconURL: URL?
    let lastLaunched: Date?
    let installationDate: Date?
    let isBuiltInSideStore: Bool

    var primaryContainer: ShareContainer? {
        containers.first
    }
}

struct ShareLaunchItem: Identifiable, Hashable {
    let app: ShareApp
    let container: ShareContainer

    var id: String {
        "\(app.id)|\(container.id)"
    }
}

struct ShareExtensionError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? {
        message
    }
}

// MARK: - App Group 收件箱（3.8.404）

/// 收件箱条目种类：一文件一条分享，文件名 `<UUID>.json`，
/// 扩展只写、主 App 前台认领后删除。URL 分享不另设 kind，
/// 链接字符串进 launch 条目的 launchURL（见 payloadPartsForInbox）。
enum CZFShareInboxKind: String, Codable {
    case file // 安装 IPA/tIPA：bookmarkBase64 + fileURLString
    case launch // 在客 App 里打开：bundleName + containerFolderName + launchURL
    case sidestore // 经内置 SideStore 打开：launchURL（文件时附 bookmarkBase64）
}

/// 收件箱条目。路径：`<AppGroup>/LiveContainer/ShareInbox/<UUID>.json`
///（AppGroup 由 LCSharedUtils.appGroupPath() 定，与主 App 的
/// LCPath.lcGroupDocPath 同一目录）。date 为 ISO8601 字符串。
struct CZFShareInboxEntry: Codable {
    var version: Int = 1
    var kind: CZFShareInboxKind
    var date: String
    var fileName: String?
    var fileExtension: String?
    var fileURLString: String?
    var bookmarkBase64: String?
    var bundleName: String?
    var containerFolderName: String?
    var launchURL: String?
}
