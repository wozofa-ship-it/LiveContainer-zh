@import UIKit;
#import "LCSharedUtils.h"
#import "UIKitPrivate.h"
#import "../LiveContainer/utils.h"
#import <LocalAuthentication/LocalAuthentication.h>
#import "Localization.h"

UIInterfaceOrientation LCOrientationLock = UIInterfaceOrientationUnknown;
NSMutableArray<NSString*>* LCSupportedUrlSchemes = nil;
BOOL launchURLProcessed = NO;

// 第一百三十七版 [MT] 探针（客侧写入器）：与 LCSharedUtils
// 的 CZFMTTraceAdd 写同一个文件（app-group 容器内 CZFMT-
// Trace.log）、同一格式（"epochMs|[MT]step|extra"），但本
// 文件在 TweakLoader 里、不直连 LCSharedUtils 的符号（本
// 文件既有代码均经 NSClassFromString 运行时取类），故自带
// 一份最小写入：路径走 NSUserDefaults 的 lcAppGroupPath
// （本文件 findDefaultContainerWithBundleId 同款）。进程内
// 计数上限 400、文件超 512KB 停写，与宿主侧写入器同口径。
// 只写日志、零行为改动。
#import <fcntl.h>
#import <unistd.h>
static int czfMTGuestTraceCount = 0;
static void CZFMTGuestTrace(NSString *step, NSString *extra) {
    if (czfMTGuestTraceCount >= 400) {
        return;
    }
    NSString *appGroupPath = [NSUserDefaults lcAppGroupPath];
    if (appGroupPath.length == 0) {
        return;
    }
    NSString *path = [appGroupPath stringByAppendingPathComponent:@"CZFMTTrace.log"];
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if ([attrs[NSFileSize] unsignedLongLongValue] > 512 * 1024) {
        return;
    }
    czfMTGuestTraceCount++;
    long long nowMs = (long long)([NSDate date].timeIntervalSince1970 * 1000.0);
    NSString *entry = [NSString stringWithFormat:@"%lld|[MT]%@|%@\n", nowMs, step, extra ?: @""];
    const char *cpath = path.fileSystemRepresentation;
    int fd = open(cpath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) {
        return;
    }
    const char *bytes = entry.UTF8String;
    if (bytes) {
        write(fd, bytes, strlen(bytes));
    }
    close(fd);
}

// 第一百三十八版 [MT] 探针（客侧窗口定点）：811 真机判读
// 已定「场景递到、连上、内容挂上、引导跑完，病在连上没画
// 出」，但 Mori 的主窗口本身什么状态一直没测过。本版把镜
// 头对准窗口：显形/装根 VC 的关键时刻记 frame/hidden/
// windowScene/场景 bounds/根 VC/层级，再在场景连接落地后
// +1s/+3.5s 各 dump 一次全量窗口（等宿主 settings diff 传
// 播完的落定态），同行带 UIScreen 主屏 bounds 与场景
// coordinateSpace bounds——下一轮就能判「窗口生下来就是零
// 尺寸（尺寸源在出生那刻是 {0,0}）」还是「窗口好端端、内
// 容没装上/没提交」。只写日志、零行为改动：新增的
// setRootViewController: 钩子只在原实现之后记一行，
// makeKeyAndVisible 的加记也在原实现之后。
static NSString *CZFMTWindowState(UIWindow *w) {
    if (!w) return @"win=nil";
    NSString *sceneBounds = @"-";
    if (w.windowScene) {
        sceneBounds = NSStringFromCGRect(w.windowScene.coordinateSpace.bounds);
    }
    return [NSString stringWithFormat:@"win=%p|cls=%@|f=%@|hid=%d|scene=%d|sb=%@|root=%@|lvl=%g|key=%d|sup=%d",
        (void *)w, NSStringFromClass(w.class), NSStringFromCGRect(w.frame), (int)w.hidden,
        w.windowScene != nil, sceneBounds,
        w.rootViewController ? NSStringFromClass(w.rootViewController.class) : @"nil",
        w.windowLevel, (int)w.isKeyWindow, w.layer.superlayer != nil];
}

// 第一百三十九版 [MT] 探针（窗口出生登记）：812 回收后
// 仍有一环没测到——Mori 的主窗口从未在任何窗口记录里出
// 现过：显形/装根 VC 的钩子没响过它，+1s/+3.5s 的 dump
// 走 UIApplication.windows 枚举也没列出它。静态代码钉不
// 死它到底是「存在、但没被该枚举收录/没挂上场景」还是
// 「根本没在本进程建出来」。本版把探针钉到窗口出生点本
// 身：两个 UIWindow 初始化入口（initWithFrame:/
// initWithWindowScene:）各记一行并把窗口登记进弱引用登
// 记簿，setWindowScene:（一切场景赋值的必经口）记一行；
// dump 除原 UIApplication.windows 段外再加「登记簿全量」
// 与「托管场景自有 windows」两段独立枚举，绕开单一枚举
// 的口径盲区。判读：guestWinCreate 里有没有 Mori 的主窗
// 口（cls 非系统窗、root 为其首屏 VC）、它出生时 conns
// 是 0 还是 1、guestWinScene 里它有没有被赋过 scene——
// 三问一次答清，下一版照此定修法。仍只写日志、零行为改
// 动：三个新钩子都只在原实现之后记一行；登记簿是弱引
// 用，不延长任何窗口寿命。
static NSPointerArray *czfMTWindowRegistry = nil;
static void CZFMTRegisterWindow(UIWindow *w) {
    if (!w) return;
    if (!czfMTWindowRegistry) {
        czfMTWindowRegistry = [NSPointerArray weakObjectsPointerArray];
    }
    for (id existing in czfMTWindowRegistry.allObjects) {
        if (existing == w) return;
    }
    [czfMTWindowRegistry addPointer:(__bridge void *)w];
}

static void CZFMTDumpWindows(NSString *tag) {
    NSMutableString *sb = [NSMutableString stringWithFormat:@"tag=%@|screen=%@",
        tag, NSStringFromCGRect(UIScreen.mainScreen.bounds)];
    UIWindowScene *firstScene = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
            firstScene = (UIWindowScene *)scene;
            [sb appendFormat:@"|scb=%@", NSStringFromCGRect(firstScene.coordinateSpace.bounds)];
            break;
        }
    }
    NSArray<UIWindow *> *windows = UIApplication.sharedApplication.windows;
    [sb appendFormat:@"|n=%lu", (unsigned long)windows.count];
    NSUInteger cap = MIN(windows.count, (NSUInteger)6);
    for (NSUInteger i = 0; i < cap; i++) {
        [sb appendFormat:@";%@", CZFMTWindowState(windows[i])];
    }
    // 第一百三十九版续：登记簿段——凡经两个初始化入口出
    // 生的窗口都在这里，与 UIApplication.windows 段对照：
    // 只在登记簿里、且 scene=0 的窗口＝出生后从未被收编。
    NSArray *registered = czfMTWindowRegistry ? czfMTWindowRegistry.allObjects : @[];
    [sb appendFormat:@"|reg=%lu", (unsigned long)registered.count];
    NSUInteger regCap = MIN(registered.count, (NSUInteger)6);
    for (NSUInteger i = 0; i < regCap; i++) {
        [sb appendFormat:@";%@", CZFMTWindowState(registered[i])];
    }
    // 第一百三十九版续：托管场景自有 windows 段——窗口若
    // 已挂进场景、却不在 UIApplication.windows 里，这里能
    // 看见（那种情形病就不在收编、在呈现，方向全然不同）。
    NSArray<UIWindow *> *sceneWindows = firstScene ? firstScene.windows : @[];
    [sb appendFormat:@"|swin=%lu", (unsigned long)sceneWindows.count];
    NSUInteger swinCap = MIN(sceneWindows.count, (NSUInteger)4);
    for (NSUInteger i = 0; i < swinCap; i++) {
        [sb appendFormat:@";%@", CZFMTWindowState(sceneWindows[i])];
    }
    CZFMTGuestTrace(@"guestWinDump", sb);
}

// 第一百四十版 Mori 全白修复（连接落地收编扫）：811/812
// 两轮真机探针已定案——Mori（com.mori.downloader.app，老
// 式无场景 App）的场景递交/连接/内容挂载全通，但主窗口
// 从未出现在 UIApplication.windows 枚举、从未踩过
// makeKeyAndVisible 等显形入口；客侧现行补丁
// （updateWindowScene）只在显形三入口给当时无 scene 的窗
// 口补挂，连接落地后没有任何回头收编已存在窗口的动作，
// 而 Mori 的入口代码在场景连接之前就跑完——它若在连接
// 前建好主窗口并设了根 VC，这个窗口就终身无 scene、无
// 人管、永不呈现。本版在场景连接落地之时（下文
// hook__connectUISceneFromFBSScene 原实现返回后）执行一
// 次收编扫：候选＝登记簿∪UIApplication.windows 里
// windowScene==nil 且已设 rootViewController 的窗口（主
// 窗口画像；已有 scene 的窗口、UITextEffectsWindow 等系
// 统辅助窗天然不在内），给它赋当前 hosted scene（与
// updateWindowScene 同口径：只认与窗口同屏的
// UIWindowScene），并按该 scene 的 coordinateSpace
// bounds 重申 frame。原本 hidden 的不强行显形：Mori 主
// 窗口在探针里从未踩过任何显形入口、无「App 已尝试显
// 形」的证据，赋 scene 后由 UIKit 的场景窗口机制自行纳
// 入呈现；若装后仍白，guestWinAdopt 与 dump 会把收编后
// 状态（hid 在内）记下来，下一版再照数据定。落地时点拿
// 不到可用 scene（未见 UIWindowScene、或其 bounds 为
// 空——宿主侧初帧 settings 曾是 {0,0}）时返回 NO，由调
// 用点在既有 +1s dump 时点补跑一次（连接后 settings 落
// 定的第一个现成时点）。多任务专属：经典模式客与宿主同
// 进程、不走此路，isLiveProcess 门控在调用点。
static BOOL CZFMTAttemptAdoptOrphanWindows(void) {
    UIWindowScene *hostedScene = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
            hostedScene = (UIWindowScene *)scene;
            break;
        }
    }
    NSUInteger registeredCount = czfMTWindowRegistry ? czfMTWindowRegistry.allObjects.count : 0;
    if (!hostedScene || CGRectIsEmpty(hostedScene.coordinateSpace.bounds)) {
        CZFMTGuestTrace(@"guestWinAdoptSkip", [NSString stringWithFormat:@"reason=%@|reg=%lu",
            hostedScene ? @"zeroBounds" : @"noScene", (unsigned long)registeredCount]);
        return NO;
    }
    NSMutableSet *candidates = [NSMutableSet set];
    if (czfMTWindowRegistry) {
        [candidates addObjectsFromArray:czfMTWindowRegistry.allObjects];
    }
    [candidates addObjectsFromArray:UIApplication.sharedApplication.windows];
    NSUInteger adopted = 0;
    for (UIWindow *window in candidates) {
        if (window.windowScene != nil) continue;
        if (window.rootViewController == nil) continue;
        if (window.screen != hostedScene.screen) continue;
        CGRect frameBefore = window.frame;
        window.windowScene = hostedScene;
        window.frame = hostedScene.coordinateSpace.bounds;
        adopted++;
        CZFMTGuestTrace(@"guestWinAdopt", [NSString stringWithFormat:@"wasScene=0|fBefore=%@|%@",
            NSStringFromCGRect(frameBefore), CZFMTWindowState(window)]);
    }
    CZFMTGuestTrace(@"guestWinAdoptSummary", [NSString stringWithFormat:@"cand=%lu|adopted=%lu|reg=%lu|sb=%@",
        (unsigned long)candidates.count, (unsigned long)adopted, (unsigned long)registeredCount,
        NSStringFromCGRect(hostedScene.coordinateSpace.bounds)]);
    return YES;
}

__attribute__((constructor))
static void UIKitGuestHooksInit() {
    if(!NSUserDefaults.lcGuestAppId) return;
    swizzle(UIApplication.class, @selector(_applicationOpenURLAction:payload:origin:), @selector(hook__applicationOpenURLAction:payload:origin:));
    swizzle(UIApplication.class, @selector(_connectUISceneFromFBSScene:transitionContext:), @selector(hook__connectUISceneFromFBSScene:transitionContext:));
    swizzle(UIApplication.class, @selector(openURL:options:completionHandler:), @selector(hook_openURL:options:completionHandler:));
    swizzle(UIApplication.class, @selector(canOpenURL:), @selector(hook_canOpenURL:));
    swizzle(UIApplication.class, @selector(setDelegate:), @selector(hook_setDelegate:));
    swizzle(UIScene.class, @selector(scene:didReceiveActions:fromTransitionContext:), @selector(hook_scene:didReceiveActions:fromTransitionContext:));
    swizzle(UIScene.class, @selector(openURL:options:completionHandler:), @selector(hook_openURL:options:completionHandler:));
    NSInteger LCOrientationLockDirection = [NSUserDefaults.guestAppInfo[@"LCOrientationLock"] integerValue];
    if(LCOrientationLockDirection != 0 && [UIDevice.currentDevice userInterfaceIdiom] == UIUserInterfaceIdiomPhone) {
        switch (LCOrientationLockDirection) {
            case 1:
                LCOrientationLock = UIInterfaceOrientationLandscapeRight;
                break;
            case 2:
                LCOrientationLock = UIInterfaceOrientationPortrait;
                break;
            default:
                break;
        }
        if(!NSUserDefaults.isLiveProcess && LCOrientationLock != UIInterfaceOrientationUnknown) {
//            swizzle(UIApplication.class, @selector(_handleDelegateCallbacksWithOptions:isSuspended:restoreState:), @selector(hook__handleDelegateCallbacksWithOptions:isSuspended:restoreState:));
            swizzle(FBSSceneParameters.class, @selector(initWithXPCDictionary:), @selector(hook_initWithXPCDictionary:));
            swizzle(UIViewController.class, @selector(__supportedInterfaceOrientations), @selector(hook___supportedInterfaceOrientations));
            swizzle(UIViewController.class, @selector(shouldAutorotateToInterfaceOrientation:), @selector(hook_shouldAutorotateToInterfaceOrientation:));
            swizzle(UIWindow.class, @selector(setAutorotates:forceUpdateInterfaceOrientation:), @selector(hook_setAutorotates:forceUpdateInterfaceOrientation:));
        }

    }
}

NSString* findDefaultContainerWithBundleId(NSString* bundleId) {
    // find app's default container
    NSString *appGroupPath = [NSUserDefaults lcAppGroupPath];
    NSString* appGroupFolder = [appGroupPath stringByAppendingPathComponent:@"LiveContainer"];
    
    NSString* bundleInfoPath = [NSString stringWithFormat:@"%@/Applications/%@/LCAppInfo.plist", appGroupFolder, bundleId];
    NSDictionary* infoDict = [NSDictionary dictionaryWithContentsOfFile:bundleInfoPath];
    if(!infoDict) {
        NSString* lcDocFolder = [[NSString stringWithUTF8String:getenv("LC_HOME_PATH")] stringByAppendingPathComponent:@"Documents"];
        
        bundleInfoPath = [NSString stringWithFormat:@"%@/Applications/%@/LCAppInfo.plist", lcDocFolder, bundleId];
        infoDict = [NSDictionary dictionaryWithContentsOfFile:bundleInfoPath];
    }
    
    return infoDict[@"LCDataUUID"];
}

void forEachInstalledNotCurrentLC(BOOL isFree, void (^block)(NSString* scheme, BOOL* isBreak)) {
    for(NSString* scheme in [NSClassFromString(@"LCSharedUtils") lcUrlSchemes]) {
        if([scheme isEqualToString:NSUserDefaults.lcAppUrlScheme]) {
            continue;
        }
        BOOL isInstalled = [UIApplication.sharedApplication canOpenURL:[NSURL URLWithString: [NSString stringWithFormat: @"%@://", scheme]]];
        if(!isInstalled) {
            continue;
        }
        BOOL isBreak = false;
        if(isFree && [NSClassFromString(@"LCSharedUtils") isLCSchemeInUse:scheme]) {
            continue;
        }
        block(scheme, &isBreak);
        if(isBreak) {
            return;
        }
    }
}

void LCShowSwitchAppConfirmation(NSURL *url, NSString* bundleId, bool isSharedApp) {
    NSURLComponents* newUrlComp = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    
    // check if there's any free LiveContainer to run the app
    if(isSharedApp) {
        __block BOOL anotherLCLaunched = false;
        forEachInstalledNotCurrentLC(YES, ^(NSString * scheme, BOOL* isBreak) {
            newUrlComp.scheme = scheme;
            [UIApplication.sharedApplication openURL:newUrlComp.URL options:@{} completionHandler:nil];
            *isBreak = YES;
            anotherLCLaunched = YES;
            return;
        });
        if(anotherLCLaunched) {
            return;
        }
    }
    
    // if LCSwitchAppWithoutAsking is enabled we directly open the app in current lc
    if ([NSUserDefaults.lcUserDefaults boolForKey:@"LCSwitchAppWithoutAsking"]) {
        [NSClassFromString(@"LCSharedUtils") launchToGuestAppWithURL:url];
        return;
    }

    NSString *message = [@"lc.guestTweak.appSwitchTip %@" localizeWithFormat:bundleId];
    UIWindow *window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"LiveContainer" message:message preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction* okAction = [UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
        [NSUserDefaults.lcUserDefaults setBool:NO forKey:@"LCOpenSideStore"];
        [NSClassFromString(@"LCSharedUtils") launchToGuestAppWithURL:url];
        window.windowScene = nil;
    }];
    [alert addAction:okAction];
    
    if(isSharedApp) {
        forEachInstalledNotCurrentLC(NO, ^(NSString * scheme, BOOL* isBreak) {
            UIAlertAction* openlcAction = [UIAlertAction actionWithTitle:[@"lc.guestTweak.openInLc %@" localizeWithFormat:scheme] style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
                newUrlComp.scheme = scheme;
                [UIApplication.sharedApplication openURL:newUrlComp.URL options:@{} completionHandler:nil];
                window.windowScene = nil;
            }];
            [alert addAction:openlcAction];
        });
    }
    
    UIAlertAction* cancelAction = [UIAlertAction actionWithTitle:@"lc.common.cancel".loc style:UIAlertActionStyleCancel handler:^(UIAlertAction * action) {
        window.windowScene = nil;
    }];
    [alert addAction:cancelAction];
    window.rootViewController = [UIViewController new];
    window.windowLevel = UIApplication.sharedApplication.windows.lastObject.windowLevel + 1;
    window.windowScene = (id)UIApplication.sharedApplication.connectedScenes.anyObject;
    [window makeKeyAndVisible];
    [window.rootViewController presentViewController:alert animated:YES completion:nil];
    objc_setAssociatedObject(alert, @"window", window, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void LCShowAlert(NSString* message) {
    UIWindow *window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"LiveContainer" message:message preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction* okAction = [UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
        window.windowScene = nil;
    }];
    [alert addAction:okAction];
    window.rootViewController = [UIViewController new];
    window.windowLevel = UIApplication.sharedApplication.windows.lastObject.windowLevel + 1;
    window.windowScene = (id)UIApplication.sharedApplication.connectedScenes.anyObject;
    [window makeKeyAndVisible];
    [window.rootViewController presentViewController:alert animated:YES completion:nil];
    objc_setAssociatedObject(alert, @"window", window, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void LCShowAppNotFoundAlert(NSString* bundleId) {
    LCShowAlert([@"lc.guestTweak.error.bundleNotFound %@" localizeWithFormat: bundleId]);
}

void openUniversalLink(NSString* decodedUrl) {
    NSURL* urlToOpen = [NSURL URLWithString: decodedUrl];
    if(![urlToOpen.scheme isEqualToString:@"https"] && ![urlToOpen.scheme isEqualToString:@"http"]) {
        NSData *data = [decodedUrl dataUsingEncoding:NSUTF8StringEncoding];
        NSString *encodedUrl = [data base64EncodedStringWithOptions:0];
        
        NSString* finalUrl = [NSString stringWithFormat:@"%@://open-url?url=%@", NSUserDefaults.lcAppUrlScheme, encodedUrl];
        NSURL* url = [NSURL URLWithString: finalUrl];
        
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
        return;
    }
    
    UIActivityContinuationManager* uacm = [[UIApplication sharedApplication] _getActivityContinuationManager];
    NSUserActivity* activity = [[NSUserActivity alloc] initWithActivityType:NSUserActivityTypeBrowsingWeb];
    activity.webpageURL = urlToOpen;
    NSDictionary* dict = @{
        @"UIApplicationLaunchOptionsUserActivityKey": activity,
        @"UICanvasConnectionOptionsUserActivityKey": activity,
        @"UIApplicationLaunchOptionsUserActivityIdentifierKey": NSUUID.UUID.UUIDString,
        @"UINSUserActivitySourceApplicationKey": @"com.apple.mobilesafari",
        @"UIApplicationLaunchOptionsUserActivityTypeKey": NSUserActivityTypeBrowsingWeb,
        @"_UISceneConnectionOptionsUserActivityTypeKey": NSUserActivityTypeBrowsingWeb,
        @"_UISceneConnectionOptionsUserActivityKey": activity,
        @"UICanvasConnectionOptionsUserActivityTypeKey": NSUserActivityTypeBrowsingWeb
    };
    
    [uacm handleActivityContinuation:dict isSuspended:nil];
}

void LCOpenWebPage(NSString* webPageUrlString, NSString* originalUrl) {
    if ([NSUserDefaults.lcUserDefaults boolForKey:@"LCOpenWebPageWithoutAsking"]) {
        openUniversalLink(webPageUrlString);
        return;
    }
    
    NSURLComponents* newUrlComp = [NSURLComponents componentsWithString:originalUrl];
    __block BOOL anotherLCLaunched = false;
    forEachInstalledNotCurrentLC(YES, ^(NSString * scheme, BOOL* isBreak) {
        newUrlComp.scheme = scheme;
        [UIApplication.sharedApplication openURL:newUrlComp.URL options:@{} completionHandler:nil];
        *isBreak = YES;
        anotherLCLaunched = YES;
        return;
    });
    if(anotherLCLaunched) {
        return;
    }
    
    NSString *message = @"lc.guestTweak.openWebPageTip".loc;
    UIWindow *window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"LiveContainer" message:message preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction* okAction = [UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
        [NSClassFromString(@"LCSharedUtils") setWebPageUrlForNextLaunch:webPageUrlString];
        [NSClassFromString(@"LCSharedUtils") launchToGuestAppWithClassicMode:0];
    }];
    [alert addAction:okAction];
    UIAlertAction* openNowAction = [UIAlertAction actionWithTitle:@"lc.guestTweak.openInCurrentApp".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
        openUniversalLink(webPageUrlString);
        window.windowScene = nil;
    }];

    forEachInstalledNotCurrentLC(NO, ^(NSString * scheme, BOOL* isBreak) {
        UIAlertAction* openlc2Action = [UIAlertAction actionWithTitle:[@"lc.guestTweak.openInLc %@" localizeWithFormat:scheme] style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
            newUrlComp.scheme = scheme;
            [UIApplication.sharedApplication openURL:newUrlComp.URL options:@{} completionHandler:nil];
            window.windowScene = nil;
        }];
        [alert addAction:openlc2Action];
    });
    
    [alert addAction:openNowAction];
    UIAlertAction* cancelAction = [UIAlertAction actionWithTitle:@"lc.common.cancel".loc style:UIAlertActionStyleCancel handler:^(UIAlertAction * action) {
        window.windowScene = nil;
    }];
    [alert addAction:cancelAction];
    window.rootViewController = [UIViewController new];
    window.windowLevel = UIApplication.sharedApplication.windows.lastObject.windowLevel + 1;
    window.windowScene = (id)UIApplication.sharedApplication.connectedScenes.anyObject;
    [window makeKeyAndVisible];
    [window.rootViewController presentViewController:alert animated:YES completion:nil];
    objc_setAssociatedObject(alert, @"window", window, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    

}

void LCOpenSideStoreURL(NSURL* sidestoreUrl) {
    if ([NSUserDefaults.lcUserDefaults boolForKey:@"LCSwitchAppWithoutAsking"]) {
        [NSUserDefaults.lcUserDefaults setObject:sidestoreUrl.absoluteString forKey:@"launchAppUrlScheme"];
        [NSUserDefaults.lcUserDefaults setObject:@"builtinSideStore" forKey:@"selected"];
        [NSClassFromString(@"LCSharedUtils") launchToGuestAppWithClassicMode:0];
        // L14-7：漏了 return，分支后继续建窗弹确认框，用户再点 OK 又启动
        // 一次；两个同款函数（LCShowSwitchAppConfirmation、LCOpenWebPage）
        // 的“不询问”分支都有 return，唯独这里漏了。3.8.495（L14）
        return;
    }
    NSString *message = [@"lc.guestTweak.appSwitchTip %@" localizeWithFormat:@"SideStore"];
    UIWindow *window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"LiveContainer" message:message preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction* okAction = [UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
        [NSUserDefaults.lcUserDefaults setObject:sidestoreUrl.absoluteString forKey:@"launchAppUrlScheme"];
        [NSUserDefaults.lcUserDefaults setObject:@"builtinSideStore" forKey:@"selected"];
        [NSClassFromString(@"LCSharedUtils") launchToGuestAppWithClassicMode:0];
    }];
    [alert addAction:okAction];
    
    UIAlertAction* cancelAction = [UIAlertAction actionWithTitle:@"lc.common.cancel".loc style:UIAlertActionStyleCancel handler:^(UIAlertAction * action) {
        window.windowScene = nil;
    }];
    [alert addAction:cancelAction];
    window.rootViewController = [UIViewController new];
    window.windowLevel = UIApplication.sharedApplication.windows.lastObject.windowLevel + 1;
    window.windowScene = (id)UIApplication.sharedApplication.connectedScenes.anyObject;
    [window makeKeyAndVisible];
    [window.rootViewController presentViewController:alert animated:YES completion:nil];
    objc_setAssociatedObject(alert, @"window", window, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    
}

void authenticateUser(void (^completion)(BOOL success, NSError *error)) {
    LAContext *context = [[LAContext alloc] init];
    NSError *error = nil;

    if ([context canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&error]) {
        NSString *reason = @"lc.utils.requireAuthentication".loc;

        // Evaluate the policy for both biometric and passcode authentication
        [context evaluatePolicy:LAPolicyDeviceOwnerAuthentication
                localizedReason:reason
                          reply:^(BOOL success, NSError * _Nullable evaluationError) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (success) {
                    completion(YES, nil);
                } else {
                    completion(NO, evaluationError);
                }
            });
        }];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            if([error code] == LAErrorPasscodeNotSet) {
                completion(YES, nil);
            } else {
                completion(NO, error);
            }
        });
    }
}

void handleLiveContainerLaunch(NSString* bundleName, NSString* containerFolderName, NSURL* url) {
    // check if there are other LCs is running this app
        NSString* runningLC = [NSClassFromString(@"LCSharedUtils") getContainerUsingLCSchemeWithFolderName:containerFolderName];
        // the app is running in an lc, that lc is not me, also is not my avatar
        if(runningLC) {
            if([runningLC hasSuffix:@"liveprocess"]) {
                runningLC = runningLC.stringByDeletingPathExtension;
            }
            // L14-6：L10-12 同款漏网处（宿主侧 LCBootstrap.m:900 已修，游客侧
            // 这里漏了）：bundle-name 是 .app 文件夹名，带空格的 App（如
            // "Pokémon GO.app"）裸插进 URL 会让 [NSURL URLWithString:] 返
            // nil，openURL:nil 静默无事，客 App 切不过去。两参数照 L10-12
            // 用 URLQueryAllowedCharacterSet 编码，建出的 NSURL 判空再 open。
            // 3.8.495（L14）
            // L60-1：URLQueryAllowedCharacterSet 会放行 &（query 分隔符），
            // 名里带 &（如 H&M.app）时接收侧会从 & 处切断；把 & 排除。
            NSMutableCharacterSet *czfQueryValueAllowed = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
            [czfQueryValueAllowed removeCharactersInString:@"&"];
            NSString* encodedBundleName = [bundleName stringByAddingPercentEncodingWithAllowedCharacters:czfQueryValueAllowed] ?: bundleName;
            NSString* encodedContainerFolderName = [containerFolderName stringByAddingPercentEncodingWithAllowedCharacters:czfQueryValueAllowed] ?: containerFolderName;
            NSString* urlStr = [NSString stringWithFormat:@"%@://livecontainer-launch?bundle-name=%@&container-folder-name=%@", runningLC, encodedBundleName, encodedContainerFolderName];
            NSURL* handoverURL = [NSURL URLWithString:urlStr];
            if (handoverURL) {
                [UIApplication.sharedApplication openURL:handoverURL options:@{} completionHandler:nil];
            }
            return;
        }
        
        bool isSharedApp = false;
        NSBundle* bundle = [NSClassFromString(@"LCSharedUtils") findBundleWithBundleId: bundleName isSharedAppOut:&isSharedApp];
        NSDictionary* lcAppInfo;
        if(bundle) {
            lcAppInfo = [NSDictionary dictionaryWithContentsOfURL:[bundle URLForResource:@"LCAppInfo" withExtension:@"plist"]];
        }
        
        if(!bundle || ([lcAppInfo[@"isHidden"] boolValue] && [NSUserDefaults.lcSharedDefaults boolForKey:@"LCStrictHiding"])) {
            LCShowAppNotFoundAlert(bundleName);
        } else if ([lcAppInfo[@"isLocked"] boolValue]) {
            // need authentication
            authenticateUser(^(BOOL success, NSError *error) {
                if (success) {
                    LCShowSwitchAppConfirmation(url, bundleName, isSharedApp);
                } else {
                    if ([error.domain isEqualToString:LAErrorDomain]) {
                        if (error.code != LAErrorUserCancel) {
                            NSLog(@"[LC] Authentication Error: %@", error.localizedDescription);
                        }
                    } else {
                        NSLog(@"[LC] Authentication Error: %@", error.localizedDescription);
                    }
                }
            });
        } else {
            LCShowSwitchAppConfirmation(url, bundleName, isSharedApp);
        }
    
}

BOOL shouldRedirectOpenURLToHost(NSURL* url) {
    NSUserDefaults *ud = NSUserDefaults.lcSharedDefaults;
    return NSUserDefaults.isLiveProcess &&
    [ud boolForKey:@"LCRedirectURLToHost"] &&
    [[ud arrayForKey:@"LCGuestURLSchemes"] containsObject:url.scheme];
}
BOOL canAppOpenItself(NSURL* url) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *infoDictionary = [[NSBundle mainBundle] infoDictionary];
        NSArray *urlTypes = [infoDictionary objectForKey:@"CFBundleURLTypes"];
        LCSupportedUrlSchemes = [[NSMutableArray alloc] init];
        for (NSDictionary *urlType in urlTypes) {
            NSArray *schemes = [urlType objectForKey:@"CFBundleURLSchemes"];
            for(NSString* scheme in schemes) {
                [LCSupportedUrlSchemes addObject:[scheme lowercaseString]];
            }
        }
    });
    return [LCSupportedUrlSchemes containsObject:[url.scheme lowercaseString]];
}

typedef NS_ENUM(NSInteger, LCControlAppURLHandling) {
    LCControlAppURLHandlingPassThrough,
    LCControlAppURLHandlingReplaceURL,
    LCControlAppURLHandlingStop,
};

static NSString* LCDecodedURLStringFromControlURL(NSURL *url) {
    NSURLComponents* lcUrl = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSString* realUrlEncoded = nil;
    for(NSURLQueryItem *queryItem in lcUrl.queryItems) {
        if([queryItem.name isEqualToString:@"url"]) {
            realUrlEncoded = queryItem.value;
            break;
        }
    }
    if(!realUrlEncoded) {
        realUrlEncoded = lcUrl.queryItems.firstObject.value;
    }
    if(!realUrlEncoded) {
        return nil;
    }
    NSData *decodedData = [[NSData alloc] initWithBase64EncodedString:realUrlEncoded options:0];
    if(!decodedData) {
        return nil;
    }
    return [[NSString alloc] initWithData:decodedData encoding:NSUTF8StringEncoding];
}

static void resolveLaunchExtensionFileBookmark(void) {
    NSData* bookmarkData = [NSUserDefaults.lcSharedDefaults dataForKey:@"LCLaunchExtensionFileBookmark"];
    if(!bookmarkData) {
        return;
    }
    BOOL isStale = NO;
    NSError* error = nil;
    NSURL* resolvedURL = [NSURL URLByResolvingBookmarkData:bookmarkData
                                                   options:(1UL << 10)
                                             relativeToURL:nil
                                       bookmarkDataIsStale:&isStale
                                                     error:&error];
    if(!resolvedURL) {
        NSLog(@"[LC] Failed to resolve shared file bookmark: %@", error.localizedDescription);
    }
    [NSUserDefaults.lcSharedDefaults removeObjectForKey:@"LCLaunchExtensionFileBookmark"];
    
}

static LCControlAppURLHandling LCHandleControlAppURL(NSURL *url, NSString** modifiedURLStr) {
    if(!url || url.isFileURL) {
        return LCControlAppURLHandlingPassThrough;
    }

    // pass through sidestore urls
    if(NSUserDefaults.isSideStore && ![url.scheme isEqualToString:@"livecontainer"]) {
        return LCControlAppURLHandlingPassThrough;
    }

    if([url.scheme isEqualToString:@"sidestore"]) {
        LCOpenSideStoreURL(url);
        return LCControlAppURLHandlingStop;
    }

    NSString *lcScheme = NSUserDefaults.lcAppUrlScheme;
    // pass through any url that should not be handled by current lc
    if(![url.scheme isEqualToString:lcScheme]) {
        return LCControlAppURLHandlingPassThrough;
    }
    NSString* urlHost = url.host;
    
    if([urlHost isEqualToString:@"livecontainer-relaunch"]) {
        return LCControlAppURLHandlingStop;
    }
    
    if([urlHost isEqualToString:@"livecontainer-launch"]) {
        // If it's not current app, then switch, otherwise check if we need to open the url
        NSString* bundleName = nil;
        NSString* openUrl = nil;
        NSString* containerFolderName = nil;
        NSURLComponents* components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
        for (NSURLQueryItem* queryItem in components.queryItems) {
            if ([queryItem.name isEqualToString:@"bundle-name"]) {
                bundleName = queryItem.value;
            } else if ([queryItem.name isEqualToString:@"open-url"]) {
                NSData *decodedData = [[NSData alloc] initWithBase64EncodedString:queryItem.value options:0];
                openUrl = [[NSString alloc] initWithData:decodedData encoding:NSUTF8StringEncoding];
            } else if ([queryItem.name isEqualToString:@"container-folder-name"]) {
                containerFolderName = queryItem.value;
            }
        }
        
        // launch to LiveContainerUI
        if([bundleName isEqualToString:@"ui"]) {
            LCShowSwitchAppConfirmation(url, @"LiveContainer", false);
            return LCControlAppURLHandlingStop;
        }
        
        NSString* containerId = [NSString stringWithUTF8String:getenv("HOME")].lastPathComponent;
        if(!containerFolderName) {
            containerFolderName = findDefaultContainerWithBundleId(bundleName);
        }
        // current bundlename and container folder name matches OR sidestore is running and we are launching builtinSideStore
        if (([bundleName isEqualToString:NSBundle.mainBundle.bundlePath.lastPathComponent] && [containerId isEqualToString:containerFolderName]) ||
            (NSUserDefaults.isSideStore && [bundleName isEqualToString:@"builtinSideStore"])) {
            if(openUrl) {
                if([openUrl hasPrefix:@"file:"]) {
                    resolveLaunchExtensionFileBookmark();
                    *modifiedURLStr = openUrl;
                    return LCControlAppURLHandlingReplaceURL;
                } else {
                    openUniversalLink(openUrl);
                }
            }
        } else {
            if([bundleName isEqualToString:@"builtinSideStore"]) {
                LCShowSwitchAppConfirmation(url, @"SideStore", NO);
                return LCControlAppURLHandlingStop;
            }
            handleLiveContainerLaunch(bundleName, containerFolderName, url);
        }
        
        return LCControlAppURLHandlingStop;
    }

    if([urlHost isEqualToString:@"open-web-page"]) {
        NSString *decodedUrl = LCDecodedURLStringFromControlURL(url);
        if(decodedUrl) {
            LCOpenWebPage(decodedUrl, url.absoluteString);
        }
        return LCControlAppURLHandlingStop;
    }

    if([urlHost isEqualToString:@"open-url"]) {
        NSString *decodedUrl = LCDecodedURLStringFromControlURL(url);
        if(!decodedUrl) {
            return LCControlAppURLHandlingStop;
        }
        // it's a Universal link, let's call -[UIActivityContinuationManager handleActivityContinuation:isSuspended:]
        if([decodedUrl hasPrefix:@"https"]) {
            openUniversalLink(decodedUrl);
            return LCControlAppURLHandlingStop;
        }
        *modifiedURLStr = decodedUrl;
        return LCControlAppURLHandlingReplaceURL;
    }

    if([urlHost isEqualToString:@"install"]) {
        LCShowAlert(@"lc.guestTweak.restartToInstall".loc);
        return LCControlAppURLHandlingStop;
    }

    return LCControlAppURLHandlingStop;
}

// Handler for AppDelegate
@implementation UIApplication(LiveContainerHook)
- (void)hook__applicationOpenURLAction:(id)action payload:(NSDictionary *)payload origin:(id)origin {
    NSURL *url = [NSURL URLWithString:payload[UIApplicationLaunchOptionsURLKey]];
    NSString* replacementURLString = nil;
    LCControlAppURLHandling decision = LCHandleControlAppURL(url, &replacementURLString);
    if(decision == LCControlAppURLHandlingStop) {
        return;
    }
    if(decision == LCControlAppURLHandlingReplaceURL) {
        NSMutableDictionary* newPayload = [payload mutableCopy];
        newPayload[UIApplicationLaunchOptionsURLKey] = replacementURLString;
        [self hook__applicationOpenURLAction:action payload:newPayload origin:origin];
        return;
    }
    [self hook__applicationOpenURLAction:action payload:payload origin:origin];
}

- (void)hook__connectUISceneFromFBSScene:(id)scene transitionContext:(UIApplicationSceneTransitionContext*)context {
    // 第一百三十七版 [MT] 探针 P2：场景连接钩子入口——宿主
    // 递的场景到客侧没（与宿主 hostSceneReady 对照：宿主有
    // 这条没＝断在进程间；这条有而其后仍白＝断在客侧建窗）。
    CZFMTGuestTrace(@"guestConnectBegin", [NSString stringWithFormat:@"scene=%d|payload=%lu|actions=%lu", scene != nil, (unsigned long)(context ? [context.payload count] : 0), (unsigned long)(context ? [context.actions count] : 0)]);
#if !TARGET_OS_MACCATALYST
    NSString* decodedUrlStr = launchURLProcessed ? nil : NSUserDefaults.lcLaunchURL;
    launchURLProcessed = YES;
    NSString* urlStr;
        
    if(!decodedUrlStr && context.payload && (urlStr = context.payload[UIApplicationLaunchOptionsURLKey])) {
        do {
            if([urlStr hasPrefix:[NSString stringWithFormat: @"%@://open-url", NSUserDefaults.lcAppUrlScheme]]) {
                NSURLComponents* lcUrl = [NSURLComponents componentsWithString:urlStr];
                // L14-8：livecontainer://open-url 无 query 时 queryItems 是
                // 空数组，[0] 抛 NSRangeException 崩；同文件
                // LCDecodedURLStringFromControlURL 已用安全的
                // queryItems.firstObject.value。3.8.495（L14）
                NSString* realUrlEncoded = lcUrl.queryItems.firstObject.value;
                if(!realUrlEncoded) break;
                // Convert the base64 encoded url into String
                NSData *decodedData = [[NSData alloc] initWithBase64EncodedString:realUrlEncoded options:0];
                decodedUrlStr = [[NSString alloc] initWithData:decodedData encoding:NSUTF8StringEncoding];
            } else if([urlStr hasPrefix:NSUserDefaults.lcAppUrlScheme]) {
                context.payload = nil;
                context.actions = nil;
            }
        } while (0);
    }
    
    do {
        if(!decodedUrlStr) break;
        NSURL* decodedUrl = [NSURL URLWithString:decodedUrlStr];
        if(decodedUrl.isFileURL) {
            resolveLaunchExtensionFileBookmark();
        }
        
        NSMutableDictionary* newDict = [context.payload mutableCopy];
        if(!newDict) newDict = [NSMutableDictionary new];
        newDict[UIApplicationLaunchOptionsURLKey] = decodedUrlStr;
        context.payload = newDict;
        
        
        UIOpenURLAction *urlAction = nil;
        for (id obj in context.actions.allObjects) {
            if ([obj isKindOfClass:UIOpenURLAction.class]) {
                urlAction = obj;
                break;
            }
        }
        
        NSMutableSet *newActions = context.actions.mutableCopy;
        if(newActions && urlAction) {
            [newActions removeObject:urlAction];
        }
        if(!newActions) newActions = [NSMutableSet new];
        
        UIOpenURLAction *newUrlAction = [[UIOpenURLAction alloc] initWithURL:decodedUrl];
        [newActions addObject:newUrlAction];
        context.actions = newActions;
        
    } while(0);
    
#endif
    [self hook__connectUISceneFromFBSScene:scene transitionContext:context];
    // 第一百三十七版 [MT] 探针 P2：原实现返回后连接落没落
    // 地——看已连接场景数（0＝原实现没连上）。
    CZFMTGuestTrace(@"guestConnectEnd", [NSString stringWithFormat:@"scenes=%lu", (unsigned long)UIApplication.sharedApplication.connectedScenes.count]);
    // 第一百四十版 Mori 修复：连接落地收编扫（机制与判据
    // 见 CZFMTAttemptAdoptOrphanWindows 处注释）。多任务专
    // 属，经典模式不走此路。落地时点无可用 scene 时返回
    // NO，在下面 +1s 时点（settings 落定后）补跑一次。
    BOOL czfAdoptSettled = YES;
    if (NSUserDefaults.isLiveProcess) {
        czfAdoptSettled = CZFMTAttemptAdoptOrphanWindows();
    }
    // 第一百三十八版 [MT] 探针：连接落地后 +1s/+3.5s 各
    // dump 一次全量窗口状态——等宿主 settings 传播完，看老
    // App 主窗口的落定 frame/scene/根 VC。每进程最多两轮，
    // 防重连刷屏（写入器另有 400 行总上限兜底）。
    static int czfMTDumpRounds = 0;
    if (czfMTDumpRounds < 2) {
        czfMTDumpRounds++;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (NSUserDefaults.isLiveProcess && !czfAdoptSettled) {
                CZFMTAttemptAdoptOrphanWindows();
            }
            CZFMTDumpWindows(@"+1s");
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CZFMTDumpWindows(@"+3.5s");
        });
    }
}

-(BOOL)hook__handleDelegateCallbacksWithOptions:(id)arg1 isSuspended:(BOOL)arg2 restoreState:(BOOL)arg3 {
    BOOL ans = [self hook__handleDelegateCallbacksWithOptions:arg1 isSuspended:arg2 restoreState:arg3];
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
//        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            LSApplicationWorkspace* workspace = [objc_lookUpClass("LSApplicationWorkspace") defaultWorkspace];
            [workspace openApplicationWithBundleID:@"com.apple.springboard"];
            [workspace openApplicationWithBundleID:NSUserDefaults.lcMainBundle.bundleIdentifier];
        });

    });


    return ans;
}

- (void)hook_openURL:(NSURL *)url options:(NSDictionary<NSString *,id> *)options completionHandler:(void (^)(_Bool))completion {
    if(NSUserDefaults.isSideStore && ![url.scheme isEqualToString:@"livecontainer"]) {
        [self hook_openURL:url options:options completionHandler:completion];
        return;
    }
    
    BOOL openSelf = canAppOpenItself(url);
    BOOL redirectToHost = shouldRedirectOpenURLToHost(url);;
    if(openSelf || redirectToHost) {
        NSString* schemeToUse = openSelf ? NSUserDefaults.lcAppUrlScheme : @"livecontainer";
        NSData *data = [url.absoluteString dataUsingEncoding:NSUTF8StringEncoding];
        NSString *encodedUrl = [data base64EncodedStringWithOptions:0];
        NSString* finalUrlStr = [NSString stringWithFormat:@"%@://open-url?url=%@", schemeToUse, encodedUrl];
        NSURL* finalUrl = [NSURL URLWithString:finalUrlStr];
        [self hook_openURL:finalUrl options:options completionHandler:completion];
    } else {
        [self hook_openURL:url options:options completionHandler:completion];
    }
}
- (BOOL)hook_canOpenURL:(NSURL *) url {
    return canAppOpenItself(url) || shouldRedirectOpenURLToHost(url) || [self hook_canOpenURL:url];
}

- (void)hook_setDelegate:(id<UIApplicationDelegate>)delegate {
    // 第一百三十七版 [MT] 探针：分流判定留痕——delegate 实
    // 现场景配置方法没（cfg=1 走场景路、cfg=0 走老 App 窗口
    // 补丁路；Mori 属哪路、考古名次 4 的先决确认就看这一条）。
    CZFMTGuestTrace(@"guestSetDelegate", [delegate respondsToSelector:@selector(application:configurationForConnectingSceneSession:options:)] ? @"cfg=1" : @"cfg=0");
    if(![delegate respondsToSelector:@selector(application:configurationForConnectingSceneSession:options:)]) {
        // Fix old apps black screen when UIApplicationSupportsMultipleScenes is YES
        // L57-3：swizzle 是裸 method_exchangeImplementations（utils.h:30），
        // 二次调 setDelegate:（老 App 手动再设一次 delegate）会把四处钩子
        // 换回去，黑屏修法静默丢失；只换一次。首个 delegate 若是新版（走
        // respondsToSelector 分支），标志不动，后来的老 delegate 照样换。
        static BOOL czfWindowHooksInstalled = NO;
        if (!czfWindowHooksInstalled) {
            czfWindowHooksInstalled = YES;
            swizzle(UIWindow.class, @selector(makeKeyAndVisible), @selector(hook_makeKeyAndVisible));
            swizzle(UIWindow.class, @selector(makeKeyWindow), @selector(hook_makeKeyWindow));
            swizzle(UIWindow.class, @selector(setHidden:), @selector(hook_setHidden:));
            // 第一百三十八版 [MT] 探针：根 VC 装窗时刻留痕（只记
            // 录、原实现之后，见 UIWindow(hook) 的 hook_setRootViewController:）。
            swizzle(UIWindow.class, @selector(setRootViewController:), @selector(hook_setRootViewController:));
            // 第一百三十九版 [MT] 探针：窗口出生点（两个 init）
            // 与场景赋值口（setWindowScene:）留痕＋出生登记（只
            // 在原实现之后记一行，见 UIWindow(hook) 对应实现与
            // CZFMTRegisterWindow 处注释）。initWithCoder: 是
            // UIView 的继承实现、本仓 swizzle 是裸 exchange，
            // 装它会误伤父类，故不装——故事板窗口的创建走
            // initWithFrame:，仍在覆盖内。
            swizzle(UIWindow.class, @selector(initWithFrame:), @selector(hook_initWithFrame:));
            swizzle(UIWindow.class, @selector(initWithWindowScene:), @selector(hook_initWithWindowScene:));
            swizzle(UIWindow.class, @selector(setWindowScene:), @selector(hook_setWindowScene:));
            // Fix apps that do not support UISceneDelegate getting 0 status bar frame
            swizzle(UIApplication.class, @selector(statusBarFrame), @selector(hook_statusBarFrame));
        }
    }
    [self hook_setDelegate:delegate];
}

+ (BOOL)_wantsApplicationBehaviorAsExtension {
    // Fix LiveProcess: Make _UIApplicationWantsExtensionBehavior return NO so delegate code runs in the run loop
    return YES;
}

- (CGRect)hook_statusBarFrame {
    UIStatusBarManager* manager = [(UIWindowScene*)(UIApplication.sharedApplication.connectedScenes.anyObject) statusBarManager];
    if(manager) {
        return manager.statusBarFrame;
    } else {
        return [self hook_statusBarFrame];
    }
}

@end

// Handler for SceneDelegate
@implementation UIScene(LiveContainerHook)
- (void)hook_scene:(id)scene didReceiveActions:(NSSet *)actions fromTransitionContext:(id)context {
    UIOpenURLAction *urlAction = nil;
    for (id obj in actions.allObjects) {
        if ([obj isKindOfClass:UIOpenURLAction.class]) {
            urlAction = obj;
            break;
        }
    }

    if(!urlAction) {
        [self hook_scene:scene didReceiveActions:actions fromTransitionContext:context];
        return;
    }
    NSString* replacementURLString = nil;
    LCControlAppURLHandling decision = LCHandleControlAppURL(urlAction.url, &replacementURLString);
    if(decision == LCControlAppURLHandlingStop) {
        return;
    }
    if(decision == LCControlAppURLHandlingReplaceURL) {
        NSURL* finalURL = [NSURL URLWithString:replacementURLString];
        if(!finalURL) {
            return;
        }
        NSMutableSet *newActions = actions.mutableCopy;
        [newActions removeObject:urlAction];
        UIOpenURLAction *newUrlAction = [[UIOpenURLAction alloc] initWithURL:finalURL];
        [newActions addObject:newUrlAction];
        [self hook_scene:scene didReceiveActions:newActions fromTransitionContext:context];
        return;
    }
    [self hook_scene:scene didReceiveActions:actions fromTransitionContext:context];
}

- (void)hook_openURL:(NSURL *)url options:(UISceneOpenExternalURLOptions *)options completionHandler:(void (^)(BOOL success))completion {
    BOOL openSelf = canAppOpenItself(url);
    BOOL redirectToHost = shouldRedirectOpenURLToHost(url);
    if(openSelf || redirectToHost) {
        NSString* schemeToUse = openSelf ? NSUserDefaults.lcAppUrlScheme : @"livecontainer";
        NSData *data = [url.absoluteString dataUsingEncoding:NSUTF8StringEncoding];
        NSString *encodedUrl = [data base64EncodedStringWithOptions:0];
        NSString* finalUrlStr = [NSString stringWithFormat:@"%@://open-url?url=%@", schemeToUse, encodedUrl];
        NSURL* finalUrl = [NSURL URLWithString:finalUrlStr];
        [self hook_openURL:finalUrl options:options completionHandler:completion];
    } else {
        [self hook_openURL:url options:options completionHandler:completion];
    }
}
@end

@implementation FBSSceneParameters(LiveContainerHook)
- (instancetype)hook_initWithXPCDictionary:(NSDictionary*)dict {

    FBSSceneParameters* ans = [self hook_initWithXPCDictionary:dict];
    UIMutableApplicationSceneSettings* settings = [ans.settings mutableCopy];
    UIMutableApplicationSceneClientSettings* clientSettings = [ans.clientSettings mutableCopy];
    [settings setInterfaceOrientation:LCOrientationLock];
    [clientSettings setInterfaceOrientation:LCOrientationLock];
    ans.settings = settings;
    ans.clientSettings = clientSettings;
    return ans;
}
@end



@implementation UIViewController(LiveContainerHook)

- (UIInterfaceOrientationMask)hook___supportedInterfaceOrientations {
    if(LCOrientationLock == UIInterfaceOrientationLandscapeRight) {
        return UIInterfaceOrientationMaskLandscape;
    } else {
        return UIInterfaceOrientationMaskPortrait;
    }

}

- (BOOL)hook_shouldAutorotateToInterfaceOrientation:(NSInteger)orientation {
    return YES;
}

@end

@implementation UIWindow(hook)
- (void)hook_setAutorotates:(BOOL)autorotates forceUpdateInterfaceOrientation:(BOOL)force {
    [self hook_setAutorotates:YES forceUpdateInterfaceOrientation:YES];
}

- (void)hook_makeKeyAndVisible {
    [self updateWindowScene];
    [self hook_makeKeyAndVisible];
    // 第一百三十八版 [MT] 探针：窗口被要求显形之后的当刻
    // 状态（updateWindowScene 记的是显形前，这条补显形后）。
    CZFMTGuestTrace(@"guestWinShow", CZFMTWindowState(self));
}
- (void)hook_setRootViewController:(UIViewController *)rootViewController {
    [self hook_setRootViewController:rootViewController];
    // 第一百三十八版 [MT] 探针：根 VC 装上窗口的这一刻——
    // 内容有没有提交给窗口、提交时窗口是什么状态。
    CZFMTGuestTrace(@"guestWinRoot", CZFMTWindowState(self));
}
- (instancetype)hook_initWithFrame:(CGRect)frame {
    UIWindow *w = [self hook_initWithFrame:frame];
    // 第一百三十九版 [MT] 探针：窗口出生登记（登记簿与判
    // 读见 CZFMTRegisterWindow 处注释）——出生时刻、出生
    // 时场景连接落没落地（conns）、出生自带 scene 没，全
    // 在这一行。只在原实现之后记，不改返回值。
    CZFMTRegisterWindow(w);
    CZFMTGuestTrace(@"guestWinCreate", [NSString stringWithFormat:@"via=frame|conns=%lu|%@", (unsigned long)UIApplication.sharedApplication.connectedScenes.count, CZFMTWindowState(w)]);
    return w;
}
- (instancetype)hook_initWithWindowScene:(UIWindowScene *)windowScene {
    UIWindow *w = [self hook_initWithWindowScene:windowScene];
    // 第一百三十九版 [MT] 探针：同 hook_initWithFrame:，
    // 这是带着 scene 出生的入口。
    CZFMTRegisterWindow(w);
    CZFMTGuestTrace(@"guestWinCreate", [NSString stringWithFormat:@"via=scene|conns=%lu|%@", (unsigned long)UIApplication.sharedApplication.connectedScenes.count, CZFMTWindowState(w)]);
    return w;
}
- (void)hook_setWindowScene:(UIWindowScene *)windowScene {
    [self hook_setWindowScene:windowScene];
    // 第一百三十九版 [MT] 探针：一切场景赋值的必经口——
    // 谁在何时给哪个窗口赋了 scene（或剥掉，arg=0）全记
    // 一行；老窗口补丁自己的赋值（updateWindowScene）也
    // 会过这里，与系统内部赋值同口径对照。
    CZFMTGuestTrace(@"guestWinScene", [NSString stringWithFormat:@"arg=%d|%@", windowScene != nil, CZFMTWindowState(self)]);
}
- (void)hook_makeKeyWindow {
    [self updateWindowScene];
    [self hook_makeKeyWindow];
}
- (void)hook_resignKeyWindow {
    [self updateWindowScene];
    [self hook_resignKeyWindow];
}
- (void)hook_setHidden:(BOOL)hidden {
    [self updateWindowScene];
    [self hook_setHidden:hidden];
}
- (void)updateWindowScene {
    for(UIWindowScene *windowScene in UIApplication.sharedApplication.connectedScenes) {
        if(!self.windowScene && self.screen == windowScene.screen) {
            self.windowScene = windowScene;
            break;
        }
    }
    // 第一百三十七版 [MT] 探针 P3：老 App 窗口补 scene 的结
    // 果——当时已连接场景几个、本窗挂上没（scenes=0 或
    // attached=0 又永不纠正，即考古名次 4 的失效形态）。
    // 第一百三十八版续：尾巴带上本窗全状态（frame/scene
    // bounds/根 VC/层级），与 guestWinShow/guestWinRoot 对照。
    CZFMTGuestTrace(@"guestUpdateWindowScene", [NSString stringWithFormat:@"scenes=%lu|attached=%d|%@", (unsigned long)UIApplication.sharedApplication.connectedScenes.count, self.windowScene != nil, CZFMTWindowState(self)]);
}
@end
