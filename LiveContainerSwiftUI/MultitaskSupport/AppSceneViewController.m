//
//  AppSceneView.m
//  LiveContainer
//
//  Created by s s on 2025/5/17.
//
#import "AppSceneViewController.h"
#import "DecoratedAppSceneViewController.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "../../LiveContainerSwiftUI/Utilities/LCUtils.h"
#import "PiPManager.h"
#import "Localization.h"
#import "LCSharedUtils.h"
#import "utils.h"
#import "UIKitPrivate+MultitaskSupport.h"

@interface AppSceneViewController()
@property int resizeDebounceToken;
@property CFTimeInterval lastResizeRequestTime;
@property CGPoint normalizedOrigin;
@property bool isNativeWindow;
@property NSUUID* identifier;
@end

@interface AppSceneViewController()
@property(nonatomic) UIWindowScene *hostScene;
@property(nonatomic) NSString *sceneID;
@property(nonatomic) NSExtension* extension;
@property(nonatomic) bool isAppTerminationCleanUpCalled;
// 3.8.571（L334-1）：注册 settings diff 动作时的宿主 windowScene——
// viewDidMoveToWindow:nil 里 self.view.window 已是 nil，拿它取
// scene 再注销永远是空操作；记下注册时的 scene，关窗时真注销。
@property(nonatomic, weak) UIWindowScene *czfRegisteredWindowScene;
@end

@implementation AppSceneViewController
// czf879StatusBarNative: 877 只给虚拟窗 Decorated（子 VC，系统
// 不问它）；原生窗根链是本 VC，状态栏字色随深浅外观在此生效。
- (UIStatusBarStyle)preferredStatusBarStyle {
    // czf890BarUnify: 状态条已与客顶同色，字色按统一色明暗
    // （浅底黑字/深底白字）；未落定维持 881 白字。
    if (self.czfBarUnifiedColor) {
        CGFloat r=0,g=0,b=0,a=0;
        [self.czfBarUnifiedColor getRed:&r green:&g blue:&b alpha:&a];
        CGFloat lum = 0.299*r + 0.587*g + 0.114*b;
        return lum > 0.6 ? UIStatusBarStyleDarkContent : UIStatusBarStyleLightContent;
    }
    return UIStatusBarStyleLightContent;
}
// czf890BarUnify: 客 App 声明的界面样式（Light/Dark/未声明）。
- (NSString *)czfGuestInterfaceStyle {
    bool isShared = false;
    NSBundle *bundle = [LCSharedUtils findBundleWithBundleId:self.bundleId isSharedAppOut:&isShared];
    id style = bundle.infoDictionary[@"UIUserInterfaceStyle"];
    return [style isKindOfClass:NSString.class] ? style : nil;
}
// czf890BarUnify: 采样宿主整窗在客内容顶边（标题栏下方）
// 一条 6pt 窄带的中位色。远程层快照为空/透明时返 nil。
- (UIColor *)czfSampleGuestTopColorAtWindowY:(CGFloat)windowY {
    UIWindow *window = self.view.window;
    if (!window) return nil;
    // czf896BarColor: 只采客视图自身横宽（小窗两侧是宿主壁纸，
    // 全窗宽中位色被污染，顶色有时不对/不显示）。
    CGRect guest = [self.view convertRect:self.view.bounds toView:nil];
    return [self czfSampleGuestTopColorInWindowRect:CGRectMake(CGRectGetMinX(guest), windowY, CGRectGetWidth(guest), 6)];
}
- (UIColor *)czfSampleGuestTopColorInWindowRect:(CGRect)rect {
    UIWindow *window = self.view.window;
    if (!window || rect.size.width < 50) return nil;
    CGFloat windowY = rect.origin.y;
    if (windowY < 0 || windowY + 6 > window.bounds.size.height) return nil;
    rect = CGRectIntersection(rect, window.bounds);
    if (rect.size.width < 50) return nil;
    CGSize size = CGSizeMake(rect.size.width, 6);
    // czf891BarColor: 890 用 drawViewHierarchy(afterScreenUpdates:NO)
    // 采远程客层恒空/透明 -> 恒落兜底分组底 #F2F2F7（真机两图
    // 顶栏像素同为 243,242,248 实证），灰客恰同色、白客色差。
    // 改快照物化远程层再采窄条（894 只快照窄条区域）；
    // 渲染 scale=1（890 默认 @3x，像素量 9 倍），只采 6pt 条。
    // czf894Smooth: 892 每 6 秒整窗 snapshotView 物化远程客层
    // + 全高 drawViewHierarchy 重绘，多客窗叠加、间歇卡住（用户
    // 20:42「有时候还是卡住」）。只快照要采的 6pt 窄条区域，
    // 物化/重绘面积降到整窗的百分之一量级，采样口径不变。
    UIView *snap = [window resizableSnapshotViewFromRect:rect
                                      afterScreenUpdates:YES
                                            withCapInsets:UIEdgeInsetsZero];
    if (!snap) return nil;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.scale = 1.0; fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:fmt];
    UIImage *img = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [snap drawViewHierarchyInRect:CGRectMake(0, 0, size.width, size.height)
                    afterScreenUpdates:NO];
    }];
    CGImageRef cg = img.CGImage;
    if (!cg) return nil;
    size_t w = CGImageGetWidth(cg), h = CGImageGetHeight(cg);
    if (w < 10 || h < 1) return nil;
    CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(cg));
    if (!data) return nil;
    const UInt8 *px = CFDataGetBytePtr(data);
    size_t bpp = CGImageGetBitsPerPixel(cg) / 8;
    size_t bpr = CGImageGetBytesPerRow(cg);
    if (bpp < 3) { CFRelease(data); return nil; }
    double rs[27], gs[27], bs[27]; int n = 0;
    for (int row = 0; row < 3; row++) {
        size_t y = (size_t)((row + 0.5) * h / 3.0);
        if (y >= h) y = h - 1;
        for (int i = 0; i < 9; i++) {
            size_t x = (size_t)((i + 0.5) * w / 9.0);
            const UInt8 *p = px + y * bpr + x * bpp;
            double a = (bpp >= 4) ? p[3] / 255.0 : 1.0;
            if (a < 0.5) continue;
            rs[n] = p[0] / 255.0; gs[n] = p[1] / 255.0; bs[n] = p[2] / 255.0; n++;
        }
    }
    CFRelease(data);
    if (n < 9) return nil;
    for (int i = 0; i < n; i++) for (int j = i + 1; j < n; j++) {
        if (rs[j] < rs[i]) { double t = rs[i]; rs[i] = rs[j]; rs[j] = t; }
        if (gs[j] < gs[i]) { double t = gs[i]; gs[i] = gs[j]; gs[j] = t; }
        if (bs[j] < bs[i]) { double t = bs[i]; bs[i] = bs[j]; bs[j] = t; }
    }
    double r = rs[n/2], g = gs[n/2], b = bs[n/2];
    // 客声明浅色却采到近黑 = 远程层空白快照，不是真色，判失败走兜底。
    if (r < 0.04 && g < 0.04 && b < 0.04 &&
        [[self czfGuestInterfaceStyle] isEqualToString:@"Light"]) return nil;
    // czf891BarColor: 成功采样按客 bundle 缓存，下次打开首帧
    // 即同色、采样失败也不回落分组灰。
    if (self.bundleId.length > 0) {
        // czf894Smooth: 缓存色没变不写 defaults（892 每采必写）。
        NSString *cacheKey = [@"CZFBarColorCache." stringByAppendingString:self.bundleId];
        NSArray *oldCache = [[NSUserDefaults standardUserDefaults] arrayForKey:cacheKey];
        BOOL cacheSame = oldCache.count == 3 &&
            fabs([oldCache[0] doubleValue] - r) < 0.01 &&
            fabs([oldCache[1] doubleValue] - g) < 0.01 &&
            fabs([oldCache[2] doubleValue] - b) < 0.01;
        if (!cacheSame) {
            [[NSUserDefaults standardUserDefaults] setObject:@[@(r), @(g), @(b)] forKey:cacheKey];
        }
    }
    return [UIColor colorWithRed:r green:g blue:b alpha:1.0];
}
// czf890BarUnify: 采样失败兜底——客启动色 > 客声明样式的
// 分组底色 > 宿主外观分组底色。保证条+栏与客顶同色系，
// 不再灰玻璃压深壁纸三层断色。
- (UIColor *)czfGuestFallbackBarColor {
    bool isShared = false;
    NSBundle *bundle = [LCSharedUtils findBundleWithBundleId:self.bundleId isSharedAppOut:&isShared];
    id launch = bundle.infoDictionary[@"UILaunchScreen"];
    if ([launch isKindOfClass:NSDictionary.class]) {
        id name = launch[@"UIColorName"];
        if ([name isKindOfClass:NSString.class] && [name length] > 0) {
            UIColor *c = [UIColor colorNamed:name inBundle:bundle compatibleWithTraitCollection:nil];
            if (c) return c;
        }
    }
    // czf891BarColor: 上次成功采样色优先于样式猜测（灰底客
    // 保持灰、白底客保持白）；无缓存时浅色客纯白、深色客纯黑，
    // 不再用分组底 #F2F2F7 染灰白客（890 真机色差根源）。
    if (self.bundleId.length > 0) {
        NSArray *cached = [[NSUserDefaults standardUserDefaults]
            arrayForKey:[@"CZFBarColorCache." stringByAppendingString:self.bundleId]];
        if (cached.count == 3) {
            return [UIColor colorWithRed:[cached[0] doubleValue]
                                   green:[cached[1] doubleValue]
                                    blue:[cached[2] doubleValue] alpha:1.0];
        }
    }
    NSString *style = [self czfGuestInterfaceStyle];
    BOOL dark;
    if ([style isEqualToString:@"Dark"]) dark = YES;
    else if ([style isEqualToString:@"Light"]) dark = NO;
    else dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    return dark ? [UIColor blackColor] : [UIColor whiteColor];
}
- (BOOL)prefersStatusBarHidden { return NO; }
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        [self setNeedsStatusBarAppearanceUpdate];
    }
}


- (instancetype)initWithBundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID delegate:(id<AppSceneViewControllerDelegate>)delegate {
    self = [super initWithNibName:nil bundle:nil];
    self.delegate = delegate;
    self.dataUUID = dataUUID;
    self.bundleId = bundleId;
    self.scaleRatio = 1.0;
    self.isAppTerminationCleanUpCalled = false;
    self.isNativeWindow = [NSUserDefaults.lcSharedDefaults integerForKey:@"LCMultitaskMode" ] == 1;
    
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        UIKitFixesInit();
    });
    
    // init extension
    NSError* error = nil;
    _extension = [NSExtension extensionWithIdentifier:LCUtils.liveProcessBundleIdentifier error:&error];
    if(error) {
        // 3.8.900（L569-3）：init 返 nil 会让 Decorated 的
        // setupDecoratedView 在 addChildViewController:nil 上
        // 再崩一次（L566-7 注释已点明）——入口的
        // liveProcessBundleIdentifier 守卫只验 .appex 文件在，
        // 不验扩展建不建得出来，损坏/签名/插件库问题仍会走到
        // 这里；错已由上面 delegate 回调报给等待方与弹框路，
        // 这里返 self、让同一条已验证的报错路（beginExtension
        // 请求失败同款）走完，不再返 nil。
        [delegate appSceneVC:self didInitializeWithError:error];
        return self;
    }
    _extension.preferredLanguages = @[];
    
    NSExtensionItem *item = [NSExtensionItem new];
    NSMutableArray* bookmarks = [NSMutableArray array];
    NSMutableDictionary *userInfo = @{
        @"hostUrlScheme": NSUserDefaults.lcAppUrlScheme,
        @"selected": _bundleId,
        @"selectedContainer": _dataUUID,
        @"bookmarks": bookmarks,
        @"lcHomePath": NSHomeDirectory(),
    }.mutableCopy;
    
    NSString* launchAppUrlScheme = [NSUserDefaults.standardUserDefaults stringForKey:@"launchAppUrlScheme"];
    [NSUserDefaults.lcUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
    if(launchAppUrlScheme) {
        [userInfo setValue:launchAppUrlScheme forKey:@"launchAppUrlScheme"];
    }
    
    NSURL *docURL = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject;
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"LCSharePrivateDataWithLiveProcess"]) {
        NSData* bookmarkData = [docURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
        // 3.8.900（L566-7）：bookmarkDataWithOptions 失败返 nil，直接
        // addObject:nil 抛 NSInvalidArgumentException 闪退；下面
        // containerBookmark 那路已有 if 判空，这里三处漏了。客侧按
        // 条数遍历书签（LiveProcess/main.m:76、LCBootstrap.m:271，
        // 不按位置取），缺一个只会让客少一份沙盒权限、走客侧报错，
        // 不崩；拿不到就跳过，不拦 init（init 返 nil 会让 Decorated
        // 的 setupDecoratedView 在 addChildViewController:nil 上
        // 再崩一次，不能走那条路）。
        if (bookmarkData) {
            [bookmarks addObject:bookmarkData];
        }
    } else {
        bool isSharedApp = false;
        NSBundle* bundle = [LCSharedUtils findBundleWithBundleId:bundleId isSharedAppOut:&isSharedApp];
        // when mutlitask with private app, we can restrict its sandbox to only its own container
        if (!isSharedApp) {
            NSURL *dataURL = [docURL URLByAppendingPathComponent:[NSString stringWithFormat:@"Data/Application/%@", dataUUID]];
            NSURL *tweaksURL = [docURL URLByAppendingPathComponent:@"Tweaks"];
            // 3.8.900（L566-7）：同款——App 文件夹被删（列表未刷新）时
            // findBundleWithBundleId 返 nil，bundle.bundleURL 是 nil，
            // 书签返 nil；判空跳过。
            NSData *bundleBookmark = [bundle.bundleURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
            if (bundleBookmark) {
                [bookmarks addObject:bundleBookmark];
            }
            NSData* containerBookmark = [dataURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
            if(containerBookmark) {
                [bookmarks addObject:containerBookmark];
            }
            // 3.8.900（L566-7）：同款——Documents/Tweaks 只在启动时建，
            // 用户在文件 App 里删掉它后书签返 nil；插件夹是可选的，
            // 没有就跳过，不拦启动。
            NSData *tweaksBookmark = [tweaksURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
            if (tweaksBookmark) {
                [bookmarks addObject:tweaksBookmark];
            }
        }
    }
    item.userInfo = userInfo;
    
    __weak typeof(self) weakSelf = self;
    [_extension setRequestCancellationBlock:^(NSUUID *uuid, NSError *error) {
        [weakSelf appTerminationCleanUp];
        [weakSelf.delegate appSceneVC:weakSelf didInitializeWithError:error];
    }];
    [_extension setRequestInterruptionBlock:^(NSUUID *uuid) {
        [weakSelf appTerminationCleanUp];
    }];
    [_extension beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *identifier) {
        if(identifier) {
            [MultitaskManager registerMultitaskContainerWithContainer:self.dataUUID];
            self.identifier = identifier;
            self.pid = [self.extension pidForRequestIdentifier:self.identifier];
            [delegate appSceneVC:self didInitializeWithError:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self setUpAppPresenter];
            });
        } else {
            NSError* error = [NSError errorWithDomain:@"LiveProcess" code:2 userInfo:@{NSLocalizedDescriptionKey: @"App 启动失败，子进程意外崩溃"}];
            [delegate appSceneVC:self didInitializeWithError:error];
        }
    }];
    
    return self;
}

- (void)setUpAppPresenter {
    RBSProcessPredicate* predicate = [PrivClass(RBSProcessPredicate) predicateMatchingIdentifier:@(self.pid)];
    FBProcessManager *manager = [PrivClass(FBProcessManager) sharedInstance];
    // At this point, the process is spawned and we're ready to create a scene to render in our app
    RBSProcessHandle* processHandle = [PrivClass(RBSProcessHandle) handleForPredicate:predicate error:nil];
    [manager registerProcessForAuditToken:processHandle.auditToken];
    UIApplicationSceneSpecification *specification = [UIApplicationSceneSpecification specification];
    
    void (^updateSceneSettings)(id) = ^void(UIMutableApplicationSceneSettings *settings) {
        settings.canShowAlerts = YES;
        settings.cornerRadiusConfiguration = [[PrivClass(BSCornerRadiusConfiguration) alloc] initWithTopLeft:self.view.layer.cornerRadius bottomLeft:self.view.layer.cornerRadius bottomRight:self.view.layer.cornerRadius topRight:self.view.layer.cornerRadius];
        settings.displayConfiguration = UIScreen.mainScreen.displayConfiguration;
        settings.foreground = YES;
        //settings.interruptionPolicy = 2; // reconnect
        settings.level = 1;
        settings.persistenceIdentifier = self.dataUUID;
        settings.statusBarDisabled = !self.isNativeWindow;
        //settings.previewMaximumSize =
        //settings.deviceOrientationEventsEnabled = YES;
        if(!self.usesHostingControllerAPI) {
            settings.safeAreaInsetsPortrait = self.view.safeAreaInsets;
        }
    };
    void (^updateSceneClientSettings)(id) = ^void(UIMutableApplicationSceneClientSettings *clientSettings) {
        clientSettings.interfaceOrientation = UIInterfaceOrientationPortrait;
        clientSettings.statusBarStyle = 0;
    };

    if (@available(iOS 18.0, *)) {
        // Use new API for iOS 18+. While some of these APIs are available since 17.0, we're only interested in fixing event deferring issue
        _UISceneHostingControllerAdvancedConfiguration *config = [[_UISceneHostingControllerAdvancedConfiguration alloc] initWithProcessIdentity:processHandle.identity];
        config.sceneSpecification = specification;
        if (@available(iOS 27.0, *)) {} else {
            // on 27 manually adding this is not need, also setAdditionalExtensions: doesn't exist for some reason
            config.additionalExtensions = [NSOrderedSet orderedSetWithArray:@[
                PrivClass(_UISceneHostingEventDeferringExtension),
            ]];
        }
        self.hostingController = [[_UISceneHostingController alloc] initWithAdvancedConfiguration:config];
        /// !! do NOT use self.hostingController.sceneView here as it breaks keyboard focus on iOS 26 below. I have no idea why this happens even though both return the same object. Maybe sceneView didn't initialize its ViewController properly?
        self.contentView = self.hostingController.sceneViewController.view;
        self.contentView.clipsToBounds = NO;
        // _scenePresenter was a property in 26, but made only ivar in 27
        self.presenter = [self.contentView valueForKey:@"_scenePresenter"];
        self.sceneID = self.presenter.identifier;
        FBScene *scene = self.presenter.scene;
        [scene configureParameters:^(FBSMutableSceneParameters *parameters) {
            [parameters updateSettingsWithBlock:updateSceneSettings];
            [parameters updateClientSettingsWithBlock:updateSceneClientSettings];
        }];
        // foreground/frame 是什么（Mori 全白考古名次 2：场景建
        // 了但客侧永不认领时，窗口框与进程都在、画面永不出）。
        
        /// Fix keyboard focus by setting up event deferring extension. Previously we worked around it by changing identifier, but that broke other things
        _UISceneEventDeferringHostComponent *deferringComponent = self.hostingController._eventDeferringComponent;
        NSAssert(deferringComponent, @"Unexpectedly nil _UISceneEventDeferringHostComponent");
        if (@available(iOS 27.0, *)) { // _UIKeyboardArbiterUsesDeferringGraph()
            /// UIKitCore`__85-[_UIRemoteViewControllerSceneHostingImpl _viewServiceHostSessionDidConnectToClient:]_block_invoke
            /// iOS 27 requires setting up _UISceneEventDeferringHostComponent for keyboard focus to work
            
            /// Replicate these methods since they are made private
            /// -[_UISceneEventDeferringHostComponent setFirstResponderTrackingSelectionPath:]:
            [deferringComponent setValue:self forKey:@"_firstResponderTrackingSelectionPath"];
            // if (!deferringComponent->_flags.clientIsInChain) return;
            /// -[_UISceneEventDeferringHostComponent becomeFirstResponderIfNecessary]:
            // if (deferringComponent->_flags.maintainHostFirstResponderWhenClientWantsKeyboard)
            
            deferringComponent.grantBehavior = 2;
            deferringComponent.selectionRequestBehavior = 2;
        }
        /// UIKitCore`-[_UISceneHostingController createSceneWithConfiguration:]
        /// Lower iOS uses _UISceneHostingEventDeferringExtension, no further setup needed
        
        // Now it's time to get the initial settings from decorated VC
        [self.delegate appSceneVCWillActivateScene:self];
        // 第一百四十三版 Mori 全白首选修法：WillActivate 之后对
        // 真实 scene 直写一次前台断言（见 czfAssertRealSceneForeground
        // 处注释）——创建时写的那次 foreground 若被 hosting 控制
        // 器的内部同步丢掉，这里补上。
        [self czfAssertRealSceneForeground];
        [self addChildViewController:self.hostingController.sceneViewController];
        
        // For new API, let FBSSceneObserver send host scene events instead of NSExtensionContext
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center removeObserver:self.extension name:UIApplicationDidBecomeActiveNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillResignActiveNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillEnterForegroundNotification object:UIApp];
    } else {
        self.sceneID = [NSString stringWithFormat:@"sceneID:%@-%@", @"LiveProcess", self.dataUUID];
        FBSMutableSceneDefinition *definition = [PrivClass(FBSMutableSceneDefinition) definition];
        definition.identity = [PrivClass(FBSSceneIdentity) identityForIdentifier:self.sceneID];
        definition.clientIdentity = [PrivClass(FBSSceneClientIdentity) identityForProcessIdentity:processHandle.identity];
        definition.specification = specification;
        
        FBSMutableSceneParameters *parameters = [PrivClass(FBSMutableSceneParameters) parametersForSpecification:specification];
        [parameters updateSettingsWithBlock:updateSceneSettings];
        [parameters updateClientSettingsWithBlock:updateSceneClientSettings];
        FBScene *scene = [[PrivClass(FBSceneManager) sharedInstance] createSceneWithDefinition:definition initialParameters:parameters];
        self.presenter = [scene.uiPresentationManager createPresenterWithIdentifier:self.sceneID];
        [self.presenter modifyPresentationContext:^(UIMutableScenePresentationContext *context) {
            context.appearanceStyle = 2;
        }];
        [self.presenter activate];
        
        self.contentView = [[UIView alloc] init];
        [self.contentView addSubview:self.presenter.presentationView];
    }
    [self.view addSubview:_contentView];
    // 刻——frame 与子视图数（挂的是空壳/零尺寸时画面永不出）。
    
    // If we have a staging URL scheme, pass it now
    NSString *launchUrl = [NSUserDefaults.standardUserDefaults stringForKey:@"launchAppUrlScheme"];
    if(launchUrl) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
        [self openURLScheme:launchUrl];
    }
    
    __weak typeof(self) weakSelf = self;
    [self.extension setRequestInterruptionBlock:^(NSUUID *uuid) {
        [weakSelf appTerminationCleanUp];
    }];
    self.contentView.layer.anchorPoint = CGPointMake(0, 0);
    self.contentView.layer.position = CGPointMake(0, 0);
    
    [self.view.window.windowScene _registerSettingsDiffActionArray:@[self] forKey:self.sceneID];
    self.czfRegisteredWindowScene = self.view.window.windowScene;
}

- (void)terminate {
    if(self.isAppRunning) {
        [self.extension _kill:SIGTERM];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self.extension _kill:SIGKILL];
        });
    }
}

- (void)_performActionsForUIScene:(UIScene *)scene withUpdatedFBSScene:(id)fbsScene settingsDiff:(FBSSceneSettingsDiff *)diff fromSettings:(UIApplicationSceneSettings *)settings transitionContext:(id)context lifecycleActionType:(uint32_t)actionType {
    if(!self.isAppRunning) {
        [self appTerminationCleanUp];
    }
    if(!diff) return;
    
    UIMutableApplicationSceneSettings *baseSettings = [diff settingsByApplyingToMutableCopyOfSettings:settings];
    UIApplicationSceneTransitionContext *newContext = [context copy];
    newContext.actions = nil;
    // 第一百四十三版 Mori 全白首选修法：转发给 delegate 之前
    // 先对真实 scene 直写前台断言——delegate（Decorated）在
    // didUpdateFromSettings 里写进 settings 的 foreground 在
    // hosting 路下只落到临时副本、到不了真实 scene（见
    // czfAssertRealSceneForeground 处注释），断言只镜像它已经
    // 声称的状态。
    [self czfAssertRealSceneForeground];
    [self.delegate appSceneVC:self didUpdateFromSettings:baseSettings transitionContext:newContext lifecycleActionType:actionType];
}

- (void)viewWillLayoutSubviews {
    /// For native window we let iPadOS handle it however it wants, which is usually live resize (autoresizingMask set in appSceneVCWillActivateScene)
    if(_contentView.autoresizingMask != (UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight)) {
        [self updateFrameWithSettingsBlock:nil];
    }
}
- (void)updateFrameWithSettingsBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block {
    __block int currentDebounceToken = ++_resizeDebounceToken;
    dispatch_block_t queueBlock = ^{
        if(currentDebounceToken != self.resizeDebounceToken) {
            return;
        }
        [self updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.deviceOrientation = UIDevice.currentDevice.orientation;
            settings.interfaceOrientation = self.view.window.windowScene.interfaceOrientation;
            CGRect frame = self.view.frame;
            if(!self.usesHostingControllerAPI) {
                frame.size.width /= self.scaleRatio;
                frame.size.height /= self.scaleRatio;
            }
            if(UIInterfaceOrientationIsLandscape(settings.interfaceOrientation)) {
                CGSize size = frame.size;
                frame.size.width = size.height;
                frame.size.height = size.width;
            }
            settings.frame = frame;
            if(block) {
                block(settings);
            }
        }];
    };
    if(_shouldSkipDebounceOnce) {
        _shouldSkipDebounceOnce = NO;
        queueBlock();
    } else {
        dispatch_time_t delay = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC));
        dispatch_after(delay, dispatch_get_main_queue(), queueBlock);
    }
}
- (void)updateSettingsWithBlock:(void(^)(UIMutableApplicationSceneSettings *settings))updateSettingsBlock {
    if(_shouldIgnoreSceneUpdates) {
        // Ignore all updates when in PiP mode
        return;
    }
    
    if(!_hostingController && self.contentView) {
        // Legacy path
        [self.presenter.scene updateSettingsWithBlock:updateSettingsBlock];
        return;
    }
    
    /// iOS 18.0 path, most are automatically handled by setting values to _UISceneHostingViewController
    /// This is also reachable on legacy path when contentView is nil during early setup
    UIMutableApplicationSceneSettings *tempSettings = [self.presenter.scene.settings mutableCopy];
    if(!tempSettings) {
        tempSettings = [UIMutableApplicationSceneSettings new];
    }
    updateSettingsBlock(tempSettings);
    CGRect frame = tempSettings.frame;
    if(UIInterfaceOrientationIsLandscape(tempSettings.interfaceOrientation)) {
        frame = CGRectMake(frame.origin.x, frame.origin.y, frame.size.height, frame.size.width);
    }
    
    if (self.contentView) {
        BOOL isiOS26 = NO;
        if(@available(iOS 19.0, *)) { if(@available(iOS 27.0, *)) {} else isiOS26 = YES; }
        // Discard position
        frame.origin = CGPointZero;
        self.contentView.frame = frame;
    } else {
        // This method can be called while contentView is nil to set up initial frame
        self.view.frame = frame;
    }
}

- (BOOL)isAppRunning {
    return _pid > 0 && getpgid(_pid) > 0;
}

- (void)appTerminationCleanUp {
    if(_isAppTerminationCleanUpCalled) {
        return;
    }
    _isAppTerminationCleanUpCalled = true;
    // 挂接步进对照，能分清「死了」与「活着但没画」）。
    dispatch_async(dispatch_get_main_queue(), ^{
        if(self.sceneID) {
            [[PrivClass(FBSceneManager) sharedInstance] destroyScene:self.sceneID withTransitionContext:nil];
        }
        if(self.usesHostingControllerAPI) {
            if(@available(iOS 17.0, *)) {
                [self.hostingController invalidate];
                [self.hostingController.sceneViewController removeFromParentViewController];
                self.hostingController = nil;
            }
        } else if(self.presenter){
            [self.presenter deactivate];
            [self.presenter invalidate];
        }
        self.presenter = nil;
        
        [self.delegate appSceneVCAppDidExit:self];
        [MultitaskManager unregisterMultitaskContainerWithContainer:self.dataUUID];
    });
}

- (void)setBackgroundNotificationEnabled:(bool)enabled {
    if(self.usesHostingControllerAPI) {
        /// Issue with new API: FBSSceneObserver takes priority over to send UIApplicationWillResignActiveNotification regressed #942,
        /// so here we make it foreground (UIApplicationDidBecomeActiveNotification) again.
        [self.presenter.scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.foreground = YES;
            settings.deactivationReasons = 0;
        }];
        return;
    }
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if(enabled) {
        // Re-add UIApplicationDidEnterBackgroundNotification
        [center addObserver:self.extension selector:@selector(_hostDidEnterBackgroundNote:) name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center addObserver:self.extension selector:@selector(_hostWillResignActiveNote:) name:UIApplicationWillResignActiveNotification object:UIApp];
    } else {
        // Remove UIApplicationDidEnterBackgroundNotification so apps like YouTube can continue playing video
        [center removeObserver:self.extension name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillResignActiveNotification object:UIApp];
    }
}

// 第一百四十三版 Mori 全白首选修法（考古报告基准差分附记名
// 次 1）：hosting 路下真实 scene 的 foreground 只在创建时经
// configureParameters 写过一次；之后 Decorated 每次 diff 转发
// 里写的 foreground 经本类 updateSettingsWithBlock 只落到
// settings 临时副本、到不了真实 scene（见下面 czfSetScene-
// Foreground 的注释，fork 在那里已写明）。创建之后真实 scene
// 的前台状态只剩 hosting 控制器按其视图可见性的内部同步一
// 条活路——它若没把 scene 带到前台，全仓没有任何代码再纠
// 正。客侧 UIScene.activationState 由 FBSScene 的 settings
// （foreground＋deactivationReasons）派生，WebKit 正按它决
// 定 WebContent 挂起与首帧绘制；原生 App 的层树不依赖它照
// 常合成——完整对上「窗口全对、唯独网页白、原生不受影响」。
// 本方法在界面已经声称前台的两个时点（WillActivate 之后、
// _performActionsForUIScene 转发给 delegate 之前）对真实
// scene 直写断言 foreground=YES＋deactivationReasons=0
// （走 czfSetSceneForeground 同款 presenter.scene 通道，
// 即 setBackgroundNotificationEnabled 在 hosting 路用的那
// 条）：scene 本已在前台且无停用原因时只读不写、无副作用。
// 门控与 Decorated 的 czfApplyMinimizedForeground 同款判
// 据——已最小化（czfMinimized，在 delegate 身上、按
// MultitaskDockView 既有的 KVC 读法取）且最小化省电开
// （czfMinPowerSavingEnabled）时不抢前台；PiP 靠
// shouldIgnoreSceneUpdates 守卫（与 czfSetSceneForeground
// 同款）。legacy 路的 updateSettingsWithBlock 本就直写真
// 实 scene、无此缺口，不走本方法；经典路不经本类。
- (void)czfAssertRealSceneForeground {
    if (!self.usesHostingControllerAPI) return;
    if (self.shouldIgnoreSceneUpdates) return;
    if (!self.presenter || !self.presenter.scene) return;
    id delegate = self.delegate;
    BOOL minimized = NO;
    if ([delegate respondsToSelector:@selector(czfMinimized)]) {
        minimized = [[delegate valueForKey:@"czfMinimized"] boolValue];
    }
    BOOL powerSaving = YES;
    if ([delegate respondsToSelector:@selector(czfMinPowerSavingEnabled)]) {
        powerSaving = [[delegate valueForKey:@"czfMinPowerSavingEnabled"] boolValue];
    } else {
        NSUserDefaults *d = NSUserDefaults.lcSharedDefaults;
        powerSaving = [d objectForKey:@"CZFMinPowerSavingEnabled"] == nil || [d boolForKey:@"CZFMinPowerSavingEnabled"];
    }
    if (minimized && powerSaving) return;
    FBScene *scene = self.presenter.scene;
    UIApplicationSceneSettings *current = scene.settings;
    NSUInteger reasons = NSUIntegerMax;
    @try { reasons = [[current valueForKey:@"deactivationReasons"] unsignedIntegerValue]; } @catch (id e) {}
    if ([current isForeground] && reasons == 0) return;
    [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.foreground = YES;
        settings.deactivationReasons = 0;
    }];
}

// 最小化省电（CZF）：直接改真实 scene 的 foreground。
// 注意：上面 updateSettingsWithBlock 在 iOS 18+ 宿主控制器路径只取
// frame、不把 foreground 写回真实 scene，所以不能走它；这里直写
// presenter.scene，legacy 路径和宿主路径都走同一条。PiP 时
// shouldIgnoreSceneUpdates 为 YES，直接跳过（画中画视频要继续播）。
- (void)czfSetSceneForeground:(BOOL)foreground {
    if (self.shouldIgnoreSceneUpdates) return;
    if (!self.presenter || !self.presenter.scene) return;
    [self.presenter.scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.foreground = foreground;
    }];
}

- (void)viewDidMoveToWindow:(UIWindow *)newWindow shouldAppearOrDisappear:(BOOL)appear {
    [super viewDidMoveToWindow:newWindow shouldAppearOrDisappear:appear];
    if(!newWindow) {
        if(self.sceneID) {
            // 不能拿 self.view.window.windowScene——
            // viewDidMoveToWindow:nil 时 window 已是 nil，这行原来
            // 永远是空操作，注册留在宿主 scene 里、VC 随窗口泄漏。
            // 用注册时记下的 scene 注销。
            [self.czfRegisteredWindowScene _unregisterSettingsDiffActionArrayForKey:self.sceneID];
        }
        self.delegate = nil;
    }
}

- (void)openURLScheme:(NSString *)urlString {
    [self.presenter.scene updateSettingsWithTransitionBlock:^(id settings) {
        // pull from UserDefaults.standard.setValue(launchURLStr, forKey: "launchAppUrlScheme")
        UIApplicationSceneTransitionContext *context = [UIApplicationSceneTransitionContext new];
        NSURL *url = [NSURL URLWithString:urlString];
        context.payload = @{UIApplicationLaunchOptionsURLKey: urlString};
        context.actions = [NSSet setWithObject:[[UIOpenURLAction alloc] initWithURL:url]];
        return context;
    }];
}

- (void)handleStatusBarTapAction:(UIAction *)action {
    [self.presenter.scene updateSettingsWithTransitionBlock:^(id settings) {
        UIApplicationSceneTransitionContext *context = [UIApplicationSceneTransitionContext new];
        context.actions = [NSSet setWithObject:action];
        return context;
    }];
}

- (BOOL)usesHostingControllerAPI {
    return _hostingController != nil;
}

@end
 
