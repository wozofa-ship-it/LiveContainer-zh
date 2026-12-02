//
//  LCDataManagementView.swift
//  LiveContainer
//
//  Created by s s on 2025/4/18.
//

import Compression
import CryptoKit
import SQLite3
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications

struct LCFolderPath {
    var path : URL
    var desc : String
}

/// 恢复后“无可恢复数据”的备份文件夹（v216）：恢复报告里只
/// 有名字不够，用户要能点一下就在文件 App 里打开核对。
/// Identifiable 用 UUID（同名多开的文件夹名可能重复，名
/// 字不能当 id）。
struct NoDataFolderEntry: Identifiable {
    let id = UUID()
    let name: String
    let folder: URL
}

/// 3.8.299：恢复用 IPA 选择器的 delegate。恢复 Task 里用
/// withCheckedContinuation 等用户选文件，delegate 回调就是
/// resume 的时机。UIDocumentPickerViewController 的 delegate
/// 是弱引用，coordinator 靠 selfRetain 活到回调（选到或取
/// 消都只 resume 一次，回调完立刻释放）。
private final class RestoreIPAPickerCoordinator: NSObject, UIDocumentPickerDelegate {
    private let onDone: (URL?) -> Void
    private var done = false
    /// 恢复 Task 的兜底检查用：delegate 回调跑过即 true（见 pickIPAForRestore）。
    var didFinish: Bool { done }
    private var selfRetain: RestoreIPAPickerCoordinator?
    init(onDone: @escaping (URL?) -> Void) {
        self.onDone = onDone
        super.init()
        selfRetain = self
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard !done else { return }
        done = true
        let url = urls.first
        selfRetain = nil
        onDone(url)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard !done else { return }
        done = true
        selfRetain = nil
        onDone(nil)
    }
}

/// 恢复前备份清单预览的一行（v216）：只读元数据和已下载
/// 到本机的文件，绝不触发 iCloud 下载（未同步的部分标
/// “未同步”，不给假数字）。
struct BackupPreviewItem {
    /// 文件夹名（新命名带实例后缀时原样显示，用来区分多开）
    var folderName: String
    /// manifest 里的显示名，没有 manifest 时等于文件夹名
    var displayName: String
    /// manifest scope：full / login / keychain / ""（无 manifest）
    var scope: String
    /// manifest backupDate，没有时为空
    var backupDate: String
    /// 数据容器数（与 restoreOneApp 的 containerFolders 同口径：
    /// manifest/.app/AppGroup/Keychain 之外的顶层条目）
    var containerCount: Int
    /// 钥匙串条数合计；nil = 没有 Keychain 目录（无快照）
    var keychainCount: Int?
    /// Keychain 里的 plist 是否都已下载到本机（iCloud 源才有意义）
    var keychainSynced: Bool
    /// 登录态档的会话文件数（只对 login 范围计数，完整档为 nil，
    /// 表示“含在整容器里”）；超过 100000 时记 100001，显示 100000+
    var sessionFileCount: Int?
    /// 有没有 .app 本体
    var hasAppBundle: Bool
    /// 空备份判定：完整档看容器+钥匙串，登录态档看会话文件+钥匙串
    var isEmptyBackup: Bool {
        if scope == "login" {
            return (sessionFileCount ?? 0) == 0 && (keychainCount ?? 0) == 0
        }
        return containerCount == 0 && (keychainCount ?? 0) == 0
    }
}

/// 3.8.313：源面板快捷方式直开数据管理里的某个动作——
/// 快捷方式存的设置页（CZFSettingsPage）里，恢复/备份类
/// 不是新页，都是 LCDataManagementView 里的 sheet/弹窗；
/// 用 initialSheet 告诉本页一出现就自动弹出哪一个，免得
/// 用户先进数据管理再点一次。
enum LCDataManagementInitialSheet {
    case restore
    case backupSelect
    case backupAll
    case scheduleBackup
    // 3.8.349：只备某一个 App，直出范围选页——复用 .backupAll
    // 的 onAppearFunc 路（pendingBackupApps + body 直返
    // CZFScopeChoiceView），不经过选页。目标 App 不放在
    // enum 里（要带 LCAppModel 就丢了 CaseIterable/raw
    // String），走 init 的 directBackupApps 参数；面板的
    // 备份快捷方式（appbackup: 条目）点按时把 App 传进来。
    // directBackupApps 为空时 onAppearFunc 不弹框（绝不
    // 退回“全部 App”，用户只要那一个）。
    case backupScope
}

/// 第六十九版：设置备份加密信封——导出的 JSON 备份可选用密码
/// 加密。信封本身仍是 JSON（导入选择器照样能选），结构：
/// format（魔数）/ version / kdf / iterations / salt（Base64）/
/// check（Base64：派生密钥对固定串的 HMAC，用来在解密前先分
/// 「密码不对」与「文件坏了」）/ ciphertext（Base64：AES-GCM
/// 的 combined 形式 = nonce + 密文 + tag）。密钥由口令经
/// PBKDF2-HMAC-SHA256（随机 16 字节盐、600,000 次迭代，OWASP
/// 现行口径）派生 32 字节，再走 AES-256-GCM。PBKDF2 用
/// CryptoKit 的 HMAC 手工实现（只需第 1 个分组出 32 字节），
/// 已用标准向量在 Mac 上验过。信封的键没有一个带 CZF 前缀，
/// 旧版本导入它只会应用 0 项、不会写坏任何设置；新版本在
/// importCZFSettings 里按魔数先拦截、走解密路。
enum CZFSettingsBackupCrypto {
    static let formatMagic = "CZFEncryptedSettingsBackup"
    static let formatVersion = 1
    static let kdfName = "PBKDF2-HMAC-SHA256"
    static let iterations = 600_000
    static let encryptedFileName = "CZFSettingsBackup-加密.json"
    private static let checkMessage = Data("CZFEncryptedSettingsBackup.check.v1".utf8)

    static func isEncryptedBackup(_ dict: [String: Any]) -> Bool {
        (dict["format"] as? String) == formatMagic
    }

    /// PBKDF2-HMAC-SHA256，输出 32 字节（dkLen = 哈希长，只需分组 1）。
    static func pbkdf2SHA256(password: Data, salt: Data, iterations: Int) -> Data {
        let key = SymmetricKey(data: password)
        var block = salt
        block.append(contentsOf: [0, 0, 0, 1])
        var u = Data(HMAC<SHA256>.authenticationCode(for: block, using: key))
        var result = [UInt8](u)
        if iterations > 1 {
            for _ in 2...iterations {
                u = Data(HMAC<SHA256>.authenticationCode(for: u, using: key))
                let ub = [UInt8](u)
                for i in result.indices { result[i] ^= ub[i] }
            }
        }
        return Data(result)
    }

    private static func deriveKey(password: String, salt: Data, iterations: Int) -> SymmetricKey {
        SymmetricKey(data: pbkdf2SHA256(password: Data(password.utf8), salt: salt, iterations: iterations))
    }

    private static func checkValue(for key: SymmetricKey) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: checkMessage, using: key))
    }

    /// 加密一份设置备份 JSON 字节，返回信封 JSON 字节；失败返回 nil。
    static func encrypt(plainData: Data, password: String) -> Data? {
        // 随机盐：借 SymmetricKey 的系统安全随机源取 16 字节。
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let key = deriveKey(password: password, salt: salt, iterations: iterations)
        guard let sealed = try? AES.GCM.seal(plainData, using: key),
              let combined = sealed.combined else { return nil }
        let envelope: [String: Any] = [
            "format": formatMagic,
            "version": formatVersion,
            "kdf": kdfName,
            "iterations": iterations,
            "salt": salt.base64EncodedString(),
            "check": checkValue(for: key).base64EncodedString(),
            "ciphertext": combined.base64EncodedString()
        ]
        return try? JSONSerialization.data(withJSONObject: envelope, options: [.prettyPrinted, .sortedKeys])
    }

    enum DecryptOutcome {
        case success(Data)
        case wrongPassword
        case corrupted
    }

    /// 解密信封：先验 check 分密码对错（盐/校验值被改也会落到
    /// wrongPassword，属可行范围内的近似），check 过了但 GCM
    /// 打不开或字段缺失/格式不对按文件损坏报。
    static func decrypt(envelope: [String: Any], password: String) -> DecryptOutcome {
        guard let salt = (envelope["salt"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let checkB64 = envelope["check"] as? String,
              let expectedCheck = Data(base64Encoded: checkB64),
              let cipherB64 = envelope["ciphertext"] as? String,
              let combined = Data(base64Encoded: cipherB64) else {
            return .corrupted
        }
        let iters = (envelope["iterations"] as? NSNumber)?.intValue ?? iterations
        guard iters > 0, iters <= 10_000_000 else { return .corrupted }
        let key = deriveKey(password: password, salt: salt, iterations: iters)
        guard checkValue(for: key) == expectedCheck else { return .wrongPassword }
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return .success(try AES.GCM.open(box, using: key))
        } catch {
            return .corrupted
        }
    }
}

struct LCDataManagementView : View {
    @State var folderPaths : [LCFolderPath]
    @State var filzaInstalled = false
    // 3.8.313：直开某动作（见 LCDataManagementInitialSheet）。
    let initialSheet: LCDataManagementInitialSheet?
    // 3.8.349：.backupScope 直出范围框要备的 App（只含目标
    // 一个，不含全部；init 参数传进来，plain let，init 里
    // 直接赋值，不读 sharedModel）。不走 .backupScope 时为空。
    let directBackupApps: [LCAppModel]
    // 3.8.359：面板单独弹窗预选的范围（nil = 没预选，走范围
    // 选页 CZFScopeChoiceView；非 nil = 面板已让用户选过，
    // 直接按它备份，不再出选页）。
    let preselectedLoginOnly: Bool?
    // 3.8.734（F-1）：恢复页搜索预填——App 页长按“查看备份”直进恢复页时
    // 带该 App 显示名，恢复列表当场只剩它的备份；默认空串，不预填。
    let czfInitialBackupSearchText: String
    @State private var didApplyInitialSheet = false
    
    @StateObject private var appFolderRemovalAlert = YesNoHelper()
    @State private var folderRemoveCount = 0
    // 3.8.734（F-3）：清理无主备份——确认框与待删清单（YesNoHelper 同款，见 cleanUpUnusedFolders）。
    @StateObject private var czfOrphanCleanupAlert = YesNoHelper()
    @State private var czfOrphanBackupCount = 0
    @State private var czfOrphanLockedSkipped = 0
    
    @StateObject private var keyChainRemovalAlert = YesNoHelper()
    @StateObject private var tmpRemovalAlert = YesNoHelper()
    @StateObject private var cacheRemovalAlert = YesNoHelper() 

    
    @State var errorShow = false
    @State var errorInfo = ""
    @State var successShow = false
    @State var successInfo = ""
    // 备份/恢复进行中的进度文案（第几个、当前哪个 App）：
    // 以前全程黑盒，GB 级备份只能干等、卡没卡都不知道
    @State private var backupRestoreProgress: String? = nil
    // 3.8.307：恢复列表排序/筛选——0=时间（新→旧）、1=名字
    // （A→Z）；只看登录态是筛选（manifest scope == "login"）。
    // @State 不落盘，每次打开恢复 sheet 都是默认态。
    // 3.8.337：直进（initialSheet）时本页只是个空壳，内层页关
    // 掉后本页也跟着关——用户点快捷方式/文件夹只想看内层那一页，
    // 不想关掉内层后还剩一个数据管理页（“别弹窗俩个出来”）。
    @Environment(\.dismiss) private var dismiss
    @State private var backupSortMode: Int = 0
    @State private var backupLoginOnlyFilter: Bool = false
    // 3.8.668（F-1）：恢复页备份列表搜索——按备份名搜（文件夹名 +
    // 已下载 manifest 的 displayName）；空串时走现有排序/筛选，
    // 不动原有列表口径。
    @State private var czfBackupSearchText = ""
    @State private var showBackupSelect = false
    // 第七十二版：单文件（zip）备份导入的 fileImporter 开关。
    @State private var showBackupZipImporter = false
    @State private var backupSelectedIDs = Set<String>()
    // 3.8.404：范围选择独立成页（CZFScopeChoiceView）——旧 dialog
    // 跟踪位随已死的 presentScopeAlert 一并删除；收尾改看“已选
    // 范围”位 czfScopeChosen（见 czfDismissIfDirectEntryDone）。
    // 3.8.404：范围选择独立成页（CZFScopeChoiceView）——398 的
    // 面板页内选框与 401 的设置页内选框一并删除，全线收口到
    // 这一页；直进 .backupScope/.backupAll 由 body 直接返回
    // 该页（见 czfDirectScopeOpen）。
    @State private var czfScopeChosen = false
    // 3.8.404：行“恢复”推范围选页的驱动位（隐藏 NavigationLink
    // 的 isActive 绑定，见 restoreRow）；nil = 未推。
    @State private var czfRowRestoreScopeURL: URL? = nil
    // 3.8.344 根因 2：直进内层页是否真弹出来的确认位。init 置
    // true 的盖子可能在外层 sheet 动画中被丢弃且无回调；盖子
    // 内容 onAppear 时置 true，onAppearFunc 0.6 秒后检查它——
    // 仍 false 说明盖子丢了，才做 false→true 重 present。
    @State private var czfDirectCoverAppeared = false
    @State private var pendingRestoreURL: URL? = nil
    @State private var pendingRestoreAll = false
    // 选择性多选（3.8.283：选择备份双动作——勾中了能删能恢复）：
    // 多选 sheet 里勾中的文件夹 URL 原值（与
    // mergedBackupFolders() 返回的同一批 URL 比对；
    // @State 不落盘，不新开 UserDefaults 键；勾选态跨次
    // 打开保留，与备份侧 backupSelectedIDs 同款）
    @State private var showSelectBackups = false
    @State private var selectedBackupFolderURLs = Set<URL>()
    @State private var selectBackupFolders: [URL] = []
    // 3.8.283：选择备份 sheet 的恢复路（多选恢复走它进范围弹窗；
    // 282 删过，283 恢复双动作时加回来）
    @State private var pendingRestoreFolders: [URL] = []
    @State private var pendingBackupApps: [LCAppModel] = []
    @State private var scheduleKeychainOnly = false
    @State private var showRestoreSelect = false
    // 新5（3.8.277）：换机迁移向导状态。step：0 选来源、1 看内容、
    // 2 一键恢复中（进度走 backupRestoreProgress 同款）、3 汇总报告。
    @State private var showMigrationWizard = false
    @State private var migrationStep = 0
    @State private var migrationSourceExternal = false
    @State private var migrationLocalCount = 0
    @State private var migrationExternalCount = 0
    @State private var migrationFolders: [URL] = []
    @State private var migrationPreviews: [BackupPreviewItem] = []
    @State private var migrationHasSettings = false
    @State private var migrationHasSort = false
    @State private var migrationHasSchemes = false
    @State private var migrationRunning = false
    @State private var migrationReport: String? = nil
    // 恢复选择 sheet 内的操作反馈（删备份等）：必须挂在 sheet
    // 自己身上——v143 试过先关 sheet 再弹外层提示，还是有盖住/
    // 卡住的可能；sheet 内的事就在 sheet 内交代，不跨层弹提示
    @State private var restoreSheetNotice: String? = nil
    @State private var backupFolderList: [URL] = []
    // 3.8.335：删备份闪退第三修（325 数据层 + 326 时机层都没盖住，
    // 334 又崩 Invalid update section 3，iCloud 区 7→7 却删了 1 个）：
    // List 的版本号，删备份时 +1 强制 List 整体重建、不走 diff——
    // SwiftUI 的 UICollectionView diff 在备份列表上三番五次算错
    // （iCloud 删完重载仍见文件、URL 写法差异、排序抖动都可能
    // 让 diff 与数据源对不上），重建直接绕过整类问题。代价是
    // 删完列表滚回顶部，删备份时可接受。
    @State private var backupListVersion = 0
    // 3.8.281：锁了的备份文件夹名（界面用；UserDefaults 是真源，
    // 恢复 sheet 打开时同步一次，锁/解锁时两边一起写）。
    @State private var lockedBackupNames: Set<String> = []
    // 3.8.281：“清理”组默认收起，展开状态记住。
    @AppStorage("CZFCleanupSectionExpanded") private var cleanupSectionExpanded = false
    // 3.8.281：“存储位置”组默认收起，展开状态记住。
    @AppStorage("CZFStorageLocationExpanded") private var storageLocationExpanded = false
    // iCloud 备份列表（恢复 sheet 里与本地同屏显示，不再先弹
    // “选哪个文件夹”再进单源列表；未设 iCloud 文件夹时为空）
    @State private var externalBackupFolderList: [URL] = []
    // 恢复 sheet 内选 iCloud 文件夹用的 picker（挂在 sheet 内，
    // 不跟父页的 picker 抢同一个 sheet 位）
    @State private var showRestoreSheetFolderPicker = false
    // 每个备份的体积（打开恢复列表时后台算，行里显示 + 底部总占用）
    @State private var backupSizes: [URL: Int64] = [:]
    // v216：恢复前清单预览（点行出 sheet，不动恢复按钮）
    @State private var previewFolderURL: URL? = nil
    @State private var previewItems: [BackupPreviewItem] = []
    @State private var showBackupPreview = false
    // 清单预览加载中：点行先弹 sheet 给转圈（清单枚举在后台
    // 算，登录档大时要点几秒；以前算完才弹 sheet，点后半天
    // 没反应、用户以为没点上）。
    @State private var previewLoading = false
    // v216：恢复后“无可恢复数据”的文件夹（结果弹窗里的
    // “在文件 App 里打开”按钮用它；按钮点过就清空，不漏到
    // 下一次无关弹窗里）
    @State private var pendingNoDataFolders: [NoDataFolderEntry] = []
    // 设置导出/导入
    @State private var showSettingsImporter = false
    @State private var settingsTransferMessage: String?
    @State private var showSettingsTransferAlert = false
    // 第六十九版：设置备份加密——导出设密码 sheet 与导入解密
    // sheet 的状态。密码只活在这些 @State 里、用完即清，永不
    // 落盘、不进 UserDefaults、不进备份内容。
    @State private var showExportEncryptSheet = false
    @State private var exportEncryptPassword = ""
    @State private var exportEncryptPasswordConfirm = ""
    @State private var exportEncryptError: String?
    @State private var showImportDecryptSheet = false
    @State private var importDecryptPassword = ""
    @State private var importDecryptError: String?
    @State private var pendingEncryptedEnvelope: [String: Any]?
    // 第七十五版：数据备份单文件加密——导出设密码 sheet 与导入
    // 解密 sheet 的状态，与设置备份加密同口径：密码只活在这些
    // @State 里、用完即清，永不落盘、不进 UserDefaults、不进备份。
    @State private var showBackupExportEncryptSheet = false
    @State private var backupExportEncryptPassword = ""
    @State private var backupExportEncryptPasswordConfirm = ""
    @State private var backupExportEncryptError: String?
    @State private var pendingEncryptedExportFolderURL: URL?
    @State private var showBackupImportDecryptSheet = false
    @State private var backupImportDecryptPassword = ""
    @State private var backupImportDecryptError: String?
    @State private var backupImportDecryptBusy = false
    // 导入选到加密单文件时，临时目录先不删（等密码 sheet 走完），
    // 根 URL 与原选文件名暂存于此；确认/取消后由收尾逻辑清理。
    @State private var pendingEncryptedImportTmpRoot: URL?
    @State private var pendingEncryptedImportPickedName = ""
    @State private var showScheduleBackup = false
    @State private var scheduleEnabled = false
    @State private var scheduleHour = 3
    @State private var scheduleMinute = 0
    @State private var scheduleSelectedIDs = Set<String>()
    // 3.8.504（L26）：这次载入定时备份设置时 App 列表是不是空的——
    // 冷启动扫描还没完时列表是空的，loadScheduleSettings 会把已存
    // 选择换算成空集；标记在，保存时不写 AppIDs（L25 只堵了保存时
    // 列表仍空的那一半）；扫描在页打开后完成时下面 onChange 按已存
    // 值重算一次；用户在页里点过勾选就以用户的为准，标记清掉。
    @State private var czfScheduleLoadedWhileAppsEmpty = false
    // 导出 picker 的 delegate 强持有：UIDocumentPickerViewController
    // 的 delegate 是 weak，内联创建会被当场释放、回调永不触发
    // （441 教训）；用 @State 持有到 picker 关掉。
    @State private var exportPickerCoordinator: CZFExportPickerCoordinator?
    @State private var showScheduleCache = false
    @State private var cacheScheduleEnabled = false
    @State private var cacheScheduleHour = 3
    @State private var cacheScheduleMinute = 0
    @State private var externalFolderName: String? = nil
    // 注：恢复合一后不再有“选哪个文件夹”dialog，restoreFromExternal
    // 与 backupFolders() 无参版随之退役（sheet 直接调 fromExternal 版）
    @State private var showDeleteAllBackupsConfirm = false
    @State private var showDeleteBackupConfirm = false
    // 3.8.282：多选删备份的确认框
    @State private var showDeleteMultiSelectConfirm = false
    @State private var pendingDeleteBackupURL: URL? = nil
    
    @EnvironmentObject private var sharedModel : SharedModel
    // 3.8.348：删 @EnvironmentObject sceneDelegate——独立 hosting
    // + fullScreenCover 下环境注入不可靠，347 在 ensureSourcesOverlay
    // 里手动注仍闪退（访问缺失的 @EnvironmentObject 直接 fatal
    // error）。已删的 presentScopeAlert 当时改函数内现取前台场景
    // 的 delegate，不再依赖环境。347 的注入留着：源面板 .sheet 弹的
    // LCAppSettingsView 的 textFieldAlert 还要它。

    // 备份选 App 的全选状态：列表里 App 全勾上了才算全选。
    private var allBackupSelected: Bool {
        let apps = sharedModel.apps + sharedModel.hiddenApps
        return !apps.isEmpty && apps.allSatisfy { backupSelectedIDs.contains(Self.instanceKey(for: $0)) }
    }
    // 选择备份的全选状态：当前备份列表全勾上了才算全选。
    private var allSelectBackupsSelected: Bool {
        !selectBackupFolders.isEmpty && selectBackupFolders.allSatisfy { selectedBackupFolderURLs.contains($0) }
    }

    init(initialSheet: LCDataManagementInitialSheet? = nil, directBackupApps: [LCAppModel] = [], preselectedLoginOnly: Bool? = nil, czfInitialBackupSearchText: String = "") {
        self.initialSheet = initialSheet
        self.directBackupApps = directBackupApps
        self.preselectedLoginOnly = preselectedLoginOnly
        self.czfInitialBackupSearchText = czfInitialBackupSearchText
        _czfBackupSearchText = State(initialValue: czfInitialBackupSearchText)
        _folderPaths = State(initialValue: [
            LCFolderPath(path: LCPath.docPath, desc: "Private Container"),
            LCFolderPath(path: LCPath.lcGroupDocPath, desc: "App Group Container"),
            LCFolderPath(path: Bundle.main.bundleURL, desc: "LiveContainer Bundle"),
        ])
        // 3.8.342：直进白页闪根因——内层页在 onAppear 里
        // asyncAfter(0.0) 才开，外层 sheet 滑入动画 + 内层
        // cover 滑入动画两段加起来，白壳暴露约 1 秒（用户
        // 17:02 视频第 5→7 帧实证；338 注释“白页只剩一帧”
        // 只算了 runloop，没算两段动画）。改在 init 里就把
        // 内层页开关置 true，内层页随外层页一起呈现，不再
        // 经过白壳；didApplyInitialSheet 一并置 true，
        // onAppearFunc 不再重复开。.backupAll 是范围选页
        // （要 sharedModel 填 pendingBackupApps，init 里拿
        // 不到），仍走 onAppearFunc；.backupScope 同款（范围
        // 选页 + directBackupApps 已在 init 里拿到，但选页
        // 要等外层 cover 落定才出，也走 onAppearFunc）。
        switch initialSheet {
        case .restore:
            _showRestoreSelect = State(initialValue: true)
            _didApplyInitialSheet = State(initialValue: true)
        case .backupSelect:
            _showBackupSelect = State(initialValue: true)
            _didApplyInitialSheet = State(initialValue: true)
        case .scheduleBackup:
            _showScheduleBackup = State(initialValue: true)
            _didApplyInitialSheet = State(initialValue: true)
        case .backupAll, .backupScope, .none:
            break
        }
    }
    
    // 3.8.366：恢复页直进只弹一次——恢复内容抽成 restoreBackupContent，
    // 直进（initialSheet == .restore）时 body 直接返回它，不再经
    // 数据管理壳 + fullScreenCover 两层；正常进页时仍走下面的
    // fullScreenCover，内容同一份，两路行为一致。
    @ViewBuilder private var restoreBackupContent: some View {
        NavigationView {
            // 恢复合一：本地 + iCloud 同屏两个区，不再先弹
            // “选哪个文件夹”再进单源列表；文件夹选择与
            // 换机迁移放最顶上（3.8.282）
            List {
                // 3.8.404：恢复范围选择独立成页 CZFScopeChoiceView
                //（各入口 NavigationLink 推入），此页内选框删除。
                // 3.8.307：一键恢复全部挪到列表顶部单独一行
                //（原来藏在工具栏“全部”菜单里，翻半天才找
                // 到）；副标题写清恢复的是全部本地备份。
                Section {
                    // 3.8.404：范围选择独立成页——NavigationLink 推入
                    // CZFScopeChoiceView，选完 pop 回来。
                    NavigationLink {
                        CZFScopeChoiceView(
                            isBackup: false,
                            apps: [],
                            restoreAll: true,
                            restoreURL: nil,
                            restoreFolders: [],
                            isDirectEntry: false,
                            onChoose: { loginOnly in
                                self.pendingRestoreURL = nil
                                self.pendingRestoreAll = true
                                self.doRestoreScope(loginOnly: loginOnly)
                            }
                        )
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "arrow.clockwise.circle", color: .green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("一键恢复全部")
                                Text("恢复全部本地备份（本地 + iCloud）")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
                // 3.8.282：选文件夹与换机迁移都放最顶上
                //（用户 2026-11-06 亲令：文件夹选择原来在
                // iCloud 区最底下、迁移向导在 sheet 最底下，
                // 两个都挪到最前面）
                Section {
                    if Self.externalBackupFolderURL() != nil {
                        Button {
                            showRestoreSheetFolderPicker = true
                        } label: {
                            HStack {
                                Label("重新选择 iCloud 备份文件夹", systemImage: "folder")
                                Spacer()
                                Text(Self.externalBackupFolderURL()?.lastPathComponent ?? "")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    } else {
                        Button("选择 iCloud 备份文件夹") {
                            showRestoreSheetFolderPicker = true
                        }
                    }
                    Button {
                        // 3.8.339：向导页盖在恢复页上面，先不关
                        // 恢复页（同款转场冲突，向导会被吞掉）。
                        beginMigrationWizard()
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "arrow.triangle.2.circlepath", color: .purple)
                            Text("换机迁移向导")
                        }
                    }
                }
                // 3.8.307：恢复列表排序/筛选——时间（新→旧）
                // / 名字（A→Z）二选一 + 只看登录态开关。
                Section {
                    Picker("排序", selection: $backupSortMode) {
                        Text("时间").tag(0)
                        Text("名字").tag(1)
                    }
                    .pickerStyle(.segmented)
                    Toggle("只看登录态", isOn: $backupLoginOnlyFilter)
                }
                // 3.8.307：两边都空时给空状态 + 去备份按钮
                //（原来每区各一句“暂无备份”，没处可点）。
                if backupFolderList.isEmpty && externalBackupFolderList.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("还没有备份")
                                .font(.headline)
                            Text("先备份一次，恢复时才能在这里选")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            // 3.8.404：范围选择独立成页——NavigationLink
                            // 推入 CZFScopeChoiceView，选完 pop 回来。
                            NavigationLink {
                                CZFScopeChoiceView(
                                    isBackup: true,
                                    apps: sharedModel.apps + sharedModel.hiddenApps,
                                    restoreAll: false,
                                    restoreURL: nil,
                                    restoreFolders: [],
                                    isDirectEntry: false,
                                    onChoose: { loginOnly in
                                        self.pendingBackupApps = sharedModel.apps + sharedModel.hiddenApps
                                        self.doBackupScope(loginOnly: loginOnly)
                                    }
                                )
                            } label: {
                                Text("去备份")
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                Section("本地备份") {
                    if sortedLocalBackups.isEmpty {
                        Text(backupFolderList.isEmpty ? "暂无备份" : "没有符合筛选的备份")
                            .foregroundColor(.secondary)
                    }
                    ForEach(sortedLocalBackups, id: \.self) { folderURL in
                        restoreRow(for: folderURL)
                    }
                }
                Section("iCloud 备份") {
                    if sortedExternalBackups.isEmpty {
                        Text(externalBackupFolderList.isEmpty ? "暂无备份" : "没有符合筛选的备份")
                            .foregroundColor(.secondary)
                    }
                    ForEach(sortedExternalBackups, id: \.self) { folderURL in
                        restoreRow(for: folderURL)
                    }
                }
            }
            // 3.8.335：删备份闪退第三修——List 身份绑版本号，
            // 删备份时 +1 强制整体重建、不走 diff，绕过
            // Invalid update 整类问题（见 backupListVersion）。
            .id(backupListVersion)
            // 3.8.668（F-1）：恢复页搜索栏——挂 restoreBackupContent
            // 的 List 上；恢复页是独立 NavigationView，同一页只
            // 有这一个 searchable，不存在双 searchable 抢占。
            // prompt 硬编码中文“搜索备份”，沿用 CZF 新增 UI 先例。
            .searchable(text: $czfBackupSearchText, prompt: "搜索备份")
            // 3.8.694（B2）：搜索后滚列表收键盘——恢复页 List 漏了，
            // 与 23 轮 B2（App 页/源页/插件页/设置页）同款一行；
            // 不碰备份列表身份（backupListVersion 防闪退机制不动）
            // 与恢复逻辑。
            .czfScrollDismissesKeyboard()
            // 第七十二版：单文件备份导入选择器（只认 .zip，即行
            // 左滑「导出为单文件」的产物）。
            .fileImporter(isPresented: $showBackupZipImporter, allowedContentTypes: [UTType.zip]) { result in
                handleBackupZipImport(result)
            }
            // 第七十五版：单文件加密的两个密码 sheet——各挪一个
            // background 叶子、各占一条分支（3.8.588 L120 同因由：
            // 同一视图叠多个弹窗类修饰符会互相抢占）。
            .background(
                EmptyView()
                    .sheet(isPresented: $showBackupExportEncryptSheet) {
                        NavigationView {
                            Form {
                                Section {
                                    SecureField("设置密码", text: $backupExportEncryptPassword)
                                    SecureField("再输一遍密码", text: $backupExportEncryptPasswordConfirm)
                                } header: {
                                    Text("给这份备份设个密码")
                                } footer: {
                                    Text("先把备份打包成一个文件，再用这个密码整体加密。密码只用来加密这一份文件，不会存下来。忘了密码，这份备份就再也解不开了。")
                                }
                                if let backupExportEncryptError {
                                    Section {
                                        Text(backupExportEncryptError)
                                            .foregroundColor(.red)
                                    }
                                }
                            }
                            .navigationTitle("导出加密备份")
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("取消") {
                                        showBackupExportEncryptSheet = false
                                        backupExportEncryptPassword = ""
                                        backupExportEncryptPasswordConfirm = ""
                                        pendingEncryptedExportFolderURL = nil
                                    }
                                }
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("加密导出") {
                                        if backupExportEncryptPassword.isEmpty {
                                            backupExportEncryptError = "密码不能为空"
                                        } else if backupExportEncryptPassword != backupExportEncryptPasswordConfirm {
                                            backupExportEncryptError = "两遍密码不一样"
                                        } else if let folderURL = pendingEncryptedExportFolderURL {
                                            let pw = backupExportEncryptPassword
                                            backupExportEncryptPassword = ""
                                            backupExportEncryptPasswordConfirm = ""
                                            pendingEncryptedExportFolderURL = nil
                                            showBackupExportEncryptSheet = false
                                            Task { await exportBackupAsSingleFileEncrypted(folderURL, password: pw) }
                                        }
                                    }
                                }
                            }
                        }
                    }
            )
            .background(
                EmptyView()
                    .sheet(isPresented: $showBackupImportDecryptSheet) {
                        NavigationView {
                            Form {
                                Section {
                                    SecureField("输入这份备份的密码", text: $backupImportDecryptPassword)
                                } header: {
                                    Text("这是加密备份")
                                } footer: {
                                    Text("输对导出时设的密码才能导入。")
                                }
                                if let backupImportDecryptError {
                                    Section {
                                        Text(backupImportDecryptError)
                                            .foregroundColor(.red)
                                    }
                                }
                            }
                            .navigationTitle("导入加密备份")
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("取消") {
                                        cancelEncryptedBackupImport()
                                    }
                                    .disabled(backupImportDecryptBusy)
                                }
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("解密导入") {
                                        Task { await decryptAndImportEncryptedBackup() }
                                    }
                                    .disabled(backupImportDecryptPassword.isEmpty || backupImportDecryptBusy)
                                }
                            }
                        }
                    }
            )
            .navigationTitle("lc.settings.restoreBackup".loc)
            .onAppear {
                czfDirectCoverAppeared = true
                backupFolderList = backupFolders(fromExternal: false)
                externalBackupFolderList = Self.externalBackupFolderURL() != nil ? backupFolders(fromExternal: true) : []
                lockedBackupNames = Self.lockedBackupNameSet()
                restoreSheetNotice = nil
                refreshBackupSizes()
                // 3.8.668（B-3）：后台拉未下载的 iCloud manifest，
                // 落地后刷新列表、排序/筛选按真 manifest 修正。
                czfPrefetchExternalManifests()
            }
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    // sheet 内操作反馈优先显示（删备份的结果
                    // 在这里交代，不跨层弹外层提示）；无反馈
                    // 时显示备份总占用
                    if let notice = restoreSheetNotice {
                        Text(notice)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else if backupSizes.count == backupFolderList.count + externalBackupFolderList.count && !(backupFolderList.isEmpty && externalBackupFolderList.isEmpty) {
                        Text("本地 \(backupFolderList.count) 个 · iCloud \(externalBackupFolderList.count) 个，共占用 \(backupSizeText(backupSizes.values.reduce(0, +)))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("lc.common.cancel".loc) {
                        // 3.8.366：直进时 body 本身就是恢复页（无盖子），
                        // 取消直接 dismiss 整页回 App 页；正常进页时
                        // 恢复页是盖子，关盖子回数据管理页。
                        if initialSheet == .restore {
                            dismiss()
                        } else {
                            showRestoreSelect = false
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Menu {
                        Button {
                            showSelectBackups = true
                        } label: {
                            Label("选择备份…", systemImage: "checkmark.circle")
                        }
                        Button {
                            presentExportPickerForAll()
                        } label: {
                            Label("一键导出全部", systemImage: "square.and.arrow.up")
                        }
                        // 第七十二版：单文件备份导入（与行左滑的
                        // 「导出为单文件」成对）。
                        Button {
                            showBackupZipImporter = true
                        } label: {
                            Label("从单文件导入…", systemImage: "square.and.arrow.down")
                        }
                        Button(role: .destructive) {
                            showDeleteAllBackupsConfirm = true
                        } label: {
                            Label("一键删除全部", systemImage: "trash")
                        }
                    } label: {
                        Text("全部")
                    }
                }
            }
            // 3.8.588（L120）：同一视图挂 confirmationDialog + .alert，确认框与
            // 弹窗同抢一个槽——删除全部的确认框被单删弹窗盖掉。两个各挪一个
            // background 叶子、各占一条分支；宿主视图上不再留弹窗类修饰符。
            .background(
                EmptyView()
                    .confirmationDialog("确定删除全部备份？", isPresented: $showDeleteAllBackupsConfirm, titleVisibility: .visible) {
                        Button("删除全部", role: .destructive) {
                            // 3.8.900（L572-6）：deleteAllBackups 已是 async（删文件在后台）。
                            Task { await deleteAllBackups() }
                        }
                        Button("lc.common.cancel".loc, role: .cancel) {}
                    } message: {
                        // 3.8.544（L162）：确认数只算真会删的——原来照抄两张列表的总数，锁了的也算进去；锁了的根本不删（deleteAllBackups 跳过并报“已锁定未删”），确认文案先报虚数。只数未锁定的；有锁了的就补一句“已锁定的不会删”（多选删确认框同款写法）。
                        Text("将删除本地 \(backupFolderList.filter { !lockedBackupNames.contains($0.lastPathComponent) }.count) 个 + iCloud \(externalBackupFolderList.filter { !lockedBackupNames.contains($0.lastPathComponent) }.count) 个备份，此操作不可恢复" + ((backupFolderList + externalBackupFolderList).contains { lockedBackupNames.contains($0.lastPathComponent) } ? "，已锁定的不会删" : ""))
                    }
            )
            // 单个删除改用 alert：同页已有两个 confirmationDialog
            // 时确认框会一闪而过（多 dialog 同层抢占）；alert
            // 在 sheet 内是唯一弹窗，不抢占
            // 3.8.588（L120）：单删确认也挪叶子（见上）。
            .background(
                EmptyView()
                    .alert("确定删除这个备份？", isPresented: $showDeleteBackupConfirm) {
                        Button("删除", role: .destructive) {
                            let url = pendingDeleteBackupURL
                            pendingDeleteBackupURL = nil
                            // 闪退修（325 没盖住这条：单删仍崩 Invalid update
                            // section 3，7→7、删 1 个）：325 只修了
                            // deleteBackup 里的数据源（从磁盘重载），但
                            // 没修执行时机——alert 确认按钮里同步改
                            // backupFolderList，List 的 diff 与 alert
                            // 消失合并成一次更新，UICollectionView 拿
                            // 到“删了 1 个”却看到数据源还是 7 条，直接
                            // 崩。挪到下一轮 runloop：alert 先消失，
                            // 列表再单独更新 7→6，两次干净更新，不再合并。
                            if let url {
                                DispatchQueue.main.async {
                                    // 3.8.900（L572-6）：deleteBackup 已是 async（删文件在后台）；下一轮 runloop 的 deferral 不动，只在里面包一层 Task。
                                    Task { await deleteBackup(at: url) }
                                }
                            }
                        }
                        Button("lc.common.cancel".loc, role: .cancel) {
                            pendingDeleteBackupURL = nil
                        }
                    } message: {
                        // 3.8.307：写清本地 + iCloud 份一起删（306
                        // 起单删就两边都清，文案不写用户以为只删一边）
                        Text("将删除备份「\(pendingDeleteBackupURL?.lastPathComponent ?? "")」（本地 + iCloud 份一起删），此操作不可恢复")
                    }
            )
            // iCloud 未设时在 sheet 内直接选文件夹：选完
            // 刷新 iCloud 列表 + 体积，不用关 sheet 重进
            .sheet(isPresented: $showRestoreSheetFolderPicker) {
                FolderPickerView { url in
                    saveExternalBackupFolder(url)
                    externalBackupFolderList = backupFolders(fromExternal: true)
                    // 3.8.548（L192）：恢复 sheet 内换外部文件夹也 +1——
                    // 删备份三路都 +1 逼 List 整体重建（3.8.335），只剩
                    // 这里换文件夹时直接改 externalBackupFolderList、
                    // 走 diff；iCloud 目录枚举滞后/残留时 diff 会像
                    // 334 那样数对不上、Invalid update 闪退。onAppear
                    // 那路不用 +1（sheet 还没挂上、没有 diff 可算）。
                    backupListVersion += 1
                    refreshBackupSizes()
                }
            }
            // v216：恢复前备份清单预览（恢复 sheet 内再叠一层
            // sheet；“恢复”走恢复行同一条路：关预览、关恢复
            // sheet、设 pendingRestoreURL、弹 scope 弹窗）
            // 3.8.340：预览也改真全屏——339 只改了恢复选页，
            // 预览还是半屏 sheet，用户 16:38 截图实证：预览
            // 顶上露一截、底下恢复页从缝里透出来，看着还是
            // “俩个页面”。预览左上角已有“取消”按钮。
            .fullScreenCover(isPresented: $showBackupPreview) {
                NavigationView {
                    Group {
                        if previewLoading && previewItems.isEmpty {
                            VStack(spacing: LCTheme.Spacing.m) {
                                ProgressView()
                                Text("正在加载清单…")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            List {
                                ForEach(previewItems, id: \.folderName) { item in
                                    previewRow(for: item)
                                }
                            }
                        }
                    }
                    .navigationTitle("备份清单预览")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showBackupPreview = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            // 3.8.404：范围选择独立成页——NavigationLink
                            // 推入 CZFScopeChoiceView，选完 pop 回来。
                            NavigationLink {
                                CZFScopeChoiceView(
                                    isBackup: false,
                                    apps: [],
                                    restoreAll: false,
                                    restoreURL: previewFolderURL,
                                    restoreFolders: [],
                                    isDirectEntry: false,
                                    onChoose: { loginOnly in
                                        if let url = self.previewFolderURL {
                                            self.pendingRestoreURL = url
                                            self.pendingRestoreAll = false
                                            self.doRestoreScope(loginOnly: loginOnly)
                                        }
                                    }
                                )
                            } label: {
                                Text("恢复")
                            }
                            .disabled(previewFolderURL == nil)
                        }
                    }
                }
            }
            // 选择性多选（3.8.283：选择备份双动作）：恢复
            // sheet 内再叠一层 sheet（与文件夹 picker、清
            // 单预览同款嵌套，不关恢复 sheet；“删除”先弹
            // 自己的确认框再删，锁了的跳过并报数；“恢复”
            // 走范围弹窗，一键恢复全部已挪到列表顶部单独一行）
            // 3.8.340：多选页也改真全屏（同预览的修法，半屏
            // sheet 顶上露缝、底下恢复页透出来就是“俩个页面”）。
            .fullScreenCover(isPresented: $showSelectBackups) {
                NavigationView {
                    List {
                        if selectBackupFolders.isEmpty {
                            Text("暂无备份")
                                .foregroundColor(.secondary)
                        }
                        ForEach(selectBackupFolders, id: \.self) { folderURL in
                            HStack {
                                VStack(alignment: .leading) {
                                    HStack(spacing: LCTheme.Spacing.xs) {
                                        Text(folderURL.lastPathComponent)
                                            .font(.headline)
                                        // 3.8.281：锁了的备份挂 🔒
                                        if lockedBackupNames.contains(folderURL.lastPathComponent) {
                                            Image(systemName: "lock.fill")
                                                .font(.caption)
                                                .foregroundColor(.orange)
                                                // 无障碍：纯图标状态徽标补标签，
                                                // 文案沿用本页正文的“已锁定”说法。
                                                .accessibilityLabel("已锁定")
                                        }
                                    }
                                    Text("\(backupDateText(for: folderURL)) · \(backupSizeLabel(for: folderURL))\(Self.backupScopeBadge(folderURL))\(Self.czfBackupUUIDSuffix(for: folderURL))")
                                        .font(.caption)
                                        .foregroundColor(.gray)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: selectedBackupFolderURLs.contains(folderURL) ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(LCThemeColor.accent)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if selectedBackupFolderURLs.contains(folderURL) {
                                    selectedBackupFolderURLs.remove(folderURL)
                                } else {
                                    selectedBackupFolderURLs.insert(folderURL)
                                }
                            }
                        }
                    }
                    .navigationTitle("选择备份")
                    .navigationBarTitleDisplayMode(.inline)
                    .onAppear {
                        selectBackupFolders = mergedBackupFolders()
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("lc.common.cancel".loc) { showSelectBackups = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            // 3.8.283：选择备份双动作（用户纠正 282 的
                            // 单删）：勾中了既能删也能恢复——删除先确认
                            // 再删（锁了的跳过并报数），恢复走范围弹窗
                            HStack {
                                Button(allSelectBackupsSelected ? "取消全选" : "全选") {
                                    if allSelectBackupsSelected {
                                        selectedBackupFolderURLs.removeAll()
                                    } else {
                                        selectedBackupFolderURLs = Set(selectBackupFolders)
                                    }
                                }
                                HStack {
                                    Button("删除", role: .destructive) {
                                        showDeleteMultiSelectConfirm = true
                                    }
                                    // 3.8.404：范围选择独立成页——
                                    // NavigationLink 推入 CZFScopeChoiceView。
                                    NavigationLink {
                                        CZFScopeChoiceView(
                                            isBackup: false,
                                            apps: [],
                                            restoreAll: false,
                                            restoreURL: nil,
                                            restoreFolders: selectBackupFolders.filter { selectedBackupFolderURLs.contains($0) },
                                            isDirectEntry: false,
                                            onChoose: { loginOnly in
                                                self.pendingRestoreFolders = selectBackupFolders.filter { selectedBackupFolderURLs.contains($0) }
                                                self.pendingRestoreAll = false
                                                self.pendingRestoreURL = nil
                                                self.doRestoreScope(loginOnly: loginOnly)
                                            }
                                        )
                                    } label: {
                                        Text("恢复")
                                    }
                                }
                                .disabled(selectBackupFolders.filter { selectedBackupFolderURLs.contains($0) }.isEmpty)
                            }
                        }
                    }
                    // 3.8.282：多选删备份的确认框（挂在选择备份 sheet 里，
                    // 才能盖在它上面弹；已锁定的不会删，文案里先说清）
                    .alert("确定删除所选备份？", isPresented: $showDeleteMultiSelectConfirm) {
                        Button("删除", role: .destructive) {
                            // 3.8.900（L572-6）：deleteSelectedBackups 已是 async（删文件在后台）。
                            Task { await deleteSelectedBackups() }
                        }
                        Button("lc.common.cancel".loc, role: .cancel) {}
                    } message: {
                        // 3.8.307：写清本地 + iCloud 份一起删
                        //（306 起多选删就两边都清，文案不写
                        // 用户以为只删一边）
                        // 3.8.544（L162）：确认数只算真会删的——原来 N 是勾选总数，锁了的也算进去；锁了的根本不删（deleteSelectedBackups 跳过并报数），文案一边说“将删除 N 个”一边说“已锁定的不会删”，自相矛盾。只数未锁定的。
                        Text("将删除所选的 \(selectBackupFolders.filter { selectedBackupFolderURLs.contains($0) && !lockedBackupNames.contains($0.lastPathComponent) }.count) 个备份（本地 + iCloud 份一起删），已锁定的不会删，此操作不可恢复")
                    }
                }
            }
        }
        // 3.8.317：用户 21:54 截图——从面板图标打开恢复时，内层
        // 恢复 sheet 顶部短一截（外层 sheet 还在呈现动画里就
        // 弹了内层，按未落定的容器布局）。改大号定额，强制满高。
        // 3.8.317 修复：直接调 .presentationDetents 编不过
        //（构建 #364 唯一红字，部署目标 15.0），走包了
        // #available 的 czfPresentationDetentsLarge。
        .czfPresentationDetentsLarge()
    }

    var body: some View {
        // 3.8.366：恢复页直进只弹一次——initialSheet == .restore 时
        // body 直接就是恢复页（restoreBackupContent），不再先 present
        // 数据管理壳、再盖 fullScreenCover；点一次只弹一页，
        // 点取消直接 dismiss 回 App 页。正常进页仍走下面的 Form。
        if initialSheet == .restore {
            restoreBackupContent
                .onAppear { onAppearFunc() }
                // 3.8.588（L120）：直进恢复分支也挂两个 .alert，错误弹窗被成功弹窗盖掉——
                // 恢复失败静默无提示。两个弹窗各挪一个 background 叶子（见 Form 根链同款）。
                .background(
                    EmptyView()
                        .alert("lc.common.error".loc, isPresented: $errorShow){
                            // v216：恢复后“无可恢复数据”的文件夹，在结果弹窗里
                            // 直接给打开按钮（点过就清空，不漏到下一次无关弹窗）。
                            // 为空时 builder 仍为空，走默认“好”按钮，行为不变。
                            if !pendingNoDataFolders.isEmpty {
                                ForEach(pendingNoDataFolders) { entry in
                                    Button("在文件 App 里打开「\(entry.name)」") {
                                        openFolderInFiles(entry.folder)
                                        pendingNoDataFolders = []
                                    }
                                }
                                Button("好", role: .cancel) {
                                    pendingNoDataFolders = []
                                }
                            }
                        } message: {
                            Text(errorInfo)
                        }
                )
                // 3.8.588（L120）：成功弹窗也挪叶子（见 Form 根链同款）。
                .background(
                    EmptyView()
                        .alert("lc.common.success".loc, isPresented: $successShow){
                            if !pendingNoDataFolders.isEmpty {
                                ForEach(pendingNoDataFolders) { entry in
                                    Button("在文件 App 里打开「\(entry.name)」") {
                                        openFolderInFiles(entry.folder)
                                        pendingNoDataFolders = []
                                    }
                                }
                                Button("好", role: .cancel) {
                                    pendingNoDataFolders = []
                                }
                            }
                        } message: {
                            Text(successInfo)
                        }
                )
        } else if czfDirectScopeOpen {
            // 3.8.404：直进备份直接返回范围选页（与 366 的 .restore
            // 直返 restoreBackupContent 同款）——不再先 present
            // 数据管理壳、再等 UIKit 弹窗；选页本身就是内容，选完
            // 置 czfScopeChosen，由直进收尾机制 0.3 秒后关页。
            CZFScopeChoiceView(
                isBackup: true,
                apps: czfDirectScopeApps,
                restoreAll: false,
                restoreURL: nil,
                restoreFolders: [],
                isDirectEntry: true,
                onChoose: { loginOnly in
                    self.pendingBackupApps = self.czfDirectScopeApps
                    self.czfScopeChosen = true
                    self.doBackupScope(loginOnly: loginOnly)
                    // 3.8.408：选完直接调收尾——Form 分支上的
                    // .onChange(of: czfScopeChosen) 在直进时还不存在
                    // （body 直返选页、Form 根本没渲染），选完翻回
                    // Form 时值已是 true、不会再触发；不调这一句，
                    // didApplyInitialSheet 即便为 true 也没人关 sheet。
                    self.czfDismissIfDirectEntryDone()
                }
            )
            // 3.8.408：直进选页出现即置 didApplyInitialSheet——
            // onAppearFunc 只挂在 .restore 分支与 Form 分支，直进
            // 时根本不跑；不置这一位，收尾函数的 guard 永远提前返回。
            .onAppear { self.didApplyInitialSheet = true }
        } else {
        // 3.8.408：删 CZFNavWrap——NavigationStack 嵌在 NavigationView
        // 里是未定义行为，设置页“备份全部”的 NavigationLink 被它吞了
        // （点一下什么都不出，用户 404/406 真机报）。三路入口（设置页
        // NavigationLink、坞 sheet、App 列表 NavigationLink）与各 sheet
        // 内页（预览/多选/备份选页/恢复页）都已有 NavigationView 祖先，
        // Form 直接放，不再包导航容器。
        Form {
            // 3.8.404：面板直进范围框已独立成页 CZFScopeChoiceView
            //（body 直返，见 czfDirectScopeOpen），此页内选框删除。
            // #20：储存总览已拆成独立文件 LCStorageOverviewSection
            LCStorageOverviewSection()

            Section {
                Button {
                    exportCZFSettings()
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "square.and.arrow.up", color: LCThemeColor.accent)
                        Text("导出设置")
                    }
                }
                Button {
                    showSettingsImporter = true
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "square.and.arrow.down", color: .green)
                        Text("导入设置")
                    }
                }
                // 第六十九版：加密导出入口——sheet 挂在按钮自身上，
                // 避开与本 Section 已有 .sheet/.fileImporter 同视图叠加。
                Button {
                    exportEncryptPassword = ""
                    exportEncryptPasswordConfirm = ""
                    exportEncryptError = nil
                    showExportEncryptSheet = true
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "lock.square", color: .orange)
                        Text("导出设置（加密）")
                    }
                }
                .sheet(isPresented: $showExportEncryptSheet) {
                    NavigationView {
                        Form {
                            Section {
                                SecureField("设置密码", text: $exportEncryptPassword)
                                SecureField("再输一遍密码", text: $exportEncryptPasswordConfirm)
                            } header: {
                                Text("给这份设置备份设个密码")
                            } footer: {
                                Text("密码只用来加密这一份文件，不会存下来。忘了密码，这份备份就再也解不开了。")
                            }
                            if let exportEncryptError {
                                Section {
                                    Text(exportEncryptError)
                                        .foregroundColor(.red)
                                }
                            }
                        }
                        .navigationTitle("导出加密备份")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("取消") {
                                    showExportEncryptSheet = false
                                    exportEncryptPassword = ""
                                    exportEncryptPasswordConfirm = ""
                                }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("加密导出") {
                                    if exportEncryptPassword.isEmpty {
                                        exportEncryptError = "密码不能为空"
                                    } else if exportEncryptPassword != exportEncryptPasswordConfirm {
                                        exportEncryptError = "两遍密码不一样"
                                    } else {
                                        let pw = exportEncryptPassword
                                        exportEncryptPassword = ""
                                        exportEncryptPasswordConfirm = ""
                                        showExportEncryptSheet = false
                                        exportCZFSettingsEncrypted(password: pw)
                                    }
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("设置备份")
            } footer: {
                Text("把节点列表、每个 App 的 VPN 标记、窗口位置、手势灵敏度等 CZF 设置，连同 App 排序、固定区图标顺序与快捷行图标顺序、定时备份/定时清理设置、已添加源，一起打包成一个 JSON 文件（CZFSettingsBackup.json）。点「导出设置」直接存：本地文稿根目录一份，你在下面选的备份文件夹里自动也一份；改了 App 排序、每次备份 App 时那份都会自动刷新。换机或重装后导入即可恢复；App 排序与固定区顺序导入后直接生效，其余设置重启 LiveContainer 后生效。想多一层保护可用「导出设置（加密）」：同一份设置用你设的密码加密存成 CZFSettingsBackup-加密.json，「导入设置」选它时会先让你输密码；密码忘了谁也解不开。")
            }
            .fileImporter(isPresented: $showSettingsImporter, allowedContentTypes: [UTType.json]) { result in
                switch result {
                case .success(let url):
                    Task { await importCZFSettings(from: url) }
                case .failure(let error):
                    // 第十八版（导入失败细分）：选择器失败原因走
                    // czfFriendlyError 分类（文件不存在等给人话，
                    // 余者仍是原 localizedDescription）；只改呈现。
                    settingsTransferMessage = "导入失败：\(LCUtils.czfFriendlyError(error))"
                    showSettingsTransferAlert = true
                }
            }
            .alert("设置备份", isPresented: $showSettingsTransferAlert) {
                Button("lc.common.ok".loc) {}
            } message: {
                Text(settingsTransferMessage ?? "")
            }
            // 第六十九版：导入选到加密备份时的密码 sheet（拦截点在
            // importCZFSettings）。密码不对留在 sheet 里重试。
            .sheet(isPresented: $showImportDecryptSheet) {
                NavigationView {
                    Form {
                        Section {
                            SecureField("输入这份备份的密码", text: $importDecryptPassword)
                        } header: {
                            Text("这是加密备份")
                        } footer: {
                            Text("输对导出时设的密码才能导入。")
                        }
                        if let importDecryptError {
                            Section {
                                Text(importDecryptError)
                                    .foregroundColor(.red)
                            }
                        }
                    }
                    .navigationTitle("导入加密备份")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") {
                                showImportDecryptSheet = false
                                pendingEncryptedEnvelope = nil
                                importDecryptPassword = ""
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("解密导入") {
                                decryptAndImportEncryptedSettings()
                            }
                            .disabled(importDecryptPassword.isEmpty)
                        }
                    }
                }
            }

            Section {
                if sharedModel.multiLCStatus != 2 {
                    Button {
                        moveAppGroupFolderFromPrivateToAppGroup()
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "tray.and.arrow.up.fill", color: LCThemeColor.accent)
                            Text("lc.settings.appGroupPrivateToShare".loc)
                        }
                    }
                    Button {
                        moveAppGroupFolderFromAppGroupToPrivate()
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "tray.and.arrow.down.fill", color: .green)
                            Text("lc.settings.appGroupShareToPrivate".loc)
                        }
                    }

                    Button {
                        Task { await moveDanglingFolders() }
                    } label: {
                        HStack {
                            LCSettingsIcon(systemName: "folder.fill", color: .orange)
                            Text("lc.settings.moveDanglingFolderOut".loc)
                        }
                    }
                }
                // 3.8.281：清理按钮收进可收起的“清理”组（平时只占一行）。
                DisclosureGroup("清理", isExpanded: $cleanupSectionExpanded) {
                    if sharedModel.multiLCStatus != 2 {
                        Button(role:.destructive) {
                            Task { await cleanUpUnusedFolders() }
                        } label: {
                            HStack {
                                LCSettingsIcon(systemName: "trash", color: .red)
                                Text("lc.settings.cleanDataFolder".loc)
                            }
                        }
                    }

                Button(role:.destructive) {
                    Task { await czfCleanOrphanBackups() }
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "trash", color: .red)
                        Text("清理无主备份")
                    }
                }

                Button(role:.destructive) {
                    Task { await removeKeyChain() }
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "key.fill", color: .orange)
                        Text("lc.settings.cleanKeychain".loc)
                    }
                }

                Button(role:.destructive) {
                    Task { await clearTemporaryFiles() }
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "doc.fill", color: .gray)
                        Text("lc.settings.cleanTmp".loc)
                    }
                }
                
                Button(role:.destructive) {
                    Task { await clearCacheFiles() }
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "externaldrive.fill", color: LCThemeColor.accent)
                        Text("lc.settings.cleanCaches".loc) 
                    }
                }
                }

            }

            Section(header: Text("lc.settings.backupRestore".loc)) {
                if let progress = backupRestoreProgress {
                    HStack(spacing: LCTheme.Spacing.s) {
                        ProgressView()
                        Text(progress)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                // 备份/恢复进行中禁用入口：跑一半再点一个会并发
                // 跑两份，备份互相覆盖、恢复互相抢容器；进度条
                // 在上面走着时入口全灰，跑完自动恢复。
                // 3.8.404：范围选择独立成页——NavigationLink 推入
                // CZFScopeChoiceView（选完 pop 回来，不再在按钮
                // 下面长内联选框）。
                NavigationLink {
                    CZFScopeChoiceView(
                        isBackup: true,
                        apps: sharedModel.apps + sharedModel.hiddenApps,
                        restoreAll: false,
                        restoreURL: nil,
                        restoreFolders: [],
                        isDirectEntry: false,
                        onChoose: { loginOnly in
                            self.pendingBackupApps = sharedModel.apps + sharedModel.hiddenApps
                            self.doBackupScope(loginOnly: loginOnly)
                        }
                    )
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "doc.on.doc", color: LCThemeColor.accent)
                        Text("lc.settings.backupAll".loc)
                    }
                }
                // 3.8.682（F3）：长按按上次范围直接备份——上次范围已持久
                // 化（lastBackupLoginOnly，见 :4314），不用每次先进选页
                // 再点一次；没选过时不显示该项；进行中禁用同款。
                .contextMenu {
                    if let lastLoginOnly = LCDataManagementView.lastBackupLoginOnly {
                        Button("按上次范围直接备份") {
                            self.pendingBackupApps = sharedModel.apps + sharedModel.hiddenApps
                            self.doBackupScope(loginOnly: lastLoginOnly)
                        }
                        .disabled(backupRestoreProgress != nil)
                    }
                }
                .disabled(backupRestoreProgress != nil)
                Button {
                    showBackupSelect = true
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "checkmark.circle.fill", color: .green)
                        Text("lc.settings.backupSelected".loc)
                    }
                }
                .disabled(backupRestoreProgress != nil)
                Button {
                    loadScheduleSettings()
                    showScheduleBackup = true
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "clock.fill", color: .orange)
                        Text("定时备份")
                        Spacer()
                        if scheduleEnabled {
                            Text(String(format: "%02d:%02d", scheduleHour, scheduleMinute))
                                .foregroundColor(.secondary)
                                .font(.caption)
                        }
                    }
                }
                Button {
                    // 恢复合一：直接开 sheet，本地 + iCloud 同屏，
                    // 不再先弹“选哪个文件夹”
                    showRestoreSelect = true
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "arrow.clockwise", color: .green)
                        Text("lc.settings.restoreBackup".loc)
                    }
                }
                .disabled(backupRestoreProgress != nil)
            }
            // 3.8.281：换机迁移向导搬进恢复 sheet 里（备份组只留 4 行）；
            // 向导 sheet 挂在组上，入口在恢复 sheet 内。
            .sheet(isPresented: $showMigrationWizard) {
                migrationWizardView
                    .interactiveDismissDisabled(migrationRunning)
            }
            
            Section {
                Button {
                    Task {
                        await clearIconCache()
                        // 3.8.682（B2）：清完给回执——此前清完即 return，
                        // 界面纹丝不动；走同页 :824 同款 success alert。
                        // 按钮 Task 是裸 Task，@State 回主线程再写。
                        await MainActor.run {
                            successInfo = "图标缓存已清除"
                            successShow = true
                        }
                    }
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "photo.fill", color: .purple)
                        Text("lc.settings.clearIconCache".loc)
                    }
                }
                Button {
                    cacheScheduleEnabled = UserDefaults.standard.bool(forKey: "LCScheduleCacheEnabled")
                    cacheScheduleHour = UserDefaults.standard.integer(forKey: "LCScheduleCacheHour")
                    cacheScheduleMinute = UserDefaults.standard.integer(forKey: "LCScheduleCacheMinute")
                    if UserDefaults.standard.object(forKey: "LCScheduleCacheHour") == nil {
                        cacheScheduleHour = 3
                        cacheScheduleMinute = 0
                        // 3.8.355：与定时备份同款——默认时间写回，
                        // 免得静默判断读到缺键的 0:00 当天立刻清一次。
                        UserDefaults.standard.set(cacheScheduleHour, forKey: "LCScheduleCacheHour")
                        UserDefaults.standard.set(cacheScheduleMinute, forKey: "LCScheduleCacheMinute")
                    }
                    showScheduleCache = true
                } label: {
                    HStack {
                        LCSettingsIcon(systemName: "clock.fill", color: .orange)
                        Text("定时清理缓存")
                        Spacer()
                        if cacheScheduleEnabled {
                            Text(String(format: "%02d:%02d", cacheScheduleHour, cacheScheduleMinute))
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            
            Section {
                // 3.8.281：路径行收进可收起的“存储位置”组（平时只占一行）。
                DisclosureGroup("存储位置", isExpanded: $storageLocationExpanded) {
                    ForEach(folderPaths, id:\.desc) { path in
                    HStack(spacing: 10) {
                        Text(path.desc)
                        Spacer()
                        if filzaInstalled {
                            Button {
                                openInFilza(path: path.path)
                            } label: {
                                Text("Filza")
                            }
                            .buttonStyle(.bordered)
                        }
                        Button {
                            copy(text: path.path.path)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                }
            }
        }
        // 3.8.337：直进时本页只是空壳——标题留空、导航栏藏掉、
        // 内容透明，内层页没弹出来之前用户只看到一张白纸，不
        // 会看到数据管理列表（“别弹窗俩个出来”）。正常进页时
        // initialSheet 为 nil，三行全按原样。
        // 3.8.343：opacity 不能写死 initialSheet != nil 就 0——
        // 内层页/范围选页万一没出来（342 实证：.backupAll
        // 只走范围选页，init 不开页），用户就永远卡在一张白纸上。改成只在
        // 内层页或范围框真的开着时才藏本页；都没开时显示本
        // 页内容（再由 czfDismissIfDirectEntryDone 关页回
        // App 页），永不白纸。
        // 3.8.345：上面这套 opacity 是白顶的根因——视频实证
        // （2026-11-07 19:12）：恢复页/备份选页打开时顶部
        // 先白一大块、约 1 秒后才正常。盖子是 fullScreenCover
        // 本来就不透明，盖上后本页自然被遮住，根本不需要
        // opacity 藏；opacity 一置 0，盖子上滑动画还没盖到
        // 顶部时，顶部露出的就是透明本页后面的白底。删掉
        // opacity，动画过程里用户看到的是本页内容（正常），
        // 盖子盖满后本页自然被遮；盖子关掉后本页恢复可见，
        // 再由 czfDismissIfDirectEntryDone 关页回 App 页。
        .navigationTitle(initialSheet == nil ? "lc.settings.dataManagement".loc : "")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(initialSheet != nil)
        // 3.8.588（L120）：同一视图挂六个 .alert 只有最后一个（清缓存）生效——
        // SwiftUI 同一分支只认最外层一个弹窗（sarunw 实证）。错误/成功结果弹窗、
        // 清数据夹/清钥匙串/清临时文件三路确认全被盖掉：备份/恢复完结果弹窗
        // 从来没弹过（用户 2026-11-11 原话），三路清确认的 open() 永远等不到
        // close、点了清理没反应。六个弹窗各挪一个 background 叶子、各占一条
        // 分支，宿主 Form 上不再留 .alert；触发点、按钮、AlertHelper 一字不动。
        .background(
            EmptyView()
                .alert("lc.common.error".loc, isPresented: $errorShow){
                    // v216：恢复后“无可恢复数据”的文件夹，在结果弹窗里
                    // 直接给打开按钮（点过就清空，不漏到下一次无关弹窗）。
                    // 为空时 builder 仍为空，走默认“好”按钮，行为不变。
                    if !pendingNoDataFolders.isEmpty {
                        ForEach(pendingNoDataFolders) { entry in
                            Button("在文件 App 里打开「\(entry.name)」") {
                                openFolderInFiles(entry.folder)
                                pendingNoDataFolders = []
                            }
                        }
                        Button("好", role: .cancel) {
                            pendingNoDataFolders = []
                        }
                    }
                } message: {
                    Text(errorInfo)
                }
        )
        // 3.8.588（L120）：成功弹窗也挪叶子（见上）。
        .background(
            EmptyView()
                .alert("lc.common.success".loc, isPresented: $successShow){
                    if !pendingNoDataFolders.isEmpty {
                        ForEach(pendingNoDataFolders) { entry in
                            Button("在文件 App 里打开「\(entry.name)」") {
                                openFolderInFiles(entry.folder)
                                pendingNoDataFolders = []
                            }
                        }
                        Button("好", role: .cancel) {
                            pendingNoDataFolders = []
                        }
                    }
                } message: {
                    Text(successInfo)
                }
        )
        // 3.8.588（L120）：清数据夹确认也挪叶子（见上）。
        .background(
            EmptyView()
                .alert("lc.settings.cleanDataFolder".loc, isPresented: $appFolderRemovalAlert.show) {
                    if folderRemoveCount > 0 {
                        Button(role: .destructive) {
                            appFolderRemovalAlert.close(result: true)
                        } label: {
                            Text("lc.common.delete".loc)
                        }
                    }

                    Button("lc.common.cancel".loc, role: .cancel) {
                        appFolderRemovalAlert.close(result: false)
                    }
                } message: {
                    if folderRemoveCount > 0 {
                        Text("lc.settings.cleanDataFolderConfirm %lld".localizeWithFormat(folderRemoveCount))
                    } else {
                        Text("lc.settings.noDataFolderToClean".loc)
                    }

                }
        )
        // 3.8.734（F-3）：清理无主备份确认也挪叶子（同款，见上）。
        .background(
            EmptyView()
                .alert("清理无主备份", isPresented: $czfOrphanCleanupAlert.show) {
                    if czfOrphanBackupCount > 0 {
                        Button(role: .destructive) {
                            czfOrphanCleanupAlert.close(result: true)
                        } label: {
                            Text("lc.common.delete".loc)
                        }
                    }

                    Button("lc.common.cancel".loc, role: .cancel) {
                        czfOrphanCleanupAlert.close(result: false)
                    }
                } message: {
                    if czfOrphanBackupCount > 0 {
                        Text("将删除 \(czfOrphanBackupCount) 个无主备份（本地 + iCloud 份一起删），此操作不可恢复" + (czfOrphanLockedSkipped > 0 ? "，\(czfOrphanLockedSkipped) 个已锁定不会删" : ""))
                    } else {
                        Text("没有无主备份" + (czfOrphanLockedSkipped > 0 ? "（\(czfOrphanLockedSkipped) 个已锁定未删）" : ""))
                    }
                }
        )
        // 3.8.588（L120）：清钥匙串确认也挪叶子（见上）。
        .background(
            EmptyView()
                .alert("lc.settings.cleanKeychain".loc, isPresented: $keyChainRemovalAlert.show) {
                    Button(role: .destructive) {
                        keyChainRemovalAlert.close(result: true)
                    } label: {
                        Text("lc.common.delete".loc)
                    }

                    Button("lc.common.cancel".loc, role: .cancel) {
                        keyChainRemovalAlert.close(result: false)
                    }
                } message: {
                    Text("lc.settings.cleanKeychainDesc".loc)
                }
        )
        // 3.8.588（L120）：清临时文件确认也挪叶子（见上）。
        .background(
            EmptyView()
                .alert("lc.settings.cleanTmp".loc, isPresented: $tmpRemovalAlert.show) {
                    Button(role: .destructive) {
                        tmpRemovalAlert.close(result: true)
                    } label: {
                        Text("lc.common.delete".loc)
                    }

                    Button("lc.common.cancel".loc, role: .cancel) {
                        tmpRemovalAlert.close(result: false)
                    }
                } message: {
                    Text("lc.settings.cleanTmpConfirm".loc)
                }
        )
        // 3.8.588（L120）：清缓存确认也挪叶子（见上）。
        .background(
            EmptyView()
                .alert("lc.settings.cleanCaches".loc, isPresented: $cacheRemovalAlert.show) {
            Button(role: .destructive) {
                cacheRemovalAlert.close(result: true)
            } label: {
                Text("lc.common.delete".loc)
            }

            Button("lc.common.cancel".loc, role: .cancel) {
                cacheRemovalAlert.close(result: false)
            }
        } message: {
            Text("lc.settings.cleanCacheConfirm".loc)
        }
        )

        .onAppear {
            onAppearFunc()
        }
        // 3.8.337：直进收尾——五路内层页/弹窗任一关上时都查一遍
        // 是不是全关了，全关了本页也关（见 czfDismissIfDirectEntryDone）。
        .onChange(of: showRestoreSelect) { _ in czfDismissIfDirectEntryDone() }
        .onChange(of: showBackupSelect) { _ in czfDismissIfDirectEntryDone() }
        .onChange(of: showScheduleBackup) { _ in czfDismissIfDirectEntryDone() }
        // 3.8.404：范围选择独立成页——直进范围选完置
        // czfScopeChosen，收尾靠它触发（旧 dialog 位已删）。
        .onChange(of: czfScopeChosen) { _ in czfDismissIfDirectEntryDone() }
        // 12：备份结果弹窗点掉（successShow/errorShow 由
        // true 变 false）时也查一遍——直进备份跑完后结果弹着，
        // 收尾被 guard 拦住，用户点掉弹窗后才轮到关页。
        .onChange(of: successShow) { _ in czfDismissIfDirectEntryDone() }
        .onChange(of: errorShow) { _ in czfDismissIfDirectEntryDone() }
        // 真全屏：325 的 sheet + large detent 顶上仍留一条缝——
        // sheet 的 large 本来就不是全屏，顶边留边距+圆角，底下
        // 的设置页总从缝里露出来，detent 再调也盖不住（系统
        // sheet 帧自带顶边距，公开 API 去不掉）。改 fullScreenCover
        // 顶满整屏；代价是没了下滑关闭手势，所以左上角补一个
        // “取消”按钮（没它用户改主意就关不掉面板了）。内容、
        // 备份按钮流程一字不动。范围框 3.8.340 起改 .alert
        // （见上面），不再是挂父视图的 confirmationDialog。
        .fullScreenCover(isPresented: $showBackupSelect) {
            NavigationView {
                List(sharedModel.apps + sharedModel.hiddenApps, id: \.self) { app in
                    HStack {
                        Text(app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? "Unknown")
                        Spacer()
                        Image(systemName: backupSelectedIDs.contains(Self.instanceKey(for: app)) ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(LCThemeColor.accent)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        let key = Self.instanceKey(for: app)
                        if backupSelectedIDs.contains(key) {
                            backupSelectedIDs.remove(key)
                        } else {
                            backupSelectedIDs.insert(key)
                        }
                    }
                }
                .onAppear { czfDirectCoverAppeared = true }
                .navigationTitle("lc.settings.backupSelected".loc)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("lc.common.cancel".loc) {
                            showBackupSelect = false
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        HStack {
                            Button(allBackupSelected ? "取消全选" : "全选") {
                                if allBackupSelected {
                                    backupSelectedIDs.removeAll()
                                } else {
                                    backupSelectedIDs = Set((sharedModel.apps + sharedModel.hiddenApps).map { Self.instanceKey(for: $0) })
                                }
                            }
                            // 3.8.404：范围选择独立成页——NavigationLink
                            // 推入 CZFScopeChoiceView，选完 pop 回来；
                            // doBackupScope 仍关选页（见其本体）。
                            NavigationLink {
                                CZFScopeChoiceView(
                                    isBackup: true,
                                    apps: (sharedModel.apps + sharedModel.hiddenApps).filter {
                                        backupSelectedIDs.contains(Self.instanceKey(for: $0))
                                    },
                                    restoreAll: false,
                                    restoreURL: nil,
                                    restoreFolders: [],
                                    isDirectEntry: false,
                                    onChoose: { loginOnly in
                                        self.pendingBackupApps = (sharedModel.apps + sharedModel.hiddenApps).filter {
                                            backupSelectedIDs.contains(Self.instanceKey(for: $0))
                                        }
                                        self.doBackupScope(loginOnly: loginOnly)
                                    }
                                )
                            } label: {
                                Text("lc.settings.backup".loc)
                            }
                            // 零勾选禁用确认：以前零勾选也能走完还报
                            // 成功（空跑一趟）；现在没勾就不让点。
                            .disabled(backupSelectedIDs.isEmpty)
                        }
                    }
                }
            }
        }
        // 3.8.339：恢复页改真全屏——原来是半屏 sheet，直进时
        // 顶上露一截空白壳（数据管理页 opacity 0），用户看
        // 着就是“俩个页面”（用户 16:07 报）。备份选页 329
        // 起就是全屏，恢复页跟它一致；左上角已有“取消”按钮。
        .fullScreenCover(isPresented: $showRestoreSelect) {
            restoreBackupContent
        }
        .sheet(isPresented: $showScheduleBackup) {
            NavigationView {
                Form {
                    Section {
                        Toggle("启用定时备份", isOn: $scheduleEnabled)
                    }
                    // 3.8.306：定时备份失败别静默——上次失败记在
                    // LCScheduleBackupLastFailure，打开这页就看得见。
                    if let lastFailure = UserDefaults.standard.string(forKey: "LCScheduleBackupLastFailure") {
                        Section {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.red)
                                Text("上次定时备份失败：\(lastFailure)")
                                    .font(.caption)
                                    .foregroundColor(.red)
                            }
                        }
                    }
                    Section(header: Text("备份范围")) {
                        Picker("范围", selection: $scheduleKeychainOnly) {
                            Text("完整（数据 + 登录态）").tag(false)
                            Text("只备份登录态").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                    Section(header: Text("备份时间（每天）")) {
                        HStack {
                            Picker("时", selection: $scheduleHour) {
                                ForEach(0..<24, id: \.self) { h in
                                    Text(String(format: "%02d", h)).tag(h)
                                }
                            }
                            .pickerStyle(.wheel)
                            .frame(maxWidth: .infinity)
                            Text(":")
                            Picker("分", selection: $scheduleMinute) {
                                ForEach(0..<60, id: \.self) { m in
                                    Text(String(format: "%02d", m)).tag(m)
                                }
                            }
                            .pickerStyle(.wheel)
                            .frame(maxWidth: .infinity)
                        }
                        .frame(height: 120)
                    }
                    Section(header: Text("选择要备份的 App")) {
                        ForEach(sharedModel.apps + sharedModel.hiddenApps, id: \.self) { app in
                            HStack {
                                Text(app.appInfo.displayName() ?? "")
                                Spacer()
                                let key = Self.instanceKey(for: app)
                                Image(systemName: scheduleSelectedIDs.contains(key) ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(LCThemeColor.accent)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                // 3.8.504（L26）：用户亲手点了勾选就以
                                // 用户的为准，冷启动空载入的标记清掉。
                                czfScheduleLoadedWhileAppsEmpty = false
                                let key = Self.instanceKey(for: app)
                                if scheduleSelectedIDs.contains(key) {
                                    scheduleSelectedIDs.remove(key)
                                } else {
                                    scheduleSelectedIDs.insert(key)
                                }
                            }
                        }
                    }
                }
                .onAppear { czfDirectCoverAppeared = true }
                // 3.8.504（L26）：冷启动时开页、扫描在页打开后才完成——
                // 行是活的（ForEach 直接读 sharedModel.apps），勾是死的
                // （load 时列表是空的、选择被换算成空集）。列表第一次
                // 非空时按已存值重算一次勾选，只动选择、不动用户已改的
                // 时间/开关；用户点过勾选（标记已清）就不动。
                .onChange(of: (sharedModel.apps + sharedModel.hiddenApps).count) { _ in
                    guard czfScheduleLoadedWhileAppsEmpty,
                          !(sharedModel.apps + sharedModel.hiddenApps).isEmpty,
                          let ids = UserDefaults.standard.stringArray(forKey: "LCScheduleBackupAppIDs") else { return }
                    scheduleSelectedIDs = Self.migratedScheduleIDs(from: ids, apps: sharedModel.apps + sharedModel.hiddenApps)
                    czfScheduleLoadedWhileAppsEmpty = false
                }
                .navigationTitle("定时备份")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showScheduleBackup = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            saveScheduleSettings()
                            showScheduleBackup = false
                            successInfo = scheduleEnabled ? "定时备份已启用，每天 \(String(format: "%02d:%02d", scheduleHour, scheduleMinute)) 执行" : "定时备份已关闭"
                            successShow = true
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showScheduleCache) {
            NavigationView {
                Form {
                    Section {
                        Toggle("启用定时清理缓存", isOn: $cacheScheduleEnabled)
                    }
                    Section(header: Text("执行时间")) {
                        HStack {
                            Picker("时", selection: $cacheScheduleHour) {
                                ForEach(0..<24, id: \.self) { h in
                                    Text(String(format: "%02d", h)).tag(h)
                                }
                            }
                            .pickerStyle(.wheel)
                            .frame(maxWidth: .infinity)
                            Picker("分", selection: $cacheScheduleMinute) {
                                ForEach(0..<60, id: \.self) { m in
                                    Text(String(format: "%02d", m)).tag(m)
                                }
                            }
                            .pickerStyle(.wheel)
                            .frame(maxWidth: .infinity)
                        }
                    }
                    Section(footer: Text("每天到点自动清理图标缓存。当天没赶上时，下次打开 LiveContainer 补执行。")) {
                        EmptyView()
                    }
                }
                .navigationTitle("定时清理缓存")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showScheduleCache = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            saveCacheScheduleSettings()
                            showScheduleCache = false
                            successInfo = cacheScheduleEnabled ? "定时清理已启用，每天 \(String(format: "%02d:%02d", cacheScheduleHour, cacheScheduleMinute)) 执行" : "定时清理已关闭"
                            successShow = true
                        }
                    }
                }
            }
        }
        }
    }
    
    // 3.8.337：直进收尾——initialSheet 触发的内层页/弹窗全关了，
    // 本页也关掉（回 App 页）。只在直进时跑；正常进数据管理页
    // 时 initialSheet 为 nil，一律不关。判“全关”不是判某一个，
    // 是五路全 false——备份选页点“备份”会先关选页再弹范围框，
    // 只看选页会误关，范围选页开着时不关。
    // 3.8.338 修：立刻判会误关——点“备份”那一下，选页关和范围
    // 选页出现是两次状态变化，onChange 先看到选页关了、范围选页
    // 还没出来，当场判全关就把本页关了，范围选页挂在本页身上、
    // 跟着一起没了，用户就看不到选页（用户 15:16 报）。改延迟
    // 0.3 秒再判，等范围选页出来再看，就不会误关；用户点取消
    // 关页时多等 0.3 秒才回 App 页，几乎感觉不到。
    // 3.8.404：范围框改独立选页后，收尾改看 czfDirectScopeOpen
    //（选页开着 = 直进范围未选）；选完置 czfScopeChosen，选页
    // 收起，0.3 秒后关页。
    // 3.8.404：直进备份是否直接返回范围选页（body 分支条件）。
    // 直进 .backupAll/.backupScope 且未预选时为真；有预选时
    // onAppearFunc 直接 doBackupScope，不经选页；选完置
    // czfScopeChosen 后为假，body 回到 Form，收尾机制关页。
    // .backupScope 且 directBackupApps 为空时不直返（落回 Form，
    // 不退回全部 App）。
    private var czfDirectScopeOpen: Bool {
        (initialSheet == .backupAll || initialSheet == .backupScope)
            && preselectedLoginOnly == nil
            && !czfScopeChosen
            && (initialSheet != .backupScope || !directBackupApps.isEmpty)
    }
    // 3.8.404：直进范围选页要备的 App——.backupScope 只备
    // directBackupApps 那一个（或几个），.backupAll 备全部。
    private var czfDirectScopeApps: [LCAppModel] {
        initialSheet == .backupScope ? directBackupApps : (sharedModel.apps + sharedModel.hiddenApps)
    }
    private func czfDismissIfDirectEntryDone() {
        guard initialSheet != nil else { return }
        guard didApplyInitialSheet else { return }
        // 12：备份进行中（backupRestoreProgress 非空）或结果
        // 弹窗正弹着（successShow/errorShow）时不关页——原来
        // 选完范围 0.3 秒就关，备份后台跑几分钟，结果 alert
        // 挂在已关的页上弹不出（用户报“备份弹窗从来没弹过”）。
        // 关页等备份跑完、用户点掉结果弹窗后再由 onChange 触发。
        guard backupRestoreProgress == nil else { return }
        guard !successShow, !errorShow else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard self.initialSheet != nil else { return }
            guard !self.showRestoreSelect, !self.showBackupSelect, !self.showScheduleBackup,
                  !self.czfDirectScopeOpen else { return }
            // 12：0.3 秒里备份可能刚启动、结果弹窗可能刚弹，
            // 关前再拦一道，别把进行中的备份/正弹的结果关掉。
            guard self.backupRestoreProgress == nil else { return }
            guard !self.successShow, !self.errorShow else { return }
            self.dismiss()
        }
    }

    func onAppearFunc() {
        // 3.8.549（L208）：Filza 是否装了每次出现都重查——原来只在
        // appeared 首现时扫一次：先开设置页、后装 Filza 再回来，
        // 按钮一直不出现（appeared 已 true，扫描不再跑）；冷启动
        // 时 App 列表还没加载完也会扫空一次定终身。反向同款：
        // 删了 Filza，按钮还留着，点下去才报打不开。appeared 标志
        // 只为这处扫描设门，门拆了标志一并删（本修法内清掉）。
        // 3.8.560（L258）：隐藏的 Filza 也要认——sharedModel.apps 只含可见 App，
        // 隐藏的在 hiddenApps 里（scanAppLists 按 isHidden 分流）；只扫 apps，
        // 隐藏 Filza 后数据页的 Filza 按钮直接消失，明明装着却打不开。
        filzaInstalled = (sharedModel.apps + sharedModel.hiddenApps).contains { $0.appInfo.bundleIdentifier() == "com.tigisoftware.Filza" }
        // 3.8.313：直开某动作——只跑一次（关掉内层 sheet 后
        // 本页重现时不再重复弹）。包一层 async，让外层 sheet
        // 先落定再弹内层，避免两层 sheet 同帧抢呈现。
        // 3.8.317：一个 runloop 不够——外层 sheet 呈现动画约
        // 0.35 秒，内层在动画中途弹会按未落定的容器布局，
        // 顶部短一截（用户 21:54 截图）。改 0.5 秒，等落定。
        // 3.8.337：直进时本页是空壳（opacity 0），0.5 秒白屏
        // 太久；NavigationLink 推入没有外层 sheet 动画要等，
        // 改 0.1 秒，内层页几乎立刻出来。
        // 3.8.338：0.1 秒还是闪白页——推入动画 0.35 秒里空壳
        // 先滑进来，内层页 0.1 秒后才弹，用户就看到一张白页
        // 3.8.342：直进内层页改在 init 里开（见 init 注释），
        // 这里只剩 .backupAll/.backupScope 兜底——范围选页是
        // body 内容，不等 sheet 落定，备好待备份 App 即可。
        // 其余三路（.restore/.backupSelect/.scheduleBackup）
        // 已在 init 里开好、didApplyInitialSheet 为 true，
        // 这里的 switch 是兜底（init 万一没开上时再开一次）。
        if !didApplyInitialSheet, let sheet = initialSheet {
            didApplyInitialSheet = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.0) {
                switch sheet {
                case .restore:
                    self.showRestoreSelect = true
                case .backupSelect:
                    self.showBackupSelect = true
                case .backupAll:
                    // 3.8.404：范围选择独立成页——body 已直返
                    // CZFScopeChoiceView（见 czfDirectScopeOpen），
                    // 这里只备好待备份 App，不再弹任何框。
                    self.pendingBackupApps = sharedModel.apps + sharedModel.hiddenApps
                case .backupScope:
                    // 3.8.349：只备 directBackupApps 里那一个
                    // App，直出范围框。空数组绝不弹（也不退回
                    // 全部 App）；空时本页是空壳，收尾五路全
                    // false 会由 czfDismissIfDirectEntryDone
                    // 关掉，不留白页。
                    // 3.8.359：面板单独弹窗已预选范围时不
                    // 再弹框，直接按预选备份。
                    guard !self.directBackupApps.isEmpty else { return }
                    self.pendingBackupApps = self.directBackupApps
                    if let loginOnly = self.preselectedLoginOnly {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            self.doBackupScope(loginOnly: loginOnly)
                        }
                    } else {
                        // 3.8.404：范围选择独立成页——body 已直返
                        // CZFScopeChoiceView（见 czfDirectScopeOpen），
                        // 这里只备好待备份 App，不再置任何位。
                    }
                case .scheduleBackup:
                    self.loadScheduleSettings()
                    self.showScheduleBackup = true
                }
            }
        }
        // 3.8.344 根因 2：init 置 true 的盖子可能在外层 sheet
        // 动画（约 0.35 秒）中被 SwiftUI 丢弃，且 didApplyInitialSheet
        // 已为 true 堵死上面兜底，无任何重试，白页永久化。0.6 秒
        // 后检查确认位：盖子内容 onAppear 置过 true 说明已出来，
        // 不动；仍 false 说明丢了，做 false→true 跳变（分两个
        // runloop，先 false 再 async true）强制重 present；再
        // 0.6 秒后仍没出来就把开关清回 false，让 opacity 公式放
        // 本页恢复可见（用户可手动点），永不永久白纸。
        if didApplyInitialSheet, let sheet = initialSheet {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard !self.czfDirectCoverAppeared else { return }
                switch sheet {
                case .restore:
                    // 3.8.366：直进时 body 本身就是恢复页，没有盖子
                    // 可恢复，不翻开关（翻了也无盖子可弹，还可能
                    // 误触 onChange 收尾）。
                    break
                case .backupSelect:
                    self.showBackupSelect = false
                    DispatchQueue.main.async { self.showBackupSelect = true }
                case .scheduleBackup:
                    self.showScheduleBackup = false
                    DispatchQueue.main.async { self.showScheduleBackup = true }
                case .backupAll:
                    return
                case .backupScope:
                    // 3.8.404：范围选页是 body 内容、不占盖子，没有
                    // 重 present 一说，同 .backupAll 直接返回。
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    guard !self.czfDirectCoverAppeared else { return }
                    switch sheet {
                    case .restore: break
                    case .backupSelect: self.showBackupSelect = false
                    case .scheduleBackup: self.showScheduleBackup = false
                    case .backupAll: break
                    case .backupScope: break
                    }
                }
            }
        }
        externalFolderName = Self.externalBackupFolderURL()?.lastPathComponent
        // 兜底：把本地备份补齐同步到外部文件夹（后台线程，避免大备份拷贝卡界面）
        // 节流：6 小时内已同步过就跳过。原来每次打开本页都全量比对+补拷，
        // 和到期的定时备份叠在一起抢 I/O；备份动作本身已即时同步到外部
        // 文件夹，这里只兜底捡漏，不需要每次打开都跑一遍。
        let lastSync = UserDefaults.standard.double(forKey: "LCExternalSyncLastRun")
        if Date().timeIntervalSince1970 - lastSync > 6 * 3600 {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "LCExternalSyncLastRun")
            Task.detached {
                _ = Self.syncAllLocalBackupsToExternalFolder()
            }
        }
        // 检查定时备份
        Task { await checkAndRunScheduledBackup() }
        // 检查定时清理缓存
        Task { await checkAndRunScheduledCache() }
    }

    // MARK: - 外部备份文件夹（iCloud Drive 等，经文件选择器授权 + bookmark 持久化）

    private static var cachedExternalFolderURL: URL? = nil

    func saveExternalBackupFolder(_ url: URL) {
        // 创建侧 withSecurityScope = 1 << 11（不是 1 << 10，
        // 那是 suitableForBookmarkFile；CZFLocalIpaFolderView 同款）。
        let czfWithSecurityScope: UInt = 1 << 11
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? url.bookmarkData(options: URL.BookmarkCreationOptions(rawValue: czfWithSecurityScope), includingResourceValuesForKeys: nil, relativeTo: nil) else {
            errorInfo = "保存文件夹授权失败，请重新选择"
            errorShow = true
            return
        }
        // 建完当场解出来验 startAccessing 能过，才算真有 scope、
        // 才存；验不过就不存，别拿无 scope 书签冒充。
        var isStale = false
        guard let resolved = try? URL(resolvingBookmarkData: data, options: URL.BookmarkResolutionOptions(rawValue: 1 << 10), relativeTo: nil, bookmarkDataIsStale: &isStale),
              resolved.startAccessingSecurityScopedResource() else {
            errorInfo = "保存文件夹授权失败，请重新选择"
            errorShow = true
            return
        }
        resolved.stopAccessingSecurityScopedResource()
        UserDefaults.standard.set(data, forKey: "LCExternalBackupFolderBookmark")
        Self.cachedExternalFolderURL = nil
        externalFolderName = url.lastPathComponent
        // 立即把已有本地备份同步过去（后台线程）
        Task.detached {
            _ = Self.syncAllLocalBackupsToExternalFolder()
        }
        successInfo = "备份文件夹已设置：\(url.lastPathComponent)\n之后的备份会同步到该文件夹，恢复时也会从该文件夹读取"
        successShow = true
    }

    static func externalBackupFolderURL() -> URL? {
        if let cached = Self.cachedExternalFolderURL {
            return cached
        }
        guard let data = UserDefaults.standard.data(forKey: "LCExternalBackupFolderBookmark") else { return nil }
        var stale = false
        // 先按 security scope 解析（1 << 10），不行再按普通方式解析
        // （老书签是无 scope 的；CZFLocalIpaFolderView.restore 同款回落）。
        let url: URL
        if let scoped = try? URL(resolvingBookmarkData: data, options: URL.BookmarkResolutionOptions(rawValue: 1 << 10), relativeTo: nil, bookmarkDataIsStale: &stale) {
            url = scoped
        } else if let plain = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
            url = plain
        } else {
            return nil
        }
        // 本次运行内保持访问权限，供列表/恢复/删除直接使用；
        // 拿不到访问权限就当没配过，别把打不开的 URL 缓存下来。
        guard url.startAccessingSecurityScopedResource() else { return nil }
        Self.cachedExternalFolderURL = url
        return url
    }

    // 把刚备份好的 App 文件夹同步到外部文件夹（同名覆盖）
    // 静态化：函数体只用 externalBackupFolderURL 和 FileManager，不碰
    // 视图状态，静态后可从后台线程直接调（备份重活整体挪后台用）。
    static func syncBackupsToExternalFolder(appNames: [String], backupRoot: URL) -> [String] {
        // 3.8.527（L54）：与兜底同步串行（见 czfExternalSyncLock）。
        czfExternalSyncLock.lock()
        defer { czfExternalSyncLock.unlock() }
        guard let extURL = Self.externalBackupFolderURL() else { return [] }
        let fm = FileManager.default
        var failed: [String] = []
        for name in appNames {
            let src = backupRoot.appendingPathComponent(name)
            let dest = extURL.appendingPathComponent(name)
            // 防丢：先拷到临时名、拷完再换上；原来是先删外部
            // 那份再拷，拷到一半断网/被杀就是外部新旧两空。
            // 临时名带点前缀，恢复列表（skipsHiddenFiles）不显示
            let tmp = extURL.appendingPathComponent(".czf-sync-tmp-\(name)")
            if fm.fileExists(atPath: tmp.path) {
                try? fm.removeItem(at: tmp)
            }
            // 3.8.900（L601-C#2）：拷失败 / 换上失败都记名返回，
            // 不再静默跳过——调用方收进回执或只记日志；删旧换上
            // 改走 replaceItemAt（失败时旧份保留，见 D:3579 同款），
            // 无旧份时 moveItem；换上失败留下的 tmp 下次同步清掉。
            guard (try? fm.copyItem(at: src, to: tmp)) != nil else { failed.append(name); continue }
            if fm.fileExists(atPath: dest.path) {
                do {
                    _ = try fm.replaceItemAt(dest, withItemAt: tmp)
                } catch {
                    failed.append(name)
                }
            } else {
                do {
                    try fm.moveItem(at: tmp, to: dest)
                } catch {
                    failed.append(name)
                }
            }
        }
        return failed
    }

    // 生成设置备份 JSON 并落盘：本地文稿根目录一份；已设置外部
    // 备份文件夹（「iCloud 备份文件夹」选的那个）时，同一份直接
    // 写进那个文件夹根目录，与 App 备份放一起，不用再手动选位置。
    // 静态：备份 App 的后台流程结束时也顺手刷新一份（自动备份）。
    /// 导出时除 CZF 键外，另带上的 LC 设置键：排序和定时。
    /// 只列设置本身，不带执行记录（LCSchedule*LastDate）和敏感/
    /// 设备相关键（证书数据/密码、外部文件夹书签等），那些不进备份。
    static let settingsBackupExtraStandardKeys: Set<String> = [
        "LCScheduleBackupEnabled", "LCScheduleBackupHour", "LCScheduleBackupMinute",
        "LCScheduleBackupAppIDs", "LCScheduleBackupKeychainOnly",
        "LCScheduleCacheEnabled", "LCScheduleCacheHour", "LCScheduleCacheMinute",
        // 标准库里的 LC 开关：原来只拷 CZF 前缀 + 定时这两类，
        // 设置页里这些 LC 开关一个都没进备份，恢复后全丢。
        // 证书/密码/书签/设备号（LCCertificate*、LCDeviceUDID、
        // 外部文件夹书签）一律不进，见下表外的排除原则。
        "LCSwitchAppWithoutAsking", "LCOpenWebPageWithoutAsking",
        "LCMultiAllowGameMode", "LCMultiAllowGameCategory",
        "LCLaunchMultitaskMaximized", "LCLaunchInMultitaskMode",
        "LCFrameShortcutIcons", "LCLoadTweaksToSelf",
        "LCKeepSelectedWhenQuit", "LCKeepAliveEnabled",
        "LCIgnoreJITOnLaunch",
        // LCWaitForDebugger（等待调试器）不进备份——调试键与
        // 证书/密码同例排除：旧备份里这个键若是 true，恢复写
        // 回标准域后，经典启动会在 invokeAppMain 的 sleep(100)
        // 里被 20 秒启动看门狗杀死（2026-12-02 崩溃日志定案，
        // 3.8.795）。移出本表后导出不再带它、恢复端
        // applySettingsDictionary 也不会再写回（导出与恢复共
        // 用本表这一张）。设置页开关本身与该键的读写一概不动。
        "LCSharePrivateDataWithLiveProcess",
        // 已添加源：2026-10-31 10:59 用户改口，设置备份导出
        // 也要包括已添加源（推翻 04:18 不进备份的决定）。源地址
        // 存在标准库（LCAltStoreSourcesView 读写标准库），进这
        // 张标准表后导出、恢复、手动导入三路都走同一分支：
        // 导出时 writeCZFSettingsBackup 读标准库带上它，恢复/
        // 导入时 applySettingsDictionary 按本表写回标准库。
        // 证书/密码/书签/设备号仍不进（见上排除原则）。
        "LCAltStoreSourceURLs",
    ]
    static let settingsBackupAppGroupKeys: Set<String> = [
        "LCAppSortType", "LCCustomSortOrder",
        // 新1（3.8.277）：多套排序方案与正在用的方案名也进备份。
        "LCCustomSortSchemes", "LCCustomSortSchemeCurrent",
        // App Group 里的开关：排序之外这些原来也没进备份。
        // CZFMin* 三个也在 App Group 里（设置页 @AppStorage
        // 指明了 store），必须进这张表——导入先判这张表，
        // 否则按 CZF 前缀误写标准库，界面读 App Group 等于没恢复。
        // LCDeviceUDID 是设备号，不进（换机恢复会写错设备）。
        "darkModeIcon", "dynamicColors",
        "LCMultitaskMode", "LCMultitaskBottomWindowBar",
        "LCAutoEndPiP", "LCSkipTerminatedScreen",
        "LCRestartTerminatedApp", "LCMaxOneAppOnStage",
        "LCDockWidth", "LCDockVerticalPosition", "LCHideCollapsedDock", "LCHideDock",
        "LCRedirectURLToHost", "LCDontSignApp", "LCStrictHiding",
        "LCSideJITServerAddress", "LCSelected32BitEmulator", "LCJITEnablerType",
        "CZFMinPowerSavingEnabled", "CZFMinAutoCloseEnabled", "CZFMinAutoCloseMinutes",
        // 新4（3.8.288）：固定区列表 CZFPinnedPanelApps 也在 App Group
        // 里（CZFPinnedAppsStore 读 App Group），不进这张表导入时
        // 按 CZF 前缀误写标准库，固定区读不到等于没恢复（同上）。
        "CZFPinnedPanelApps",
        // 新5（3.8.379）：面板快捷行 CZFPanelCustomShortcuts 也改存
        // App Group（同上），不进这张表导入时按 CZF 前缀误写标准库，
        // 面板读不到等于没恢复。
        "CZFPanelCustomShortcuts",
        // 新6（3.8.459 审计）：固定区旧键迁移完成标记
        // CZFPinnedPanelAppsMigratedV2 也在 App Group 里
        //（CZFPinnedAppsStore.migrateLegacyPins 读 App Group）。
        // 它带 CZF 前缀，导出时 App Group 全量扫会带上它，
        // 不进这张表导入时按 CZF 前缀误写标准库，读它的地方
        // 永远读不到，恢复/导入后迁移每回重跑一次（现迁移
        // 只转换不删，重跑无害，但往返本就该对得上）。
        "CZFPinnedPanelAppsMigratedV2",
        // 新7（3.8.459 审计）：多开启动优先级 LCMultiLaunchPriority
        // 也在 App Group 里（LCMultiLCManagementView 读写 App
        // Group），是用户排过的设置；LC 前缀既不进 CZF 全量扫、
        // 也不在这张表里，恢复后启动顺序全丢。补进来。
        "LCMultiLaunchPriority",
    ]

    // 注意：@discardableResult 必须紧贴 func 写，中间不能插
    // static let，否则编译报 attribute 不能用在这条声明上，
    // 269b523 那次构建 #233 就是这么挂的。
    // 3.8.448 闪退真因（用户 16:10 报“打开APP都闪退”，
    // Invalid type in JSON write (__NSCFData)）：payload 是
    // 全量扫 CZF 前缀的 UserDefaults，书签
    // CZFLocalIpaFolderBookmark（Data）也被扫进来，
    // JSONSerialization 遇到 Data 抛 NSException——try? 拦
    // 不住 NSException，直接闪退。修法：进 payload 前先验
    // 是不是合法 JSON 值（String/数字/布尔/数组/字典/null），
    // Data/Date 等一律跳过；书签本来就不该进设置备份。
    private static func czfIsJSONValue(_ value: Any) -> Bool {
        switch value {
        case is String, is NSNumber, is NSNull:
            return true
        case let array as [Any]:
            return array.allSatisfy { czfIsJSONValue($0) }
        case let dict as [String: Any]:
            return dict.values.allSatisfy { czfIsJSONValue($0) }
        default:
            return false
        }
    }

    /// 第六十九版：设置备份的载荷字节（明文 JSON）单独抽出——
    /// 明文导出与加密导出共用同一份载荷构造，口径永远一致；
    /// writeCZFSettingsBackup 的行为与抽出前逐字不变。
    static func czfSettingsBackupPayloadData() -> Data? {
        let skip: Set<String> = ["CZFUpdatableAppCount", "CZFLastSourceAutoRefresh", "CZFUpdateSilentCache", "CZFHostExpiryBannerDismissedExpiry"]
        // 定时打开的按日标记（CZFSchedMinLastDate-<bid>）不进备份：
        // 带进备份、恢复后当天定时打开被跳过一次。按前缀跳过，
        // 不是精确集合（bid 各不相同）。
        var payload: [String: Any] = [:]
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() where key.hasPrefix("CZF") && !skip.contains(key) && !key.hasPrefix("CZFSchedMinLastDate-") && czfIsJSONValue(value) {
            payload[key] = value
        }
        // App Group 里的 CZF 键也要：最小化省电三个开关存在
        // App Group 里，只扫标准库会漏掉它们；已在 payload
        // 里的（标准库同名）不动，标准库优先。
        for (key, value) in LCUtils.appGroupUserDefault.dictionaryRepresentation() where key.hasPrefix("CZF") && !skip.contains(key) && !key.hasPrefix("CZFSchedMinLastDate-") && payload[key] == nil && czfIsJSONValue(value) {
            payload[key] = value
        }
        // 排序在 App Group 里、定时备份/清理在标准库里但前缀是 LC，
        // 原来只拷 CZF 的逻辑会漏掉这两类，这里显式补上。
        let standard = UserDefaults.standard
        for key in settingsBackupExtraStandardKeys {
            if let value = standard.object(forKey: key), czfIsJSONValue(value) {
                payload[key] = value
            }
        }
        let appGroup = LCUtils.appGroupUserDefault
        for key in settingsBackupAppGroupKeys {
            if let value = appGroup.object(forKey: key), czfIsJSONValue(value) {
                payload[key] = value
            }
        }
        return try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    }

    @discardableResult
    static func writeCZFSettingsBackup() -> (local: URL?, externalFolderName: String?, externalWriteFailed: Bool) {
        guard let data = Self.czfSettingsBackupPayloadData() else {
            return (nil, nil, false)
        }
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return (nil, nil, false) }
        let localURL = docs.appendingPathComponent("CZFSettingsBackup.json")
        var writtenLocal: URL? = nil
        do {
            try data.write(to: localURL, options: .atomic)
            writtenLocal = localURL
        } catch { }
        var extName: String? = nil
        var extFailed = false
        if let extURL = Self.externalBackupFolderURL() {
            let dest = extURL.appendingPathComponent("CZFSettingsBackup.json")
            do {
                try data.write(to: dest, options: .atomic)
                extName = extURL.lastPathComponent
            } catch {
                // 3.8.487：外部写失败要分得清——原来只返 extName，
                // 导出处分不清“没配文件夹”和“配了但写失败”，后者
                // 也报“选好文件夹后自动存一份”，用户以为已备到
                // iCloud、实际只有本地有。失败要单独报出来。
                extFailed = true
            }
        }
        return (writtenLocal, extName, extFailed)
    }

    // P7（3.8.280）：设置备份写盘防抖 + 后台写——原来每次启动/
    // 切节点/改排序都在主线程同步做两次全量 dictionaryRepresentation
    // + JSON + 两次原子写盘。备份只是尽力快照，不必每次同步落盘：
    // 0.5 秒内多次调用只留最后一次，实际写放后台串行队列。调度
    // 永远走主队列（调用方可能在备份任务的后台队列里），静态
    // workItem 只在主线程碰，不加锁。需要立即拿到文件的导出流程
    //（exportCZFSettings）继续走上面那个同步原函数，不走这里。
    // 极端情况（改完设置 0.5 秒内杀进程）最多丢最后一次快照，
    // 磁盘上仍是上一次的完整备份，设置本身在 UserDefaults 里不受影响。
    private static var settingsBackupWorkItem: DispatchWorkItem?
    private static let settingsBackupQueue = DispatchQueue(label: "com.livecontainer.settingsBackup", qos: .utility)

    // B-5：备份串行队列——backupOneAppSync 的临时目录名只由
    // folderName 定（.czf-backup-tmp-<名>），四路备份（手动/
    // 批量/定时/覆盖前自动）并发会撞同一个临时目录、互相删/
    // 覆盖。backupOneAppSync 的入口只过这个队列，保证同一时
    // 刻只有一个备份在写临时目录。四路都在后台队列调它，串行
    // 队列只排队、不堵主线程。
    private static let czfBackupSerialQueue = DispatchQueue(label: "com.livecontainer.backup.serial", qos: .userInitiated)

    // 3.8.527（L54）：外部同步专用锁——syncBackupsToExternalFolder
    // 与 syncAllLocalBackupsToExternalFolder 两路都写同一个外部
    // 文件夹（同名 dest），一路上在 removeItem+copyItem、另一
    // 路 tmp+move，并发会把对方刚拷好的 dest 删掉或拷一半。
    // 不复用 czfBackupSerialQueue：syncBackupsToExternalFolder
    // 在 backupOneAppSyncLocked 内调（:3076），那路已占着串行
    // 队列，复用会自锁死锁；独立锁只包这两函数、两者互不调用。
    private static let czfExternalSyncLock = NSLock()

    static func writeCZFSettingsBackupDebounced() {
        DispatchQueue.main.async {
            LCDataManagementView.settingsBackupWorkItem?.cancel()
            let item = DispatchWorkItem {
                LCDataManagementView.settingsBackupQueue.async {
                    _ = LCDataManagementView.writeCZFSettingsBackup()
                }
            }
            LCDataManagementView.settingsBackupWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
        }
    }

    /// 备份文件夹是否有效：单 App 备份含 manifest.json，
    /// 旧时间戳结构含子文件夹。空目录不算备份：同步时不把它
    /// 扩散到 iCloud，免得那边也多个点进去恢复 0 个的空壳。
    /// 注意恢复列表不拿它过滤——iCloud 文件夹可能只是元数据
    /// 还没同步到，恢复时先触发下载等一等（见 restoreFromBackup），
    /// 直接过滤会把还没同步好的真备份也藏起来。
    static func isValidBackupFolder(_ url: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.appendingPathComponent("manifest.json").path) {
            return true
        }
        if let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) {
            return children.contains { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        return false
    }

    // 兜底同步：把本地备份里外部文件夹还缺的/过期的补过去（选文件夹后、打开数据管理页时调用）
    static func syncAllLocalBackupsToExternalFolder() -> [String] {
        // 3.8.527（L54）：与备份结束同步串行（见 czfExternalSyncLock）。
        czfExternalSyncLock.lock()
        defer { czfExternalSyncLock.unlock() }
        guard let extURL = Self.externalBackupFolderURL() else { return [] }
        let fm = FileManager.default
        guard let docsURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return [] }
        let backupRoot = docsURL.appendingPathComponent("Backups")
        guard let localFolders = try? fm.contentsOfDirectory(at: backupRoot, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) else { return [] }
        var failed: [String] = []
        for src in localFolders {
            guard (try? src.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            // 本地空壳不同步到 iCloud，免得那边也多个空备份。
            guard Self.isValidBackupFolder(src) else { continue }
            let dest = extURL.appendingPathComponent(src.lastPathComponent)
            if fm.fileExists(atPath: dest.path) {
                // 两边都有：比较 manifest 修改时间，本地更新才覆盖
                let srcManifest = src.appendingPathComponent("manifest.json")
                let destManifest = dest.appendingPathComponent("manifest.json")
                // 没 manifest 的旧结构文件夹：两边都是 distantPast 会永远跳过、
                // 永远同步不到 iCloud；没 manifest 时退到文件夹本身的修改时间比
                let srcDate = (try? fm.attributesOfItem(atPath: srcManifest.path))?[.modificationDate] as? Date
                    ?? (try? fm.attributesOfItem(atPath: src.path))?[.modificationDate] as? Date ?? Date.distantPast
                let destDate = (try? fm.attributesOfItem(atPath: destManifest.path))?[.modificationDate] as? Date
                    ?? (try? fm.attributesOfItem(atPath: dest.path))?[.modificationDate] as? Date ?? Date.distantPast
                if destDate >= srcDate { continue }
            }
            // L146-2：先删后拷的换位口子（L132/L133 同款，第七处）——
            // 拷到一半被杀，半截 dest 直接留在恢复列表里（backupFolders
            // 只按目录列、不验完整）；且下次兜底同步看 dest 文件夹时间
            // （刚拷出来的）比本地 manifest 新，直接跳过，半截永远不修，
            // 要等下次备这个 App 才走每 App 同步修好。改走每 App 同步
            // 同款：先拷到点前缀临时名（恢复列表 skipsHiddenFiles 不显示）、
            // 拷完再删旧换上；拷一半被杀只剩隐藏 tmp、旧份还在，下次
            // 同步清 tmp 重拷。
            let tmp = extURL.appendingPathComponent(".czf-sync-tmp-\(src.lastPathComponent)")
            if fm.fileExists(atPath: tmp.path) {
                try? fm.removeItem(at: tmp)
            }
            // 3.8.900（L601-C#2）：同 syncBackupsToExternalFolder——
            // 拷失败 / 换上失败记名返回，删旧换上改 replaceItemAt。
            guard (try? fm.copyItem(at: src, to: tmp)) != nil else { failed.append(src.lastPathComponent); continue }
            if fm.fileExists(atPath: dest.path) {
                do {
                    _ = try fm.replaceItemAt(dest, withItemAt: tmp)
                } catch {
                    failed.append(src.lastPathComponent)
                }
            } else {
                do {
                    try fm.moveItem(at: tmp, to: dest)
                } catch {
                    failed.append(src.lastPathComponent)
                }
            }
        }
        return failed
    }
        func cleanUpUnusedFolders() async {
        // 3.8.540（L70）：本函数从按钮的裸 Task 调来（L40 注释自认），
        // sharedModel.apps/hiddenApps/appDataFolderNames 是 @Published，
        // 直接读是跨线程读（L54 restoreFromBackup 同款已修）；三表经
        // MainActor.run 一次取齐再算，删文件/清钥匙串仍在外面。
        // 3.8.543（L73）：元素级也要快照——数组快照只定了数组本身，
        // appInfo.containers 的 getter 读 _info（dataUUID/
        // containerInfo，老格式还会写回升级 + 落盘，见
        // LCContainer.swift:401），循环里离主线程读是 L70 漏掉
        // 的一层；快照里一次取齐。
        let (appContainers, hiddenAppContainers, allDataFolderNames) = await MainActor.run {
            (sharedModel.apps.map { ($0, $0.appInfo.containers) },
             sharedModel.hiddenApps.map { ($0, $0.appInfo.containers) },
             sharedModel.appDataFolderNames)
        }
        var folderNameToAppDict : [String:LCAppModel] = [:]
        for (app, containers) in appContainers {
            for container in containers {
                folderNameToAppDict[container.folderName] = app;
            }
        }
        for (app, containers) in hiddenAppContainers {
            for container in containers {
                folderNameToAppDict[container.folderName] = app;
            }
        }
        
        var foldersToDelete : [String]  = []
        for appDataFolderName in allDataFolderNames {
            if folderNameToAppDict[appDataFolderName] == nil {
                foldersToDelete.append(appDataFolderName)
            }
        }
        // 3.8.516（L40）：本函数从按钮的裸 Task 调来、不在主
        // actor 上（L40-1 同款），folderRemoveCount 是 @State、
        // appDataFolderNames 是 SharedModel 的 @Published，
        // 回主线程再写；删文件/清钥匙串仍在外面。
        await MainActor.run {
            folderRemoveCount = foldersToDelete.count
        }
        
        guard let result = await appFolderRemovalAlert.open(), result else {
            return
        }
        // 3.8.584（L116）：确认框等用户点的这段时间里，恢复/新建
        // 可能已把某个“闲置”夹重新登记成在用容器（恢复按备份里
        // 的原文件夹名重建，不是新 UUID）；按确认前的名单删会把
        // 刚恢复的数据连钥匙串一起清掉。动手前再取一次快照，
        // 只删仍无人认领的（moveDanglingFolders 没有确认框等待、
        // 快照到动手是同一口气，不用同款）。
        let ownedNow = await MainActor.run {
            Set((sharedModel.apps + sharedModel.hiddenApps).flatMap { $0.appInfo.containers.map { $0.folderName } })
        }
        foldersToDelete.removeAll(where: { ownedNow.contains($0) })
        let fm = FileManager()
        // 3.8.541（L152）：逐个 try——原来整个循环共用外层一个 try，
        // 任一文件夹删失败（锁住/权限）就进 catch、后面的文件夹一
        // 个都不删；各记各的失败、删完再汇总报。失败的夹钥匙串与
        // 名单都不动（仍在原处），下次再点可重来。
        var failedFolders: [String] = []
        for folder in foldersToDelete {
            // 3.8.581（L438-1）：先读组号再删文件夹（删完 plist 就没了）；读不到时不传组号、removeAppKeychain 走 128 组全扫。
            let danglingGroup = (NSDictionary(contentsOf: LCPath.dataPath.appendingPathComponent(folder).appendingPathComponent("LCContainerInfo.plist")) as? [String: Any])?["keychainGroupId"] as? Int
            do {
                try fm.removeItem(at: LCPath.dataPath.appendingPathComponent(folder))
                LCUtils.removeAppKeychain(dataUUID: folder, keychainGroupId: danglingGroup)
                await MainActor.run {
                    sharedModel.appDataFolderNames.removeAll(where: { s in
                        return s == folder
                    })
                }
            } catch {
                failedFolders.append(folder)
            }
        }
        if !failedFolders.isEmpty {
            await MainActor.run {
                errorInfo = "以下闲置数据文件夹删除失败（已跳过，仍在原处）：\n" + failedFolders.joined(separator: "\n")
                errorShow = true
            }
        }
        
    }
    
    // 3.8.734（F-3）：清理无主备份——枚举本地 Backups + 外部备份根，manifest
    // 的 dataUUID 对不上任何已装 App（apps + hiddenApps 的 dataUUID 集）的就是
    // 无主备份（批量删除选“删除 App（保留数据）”时备份原样留下，越攒越多）。
    // 三条红线：①只认 manifest 的 dataUUID 配对，绝不按文件夹名猜——没 manifest
    // 或 dataUUID 为空的不断定、不删（未下载的外部 manifest 读不到也按不定处理）；
    // ②动手前按 3.8.584 同款重取一次快照，防止确认等待期间刚恢复的备份被误删；
    // ③锁定的备份跳过、走现有 deleteBackupUnlocked 的人脸/锁门（本函数只把未锁定
    // 的放进待删清单，删时再验一次锁）。本地 + 外部同删（deleteBackupUnlocked
    // 同款：删本地 URL 时同名外部份一起删，同名只传一次）。
    func czfCleanOrphanBackups() async {
        // 快照 1：在装 dataUUID 集（MainActor.run 一次取齐，cleanUpUnusedFolders 同款）。
        let installedUUIDs: Set<String> = await MainActor.run {
            Set((sharedModel.apps + sharedModel.hiddenApps).compactMap { $0.appInfo.dataUUID })
        }
        // 枚举两根、同名只算一次；判无主只认已下载 manifest 的 dataUUID。
        var orphans: [URL] = []
        var lockedSkipped = 0
        var seenNames = Set<String>()
        for folder in backupFolders(fromExternal: false) + backupFolders(fromExternal: true) {
            guard seenNames.insert(folder.lastPathComponent).inserted else { continue }
            guard let info = Self.czfDownloadedManifestInfo(of: folder),
                  !info.dataUUID.isEmpty,
                  !installedUUIDs.contains(info.dataUUID) else { continue }
            if Self.isBackupLocked(folder.lastPathComponent) {
                lockedSkipped += 1
                continue
            }
            orphans.append(folder)
        }
        let czfOrphans = orphans
        let czfLockedSkipped = lockedSkipped
        await MainActor.run {
            czfOrphanBackupCount = czfOrphans.count
            czfOrphanLockedSkipped = czfLockedSkipped
        }
        guard let result = await czfOrphanCleanupAlert.open(), result else {
            return
        }
        // 3.8.584 同款：动手前重取一次快照——确认等待期间刚恢复的备份
        //（dataUUID 重新在装）不再是无主，逐个重验 manifest 后再删。
        let installedNow: Set<String> = await MainActor.run {
            Set((sharedModel.apps + sharedModel.hiddenApps).compactMap { $0.appInfo.dataUUID })
        }
        var deleted = 0
        var failedNames: [String] = []
        for url in czfOrphans {
            guard let info = Self.czfDownloadedManifestInfo(of: url),
                  !info.dataUUID.isEmpty,
                  !installedNow.contains(info.dataUUID),
                  !Self.isBackupLocked(url.lastPathComponent),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            await deleteBackupUnlocked(at: url)
            if FileManager.default.fileExists(atPath: url.path) {
                failedNames.append(url.lastPathComponent)
            } else {
                deleted += 1
            }
        }
        await MainActor.run {
            if !failedNames.isEmpty {
                errorInfo = "以下无主备份删除失败（已跳过，仍在原处）：\n" + failedNames.joined(separator: "\n")
                errorShow = true
            } else {
                successInfo = "已删除 \(deleted) 个无主备份" + (czfLockedSkipped > 0 ? "，\(czfLockedSkipped) 个已锁定未删" : "")
                successShow = true
            }
        }
    }

    func removeKeyChain() async {
        guard let result = await keyChainRemovalAlert.open(), result else {
            return
        }
        
        // 3.8.516（L40）：本函数从按钮的裸 Task 调来、不在主
        // actor 上（L40-1 同款），errorInfo/errorShow 是 @State，
        // 回主线程再写。原来 forEach 的闭包是同步的、里面不能
        // await，改成 for 循环。
        // 3.8.900（L597-C #2）：失败记数——下面两路（无组删除 + 逐组补删）任一路失败都记，成功只在零失败时报一声。
        var czfKeychainFailed = 0
        for cls in [kSecClassGenericPassword, kSecClassInternetPassword, kSecClassCertificate, kSecClassKey, kSecClassIdentity] {
          let status = SecItemDelete([
            kSecClass: cls,
            kSecAttrSynchronizable: kSecAttrSynchronizableAny
          ] as CFDictionary)
          if status != errSecSuccess && status != errSecItemNotFound {
              //Error while removing class
              czfKeychainFailed += 1
              await MainActor.run {
                  errorInfo = status.description
                  errorShow = true
              }
          }
        }
        // 3.8.900（L597-C #2）：原来只按五类删、不带 access group——只在宿主默认组里找，组号 >0 的分身令牌全残留（L438-1 同款）；逐组带 access group 补删 128 组（removeAppKeychain 同款 pattern，字典键一律 as String）。
        for groupId in 0..<SharedModel.keychainAccessGroupCount {
            let group = LCUtils.keychainGroupString(groupId: groupId)
            for cls in [kSecClassGenericPassword, kSecClassInternetPassword, kSecClassCertificate, kSecClassKey, kSecClassIdentity] {
                let status = SecItemDelete([
                    kSecClass as String: cls,
                    kSecAttrAccessGroup as String: group,
                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
                ] as CFDictionary)
                if status != errSecSuccess && status != errSecItemNotFound {
                    czfKeychainFailed += 1
                    await MainActor.run {
                        errorInfo = status.description
                        errorShow = true
                    }
                }
            }
        }
        if czfKeychainFailed == 0 {
            await MainActor.run {
                successInfo = "钥匙串已清理"
                successShow = true
            }
        }
    }

    func clearTemporaryFiles() async {
        guard let result = await tmpRemovalAlert.open(), result else {
            return
        }

        let fm = FileManager.default
        let tmpDirectory = fm.temporaryDirectory

        do {
            let tmpItems = try fm.contentsOfDirectory(at: tmpDirectory, includingPropertiesForKeys: nil)

            if tmpItems.isEmpty {
                // 3.8.515（L39）：本函数从按钮的裸 Task 调来、不在
                // 主 actor 上（L32/L38 同款），successInfo/successShow
                // 是 @State，离主线程写报 Publishing changes、成功
                // 提示可能不弹；回主线程再写。
                await MainActor.run {
                    successInfo = "lc.settings.noTmpToClean".loc
                    successShow = true
                }
                return
            }

            // 3.8.541（L152）：逐个 try——原来整个循环共用外层一个 try，
            // 任一临时文件删失败就进 catch、后面的文件一个都不清；
            // 各记各的失败、清完再汇总报。
            var failedTmpCount = 0
            for item in tmpItems {
                do {
                    try fm.removeItem(at: item)
                } catch {
                    failedTmpCount += 1
                }
            }

            await MainActor.run {
                if failedTmpCount == 0 {
                    successInfo = "lc.settings.cleanTmpComplete".loc
                    successShow = true
                } else {
                    errorInfo = "已清理临时文件，\(failedTmpCount) 个清理失败（仍在原处）"
                    errorShow = true
                }
            }
        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
        }
    }

    func clearCacheFiles() async {
        guard let result = await cacheRemovalAlert.open(), result else {
            return
        }

        let fm = FileManager.default

        // 3.8.540（L70）：本函数从按钮的裸 Task 调来（:933），
        // sharedModel.apps/hiddenApps 是 @Published，直接读是跨线
        // 程读；经 MainActor.run 取快照，清缓存仍在外面。
        // 3.8.543（L73）：元素级也要快照——数组快照只定了数组本身，
        // app.uiContainers 是 @Published，循环里离主线程读是 L70
        // 漏掉的一层；快照里一次取齐（SideStore 那个现建的模型
        // 也一起取，它的 uiContainers 读在主线程上）。
        // 3.8.557（L87）：现建模型本身也要在主线程上建——原来
        // append 在两个 MainActor.run 跳之间、还在裸执行器上，
        // LCAppModel init 读二十多项 _info，单例的 _info 主线程
        // 正读着，读-写并发；挪进同一跳里。
        let allApps = await MainActor.run {
            var apps = sharedModel.apps + sharedModel.hiddenApps
            if UserDefaults.sideStoreExist() {
                apps.append(LCAppModel(appInfo: BuiltInSideStoreAppInfo.shared))
            }
            return apps
        }
        let appContainers = await MainActor.run { allApps.map { ($0, $0.uiContainers) } }

        var cleanedCount = 0
        var failedCount = 0

        do {
            for (_, containers) in appContainers {
                for container in containers {
                    let containerPath = container.containerURL
                    // 3.8.900（L598-C #2）：死书签容器不静默跳过——containerURL 已回落本地空壳，壳里没有 Library/Caches，
                    // fileExists 为假就悄悄过掉，清理完还报“已完成”（L39 只修了活外置没访问权那路）；记一笔失败，汇总里点名。
                    if container.storageBookMark != nil && !container.bookmarkResolved {
                        failedCount += 1
                        continue
                    }
                    // 3.8.515（L39）：外部容器（bookmark）须先
                    // startAccessing 才能读到——存储统计那路
                    //（LCStorageManagementModel）已是这么括着
                    // 的，这里原来没括，外部容器的缓存静默跳过、
                    // 清理完还报“已完成”。只认 bookmarkResolved
                    // 的，本机容器不碰；defer 在本轮循环结束时
                    // 跑，抛错路径也一样停（存储统计同款写法）。
                    let didAccess = container.bookmarkResolved && containerPath.startAccessingSecurityScopedResource()
                    defer {
                        if didAccess {
                            containerPath.stopAccessingSecurityScopedResource()
                        }
                    }
                    let guestCachePath = containerPath.appendingPathComponent("Library/Caches")
                    
                    if fm.fileExists(atPath: guestCachePath.path) {
                        // 3.8.541（L152）：逐个 try——原来整轮清理共用外层
                        // 一个 try，任一容器列目录失败或任一缓存项删失败
                        // 就进 catch、后面所有 App 的缓存一个都不清；各记
                        // 各的失败、清完再汇总报。
                        do {
                            let cacheItems = try fm.contentsOfDirectory(at: guestCachePath, includingPropertiesForKeys: nil)
                            for item in cacheItems {
                                do {
                                    try fm.removeItem(at: item)
                                } catch {
                                    failedCount += 1
                                }
                            }
                            cleanedCount += 1
                        } catch {
                            failedCount += 1
                        }
                    }
                }
            }
            if let lcCaches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
                fm.fileExists(atPath: lcCaches.path) {
                let cacheItems = try fm.contentsOfDirectory(at: lcCaches, includingPropertiesForKeys: nil)
                for item in cacheItems {
                    do {
                        try fm.removeItem(at: item)
                    } catch {
                        failedCount += 1
                    }
                }
                cleanedCount += 1
            }

            if failedCount == 0 {
                if cleanedCount == 0 {
                    // 3.8.515（L39）：同上，@State 写回主线程再写。
                    await MainActor.run {
                        successInfo = "lc.settings.noCacheToClean".loc
                        successShow = true
                    }
                } else {
                    await MainActor.run {
                        successInfo = "lc.settings.cleanCacheComplete".loc
                        successShow = true
                    }
                }
            } else {
                // 3.8.541（L152）：有失败时报已清数 + 失败数，不报成功。
                // 本机缓存列目录失败仍走外层 catch（已是最后一步，
                // 后面无别的 App 要清）；其余失败都已按项记数。
                await MainActor.run {
                    errorInfo = "已清理 \(cleanedCount) 个容器缓存，\(failedCount) 项清理失败（仍在原处）"
                    errorShow = true
                }
            }
        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
        }
    }

    // 备份时间显示：优先 manifest 里记录的，旧备份没有就用 manifest 文件修改时间
    /// 文件夹递归总大小（备份体积显示用，后台线程算）
    static func folderSize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey, .isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            // 3.8.317：软链目录不跟进——枚举器默认会钻进软链指
            // 向的目录，链回祖先就是死循环，统计永远算不完
            // （用户 2026-11-06 21:46 真机实证：数据管理
            // “正在统计…”一直卡住）。软链本身不计大小（目标
            // 在树内由实路径计一次，树外本就不该计）。
            if let values = try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
               values.isSymbolicLink == true {
                if values.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func backupSizeText(_ size: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return fmt.string(fromByteCount: size)
    }

    func backupSizeLabel(for folderURL: URL) -> String {
        guard let size = backupSizes[folderURL] else {
            return "计算中…"
        }
        return backupSizeText(size)
    }

    /// 导出全部 CZF 设置：直接落盘，不再弹保存位置选择——
    /// 本地文稿根目录一份；选了「iCloud 备份文件夹」的话，
    /// 那个文件夹里自动也存一份（与 App 备份同处）
    func exportCZFSettings() {
        let (local, extName, extFailed) = Self.writeCZFSettingsBackup()
        if local != nil {
            if let extName {
                settingsTransferMessage = "设置备份已存好（CZFSettingsBackup.json）：本地文稿根目录一份，你选的备份文件夹「\(extName)」里也一份"
            } else if extFailed {
                settingsTransferMessage = "设置备份已存到本地文稿根目录（CZFSettingsBackup.json），但写进你选的备份文件夹失败了（iCloud 未同步或文件夹不可用），仅本地有这份"
            } else {
                settingsTransferMessage = "设置备份已存到本地文稿根目录（CZFSettingsBackup.json）。在下面选好「iCloud 备份文件夹」后，导出会自动也存一份到那个文件夹"
            }
        } else {
            settingsTransferMessage = "导出失败：设置备份写不进去"
        }
        showSettingsTransferAlert = true
    }

    /// 第六十九版：导出加密设置备份——载荷与明文导出同一份
    /// （czfSettingsBackupPayloadData），加密后写
    /// CZFSettingsBackup-加密.json：本地文稿根目录一份、选了
    /// 备份文件夹的话那边也一份，与明文导出口径相同。明文那份
    /// CZFSettingsBackup.json 及其自动刷新一概不碰。密码只在
    /// 本函数参数里活一趟，不存任何地方。PBKDF2 60 万次迭代
    /// 放后台跑，不冻界面。
    func exportCZFSettingsEncrypted(password: String) {
        Task.detached {
            guard let plain = Self.czfSettingsBackupPayloadData(),
                  let encrypted = CZFSettingsBackupCrypto.encrypt(plainData: plain, password: password) else {
                await MainActor.run {
                    settingsTransferMessage = "导出失败：加密设置备份没能生成"
                    showSettingsTransferAlert = true
                }
                return
            }
            let fm = FileManager.default
            let fileName = CZFSettingsBackupCrypto.encryptedFileName
            var localOK = false
            var extName: String? = nil
            var extFailed = false
            if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
                localOK = (try? encrypted.write(to: docs.appendingPathComponent(fileName), options: .atomic)) != nil
            }
            if let extURL = Self.externalBackupFolderURL() {
                do {
                    try encrypted.write(to: extURL.appendingPathComponent(fileName), options: .atomic)
                    extName = extURL.lastPathComponent
                } catch {
                    extFailed = true
                }
            }
            await MainActor.run {
                if localOK {
                    if let extName {
                        settingsTransferMessage = "加密设置备份已存好（\(fileName)）：本地文稿根目录一份，你选的备份文件夹「\(extName)」里也一份。导入时要输这次设的密码，忘了就恢复不了"
                    } else if extFailed {
                        settingsTransferMessage = "加密设置备份已存到本地文稿根目录（\(fileName)），但写进你选的备份文件夹失败了（iCloud 未同步或文件夹不可用），仅本地有这份。导入时要输这次设的密码"
                    } else {
                        settingsTransferMessage = "加密设置备份已存到本地文稿根目录（\(fileName)）。导入时要输这次设的密码，忘了就恢复不了"
                    }
                } else {
                    settingsTransferMessage = "导出失败：加密设置备份写不进去"
                }
                showSettingsTransferAlert = true
            }
        }
    }

    /// 设置字典写回（不弹提示，供手动导入和恢复共用）：
    /// App Group 表先判——App Group 里的 CZF 键若按 CZF 前缀
    /// 走会误写标准库，界面读 App Group 就等于没恢复；再判
    /// CZF 前缀/标准扩展表 → 标准库；其余未知键一律不写
    /// （旧备份只有 CZF 键时行为不变，证书、书签这类敏感/
    /// 设备键就算进了文件也不会被导入）。返回（写回项数，
    /// 本次是否含排序键）。
    @discardableResult
    static func applySettingsDictionary(_ dict: [String: Any]) -> (count: Int, sortRestored: Bool) {
        var count = 0
        // 3.8.900（L599-A #1/#2）：恢复前先记下宿主代理与轮换开关的现值——下面循环直写 CZF 键，值变了要补开关副作用（见循环后）；现值必须在写之前取。
        let czfHostProxyBefore = CZFVPNManager.isHostProxyEnabled
        let czfAutoRotateBefore = CZFVPNManager.isAutoRotateEnabled
        // 3.8.900（L600-A #1）：恢复前先记下核心“上次开着”位——下面循环直写 CZF 键会把它也写回备份里的旧值（见循环后），现值必须在写之前取。
        let czfCoreWasRunningBefore = UserDefaults.standard.object(forKey: "CZFVPNCoreWasRunning") as? Bool
        for (key, value) in dict {
            if Self.settingsBackupAppGroupKeys.contains(key) {
                LCUtils.appGroupUserDefault.set(value, forKey: key)
                count += 1
            } else if key.hasPrefix("CZF") || Self.settingsBackupExtraStandardKeys.contains(key) {
                UserDefaults.standard.set(value, forKey: key)
                count += 1
            }
        }
        // 3.8.900（L600-A #1）：核心“上次开着”位是运行态、不是设置——备份写盘时核心在跑就记 true，亲手停核心后 stop() 已写回 false；恢复直写会把旧 true 写回来，下次进前台 prewarmIfNeeded（LCTabView onAppear/回前台，ignoringSuppression: true）见 true 就把刚亲手停的核心又起回来。恢复不碰它，留现值。
        if let czfCoreWasRunningBefore {
            UserDefaults.standard.set(czfCoreWasRunningBefore, forKey: "CZFVPNCoreWasRunning")
        } else {
            UserDefaults.standard.removeObject(forKey: "CZFVPNCoreWasRunning")
        }
        // 3.8.900（L599-A #1）：恢复把宿主代理开关翻了——备份含全部 CZF 前缀键（writeCZFSettingsBackup 按前缀扫），恢复按前缀直写 UserDefaults，Toggle 的 onChange（S:744-777）走不到：关了不排待停（核心无限空转）、开了不起核心（开关显示开、源下载却直连）。只在值真变了时补副作用，与现值相同是空操作；排停走主线程（读坞表 @Published），与 S 同款口径。
        if let czfHostProxyRestored = dict["CZFVPNHostProxyEnabled"] as? Bool, czfHostProxyRestored != czfHostProxyBefore {
            if czfHostProxyRestored {
                CZFVPNManager.czfCoreStartQueue.async {
                    CZFVPNManager.shared.ensureRunningForHost()
                }
            } else {
                DispatchQueue.main.async {
                    if #available(iOS 16.0, *),
                       (MultitaskMode(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCMultitaskMode")) ?? .virtualWindow) == .virtualWindow {
                        let stillHasFlagged = MultitaskDockManager.shared.apps.contains { app in
                            guard let info = app.appInfo else { return false }
                            return CZFVPNManager.isEnabled(for: info)
                        }
                        CZFVPNManager.shared.noteRunningAppsChanged(stillHasFlagged: stillHasFlagged)
                    } else if #available(iOS 16.0, *) {
                        CZFVPNManager.shared.noteRunningAppsChanged(stillHasFlagged: false)
                    }
                }
            }
        }
        // 3.8.900（L599-A #2）：恢复把轮换开关翻成开——同款绕过：setAutoRotate(true) 才排巡检，恢复直写键不排，开关显示开、死节点却不轮换；翻成关时巡检入口守卫自愈（rotateCheck 验开关），只补开那路。
        if let czfAutoRotateRestored = dict["CZFVPNAutoRotate"] as? Bool, czfAutoRotateRestored != czfAutoRotateBefore, czfAutoRotateRestored {
            CZFVPNManager.setAutoRotate(true)
        }
        // 排序键写回来了：当场让排序管理器重读重排，列表立即
        // 按恢复的顺序走，不用等重启（以前只改了 defaults，
        // 内存里的 customSortOrder 还是旧的，看着像没恢复）。
        // 新1：方案键也算排序键，reloadSortSettings 会一并重读方案。
        let sortRestored = dict["LCCustomSortOrder"] != nil || dict["LCAppSortType"] != nil || dict["LCCustomSortSchemes"] != nil || dict["LCCustomSortSchemeCurrent"] != nil
        if sortRestored {
            DispatchQueue.main.async { LCAppSortManager.shared.reloadSortSettings() }
        }
        // 3.8.316：固定区顺序也当场重读——CZFPinnedPanelApps
        // 与快捷行 CZFPanelCustomShortcuts 都已在导出里（前者
        // 在 AppGroup 白名单，后者走 CZF 前缀扫描），导入写回
        // 后固定区 store 内存还是旧的，不重读看着像没恢复；
        // 快捷行是面板 onAppear 时现读 customShortcuts，下次
        // 打开即按新顺序走，无需另调。
        if dict["CZFPinnedPanelApps"] != nil {
            DispatchQueue.main.async { CZFPinnedAppsStore.shared.reload() }
        }
        // 优5（3.8.277）：节点列表/活动下标写回来了：核心在跑
        // 时经现成入口重启切过去（applyActiveNodeChange 只在
        // 活动链接真变了时重启；测速窗口内推迟到收尾跟随），
        // 不需重启 App；核心停着下次启动现读。起核心是同步
        // 阻塞的 CGoInvoke，放 detached 跑，不冻调用线程
        //（导入在主线程、恢复在后台任务里都一样）。
        if dict["CZFVPNNodeLinks"] != nil || dict["CZFVPNNodeLink"] != nil || dict["CZFVPNActiveNodeIndex"] != nil {
            Task.detached(priority: .userInitiated) { CZFVPNManager.shared.applyRestoredNodeSettings() }
        }
        return (count, sortRestored)
    }

    /// 恢复时找设置备份并写回（只给完整恢复用，登录态恢复不
    /// 碰全局设置）：跟恢复源同侧优先（iCloud 恢复用外部根
    /// 的那份，本地恢复用文稿根的那份），首选没有再试另一侧；
    /// 两边都没有返回 found=false。返回（写回项数，找到没有，
    /// 本次是否含排序键）。
    static func restoreCZFSettings(for backupURL: URL) async -> (imported: Int, found: Bool, sortRestored: Bool) {
        let fm = FileManager.default
        let localJSON = fm.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("CZFSettingsBackup.json")
        var candidates: [URL] = []
        if let extURL = Self.externalBackupFolderURL() {
            let extJSON = extURL.appendingPathComponent("CZFSettingsBackup.json")
            if backupURL.path.hasPrefix(extURL.path + "/") {
                candidates.append(extJSON)
                if let l = localJSON { candidates.append(l) }
            } else {
                if let l = localJSON { candidates.append(l) }
                candidates.append(extJSON)
            }
        } else if let l = localJSON {
            candidates.append(l)
        }
        for url in candidates {
            // 设置 JSON 在外部 iCloud 根，不在门/wait 覆盖内：
            // 占位时主线程现读会堵下载；只把 Data 放 detached，
            // 解析 + 写回仍在调用方线程（与钥匙串导入同款分工）。
            guard let data = await Task.detached { try? Data(contentsOf: url) }.value,
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let applied = Self.applySettingsDictionary(dict)
            return (applied.count, true, applied.sortRestored)
        }
        return (0, false, false)
    }

    /// 导入设置备份：只认 CZF 开头的键和两张扩展表，逐个写回
    /// 对应 UserDefaults（标准库/App Group 分流见
    /// applySettingsDictionary）。JSON 数字回来是 NSNumber，
    /// UserDefaults 读写都认，不用特殊处理
    func importCZFSettings(from url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        // 3.8.502（L24）：fileImporter 选的文件可能在 iCloud Drive 且未下载——
        // Data(contentsOf:) 在占位文件上会触发隐式下载、同步堵主线程
        //（493 manifest 同款；慢网下主线程被堵久了看门狗杀进程，看着就是
        // 导入时卡死闪退）。读字节放 Task.detached，安全域在读完前一直持有。
        guard let data = await Task.detached { try? Data(contentsOf: url) }.value,
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            // 3.8.516（L40）：本函数从 fileImporter 的裸 Task 调来、
            // 不在主 actor 上（L32/L38/L39 同款），
            // settingsTransferMessage/showSettingsTransferAlert
            // 是 @State，离主线程写报 Publishing changes、导入
            // 结果提示可能不弹；回主线程再写。applySettingsDictionary
            // 本身只写 UserDefaults + 主线程 dispatch 重读，不动。
            await MainActor.run {
                settingsTransferMessage = "导入失败：这个文件不是有效的设置备份"
                showSettingsTransferAlert = true
            }
            return
        }
        // 第六十九版：加密信封先拦截——按魔数认出是加密备份就
        // 存下信封、弹密码框，解密走 decryptAndImportEncryptedSettings；
        // 未加密的老备份照旧直走下面的 applySettingsDictionary，一字不变。
        if CZFSettingsBackupCrypto.isEncryptedBackup(dict) {
            await MainActor.run {
                pendingEncryptedEnvelope = dict
                importDecryptPassword = ""
                importDecryptError = nil
                showImportDecryptSheet = true
            }
            return
        }
        let (count, sortRestored) = Self.applySettingsDictionary(dict)
        // 优5（3.8.277）：恢复/导入后热生效的范围变了——手势、
        // 多任务栏、节点无需重启即生效（节点在核心运行时自动
        // 重连），定时、窗口模式与窗口位置下次打开 App 时生效。
        // 旧文案“重启后全部生效”已不准确，改掉。
        let hotNote = "手势、多任务栏、节点、分组已直接生效（核心在跑时节点自动重连），定时、窗口模式与窗口位置下次打开 App 时生效"
        await MainActor.run {
            settingsTransferMessage = sortRestored
                ? "已导入 \(count) 项设置，App 排序已直接恢复；\(hotNote)"
                : "已导入 \(count) 项设置；\(hotNote)"
            showSettingsTransferAlert = true
        }
    }

    /// 第六十九版：加密设置备份输完密码后的解密 + 导入——解密
    /// 在后台跑（PBKDF2 迭代耗时），解出的明文字节按普通设置
    /// 备份解析、走与未加密导入完全同一条 applySettingsDictionary，
    /// 不半导入：解密或解析任一步失败都不写任何设置。密码不对
    /// 留在 sheet 里报错重试；文件损坏关 sheet 走总提示。
    func decryptAndImportEncryptedSettings() {
        guard let envelope = pendingEncryptedEnvelope else { return }
        let password = importDecryptPassword
        Task.detached {
            switch CZFSettingsBackupCrypto.decrypt(envelope: envelope, password: password) {
            case .wrongPassword:
                await MainActor.run {
                    importDecryptError = "密码不对，再试一次"
                }
            case .corrupted:
                await MainActor.run {
                    showImportDecryptSheet = false
                    pendingEncryptedEnvelope = nil
                    importDecryptPassword = ""
                    settingsTransferMessage = "导入失败：这个加密备份文件已损坏，解不开"
                    showSettingsTransferAlert = true
                }
            case .success(let plain):
                guard let dict = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
                    await MainActor.run {
                        showImportDecryptSheet = false
                        pendingEncryptedEnvelope = nil
                        importDecryptPassword = ""
                        settingsTransferMessage = "导入失败：这个加密备份文件已损坏，解不开"
                        showSettingsTransferAlert = true
                    }
                    return
                }
                let (count, sortRestored) = Self.applySettingsDictionary(dict)
                // 热生效说明与未加密导入同文（优5 口径）。
                let hotNote = "手势、多任务栏、节点、分组已直接生效（核心在跑时节点自动重连），定时、窗口模式与窗口位置下次打开 App 时生效"
                await MainActor.run {
                    showImportDecryptSheet = false
                    pendingEncryptedEnvelope = nil
                    importDecryptPassword = ""
                    settingsTransferMessage = sortRestored
                        ? "已导入 \(count) 项设置，App 排序已直接恢复；\(hotNote)"
                        : "已导入 \(count) 项设置；\(hotNote)"
                    showSettingsTransferAlert = true
                }
            }
        }
    }

    // #23：Backups 树单次遍历——原来恢复 sheet 里每个备份各
    // 递归扫一遍（N 个备份 = N 遍整树），现在每个根目录只扫
    // 一遍、按顶级文件夹归集大小；本地 + iCloud 两个根各一遍
    func refreshBackupSizes() {
        let localFolders = backupFolderList
        let externalFolders = externalBackupFolderList
        let extRoot = Self.externalBackupFolderURL()
        DispatchQueue.global(qos: .utility).async {
            var map: [URL: Int64] = [:]
            let fm = FileManager.default
            if let docsURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
                Self.accumulateSizes(into: &map, folders: localFolders, root: docsURL.appendingPathComponent("Backups"), fm: fm)
            }
            if let extURL = extRoot {
                Self.accumulateSizes(into: &map, folders: externalFolders, root: extURL, fm: fm)
            }
            DispatchQueue.main.async {
                backupSizes = map
            }
        }
    }

    // 3.8.668（B-3）：后台拉 iCloud 备份 manifest——恢复页进页时
    // 未下载的 manifest 只触发下载、不在主线程等；落地后刷新
    // 外部备份列表，排序/筛选按真 manifest 修正（与
    // refreshBackupSizes 同款后台刷新模式）。只拉 manifest.json
    // 一个文件，不拉整个备份；已下载的不重复拉；10 秒内没下完
    // 也不卡——mtime 兜底已保住排序，范围仍按“未知保留”。
    func czfPrefetchExternalManifests() {
        guard Self.externalBackupFolderURL() != nil else { return }
        let folders = externalBackupFolderList
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            var pending: [URL] = []
            for folder in folders {
                let manifestURL = folder.appendingPathComponent("manifest.json")
                if !Self.isFileDownloaded(manifestURL, underExternal: true) {
                    pending.append(manifestURL)
                    try? fm.startDownloadingUbiquitousItem(at: manifestURL)
                }
            }
            guard !pending.isEmpty else { return }
            for _ in 0..<20 {
                Thread.sleep(forTimeInterval: 0.5)
                if pending.allSatisfy({ Self.isFileDownloaded($0, underExternal: true) }) { break }
            }
            guard pending.contains(where: { Self.isFileDownloaded($0, underExternal: true) }) else { return }
            DispatchQueue.main.async {
                self.externalBackupFolderList = Self.externalBackupFolderURL() != nil ? self.backupFolders(fromExternal: true) : []
            }
        }
    }

    // 单次枚举一棵树、按顶级文件夹归集文件大小。相对路径必须
    // 先解符号链接再剥前缀：枚举器给 /private/var，容器路径
    // 是 /var，直接拼会脏（v146 修过的同款坑）
    static func accumulateSizes(into map: inout [URL: Int64], folders: [URL], root: URL, fm: FileManager) {
        for folder in folders { map[folder] = 0 }
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey, .isDirectoryKey], options: [.skipsHiddenFiles]) else { return }
        for case let fileURL as URL in enumerator {
            // 3.8.317：同 folderSize——软链目录不跟进，防链回
            // 祖先的死循环把恢复 sheet 的按备份大小也卡死。
            if let values = try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
               values.isSymbolicLink == true {
                if values.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard let rel = Self.relativePath(of: fileURL, under: root),
                  let top = rel.split(separator: "/").first.map(String.init),
                  let folder = folders.first(where: { $0.lastPathComponent == top }) else { continue }
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                map[folder, default: 0] += Int64(size)
            }
        }
    }

    func backupDateText(for folderURL: URL) -> String {
        let manifestURL = folderURL.appendingPathComponent("manifest.json")
        // 行日期跑在 body 主线程：iCloud 源 manifest 未下载时
        // Data(contentsOf:) 会触发隐式下载、慢网卡住界面；
        // 未同步跳过 Data 读、直接走下面 mtime 兜底（纯元数据，
        // 与读失败同款路径），绝不为了一行日期去拉下载。
        let manifestDownloaded: Bool = {
            guard let extURL = Self.externalBackupFolderURL(),
                  folderURL.path.hasPrefix(extURL.path + "/") else { return true }
            return Self.isFileDownloaded(manifestURL, underExternal: true)
        }()
        if manifestDownloaded,
           let data = try? Data(contentsOf: manifestURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
           let dateStr = json["backupDate"], !dateStr.isEmpty {
            return "备份时间：\(dateStr)"
        }
        let fm = FileManager.default
        let date = (try? fm.attributesOfItem(atPath: manifestURL.path))?[.modificationDate] as? Date
            ?? (try? fm.attributesOfItem(atPath: folderURL.path))?[.modificationDate] as? Date
        if let date {
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd HH:mm"
            return "备份时间：\(fmt.string(from: date))"
        }
        return ""
    }

    // 3.8.567（L318-3）：行副标题追加 manifest dataUUID 前 8 位——
    // 同款多开备份夹名只差实例后缀（旧备份甚至没后缀），只看名
    // 分不出是哪个分身的备份；manifest 里有 dataUUID，拼上前 8 位
    // 一眼认出归属。没 manifest/没 dataUUID/未下载时不拼
    //（czfDownloadedManifestInfo 同款主线程守卫，不触发下载）。
    static func czfBackupUUIDSuffix(for folderURL: URL) -> String {
        guard let uuid = Self.czfDownloadedManifestInfo(of: folderURL)?.dataUUID, !uuid.isEmpty else { return "" }
        return " · \(uuid.prefix(8))"
    }

    func backupFolders(fromExternal: Bool) -> [URL] {
        let fm = FileManager.default
        var allFolders: [URL] = []
        if fromExternal {
            if let extURL = Self.externalBackupFolderURL(),
               let folders = try? fm.contentsOfDirectory(at: extURL, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles) {
                allFolders += folders
            }
        } else if let docsURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            let backupsURL = docsURL.appendingPathComponent("Backups")
            if let folders = try? fm.contentsOfDirectory(at: backupsURL, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles) {
                allFolders += folders
            }
        }
        return allFolders.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate ?? Date.distantPast) ?? Date.distantPast > (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate ?? Date.distantPast) ?? Date.distantPast }
    }

    // 恢复 sheet 的一行：本地/iCloud 两个区共用同一行式样
    /// v216：清单预览的一行。空备份用红字直标（纯文本弹窗
    /// 做不到着色，预览 sheet 里可以——这是预览存在的意义之一）。
    @ViewBuilder
    func previewRow(for item: BackupPreviewItem) -> some View {
        VStack(alignment: .leading, spacing: LCTheme.Spacing.xs) {
            HStack {
                Text(item.displayName)
                    .font(.headline)
                if item.isEmptyBackup {
                    Text("空备份：恢复会是 0 个")
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }
            Text(previewDetailLine(for: item))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    func previewDetailLine(for item: BackupPreviewItem) -> String {
        var parts: [String] = [item.folderName]
        switch item.scope {
        case "full": parts.append("完整")
        case "login": parts.append("登录态")
        case "keychain": parts.append("仅钥匙串")
        default: parts.append("未知范围")
        }
        if !item.backupDate.isEmpty { parts.append(item.backupDate) }
        parts.append("容器 \(item.containerCount) 个")
        if let kc = item.keychainCount {
            parts.append(item.keychainSynced ? "钥匙串 \(kc) 条" : "钥匙串 \(kc) 条（部分未同步）")
        } else {
            parts.append("钥匙串：无快照")
        }
        if let sf = item.sessionFileCount {
            parts.append(sf > 100000 ? "会话文件 100000+ 个" : "会话文件 \(sf) 个")
        } else if item.scope == "full" || item.scope.isEmpty {
            parts.append("会话文件含在整容器里")
        }
        if item.hasAppBundle { parts.append("含安装包") }
        return parts.joined(separator: " · ")
    }

    // 3.8.307：恢复列表排序/筛选——时间按 manifest backupDate
    // 倒序（新→旧，字符串本身是 yyyy-MM-dd HH:mm，字典序即
    // 时间序）；名字按文件夹名不区分大小写；只看登录态按
    // manifest scope == "login"。每行 manifest 只读一次，
    // 列表几十个以内，现场读够用。
    // 3.8.527（L54）：排序/筛选改读 czfDownloadedManifestInfo——
    // 原来直接调 manifestInfo（Data(contentsOf:) 无已下载守
    // 卫），iCloud 外部备份的 manifest 没同步到本机时，body
    // 求值会在主线程同步触发隐式下载、排序还是 O(n log n)
    // 次重复读，点恢复就卡界面；未下载的按无 manifest 处理
    //（日期空排最后、登录态筛选不过滤出它），与日期行/
    // 预览的回落口径一致。
    private func applyBackupSortFilter(to folders: [URL]) -> [URL] {
        var list = folders
        if backupLoginOnlyFilter {
            // 3.8.668（B-3）：manifest 未下载时范围未知——未知的不筛掉、
            // 仍显示（原来 nil != "login" 直接筛掉，iCloud 备份一开
            // 开关就消失）；manifest 下完后后台拉取（见
            // czfPrefetchExternalManifests）落地、列表刷新即按真范围筛。
            list = list.filter { folder in
                guard let info = Self.czfDownloadedManifestInfo(of: folder) else { return true }
                return info.scope == "login"
            }
        }
        if backupSortMode == 1 {
            list.sort { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
        } else {
            // 3.8.668（B-3）：日期取数改走 czfBackupSortDateString——
            // 与 backupDateText 同款 mtime 兜底，manifest 未下载时
            // 排序位置与行显示日期一致，不再沉底。
            list.sort { Self.czfBackupSortDateString(of: $0) > Self.czfBackupSortDateString(of: $1) }
        }
        // 3.8.668（F-1）：搜索在排序/筛选之后再滤（App 页同款
        // 先筛后搜）——比文件夹名（含 App 名 + 分身后缀）+ 已下载
        // manifest 的 displayName；未下载 manifest 的只比文件夹名，
        // 不触发 iCloud 下载。
        if !czfBackupSearchText.isEmpty {
            list = list.filter { folder in
                folder.lastPathComponent.localizedCaseInsensitiveContains(czfBackupSearchText)
                    || (Self.czfDownloadedManifestInfo(of: folder)?.displayName ?? "").localizedCaseInsensitiveContains(czfBackupSearchText)
            }
        }
        return list
    }
    private var sortedLocalBackups: [URL] { applyBackupSortFilter(to: backupFolderList) }
    private var sortedExternalBackups: [URL] { applyBackupSortFilter(to: externalBackupFolderList) }

    // 3.8.668（B-3）：排序/筛选用的备份日期字符串——已下载 manifest
    // 用 backupDate，未下载时回落文件夹/manifest 的 mtime（与
    // backupDateText 同款兜底、同一格式 yyyy-MM-dd HH:mm），
    // 字典序即时间序；都读不到返回 ""（沉底）。只读元数据，
    // 不触发 iCloud 下载。
    static func czfBackupSortDateString(of folderURL: URL) -> String {
        if let date = Self.czfDownloadedManifestInfo(of: folderURL)?.backupDate, !date.isEmpty {
            return date
        }
        let fm = FileManager.default
        let manifestURL = folderURL.appendingPathComponent("manifest.json")
        let mtime = (try? fm.attributesOfItem(atPath: manifestURL.path))?[.modificationDate] as? Date
            ?? (try? fm.attributesOfItem(atPath: folderURL.path))?[.modificationDate] as? Date
        guard let mtime else { return "" }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt.string(from: mtime)
    }

    @ViewBuilder
    func restoreRow(for folderURL: URL) -> some View {
        HStack {
            VStack(alignment: .leading) {
                HStack(spacing: LCTheme.Spacing.xs) {
                    Text(folderURL.lastPathComponent)
                        .font(.headline)
                        // 3.8.310：名字只显示一行（用户斥“app 名字
                        // 都挡住了”——大按钮把名字栏挤窄，名字折
                        // 成两三行；按钮改小后名字有地方了，一行
                        // 放不下就截断，不再折行）。
                        .lineLimit(1)
                    // 3.8.281：锁了的备份行首挂 🔒
                    if lockedBackupNames.contains(folderURL.lastPathComponent) {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundColor(.orange)
                            // 无障碍：纯图标状态徽标补标签，文案沿用
                            // 本页正文的“已锁定”说法。
                            .accessibilityLabel("已锁定")
                    }
                    // 3.8.306：钥匙串健康色——绿=有令牌、橙=快照为空、
                    // 红=无快照；iCloud 未下载时不显示
                    if let health = Self.backupKeychainHealth(folderURL) {
                        HStack(spacing: 2) {
                            Image(systemName: "circle.fill")
                                .font(.system(size: 6))
                                .foregroundColor(health == "ok" ? .green : health == "empty" ? .orange : .red)
                            Text(health == "ok" ? "钥匙串" : health == "empty" ? "快照空" : "无快照")
                                .font(.caption2)
                                .foregroundColor(health == "ok" ? .green : health == "empty" ? .orange : .red)
                        }
                    }
                }
                Text("\(backupDateText(for: folderURL)) · \(backupSizeLabel(for: folderURL))\(Self.backupScopeBadge(folderURL))\(Self.czfBackupUUIDSuffix(for: folderURL))")
                    .font(.caption)
                    .foregroundColor(.gray)
                    .lineLimit(1)
            }
            // v216：点行文本区先看清单预览（恢复/导出按钮仍是
            // 自己的动作，不被手势抢；预览里的“恢复”走同一条
            // pendingRestoreURL + scope 弹窗路）
            .contentShape(Rectangle())
            .onTapGesture {
                previewFolderURL = folderURL
                // 先弹 sheet 给加载反馈：清单枚举在后台算，
                // 算完再填表；连点两行时只认最后一次（先算完的
                // 旧结果不覆盖新行），防异步时序错位。
                previewItems = []
                previewLoading = true
                showBackupPreview = true
                Task {
                    let items = await Self.previewItems(for: folderURL)
                    // 3.8.537（L64）：本 Task 在 onTapGesture 的裸
                    // 闭包里、Swift 5 下不继承 body 的 @MainActor，
                    // await 之后走全局执行器；previewFolderURL/
                    // previewItems/previewLoading 全是 @State，回
                    // 主线程再读再写（L44/L61-4 同款）。读也在
                    // 同一跳里，“只认最后一次”的时序逻辑不变。
                    await MainActor.run {
                        if previewFolderURL == folderURL {
                            previewItems = items
                            previewLoading = false
                        }
                    }
                }
            }
            Spacer()
            // 3.8.282：锁开关放行上（不只左滑）：用户说“锁定备份
            // 开关没看到”——左滑才有的入口太藏，行内直接给一个
            // 锁钮（橙=已锁，灰=未锁），点一下即锁/解锁
            // 3.8.307：三个按钮都加大触摸区——锁钮给 44pt
            // 最小边（图标小但手能点中），恢复/导出用大号
            // 控件，行内按钮不再挤在一起误点
            // 3.8.310：用户斥恢复行按钮太大太丑、App 名字都
            // 被挡住了——恢复/导出改回常规尺寸，名字栏有地方
            // 了（名字另加 lineLimit(1) 不再折行）。
            Button {
                toggleBackupLock(folderName: folderURL.lastPathComponent)
            } label: {
                Image(systemName: lockedBackupNames.contains(folderURL.lastPathComponent) ? "lock.fill" : "lock.open")
                    .foregroundColor(lockedBackupNames.contains(folderURL.lastPathComponent) ? .orange : .secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            // 无障碍：纯图标按钮补标签，文案与同动作的左滑
            // 菜单项逐字一致（锁定时“解锁”、未锁定时“锁定”）。
            .accessibilityLabel(lockedBackupNames.contains(folderURL.lastPathComponent) ? "解锁" : "锁定")
            .buttonStyle(.plain)
            Button {
                // 3.8.404：范围选择独立成页——置位后由行尾隐藏
                // NavigationLink 程序化推入 CZFScopeChoiceView。
                czfRowRestoreScopeURL = folderURL
            } label: {
                HStack {
                    Image(systemName: "arrow.clockwise.circle")
                    Text("恢复")
                }
                .foregroundColor(LCThemeColor.accent)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            Button {
                presentExportPicker(for: folderURL)
            } label: {
                HStack {
                    Image(systemName: "square.and.arrow.up")
                    Text("导出")
                }
                .foregroundColor(LCThemeColor.accent)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        }
        // 3.8.404：行“恢复”的范围选页——List 行里直接放
        // NavigationLink 会在行尾多一个 chevron，改用隐藏链接 +
        // isActive 程序化推入（NavigationView 语境、iOS 15 可用；
        // isActive 在 iOS 16+ 已弃用但仍可编译运行）。
        .background(
            NavigationLink(
                destination: CZFScopeChoiceView(
                    isBackup: false,
                    apps: [],
                    restoreAll: false,
                    restoreURL: folderURL,
                    restoreFolders: [],
                    isDirectEntry: false,
                    onChoose: { loginOnly in
                        self.pendingRestoreURL = folderURL
                        self.pendingRestoreAll = false
                        self.doRestoreScope(loginOnly: loginOnly)
                    }
                ),
                isActive: Binding(
                    get: { czfRowRestoreScopeURL == folderURL },
                    set: { active in if !active { czfRowRestoreScopeURL = nil } }
                ),
                label: { EmptyView() }
            )
            .hidden()
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                // 删单个备份原来左滑直接删（删全部反而有
                // 确认框）：备份含整套数据/登录态，误滑
                // 不可恢复，先确认再删
                pendingDeleteBackupURL = folderURL
                showDeleteBackupConfirm = true
            } label: {
                Label("删除", systemImage: "trash")
            }
            // 3.8.281：锁/解锁（删锁定的要先解锁，见 deleteBackup）
            Button {
                toggleBackupLock(folderName: folderURL.lastPathComponent)
            } label: {
                Label(lockedBackupNames.contains(folderURL.lastPathComponent) ? "解锁" : "锁定", systemImage: lockedBackupNames.contains(folderURL.lastPathComponent) ? "lock.open" : "lock")
            }
            .tint(.orange)
            // 第七十二版：把这份备份整个文件夹打包成一个 .zip
            // 导出（比导出文件夹好搬运）；导回来走恢复页「全部」
            // 菜单的「从单文件导入…」。
            Button {
                Task { await exportBackupAsSingleFile(folderURL) }
            } label: {
                Label("导出为单文件", systemImage: "archivebox")
            }
            .tint(LCThemeColor.accent)
            // 第七十五版：单文件加密导出——先照「导出为单文件」
            // 打 zip，再整体加密成一个文件。密码 sheet 挂在恢复
            // 页的 background 叶子上（见 restoreBackupContent）。
            Button {
                pendingEncryptedExportFolderURL = folderURL
                backupExportEncryptPassword = ""
                backupExportEncryptPasswordConfirm = ""
                backupExportEncryptError = nil
                showBackupExportEncryptSheet = true
            } label: {
                Label("导出为单文件（加密）", systemImage: "lock")
            }
            .tint(.orange)
        }
    }

    // 3.8.281：恢复列表里锁/解锁一个备份（写 UserDefaults + 同步
    // 界面用的 @State 集合；锁本身按文件夹名记）。
    func toggleBackupLock(folderName: String) {
        // 解锁要人脸识别（用户 13:16 令“锁住备份要人脸识别才能解开”）：
        // 加锁不用认证（随手就能锁），解锁必须过人脸；鉴权失败/取消
        // 保持锁定不动。3.8.441 锁定 App 解锁同款（authenticateUserForced，
        // 每次都弹，不走 isHiddenAppUnlocked 短路）。
        if lockedBackupNames.contains(folderName) {
            Task {
                let ok = (try? await LCUtils.authenticateUserForced()) ?? false
                guard ok else { return }
                Self.setBackupLocked(folderName, locked: false)
                // 3.8.527（L54）：裸 Task 里 @State 回主线程再写。
                await MainActor.run {
                    self.lockedBackupNames.remove(folderName)
                }
            }
            return
        }
        Self.setBackupLocked(folderName, locked: true)
        lockedBackupNames.insert(folderName)
    }

    func deleteBackup(at backupURL: URL) async {
        // 锁了的备份删除前要先解锁（用户 13:16 令“要解锁才能删除”）：
        // 人脸识别通过后直接删除，删干净了才清锁记录；鉴权失败/
        // 取消不删。3.8.441 锁定 App 解锁同款
        //（authenticateUserForced，每次都弹人脸）。
        if lockedBackupNames.contains(backupURL.lastPathComponent) {
            Task {
                let ok = (try? await LCUtils.authenticateUserForced()) ?? false
                guard ok else {
                    // 3.8.527（L54）：裸 Task 里 @State 回主线程
                    // 再写；删动作在下面那跳做——deleteBackupUnlocked
                    // 已是 async、自己回主线程写状态，不在 MainActor.run
                    // 里 await 它（MainActor.run 的 body 是同步闭包、
                    // 里面不能 await，3.8.460 血泪）。
                    await MainActor.run {
                        self.restoreSheetNotice = "人脸识别未通过，未删除：\(backupURL.lastPathComponent)"
                    }
                    return
                }
                // 3.8.900（L572-6）：deleteBackupUnlocked 已是 async（删文件在后台、
                // 自己回主线程写状态），在 MainActor.run 外面 await 它；锁清除仍在
                // 删完之后同一跳，顺序不动。
                await self.deleteBackupUnlocked(at: backupURL)
                await MainActor.run {
                    // 3.8.543（L73）：锁不能先清再删——原来先清锁
                    // 再调删除，删失败（磁盘错、iCloud 占位）时备份
                    // 还在盘上，锁已没了，等于没过人脸就解锁，违背
                    // “锁住备份要人脸才能解开”。锁按名记、本地与
                    // iCloud 同名共用一把（见 setBackupLocked
                    // 注释），两边都确认没了才清锁记录；任一边还
                    // 在就留着锁，失败提示已由 deleteBackupUnlocked
                    // 写进 restoreSheetNotice。
                    let name = backupURL.lastPathComponent
                    let fm = FileManager.default
                    let localGone: Bool = {
                        guard let docsURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
                        return !fm.fileExists(atPath: docsURL.appendingPathComponent("Backups").appendingPathComponent(name).path)
                    }()
                    let externalGone: Bool = Self.externalBackupFolderURL().map { !fm.fileExists(atPath: $0.appendingPathComponent(name).path) } ?? true
                    if localGone && externalGone {
                        Self.setBackupLocked(name, locked: false)
                        self.lockedBackupNames.remove(name)
                    }
                }
            }
            return
        }
        await deleteBackupUnlocked(at: backupURL)
    }

    /// deleteBackup 的实际删除部分（调用方已保证：未锁定，或已过人脸识别）。
    private func deleteBackupUnlocked(at backupURL: URL) async {
        // 3.8.900（L572-6）：删备份是整树删文件（大备份数 GB、上万小文件），原来
        // 在主线程同步 removeItem，点删除后界面冻住数秒、无进度（L566-5 删 App
        // 同款：删包/删容器放后台才修好）。删文件放后台 detached，删完回主线程
        // 再重载列表/写提示；顺序与原来一致（先删完再重载，幽灵行剔除与 +1 不动）。
        // 外部根先在主线程取好再进后台，不在后台碰书签缓存（L566-5 同款快照：
        // 本函数从裸 Task 调来时不在主线程，externalBackupFolderURL 读静态缓存、
        // 调 startAccessing，不能离主线程读）。
        let externalRoot = await MainActor.run { Self.externalBackupFolderURL() }
        do {
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.removeItem(at: backupURL)
                if let externalRoot {
                    try? FileManager.default.removeItem(at: externalRoot.appendingPathComponent(backupURL.lastPathComponent))
                }
            }.value
        } catch {
            await MainActor.run {
                restoreSheetNotice = "删除失败：\(LCUtils.czfFriendlyError(error))"
            }
            return
        }
        await MainActor.run {
            // 闪退修（删文件 Invalid update，section 3 本地备份
            // 7→7 但删了 1 个）：原来用 removeAll { $0 == url }
            // 逐条删，URL 写法稍有出入（iCloud 书签解析的
            // /private 前缀、编码差异）就会漏删，数据源还剩
            // 7 条、List 却已按删了 1 条算，直接崩。改成删完
            // 从磁盘重载两张列表（与 deleteAllBackups /
            // deleteSelectedBackups 同款），以磁盘为准，数一定
            // 对得上；锁了/删失败时不走这里，数组不动。
            backupFolderList = backupFolders(fromExternal: false)
            externalBackupFolderList = Self.externalBackupFolderURL() != nil ? backupFolders(fromExternal: true) : []
            // 3.8.335 第三修：334 又崩在 iCloud 区——删完重载
            // 仍见文件（iCloud 同步滞后、目录枚举残留），数据源
            // 7→7、List 却按删了 1 个算。重载后再按名字硬性
            // 剔掉已删那条（按 lastPathComponent，不靠 URL 相等），
            // 数一定对得上；再 +1 逼 List 整体重建、不走 diff，
            // 两道保险，整类 Invalid update 绕过去。
            let deletedName = backupURL.lastPathComponent
            backupFolderList.removeAll { $0.lastPathComponent == deletedName }
            externalBackupFolderList.removeAll { $0.lastPathComponent == deletedName }
            backupListVersion += 1
            // 3.8.527（L54）：删完重算大小——backupSizes 里还留
            // 着已删 URL 的旧条目，toolbar 总占用行的 count
            // 对不上就直接不显示，直到下次重进恢复 sheet。
            refreshBackupSizes()
            // 反馈只写 sheet 底部的提示行：不关 sheet、不弹外
            // 层提示——删完留在列表里继续操作，跨层弹提示是
            // 前两版按钮点不动的根源
            restoreSheetNotice = "已删除备份：\(backupURL.lastPathComponent)"
        }
    }

    func deleteAllBackups() async {
        // 3.8.559（L90）：真删掉的名（下面重载后按名硬剔幽灵行用；锁了跳过的还在盘上、不进这里）。
        // 3.8.900（L572-6）：删文件放后台（同 deleteBackupUnlocked）——原来整批
        // removeItem 全在主线程，大备份一多界面冻住数秒。快照（待删列表 + 锁跳过
        // 数）在 MainActor.run 里取（L566-5 同款：本函数从裸 Task 调来时不在主
        // 线程，@State 列表不能离主线程读），删文件在 detached 里做、返回删掉的
        // 名与数，再回主线程重载/写提示，顺序不动。
        let (urlsToDelete, lockedSkipped) = await MainActor.run {
            // 3.8.281：锁了的不删
            var lockedSkipped = 0
            // 本地+iCloud 同一份备份（同名）只算一次：两边各删一份
            // 是对的，但计数按 URL 涨两次，用户看到的“已删除 N 个”虚高。
            var countedNames: Set<String> = []
            let urlsToDelete = (backupFolderList + externalBackupFolderList).filter { url in
                let name = url.lastPathComponent
                if lockedBackupNames.contains(name) {
                    if countedNames.insert(name).inserted {
                        lockedSkipped += 1
                    }
                    return false
                }
                return true
            }
            return (urlsToDelete, lockedSkipped)
        }
        let deletedResult = await Task.detached(priority: .userInitiated) {
            var deleted = 0
            var deletedNames: Set<String> = []
            var counted: Set<String> = []
            for url in urlsToDelete {
                let name = url.lastPathComponent
                if (try? FileManager.default.removeItem(at: url)) != nil {
                    deletedNames.insert(name)
                    if counted.insert(name).inserted {
                        deleted += 1
                    }
                }
            }
            return (deleted, deletedNames)
        }.value
        let deleted = deletedResult.0
        let deletedNames = deletedResult.1
        await MainActor.run {
            backupFolderList = backupFolders(fromExternal: false)
            externalBackupFolderList = Self.externalBackupFolderURL() != nil ? backupFolders(fromExternal: true) : []
            // 3.8.335：同 deleteBackup，List 重建、不走 diff。
            backupListVersion += 1
            // 3.8.559（L90）：同 deleteBackupUnlocked 的 3.8.335 第二道保险——重载后 iCloud 枚举滞后仍会列出刚删的文件夹，单删路按名硬剔，批量删原来没剔，幽灵行留在当前打开的恢复 sheet 里（列表只在 onAppear 重载），与底部“已删除 N 个”自相矛盾；只剔真删掉的名。
            backupFolderList.removeAll { deletedNames.contains($0.lastPathComponent) }
            externalBackupFolderList.removeAll { deletedNames.contains($0.lastPathComponent) }
            // 3.8.527（L54）：删完重算大小（同 deleteBackupUnlocked）。
            refreshBackupSizes()
            restoreSheetNotice = "已删除 \(deleted) 个备份" + (lockedSkipped > 0 ? "，\(lockedSkipped) 个已锁定未删" : "")
        }
    }

    // 3.8.283：多选删备份（选择备份 sheet 的删除路）：锁了的
    // 不删，报数；删完刷新两张列表、清勾选、关 sheet，
    // 结果写恢复 sheet 底部的提示行。换机向导的一键恢复不受影响，
    // 它直接调 restoreSelectedBackups，不走这条。
    func deleteSelectedBackups() async {
        // 3.8.900（L572-6）：删文件放后台（同 deleteBackupUnlocked）——原来整批
        // removeItem 全在主线程，多选大备份一删界面冻住数秒。快照（待删列表 + 锁
        // 跳过数 + 外部根）在 MainActor.run 里取（L566-5 同款：本函数从裸 Task
        // 调来时不在主线程，@State 列表与书签缓存不能离主线程读），删文件在
        // detached 里做、返回删掉的名与数，再回主线程重载/清多选态/写提示，顺序不动。
        let (urlsToDelete, lockedSkipped, externalRoot) = await MainActor.run {
            let selected = selectBackupFolders.filter { selectedBackupFolderURLs.contains($0) }
            var lockedSkipped = 0
            let externalRoot = Self.externalBackupFolderURL()
            let urlsToDelete = selected.filter { url in
                if lockedBackupNames.contains(url.lastPathComponent) {
                    lockedSkipped += 1
                    return false
                }
                return true
            }
            return (urlsToDelete, lockedSkipped, externalRoot)
        }
        let deletedResult = await Task.detached(priority: .userInitiated) {
            var deleted = 0
            // 3.8.559（L90）：真删掉的名（下面重载后按名硬剔幽灵行用；锁了跳过的还在盘上、不进这里）。
            var deletedNames: Set<String> = []
            for url in urlsToDelete {
                if (try? FileManager.default.removeItem(at: url)) != nil {
                    deleted += 1
                    deletedNames.insert(url.lastPathComponent)
                    // 3.8.306：多选删也清 iCloud 份——合并列表本地优先，
                    // 同名备份只留本地那条 URL，删本地不删 iCloud 的话
                    // 外部那份下次刷新又冒出来。deleteAllBackups 早就
                    // 两边都删，照抄它。
                    if let externalRoot {
                        try? FileManager.default.removeItem(at: externalRoot.appendingPathComponent(url.lastPathComponent))
                    }
                }
            }
            return (deleted, deletedNames)
        }.value
        let deleted = deletedResult.0
        let deletedNames = deletedResult.1
        await MainActor.run {
            backupFolderList = backupFolders(fromExternal: false)
            externalBackupFolderList = Self.externalBackupFolderURL() != nil ? backupFolders(fromExternal: true) : []
            // 3.8.335：同 deleteBackup，List 重建、不走 diff。
            backupListVersion += 1
            // 3.8.559（L90）：同 deleteAllBackups——重载后 iCloud 枚举滞后仍会列出刚删的文件夹，单删路按名硬剔，多选删原来没剔，幽灵行留在当前打开的恢复 sheet 里；只剔真删掉的名。
            backupFolderList.removeAll { deletedNames.contains($0.lastPathComponent) }
            externalBackupFolderList.removeAll { deletedNames.contains($0.lastPathComponent) }
            selectedBackupFolderURLs.removeAll()
            showSelectBackups = false
            // 3.8.527（L54）：删完重算大小（同 deleteBackupUnlocked）。
            refreshBackupSizes()
            restoreSheetNotice = "已删除 \(deleted) 个备份" + (lockedSkipped > 0 ? "，\(lockedSkipped) 个已锁定未删" : "")
        }
    }

    /// 恢复/导出“全部”用的合并列表：本地在前，iCloud 只补
    /// 本地没有的同名备份（同名以本地为准，本地通常更新；
    /// 避免同一 App 被旧 iCloud 备份二次覆盖）
    func mergedBackupFolders() -> [URL] {
        var seen = Set<String>()
        var merged: [URL] = []
        for folder in backupFolderList + externalBackupFolderList {
            if seen.insert(folder.lastPathComponent).inserted {
                merged.append(folder)
            }
        }
        return merged
    }

    /// 把一个 App 的整套数据备份到 Backups/<显示名>（先写
    /// 临时目录、写完换名覆盖，防丢）：manifest + .app + 各
    /// 数据容器 + 组容器 + 钥匙串快照。backupApps 的批量循环
    /// 和覆盖安装前的自动备份都走这里。同步执行，调用方自己
    /// 挪到后台队列
    /// 3.8.543（L73）：备份用的 App 快照——displayName/
    /// bundleIdentifier/dataUUID/tweakFolder 读 _info
    /// NSMutableDictionary（LCAppInfo.m）、uiContainers 是
    /// @Published；四路备份调用全在后台队列（批量/定时/覆盖前
    /// 自动/手动批量），后台直读与主线程写竞态（启动写
    /// lastLaunched、改名写 customDisplayName、恢复写
    /// dataUUID/tweakFolder；切容器/加容器改 uiContainers）——
    /// L70/L72-2 同款。version 只读 _infoPlist（不可变）、
    /// bundlePath 是 init 后不变的 ivar、appGroupIDs 只读
    /// bundlePath + 签名文件，都不用快照。快照还保证一次备
    /// 份内 manifest 与容器清单对得上（中途切容器不会备出
    /// 一半新一半旧）。
    private struct CZFBackupAppSnapshot {
        let appName: String
        let bundleIdentifier: String
        let displayName: String
        let dataUUID: String
        let tweakFolder: String
        let uiContainers: [LCContainer]
    }

    @discardableResult
    // B-5：四路备份互斥入口（手动/批量/定时/覆盖前自动都走这里）：
    // 真身在 backupOneAppSyncLocked，这里只过串行队列，保证同一
    // 时刻只有一个备份在写临时目录。队列只在本函数里用，不存在
    // 重入（backupOneAppSyncLocked 不调自己、不回头调本函数）。
    /// 3.8.582（BKP-3）：原子写 + fsync。`.atomic` 只保证“旧文件
    /// 或新文件二选一”，不保证数据已落盘——写完被杀/断电，
    /// 新文件可能还是空的；fsync 后才算真落盘（WCMigrate
    /// DurableJournal 同款：.atomic + synchronize）。fsync 失
    /// 败不影响返回值（数据已在文件里，耐久性尽力而为），
    /// 写失败才返 false。
    private static func czfWriteAtomicallyAndSync(data: Data, to url: URL) -> Bool {
        guard (try? data.write(to: url, options: .atomic)) != nil else { return false }
        if let handle = try? FileHandle(forUpdating: url) {
            try? handle.synchronize()
            try? handle.close()
        }
        return true
    }

    /// 3.8.582（BKP-3）：内存数据的 SHA-256 hex（仓内同款拼法，
    /// 见 CZFLocalIpaFolderView 的 SHA256 用法）。
    private static func czfSHA256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 3.8.582（BKP-3）：文件的 SHA-256 hex，分块读（1MB 一块，
    /// 大库也不整块进内存）。读失败返 nil（不记哈希、不验，
    /// 不挡拷贝/合并）。
    private static func czfSHA256HexOfFile(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while true {
                guard let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty else { break }
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func backupOneAppSync(_ app: LCAppModel, backupRoot: URL, fm: FileManager, loginOnly: Bool = false, allowLocked: Bool = false, keychainSnapshotStale: Bool = false) throws -> (keychainCount: Int, keychainHasSnapshot: Bool, bridgeStatus: String?, loginFileCount: Int, loginBreakdown: [String: Int], loginSkipped: Int, keychainSnapshotDate: Date?, loginSkippedPaths: [String], folderName: String, containerCount: Int, containerNames: [String], loginFailed: Int, loginFailedPaths: [String]) {
        // 3.8.543（L73）：进串行队列前先取快照（见
        // CZFBackupAppSnapshot 注释）；主线程直读、后台经
        // main.sync 取（L70 同款，Thread.isMainThread 防主线
        // 程自死锁；main.sync 只拷模型值，极快，不把慢 I/O
        // 搬回主线程）。
        let snapshot: CZFBackupAppSnapshot = {
            let read = {
                CZFBackupAppSnapshot(
                    appName: app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? "Unknown",
                    bundleIdentifier: app.appInfo.bundleIdentifier() ?? "",
                    displayName: app.appInfo.displayName() ?? "",
                    dataUUID: app.appInfo.dataUUID ?? "",
                    tweakFolder: app.appInfo.tweakFolder ?? "",
                    uiContainers: app.uiContainers
                )
            }
            if Thread.isMainThread { return read() }
            return DispatchQueue.main.sync(execute: read)
        }()
        return try czfBackupSerialQueue.sync {
            try Self.backupOneAppSyncLocked(app, backupRoot: backupRoot, fm: fm, loginOnly: loginOnly, snapshot: snapshot, allowLocked: allowLocked, keychainSnapshotStale: keychainSnapshotStale)
        }
    }

    private static func backupOneAppSyncLocked(_ app: LCAppModel, backupRoot: URL, fm: FileManager, loginOnly: Bool = false, snapshot: CZFBackupAppSnapshot, allowLocked: Bool = false, keychainSnapshotStale: Bool = false) throws -> (keychainCount: Int, keychainHasSnapshot: Bool, bridgeStatus: String?, loginFileCount: Int, loginBreakdown: [String: Int], loginSkipped: Int, keychainSnapshotDate: Date?, loginSkippedPaths: [String], folderName: String, containerCount: Int, containerNames: [String], loginFailed: Int, loginFailedPaths: [String]) {
        let appName = snapshot.appName
        // v216：同款多开各写各的文件夹（见 backupFolderName：
        // 同实例沿用旧名、新实例加实例后缀；老文件夹不改名）。
        // appName 仍是显示名（报告文案用），落盘用 folderName。
        let folderName = Self.backupFolderName(for: app, backupRoot: backupRoot, fm: fm)
        // 3.8.281：锁了的备份不覆盖（批量/定时/自动备份三处调用前
        // 已跳过，这里是兜底：直接调本函数也盖不掉锁定的备份）。
        // 3.8.565（L318-1）：显式备份在 doBackupScope 里先过人脸，
        // 通过后 allowLocked=true 才放行；其余路（定时/自动备份）
        // 不传，仍走兜底抛错。
        if Self.isBackupLocked(folderName) && !allowLocked {
            throw NSError(domain: "LiveContainerBackup", code: 1, userInfo: [NSLocalizedDescriptionKey: "备份已锁定"])
        }
        // 防丢：先写到文稿根目录下的临时文件夹（带点前缀，
        // 备份列表扫不到），全部写完最后一步才换名上位。原来是
        // 先删旧备份再重建，写到一半失败/空间满/被系统杀掉，
        // 就是新旧两空——仅钥匙串备份以后是登录命根子，不能赌。
        // 临时目录与 Backups 同卷，换名是瞬间完成的改名操作
        let finalURL = backupRoot.appendingPathComponent(folderName)
        let appBackupURL = backupRoot.deletingLastPathComponent()
            .appendingPathComponent(".czf-backup-tmp-\(folderName)")
        if fm.fileExists(atPath: appBackupURL.path) {
            try? fm.removeItem(at: appBackupURL)
        }
        try fm.createDirectory(at: appBackupURL, withIntermediateDirectories: true)
        var loginFileCount = 0
        var loginBreakdown: [String: Int] = [:]
        var loginSkipped = 0
        var loginSkippedPaths: [String] = []
        // 13：拷失败清单（完整备份的容器/.app 拷失败 + 登录态
        // 档的 copyLoginStateFiles 失败都记这里，进回执）。
        var loginFailed = 0
        var loginFailedPaths: [String] = []
        // 保存 manifest.json（含 bundleID、版本，用于恢复时自动安装）
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd HH:mm"
        // 默认容器的钥匙串组号也记下：删后重装恢复时新建的
        // 兜底容器照这个组号建，写回的条目 agrp 和快照里
        // 原样对齐，不用等桥二次改写
        let defaultContainer = snapshot.uiContainers.first(where: { $0.folderName == snapshot.dataUUID }) ?? snapshot.uiContainers.first
        let manifest: [String: String] = [
            "bundleIdentifier": snapshot.bundleIdentifier,
            "displayName": snapshot.displayName,
            "version": app.appInfo.version() ?? "",
            "backupDate": dateFmt.string(from: Date()),
            // 恢复时靠它认出哪个是默认容器：容器文件夹名
            // 是随机 UUID，删后重装会换号，不能靠名字猜
            "dataUUID": snapshot.dataUUID,
            "keychainGroupId": defaultContainer.map { String($0.keychainGroupId) } ?? "",
            // 备份范围：login = 登录态档（钥匙串快照 + 会话文件，
            // 没有 .app 本体和整套数据）；full = 整套都备。恢复
            // 列表据此打标；旧备份的 keychain（纯钥匙串）照旧认
            "scope": loginOnly ? "login" : "full",
            // 模块选择：删后恢复时写回，免得手动选的模块夹丢了重选
            "tweakFolder": snapshot.tweakFolder,
            // 3.8.582（BKP-1）：备份时快照过期标记——恢复时读它明报，
            // 不再拿旧快照静默替换活令牌；老备份没这个键，按不过期处理。
            "keychainSnapshotStale": keychainSnapshotStale ? "1" : "0"
        ]
        // 3.8.584（L116）：manifest 必须原子写——非原子写中途被
        // 杀/闪退会留半截 JSON，manifestDict 解不出就回落文件夹
        // 名匹配，多开分身会串号；仓内同款已全是 .atomic（L111
        // 预载文件同款），这里三处漏了。
        if let manifestData = try? JSONSerialization.data(withJSONObject: manifest, options: .prettyPrinted) {
            // 3.8.582（BKP-3）：manifest 是恢复的唯一口径，原子写 +
            // fsync（见 czfWriteAtomicallyAndSync）。
            _ = Self.czfWriteAtomicallyAndSync(data: manifestData, to: appBackupURL.appendingPathComponent("manifest.json"))
        }
        // 完整档才整拷 .app 本体、数据容器和组容器（体积大头
        // 全在这里）；登录态档只挑会话文件，见 else 分支
        // v216：成功拷回的数据容器数（登录态档不走完整分支，
        // 保持 0，属设计内不含整容器），声明放分支外，返回时两边都可见
        var containerCount = 0
        // 3.8.281：成功拷回的容器文件夹名（健康行显名用；登录态档
        // 不走完整分支，保持空）。
        var containerNames: [String] = []
        if !loginOnly {
        // 保存 .app bundle 供恢复时参考（iOS 沙盒不允许调用 zip，暂不打包 IPA）
        if let bundlePath = app.appInfo.bundlePath() {
            let bundleURL = URL(fileURLWithPath: bundlePath)
            let destAppURL = appBackupURL.appendingPathComponent(bundleURL.lastPathComponent)
            // 13：.app 拷失败也记失败清单，别静默丢。
            if (try? fm.copyItem(at: bundleURL, to: destAppURL)) == nil {
                loginFailed += 1
                if loginFailedPaths.count < 50 { loginFailedPaths.append(bundleURL.lastPathComponent) }
                // B-4：拷失败的残留 `.app` 删掉，否则下面校验的
                // fileExists 会把半截 `.app` 当成已拷上。
                try? fm.removeItem(at: destAppURL)
            }
        }
        for container in snapshot.uiContainers {
            let srcURL = container.containerURL
            // 3.8.900（L570-5）：外置书签已死时不许拷回落路径——
            // containerURL 已回落到本地 dataPath/<夹名>，而
            // LCContainer init 在读 plist 那步顺手把这个空壳目录
            // 建出来了（M:280），fileExists 恒真、空壳拷过去还
            // 计 containerCount +1：备份报成功，收进来的只是空壳，
            // 真数据（外置夹被移走/删掉）根本没进备份；用户之后
            // 删了外置夹、凭这份“成功”备份恢复，数据就没了。
            // 须与 L570-4 合用：C1 之前 bookmarkResolved 恒真、
            // 这条守卫永远不触发。死书签的容器记失败清单进回执，
            // 不计数、不拷空壳；本机容器（无书签）不受影响。
            if container.storageBookMark != nil && !container.bookmarkResolved {
                loginFailed += 1
                if loginFailedPaths.count < 50 { loginFailedPaths.append(srcURL.lastPathComponent) }
                continue
            }
            // 3.8.900（L568-13）：外置容器备份静默漏备——本函数
            // 全程没调过 startAccessing（全函数 grep 为 0），
            // 外置夹在沙盒外，fileExists 直接 false：完整分支
            // 两条 fileExists 判断全落空，容器既不计数也不进
            // 失败清单，备份报成功、数据根本没进去；登录态分
            // 支同款跳过。L39 只修了缓存清理那一路的同款缺口，
            // 备份这三处漏了。L39 同款写法：只认
            // bookmarkResolved 的，本机容器不碰；defer 在本轮
            // 循环结束时跑（存储统计/缓存清理同款注释）。
            // 须与 L568-12（解析带 scope）合用：没 scope 的
            // URL 上 startAccessing 恒 false，单修这里没用。
            let czfDidAccess = container.bookmarkResolved && srcURL.startAccessingSecurityScopedResource()
            defer { if czfDidAccess { srcURL.stopAccessingSecurityScopedResource() } }
            let destURL = appBackupURL.appendingPathComponent(srcURL.lastPathComponent)
            // v216：成功拷回的数据容器数（健康分与预览共用；
            // AppGroup 组容器不计在内）
            if fm.fileExists(atPath: srcURL.path), (try? fm.copyItem(at: srcURL, to: destURL)) != nil {
                containerCount += 1
                containerNames.append(srcURL.lastPathComponent)
            } else if fm.fileExists(atPath: srcURL.path) {
                // 13：容器拷失败记失败清单，别静默丢。
                loginFailed += 1
                if loginFailedPaths.count < 50 { loginFailedPaths.append(srcURL.lastPathComponent) }
                // B-3：copyItem 不是原子的，中途失败（磁盘满/
                // I/O 错）可能在目标留下一个不完整目录；不清掉
                // 的话，下面的容器数校验会数到这个残留目录、误报
                // “容器数对不上”、整个备份被删，而 #13 记下的
                // 具体失败文件随抛错一起丢了。拷失败就把目标目录
                // 删掉，校验只数成功拷完的容器，失败走失败清单
                // （部分成功）。（前提：copyItem 中途失败留残留
                // 目录是 Foundation 已知非原子行为，本机未实测。）
                try? fm.removeItem(at: destURL)
            }
        }
        // 组容器数据（App 与它的扩展/小组件共用的那份）：不在
        // 数据容器里，单独存在宿主 Data/AppGroup/<组ID> 下，
        // 以前从没备份过——恢复后容器回到备份时刻、组数据却
        // 停在当前，两边对不上，App 里信息就错乱（版本更新
        // 后恢复最常见）。隔离组容器的 App 数据在容器内已备，
        // 不重复
        if snapshot.uiContainers.contains(where: { !$0.isolateAppGroup }) {
            let groupRoot = appBackupURL.appendingPathComponent("AppGroup")
            for groupID in Self.appGroupIDs(for: app) {
                let src = LCPath.lcGroupAppGroupPath.appendingPathComponent(groupID)
                if fm.fileExists(atPath: src.path) {
                    try? fm.createDirectory(at: groupRoot, withIntermediateDirectories: true)
                    // 13：组容器拷失败记失败清单，别静默丢。
                    if (try? fm.copyItem(at: src, to: groupRoot.appendingPathComponent(groupID))) == nil {
                        loginFailed += 1
                        if loginFailedPaths.count < 50 { loginFailedPaths.append("AppGroup/\(groupID)") }
                        // B-3/B-4 同款：copyItem 不是原子的，拷失败可能在目标留下一个不完整目录；.app 和数据容器都清残留，这里原来没清，半截组数据会进备份、恢复时再拷回去。
                        try? fm.removeItem(at: groupRoot.appendingPathComponent(groupID))
                    }
                }
            }
        }
        } else {
            // 登录态档：登录关键文件（偏好设置、Documents、
            // SQLite 库、plist、Cookie/WebKit/会话相关）先全拷、
            // 不计预算，其余文件按大小升序、单容器封顶 300MB
            // （见 copyLoginStateFiles）；组容器同规则；钥匙串
            // 快照在下面照旧备
            for container in snapshot.uiContainers {
                let srcURL = container.containerURL
                // 3.8.900（L570-5）：登录态分支同款——死书签时
                // srcURL 是本地空壳目录，copyLoginStateFiles 会
                // 从空壳里“拷回”0 个会话文件、不记失败，备份报
                // 成功、恢复后登录回不来；记失败清单进回执。
                // 须与 L570-4 合用（同上）。
                if container.storageBookMark != nil && !container.bookmarkResolved {
                    loginFailed += 1
                    if loginFailedPaths.count < 50 { loginFailedPaths.append(srcURL.lastPathComponent) }
                    continue
                }
                // 3.8.900（L568-13）：登录态分支同款——外置容器
                // 的 fileExists 恒 false，整容器会话文件悄悄
                // 跳过、备份仍报成功，恢复后登录回不来。
                let czfDidAccess = container.bookmarkResolved && srcURL.startAccessingSecurityScopedResource()
                defer { if czfDidAccess { srcURL.stopAccessingSecurityScopedResource() } }
                if fm.fileExists(atPath: srcURL.path) {
                    let destURL = appBackupURL.appendingPathComponent(srcURL.lastPathComponent)
                    let r = Self.copyLoginStateFiles(from: srcURL, to: destURL, fm: fm)
                    loginFileCount += r.count
                    loginSkipped += r.skipped
                    if loginSkippedPaths.count < 50 { loginSkippedPaths.append(contentsOf: r.skippedPaths.prefix(50 - loginSkippedPaths.count)) }
                    // 13：拷失败数与路径也累上来，进回执。
                    loginFailed += r.failed
                    if loginFailedPaths.count < 50 { loginFailedPaths.append(contentsOf: r.failedPaths.prefix(50 - loginFailedPaths.count)) }
                    for (k, v) in r.breakdown { loginBreakdown[k, default: 0] += v }
                }
            }
            if snapshot.uiContainers.contains(where: { !$0.isolateAppGroup }) {
                let groupRoot = appBackupURL.appendingPathComponent("AppGroup")
                for groupID in Self.appGroupIDs(for: app) {
                    let src = LCPath.lcGroupAppGroupPath.appendingPathComponent(groupID)
                    if fm.fileExists(atPath: src.path) {
                        try? fm.createDirectory(at: groupRoot, withIntermediateDirectories: true)
                        let r = Self.copyLoginStateFiles(from: src, to: groupRoot.appendingPathComponent(groupID), fm: fm)
                        loginFileCount += r.count
                        loginSkipped += r.skipped
                        if loginSkippedPaths.count < 50 { loginSkippedPaths.append(contentsOf: r.skippedPaths.prefix(50 - loginSkippedPaths.count)) }
                        // 13：拷失败数与路径也累上来，进回执。
                        loginFailed += r.failed
                        if loginFailedPaths.count < 50 { loginFailedPaths.append(contentsOf: r.failedPaths.prefix(50 - loginFailedPaths.count)) }
                        for (k, v) in r.breakdown { loginBreakdown[k, default: 0] += v }
                    }
                }
            }
        }
        // 钥匙串快照（登录令牌本体）：按容器逐个导出。以前令
        // 牌只活在系统钥匙串里、不进备份——同机删重装能靠残
        // 留找回，换机/重装 LiveContainer 就全丢；且恢复时
        // 三处数据不在同一时刻也是信息错乱的来源之一，备齐
        // 了一起回滚才对齐
        let keychainRoot = appBackupURL.appendingPathComponent("Keychain")
        var keychainCount = 0
        var keychainHasSnapshot = false
        var newestDumpDate: Date? = nil
        // 钥匙串快照改读游客进程内钥匙串桥（CZFKeychainBridge）
        // 写在容器根目录的文件：宿主侧 SecItem 查询在这台机上
        // 恒为空（按组/按别名/整表捞五版实测全是 0 条且无错误
        // 码），游客自己导的才作数。快照文件不存在 = 这个 App
        // 装上钥匙串桥之后还没被打开过
        var bridgeStatus: String? = nil
        for container in snapshot.uiContainers {
            // 3.8.900（L568-13）：钥匙串快照读同款——外置容器
            // 的 dump 文件没访问权读不到，guard 直接 continue，
            // keychainHasSnapshot 恒 false，备份报“无快照”、恢复
            // 时令牌悄悄丢了；桥状态文本同款读不到。
            let czfDidAccess = container.bookmarkResolved && container.containerURL.startAccessingSecurityScopedResource()
            defer { if czfDidAccess { container.containerURL.stopAccessingSecurityScopedResource() } }
            // 桥的状态回执：备份弹窗要带出来定案（桥跑没跑、
            // 组对不对、条目在不在），取第一个有的容器那份
            if bridgeStatus == nil,
               let s = try? String(contentsOf: container.containerURL.appendingPathComponent("CZFKeychainBridgeStatus.txt"), encoding: .utf8) {
                bridgeStatus = s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let dumpURL = container.containerURL.appendingPathComponent("CZFKeychainDump.plist")
            guard let data = try? Data(contentsOf: dumpURL),
                  let items = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else { continue }
            // 快照新鲜度：桥每次在游客启动/切后台时重写这
            // 个文件，mtime 就是快照时间；备份弹窗报出来，
            // 登录后没切后台就备份、dump 还是旧值时用户
            // 能一眼看出来（取各容器里最新的）
            if let attrs = try? fm.attributesOfItem(atPath: dumpURL.path),
               let mdate = attrs[.modificationDate] as? Date,
               (newestDumpDate == nil || mdate > newestDumpDate!) {
                newestDumpDate = mdate
            }
            keychainHasSnapshot = true
            // 空快照也要建 Keychain 目录：下面校验要求“有快照
            // 就有 Keychain 目录”，空快照（桥跑过、App 没存令牌）
            // 不建目录会让校验报“钥匙串快照缺失”、整个备份抛错，
            // 这个 App 从此一次都备不上；空目录恢复时读出 0 条，
            // 与“快照为空”的回执口径一致。
            try? fm.createDirectory(at: keychainRoot, withIntermediateDirectories: true)
            if !items.isEmpty {
                // 写盘失败也别算成功：原来 try? 吞掉写失败、keychainCount 照加，校验又只核 Keychain 目录在不在（目录刚建好），备份会报“钥匙串 ✅ N 条”但里面根本没有快照文件，恢复时登录令牌悄悄丢了。写失败记失败清单、清掉半截文件。
                // 3.8.584（L116）：同款原子写——半截 plist 读不出，
                // readKeychainPlist 返 nil，恢复时这容器的令牌丢了。
                let keychainDest = keychainRoot.appendingPathComponent(container.folderName + ".plist")
                // 3.8.582（BKP-3）：原子写 + fsync（见
                // czfWriteAtomicallyAndSync）；写失败记失败清单、
                // 清掉半截文件（原逻辑不动），成功才记条数。
                if Self.czfWriteAtomicallyAndSync(data: data, to: keychainDest) {
                    keychainCount += items.count
                    // 3.8.582（BKP-3）：快照哈希 sidecar——恢复时验
                    // （见 readKeychainPlist）；sidecar 写失败不挡
                    // 备份，没 sidecar 的当老备份、不验。
                    let hashURL = keychainRoot.appendingPathComponent(container.folderName + ".sha256")
                    _ = Self.czfWriteAtomicallyAndSync(data: Data(Self.czfSHA256Hex(data).utf8), to: hashURL)
                } else {
                    loginFailed += 1
                    if loginFailedPaths.count < 50 { loginFailedPaths.append("Keychain/\(container.folderName).plist") }
                    try? fm.removeItem(at: keychainDest)
                }
            }
        }
        // 3.8.281：备完校验——换上之前先核临时文件夹，通不过就
        // 删临时文件夹、抛错，旧备份原样保留（不换上、不丢数据）。
        // 只核便宜项，不枚举整棵树（会话文件几万个，枚举会堵死）：
        // manifest 能读 + 范围对得上；完整档核容器数；有钥匙串快照
        // 核 Keychain 目录在。登录态档不核容器数（登录分支也建容器
        // 目录、但 containerCount 保持 0，对不上是设计内的）。
        var verifyFailure: String?
        if let info = Self.manifestInfo(of: appBackupURL) {
            if info.scope != (loginOnly ? "login" : "full") { verifyFailure = "备份清单范围不对" }
        } else {
            verifyFailure = "备份清单读不到"
        }
        if verifyFailure == nil && !loginOnly {
            let diskContainers = (try? fm.contentsOfDirectory(at: appBackupURL, includingPropertiesForKeys: [.isDirectoryKey]))?.filter {
                let n = $0.lastPathComponent
                return n != "manifest.json" && !n.hasSuffix(".app") && n != "AppGroup" && n != "Keychain" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }.count ?? -1
            if diskContainers != containerCount {
                // B-3：数对不上、且前面有容器拷失败时，点名拷失败
                // 的容器（残留目录清不掉也会落到这里），别只报
                // “数对不上”——用户从报错看不出真正原因。
                if loginFailed > 0 {
                    verifyFailure = "容器复制失败 \(loginFailed) 个（\(loginFailedPaths.prefix(3).joined(separator: "、"))）"
                } else {
                    verifyFailure = "容器数对不上（备了 \(containerCount) 个、盘上有 \(diskContainers) 个）"
                }
            }
        }
        if verifyFailure == nil && !loginOnly, let bundlePath = app.appInfo.bundlePath() {
            // B-4：完整档核 `.app` 在不在——`.app` 只是供恢复时
            // 参考（恢复安装走源下载链接/用户自选 IPA，不靠它），
            // 缺了不直接导致恢复失败；但“完整”备份缺 `.app`
            // 名不副实，校验加这一项。文案只陈述事实。
            let appName = URL(fileURLWithPath: bundlePath).lastPathComponent
            if !fm.fileExists(atPath: appBackupURL.appendingPathComponent(appName).path) {
                verifyFailure = ".app 未拷上"
            }
        }
        if verifyFailure == nil && keychainHasSnapshot && !fm.fileExists(atPath: appBackupURL.appendingPathComponent("Keychain").path) {
            verifyFailure = "钥匙串快照缺失"
        }
        if let reason = verifyFailure {
            try? fm.removeItem(at: appBackupURL)
            throw NSError(domain: "LiveContainerBackup", code: 2, userInfo: [NSLocalizedDescriptionKey: "备份校验未通过（\(reason)），已保留上次备份"])
        }
        // 全部写完才换上：旧备份在就 replaceItemAt 换上、不
        // 在就 moveItem。原来是先删旧备份再改名，两步之间被
        // 杀/闪退就是新旧两空——旧备份已删、新备份还在带点
        // 前缀的临时目录里（备份列表扫不到），下次备份入口
        // 还会把它清掉；临时目录这整套防丢设计在最后一步
        // 恰恰留了这个口子。照恢复侧 replaceContainerOffMain
        // 同款（3.8.286 P0-3）：replaceItemAt 失败时原位文
        // 件保留，成功后 tmp 即被换走；同卷（见上面注释），
        // 换名仍是瞬间完成。中途任何一步抛错都走不到这里，
        // 旧备份原样保留。
        if fm.fileExists(atPath: finalURL.path) {
            _ = try fm.replaceItemAt(finalURL, withItemAt: appBackupURL)
        } else {
            try fm.moveItem(at: appBackupURL, to: finalURL)
        }
        return (keychainCount, keychainHasSnapshot, bridgeStatus, loginFileCount, loginBreakdown, loginSkipped, newestDumpDate, loginSkippedPaths, folderName, containerCount, containerNames, loginFailed, loginFailedPaths)
    }

    /// 覆盖安装前的自动备份入口：把被覆盖 App 的整套数据备
    /// 一份到 Backups/<文件夹名>（与手动备份同一位置、同实
    /// 例新的盖旧的；多开时文件夹名带实例后缀，见
    /// backupFolderName），新版装上有问题时能在数据管理里
    /// 恢复回滚。备份失败不挡安装，静默跳过
    static func autoBackupBeforeOverwrite(_ app: LCAppModel) async {
        // 3.8.374：备份前先刷快照，别读旧 dump（batchBackup 同款缺口）。
        // 3.8.582（BKP-1）：过期快照也备（自动备份不挡安装），但记一
        // 条日志 + 写进 manifest，别静默当新快照。
        let autoRefreshResult = await Self.refreshKeychainSnapshot(for: app)
        if autoRefreshResult == .stale {
            print("[AutoBackup] \(Self.czfAppDisplayName(for: app)) 钥匙串快照过期（备份前 5 秒内未刷新），本次自动备份的钥匙串可能是旧令牌")
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let fm = FileManager.default
                if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
                    let root = docs.appendingPathComponent("Backups")
                    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
                    // v216：只在备份成功时同步，且按返回的实际文件
                    // 夹名同步（多开后缀名 ≠ 显示名；原来丢弃结果
                    // 后按显示名同步，同款多开会同步错文件夹）。
                    // 备份失败时不触发同步，外部文件夹里不留半成品。
                    if let one = try? Self.backupOneAppSync(app, backupRoot: root, fm: fm, keychainSnapshotStale: autoRefreshResult == .stale) {
                        // 3.8.900（L601-C#2）：外部同步失败只记日志，不进回执——
                        // 自动备份静默跳过不挡安装（B-2 同款）；App 名 + 失败文件夹名留痕。
                        let czfSyncFailed = Self.syncBackupsToExternalFolder(appNames: [one.folderName], backupRoot: root)
                        if !czfSyncFailed.isEmpty {
                            print("[AutoBackup] \(Self.czfAppDisplayName(for: app)) 同步到外部备份文件夹失败：\(czfSyncFailed.joined(separator: "、"))")
                        }
                        // B-2：单 App 里个别文件拷失败不抛错、也算
                        // “成功”，原来只取 folderName、失败数直接
                        // 丢了；自动备份静默跳过不挡安装，记一条
                        // 日志留痕（App 名 + 失败数 + 前 3 条路径）。
                        if one.loginFailed > 0 {
                            let name = Self.czfAppDisplayName(for: app)
                            print("[AutoBackup] \(name) 覆盖安装前自动备份有 \(one.loginFailed) 个文件复制失败：\(one.loginFailedPaths.prefix(3).joined(separator: "、"))")
                        }
                    }
                }
                continuation.resume()
            }
        }
    }

    /// v216：备份健康分的一行（纯文本报告里“标红”只能用 ❌
    /// 字样——弹窗是 Text，不能着色；红字版在恢复前清单预览
    /// 里看）。完整档看容器 + 钥匙串，登录态档看会话文件 +
    /// 钥匙串（登录态档不含整容器，不列容器项）；失败的 App
    /// 已在失败清单里，不重复进健康节。
    // B-16：健康行加拷贝失败数——原来只认容器数/钥匙串，
    // 完整备份丢一个容器，健康行只显示“容器 ✅ 2 个”
    // （而不是 3 个），没有 ❌ 标记，不数数就发现不了。
    static func backupHealthLine(name: String, loginOnly: Bool, containerCount: Int, keychainCount: Int, keychainHasSnapshot: Bool, loginFileCount: Int, containerNames: [String] = [], loginFailed: Int = 0, snapshotStale: Bool = false) -> String {
        var parts: [String] = []
        if loginOnly {
            parts.append(loginFileCount > 0 ? "会话文件 ✅ \(loginFileCount) 个" : "会话文件 ❌ 0 个")
        } else {
            if containerCount > 0 {
                // 3.8.281：容器只报个数看不出这次拷了哪几个（1 个还
                // 是 2 个飘就是因为这个）；名字截前 8 位列出来。
                let names = containerNames.map { String($0.prefix(8)) }.joined(separator: "、")
                parts.append("容器 ✅ \(containerCount) 个（\(names)）")
            } else {
                parts.append("容器 ❌ 缺数据容器")
            }
        }
        if keychainCount > 0 {
            parts.append("钥匙串 ✅ \(keychainCount) 条")
        } else if keychainHasSnapshot {
            parts.append("钥匙串 ⚠️ 快照为空")
        } else {
            parts.append("钥匙串 ❌ 无快照")
        }
        // 3.8.582（BKP-1）：条数对上也不等于新鲜——过期快照恢复
        // 会把活令牌换成旧的，健康行里单独标出来。
        if snapshotStale {
            parts.append("钥匙串 ⚠️ 快照过期")
        }
        if loginFailed > 0 {
            parts.append("复制失败 ❌ \(loginFailed) 个")
        }
        return "\(name)：\(parts.joined(separator: " · "))"
    }

    /// 3.8.374：备份前强制刷新钥匙串快照。快照只在客 App 启动/切后台时由桥重写，
    /// 登录后没切后台就备份、读到的还是启动时的旧 dump，恢复时先删再加把活令牌
    /// 换成旧值，直接掉线（373 实测：21:08 快照是重登前拍的，18 条全是旧令牌）。
    /// 照抄恢复的关窗模式：关掉本次要备的各容器窗口，客 App 切后台触发 CZFKBRun
    /// 重写 dump，轮询 mtime 至多等 5 秒，前进即新鲜，超时按旧值继续（回执已报
    /// 快照时间，用户看得见）。同时解决文件侧滞后（关窗时 App 落盘再拷）。
    /// 3.8.582（BKP-1）：过期快照不再静默通过。宿主侧强制触发桥重写
    /// 已核实走不通：CZFKBRun 是桥里的 static C 函数（BundledTweaks/
    /// CZFKeychainBridge.m:887），只在构造器/启动完成/切后台三处调，
    /// 宿主侧没有导出可调；伪造 DidEnterBackground 通知会触发同一进
    /// 程里所有观察者（含宿主自己的），不敢做。所以改成大声失败：
    /// 返 stale，备份回执明报、写进 manifest，恢复侧明报（见
    /// backupOneAppSync 的 keychainSnapshotStale 与 outcome）。
    enum CZFKeychainSnapshotRefresh {
        case notNeeded
        case refreshed
        case stale
    }
    static func refreshKeychainSnapshot(for app: LCAppModel) async -> CZFKeychainSnapshotRefresh {
        // 3.8.543（L73）：uiContainers/isAppRunning 是 @Published，
        // 本函数被 backupApps/覆盖前自动备份在裸 Task 上调，离主
        // 线程读是 L70 同款漏网；一次取齐再用（轮询段只读 before，
        // 不再碰 app）。
        let (containers, isRunning) = await MainActor.run { (app.uiContainers, app.isAppRunning) }
        // 3.8.517（L42）：零容器直接返——下面轮询只认
        // before[] 里有记录的 dump，没容器时 before 为空、
        // refreshed 永远成不了 true，会白等满 5 秒。没启动过
        // 的 App（容器在首次启动时才建，LCAppModel:760）每
        // 次备份都白交这 5 秒，几个就是几十秒。注意：只敢省
        // 零容器这一档——App 没在跑但 dump 已存在时也可能等
        // 满 5 秒，那是客端写盘时机 host 侧看不见，不能拿
        // isAppRunning 一刀切（关窗竞态会读到旧 dump），不动。
        // 3.8.582（BKP-1）：不轮询 = 不期待刷新，返 notNeeded。
        guard !containers.isEmpty else { return .notNeeded }
        // 3.8.593（L126）：客没在跑时别白等满 5 秒——下面轮询只认
        // dump mtime 前进/新出现，客死了就没有任何一方会再写
        // dump（桥只在客启动/切后台时重写，写盘方唯一，见
        // CZFKeychainBridge.m:721，宿主侧只读）；轮询永远等不
        // 满、每 App 白交 5 秒，批量备份逐个调这里，10 个闲置
        // App 就是 50 秒。L42 只敢省零容器那档、L54 只敢省无
        // dump 那档，第三档一直漏着：dump 在、客没在跑。活不
        // 活不认 isAppRunning——它只覆盖启动段（runApp 置位在
        // 前、返回时复位，窗开着跑它也是 false），认 dock 条目：
        // 窗在册上才有条目，条目在就照旧关窗+轮询；最小化窗条
        // 目还在，照旧轮询不动。isRunning 再兜一道启动竞态：
        // 条目还没挂上、runApp 还没返时也轮询，启动时那份新
        // dump 还能赶上。runApp 已返、条目还没挂上的不足 1 秒
        // 窗口不在兜里——那时跳过轮询会备到启动前的旧 dump，
        // 下次备份再取新的一份，后果限于一份备份的钥匙串快
        // 照旧一个会话。
        var hasLiveWindow = false
        if #available(iOS 16.0, *) {
            hasLiveWindow = await MainActor.run {
                let liveUUIDs = Set(MultitaskDockManager.shared.apps.map { $0.appUUID })
                return containers.contains { liveUUIDs.contains($0.folderName) }
            }
        }
        // 3.8.582（BKP-1）：不轮询 = 不期待刷新，返 notNeeded。
        if !hasLiveWindow && !isRunning { return .notNeeded }
        let fm = FileManager.default
        var before: [URL: Date] = [:]
        for container in containers {
            // 3.8.900（L568-17）：外置容器快照恒判“过期”——dump
            // 明明新鲜，没访问权时 attributesOfItem 取不到 mtime，
            // before 记不上；App 在跑时又不走 notNeeded 早退，关窗
            // + 轮询 5 秒照样读不到，返 .stale，备份回执错报快照
            // 过期。L39 同款包一层；须与 L568-12 合用。
            let czfDidAccess = container.bookmarkResolved && container.containerURL.startAccessingSecurityScopedResource()
            defer { if czfDidAccess { container.containerURL.stopAccessingSecurityScopedResource() } }
            let dumpURL = container.containerURL.appendingPathComponent("CZFKeychainDump.plist")
            if let attrs = try? fm.attributesOfItem(atPath: dumpURL.path),
               let mdate = attrs[.modificationDate] as? Date {
                before[dumpURL] = mdate
            }
        }
        // 3.8.527（L54）：before 为空且 App 没在跑时直接返——
        // 下面轮询只认“已存在且 mtime 前进”的 dump，没 dump
        // 时 refreshed 永远成不了 true；App 没跑时关窗是空操
        // 作、没有任何一方会新建 dump，白等满 5 秒。只敢省这
        // 一档：dump 已存在时保留等待（L42 注释的关窗竞态）。
        // 3.8.582（BKP-1）：不轮询 = 不期待刷新，返 notNeeded。
        if before.isEmpty && !isRunning { return .notNeeded }
        if #available(iOS 16.0, *) {
            for container in containers {
                MultitaskDockManager.shared.closeAppWindow(uuid: container.folderName)
            }
        }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            var refreshed = false
            for container in containers {
                // 3.8.900（L568-17）：轮询段同款——关窗触发桥重写
                // 后，外置容器 dump 的新 mtime 没访问权照样读不
                // 到，refreshed 永远成不了 true，白等满 5 秒返
                // stale；每轮现取现放（sleep 间隙不占访问权）。
                let czfDidAccess = container.bookmarkResolved && container.containerURL.startAccessingSecurityScopedResource()
                defer { if czfDidAccess { container.containerURL.stopAccessingSecurityScopedResource() } }
                let dumpURL = container.containerURL.appendingPathComponent("CZFKeychainDump.plist")
                if let attrs = try? fm.attributesOfItem(atPath: dumpURL.path),
                   let mdate = attrs[.modificationDate] as? Date {
                    if let old = before[dumpURL] {
                        if mdate > old { refreshed = true }
                    } else {
                        refreshed = true
                    }
                }
            }
            // 3.8.582（BKP-1）：轮询到刷新返 refreshed；满 5 秒
            // 没动静返 stale——关窗没触发桥重写，快照过期，
            // 调用方明报（不再静默按旧值继续）。
            if refreshed { return .refreshed }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return .stale
    }

    func backupApps(_ apps: [LCAppModel], loginOnly: Bool = false, allowLocked: Bool = false) async {
        // 6 计时（备份只加计时，不改并行）：串行队列是正确性
        // 要求（3.8.318 注释写死，钥匙串两遍全量并发会把
        // dump 和回执写岔、令牌丢了），提速动不了，只量耗时。
        // 从本函数开始计时，到回执为止，整批总耗时。
        let czfBackupStart = Date()
        let fm = FileManager.default
        guard let docsURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            // B-15：早退前清备份进度——不然进度文案卡在“正在
            // 备份…”，且 czfDismissIfDirectEntryDone 的 guard
            // 永远拦住、直进页关不掉。几乎不可达（iOS 文稿目录
            // 恒在），记为防御性缺口。
            // 3.8.527（L54）：本函数从 doBackupScope 的裸 Task
            // 调来、不在主 actor 上，@State 回主线程再写。
            await MainActor.run {
                backupRestoreProgress = nil
                errorInfo = "lc.settings.backupFail".loc
                errorShow = true
            }
            return
        }
        // 3.8.374：备份前先刷快照（见 refreshKeychainSnapshot），别读旧 dump
        // 3.8.582（BKP-1）：刷新结果按 App 顺序记下来——轮询满 5 秒
        // 没刷新到的是过期快照，下面备份时写进 manifest、回执里明报。
        var refreshResults: [CZFKeychainSnapshotRefresh] = []
        for app in apps {
            refreshResults.append(await Self.refreshKeychainSnapshot(for: app))
        }
        let backupRoot = docsURL.appendingPathComponent("Backups")
        // 初始进度也写清第一个 App 的名字（循环里每 App 都会
        // 刷新，0/N 那个空名只闪一下也别留）
        // 3.8.527（L54）：同上，@State 回主线程再写。
        await MainActor.run {
            if let first = apps.first {
                let firstName = first.appInfo.displayName() ?? first.appInfo.bundleIdentifier() ?? "Unknown"
                backupRestoreProgress = "正在备份 \(firstName)（1/\(apps.count)）"
            } else {
                backupRestoreProgress = "正在备份（0/\(apps.count)）…"
            }
        }
        // 拷贝重活整体挪到后台队列：原来这段在打开页面触发定时备份时
        // 能把主线程堵死几分钟（整 App 容器逐个 copyItem，都是 GB 级），
        // 界面点不动也划不动。挪后台后备份照跑，界面不卡；结果回主线程
        // 再更新成功/失败提示。用 GCD+continuation 桥接，不挑并发模式。
        let (count, failure, keychainTotal, snapshotMissing, bridgeStatuses, loginFileTotal, loginBreakdownTotal, loginSkippedTotal, snapshotDates, failedNames, loginSkippedPathsTotal, healthLines, skippedNames, loginFailedTotal, loginFailedPathsTotal, staleSnapshotNames): (Int, Error?, Int, Bool, [String], Int, [String: Int], Int, [String], [String], [String], [String], [String], Int, [String], [String]) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let fm = FileManager.default
                do {
                    try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
                    var count = 0
                    var backedUpFolderNames: [String] = []
                    var failedNames: [String] = []
                    // 3.8.281：跳过未重复备的（锁了的 / 今天已备过登录态的）
                    var skippedNames: [String] = []
                    // 3.8.582（BKP-1）：快照过期的 App（下面循环里只记
                    // 真备上的，跳过的进 skippedNames、不重复报）。
                    var staleSnapshotNames: [String] = []
                    // v216：每 App 健康行（成功才记，失败的走失败清单）
                    var healthLines: [String] = []
                    var keychainTotal = 0
                    var loginFileTotal = 0
                    var loginBreakdownTotal: [String: Int] = [:]
                    var loginSkippedTotal = 0
                    var loginSkippedPathsTotal: [String] = []
                    // 13：拷失败总数与路径（进回执）。
                    var loginFailedTotal = 0
                    var loginFailedPathsTotal: [String] = []
                    var snapshotMissing = false
                    var bridgeStatuses: [String] = []
                    var snapshotDates: [String] = []
                    let dateFmt = DateFormatter()
                    dateFmt.dateFormat = "yyyy-MM-dd HH:mm"
                    for (index, app) in apps.enumerated() {
                        let name = Self.czfAppDisplayName(for: app)
                        // 进度回主线程刷新：备到第几个、当前哪个
                        DispatchQueue.main.async {
                            self.backupRestoreProgress = "正在备份 \(name)（\(index + 1)/\(apps.count)）"
                        }
                        // 单个失败不 abort 整批：原来一个 throw 就停掉后面
                        // 所有 App，还把已备好的 count 清零报 0——“好多都没
                        // 备份上”就是这么来的。单个失败记下来继续备后面的，
                        // 最后在报告里列出失败的。
                        // 3.8.565（L318-1）：锁了的备份只在没过人脸时
                        // 跳过——旧注释称“单个明确备份（只选 1 个）
                        // 不跳过”是错的：代码根本没有 apps.count == 1
                        // 豁免，锁了就 continue，单备也被跳过，备份
                        // 冻在锁定那一刻。显式备份在 doBackupScope
                        // 里先过人脸，通过后 allowLocked=true 整批
                        // 放行；定时/自动备份不走那路，仍跳过。
                        // 跳过的记 skippedNames，报告里单列。
                        let fname = Self.backupFolderName(for: app, backupRoot: backupRoot, fm: fm)
                        if Self.isBackupLocked(fname) && !allowLocked {
                            skippedNames.append("\(name)（已锁定）")
                            continue
                        }
                        if loginOnly && apps.count > 1 && Self.isLoginBackupCurrentToday(app: app, backupRoot: backupRoot, fm: fm) {
                            skippedNames.append("\(name)（今日已备过）")
                            continue
                        }
                        do {
                            let one = try Self.backupOneAppSync(app, backupRoot: backupRoot, fm: fm, loginOnly: loginOnly, allowLocked: allowLocked, keychainSnapshotStale: refreshResults[index] == .stale)
                            keychainTotal += one.keychainCount
                            loginFileTotal += one.loginFileCount
                            for (k, v) in one.loginBreakdown { loginBreakdownTotal[k, default: 0] += v }
                            loginSkippedTotal += one.loginSkipped
                            if loginSkippedPathsTotal.count < 10 { loginSkippedPathsTotal.append(contentsOf: one.loginSkippedPaths.prefix(10 - loginSkippedPathsTotal.count)) }
                            // 13：拷失败数与路径累上来，进回执。
                            loginFailedTotal += one.loginFailed
                            if loginFailedPathsTotal.count < 10 { loginFailedPathsTotal.append(contentsOf: one.loginFailedPaths.prefix(10 - loginFailedPathsTotal.count)) }
                            if !one.keychainHasSnapshot {
                                snapshotMissing = true
                            }
                            if let s = one.bridgeStatus {
                                bridgeStatuses.append("\(name)：\(s)")
                            }
                            if one.keychainCount > 0, let d = one.keychainSnapshotDate {
                                snapshotDates.append("\(name)：\(dateFmt.string(from: d))")
                            }
                            count += 1
                            // v216：同步按实际文件夹名（多开后缀名 ≠
                            // 显示名），健康行跟成功数一起回主线程
                            backedUpFolderNames.append(one.folderName)
                            healthLines.append(Self.backupHealthLine(name: name, loginOnly: loginOnly, containerCount: one.containerCount, keychainCount: one.keychainCount, keychainHasSnapshot: one.keychainHasSnapshot, loginFileCount: one.loginFileCount, containerNames: one.containerNames, loginFailed: one.loginFailed, snapshotStale: refreshResults[index] == .stale))
                            // 3.8.582（BKP-1）：真备上的过期快照记下来，
                            // 回执里单列明报（见下面 czfSuccessText）。
                            if refreshResults[index] == .stale {
                                staleSnapshotNames.append(name)
                            }
                        } catch {
                            failedNames.append("\(name)：\(LCUtils.czfFriendlyError(error))")
                        }
                    }
                    DispatchQueue.main.async {
                        self.backupRestoreProgress = "正在同步到备份文件夹…"
                    }
                    // 同步到外部备份文件夹（如已设置 iCloud 文件夹）
                    failedNames.append(contentsOf: Self.syncBackupsToExternalFolder(appNames: backedUpFolderNames, backupRoot: backupRoot))
                    // 设置备份跟着一起自动刷新（本地 + 所选备份文件夹）
                    Self.writeCZFSettingsBackupDebounced()
                    continuation.resume(returning: (count, nil, keychainTotal, snapshotMissing, bridgeStatuses, loginFileTotal, loginBreakdownTotal, loginSkippedTotal, snapshotDates, failedNames, loginSkippedPathsTotal, healthLines, skippedNames, loginFailedTotal, loginFailedPathsTotal, staleSnapshotNames))
                } catch {
                    continuation.resume(returning: (0, error, 0, false, [], 0, [:], 0, [], [], [], [], [], 0, [], []))
                }
            }
        }
        // 3.8.527（L54）：回执三路 @State 回主线程再写（本函数
        // 从 doBackupScope 的裸 Task 调来）；失败/空分支各包一
        // 跳，成功分支先攒本地变量、最后一次回主线程写（见下）。
        await MainActor.run {
            backupRestoreProgress = nil
        }
        if let failure {
            // B-7：失败路径也拼用时（原来只有成功回执里有），
            // 定位“备份跑了多久才失败”才有数据。
            await MainActor.run {
                errorInfo = LCUtils.czfFriendlyError(failure) + "\n" + Self.czfFormatElapsed(Date().timeIntervalSince(czfBackupStart))
                errorShow = true
            }
        } else if count == 0, !failedNames.isEmpty {
            // 一个都没成：别报“成功 0 个”，直接报失败清单
            await MainActor.run {
                errorInfo = "备份失败，一个都没备份上：\n" + failedNames.joined(separator: "\n") + "\n" + Self.czfFormatElapsed(Date().timeIntervalSince(czfBackupStart))
                errorShow = true
            }
        } else if count == 0 {
            // 一个都没备上、失败清单也是空的：剩下的只有全部
            // 跳过（锁了/今日已备过）或根本没传 App——别报
            // “备份完成 0 个”假成功，跳过的明说，没传的直说。
            await MainActor.run {
                if skippedNames.isEmpty {
                    errorInfo = "没有要备份的 App\n" + Self.czfFormatElapsed(Date().timeIntervalSince(czfBackupStart))
                } else {
                    errorInfo = "没有备份上任何 App（全部已跳过）：\n" + skippedNames.joined(separator: "\n") + "\n" + Self.czfFormatElapsed(Date().timeIntervalSince(czfBackupStart))
                }
                errorShow = true
            }
        } else {
            // 钥匙串导了几条必须报出来：以前恒为 0 也照报"备份
            // 完成"，用户拿着空备份去恢复才发现没数据。快照是
            // 游客进程内的钥匙串桥在 App 打开时写的；0 条时按
            // 有没有快照分两种说法：没快照 = 装上这版后还没打
            // 开过那个 App；有快照还空 = 桥确认它没存令牌
            var czfSuccessText = String(format: "lc.settings.backupComplete".loc, count) + "\n钥匙串令牌共导出 \(keychainTotal) 条"
            if keychainTotal == 0 {
                czfSuccessText += snapshotMissing ? "（还没有钥匙串快照：先打开一次要备份的 App，再回来备份）" : "（钥匙串快照是空的）"
            }
            if loginOnly {
                if loginFileTotal > 0 {
                    let dist = loginBreakdownTotal.keys.sorted().map { "\($0) \(loginBreakdownTotal[$0] ?? 0)" }.joined(separator: " · ")
                    czfSuccessText += "\n会话文件共 \(loginFileTotal) 个（\(dist)）"
                } else {
                    // 0 也要明说：以前 0 时整行消失，空备份和
                    // 完整备份在弹窗里长得一样，误导人去恢复
                    czfSuccessText += "\n会话文件共 0 个"
                }
                if loginSkippedTotal > 0 {
                    czfSuccessText += "\n超 300MB 预算跳过 \(loginSkippedTotal) 个文件"
                    // 只列前 10 条相对路径（弹窗塞不下 2985 条）：
                    // 下次看到“登录态没回来”时，先对一下会话文件
                    // 在不在这张跳过清单里，再定是预算问题还是
                    // 钥匙串问题。
                    if !loginSkippedPathsTotal.isEmpty {
                        czfSuccessText += "（前 \(loginSkippedPathsTotal.count) 条：\n" + loginSkippedPathsTotal.joined(separator: "\n") + "）"
                        if loginSkippedTotal > loginSkippedPathsTotal.count {
                            czfSuccessText += "\n另有 \(loginSkippedTotal - loginSkippedPathsTotal.count) 个未列出"
                        }
                    }
                }
            }
            // 13：拷失败清单——以前拷失败直接丢、回执里一个
            // 字没有；现在失败也报数+列路径（前 10 条），
            // 让用户知道这次备份里哪些文件没拷上。
            // B-1：原来这块在 if loginOnly 里面，完整备份的
            // .app/容器/组容器拷失败从来不显示；移出来两边
            // 都报——完整备份列容器/组容器名，登录态档列会
            // 话文件相对路径。
            if loginFailedTotal > 0 {
                czfSuccessText += "\n⚠️ 复制失败 \(loginFailedTotal) 个文件"
                if !loginFailedPathsTotal.isEmpty {
                    czfSuccessText += "（前 \(loginFailedPathsTotal.count) 条：\n" + loginFailedPathsTotal.joined(separator: "\n") + "）"
                    if loginFailedTotal > loginFailedPathsTotal.count {
                        czfSuccessText += "\n另有 \(loginFailedTotal - loginFailedPathsTotal.count) 个未列出"
                    }
                }
            }
            if !bridgeStatuses.isEmpty {
                czfSuccessText += "\n—— 桥接模块回执 ——\n" + bridgeStatuses.joined(separator: "\n")
            }
            if !snapshotDates.isEmpty {
                czfSuccessText += "\n—— 钥匙串快照时间 ——\n" + snapshotDates.joined(separator: "\n")
                czfSuccessText += "\n（快照是 App 打开/切后台时由桥接模块写的；若之后登录过，先打开 App 切一次后台再备份）"
            }
            // 3.8.582（BKP-1）：过期快照单列明报——这份备份的钥匙串
            // 是旧令牌，恢复会把活令牌换成旧的；用户照提示重备一次
            // 拿新快照，而不是拿着旧备份去恢复才发现登录过期。
            if !staleSnapshotNames.isEmpty {
                czfSuccessText += "\n⚠️ 以下 App 的钥匙串快照过期（备份时 5 秒内没刷新到新快照，恢复会用旧令牌替换当前登录）：\n" + staleSnapshotNames.joined(separator: "\n") + "\n（先打开 App 切一次后台，再备份一次拿新快照）"
            }
            if !failedNames.isEmpty {
                czfSuccessText += "\n—— 以下 App 备份失败（已跳过，继续备了后面的）——\n" + failedNames.joined(separator: "\n")
            }
            if !skippedNames.isEmpty {
                czfSuccessText += "\n—— 以下跳过（未重复备份）——\n" + skippedNames.joined(separator: "\n")
            }
            // v216：备份健康分——每个成功 App 一行，缺哪项标 ❌
            //（弹窗是纯文本，不能着色；红字版在恢复前清单预览里）。
            // 失败的 App 已在上面失败清单里，这里只列成功的。
            if !healthLines.isEmpty {
                czfSuccessText += "\n—— 备份健康（缺项标 ❌）——\n" + healthLines.joined(separator: "\n")
            }
            // 6 计时：整批总耗时（从 backupApps 开始到回执）。
            // B-8：秒数用 Int 截断（59.9 秒显示“59 秒”，不再
            // 四舍五入成“60 秒”）；≥ 60 分钟加小时段（“2 小时
            // 0 分”而不是“120 分 0 秒”）。三处回执共用同一
            // 个格式化函数（见 czfFormatElapsed）。
            czfSuccessText += "\n" + Self.czfFormatElapsed(Date().timeIntervalSince(czfBackupStart))
            czfSuccessText += "\n" + backupRoot.path
            await MainActor.run {
                successInfo = czfSuccessText
                successShow = true
                // 3.8.563（L314-1）：备完刷恢复页的列表——backupFolderList/
                // externalBackupFolderList 只在 onAppear（:470）与删备份/
                // 换文件夹三路刷，backupApps 完事从不刷；恢复页内“去备份”
                // （:435）建完备份回来，列表还停在备前那份、新备份看不
                // 见（空态“先备份一次”也不消），得关页重进才出现。此处
                // 是 count>0 的成功分支（0 个的两路在上面，failure 路
                // resume 时 count 恒 0），盘上确有新文件夹才刷；+1 逼
                // List 重建（L335/L192 同款，显示中的列表改数走 diff
                // 会 Invalid update）；体积按新列表重算（refreshBackupSizes
                // 只认现成两表）。
                backupFolderList = backupFolders(fromExternal: false)
                externalBackupFolderList = Self.externalBackupFolderURL() != nil ? backupFolders(fromExternal: true) : []
                backupListVersion += 1
                refreshBackupSizes()
            }
            // 3.8.666（F-3）：备份完成发本地通知——切走/锁屏后也能知道
            // 备完了；正文复用回执的计数（成功/失败/跳过数），失败名单
            // 前 3 条进正文。只在 count>0 的成功分支发（0 个的两路在
            // 上面走 errorInfo，不在这里）。
            czfNotifyBackupDone(successCount: count, failedNames: failedNames, skippedNames: skippedNames)
        }
    }

    // 3.8.666（F-3）：备份完成本地通知——与批量安装完成通知
    // notifyBatchDone（LCAppListView）同款写法：标题「备份完成」，
    // 正文成功/失败/跳过数 + 失败名单；identifier 前缀 CZFBackupDone；
    // 授权复用同款 requestAuthorization，不另加设置开关。
    // AppDelegate 的 CZFNotificationDelegate 只静默 CZFBatchInstall
    // 前缀，本前缀走默认分支、前台也弹横幅（备份是用户切走后才
    // 关心的完成信号，与批量安装的静默策略不同）。文案硬编码中文，
    // 沿用批量安装完成通知先例，0 新 key。
    private func czfNotifyBackupDone(successCount: Int, failedNames: [String], skippedNames: [String]) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "备份完成"
            var body = "成功 \(successCount) 个"
            if !failedNames.isEmpty {
                body += "，失败 \(failedNames.count) 个"
            }
            if !skippedNames.isEmpty {
                body += "，跳过 \(skippedNames.count) 个"
            }
            if !failedNames.isEmpty {
                body += "：\(failedNames.prefix(3).joined(separator: "、"))"
            }
            content.body = body
            content.sound = .default
            center.add(UNNotificationRequest(identifier: "CZFBackupDone-\(UUID().uuidString)", content: content, trigger: nil))
        }
    }

    // 3.8.668（F-2）：定时备份失败本地通知——czfNotifyBackupDone 的
    // 静态版（定时备份跑在 static runScheduledBackupIfDue 里、
    // 后台队列上，实例版调不到）：标题「定时备份失败」，正文复用
    // 已拼好的 failureParts（失败名单前 3 条在内）；identifier
    // 前缀 CZFScheduleBackupFailed，与 CZFBackupDone 同走
    // AppDelegate 默认分支、前台也弹横幅；只在 hadFailure 为真
    // 时调（调用点即失败记录写入处，条件与 hadFailure 同口径），
    // 成功/全跳过不发；授权复用同款 requestAuthorization，不另加开关。
    private static func czfNotifyScheduleBackupFailed(failureText: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "定时备份失败"
            content.body = failureText
            content.sound = .default
            center.add(UNNotificationRequest(identifier: "CZFScheduleBackupFailed-\(UUID().uuidString)", content: content, trigger: nil))
        }
    }

    // B-7/B-8：用时格式化（成功/失败三处回执共用）。
    // 秒数 Int 截断，与分钟分支一致；≥ 60 分钟加小时段。
    private static func czfFormatElapsed(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        if total < 60 {
            return "用时 \(total) 秒"
        }
        let minutes = total / 60
        let secs = total % 60
        if minutes < 60 {
            return "用时 \(minutes) 分 \(secs) 秒"
        }
        let hours = minutes / 60
        let mins = minutes % 60
        return "用时 \(hours) 小时 \(mins) 分"
    }


    // 3.8.281：开换机迁移向导（重置状态 + 弹 sheet；主入口在
    // 恢复 sheet 里，备份组那行已撤）。
    func beginMigrationWizard() {
        migrationStep = 0
        migrationSourceExternal = false
        migrationFolders = []
        migrationPreviews = []
        migrationHasSettings = false
        migrationHasSort = false
        migrationHasSchemes = false
        migrationRunning = false
        migrationReport = nil
        showMigrationWizard = true
    }

    // 3.8.283：这个 App 是否已有完整备份（本地或 iCloud 任一是
    // full 就算；登录态备份盖上去会把整套数据弄没，备份弹窗
    // 警告与定时跳过都用它）。iCloud 的 manifest 没下载完时
    // 读不到，不算（下次下完了再认）。
    static func hasExistingFullBackup(for app: LCAppModel, backupRoot: URL, fm: FileManager) -> Bool {
        let folderName = Self.backupFolderName(for: app, backupRoot: backupRoot, fm: fm)
        if Self.manifestInfo(of: backupRoot.appendingPathComponent(folderName))?.scope == "full" {
            return true
        }
        if let extRoot = Self.externalBackupFolderURL() {
            let folderURL = extRoot.appendingPathComponent(folderName)
            if Self.isFileDownloaded(folderURL.appendingPathComponent("manifest.json"), underExternal: true),
               Self.manifestInfo(of: folderURL)?.scope == "full" {
                return true
            }
        }
        return false
    }

    // 3.8.283：备份范围弹窗的警告——待备份的 App 里有完整备份
    // 时明说“选登录态会把它替换掉”，免得一点就把整套数据备没了
    // 3.8.404：改 static + 显式传 apps，供独立选页
    // CZFScopeChoiceView 直接读（不再经 pendingBackupApps）。
    static func existingFullBackupWarningText(for apps: [LCAppModel]) -> String {
        let fm = FileManager.default
        guard let docsURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return "" }
        let backupRoot = docsURL.appendingPathComponent("Backups")
        var names: [String] = []
        for app in apps {
            if Self.hasExistingFullBackup(for: app, backupRoot: backupRoot, fm: fm) {
                names.append(app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? "Unknown")
            }
        }
        guard !names.isEmpty else { return "" }
        if names.count > 3 {
            return "⚠️ 注意：其中 \(names.count) 个 App 已有完整备份，选「只备份登录态」会把它替换掉，整套数据将被覆盖，只留登录态。\n"
        }
        return "⚠️ 注意：\(names.joined(separator: "、"))已有完整备份，选「只备份登录态」会把它替换掉，整套数据将被覆盖，只留登录态。\n"
    }

    // 3.8.306：备份前先报钥匙串快照状态——快照空/缺/旧时备份
    // 里就没有最新令牌，恢复后登录回不来（红果短剧就是这个坑）。
    // 只读各容器的 CZFKeychainDump.plist（与 backupOneAppSync
    // 同一路），不触发 iCloud 下载、不写任何东西。
    // 3.8.341：范围记忆——用户选了范围就记下来（UserDefaults），
    // 下次弹框把上次那个选项排第一、文案里写清“上次选的是”，
    // 点第一个就是上次的选择；没选过时保持原顺序（登录态在前）。
    // 只记选择、不跳过弹框：恢复“全部数据”是覆盖操作，弹框
    // 是最后一道确认，不能省。
    // 3.8.404：改 static，供独立选页 CZFScopeChoiceView 直接读。
    static var lastBackupLoginOnly: Bool? {
        UserDefaults.standard.object(forKey: "LCBackupLastLoginOnly") as? Bool
    }
    static var lastRestoreLoginOnly: Bool? {
        UserDefaults.standard.object(forKey: "LCRestoreLastLoginOnly") as? Bool
    }
    static func lastBackupScopeHint() -> String {
        guard let last = lastBackupLoginOnly else { return "" }
        return "上次选的是：" + (last ? "只备份登录态" : "完整备份") + "。\n"
    }
    static func lastRestoreScopeHint() -> String {
        guard let last = lastRestoreLoginOnly else { return "" }
        return "上次选的是：" + (last ? "只恢复登录态" : "恢复全部数据") + "。\n"
    }
    private func doBackupScope(loginOnly: Bool) {
        // 3.8.551（L212）：选页双击重入——范围选页的按钮没有 .disabled
        // 守着，快点两下会进两次本函数、起两个 backupApps 并发跑；钥匙串
        // 快照 3.8.318 注释写死串行才安全，并发会把 dump 写岔丢令牌，
        // 同名备份文件夹也会被两个 Task 交错写。进度在下面同步置位，
        // 第二次进来时已非空，直接拦掉（入口行本身也有
        // .disabled(backupRestoreProgress != nil)，那是进选页前那层）。
        guard backupRestoreProgress == nil else { return }
        UserDefaults.standard.set(loginOnly, forKey: "LCBackupLastLoginOnly")
        let apps = pendingBackupApps
        // 3.8.565（L318-1）：集合里含锁定备份，显式备份先过一次
        // 人脸（复用 doRestoreScope 的 gate 写法：含锁定才弹，
        // 整批只弹一次；失败/取消不开始并清进度）。人脸弹在
        // 选页还盖着时：失败/取消不关选页、不开始备份；进度
        // 先占位防 L212 双击重入，失败时清掉，不然入口行
        // 永远 disabled、直进页永远关不掉。
        if Self.czfHasLockedBackup(in: apps) {
            backupRestoreProgress = "正在备份…"
            Task {
                let ok = (try? await LCUtils.authenticateUserForced()) ?? false
                guard ok else {
                    await MainActor.run { backupRestoreProgress = nil }
                    return
                }
                await MainActor.run {
                    self.czfStartBackupApps(apps: apps, loginOnly: loginOnly, allowLocked: true)
                }
            }
            return
        }
        czfStartBackupApps(apps: apps, loginOnly: loginOnly, allowLocked: false)
    }

    // doBackupScope 的后半段：关选页、同步置进度、起备份 Task。
    // 12：进度必须同步置（backupApps 里也会置，但 Task 是异步的；
    // 直进收尾的 0.3 秒关页可能抢在 Task 启动前，误把进行中的
    // 备份关掉）。人脸 gate 通过后也走这里（allowLocked=true）。
    private func czfStartBackupApps(apps: [LCAppModel], loginOnly: Bool, allowLocked: Bool) {
        // 用户选了范围才关选页（选页一直盖在下面等着，
        // 点取消就回到选页接着挑，不丢已勾的 App）。
        showBackupSelect = false
        showRestoreSelect = false
        // 12：同步置备份进行中（backupApps 里也会置，但 Task 是
        // 异步的；直进收尾的 0.3 秒关页可能抢在 Task 启动前，
        // 误把进行中的备份关掉）。
        if let first = apps.first {
            let firstName = first.appInfo.displayName() ?? first.appInfo.bundleIdentifier() ?? "Unknown"
            backupRestoreProgress = "正在备份 \(firstName)（1/\(apps.count)）"
        } else {
            backupRestoreProgress = "正在备份（0/\(apps.count)）…"
        }
        Task {
            await backupApps(apps, loginOnly: loginOnly, allowLocked: allowLocked)
            // 12：跑完后调收尾——此时结果弹窗正弹着，收尾里
            // 的 guard 会拦住；等用户点掉弹窗，onChange 再调
            // 收尾，关页（见 1193 附近 successShow/errorShow
            // 的 onChange）。
            czfDismissIfDirectEntryDone()
        }
    }
    private func doRestoreScope(loginOnly: Bool) {
        // 3.8.551（L212）：同备份——选页双击会进两次本函数、起两个恢复
        // Task 并发跑，同一 App 的容器会被两路交错写。恢复只在 Task 里
        // 才置进度，第一次点完进度还是 nil、光 guard 拦不住第二下，
        // 先同步占一位（循环里逐个文件夹刷新）；人脸失败/取消时在下面
        // 清掉，不然入口行永远 disabled、直进页永远关不掉。
        guard backupRestoreProgress == nil else { return }
        backupRestoreProgress = "正在恢复…"
        UserDefaults.standard.set(loginOnly, forKey: "LCRestoreLastLoginOnly")
        // 锁了的备份恢复前要人脸识别才能解开（用户 13:16 令）：
        // 行恢复/预览恢复/多选恢复/一键恢复全部都走这里，集中
        // 在这一处 gate；自动恢复与换机向导不走这里，不弹人脸。
        // 文件夹集合与 startPendingRestore 同款优先级（先全部、
        // 再单个、再多选），免得残留的 pending 值错 gate。
        // 鉴权失败/取消：不关页、不开始恢复，进度不置位、不卡死。
        let folders: [URL]
        if pendingRestoreAll {
            folders = mergedBackupFolders()
        } else if let url = pendingRestoreURL {
            folders = [url]
        } else {
            folders = pendingRestoreFolders
        }
        if folders.contains(where: { lockedBackupNames.contains($0.lastPathComponent) }) {
            Task {
                let ok = (try? await LCUtils.authenticateUserForced()) ?? false
                guard ok else {
                    // 3.8.551（L212）：人脸失败/取消，恢复没开始，上面
                    // 同步占的进度要清掉，不然入口行永远 disabled。
                    await MainActor.run { backupRestoreProgress = nil }
                    return
                }
                // 3.8.527（L54）：关页 + 起恢复含 @State 写，放
                // 主线程跑——未锁定直调那路本来就在按钮主线程上。
                await MainActor.run {
                    self.closeRestoreSheetsAndStart(loginOnly: loginOnly)
                }
            }
            return
        }
        closeRestoreSheetsAndStart(loginOnly: loginOnly)
    }

    /// doRestoreScope 的后半段：关掉上面盖着的几层页，再开始恢复。
    private func closeRestoreSheetsAndStart(loginOnly: Bool) {
        // 用户选了范围才把上面盖着的几层页一起关掉
        // （恢复页/预览页/多选页，没开的关了也没事），再开始恢复。
        showRestoreSelect = false
        showBackupPreview = false
        showSelectBackups = false
        startPendingRestore(loginOnly: loginOnly)
    }
    // 3.8.404：改 static + 显式传 apps，供独立选页直接读。
    static func keychainSnapshotWarningText(for apps: [LCAppModel]) -> String {
        let fm = FileManager.default
        var lines: [String] = []
        for app in apps {
            let name = app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? "Unknown"
            var hasDump = false
            var hasItems = false
            var newestDate: Date? = nil
            for container in app.uiContainers {
                // 3.8.900（L568-17）：警告文案同款——外置容器 dump
                // 没访问权读不到，hasDump 恒 false，备份预览里
                // 明明有快照的 App 也被写成“钥匙串 ❌ 无快照”。
                let czfDidAccess = container.bookmarkResolved && container.containerURL.startAccessingSecurityScopedResource()
                defer { if czfDidAccess { container.containerURL.stopAccessingSecurityScopedResource() } }
                let dumpURL = container.containerURL.appendingPathComponent("CZFKeychainDump.plist")
                guard let data = try? Data(contentsOf: dumpURL),
                      let items = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else { continue }
                hasDump = true
                if !items.isEmpty { hasItems = true }
                if let attrs = try? fm.attributesOfItem(atPath: dumpURL.path),
                   let mdate = attrs[.modificationDate] as? Date,
                   (newestDate == nil || mdate > newestDate!) {
                    newestDate = mdate
                }
            }
            if !hasDump {
                lines.append("• \(name)：钥匙串 ❌ 无快照（装上桥接模块后没打开过 App，备份里没有令牌）")
            } else if !hasItems {
                lines.append("• \(name)：钥匙串 ⚠️ 快照为空")
            } else if let d = newestDate, Date().timeIntervalSince(d) > 24 * 3600 {
                let fmt = DateFormatter()
                fmt.dateFormat = "MM月d日 HH:mm"
                lines.append("• \(name)：钥匙串 ⚠️ 快照是 \(fmt.string(from: d)) 的（超过 1 天没刷新，登录后先打开 App 切一次后台再备份）")
            }
        }
        guard !lines.isEmpty else { return "" }
        return "⚠️ 钥匙串快照提醒：\n\(lines.joined(separator: "\n"))\n"
    }

    // 3.8.281：备份范围弹窗先报已有备份（日期 + 范围 + 锁定），再选
    // 范围；没旧备份时只显示原来的范围说明。只读本地 manifest，
    // 不触发 iCloud 下载（覆盖写的是本地那份）。
    // 3.8.404：改 static + 显式传 apps，供独立选页直接读。
    static func existingBackupSummaryText(for apps: [LCAppModel]) -> String {
        let fm = FileManager.default
        guard let docsURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return "" }
        let backupRoot = docsURL.appendingPathComponent("Backups")
        var lines: [String] = []
        for app in apps {
            let folderName = Self.backupFolderName(for: app, backupRoot: backupRoot, fm: fm)
            guard let info = Self.manifestInfo(of: backupRoot.appendingPathComponent(folderName)) else { continue }
            let name = app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? "Unknown"
            let scopeText: String
            switch info.scope {
            case "full": scopeText = "完整备份"
            case "login": scopeText = "登录态"
            case "keychain": scopeText = "仅钥匙串"
            default: scopeText = "未知范围"
            }
            // 3.8.565（L318-1）：锁了不再跳过——显式备份过人脸就备，定时仍跳过。
            let lockText = Self.isBackupLocked(folderName) ? " · 🔒已锁定（备份时需人脸识别）" : ""
            lines.append("• \(name)：已有备份 \(info.backupDate) · \(scopeText)\(lockText)")
        }
        if lines.isEmpty { return "" }
        let shown = lines.prefix(3).joined(separator: "\n")
        // L146-1：“等”后面是余数（总数减已列出的 3 个），不是总数。
        let more = lines.count > 3 ? "\n等 \(lines.count - 3) 个已有备份" : ""
        return "已有备份：\n\(shown)\(more)\n"
    }

    // 3.8.306：恢复范围弹窗先写清恢复的是谁——原来只问“恢复吗”，
    // 恢复错 App 才发现。只读本地 manifest，不触发 iCloud 下载。
    // 3.8.404：改 static + 显式传参，供独立选页直接读。
    static func restoreTargetText(all: Bool, url: URL?, folders: [URL]) -> String {
        if all {
            return "恢复全部备份。\n"
        }
        if let url = url {
            if let info = Self.czfDownloadedManifestInfo(of: url) {
                let name = info.displayName.isEmpty ? url.lastPathComponent : info.displayName
                let scopeText: String
                switch info.scope {
                case "full": scopeText = "完整备份"
                case "login": scopeText = "登录态"
                case "keychain": scopeText = "仅钥匙串"
                default: scopeText = "未知范围"
                }
                return "恢复「\(name)」的备份（\(info.backupDate) · \(scopeText)）。\n"
            }
            return "恢复「\(url.lastPathComponent)」的备份。\n"
        }
        if !folders.isEmpty {
            let names = folders.map { url in
                Self.czfDownloadedManifestInfo(of: url)?.displayName ?? url.lastPathComponent
            }.filter { !$0.isEmpty }
            if names.count > 3 {
                return "恢复 \(names.count) 个备份：\(names.prefix(3).joined(separator: "、"))等。\n"
            }
            return "恢复 \(names.count) 个备份：\(names.joined(separator: "、"))。\n"
        }
        return ""
    }

    /// 恢复范围弹窗选完后分发：单个恢复走 pendingRestoreURL，
    /// 一键恢复全部走 pendingRestoreAll（同一个范围套全部），
    /// 多选恢复走 pendingRestoreFolders（只恢复勾中的文件夹，
    /// 选择备份 sheet 的“恢复”按钮喂它）。
    /// 多选恢复（换机向导）直接调 restoreSelectedBackups，
    /// 不走这个分发。
    func startPendingRestore(loginOnly: Bool) {
        // 后台持有：大文件恢复拷盘时切后台/锁屏，系统不会
        // 中途挂起；没它时主线程又被拷盘堵住，挂起不及时
        // 就看门狗杀进程（闪退）。过期回调留空是故意的：
        // 拷盘已挪后台（见三件套），主线程始终响应，过期
        // 只是干净挂起、回前台继续，不杀进程；恢复结束必
        // 调 endBackgroundTask。bgID 是 let，Task 捕获无
        // Sendable 问题。UIApplication 本文件已 import，
        // CZFHostKeepAlive 同款用法。
        let bgID = UIApplication.shared.beginBackgroundTask { }
        if pendingRestoreAll {
            pendingRestoreAll = false
            Task { await restoreAllBackups(loginOnly: loginOnly); UIApplication.shared.endBackgroundTask(bgID) }
        } else if let url = pendingRestoreURL {
            pendingRestoreURL = nil
            Task { await restoreFromBackup(at: url, loginOnly: loginOnly); UIApplication.shared.endBackgroundTask(bgID) }
        } else if !pendingRestoreFolders.isEmpty {
            let folders = pendingRestoreFolders
            pendingRestoreFolders = []
            Task { await restoreSelectedBackups(folders: folders, loginOnly: loginOnly); UIApplication.shared.endBackgroundTask(bgID) }
        } else {
            UIApplication.shared.endBackgroundTask(bgID)
        }
    }

    /// 一键恢复全部：逐个静默恢复、只在最后弹一个总报告（原
    /// 来每个备份弹一次自己的结果窗，十几个备份要点掉十几层）
    func restoreAllBackups(loginOnly: Bool) async {
        let merged = mergedBackupFolders()
        // 3.8.550（L210）：一个备份都没有时别报“完成（共 0 个）”假成功——
        // 一键恢复全部的入口行与范围选页都没有空表守卫（多选恢复那路
        // 有 .disabled 拦着，空选点不进来；换机向导的开始按钮也有
        // .disabled(migrationFolders.isEmpty)），merged 为空时循环直接
        // 跳过、尾部照常弹“完成（共 0 个备份）”成功弹窗。备份侧 L200
        // 已定规矩：0 个走错误通道明说；恢复单个空文件夹同款已在
        // restoreFromBackup 里走错误通道。
        if merged.isEmpty {
            await MainActor.run {
                // 3.8.551（L214）：空表早退也要清进度——doRestoreScope
                // 在函数头同步占了一位（L212-1），这里 return 时不
                // 清，入口行永远 disabled、备份/恢复全堵死（进度横
                // 幅也一直挂着“正在恢复…”）；尾部 :4120 本来就清，
                // 早退路是唯一漏清的一处（恢复其余两函数三路出口
                // 都清，见 L210 §1）。
                backupRestoreProgress = nil
                errorInfo = "没有可恢复的备份"
                errorShow = true
            }
            return
        }
        // v216：一键恢复前清空无数据文件夹（逐个恢复时追加，
        // 汇总弹窗里一次全给出来；不清空会把上次残留带进来）
        // 3.8.527（L54）：本函数从 startPendingRestore 的裸
        // Task 调来、不在主 actor 上，@State 回主线程再写。
        await MainActor.run {
            pendingNoDataFolders = []
        }
        var lines: [String] = []
        for (index, folderURL) in merged.enumerated() {
            await MainActor.run {
                backupRestoreProgress = "正在恢复全部备份：\(folderURL.lastPathComponent)（\(index + 1)/\(merged.count)）"
            }
            lines.append(await restoreFromBackup(at: folderURL, presentResult: false, loginOnly: loginOnly))
        }
        // 一键恢复全部：设置只做一次（单个恢复在各自报告里做，
        // 这里逐个调时 presentResult=false 不做，免得重复写）。
        if !loginOnly, let first = merged.first {
            let s = await Self.restoreCZFSettings(for: first)
            if s.found {
                if s.sortRestored {
                    lines.append("设置：已恢复 \(s.imported) 项，App 排序已直接恢复；手势、多任务栏、节点、分组已直接生效（核心在跑时节点自动重连），定时、窗口模式与窗口位置下次打开 App 时生效")
                } else {
                    lines.append("设置：已恢复 \(s.imported) 项；手势、多任务栏、节点、分组已直接生效（核心在跑时节点自动重连），定时、窗口模式与窗口位置下次打开 App 时生效")
                }
            } else {
                lines.append("设置：未找到设置备份（CZFSettingsBackup.json），开关需手动重设或用设置页导入")
            }
        }
        // 恢复完成：清 AppInfo 缓存与 dock 残留条目（恢复会改
        // 模型容器/换实例，旧缓存与旧条目会指错 App）。
        // 3.8.538（L67）：本函数从 startPendingRestore 的裸
        // Task 调来、不在主 actor 上（L54 注释自认），L54 只
        // 包了 @State 写、漏了这处静态调——refreshAfterAppChanged
        // 自带“必须在主线程调”（pruneStaleDockEntries 改
        // @Published apps，主线程手势/定时器正同时读它，离主
        // 线程改会竞态；clearCache 那半自带 barrier 队列、
        // 本来就是线程安全的）。回主线程再调。
        if #available(iOS 16.0, *) {
            await MainActor.run {
                MultitaskDockManager.refreshAfterAppChanged()
            }
        }
        // 注意：头数只认备份数（merged.count），不照抄下面
        // lines.count——settings 行也算进去了，设置恢复成功
        // 时头数会多算 1 个（restoreSelectedBackups 同款修法）。
        // 3.8.527（L54）：@State 回主线程再写（同本函数头）。
        await MainActor.run {
            backupRestoreProgress = nil
            successInfo = "一键恢复全部完成（共 \(merged.count) 个备份）：\n\n" + lines.joined(separator: "\n")
            successShow = true
        }
    }

    /// 恢复已选：与一键恢复全部同一套聚合（逐个静默恢复、
    /// 最后只弹一个总报告），只是集合是用户勾中的文件夹，
    /// 不是全部；单个文件夹失败不 abort 整批
    /// （restoreFromBackup(presentResult:false) 内已把失败
    // 消化成行摘要，见 v213/v219 容错）
    func restoreSelectedBackups(folders: [URL], loginOnly: Bool) async {
        // v216 同款：一键恢复前清空无数据文件夹（逐个恢复时
        // 追加，汇总弹窗里一次全给出来；不清空会把上次残留
        // 带进来）
        // 3.8.527（L54）：本函数从 startPendingRestore /
        // startMigrationRestore 的裸 Task 调来、不在主 actor
        // 上，@State 回主线程再写。
        await MainActor.run {
            pendingNoDataFolders = []
        }
        var lines: [String] = []
        for (index, folderURL) in folders.enumerated() {
            await MainActor.run {
                backupRestoreProgress = "正在恢复已选备份：\(folderURL.lastPathComponent)（\(index + 1)/\(folders.count)）"
            }
            lines.append(await restoreFromBackup(at: folderURL, presentResult: false, loginOnly: loginOnly))
        }
        // 设置只做一次（与一键恢复全部同款：单个恢复在各自
        // 报告里做，这里逐个调时 presentResult=false 不做，
        // 免得重复写；只对第一个已选文件夹做）
        if !loginOnly, let first = folders.first {
            let s = await Self.restoreCZFSettings(for: first)
            if s.found {
                if s.sortRestored {
                    lines.append("设置：已恢复 \(s.imported) 项，App 排序已直接恢复；手势、多任务栏、节点、分组已直接生效（核心在跑时节点自动重连），定时、窗口模式与窗口位置下次打开 App 时生效")
                } else {
                    lines.append("设置：已恢复 \(s.imported) 项；手势、多任务栏、节点、分组已直接生效（核心在跑时节点自动重连），定时、窗口模式与窗口位置下次打开 App 时生效")
                }
            } else {
                lines.append("设置：未找到设置备份（CZFSettingsBackup.json），开关需手动重设或用设置页导入")
            }
        }
        // 恢复完成：同款清缓存与 dock 残留（见一键恢复全部）。
        // 3.8.538（L67）：同款——本函数从裸 Task 调来（迁移
        // 恢复 startMigrationRestore 的裸 Task，L40 注释自认），
        // 静态调回主线程再跑。
        if #available(iOS 16.0, *) {
            await MainActor.run {
                MultitaskDockManager.refreshAfterAppChanged()
            }
        }
        // 注意：这里用 folders.count，不照抄一键恢复全部的
        // lines.count——后者把 settings 行也算进去了，设置
        // 恢复成功时会把头数多算 1 个；已选报头只认勾中数
        // 3.8.527（L54）：@State 回主线程再写（同本函数头）。
        await MainActor.run {
            backupRestoreProgress = nil
            successInfo = "恢复已选完成（共 \(folders.count) 个备份）：\n\n" + lines.joined(separator: "\n")
            successShow = true
        }
    }

    // 新5（3.8.277）：换机迁移向导——读所选来源里有什么。
    // 文件夹清单走现成的 backupFolders；App 数走现成的
    // previewItems；设置备份读源根目录的 CZFSettingsBackup.json
    //（与 restoreCZFSettings 同款文件；iCloud 占位文件现读会堵
    // 下载，放 detached 读，解析 + 判断仍在这里）。
    private func loadMigrationContents() async {
        // 3.8.591（L124）：只认最后一次选的来源——第 1 步有“上一步”，
        // 选本地后不等加载完就能回第 0 步改选 iCloud，两路裸 Task 并跑；
        // 原来四处 MainActor.run 写都无条件，后完成的旧任务会把新来源
        // 的文件夹/预览/设置标记盖掉（两任务在 previewItems 循环与
        // Task.detached 读盘两处 await 上交错，文件夹与预览可能各取
        // 一路、设置标记与文件夹对不上）。入口先在主线程取齐本次来源，
        // 每处写前先认仍是本次来源才写（:2623 预览“只认最后一次”同款）。
        let src = await MainActor.run { migrationSourceExternal }
        let folders = backupFolders(fromExternal: src)
        // 3.8.516（L40）：本函数从按钮/视图的裸 Task 调来、不在
        // 主 actor 上（L40-1 同款），migrationFolders/
        // migrationPreviews/migrationHasSettings/migrationHasSort/
        // migrationHasSchemes 全是 @State，回主线程再写；读盘
        // 与 previewItems 仍在外面。
        await MainActor.run {
            guard migrationSourceExternal == src else { return }
            migrationFolders = folders
        }
        var items: [BackupPreviewItem] = []
        for folder in folders {
            items.append(contentsOf: await Self.previewItems(for: folder))
        }
        await MainActor.run {
            guard migrationSourceExternal == src else { return }
            migrationPreviews = items
        }
        let settingsURL: URL?
        if src {
            settingsURL = Self.externalBackupFolderURL()?.appendingPathComponent("CZFSettingsBackup.json")
        } else {
            settingsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("CZFSettingsBackup.json")
        }
        await MainActor.run {
            guard migrationSourceExternal == src else { return }
            migrationHasSettings = false
            migrationHasSort = false
            migrationHasSchemes = false
        }
        if let url = settingsURL {
            let dict: [String: Any]? = await Task.detached {
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }.value
            if let dict {
                await MainActor.run {
                    guard migrationSourceExternal == src else { return }
                    migrationHasSettings = true
                    migrationHasSort = dict["LCCustomSortOrder"] != nil || dict["LCAppSortType"] != nil
                    migrationHasSchemes = dict["LCCustomSortSchemes"] != nil
                }
            }
        }
    }

    // 新5（3.8.277）：向导的一键恢复——复用现成的恢复已选：
    // 逐个静默恢复 App + 设置只做一次 + 进度一条线
    //（backupRestoreProgress）+ 最后汇总报告。报告在本向导
    // 第 4 步显示，父页的 success 弹窗压住（同一次 Task 内
    // 同步关掉，不会闪出来）。
    private func startMigrationRestore() {
        // 3.8.582（BKP-2）：换机向导不走 doRestoreScope 的人脸关口——
        // 含锁住备份时先过一次人脸（照 doRestoreScope 同款：含锁定
        // 才弹、整批只弹一次；失败/取消不开始）。自动恢复不走这里，
        // 不弹人脸（doRestoreScope 注释同款）。
        let folders = migrationFolders
        if folders.contains(where: { lockedBackupNames.contains($0.lastPathComponent) }) {
            Task {
                let ok = (try? await LCUtils.authenticateUserForced()) ?? false
                guard ok else { return }
                await MainActor.run { self.czfStartMigrationRestoreAfterAuth(folders: folders) }
            }
            return
        }
        czfStartMigrationRestoreAfterAuth(folders: folders)
    }

    /// startMigrationRestore 的后半段（3.8.582（BKP-2））：人脸关口通过（或无需关口）后才进。
    private func czfStartMigrationRestoreAfterAuth(folders: [URL]) {
        migrationStep = 2
        migrationRunning = true
        Task {
            await restoreSelectedBackups(folders: folders, loginOnly: false)
            // 3.8.516（L40）：本 Task 是裸 Task、不在主 actor 上
            //（L40-1 同款），successShow/migrationReport/
            // migrationRunning/migrationStep 全是 @State，回主线
            // 程再写；successInfo 在同一跳里读，读到的就是刚写
            // 完的最终值。
            await MainActor.run {
                successShow = false
                migrationReport = successInfo.isEmpty ? "恢复完成，未返回报告。" : successInfo
                migrationRunning = false
                migrationStep = 3
            }
        }
    }

    // 新5（3.8.277）：换机迁移向导界面。4 步：① 选备份来源
    //（本地/iCloud 文件夹）② 列出里面有什么（App 数量、有没有
    // 设置备份、有没有排序）③ 一键恢复 App + 设置 + 排序，进度
    // 一条线 ④ 最后给汇总报告。恢复逻辑不另写，全走现成的
    // restoreSelectedBackups / restoreCZFSettings / 进度报告。
    @ViewBuilder
    private var migrationWizardView: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: LCTheme.Spacing.l) {
                Text("第 \(migrationStep + 1) 步，共 4 步")
                    .font(.caption)
                    .foregroundColor(.secondary)
                if migrationStep == 0 {
                    // 3.8.322 液体化繁为简：选项卡圆角 12→20，
                    // 与面板卡片行统一。
                    Text("选备份来源")
                        .font(.title2).bold()
                    Text("从哪份备份恢复？本地是本机文稿里的 Backups，iCloud 是你选的 iCloud 备份文件夹。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Button {
                        migrationSourceExternal = false
                        migrationStep = 1
                        Task { await loadMigrationContents() }
                    } label: {
                        HStack {
                            Text("本地备份")
                            Spacer()
                            Text("\(migrationLocalCount) 个文件夹")
                                .foregroundColor(.secondary)
                        }
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                    }
                    .buttonStyle(.plain)
                    Button {
                        migrationSourceExternal = true
                        migrationStep = 1
                        Task { await loadMigrationContents() }
                    } label: {
                        HStack {
                            Text("iCloud 备份文件夹")
                            Spacer()
                            Text(Self.externalBackupFolderURL() == nil ? "未选择" : "\(migrationExternalCount) 个文件夹")
                                .foregroundColor(.secondary)
                        }
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                    }
                    .buttonStyle(.plain)
                    .disabled(Self.externalBackupFolderURL() == nil)
                    Spacer()
                } else if migrationStep == 1 {
                    Text("里面有什么")
                        .font(.title2).bold()
                    if migrationFolders.isEmpty {
                        Text("这个来源下没有备份文件夹。")
                            .foregroundColor(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: LCTheme.Spacing.s) {
                            Text("App 备份：\(migrationFolders.count) 个文件夹，共 \(migrationPreviews.count) 个 App")
                            Text(migrationHasSettings ? "设置备份：有" : "设置备份：没有")
                            if migrationHasSettings {
                                Text(migrationHasSort ? "App 排序：有，会一起恢复" : "App 排序：没有")
                                if migrationHasSchemes {
                                    Text("排序方案：有，会一起恢复")
                                }
                            }
                        }
                        .font(.subheadline)
                        List {
                            ForEach(migrationFolders, id: \.self) { folder in
                                Text(folder.lastPathComponent)
                                    .lineLimit(1)
                            }
                        }
                        .listStyle(.plain)
                    }
                    Spacer()
                    HStack {
                        Button("上一步") { migrationStep = 0 }
                        Spacer()
                        Button("一键恢复") { startMigrationRestore() }
                            .disabled(migrationFolders.isEmpty || migrationRunning)
                            .buttonStyle(.borderedProminent)
                    }
                } else if migrationStep == 2 {
                    Text("正在恢复")
                        .font(.title2).bold()
                    if let progress = backupRestoreProgress {
                        HStack(spacing: LCTheme.Spacing.s) {
                            ProgressView()
                            Text(progress)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                    } else {
                        Text("准备恢复…")
                            .foregroundColor(.secondary)
                    }
                    Text("恢复期间请不要关闭 LiveContainer，App 与设置按顺序恢复。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                } else {
                    Text("恢复完成")
                        .font(.title2).bold()
                    ScrollView {
                        Text(migrationReport ?? "恢复完成，未返回报告。")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Spacer()
                    HStack {
                        Spacer()
                        Button("完成") { showMigrationWizard = false }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding()
            .navigationTitle("换机迁移向导")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showMigrationWizard = false }
                        .disabled(migrationRunning)
                }
            }
            .onAppear {
                migrationLocalCount = backupFolders(fromExternal: false).count
                migrationExternalCount = Self.externalBackupFolderURL() != nil ? backupFolders(fromExternal: true).count : 0
            }
        }
    }

    /// 恢复一个备份文件夹。presentResult=true（恢复单个时）照旧
    /// 弹完整报告；false（一键恢复全部逐个调）时不弹窗，返回一行
    /// 摘要给调用方汇总成一个总报告。返回值单个恢复时不用
    @discardableResult
    func restoreFromBackup(at backupURL: URL, presentResult: Bool = true, loginOnly: Bool = false) async -> String {
        let fm = FileManager.default
        if presentResult {
            // 3.8.527（L54）：本函数从 startPendingRestore /
            // 一键/已选恢复的裸 Task 调来、不在主 actor 上，
            // @State 回主线程再写（restoreOneApp 的 @Published
            // 写已按 L37 包过，同链的 @State 写是漏网）。
            await MainActor.run {
                backupRestoreProgress = "正在恢复 \(backupURL.lastPathComponent)…"
                // v216：单个恢复先清无数据文件夹（结果弹窗按钮点过
                // 也清，双保险，不漏到下一次无关弹窗里）
                pendingNoDataFolders = []
            }
        }
        do {
            // 新结构：backupURL 直接是单个 App 的备份文件夹（如 Backups/GitHub/）
            // 兼容旧结构：如果是时间戳文件夹，里面是多个 App 文件夹
            let folderName = backupURL.lastPathComponent
            let manifestURL = backupURL.appendingPathComponent("manifest.json")
            // iCloud 备份可能只同步了文件夹壳、内容元数据还没到本机：
            // 直接读会读到空文件夹，误报“成功 0 个”。先触发下载，
            // 等 manifest 出现且有非 manifest 子项再读（manifest 是
            // 小 JSON、先到，单凭它跳出会撞上容器还没到的假 0）；
            // 等不到才按空处理。已同步好的文件夹第一次检查就通过，
            // 不多等。注意：无 manifest 的旧结构文件夹等不满这个
            // 条件（15 秒走满才按原流程走，只是多等一次，不影响
            // 结果——现备份必写 manifest，旧结构已是少数）。
            if let extURL = Self.externalBackupFolderURL(),
               backupURL.path.hasPrefix(extURL.path + "/") {
                try? fm.startDownloadingUbiquitousItem(at: backupURL)
                for _ in 0..<15 {
                    if fm.fileExists(atPath: manifestURL.path),
                       let children = try? fm.contentsOfDirectory(at: backupURL, includingPropertiesForKeys: nil),
                       children.contains(where: { $0.lastPathComponent != "manifest.json" }) { break }
                    // 3.8.527（L54）：@State 回主线程再写（同本函数头）。
                    await MainActor.run {
                        backupRestoreProgress = "正在从 iCloud 下载 \(folderName)…"
                    }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
            let isSingleAppFolder = fm.fileExists(atPath: manifestURL.path)

            let appFolders: [URL]
            if isSingleAppFolder {
                appFolders = [backupURL]
            } else {
                // 3.8.527（L54）：同 restoreOneApp 的容器枚举——
                // 只认目录，时间戳文件夹里的杂散文件不再被当成
                // 一个 App 进恢复（原来会多一条失败记录）；单个
                // 失败本就按 App 隔离，这里只是不让杂散文件占
                // 一个失败名额。
                appFolders = try fm.contentsOfDirectory(at: backupURL, includingPropertiesForKeys: [.isDirectoryKey])
                    .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            }
            // 空文件夹：直接报失败，不再走“成功 / 恢复完成：0 个 App”误导人。
            // iCloud 内容没同步到时上面已等过 15 秒，还空就是真空。
            if appFolders.isEmpty {
                let msg = "这个备份文件夹是空的，没有可恢复的数据（iCloud 内容可能还没同步到本机，稍后再试；或文件夹里确实没有备份）"
                if presentResult {
                    // 3.8.527（L54）：@State 回主线程再写（同本函数头）。
                    await MainActor.run {
                        backupRestoreProgress = nil
                        errorInfo = msg
                        errorShow = true
                    }
                }
                return "\(folderName)：\(msg)"
            }
            var restoredCount = 0
            var keychainFoundTotal = 0
            var keychainPlistTotal = 0
            var keychainQueuedTotal = 0
            var keychainImportedTotal = 0
            var keychainUnwritableTotal = 0
            // 宿主直写第一个非成功错误码（连同 App 名）：直写
            // 失败码以前算了没展示，下次测试看到“钥匙串没回来”
            // 时能直接点名卡在哪一环（-34018 多为无权访问组）。
            var keychainStatusFirst: (name: String, status: OSStatus)?
            var missing: [(folder: URL, name: String, bundleID: String)] = []
            var noDataApps: [String] = []
            // 兜底配对 / 多候选对不上的 App（见配对兜底注释）：
            // 只记名，不新开 UserDefaults 键
            var ambiguousApps: [String] = []
            var fallbackPairedApps: [String] = []
            // 单个恢复失败不 abort 整批（照抄 v213 备份侧模式）：
            // 原来 restoreOneApp 一 throw，整个 restoreFromBackup
            // 跳到外层 catch，后面所有 App 都没恢复、报告也丢了。
            // 单个失败记下来继续恢复后面的，最后在报告里列出。
            var restoreFailedApps: [String] = []
            // 3.8.286：组容器恢复失败的 App（旧数据已保留，只
            // 是该组没恢复回来；与整 App 失败分开列）
            var groupFailedApps: [String] = []
            // B-6：会话文件合并失败总数与路径（前 10 条，带 App
            // 名前缀；与备份侧 #13 的回执同款写法）。
            var mergeFailedTotal = 0
            var mergeFailedPathsTotal: [String] = []
            // 3.8.294（P0-4）：iCloud 未下完、恢复可能不完整的
            // App（仍算恢复成功计入 restoredCount，单列提示，
            // 不进 noDataApps——数据确实部分恢复了）
            var downloadIncompleteApps: [String] = []
            // 3.8.581（L438-2）：恢复后保留的空容器（钥匙串组仍有登录态）——报告单列。
            var keptEmptyApps: [String] = []
            // 3.8.582（BKP-1）：备份时快照已过期的 App——报告单列明报。
            var staleSnapshotApps: [String] = []
            var versionMismatchApps: [String] = []
            var missingFolders: [URL] = []
            // v216：无数据文件夹（与 noDataApps 文本并行）：结果
            // 弹窗里“在文件 App 里打开”按钮用它定位核对。
            var noDataFolders: [NoDataFolderEntry] = []
            // v216：钥匙串已排队的 App（恢复完逐个提示打开一次，
            // 排队快照在 App 下次全新启动时才由桥写回）。
            var keychainQueuedApps: [String] = []
            // 3.8.540（L70）：同函数 :4454/:4522 已认——本函数跑在裸
            // Task 上，sharedModel.apps/hiddenApps 是 @Published，
            // 直接读是跨线程读；经 MainActor.run 取快照（匹配只读
            // 快照，语义不变）。
            let allApps = await MainActor.run { sharedModel.apps + sharedModel.hiddenApps }
            // 3.8.543（L73）：元素级也要快照——数组快照只定了数组
            // 本身，下面匹配读的 dataUUID/displayName/
            // bundleIdentifier 是 _info 读、uiContainers.first 是
            // @Published 读，离主线程读是 L70 漏掉的一层；匹配
            // 只读快照里的身份字段，命中的 App 仍取原模型。
            let allAppIdentities = await MainActor.run {
                allApps.map { app in
                    (app: app,
                     dataUUID: app.appInfo.dataUUID ?? "",
                     displayName: app.appInfo.displayName() ?? "",
                     bundleIdentifier: app.appInfo.bundleIdentifier() ?? "",
                     firstContainerFolder: app.uiContainers.first?.folderName ?? "")
                }
            }
            for (index, appFolder) in appFolders.enumerated() {
                let folderName = appFolder.lastPathComponent
                if presentResult {
                    // 3.8.527（L54）：@State 回主线程再写（同本函数头）。
                    await MainActor.run {
                        backupRestoreProgress = "正在恢复 \(folderName)（\(index + 1)/\(appFolders.count)）"
                    }
                }
                // v216：先按 manifest dataUUID 精确匹配实例——
                // 同款多开的新备份文件夹名带实例后缀（Muse /
                // Muse（xxxxxxxx）），靠文件夹名猜会错位；dataUUID
                // 对上就是同一个实例。对不上时走下面旧逻辑（老备
                // 份不动，显示名/Bundle ID/改名兜底照旧）。
                var app: LCAppModel? = nil
                if let json = await Self.manifestDict(appFolder: appFolder),
                   let du = json["dataUUID"], !du.isEmpty {
                    app = allAppIdentities.first(where: { $0.dataUUID == du })?.app
                }
                // 再按显示名匹配，再按 Bundle ID 匹配
                // 多开同名不猜首个：同款多开未改名时两个实例显示名
                // 相同，first(where:) 按数组顺序取，顺序一变就串
                // 到另一个实例（间歇串号）。多候选时先按文件夹名
                // 里的实例后缀“（xxxxxxxx）”（dataUUID 前 8 位）
                // 精确认，认不出就不猜、留给后面阶段处理。
                if app == nil {
                    let nameCandidates = allAppIdentities.filter {
                        $0.displayName == folderName ||
                        $0.bundleIdentifier == folderName
                    }
                    if nameCandidates.count == 1 {
                        app = nameCandidates[0].app
                    } else if nameCandidates.count > 1,
                              let suffix = Self.czfInstanceSuffix(fromFolderName: folderName) {
                        app = nameCandidates.first(where: { $0.dataUUID.hasPrefix(suffix) })?.app
                            ?? nameCandidates.first(where: { $0.firstContainerFolder.hasPrefix(suffix) })?.app
                    }
                }
                // 改名后旧备份兜底：显示名对不上了，看 manifest 的
                // Bundle ID；同款只装了一个时才能唯一认出，多开装
                // 了两个时不猜（猜错会把数据还给错的那个）。
                if app == nil,
                   let json = await Self.manifestDict(appFolder: appFolder),
                   let bid = json["bundleIdentifier"], !bid.isEmpty {
                    let matches = allAppIdentities.filter { $0.bundleIdentifier == bid }
                    if matches.count == 1 {
                        // 显示名一致校验：manifest 记的显示名必须和
                        // 唯一候选的显示名对上，否则可能是同款多开
                        // 的另一个实例（只装 Muse、恢复 Muse5 备份
                        // 时就会误认成 Muse，Muse5 数据盖进 Muse）。
                        // 对不上不猜，走未安装流程（装/手动导入），
                        // 宁可恢复失败也不错位。manifest 没写显示名
                        // 的老备份沿用旧行为（count==1 即认）。
                        let manifestName = json["displayName"] ?? ""
                        let candidateName = matches[0].displayName
                        if manifestName.isEmpty || manifestName == candidateName {
                            app = matches[0].app
                        }
                    }
                }
                // 兜底配对（严格三段全 miss 时才进，不换严格规则）：
                // 删 Live 重装后全部 manifest dataUUID 都过期，严格
                // 第一段全灭；文件夹名是多开后缀名、显示名改过时
                // 第二段也灭；第三段又被显示名一致校验拦住时，
                // 整个备份就掉进“未安装”流程——App 明明装着，却
                // 要去源里重装，源里没有就报 0。这两段只在唯一
                // 候选时才认，多候选一律不猜（见 ambiguousApps）。
                // 兜底配对成功后走下面同一套 restoreOneApp 全流程
                //（数据 + 钥匙串排队），不只报个数。
                // 4a：按 manifest Bundle ID 兜底（唯一候选才认；
                // 显示名不要求一致——改名/删剩单实例时显示名
                // 对不上是常态；Bundle ID 是 App 身份，不同
                // Bundle ID 的绝不配。已知取舍：同款多开删剩
                // 一个时，这段会把已删实例的备份配给现存同款
                // 实例——要避开就保留两个实例再恢复）。
                var fallbackNote: String? = nil
                var ambiguousNote: String? = nil
                if app == nil,
                   let json = await Self.manifestDict(appFolder: appFolder),
                   let bid = json["bundleIdentifier"], !bid.isEmpty {
                    let matches = allAppIdentities.filter { $0.bundleIdentifier == bid }
                    if matches.count == 1 {
                        // 名字对不上不配：多开兄弟的备份不能盖进现存
                        // 实例（间歇串号的主路——只剩 muse 时恢复
                        // muse8 的备份，4a 按 Bundle ID 单候选就配
                        // 给 muse）。与第 3 段同款要求：manifest 有
                        // 显示名时必须与候选一致，否则走下面“未安
                        // 装”流程自动新建该名字的实例再恢复。
                        let manifestName = json["displayName"] ?? ""
                        let candidateName = matches[0].displayName
                        if manifestName.isEmpty || manifestName == candidateName {
                            app = matches[0].app
                            fallbackNote = "按 Bundle ID 兜底"
                        }
                    } else if matches.count > 1 {
                        ambiguousNote = "同款多开 \(matches.count) 个，无法唯一确定"
                    }
                }
                // 4b：按 manifest 显示名兜底（唯一候选才认；若
                // manifest 有 Bundle ID，候选的 Bundle ID 必须
                // 一致——同名不同 App 绝不配。4a 已判多候选时
                // 跳过本段：同款实例显示名相同，显示名无法
                // 再区分它们，猜了也是错）。
                if app == nil, ambiguousNote == nil,
                   let json = await Self.manifestDict(appFolder: appFolder),
                   let manifestName = json["displayName"], !manifestName.isEmpty {
                    let manifestBid = json["bundleIdentifier"] ?? ""
                    let matches = allAppIdentities.filter {
                        $0.displayName == manifestName &&
                        (manifestBid.isEmpty || $0.bundleIdentifier == manifestBid)
                    }
                    if matches.count == 1 {
                        app = matches[0].app
                        fallbackNote = "按显示名兜底"
                    } else if matches.count > 1 {
                        ambiguousNote = "同名 \(matches.count) 个，无法唯一确定"
                    }
                }
                // 兜底多候选：App 装着但无法唯一确定，不进
                // “未安装”流程（否则会去源里重装一个重复实例），
                // 也不猜——报告里明说对不上。
                if app == nil, let note = ambiguousNote {
                    ambiguousApps.append("\(folderName)（\(note)）")
                    continue
                }
                guard let app else {
                    // App 未安装：记下它的备份文件夹和身份，后面先装再恢复
                    var appName = folderName
                    var appBundleID = ""
                    if let json = await Self.manifestDict(appFolder: appFolder) {
                        if let displayName = json["displayName"], !displayName.isEmpty {
                            appName = displayName
                        }
                        appBundleID = json["bundleIdentifier"] ?? ""
                    }
                    missing.append((folder: appFolder, name: appName, bundleID: appBundleID))
                    continue
                }
                // 3.8.583（L114）：报告里用的显示名取快照里的——本函数跑裸 Task，
                // displayName() 读 _info NSMutableDictionary（LCAppInfo.m:148，
                // 先读 LCCustomDisplayName），离主线程读与主线程写（改名写
                // customDisplayName、启动写 lastLaunched）竞态，是 L73/L74
                // 元素级快照的漏网：下面 9 处报告聚合全在裸 Task 上直读；
                // allAppIdentities 已在恢复前取齐，app 五路匹配全出自它，
                // 一定对得上（对不上回落文件夹名，与原来 ?? folderName 同款）。
                let reportName = allAppIdentities.first(where: { $0.app === app })?.displayName ?? folderName
                do {
                    // v216：iCloud 下载进度经闭包回主线程写文案
                    //（只在外部源等待时触发；本地恢复不报进度）。
                    let outcome = try await Self.restoreOneApp(appFolder: appFolder, app: app, loginOnly: loginOnly, downloadProgress: { downloaded, total in
                        DispatchQueue.main.async {
                            self.backupRestoreProgress = "正在从 iCloud 下载：已下 \(downloaded) / 共 \(total) 个…"
                        }
                    })
                    keychainFoundTotal += outcome.keychainFound
                    keychainPlistTotal += outcome.keychainPlistFiles
                    keychainQueuedTotal += outcome.keychainQueued
                    keychainImportedTotal += outcome.keychainImported
                    keychainUnwritableTotal += outcome.keychainUnwritable
                    if keychainStatusFirst == nil && outcome.keychainStatus != errSecSuccess {
                        keychainStatusFirst = (reportName, outcome.keychainStatus)
                    }
                    // v216：钥匙串已排队的 App 记下来，报告末尾
                    // 逐个提醒打开一次（排队快照下次全新启动才写回）
                    if outcome.keychainQueued > 0 {
                        keychainQueuedApps.append(reportName)
                    }
                    // 3.8.286：组容器失败进报告（旧数据已保留）
                    if !outcome.groupRestoreFailed.isEmpty {
                        groupFailedApps.append("\(reportName)（组容器 \(outcome.groupRestoreFailed.joined(separator: "、")) 未恢复，旧数据已保留）")
                    }
                    // 3.8.581（L438-2）：空容器已保留（钥匙串组仍有登录态）进报告。
                    if !outcome.keptEmptyContainers.isEmpty {
                        keptEmptyApps.append("\(reportName)（\(outcome.keptEmptyContainers.count) 个空容器已保留，钥匙串组仍有登录态）")
                    }
                    // 3.8.582（BKP-1）：过期快照恢复进报告（见
                    // outcome.keychainSnapshotStale）。
                    if outcome.keychainSnapshotStale {
                        staleSnapshotApps.append(reportName)
                    }
                    // B-6：会话文件合并失败进报告（原文件未动，
                    // 可再恢复一次；路径带 App 名前缀，跨 App
                    // 同名路径不混淆）。
                    if outcome.mergedLoginFailed > 0 {
                        mergeFailedTotal += outcome.mergedLoginFailed
                        let mergeDisplayName = reportName
                        if mergeFailedPathsTotal.count < 10 {
                            mergeFailedPathsTotal.append(contentsOf: outcome.mergedLoginFailedPaths.prefix(10 - mergeFailedPathsTotal.count).map { "\(mergeDisplayName)/\($0)" })
                        }
                    }
                    // 3.8.294（P0-4）：下载未完成仍算恢复成功（部分
                    // 数据已拷回），单列进报告，不进 noDataApps。
                    if outcome.downloadIncomplete {
                        downloadIncompleteApps.append(reportName)
                    }
                    if outcome.ok {
                        restoredCount += 1
                        if await Self.backupVersionDiffers(appFolder: appFolder, app: app) {
                            versionMismatchApps.append(reportName)
                        }
                        if let note = fallbackNote {
                            fallbackPairedApps.append("\(reportName)（\(note)）")
                        }
                    } else {
                        // 完整恢复时带上备份里容器数：0 个 = 备份里真
                        // 没数据容器（备份侧缺东西）；>0 个 = 有容器
                        // 但都没恢复出数据（空壳/合并 0 个，恢复侧问题）。
                        // 登录态恢复也带数：容器数现已是实数（完整
                        // 备份登录态恢复取合并循环的顶层文件夹数，
                        // 不再是结构 0），会话合并数与钥匙串条数一
                        // 起，0 报告时能直接定位是文件夹空、合并 0
                        // 还是快照空——14:45 弹窗只写裸名，定不了。
                        let displayName = reportName
                        if loginOnly {
                            noDataApps.append("\(displayName)（备份里容器 \(outcome.containerFolderCount) 个，会话文件合并 \(outcome.mergedLoginFiles) 个，合并失败 \(outcome.mergedLoginFailed) 个，钥匙串快照 \(outcome.keychainFound) 条）")
                        } else {
                            noDataApps.append("\(displayName)（备份里容器 \(outcome.containerFolderCount) 个）")
                        }
                        // v216：无数据文件夹也记一份，结果弹窗里
                        // “在文件 App 里打开”按钮用它定位核对
                        noDataFolders.append(NoDataFolderEntry(name: displayName, folder: appFolder))
                    }
                } catch {
                    restoreFailedApps.append("\(reportName)：\(LCUtils.czfFriendlyError(error))")
                }
            }
            // 未安装的 App：先从源里下载安装，等装好再恢复它的数据。
            // 老逻辑是恢复和安装同时发：恢复当场报 0，安装请求又因为
            // 安装通道同时只接一个、其余被静默丢弃，最后谁也没成。
            // 现在一个个串行：装一个 → 等它出现在列表里 → 恢复 → 下一个
            var installRestoredCount = 0
            var installNotFound: [String] = []
            var installFailed: [String] = []
            // #5：源只拉一次——原来每缺一个 App 就把全部源 JSON
            // 重新拉一遍（N 个缺 App = N × 全源请求），现在先
            // 一次拉全表、后面只查表；没缺 App 时不拉
            let sourceApps = missing.isEmpty ? [] : await fetchAllSourceApps()
            // B-14：缺 App 的安装+等待并行化——原来串行：装一个
            // → 等 5 分钟 → 恢复 → 下一个；3 个都装失败要空等
            // 15 分钟。现在分三步：① 串行把每个缺 App 的下载
            // 地址定下来（源里找或请用户选 IPA，文件选择器不
            // 能并发）；② 把安装请求全发进队列（enqueueInstall
            // 本身串行排队，不会冲掉），各路并行等自己的 App
            // 出现，总等待取最长 5 分钟而不是叠加；③ 装好的
            // 逐个串行恢复（restoreOneApp 涉钥匙串/容器，不并
            // 行）。每路结果先收数组，合并时再碰共享计数。
            // 3.8.527（L54）：已装快照移到定地址循环之前取——原
            // 来在循环后取，用户给第一个缺 App 选 IPA 的几分钟
            // 里若顺手在 App 页手动装好了另一个缺 App，它会被
            // 含进快照，等待循环要求“快照里没有且显示名对上”，
            // 永远对不上、空等 5 分钟报安装失败、数据也不恢复。
            // 快照必须在发安装通知前取，移到循环前正好满足；
            // 且经 MainActor.run 取（sharedModel.apps/
            // hiddenApps 是 @Published，本函数跑在裸 Task 上、
            // 轮询子任务在 withTaskGroup 里，直接读是跨线程读）。
            let czfMissingBeforeApps = await MainActor.run {
                Set((sharedModel.apps + sharedModel.hiddenApps).map { ObjectIdentifier($0) })
            }
            var missingPlan: [(folder: URL, name: String, bundleID: String, url: URL)] = []
            for item in missing {
                if presentResult {
                    // 3.8.527（L54）：@State 回主线程再写（同本函数头）。
                    await MainActor.run {
                        backupRestoreProgress = "正在安装并恢复 \(item.name)（等安装完成）…"
                    }
                }
                // 3.8.299：源里没有待恢复的 App 时，别直接报“未在源中
                // 找到”了事（用户得自己退出恢复、去 App 页导 IPA、装
                // 好再回来恢复——这条路当初就没想通）。当场请用户选它
                // 的 IPA 文件，选好就走下面同一条安装通道、装好就恢复，
                // 整条链不出恢复流程；取消才记未找到。
                if let fromSource = downloadURLForApp(bundleID: item.bundleID, name: item.name, in: sourceApps) {
                    missingPlan.append((item.folder, item.name, item.bundleID, fromSource))
                } else if let picked = await pickIPAForRestore(appName: item.name) {
                    missingPlan.append((item.folder, item.name, item.bundleID, picked))
                } else {
                    installNotFound.append(item.name)
                }
            }
            // 等安装前先快照已装集合（所有路共用同一份快照）：
            // 原来按 Bundle ID 或显示名首匹配，装 Muse5 时列表
            // 里已有的 Muse（同款同 Bundle ID）会先被认成“装好
            // 了”，Muse5 的数据就盖进 Muse。只等新出现（快照里
            // 没有）且显示名对上的那一个；显示名对不上宁可超时
            // 报安装失败，也不错位恢复。
            // 快照已移到定地址循环之前取（见上，3.8.527/L54），
            // 这里不再重复取。
            struct CZFMissingWaitResult {
                let name: String
                let folder: URL
                let installedApp: LCAppModel?
                let cancelled: Bool
            }
            let czfMissingWaits = await withTaskGroup(of: CZFMissingWaitResult.self) { group in
                for plan in missingPlan {
                    group.addTask {
                        // 还原分身数据自带分身名（3.8.453）：预设名从备份
                        // 文件夹名（分身数据的名字）取，剥掉实例后缀
                        // “（xxxxxxxx）”。文件夹名是每实例的稳定标识，
                        // 用户在备份列表里看到的就是它；之前只用
                        // plan.name（manifest displayName），旧备份的
                        // manifest 还是原名时，预设名等于包内原名、
                        // 输名框照弹，用户还得手输分身名。文件夹名
                        // 为空才回落 plan.name。
                        let czfFolderPreset = Self.czfStripInstanceSuffix(from: plan.folder.lastPathComponent)
                        let czfPresetName = czfFolderPreset.isEmpty ? Self.czfStripInstanceSuffix(from: plan.name) : czfFolderPreset
                        await MainActor.run {
                            NotificationCenter.default.post(name: NSNotification.InstallAppNotification, object: ["url": plan.url, "forceAsNew": true, "customDisplayName": czfPresetName])
                        }
                        // 装好后 App 会进 sharedModel 的列表；2 秒一查，
                        // 最多等 5 分钟。B-13：循环里判 Task.isCancelled，
                        // 取消就立即退出，不再空转 150 次。
                        var installedApp: LCAppModel?
                        var waitCancelled = false
                        for _ in 0..<150 {
                            if Task.isCancelled { waitCancelled = true; break }
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            if Task.isCancelled { waitCancelled = true; break }
                            // 3.8.527（L54）：轮询经主线程取快照——
                            // 子任务跑在全局执行器上，sharedModel.apps/
                            // hiddenApps 是 @Published，主线程在安装
                            // 完成时改它、这里每 2 秒读它，跨线程读
                            // 写会读到不一致的中间态。
                            // 3.8.583（L114）：只取数组还不够——谓词里的
                            // displayName()/bundleIdentifier() 读 _info，
                            // 原来 first(where:) 在 MainActor.run 外面
                            // 跑、每 2 秒离主线程读一次，是 L73 元素级
                            // 快照的漏网；取数组 + 匹配挪进同一跳。
                            installedApp = await MainActor.run {
                                (sharedModel.apps + sharedModel.hiddenApps).first(where: {
                                    !czfMissingBeforeApps.contains(ObjectIdentifier($0)) &&
                                    // 显示名认预设名或 manifest 名任一：安装时
                                    // 传的是文件夹名剥后缀的预设名（czfPresetName），
                                    // manifest 名（plan.name）是备份时的显示名；
                                    // 实例改名后备份过，文件夹名冻在首次备份
                                    // 时、manifest 每次备份都重写，两边会岔开——
                                    // 只认 plan.name 时装好的 App 永远对不上，
                                    // 空等 5 分钟报安装失败、数据也不恢复。
                                    (($0.appInfo.displayName() ?? "") == plan.name || ($0.appInfo.displayName() ?? "") == czfPresetName) &&
                                    (plan.bundleID.isEmpty || ($0.appInfo.bundleIdentifier() ?? "") == plan.bundleID)
                                })
                            }
                            if installedApp != nil { break }
                        }
                        return CZFMissingWaitResult(name: plan.name, folder: plan.folder, installedApp: installedApp, cancelled: waitCancelled)
                    }
                }
                var collected: [CZFMissingWaitResult] = []
                for await r in group { collected.append(r) }
                return collected
            }
            for wait in czfMissingWaits {
                if wait.cancelled {
                    installFailed.append("\(wait.name)（已取消）")
                    continue
                }
                guard let installedApp = wait.installedApp else {
                    installFailed.append(wait.name)
                    continue
                }
                // 再缓 2 秒等安装收尾落稳，然后恢复这个 App 的数据
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                do {
                    // v216：同主循环（iCloud 进度 + 排队提醒 + 无数据定位）
                    let outcome2 = try await Self.restoreOneApp(appFolder: wait.folder, app: installedApp, loginOnly: loginOnly, downloadProgress: { downloaded, total in
                        DispatchQueue.main.async {
                            self.backupRestoreProgress = "正在从 iCloud 下载：已下 \(downloaded) / 共 \(total) 个…"
                        }
                    })
                    keychainFoundTotal += outcome2.keychainFound
                    keychainPlistTotal += outcome2.keychainPlistFiles
                    keychainQueuedTotal += outcome2.keychainQueued
                    keychainImportedTotal += outcome2.keychainImported
                    keychainUnwritableTotal += outcome2.keychainUnwritable
                    if keychainStatusFirst == nil && outcome2.keychainStatus != errSecSuccess {
                        keychainStatusFirst = (wait.name, outcome2.keychainStatus)
                    }
                    if outcome2.keychainQueued > 0 {
                        keychainQueuedApps.append(wait.name)
                    }
                    // 3.8.286：组容器失败进报告（旧数据已保留）
                    if !outcome2.groupRestoreFailed.isEmpty {
                        groupFailedApps.append("\(wait.name)（组容器 \(outcome2.groupRestoreFailed.joined(separator: "、")) 未恢复，旧数据已保留）")
                    }
                    // 3.8.581（L438-2）：空容器已保留（钥匙串组仍有登录态）进报告。
                    if !outcome2.keptEmptyContainers.isEmpty {
                        keptEmptyApps.append("\(wait.name)（\(outcome2.keptEmptyContainers.count) 个空容器已保留，钥匙串组仍有登录态）")
                    }
                    // 3.8.582（BKP-1）：过期快照恢复进报告（同主循环）。
                    if outcome2.keychainSnapshotStale {
                        staleSnapshotApps.append(wait.name)
                    }
                    // B-6：会话文件合并失败进报告（同主循环）。
                    if outcome2.mergedLoginFailed > 0 {
                        mergeFailedTotal += outcome2.mergedLoginFailed
                        if mergeFailedPathsTotal.count < 10 {
                            mergeFailedPathsTotal.append(contentsOf: outcome2.mergedLoginFailedPaths.prefix(10 - mergeFailedPathsTotal.count).map { "\(wait.name)/\($0)" })
                        }
                    }
                    // 3.8.294（P0-4）：下载未完成仍算恢复成功，单列进报告。
                    if outcome2.downloadIncomplete {
                        downloadIncompleteApps.append(wait.name)
                    }
                    if outcome2.ok {
                        installRestoredCount += 1
                        if await Self.backupVersionDiffers(appFolder: wait.folder, app: installedApp) {
                            versionMismatchApps.append(wait.name)
                        }
                    } else {
                        if loginOnly {
                            noDataApps.append(wait.name)
                        } else {
                            noDataApps.append("\(wait.name)（备份里容器 \(outcome2.containerFolderCount) 个）")
                        }
                        noDataFolders.append(NoDataFolderEntry(name: wait.name, folder: wait.folder))
                    }
                } catch {
                    restoreFailedApps.append("\(wait.name)：\(LCUtils.czfFriendlyError(error))")
                }
            }
            var msg = String(format: "lc.settings.restoreComplete".loc, restoredCount + installRestoredCount)
            if keychainFoundTotal > 0 {
                msg += "\n\n钥匙串：备份含 \(keychainFoundTotal) 条，已排队 \(keychainQueuedTotal) 条（打开 App 时由桥接模块写回），宿主直写 \(keychainImportedTotal) 条"
                if keychainUnwritableTotal > 0 {
                    msg += "\n其中 \(keychainUnwritableTotal) 条所属 App 不注入模块（桥接模块不加载），排队文件不会被写回"
                }
                // 直写失败码：以前算了没展示，“钥匙串没回来”时
                // 只能猜卡在哪一环；现在把第一个非成功码连 App
                // 名一起报出来。-34018 多为新签名描述文件没带
                // 共享钥匙串组（签名/描述文件问题，App 代码修不了，
                // 需重签带共享组的描述文件，或走文件会话恢复）。
                if let first = keychainStatusFirst {
                    msg += "\n宿主直写失败，错误码：\(first.status)（\(first.name)）"
                    if first.status == -34018 {
                        msg += "——多为新签名描述文件没带共享钥匙串组，需重签带共享组的描述文件"
                    }
                }
            } else if loginOnly {
                // 登录态恢复却一条钥匙串都没找到：登录态无从
                // 恢复，直接点名（以前这行直接消失，用户只能看
                // 到“恢复完成 0 个”干瞪眼）。常见原因：备份时
                // App 还没打开过、快照根本没生成。再分一层：
                // 快照文件在但读出 0 条 = 快照本身为空（桥跑过，
                // 没收到令牌），或文件还没同步完/已损坏——恢复
                // 侧读不到条目，分不出来；两路做法一样（确认
                // 文件夹已同步 + 打开 App 切后台重备），写在一起。
                if keychainPlistTotal > 0 {
                    msg += "\n\n钥匙串：备份里有快照文件但读出 0 条（快照本身为空，或文件还没同步完；先在文件 App 里确认文件夹已下载，再打开 App 切一次后台重新备份）"
                } else {
                    msg += "\n\n钥匙串：备份里没有钥匙串快照，登录态无从恢复（备份前先打开一次要备份的 App，让桥接模块生成快照）"
                }
            } else {
                // 3.8.566（L318-2）：完整恢复 0 条时报告也得点名——
                // 原来只有 loginOnly 分支有 0 条说法，完整恢复 0 条
                // 时报告只有“恢复完成 N 个”，用户以为登录也回来了。
                // 两种说法复用 loginOnly 分支：有快照读出 0 条 /
                // 根本没有快照（登录态无从恢复）。
                if keychainPlistTotal > 0 {
                    msg += "\n\n钥匙串：备份里有快照文件但读出 0 条（快照本身为空，或文件还没同步完；先在文件 App 里确认文件夹已下载，再打开 App 切一次后台重新备份）"
                } else {
                    msg += "\n\n钥匙串：备份里没有钥匙串快照，登录态无从恢复（备份前先打开一次要备份的 App，让桥接模块生成快照）"
                }
            }
            // v216：登录态提醒链——排队快照在 App 下次全新启动
            // 时才由桥写回，不打开就还没恢复登录态；恢复完逐个
            // 点名提醒（纯文本报告，不另开弹窗叠加）。
            if !keychainQueuedApps.isEmpty {
                msg += "\n\n—— 登录态提醒 ——\n以下 App 的钥匙串已排队，请逐个打开一次（排队快照在 App 下次全新启动时才由桥接模块写回，不打开就还没恢复登录态）：\n" + keychainQueuedApps.joined(separator: "\n")
            }
            // 完整恢复才带回全局设置：设置 JSON 跟备份一起刷新
            // （本地文稿根 + 外部备份根），但恢复流程从没读过它，
            // 删后重装开关一个都没回来就是这个缺口。只在单个恢复
            // 时做（一键恢复全部在汇总处做一次，免得每文件夹
            // 重复写）；登录态恢复不碰全局设置（范围弹窗承诺
            // “只写回登录”）。
            if !loginOnly && presentResult {
                let s = await Self.restoreCZFSettings(for: backupURL)
                if s.found {
                    if s.sortRestored {
                        msg += "\n\n设置：已恢复 \(s.imported) 项，App 排序已直接恢复；手势、多任务栏、节点、分组已直接生效（核心在跑时节点自动重连），定时、窗口模式与窗口位置下次打开 App 时生效"
                    } else {
                        msg += "\n\n设置：已恢复 \(s.imported) 项；手势、多任务栏、节点、分组已直接生效（核心在跑时节点自动重连），定时、窗口模式与窗口位置下次打开 App 时生效"
                    }
                } else {
                    msg += "\n\n设置：未找到设置备份（CZFSettingsBackup.json），开关需手动重设或用设置页导入"
                }
            }
            if installRestoredCount > 0 {
                msg += "\n\n其中 \(installRestoredCount) 个是先安装再恢复的"
            }
            if !installNotFound.isEmpty {
                // 3.8.299：源里没有时恢复流程已当场请用户选 IPA，
                // 走到这里是用户取消了选择（不是没提示就跳过）。
                msg += "\n\n未恢复（源里没有，也没选 IPA 文件；再恢复一次、选 IPA 即可装好恢复）：\n" + installNotFound.joined(separator: "\n")
            }
            if !installFailed.isEmpty {
                msg += "\n\n安装失败或超时（可到 App 页看报错后重试）：\n" + installFailed.joined(separator: "\n")
            }
            if !noDataApps.isEmpty {
                msg += "\n\n未能恢复数据的 App（备份里没有可对应的数据容器）：\n" + noDataApps.joined(separator: "\n")
            }
            if !fallbackPairedApps.isEmpty {
                msg += "\n\n兜底配对恢复的 App（严格匹配未命中，按唯一候选配对，走正常恢复全流程）：\n" + fallbackPairedApps.joined(separator: "\n")
            }
            if !ambiguousApps.isEmpty {
                msg += "\n\n无法唯一确定恢复目标的 App（未恢复，也未去重装；请保留对应实例后手动单文件夹恢复）：\n" + ambiguousApps.joined(separator: "\n")
            }
            if !restoreFailedApps.isEmpty {
                msg += "\n\n恢复失败的 App（已跳过，继续恢复了后面的）：\n" + restoreFailedApps.joined(separator: "\n")
            }
            if !groupFailedApps.isEmpty {
                msg += "\n\n组容器恢复失败的 App（旧数据已保留，未丢失）：\n" + groupFailedApps.joined(separator: "\n")
            }
            // B-6：会话文件合并失败单列（与备份侧 #13 的“⚠️ 拷贝
            // 失败”回执同款写法：总数 + 前 10 条路径 + 另有 N 个）。
            // 合并失败不抛错、原文件未动，可再恢复一次。
            if mergeFailedTotal > 0 {
                msg += "\n\n⚠️ 会话文件合并失败 \(mergeFailedTotal) 个（原文件未动，可再恢复一次）"
                if !mergeFailedPathsTotal.isEmpty {
                    msg += "（前 \(mergeFailedPathsTotal.count) 条：\n" + mergeFailedPathsTotal.joined(separator: "\n") + "）"
                    if mergeFailedTotal > mergeFailedPathsTotal.count {
                        msg += "\n另有 \(mergeFailedTotal - mergeFailedPathsTotal.count) 个未列出"
                    }
                }
            }
            if !downloadIncompleteApps.isEmpty {
                msg += "\n\niCloud 未下完，恢复可能不完整的 App（已恢复的部分数据可用；等 iCloud 同步完再恢复一次可补全）：\n" + downloadIncompleteApps.joined(separator: "\n")
            }
            if !keptEmptyApps.isEmpty {
                msg += "\n\n空容器已保留（钥匙串组仍有登录态，恢复后未删除）：\n" + keptEmptyApps.joined(separator: "\n")
            }
            // 3.8.582（BKP-1）：过期快照恢复单列明报——这份备份的钥匙串
            // 是旧令牌，恢复已把它写回去；若恢复后登录过期，重新登录
            // 后备份一次拿新快照。
            if !staleSnapshotApps.isEmpty {
                msg += "\n\n⚠️ 以下 App 的备份钥匙串快照在备份时已过期（恢复会用旧令牌替换当前登录）：\n" + staleSnapshotApps.joined(separator: "\n")
            }
            if !versionMismatchApps.isEmpty {
                msg += "\n\n备份版本与当前 App 版本不同的（数据已整套按备份时刻恢复；打开后若仍有个别信息异常，是新版读旧数据的兼容问题）：\n" + versionMismatchApps.joined(separator: "\n")
            }
            // 一个都没恢复成时别再弹“成功”：v214 真机上“成功 /
            // 恢复完成：0 个 App”就是这么误导人的（照抄 v213
            // 备份侧“一个都没成直接报失败清单”的规矩）。正文
            // 里各类失败清单照旧列出，只是换成错误弹窗。
            if presentResult {
                let totalRestored = restoredCount + installRestoredCount
                // 3.8.527（L54）：@State 回主线程再写（同本函数头）。
                await MainActor.run {
                    if totalRestored == 0 && (!restoreFailedApps.isEmpty || !noDataApps.isEmpty || !ambiguousApps.isEmpty || !installFailed.isEmpty || !installNotFound.isEmpty || !groupFailedApps.isEmpty) {
                        errorInfo = msg
                        errorShow = true
                    } else {
                        successInfo = msg
                        successShow = true
                    }
                }
                // 单个恢复完成：同款清缓存与 dock 残留。只在
                // presentResult 时跑一次；一键/已选逐个调时
                // presentResult=false，不重复跑（批完成时跑）。
                // 3.8.538（L67）：同款——本函数从裸 Task 调来
                //（L54 注释自认），上面 MainActor.run 块已关，
                // 这里回到全局执行器上；静态调回主线程再跑。
                if #available(iOS 16.0, *) {
                    await MainActor.run {
                        MultitaskDockManager.refreshAfterAppChanged()
                    }
                }
            }
            // 汇总用的一行摘要：恢复数 + 各类问题计数
            var line = "\(folderName)：已恢复 \(restoredCount + installRestoredCount) 个"
            var issues: [String] = []
            if !installNotFound.isEmpty { issues.append("未在源中找到 \(installNotFound.count) 个") }
            if !installFailed.isEmpty { issues.append("安装失败 \(installFailed.count) 个") }
            if !noDataApps.isEmpty { issues.append("无可恢复数据 \(noDataApps.count) 个") }
            if !ambiguousApps.isEmpty { issues.append("多候选对不上 \(ambiguousApps.count) 个") }
            if !restoreFailedApps.isEmpty { issues.append("恢复失败 \(restoreFailedApps.count) 个") }
            if !groupFailedApps.isEmpty { issues.append("组容器失败 \(groupFailedApps.count) 个") }
            if mergeFailedTotal > 0 { issues.append("会话合并失败 \(mergeFailedTotal) 个") }
            if !downloadIncompleteApps.isEmpty { issues.append("iCloud 未下完 \(downloadIncompleteApps.count) 个") }
            if !keptEmptyApps.isEmpty { issues.append("空容器已保留 \(keptEmptyApps.count) 个") }
            if !staleSnapshotApps.isEmpty { issues.append("快照过期 \(staleSnapshotApps.count) 个") }
            if !versionMismatchApps.isEmpty { issues.append("版本不同 \(versionMismatchApps.count) 个") }
            if !issues.isEmpty {
                line += "（" + issues.joined(separator: "、") + "）"
            }
            if !fallbackPairedApps.isEmpty {
                line += "（含兜底配对 \(fallbackPairedApps.count) 个）"
            }
            // 一键汇总以前丢钥匙串明细：单文件夹报告里有的数，
            // 汇总行里也要有，否则一键恢复后看不出登录态那路
            // 到底排队了几条、直写了几条。
            if keychainFoundTotal > 0 {
                line += "；钥匙串备份含 \(keychainFoundTotal) 条，已排队 \(keychainQueuedTotal) 条，宿主直写 \(keychainImportedTotal) 条"
                if keychainUnwritableTotal > 0 {
                    line += "，\(keychainUnwritableTotal) 条因未注入模块无法写回"
                }
            } else {
                // 3.8.566（L318-2）：汇总行同款——0 条时也要写清
                // 登录态没回来，不然一键恢复后只看汇总行以为全好了。
                if keychainPlistTotal > 0 {
                    line += "；钥匙串快照在但读出 0 条，登录态未恢复"
                } else {
                    line += "；钥匙串无快照，登录态未恢复"
                }
            }
            // v216：一键汇总也带登录态提醒（逐个打开一次才算写回）
            if !keychainQueuedApps.isEmpty {
                line += "；请逐个打开一次以下 App 完成登录态写回：" + keychainQueuedApps.joined(separator: "、")
            }
            // v216：无数据文件夹交给结果弹窗的“在文件 App 里
            // 打开”按钮（单个恢复先清后记；一键恢复逐个追加，
            // 汇总弹窗里一次全给出来）。
            // 3.8.527（L54）：@State 回主线程再写（同本函数头）。
            await MainActor.run {
                if presentResult {
                    pendingNoDataFolders = noDataFolders
                } else {
                    pendingNoDataFolders += noDataFolders
                }
                if presentResult {
                    backupRestoreProgress = nil
                }
            }
            return line
        } catch {
            if presentResult {
                // 3.8.527（L54）：@State 回主线程再写（同本函数头）。
                await MainActor.run {
                    backupRestoreProgress = nil
                    errorInfo = LCUtils.czfFriendlyError(error)
                    errorShow = true
                }
            }
            return "\(backupURL.lastPathComponent)：恢复失败（\(LCUtils.czfFriendlyError(error))）"
        }
    }

    /// 一次单 App 恢复的结果：ok 之外带上钥匙串的实况（备份
    /// 里有几条、写回几条、失败时系统给的错误码），失败提示
    /// 能直接点名卡在哪一环，不再只有一句"没有可恢复的数据"
    struct RestoreOutcome {
        var ok = false
        var keychainFound = 0
        var keychainImported = 0
        var keychainQueued = 0
        var keychainUnwritable = 0
        var keychainStatus: OSStatus = errSecSuccess
        // 备份文件夹里的数据容器文件夹数（manifest/.app/AppGroup/
        // Keychain 之外）：ok=false 时区分“备份里真没容器”和
        // “有容器但都没恢复出数据”（空壳/合并 0 个），下次测试
        // 看到“备份里没有可对应的数据容器”时能直接定位是哪种。
        // 登录态恢复时也是实数：完整备份登录态恢复的容器数取
        // 合并循环的顶层文件夹数（见 loginMergeFolderCount），
        // 不再是结构 0。
        var containerFolderCount = 0
        // 登录态合并进来的会话文件数（容器合并 + 组容器登录
        // 合并 + 完整备份会话合并之和）：登录态恢复报 0 时，
        // 凭它区分“备份里没东西”与“东西在但没合进来”。
        var mergedLoginFiles = 0
        // B-6：登录态合并失败数与路径（与备份侧 #13 对称）：
        // 合并失败不抛错、容器照常记恢复，但失败要进报告，
        // 否则“合并 0 个”分不出是备份里没东西还是东西在但
        // 没合进来；镜像份失败也记在这里。
        var mergedLoginFailed = 0
        var mergedLoginFailedPaths: [String] = []
        // 3.8.286：组容器整替失败的组名（原子替换后旧数据
        // 保留，失败要进报告，不能静默丢掉）。
        var groupRestoreFailed: [String] = []
        // 3.8.294（P0-4）：iCloud 下载未完成——任一段
        // waitForUbiquitousDownload 超时仍有文件未下完时为
        // true；本地文件夹、无文件、全部已下完时为 false。
        // 恢复可能只拷了一部分，报告里单列提示，不静默报成功。
        var downloadIncomplete = false
        // 3.8.581（L438-2）：恢复后保留的空容器文件夹名（文件夹空、但钥匙串组里还有该容器的登录态，不能删；报告单列）。
        var keptEmptyContainers: [String] = []
        // 3.8.582（BKP-1）：备份的 manifest 记了 keychainSnapshotStale=1——
        // 备份时快照已过期，恢复会把旧令牌写回去；报告里明报，别静默换。
        var keychainSnapshotStale = false
        // 备份 Keychain 目录里的 plist 文件数（不管条目数）：
        // 0 = 目录缺/空；>0 但 keychainFound=0 = 快照文件在
        // 但读出 0 条（空快照，或文件未同步完/已损坏）。
        var keychainPlistFiles = 0
    }

    /// 把一个 App 备份文件夹里的数据容器恢复到这个 App 名下。
    /// ok = 至少拷回一个容器或写回一条钥匙串。删后重装时容
    /// 器名对不上号，按原文件夹名放回原位并登记，登录态才能
    /// 跟着回来（见内注）。做成静态：安装流程装完新 App 后
    /// 也要调它自动恢复备份。
    /// iCloud 恢复前把数据下到本地：只对外部（iCloud）文件夹下的源生效，
    /// 本地备份直接返回（本地恢复行为不动）。文件夹壳先到、大文件后到时，
    /// 直接拷会拷到占位空壳——钥匙串那处已因此加过单文件等待，
    /// 数据容器和组容器之前没等，是同一类缺口。做法：对文件夹内
    /// 所有文件逐个触发下载，轮询到全部 .current 或超时（默认 120 秒）；
    /// 超时不报错，照常拷（拷到多少算多少，不比现在更差）。
    /// v216：onProgress 已下数/总数回调（非逃逸闭包，调用方
    /// 在主线程写进度文案）。本地文件夹直接返回、不报进度；
    /// 总数为 0 时不报（没东西可等）；提前下完时报 (total, total)。
    /// 3.8.294（P0-4）：返回全部文件是否真正下完——本地文件
    /// 夹、无文件、轮询到全部 .current 为 true，超时仍有未下
    /// 完为 false；调用方记进 outcome，报告里单列提示。
    static func waitForUbiquitousDownload(_ url: URL, fm: FileManager, maxSeconds: Int = 120, onProgress: ((Int, Int) -> Void)? = nil) async -> Bool {
        guard let extURL = Self.externalBackupFolderURL(),
              url.path.hasPrefix(extURL.path + "/") else { return true }
        try? fm.startDownloadingUbiquitousItem(at: url)
        // 整树枚举挪后台：大容器几万文件时逐个 resourceValues
        // 在主线程同样是秒级长堵；逻辑与原来一字不差（上限、
        // 逐个触发下载），只换执行线程。轮询段 v222 起也挪
        // 后台（见下面轮询段注释）——filter 的逐文件
        // resourceValues 在大容器上同样是秒级长堵。
        let files: [URL] = await Task.detached {
            let fm = FileManager.default
            guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .ubiquitousItemDownloadingStatusKey], options: [.skipsHiddenFiles]) else { return [URL]() }
            var out: [URL] = []
            for case let file as URL in enumerator {
                // 上限 20000 → 100000：用户实测一个备份 22832 个文件，
                // 旧上限会漏掉 20000 之后的全部文件（既不触发下载、又
                // 不等它们），恢复直接拷到占位空壳。100000 以上仍截断
                // （极端大备份的残留上限，超时照常拷，不比现在更差）。
                if out.count > 100000 { break }
                if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
                out.append(file)
                try? fm.startDownloadingUbiquitousItem(at: file)
            }
            return out
        }.value
        if files.isEmpty { return true }
        // 只轮询还没下完的：原来每秒全量扫一遍（N 个文件 × 120 秒），
        // 文件一多就是几百万次 resourceValues；下完的移出本轮，越轮越少。
        // 语义跟原来一致：读不到状态按已下完处理（不卡住），状态
        // 为空或未下完继续等，超时照常拷。
        // 轮询段也挪后台（v222）：filter 的逐文件 resourceValues
        // 在主线程是秒级长堵（大容器 × 120 秒）；sleep 本身不占
        // 线程，但跟 filter 同段、一起挪，调用方线程只剩一次
        // detached 跳转。filter 用 URL.resourceValues，不碰
        // FileManager，故 detached 只捕获 files（纯 URL）与进度
        // 值；onProgress 必须回主线程发——调用方在主线程写文案
        // （见 v216 注释），detached 内直接调会跑到后台线程。
        // 本 target 是 Swift 5 mode（project.pbxproj，app target
        // LiveContainerSwiftUI 的 SWIFT_VERSION = 5.0），捕获
        // onProgress 闭包可编译；CI 为最终 verdict。
        return await Task.detached {
            var remaining = files
            if !files.isEmpty { await MainActor.run { onProgress?(0, files.count) } }
            for _ in 0..<maxSeconds {
                remaining = remaining.filter { file in
                    // 3.8.722（B-3）：与 isFileDownloaded / czfEnsureFileDownloaded
                    // 对齐——原来只认 .current，.downloaded 文件永远留在
                    // remaining 里，每次恢复每文件夹白等满 120 秒、结尾误报
                    // downloadIncomplete；.downloaded 且不在下载中即本地副本
                    // 完整，视为下完。读不到状态按已下完处理（原来语义，不变）。
                    guard let values = try? file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey]) else { return false }
                    if values.ubiquitousItemDownloadingStatus == .current { return false }
                    if values.ubiquitousItemDownloadingStatus == .downloaded && values.ubiquitousItemIsDownloading != true { return false }
                    return true
                }
                if !files.isEmpty {
                    let done = files.count - remaining.count
                    await MainActor.run { onProgress?(done, files.count) }
                }
                if remaining.isEmpty { return true }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            return false
        }.value
    }

    /// 恢复拷盘三件套（只挪纯 FileManager 活，不动模型/@State）：
    /// 整容器 copyItem（GB 级）在调用方线程同步跑是恢复闪退
    /// 的根因——恢复经 Task{} 从 UI 发起、继承 MainActor，
    /// 主线程被堵几分钟，切后台/锁屏时挂起不及时就看门狗
    /// 杀进程（看着就是闪退，不是卡住）。备份侧 v216 已把
    /// 同样问题挪到后台队列（见 backupApps 注释），恢复侧
    /// 从没挪过。copyItem 本身是内核拷，不整文件进内存，
    /// 所以不用改流式；要改的是线程 + 后台持有（见
    /// startPendingRestore）。FileManager.default 在 detached
    /// 内取，不从外层捕获，避免 Sendable 问题。
    static func replaceContainerOffMain(from src: URL, to dest: URL) async throws {
        // 先拷到临时目录再原子替换：原来先删 dest 再拷，拷失败
        // （磁盘满、iCloud 占位未下完）直接 throw，原数据已丢；
        // restoreOneApp 是 throws，抛错后整个函数提前退出，已
        // 替换的前几个回不去、后几个没恢复、结尾清理和关窗口
        // 都没跑。现：拷失败时 dest 原样不动；替换用
        // replaceItemAt（失败时原位文件保留），成功后清 tmp。
        // tmp 与 dest 同目录（同卷，rename 才成立）。
        try await Task.detached {
            let fm = FileManager.default
            let tmp = dest.deletingLastPathComponent()
                .appendingPathComponent(".restore-tmp-\(UUID().uuidString)")
            do {
                try fm.copyItem(at: src, to: tmp)
            } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
            do {
                if fm.fileExists(atPath: dest.path) {
                    _ = try fm.replaceItemAt(dest, withItemAt: tmp)
                } else {
                    try fm.moveItem(at: tmp, to: dest)
                }
            } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
        }.value
    }

    static func copyGroupOffMain(from src: URL, to dest: URL) async -> Bool {
        // 3.8.286（P0-3）：组容器恢复改原子替换——原来先删 dest
        // 再拷，拷失败（磁盘满、iCloud 占位未下完）旧数据已丢，
        // 且失败静默不记。照上面 replaceContainerOffMain 同款：
        // 先拷临时目录（与 dest 同目录、同卷），再 replaceItemAt
        // 换上；哪步失败都清 tmp、dest 原样不动，返回 false 记
        // 进报告。dest 不存在时直接 moveItem。
        await Task.detached {
            let fm = FileManager.default
            let tmp = dest.deletingLastPathComponent()
                .appendingPathComponent(".restore-tmp-\(UUID().uuidString)")
            do {
                try fm.copyItem(at: src, to: tmp)
            } catch {
                try? fm.removeItem(at: tmp)
                return false
            }
            do {
                if fm.fileExists(atPath: dest.path) {
                    _ = try fm.replaceItemAt(dest, withItemAt: tmp)
                } else {
                    try fm.moveItem(at: tmp, to: dest)
                }
            } catch {
                try? fm.removeItem(at: tmp)
                return false
            }
            return true
        }.value
    }

    /// 3.8.582（BKP-3）：恢复前 SQLite quick_check（WCMigrate
    /// DatabaseInspector 同款思路）——只验 .db/.sqlite/.sqlite3
    /// 后缀的文件；非 SQLite 库（无 magic）与打不开的不判，
    /// 只把 quick_check 真失败的记下来。返回要跳过的相对路径集合。
    private static func czfQuickCheckDatabases(in src: URL, fm: FileManager) -> Set<String> {
        var bad = Set<String>()
        for e in Self.loginStateEntries(in: src, fm: fm) {
            let lower = e.rel.lowercased()
            guard lower.hasSuffix(".db") || lower.hasSuffix(".sqlite") || lower.hasSuffix(".sqlite3") else { continue }
            if !Self.czfSQLiteQuickCheckOK(e.src, fm: fm) {
                bad.insert(e.rel)
            }
        }
        return bad
    }

    /// 单库 quick_check：magic 不对（不是 SQLite 库）或打不开
    /// 时返 true（不判）；quick_check 非 "ok" 才返 false。
    /// 拷到一次性 tmp 目录上验（-wal/-shm 一起拷），读写方式打
    /// 开——只读打开带 -wal 的库可能因 -shm 建不出来而失败，
    /// tmp 拷是抛弃的，读写开才验得准；验完整个目录删掉。
    /// 注意：import SQLite3 在仓内无先例（只有 Dead10ccFix.m
    /// 里 dlsym 用 sqlite3），是公开系统库的标准用法，CI 为 verdict。
    private static func czfSQLiteQuickCheckOK(_ dbURL: URL, fm: FileManager) -> Bool {
        do {
            let handle = try FileHandle(forReadingFrom: dbURL)
            defer { try? handle.close() }
            guard let magic = try handle.read(upToCount: 16), magic.count == 16, magic == Data("SQLite format 3\0".utf8) else { return true }
        } catch {
            return true
        }
        let tmp = fm.temporaryDirectory.appendingPathComponent("czf-quickcheck-\(UUID().uuidString)")
        guard (try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)) != nil else { return true }
        defer { try? fm.removeItem(at: tmp) }
        let tmpDB = tmp.appendingPathComponent("check.db")
        guard (try? fm.copyItem(at: dbURL, to: tmpDB)) != nil else { return true }
        for suffix in ["-wal", "-shm"] {
            let side = URL(fileURLWithPath: dbURL.path + suffix)
            if fm.fileExists(atPath: side.path) {
                try? fm.copyItem(at: side, to: URL(fileURLWithPath: tmpDB.path + suffix))
            }
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(tmpDB.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let openedDB = db else { return true }
        defer { _ = sqlite3_close(openedDB) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(openedDB, "PRAGMA quick_check(1)", -1, &stmt, nil) == SQLITE_OK,
              let checkStmt = stmt else { return false }
        defer { _ = sqlite3_finalize(checkStmt) }
        guard sqlite3_step(checkStmt) == SQLITE_ROW,
              let textPtr = sqlite3_column_text(checkStmt, 0) else { return false }
        let result = textPtr.withMemoryRebound(to: CChar.self, capacity: 1) { ptr in String(cString: ptr) }
        return result == "ok"
    }

    static func mergeLoginStateOffMain(from src: URL, to dest: URL, mirrorGroupToHost: URL? = nil) async -> (merged: Int, failed: Int, failedPaths: [String]) {
        await Task.detached {
            // 3.8.582（BKP-3）：恢复前验库——撕裂的 SQLite 会话库
            // 在合并前拦下（见 czfQuickCheckDatabases），不盖掉
            // live 的好库；坏库记失败进报告。
            let skip = Self.czfQuickCheckDatabases(in: src, fm: FileManager.default)
            return Self.mergeLoginStateFiles(from: src, to: dest, fm: FileManager.default, mirrorGroupToHost: mirrorGroupToHost, skipPaths: skip)
        }.value
    }

    /// 恢复路径上的 iCloud 源字节读（v223，慢网看门狗口子）：
    /// 恢复链跑在主线程（Task{} 从 UI 发起继承 MainActor，见
    /// 三件套注释），而 Data(contentsOf:) 在占位文件上会触发
    /// 下载并同步堵到下完为止——慢网下主线程被堵久了，系统
    /// 看门狗杀进程，看着就是卡住然后闪退。门只验元数据
    /// （fileExists + 列目录，不读字节），wait 只覆盖容器/
    /// 组文件夹，不覆盖 manifest、Keychain、设置 JSON；这三
    /// 处原来全在主线程现读。修法沿三件套/钥匙串导入同款：
    /// 纯 Data + 解析放 Task.detached（只传 URL、只回纯值，
    /// 不碰模型/@State），调用方线程只用结果。Swift 5 mode，
    /// [[String: Any]] 捕获可编译（importKeychainItems 同款
    /// 前例）；CI 为最终 verdict。
    static func manifestDict(appFolder: URL) async -> [String: String]? {
        await Task.detached {
            guard let data = try? Data(contentsOf: appFolder.appendingPathComponent("manifest.json")),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return nil }
            return json
        }.value
    }

    static func readKeychainPlist(file: URL) async -> (data: Data, items: [[String: Any]])? {
        await Task.detached {
            guard let data = try? Data(contentsOf: file),
                  let items = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else { return nil }
            // 3.8.582（BKP-3）：快照哈希校验——备份时写了 sidecar
            // 才验（没 sidecar 的老备份不验）；哈希不符 = 拷撕裂/
            // 同步截断，返 nil 当读不出（调用方重试 5 秒后跳过，
            // 不拿撕裂快照写回活令牌）。
            let hashURL = file.deletingPathExtension().appendingPathExtension("sha256")
            if let expected = try? String(contentsOf: hashURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               !expected.isEmpty,
               expected != Self.czfSHA256Hex(data) {
                return nil
            }
            return (data, items)
        }.value
    }

    /// 3.8.553（L220）：恢复建容器组号分配——manifest 有组号且空闲时
    /// 照它建（文件与钥匙串指向一起回来）；没组号（老备份）或组号
    /// 已被别的在用容器占了时，现取全仓已用组号再挑空闲的，不许
    /// 盲随机（L213-1 同根因：盲抽会撞上别的 App 在用的组，两
    /// App 共用一组、钥匙串条目按 service/account 互见）。同一次
    /// restoreOneApp 里先后建的几个容器，前面刚登记的已在
    /// app.uiContainers 里，现取即已排除，不会内撞；128 个全占满
    /// 时才回落盲随机（与 czfFreeKeychainGroup 同款）。
    private static func czfRestoreKeychainGroup(manifestId: Int?) async -> Int {
        let used = await MainActor.run {
            var used = Set<Int>()
            for app in DataManager.shared.model.apps + DataManager.shared.model.hiddenApps + DataManager.shared.model.arm32EmuApps {
                for c in app.uiContainers where c.keychainGroupId >= 0 {
                    used.insert(c.keychainGroupId)
                }
            }
            return used
        }
        if let m = manifestId, m >= 0, !used.contains(m) {
            return m
        }
        if let free = (0..<SharedModel.keychainAccessGroupCount).filter({ !used.contains($0) }).randomElement() {
            return free
        }
        return Int.random(in: 0..<SharedModel.keychainAccessGroupCount)
    }

    // 3.8.571（L336-1）：恢复一次只跑一个——自动恢复（安装完成
    // 后裸 Task，K2:3148）与手动/批量恢复（D 的 backupRestoreProgress
    // 单槽、K2 的 batchBusy）互不可见，同一 App 的两路 restoreOneApp
    // 能同时跑：同备份是重复拷 GB + 双份弹窗，不同备份是每容器
    // 末写者胜的混搭；不同 App 并发时 czfRestoreKeychainGroup 的
    // 现取已用组再挑空闲也不是原子的，两容器可分到同一钥匙串组
    // （L220 同款伤害）。串行化与 withSerializedTweakSign 同款
    // （串行队列 + 信号量 + Task）：restoreOneApp 从不递归调自己，
    // 不用重入检测；队里一次只跑一个，调用方不用改。
    private static let czfRestoreSerialQueue = DispatchQueue(label: "czf.restore.serial")
    private static func withSerializedRestore<T>(_ work: @escaping () async throws -> T) async throws -> T {
        return try await withCheckedThrowingContinuation { cont in
            czfRestoreSerialQueue.async {
                let sema = DispatchSemaphore(value: 0)
                Task {
                    do {
                        let result = try await work()
                        cont.resume(returning: result)
                    } catch {
                        cont.resume(throwing: error)
                    }
                    sema.signal()
                }
                sema.wait()
            }
        }
    }

    /// v216：downloadProgress 原样透传给三处 iCloud 等待
    /// （容器、组容器、登录态合并），调用方在主线程写文案。
    static func restoreOneApp(appFolder: URL, app: LCAppModel, loginOnly: Bool = false, downloadProgress: ((Int, Int) -> Void)? = nil) async throws -> RestoreOutcome {
        let outcome = try await Self.withSerializedRestore {
            try await Self.restoreOneAppImpl(appFolder: appFolder, app: app, loginOnly: loginOnly, downloadProgress: downloadProgress)
        }
        // 3.8.651（B1）：恢复原地覆盖同一容器、大小缓存 key 不变、
        // 旧数永不失效——安装路 3.8.649 在模型追加前调 removeSize，
        // 全仓只有那一处调用；恢复路不增删实例、$apps sink 也不
        // 触发，czfEnsureSizes 只补缺失的、有旧值就跳过。成功才
        // 失效（抛错时恢复未完成、大小没变）；bySize 下顺手重算
        // 一脚（只失效不重算，列表仍按沉底排、要等下次进存储页）。
        // 本函数跑在全局执行器上：bundlePath() 读 _info、ensure
        // 也要求主线程调用方，整段回主线程做。
        await MainActor.run {
            if let path = app.appInfo.bundlePath() {
                CZFAppSizeCache.shared.removeSize(forBundlePath: path)
            }
            if LCAppSortManager.shared.appSortType == .bySize {
                CZFAppSizeCache.shared.czfEnsureSizes(for: [app])
            }
        }
        return outcome
    }

    private static func restoreOneAppImpl(appFolder: URL, app: LCAppModel, loginOnly: Bool = false, downloadProgress: ((Int, Int) -> Void)? = nil) async throws -> RestoreOutcome {
        let fm = FileManager.default
        // 登录态备份的容器里只有半套会话文件，恢复走合并（见
        // 循环内分支）；完整备份整套替换；只恢复登录态时完整
        // 备份的容器不进循环，会话文件在下面单独合并
        // manifest 只读一次（detached，见 helpers 注释）：
        // 原来 backupScope 与下面各读一次，全在主线程；
        // scope/默认容器/组号/模块夹全从这次结果取。
        let manifestJSON = await Self.manifestDict(appFolder: appFolder)
        let isLoginBackup = manifestJSON?["scope"] == "login"
        // 备份里的容器文件夹（跳过 manifest、.app 本体，
        // 以及组容器和钥匙串两个附属目录——它们在下面单独恢复）
        var containerFolders: [URL] = []
        if !loginOnly || isLoginBackup {
            // 3.8.527（L54）：只认目录——备份文件夹里一旦出现杂
            // 散文件（.DS_Store、同步残留），原来按名排除后仍
            // 会把它当容器进 replaceContainerOffMain，copyItem
            // 文件→容器路径失败抛错、整个 restoreOneApp 抛掉，
            // 该 App 一点数据都恢复不了。备份写入方从不写杂散
            // 文件，正常备份行为不变。
            containerFolders = try fm.contentsOfDirectory(at: appFolder, includingPropertiesForKeys: [.isDirectoryKey])
                .filter { $0.lastPathComponent != "manifest.json" && !$0.lastPathComponent.hasSuffix(".app") && $0.lastPathComponent != "AppGroup" && $0.lastPathComponent != "Keychain" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        // manifest 记着备份时的默认容器名，多个容器时靠它定默认；
        // 组号记着备份时的钥匙串组，恢复补容器时照它建
        var manifestDataUUID = ""
        var manifestKeychainGroupId: Int? = nil
        var manifestTweakFolder = ""
        // 3.8.582（BKP-1）：manifest 里过期快照的标记（备份时写的），
        // 结尾写进 outcome.keychainSnapshotStale，报告里明报。
        var manifestSnapshotStale = false
        if let json = manifestJSON {
            manifestDataUUID = json["dataUUID"] ?? ""
            if let g = json["keychainGroupId"], let gv = Int(g) {
                manifestKeychainGroupId = gv
            }
            manifestTweakFolder = json["tweakFolder"] ?? ""
            manifestSnapshotStale = json["keychainSnapshotStale"] == "1"
        }
        var restoredContainers = 0
        // 3.8.294（P0-4）：本次恢复里任一段 iCloud 下载超时
        // 未下完即 true，结尾写进 outcome.downloadIncomplete。
        var downloadIncomplete = false
        // 登录态合并计数（三种合并之和，见各合并点）与完整
        // 备份登录态恢复的顶层文件夹数（容器数修正用，见
        // outcome 赋值处）：只记数，不改合并语义。
        var mergedLoginFiles = 0
        // B-6：登录态合并失败数与路径（三种合并之和，与
        // mergedLoginFiles 同款累计；路径前 50 条）。
        var mergedLoginFailed = 0
        var mergedLoginFailedPaths: [String] = []
        var loginMergeFolderCount = 0
        var newDefaultContainer: LCContainer?
        // 本次恢复动过的容器文件夹名（原地覆盖/登录合并/新恢复
        // 全算）：结尾关窗口用，不只关 dataUUID——非默认容器
        // 的窗口若在跑，恢复后它继续用内存旧数据跑。
        var restoredFolderNames = Set<String>()
        // 3.8.294（P0-5）：恢复前先关窗——恢复进行中 App 还在
        // 跑时，它会继续写数据容器，写完就被本函数的覆盖/合并
        // 盖掉（或关窗时丢掉）。结尾已有恢复后关窗，但那是事后
        // 补救，恢复进行中的几分钟写入已丢。开始拷数据前就把本
        // 次要恢复的容器对应的窗口关掉。文件夹名就是窗口 uuid
        // （结尾关窗直接拿 restoredFolderNames 当 uuid 关）；
        // AppGroup/钥匙串没有窗口 uuid（组容器是共享的，钥匙串
        // 排队进全部容器），但它们随容器恢复一起写回，关容器窗
        // 口即关掉会写它们的进程。只关本次备份里的容器，不动别
        // 的 App、也不动本 App 不在备份里的容器；没在跑就是空操
        // 作（closeAppWindow 内部按 uuid 查不到即返回）。候选集
        // 是备份里的文件夹名（不是结尾的 restoredFolderNames）：
        // 精确动过的集合要等各循环跑完才知道，开始前只能按候选
        // 集关，个别被跳过（登录空壳）的窗口多关一次无害、重开
        // 即可。过滤条件与下面 containerFolders 同款（只按名，
        // 不加 isDirectory——杂散名匹配不到窗口）；loginOnly
        // 全量合并时 containerFolders 为空，这里仍按备份文件夹名
        // 关，覆盖合并路径。MultitaskDockManager 是 iOS 16+ 类，
        // 必须用 #available 包住（2026-10-25 构建 #186 红字教训）。
        if #available(iOS 16.0, *) {
            let backupContainerNames: [String] = ((try? fm.contentsOfDirectory(at: appFolder, includingPropertiesForKeys: nil)) ?? []).map { $0.lastPathComponent }.filter { $0 != "manifest.json" && !$0.hasSuffix(".app") && $0 != "AppGroup" && $0 != "Keychain" }
            for name in backupContainerNames {
                MultitaskDockManager.shared.closeAppWindow(uuid: name)
            }
        }
        for containerFolder in containerFolders {
            let folderName = containerFolder.lastPathComponent
            // iCloud 源先等数据下完再拷/合并，否则拷到占位空壳
            let containerDownloaded = await Self.waitForUbiquitousDownload(containerFolder, fm: fm, onProgress: downloadProgress)
            if !containerDownloaded { downloadIncomplete = true }
            // 3.8.544（L74）：逐点取当前值——本函数跑全局执行器，uiContainers 是 @Published；前面轮次刚注册的容器（L37 块写回主线程）本轮必须可见，一次快照到底会漏。
            let live = await MainActor.run { app.uiContainers.first(where: { $0.containerURL.lastPathComponent == folderName }) }
            if let live {
                // 3.8.900（L596-C #2）：死书签守卫（备份侧 L570-5 同款）——外置书签已死时 containerURL 已回落本地 dataPath/<夹名> 空壳（LCContainer:193-201，init 顺手建出来），原地覆盖/登录合并都会把备份写进空壳还计成功；文件夹移回原位、书签恢复后，恢复的数据不在真夹里，看着像恢复后又“丢了”。死书签的容器记合并失败进报告，不写空壳、不计数；本机容器（无书签）不受影响。
                if live.storageBookMark != nil && !live.bookmarkResolved {
                    mergedLoginFailed += 1
                    if mergedLoginFailedPaths.count < 50 { mergedLoginFailedPaths.append(folderName) }
                    continue
                }
                if isLoginBackup {
                    // 登录态备份只有半套会话文件：合并进现有
                    // 容器（同名文件覆盖、其他数据不动），整
                    // 容器替换会把没备的那半套数据删掉。
                    // 合并拷盘挪后台（见三件套注释）：逐文件
                    // copyItem 累计也是主线程长堵。
                    let mergeDest = live.containerURL
                    // 3.8.900（L568-15）：登录态恢复合进外置容器写不进去——
                    // mergeLoginStateOffMain 全程没调 startAccessing，
                    // 外置夹在沙盒外，逐文件 copyItem 全失败、失败数
                    // 累进报告，登录态备份明明有内容、恢复后登录还是
                    // 回不来。L39 同款包一层；须与 L568-12 合用。
                    let czfDidAccess = live.bookmarkResolved && mergeDest.startAccessingSecurityScopedResource()
                    defer { if czfDidAccess { mergeDest.stopAccessingSecurityScopedResource() } }
                    let mergeMirror: URL? = live.isolateAppGroup ? nil : LCPath.lcGroupAppGroupPath
                    let mergeResult = await Self.mergeLoginStateOffMain(from: containerFolder, to: mergeDest, mirrorGroupToHost: mergeMirror)
                    mergedLoginFiles += mergeResult.merged
                    // B-6：合并失败累上来，进 outcome 与报告。
                    mergedLoginFailed += mergeResult.failed
                    if mergedLoginFailedPaths.count < 50 { mergedLoginFailedPaths.append(contentsOf: mergeResult.failedPaths.prefix(50 - mergedLoginFailedPaths.count)) }
                    if mergeResult.merged > 0 {
                        restoredContainers += 1
                        restoredFolderNames.insert(folderName)
                    }
                    continue
                }
                // 同名容器还在（没删过 App）：原地覆盖。
                // 拷盘挪后台（见三件套注释）；替换是原子的
                // （见 replaceContainerOffMain），失败原数据保留、
                // 照常 throw。
                // 3.8.900（L568-15）：完整恢复原地覆盖同款——外置
                // 容器没访问权时 tmp 目录都建不起来，replace
                // 直接抛错，整个 App 的恢复就此中断、报告失败；
                // 本地容器 bookmarkResolved 为 false，不碰。
                let czfDidAccess = live.bookmarkResolved && live.containerURL.startAccessingSecurityScopedResource()
                defer { if czfDidAccess { live.containerURL.stopAccessingSecurityScopedResource() } }
                try await Self.replaceContainerOffMain(from: containerFolder, to: live.containerURL)
                // 3.8.568（L319-1）：原地覆盖把磁盘 plist 整份换成备份里的，
                // 但 live.keychainGroupId 读的是缓存的 infoDict（只在
                // nil 时读盘、无失效）——备份组号与现组号不同时
                // （备份后隔离 pass 在组碰撞时重分过），内存仍是旧组、
                // 磁盘已是备份组；后头钥匙串直写（importKeychainItems）
                // 与同恢复内后建容器的组号校验（czfRestoreKeychainGroup
                // 的 used 集）都读缓存，令牌写进错组、下次冷启动读盘
                // 又回到备份组。只在两组不同时动，相等时原样不动。
                // 顺序讲究：先验组再对齐——czfRestoreKeychainGroup
                // 的 used 集含 live 自身，reload 后 live 读备份组、
                // used 里必有它，验组永远判撞、白白重分。先验：used
                // 里有备份组才是真撞（别家容器占着）；不撞只 reload
                // 对齐内存；撞了就地重分（makeLCContainerInfoPlist，
                // 内存+磁盘一起改，L315-2 同款）。
                // 以哪边为准：撞了重分时写盘用 live 值
                // （makeLCContainerInfoPlist 按 live 属性重建）——
                // live 的隔离/伪装值是隔离 pass 按当前拓扑定的，
                // 备份里的旧值盖回来会把已隔离的容器打回未隔离，
                // 且 pass 已记它处理过、不会再跑，等于永久失隔离；
                // 不撞时磁盘保留备份 plist 原样（只 reload 对齐内存），
                // 不碰 live 的 name（现名是用户改过的）。
                // （reloadInfoPlist 只换 infoDict，不动 isolateAppGroup/
                // spoof* 等 live 属性；applyPlistInfo 是 private，
                // D 侧调不到——故不撞时不写盘、不重建，只刷缓存。）
                let backupGroup = (NSDictionary(contentsOf: containerFolder.appendingPathComponent("LCContainerInfo.plist")) as? [String: Any])?["keychainGroupId"] as? Int
                if let backupGroup, backupGroup != live.keychainGroupId {
                    let freshGroup = await Self.czfRestoreKeychainGroup(manifestId: backupGroup)
                    if freshGroup == backupGroup {
                        live.reloadInfoPlist()
                    } else {
                        let backupBundleID = await MainActor.run { app.appInfo.bundleIdentifier() }
                        if let backupBundleID {
                            live.makeLCContainerInfoPlist(appIdentifier: backupBundleID, keychainGroupId: freshGroup)
                        }
                    }
                }
                restoredContainers += 1
                restoredFolderNames.insert(folderName)
                continue
            }
            // 删后重装：新容器的文件夹名是新随机 UUID，和备份里的
            // 旧名对不上——按原文件夹名把整个容器放回原位并登记：
            // 容器里的 LCContainerInfo.plist 记着钥匙串组号，文件
            // 和钥匙串指向一起回来，登录态才能跟着恢复
            if isLoginBackup {
                // 登录态备份的空壳（只剩身份文件、没有会话文件）
                // 不登记成容器：否则安装后误报「已恢复备份记录」，
                // 登录其实没回来；钥匙串部分走下面兜底建容器那套。
                // 整树枚举也挪后台：大容器几万文件时 resourceValues
                // 逐个取在主线程同样是秒级长堵。
                let realFiles = await Task.detached { Self.loginStateEntries(in: containerFolder, fm: FileManager.default) }.value.map { $0.rel }.filter { $0 != "LCContainerInfo.plist" }
                if realFiles.isEmpty {
                    continue
                }
            }
            // 3.8.544（L74）：isShared 是设置页可改的 plain 属性（LCAppSettingsView:1200/1277），主线程写、这里离主线程读是竞态；逐点现取。
            let restoreIsShared = await MainActor.run { app.appInfo.isShared }
            let root = restoreIsShared ? LCPath.lcGroupDataPath : LCPath.dataPath
            let destURL = root.appendingPathComponent(folderName)
            // 拷盘挪后台（见三件套注释）；替换是原子的，失败原
            // 数据保留（见 replaceContainerOffMain）。
            try await Self.replaceContainerOffMain(from: containerFolder, to: destURL)
            let restoredName = (NSDictionary(contentsOf: destURL.appendingPathComponent("LCContainerInfo.plist")) as? [String: Any])?["name"] as? String ?? folderName
            let restoredShared = await MainActor.run { app.appInfo.isShared }
            let restored = LCContainer(infoDict: ["folderName": folderName, "name": restoredName], isShared: restoredShared)
            // 3.8.513（L37）：restoreOneApp 是非隔离 static async，
            // 全程跑全局执行器；uiContainers/uiSelectedContainer/
            // uiDefaultDataFolder 是 @Published，离主线程写报
            // Publishing changes from background threads、界面
            // 不刷新（L31/L32 同款）。读改写包进 MainActor.run。
            await MainActor.run {
                var containers = app.uiContainers
                containers.append(restored)
                app.uiContainers = containers
                app.appInfo.containers = containers
            }
            // 3.8.567（L315-2）：整容器拷回的 plist 带备份时的旧组号原样回来——
            // 删 App 后旧组号已空闲，新装的 App 可能已随机抽中同一组（G5），
            // 两容器同组、“各容器各组”的隔离语义被打破。三个兜底建容器处
            // （:5741/:5785/:5851）都走 czfRestoreKeychainGroup（manifest 组
            // 空闲才用、否则现挑空闲组），唯独整拷这路没验。拷回后按 plist
            // 自身组号验一次：撞了就地重分，不撞原样保留。钥匙串导入在后
            // （:5891 起）且按容器实时组号写（importKeychainItems），登录态
            // 不受影响；makeLCContainerInfoPlist 按 live 属性重建并原子写盘，
            // 隔离旗与伪装值都在 live 属性里，不丢。
            let restoredGroup = (NSDictionary(contentsOf: destURL.appendingPathComponent("LCContainerInfo.plist")) as? [String: Any])?["keychainGroupId"] as? Int
            if let restoredGroup {
                let freshGroup = await Self.czfRestoreKeychainGroup(manifestId: restoredGroup)
                if freshGroup != restoredGroup {
                    let restoreBundleID = await MainActor.run { app.appInfo.bundleIdentifier() }
                    if let restoreBundleID {
                        restored.makeLCContainerInfoPlist(appIdentifier: restoreBundleID, keychainGroupId: freshGroup)
                    }
                }
            }
            restoredContainers += 1
            restoredFolderNames.insert(folderName)
            if newDefaultContainer == nil || folderName == manifestDataUUID {
                newDefaultContainer = restored
            }
        }
        if let newDefaultContainer {
            // 恢复出来的容器设为默认选中，App 下次打开就用它。
            // 但必须以 manifest 默认容器为准：manifest 默认容器
            // 若已在机上（走原地覆盖分支、没进 newDefaultContainer），
            // 首个新容器不得占位，否则下次打开进的是备份里的非
            // 默认容器、毫无提示；只有 manifest 默认容器不在机上
            // 时，才用首个新容器作默认（原有回落）。
            // 3.8.513（L37）：同上，@Published 写包进 MainActor.run。
            await MainActor.run {
                let finalDefault = app.uiContainers.first { $0.folderName == manifestDataUUID } ?? newDefaultContainer
                app.uiSelectedContainer = finalDefault
                app.uiDefaultDataFolder = finalDefault.folderName
                app.appInfo.dataUUID = finalDefault.folderName
            }
        }
        // 恢复模块选择：manifest 记着备份时的模块夹，写回；
        // 老备份没有这字段就不动（保持新装默认）
        // 3.8.543（L73）：tweakFolder 的 setter 写 _info
        // NSMutableDictionary + [self save]（LCAppInfo.m:218），
        // 本函数走 startPendingRestore 的裸 Task、不在主 actor
        // 上（见 restoreFromBackup 注释），离主线程写与主线程
        // 读（LCAppModel:582/1274/1301/1313）竞态——L72-2
        // lastLaunched 同款，包进 MainActor.run。
        if !manifestTweakFolder.isEmpty {
            await MainActor.run {
                app.appInfo.tweakFolder = manifestTweakFolder
            }
        }
        var restoredExtras = false
        // 3.8.286：组容器恢复失败的组名（P0-3 原子替换后失败
        // 仍要进报告；outcome 在下面才建，先记局部变量）
        var failedGroupNames: [String] = []
        // 组容器数据写回：和容器、钥匙串是同一时刻的快照，
        // 三处一起回滚，App 读到的才是一套对齐的数据
        let appGroupBackup = appFolder.appendingPathComponent("AppGroup")
        // 只恢复登录态时组容器也要进：登录态档走下面 isLoginBackup
        // 分支；完整备份的登录态恢复原来被 !loginOnly 拦在外面，
        // 组会话文件既不在容器合并循环里（顶层循环跳过 AppGroup），
        // 隔离组容器的 App 又没有 LCAppGroup 镜像可走，就悄悄丢了。
        if let groupFolders = try? fm.contentsOfDirectory(at: appGroupBackup, includingPropertiesForKeys: nil) {
            for groupFolder in groupFolders {
                let dest = LCPath.lcGroupAppGroupPath.appendingPathComponent(groupFolder.lastPathComponent)
                // iCloud 源先等数据下完再拷/合并，否则拷到占位空壳
                let groupDownloaded = await Self.waitForUbiquitousDownload(groupFolder, fm: fm, onProgress: downloadProgress)
                if !groupDownloaded { downloadIncomplete = true }
                if loginOnly && !isLoginBackup {
                    // 只恢复登录态 + 完整备份：合并会话文件（只写
                    // 会话文件，整组数据不动；dest 不存在时合并
                    // 自己建目录，不走整替——整替会把整套组数据
                    // 盖回来，违背“只恢复登录态”）。
                    let mergeResult = await Self.mergeLoginStateOffMain(from: groupFolder, to: dest)
                    mergedLoginFiles += mergeResult.merged
                    mergedLoginFailed += mergeResult.failed
                    if mergedLoginFailedPaths.count < 50 { mergedLoginFailedPaths.append(contentsOf: mergeResult.failedPaths.prefix(50 - mergedLoginFailedPaths.count)) }
                    if mergeResult.merged > 0 {
                        restoredExtras = true
                    }
                    continue
                }
                if isLoginBackup && fm.fileExists(atPath: dest.path) {
                    // 登录态档的组容器同样是半套：合并，不整替。
                    // 合并拷盘挪后台（见三件套注释）。
                    let mergeResult = await Self.mergeLoginStateOffMain(from: groupFolder, to: dest)
                    mergedLoginFiles += mergeResult.merged
                    // B-6：合并失败累上来，进 outcome 与报告。
                    mergedLoginFailed += mergeResult.failed
                    if mergedLoginFailedPaths.count < 50 { mergedLoginFailedPaths.append(contentsOf: mergeResult.failedPaths.prefix(50 - mergedLoginFailedPaths.count)) }
                    if mergeResult.merged > 0 {
                        restoredExtras = true
                    }
                    continue
                }
                // 组容器整替拷盘挪后台（见三件套注释）：原子替换
                // （先拷临时目录再 replaceItemAt，失败旧数据不动），
                // 失败的组名进报告（不再静默丢掉）。
                if await Self.copyGroupOffMain(from: groupFolder, to: dest) {
                    restoredExtras = true
                } else {
                    failedGroupNames.append(groupFolder.lastPathComponent)
                }
            }
        }
        // 完整备份 + 只恢复登录态：整套容器不动，只把备份容器
        // 里的会话文件合并进现有容器（钥匙串在下面照常写回）。
        // 刚装完没打开过的 App 一个容器都没有：原来合并循环
        // 的 target 守卫会全部跳过，会话文件明明在备份里却
        // 一个都合并不进来，直接报 0（原来指望钥匙串段“补一
        // 个默认容器”，但快照 absent 时那段根本不建——
        // 14:45 Mithka 登录态恢复 0 个就是这条路）。照钥匙
        // 串段同款先补一个默认容器，合并才有落点；文件夹一
        // 个都没有时不补。补的容器就是 App 的合法默认容器
        // （首启也会建一个），钥匙串段随后复用它，不重复建。
        if loginOnly && !isLoginBackup {
            let topFolders = (try? fm.contentsOfDirectory(at: appFolder, includingPropertiesForKeys: nil)) ?? []
            loginMergeFolderCount = topFolders.filter { let n = $0.lastPathComponent; return n != "manifest.json" && !n.hasSuffix(".app") && n != "AppGroup" && n != "Keychain" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.count
            // 3.8.544（L74）：逐点取当前值（同 :5188 注释）。
            let (loginContainersEmpty, loginIsShared) = await MainActor.run { (app.uiContainers.isEmpty, app.appInfo.isShared) }
            if loginContainersEmpty, loginMergeFolderCount > 0 {
                let newName = manifestDataUUID.isEmpty ? NSUUID().uuidString : manifestDataUUID
                let newContainer = LCContainer(folderName: newName, name: newName, isShared: loginIsShared)
                // 3.8.513（L37）：同上，@Published 写包进 MainActor.run。
                await MainActor.run {
                    var containers = app.uiContainers
                    containers.append(newContainer)
                    app.uiContainers = containers
                    app.appInfo.containers = containers
                    app.uiSelectedContainer = newContainer
                    app.uiDefaultDataFolder = newName
                    app.appInfo.dataUUID = newName
                }
                // 3.8.544（L74）：bundleIdentifier() 读 _info，离主线程读竞态；现取。
                let loginBundleID = await MainActor.run { app.appInfo.bundleIdentifier() }
                if let bundleID = loginBundleID {
                    newContainer.makeLCContainerInfoPlist(appIdentifier: bundleID, keychainGroupId: await Self.czfRestoreKeychainGroup(manifestId: manifestKeychainGroupId))
                }
            }
            for folder in topFolders {
                let n = folder.lastPathComponent
                if n == "manifest.json" || n.hasSuffix(".app") || n == "AppGroup" || n == "Keychain" { continue }
                // iCloud 源先等数据下完再合并，否则拷到占位空壳
                let mergeDownloaded = await Self.waitForUbiquitousDownload(folder, fm: fm, onProgress: downloadProgress)
                if !mergeDownloaded { downloadIncomplete = true }
                // 找目标容器：按名对上的才合并；对不上的按备份文件夹新建
                // 一个容器（完整恢复分支同款注册），再把会话文件合进它。
                // 原来回落到选中容器/首个容器，多容器重装后各容器会话全
                // 并进同一个容器，跨容器数据混杂。是 manifest 默认容器时
                // 同时设为选中（完整恢复同款），否则只是多一个可切换容器。
                let target: LCContainer
                // 3.8.544（L74）：逐点取当前值——前面轮次刚注册的容器必须可见（同 :5188）。
                let (matched, mergeIsShared) = await MainActor.run { (app.uiContainers.first(where: { $0.containerURL.lastPathComponent == n }), app.appInfo.isShared) }
                if let matched {
                    target = matched
                } else {
                    let newContainer = LCContainer(folderName: n, name: n, isShared: mergeIsShared)
                    // 3.8.513（L37）：同上，@Published 写包进 MainActor.run。
                    await MainActor.run {
                        var containers = app.uiContainers
                        containers.append(newContainer)
                        app.uiContainers = containers
                        app.appInfo.containers = containers
                        if n == manifestDataUUID {
                            app.uiSelectedContainer = newContainer
                            app.uiDefaultDataFolder = n
                            app.appInfo.dataUUID = n
                        }
                    }
                    // 新容器也要写 LCContainerInfo.plist：上面两处
                    // 补容器（空容器兜底、钥匙串兜底）都调了
                    // makeLCContainerInfoPlist，这里漏了——没 plist
                    // 时 keychainGroupId 读 -1，宿主直写与游客桥
                    // 都往 "...shared.-1" 这个没授权的组里写，
                    // 令牌写不进；组号照 manifest 的来，没有就挑空闲组（L220）
                    //（与上面两处同款；写 plist 时建目录，合并随后
                    // 写文件，合并跳过 LCContainerInfo.plist 不覆盖）。
                    // 3.8.544（L74）：bundleIdentifier() 读 _info，离主线程读竞态；现取。
                    let mergeBundleID = await MainActor.run { app.appInfo.bundleIdentifier() }
                    if let bundleID = mergeBundleID {
                        newContainer.makeLCContainerInfoPlist(appIdentifier: bundleID, keychainGroupId: await Self.czfRestoreKeychainGroup(manifestId: manifestKeychainGroupId))
                    }
                    target = newContainer
                }
                // 3.8.900（L599-C #1）：死书签守卫（L596-C #2 同款漏网）——loginOnly 合并循环的 target 是按名对上的现有容器，
                // 死书签时 containerURL 已回落本地空壳，mergeLoginStateOffMain 往壳里写得成功、merged 照计、回执报“已恢复”，
                // 文件夹移回原位后登录还是回不来（会话文件全在壳里）。记合并失败，不写壳、不计数。
                if target.storageBookMark != nil && !target.bookmarkResolved {
                    mergedLoginFailed += 1
                    if mergedLoginFailedPaths.count < 50 { mergedLoginFailedPaths.append(n) }
                    continue
                }
                // 合并拷盘挪后台（见三件套注释）：目标值先在
                // 调用方线程取出，只把纯 URL 传进 detached。
                let mergeDest = target.containerURL
                let mergeMirror: URL? = target.isolateAppGroup ? nil : LCPath.lcGroupAppGroupPath
                // 3.8.900（L580-C1）：只恢复登录态合进外置容器写不进去——
                // L568-15 只包了上面 containerFolders 循环里的那处合并，
                // 这处是 loginOnly 合并循环（完整备份 + 只恢复登录态）：
                // target 是按名对上的现有容器，外置的也在其中，
                // mergeLoginStateOffMain 全程没调 startAccessing，
                // 会话文件逐个 copyItem 全失败、merged 恒 0，登录回不来
                //（失败数进报告，B-6）。L39 同款包一层；本地容器
                // bookmarkResolved 为 false，不碰。
                let czfDidAccess = target.bookmarkResolved && mergeDest.startAccessingSecurityScopedResource()
                defer { if czfDidAccess { mergeDest.stopAccessingSecurityScopedResource() } }
                let mergeResult = await Self.mergeLoginStateOffMain(from: folder, to: mergeDest, mirrorGroupToHost: mergeMirror)
                mergedLoginFiles += mergeResult.merged
                // B-6：合并失败累上来，进 outcome 与报告。
                mergedLoginFailed += mergeResult.failed
                if mergedLoginFailedPaths.count < 50 { mergedLoginFailedPaths.append(contentsOf: mergeResult.failedPaths.prefix(50 - mergedLoginFailedPaths.count)) }
                if mergeResult.merged > 0 {
                    restoredExtras = true
                    restoredFolderNames.insert(target.containerURL.lastPathComponent)
                }
            }
        }
        // 钥匙串写回：备份里哪个容器的快照，就写进这次恢复后
        // 同名容器的组里（组号取目标容器自己的，删后重装时
        // 与备份一致；同名覆盖时按现有容器走，不串号）
        var outcome = RestoreOutcome()
        // 3.8.582（BKP-1）：过期快照标记进 outcome，报告里明报。
        outcome.keychainSnapshotStale = manifestSnapshotStale
        // 完整备份登录态恢复时 containerFolders 本来就是空
        // （结构 0），容器数取合并循环的顶层文件夹数才是实数；
        // 其余两路 loginMergeFolderCount=0，结果不变。
        outcome.containerFolderCount = containerFolders.count + loginMergeFolderCount
        outcome.mergedLoginFiles = mergedLoginFiles
        // B-6：合并失败数与路径进 outcome，供报告单列。
        outcome.mergedLoginFailed = mergedLoginFailed
        outcome.mergedLoginFailedPaths = mergedLoginFailedPaths
        outcome.groupRestoreFailed = failedGroupNames
        outcome.downloadIncomplete = downloadIncomplete
        let keychainBackup = appFolder.appendingPathComponent("Keychain")
        if let files = try? fm.contentsOfDirectory(at: keychainBackup, includingPropertiesForKeys: nil) {
            let plistFiles = files.filter { $0.pathExtension == "plist" }
            outcome.keychainPlistFiles = plistFiles.count
            // 3.8.563（L94）：条数不在这里计——这一遍读没有触发下载/重试，iCloud 占位文件第一遍读不出、下面第二遍下载重试后才读出来，条数会少算，报告“备份含 0 条”/登录态“没有钥匙串快照”就与实际已排队/已直写的条数对不上；条数移到下面真正读出来那处计。
            // 没容器可落先补一个：刚装完还没打开过的 App 一个
            // 容器都没有（列表里标"数据文件夹未创建"），仅钥匙串
            // 备份又没有容器文件夹可借道恢复，钥匙串整份落空
            // （真机实测：装完自动恢复报"没有可恢复的数据"、
            // 手动恢复报 0 个）。照 runApp 首启的建法补一个默认
            // 容器，登录态才有着落
            // 3.8.544（L74）：逐点取当前值（同 :5188 注释）。
            let (keychainContainersEmpty, keychainIsShared) = await MainActor.run { (app.uiContainers.isEmpty, app.appInfo.isShared) }
            if keychainContainersEmpty && !plistFiles.isEmpty {
                // 3.8.513（L37）：同上，@Published 写包进 MainActor.run。
                // 容器名直接用备份时的原名（manifest 的
                // dataUUID）：快照文件名、别名都按原名记账，
                // 同名对上目标容器是第一优先落点，不用再靠
                // 默认容器兜底猜；组号同样照备份时的建
                let newName = manifestDataUUID.isEmpty ? NSUUID().uuidString : manifestDataUUID
                let newContainer = LCContainer(folderName: newName, name: newName, isShared: keychainIsShared)
                await MainActor.run {
                    var containers = app.uiContainers
                    containers.append(newContainer)
                    app.uiContainers = containers
                    app.appInfo.containers = containers
                    app.uiSelectedContainer = newContainer
                    app.uiDefaultDataFolder = newName
                    app.appInfo.dataUUID = newName
                }
                // 3.8.544（L74）：bundleIdentifier() 读 _info，离主线程读竞态；现取。
                let keychainBundleID = await MainActor.run { app.appInfo.bundleIdentifier() }
                if let bundleID = keychainBundleID {
                    newContainer.makeLCContainerInfoPlist(appIdentifier: bundleID, keychainGroupId: await Self.czfRestoreKeychainGroup(manifestId: manifestKeychainGroupId))
                }
            }
            for file in plistFiles {
                let folderName = file.deletingPathExtension().lastPathComponent
                // 落点：同名容器优先；对不上号的落当前默认容器
                // ——仅钥匙串备份的全部身家就是这几份快照，原逻
                // 辑只认同名/备份时默认/仅一份三种情况，容器
                // 名字一换（删后重装、多容器）就整份丢弃，登录
                // 态永远回不来；并入默认容器同键覆盖以备份为准
                // 3.8.544（L74）：逐点取当前值——上面钥匙串兜底刚补的默认容器必须可见；uiSelectedContainer 也是 @Published，同跳取。
                let target = await MainActor.run { app.uiContainers.first(where: { $0.folderName == folderName }) ?? app.uiSelectedContainer ?? app.uiContainers.first }
                guard let target else { continue }
                // 从 iCloud 文件夹恢复时文件可能还是占位没下到
                // 本地：先触发下载、短等重试；读放 detached（见
                // helpers 注释），主线程不堵下载。注意 Data 读
                // 占位是同步堵、不是快速失败，所以重试前的第
                // 一读也必须 detached（原注释“读出来直接失败”
                // 只对真缺失/损坏成立，对占位不成立）。
                var plist = await Self.readKeychainPlist(file: file)
                if plist == nil {
                    try? fm.startDownloadingUbiquitousItem(at: file)
                    for _ in 0..<5 where plist == nil {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        plist = await Self.readKeychainPlist(file: file)
                    }
                }
                guard let plist else {
                    // 3.8.294（P0-4）：重试 5 秒仍读不出——若文件还没
                    // 下完（占位），不是快照损坏：记进下载未完成，报
                    // 告里提示，不要静默跳过。已下完仍读不出是损坏
                    // 或缺失，不归下载未完成。本地文件无 iCloud 状态，
                    // isFileDownloaded 按已下载处理（返回 true）。
                    if !Self.isFileDownloaded(file, underExternal: true) { outcome.downloadIncomplete = true }
                    continue
                }
                let data = plist.data
                let items = plist.items
                // 3.8.563（L94）：条数在这里计（见上面第一遍处的注）——只计真正读出来的那份，下载重试后才读出来的也算上；重试 5 秒仍读不出的不计，报告里的“有快照文件但读出 0 条”诊断才对得上。
                outcome.keychainFound += items.count
                let writeResult = await Self.importKeychainItems(items, container: target)
                outcome.keychainImported += writeResult.imported
                if writeResult.imported == 0 && writeResult.lastStatus != errSecSuccess {
                    outcome.keychainStatus = writeResult.lastStatus
                }
                if writeResult.imported > 0 {
                    restoredExtras = true
                }
                // 3.8.375：删后重装时 App 会先装出一个新容器（随机组），恢复再把旧容器
                // 补回来；宿主直写只写目标容器，若启动进了新容器，令牌就 orphan。
                // 照排队文件同款，写进 App 全部容器各自的组（只写、不计入回执数）。
                // 3.8.544（L74）：逐点取当前值（同 :5188 注释）。
                let fanoutContainers = await MainActor.run { app.uiContainers }
                for container in fanoutContainers where container.folderName != target.folderName {
                    _ = await Self.importKeychainItems(items, container: container)
                }
                // 宿主写回在这台机上同样靠不住（同一套 SecItem，
                // 读恒空的前车之鉴）：快照同时放进容器，游客
                // 下次打开时由进程内的钥匙串桥在 App 读令牌之前
                // 写回——这一份落了地，恢复就算数。写进这个
                // App 的每一个容器（不只目标容器）：启动时实际
                // 用哪个容器由 App 状态决定，只写一个出现过文
                // 件在 A、启动进 B、桥扑空的错位，全写堵死
                var queuedAny = false
                // 3.8.544（L74）：逐点取当前值（同 :5188 注释）。
                let queueContainers = await MainActor.run { app.uiContainers }
                // 3.8.584（L116）：排队文件写进活容器、桥在客启动时
                // 读——非原子写中途用户点了启动，桥会读到半截 plist、
                // 解析失败、这次排队导入悄悄丢了；原子写堵死这一路。
                for container in queueContainers {
                    // 3.8.900（L598-C #1）：死书签容器不排队——containerURL 已回落本地空壳（LCContainer:186-195），
                    // 写进去客端永远读不到（客读外置真夹），却会把 queuedAny 置真、回执谎报“已排队”。
                    if container.storageBookMark != nil && !container.bookmarkResolved { continue }
                    // 3.8.582（BKP-3）：原子写 + fsync（见
                    // czfWriteAtomicallyAndSync；3.8.584 只做了原子写）。
                    // 3.8.900（L568-15）：排队文件写进外置容器同款——
                    // 没访问权时原子写直接失败、queuedAny 不置位，
                    // 钥匙串排队导入悄悄丢了，下次启动桥读不到、
                    // 登录回不来，回执里还不记这一笔。
                    let czfDidAccess = container.bookmarkResolved && container.containerURL.startAccessingSecurityScopedResource()
                    defer { if czfDidAccess { container.containerURL.stopAccessingSecurityScopedResource() } }
                    if Self.czfWriteAtomicallyAndSync(data: data, to: container.containerURL.appendingPathComponent("CZFKeychainImport.plist")) {
                        queuedAny = true
                    }
                }
                if queuedAny {
                    // 不注入插件的 App 桥不加载，排队文件永远没
                    // 人消费：别混进"已排队"骗人，单列无法写回
                    // 3.8.544（L74）：dontInjectTweakLoader 读 _info（LCAppInfo.m:749），离主线程读竞态；现取。
                    let dontInject = await MainActor.run { app.appInfo.dontInjectTweakLoader }
                    if dontInject {
                        outcome.keychainUnwritable += items.count
                    } else {
                        outcome.keychainQueued += items.count
                    }
                    restoredExtras = true
                    // 3.8.305：钥匙串已排队也关窗——排队文件要下次
                    // 全新启动才由桥抢导，只合了文件没动容器名时
                    // 关窗集里没它，正在跑的 App 继续用内存旧状态、
                    // 看着像没恢复。把全部容器名补进关窗集，恢复后
                    // 统一关窗重开；没在跑就是空操作。
                    // 3.8.544（L74）：逐点取当前值（同 :5188 注释）。
                    let closeContainers = await MainActor.run { app.uiContainers }
                    for container in closeContainers {
                        restoredFolderNames.insert(container.folderName)
                    }
                }
            }
        }
        outcome.ok = restoredContainers > 0 || restoredExtras
        // 恢复后清掉文件夹已不存在的容器条目：删 App 时文件夹被抹掉，
        // 条目还留在列表里，容器菜单里就一堆 UUID 幽灵，选了也打不开、
        // 登录也对不上，看着就是信息错乱。只删文件夹确实不存在的；
        // 刚恢复出来的文件夹都在磁盘上，不动。若当前选中正好被清掉，
        // 改选恢复出来的默认容器（或第一个还在的），免得下次打开仍
        // 进空容器。放关窗口之前，让关窗口也按纠正后的 dataUUID 走。
        // 3.8.544（L74）：逐点取当前值——uiContainers 是 @Published；磁盘存在性检查仍在调用方线程做，只把数组读搬回主线程。
        let currentContainers = await MainActor.run { app.uiContainers }
        // 3.8.900（L568-14）：恢复任意一个备份后，外置容器条目
        // 被当成“文件夹不存在”注销——外置夹在沙盒外，没调
        // startAccessing 时 fileExists 恒 false，filter 把它
        // 当幽灵条目剪掉；若它正好是选中/默认容器，选中还被
        // 改指别的容器，下次启动进一个空容器、登录和数据看着
        // 全没了（文件夹本身还在，只是注册丢了）。外置夹是
        // 用户自管的，本来就不能用本地存在性判断（G6 与
        // L566-3 同款：外置容器一律跳过、不删不注销）；真删
        // 了文件夹的外置容器由容器页“外置存储不可用 + 删除
        // 容器”按钮手动处理，不在这里误伤。
        let existingContainers = currentContainers.filter { $0.storageBookMark != nil || fm.fileExists(atPath: $0.containerURL.path) }
        if existingContainers.count != currentContainers.count {
            // 3.8.513（L37）：同上，@Published 写包进 MainActor.run。
            await MainActor.run {
                app.uiContainers = existingContainers
                app.appInfo.containers = existingContainers
                if let selected = app.uiSelectedContainer, !existingContainers.contains(selected) {
                    let fallback = newDefaultContainer ?? existingContainers.first
                    app.uiSelectedContainer = fallback
                    if let fallback {
                        app.uiDefaultDataFolder = fallback.folderName
                        app.appInfo.dataUUID = fallback.folderName
                    }
                }
            }
        }
        // 3.8.581（L438-2）：恢复后清掉安装建的空容器——删后重装时安装先建一个随机名空容器，恢复再把备份旧容器补回来并设为默认，安装建的那个空着留在列表里（G6；原来 0 处移除）。只清同时满足五条的：本次恢复没动过（restoredFolderNames 之外——刚恢复的容器不动）、名字不在备份里（安装建的是随机名，备份里的容器名不碰）、不是当前选中/默认容器、文件夹里除 LCContainerInfo.plist 外什么都没有、钥匙串组（组号 + alis=文件夹名双条件查，只查组会撞别家分身同组号的条目）里一条都没有。文件夹空不等于无登录态，令牌在钥匙串组里：组里还有条目时绝不删，记 outcome.keptEmptyContainers、报告注明。外置书签夹（用户自管的文件夹）与空名容器不碰；文件夹删失败时注册不动，下次恢复可重来。组查询每次最多 5 条 limit-1 索引查，不走 detached（三件套是整快照批量）。
        let backupNames = Set(containerFolders.map { $0.lastPathComponent })
        let (g6Containers, g6Selected, g6Default) = await MainActor.run { (app.uiContainers, app.uiSelectedContainer?.folderName, app.uiDefaultDataFolder) }
        var g6Removed: [String] = []
        var keptEmpty: [String] = []
        for container in g6Containers {
            let name = container.folderName
            if name.isEmpty || container.storageBookMark != nil { continue }
            if restoredFolderNames.contains(name) || backupNames.contains(name) { continue }
            if name == g6Selected || name == g6Default { continue }
            guard let entries = try? fm.contentsOfDirectory(at: container.containerURL, includingPropertiesForKeys: nil) else { continue }
            guard entries.allSatisfy({ $0.lastPathComponent == "LCContainerInfo.plist" }) else { continue }
            let gid = container.keychainGroupId < 0 ? 0 : container.keychainGroupId
            let group = Self.keychainGroupString(groupId: gid)
            var hasItems = false
            for cls in [kSecClassGenericPassword, kSecClassInternetPassword, kSecClassCertificate, kSecClassKey, kSecClassIdentity] {
                var found: CFTypeRef?
                let status = SecItemCopyMatching([
                    kSecClass as String: cls,
                    kSecAttrAccessGroup as String: group,
                    "alis": name,
                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                    kSecReturnAttributes as String: true,
                ] as CFDictionary, &found)
                if status == errSecSuccess {
                    hasItems = true
                    break
                }
            }
            if hasItems {
                keptEmpty.append(name)
                continue
            }
            if (try? fm.removeItem(at: container.containerURL)) != nil {
                g6Removed.append(name)
            }
        }
        if !g6Removed.isEmpty {
            // 3.8.513（L37）：同上，@Published 写包进 MainActor.run。
            await MainActor.run {
                let remaining = app.uiContainers.filter { !g6Removed.contains($0.folderName) }
                app.uiContainers = remaining
                app.appInfo.containers = remaining
                if let selected = app.uiSelectedContainer, !remaining.contains(selected) {
                    let fallback = newDefaultContainer ?? remaining.first
                    app.uiSelectedContainer = fallback
                    if let fallback {
                        app.uiDefaultDataFolder = fallback.folderName
                        app.appInfo.dataUUID = fallback.folderName
                    }
                }
            }
        }
        outcome.keptEmptyContainers = keptEmpty
        // 恢复免登录修正（2026-10-25）：钥匙串恢复只是把快照排队成
        // CZFKeychainImport.plist，真正写回在游客下次全新启动时由桥
        // 完成；恢复本身不杀已运行的游客，用户直接切回看到的还是未
        // 登录。恢复成功后若该 App 正在运行就关掉它（真终止进程，
        // 下次打开即全新启动、桥构造器抢导排队文件）；没在运行就是
        // 空操作。安装后自动恢复也走这里，刚装的 App 没在运行，
        // 同样是空操作。MultitaskDockManager 是 iOS 16+ 才有的类，
        // 必须用 #available 包住（2026-10-25 构建 #186 红字教训：
        // 不包就报 'only available in iOS 16.0 or newer'）。
        if #available(iOS 16.0, *) {
            // 关掉全部被恢复容器的在跑窗口，不只关 dataUUID：
            // 非默认容器 B 的窗口若在跑，恢复后它继续用内存旧
            // 数据跑，要手动关窗重开才生效；没在跑就是空操作。
            // 只关本次动过的容器，没动过的不打扰。
            for uuid in restoredFolderNames {
                MultitaskDockManager.shared.closeAppWindow(uuid: uuid)
            }
        }
        return outcome
    }

    /// 这份备份的范围（manifest 里的 scope 标记；旧备份没有
    /// 这个字段，一律按完整备份对待，返回空串）
    static func backupScope(of folderURL: URL) -> String {
        // 行角标跑在 body 主线程：iCloud 源 manifest 未下载时
        // Data(contentsOf:) 会触发隐式下载、慢网卡住界面；
        // 未同步按“无 manifest”处理（返回空串，与读失败同款），
        // 绝不为了一行角标去拉下载（previewItem 同款守卫）。
        let manifestURL = folderURL.appendingPathComponent("manifest.json")
        if let extURL = externalBackupFolderURL(),
           folderURL.path.hasPrefix(extURL.path + "/"),
           !isFileDownloaded(manifestURL, underExternal: true) {
            return ""
        }
        guard let data = try? Data(contentsOf: manifestURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return ""
        }
        return json["scope"] ?? ""
    }

    /// 备份列表上的范围角标：登录态档和旧的纯钥匙串档分开标，
    /// 完整备份不标
    static func backupScopeBadge(_ folderURL: URL) -> String {
        switch backupScope(of: folderURL) {
        case "keychain": return " · 仅钥匙串"
        case "login": return " · 登录态"
        default: return ""
        }
    }

    // 3.8.306：备份列表行上的钥匙串健康色——行里扫一眼就知道
    // 这个备份的登录令牌在不在。只看 Keychain 目录里有没有
    // .plist（备份只在有条目时才写 .plist，见 backupOneAppSync），
    // 不解析文件内容； iCloud 源未下载时不判断、不触发下载。
    // 返回 nil = 未知（不显示）；"ok" / "empty" / "missing"。
    static func backupKeychainHealth(_ folderURL: URL) -> String? {
        let keychainURL = folderURL.appendingPathComponent("Keychain")
        if let extURL = externalBackupFolderURL(),
           folderURL.path.hasPrefix(extURL.path + "/"),
           !isFileDownloaded(keychainURL, underExternal: true) {
            return nil
        }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: keychainURL.path, isDirectory: &isDir), isDir.boolValue else {
            return "missing"
        }
        let files = (try? fm.contentsOfDirectory(at: keychainURL, includingPropertiesForKeys: nil)) ?? []
        if files.contains(where: { $0.pathExtension == "plist" }) {
            return "ok"
        }
        return "empty"
    }

    /// 登录文件定位：整棵容器树的文件清单（相对路径→大小-
    /// 修改时间），不设 5MB 门槛——多大都记，只排除 tmp、
    /// 桥文件、符号链接。容器内直接用相对路径，宿主组容器
    /// 记 AppGroup/<组ID>/相对路径，多容器时再加容器文件夹
    /// 名前缀区分
    /// 容器内相对路径：两边都先解析符号链接再剥前缀。直接字
    /// 符串剥前缀会撞 /var → /private/var 解析不一致：枚举器
    /// 回的是 /private/var/...，容器路径是 /var/...，剥完剩
    /// “/privateLibrary/…”这种脏路径——备份拷到错目录、恢复
    /// 合并到错目录、tmp/桥文件排除失效、空壳判定失效，登录
    /// 态全程丢包。这就是 v141–v145 登录态死活回不来的根因
    static func relativePath(of file: URL, under container: URL) -> String? {
        let base = container.resolvingSymlinksInPath().path
        let full = file.resolvingSymlinksInPath().path
        guard full.hasPrefix(base + "/") else { return nil }
        return String(full.dropFirst(base.count + 1))
    }

    /// 登录态文件清单（递归）：整棵容器树全收——含 tmp、
    /// Caches、符号链接（解析后按真实文件收录，祖先链防
    /// 循环）。完整备份能恢复而登录备份不能，差集只剩这
    /// 三类（tmp/链接/缓存大文件），索性全收，不再逐项猜；
    /// 唯一排除是钥匙串桥自己的 3 个根文件。LCContainerInfo
    /// .plist 照收（恢复补容器时靠它认组号）。返回（相对
    /// 路径，真实源文件，大小）——链接的源是解析后的目标
    static func loginStateEntries(in container: URL, fm: FileManager) -> [(rel: String, src: URL, size: Int)] {
        var out: [(rel: String, src: URL, size: Int)] = []
        let bridgeFiles: Set<String> = ["CZFKeychainDump.plist", "CZFKeychainImport.plist", "CZFKeychainBridgeStatus.txt"]
        func walk(_ dir: URL, prefix: String, depth: Int, ancestors: [String]) {
            guard depth <= 16 else { return }
            let resolvedDir = dir.resolvingSymlinksInPath().path
            guard !ancestors.contains(resolvedDir) else { return }
            let next = ancestors + [resolvedDir]
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey], options: []) else { return }
            for item in items {
                let name = item.lastPathComponent
                let rel = prefix.isEmpty ? name : prefix + "/" + name
                guard let v = try? item.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey]) else { continue }
                if v.isSymbolicLink == true {
                    guard let dest = try? fm.destinationOfSymbolicLink(atPath: item.path) else { continue }
                    let target = dest.hasPrefix("/") ? URL(fileURLWithPath: dest) : dir.appendingPathComponent(dest)
                    let t = target.resolvingSymlinksInPath()
                    guard let tv = try? t.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]) else { continue }
                    if tv.isDirectory == true {
                        walk(t, prefix: rel, depth: depth + 1, ancestors: next)
                    } else if tv.isRegularFile == true {
                        out.append((rel, t, tv.fileSize ?? 0))
                    }
                    continue
                }
                if v.isDirectory == true {
                    walk(item, prefix: rel, depth: depth + 1, ancestors: next)
                    continue
                }
                guard v.isRegularFile == true else { continue }
                // 3.8.582（BKP-3）：login-hashes.json 是备份时写在备
                // 份目录里的哈希清单（见 copyLoginStateFiles），不是
                // 容器数据——恢复枚举时跳过，免得把它合进活容器。
                if !rel.contains("/") && bridgeFiles.contains(rel) { continue }
                if !rel.contains("/") && rel == "login-hashes.json" { continue }
                out.append((rel, item, v.fileSize ?? 0))
            }
        }
        walk(container, prefix: "", depth: 0, ancestors: [])
        return out
    }

    /// 路径清单按顶级目录分组计数（备份弹窗报分布用；身份
    /// 文件不算会话文件，不进分布；LCAppGroup 按组 ID 单列，
    /// 一眼看出会话是不是在组容器里）
    static func loginStateDirBreakdown(for paths: [String]) -> [String: Int] {
        var d: [String: Int] = [:]
        for rel in paths where rel != "LCContainerInfo.plist" {
            let parts = rel.split(separator: "/")
            let key: String
            if parts.count <= 1 {
                key = "（根目录）"
            } else if parts[0] == "LCAppGroup", parts.count >= 2 {
                key = "LCAppGroup/" + parts[1]
            } else {
                key = String(parts[0])
            }
            d[key, default: 0] += 1
        }
        return d
    }

    /// 把登录态文件从 src 拷到 dst（备份用：dst 是新建的空
    /// 目录，逐个建中间目录直拷）。按大小升序拷、单容器封
    /// 顶 300MB——会话文件普遍小，先保住，超预算的缓存大
    /// 文件排后面被截断。返回（实拷的会话文件数，目录分
    /// 布，超预算跳过数）——身份文件照拷但不计入文件数
    @discardableResult
    static func copyLoginStateFiles(from src: URL, to dst: URL, fm: FileManager) -> (count: Int, breakdown: [String: Int], skipped: Int, skippedPaths: [String], failed: Int, failedPaths: [String]) {
        var count = 0
        var bytes = 0
        var skipped = 0
        // 跳过路径清单：以前只报“跳过 N 个文件”，从报告证不了
        // 也证伪不了会话文件在不在跳过里；现在把相对路径也带
        // 出来（只收前 50 条防 2985 个全列出把报告撑爆，数照全计）。
        var skippedPaths: [String] = []
        // 13：拷失败清单——以前 try? 拷失败直接丢、回执里一个
        // 字没有，会话文件拷丢了用户只看到“备份成功”。现在
        // 失败也计数+列路径（前 50 条），进回执。
        var failed = 0
        var failedPaths: [String] = []
        var copied: [String] = []
        // 3.8.582（BKP-3）：登录关键文件的源文件 SHA-256（恢复时
        // 验，见 mergeLoginStateFiles）；只记关键文件，普通文件
        // 是预算内的尽力拷贝，不记。
        var hashes: [String: String] = [:]
        // 3.8.312：登录关键文件优先——以前按大小升序拷、300MB
        // 封顶，假设“会话文件普遍小”。但红果这类 App 的登录态
        // 落在单个大文件里（大 SQLite 库 / WebView 存储），按大
        // 小排后面被截断：登录态备份恢复后登录过期，完整备份
        // （整容器全拷）却能直接登录。登录关键文件先全拷、不
        // 计入 300MB 预算；其余文件仍按大小升序、300MB 封顶。
        func isLoginCritical(_ rel: String) -> Bool {
            let lower = rel.lowercased()
            if lower.hasPrefix("library/preferences/") || lower.hasPrefix("documents/") { return true }
            if lower.hasSuffix(".db") || lower.hasSuffix(".sqlite") || lower.hasSuffix(".sqlite3")
                || lower.hasSuffix(".sqlite-wal") || lower.hasSuffix(".sqlite-shm") || lower.hasSuffix(".plist") { return true }
            if lower.contains("cookie") || lower.contains("webkit") || lower.contains("session")
                || lower.contains("token") || lower.contains("account") || lower.contains("login")
                || lower.contains("auth") { return true }
            return false
        }
        let entries = loginStateEntries(in: src, fm: fm)
        let priority = entries.filter { isLoginCritical($0.rel) }
        let regular = entries.filter { !isLoginCritical($0.rel) }.sorted { $0.size < $1.size }
        // 先拷登录关键文件（不计预算，必拷）
        for e in priority {
            let d = dst.appendingPathComponent(e.rel)
            try? fm.createDirectory(at: d.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.copyItem(at: e.src, to: d)) != nil {
                copied.append(e.rel)
                // 3.8.582（BKP-3）：拷前读源文件哈希——拷撕裂/同步
                // 截断在恢复时能发现（见 mergeLoginStateFiles）。
                // 读失败不记（当老备份、不验），不挡拷贝。
                if let hex = Self.czfSHA256HexOfFile(e.src) {
                    hashes[e.rel] = hex
                }
                if e.rel != "LCContainerInfo.plist" {
                    count += 1
                }
            } else {
                // 13：拷失败记入失败清单（不静默丢弃）。
                failed += 1
                if failedPaths.count < 50 { failedPaths.append(e.rel) }
                // B-3/B-4 同款：单文件拷失败也可能留半截文件（磁盘满时最常见），不清掉的话截断的 .db/.plist 会进备份、恢复时盖掉 live 的好文件。
                try? fm.removeItem(at: d)
            }
        }
        // 再拷其余文件，按大小升序、300MB 封顶
        for e in regular {
            if bytes + e.size > 300 * 1024 * 1024 {
                skipped += 1
                if skippedPaths.count < 50 { skippedPaths.append(e.rel) }
                continue
            }
            let d = dst.appendingPathComponent(e.rel)
            try? fm.createDirectory(at: d.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.copyItem(at: e.src, to: d)) != nil {
                bytes += e.size
                copied.append(e.rel)
                if e.rel != "LCContainerInfo.plist" {
                    count += 1
                }
            } else {
                // 13：拷失败记入失败清单（不静默丢弃）。
                failed += 1
                if failedPaths.count < 50 { failedPaths.append(e.rel) }
                // B-3/B-4 同款：拷失败的半截文件清掉，别让它进备份（同上，恢复时会盖掉 live 的好文件）。
                try? fm.removeItem(at: d)
            }
        }
        // 3.8.582（BKP-3）：哈希清单随备份走（恢复时验）；写失败
        // 不挡备份（没清单当老备份、不验）。清单本身不进下次
        // 备份的枚举（见 loginStateEntries 排除）。
        if !hashes.isEmpty,
           let hashData = try? JSONSerialization.data(withJSONObject: hashes, options: []) {
            _ = Self.czfWriteAtomicallyAndSync(data: hashData, to: dst.appendingPathComponent("login-hashes.json"))
        }
        return (count, loginStateDirBreakdown(for: copied), skipped, skippedPaths, failed, failedPaths)
    }

    /// 把登录态文件合并进现有容器（恢复用：同名文件逐个覆盖，
    /// 容器里其他文件不动；LCContainerInfo.plist 是活容器自己
    /// 的身份文件，永不覆盖）。返回（合并成功数，合并失败数，
    /// 失败路径前 50 条）——与备份侧 #13 的 failed/failedPaths
    /// 对称：合并失败不抛错，但失败要进报告，否则“合并 0 个”
    /// 分不出“备份里没东西”还是“东西在但没合进来”。
    /// mirrorGroupToHost：目标容器没开隔离组时，备份里的
    /// LCAppGroup/<组ID>/ 同步镜像一份到宿主组容器目录——
    /// 游客读组数据走哪边取决于容器当时的隔离开关，两边都
    /// 落一份才不会因开关状态错位而读空（不计入合并数）
    @discardableResult
    // 11 登录态恢复先删后拷：照 replaceContainerOffMain 同款，
    // 单文件先拷临时文件再原子替换。原来先删目标再拷，拷失败
    // （iCloud 占位未下完、磁盘满）时 live 登录文件已删、没回来。
    // tmp 与目标同目录（同卷，replaceItemAt 才成立）；哪步失败
    // 都清 tmp、目标原样不动，返回 false。
    static func czfReplaceFileAtomic(from src: URL, to dest: URL, fm: FileManager) -> Bool {
        let tmp = dest.deletingLastPathComponent()
            .appendingPathComponent(".restore-tmp-\(UUID().uuidString)")
        do {
            try fm.copyItem(at: src, to: tmp)
        } catch {
            try? fm.removeItem(at: tmp)
            return false
        }
        do {
            if fm.fileExists(atPath: dest.path) {
                _ = try fm.replaceItemAt(dest, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: dest)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            return false
        }
        return true
    }

    static func mergeLoginStateFiles(from src: URL, to dst: URL, fm: FileManager, mirrorGroupToHost: URL? = nil, skipPaths: Set<String> = []) -> (merged: Int, failed: Int, failedPaths: [String]) {
        var count = 0
        // B-6：合并失败数与路径（与备份侧 #13 对称）。
        var failed = 0
        var failedPaths: [String] = []
        // 3.8.582（BKP-3）：哈希清单在源目录里（备份时 copyLoginStateFiles
        // 写的 login-hashes.json）；没有的老备份不验。清单本身不进
        // 枚举（见 loginStateEntries 排除）。
        let hashes: [String: String]? = {
            let url = src.appendingPathComponent("login-hashes.json")
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return nil }
            return json
        }()
        for e in loginStateEntries(in: src, fm: fm) {
            let rel = e.rel
            if rel == "LCContainerInfo.plist" { continue }
            // 3.8.582（BKP-3）：quick_check 坏库已在
            // mergeLoginStateOffMain 里拦下，跳过不合并（live 的
            // 好库不动），记失败进报告。
            if skipPaths.contains(rel) {
                failed += 1
                if failedPaths.count < 50 { failedPaths.append(rel + "（数据库损坏，已跳过）") }
                continue
            }
            // 3.8.582（BKP-3）：哈希不符 = 备份里的文件撕裂/截断，
            // 跳过不合并（live 的好文件不动），记失败进报告。
            if let expected = hashes?[rel] {
                let actual = Self.czfSHA256HexOfFile(e.src)
                if actual != expected {
                    failed += 1
                    if failedPaths.count < 50 { failedPaths.append(rel + "（哈希不符，已跳过）") }
                    continue
                }
            }
            let s = e.src
            let d = dst.appendingPathComponent(rel)
            try? fm.createDirectory(at: d.deletingLastPathComponent(), withIntermediateDirectories: true)
            // 11：先拷临时文件再原子替换，拷失败时 live 文件不动。
            if czfReplaceFileAtomic(from: s, to: d, fm: fm) {
                count += 1
            } else {
                // B-6：主份合并失败记数+列路径，别静默丢。
                failed += 1
                if failedPaths.count < 50 { failedPaths.append(rel) }
            }
            if let host = mirrorGroupToHost {
                let parts = rel.split(separator: "/")
                if parts.count >= 3 && parts[0] == "LCAppGroup" {
                    let rest = parts.dropFirst(2).joined(separator: "/")
                    let hd = host.appendingPathComponent(String(parts[1])).appendingPathComponent(rest)
                    try? fm.createDirectory(at: hd.deletingLastPathComponent(), withIntermediateDirectories: true)
                    // 11：镜像份同款原子替换。
                    // B-6：镜像份失败也记一份（路径前挂“镜像：”，
                    // 与主份区分开——主份成功、镜像失败时报告照写
                    // “已恢复”，但隔离组开关切到另一边时 App 可能读空。
                    if !czfReplaceFileAtomic(from: s, to: hd, fm: fm) {
                        failed += 1
                        if failedPaths.count < 50 { failedPaths.append("镜像：" + rel) }
                    }
                }
            }
        }
        return (count, failed, failedPaths)
    }

    /// 备份的版本号与当前已装版本是否不同（版本更新后恢复
    /// 旧备份时提示用，让用户知道数据是旧版时刻的整套快照）
    static func backupVersionDiffers(appFolder: URL, app: LCAppModel) async -> Bool {
        guard let json = await Self.manifestDict(appFolder: appFolder),
              let backupVersion = json["version"], !backupVersion.isEmpty,
              let currentVersion = app.appInfo.version(), !currentVersion.isEmpty else {
            return false
        }
        return backupVersion != currentVersion
    }

    /// 钥匙串组名：与游客侧 SecItem.m 的拼法一致（组号 0 无后缀）；唯一实现在 LCUtils.keychainGroupString，这里只转调，免得两份拼法漂移。
    static func keychainGroupString(groupId: Int) -> String {
        LCUtils.keychainGroupString(groupId: groupId)
    }

    /// 读一个 App 的组容器 ID 列表：从它的可执行文件签名权限里取。
    /// 排除 LiveContainer 自己的组——那个在游客侧映射到宿主根
    /// 目录本身，绝不能当数据拷进拷出
    static func appGroupIDs(for app: LCAppModel) -> [String] {
        guard let bundlePath = app.appInfo.bundlePath(),
              let info = NSDictionary(contentsOfFile: bundlePath + "/Info.plist") as? [String: Any],
              let execName = info["CFBundleExecutable"] as? String,
              let xml = getExecutableEntitlementXML(bundlePath + "/" + execName),
              let data = xml.data(using: .utf8) else {
            return []
        }
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard let dict = try? PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any],
              let groups = dict["com.apple.security.application-groups"] as? [String] else {
            return []
        }
        let own = LCSharedUtils.appGroupID()
        return groups.filter { $0 != own }
    }

    /// 把钥匙串桥插件部署到两个全局 Tweaks 文件夹（与手势
    /// 插件同一套路：比内容、只签换掉的文件）。游客启动时由
    /// TweakLoader 加载它，在游客进程内导出/写回钥匙串——
    /// 宿主侧 SecItem 读游客钥匙串在这台机上恒为空，只能
    /// 借游客自己的进程
    static func deployKeychainBridgeTweak() {
        let fm = FileManager.default
        guard let src = Bundle.main.url(forResource: "CZFKeychainBridge", withExtension: "dylib") else { return }
        let srcData = try? Data(contentsOf: src)
        var copiedDests: [URL] = []
        for folder in [LCPath.tweakPath, LCPath.lcGroupTweakPath] {
            let dest = folder.appendingPathComponent("CZFKeychainBridge.dylib")
            let destData = try? Data(contentsOf: dest)
            if destData != srcData {
                // 3.8.579（L110）：先拷临时文件、再换位——原来先删旧
                // 桥再拷新，拷失败（磁盘满）时旧桥已没了，钥匙串导
                // 出/写回悄悄停掉（syncProxyTweak 的 L51-14 与
                // syncKeepAliveTweak 的 L52 同款）；临时文件拷失败
                // 时旧桥原样保留，下次启动再比内容重试。换位是同目
                // 录 replaceItemAt（无旧桥时 move），拷成功后基本不会
                // 失败，失败也清临时文件。
                let tmpDest = dest.appendingPathExtension("czf-tmp")
                try? fm.removeItem(at: tmpDest)
                guard (try? fm.copyItem(at: src, to: tmpDest)) != nil else { continue }
                // 3.8.597（L132）：换上也走 replaceItemAt——原来
                // 先删旧桥再 move，删与挪之间被杀就是桥没了（下
                // 次启动才重部署）；备份最后一步同款口子，照恢
                // 复侧 replaceContainerOffMain 同款。失败时原位
                // 文件保留、清临时文件，下次启动再比内容重试。
                if fm.fileExists(atPath: dest.path) {
                    do {
                        _ = try fm.replaceItemAt(dest, withItemAt: tmpDest)
                    } catch {
                        try? fm.removeItem(at: tmpDest)
                        continue
                    }
                } else if (try? fm.moveItem(at: tmpDest, to: dest)) == nil {
                    try? fm.removeItem(at: tmpDest)
                    continue
                }
                copiedDests.append(dest)
            }
        }
        if !copiedDests.isEmpty {
            Task(priority: .userInitiated) {
                for dest in copiedDests {
                    try? await LCUtils.signSingleTweakFile(dest)
                }
            }
        }
    }

    /// 把钥匙串快照写回目标容器：组号改成目标容器自己的
    /// （同名覆盖恢复时容器组号可能与备份时不同，按现有的
    /// 写，App 才找得到）；别名盖成目标容器的文件夹名——与
    /// 游客存入时 SecItem.m 盖的 alis 一致，LCUI 按别名清理、
    /// 导出按别名兜底查都认得出这批条目。同步标记要摘掉：
    /// 宿主没有 iCloud 钥匙串权限，带着 sync 写回会被系统
    /// 以缺权限拒绝。同键已存在时先删再加，保证值以备份为
    /// 准。全量属性写不进时退到最小属性集再试一次：快照里
    /// 可能带着原进程上下文的键，换个进程写会被系统以参数
    /// 错误整条拒绝。返回写进条数 + 最后一次失败的错误码，
    /// 失败不再静默
    @discardableResult
    // v222 起 async：SecItemAdd/Delete 是同步跨进程 IPC，逐条
    // 循环在主线程是长堵（快照条数多时）；整段放 Task.detached，
    // 调用方只收结果、在调用方线程写回（调用点写的是
    // outcome/restoredExtras 局部量，无 @State/模型写回）。
    // 验查：本函数只读 container.keychainGroupId（Int）与
    // container.folderName（String），不写模型；group 与
    // folderName 先在调用方线程取成值再进 detached，不捕获
    // container 对象（LCContainer 是 class、非 Sendable）。
    // 本 target 是 Swift 5 mode，捕获 items（[[String: Any]]）
    // 可编译；CI 为最终 verdict。
    static func importKeychainItems(_ items: [[String: Any]], container: LCContainer) async -> (imported: Int, lastStatus: OSStatus) {
        // 3.8.900（L598-C #1）：目标组号 -1 = 读不到（死书签冷启动/缺 plist，LCContainer:200-222），不是 0 组；
        // keychainGroupString(-1) 拼出 "...shared.-1"，不在授权表里（entitlements.xml 只到 .shared.127），
        // SecItemAdd 逐条报 -34018 全失败；快照条目自带原组（CZFKBCleanItem 不摘 access group），-1 时留原组写——
        // 死书签的外置真夹 plist 完好，文件夹回来后客端仍按原组读，登录才回得来。
        let czfTargetGroup: String? = container.keychainGroupId >= 0 ? keychainGroupString(groupId: container.keychainGroupId) : nil
        let folderName = container.folderName
        return await Task.detached {
            var imported = 0
            var lastStatus: OSStatus = errSecSuccess
            for item in items {
                var attrs = item
                attrs.removeValue(forKey: "cdat")
                attrs.removeValue(forKey: "mdat")
                attrs.removeValue(forKey: kSecAttrSynchronizable as String)
                if let czfTargetGroup { attrs[kSecAttrAccessGroup as String] = czfTargetGroup }
                attrs["alis"] = folderName
                var status = SecItemAdd(attrs as CFDictionary, nil)
                if status == errSecDuplicateItem {
                    var query = attrs
                    query.removeValue(forKey: kSecValueData as String)
                    SecItemDelete(query as CFDictionary)
                    status = SecItemAdd(attrs as CFDictionary, nil)
                }
                if status != errSecSuccess {
                    let minimalKeys: [String] = [
                        kSecClass as String, kSecAttrAccount as String,
                        kSecAttrService as String, kSecAttrGeneric as String,
                        // 3.8.346：恢复侧补 kSecAttrServer（与 345
                        // 导出侧对称：InternetPassword 的标识常在
                        // server 上，service 常为空；最小集丢了
                        // server，App 按 server 查就找不到，静默
                        // “恢复了但没登录”）。
                        kSecAttrServer as String,
                        kSecAttrLabel as String, kSecAttrAccessible as String,
                        kSecValueData as String
                    ]
                    var minimal: [String: Any] = [
                        "alis": folderName
                    ]
                    if let czfTargetGroup { minimal[kSecAttrAccessGroup as String] = czfTargetGroup }
                    for key in minimalKeys {
                        if let value = attrs[key] {
                            minimal[key] = value
                        }
                    }
                    if minimal[kSecValueData as String] != nil {
                        var deleteQuery = minimal
                        deleteQuery.removeValue(forKey: kSecValueData as String)
                        SecItemDelete(deleteQuery as CFDictionary)
                        status = SecItemAdd(minimal as CFDictionary, nil)
                    }
                }
                if status == errSecSuccess {
                    imported += 1
                } else {
                    lastStatus = status
                }
            }
            return (imported, lastStatus)
        }.value
    }

    /// #5 配套：已添加的源表一次拉全（恢复未装 App 时调用方
    /// 先拉一次，后面每个缺 App 只查这张表，不再每 App 重拉全源）
    func fetchAllSourceApps() async -> [[String: Any]] {
        let defaults = UserDefaults.standard
        let stored = defaults.array(forKey: "LCAltStoreSourceURLs") as? [String] ?? []
        var all: [[String: Any]] = []
        for urlString in stored {
            guard let sourceURL = URL(string: urlString) else { continue }
            do {
                // 3.8.547（L184）：源表会变，走 freshData 绕开 URLCache 取新鲜数据——
                // 同 L181-1（源页/图标/订阅）机理；恢复缺 App 时拉到缓存旧字节，
                // downloadURL 还是旧版的，缺 App 就装上旧版（L79/L80 同款害处）。
                let (data, response) = try await CZFVPNManager.freshData(from: sourceURL)
                // 404 等错误页也可能落盘成“源表”再解析；先验状态，
                // 非 2xx 直接跳过这个源，别把错误页当源表解析。
                guard let httpResponse = response as? HTTPURLResponse,
                      (200...299).contains(httpResponse.statusCode) else { continue }
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let apps = json["apps"] as? [[String: Any]] else { continue }
                all += apps
            } catch {
                continue
            }
        }
        return all
    }

    // 纯查表：不碰网络。优先取顶层 downloadURL，没有再取 versions 里按（版本，build）最大的那一项的 downloadURL（L80）
    func downloadURLForApp(bundleID: String, name: String, in sourceApps: [[String: Any]]) -> URL? {
        for app in sourceApps {
            let appBundleID = app["bundleIdentifier"] as? String ?? ""
            let appName = app["name"] as? String ?? ""
            // 先认 Bundle ID：同名不同 App 时名字会撞，装错 IPA
            // 后面等安装的循环又按 Bundle ID 卡住、空等 5 分钟。
            // 名字只在 manifest 没写 Bundle ID 时才当兜底。
            let match = !bundleID.isEmpty ? appBundleID == bundleID : (!name.isEmpty && appName == name)
            if match {
                var downloadString: String? = app["downloadURL"] as? String
                // 3.8.550（L80）：versions 不按 JSON 顺序信——L79 只修了
                // 解码后的 AltStoreSourceApp 模型，这条是恢复缺失 App
                // 时走的原始 JSON 字典路（fetchAllSourceApps 直接
                // JSONSerialization），versions.first 在升序/乱序源上
                // 会取到旧版，缺 App 恢复就装上旧版再还数据。改取按
                // （版本，build）最大的那一项，比较器就是 hasUpdate
                // 同款 czfIsNewerVersion；max(by:) 的闭包是“a 是否
                // 小于 b”，取反即“b 是否新于 a”。buildNumber 在
                // JSON 里是字符串（解码侧同款，见 buildVersion）。
                if downloadString == nil,
                   let versions = app["versions"] as? [[String: Any]] {
                    let newest = versions.max(by: { a, b in
                        let av = a["version"] as? String ?? ""
                        let bv = b["version"] as? String ?? ""
                        return czfIsNewerVersion(bv, build: b["buildNumber"] as? String, newerThan: av, installedBuild: a["buildNumber"] as? String)
                    })
                    downloadString = newest?["downloadURL"] as? String
                }
                if let ds = downloadString, let url = URL(string: ds) {
                    return url
                }
            }
        }
        return nil
    }

    /// 3.8.299：源里没有待恢复 App 的下载地址时，当场请用户选它的
    /// IPA 文件（asCopy，选中的文件会拷一份，装完再恢复）。取消
    /// 返回 nil（调用方按原有“未在源中找到”记）。恢复 Task 不一
    /// 定在主线程，弹 picker 必须切到主线程；用 continuation 把
    /// delegate 回调桥回 async，选到或取消都只 resume 一次。
    private func pickIPAForRestore(appName: String) async -> URL? {
        await withCheckedContinuation { continuation in
            Task { @MainActor in
                // 恢复流程卡死的兜底（用户 13:09 报点恢复锁住的备份直接卡死、重启也卡死）：
                // withCheckedContinuation 只在 delegate 回调里 resume；present 被系统
                // 吞掉（直接从 rootViewController 弹、上面已有恢复 sheet）时 delegate
                // 永不回调，恢复 Task 永远挂起、进度条永不清除、入口全灰，看着就是卡死。
                // 修法两件：① 照 presentExportPicker 同款，从最顶层 VC 弹；② 2 秒兜底——
                // picker 没弹出来就 resume nil 走“未选 IPA”路；已弹出来时不碰它
                //（delegate 会回调）；didFinish 在前，绝不双 resume（双 resume 会 trap）。
                guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                      let window = windowScene.windows.first,
                      var topVC = window.rootViewController else {
                    continuation.resume(returning: nil)
                    return
                }
                while let presented = topVC.presentedViewController {
                    topVC = presented
                }
                let coordinator = RestoreIPAPickerCoordinator { url in
                    continuation.resume(returning: url)
                }
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.ipa, UTType.tipa], asCopy: true)
                picker.allowsMultipleSelection = false
                picker.delegate = coordinator
                // picker 标题写清是给哪个 App 选安装包，免得用户
                // 对着文件列表不知道在选谁的 IPA
                picker.title = "为「\(appName)」选择 IPA"
                topVC.present(picker, animated: true)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if !coordinator.didFinish && picker.presentingViewController == nil {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }

    func moveDanglingFolders() async {
        let fm = FileManager()
        do {
            // 3.8.540（L70）：本函数从按钮的裸 Task 调来（:893），
            // sharedModel.apps/hiddenApps 是 @Published，直接读是跨
            // 线程读（L54 restoreFromBackup 同款已修）；两表经
            // MainActor.run 一次取齐再遍历，搬文件仍在外面。
            // 3.8.543（L73）：元素级也要快照——数组快照只定了数组
            // 本身，appInfo.containers/tweakFolder 是 _info 读
            // （containers 的 getter 老格式还会写回升级，见
            // LCContainer.swift:401），循环里离主线程读是 L70
            // 漏掉的一层；isShared 是 plain ivar，顺手一起取。
            // 两段循环体一字相同（隐藏 App 同款），合并成一段，
            // 顺序与原来一致（先全部、后隐藏）。
            let appSnapshots = await MainActor.run {
                (sharedModel.apps + sharedModel.hiddenApps).map { app in
                    (app: app, isShared: app.appInfo.isShared, containers: app.appInfo.containers, tweakFolder: app.appInfo.tweakFolder)
                }
            }
            var appDataFoldersInUse : Set<String> = Set();
            var tweakFoldersInUse : Set<String> = Set();
            for snap in appSnapshots {
                if !snap.isShared {
                    continue
                }
                for container in snap.containers {
                    appDataFoldersInUse.update(with: container.folderName);
                }

                if let folder = snap.tweakFolder {
                    // L59-1：tweakFolder 是 "|" 拼接的多选串（LCAppModel
                    // czfSplitTweakFolders），整串塞进在用集合永远比
                    // 不上磁盘上的单个夹名——共享 App 的多选模块夹
                    // 全被误判为闲置、搬回私有目录，插件静默丢失；
                    // ".disabled" 停用态也一起算在用（共享 App 的
                    // 停用改名发生在共享路径，见 LCTweaksView），
                    // 与 moveToAppGroup/moveToPrivateDoc 的候选
                    // [name, name + ".disabled"] 同款。
                    for name in LCAppModel.czfSplitTweakFolders(folder) {
                        tweakFoldersInUse.update(with: name)
                        tweakFoldersInUse.update(with: name + ".disabled")
                    }
                }

            }
            
            var movedDataFolderCount = 0
            var failedDataNames: [String] = []
            // 3.8.562（L288-1）：共享区目录只在分享流程里由 ensureAppGroupPaths 建——
            // 从没共享过的用户点“移回闲置文件夹”，两目录都不存在，
            // contentsOfDirectory 直接抛 Cocoa 260，走外层 catch 弹一条系统原样错；
            // 目录不存在就是没有可移的，按空表走，下面成功路照常报“已移回 0 个”。
            let sharedDataFolders: [String]
            if fm.fileExists(atPath: LCPath.lcGroupDataPath.path) {
                sharedDataFolders = try fm.contentsOfDirectory(atPath: LCPath.lcGroupDataPath.path)
            } else {
                sharedDataFolders = []
            }
            for sharedDataFolder in sharedDataFolders {
                if appDataFoldersInUse.contains(sharedDataFolder) {
                    continue
                }
                // 3.8.540（L150）：逐个 try——原来整个循环共用外层
                // 一个 try，任一文件夹目标位置已有同名（私目录里
                // 同名夹）时 moveItem 抛 Cocoa 516，整个函数直接
                // 进 catch、后面的文件夹一个都不搬，还只报一条系
                // 统原样错误；各记各的失败、搬完再汇总报。
                do {
                    try fm.moveItem(at: LCPath.lcGroupDataPath.appendingPathComponent(sharedDataFolder), to: LCPath.dataPath.appendingPathComponent(sharedDataFolder))
                    movedDataFolderCount += 1
                } catch {
                    failedDataNames.append(sharedDataFolder)
                }
            }

            var movedTweakFolderCount = 0
            var failedTweakNames: [String] = []
            // 3.8.562（L288-1）：同上，模块共享区目录不存在也按空表走。
            let sharedTweakFolders: [String]
            if fm.fileExists(atPath: LCPath.lcGroupTweakPath.path) {
                sharedTweakFolders = try fm.contentsOfDirectory(atPath: LCPath.lcGroupTweakPath.path)
            } else {
                sharedTweakFolders = []
            }
            for tweakFolderInUse in sharedTweakFolders {
                if tweakFoldersInUse.contains(tweakFolderInUse) || tweakFolderInUse == "TweakLoader.dylib" {
                    continue
                }
                do {
                    try fm.moveItem(at: LCPath.lcGroupTweakPath.appendingPathComponent(tweakFolderInUse), to: LCPath.tweakPath.appendingPathComponent(tweakFolderInUse))
                    movedTweakFolderCount += 1
                } catch {
                    failedTweakNames.append(tweakFolderInUse)
                }
            }
            // 3.8.516（L40）：本函数从按钮的裸 Task 调来、不在主
            // actor 上（L40-1 同款），successInfo/successShow 是
            // @State，回主线程再写；搬文件仍在外面。
            // 3.8.540（L150）：有失败时报点名错误、不报成功——原来
            // 失败只走外层 catch、一条系统原样错误，成功文案只
            // 在全搬完时报；现在搬完再汇总：全成功时文案一字不
            // 变，有失败时报已搬数 + 失败名单；失败的留在共享区
            // 没动、数据没丢，手动改名/删掉私目录同名夹后再点
            // 一次即可。
            await MainActor.run {
                if failedDataNames.isEmpty && failedTweakNames.isEmpty {
                    successInfo = "lc.settings.moveDanglingFolderComplete %lld %lld".localizeWithFormat(movedDataFolderCount,movedTweakFolderCount)
                    successShow = true
                } else {
                    var text = "已移回 \(movedDataFolderCount) 个数据文件夹、\(movedTweakFolderCount) 个模块文件夹；以下文件夹移回失败（目标位置已有同名文件夹，留在共享区未动）："
                    if !failedDataNames.isEmpty {
                        text += "\n数据文件夹：\n" + failedDataNames.joined(separator: "\n")
                    }
                    if !failedTweakNames.isEmpty {
                        text += "\n模块文件夹：\n" + failedTweakNames.joined(separator: "\n")
                    }
                    errorInfo = text
                    errorShow = true
                }
            }
            
        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
        }
    }
    
    func moveAppGroupFolderFromAppGroupToPrivate() {
        let fm = FileManager()
        var movedNames: [String] = []
        do {
            if !fm.fileExists(atPath: LCPath.appGroupPath.path) {
                try fm.createDirectory(atPath: LCPath.appGroupPath.path, withIntermediateDirectories: true)
            }
            if !fm.fileExists(atPath: LCPath.lcGroupAppGroupPath.path) {
                try fm.createDirectory(atPath: LCPath.lcGroupAppGroupPath.path, withIntermediateDirectories: true)
            }
            
            let privateFolderContents = try fm.contentsOfDirectory(at: LCPath.appGroupPath, includingPropertiesForKeys: nil)
            let sharedFolderContents = try fm.contentsOfDirectory(at: LCPath.lcGroupAppGroupPath, includingPropertiesForKeys: nil)
            if privateFolderContents.count > 0 {
                errorInfo = "lc.settings.appGroupExistPrivate".loc
                errorShow = true
                return
            }
            for file in sharedFolderContents {
                try fm.moveItem(at: file, to: LCPath.appGroupPath.appendingPathComponent(file.lastPathComponent))
                movedNames.append(file.lastPathComponent)
            }
            successInfo = "lc.settings.appGroup.moveSuccess".loc
            successShow = true
            
        } catch {
            // 3.8.581（L112）：中途失败回滚——原来逐个 move，挪到
            // 一半抛错就停，文件劈成两半（源剩一半、目标已有一半），
            // 再点入口守卫又拦住（目标非空），界面上没法续挪完，
            // 数据分两处、App 只读一处；回滚已挪的，失败时两边
            // 原样，下次再点能重来。回滚本身 try?（同因失败就
            // 留原样，报错照旧）。
            for name in movedNames {
                try? fm.moveItem(at: LCPath.appGroupPath.appendingPathComponent(name), to: LCPath.lcGroupAppGroupPath.appendingPathComponent(name))
            }
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }
    
    func moveAppGroupFolderFromPrivateToAppGroup() {
        let fm = FileManager()
        var movedNames: [String] = []
        do {
            if !fm.fileExists(atPath: LCPath.appGroupPath.path) {
                try fm.createDirectory(atPath: LCPath.appGroupPath.path, withIntermediateDirectories: true)
            }
            if !fm.fileExists(atPath: LCPath.lcGroupAppGroupPath.path) {
                try fm.createDirectory(atPath: LCPath.lcGroupAppGroupPath.path, withIntermediateDirectories: true)
            }
            
            let privateFolderContents = try fm.contentsOfDirectory(at: LCPath.appGroupPath, includingPropertiesForKeys: nil)
            let sharedFolderContents = try fm.contentsOfDirectory(at: LCPath.lcGroupAppGroupPath, includingPropertiesForKeys: nil)
            if sharedFolderContents.count > 0 {
                errorInfo = "lc.settings.appGroupExist Shared".loc
                errorShow = true
                return
            }
            for file in privateFolderContents {
                try fm.moveItem(at: file, to: LCPath.lcGroupAppGroupPath.appendingPathComponent(file.lastPathComponent))
                movedNames.append(file.lastPathComponent)
            }
            successInfo = "lc.settings.appGroup.moveSuccess".loc
            successShow = true
            
        } catch {
            // 3.8.581（L112）：同款回滚（见上一函数）：逐个 move
            // 挪一半抛错会把文件劈成两半，再点入口守卫拦住、界
            // 面上续挪不了；回滚已挪的，失败时两边原样。
            for name in movedNames {
                try? fm.moveItem(at: LCPath.lcGroupAppGroupPath.appendingPathComponent(name), to: LCPath.appGroupPath.appendingPathComponent(name))
            }
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }
    
    func copy(text: String) {
        UIPasteboard.general.string = text
    }
    
    func openInFilza(path: URL) {
        let launchURLStr = "filza://view\(path.path)/."
        Task {
            do {
                // 锁旁路：Filza 也能被锁定，直启前先过共享守卫；
                // 未装 Filza 时与原来一样静默无事，未锁时不弹人脸。
                // 3.8.583（L114）：sharedModel.apps 是 @Published，
                // 裸 Task 里直读是 L70/L76 同款漏网（那两轮修了恢
                // 复/清缓存/定时三路，这里漏了）；先回主线程取
                // Filza 的模型，bundleIdentifier() 的 _info 读也
                // 在同一跳里，后面流程不动。
                // 3.8.560（L258）：同款——Filza 被隐藏时只扫 apps 找不到模型，
                // guard 直接 return、点了没反应；与上面按钮判定同口径，含 hiddenApps。
                guard let filza = await MainActor.run(body: { (sharedModel.apps + sharedModel.hiddenApps).first(where: { $0.appInfo.bundleIdentifier() == "com.tigisoftware.Filza" }) }) else { return }
                guard await filza.czfAuthenticateIfLocked() else { return }
                try await filza.runApp(urlStr: launchURLStr)
            } catch {
                // 3.8.527（L54）：裸 Task 里 @State 回主线程再写。
                // 3.8.546（L178）：启动失败是错误，别走成功弹窗——原来
                // successInfo + successShow 弹出来标题是“成功”，
                // 正文却是一条系统原样报错（v214 同款误导，已在
                // 恢复回执里修过一次）；改走 errorInfo/errorShow。
                await MainActor.run {
                    errorInfo = error.localizedDescription
                    errorShow = true
                }
            }
        }
    }

    /// v216：在文件 App 里打开一个备份文件夹（恢复后“无可恢复
    /// 数据”时核对用）。本 App 文稿内的备份走 shareddocuments://
    /// 深链（能定位到 Backups/<名>）；外部文件夹（iCloud 等）
    /// 不在文稿内、shareddocuments 到不了，改直接开 file://
    ///（文件 App 对 File Provider 位置一般能接住）；接不住时
    /// 不报错——报告里已有文件夹名，用户可在文件 App 里手动找。
    /// 注意：本函数不读文件夹内容，只拼 URL，不触发 iCloud 下载。
    func openFolderInFiles(_ folder: URL) {
        let fm = FileManager.default
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first,
           folder.path.hasPrefix(docs.path + "/") {
            let rel = String(folder.path.dropFirst(docs.path.count + 1))
            if let encoded = rel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
               let url = URL(string: "shareddocuments://" + encoded) {
                UIApplication.shared.open(url)
                return
            }
        }
        UIApplication.shared.open(folder)
    }
    
    /// 读一个备份文件夹的 manifest（读不到/格式不对返回 nil；
    /// 调用方一律按“无 manifest”处理，不抛错）。
    static func manifestInfo(of folderURL: URL) -> (displayName: String, bundleID: String, dataUUID: String, scope: String, backupDate: String)? {
        guard let data = try? Data(contentsOf: folderURL.appendingPathComponent("manifest.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return nil }
        return (json["displayName"] ?? "", json["bundleIdentifier"] ?? "", json["dataUUID"] ?? "", json["scope"] ?? "", json["backupDate"] ?? "")
    }

    /// 选页文案用的 manifest：只读已下载到本机的。iCloud 外部备份的
    /// manifest 没下完时返回 nil、调用方回落文件夹名——绝不在主线程
    /// 为了一行文案触发隐式下载（Data(contentsOf:) 会同步堵住主线程，
    /// 点恢复就卡死，用户 13:09 报）。previewItem（:5997）同款守卫。
    static func czfDownloadedManifestInfo(of folderURL: URL) -> (displayName: String, bundleID: String, dataUUID: String, scope: String, backupDate: String)? {
        let manifestURL = folderURL.appendingPathComponent("manifest.json")
        let underExternal: Bool = {
            guard let extURL = Self.externalBackupFolderURL() else { return false }
            return folderURL.path.hasPrefix(extURL.path + "/")
        }()
        guard Self.isFileDownloaded(manifestURL, underExternal: underExternal) else { return nil }
        return Self.manifestInfo(of: folderURL)
    }

    // 3.8.281：锁定备份——锁了的备份文件夹不参与覆盖（备份时跳过，
    // 删除要先解锁）。锁存在 UserDefaults 里、按文件夹名记（本地
    // 与 iCloud 同名文件夹共用一把锁；备份文件夹本身不改格式，
    // 恢复流程不受影响）。
    static let lockedBackupsKey = "CZFLockedBackups"
    static func isBackupLocked(_ folderName: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: lockedBackupsKey) ?? []).contains(folderName)
    }
    // 3.8.565（L318-1）：集合里有没有已锁定的备份（doBackupScope
    // 的人脸 gate 用；定时备份不用——无人值守弹不了人脸）。
    static func czfHasLockedBackup(in apps: [LCAppModel]) -> Bool {
        let fm = FileManager.default
        guard let docsURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
        let backupRoot = docsURL.appendingPathComponent("Backups")
        return apps.contains { Self.isBackupLocked(Self.backupFolderName(for: $0, backupRoot: backupRoot, fm: fm)) }
    }
    static func setBackupLocked(_ folderName: String, locked: Bool) {
        var names = UserDefaults.standard.stringArray(forKey: lockedBackupsKey) ?? []
        if locked {
            if !names.contains(folderName) { names.append(folderName) }
        } else {
            names.removeAll { $0 == folderName }
        }
        UserDefaults.standard.set(names, forKey: lockedBackupsKey)
    }
    static func lockedBackupNameSet() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: lockedBackupsKey) ?? [])
    }
    // 3.8.281：今天已备过登录态没（批量备份跳过重复用）：本地
    // 备份 manifest 的 scope 是 login 且 backupDate 是今天。
    static func isLoginBackupCurrentToday(app: LCAppModel, backupRoot: URL, fm: FileManager) -> Bool {
        let folderName = Self.backupFolderName(for: app, backupRoot: backupRoot, fm: fm)
        guard let info = Self.manifestInfo(of: backupRoot.appendingPathComponent(folderName)) else { return false }
        guard info.scope == "login" else { return false }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return info.backupDate.hasPrefix(fmt.string(from: Date()))
    }

    /// 3.8.543（L73）：后台队列读 App 显示名（displayName/
    /// bundleIdentifier 是 _info 读；备份 GCD 块里的进度文案/
    /// 失败清单/日志用）。主线程直读、后台经 main.sync
    /// （L70 同款，isMainThread 防自死锁）。
    static func czfAppDisplayName(for app: LCAppModel) -> String {
        if Thread.isMainThread {
            return app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? "Unknown"
        }
        return DispatchQueue.main.sync {
            app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? "Unknown"
        }
    }

    /// v216：多开实例的备份文件夹名。同款多开（同显示名、不同
    /// dataUUID）以前都写 Backups/<显示名>，后备的把先备的整
    /// 文件夹删掉重写——同款两个实例只能留一个备份。规则：
    /// 1. 备份根里已有文件夹的 manifest dataUUID 对上本实例
    ///    → 沿用那个名（新旧命名都认，不改名、不另起）；
    /// 2. 老备份没有 dataUUID 时：同名 + 同 bid + 同显示名
    ///    → 沿用旧名（区分不出来，宁可沿用不另起）；
    /// 3. 平名已被别的实例占 → 新备份用“显示名（dataUUID 前 8 位）”
    ///    后缀（dataUUID 为空时退第一容器文件夹名前 8 位，
    ///    再没有退“2”——已装 App 一定有容器，基本走不到）；
    /// 4. 否则用平名。老备份文件夹本身永远不改名（只对新备份
    ///    生效），恢复时新旧两种命名都要认（见恢复匹配的
    ///    dataUUID 优先分支）。
    static func backupFolderName(for app: LCAppModel, backupRoot: URL, fm: FileManager) -> String {
        // 3.8.543（L73）：模型读回主线程取快照（displayName/
        // bundleIdentifier/dataUUID 是 _info 读，installedUUIDs
        // 读 @Published apps/hiddenApps、firstFolder 读 @Published
        // uiContainers；本函数被四路备份的后台队列直接调，见
        // backupOneAppSync 注释）；磁盘枚举仍在调用方线程。
        // 主线程直读、后台经 main.sync（L70 同款，isMainThread
        // 防自死锁）。
        let (base, myUUID, myBid, installedUUIDs, firstFolder): (String, String, String, Set<String>, String) = {
            let read = {
                (app.appInfo.displayName() ?? app.appInfo.bundleIdentifier() ?? "Unknown",
                 app.appInfo.dataUUID ?? "",
                 app.appInfo.bundleIdentifier() ?? "",
                 Set((DataManager.shared.model.apps + DataManager.shared.model.hiddenApps).compactMap { $0.appInfo.dataUUID }),
                 app.uiContainers.first?.folderName ?? "")
            }
            if Thread.isMainThread { return read() }
            return DispatchQueue.main.sync(execute: read)
        }()
        guard let folders = try? fm.contentsOfDirectory(at: backupRoot, includingPropertiesForKeys: nil) else { return base }
        let dirs = folders.filter { !$0.lastPathComponent.hasPrefix(".") && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        // 1. 同实例已有文件夹：dataUUID 对上就沿用
        if !myUUID.isEmpty {
            for folder in dirs where manifestInfo(of: folder)?.dataUUID == myUUID {
                return folder.lastPathComponent
            }
        }
        // 1b. 孤儿文件夹认领（3.8.281）：重装会换 dataUUID，规则 1
        // 认不出旧文件夹、规则 3 就会另起带后缀的新文件夹，越备
        // 越多。旧文件夹同名 + 同 bundleID、且它的 dataUUID 已
        // 不属于任何在装 App（多开兄弟的 dataUUID 还在装，绝不
        // 动，各备各的）→ 沿用旧文件夹名，下次备份写新 manifest
        // 时 dataUUID 自然更新成新的。已锁定的不认领；孤儿有
        // 多个时认备份日期最新的那个。
        do {
            var orphanCandidates: [(name: String, date: String)] = []
            for folder in dirs {
                let name = folder.lastPathComponent
                guard let info = manifestInfo(of: folder),
                      info.bundleID == myBid, info.displayName == base,
                      !info.dataUUID.isEmpty, info.dataUUID != myUUID,
                      !installedUUIDs.contains(info.dataUUID),
                      !Self.isBackupLocked(name) else { continue }
                orphanCandidates.append((name, info.backupDate))
            }
            if let best = orphanCandidates.sorted(by: { $0.date > $1.date }).first {
                return best.name
            }
        }
        // 2. 老备份无 dataUUID 时的同实例认法
        for folder in dirs where folder.lastPathComponent == base {
            if let info = manifestInfo(of: folder), info.bundleID == myBid && info.displayName == base && (info.dataUUID.isEmpty || myUUID.isEmpty) {
                return base
            }
        }
        // 3. 平名已被占 → 实例后缀
        if dirs.contains(where: { $0.lastPathComponent == base }) {
            let short: String
            if !myUUID.isEmpty {
                short = String(myUUID.prefix(8))
            } else if !firstFolder.isEmpty {
                short = String(firstFolder.prefix(8))
            } else {
                short = "2"
            }
            return "\(base)（\(short)）"
        }
        return base
    }

    /// 一个文件是否已下载到本机（v216 预览用）：本地备份恒为
    /// 已下载；iCloud 源按 ubiquitousItemDownloadingStatus 判，
    /// 读不到状态按已下载处理（与 waitForUbiquitousDownload 语义一致，
    /// 不卡住）。本函数只读元数据，不触发下载。
    /// 3.8.722（B-3）：判据与安装路 czfEnsureFileDownloaded 对齐——
    /// 原来只认 .current，.downloaded（本地副本完整，只是不是最新
    /// 云端版）也被判未下载：两处 15 秒等待循环（自动/批量恢复）里
    /// 第一个卡住的 manifest 就把共用预算烧光，后面所有外部备份
    /// 文件夹全跳过；角标类只读调用点（backupScope/
    /// backupKeychainHealth/czfDownloadedManifestInfo）上 .downloaded
    /// 的本地副本本来就可读，Data(contentsOf:) 不会触发下载，语义
    /// 仍成立。
    static func isFileDownloaded(_ url: URL, underExternal: Bool) -> Bool {
        guard underExternal else { return true }
        guard let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey]) else { return true }
        return values.ubiquitousItemDownloadingStatus == .current ||
            (values.ubiquitousItemDownloadingStatus == .downloaded && values.ubiquitousItemIsDownloading != true)
    }

    /// v216：恢复前备份清单预览。单个 App 文件夹（有 manifest）
    /// 返回 1 项；时间戳文件夹（无 manifest）返回其下每个子文件
    /// 夹各 1 项（无 manifest 的子夹也列，范围标“未知”，与恢复
    /// 时把它当 App 文件夹处理的行为一致）。只读元数据 + 已下载
    /// 文件内容，绝不触发 iCloud 下载；未同步的钥匙串只标
    /// “未同步”，不给假数字。
    /// 登录态预览会话文件数：整树枚举放 detached（只传目录值、
    /// 只回计数值，不碰模型/@State）。原来在点行主线程同步跑，
    /// 大容器几万文件时 resourceValues 逐个取是秒级长堵；v223
    /// 没动预览，登录恢复点行先卡在这里、再看门狗杀进程
    /// （卡 + 闪退）。逻辑与原来一字不差：跳过目录、100000
    /// 封顶、skipsHiddenFiles。
    static func sessionFileCount(dirs: [URL]) async -> Int {
        await Task.detached {
            let fm = FileManager.default
            var count = 0
            for dir in dirs {
                if let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                    for case let file as URL in enumerator {
                        if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
                        count += 1
                        if count > 100000 { break }
                    }
                }
                if count > 100000 { break }
            }
            return count
        }.value
    }

    static func previewItems(for folderURL: URL) async -> [BackupPreviewItem] {
        let fm = FileManager.default
        let underExternal: Bool = {
            guard let extURL = externalBackupFolderURL() else { return false }
            return folderURL.path.hasPrefix(extURL.path + "/")
        }()
        if fm.fileExists(atPath: folderURL.appendingPathComponent("manifest.json").path) {
            return [await previewItem(for: folderURL, fm: fm, underExternal: underExternal)]
        }
        guard let children = try? fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil) else { return [] }
        // 顺序 await 保序：原来 map 顺序即展示顺序，并行会乱序。
        var out: [BackupPreviewItem] = []
        for child in children.filter({ !$0.lastPathComponent.hasPrefix(".") && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true })
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            out.append(await previewItem(for: child, fm: fm, underExternal: underExternal))
        }
        return out
    }

    static func previewItem(for folderURL: URL, fm: FileManager, underExternal: Bool) async -> BackupPreviewItem {
        // 预览跑在点按的主线程：iCloud 源的 manifest 没下载到
        // 本机时直接 Data(contentsOf:) 会触发隐式下载、卡住
        // 界面——先看下载状态，未同步时按“无 manifest”处理
        // （范围标未知、日期空），绝不为了一次预览去拉下载。
        let manifestURL = folderURL.appendingPathComponent("manifest.json")
        let info = isFileDownloaded(manifestURL, underExternal: underExternal) ? manifestInfo(of: folderURL) : nil
        let children = (try? fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil)) ?? []
        // 与 restoreOneApp 的 containerFolders 同口径
        let containerCount = children.filter { $0.lastPathComponent != "manifest.json" && !$0.lastPathComponent.hasSuffix(".app") && $0.lastPathComponent != "AppGroup" && $0.lastPathComponent != "Keychain" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.count
        let hasAppBundle = children.contains { $0.lastPathComponent.hasSuffix(".app") }
        // 钥匙串：目录不存在 = 无快照；存在则只数已下载的 plist，
        // 有任何一个未下载就标未同步（数是已下载部分的合计，
        // 展示时带“部分未同步”，不冒充总数）。
        var keychainCount: Int? = nil
        var keychainSynced = true
        let keychainDir = folderURL.appendingPathComponent("Keychain")
        if (try? keychainDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
           let plists = try? fm.contentsOfDirectory(at: keychainDir, includingPropertiesForKeys: nil).filter({ $0.pathExtension == "plist" }) {
            var sum = 0
            for plist in plists {
                if isFileDownloaded(plist, underExternal: underExternal) {
                    if let data = try? Data(contentsOf: plist),
                       let items = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] {
                        sum += items.count
                    }
                } else {
                    keychainSynced = false
                }
            }
            keychainCount = sum
        }
        // 会话文件只对登录态档计数（完整档的会话文件在整容器里，
        // 不单数）：递归数容器顶层条目下的文件，100001 封顶。
        // 整树枚举放 detached（见 sessionFileCount 注释）：原来
        // 在点行主线程同步跑，大容器几万文件时是秒级长堵。
        var sessionFileCount: Int? = nil
        if info?.scope == "login" {
            let containerDirs = children.filter { $0.lastPathComponent != "manifest.json" && !$0.lastPathComponent.hasSuffix(".app") && $0.lastPathComponent != "AppGroup" && $0.lastPathComponent != "Keychain" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            sessionFileCount = await Self.sessionFileCount(dirs: containerDirs)
        }
        return BackupPreviewItem(
            folderName: folderURL.lastPathComponent,
            displayName: (info?.displayName.isEmpty == false ? info!.displayName : folderURL.lastPathComponent),
            scope: info?.scope ?? "",
            backupDate: info?.backupDate ?? "",
            containerCount: containerCount,
            keychainCount: keychainCount,
            keychainSynced: keychainSynced,
            sessionFileCount: sessionFileCount,
            hasAppBundle: hasAppBundle
        )
    }

    /// 多开实例键：多开同款共用 Bundle ID，拿 bid 当选择键会
    /// 选一个带另一个（Muse/Muse5 实证）。实例身份 = 数据
    /// 文件夹名 dataUUID（每实例各一个，改名不动它）；没
    /// dataUUID 的（默认容器）退到 bid + 显示名（多开建时强制
    /// 不同名，撞不上）。键带 uuid:/bid: 前缀，两类永不串。
    static func instanceKey(for app: LCAppModel) -> String {
        if let uuid = app.appInfo.dataUUID, !uuid.isEmpty {
            return "uuid:" + uuid
        }
        return "bid:" + (app.appInfo.bundleIdentifier() ?? "") + "#" + (app.appInfo.displayName() ?? "")
    }

    /// 备份文件夹名里的实例后缀“（xxxxxxxx）”：backupFolderName 规则 3
    /// 拼的是 dataUUID 前 8 位（无 dataUUID 时退到容器文件夹名前 8 位）。
    /// 文件夹名形如“muse（a1b2c3d4）”时返回 a1b2c3d4，没有后缀返回 nil。
    /// 3.8.548（L78）：只认 8 位十六进制才算后缀——显示名本身尾巴带
    /// “（...）”的 App（“微信（国际版）”之类）文件夹名也以“）”结尾，
    /// 旧写法见“）”就认，会拿“国际版”去对 UUID 前缀、恢复缺失实例
    /// 的预设分身名也会被截成“微信”；规则 3 只拼得出 8 位十六进制
    /// （“2”兜底基本走不到，见 backupFolderName 注释）。
    private static func czfIsInstanceSuffix(_ s: String) -> Bool {
        guard s.count == 8 else { return false }
        return s.allSatisfy { $0.isHexDigit }
    }

    static func czfInstanceSuffix(fromFolderName name: String) -> String? {
        guard name.hasSuffix("）"),
              let openRange = name.range(of: "（", options: .backwards) else { return nil }
        let suffix = String(name[openRange.upperBound..<name.index(before: name.endIndex)])
        guard czfIsInstanceSuffix(suffix) else { return nil }
        return suffix
    }

    /// 去掉文件夹名尾巴的实例后缀“（xxxxxxxx）”，剩显示名本身。
    /// 恢复缺失实例时预设自定义名用：传“muse8（a1b2c3d4）”会把
    /// 实例建歪成带后缀的名字，须先剥掉。3.8.548（L78）：只剥
    /// 8 位十六进制后缀（见 czfIsInstanceSuffix），显示名自带
    /// “（...）”的原样保留，不再截断。
    static func czfStripInstanceSuffix(from name: String) -> String {
        guard name.hasSuffix("）"),
              let openRange = name.range(of: "（", options: .backwards),
              czfIsInstanceSuffix(String(name[openRange.upperBound..<name.index(before: name.endIndex)])) else { return name }
        return String(name[..<openRange.lowerBound])
    }

    /// 定时备份旧存 bid 升实例键：老版本存的是 bid，新键是
    /// 实例键；直接比对会全丢（定时备份悄悄备 0 个）。已是
    /// 实例键的原样留；是 bid 的展开成该 bid 全部现实例
    /// （老语义就是“这个 App 全选”，展开后行为不变）；
    /// 两头都对不上的（已删 App）丢掉。只做内存换算，不写
    /// 回（下次用户保存定时设置时自然落成新格式）。
    static func migratedScheduleIDs(from stored: [String], apps: [LCAppModel]) -> Set<String> {
        var out = Set<String>()
        let keys = apps.map { Self.instanceKey(for: $0) }
        for id in stored {
            if keys.contains(id) {
                out.insert(id)
            } else {
                for app in apps where (app.appInfo.bundleIdentifier() ?? "") == id {
                    out.insert(Self.instanceKey(for: app))
                }
            }
        }
        return out
    }

    func loadScheduleSettings() {
        let defaults = UserDefaults.standard
        // 3.8.504（L26）：记下这次载入时列表是不是空的（见上面标记）。
        czfScheduleLoadedWhileAppsEmpty = (sharedModel.apps + sharedModel.hiddenApps).isEmpty
        scheduleEnabled = defaults.bool(forKey: "LCScheduleBackupEnabled")
        scheduleHour = defaults.integer(forKey: "LCScheduleBackupHour")
        scheduleMinute = defaults.integer(forKey: "LCScheduleBackupMinute")
        if let ids = defaults.stringArray(forKey: "LCScheduleBackupAppIDs") {
            scheduleSelectedIDs = Self.migratedScheduleIDs(from: ids, apps: sharedModel.apps + sharedModel.hiddenApps)
        }
        scheduleKeychainOnly = defaults.bool(forKey: "LCScheduleBackupKeychainOnly")
        // 默认 3:00
        if defaults.object(forKey: "LCScheduleBackupHour") == nil {
            scheduleHour = 3
            scheduleMinute = 0
            // 3.8.355：默认时间写回 UserDefaults——之前只改内存
            // 不落盘；用户开页点“保存”前若已开着定时备份，
            // runScheduledBackupIfDue 读到的是缺键的 0:00，
            // 当天任何时间都算“已到设定时间”，一开主界面就
            // 立刻静默备一次（用户原话“没设时间会立刻跑”）。
            // 现在缺键就地写回 3:00，静默判断与界面显示一致。
            defaults.set(scheduleHour, forKey: "LCScheduleBackupHour")
            defaults.set(scheduleMinute, forKey: "LCScheduleBackupMinute")
        }
    }
    
    func saveScheduleSettings() {
        let defaults = UserDefaults.standard
        defaults.set(scheduleEnabled, forKey: "LCScheduleBackupEnabled")
        defaults.set(scheduleHour, forKey: "LCScheduleBackupHour")
        defaults.set(scheduleMinute, forKey: "LCScheduleBackupMinute")
        // 3.8.503（L25）：冷启动扫描还没完时 App 列表是空的，
        // loadScheduleSettings 会把 scheduleSelectedIDs 换算成
        // 空集——这时点“保存”会把用户原来选好的 App 全写没，
        // 定时备份从此悄悄备 0 个（3.8.355 同款冷启动竞态）。
        // 列表为空时用户根本没法改选择，不写这一键、保留旧值；
        // 列表非空时空集就是用户真的全取消，照常写。
        // 3.8.504（L26）：载入时列表是空的、保存时列表已非空——
        // 内存里的空集是冷启动换算出来的，不是用户全取消，同样
        // 不写（用户点过勾选时标记已清，不影响正常保存）。
        if !(sharedModel.apps + sharedModel.hiddenApps).isEmpty && !czfScheduleLoadedWhileAppsEmpty {
            defaults.set(Array(scheduleSelectedIDs), forKey: "LCScheduleBackupAppIDs")
        }
        defaults.set(scheduleKeychainOnly, forKey: "LCScheduleBackupKeychainOnly")
        defaults.synchronize()
    }
    
    func saveCacheScheduleSettings() {
        let defaults = UserDefaults.standard
        defaults.set(cacheScheduleEnabled, forKey: "LCScheduleCacheEnabled")
        defaults.set(cacheScheduleHour, forKey: "LCScheduleCacheHour")
        defaults.set(cacheScheduleMinute, forKey: "LCScheduleCacheMinute")
        defaults.synchronize()
    }
    
    func checkAndRunScheduledCache() async {
        await Self.runScheduledCacheIfDue()
    }

    /// 定时清理缓存的静默核心（静态：打开 LiveContainer 主界面
    /// 时也要能触发，不再只等数据管理页打开——原触发点是审计
    /// 查出的缺陷）。判断口径与原实例版一致：启用 + 今天没清
    /// 过 + 已到设定时间 → 清一遍图标缓存并记日期
    static func runScheduledCacheIfDue() async {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "LCScheduleCacheEnabled") else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        let today = formatter.string(from: Date())
        if defaults.string(forKey: "LCScheduleCacheLastDate") == today { return }
        // 3.8.355：与定时备份同款缺键兜底——没设过时间按默认
        // 3:00 算，不按 0:00，否则开主界面当天立刻清一次。
        let hour = defaults.object(forKey: "LCScheduleCacheHour") == nil ? 3 : defaults.integer(forKey: "LCScheduleCacheHour")
        let minute = defaults.object(forKey: "LCScheduleCacheMinute") == nil ? 0 : defaults.integer(forKey: "LCScheduleCacheMinute")
        let now = Date()
        let cal = Calendar.current
        if cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now) < hour * 60 + minute { return }
        // 隐藏 App 也清：原来只扫 apps，隐藏 App 的图标缓存
        // 永远不清，手动清理与定时清理都漏。
        // 冷启动空跑不记日期：冷启动扫描还没完成时 model.apps
        // 是空的，循环一次没清也照常记了今天，当天就再也不会
        // 清（定时备份同款是选空直接 return 不记日期；这里原来
        // 无条件记）。零 App 的用户每次打开都重查一次，无害。
        // 3.8.546（L76）：本函数三路触发全是裸 Task（LCTabView onAppear/scenePhase.active、数据管理页 onAppear），不在主 actor 上；model.apps/hiddenApps 是 @Published，离主线程读是 L70 同款漏网（L70 只修了恢复/清理四处）。先回主线程取快照，清缓存本身仍在外面做。
        let appsToClear = await MainActor.run { DataManager.shared.model.apps + DataManager.shared.model.hiddenApps }
        guard !appsToClear.isEmpty else { return }
        for app in appsToClear {
            app.appInfo.clearIconCache()
        }
        defaults.set(today, forKey: "LCScheduleCacheLastDate")
    }

    func checkAndRunScheduledBackup() async {
        await Self.runScheduledBackupIfDue()
    }

    /// 定时备份在途守卫：LCTabView 冷启动时 onAppear 与 scenePhase
    /// .active 各触发一次、数据管理页 onAppear 是第三路；三路几乎
    /// 同时进时日期只在备完后才记，三路都会通过日期检查、同时备
    /// 同一批 App 写同一个备份文件夹（两份备份互相覆盖、文件写一半
    /// 被另一份顶掉）。先到的跑，后到的直接返回。
    private static let scheduledBackupLock = NSLock()
    private static var scheduledBackupRunning = false

    /// 定时备份的静默核心（静态：同上，主界面打开即查）。判断
    /// 口径：启用 + 选了 App + 今天没备过 + 已到设定时间 →
    /// 按设定范围（完整/登录态）在后台静默备完才记日期，全
    /// 失败不记、等下次打开重试。原来走 backupApps 会弹"备
    /// 份完成"窗，定时触发不弹窗更合适
    static func runScheduledBackupIfDue() async {
        scheduledBackupLock.lock()
        guard !scheduledBackupRunning else { scheduledBackupLock.unlock(); return }
        scheduledBackupRunning = true
        scheduledBackupLock.unlock()
        defer {
            scheduledBackupLock.lock()
            scheduledBackupRunning = false
            scheduledBackupLock.unlock()
        }
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "LCScheduleBackupEnabled") else { return }
        guard let ids = defaults.stringArray(forKey: "LCScheduleBackupAppIDs"), !ids.isEmpty else { return }
        // 3.8.355：没设过时间时按默认 3:00 算，不按 0:00——
        // integer 缺键回 0，0:00 意味着“任何时间都已到”，
        // 定时备份会在开主界面当天立刻跑一次。loadScheduleSettings
        // 已补写回，但旧机/旧档可能仍缺键，这里再兜一道。
        let hour = defaults.object(forKey: "LCScheduleBackupHour") == nil ? 3 : defaults.integer(forKey: "LCScheduleBackupHour")
        let minute = defaults.object(forKey: "LCScheduleBackupMinute") == nil ? 0 : defaults.integer(forKey: "LCScheduleBackupMinute")
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyyMMdd"
        let today = dateFormatter.string(from: Date())
        if defaults.string(forKey: "LCScheduleBackupLastDate") == today { return }
        let calendar = Calendar.current
        let now = Date()
        if calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now) < hour * 60 + minute { return }
        let loginOnly = defaults.bool(forKey: "LCScheduleBackupKeychainOnly")
        // 3.8.546（L76）：同 runScheduledCacheIfDue——三路触发全是裸 Task；model.apps/hiddenApps 是 @Published，instanceKey/migratedScheduleIDs 还逐个读 _info（dataUUID/bundleIdentifier/displayName）；选 App 整段回主线程一次算完，备份循环仍在外面。
        let selected = await MainActor.run {
            let all = DataManager.shared.model.apps + DataManager.shared.model.hiddenApps
            let migrated = Self.migratedScheduleIDs(from: ids, apps: all)
            return all.filter { migrated.contains(Self.instanceKey(for: $0)) }
        }
        guard !selected.isEmpty else { return }
        // 3.8.503（L25）：先刷快照前，先把“本轮一定会跳过”的 App
        // 摘掉——登录态备份时已有完整备份的 App 在下面循环里直接
        // continue、不备，但 refreshKeychainSnapshot 会先关掉它
        // 的客窗口（还要等 dump，最多 5 秒）：用户正在用的客 App
        // 会被悄悄关掉，备份却一个字节都没做。只摘刷新循环，循环
        // 里的跳过判定不动（仍是备份决策的唯一口径；两处之间若有
        // 手动备份改了状态，循环里会重新判定，最多白关一次窗口，
        // 与现在一致）。非登录态备份不跳过任何 App，照旧全刷。
        let fmForFilter = FileManager.default
        // 锁了的备份定时也不备（无人值守弹不了人脸）：先摘掉，
        // 别为它关客窗口。3.8.565（L318-1）：锁定跳过不再算
        // 结算（见下面 skippedLockedCount），并以“X 个已锁定
        // 未备”记进 LCScheduleBackupLastFailure，设置页定时
        // 备份区直接显示——原来算结算且不留痕，锁定的 App
        // 永远不再被定时备，用户也不知道。
        let filterRoot = fmForFilter.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("Backups")
        func czfScheduledSkippedLocked(_ app: LCAppModel) -> Bool {
            guard let backupRoot = filterRoot else { return false }
            return Self.isBackupLocked(Self.backupFolderName(for: app, backupRoot: backupRoot, fm: fmForFilter))
        }
        let toRefresh: [LCAppModel]
        if loginOnly, let backupRoot = filterRoot {
            toRefresh = selected.filter { !czfScheduledSkippedLocked($0) && !Self.hasExistingFullBackup(for: $0, backupRoot: backupRoot, fm: fmForFilter) }
        } else {
            toRefresh = selected.filter { !czfScheduledSkippedLocked($0) }
        }
        // 3.8.374：定时备份同样先刷快照，别读旧 dump
        // 3.8.582（BKP-1）：刷新结果按实例记下来（下面循环按
        // selected 跑，toRefresh 是它的子集，按下标对不上），
        // 过期快照写进 manifest + 失败记录里留痕。
        var scheduledRefresh: [ObjectIdentifier: CZFKeychainSnapshotRefresh] = [:]
        for app in toRefresh {
            scheduledRefresh[ObjectIdentifier(app)] = await Self.refreshKeychainSnapshot(for: app)
        }
        let (didBackup, hadFailure): (Bool, Bool) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let fm = FileManager.default
                var backedUpFolderNames: [String] = []
                // 3.8.283 跳过已有完整备份的登录态档：跳过也要记数，
                // 全跳过且无失败时当天同样算结算（原来只看有没有备
                // 上，永不结算，每次进页都重跑、还关客 App 窗口）。
                var skippedFullCount = 0
                // 锁了的备份定时也不备（显式备份过人脸才备）：
                // backupOneAppSyncLocked 会直接抛“备份已锁定”，
                // 下面循环里记 skippedLockedCount、不算结算。
                var skippedLockedCount = 0
                // 3.8.582（BKP-1）：快照过期的 App（下面循环里只记
                // 真备上的，失败记录里留痕）。
                var staleSnapshotNames: [String] = []
                // 3.8.306：定时备份失败别静默——原来失败用 try?
                // 吞掉，整批全失败也不留痕、第二天照常重试，
                // 用户根本不知道没备上。失败的 App 记下来，
                // 写进 LCScheduleBackupLastFailure，设置页定时
                // 备份区直接显示出来。
                var failedNames: [String] = []
                // B-2：单 App 里个别文件拷失败不抛错、也算“成功”，
                // 原来只取 folderName、失败数直接丢了；按 App 记
                // 下来，和整 App 失败一起写进上次失败记录。
                var copyFailedNames: [String] = []
                if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
                    let backupRoot = docs.appendingPathComponent("Backups")
                    try? fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
                    for app in selected {
                        // 锁了的备份不覆盖（显式备份过人脸才备，定时
                        // 弹不了人脸故跳过；上面 toRefresh 已摘，这
                        // 里是兜底——两处之间若有手动备份改了状态，
                        // 循环里重新判定）。
                        if Self.isBackupLocked(Self.backupFolderName(for: app, backupRoot: backupRoot, fm: fm)) {
                            skippedLockedCount += 1
                            continue
                        }
                        // 3.8.283：定时登录态不覆盖完整备份——完整备份里
                        // 已有登录态，登录态档盖上去只丢数据不赚东西；
                        // 跳过（不记成功），想更新它就手动备一次
                        //（弹窗会警告）。只查已有完整备份的 App，
                        // 没备份的照常备。
                        if loginOnly && Self.hasExistingFullBackup(for: app, backupRoot: backupRoot, fm: fm) {
                            skippedFullCount += 1
                            continue
                        }
                        // v216：同步按返回的实际文件夹名（多开后缀名
                        // ≠ 显示名），不按显示名猜
                        do {
                            let one = try Self.backupOneAppSync(app, backupRoot: backupRoot, fm: fm, loginOnly: loginOnly, keychainSnapshotStale: scheduledRefresh[ObjectIdentifier(app)] == .stale)
                            backedUpFolderNames.append(one.folderName)
                            // 3.8.582（BKP-1）：真备上的过期快照记下来，
                            // 失败记录里留痕（见下面 failureParts）。
                            if scheduledRefresh[ObjectIdentifier(app)] == .stale {
                                staleSnapshotNames.append(Self.czfAppDisplayName(for: app))
                            }
                            if one.loginFailed > 0 {
                                copyFailedNames.append("\(Self.czfAppDisplayName(for: app))（\(one.loginFailed) 个文件复制失败）")
                            }
                        } catch {
                            failedNames.append(Self.czfAppDisplayName(for: app))
                        }
                    }
                    if !backedUpFolderNames.isEmpty {
                        copyFailedNames.append(contentsOf: Self.syncBackupsToExternalFolder(appNames: backedUpFolderNames, backupRoot: backupRoot))
                        Self.writeCZFSettingsBackupDebounced()
                    }
                    if !failedNames.isEmpty || !copyFailedNames.isEmpty || skippedLockedCount > 0 || !staleSnapshotNames.isEmpty {
                        let fmt = DateFormatter()
                        fmt.dateFormat = "MM月d日 HH:mm"
                        let when = fmt.string(from: Date())
                        var failureParts: [String] = []
                        if !failedNames.isEmpty {
                            // L146-1：“等”后面是余数，不是总数。
                            let names = failedNames.prefix(3).joined(separator: "、") + (failedNames.count > 3 ? "等 \(failedNames.count - 3) 个" : "")
                            failureParts.append("\(names)备份失败")
                        }
                        if !copyFailedNames.isEmpty {
                            // L146-1：“等”后面是余数，不是总数。
                            let names = copyFailedNames.prefix(3).joined(separator: "、") + (copyFailedNames.count > 3 ? "等 \(copyFailedNames.count - 3) 个" : "")
                            failureParts.append("\(names)有文件复制失败")
                        }
                        // 3.8.565（L318-1）：锁定跳过也留痕——原来只在
                        // 有失败时才写记录，锁定跳过永远不留痕。
                        if skippedLockedCount > 0 {
                            failureParts.append("\(skippedLockedCount) 个已锁定未备份（定时备份跳过锁定备份，手动备份时过人脸即可备份）")
                        }
                        // 3.8.582（BKP-1）：过期快照也留痕——备份本身
                        // 成了，但钥匙串是旧令牌；记录挂着，直到某轮
                        // 备出新快照（hadFailure 含它，见下面 resume）。
                        if !staleSnapshotNames.isEmpty {
                            // L146-1：“等”后面是余数，不是总数。
                            let names = staleSnapshotNames.prefix(3).joined(separator: "、") + (staleSnapshotNames.count > 3 ? "等 \(staleSnapshotNames.count - 3) 个" : "")
                            failureParts.append("\(names)钥匙串快照过期（备份时未刷新到新快照，恢复会用旧令牌）")
                        }
                        UserDefaults.standard.set("\(when)：\(failureParts.joined(separator: "；"))", forKey: "LCScheduleBackupLastFailure")
                        UserDefaults.standard.synchronize()
                        // 3.8.668（F-2）：失败记录写入处同位置推一条本地
                        // 通知——只报失败（本 if 条件即 hadFailure 口径），
                        // 成功/全跳过不发；正文复用已拼好的 failureParts。
                        Self.czfNotifyScheduleBackupFailed(failureText: failureParts.joined(separator: "；"))
                    }
                }
                // 全跳过且无失败时当天同样算结算（见上面 skippedFullCount），
                // 真失败时不结算，第二天照常重试。3.8.565（L318-1）：
                // 锁定跳过不再计入结算——锁定的 App 定时永远备不上，
                // 算结算等于把它永久漏掉；不结算则第二天照常重试，
                // 失败记录里那行“X 个已锁定未备”也一直挂着提醒。
                // 失败记录有锁定跳过时也不清（hadFailure 含它），
                // 直到某轮不再跳过锁定项（解锁或取消定时勾选）。
                continuation.resume(returning: (!backedUpFolderNames.isEmpty || (failedNames.isEmpty && skippedFullCount == selected.count && skippedLockedCount == 0), !failedNames.isEmpty || !copyFailedNames.isEmpty || skippedLockedCount > 0 || !staleSnapshotNames.isEmpty))
            }
        }
        if didBackup {
            defaults.set(today, forKey: "LCScheduleBackupLastDate")
            // 3.8.487：上次失败记录要清——原来只写不删，一次失败后
            // 设置页的红字警告永远挂着，哪怕之后天天备成功。零失败
            // 才清；本轮有失败时上面刚写了新记录，别动它。
            if !hadFailure {
                defaults.removeObject(forKey: "LCScheduleBackupLastFailure")
            }
            defaults.synchronize()
        }
    }
    
    func clearIconCache() async {
        // 隐藏 App 也清（同 runScheduledCacheIfDue 的漏项）。
        // 3.8.546（L76）：本函数从按钮的裸 Task 调来（:1025），sharedModel.apps/hiddenApps 是 @Published，离主线程读是 L70 同款；先回主线程取快照，清缓存本身仍在外面做。
        let appsToClear = await MainActor.run { sharedModel.apps + sharedModel.hiddenApps }
        for app in appsToClear {
            app.appInfo.clearIconCache()
        }
    }
    
    // 直接用 rootViewController 弹出文件选择器（避免 SwiftUI 套娃 sheet 冲突）。
    // 不在这里弹“成功”：文件还没拷、用户还没选位置就报成功是假成功，
    // 且弹窗与 picker 同一个 runloop 抢呈现位、弹窗会把 picker 静默吞掉
    // （用户点“好”后根本没出现选位置的界面，什么都没导出）；成功只在
    // delegate 的 didPickDocumentsAt 里报（那时系统已把文件拷到用户选的位置）。
    // cleanupURL（第七十二版）：picker 选完或取消后删掉这个临
    // 时文件（单文件导出的临时 zip 用）；不传时行为与原来一致。
    func presentExportPicker(for url: URL, cleanupURL: URL? = nil) {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        // 找到最顶层的 VC
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let window = windowScene.windows.first,
              var topVC = window.rootViewController else { return }
        while let presented = topVC.presentedViewController {
            topVC = presented
        }
        let coordinator = CZFExportPickerCoordinator()
        coordinator.onPick = { dest in
            let destName = dest.deletingLastPathComponent().lastPathComponent
            self.successInfo = "已导出到「\(destName.isEmpty ? dest.lastPathComponent : destName)」"
            self.successShow = true
        }
        if let cleanupURL {
            coordinator.onFinish = {
                try? FileManager.default.removeItem(at: cleanupURL)
            }
        }
        picker.delegate = coordinator
        exportPickerCoordinator = coordinator
        topVC.present(picker, animated: true)
    }

    func presentExportPickerForAll() {
        let urls = mergedBackupFolders()
        // 3.8.527（L54）：一个备份都没有时原来静默返回，按钮
        // 常驻可点、用户以为按钮坏了；给一句 sheet 底部提示。
        guard !urls.isEmpty else {
            restoreSheetNotice = "没有可导出的备份"
            return
        }
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let window = windowScene.windows.first,
              var topVC = window.rootViewController else { return }
        while let presented = topVC.presentedViewController {
            topVC = presented
        }
        // 同 presentExportPicker：成功只在 delegate 回调里报，不提前弹。
        let coordinator = CZFExportPickerCoordinator()
        coordinator.onPick = { dest in
            let destName = dest.deletingLastPathComponent().lastPathComponent
            self.successInfo = "已导出到「\(destName.isEmpty ? dest.lastPathComponent : destName)」"
            self.successShow = true
        }
        picker.delegate = coordinator
        exportPickerCoordinator = coordinator
        topVC.present(picker, animated: true)
    }

    // 第七十二版：单文件导出——后台把备份文件夹流式打包成一个
    // .zip（CZFBackupZipWriter），好了走现有导出 picker 让用户选
    // 存放位置；picker 关掉后临时 zip 由 coordinator 的 onFinish
    // 删除。原文件夹导出（行上的「导出」）一字不动。
    func exportBackupAsSingleFile(_ folderURL: URL) async {
        let name = folderURL.lastPathComponent
        await MainActor.run { restoreSheetNotice = "正在把「\(name)」打包成单文件…" }
        let fm = FileManager.default
        let zipURL = fm.temporaryDirectory.appendingPathComponent("\(name).zip")
        do {
            try await Task.detached(priority: .userInitiated) {
                try CZFBackupZipWriter.writeZip(of: folderURL, to: zipURL)
            }.value
        } catch let error as CZFBackupZipError {
            try? fm.removeItem(at: zipURL)
            await MainActor.run {
                restoreSheetNotice = nil
                errorInfo = "打包失败：\(error.humanMessage)"
                errorShow = true
            }
            return
        } catch {
            try? fm.removeItem(at: zipURL)
            await MainActor.run {
                restoreSheetNotice = nil
                errorInfo = "打包失败：\(error.localizedDescription)"
                errorShow = true
            }
            return
        }
        await MainActor.run {
            restoreSheetNotice = nil
            presentExportPicker(for: zipURL, cleanupURL: zipURL)
        }
    }

    // 第七十五版：单文件加密导出——先照「导出为单文件」原样打
    // zip，再用密码把整个 zip 流式加密成一个文件（CZFDataBackup
    // Crypto，分块 AES-GCM、大文件不整读内存），走现有导出
    // picker；中间 zip 在加密完当场删，加密产物由 picker 的
    // onFinish 清。密码只在本函数参数里活一趟，不存任何地方。
    func exportBackupAsSingleFileEncrypted(_ folderURL: URL, password: String) async {
        let name = folderURL.lastPathComponent
        await MainActor.run { restoreSheetNotice = "正在把「\(name)」打包并加密…" }
        let fm = FileManager.default
        let zipURL = fm.temporaryDirectory.appendingPathComponent("\(name).zip")
        let encURL = fm.temporaryDirectory.appendingPathComponent("\(name)-加密.zip")
        do {
            try await Task.detached(priority: .userInitiated) {
                try CZFBackupZipWriter.writeZip(of: folderURL, to: zipURL)
                try CZFDataBackupCrypto.encryptFile(from: zipURL, to: encURL, password: password)
            }.value
        } catch let error as CZFBackupZipError {
            try? fm.removeItem(at: zipURL)
            try? fm.removeItem(at: encURL)
            await MainActor.run {
                restoreSheetNotice = nil
                errorInfo = "打包失败：\(error.humanMessage)"
                errorShow = true
            }
            return
        } catch let error as CZFDataBackupCryptoError {
            try? fm.removeItem(at: zipURL)
            try? fm.removeItem(at: encURL)
            await MainActor.run {
                restoreSheetNotice = nil
                errorInfo = "加密失败：\(error.humanMessage)"
                errorShow = true
            }
            return
        } catch {
            try? fm.removeItem(at: zipURL)
            try? fm.removeItem(at: encURL)
            await MainActor.run {
                restoreSheetNotice = nil
                errorInfo = "打包失败：\(error.localizedDescription)"
                errorShow = true
            }
            return
        }
        try? fm.removeItem(at: zipURL)
        await MainActor.run {
            restoreSheetNotice = nil
            presentExportPicker(for: encURL, cleanupURL: encURL)
        }
    }

    func handleBackupZipImport(_ result: Result<URL, Error>) {
        guard case .success(let picked) = result else { return }
        Task { await importBackupZip(from: picked) }
    }

    // 第七十二版：单文件导入——先把选中的 zip 拷进临时目录，用
    // czfExtractZipSecurely 安全解压（条目名带 ../、绝对路径、
    // 链接跑出目录的整包拒绝，一个文件都不落地），再按现有恢复
    // 流程的验收口径 isValidBackupFolder 验明是合法数据备份，
    // 合格的移进本地 Backups 库——之后点列表里那一行走原有恢复
    // 流程（范围选择、锁定备份人脸关口都照旧）。验不过/解压失败
    // 只报错、不写任何数据；临时目录无论成败都清。
    // 第七十五版：拷完先按文件头魔数认加密单文件——是就把临时
    // 目录留给密码 sheet（decryptAndImportEncryptedBackup 解密
    // 后汇入同一条后半段）；不是则与七十二版完全同一条路。
    func importBackupZip(from picked: URL) async {
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("CZFBackupZipImport-\(UUID().uuidString)")
        // 加密路要把 tmpRoot 留给密码 sheet，本函数返回时不能删。
        var keepTmpRoot = false
        defer { if !keepTmpRoot { try? fm.removeItem(at: tmpRoot) } }
        let localZip: URL
        do {
            try fm.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
            let scoped = picked.startAccessingSecurityScopedResource()
            defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
            try? fm.startDownloadingUbiquitousItem(at: picked)
            localZip = tmpRoot.appendingPathComponent("import.zip")
            try fm.copyItem(at: picked, to: localZip)
        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
            return
        }
        if CZFDataBackupCrypto.isEncryptedFile(at: localZip) {
            keepTmpRoot = true
            await MainActor.run {
                pendingEncryptedImportTmpRoot = tmpRoot
                pendingEncryptedImportPickedName = picked.lastPathComponent
                backupImportDecryptPassword = ""
                backupImportDecryptError = nil
                backupImportDecryptBusy = false
                showBackupImportDecryptSheet = true
            }
            return
        }
        await finishBackupZipImport(zipURL: localZip, tmpRoot: tmpRoot, pickedBaseName: picked.deletingPathExtension().lastPathComponent)
    }

    // 第七十五版：导入密码 sheet 点「取消」——清掉暂存的临时
    // 目录与密码状态，不留任何东西。
    func cancelEncryptedBackupImport() {
        showBackupImportDecryptSheet = false
        backupImportDecryptPassword = ""
        backupImportDecryptError = nil
        if let tmpRoot = pendingEncryptedImportTmpRoot {
            try? FileManager.default.removeItem(at: tmpRoot)
        }
        pendingEncryptedImportTmpRoot = nil
        pendingEncryptedImportPickedName = ""
    }

    // 第七十五版：加密单文件的解密步——check 先验分密码对错
    // （错了留在 sheet 里重试），验过后流式解密到临时 zip，再
    // 走 finishBackupZipImport 与明文导入完全同一条路（安全
    // 解压+验收+移入）。任一失败零写入，临时目录收尾清。
    func decryptAndImportEncryptedBackup() async {
        guard let tmpRoot = pendingEncryptedImportTmpRoot, !backupImportDecryptBusy else { return }
        backupImportDecryptBusy = true
        let password = backupImportDecryptPassword
        backupImportDecryptPassword = ""
        let pickedName = pendingEncryptedImportPickedName
        let encZip = tmpRoot.appendingPathComponent("import.zip")
        let plainZip = tmpRoot.appendingPathComponent("decrypted.zip")
        let outcome = await Task.detached(priority: .userInitiated) {
            CZFDataBackupCrypto.decryptFile(from: encZip, to: plainZip, password: password)
        }.value
        backupImportDecryptBusy = false
        switch outcome {
        case .success:
            pendingEncryptedImportTmpRoot = nil
            pendingEncryptedImportPickedName = ""
            showBackupImportDecryptSheet = false
            await finishBackupZipImport(zipURL: plainZip, tmpRoot: tmpRoot, pickedBaseName: (pickedName as NSString).deletingPathExtension)
            try? FileManager.default.removeItem(at: tmpRoot)
        case .wrongPassword:
            backupImportDecryptError = "密码不对，再试一次"
        case .corrupted:
            cancelEncryptedBackupImport()
            errorInfo = "这个文件已损坏，解不开"
            errorShow = true
        case .ioFailed(let message):
            cancelEncryptedBackupImport()
            errorInfo = message
            errorShow = true
        }
    }

    // 单文件导入的后半段（第七十二版从 importBackupZip 拆出，
    // 明文 zip 与解密出的 zip 共用，行为与拆分前逐字一致）：
    // 安全解压 → isValidBackupFolder 验收 → 移进本地 Backups
    // 库。tmpRoot 由调用方负责清理。
    func finishBackupZipImport(zipURL: URL, tmpRoot: URL, pickedBaseName: String) async {
        let fm = FileManager.default
        do {
            let extractDir = tmpRoot.appendingPathComponent("extracted")
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
            let extractResult: (code: Int32, errorCode: Int) = await Task.detached(priority: .userInitiated) {
                var nsError: NSError?
                let rc = czfExtractZipSecurely(zipURL.path, extractDir.path, Progress(totalUnitCount: 0), &nsError)
                return (rc, nsError?.code ?? 0)
            }.value
            if extractResult.code == 2 {
                throw NSError(domain: "CZFBackupZipImport", code: 2, userInfo: [NSLocalizedDescriptionKey: "这个文件包含不安全的路径，不是正常的备份文件，已拒绝导入"])
            }
            if extractResult.code != 0 {
                // 第七十四版：按 czfExtractZipSecurely 的 error code
                // 分文案——code 3 是选错了文件（打不开/不是压缩
                // 文件），别再一律说成损坏或空间不足。
                if extractResult.errorCode == 3 {
                    throw NSError(domain: "CZFBackupZipImport", code: 1, userInfo: [NSLocalizedDescriptionKey: "这个文件打不开，或不是有效的压缩文件"])
                }
                throw NSError(domain: "CZFBackupZipImport", code: 1, userInfo: [NSLocalizedDescriptionKey: "解压失败：文件可能已损坏，或手机空间不足"])
            }
            // 找备份文件夹：我们的单文件产物里是恰一个顶层文件夹；
            // 若 zip 里直接是备份内容（manifest 在根），文件夹名
            // 取 zip 文件名。
            let children = try fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: [.isDirectoryKey])
            let candidate: URL
            let candidateName: String
            if children.count == 1,
               (try? children[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                candidate = children[0]
                candidateName = children[0].lastPathComponent
            } else if Self.isValidBackupFolder(extractDir) {
                candidate = extractDir
                candidateName = pickedBaseName
            } else {
                throw NSError(domain: "CZFBackupZipImport", code: 3, userInfo: [NSLocalizedDescriptionKey: "这个文件不是有效的数据备份（里面没有备份应有的内容）"])
            }
            guard Self.isValidBackupFolder(candidate) else {
                throw NSError(domain: "CZFBackupZipImport", code: 3, userInfo: [NSLocalizedDescriptionKey: "这个文件不是有效的数据备份（里面没有备份应有的内容）"])
            }
            // 移进本地 Backups 库；重名时加序号，不覆盖已有备份。
            guard let docsURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw NSError(domain: "CZFBackupZipImport", code: 4, userInfo: [NSLocalizedDescriptionKey: "本地备份目录找不到"])
            }
            let backupsRoot = docsURL.appendingPathComponent("Backups")
            try fm.createDirectory(at: backupsRoot, withIntermediateDirectories: true)
            var destName = candidateName
            var suffix = 2
            while fm.fileExists(atPath: backupsRoot.appendingPathComponent(destName).path) {
                destName = "\(candidateName)-\(suffix)"
                suffix += 1
            }
            let dest = backupsRoot.appendingPathComponent(destName)
            // 第七十五版（v73 体检 NOTE）：移入中途失败要回滚——
            // destName 是上面刚挑中的空名、dest 在移入前不存在，
            // 中途失败就把已建/已移入的半份删掉，不在 Backups 里
            // 留残缺备份；原有备份不在这个名下，不会误伤。
            do {
                if candidate == extractDir {
                    try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                    for child in children {
                        try fm.moveItem(at: child, to: dest.appendingPathComponent(child.lastPathComponent))
                    }
                } else {
                    try fm.moveItem(at: candidate, to: dest)
                }
            } catch {
                if fm.fileExists(atPath: dest.path) {
                    try? fm.removeItem(at: dest)
                }
                throw error
            }
            await MainActor.run {
                backupFolderList = backupFolders(fromExternal: false)
                refreshBackupSizes()
                restoreSheetNotice = "已导入备份「\(destName)」，点它就能恢复"
            }
        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
        }
    }

}

// 备份导出 picker 的 delegate：UIDocumentPickerViewController 的
// delegate 是 weak，内联创建会被当场释放、回调永不触发（441 教训）；
// 由 LCDataManagementView 用 @State 强持有。成功只在
// documentPicker(_:didPickDocumentsAt:) 里报——forExporting(asCopy:)
// 的回调在系统把文件拷到用户选的位置之后才触发；取消静默，不报成功。
final class CZFExportPickerCoordinator: NSObject, UIDocumentPickerDelegate {
    var onPick: ((URL) -> Void)?
    // 第七十二版：选完/取消都会调一次的收尾（单文件导出删临时
    // zip 用）；不设时与原来行为一致。
    var onFinish: (() -> Void)?

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let url = urls.first {
            onPick?(url)
        }
        onFinish?()
    }

    // 用户取消导出：不报成功，静默。
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        onFinish?()
    }
}

// 文件夹选择器（选 iCloud Drive 里的文件夹，授权后用 bookmark 长期访问）
struct FolderPickerView: UIViewControllerRepresentable {
    var onPick: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                onPick(url)
            }
        }
    }
}

// MARK: - 备份/恢复范围选择独立页（3.8.404）

/// 备份/恢复范围选择独立成页。替代 342–403 的六版弹窗与
/// 398/401/402 的页内选框：选页本身就是普通内容，不走
/// present、不占呈现位，设置页、恢复页、选页、多选页、预览页、
/// 坞直进七路入口全推入这一页。
/// - 直进（isDirectEntry = true）：选完不自己 dismiss，靠
///   czfScopeChosen → 直进收尾机制 0.3 秒后关壳。
/// - 推入（isDirectEntry = false）：选完 dismiss() pop 回去；
///   取消恒 dismiss()。
struct CZFScopeChoiceView: View {
    let isBackup: Bool
    let apps: [LCAppModel]
    let restoreAll: Bool
    let restoreURL: URL?
    let restoreFolders: [URL]
    let isDirectEntry: Bool
    let onChoose: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    private var scopeHint: String {
        if isBackup {
            return LCDataManagementView.lastBackupScopeHint()
                + LCDataManagementView.existingBackupSummaryText(for: apps)
                + LCDataManagementView.existingFullBackupWarningText(for: apps)
                + LCDataManagementView.keychainSnapshotWarningText(for: apps)
                + "只备份登录态：体积小、备得快，重装后恢复即可免登录，大多数 App 选这个就够。"
        } else {
            return LCDataManagementView.lastRestoreScopeHint()
                + LCDataManagementView.restoreTargetText(all: restoreAll, url: restoreURL, folders: restoreFolders)
                + "恢复会用备份里的登录态覆盖当前登录态。\n"
                + "只恢复登录态：只恢复登录会话，现有数据不动。"
        }
    }

    private var lastLoginOnly: Bool? {
        isBackup ? LCDataManagementView.lastBackupLoginOnly : LCDataManagementView.lastRestoreLoginOnly
    }

    private func choose(loginOnly: Bool) {
        onChoose(loginOnly)
        if !isDirectEntry {
            dismiss()
        }
    }

    var body: some View {
        List {
            Section {
                Text(scopeHint)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Section {
                if isBackup {
                    if lastLoginOnly == false {
                        Button("完整备份（数据 + 登录态）") { choose(loginOnly: false) }
                        Button("只备份登录态") { choose(loginOnly: true) }
                    } else {
                        Button("只备份登录态") { choose(loginOnly: true) }
                        Button("完整备份（数据 + 登录态）") { choose(loginOnly: false) }
                    }
                } else {
                    if lastLoginOnly == false {
                        Button("恢复全部数据（会覆盖当前数据）", role: .destructive) { choose(loginOnly: false) }
                        Button("只恢复登录态") { choose(loginOnly: true) }
                    } else {
                        Button("只恢复登录态") { choose(loginOnly: true) }
                        Button("恢复全部数据（会覆盖当前数据）", role: .destructive) { choose(loginOnly: false) }
                    }
                }
                Button("取消", role: .cancel) { dismiss() }
            } header: {
                Text(isBackup ? "备份范围" : "恢复范围")
            }
        }
        .navigationTitle(isBackup ? "备份范围" : "恢复范围")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 第七十二版：数据备份单文件打包（流式 zip 写入）
//
// 把一份文件夹式数据备份打包成一个标准 zip：条目 = 备份文件夹名
// 打头（解压出来就是原备份文件夹），导入侧解压后按现有
// isValidBackupFolder 口径验收。写入全程流式：文件逐块（256KB）
// 过 Compression 的 raw deflate（COMPRESSION_ZLIB）+ 数据描述符，
// 大文件不整读入内存。
//
// 第七十七版：经典 zip 的 4GiB / 65535 条上限拆掉，改 Zip64——
// 小备份仍写经典格式、产物与第七十二版逐字一致；只有真接近上限
// 才启用 Zip64 结构：单个文件未压缩大小达到 zip64SizeThreshold
// （经典上限前 1MiB）时，该条目本地头尺寸填 0xFFFFFFFF 并带
// Zip64 扩展、数据描述符改 8 字节尺寸、版本置 45；中央目录按
// 字段逐个判断，超 32 位的字段填饱和值并把真值写进该条的
// Zip64 扩展；条目数、中央目录大小/偏移任一超经典上限时，
// 经典结尾前补 Zip64 结尾记录与定位符、经典字段填饱和值。
enum CZFBackupZipError: Error {
    case tooLarge(String)
    case ioFailed(String)

    var humanMessage: String {
        switch self {
        case .tooLarge(let what): return "\(what)超过单文件格式上限，请改用原来的文件夹导出"
        case .ioFailed(let what): return what
        }
    }
}

enum CZFBackupZipWriter {
    private static let crcTable: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    private static func updateCRC(_ crc: UInt32, _ data: Data) -> UInt32 {
        var c = crc
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for byte in raw {
                c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8)
            }
        }
        return c
    }

    private struct CentralRecord {
        var name: String
        var method: UInt16
        var flags: UInt16
        var dosTime: UInt16
        var dosDate: UInt16
        var crc: UInt32
        var compressedSize: UInt64
        var uncompressedSize: UInt64
        var externalAttrs: UInt32
        var localHeaderOffset: UInt64
        /// 本条是否按 Zip64 写（写本地头时已定，中央目录照此办）。
        var zip64: Bool = false
    }

    /// Zip64 启用阈值：单文件未压缩大小达到这个数就按 Zip64 条目
    /// 写。比经典上限 0xFFFFFFFF 低 1MiB，给 deflate 对不可压缩
    /// 数据的微小膨胀留余量（压缩后大小写本地头时还不知道）。
    private static let zip64SizeThreshold: UInt64 = 0xFFFF_FFFF - 0x10_0000

    private static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        // 第八十三版：每个分量先落成显式类型的 Int 中间变量再位移
        // 组合。原先 ?? 与 <<、| 混写的单行复合式会让云端编译器
        // type-check 超时（v72 起云端 Archive 步唯一 error），拆开
        // 后数值与原式逐值一致。
        let year: Int = max(1980, c.year ?? 1980)
        let month: Int = c.month ?? 1
        let day: Int = c.day ?? 1
        let hour: Int = c.hour ?? 0
        let minute: Int = c.minute ?? 0
        let second: Int = c.second ?? 0
        let timeBits: Int = (hour << 11) | (minute << 5) | (second / 2)
        let dateBits: Int = ((year - 1980) << 9) | (month << 5) | day
        let dosTime = UInt16(timeBits)
        let dosDate = UInt16(dateBits)
        return (dosTime, dosDate)
    }

    private static func writeU16(_ out: FileHandle, _ v: UInt16) {
        var x = v.littleEndian
        out.write(Data(bytes: &x, count: 2))
    }

    private static func writeU32(_ out: FileHandle, _ v: UInt32) {
        var x = v.littleEndian
        out.write(Data(bytes: &x, count: 4))
    }

    private static func writeU64(_ out: FileHandle, _ v: UInt64) {
        var x = v.littleEndian
        out.write(Data(bytes: &x, count: 8))
    }

    private static func appendU16(_ data: inout Data, _ v: UInt16) {
        var x = v.littleEndian
        data.append(Data(bytes: &x, count: 2))
    }

    private static func appendU64(_ data: inout Data, _ v: UInt64) {
        var x = v.littleEndian
        data.append(Data(bytes: &x, count: 8))
    }

    private static func writeLocalHeader(_ out: FileHandle, record: CentralRecord, sizesInHeader: Bool) {
        writeU32(out, 0x04034b50)
        writeU16(out, record.zip64 ? 45 : 20) // version needed
        writeU16(out, record.flags)
        writeU16(out, record.method)
        writeU16(out, record.dosTime)
        writeU16(out, record.dosDate)
        let nameData = Data(record.name.utf8)
        if record.zip64 && !sizesInHeader {
            // Zip64 条目走数据描述符：尺寸字段填 0xFFFFFFFF 占位，
            // 本地头 Zip64 扩展先写 0（真值在数据描述符与中央
            // 目录里），读家据此按 8 字节读描述符。字段顺序与
            // 经典格式一致：固定段、文件名、扩展字段。
            writeU32(out, 0)
            writeU32(out, 0xFFFF_FFFF)
            writeU32(out, 0xFFFF_FFFF)
            writeU16(out, UInt16(nameData.count))
            writeU16(out, 20) // extra 总长：标签(2)+长度(2)+两项尺寸(16)
            out.write(nameData)
            writeU16(out, 0x0001)
            writeU16(out, 16)
            writeU64(out, 0)
            writeU64(out, 0)
        } else {
            writeU32(out, sizesInHeader ? record.crc : 0)
            writeU32(out, sizesInHeader ? UInt32(record.compressedSize) : 0)
            writeU32(out, sizesInHeader ? UInt32(record.uncompressedSize) : 0)
            writeU16(out, UInt16(nameData.count))
            writeU16(out, 0) // extra
            out.write(nameData)
        }
    }

    /// 把 folderURL 整个文件夹打包成 zip 写到 outURL（同步、阻塞，
    /// 调用方放后台线程）。条目名以文件夹名打头。
    static func writeZip(of folderURL: URL, to outURL: URL) throws {
        let fm = FileManager.default
        let folderName = folderURL.lastPathComponent
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(at: folderURL, includingPropertiesForKeys: keys, options: []) else {
            throw CZFBackupZipError.ioFailed("备份文件夹读不到")
        }
        var items: [(url: URL, rel: String)] = []
        for case let url as URL in enumerator {
            let rel = String(url.path.dropFirst(folderURL.path.count + 1))
            if !rel.isEmpty { items.append((url, rel)) }
        }
        items.sort { $0.rel < $1.rel }
        // 条目数不再预检：超 65535 由 Zip64 结尾记录承接（第七十七版）。

        if fm.fileExists(atPath: outURL.path) {
            try fm.removeItem(at: outURL)
        }
        guard fm.createFile(atPath: outURL.path, contents: nil) else {
            throw CZFBackupZipError.ioFailed("打包文件建不出来（空间不足？）")
        }
        let out: FileHandle
        do {
            out = try FileHandle(forWritingTo: outURL)
        } catch {
            throw CZFBackupZipError.ioFailed("打包文件打不开：\(error.localizedDescription)")
        }
        defer { try? out.close() }

        var central: [CentralRecord] = []
        func appendStoredEntry(name: String, content: Data?, externalAttrs: UInt32, mtime: Date) throws {
            let dt = dosDateTime(mtime)
            var record = CentralRecord(name: name, method: 0, flags: 0x0800, dosTime: dt.time, dosDate: dt.date,
                                       crc: 0, compressedSize: 0, uncompressedSize: 0,
                                       externalAttrs: externalAttrs, localHeaderOffset: out.offsetInFile)
            if let content {
                record.crc = updateCRC(0xFFFF_FFFF, content) ^ 0xFFFF_FFFF
                record.compressedSize = UInt64(content.count)
                record.uncompressedSize = UInt64(content.count)
            }
            writeLocalHeader(out, record: record, sizesInHeader: true)
            if let content { out.write(content) }
            central.append(record)
        }

        // 顶层文件夹本身一条目录条目
        let folderMtime = (try? fm.attributesOfItem(atPath: folderURL.path))?[.modificationDate] as? Date ?? Date()
        try appendStoredEntry(name: folderName + "/", content: nil, externalAttrs: (0o40755 << 16), mtime: folderMtime)

        for item in items {
            let values = try item.url.resourceValues(forKeys: Set(keys))
            let mtime = values.contentModificationDate ?? Date()
            let entryName = folderName + "/" + item.rel
            // 仅剩的经典格式真上限：条目名长度是 16 位字段，
            // Zip64 也不扩它（文件系统路径远到不了，防崩兜底）。
            if entryName.utf8.count > 0xFFFF {
                throw CZFBackupZipError.tooLarge("备份里的文件路径")
            }
            if values.isDirectory == true {
                try appendStoredEntry(name: entryName + "/", content: nil, externalAttrs: (0o40755 << 16), mtime: mtime)
            } else if values.isSymbolicLink == true {
                let target = try fm.destinationOfSymbolicLink(atPath: item.url.path)
                try appendStoredEntry(name: entryName, content: Data(target.utf8), externalAttrs: (0o120777 << 16), mtime: mtime)
            } else if values.isRegularFile == true {
                try appendFileEntry(out: out, central: &central, fileURL: item.url, entryName: entryName, mtime: mtime)
            }
            // 其它类型（socket/fifo 等）备份里不该有，跳过不打包。
        }

        // 中央目录：逐字段判断——超 32 位（或本条本就是 Zip64
        // 条目）的字段填饱和值、真值按「未压缩、压缩、本地头
        // 偏移」的固定顺序写进该条的 Zip64 扩展；全都装得下时
        // 与第七十二版经典格式逐字一致。
        let cdOffset = out.offsetInFile
        for record in central {
            let uncompInExtra = record.zip64 || record.uncompressedSize >= 0xFFFF_FFFF
            let compInExtra = record.zip64 || record.compressedSize >= 0xFFFF_FFFF
            let offsetInExtra = record.localHeaderOffset >= 0xFFFF_FFFF
            let entryZip64 = uncompInExtra || compInExtra || offsetInExtra
            var extra = Data()
            if entryZip64 {
                var body = Data()
                if uncompInExtra { appendU64(&body, record.uncompressedSize) }
                if compInExtra { appendU64(&body, record.compressedSize) }
                if offsetInExtra { appendU64(&body, record.localHeaderOffset) }
                appendU16(&extra, 0x0001)
                appendU16(&extra, UInt16(body.count))
                extra.append(body)
            }
            writeU32(out, 0x02014b50)
            writeU16(out, (3 << 8) | (entryZip64 ? 45 : 20)) // version made by: Unix
            writeU16(out, entryZip64 ? 45 : 20)
            writeU16(out, record.flags)
            writeU16(out, record.method)
            writeU16(out, record.dosTime)
            writeU16(out, record.dosDate)
            writeU32(out, record.crc)
            writeU32(out, compInExtra ? 0xFFFF_FFFF : UInt32(record.compressedSize))
            writeU32(out, uncompInExtra ? 0xFFFF_FFFF : UInt32(record.uncompressedSize))
            let nameData = Data(record.name.utf8)
            writeU16(out, UInt16(nameData.count))
            writeU16(out, UInt16(extra.count))
            writeU16(out, 0) // comment
            writeU16(out, 0) // disk
            writeU16(out, 0) // internal attrs
            writeU32(out, record.externalAttrs)
            writeU32(out, offsetInExtra ? 0xFFFF_FFFF : UInt32(record.localHeaderOffset))
            out.write(nameData)
            if !extra.isEmpty { out.write(extra) }
        }
        let cdSize = out.offsetInFile - cdOffset
        // 条目数 / 中央目录大小 / 偏移任一达到经典饱和值：先写
        // Zip64 结尾记录与定位符，经典结尾里对应字段填饱和值。
        if central.count >= 0xFFFF || cdSize >= 0xFFFF_FFFF || cdOffset >= 0xFFFF_FFFF {
            let zip64EOCDOffset = out.offsetInFile
            writeU32(out, 0x06064b50)
            writeU64(out, 44) // 本记录在签名与本字段之后的字节数
            writeU16(out, (3 << 8) | 45) // version made by: Unix + 4.5
            writeU16(out, 45)
            writeU32(out, 0) // disk
            writeU32(out, 0) // 中央目录起始盘
            writeU64(out, UInt64(central.count))
            writeU64(out, UInt64(central.count))
            writeU64(out, cdSize)
            writeU64(out, cdOffset)
            writeU32(out, 0x07064b50)
            writeU32(out, 0) // Zip64 结尾所在盘
            writeU64(out, zip64EOCDOffset)
            writeU32(out, 1) // 总盘数
        }
        writeU32(out, 0x06054b50)
        writeU16(out, 0)
        writeU16(out, 0)
        writeU16(out, central.count >= 0xFFFF ? 0xFFFF : UInt16(central.count))
        writeU16(out, central.count >= 0xFFFF ? 0xFFFF : UInt16(central.count))
        writeU32(out, cdSize >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(cdSize))
        writeU32(out, cdOffset >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(cdOffset))
        writeU16(out, 0)
        try out.synchronize()
    }

    /// 普通文件一条 deflate 条目：本地头尺寸留空（flags 带数据描
    /// 述符位），逐块压缩写出，最后补数据描述符。
    private static func appendFileEntry(out: FileHandle, central: inout [CentralRecord], fileURL: URL, entryName: String, mtime: Date) throws {
        let dt = dosDateTime(mtime)
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        let perms = (attrs?[.posixPermissions] as? NSNumber)?.uint32Value ?? 0o644
        var record = CentralRecord(name: entryName, method: 8, flags: 0x0808, dosTime: dt.time, dosDate: dt.date,
                                   crc: 0, compressedSize: 0, uncompressedSize: 0,
                                   externalAttrs: ((0o100000 | perms) << 16), localHeaderOffset: out.offsetInFile)
        // 单文件达到阈值起按 Zip64 条目写（第七十七版；此前是
        // 超 4GiB 直接抛错）。空文件走下面的存储分支、与此无关。
        record.zip64 = size >= zip64SizeThreshold
        if size == 0 {
            record.method = 0
            record.flags = 0x0800
            writeLocalHeader(out, record: record, sizesInHeader: true)
            central.append(record)
            return
        }
        writeLocalHeader(out, record: record, sizesInHeader: false)

        let inHandle: FileHandle
        do {
            inHandle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw CZFBackupZipError.ioFailed("备份文件读不到：\(fileURL.lastPathComponent)")
        }
        defer { try? inHandle.close() }

        let chunkSize = 256 * 1024
        let srcBuf = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: chunkSize)
        let dstBuf = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: chunkSize)
        defer {
            srcBuf.deallocate()
            dstBuf.deallocate()
        }
        var stream = compression_stream(dst_ptr: dstBuf.baseAddress!, dst_size: 0,
                                        src_ptr: UnsafePointer(srcBuf.baseAddress!), src_size: 0,
                                        state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw CZFBackupZipError.ioFailed("压缩器起不来")
        }
        defer { compression_stream_destroy(&stream) }

        var crc: UInt32 = 0xFFFF_FFFF
        var uncompressed: UInt64 = 0
        var compressed: UInt64 = 0
        var inputDone = false
        var reachedEnd = false
        while !reachedEnd {
            if stream.src_size == 0 && !inputDone {
                let chunk = inHandle.readData(ofLength: chunkSize)
                if chunk.isEmpty {
                    inputDone = true
                } else {
                    chunk.copyBytes(to: srcBuf)
                    stream.src_ptr = UnsafePointer(srcBuf.baseAddress!)
                    stream.src_size = chunk.count
                    crc = updateCRC(crc, chunk)
                    uncompressed += UInt64(chunk.count)
                }
            }
            stream.dst_ptr = dstBuf.baseAddress!
            stream.dst_size = chunkSize
            // COMPRESSION_STREAM_CONTINUE 在 Swift 里没有同名常量，值就是 0。
            let streamFlags: Int32 = inputDone ? Int32(bitPattern: COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            let status = compression_stream_process(&stream, streamFlags)
            let produced = chunkSize - stream.dst_size
            if produced > 0 {
                out.write(Data(bytes: dstBuf.baseAddress!, count: produced))
                compressed += UInt64(produced)
            }
            if status == COMPRESSION_STATUS_END {
                reachedEnd = true
            } else if status != COMPRESSION_STATUS_OK {
                throw CZFBackupZipError.ioFailed("压缩失败：\(fileURL.lastPathComponent)")
            }
        }
        record.crc = crc ^ 0xFFFF_FFFF
        record.compressedSize = compressed
        record.uncompressedSize = uncompressed
        // 数据描述符（Zip64 条目尺寸用 8 字节，与本地头扩展对应）
        writeU32(out, 0x08074b50)
        writeU32(out, record.crc)
        if record.zip64 {
            writeU64(out, compressed)
            writeU64(out, uncompressed)
        } else {
            writeU32(out, UInt32(compressed))
            writeU32(out, UInt32(uncompressed))
        }
        central.append(record)
    }
}

// MARK: - 第七十五版：数据备份单文件加密（流式分块 AES-GCM）
//
// 把「导出为单文件」的 zip 整体加密成一个文件（仍以 .zip 结尾
// 命名，导入选择器照样能选；旧版本 App 拿到它只会按普通 zip
// 导入、在解压那步按原有文案报「打不开/不是有效的压缩文件」
// 失败，不会写坏任何数据）。数据可达 GB 级，全程流式分块、
// 不整读内存。
//
// 文件格式（多字节整数全是小端）：
//   文件头 95 字节：魔数「CZFEncryptedDataBackup」(22) + 版本(1)
//   + PBKDF2 迭代数(4) + 盐(16) + check(32：派生密钥对固定串的
//   HMAC，解密前先验、分「密码不对」与「文件损坏」) + 分块明文
//   大小(4) + nonce 前缀(8) + 明文总长(8)。
//   之后逐块：密文段长度(4) + 密文 + GCM tag(16)。第 i 块的
//   nonce = 头里的随机前缀(8) + 块序号(4)，块序号同时作附加
//   认证数据——块被调换、增删、改一字节，GCM 都打不开。
// 口令派生与设置备份加密（第六十九版）同一条：PBKDF2-HMAC-
// SHA256、600,000 次、随机 16 字节盐，直接复用
// CZFSettingsBackupCrypto.pbkdf2SHA256。密码只在调用参数里
// 活一趟，永不落盘。
enum CZFDataBackupCryptoError: Error {
    case ioFailed(String)

    var humanMessage: String {
        switch self {
        case .ioFailed(let what): return what
        }
    }
}

enum CZFDataBackupCrypto {
    static let magic = "CZFEncryptedDataBackup"
    static let formatVersion: UInt8 = 1
    static let iterations = 600_000
    /// 每块明文 1 MiB：块数 = 体积 / 1MiB，GB 级也只有几千块。
    static let chunkPlainSize = 1 << 20
    private static let checkMessage = Data("CZFEncryptedDataBackup.check.v1".utf8)
    private static var magicData: Data { Data(magic.utf8) }
    /// 22 魔数 + 1 版本 + 4 迭代 + 16 盐 + 32 check + 4 块大小
    /// + 8 nonce 前缀 + 8 明文总长。
    private static let headerSize = 22 + 1 + 4 + 16 + 32 + 4 + 8 + 8

    /// 导入侧识别：只读文件头 22 字节比魔数。
    static func isEncryptedFile(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return handle.readData(ofLength: magicData.count) == magicData
    }

    private static func deriveKey(password: String, salt: Data, iterations: Int) -> SymmetricKey {
        SymmetricKey(data: CZFSettingsBackupCrypto.pbkdf2SHA256(password: Data(password.utf8), salt: salt, iterations: iterations))
    }

    private static func checkValue(for key: SymmetricKey) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: checkMessage, using: key))
    }

    /// 第 i 块的 nonce：随机前缀(8) + 块序号小端(4) = 12 字节。
    private static func chunkNonce(prefix: Data, index: UInt64) -> AES.GCM.Nonce {
        var data = prefix
        data.append(leData(UInt32(truncatingIfNeeded: index)))
        // 长度由构造保证是 12，try! 不会失败。
        return try! AES.GCM.Nonce(data: data)
    }

    /// 块序号作附加认证数据：块与位置绑定，调换顺序也过不了。
    private static func chunkAAD(index: UInt64) -> Data {
        leData(index)
    }

    private static func leData<T: FixedWidthInteger>(_ v: T) -> Data {
        var data = Data()
        let le = v.littleEndian
        for i in 0..<MemoryLayout<T>.size {
            data.append(UInt8(truncatingIfNeeded: le >> (8 * i)))
        }
        return data
    }

    private static func readLE<T: FixedWidthInteger>(_ type: T.Type, from data: Data, at offset: Int) -> T {
        var value: T = 0
        for i in 0..<MemoryLayout<T>.size {
            value |= T(data[offset + i]) << (8 * i)
        }
        return value
    }

    /// 把 src 文件流式加密写到 dst（同步、阻塞，调用方放后台
    /// 线程）。失败抛 CZFDataBackupCryptoError 且删掉半成品 dst。
    static func encryptFile(from src: URL, to dst: URL, password: String) throws {
        let fm = FileManager.default
        let total: UInt64
        let inHandle: FileHandle
        do {
            let attrs = try fm.attributesOfItem(atPath: src.path)
            total = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            inHandle = try FileHandle(forReadingFrom: src)
        } catch {
            throw CZFDataBackupCryptoError.ioFailed("要加密的文件读不到：\(error.localizedDescription)")
        }
        defer { try? inHandle.close() }

        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        // nonce 前缀只要 8 字节随机：借 128 位随机源取前 8 字节。
        let noncePrefix = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }.prefix(8)
        let key = deriveKey(password: password, salt: salt, iterations: iterations)

        if fm.fileExists(atPath: dst.path) {
            try? fm.removeItem(at: dst)
        }
        guard fm.createFile(atPath: dst.path, contents: nil) else {
            throw CZFDataBackupCryptoError.ioFailed("加密文件建不出来（空间不足？）")
        }
        let outHandle: FileHandle
        do {
            outHandle = try FileHandle(forWritingTo: dst)
        } catch {
            try? fm.removeItem(at: dst)
            throw CZFDataBackupCryptoError.ioFailed("加密文件打不开：\(error.localizedDescription)")
        }
        do {
            var header = Data()
            header.append(magicData)
            header.append(formatVersion)
            header.append(leData(UInt32(iterations)))
            header.append(salt)
            header.append(checkValue(for: key))
            header.append(leData(UInt32(chunkPlainSize)))
            header.append(noncePrefix)
            header.append(leData(total))
            outHandle.write(header)

            var index: UInt64 = 0
            var remaining = total
            while remaining > 0 {
                let want = Int(min(UInt64(chunkPlainSize), remaining))
                let chunk = inHandle.readData(ofLength: want)
                guard chunk.count == want else {
                    throw CZFDataBackupCryptoError.ioFailed("要加密的文件读不全")
                }
                let sealed = try AES.GCM.seal(chunk, using: key, nonce: chunkNonce(prefix: noncePrefix, index: index), authenticating: chunkAAD(index: index))
                var payload = sealed.ciphertext
                payload.append(sealed.tag)
                outHandle.write(leData(UInt32(payload.count)))
                outHandle.write(payload)
                remaining -= UInt64(want)
                index += 1
            }
            try outHandle.synchronize()
            try outHandle.close()
        } catch let error as CZFDataBackupCryptoError {
            try? outHandle.close()
            try? fm.removeItem(at: dst)
            throw error
        } catch {
            try? outHandle.close()
            try? fm.removeItem(at: dst)
            throw CZFDataBackupCryptoError.ioFailed("加密失败：\(error.localizedDescription)")
        }
    }

    enum DecryptOutcome {
        case success
        case wrongPassword
        case corrupted
        case ioFailed(String)
    }

    /// 流式解密 src 到 dst（同步、阻塞，调用方放后台线程）：
    /// 先验 check 分密码对错，之后逐块验 GCM；任一失败删掉
    /// 半成品 dst、零落地。
    static func decryptFile(from src: URL, to dst: URL, password: String) -> DecryptOutcome {
        let fm = FileManager.default
        guard let inHandle = try? FileHandle(forReadingFrom: src) else {
            return .ioFailed("文件打不开")
        }
        defer { try? inHandle.close() }
        let header = inHandle.readData(ofLength: headerSize)
        guard header.count == headerSize,
              header.subdata(in: 0..<magicData.count) == magicData,
              header[magicData.count] == formatVersion else {
            return .corrupted
        }
        var offset = magicData.count + 1
        let fileIterations = Int(readLE(UInt32.self, from: header, at: offset)); offset += 4
        let salt = header.subdata(in: offset..<(offset + 16)); offset += 16
        let expectedCheck = header.subdata(in: offset..<(offset + 32)); offset += 32
        let fileChunkSize = Int(readLE(UInt32.self, from: header, at: offset)); offset += 4
        let noncePrefix = header.subdata(in: offset..<(offset + 8)); offset += 8
        let total = readLE(UInt64.self, from: header, at: offset)
        guard fileIterations > 0, fileIterations <= 10_000_000,
              fileChunkSize > 0, fileChunkSize <= 64 << 20 else {
            return .corrupted
        }
        let key = deriveKey(password: password, salt: salt, iterations: fileIterations)
        guard checkValue(for: key) == expectedCheck else {
            return .wrongPassword
        }

        if fm.fileExists(atPath: dst.path) {
            try? fm.removeItem(at: dst)
        }
        guard fm.createFile(atPath: dst.path, contents: nil),
              let outHandle = try? FileHandle(forWritingTo: dst) else {
            return .ioFailed("解密文件建不出来（空间不足？）")
        }
        // 失败统一收尾：关文件 + 删半成品，零落地。
        func fail(_ outcome: DecryptOutcome) -> DecryptOutcome {
            try? outHandle.close()
            try? fm.removeItem(at: dst)
            return outcome
        }
        var index: UInt64 = 0
        var remaining = total
        while remaining > 0 {
            let lenData = inHandle.readData(ofLength: 4)
            guard lenData.count == 4 else { return fail(.corrupted) }
            let sealedLen = Int(readLE(UInt32.self, from: lenData, at: 0))
            let expectedPlain = Int(min(UInt64(fileChunkSize), remaining))
            // 密文段 = 明文 + 16 字节 tag，长度先对上才读整段。
            guard sealedLen == expectedPlain + 16 else { return fail(.corrupted) }
            let payload = inHandle.readData(ofLength: sealedLen)
            guard payload.count == sealedLen else { return fail(.corrupted) }
            let box: AES.GCM.SealedBox
            do {
                box = try AES.GCM.SealedBox(nonce: chunkNonce(prefix: noncePrefix, index: index),
                                             ciphertext: payload.prefix(expectedPlain),
                                             tag: payload.suffix(16))
            } catch {
                return fail(.corrupted)
            }
            let plain: Data
            do {
                plain = try AES.GCM.open(box, using: key, authenticating: chunkAAD(index: index))
            } catch {
                return fail(.corrupted)
            }
            guard plain.count == expectedPlain else { return fail(.corrupted) }
            outHandle.write(plain)
            remaining -= UInt64(expectedPlain)
            index += 1
        }
        // 解完应恰好到文件尾：多一个字节都是被动过手脚。
        guard inHandle.readData(ofLength: 1).isEmpty else { return fail(.corrupted) }
        do {
            try outHandle.synchronize()
            try outHandle.close()
        } catch {
            return fail(.ioFailed("解密文件写不完：\(error.localizedDescription)"))
        }
        return .success
    }
}
