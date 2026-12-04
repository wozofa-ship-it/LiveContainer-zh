#import "FoundationPrivate.h"
#import "LCMachOUtils.h"
#import "LCSharedUtils.h"
#import "UIKitPrivate.h"
#import "utils.h"

#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/dyld_images.h>
#include <objc/runtime.h>

#include <dlfcn.h>
#include <execinfo.h>
#include <signal.h>
#include <sys/mman.h>
#include <stdlib.h>
#include "../litehook/src/litehook.h"
#import "Tweaks/Tweaks.h"
#include <mach-o/ldsyms.h>

extern char **environ;
static int (*appMain)(int, char**, char**);
NSUserDefaults *lcUserDefaults;
NSUserDefaults *lcSharedDefaults;
NSString *lcAppGroupPath;
NSString* lcAppUrlScheme;
NSBundle* lcMainBundle;
NSDictionary* guestAppInfo;
NSDictionary* guestContainerInfo;
NSString* lcGuestAppId;
NSString* lcLaunchURL;
bool isLiveProcess = false;
bool isSharedBundle = false;
bool isSideStore = false;
bool sideStoreExist = false;

@implementation NSUserDefaults(LiveContainer)
+ (instancetype)lcUserDefaults {
    return lcUserDefaults;
}
+ (instancetype)lcSharedDefaults {
    if(!lcSharedDefaults) {
        lcSharedDefaults = [[NSUserDefaults alloc] initWithSuiteName: [LCSharedUtils appGroupID]];
    }
    return lcSharedDefaults;
}
+ (NSString *)lcAppGroupPath {
    return lcAppGroupPath;
}
+ (NSString *)lcAppUrlScheme {
    return lcAppUrlScheme;
}
+ (NSBundle *)lcMainBundle {
    return lcMainBundle;
}
+ (NSDictionary *)guestAppInfo {
    return guestAppInfo;
}

+ (NSDictionary *)guestContainerInfo {
    return guestContainerInfo;
}

+ (bool)isLiveProcess {
    return isLiveProcess;
}
+ (bool)isSharedApp {
    return isSharedBundle;
}
+ (bool)isSideStore {
    return isSideStore;
}
+ (bool)sideStoreExist {
    return sideStoreExist;
}

+ (NSString*)lcGuestAppId {
    return lcGuestAppId;
}
+ (NSString*)lcLaunchURL {
    return lcLaunchURL;
}
@end

// 第一百一十九版：LCIgnoreJITOnLaunch 的入口预读缓存。
// LiveContainerMain 在入口与 selected 等读同点先读一次存进这
// 里，checkJITEnabled 优先用缓存——invokeAppMain 的 JIT 门就
// 此不再经 cfprefsd 读这个键。没经 LiveContainerMain 的进程
// （客扩展路 LCPrepareGuestExtension / LCRunGuestExtension-
// WithArgs）缓存无效、仍在调用点现读，与改前逐字一致；该键
// 是用户设置、本进程内无人写，入口值与调用点值恒等。
static BOOL czfIgnoreJITOnLaunch = NO;
static BOOL czfIgnoreJITOnLaunchRead = NO;

static BOOL checkJITEnabled() {
#if TARGET_OS_MACCATALYST || TARGET_OS_SIMULATOR
    return YES;
#else
    if(czfIgnoreJITOnLaunchRead ? czfIgnoreJITOnLaunch : [lcUserDefaults boolForKey:@"LCIgnoreJITOnLaunch"]) {
        return NO;
    }
    // check if jailbroken
    if (access("/usr/lib/systemhook.dylib", R_OK) == 0) {
        return YES;
    }
    
    // check csflags
    int flags;
    csops(getpid(), 0, &flags, sizeof(flags));
    return (flags & CS_DEBUGGED) != 0;
#endif
}

static uint64_t rnd64(uint64_t v, uint64_t r) {
    r--;
    return (v + r) & ~r;
}

// D10：plist 取值类型校验抽共用——类型不对置 nil（非 NSString/NSNumber
// 的值不要进 hook）。调用方逐项传值与期望类型。
static id czfValidatedPlistValue(id value, Class cls) {
    return [value isKindOfClass:cls] ? value : nil;
}

void overwriteMainCFBundle(void) {
    // Overwrite CFBundleGetMainBundle
    uint32_t *pc = (uint32_t *)CFBundleGetMainBundle;
    void **mainBundleAddr = 0;
    
#if !TARGET_OS_SIMULATOR
    if(@available(iOS 27.0, *)) {
        // at least in iOS 27.0 db1, the logic is inversed and the __mainBundle is right after the first tbz instruction
        while (true) {
            bool isTbz = ((*pc) & 0x7F000000) == 0x36000000;
            if (isTbz) {
                // adrp <- pc-1
                // tbz <- pc
                // ldr  <- addr
                mainBundleAddr = (void **)aarch64_emulate_adrp_ldr(*(pc-1), *(uint32_t *)(pc+1), (uint64_t)(pc-1));
                break;
            }
            ++pc;
        }
    } else {
#endif
        while (true) {
            uint64_t addr = aarch64_get_tbnz_jump_address(*pc, (uint64_t)pc);
            if (addr) {
                // adrp <- pc-1
                // tbnz <- pc
                // ...
                // ldr  <- addr
                mainBundleAddr = (void **)aarch64_emulate_adrp_ldr(*(pc-1), *(uint32_t *)addr, (uint64_t)(pc-1));
                break;
            }
            ++pc;
        }
#if !TARGET_OS_SIMULATOR
    }
#endif
    assert(mainBundleAddr != NULL);
    *mainBundleAddr = (__bridge void *)NSBundle.mainBundle._cfBundle;
}

void overwriteMainNSBundle(NSBundle *newBundle) {
    // Overwrite NSBundle.mainBundle
    // iOS 16: x19 is _MergedGlobals
    // iOS 17: x19 is _MergedGlobals+4

    NSString *oldPath = NSBundle.mainBundle.executablePath;
    uint32_t *mainBundleImpl = (uint32_t *)method_getImplementation(class_getClassMethod(NSBundle.class, @selector(mainBundle)));
    for (int i = 0; i < 20; i++) {
        void **_MergedGlobals = (void **)aarch64_emulate_adrp_add(mainBundleImpl[i], mainBundleImpl[i+1], (uint64_t)&mainBundleImpl[i]);
        if (!_MergedGlobals) continue;

        // In iOS 17, adrp+add gives _MergedGlobals+4, so it uses ldur instruction instead of ldr
        if ((mainBundleImpl[i+4] & 0xFF000000) == 0xF8000000) {
            uint64_t ptr = (uint64_t)_MergedGlobals - 4;
            _MergedGlobals = (void **)ptr;
        }

        for (int mgIdx = 0; mgIdx < 20; mgIdx++) {
            if (_MergedGlobals[mgIdx] == (__bridge void *)NSBundle.mainBundle) {
                _MergedGlobals[mgIdx] = (__bridge void *)newBundle;
                break;
            }
        }
    }

    assert(![NSBundle.mainBundle.executablePath isEqualToString:oldPath]);
}

typedef struct {
    void *gap_0x0[2];                  // 0x00, 0x08
    char *mainExecutablePath_old;      // 0x10
    void *gap_0x18;                    // 0x18
    char *mainExecutablePath_18_4;     // 0x20
    size_t mainExecutablePathLen_27_0; // 0x28
} DyldConfig;
typedef struct {
    void *gap_0x0;
    DyldConfig *dyldConfig;
} DyldAPI;

int hook__NSGetExecutablePath_overwriteExecPath(DyldAPI* dyldApiInstancePtr, char* newPath, uint32_t* bufsize) {
    assert(dyldApiInstancePtr != 0);
    DyldConfig* dyldConfig = dyldApiInstancePtr->dyldConfig;
    assert(dyldConfig != 0);
    
    char** mainExecutablePathPtr = 0;
    // mainExecutablePath is at 0x10 for iOS 15~18.3.2, 0x20 for iOS 18.4+
    if(dyldConfig->mainExecutablePath_old != 0 && dyldConfig->mainExecutablePath_old[0] == '/') {
        mainExecutablePathPtr = &(dyldConfig->mainExecutablePath_old);
    } else if (dyldConfig->mainExecutablePath_18_4 != 0 && dyldConfig->mainExecutablePath_18_4[0] == '/') {
        mainExecutablePathPtr = &(dyldConfig->mainExecutablePath_18_4);
    } else {
        assert(mainExecutablePathPtr != 0);
    }

    kern_return_t ret = builtin_vm_protect(mach_task_self(), (mach_vm_address_t)dyldConfig, sizeof(dyldConfig), false, PROT_READ | PROT_WRITE);
    if(ret != KERN_SUCCESS) {
        assert(os_tpro_is_supported());
        os_thread_self_restrict_tpro_to_rw();
    }
    *mainExecutablePathPtr = newPath;
    
    // in iOS 27, the length is also cached, it's at +0x28
    if(@available(iOS 27.0, *)) {
        dyldConfig->mainExecutablePathLen_27_0 = strlen(newPath);
    }
    
    if(ret != KERN_SUCCESS) {
        os_thread_self_restrict_tpro_to_ro();
    }

    return 0;
}

void overwriteExecPath(const char *newExecPath) {
    // dyld4 stores executable path in a different place (iOS 15.0 +)
    // https://github.com/apple-oss-distributions/dyld/blob/ce1cc2088ef390df1c48a1648075bbd51c5bbc6a/dyld/DyldAPIs.cpp#L802
    int (*orig__NSGetExecutablePath)(void* dyldPtr, char* buf, uint32_t* bufsize);
    performHookDyldApi("_NSGetExecutablePath", 2, (void**)&orig__NSGetExecutablePath, hook__NSGetExecutablePath_overwriteExecPath);
    _NSGetExecutablePath((char*)newExecPath, NULL);
    // put the original function back
    performHookDyldApi("_NSGetExecutablePath", 2, (void**)&orig__NSGetExecutablePath, orig__NSGetExecutablePath);
}

static void *getAppEntryPoint(void *handle) {
    uint32_t entryoff = 0;
    const struct mach_header_64 *header = (struct mach_header_64 *)getGuestAppHeader();
    uint8_t *imageHeaderPtr = (uint8_t*)header + sizeof(struct mach_header_64);
    struct load_command *command = (struct load_command *)imageHeaderPtr;
    for(int i = 0; i < header->ncmds; ++i) {
        if(command->cmd == LC_MAIN) {
            struct entry_point_command ucmd = *(struct entry_point_command *)imageHeaderPtr;
            entryoff = ucmd.entryoff;
            break;
        }
        imageHeaderPtr += command->cmdsize;
        command = (struct load_command *)imageHeaderPtr;
    }
    assert(entryoff > 0);
    return (void *)header + entryoff;
}

NSString *LCPrepareGuestExtension(NSDictionary *request) {
    // Unlike an app launch, this process already has a live system extension
    // context. Only prepare the guest environment and load its request handler.
    lcMainBundle = NSBundle.mainBundle;
    lcUserDefaults = NSUserDefaults.standardUserDefaults;
    isLiveProcess = true;
    lcAppUrlScheme = @"liveprocess";
    lcSharedDefaults = [[NSUserDefaults alloc] initWithSuiteName:LCSharedUtils.appGroupID];
    lcAppGroupPath = [request[@"appGroupPath"] length] ? request[@"appGroupPath"] : nil;
    guestAppInfo = request[@"guestAppInfo"];
    guestContainerInfo = request[@"guestContainerInfo"];

    static NSMutableArray<NSURL *> *accessedURLs;
    accessedURLs = [NSMutableArray array];
    for (NSData *bookmark in request[@"bookmarks"]) {
        NSError *error = nil;
        BOOL stale = NO;
        NSURL *url = [NSURL URLByResolvingBookmarkData:bookmark options:0 relativeToURL:nil bookmarkDataIsStale:&stale error:&error];
        if (!url || ![url startAccessingSecurityScopedResource]) {
            return error.localizedDescription ?: @"Unable to access the guest extension or its container";
        }
        [accessedURLs addObject:url];
    }
    NSString *bundlePath = request[@"bundlePath"];
    NSString *appPath = request[@"appBundlePath"];
    NSString *homePath = request[@"containerPath"];
    NSString *lcHomePath = request[@"lcHomePath"];

    NSBundle *bundle = [NSBundle bundleWithPath:bundlePath];

    lcGuestAppId = bundle.bundleIdentifier;
    NSString *originalHome = NSHomeDirectory();
    setenv("LP_HOME_PATH", originalHome.fileSystemRepresentation, 1);
    setenv("LC_HOME_PATH", lcHomePath.fileSystemRepresentation, 1);
    setenv("HOME", homePath.fileSystemRepresentation, 1);
    setenv("CFFIXED_USER_HOME", homePath.fileSystemRepresentation, 1);
    setenv("TMPDIR", [[homePath stringByAppendingPathComponent:@"tmp"] stringByAppendingString:@"/"].fileSystemRepresentation, 1);
    overwriteMainNSBundle(bundle);
    overwriteMainCFBundle();
    const char *executablePath = strdup(bundle.executablePath.fileSystemRepresentation);
    *_CFGetProcessPath() = executablePath;
    overwriteExecPath(executablePath);
    NUDGuestHooksInit();
    NSFMGuestExtensionHooksInit(request[@"parentContainerPath"]);
    NSURLSCGuestHooksInit();

    if (checkJITEnabled()) init_bypassDyldLibValidation();
    DyldHooksInit(false, true, 0);
    appMainImageIndex = _dyld_image_count();
    __block void *handle = NULL;
    void (^load)(void) = ^{
        handle = dlopen_nolock(bundle.executablePath.fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL | RTLD_FIRST);
    };
    NSDictionary *patchInfo = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:@"LCAppExtension.plist"]];
    if (@available(iOS 27.0, *)) {
        if ([patchInfo[@"segCountMismatch"] boolValue]) bypass_linkedit_checks(load);
        else load();
    } else {
        load();
    }
    if (!handle) {
        const char *error = dlerror();
        return error ? @(error) : @"Unable to load the guest extension";
    }
    appExecutableHandle = handle;
    return nil;
}

NSString *LCRunGuestExtensionWithArgs(NSDictionary *request, int argc, char *argv[], char *envp[], char *apple[]) {
    lcMainBundle = NSBundle.mainBundle;
    lcUserDefaults = NSUserDefaults.standardUserDefaults;
    [LCSharedUtils certificatePassword];
    isLiveProcess = true;
    lcAppUrlScheme = @"liveprocess";
    lcSharedDefaults = [[NSUserDefaults alloc] initWithSuiteName:LCSharedUtils.appGroupID];
    lcAppGroupPath = [request[@"appGroupPath"] length] ? request[@"appGroupPath"] : nil;
    guestAppInfo = request[@"guestAppInfo"];
    guestContainerInfo = request[@"guestContainerInfo"];

    static NSMutableArray<NSURL *> *accessedURLs;
    accessedURLs = [NSMutableArray array];
    for (NSData *bookmark in request[@"bookmarks"]) {
        NSError *error = nil;
        BOOL stale = NO;
        NSURL *url = [NSURL URLByResolvingBookmarkData:bookmark options:0 relativeToURL:nil bookmarkDataIsStale:&stale error:&error];
        if (!url || ![url startAccessingSecurityScopedResource]) {
            return error.localizedDescription ?: @"无法访问客 App 扩展或其容器";
        }
        [accessedURLs addObject:url];
    }
    NSString *bundlePath = request[@"bundlePath"];
    NSString *homePath = request[@"containerPath"];
    NSString *lcHomePath = request[@"lcHomePath"];

    NSBundle *bundle = [NSBundle bundleWithPath:bundlePath];

    lcGuestAppId = bundle.bundleIdentifier;
    NSString *originalHome = NSHomeDirectory();
    setenv("LP_HOME_PATH", originalHome.fileSystemRepresentation, 1);
    setenv("LC_HOME_PATH", lcHomePath.fileSystemRepresentation, 1);
    setenv("HOME", homePath.fileSystemRepresentation, 1);
    setenv("CFFIXED_USER_HOME", homePath.fileSystemRepresentation, 1);
    setenv("TMPDIR", [[homePath stringByAppendingPathComponent:@"tmp"] stringByAppendingString:@"/"].fileSystemRepresentation, 1);
    overwriteMainNSBundle(bundle);
    overwriteMainCFBundle();
    const char *executablePath = strdup(bundle.executablePath.fileSystemRepresentation);
    *_CFGetProcessPath() = executablePath;
    overwriteExecPath(executablePath);
    NUDGuestHooksInit();
    NSFMGuestExtensionHooksInit(request[@"parentContainerPath"]);
    NSURLSCGuestHooksInit();
    GuestExtensionHooksInit();

    if (checkJITEnabled()) init_bypassDyldLibValidation();
    DyldHooksInit(false, true, 0);
    appMainImageIndex = _dyld_image_count();
    __block void *handle = NULL;
    void (^load)(void) = ^{
        handle = dlopen_nolock(bundle.executablePath.fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL | RTLD_FIRST);
    };
    NSDictionary *patchInfo = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:@"LCAppExtension.plist"]];
    if (@available(iOS 27.0, *)) {
        if ([patchInfo[@"segCountMismatch"] boolValue]) bypass_linkedit_checks(load);
        else load();
    } else {
        load();
    }
    if (!handle) {
        const char *error = dlerror();
        return error ? @(error) : @"无法加载客 App 扩展";
    }
    appExecutableHandle = handle;

    appMain = getAppEntryPoint(handle);
    if (!appMain) {
        return @"找不到主入口点";
    }
    appMain(argc, argv, envp);

    return nil;
}

// 第一百零八版：共享回退里 containerURL 的经典路限时版。段内
// 唯一对 containermanagerd 的同步调用——本机容器身份是坏的
// （改过宿主包名、双份 LC 并存，containerURL 实测为空），守护
// 进程冷态/身份混乱时这一下耗时不可控。仅经典路（待确认标记
// 在场）走限时：3 秒没回就按「拿不到容器」处理，与今天返回
// nil 的后续完全一致（guestAppInfo 仍为空、走同一个找不到
// App 包的报错返回），把无声被看门狗杀换成有记录的报错。
// 多任务路（LiveProcess，标记不在场）保持原调用，一字不变。
static NSURL *CZFClassicContainerURLBounded(NSString *groupID, BOOL *outTimedOut) {
    if (outTimedOut) {
        *outTimedOut = NO;
    }
    // 第一百一十九版：标记在场与否改查进程全局（LiveContainerMain
    // 入口读一次存好，见 CZFClassicTraceSetMarker）——本函数在
    // invokeAppMain 窗口内，不再为判标记现读偏好。标记在本程
    // 内只在 invokeAppMain 末尾（beforeClear 后）才删，晚于本
    // 函数全部调用点，入口值与现读值恒等。
    if (!CZFClassicTraceMarkerPresent()) {
        return [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:groupID];
    }
    __block NSURL *result = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        result = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:groupID];
        dispatch_semaphore_signal(sem);
    });
    long timedOut = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)));
    if (timedOut != 0) {
        if (outTimedOut) {
            *outTimedOut = YES;
        }
        return nil;
    }
    return result;
}

// 第一百一十二版：证书密码读的经典路限时版。v110 刷盘后的
// 第一份可信打点（用户 2026-12-01 21:32，涂料配色）确证死点
// 在 enter→afterWait 窗口内，窗口第一个动作就是
// LCSharedUtils.certificatePassword——读 App Group 共享套件
// 的 LCCertificatePassword、无则回退标准域。LiveContainerMain
// 里只建了套件对象、没读过任何键（经典路 selectedApp 在场时
// do-while 提前 break，扩展启动那几行套件读轮不到），这是本
// 进程对套件域的首次按键读；本机容器身份损坏（改包名、双份
// 并存、containerURL 为空）时守护进程对该域的惰性激活可能久
// 不回话，进程被看门狗无声杀掉（第二次点能开＝第一次把守护
// 进程问热了；宿主侧另有 CZFPrewarmCertSuiteRead 预热同一条
// 路）。仅经典路（待确认标记在场）走限时：3 秒没回按「读不
// 到密码」处理。合法性已逐路核过：本进程内该值的消费者只有
// 打点 extra（cert=0/1）与下方 JIT 门，两处都只看 nil 与否，
// 超时 nil 与「本来就没这个键」的 nil 输入完全一致、下游逐
// 路相同（无证书装机每次经典启动都走这条路）；签名在宿主侧
// 用宿主自己的读完成，不经此函数。多任务路（标记不在场）
// 保持原调用，一字不变。
static NSString *CZFClassicCertificatePasswordBounded(BOOL *outTimedOut) {
    if (outTimedOut) {
        *outTimedOut = NO;
    }
    // 第一百一十九版：同 CZFClassicContainerURLBounded——标记
    // 改查进程全局，本函数位于 beforeCertRead→afterCertRead
    // 窗口正中，不再现读偏好判标记。
    if (!CZFClassicTraceMarkerPresent()) {
        return LCSharedUtils.certificatePassword;
    }
    __block NSString *result = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        result = LCSharedUtils.certificatePassword;
        dispatch_semaphore_signal(sem);
    });
    long timedOut = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)));
    if (timedOut != 0) {
        if (outTimedOut) {
            *outTimedOut = YES;
        }
        return nil;
    }
    return result;
}

static NSString* invokeAppMain(NSString *selectedApp, NSString *selectedContainer, BOOL czfWaitForDebugger, NSString *czfHostUrlScheme, NSString *czfSideStoreContainerPath, int argc, char *argv[]) {
    NSString *appError = nil;
    // 第一百零五版：装载段打点（仅经典路写，机制见 LCSharedUtils
    // 的 CZFClassicTraceAdd）。每步一行、只写时间戳，不改本函数
    // 任何时序、条件与返回值；进程若死在某步之后，下次宿主冷
    // 启动失败记录里就能看到步进与各步耗时。
    CZFClassicTraceAdd(@"enter");
    // 第一百三十七版 [MT] 探针：多任务路（经典标记不在场）
    // 的装载入口里程碑；经典路不重复记（自有通道在写）。
    if (!CZFClassicTraceMarkerPresent()) {
        CZFMTTraceAdd(@"guestInvoke", selectedApp);
    }
    // 第一百零八版细打点：v105/v106 实测死点落在 enter→
    // afterBookmark 这一大段里，本版在段内再切四刀
    // （afterJITGate / afterAppInfo / afterBundle /
    // beforeBookmark），extra 带分支信息（有没有证书、走没走
    // 共享回退、客有没有 doUseLCBundleId、容器几个、有没有
    // 书签），下次失败记录能把死点夹到一小段。仍是只写时间
    // 戳，不改本函数任何时序、条件与返回值。
    // 第一百一十二版：窗口内第一个读（证书密码，共享套件）
    // 前后再切两刀，配合限时兜底的 certReadTimeout 步——下次
    // 失败记录停在 beforeCertRead 之后、afterCertRead 之前即
    // 坐实死在这个读上；出现 certReadTimeout 则是兜底拦下了
    // 它、进程已按读不到密码的既有路继续走。取数走限时版，
    // 本处与下方 JIT 门共用这一次结果（原为两处各读一次；
    // 中间只隔一个标准域布尔读、无人写这个键，取值等价）。
    CZFClassicTraceAdd(@"beforeCertRead");
    BOOL czfCertReadTimedOut = NO;
    NSString *czfCertPassword = CZFClassicCertificatePasswordBounded(&czfCertReadTimedOut);
    if (czfCertReadTimedOut) {
        CZFClassicTraceAdd(@"certReadTimeout");
    }
    CZFClassicTraceAdd(@"afterCertRead");
    BOOL czfHasCert = czfCertPassword != nil;
    // 第一百一十四版：v112 真机打点（用户 2026-12-02 00:13，涂料
    // 配色）走到 afterCertRead +4ms、死在其后——证书读彻底排除，
    // 死点被夹到 afterCertRead 与 afterWait 之间。逐行核过这段：
    // 可执行代码只有 czfHasCert 指针比较（无 I/O）、下面这个
    // LCWaitForDebugger 标准域布尔读（lcUserDefaults 即
    // standardUserDefaults、走 cfprefsd）、键为真才有的
    // sleep(100)，以及 afterWait 这步打点写入本身。本版在布尔
    // 读前后各切一刀：记录停在 beforeWaitRead 后＝死在布尔读、
    // sleep 或 afterWaitRead 的写入里；走到 afterWaitRead 却没
    // 有 afterWait＝死在打点写入本身。嫌疑登记（只登记、本版不
    // 动）：打点写入含全域 synchronize、经 cfprefsd 落盘，本机
    // 偏好/容器守护链路已证损坏（小组件自检 containerURL 为
    // 空），若日后坐实死在写入里，候选修法是打点改走普通文件
    // write+fsync、绕开 cfprefsd。本版只加打点，零行为变更。
    // 第一百一十七版：上面登记的候选修法落地——打点已改文件
    // 通道先行（write+fsync、不经 cfprefsd，defaults 同写保
    // 底）；且本窗口唯一的读（LCWaitForDebugger）已挪到
    // LiveContainerMain 与 selected 等读同点执行、结果以参数
    // 传入（见 LiveContainerMain 里的注释），这两步现在夹住的
    // 只有键为真时的 sleep(100)。窗口内就此只剩 czfHasCert
    // 指针比较与打点写入本身：下次文件通道的记录停在哪一步，
    // 死点就在那一步的写入或其后的指针比较，再无可推诿的读。
    // 第一百一十九版：v117 真机记录显示本窗口约 6ms 走完后仍
    // 卡死约 20 秒——defaults 同写就此撤掉、打点改纯文件（每
    // 步不再两读一写一次全域同步），判标记与窗口内剩余的标
    // 准域读（LCIgnoreJITOnLaunch、hostUrlScheme、
    // specifiedSideStoreContainerPath）全部前挪到
    // LiveContainerMain 入口同批读完。本窗口现在只剩指针比
    // 较、键为真时的 sleep(100) 与文件追加写。
    CZFClassicTraceAdd(@"beforeWaitRead");
    // 第一百二十四版：经典路（待确认标记在场）跳过这段睡眠。
    // 定案证据：用户 2026-12-02 崩溃日志（3.8.795）——进程启
    // 动正好 20.00 秒被 FRONTBOARD 以 0x8BADF00D（进程启动
    // 看门狗）杀死，主线程栈 sleep → invokeAppMain +500，死
    // 点就是这个 sleep(100)：经典进程处于 20 秒启动看门狗
    // 下，键为真时睡 100 秒必被杀。sleep 与键读本身是上游原
    // 装（与上游 LCBootstrap 逐字一致），病在本机标准域里这
    // 个值为真（写入方之一是 fork 独有的设置备份恢复，本版
    // 已把该键移出备份表断复活链）。此处再断一道：标记在场
    // ＝经典客进程，直接不睡、其余流程逐字不变。多任务/
    // LiveProcess 路（标记不在场）保留上游原语义，等待调试
    // 器在那条路上仍可用（那条路不在这个看门狗预算里）。
    if(czfWaitForDebugger && !CZFClassicTraceMarkerPresent()) {
        sleep(100);
    }
    CZFClassicTraceAdd(@"afterWaitRead");
    // 第一百二十七版：后半段补步进。v124 绕开 sleep 后经典启
    // 动能开，但残留「首开死、二开成」（用户 2026-12-02
    // 18:20 定性：第一下闪退、不会自己重开、手点第二次才打
    // 开）——第一下死在本步之后、beforeClear 之间的后半段。
    // 这段此前只有 v108 的粗点（afterAppInfo / afterBundle /
    // beforeBookmark / afterBookmark / afterNUD / afterSecItem /
    // afterDyldInit / dlopenBegin / dlopenEnd / bundleLoaded /
    // beforeClear），容器切换完成点、伪装钩子段、TweakLoader
    // 实际 dlopen 注入、loadAndReturnError 本体、跳进客 main
    // 前都没有步。本版补八步：afterTweakSetup（tweak 目录与
    // TweakLoader 软链备好后）、afterHomeSwitch（新 HOME 定
    // 下、目录建好、容器登记后）、afterSpoofHooks（IDFV/指纹/
    // 定位伪装钩子装完后）、beforeTweakLoad / afterTweakLoad
    // （TweakLoader 与 SideStoreSupport 的 dlopen 注入前后）、
    // beforeBundleLoad（loadAndReturnError 之前）、
    // afterEntryPoint（客 main 入口找到后）、beforeJump（清标
    // 记后、跳进客 main 前的最后一步）。每步只走现成的
    // CZFClassicTraceAdd 单行文件追加，不改任何调用顺序、参
    // 数与返回值；武装已在 LCSharedUtils 恢复（v122 关停实
    // 验结论：打点无罪，见彼处注）。本版纯诊断、零行为变更。
    // 第一百一十版：enter→afterJITGate 窗口内再切一刀。
    // afterWait 之前只有两件读：证书密码（共享套件+标准域；
    // 第一百一十二版更正：套件与 appGroupID 虽已在
    // LiveContainerMain 里建好/算好，但经典路进本函数前没有
    // 任何先行读键，这是本进程对套件域的首次按键读、不是
    // 缓存读，详见上方 CZFClassicCertificatePasswordBounded
    // 注释）与等调试器开关（标准域读）；
    // 之后是 JIT 门本身（无证书才进，checkJITEnabled 是
    // access+csops 纯系统调用、循环上界约 1.1 秒且失败走
    // 优雅报错返回）。配合 LCSharedUtils 的打点刷盘修复，
    // 下次失败记录停在哪一刀即确证死点在哪一段。
    CZFClassicTraceAdd(@"afterWait");
    if (!czfCertPassword && !isSideStore && !isLiveProcess) {
        // First of all, let's check if we have JIT
        for (int i = 0; i < 10 && !checkJITEnabled(); i++) {
            usleep(1000*100);
        }
        if (!checkJITEnabled()) {
            appError = @"JIT 未启用。如果想不用 JIT 使用 LiveContainer，请先在设置里配置免JIT模式。";
            return appError;
        }
    }
    CZFClassicTraceAddWithExtra(@"afterJITGate", czfHasCert ? @"cert=1" : @"cert=0");

    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *docPath = [NSString stringWithFormat:@"%s/Documents", getenv("LC_HOME_PATH")];
    
    NSURL *appGroupFolder = nil;
    
    NSString *bundlePath = 0;
    if(!isSideStore) {
        bundlePath = [NSString stringWithFormat:@"%@/Applications/%@", docPath, selectedApp];
    } else if (isLiveProcess) {
        bundlePath = [[NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"Frameworks/SideStoreApp.framework"] path];
    } else {
        bundlePath = [[NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Frameworks/SideStoreApp.framework"] path];
    }
    

    guestAppInfo = [NSDictionary dictionaryWithContentsOfFile:[NSString stringWithFormat:@"%@/LCAppInfo.plist", bundlePath]];

    // not found locally, let's look for the app in shared folder
    if(!guestAppInfo) {
        // 第一百零八版：经典路走限时版容器查询（见上方
        // CZFClassicContainerURLBounded），超时打点留证后按
        // 拿不到容器处理；多任务路在该函数内走原调用。
        BOOL czfAppGroupTimedOut = NO;
        NSURL *appGroupPath = CZFClassicContainerURLBounded([LCSharedUtils appGroupID], &czfAppGroupTimedOut);
        if (czfAppGroupTimedOut) {
            CZFClassicTraceAdd(@"appGroupTimeout");
        }
        appGroupFolder = [appGroupPath URLByAppendingPathComponent:@"LiveContainer"];
        bundlePath = [NSString stringWithFormat:@"%@/Applications/%@", appGroupFolder.path, selectedApp];
        guestAppInfo = [NSDictionary dictionaryWithContentsOfFile:[NSString stringWithFormat:@"%@/LCAppInfo.plist", bundlePath]];
        isSharedBundle = true;
    }
    CZFClassicTraceAddWithExtra(@"afterAppInfo", isSharedBundle ? @"shared=1" : @"shared=0");
    
    if(!guestAppInfo) {
        return @"找不到 App 包！无法读取 LCAppInfo.plist。";
    }
    
    if([guestAppInfo[@"doUseLCBundleId"] boolValue] ) {
        NSMutableDictionary* infoPlist = [NSMutableDictionary dictionaryWithContentsOfFile:[NSString stringWithFormat:@"%@/Info.plist", bundlePath]];
        CFErrorRef error = NULL;
        void* taskSelf = SecTaskCreateFromSelf(NULL);
        // L14-1：L10-14 同款——扩展进程（LiveProcess）里 SecTaskCreateFromSelf
        // 可能返回 NULL，未判空就调 SecTaskCopyValueForEntitlement /
        // CFRelease(NULL) 会崩；doUseLCBundleId 的客端走这里。3.8.495（L14）
        CFTypeRef value = taskSelf ? SecTaskCopyValueForEntitlement(taskSelf, CFSTR("application-identifier"), &error) : NULL;
        if (taskSelf) CFRelease(taskSelf);
        if (value) {
            NSString *entStr = (__bridge NSString *)value;
            CFRelease(value);
            NSRange dotRange = [entStr rangeOfString:@"."];
            if (dotRange.location != NSNotFound) {
                NSString *expectedBundleId = [entStr substringFromIndex:dotRange.location + 1];
                if(![infoPlist[@"CFBundleIdentifier"] isEqualToString:expectedBundleId]) {
                    infoPlist[@"CFBundleIdentifier"] = expectedBundleId;
                    [infoPlist writeBinToFile:[NSString stringWithFormat:@"%@/Info.plist", bundlePath] atomically:YES];
                }
            }
        }
    }
    
    NSBundle *appBundle = [[NSBundle alloc] initWithPathForMainBundle:bundlePath];
    
    if(!appBundle) {
        return @"找不到 App";
    }
    
    // find container in Info.plist
    NSString* dataUUID = selectedContainer;
    if(!dataUUID) {
        dataUUID = guestAppInfo[@"LCDataUUID"];
    }

    if(dataUUID == nil) {
        return @"找不到容器！";
    }
    CZFClassicTraceAddWithExtra(@"afterBundle", [guestAppInfo[@"doUseLCBundleId"] boolValue] ? @"lcid=1" : @"lcid=0");
    
    if(isLiveProcess && !isSideStore) {
        // 第一百一十九版：值改用 LiveContainerMain 入口预读的
        // 参数（该键由 LiveProcess/main.m 在进 LiveContainerMain
        // 前刚写入、本进程内其后无人再写，入口值与此处现读恒
        // 等）；删除动作留在原地、时机不变。
        lcAppUrlScheme = czfHostUrlScheme;
        [lcUserDefaults removeObjectForKey:@"hostUrlScheme"];
    }
    
    NSError *error;

    // Setup tweak loader
    NSString *tweakFolder = nil;
    if (isSharedBundle) {
        tweakFolder = [appGroupFolder.path  stringByAppendingPathComponent:@"Tweaks"];
    } else {
        tweakFolder = [docPath stringByAppendingPathComponent:@"Tweaks"];
    }
    setenv("LC_GLOBAL_TWEAKS_FOLDER", tweakFolder.UTF8String, 1);

    // Update TweakLoader symlink
    NSString *tweakLoaderPath = [tweakFolder stringByAppendingPathComponent:@"TweakLoader.dylib"];
    if (![fm fileExistsAtPath:tweakLoaderPath]) {
        remove(tweakLoaderPath.UTF8String);
        NSString *bundlePath = NSBundle.mainBundle.bundlePath;
        if([bundlePath hasSuffix:@"PlugIns/LiveProcess.appex"]) {
            // traverse back to LiveContainer.app
            bundlePath = bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        }
        NSString *target = [bundlePath stringByAppendingPathComponent:@"Frameworks/TweakLoader.dylib"];
        symlink(target.UTF8String, tweakLoaderPath.UTF8String);
    }

    // 第一百二十七版步进：tweak 目录与 TweakLoader 软链备好。
    CZFClassicTraceAdd(@"afterTweakSetup");

    // If JIT is enabled, bypass library validation so we can load arbitrary binaries
    bool isJitEnabled = checkJITEnabled();
    if (isJitEnabled) {
        init_bypassDyldLibValidation();
    }

    // Locate dyld image name address
    const char **path = _CFGetProcessPath();
    const char *oldPath = *path;
    
    // Overwrite @executable_path
    const char *appExecPath = appBundle.executablePath.fileSystemRepresentation;
    *path = appExecPath;
    overwriteExecPath(appExecPath);
    
    // Overwrite NSUserDefaults
    if([guestAppInfo[@"doUseLCBundleId"] boolValue]) {
        lcGuestAppId = guestAppInfo[@"LCOrignalBundleIdentifier"];
    } else {
        lcGuestAppId = appBundle.bundleIdentifier;
        
    }

    // Overwrite home and tmp path
    NSString *newHomePath = nil;
    NSArray<NSDictionary*>* containers = guestAppInfo[@"LCContainers"];
    NSURL* bookmarkURL = nil;

    // 第一百零八版细打点：进容器循环前留一步，extra 记容器
    // 个数；afterBookmark 带 bookmark 标记，区分「循环里根本
    // 没书签」与「真去解析了书签」。
    BOOL czfBookmarkRan = NO;
    CZFClassicTraceAddWithExtra(@"beforeBookmark", [NSString stringWithFormat:@"containers=%lu", (unsigned long)([containers isKindOfClass:NSArray.class] ? containers.count : 0)]);

    // see if the container contains a bookmark. if so, resolve it and report error upon failure.
    if(containers && [containers isKindOfClass:NSArray.class]) {
        for(NSDictionary* container in containers){
            if(![container isKindOfClass:NSDictionary.class]) {
                continue;
            }
            if([container[@"folderName"] isEqualToString:dataUUID]) {
                NSData* bookmarkData = container[@"bookmarkData"];
                if(bookmarkData && [bookmarkData isKindOfClass:NSData.class]) {
                    // we will be killed by watchdog before timedout, so we set this error beforehand.
                    [lcUserDefaults setObject:@"解析数据存储书签超时，数据存储可能不在线。" forKey:@"error"];
                    czfBookmarkRan = YES;
                    NSError* err = nil;
                    BOOL isStale = false;
                    bookmarkURL = [NSURL URLByResolvingBookmarkData:bookmarkData options:0 relativeToURL:nil bookmarkDataIsStale:&isStale error:&err];
                    bool access = [bookmarkURL startAccessingSecurityScopedResource];
                    if(!bookmarkURL || !access) {
                        // stringByAppendingString 会把 "%@" 原样留在报错文案里（它本是 format 占位），且书签解出但 startAccessing 失败时 err 是 nil，append nil 会抛 NSInvalidArgumentException、进程直接死掉而不是报这句错。
                        NSString *detail = err.localizedDescription ?: @"";
                        return [NSString stringWithFormat:@"书签解析失败或无法访问容器。你可能需要重新添加数据存储。%@", detail];
                    }
                    [lcUserDefaults removeObjectForKey:@"error"];
                }
                break;
            }
        }
    }
    CZFClassicTraceAddWithExtra(@"afterBookmark", czfBookmarkRan ? @"bookmark=1" : @"bookmark=0");

    if(isSideStore) {
        if(isLiveProcess) {
            // 第一百一十九版：同 hostUrlScheme——值改用入口预读
            // 参数（LiveProcess/main.m 写入、本进程内无人再写），
            // 删除动作留在原地、时机不变。
            newHomePath = czfSideStoreContainerPath;
            [lcUserDefaults removeObjectForKey:@"specifiedSideStoreContainerPath"];
        } else {
            newHomePath = [docPath stringByAppendingPathComponent:@"SideStore"];
        }
    } else if (bookmarkURL) {
        newHomePath = bookmarkURL.path;
    } else if(isSharedBundle) {
        newHomePath = [NSString stringWithFormat:@"%@/Data/Application/%@", appGroupFolder.path, dataUUID];
        
    } else {
        newHomePath = [NSString stringWithFormat:@"%@/Data/Application/%@", docPath, dataUUID];
    }
    
    
    NSString *newTmpPath = [newHomePath stringByAppendingPathComponent:@"tmp"];
    remove(newTmpPath.UTF8String);
    symlink(getenv("TMPDIR"), newTmpPath.UTF8String);
    
    if([guestAppInfo[@"doSymlinkInbox"] boolValue]) {
        NSString* inboxSymlinkPath = [NSString stringWithFormat:@"%s/%@-Inbox", getenv("TMPDIR"), [appBundle bundleIdentifier]];
        NSString* inboxPath = [newHomePath stringByAppendingPathComponent:@"Inbox"];
        
        if (![fm fileExistsAtPath:inboxPath]) {
            [fm createDirectoryAtPath:inboxPath withIntermediateDirectories:YES attributes:nil error:&error];
        }
        // 3.8.521（L47）：旧链接必须先清——inboxSymlinkPath 在共享
        // TMPDIR 里（同包名多开分身共用一个，见 NSExtension+GuestHooks
        // 的 containerPath：按包名分容器、不按 dataUUID 分）。
        // 原来的 fileExistsAtPath 会跟软链：旧链接还在、但指向的
        // 旧容器已删时判不存在，整个分支跳过，symlink() 再因
        // EEXIST 失败，新容器继续用旧容器的 Inbox，分享进来的
        // 文件落到上一个容器里。改用 attributesOfItemAtPath
        // （lstat，不跟软链）认链接本身：是软链就先删（只删链
        // 接不跟目标），是实目录仍按旧逻辑迁移内容再删。
        NSString* linkFileType = [fm attributesOfItemAtPath:inboxSymlinkPath error:&error][NSFileType];
        if(linkFileType == NSFileTypeDirectory) {
            NSArray* contents = [fm contentsOfDirectoryAtPath:inboxSymlinkPath error:&error];
            for(NSString* content in contents) {
                [fm moveItemAtPath:[inboxSymlinkPath stringByAppendingPathComponent:content] toPath:[inboxPath stringByAppendingPathComponent:content] error:&error];
            }
            [fm removeItemAtPath:inboxSymlinkPath error:&error];
        } else if(linkFileType == NSFileTypeSymbolicLink) {
            [fm removeItemAtPath:inboxSymlinkPath error:&error];
        }
        

        symlink(inboxPath.UTF8String, inboxSymlinkPath.UTF8String);
    } else {
        NSString* inboxSymlinkPath = [NSString stringWithFormat:@"%s/%@-Inbox", getenv("TMPDIR"), [appBundle bundleIdentifier]];
        NSDictionary* targetAttribute = [fm attributesOfItemAtPath:inboxSymlinkPath error:&error];
        if(targetAttribute) {
            if(targetAttribute[NSFileType] == NSFileTypeSymbolicLink) {
                [fm removeItemAtPath:inboxSymlinkPath error:&error];
            }
        }

    }
    
    setenv("CFFIXED_USER_HOME", newHomePath.UTF8String, 1);
    setenv("HOME", newHomePath.UTF8String, 1);
    // we don't change TMP's env in case some apps clear cache by directly deleting the tmp folder,
    // which if symlinked, the new tmp cannot be recreated (#1040, #1125) or the app may camplain about the tmp folder being a symlimk (#884)

    // Setup directories
    NSArray *dirList = @[@"Library/Caches", @"Library/Cookies", @"Documents", @"SystemData"];
    for (NSString *dir in dirList) {
        NSString *dirPath = [newHomePath stringByAppendingPathComponent:dir];
        [fm createDirectoryAtPath:dirPath withIntermediateDirectories:YES attributes:nil error:nil];
    }
    
    NSString* containerInfoPath = [newHomePath stringByAppendingPathComponent:@"LCContainerInfo.plist"];
    guestContainerInfo = [NSDictionary dictionaryWithContentsOfFile:containerInfoPath];
    
    [LCSharedUtils setContainerUsingByLC:lcAppUrlScheme folderName:dataUUID auditToken:0];

    // 第一百二十七版步进：数据容器切换完成（书签解析、新
    // HOME 选定、HOME/CFFIXED_USER_HOME 已设、tmp/Inbox 软链
    // 与目录建好、LCContainerInfo 已读、容器已登记）。
    CZFClassicTraceAdd(@"afterHomeSwitch");

    // Overwrite NSBundle
    overwriteMainNSBundle(appBundle);

    // Overwrite CFBundle
    overwriteMainCFBundle();

    // Overwrite executable info
    if(!appBundle.executablePath) {
        return @"找不到 App 的可执行文件。请尝试强制重签或重新安装这个 App。";
    }

    NSMutableArray<NSString *> *objcArgv = NSProcessInfo.processInfo.arguments.mutableCopy;
    objcArgv[0] = appBundle.executablePath;
    [NSProcessInfo.processInfo performSelector:@selector(setArguments:) withObject:objcArgv];
    NSProcessInfo.processInfo.processName = appBundle.infoDictionary[@"CFBundleExecutable"];
    *_CFGetProgname() = NSProcessInfo.processInfo.processName.UTF8String;
    Class swiftNSProcessInfo = NSClassFromString(@"_NSSwiftProcessInfo");
    if(swiftNSProcessInfo) {
        // Swizzle the arguments method to return the ObjC arguments
        SEL selector = @selector(arguments);
        method_setImplementation(class_getInstanceMethod(swiftNSProcessInfo, selector), class_getMethodImplementation(NSProcessInfo.class, selector));
    }
    
    // hook NSUserDefault before running libraries' initializers
    NUDGuestHooksInit();
    CZFClassicTraceAdd(@"afterNUD");
    if (!isLiveProcess && [guestAppInfo[@"helperProcessesSupport"] boolValue]) {
        NSExtensionGuestHooksInit(appBundle.bundleURL, [NSURL fileURLWithPath:newHomePath isDirectory:YES]);
    }
    // 跳过三个hook以匹配二合一版行为，修复后台"App已被终止"（2026-10-19）
    // if(!isSideStore) {
    //     SecItemGuestHooksInit();
    //     NSFMGuestHooksInit();
    //     initDead10ccFix();
    // }
    // （原“防终止”开关已移除：实测无保活作用，保持不启用）
    // 例外：多开隔离容器必须重新启用钥匙串/AppGroup 钩子。
    // 根因实证（2026-10-27 Muse/Muse5）：v189/v190 只改了容器
    // plist 里的 isolateAppGroup/keychainGroupId，但上面两个钩子
    // 全局禁用后，运行时根本没人读这些值——钥匙串仍走原访问组、
    // App Group 仍走真实共享路径，新空容器一启动就从共享钥匙串/
    // App Group 里把旧登录态读回来，表现为“登一个另一个自动登”。
    // 只对 isolateAppGroup==true 的容器开这两个钩子：单开 App
    // 保持 2026-10-19 后的行为不变，不会把终止问题带回来；
    // 多开的新实例改走自己的钥匙串组与 HOME/LCAppGroup，旧实例
    // 继续走原存储，两边各登各的。代价先说清：开钩子后新实例
    // 看不到旧共享钥匙串/App Group 里的旧登录，需要重登一次，
    // 这是隔离生效的表现，不是又坏了。
    // 3.8.372：SecItem 钩子对所有 App 都装（NSFM 仍只给隔离容器）。
    // 371 只加 entitlements 不起效：安装时重签的描述文件不含新加的阿里组，
    // 371 实测 entitled 仍是 128、vendorProbe 仍 -34018、导出仍 15。
    // 钥匙串想进备份，唯一路是钩子把它重定向到共享组（桥能读的 128 组里）。
    // 只开 SecItem 不开 NSFM：后台“App已被终止”是 2026-10-19 禁三个钩子
    // 的原因，NSFM（AppGroup 重定向）继续保持禁用以避开它。
    // 3.8.810（第一百三十六版·Mori 全白第二刀，一变量验证）：恢复 3.8.372
    // 之前的门控——SecItem 钩子只给隔离容器装，非隔离容器跳过，条件与
    // 2026-10-27（cc4d064f）定版逐字一致。背景：Mori 多任务全白，第一刀
    // （3.8.807 窗口容器底改透明）已排除、单 App VPN 用户已排除；审计
    // 第 3 名指向本钩子：无条件安装＋访问组改写（SecItem.m:118-160），
    // 启动早期先读自有组令牌的 App 拿到改道后的空结果、首帧永不出。
    // Mori 出画面即坐实；仍白则本名排除。代价先说清：非隔离 App 的
    // 钥匙串不再被重定向进共享组，钥匙串桥对这部分 App 的备份覆盖
    // 回到 3.8.372 之前的状态；隔离容器的隔离行为一字不变。
    if ([guestContainerInfo[@"isolateAppGroup"] boolValue]) {
        SecItemGuestHooksInit();
    }
    CZFClassicTraceAdd(@"afterSecItem");
    if ([guestContainerInfo[@"isolateAppGroup"] boolValue]) {
        NSFMGuestHooksInit();
    }

    if(isLiveProcess) {
        NSURLSCGuestHooksInit();
    }
    // ignore setting handler from guest app
    litehook_rebind_symbol(LITEHOOK_REBIND_GLOBAL, NSSetUncaughtExceptionHandler, hook_do_nothing, nil);
    
    BOOL hookDlopen = !isSideStore && !isSharedBundle && isLiveProcess;
    DyldHooksInit([guestAppInfo[@"hideLiveContainer"] boolValue], hookDlopen, [guestAppInfo[@"spoofSDKVersion"] unsignedIntValue]);
    CZFClassicTraceAdd(@"afterDyldInit");

    if([guestContainerInfo[@"spoofIdentifierForVendor"] boolValue]) {
        NSString* idForVendorStr = guestContainerInfo[@"spoofedIdentifierForVendor"];
        if([idForVendorStr isKindOfClass:NSString.class]) {
            NSUUID* idForVendorUUID = [[NSUUID UUID] initWithUUIDString:idForVendorStr];
            if(idForVendorUUID) {
                IDFVHookInit(idForVendorUUID);
            }
        }
    }

    // 设备指纹伪装（IDFA + 设备名 + 系统版本 + 机型 + 地区 + 代理）：与 IDFV
    // 同款，容器设置里开，值存在 LCContainerInfo.plist；各项
    // 各自独立，缺哪项就只 hook 有的那几项，不全量回落。
    if([guestContainerInfo[@"spoofDeviceFingerprint"] boolValue]) {
        NSString *spoofedIDFA = guestContainerInfo[@"spoofedAdvertisingIdentifier"];
        NSString *spoofedName = guestContainerInfo[@"spoofedDeviceName"];
        NSString *spoofedVersion = guestContainerInfo[@"spoofedSystemVersion"];
        NSString *spoofedMachine = guestContainerInfo[@"spoofedMachine"];
        NSString *spoofedRegion = guestContainerInfo[@"spoofedRegion"];
        NSString *spoofedProxyHost = guestContainerInfo[@"spoofedProxyHost"];
        NSInteger spoofedProxyPort = [guestContainerInfo[@"spoofedProxyPort"] integerValue];
        // D1 派生值（屏幕尺寸、locale/语言/时区）：Swift 侧随 plist
        // 传过来，客端直接用；老容器没有这几键，传 nil 走内置表回落。
        NSNumber *spoofedScreenWidth = guestContainerInfo[@"spoofedScreenWidth"];
        NSNumber *spoofedScreenHeight = guestContainerInfo[@"spoofedScreenHeight"];
        NSNumber *spoofedScreenScale = guestContainerInfo[@"spoofedScreenScale"];
        NSString *spoofedLocaleID = guestContainerInfo[@"spoofedLocaleIdentifier"];
        NSString *spoofedLanguage = guestContainerInfo[@"spoofedLanguage"];
        NSString *spoofedTimeZoneName = guestContainerInfo[@"spoofedTimeZoneName"];
        spoofedIDFA = czfValidatedPlistValue(spoofedIDFA, NSString.class);
        spoofedName = czfValidatedPlistValue(spoofedName, NSString.class);
        spoofedVersion = czfValidatedPlistValue(spoofedVersion, NSString.class);
        spoofedMachine = czfValidatedPlistValue(spoofedMachine, NSString.class);
        spoofedRegion = czfValidatedPlistValue(spoofedRegion, NSString.class);
        spoofedProxyHost = czfValidatedPlistValue(spoofedProxyHost, NSString.class);
        spoofedScreenWidth = czfValidatedPlistValue(spoofedScreenWidth, NSNumber.class);
        spoofedScreenHeight = czfValidatedPlistValue(spoofedScreenHeight, NSNumber.class);
        spoofedScreenScale = czfValidatedPlistValue(spoofedScreenScale, NSNumber.class);
        spoofedLocaleID = czfValidatedPlistValue(spoofedLocaleID, NSString.class);
        spoofedLanguage = czfValidatedPlistValue(spoofedLanguage, NSString.class);
        spoofedTimeZoneName = czfValidatedPlistValue(spoofedTimeZoneName, NSString.class);
        DeviceFingerprintHookInit(spoofedIDFA, spoofedName, spoofedVersion, spoofedMachine, spoofedRegion, spoofedProxyHost, spoofedProxyPort, spoofedScreenWidth, spoofedScreenHeight, spoofedScreenScale, spoofedLocaleID, spoofedLanguage, spoofedTimeZoneName);
    }

    // 虚拟定位（3.8.754，功能⑤第一阶段）：独立开关，与指纹
    // 伪装互不依赖；值同样在 LCContainerInfo.plist。经纬度
    // 两个都合法（纬度 -90...90、经度 -180...180；NaN 的范
    // 围比较恒 false 会被自然拒掉）才调 LocationSpoofHookInit
    // 装钩，缺/非法一律不装——客端读真实定位，与没有这个
    // 功能时逐字一致。
    if([guestContainerInfo[@"spoofLocation"] boolValue]) {
        NSNumber *spoofedLatitude = czfValidatedPlistValue(guestContainerInfo[@"spoofedLatitude"], NSNumber.class);
        NSNumber *spoofedLongitude = czfValidatedPlistValue(guestContainerInfo[@"spoofedLongitude"], NSNumber.class);
        if (spoofedLatitude != nil && spoofedLongitude != nil) {
            double czfLatitude = spoofedLatitude.doubleValue;
            double czfLongitude = spoofedLongitude.doubleValue;
            if (czfLatitude >= -90.0 && czfLatitude <= 90.0 && czfLongitude >= -180.0 && czfLongitude <= 180.0) {
                LocationSpoofHookInit(czfLatitude, czfLongitude);
                // 朝向伪造（第七十八版）：虚拟定位区里的独立
                // 子开关，与定位同 plist 下发；开关开且角度合
                // 法（钩子内再验 0<=deg<360）才启用，没设/
                // 非法就不调——heading 与没有这个功能时逐字
                // 一致。运行中改值由钩子按 plist mtime 重读。
                if ([guestContainerInfo[@"spoofHeading"] boolValue]) {
                    NSNumber *spoofedHeading = czfValidatedPlistValue(guestContainerInfo[@"spoofedHeading"], NSNumber.class);
                    if (spoofedHeading != nil) {
                        LocationSpoofSetHeading(true, spoofedHeading.doubleValue);
                    }
                }
            }
        }
    }

    // 第一百二十七版步进：伪装钩子段走完（IDFV、设备指纹、
    // 虚拟定位/朝向，含各段 plist 取值校验与装钩）。
    CZFClassicTraceAdd(@"afterSpoofHooks");

    bool is32bit = [guestAppInfo[@"is32bit"] boolValue];
    if(is32bit) {
        // 3.8.900（L563-3）：32 位崩溃日志键清除与读取不在同一套 defaults——
        // 原来清的是 lcUserDefaults（standard），而崩溃分享页（LCTabView）
        // 从 lcShared()（app-group 套）读；写端 LiveExec32 是独立 App，只
        // 能走 group 套写，standard 里永远没这个键，清除是空操作，旧日志路
        // 径残留，下次 32 位崩溃分享会拿到过期日志。改清 group 套，与读取端
        // 同一套；同一函数往下读模拟器选择时用的就是 lcSharedDefaults。
        [lcSharedDefaults removeObjectForKey:@"LC32BitTranslationLayerLogFile"];
        if (!isJitEnabled) {
            return @"运行 32 位 App 需要 JIT。";
        }
        
        NSString *selected32BitLayer = guestAppInfo[@"selected32BitEmulator"] ?: [lcSharedDefaults stringForKey:@"LCSelected32BitEmulator"];
        if(selected32BitLayer.length == 0) {
            appError = @"还没选 32 位模拟器";
            NSLog(@"[LCBootstrap] %@", appError);
            *path = oldPath;
            return appError;
        }
        NSBundle *selected32bitLayerBundle = [NSBundle bundleWithPath:[NSString stringWithFormat:@"%@/Applications/%@", docPath, selected32BitLayer]];
        if(!selected32bitLayerBundle) {
            selected32bitLayerBundle = [NSBundle bundleWithPath:[NSString stringWithFormat:@"%@/Applications/%@", appGroupFolder.path, selected32BitLayer]];
        }
        if(!selected32bitLayerBundle) {
            appError = @"找不到指定的 32 位模拟器 App";
            NSLog(@"[LCBootstrap] %@", appError);
            *path = oldPath;
            return appError;
        }
        // maybe need to save selected32bitLayerBundle to static variable?
        appExecPath = strdup(selected32bitLayerBundle.executablePath.UTF8String);
        overwriteExecPath(appExecPath);
    }
    if(![guestAppInfo[@"dontInjectTweakLoader"] boolValue]) {
        tweakLoaderLoaded = true;
    }
    
    // Preload executable to bypass RT_NOLOAD
    CZFClassicTraceAdd(@"dlopenBegin");
    appMainImageIndex = _dyld_image_count();
    __block void *appHandle = 0;
    void (^dlopenBlock)(void) = ^{
        appHandle = dlopen_nolock(appExecPath, RTLD_LAZY|RTLD_GLOBAL|RTLD_FIRST);
    };
    
    BOOL is26up = false;
    if(@available(iOS 26, *)) { is26up = true; }
    // 合并：iOS 27+ 走上游门（segCountMismatch 才绕过 linkedit 检查，
    // bypass_linkedit_checks 是 bypass_seg_count_check 的后继，
    // 另加 Header::validStructureLinkedit 第二断点）；iOS 26.x
    // 仍走原来无条件绕过（用户在 iOS 26 上）。
    if(@available(iOS 27, *)) {
        if ([guestAppInfo[@"segCountMismatch"] boolValue]) {
            bypass_linkedit_checks(dlopenBlock);
        } else {
            dlopenBlock();
        }
    } else if(is26up) {
        bypass_linkedit_checks(dlopenBlock);
    } else {
        dlopenBlock();
    }
    CZFClassicTraceAdd(@"dlopenEnd");

    appExecutableHandle = appHandle;
    const char *dlerr = dlerror();
    
    if (!appHandle || (uint64_t)appHandle > 0xf00000000000) {
        if (dlerr) {
            appError = @(dlerr);
        } else {
            appError = @"dlopen：发生未知错误";
        }
        NSLog(@"[LCBootstrap] %@", appError);
        *path = oldPath;
        return appError;
    }
    
    // 第一百二十七版步进：TweakLoader / SideStoreSupport 的
    // dlopen 注入之前（客可执行体已 dlopenEnd，这段是注入段）。
    CZFClassicTraceAdd(@"beforeTweakLoad");
    if([guestAppInfo[@"dontInjectTweakLoader"] boolValue] && ![guestAppInfo[@"dontLoadTweakLoader"] boolValue]) {
        tweakLoaderLoaded = true;
        if([guestAppInfo[@"hideLiveContainer"] boolValue]) {
            dlopen([lcMainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/TweakLoader.dylib"].UTF8String, RTLD_LAZY|RTLD_GLOBAL);
        } else {
            dlopen("@loader_path/../TweakLoader.dylib", RTLD_LAZY|RTLD_GLOBAL);
        }
    }
    
    if(isSideStore) {
        tweakLoaderLoaded = true;
        dlopen([lcMainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/TweakLoader.dylib"].UTF8String, RTLD_LAZY|RTLD_GLOBAL);
    }
    
    if(sideStoreExist) {
        if (!isLiveProcess && (isSideStore || ![guestAppInfo[@"dontInjectTweakLoader"] boolValue])) {
            dlopen([lcMainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/SideStoreSupport.framework/SideStoreSupport"].UTF8String, RTLD_LAZY);
        } else if (isLiveProcess && isSideStore) {
            dlopen([lcMainBundle.bundlePath stringByAppendingPathComponent:@"../../Frameworks/SideStoreSupport.framework/SideStoreSupport"].UTF8String, RTLD_LAZY);
        }
    }
    
    // 第一百二十七版步进：tweak 注入段走完。
    CZFClassicTraceAdd(@"afterTweakLoad");

    // Fix dynamic properties of some apps
    [NSUserDefaults performSelector:@selector(initialize)];

    // 第一百二十七版步进：客 bundle 正式加载（loadAndReturnError）之前。
    CZFClassicTraceAdd(@"beforeBundleLoad");
    // Attempt to load the bundle. 32-bit bundle will always fail because of 32-bit main executable, so ignore it
    if (!is32bit && ![appBundle loadAndReturnError:&error]) {
        appError = error.localizedDescription;
        NSLog(@"[LCBootstrap] loading bundle failed: %@", error);
        *path = oldPath;
        return appError;
    }
    NSLog(@"[LCBootstrap] loaded bundle");
    CZFClassicTraceAdd(@"bundleLoaded");

    // Find main()
    appMain = getAppEntryPoint(appHandle);
    if (!appMain) {
        appError = @"找不到主入口点";
        NSLog(@"[LCBootstrap] %@", appError);
        *path = oldPath;
        return appError;
    }

    // 第一百二十七版步进：客 main 入口已找到（getAppEntryPoint
    // 返回非空）。
    CZFClassicTraceAdd(@"afterEntryPoint");

    // 第十六版：guest 已加载完、入口已找到，马上跳进 main——
    // 在这里清掉经典交接的待确认标记（LCSharedUtils 交接开始
    // 时立的 CZFPendingClassicLaunch）。清掉 = 这个 App 起来
    // 了；进程若在加载/找入口阶段就没了，标记会留到下次宿主
    // 冷启动，被 CZFLaunchFailureLog 转成一条启动失败记录。
    // 只删一个键，不改加载与跳转逻辑；多任务客没立过标记，
    // 删是空操作。
    CZFClassicTraceAdd(@"beforeClear");
    [lcUserDefaults removeObjectForKey:@"CZFPendingClassicLaunch"];

    // 第一百二十七版步进：跳进客 main 前的最后一步——记录走
    // 到这里即证明装载全程走完，死点不在 invokeAppMain 内。
    CZFClassicTraceAdd(@"beforeJump");
    // 第一百三十七版 [MT] 探针：多任务路同点里程碑——记到这
    // 步即证明客装载全程走完、即将跳进客 main，场景连接发生
    // 在其后的客 UIApplication 启动里（guestConnect* 接力）。
    if (!CZFClassicTraceMarkerPresent()) {
        CZFMTTraceAdd(@"guestBeforeJump", selectedApp);
    }

    // 第一百四十二版 [MT] 探针：跳进客 main 前抢先试装网页
    // 探针——此刻 TweakLoader 已注入、客 bundle 已加载（客
    // 自带 WebKit 的类已注册），比 setDelegate/连接落地都
    // 早，堵「装晚了错过 webview 出生」。符号在 TweakLoader
    //（CZFMTInstallWebProbes），运行时 dlsym 取、无链接
    // 期耦合；取不到即跳过，行为零变化。
    {
        void (*czfInstallWebProbesFn)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "CZFMTInstallWebProbes");
        if (czfInstallWebProbesFn) {
            czfInstallWebProbesFn();
        }
    }

    // Go!
    NSLog(@"[LCBootstrap] jumping to main %p", appMain);
    int ret;
    if(!is32bit) {
        argv[0] = (char *)appExecPath;
        ret = appMain(argc, argv, environ);
    } else {
        char *argv32[] = {(char*)appExecPath, (char*)*path, NULL};
        ret = appMain(sizeof(argv32)/sizeof(*argv32) - 1, argv32, environ);
    }
    return [NSString stringWithFormat:@"App 的主函数已返回，退出码为 %d。", ret];
}

static void exceptionHandler(NSException *exception) {
    NSString *error = [NSString stringWithFormat:@"%@\n调用栈：%@", exception.reason, exception.callStackSymbols];
    if(isLiveProcess) {
        NSExtensionContext *context = [NSClassFromString(@"LiveProcessHandler") extensionContext];
        [context cancelRequestWithError:[NSError errorWithDomain:@"LiveProcess" code:1 userInfo:@{NSLocalizedDescriptionKey: error}]];
    } else {
        [lcUserDefaults setObject:error forKey:@"error"];
    }
}

int LiveContainerMain(int argc, char *argv[]) {
    lcMainBundle = [NSBundle mainBundle];
    lcUserDefaults = NSUserDefaults.standardUserDefaults;
    // 第一百一十七版：文件打点通道备路（见 LCSharedUtils 打点
    // 节）。lcAppGroupPath 全局在下方才赋值，这里先用
    // LCSharedUtils 现成的 appGroupPath（同一容器、同值）拼出
    // 打点文件路径备好，mainEntry 起每步双写（文件先行＋旧
    // defaults 同写）。标记不在场时备路只是存一个字符串、不
    // 落任何文件，宿主 UI 进程与多任务路无感。
    CZFClassicTraceFilePrepare([LCSharedUtils appGroupPath].path);
    // 第一百一十九版：待确认标记在本入口只读这一次、存进程
    // 全局（CZFClassicTraceSetMarker）——此后打点与两个限时兜
    // 底函数（证书密码/容器查询）判标记都查全局，invokeAppMain
    // 窗口内不再为打点或判标记现读偏好。与下方 selected 等读
    // 同点：经典客进程能走到这里就证明这一段的偏好读是通的。
    NSDictionary *czfPendingClassicLaunch = [lcUserDefaults dictionaryForKey:@"CZFPendingClassicLaunch"];
    CZFClassicTraceSetMarker(czfPendingClassicLaunch != nil, [czfPendingClassicLaunch[@"time"] doubleValue]);
    // 第一百一十四版：进门前段打点。经典路新进程进到本函数的
    // 第一个可写点（待确认标记不在场时 CZFClassicTraceAdd 自
    // 行返回，宿主 UI 进程与多任务路零写入）。判读预置：下次失败记录有 mainEntry
    // 无 enter＝死在本函数进 invokeAppMain 之前的段内（套件建
    // 置、containerURLForSecurityApplicationGroupIdentifier 查
    // 询、moveSharedAppFolderBack、dumpPreferenceToPath 等都
    // 在这段）；mainEntry 都没有＝死在本函数之前（dyld 装载阶
    // 段，或系统启动看门狗预算在进门前已烧完）。只加这一步，
    // 不动本函数其他逻辑。
    // 第一百一十七版：mainEntry 的 extra 带上宿主版本号——旧
    // 通道的记录不带版本、无法自证是哪一版留的（用户 2026-12-02
    // 早发来的弹窗就是昨晚旧记录、与新版对不上）；带上版本后
    // 弹窗里第一步就写明产出版本，新旧一望便知。
    CZFClassicTraceAddWithExtra(@"mainEntry", [NSString stringWithFormat:@"ver=%@", lcMainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"?"]);

    lcSharedDefaults = [[NSUserDefaults alloc] initWithSuiteName: [LCSharedUtils appGroupID]];
    lcAppUrlScheme = NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"][0][@"CFBundleURLSchemes"][0];
    lcAppGroupPath = [[NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[NSClassFromString(@"LCSharedUtils") appGroupID]] path];
    isLiveProcess = [lcAppUrlScheme isEqualToString:@"liveprocess"];
    setenv("LC_HOME_PATH", getenv("HOME"), 0);

    NSString *selectedApp = [lcUserDefaults stringForKey:@"selected"];
    NSString *selectedContainer = [lcUserDefaults stringForKey:@"selectedContainer"];
    // 第一百三十七版 [MT] 探针：客进程主入口里程碑。经典与多
    // 任务两路都记（extra 的 classic 标明哪一路、ver 标明产
    // 出版本），与经典打点的标记门控无关——[MT] 通道自带计
    // 数/体积上限（见 LCSharedUtils.m v137 节）。只写日志。
    CZFMTTraceAdd(@"guestMain", [NSString stringWithFormat:@"%@|classic=%d|ver=%@", selectedApp ?: @"?", czfPendingClassicLaunch != nil, lcMainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"?"]);
    // 第一百一十七版：LCWaitForDebugger 的读挪到这里——与
    // selected 等标准域读同点（经典客进程能走到 invokeAppMain
    // 就证明这一段的标准域读是通的），结果传进 invokeAppMain。
    // 原窗口内（afterCertRead→afterWait，全窗口唯一的读）就此
    // 不再有经 cfprefsd 的读；sleep(100) 仍留在 invokeAppMain
    // 原位、仅键为真时执行，语义一字不变，只换读取发生的位置。
    BOOL czfWaitForDebugger = [[lcUserDefaults objectForKey:@"LCWaitForDebugger"] boolValue];
    // 第一百一十九版：invokeAppMain 窗口内剩余的标准域读一并
    // 在这里同批读完，窗口内就此零偏好读（打点已纯文件、判标
    // 记查全局，见上方）。LCIgnoreJITOnLaunch 存 checkJITEnabled
    // 的入口缓存；hostUrlScheme / specifiedSideStoreContainerPath
    // 以参数传进 invokeAppMain（两键都由 LiveProcess/main.m 在
    // 进本函数前写入、本进程内其后无人再写，入口值与窗口内现
    // 读恒等；两处删除动作仍留在 invokeAppMain 原地、时机不变）。
    czfIgnoreJITOnLaunch = [lcUserDefaults boolForKey:@"LCIgnoreJITOnLaunch"];
    czfIgnoreJITOnLaunchRead = YES;
    NSString *czfHostUrlScheme = [lcUserDefaults stringForKey:@"hostUrlScheme"];
    NSString *czfSideStoreContainerPath = [lcUserDefaults stringForKey:@"specifiedSideStoreContainerPath"];
    NSString *launchUrl = nil;
    do {
        if(selectedApp) {
            launchUrl = [lcUserDefaults stringForKey:@"launchAppUrlScheme"];
            break;
        }
        // check launch task in shared defaults
        NSString* scheemFromLaunchExtension = [lcSharedDefaults stringForKey:@"LCLaunchExtensionScheme"];
        if(![scheemFromLaunchExtension isEqualToString:lcAppUrlScheme]) break;
        NSString* selectedAppFromLaunchExtension = [lcSharedDefaults stringForKey:@"LCLaunchExtensionBundleID"];
        if(!selectedAppFromLaunchExtension) break;
        NSDate* launchDate = [lcSharedDefaults objectForKey:@"LCLaunchExtensionLaunchDate"];
        NSTimeInterval secondsSinceDate = [launchDate timeIntervalSinceNow];
        if (secondsSinceDate >= 0 || secondsSinceDate < -3.0) break;
        
        selectedApp = selectedAppFromLaunchExtension;
        selectedContainer = [lcSharedDefaults stringForKey:@"LCLaunchExtensionContainerName"];
        launchUrl = [lcSharedDefaults stringForKey:@"LCLaunchExtensionLaunchURL"];
        
        [lcSharedDefaults removeObjectForKey:@"LCLaunchExtensionBundleID"];
        if (selectedContainer) [lcSharedDefaults removeObjectForKey:@"LCLaunchExtensionContainerName"];
        if (launchUrl) [lcSharedDefaults removeObjectForKey:@"LCLaunchExtensionLaunchURL"];
    } while (0);
    
    NSString* lastLaunchDataUUID;
    if(!isLiveProcess) {
        lastLaunchDataUUID = [lcUserDefaults objectForKey:@"lastLaunchDataUUID"];
    } else {
        lastLaunchDataUUID = selectedContainer;
    }
    
    // we put all files in app group after fixing 0xdead10cc. This call is here in case user upgraded lc with app's data in private Library/SharedDocuments
    [LCSharedUtils moveSharedAppFolderBack];
    
    if(lastLaunchDataUUID) {
        NSString* lastLaunchType = [lcUserDefaults objectForKey:@"lastLaunchType"];
        NSString* preferencesTo;
        if([lastLaunchType isEqualToString:@"Shared"]) {
            preferencesTo = [LCSharedUtils.appGroupPath.path stringByAppendingPathComponent:[NSString stringWithFormat:@"LiveContainer/Data/Application/%@/Library/Preferences", lastLaunchDataUUID]];
        } else {
            NSString *docPath = [NSString stringWithFormat:@"%s/Documents", getenv("LC_HOME_PATH")];
            preferencesTo = [docPath stringByAppendingPathComponent:[NSString stringWithFormat:@"Data/Application/%@/Library/Preferences", lastLaunchDataUUID]];
        }
        // recover preferences
        // this is not needed anymore, it's here for backward competability
        [LCSharedUtils dumpPreferenceToPath:preferencesTo dataUUID:lastLaunchDataUUID];
        if(!isLiveProcess) {
            [lcUserDefaults removeObjectForKey:@"lastLaunchDataUUID"];
            [lcUserDefaults removeObjectForKey:@"lastLaunchType"];
        }
    }
    // in case some weird apps remove the tmp folder
    [NSFileManager.defaultManager createDirectoryAtPath:@(getenv("TMPDIR")) withIntermediateDirectories:YES attributes:nil error:nil];
    
    if([selectedApp isEqualToString:@"ui"]) {
        selectedApp = nil;
        [lcUserDefaults removeObjectForKey:@"selected"];
        [lcUserDefaults removeObjectForKey:@"selectedContainer"];
    }
    
    if(isLiveProcess) {
        sideStoreExist = [NSFileManager.defaultManager fileExistsAtPath:[lcMainBundle.bundlePath stringByAppendingPathComponent:@"../../Frameworks/SideStoreApp.framework"]];
    } else {
        sideStoreExist = [NSFileManager.defaultManager fileExistsAtPath:[lcMainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/SideStoreApp.framework"]];
    }

    if([lcUserDefaults boolForKey:@"LCOpenSideStore"] || [selectedApp isEqualToString:@"builtinSideStore"]) {
        if(sideStoreExist) {
            isSideStore = true;
        } else {
            [lcUserDefaults setBool:NO forKey:@"LCOpenSideStore"];
        }
    }
    
    if(selectedApp && !isSideStore && !selectedContainer) {
        selectedContainer = [LCSharedUtils findDefaultContainerWithBundleId:selectedApp];
    }
    NSString* runningLC = [LCSharedUtils getContainerUsingLCSchemeWithFolderName:selectedContainer];
    // if another instance is running, we just switch to that one, these should be called after uiapplication initialized
    // however if the running lc is liveprocess and current lc is livecontainer1 we just continue
    if(selectedApp && runningLC) {
        [lcUserDefaults removeObjectForKey:@"selected"];
        [lcUserDefaults removeObjectForKey:@"selectedContainer"];
        
        if([runningLC hasSuffix:@"liveprocess"]) {
            runningLC = runningLC.stringByDeletingPathExtension;
        }
        
        NSString* selectedAppBackUp = selectedApp;
        selectedApp = nil;
        dispatch_time_t delay = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC));
        dispatch_after(delay, dispatch_get_main_queue(), ^{
            // L10-12：bundle-name 是 .app 文件夹名（如 relativeBundlePath），
            // 带空格的 App（如 "Pokémon GO.app"）裸插进 URL 会让
            // [NSURL URLWithString:] 返 nil，canOpenURL 判 NO、交接静默
            // 失败，用户留在 LC 列表、跑着的 App 切不过来。Swift 侧三处
            // 同款 URL（LCAppBannerViewController:666、CZFAppGridView:722、
            // LCUtilsExtensions:582）都用 .urlQueryAllowed 编码，这里补齐；
            // 接收侧 LCAppListView:3979 用 URLComponents 解析，会自动解码。
            // L60-1：URLQueryAllowedCharacterSet 会放行 &（query 分隔
            // 符），名里带 &（如 H&M.app）时接收侧会从 & 处切断、
            // bundle-name 被截断、交接静默失败；L10-12 只修了空格。
            // 这里把 & 排除，接收侧照常解码。
            NSMutableCharacterSet *czfQueryValueAllowed = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
            [czfQueryValueAllowed removeCharactersInString:@"&"];
            NSString *encodedApp = [selectedAppBackUp stringByAddingPercentEncodingWithAllowedCharacters:czfQueryValueAllowed] ?: selectedAppBackUp;
            NSString* urlStr;
            if(selectedContainer) {
                urlStr = [NSString stringWithFormat:@"%@://livecontainer-launch?bundle-name=%@&container-folder-name=%@", runningLC, encodedApp, selectedContainer];
            } else {
                urlStr = [NSString stringWithFormat:@"%@://livecontainer-launch?bundle-name=%@", runningLC, encodedApp];
            }
            
            NSURL* url = [NSURL URLWithString:urlStr];
            if([[NSClassFromString(@"UIApplication") sharedApplication] canOpenURL:url]){
                [[NSClassFromString(@"UIApplication") sharedApplication] openURL:url options:@{} completionHandler:nil];
                
                NSString *launchUrl = [lcUserDefaults stringForKey:@"launchAppUrlScheme"];
                // also pass url scheme to another lc
                if(launchUrl) {
                    [lcUserDefaults removeObjectForKey:@"launchAppUrlScheme"];

                    // Base64 encode the data
                    NSData *data = [launchUrl dataUsingEncoding:NSUTF8StringEncoding];
                    NSString *encodedUrl = [data base64EncodedStringWithOptions:0];
                    
                    NSString* finalUrl = [NSString stringWithFormat:@"%@://open-url?url=%@", runningLC, encodedUrl];
                    NSURL* url = [NSURL URLWithString: finalUrl];
                    
                    [[NSClassFromString(@"UIApplication") sharedApplication] openURL:url options:@{} completionHandler:nil];

                }
            }
        });

    }
    NSSetUncaughtExceptionHandler(&exceptionHandler);
    if (selectedApp || isSideStore) {
        [lcUserDefaults removeObjectForKey:@"selected"];
        [lcUserDefaults removeObjectForKey:@"selectedContainer"];
        if(launchUrl) {
            lcLaunchURL = launchUrl;
            [lcUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
        }
        NSString *appError = invokeAppMain(selectedApp, selectedContainer, czfWaitForDebugger, czfHostUrlScheme, czfSideStoreContainerPath, argc, argv);
        if (appError) {
            if(isLiveProcess) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(100 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                    NSExtensionContext *context = [NSClassFromString(@"LiveProcessHandler") extensionContext];
                    [context cancelRequestWithError:[NSError errorWithDomain:@"LiveProcess" code:1 userInfo:@{NSLocalizedDescriptionKey: appError}]];
                    exit(1);
                });
                // spin and wait for iOS to terminate
                CFRunLoopRun();
            } else {
                [lcUserDefaults setObject:appError forKey:@"error"];
                // potentially unrecovable state, exit now
                return 1;
            }
        }
    }
    
    if(isLiveProcess) {
        NSLog(@"LiveProcess should not launch lcui!");
        return 0;
    }
    
    // put back cookies
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *libraryURL = [fm URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask].firstObject;;
    NSURL *cookies2URL = [libraryURL URLByAppendingPathComponent:@"Cookies2"];
    
    BOOL isDir = NO;
    if ([fm fileExistsAtPath:cookies2URL.path isDirectory:&isDir] && isDir) {
        NSError *error = nil;
        NSURL *cookiesURL  = [libraryURL URLByAppendingPathComponent:@"Cookies"];
        // Cookies 可能是客端留下的悬空软链（客端 WebKit 没建过自己的 Cookies 目录时目标不存在）：fileExistsAtPath 会跟软链、目标不存在就判不存在，移回就永远跳过，宿主的真 cookies 困在 Cookies2 里。removeItemAtURL 删链接本身不跟目标，先删再移；Cookies 不存在时删是空操作。
        [fm removeItemAtURL:cookiesURL error:nil];
        if (![fm moveItemAtURL:cookies2URL toURL:cookiesURL error:&error]) {
            NSLog(@"Failed to restore Cookies folder: %@", error);
        }
    }
    
    void *LiveContainerSwiftUIHandle = dlopen("@executable_path/Frameworks/LiveContainerSwiftUI.framework/LiveContainerSwiftUI", RTLD_LAZY);
    NSCAssert(LiveContainerSwiftUIHandle, @"%s", dlerror());
    
    if(sideStoreExist) {
        void* sideStoreHandle = dlopen("@executable_path/Frameworks/SideStoreSupport.framework/SideStoreSupport", RTLD_LAZY);
    }

    if ([lcUserDefaults boolForKey:@"LCLoadTweaksToSelf"]) {
        NSString *tweakFolder = nil;
        if (isSharedBundle) {
            NSURL *appGroupPath = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]];
            tweakFolder = [appGroupPath.path stringByAppendingPathComponent:@"LiveContainer/Tweaks"];
        } else {
            NSString *docPath = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject.path;
            tweakFolder = [docPath stringByAppendingPathComponent:@"Tweaks"];
        }
        setenv("LC_GLOBAL_TWEAKS_FOLDER", tweakFolder.UTF8String, 1);
#if TARGET_OS_MACCATALYST || TARGET_OS_SIMULATOR
        extern void DyldHookLoadableIntoProcess(void);
        DyldHookLoadableIntoProcess();
#endif
        dlopen("@executable_path/Frameworks/TweakLoader.dylib", RTLD_LAZY);
    }

    int (*LiveContainerSwiftUIMain)(void) = dlsym(LiveContainerSwiftUIHandle, "main");
    return LiveContainerSwiftUIMain();

}
