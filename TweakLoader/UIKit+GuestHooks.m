@import UIKit;
#import "LCSharedUtils.h"
#import "UIKitPrivate.h"
#import "../LiveContainer/utils.h"
#import <LocalAuthentication/LocalAuthentication.h>
#import "Localization.h"

UIInterfaceOrientation LCOrientationLock = UIInterfaceOrientationUnknown;
NSMutableArray<NSString*>* LCSupportedUrlSchemes = nil;
BOOL launchURLProcessed = NO;

// 窗口出生登记簿（弱引用，不延长任何窗口寿命）：两个
// UIWindow 初始化入口把窗口登记进来。用途只剩一处——
// 第一百四十六版激活补递门①与根 VC 出场钩在 keyWindow
// /windows 首项拿不到带根 VC 的主窗时的兜底查找（老式
// App 的主窗口可能从未出现在 UIApplication.windows 枚
// 举里，812 真机实测钉死）。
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
// 第一百五十一版 [MT] 修复（空路径方案请求补名）：
// 3.8.835 真机定案——lastErr=NSCocoaErrorDomain|256|
// 未能打开文件"public"；loadURL=capacitor://localhost
// （空路径）；selfRead 证 public/index.html 在客进程
// 里 exists=1、readOK=1、bytes=275700（读通道无碍）；
// v150 的 +1.5s 重载同一 URL 仍 256（竞态说排除）。
// 机制钉死：Capacitor 处理器拿到空路径请求，把
// webDir 相对路径 "" 拼成 webDir 目录本身当文件读
// ——目录不是文件、读即 256，index.html 从头到尾
// 没被问过。本版在 loadRequest: 钩子转发原实现之前
// 加一层兼容垫片：请求 URL 的 scheme 非空、不在通
// 用方案排除集（http/https/file/about/data/blob/
// javascript/tel/sms/mailto）内、且 path 长度为 0
// （纯方案根请求）时，用 NSURLComponents 把 path
// 补成 /index.html（host/query/fragment 原样保留），
// 以改写后的请求调原实现。理由：空路
// 径的自定义方案根请求本无可供载之物，补的正是
// Capacitor 的默认起始文件名；两种已知处理器形态
// 下都落到真实文件——守卫型（path 为 "/" 或空即回
// index.html）见 /index.html 直接命中，盲拼型以
// webDir 拼 /index.html 亦命中同一文件。红线：带
// 任何路径的请求一律原样返回同一对象；判定与改写
// 全程 @try 包裹、任何异常回原请求，绝不因垫片拦
// 下加载。
static NSURLRequest *CZFMTShimmedRequest(NSURLRequest *request) {
    @try {
        if (![request isKindOfClass:NSURLRequest.class]) return request;
        NSURL *url = request.URL;
        if (!url) return request;
        NSString *scheme = url.scheme.lowercaseString;
        if (scheme.length == 0) return request;
        static NSSet<NSString *> *czfMTShimExcludedSchemes = nil;
        if (!czfMTShimExcludedSchemes) {
            czfMTShimExcludedSchemes = [NSSet setWithObjects:
                @"http", @"https", @"file", @"about", @"data", @"blob",
                @"javascript", @"tel", @"sms", @"mailto", nil];
        }
        if ([czfMTShimExcludedSchemes containsObject:scheme]) return request;
        if (url.path.length != 0) return request;
        NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
        if (!components) return request;
        components.path = @"/index.html";
        NSURL *newURL = components.URL;
        if (!newURL) return request;
        NSMutableURLRequest *rewritten = [request mutableCopy];
        rewritten.URL = newURL;
        return rewritten;
    } @catch (id e) {
        return request;
    }
}


static BOOL CZFMTMethodIsDirect(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *list = class_copyMethodList(cls, &count);
    BOOL direct = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(list[i]) == sel) { direct = YES; break; }
    }
    if (list) free(list);
    return direct;
}

// 网页加载钩子安装（补名垫片的装载点）：WKWebView 的
// loadRequest: 一口。运行时取类、零链接期引用（Tweak-
// Loader 不链 WebKit）；类不在就跳过不置标志、下个时点
// 再试（试装时点见 CZFMTInstallWebProbes 内注释）。
static Method CZFMTLocalizedMethod(Class cls, SEL sel) {
    if (!cls || !sel) return NULL;
    if (![cls instancesRespondToSelector:sel]) return NULL;
    if (!CZFMTMethodIsDirect(cls, sel)) {
        Method inherited = class_getInstanceMethod(cls, sel);
        if (!inherited) return NULL;
        if (!class_addMethod(cls, sel, method_getImplementation(inherited), method_getTypeEncoding(inherited))) return NULL;
    }
    return class_getInstanceMethod(cls, sel);
}
static BOOL czfMTWebProbesInstalled = NO;
void CZFMTInstallWebProbes(void) {
    if (czfMTWebProbesInstalled) return;
    Class wvClass = NSClassFromString(@"WKWebView");
    if (!wvClass) return;
    // 加载入口：转发原实现之前先过补名垫片（第一百五十一
    // 版定案修复，见 CZFMTShimmedRequest 处注释）。装法与
    // 本文件其余运行时钩子同款：方法先本地化到 WKWebView
    // 自身、再 setImplementation 换块 IMP，不用类别——类
    // 别实现会引 _OBJC_CLASS_$_WKWebView 符号，而 Tweak-
    // Loader 不链 WebKit。类不存在（WebKit 还没加载进客
    // 进程）就这次跳过、不置标志，等下个时点再试。试装时
    // 点：构造器（注入当刻）、setDelegate、场景连接落地。
    Method m = CZFMTLocalizedMethod(wvClass, @selector(loadRequest:));
    if (m) {
        IMP orig = method_getImplementation(m);
        SEL sel = @selector(loadRequest:);
        method_setImplementation(m, imp_implementationWithBlock(^(id _self, id request) {
            if ([request isKindOfClass:NSURLRequest.class]) {
                request = CZFMTShimmedRequest((NSURLRequest *)request);
            }
            return ((id (*)(id, SEL, id))orig)(_self, sel, request);
        }));
    }
    czfMTWebProbesInstalled = YES;
}

// 根 VC 出场标记安装：给主窗根 VC 的 viewDidAppear: 装一
// 个只置标记（czfMTRootAppearLogged）的钩子——这个标记
// 是第一百四十六版激活补递门①的判据（根 VC 出场从未送
// 达时才允许走 makeKeyAndVisible 促成）。安装点：构造
// 器、setDelegate、场景连接落地，装过即空转。
static BOOL czfMTLifecycleProbesInstalled = NO;
static NSMutableSet *czfMTRootAppearHookedClasses = nil;
static BOOL czfMTRootAppearLogged = NO;
// 第一百四十六版 Mori 修复：legacy 客标记——hook_set-
// Delegate: 处 delegate 不实现场景配置方法（cfg=0）时置
// YES，供连接落地后的 UIApplication 激活补递门控（见
// CZFMTDeliverLegacyActivationIfNeeded 处注释）。
static BOOL czfMTLegacyGuestSeen = NO;

static void CZFMTInstallRootAppearProbe(void) {
    UIWindow *mainWin = UIApplication.sharedApplication.keyWindow ?: UIApplication.sharedApplication.windows.firstObject;
    UIViewController *root = mainWin.rootViewController;
    if (!root && czfMTWindowRegistry) {
        for (id w in czfMTWindowRegistry.allObjects) {
            if ([w isKindOfClass:UIWindow.class] && [(UIWindow *)w rootViewController]) {
                root = [(UIWindow *)w rootViewController];
                break;
            }
        }
    }
    if (!root) return;
    Class cls = [root class];
    if (!czfMTRootAppearHookedClasses) czfMTRootAppearHookedClasses = [NSMutableSet set];
    NSString *name = NSStringFromClass(cls);
    if ([czfMTRootAppearHookedClasses containsObject:name]) return;
    [czfMTRootAppearHookedClasses addObject:name];
    SEL sel = @selector(viewDidAppear:);
    Method m = CZFMTLocalizedMethod(cls, sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    if (!orig) return;
    method_setImplementation(m, imp_implementationWithBlock(^(id _self, BOOL animated) {
        if (!czfMTRootAppearLogged) {
            czfMTRootAppearLogged = YES;
        }
        ((void (*)(id, SEL, BOOL))orig)(_self, sel, animated);
    }));
}

static void CZFMTInstallLifecycleProbes(void) {
    if (czfMTLifecycleProbesInstalled) return;
    czfMTLifecycleProbesInstalled = YES;
    CZFMTInstallRootAppearProbe();
}


// 第一百四十六版 Mori 全白修复（客侧补递 UIApplication
// 激活）：第 0 步查实现行代码定案——LCBootstrap 与
// TweakLoader 全仓没有任何给 legacy 客递送 App 级激活的
// 代码：DidBecomeActive 只有观察者（145 探针与坞手势）、
// 从无人调 delegate 的 applicationDidBecomeActive:、从
// 无人发 UIApplicationDidBecomeActiveNotification；上游
// 的 _handleDelegateCallbacksWithOptions: 钩子 swizzle 是
// 注释掉的死代码、且只在经典路分支。机制背景：legacy
// 客（cfg=0）在正常 iOS 由 UIApplicationMain 的经典生命
// 周期把激活递到 delegate 与通知中心；LC 多任务里客先
// 以 legacy 路跑完 UIApplicationMain、再由 _connectUI-
// SceneFromFBSScene 事后接上托管场景，UIApplication 级
// 激活递送从未在客进程里发生——applicationState 可长
// 期停在 inactive、根 VC 的 appearance 也可能永不完成，
// 而 Capacitor 的首载正是挂在这条链上（821 实测：
// webview 在、WebContent 进程活着、url=nil 一页未载、
// 客侧 scene act=0）。宿主侧写 scene 的 foreground 值
// （143）与外观事件（144/145）都到不了这一层。本版在
// 客钩子内补递：连接落地后 +1s（settings 已落定的既有
// 时点）由调用点调度进来，先过三道门——仅多任务
// LiveProcess（isLiveProcess，调用点与函数内双检）、仅
// legacy 客（czfMTLegacyGuestSeen，setDelegate 处按
// cfg=0 置位）、仅 applicationState 非 Active（已
// Active 一律跳过，防给正常 App 重复递送）。补递三步：
// ①主窗 appearance 促成——仅当根 VC 出场从未被 145 探
// 针记到（czfMTRootAppearLogged=NO）、主窗已有 root 且
// 还不是 key 窗时，走正规 makeKeyAndVisible（已有 root
// 的 key 窗、系统辅助窗不碰）；②delegate 实现了
// applicationDidBecomeActive: 才调；③发 UIApplication-
// DidBecomeActiveNotification（145 的 guestDidActive
// 一次性观察者会同时留痕对照）。全程记 guestActDeliver
// （补前 appState 与实际补了哪几步）。一次性语义：每
// 次场景连接只调度一次本函数，同连接不重复；场景重连
// 时连接钩子会再调度、按当时 applicationState 重新评
// 估。不伪造 activationState 读数（act 仍由系统场景决
// 定、本函数不碰）；经典路不走此路（调用点在多任务专
// 属的连接钩子内、且 isLiveProcess 门控）。
static void CZFMTDeliverLegacyActivationIfNeeded(void) {
    if (!NSUserDefaults.isLiveProcess) return;
    if (!czfMTLegacyGuestSeen) {
        return;
    }
    UIApplication *app = UIApplication.sharedApplication;
    long stateBefore = (long)app.applicationState;
    if (app.applicationState == UIApplicationStateActive) {
        return;
    }
    BOOL madeKey = NO;
    if (!czfMTRootAppearLogged) {
        UIWindow *mainWin = app.keyWindow ?: app.windows.firstObject;
        if ((!mainWin || !mainWin.rootViewController) && czfMTWindowRegistry) {
            for (id w in czfMTWindowRegistry.allObjects) {
                if ([w isKindOfClass:UIWindow.class] && [(UIWindow *)w rootViewController]) {
                    mainWin = (UIWindow *)w;
                    break;
                }
            }
        }
        if (mainWin && mainWin.rootViewController && !mainWin.isKeyWindow) {
            [mainWin makeKeyAndVisible];
            madeKey = YES;
        }
    }
    BOOL calledDelegate = NO;
    id<UIApplicationDelegate> delegate = app.delegate;
    if (delegate && [delegate respondsToSelector:@selector(applicationDidBecomeActive:)]) {
        [delegate applicationDidBecomeActive:app];
        calledDelegate = YES;
    }
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification object:app];
}

__attribute__((constructor))
static void UIKitGuestHooksInit() {
    if(!NSUserDefaults.lcGuestAppId) return;
    // 第一百五十一版：注入当刻先试装一次网页加载钩子
    // （补名垫片）；此刻客 bundle 通常还没加载、WKWeb-
    // View 类多半不在，取不到类即空转，等 setDelegate/
    // 连接落地再试。
    CZFMTInstallWebProbes();
    // 根 VC 出场标记钩子同点试装（此刻多半没窗可挂，
    // 靠 setDelegate/连接落地逐级补装）。
    CZFMTInstallLifecycleProbes();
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
    // 连接落地时再试装一次网页加载钩子（WebKit 若在
    // setDelegate 时还没加载，这里补上；装过即空转）。
    CZFMTInstallWebProbes();
    // 连接落地时补装根 VC 出场标记钩子（此刻主窗与根
    // VC 已在；装过即空转）。
    CZFMTInstallLifecycleProbes();
    // 第一百四十六版 Mori 修复：连接落地 +1s 补递 legacy
    // 激活（机制与三道门见 CZFMTDeliverLegacyActivation-
    // IfNeeded 处注释）。独立于上面 dump 轮次上限调度——
    // 每次场景连接都调度一次、函数内按 applicationState
    // 与 legacy 标记自筛，同连接不重复、重连重新评估；
    // 非多任务（经典路）在函数首行即返回。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CZFMTDeliverLegacyActivationIfNeeded();
    });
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
    // delegate 定下时装网页加载钩子（补名垫片）——此刻
    // 应用自有框架（含 WebKit）已随主二进制加载完毕，
    // Capacitor 建 webview 在这之后，赶得上。
    CZFMTInstallWebProbes();
    // delegate 定下时补装根 VC 出场标记钩子（构造器若
    // 早于 UIApplication 就绪，这里再试一次）。
    CZFMTInstallLifecycleProbes();
    // 第一百四十六版 Mori 修复：legacy 客（cfg=0）标记落
    // 位——连接落地后的 UIApplication 激活补递只对这类客
    // 开（见 CZFMTDeliverLegacyActivationIfNeeded）。
    if (![delegate respondsToSelector:@selector(application:configurationForConnectingSceneSession:options:)]) {
        czfMTLegacyGuestSeen = YES;
    }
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
}
- (instancetype)hook_initWithFrame:(CGRect)frame {
    UIWindow *w = [self hook_initWithFrame:frame];
    // 窗口出生登记（登记簿用途见 CZFMTRegisterWindow
    // 处注释）。只在原实现之后记，不改返回值。
    CZFMTRegisterWindow(w);
    return w;
}
- (instancetype)hook_initWithWindowScene:(UIWindowScene *)windowScene {
    UIWindow *w = [self hook_initWithWindowScene:windowScene];
    // 同 hook_initWithFrame:，这是带着 scene 出生的入口。
    CZFMTRegisterWindow(w);
    return w;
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
}
@end
