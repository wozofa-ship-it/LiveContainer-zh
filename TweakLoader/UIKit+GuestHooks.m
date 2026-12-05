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

// 第一百四十五版 [MT] 探针（客侧生命周期）：822/823 真机
// 全屏 Mori 仍白、本场尾巴（act 与 guestWebDump）未回收，
// 分支 A（act 仍 0、激活没到）与分支 B（act 已 1 但 url
// 仍 nil、Capacitor 加载触发还缺一环）都还活着。本版在客
// 侧补三个正交观测，把「App 级激活到底进没进客」与「根
// VC 的出场到底送没送达」钉死：guestDidActive（DidBecome-
// Active 通知首次到达，带相对毫秒）、guestRootAppear（主
// 窗根 VC 的 viewDidAppear 首次送达）、各 dump 时点的
// appState（UIApplication.applicationState：0=活跃、1=未
// 活跃、2=后台），外加 guestRecapWeb 的 loads/fails 累计
// 计数（与 v141 的 guestWebLoad/guestWebFail 逐条记录互为
// 印证：loads=0 即加载从未被调用、loads≥1 且 fails≥1 即
// 调用了且失败）。安装函数定义在 CZFMTInstallWebProbes
// 之后，此处先前置声明＋备好相对毫秒与 applicationState
// 两个小工具（dump 在文件前段就要用）。
static void CZFMTInstallLifecycleProbes(void);
static void CZFMTInstallRootAppearProbe(void);
static CFAbsoluteTime czfMTGuestStartTime = 0;
static long CZFMTRelativeMs(void) {
    if (czfMTGuestStartTime == 0) return -1;
    return (long)((CFAbsoluteTimeGetCurrent() - czfMTGuestStartTime) * 1000.0);
}
static long CZFMTApplicationState(void) {
    return (long)UIApplication.sharedApplication.applicationState;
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
    // 第一百四十三版 [MT] 探针补字段：客侧 UIScene 的
    // activationState 本身（act）——八轮探针只记过宿主
    // settings 的 fg，从未记过这个由 FBSScene settings 派
    // 生、WebKit 拿它决定 WebContent 挂起与首帧的值（考
    // 古报告基准差分附记名次 1）。0=未挂接、1=前台活跃、
    // 2=前台未活跃、3=后台；无 scene 记 -1。本版修法若仍
    // 白，看 act 即可判名次 1 生死：各时点皆 1 则撤销、转
    // 容器状态实验；任一时点非 1 则修法对症面再扩大。
    long act = -1;
    if (w.windowScene) {
        sceneBounds = NSStringFromCGRect(w.windowScene.coordinateSpace.bounds);
        act = (long)w.windowScene.activationState;
    }
    return [NSString stringWithFormat:@"win=%p|cls=%@|f=%@|hid=%d|scene=%d|act=%ld|sb=%@|root=%@|lvl=%g|key=%d|sup=%d",
        (void *)w, NSStringFromClass(w.class), NSStringFromCGRect(w.frame), (int)w.hidden,
        w.windowScene != nil, act, sceneBounds,
        w.rootViewController ? NSStringFromClass(w.rootViewController.class) : @"nil",
        w.windowLevel, (int)w.isKeyWindow, w.layer.superlayer != nil];
}

// 第一百四十二版 [MT] 探针（刷屏去重）：guestUpdateWindow-
// Scene 在真机里同窗同状态连发几十条（817 一场尾 80 步几乎
// 全是文本窗的重复记录），把 guestWeb* 判读行挤出弹窗。本
// 版给它加状态签名：win+frame+hid+scene+sb+key 六项全同
// 则不记、任一变了才记。签名按窗指针分桶存；窗口出生时
// 清掉同指针的旧签名（CZFMTRegisterWindow 里调），防指针
// 复用误杀新窗的首条记录。去重只作用于这一条，其余探针
// 记录一条不少。
static NSMutableDictionary<NSNumber *, NSString *> *czfMTUpdateSceneSigs = nil;
static BOOL CZFMTUpdateSceneSigChanged(UIWindow *w) {
    if (!w) return YES;
    if (!czfMTUpdateSceneSigs) {
        czfMTUpdateSceneSigs = [NSMutableDictionary dictionary];
    }
    NSString *sb = w.windowScene ? NSStringFromCGRect(w.windowScene.coordinateSpace.bounds) : @"-";
    NSString *sig = [NSString stringWithFormat:@"%p|%@|%d|%p|%@|%d",
        (void *)w, NSStringFromCGRect(w.frame), (int)w.hidden, (void *)w.windowScene, sb, (int)w.isKeyWindow];
    NSNumber *key = @((uintptr_t)w);
    BOOL changed = ![czfMTUpdateSceneSigs[key] isEqualToString:sig];
    if (changed) {
        czfMTUpdateSceneSigs[key] = sig;
    }
    return changed;
}
static void CZFMTForgetUpdateSceneSig(UIWindow *w) {
    if (w && czfMTUpdateSceneSigs) {
        [czfMTUpdateSceneSigs removeObjectForKey:@((uintptr_t)w)];
    }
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
    // 第一百四十二版：出生即清同指针的旧去重签名（见
    // CZFMTUpdateSceneSigChanged 处注释）。
    CZFMTForgetUpdateSceneSig(w);
    if (!czfMTWindowRegistry) {
        czfMTWindowRegistry = [NSPointerArray weakObjectsPointerArray];
    }
    for (id existing in czfMTWindowRegistry.allObjects) {
        if (existing == w) return;
    }
    [czfMTWindowRegistry addPointer:(__bridge void *)w];
}

static void CZFMTDumpWindows(NSString *tag) {
    // 第一百四十五版：dump 时点顺手重试一次根 VC 出场探针
    // 安装（连接落地时根 VC 可能还没装窗，这里补上；装过
    // 即空转，见 CZFMTInstallRootAppearProbe）。
    CZFMTInstallRootAppearProbe();
    NSMutableString *sb = [NSMutableString stringWithFormat:@"tag=%@|appState=%ld|screen=%@",
        tag, CZFMTApplicationState(), NSStringFromCGRect(UIScreen.mainScreen.bounds)];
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

// 第一百四十一版 [MT] 探针（网页层定点）：814/815 真机
// dump 已把窗口层洗清——Mori 主窗口 f={440,850}、hid=0、
// scene=1、key=1、root=Capacitor.CAPBridgeViewController
// 全部正常，病在 WKWebView 的网页内容没加载/没渲染。考
// 古（报告 v141 附记）亦定：fork 对网页加载路径无直接嫌
// 疑改动。本版把镜头对准网页层本身，四岔判读：(i) 没有
// WKWebView（桥死在建 webview 前）；(ii) webview 在、加
// 载从未发起；(iii) 加载发起且失败（错误域/码指方向）；
// (iv) 加载完成但不渲染（合成层）。仍只写日志、零行为改
// 动：创建/加载钩子只在原实现前后记一行；导航失败留痕
// 走「方法先本地化再 setImplementation 换块 IMP」的低风
// 险路（不做裸 exchange、不碰应用类的方法表结构），且只
// 对真实现了失败回调的 delegate 类装。WKWebView 类全程
// 运行时取（NSClassFromString），本文件不引 WebKit 头。
#import <objc/runtime.h>
static NSString *CZFMTURLSummary(NSURL *url) {
    if (!url) return @"nil";
    NSString *scheme = url.scheme ?: @"?";
    if (url.isFileURL) {
        NSString *p = url.path ?: @"";
        if (p.length > 110) p = [[p substringToIndex:110] stringByAppendingString:@"~"];
        return [NSString stringWithFormat:@"file://%@", p];
    }
    NSString *host = url.host ?: @"";
    NSString *path = url.path ?: @"";
    if (path.length > 80) path = [[path substringToIndex:80] stringByAppendingString:@"~"];
    return [NSString stringWithFormat:@"%@://%@%@", scheme, host, path];
}

static NSPointerArray *czfMTWebViewRegistry = nil;
static void CZFMTRegisterWebView(UIView *wv) {
    if (!wv) return;
    if (!czfMTWebViewRegistry) {
        czfMTWebViewRegistry = [NSPointerArray weakObjectsPointerArray];
    }
    for (id existing in czfMTWebViewRegistry.allObjects) {
        if (existing == wv) return;
    }
    [czfMTWebViewRegistry addPointer:(__bridge void *)wv];
}

// 第一百四十五版 [MT] 探针：加载/失败累计计数——五个加
// 载入口的钩子与导航失败留痕各在记 guestWebLoad/
// guestWebFail 的同点 +1，+8s 复述（CZFMTDumpRecap）的
// guestRecapWeb 带上累计值：loads=0 即整个会话里加载从
// 未被调用（分支 B 里 Capacitor 的触发根本没响）、loads
// ≥1 且 fails≥1 即调用了且失败（转查错误码方向），与逐
// 条记录互为印证、防逐条记录被 400 行上限截断后误判。
static NSUInteger czfMTWebLoadCount = 0;
static NSUInteger czfMTWebFailCount = 0;

// 第一百四十八版追加 [MT] 探针：最近一次导航失败的常驻
// 摘要 lastErr——3.8.826 真机复述定案 loads=1/fails=1：
// 首个导航被叫起且立即失败，错误细节只在逐条
// guestWebFail 里、埋在记录中段，用户截图够不着。本版
// 起失败钩子在记 fail 的同点把 domain/code/
// localizedDescription（消毒截断）＋失败请求 URL 存进
// czfMTWebLastErr，guestWebDump 与 guestRecapWeb 本行
// 带 lastErr= 输出；didCommit（导航成功提交）后清零。
// 只加记录、不改任何行为。
static NSString *czfMTWebLastErr = nil;
static NSString *CZFMTLastErrSummary(NSError *error, NSURL *url) {
    NSString *desc = error.localizedDescription ?: @"?";
    desc = [[desc stringByReplacingOccurrencesOfString:@"|" withString:@"/"]
        stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    desc = [desc stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    if (desc.length > 80) desc = [[desc substringToIndex:80] stringByAppendingString:@"…"];
    return [NSString stringWithFormat:@"%@|%ld|%@|%@",
        error.domain ?: @"?", (long)error.code, desc, CZFMTURLSummary(url)];
}
static NSString *CZFMTLastErrField(void) {
    return czfMTWebLastErr ?: @"-";
}

// 第一百四十九版 [MT] 探针（客内自读）：3.8.831 真机钉
// 死 guestWebFail kind=provisional、domain=
// NSCocoaErrorDomain、code=256（Cocoa 文件读取失败），
// 且 guestWebLoad via=request 确已发出——窗口/激活/出
// 场/容器/挂载各线全结案，病灶只剩「Capacitor 方案处
// 理器（或 WebKit 本体）读起始文件失败」一处，但读的是
// 哪个 URL、从客进程里看包内文件到底在不在/读不读得
// 出，旧探针都够不着。本版只加两组只读字段（零行为改
// 动），挂 guestWebDump 与 guestRecapWeb 本行：
// ①loadURL=：最近一次 guestWebLoad 的请求 URL 全串
// （五个加载入口在记 guestWebLoad 的同点顺手存，绝对
// 串消毒、超 120 字截断）——capacitor://localhost/…
// 是应用进程内方案处理器供载，file://… 是 WebKit 直
// 读，两条岔路由此分开；
// ②selfRead=：dump 时刻由客进程自身对 bundle 内候选
// 起始文件逐个 fileExistsAtPath＋dataWithContentsOf-
// File 自测（public/index.html、www/index.html、
// index.html 三个候选＋Info.plist 对照——包内必有文
// 件、验读通道本身），逐项记 exists/readOK/bytes/
// errDomain:code；另记 bundleTail=（bundlePath 最后
// 两段路径，判读包实际落点形态）。自测只读、不写、
// 不改任何返回值，每 dump 最多跑一轮。
static NSString *czfMTWebLastLoadURL = nil;
static NSString *CZFMTFullURLString(NSURL *url) {
    if (!url) return @"nil";
    NSString *s = url.absoluteString ?: @"?";
    s = [[s stringByReplacingOccurrencesOfString:@"|" withString:@"/"]
        stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    if (s.length > 120) s = [[s substringToIndex:120] stringByAppendingString:@"…"];
    return s;
}
static NSString *CZFMTLastLoadURLField(void) {
    return czfMTWebLastLoadURL ?: @"-";
}
static NSString *CZFMTBundleTail(void) {
    NSString *bp = NSBundle.mainBundle.bundlePath;
    if (bp.length == 0) return @"-";
    NSString *last = bp.lastPathComponent ?: @"";
    NSString *parent = bp.stringByDeletingLastPathComponent.lastPathComponent ?: @"";
    NSString *tail = parent.length ? [NSString stringWithFormat:@"%@/%@", parent, last] : last;
    return [tail stringByReplacingOccurrencesOfString:@"|" withString:@"/"];
}
static NSString *CZFMTSelfReadOne(NSString *path) {
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return @"exists=0";
    NSError *error = nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:&error];
    if (data) {
        return [NSString stringWithFormat:@"exists=1|readOK=1|bytes=%lu", (unsigned long)data.length];
    }
    return [NSString stringWithFormat:@"exists=1|readOK=0|err=%@:%ld", error.domain ?: @"?", (long)error.code];
}
static NSString *CZFMTSelfReadSummary(void) {
    NSString *bp = NSBundle.mainBundle.bundlePath ?: @"";
    NSArray<NSString *> *rels = @[@"public/index.html", @"www/index.html", @"index.html", @"Info.plist"];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *rel in rels) {
        [parts addObject:[NSString stringWithFormat:@"%@[%@]", rel, CZFMTSelfReadOne([bp stringByAppendingPathComponent:rel])]];
    }
    return [parts componentsJoinedByString:@";"];
}
static NSString *CZFMTLoadProbeSuffix(void) {
    return [NSString stringWithFormat:@"loadURL=%@|bundleTail=%@|selfRead=%@",
        CZFMTLastLoadURLField(), CZFMTBundleTail(), CZFMTSelfReadSummary()];
}

// 第一百五十版 [MT] 实验（客内一次性重载＋处理器注册
// 记录）：官方原包 v4.8.0 用户亲装实测仍白——包排除；
// 失败形态恒为 provisional 阶段 NSCocoaErrorDomain
// 256、客进程读自身包通道在对照 App 上正常、安装器/
// 文件钩子/包路径四轮审计与 3.8.214 全等。剩余两说：
// (甲) 首载过早竞态——客进程启动极快，首个 loadRequest
// 发出时 Capacitor 桥/方案处理器尚未就绪，读失败一次
// 即终局（失败后无人再发起第二次加载，loads 恒为 1）；
// (乙) 处理器读路本身在客环境里坏死，与时序无关。本版
// 用一次受控重载分岔两说：
// ①首载请求常驻——loadRequest: 钩子在记 guestWebLoad
// 的同点把首个 NSURLRequest 原样存进 czfMTWebFirst-
// Request（只存首个、其后不覆盖，本实验自己的重载再进
// 钩子也不会改写它）；
// ②一次性重载——provisional 失败钩子在记 fail 的同点给
// 该 webview 排一次 +1.5s 检查：届时它仍 url==nil 且不
// 在 loading，才用存下的原始请求重发一次 loadRequest
// （经本文件已装的钩子入口走，loads/fails/lastErr 照旧
// 入账）；每 webview 至多一次（指针集去重），触发前先
// 记 guestWebRetry。判读：重载成功（loads 增、did-
// Commit、页面出）→ 甲说成立，下版转正式修复（就绪等
// 待/延迟首载）；重载仍 256 → 乙说，转处理器读路深挖。
// 红线：只对已失败且空置的 webview 触发一次，不碰任何
// 成功加载的页面、不改客 App 本体。
// ③schemes= 只读字段——guestWebDump/guestRecapWeb 的
// 每 webview 状态段尾加 schemes=：KVC 读其 configu-
// ration 的 _urlSchemeHandlers 键名列表（@try 包裹、
// 读不到记 ?，绝不因探针崩溃），判读 capacitor 方案处
// 理器是否在该 webview 的配置里留名。
static NSURLRequest *czfMTWebFirstRequest = nil;
static NSMutableSet *czfMTWebRetriedPtrs = nil;
static void CZFMTScheduleWebRetry(id wv) {
    if (!wv || !czfMTWebFirstRequest) return;
    if (!czfMTWebRetriedPtrs) czfMTWebRetriedPtrs = [NSMutableSet set];
    NSValue *ptr = [NSValue valueWithPointer:(__bridge void *)wv];
    if ([czfMTWebRetriedPtrs containsObject:ptr]) return;
    __weak id weakWv = wv;
    NSURLRequest *request = czfMTWebFirstRequest;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        id strongWv = weakWv;
        if (!strongWv) return;
        if ([czfMTWebRetriedPtrs containsObject:ptr]) return;
        NSURL *url = nil;
        BOOL loading = NO;
        @try { url = [strongWv valueForKey:@"URL"]; } @catch (id e) {}
        @try { loading = [[strongWv valueForKey:@"loading"] boolValue]; } @catch (id e) {}
        if (url != nil || loading) return;
        [czfMTWebRetriedPtrs addObject:ptr];
        CZFMTGuestTrace(@"guestWebRetry", [NSString stringWithFormat:@"wv=%p|fired=1|prevFails=%lu",
            (void *)strongWv, (unsigned long)czfMTWebFailCount]);
        @try { [strongWv loadRequest:request]; } @catch (id e) {}
    });
}
static NSString *CZFMTWebViewSchemes(UIView *wv) {
    if (!wv) return @"?";
    id config = nil;
    @try { config = [wv valueForKey:@"configuration"]; } @catch (id e) {}
    if (!config) return @"?";
    id handlers = nil;
    @try { handlers = [config valueForKey:@"_urlSchemeHandlers"]; } @catch (id e) { handlers = nil; }
    if (![handlers isKindOfClass:NSDictionary.class]) return @"?";
    NSString *names = [[handlers allKeys] componentsJoinedByString:@","];
    return names.length ? names : @"(none)";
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
// 以改写后的请求调原实现，触发时记 guestWebShim
// （from=原 URL 全串|to=新 URL 全串）。理由：空路
// 径的自定义方案根请求本无可供载之物，补的正是
// Capacitor 的默认起始文件名；两种已知处理器形态
// 下都落到真实文件——守卫型（path 为 "/" 或空即回
// index.html）见 /index.html 直接命中，盲拼型以
// webDir 拼 /index.html 亦命中同一文件。红线：带
// 任何路径的请求一律原样返回同一对象；判定与改写
// 全程 @try 包裹、任何异常回原请求，绝不因垫片拦
// 下加载。v150 一次性重载保留：垫片生效后首载即
// 成、重载自然不触发；万一仍触发，它存的首载请求
// 已是补名后的版本（本钩子记账在垫片之后），重发
// 同效。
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
        CZFMTGuestTrace(@"guestWebShim", [NSString stringWithFormat:@"from=%@|to=%@",
            CZFMTFullURLString(url), CZFMTFullURLString(newURL)]);
        return rewritten;
    } @catch (id e) {
        return request;
    }
}

// 配置摘要：注册了哪些自定义 URL 方案（Capacitor 的界
// 面资源就靠它自带的方案处理器从 bundle 供文件）、有无
// 进程池、数据存储是否持久。取值全走 KVC＋@try，取不到
// 记 ?，不为探针引 WebKit 类型。
static NSString *CZFMTWebConfigSummary(id config) {
    if (!config) return @"cfg=nil";
    NSString *schemes = @"?";
    id handlers = nil;
    @try { handlers = [config valueForKey:@"URLSchemeHandlers"]; } @catch (id e) { handlers = nil; }
    if (![handlers isKindOfClass:NSDictionary.class]) {
        @try { handlers = [config valueForKey:@"urlSchemeHandlers"]; } @catch (id e) { handlers = nil; }
    }
    if (![handlers isKindOfClass:NSDictionary.class]) {
        @try { handlers = [config valueForKey:@"_urlSchemeHandlers"]; } @catch (id e) { handlers = nil; }
    }
    if ([handlers isKindOfClass:NSDictionary.class]) {
        schemes = [[handlers allKeys] componentsJoinedByString:@","];
        if (schemes.length == 0) schemes = @"(none)";
    }
    BOOL pool = NO;
    @try { pool = [config valueForKey:@"processPool"] != nil; } @catch (id e) {}
    BOOL persistent = YES;
    @try {
        id store = [config valueForKey:@"websiteDataStore"];
        if (store && [store respondsToSelector:@selector(isPersistent)]) {
            persistent = [[store valueForKey:@"isPersistent"] boolValue];
        }
    } @catch (id e) {}
    return [NSString stringWithFormat:@"schemes=%@|pool=%d|persist=%d", schemes, (int)pool, (int)persistent];
}

static NSString *CZFMTWebViewState(UIView *wv) {
    if (!wv) return @"wv=nil";
    NSURL *url = nil;
    BOOL loading = NO;
    double progress = -1;
    int wpid = -1;
    id navDel = nil;
    @try { url = [wv valueForKey:@"URL"]; } @catch (id e) {}
    @try { loading = [[wv valueForKey:@"loading"] boolValue]; } @catch (id e) {}
    @try { progress = [[wv valueForKey:@"estimatedProgress"] doubleValue]; } @catch (id e) {}
    @try { wpid = [[wv valueForKey:@"_webProcessIdentifier"] intValue]; } @catch (id e) {}
    @try { navDel = [wv valueForKey:@"navigationDelegate"]; } @catch (id e) {}
    return [NSString stringWithFormat:@"wv=%p|url=%@|loading=%d|prog=%.2f|wpid=%d|navDel=%@|f=%@|sup=%d|schemes=%@",
        (void *)wv, CZFMTURLSummary(url), (int)loading, progress, wpid,
        navDel ? NSStringFromClass([navDel class]) : @"nil",
        NSStringFromCGRect(wv.frame), wv.layer.superlayer != nil, CZFMTWebViewSchemes(wv)];
}

// 第一百四十二版 [MT] 探针（几何上下文）：guestWebCreate
// 与 guestWebDump 尾巴带上记录当刻的场景 bounds（scb）与
// 主窗 frame（mwf）——webview 出生/落定那一刻客侧几何是
// 真值还是 320×480 占位尺寸，不用再跨记录对时间轴。
static NSString *CZFMTGeometryContext(void) {
    NSString *scb = @"-";
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
            scb = NSStringFromCGRect(((UIWindowScene *)scene).coordinateSpace.bounds);
            break;
        }
    }
    UIWindow *mainWin = UIApplication.sharedApplication.keyWindow ?: UIApplication.sharedApplication.windows.firstObject;
    NSString *mwf = mainWin ? NSStringFromCGRect(mainWin.frame) : @"-";
    return [NSString stringWithFormat:@"scb=%@|mwf=%@", scb, mwf];
}

// 视图树 walk：限深 4、总量预算内逐节点记 类名{frame}，
// 顺路收集 WKWebView（判 (iv) 合成层要看它在不在树里、
// bounds 是否非零；判 (i) 要看整棵树里根本没有它）。
static void CZFMTTreeWalk(UIView *view, int depth, NSMutableArray<NSString *> *entries, int *budget, NSMutableArray *foundWebViews, Class wvClass) {
    if (!view || *budget <= 0) return;
    (*budget)--;
    NSMutableString *prefix = [NSMutableString string];
    for (int i = 0; i < depth; i++) [prefix appendString:@"."];
    [entries addObject:[NSString stringWithFormat:@"%@%@%@", prefix, NSStringFromClass(view.class), NSStringFromCGRect(view.frame)]];
    if (wvClass && [view isKindOfClass:wvClass]) {
        [foundWebViews addObject:view];
    }
    if (depth >= 4) return;
    for (UIView *sub in view.subviews) {
        CZFMTTreeWalk(sub, depth + 1, entries, budget, foundWebViews, wvClass);
    }
}

// 第一百四十七版 [MT] 探针前移：loads/fails 此前只挂在
// +8s 复述（guestRecapWeb）上，用户通常约 4 秒就关 App、
// 从未采到——本版起 guestWebDump 本行（+1s/+3.5s 两拍都
// 经此函数）也带 loads=/fails=（计数本体与五入口/失败钩
// 子不动，+8s 复述保留原样）；guestWebDump 另增 title=
//（webview 当前标题，竖线/换行已消毒、超 40 字截断）：
// url=nil 且 title 空＝从未发起加载，title 有值＝页面已
// 载入过、问题在别处——「空页」与「未载」由此分开。
static NSString *CZFMTWebViewTitle(UIView *wv) {
    NSString *title = nil;
    @try { title = [wv valueForKey:@"title"]; } @catch (id e) {}
    if (!title) return @"nil";
    if (![title isKindOfClass:NSString.class]) return @"?";
    if (title.length == 0) return @"(empty)";
    NSString *t = [[title stringByReplacingOccurrencesOfString:@"|" withString:@"/"]
        stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (t.length > 40) t = [[t substringToIndex:40] stringByAppendingString:@"…"];
    return t;
}

static void CZFMTDumpWebViews(NSString *tag) {
    Class wvClass = NSClassFromString(@"WKWebView");
    if (!wvClass) {
        CZFMTGuestTrace(@"guestWebDump", [NSString stringWithFormat:@"tag=%@|appState=%ld|loads=%lu|fails=%lu|lastErr=%@|wvClass=nil|%@", tag, CZFMTApplicationState(), (unsigned long)czfMTWebLoadCount, (unsigned long)czfMTWebFailCount, CZFMTLastErrField(), CZFMTLoadProbeSuffix()]);
        return;
    }
    NSMutableArray *found = [NSMutableArray array];
    NSMutableSet *seenRoots = [NSMutableSet set];
    NSMutableArray<NSString *> *treeEntries = [NSMutableArray array];
    int budget = 60;
    NSMutableArray *roots = [NSMutableArray array];
    [roots addObjectsFromArray:UIApplication.sharedApplication.windows];
    if (czfMTWindowRegistry) {
        for (id w in czfMTWindowRegistry.allObjects) {
            if (w) [roots addObject:w];
        }
    }
    for (UIWindow *window in roots) {
        if (![window isKindOfClass:UIWindow.class]) continue;
        if ([seenRoots containsObject:[NSValue valueWithPointer:(__bridge void *)window]]) continue;
        [seenRoots addObject:[NSValue valueWithPointer:(__bridge void *)window]];
        UIView *rootView = window.rootViewController ? window.rootViewController.view : (UIView *)window;
        CZFMTTreeWalk(rootView, 0, treeEntries, &budget, found, wvClass);
    }
    CZFMTGuestTrace(@"guestWebTree", [NSString stringWithFormat:@"tag=%@|roots=%lu|%@", tag,
        (unsigned long)seenRoots.count, [treeEntries componentsJoinedByString:@"|"]]);
    // 登记簿里有、树里没找到的 webview 单独带 orphan=1：
    // 建出来了却没进任何窗口的视图树，本身就是判读点。
    NSMutableArray<NSString *> *states = [NSMutableArray array];
    NSMutableSet *foundPtrs = [NSMutableSet set];
    for (UIView *wv in found) {
        [foundPtrs addObject:[NSValue valueWithPointer:(__bridge void *)wv]];
    }
    NSUInteger shown = 0;
    for (UIView *wv in found) {
        if (shown++ >= 4) break;
        [states addObject:[NSString stringWithFormat:@"%@|inTree=1|title=%@", CZFMTWebViewState(wv), CZFMTWebViewTitle(wv)]];
    }
    if (czfMTWebViewRegistry) {
        for (id obj in czfMTWebViewRegistry.allObjects) {
            if (!obj || shown >= 4) continue;
            if ([foundPtrs containsObject:[NSValue valueWithPointer:(__bridge void *)obj]]) continue;
            shown++;
            [states addObject:[NSString stringWithFormat:@"%@|inTree=0|title=%@", CZFMTWebViewState((UIView *)obj), CZFMTWebViewTitle((UIView *)obj)]];
        }
    }
    CZFMTGuestTrace(@"guestWebDump", [NSString stringWithFormat:@"tag=%@|appState=%ld|loads=%lu|fails=%lu|n=%lu|%@|geo[%@]|lastErr=%@|%@",
        tag, CZFMTApplicationState(), (unsigned long)czfMTWebLoadCount, (unsigned long)czfMTWebFailCount, (unsigned long)found.count, [states componentsJoinedByString:@";"], CZFMTGeometryContext(), CZFMTLastErrField(), CZFMTLoadProbeSuffix()]);
}

// 第一百四十二版 [MT] 探针（收尾复述）：真机判读的实际瓶
// 颈不在探针缺项、在弹窗只显示最后 80 步——guestWeb* 判
// 读行落在记录中段，用户翻页两次都只拿到头尾。本版在连
// 接落地 +8s（+3.5s dump 之后的迟到时点，落点在
// hook__connectUISceneFromFBSScene 的 dump 调度里）把判
// 读所需的落定态压缩成两行复述到记录尾部：guestRecapWin
// （场景最终 bounds＋每窗 cls/frame/scene/key/root）与
// guestRecapWeb（每 webview 的 url/loading/prog/wpid/
// frame），用户只截弹窗尾巴即可判读四岔与几何一问。客
// 侧没有 hostCleanup 对应的收尾锚点可用——hostCleanup
// 是宿主进程在客退出后写的，那一刻客进程通常已被杀、写
// 不了日志——故以 +8s 迟到复述顶替该时点。
static NSString *CZFMTCompactWindowState(UIWindow *w) {
    if (!w) return @"win=nil";
    // 第一百四十三版：同 CZFMTWindowState，补 act（客侧
    // UIScene.activationState；无 scene 记 -1）——+8s 复述
    // 是用户实际能截到的判读行，名次 1 的生死看它。
    long act = w.windowScene ? (long)w.windowScene.activationState : -1;
    return [NSString stringWithFormat:@"%@|f=%@|scene=%d|act=%ld|key=%d|root=%@",
        NSStringFromClass(w.class), NSStringFromCGRect(w.frame), w.windowScene != nil, act, (int)w.isKeyWindow,
        w.rootViewController ? NSStringFromClass(w.rootViewController.class) : @"nil"];
}
static NSString *CZFMTCompactWebViewState(UIView *wv) {
    if (!wv) return @"wv=nil";
    NSURL *url = nil;
    BOOL loading = NO;
    double progress = -1;
    int wpid = -1;
    @try { url = [wv valueForKey:@"URL"]; } @catch (id e) {}
    @try { loading = [[wv valueForKey:@"loading"] boolValue]; } @catch (id e) {}
    @try { progress = [[wv valueForKey:@"estimatedProgress"] doubleValue]; } @catch (id e) {}
    @try { wpid = [[wv valueForKey:@"_webProcessIdentifier"] intValue]; } @catch (id e) {}
    return [NSString stringWithFormat:@"url=%@|loading=%d|prog=%.2f|wpid=%d|f=%@|schemes=%@",
        CZFMTURLSummary(url), (int)loading, progress, wpid, NSStringFromCGRect(wv.frame), CZFMTWebViewSchemes(wv)];
}
static void CZFMTDumpRecap(void) {
    // 第一百四十五版：复述时点同样重试根 VC 出场探针安装
    //（理由同 CZFMTDumpWindows 处注释）。
    CZFMTInstallRootAppearProbe();
    UIWindowScene *firstScene = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
            firstScene = (UIWindowScene *)scene;
            break;
        }
    }
    NSString *scb = firstScene ? NSStringFromCGRect(firstScene.coordinateSpace.bounds) : @"-";
    // 窗口摘要：登记簿∪系统枚举∪场景自有 windows 三路去重
    //（与 CZFMTDumpWindows 同口径，防单一枚举盲区）。
    NSMutableArray<UIWindow *> *wins = [NSMutableArray array];
    NSMutableSet *seenWins = [NSMutableSet set];
    NSMutableArray *winSources = [NSMutableArray array];
    if (czfMTWindowRegistry) [winSources addObjectsFromArray:czfMTWindowRegistry.allObjects];
    [winSources addObjectsFromArray:UIApplication.sharedApplication.windows];
    if (firstScene) [winSources addObjectsFromArray:firstScene.windows];
    for (id w in winSources) {
        if (![w isKindOfClass:UIWindow.class]) continue;
        NSValue *ptr = [NSValue valueWithPointer:(__bridge void *)w];
        if ([seenWins containsObject:ptr]) continue;
        [seenWins addObject:ptr];
        [wins addObject:w];
    }
    NSMutableArray<NSString *> *winStates = [NSMutableArray array];
    NSUInteger winShown = 0;
    for (UIWindow *w in wins) {
        if (winShown++ >= 6) break;
        [winStates addObject:CZFMTCompactWindowState(w)];
    }
    CZFMTGuestTrace(@"guestRecapWin", [NSString stringWithFormat:@"scb=%@|appState=%ld|screen=%@|n=%lu|%@",
        scb, CZFMTApplicationState(), NSStringFromCGRect(UIScreen.mainScreen.bounds), (unsigned long)wins.count,
        [winStates componentsJoinedByString:@";"]]);
    // 网页摘要：视图树实找∪登记簿（与 CZFMTDumpWebViews
    // 同口径）——树里找是为了兜住探针装上之前出生、没进
    // 登记簿的 webview，那正是四岔 (i) 的判读对象。
    Class wvClass = NSClassFromString(@"WKWebView");
    if (!wvClass) {
        CZFMTGuestTrace(@"guestRecapWeb", [NSString stringWithFormat:@"scb=%@|appState=%ld|loads=%lu|fails=%lu|lastErr=%@|wvClass=nil|%@",
            scb, CZFMTApplicationState(), (unsigned long)czfMTWebLoadCount, (unsigned long)czfMTWebFailCount, CZFMTLastErrField(), CZFMTLoadProbeSuffix()]);
        return;
    }
    NSMutableArray *found = [NSMutableArray array];
    NSMutableArray<NSString *> *treeEntries = [NSMutableArray array];
    int budget = 60;
    for (UIWindow *window in wins) {
        UIView *rootView = window.rootViewController ? window.rootViewController.view : (UIView *)window;
        CZFMTTreeWalk(rootView, 0, treeEntries, &budget, found, wvClass);
    }
    NSMutableSet *foundPtrs = [NSMutableSet set];
    for (UIView *wv in found) {
        [foundPtrs addObject:[NSValue valueWithPointer:(__bridge void *)wv]];
    }
    NSMutableArray<NSString *> *webStates = [NSMutableArray array];
    NSUInteger webShown = 0;
    for (UIView *wv in found) {
        if (webShown++ >= 4) break;
        [webStates addObject:CZFMTCompactWebViewState(wv)];
    }
    if (czfMTWebViewRegistry) {
        for (id obj in czfMTWebViewRegistry.allObjects) {
            if (!obj || webShown >= 4) continue;
            if ([foundPtrs containsObject:[NSValue valueWithPointer:(__bridge void *)obj]]) continue;
            webShown++;
            [webStates addObject:CZFMTCompactWebViewState((UIView *)obj)];
        }
    }
    CZFMTGuestTrace(@"guestRecapWeb", [NSString stringWithFormat:@"scb=%@|appState=%ld|loads=%lu|fails=%lu|n=%lu|%@|lastErr=%@|%@",
        scb, CZFMTApplicationState(), (unsigned long)czfMTWebLoadCount, (unsigned long)czfMTWebFailCount,
        (unsigned long)found.count, [webStates componentsJoinedByString:@";"], CZFMTLastErrField(), CZFMTLoadProbeSuffix()]);
}

// 导航失败留痕：只对真实现了失败回调的 delegate 类装，
// 且先把方法本地化到该类自身（继承来的先 addMethod 落
// 地）再 setImplementation 换成「记一行→调原 IMP」的块
// IMP——不动方法表结构、不裸 exchange，装不上就跳过。
// 全程 @try，失败不影响应用本身的回调。第一百四十八版
// 追加：同函数顺带装 didCommit 钩（仅清 lastErr），与失
// 败钩同批类、同装法。
static NSMutableSet *czfMTNavHookedClasses = nil;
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
static void CZFMTHookNavDelegateClass(Class cls) {
    if (!cls) return;
    if (!czfMTNavHookedClasses) czfMTNavHookedClasses = [NSMutableSet set];
    NSString *name = NSStringFromClass(cls);
    if ([czfMTNavHookedClasses containsObject:name]) return;
    [czfMTNavHookedClasses addObject:name];
    @try {
        SEL provSel = @selector(webView:didFailProvisionalNavigation:withError:);
        SEL failSel = @selector(webView:didFailNavigation:withError:);
        SEL termSel = @selector(webViewWebContentProcessDidTerminate:);
        SEL commitSel = @selector(webView:didCommitNavigation:);
        SEL sels[4] = {provSel, failSel, termSel, commitSel};
        NSString *kinds[4] = {@"provisional", @"navigation", @"terminate", @"commit"};
        for (int i = 0; i < 4; i++) {
            SEL sel = sels[i];
            if (![cls instancesRespondToSelector:sel]) continue;
            if (!CZFMTMethodIsDirect(cls, sel)) {
                Method inherited = class_getInstanceMethod(cls, sel);
                if (!inherited) continue;
                if (!class_addMethod(cls, sel, method_getImplementation(inherited), method_getTypeEncoding(inherited))) continue;
            }
            Method m = class_getInstanceMethod(cls, sel);
            if (!m) continue;
            IMP orig = method_getImplementation(m);
            if (!orig) continue;
            NSString *kind = kinds[i];
            IMP newIMP = NULL;
            if (sel == termSel) {
                newIMP = imp_implementationWithBlock(^(id _self, id wv) {
                    czfMTWebFailCount++;
                    NSURL *wvURL = nil;
                    @try { wvURL = [wv valueForKey:@"URL"]; } @catch (id e) {}
                    czfMTWebLastErr = [NSString stringWithFormat:@"terminate|0|webContentProcessDidTerminate|%@", CZFMTURLSummary(wvURL)];
                    CZFMTGuestTrace(@"guestWebFail", [NSString stringWithFormat:@"kind=terminate|wv=%p", (void *)wv]);
                    ((void (*)(id, SEL, id))orig)(_self, sel, wv);
                });
            } else if (sel == commitSel) {
                // 第一百四十八版追加：导航成功提交——清
                // lastErr（失败已被后续成功覆盖），不记行、
                // 不计数，原回调原样透传。
                newIMP = imp_implementationWithBlock(^(id _self, id wv, id nav) {
                    czfMTWebLastErr = nil;
                    ((void (*)(id, SEL, id, id))orig)(_self, sel, wv, nav);
                });
            } else {
                newIMP = imp_implementationWithBlock(^(id _self, id wv, id nav, NSError *error) {
                    czfMTWebFailCount++;
                    NSURL *wvURL = nil;
                    @try { wvURL = [wv valueForKey:@"URL"]; } @catch (id e) {}
                    NSURL *failURL = wvURL;
                    NSString *failStr = error.userInfo[NSURLErrorFailingURLStringErrorKey];
                    if ([failStr isKindOfClass:NSString.class] && failStr.length) {
                        NSURL *u = [NSURL URLWithString:failStr];
                        if (u) failURL = u;
                    }
                    czfMTWebLastErr = CZFMTLastErrSummary(error, failURL);
                    CZFMTGuestTrace(@"guestWebFail", [NSString stringWithFormat:@"kind=%@|domain=%@|code=%ld|url=%@",
                        kind, error.domain ?: @"?", (long)error.code, CZFMTURLSummary(wvURL)]);
                    // 第一百五十版：仅 provisional 失败给该
                    // webview 排一次 +1.5s 重载实验（每
                    // webview 至多一次、空置才真发，判读见
                    // CZFMTScheduleWebRetry 处注释）。
                    if ([kind isEqualToString:@"provisional"]) {
                        CZFMTScheduleWebRetry(wv);
                    }
                    ((void (*)(id, SEL, id, id, id))orig)(_self, sel, wv, nav, error);
                });
            }
            if (newIMP) {
                method_setImplementation(m, newIMP);
            }
        }
    } @catch (id e) {}
}

// 网页探针安装：WKWebView 创建＋六个加载入口＋导航
// delegate 设置口。装法与导航失败钩同款（方法先本地化、
// 再 setImplementation 换块 IMP），不用类别——类别实现
// 会引 _OBJC_CLASS_$_WKWebView 符号，而 TweakLoader 不
// 链 WebKit（首轮构建实测链接期 undefined symbol），块
// IMP 全程运行时取类、零链接期引用。类不存在（WebKit
// 还没加载进客进程）就这次跳过、不置标志，等下个时点再
// 试。试装时点：v141 的 setDelegate＋场景连接落地；第一
// 百四十二版再提前两处——TweakLoader 构造器（注入当刻）
// 与客入口早期（LiveProcess/main.m 的 guestEntry 点、
// LCBootstrap 的 guestBeforeJump 点经 dlsym 回调本函
// 数，故本函数去 static 导出符号；那两处在 TweakLoader
// 注入前/客 bundle 加载前调到也只是取不到类、空转而
// 过），堵「装晚了错过 webview 出生」。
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
    Method m = nil;
    IMP orig = NULL;
    SEL sel = NULL;
    // 创建：出生登记＋配置摘要（方案清单/进程池/持久），
    // 是判 (i) 的正面证据——webview 真建出来了。
    m = CZFMTLocalizedMethod(wvClass, @selector(initWithFrame:configuration:));
    if (m) {
        orig = method_getImplementation(m);
        sel = @selector(initWithFrame:configuration:);
        method_setImplementation(m, imp_implementationWithBlock(^(id _self, CGRect frame, id configuration) {
            id wv = ((id (*)(id, SEL, CGRect, id))orig)(_self, sel, frame, configuration);
            CZFMTRegisterWebView((UIView *)wv);
            CZFMTGuestTrace(@"guestWebCreate", [NSString stringWithFormat:@"cfg[%@]|%@|geo[%@]", CZFMTWebConfigSummary(configuration), CZFMTWebViewState((UIView *)wv), CZFMTGeometryContext()]);
            return wv;
        }));
    }
    // 第一百四十二版补盲：故事板出生的 webview 走
    // initWithCoder: 解档、不经上面的 initWithFrame 入口。
    // 只对 WKWebView 类定向装（CZFMTLocalizedMethod 先把
    // 方法本地化到 WKWebView 自身再换块 IMP），不碰
    // UIView 的通用实现——v139 已论证裸 exchange 装父类
    // 继承实现会误伤 UIView，这里同理避开。记录口径与
    // initWithFrame:configuration: 一致（登记＋全状态＋
    // 几何上下文）。
    m = CZFMTLocalizedMethod(wvClass, @selector(initWithCoder:));
    if (m) {
        orig = method_getImplementation(m);
        sel = @selector(initWithCoder:);
        method_setImplementation(m, imp_implementationWithBlock(^(id _self, id coder) {
            id wv = ((id (*)(id, SEL, id))orig)(_self, sel, coder);
            if (wv) {
                CZFMTRegisterWebView((UIView *)wv);
                CZFMTGuestTrace(@"guestWebCreate", [NSString stringWithFormat:@"via=coder|%@|geo[%@]", CZFMTWebViewState((UIView *)wv), CZFMTGeometryContext()]);
            }
            return wv;
        }));
    }
    // 加载发起一律在原实现之前记：原实现里卡住/抛错，这
    // 行也已落盘（判 (ii) 的反面证据）。
    m = CZFMTLocalizedMethod(wvClass, @selector(loadRequest:));
    if (m) {
        orig = method_getImplementation(m);
        sel = @selector(loadRequest:);
        method_setImplementation(m, imp_implementationWithBlock(^(id _self, id request) {
            // 第一百五十一版：空路径方案请求补名垫片——
            // 转发与一切记账之前先过 CZFMTShimmedRequest：
            // 命中（自定义方案＋空路径）才换成补名后的请
            // 求，其余原样返回同一对象（详见该函数处注
            // 释）。其后的首载常驻/loadURL/逐条记录记的
            // 都是实际发出的有效请求。
            if ([request isKindOfClass:NSURLRequest.class]) {
                request = CZFMTShimmedRequest((NSURLRequest *)request);
            }
            czfMTWebLoadCount++;
            // 第一百五十版：首载请求常驻（只存首个）——
            // provisional 失败后的 +1.5s 一次性重载实验
            // （CZFMTScheduleWebRetry）拿它原样重发。
            if (!czfMTWebFirstRequest && [request isKindOfClass:NSURLRequest.class]) {
                czfMTWebFirstRequest = (NSURLRequest *)request;
            }
            NSURL *url = nil;
            @try { url = [request valueForKey:@"URL"]; } @catch (id e) {}
            czfMTWebLastLoadURL = CZFMTFullURLString(url);
            CZFMTGuestTrace(@"guestWebLoad", [NSString stringWithFormat:@"via=request|wv=%p|url=%@", (void *)_self, CZFMTURLSummary(url)]);
            return ((id (*)(id, SEL, id))orig)(_self, sel, request);
        }));
    }
    m = CZFMTLocalizedMethod(wvClass, @selector(loadFileURL:allowingReadAccessToURL:));
    if (m) {
        orig = method_getImplementation(m);
        sel = @selector(loadFileURL:allowingReadAccessToURL:);
        method_setImplementation(m, imp_implementationWithBlock(^(id _self, id fileURL, id readAccessURL) {
            czfMTWebLoadCount++;
            czfMTWebLastLoadURL = CZFMTFullURLString((NSURL *)fileURL);
            CZFMTGuestTrace(@"guestWebLoad", [NSString stringWithFormat:@"via=file|wv=%p|url=%@", (void *)_self, CZFMTURLSummary((NSURL *)fileURL)]);
            return ((id (*)(id, SEL, id, id))orig)(_self, sel, fileURL, readAccessURL);
        }));
    }
    m = CZFMTLocalizedMethod(wvClass, @selector(loadFileRequest:allowingReadAccessToURL:));
    if (m) {
        orig = method_getImplementation(m);
        sel = @selector(loadFileRequest:allowingReadAccessToURL:);
        method_setImplementation(m, imp_implementationWithBlock(^(id _self, id request, id readAccessURL) {
            czfMTWebLoadCount++;
            NSURL *url = nil;
            @try { url = [request valueForKey:@"URL"]; } @catch (id e) {}
            czfMTWebLastLoadURL = CZFMTFullURLString(url);
            CZFMTGuestTrace(@"guestWebLoad", [NSString stringWithFormat:@"via=fileRequest|wv=%p|url=%@", (void *)_self, CZFMTURLSummary(url)]);
            return ((id (*)(id, SEL, id, id))orig)(_self, sel, request, readAccessURL);
        }));
    }
    m = CZFMTLocalizedMethod(wvClass, @selector(loadHTMLString:baseURL:));
    if (m) {
        orig = method_getImplementation(m);
        sel = @selector(loadHTMLString:baseURL:);
        method_setImplementation(m, imp_implementationWithBlock(^(id _self, id string, id baseURL) {
            czfMTWebLoadCount++;
            czfMTWebLastLoadURL = CZFMTFullURLString((NSURL *)baseURL);
            NSUInteger len = [string isKindOfClass:NSString.class] ? [(NSString *)string length] : 0;
            CZFMTGuestTrace(@"guestWebLoad", [NSString stringWithFormat:@"via=html|wv=%p|base=%@|htmlLen=%lu", (void *)_self, CZFMTURLSummary((NSURL *)baseURL), (unsigned long)len]);
            return ((id (*)(id, SEL, id, id))orig)(_self, sel, string, baseURL);
        }));
    }
    m = CZFMTLocalizedMethod(wvClass, @selector(loadData:MIMEType:characterEncodingName:baseURL:));
    if (m) {
        orig = method_getImplementation(m);
        sel = @selector(loadData:MIMEType:characterEncodingName:baseURL:);
        method_setImplementation(m, imp_implementationWithBlock(^(id _self, id data, id MIMEType, id characterEncodingName, id baseURL) {
            czfMTWebLoadCount++;
            czfMTWebLastLoadURL = CZFMTFullURLString((NSURL *)baseURL);
            CZFMTGuestTrace(@"guestWebLoad", [NSString stringWithFormat:@"via=data|wv=%p|mime=%@|base=%@", (void *)_self, MIMEType ?: @"?", CZFMTURLSummary((NSURL *)baseURL)]);
            return ((id (*)(id, SEL, id, id, id, id))orig)(_self, sel, data, MIMEType, characterEncodingName, baseURL);
        }));
    }
    // 导航 delegate 设置口：原实现后给 delegate 类装失败
    // 回调留痕（没实现失败回调的类自动跳过，判 (iii) 就
    // 靠 dump 的 url/prog/wpid）。
    m = CZFMTLocalizedMethod(wvClass, @selector(setNavigationDelegate:));
    if (m) {
        orig = method_getImplementation(m);
        sel = @selector(setNavigationDelegate:);
        method_setImplementation(m, imp_implementationWithBlock(^(id _self, id delegate) {
            ((void (*)(id, SEL, id))orig)(_self, sel, delegate);
            if (delegate) {
                CZFMTHookNavDelegateClass([delegate class]);
            }
        }));
    }
    czfMTWebProbesInstalled = YES;
}

// 第一百四十五版 [MT] 探针（客侧生命周期，安装实现）：判
// 分支 B 的两个关键观测——App 级激活（UIApplicationDid-
// BecomeActiveNotification）与根 VC 出场（viewDidAppear）
// 到底有没有送进客进程。老式 App（Mori，cfg=0）的激活在
// 系统侧本应由 UIApplication 在场景激活后派发；托管场景
// 的 activationState 若没真走到前台（分支 A），这两个观
// 测都不会响；若 act 已 1 而这两条仍哑（分支 B），缺的就
// 是 App 级生命周期递送本身、与场景无关。只写日志、零行
// 为改动：观察者只记首次到达即自拆；出场钩与导航失败钩
// 同款（方法先本地化到目标类自身、再 setImplementation
// 换块 IMP，只记首次、记完照调原 IMP），且只对主窗根 VC
// 的类定向装——不装 UIViewController 全局钩、不碰别家类
// 的方法表。相对毫秒以生命周期探针首次安装（客入口构造
// 器）为零点，与记录行自带的绝对毫秒并存（收集端按首行
// 换算相对值，relMs 是同口径的进程内直读、便于对表）。
static BOOL czfMTLifecycleProbesInstalled = NO;
static BOOL czfMTDidActiveLogged = NO;
static id czfMTDidActiveObserver = nil;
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
            CZFMTGuestTrace(@"guestRootAppear", [NSString stringWithFormat:@"cls=%@|relMs=%ld|appState=%ld",
                NSStringFromClass([_self class]), CZFMTRelativeMs(), CZFMTApplicationState()]);
        }
        ((void (*)(id, SEL, BOOL))orig)(_self, sel, animated);
    }));
}

static void CZFMTInstallLifecycleProbes(void) {
    if (czfMTLifecycleProbesInstalled) return;
    czfMTLifecycleProbesInstalled = YES;
    if (czfMTGuestStartTime == 0) {
        czfMTGuestStartTime = CFAbsoluteTimeGetCurrent();
    }
    czfMTDidActiveObserver = [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification * _Nonnull note) {
        if (czfMTDidActiveLogged) return;
        czfMTDidActiveLogged = YES;
        CZFMTGuestTrace(@"guestDidActive", [NSString stringWithFormat:@"relMs=%ld|appState=%ld",
            CZFMTRelativeMs(), CZFMTApplicationState()]);
        if (czfMTDidActiveObserver) {
            [NSNotificationCenter.defaultCenter removeObserver:czfMTDidActiveObserver];
            czfMTDidActiveObserver = nil;
        }
    }];
    CZFMTInstallRootAppearProbe();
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
        CZFMTGuestTrace(@"guestActDeliver", @"skip=notLegacy");
        return;
    }
    UIApplication *app = UIApplication.sharedApplication;
    long stateBefore = (long)app.applicationState;
    if (app.applicationState == UIApplicationStateActive) {
        CZFMTGuestTrace(@"guestActDeliver", [NSString stringWithFormat:@"skip=alreadyActive|appState=%ld", stateBefore]);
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
    CZFMTGuestTrace(@"guestActDeliver", [NSString stringWithFormat:@"appStateBefore=%ld|key=%d|del=%d|note=1|rootAppeared=%d",
        stateBefore, madeKey, calledDelegate, czfMTRootAppearLogged]);
}

__attribute__((constructor))
static void UIKitGuestHooksInit() {
    if(!NSUserDefaults.lcGuestAppId) return;
    // 第一百四十二版 [MT] 探针：注入当刻先试装一次网页探
    // 针（试装时点清单见 CZFMTInstallWebProbes 处注释）；
    // 此刻客 bundle 通常还没加载、WKWebView 类多半不在，
    // 取不到类即空转，等 guestBeforeJump/setDelegate/连
    // 接落地再试。
    CZFMTInstallWebProbes();
    // 第一百四十五版 [MT] 探针：客入口（注入当刻）注册生
    // 命周期观察——DidBecomeActive 一次性观察者在这里挂
    // 上，相对毫秒的零点也在这里落（见 CZFMTInstall-
    // LifecycleProbes 处注释）；根 VC 出场钩此刻多半没窗
    // 可挂，靠 setDelegate/连接落地/dump 时点逐级补装。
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
    // 第一百四十一版 [MT] 探针：连接落地时再试装一次网
    // 页探针（WebKit 若在 setDelegate 时还没加载，这里补
    // 上；装过即空转，见 CZFMTInstallWebProbes）。
    CZFMTInstallWebProbes();
    // 第一百四十五版 [MT] 探针：连接落地时补装生命周期探
    // 针——主要是根 VC 出场钩（此刻主窗与根 VC 已在，
    // CAPBridgeViewController 的 viewDidAppear 若随后送
    // 达会被记下；装过即空转）。
    CZFMTInstallLifecycleProbes();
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
            // 第一百四十一版 [MT] 探针：同点补网页层 dump
            // （根 VC 视图树＋WKWebView 加载态），与窗口
            // dump 对照判四岔。
            CZFMTDumpWebViews(@"+1s");
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CZFMTDumpWindows(@"+3.5s");
            CZFMTDumpWebViews(@"+3.5s");
        });
        // 第一百四十二版 [MT] 探针：+8s 收尾复述（机制与
        // 选点理由见 CZFMTDumpRecap 处注释）——把判读结
        // 论压到记录尾部，只截弹窗尾巴即可读。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CZFMTDumpRecap();
        });
    }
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
    // 第一百四十一版 [MT] 探针：delegate 定下时装网页探
    // 针——此刻应用自有框架（含 WebKit）已随主二进制加载
    // 完毕，Capacitor 建 webview 在这之后，赶得上。
    CZFMTInstallWebProbes();
    // 第一百四十五版 [MT] 探针：delegate 定下时补装生命
    // 周期探针（构造器若早于 UIApplication 就绪，这里再
    // 试一次；装过即空转）。
    CZFMTInstallLifecycleProbes();
    // 第一百三十七版 [MT] 探针：分流判定留痕——delegate 实
    // 现场景配置方法没（cfg=1 走场景路、cfg=0 走老 App 窗口
    // 补丁路；Mori 属哪路、考古名次 4 的先决确认就看这一条）。
    CZFMTGuestTrace(@"guestSetDelegate", [delegate respondsToSelector:@selector(application:configurationForConnectingSceneSession:options:)] ? @"cfg=1" : @"cfg=0");
    // 第一百四十六版 Mori 修复：legacy 客（cfg=0）标记落
    // 位——连接落地后的 UIApplication 激活补递只对这类客
    // 开（见 CZFMTDeliverLegacyActivationIfNeeded）。
    if (![delegate respondsToSelector:@selector(application:configurationForConnectingSceneSession:options:)]) {
        czfMTLegacyGuestSeen = YES;
    }
    // 第一百四十七版 [MT] 探针覆盖经典路：+1s/+3.5s 的窗
    // 口/网页 dump 与 +8s 复述此前只在场景连接落地
    //（hook__connectUISceneFromFBSScene）调度——经典模式
    // 没有场景连接，这套时点永不触发，经典下只剩事件级
    // 记录（create/load/fail/DidActive，构造器与本钩子已
    // 两路通装）、没有带 loads/url 的落定态 dump。用户
    // 2026-12-05 确认经典开 Mori 同样全白——故障在经典/
    // 多任务共用的客运行时路径，经典侧必须有同口径数
    // 据。delegate 定下就是经典路的启动锚点，在此按同节
    // 拍补调：仅经典路（!isLiveProcess），多任务仍走连接
    // 钩子原调度、一行不变；每进程最多两轮，与连接钩子
    // 同口径防重设 delegate 刷屏。记录仍写同一 CZFMT-
    // Trace.log，下次冷启由 LCTabView.checkMTTrace 同一
    // 弹窗回收（经典失败弹窗占位时留待再下次冷启）。
    if (!NSUserDefaults.isLiveProcess) {
        static int czfMTClassicDumpRounds = 0;
        if (czfMTClassicDumpRounds < 2) {
            czfMTClassicDumpRounds++;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                CZFMTDumpWindows(@"+1s");
                CZFMTDumpWebViews(@"+1s");
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                CZFMTDumpWindows(@"+3.5s");
                CZFMTDumpWebViews(@"+3.5s");
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                CZFMTDumpRecap();
            });
        }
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
    // 第一百四十二版续：状态签名去重——六项签名全同不记
    //（见 CZFMTUpdateSceneSigChanged 处注释），防同窗同
    // 状态连发把判读行挤出弹窗尾 80 步。
    if (CZFMTUpdateSceneSigChanged(self)) {
        CZFMTGuestTrace(@"guestUpdateWindowScene", [NSString stringWithFormat:@"scenes=%lu|attached=%d|%@", (unsigned long)UIApplication.sharedApplication.connectedScenes.count, self.windowScene != nil, CZFMTWindowState(self)]);
    }
}
@end

// 第一百四十一版 [MT] 探针（网页层）钩子不在本文件尾
// 部：WKWebView 的创建/加载/导航 delegate 钩子全部装在
// CZFMTInstallWebProbes（文件前部）里，用「本地化＋块
// IMP」运行时安装——类别实现会引 _OBJC_CLASS_$_WKWeb-
// View 符号、TweakLoader 又不链 WebKit，链接期过不去
// （首轮构建实测）。判读与落点清单见 CZFMTInstallWeb-
// Probes 与 CZFMTDumpWebViews 处注释。
