@import Foundation;

@interface LCSharedUtils : NSObject
+ (NSString*) teamIdentifier;
+ (NSString *)appGroupID;
+ (NSURL*) appGroupPath;
+ (NSString *)certificatePassword;
+ (BOOL)launchToGuestAppWithClassicMode:(NSUInteger)classicMode;
+ (BOOL)launchToGuestAppWithURL:(NSURL *)url;
+ (void)setWebPageUrlForNextLaunch:(NSString*)urlString;
+ (BOOL)isLCSchemeInUse:(NSString*)lc;
+ (NSString*)getContainerUsingLCSchemeWithFolderName:(NSString*)folderName;
+ (void)setContainerUsingByLC:(NSString*)lc folderName:(NSString*)folderName auditToken:(uint64_t)val57;
+ (void)moveSharedAppFolderBack;
+ (NSBundle*)findBundleWithBundleId:(NSString*)bundleId isSharedAppOut:(bool*)isSharedAppOut;
+ (void)dumpPreferenceToPath:(NSString*)plistLocationTo dataUUID:(NSString*)dataUUID;
+ (NSString*)findDefaultContainerWithBundleId:(NSString*)bundleId;
+ (NSArray<NSString*>*)lcUnorderedUrlSchemes;
+ (NSArray<NSString*>*)lcUrlSchemes;
@end

// 第一百零五版：经典（全屏）启动装载段打点。仅当待确认标记
// CZFPendingClassicLaunch 在场（即经典交接后的新进程）时才写，
// 多任务路恒为空操作。条目格式 "epochMs|step|extra"，存
// lcUserDefaults 的 CZFClassicLoadTrace 数组；下次宿主冷启动由
// CZFLaunchFailureLog.collectAtHostLaunch 并入失败记录详情。
// 普通键值写，写失败最多丢一条痕迹，不影响启动流程本身。
// 第一百一十七版：双写一条文件通道——app-group 容器内普通
// 文件 CZFClassicLoadTrace.log，每步一行、同格式，
// open/write/fsync 直写、不经 NSUserDefaults/cfprefsd；收集
// 端优先读文件、无文件再回落本数组。路径由 LiveContainerMain
// 在进 invokeAppMain 前经 CZFClassicTraceFilePrepare 备好。
void CZFClassicTraceAdd(NSString *step);
void CZFClassicTraceAddWithExtra(NSString *step, NSString *extra);
void CZFClassicTraceFilePrepare(NSString *appGroupPath);

// 第一百一十二版：宿主侧预热——宿主 UI 进程启动时在后台
// （CZFPrewarm 队列）先把客进程经典装载段的第一个读走一遍：
// 建同一共享套件对象、实读 LCCertificatePassword 键，让守护
// 进程的套件域在用户点开 App 前已激活。实现见 LCSharedUtils.m。
void CZFPrewarmCertSuiteRead(void);
