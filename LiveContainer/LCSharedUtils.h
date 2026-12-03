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
// 多任务路恒为空操作。条目格式 "epochMs|step|extra"；下次宿主
// 冷启动由 CZFLaunchFailureLog.collectAtHostLaunch 并入失败记
// 录详情。
// 第一百一十七版：加一条文件通道——app-group 容器内普通文件
// CZFClassicLoadTrace.log，每步一行、同格式，open/write/fsync
// 直写、不经 NSUserDefaults/cfprefsd；收集端优先读文件、无文
// 件再回落 defaults 数组。路径由 LiveContainerMain 在进
// invokeAppMain 前经 CZFClassicTraceFilePrepare 备好。
// 第一百一十九版：打点改纯文件——CZFClassicTraceAdd 系列不再
// 读/写 lcUserDefaults、不再 synchronize（v117 真机记录：客进
// 程约 6ms 走完 beforeWaitRead 后卡死约 20 秒被看门狗杀，窗口
// 内剩余的 cfprefsd 暴露只剩打点自身每步两读一写一次全域同
// 步）。标记状态改由 LiveContainerMain 在入口与 selected 等读
// 同点读一次、经 CZFClassicTraceSetMarker 存进程全局，打点只
// 查全局＋写文件；文件备不出来时打点静默跳过。收集端不动
// （file 优先、defaults 回落读 v118 及更早的旧记录）。
// 第一百二十二版：单变量实验曾把武装恒置未武装（打点全关
// 对照）；第一百二十四版定案死点是 sleep(100) 被启动看门狗
// 杀（0x8BADF00D）、打点洗清。第一百二十七版：武装恢复按
// 标记在场存 present，通道形态不变；invokeAppMain 后半段
// （afterWaitRead→beforeClear）另补八步，覆盖容器切换完成
// 点、伪装钩子段、tweak 注入前后、bundle 加载前、入口找到
// 后与跳 main 前最后一步，收集端照旧全步拼弹窗。
void CZFClassicTraceAdd(NSString *step);
void CZFClassicTraceAddWithExtra(NSString *step, NSString *extra);
void CZFClassicTraceFilePrepare(NSString *appGroupPath);
void CZFClassicTraceSetMarker(BOOL present, double markerTimeSeconds);
BOOL CZFClassicTraceMarkerPresent(void);

// 第一百三十七版：多任务场景挂接探针 [MT]。Mori 多任务全白
// 考古（mori-attach-archaeology.md）无唯一回归答案，按其探针
// 表落点：宿主递场景（AppSceneViewController、DecoratedApp-
// SceneViewController）、客进程入口（LiveProcess/main.m、
// LCBootstrap）、客侧场景连接钩子（TweakLoader/UIKit+Guest-
// Hooks.m 自带同格式写入器）三侧共写 app-group 容器内的
// CZFMTTrace.log，行格式与经典通道同款 "epochMs|step|extra"，
// step 由写入器统一加 "[MT]" 前缀；宿主冷启由 CZFLaunch-
// FailureLog 读出弹窗展示后删除。不靠经典待确认标记门控
// （多任务路恒无标记），以进程内计数＋文件体积双上限防刷
// 屏。只写日志、零行为改动，详见 LCSharedUtils.m 的 v137 节。
void CZFMTTraceAdd(NSString *step, NSString *extra);

// 第一百一十二版：宿主侧预热——宿主 UI 进程启动时在后台
// （CZFPrewarm 队列）先把客进程经典装载段的第一个读走一遍：
// 建同一共享套件对象、实读 LCCertificatePassword 键，让守护
// 进程的套件域在用户点开 App 前已激活。实现见 LCSharedUtils.m。
void CZFPrewarmCertSuiteRead(void);
