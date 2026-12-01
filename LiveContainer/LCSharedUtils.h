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
void CZFClassicTraceAdd(NSString *step);
void CZFClassicTraceAddWithExtra(NSString *step, NSString *extra);
