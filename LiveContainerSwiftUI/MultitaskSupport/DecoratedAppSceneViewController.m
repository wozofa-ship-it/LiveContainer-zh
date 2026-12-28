#import "DecoratedAppSceneViewController.h"
#import "LCSharedUtils.h"
#import "ResizeHandleView.h"
#import "CZFHitTestLog.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "AppSceneViewController.h"
#import "UIKitPrivate+MultitaskSupport.h"
#import "PiPManager.h"
#import "VirtualWindowsHostView.h"
#import "../../LiveContainer/Localization.h"
#import "utils.h"
#import <objc/runtime.h>

// 第一百四十五版：手动外观驱动的 per-VC 已驱动状态键（关
// 联对象，见 czfDriveAppearance:reason: 处注释）。
static const char kCZFAppearanceDrivenKey;

@interface DecoratedAppSceneViewController()
@property(nonatomic) NSArray* activatedVerticalConstraints;
@property(nonatomic) NSString* dataUUID;
@property(nonatomic) NSString* bundleId;
@property(nonatomic) int pid;
@property(nonatomic) CGRect originalFrame;
@property(nonatomic) UIBarButtonItem *maximizeButton;
@property(nonatomic) bool isAppTerminationRequested;
@property(nonatomic) BOOL czfRestoreApplied;
// C1：最大化/还原切换进行中标志——还原 0.3 秒动画内再调
// maximizeWindow 时直接返回，不再起第二套动画抢帧。
@property(nonatomic) BOOL czfMaximizeAnimating;
// C5：窗口动画序号——最小化与恢复各起一次动画时 +1；
// 最小化 completion 只认最新序号，旧动画被新动作打断时
// 不再由旧 completion 落态，改由新动作自己的路径落态。
@property(nonatomic) NSInteger czfWindowAnimSeq;
// 3.8.900（L582-B1）：PiP 淡出进行中标志——minimizeWindowPiP
// 的 0.3 秒淡出跑着时 maximizeWindow 再进来会把窗以空内容
// 重新露出来（见 maximizeWindow 守卫注释）；淡出只由
// WillStart 调起，completion 与 unminimizeWindowPiP 负责清掉。
@property(nonatomic) BOOL czfPiPMinimizeAnimating;
// 第一百五十六版（优化轮 S-04）：缩放拖动的待落帧——手势事件
// 只做与基线逐字相同的钳制算术、攒进 czfPendingResizeFrame，
// 真正的 self.view.frame 落地由 CADisplayLink 按显示刷新率合
// 并（一帧至多一次），Ended/Cancelled/Failed 时同步落完再走
// 原收尾。见 resizeWindow: 处注释。
@property(nonatomic) CGRect czfPendingResizeFrame;
@property(nonatomic) BOOL czfResizeFramePending;
@property(nonatomic) CADisplayLink *czfResizeDisplayLink;
// 最小化省电（CZF）：YES = 本窗口已最小化，场景应为后台；
// 恢复时清掉。只做标记，真正的 foreground 写在下面三个方法里。
@property(nonatomic) BOOL czfMinimized;
// 第一百四十五版：手动外观驱动的链完整标志——Decorated→
// AppSceneVC→sceneViewController 三环都已驱动到出现后置
// YES，didUpdateFromSettings 的补齐驱动凭它停手（见
// czfDriveAppearance:reason: 处注释）；任一环被驱动消失
// 后清回 NO。
@property(nonatomic) BOOL czfAppearanceChainComplete;
// czf882StatusDrawer: 客窗拖动方向累计量（881 每事件清零比
// 6pt、平滑拖动单帧够不到、永不触发；本版累计满 24pt 触发）。
@property(nonatomic) CGFloat czfDrawerDragAccum;
// czf888StatusDrawer: 客窗状态栏抽屉真生效——此前
// prefersStatusBarHidden 写死 NO，抽屉通知只藏宿主 TabView
// 的状态栏，客窗里拉多少都不藏。本 VC 自己持有显隐态。
@property(nonatomic) BOOL czfStatusBarDrawerHidden;
// 3.8.586（GEST-4）：还原小窗尺寸净化（定义在 updateOriginalFrame 上方；返回 CGSize，须先声明，否则调用点按 id 推断编不过）。
- (CGSize)czfSanitizedSmallSizeWithMaxFrame:(CGRect)maxFrame;
// 3.8.794（第一百二十版）：客场景视图与内容容器的层级显式定序（定义在 setupDecoratedView 下方）。
- (void)czfAssertGuestViewAboveContentContainer;
// 第一百六十七版：启动加载遮罩（原 3.8.587 BLACKLAUNCH-1）整套
// 移除——用户 2026-12-05 亲令去掉「正在启动」显示、客 App 页面
// 直接出来。遮罩本就 userInteractionEnabled=NO、不拦触摸、无
// 任何功能职责，移除纯视觉；启动时序与场景逻辑一字未动。
// 3.8.789：标题栏上方那一截（拉满到顶时盖住状态栏区），高度
// 由 czfStripHeightConstraint 管，只在「最大化 + 顶部栏 + 栏
// 可见」时为安全区顶距，其余恒 0/隐藏。
// 本版（UI 合并版）：这一截改透明占位——玻璃改由它与标题栏
// 共用的一块背景（czfSharedBarBackground）渲染：两区同一视
// 图、不存在两套合成路径对不齐的色差（见 setupDecoratedView
// 处注释）。
@property(nonatomic) UIView *czfStripSpacer;
@property(nonatomic) NSLayoutConstraint *czfStripHeightConstraint;
// 条+栏共用玻璃背景：超薄材质 + 与原标题栏相同的动态白染色
// （浅 0.35 / 深 0.18）。约束钉条顶↔栏底（底部栏模式改钉栏
// 顶↔栏底，切换在 updateVerticalConstraints），显隐与透明度
// 与标题栏同步。
@property(nonatomic) UIVisualEffectView *czfSharedBarBackground;
// czf885BarUnify: 客窗顶栏灰条与客 App 底色统一——采样客
// 内容顶边色，状态条+标题栏同涂一色，标题/三钮/状态字按
// 明暗翻。采样不到（远程层快照空/透明）保留原玻璃。
@property(nonatomic, strong) UIColor *czfBarUnifiedColor;
@property(nonatomic, strong) NSTimer *czfBarColorTimer;
@property(nonatomic) NSInteger czfBarSampleCount; // czf891Smooth
@property(nonatomic) NSInteger czfBarStableCount; // czf894Smooth
@property(nonatomic) BOOL czfBarColorIsFallback; // czf896BarColor
@property(nonatomic, strong) UIView *czfBarBgTintView;
@property(nonatomic) NSLayoutConstraint *czfBgTopToStripConstraint;
@property(nonatomic) NSLayoutConstraint *czfBgTopToBarConstraint;
// 窗口三钮（最小化/最大化还原/关闭）：标题栏藏起（最大化+快捷栏收起）时
// 顶栏三钮随栏消失，客 App 内无路最小化/还原/关闭；浮动胶囊只在藏栏时
// 出现，动作与顶栏三钮同源（minimize/maximize/closeWindow）。
@property(nonatomic) UIView *czfFloatingWindowControls;
// czf902TopBar: 浮动三钮染色层+按钮表, 采样落色时跟客顶色/对比。
@property(nonatomic) UIView *czfFloatingTintView;
@property(nonatomic) NSArray<UIButton *> *czfFloatingButtons;
@end

@implementation DecoratedAppSceneViewController
// czfStatusBarAdaptive: 状态栏字色随深浅外观，切换外观即刷新，
// 不再深底黑字/浅底白字看不清。
- (UIStatusBarStyle)preferredStatusBarStyle {
    // czf885BarUnify: 状态条已与客底色同色，字色按采样色
    // 明暗走（浅底黑字/深底白字）；没采样到维持 881 白字。
    if (self.czfBarUnifiedColor) {
        CGFloat r=0,g=0,b=0,a=0;
        [self.czfBarUnifiedColor getRed:&r green:&g blue:&b alpha:&a];
        CGFloat lum = 0.299*r + 0.587*g + 0.114*b;
        return lum > 0.6 ? UIStatusBarStyleDarkContent : UIStatusBarStyleLightContent;
    }
    return UIStatusBarStyleLightContent;
}
// czf885BarUnify: 采样客视图顶边一行色。只渲染顶 6pt 窄条
// （drawHierarchy 偏移），取横向多点中位色抗图标/文字污染；
// 透明/全黑判采样失败不动原玻璃。1 秒一采、色变才落。
// czf890BarUnify: 虚拟窗同口径——共用采样器采客内容顶边
// （标题栏下方），采不到落客样式兜底色，不再保留灰玻璃。
// 886 只采 appSceneVC.view 顶 6pt（可能是状态条/黑底）且
// 失败留玻璃；原生窗更是整条没修（真机灰条截图）。
- (void)czfApplyBarUnifiedColor:(UIColor *)color {
    CGFloat orr=0, og=0, ob=0, oa=0;
    [self.czfBarUnifiedColor getRed:&orr green:&og blue:&ob alpha:&oa];
    CGFloat r=0, g=0, b=0, a=0;
    [color getRed:&r green:&g blue:&b alpha:&a];
    if (self.czfBarUnifiedColor && fabs(orr-r) < 0.02 && fabs(og-g) < 0.02 && fabs(ob-b) < 0.02) return;
    self.czfBarUnifiedColor = color;
    self.appSceneVC.czfBarUnifiedColor = color;
    // czf902TopBar: 旧写法effect=nil+实色+背景重钉状态条,
    // 状态条+栏成一整条不透明黑带占高(901真机红圈), 还推翻
    // 881状态条透明融入。改: 背景只盖44栏本体, 采样色0.82
    // 透明叠超薄模糊跟客顶色又透气; 状态条保持透明。
    if (!self.czfSharedBarBackground.effect) {
        self.czfSharedBarBackground.effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
    }
    self.czfBarBgTintView.backgroundColor = [color colorWithAlphaComponent:0.82];
    self.czfBgTopToStripConstraint.active = NO;
    self.czfBgTopToBarConstraint.active = YES;
    // 浮动三钮跟同一采样色: 染色层0.45透明, 玻璃钮染同色。
    self.czfFloatingTintView.backgroundColor = [color colorWithAlphaComponent:0.45];
    if (@available(iOS 26.0, *)) {
        UIVisualEffect *fx = [(UIVisualEffectView *)self.czfFloatingWindowControls effect];
        if ([fx isKindOfClass:[UIGlassEffect class]]) {
            [(UIGlassEffect *)fx setTintColor:[color colorWithAlphaComponent:0.45]];
        }
    }
    CGFloat lum = 0.299*r + 0.587*g + 0.114*b;
    UIColor *fg = lum > 0.6 ? [UIColor colorWithWhite:0.15 alpha:1.0] : [UIColor whiteColor];
    UINavigationBarAppearance *ap = [[UINavigationBarAppearance alloc] init];
    [ap configureWithTransparentBackground];
    ap.backgroundColor = UIColor.clearColor;
    ap.titleTextAttributes = @{NSForegroundColorAttributeName: fg};
    self.navigationBar.standardAppearance = ap;
    self.navigationBar.scrollEdgeAppearance = ap;
    self.navigationBar.tintColor = fg;
    for (UIBarButtonItem *item in self.navigationItem.rightBarButtonItems) item.tintColor = fg;
    for (UIBarButtonItem *item in self.navigationItem.leftBarButtonItems) item.tintColor = fg;
    for (UIButton *b in self.czfFloatingButtons) b.tintColor = fg; // czf902TopBar
    [self setNeedsStatusBarAppearanceUpdate];
    [self.appSceneVC setNeedsStatusBarAppearanceUpdate];
}
- (void)czfSampleGuestTopColor {
    if (!self.appSceneVC || self.view.hidden || !self.view.window) return;
    CGRect barRect = [self.navigationBar convertRect:self.navigationBar.bounds toView:nil];
    CGFloat sampleY = CGRectGetMaxY(barRect) + 4;
    UIColor *color = [self.appSceneVC czfSampleGuestTopColorAtWindowY:sampleY];
    BOOL isFallback = NO;
    if (!color && !self.czfBarUnifiedColor) { color = [self.appSceneVC czfGuestFallbackBarColor]; isFallback = color != nil; }
    if (color) {
        // czf896BarColor: 兜底色不计稳定——894 客还没渲染时采
        // 不到落兜底，兜底与自身同色连计 3 次停采，真色永远
        // 不来（小窗顶色有时不显示）。兜底只占位，继续低频采
        // 到真色；总采数封顶防永远快照卡顿。
        if (isFallback) {
            self.czfBarColorIsFallback = YES;
            [self czfApplyBarUnifiedColor:color];
            if (self.czfBarSampleCount >= 40) { [self.czfBarColorTimer invalidate]; self.czfBarColorTimer = nil; }
            return;
        }
        self.czfBarColorIsFallback = NO;
        // czf894Smooth: 连续 3 采同色即停周期采样（892 每 6 秒
        // 永远整窗快照，多窗叠加间歇卡）；回前台/深浅切换时
        // czfBarColorResume 续采一轮跟色。
        CGFloat orr=0, og=0, ob=0, oa=0, r=0, g=0, b=0, a=0;
        [self.czfBarUnifiedColor getRed:&orr green:&og blue:&ob alpha:&oa];
        [color getRed:&r green:&g blue:&b alpha:&a];
        if (self.czfBarUnifiedColor && fabs(orr-r) < 0.02 && fabs(og-g) < 0.02 && fabs(ob-b) < 0.02) {
            self.czfBarStableCount += 1;
        } else {
            self.czfBarStableCount = 0;
        }
        [self czfApplyBarUnifiedColor:color];
        if (self.czfBarStableCount >= 3) {
            [self.czfBarColorTimer invalidate];
            self.czfBarColorTimer = nil;
        }
    }
}
- (void)czfStartBarColorTimer {
    if (self.czfBarColorTimer) return;
    self.czfBarSampleCount = 0;
    self.czfBarStableCount = 0;
    __weak typeof(self) czfWeakSelf = self;
    self.czfBarColorTimer = [NSTimer scheduledTimerWithTimeInterval:1.2 repeats:YES block:^(NSTimer *t) {
        [czfWeakSelf czfSampleGuestTopColor];
        czfWeakSelf.czfBarSampleCount += 1;
        if (czfWeakSelf.czfBarSampleCount >= 6 && czfWeakSelf.czfBarColorTimer == t) {
            t.fireDate = [NSDate dateWithTimeIntervalSinceNow:6.0];
        }
    }];
    self.czfBarColorTimer.tolerance = 0.3; // czf896Smooth 多窗采样错峰合并
    self.czfBarColorTimer.fireDate = [NSDate dateWithTimeIntervalSinceNow:0.7 + (labs((long)self.hash) % 5) * 0.17];
}
- (void)czfBarColorResume {
    [self czfStartBarColorTimer];
}
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; [self czfBarColorResume]; } // czf896BarColor 最小化恢复/出现续采
- (BOOL)prefersStatusBarHidden { return self.czfStatusBarDrawerHidden; } // czf888StatusDrawer
- (UIStatusBarAnimation)preferredStatusBarUpdateAnimation { return UIStatusBarAnimationSlide; } // czf888StatusDrawer 抽屉滑入滑出
- (void)czfStatusBarDrawerNote:(NSNotification *)note {
    BOOL hidden = [note.object boolValue];
    if (self.czfStatusBarDrawerHidden == hidden) return;
    self.czfStatusBarDrawerHidden = hidden;
    [UIView animateWithDuration:0.28 animations:^{ [self setNeedsStatusBarAppearanceUpdate]; }];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        [self setNeedsStatusBarAppearanceUpdate];
        [self czfBarColorResume]; // czf894Smooth 深浅切换续采跟色
    }
}
- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC {
    self = [super initWithNibName:nil bundle:nil];
    self.view = [[UIStackView alloc] initWithFrame:self.view.frame];
    [MultitaskDockManager.shared.windowHostingView addSubview:self.view];
    [rootVC addChildViewController:self];
    
    _dataUUID = dataUUID;
    _bundleId = bundleId;
    _scaleRatio = 1.0;
    // 3.8.588（OPENMAX-2）：开关没存过值时默认大窗口启动（打开直接全屏）；
    // 存过值就按存的值来，不动用户亲手关掉的开关。
    // 最小化/小窗口路在启动前置一次性 CZFLaunchSmallOnce——
    // 窗一出来就要藏/缩，大窗口创建会先闪一下全屏；建窗即消费，
    // 下一次启动不受影响（极少数启动没建窗时会漏一次，下一窗消费掉即恢复）。
    NSUserDefaults *launchDefaults = NSUserDefaults.lcUserDefaults;
    id launchMaxValue = [launchDefaults objectForKey:@"LCLaunchMultitaskMaximized"];
    NSArray *czfSmallOnceUUIDs = [launchDefaults stringArrayForKey:@"CZFLaunchSmallOnceUUIDs"];
    [launchDefaults removeObjectForKey:@"CZFLaunchSmallOnce"]; // 3.8.900（L585-B3）：旧 bool 键残留一并清掉，免得 L566-2 之前写下的旧值继续误缩下个窗口。
    if (self.dataUUID && [czfSmallOnceUUIDs containsObject:self.dataUUID]) { // 3.8.900（L585-B3）：只认自己的 uuid 才开小窗，别人的 uuid 留给别人。
        NSMutableArray *czfSmallOnceRest = [czfSmallOnceUUIDs mutableCopy];
        [czfSmallOnceRest removeObject:self.dataUUID];
        [launchDefaults setObject:czfSmallOnceRest forKey:@"CZFLaunchSmallOnceUUIDs"];
        _isMaximized = NO;
    } else {
        _isMaximized = launchMaxValue ? [launchMaxValue boolValue] : YES;
    }
    _appSceneVC = [[AppSceneViewController alloc] initWithBundleId:bundleId dataUUID:dataUUID delegate:self];
    self.title = windowName;
    [self setupDecoratedView];
    
    [MultitaskDockManager.shared addRunningApp:windowName appUUID:dataUUID view:self.view];
    
    NSArray *menuItems = @[
        [UIAction actionWithTitle:@"lc.multitask.copyPid".loc image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(UIAction * _Nonnull action) {
            UIPasteboard.generalPasteboard.string = @(self.appSceneVC.pid).stringValue;
        }],
        [UIAction actionWithTitle:@"lc.multitask.enablePip".loc image:[UIImage systemImageNamed:@"pip.enter"] identifier:nil handler:^(UIAction * _Nonnull action) {
            if ([PiPManager.shared isPiPWithVC:self.appSceneVC]) {
                [PiPManager.shared stopPiP];
            } else {
                [PiPManager.shared startPiPWithVC:self.appSceneVC];
            }
        }],
        [UICustomViewMenuElement elementWithViewProvider:^UIView *(UICustomViewMenuElement *element) {
            return [self scaleSliderViewWithTitle:@"lc.multitask.scale".loc min:0.5 max:2.0 value:self.scaleRatio stepInterval:0.01];
        }]
    ];
    

    __weak typeof(self) weakSelf = self;
    [self.navigationItem setTitleMenuProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions){
        if(!weakSelf.appSceneVC.isAppRunning) {
            return [UIMenu menuWithTitle:NSLocalizedString(@"lc.multitaskAppWindow.appTerminated", nil) children:@[]];
        } else {
            NSString *pidText = [NSString stringWithFormat:@"PID: %d", weakSelf.pid];
            return [UIMenu menuWithTitle:pidText children:menuItems];
        }
    }];
    
    UIImage *minimizeImage = [UIImage systemImageNamed:@"minus.circle"];
    UIImageConfiguration *minimizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    minimizeImage = [minimizeImage imageWithConfiguration:minimizeConfig];
    UIBarButtonItem *minimizeButton = [[UIBarButtonItem alloc] initWithImage:minimizeImage style:UIBarButtonItemStylePlain target:self action:@selector(minimizeWindow)];
    // 窗钮去彩（用户点单「红绿灯太花、像玩具」）：最小化/最大化/关闭
    // 三钮原来分用系统黄/绿/红，改统一的次级标签灰——单色低调、
    // 深浅色模式都跟着系统走。只改 tintColor：图标、动作、按钮
    // 尺寸与点击区域一律不动。
    minimizeButton.tintColor = [UIColor secondaryLabelColor];
    minimizeButton.accessibilityLabel = @"最小化";
    
    NSString *maximizeImageName = _isMaximized ? @"arrow.down.right.and.arrow.up.left.circle" : @"arrow.up.left.and.arrow.down.right.circle";
    UIImage *maximizeImage = [UIImage systemImageNamed:maximizeImageName];
    UIImageConfiguration *maximizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    maximizeImage = [maximizeImage imageWithConfiguration:maximizeConfig];
    self.maximizeButton = [[UIBarButtonItem alloc] initWithImage:maximizeImage style:UIBarButtonItemStylePlain target:self action:@selector(maximizeWindow)];
    self.maximizeButton.tintColor = [UIColor secondaryLabelColor];
    self.maximizeButton.accessibilityLabel = _isMaximized ? @"还原窗口" : @"最大化";
    
    UIImage *closeImage = [UIImage systemImageNamed:@"xmark.circle"];
    UIImageConfiguration *closeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    closeImage = [closeImage imageWithConfiguration:closeConfig];
    UIBarButtonItem *closeButton = [[UIBarButtonItem alloc] initWithImage:closeImage style:UIBarButtonItemStylePlain target:self action:@selector(closeWindow)];
    closeButton.tintColor = [UIColor secondaryLabelColor];
    closeButton.accessibilityLabel = @"关闭窗口";

    // 3.8.792（用户 2026-12-02 判「还是有点色差」）：iOS 26+ 给
    // 导航栏右端一组按钮套了一块共用玻璃胶囊，那是独立于标题栏
    // 的另一层玻璃——真机采样胶囊内 (213,223,232) 比相邻栏
    // (199,213,224) 亮 Δ≈(+14,+10,+8)，像浮在栏上的一块亮斑。
    // 关掉共用背景后三钮直接落在标题栏玻璃上，与栏同一层材质；
    // 同构实测（天空蓝渐变底）胶囊区与相邻栏 Δ=0、深色底标题
    // 对比 8.82:1 与改前一致。只动背景层：图标、动作、灰染色
    // 一律不碰（系统在无胶囊时把按钮命中框放到 44×44 标准
    // 尺寸，字形落点与大小不变）。
    if (@available(iOS 26.0, *)) {
        minimizeButton.hidesSharedBackground = YES;
        self.maximizeButton.hidesSharedBackground = YES;
        closeButton.hidesSharedBackground = YES;
    }

    NSArray *barButtonItems = @[closeButton, self.maximizeButton, minimizeButton];
    if([NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"]) {
        // resize handle overlaps the close button, so put the buttons on the left
        self.navigationItem.leftBarButtonItems = barButtonItems;
    } else {
        self.navigationItem.rightBarButtonItems = barButtonItems;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self adjustNavigationBarButtonSpacingWithNegativeSpacing:-8.0 rightMargin:-4.0];
    });

    return self;
}

// 3.8.496（L15）：setupDecoratedView 里在 lcSharedDefaults 上注册了
// LCMultitaskBottomWindowBar 的 KVO 观察者；窗口关掉后 VC 随父级移除
// 而释放，观察者不拆，下次用户在设置页拨这个开关就会往已释放的观察
// 者发通知，直接闪退。dealloc 里拆掉（被观察的是单例 defaults，
// 一定比观察者活得久）。
- (void)dealloc {
    [self.czfBarColorTimer invalidate]; // czf885BarUnify
    [[NSNotificationCenter defaultCenter] removeObserver:self name:UIApplicationDidBecomeActiveNotification object:nil]; // czf894Smooth
    [NSUserDefaults.lcSharedDefaults removeObserver:self forKeyPath:@"LCMultitaskBottomWindowBar"];
    // 第一百五十六版（S-04）：显示链强引本 VC，拖动收尾必拆；
    // 这里兜底防泄漏（链在时 dealloc 本不会来，属双保险）。
    [self.czfResizeDisplayLink invalidate];
}

// MARK: - 窗口状态还原（CZF）
// 关窗/最大化切换/拖动结束时，把窗口的小窗尺寸、归一化位置
// 和全屏状态按 bundleId 存进 lcUserDefaults；下次打开这个
// App 时在 setupDecoratedView 里还原。设置页开关
// CZFRestoreWindowState（键不存在 = 开）控制。
- (BOOL)czfRestoreEnabled {
    NSUserDefaults *d = NSUserDefaults.lcUserDefaults;
    return [d objectForKey:@"CZFRestoreWindowState"] == nil || [d boolForKey:@"CZFRestoreWindowState"];
}

- (NSString *)czfWindowStateKey {
    return [NSString stringWithFormat:@"CZFWinState-%@", self.bundleId ?: self.dataUUID];
}

- (NSDictionary *)czfSavedWindowState {
    if (![self czfRestoreEnabled] || !self.bundleId) {
        return nil;
    }
    return [NSUserDefaults.lcUserDefaults dictionaryForKey:[self czfWindowStateKey]];
}

// 把存的归一化原点反算成实际 frame：必须用系统自己的约定
// （原点 = 归一化值 × maxFrame 尺寸，不加安全区原点偏移——
// updateOriginalFrame 存的时候就是这么存的，加了偏移反而错位）
- (CGRect)czfDenormalizedFrameForState:(NSDictionary *)state {
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
    if (CGRectIsEmpty(maxFrame)) {
        maxFrame = UIScreen.mainScreen.bounds;
    }
    CGFloat w = [state[@"w"] doubleValue];
    CGFloat h = [state[@"h"] doubleValue];
    CGFloat ox = [state[@"nx"] doubleValue] * maxFrame.size.width;
    CGFloat oy = [state[@"ny"] doubleValue] * maxFrame.size.height;
    // 夹回可见范围：换过方向/屏幕时别把窗口放飞
    CGRect winBounds = CGRectIsEmpty(self.view.window.bounds) ? UIScreen.mainScreen.bounds : self.view.window.bounds;
    ox = MAX(-w + 60, MIN(ox, winBounds.size.width - 60));
    oy = MAX(0, MIN(oy, winBounds.size.height - 60));
    return CGRectMake(ox, oy, w, h);
}

// 还原的真正落点：窗口建好之后，启动方（LCUtils）会把窗口
// 无条件摆到屏幕正中，setupDecoratedView 里设的 frame 当场被
// 覆盖——这就是前两版大小对、位置永远回正中的根因。改在
// App 初始化完成时再按存的状态摆一次（一次性），这时没人再动它
- (void)czfApplySavedWindowStateIfNeeded {
    if (self.czfRestoreApplied) {
        return;
    }
    self.czfRestoreApplied = YES;
    // 3.8.588（OPENMAX-1）：窗已是最大化（黑屏期间第二次点按提前拉满），
    // 还原不再把帧打回上次存的小窗位置；否则帧小、标志 YES 脱节，
    // 轮询见标志 YES 直接停表，窗永远卡小窗。
    if (self.isMaximized) {
        return;
    }
    NSDictionary *savedState = [self czfSavedWindowState];
    if (!savedState || [savedState[@"max"] boolValue]) {
        return;
    }
    CGFloat w = [savedState[@"w"] doubleValue];
    CGFloat h = [savedState[@"h"] doubleValue];
    if (w < 100 || h < 100) {
        return;
    }
    self.view.frame = [self czfDenormalizedFrameForState:savedState];
}

- (void)czfSaveWindowState {
    if (![self czfRestoreEnabled] || !self.bundleId) {
        return;
    }
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
    if (CGRectIsEmpty(maxFrame)) {
        return;
    }
    CGFloat nx, ny, w, h;
    if (self.isMaximized) {
        // 最大化时小窗的样子在 originalFrame 里（原点已归一化）
        nx = self.originalFrame.origin.x;
        ny = self.originalFrame.origin.y;
        w = self.originalFrame.size.width;
        h = self.originalFrame.size.height;
    } else {
        // 位置统一从 originalFrame 读：先让系统自己的
        // updateOriginalFrame 按它那套参照系（安全区内的
        // maxFrame）把当前帧刷进去，存取同一套算法，
        // 不再自己另算一套（上一版存时按 maxFrame 归一化、
        // 恢复时按整屏反算，参照系不一致，大小对位置偏）
        [self updateOriginalFrame];
        nx = self.originalFrame.origin.x;
        ny = self.originalFrame.origin.y;
        w = self.originalFrame.size.width;
        h = self.originalFrame.size.height;
    }
    if (w < 50 || h < 50) {
        return;
    }
    NSDictionary *state = @{@"nx": @(nx), @"ny": @(ny), @"w": @(w), @"h": @(h), @"max": @(self.isMaximized)};
    [NSUserDefaults.lcUserDefaults setObject:state forKey:[self czfWindowStateKey]];
}

- (void)setupDecoratedView {
    CGFloat navBarHeight = 44;
    BOOL isLandscape = UIInterfaceOrientationIsLandscape(UIApp.statusBarOrientation);
    CGRect frame = CGRectMake(0, 0, isLandscape ? 480 : 320, (isLandscape ? 320 : 480) + navBarHeight);
    CGPoint rootViewCenter = self.view.superview.center;
    frame.origin = CGPointMake(rootViewCenter.x - frame.size.width / 2, rootViewCenter.y - frame.size.height / 2);

    // 有上次关窗时存的窗口状态就还原它（取代默认居中尺寸）
    NSDictionary *savedState = [self czfSavedWindowState];
    BOOL restored = NO;
    if (savedState) {
        CGFloat sw = [savedState[@"w"] doubleValue];
        CGFloat sh = [savedState[@"h"] doubleValue];
        if (sw >= 100 && sh >= 100) {
            restored = YES;
            if (_isMaximized) {
                // 3.8.588（OPENMAX-2）：按大窗口启动，不把上次关窗的小窗状态打回来；
                // 小窗尺寸仍记进 originalFrame，以后还原小窗时位置才对；
                // 窗从建出来就是全屏，场景激活时还会再按最大化刷一遍。
                self.originalFrame = CGRectMake([savedState[@"nx"] doubleValue], [savedState[@"ny"] doubleValue], sw, sh);
                // 3.8.789：最大化帧与 updateMaximizedFrameWithSettings
                // 同口径——整窗拉满到顶，不再是安全区内缩帧（激活时
                // 还会按同一口径再刷一遍，这里先摆对免得首帧露带）。
                CGRect maxFrame = self.view.window.frame;
                if (!CGRectIsEmpty(maxFrame)) {
                    self.view.frame = maxFrame;
                }
            } else if ([savedState[@"max"] boolValue]) {
                _isMaximized = YES;
                self.originalFrame = CGRectMake([savedState[@"nx"] doubleValue], [savedState[@"ny"] doubleValue], sw, sh);
            } else {
                // 这里先摆一次（马上会被启动方的居中覆盖，真
                // 正生效的是初始化完成时 czfApplySavedWindowState
                // 的那一次，两边用同一个反算函数保持一致）
                frame = [self czfDenormalizedFrameForState:savedState];
                self.view.frame = frame;
            }
        }
    }

    if (!restored) {
        if(_isMaximized) {
            CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
            // save origin as normalized coordinates
            frame.origin.x /= maxFrame.size.width;
            frame.origin.y /= maxFrame.size.height;
            self.originalFrame = frame;
        } else {
            self.view.frame = frame;
        }
    }
    
    // Navigation bar
    UINavigationBar *navigationBar = [[UINavigationBar alloc] initWithFrame:CGRectMake(0, 0, self.view.frame.size.width, navBarHeight)];
    navigationBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    // 标题栏玻璃半透明（3.8.789，用户 2026-12-01 点单「实白丑」）：
    // 透明底 + 系统超薄材质模糊 + 白染色（浅 0.35 / 深 0.18，随
    // 外观动态），透出窗口背后的宿主壁纸。透光的前提：窗口根
    // 视图背景改透明（见下），内容区观感不变。
    // 本版（UI 合并版）：玻璃不再由栏的 appearance 渲染——
    // 用户 2026-12-05 真机截图量得状态条 rgb(196,215,232) 与
    // 标题栏 rgb(202,220,236) 不是一个色：条（UIVisualEffectView
    // +染色子层）与栏（appearance 合成）是两套渲染路径，
    // 3.8.792 在模拟器里调染色对到 Δ≤(4,2,0)，真机（iOS 26.0）
    // 仍差 Δ(6,5,4)。改法：条与栏共用一块玻璃背景
    // （czfSharedBarBackground，超薄材质 + 与原栏相同的
    // 0.35/0.18 染色，见下方构造），栏 appearance 只留全透
    // 明、栏本体只管标题与按钮。同一视图不存在路径差：同构
    // 实测（harness153）纯色底上条/栏采样 Δ≤(1,0,1)；渐变底
    // 上残差仅为两区背后壁纸本身的明暗差，非渲染差。
    UINavigationBarAppearance *czfBarAppearance = [[UINavigationBarAppearance alloc] init];
    [czfBarAppearance configureWithTransparentBackground];
    czfBarAppearance.backgroundColor = UIColor.clearColor;
    navigationBar.standardAppearance = czfBarAppearance;
    navigationBar.scrollEdgeAppearance = czfBarAppearance;
    navigationBar.translucent = YES;
    UINavigationItem *navigationItem = [[UINavigationItem alloc] initWithTitle:self.title];
    navigationBar.items = @[navigationItem];
    
    self.view.axis = UILayoutConstraintAxisVertical;
    // 3.8.789：根视图背景改透明，标题栏玻璃才透得出去（见上方
    // 标题栏注释）；内容区的实色兜底挪到内容容器上（见下）。
    self.view.backgroundColor = UIColor.clearColor;
    self.view.layer.cornerRadius = 10;
    self.view.layer.masksToBounds = YES;

    self.navigationBar = navigationBar;
    self.navigationItem = navigationBar.items.firstObject;
    // 3.8.789：条排在标题栏之前（栈内第一段）。为什么不用
    // 「把标题栏加高」：同构实测——独立 UINavigationBar（非导航
    // 控制器托管）不按自身安全区布局内容，栏加高到 106 后标题
    // 与按钮仍贴在栏顶（y≈4），正撞状态栏/灵动岛。故栏保持 44、
    // 内容落点一字不动，上面另加一截盖住状态栏区。
    // 本版（UI 合并版）：这一截改透明占位，只管高度与次序；玻
    // 璃由条+栏共用的背景（czfSharedBarBackground）一块渲染
    // （缘由见上方 appearance 处注释；3.8.792 给条单调染色
    // 0.40 的旧构造随之退役）。共用背景以普通子视图身份沉到
    // 栈底（不进 arranged 名单），约束钉条顶↔栏底；底部栏模
    // 式下条在顶、栏在底，改钉栏顶↔栏底（切换在
    // updateVerticalConstraints 里跟 bottomWindowBar 走）。
    // 纯占位：不接手势（userInteractionEnabled=NO）。
    UIView *czfStrip = [[UIView alloc] init];
    czfStrip.backgroundColor = UIColor.clearColor;
    czfStrip.userInteractionEnabled = NO;
    czfStrip.hidden = YES;
    self.czfStripSpacer = czfStrip;
    self.czfStripHeightConstraint = [czfStrip.heightAnchor constraintEqualToConstant:0];
    self.czfStripHeightConstraint.active = YES;
    UIVisualEffectView *czfBarBg = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial]];
    UIView *czfBarBgTint = [[UIView alloc] initWithFrame:czfBarBg.bounds];
    czfBarBgTint.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    czfBarBgTint.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor * _Nonnull(UITraitCollection * _Nonnull traitCollection) {
        return traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithWhite:1.0 alpha:0.18]
            : [UIColor colorWithWhite:1.0 alpha:0.35];
    }];
    [czfBarBg.contentView addSubview:czfBarBgTint];
    self.czfBarBgTintView = czfBarBgTint; // czf885BarUnify
    czfBarBg.userInteractionEnabled = NO;
    czfBarBg.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view insertSubview:czfBarBg atIndex:0];
    self.czfSharedBarBackground = czfBarBg;
    self.czfBgTopToStripConstraint = [czfBarBg.topAnchor constraintEqualToAnchor:czfStrip.topAnchor];
    self.czfBgTopToBarConstraint = [czfBarBg.topAnchor constraintEqualToAnchor:navigationBar.topAnchor];
    [self.view addArrangedSubview:czfStrip];
    if (!self.navigationBar.superview) {
        [self.view addArrangedSubview:self.navigationBar];
    }
    // 第一百五十五版闪退修复（3.8.840 真机实报：多任务打开任
    // 何 App 即崩，Unable to activate constraint with anchors
    // <UIVisualEffectView.bottom> and <UINavigationBar.bottom>
    // because they have no common ancestor）：UI 合并版原把共用
    // 玻璃的约束激活写在条与栏进栈之前——激活那一刻栏还只是
    // 个局部变量、条也没进层级，底锚（对栏）与顶锚（对条）两
    // 条约束都没有共同祖先，激活即抛异常；harness153 是 Swift
    // 复刻、构造次序与真源不同，没复现这条时序。修法只挪激活
    // 点：约束照旧在此创建，激活移到条与栏都已 addArranged-
    // Subview 进 self.view 之后——此刻三者共同祖先同为
    // self.view，整组约束（左右对根视图、底对栏、顶对条）全
    // 部成立。约束集合、初始激活集（顶对条开、顶对栏关）与
    // 几何一字不变；updateVerticalConstraints 里的 .active 切
    // 换发生在层级成立之后（removeArrangedSubview 不出层级），
    // 两种模式同理安全，不动。
    [NSLayoutConstraint activateConstraints:@[
        [czfBarBg.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [czfBarBg.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [czfBarBg.bottomAnchor constraintEqualToAnchor:navigationBar.bottomAnchor],
        self.czfBgTopToBarConstraint,
    ]];
    
    CGRect contentFrame = CGRectMake(0, 0, self.view.frame.size.width, self.view.frame.size.height - navBarHeight);
    UIView *fixedPositionContentView = [[UIView alloc] initWithFrame:contentFrame];
    // 3.8.807：内容容器底色改回透明（撤 3.8.789 的实色兜底）——
    // 一变量验证 Mori 全白：定序断言有盲区（客视图晚挂接时静默
    // 返回），客视图落到不透明容器之下即被盖成纯白；改回透明后
    // 层序翻转也看得见。定序逻辑与断言本身不动。
    fixedPositionContentView.backgroundColor = UIColor.clearColor;
    self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    if([NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"]) {
        [self.view insertArrangedSubview:fixedPositionContentView atIndex:0];
    } else {
        [self.view addArrangedSubview:fixedPositionContentView];
    }
    [self.view sendSubviewToBack:fixedPositionContentView];
    
    self.contentView = [[UIView alloc] initWithFrame:contentFrame];
    self.contentView.layer.anchorPoint = self.contentView.layer.position = CGPointMake(0, 0);
    self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [fixedPositionContentView addSubview:self.contentView];
    
    UIPanGestureRecognizer *moveGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(moveWindow:)];
    moveGesture.minimumNumberOfTouches = 1;
    moveGesture.maximumNumberOfTouches = 1;
    [self.navigationBar addGestureRecognizer:moveGesture];

    // 双击标题栏切换最大化/还原（maximizeWindow 本身就是切换式）
    UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(czfTitleBarDoubleTap)];
    doubleTap.numberOfTapsRequired = 2;
    // P0 标题栏修法（3.8.673 修订，诊断 b）：双击识别器默认
    // delaysTouchesEnded=YES（手指抬起的 ended 触摸先扣住，等双击
    // 判定完才决定给不给按钮）且 cancelsTouchesInView=YES（一旦
    // 认出双击就取消已递送的按钮触摸）；两项都置 NO 后按钮的
    // touchesEnded 立即送达、双击认出也不取消按钮触摸，而识别器
    // 自身仍正常收触摸、双击照样触发 czfTitleBarDoubleTap →
    // maximizeWindow，功能保留。按钮恢复即定罪 2678208e，不恢复
    // 则下一步查窗口 frame/层级。
    doubleTap.delaysTouchesEnded = NO;
    doubleTap.cancelsTouchesInView = NO;
    [self.navigationBar addGestureRecognizer:doubleTap];

    // Resize handle (idea stolen from Notes debugging window)
    UIPanGestureRecognizer *resizeGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(resizeWindow:)];
    resizeGesture.minimumNumberOfTouches = 1;
    resizeGesture.maximumNumberOfTouches = 1;
    self.resizeHandle = [[ResizeHandleView alloc] initWithFrame:CGRectMake(self.view.frame.size.width - navBarHeight, self.view.frame.size.height - navBarHeight, navBarHeight, navBarHeight)];
    self.resizeHandle.alpha = _isMaximized ? 0.0 : 1.0;
    [self.resizeHandle addGestureRecognizer:resizeGesture];
    [self.view addSubview:self.resizeHandle];

    // 浮动窗口三钮胶囊（藏栏时才显，见 updateVerticalConstraints）：
    // 像截图顶栏右端 minus / expand / xmark，玻璃底、44pt 命中区。
    {
        // czf902TopBar: 44pt大钮深色大胶囊压客顶行太丑(901真机),
        // 改36pt小紧凑液态玻璃, iOS26原生UIGlassEffect可交互,
        // 低版本超薄材质回落; 染色跟采样客顶色(见czfApply)。
        UIVisualEffect *pillEffect;
        if (@available(iOS 26.0, *)) {
            UIGlassEffect *glass = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
            glass.interactive = YES;
            pillEffect = glass;
        } else {
            pillEffect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
        }
        UIVisualEffectView *pill = [[UIVisualEffectView alloc] initWithEffect:pillEffect];
        pill.layer.cornerRadius = 18;
        pill.layer.masksToBounds = YES;
        pill.hidden = YES;
        pill.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *pillTint = [[UIView alloc] init];
        pillTint.userInteractionEnabled = NO;
        pillTint.translatesAutoresizingMaskIntoConstraints = NO;
        [pill.contentView addSubview:pillTint];
        [NSLayoutConstraint activateConstraints:@[
            [pillTint.leadingAnchor constraintEqualToAnchor:pill.contentView.leadingAnchor],
            [pillTint.trailingAnchor constraintEqualToAnchor:pill.contentView.trailingAnchor],
            [pillTint.topAnchor constraintEqualToAnchor:pill.contentView.topAnchor],
            [pillTint.bottomAnchor constraintEqualToAnchor:pill.contentView.bottomAnchor],
        ]];
        self.czfFloatingTintView = pillTint;
        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.spacing = 0;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        NSArray<NSArray *> *defs = @[
            @[@"minus.circle", @"最小化", NSStringFromSelector(@selector(minimizeWindow))],
            @[@"arrow.down.right.and.arrow.up.left.circle", @"还原窗口", NSStringFromSelector(@selector(maximizeWindow))],
            @[@"xmark.circle", @"关闭窗口", NSStringFromSelector(@selector(closeWindow))],
        ];
        NSMutableArray<UIButton *> *pillButtons = [NSMutableArray array];
        for (NSArray *def in defs) {
            UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
            UIImage *img = [[UIImage systemImageNamed:def[0]] imageWithConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium]];
            [b setImage:img forState:UIControlStateNormal];
            b.tintColor = [UIColor labelColor];
            b.accessibilityLabel = def[1];
            [b addTarget:self action:NSSelectorFromString(def[2]) forControlEvents:UIControlEventTouchUpInside];
            [b.widthAnchor constraintEqualToConstant:36].active = YES;
            [b.heightAnchor constraintEqualToConstant:36].active = YES;
            [row addArrangedSubview:b];
            [pillButtons addObject:b];
        }
        self.czfFloatingButtons = pillButtons;
        [pill.contentView addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.leadingAnchor constraintEqualToAnchor:pill.contentView.leadingAnchor constant:3],
            [row.trailingAnchor constraintEqualToAnchor:pill.contentView.trailingAnchor constant:-3],
            [row.topAnchor constraintEqualToAnchor:pill.contentView.topAnchor],
            [row.bottomAnchor constraintEqualToAnchor:pill.contentView.bottomAnchor],
        ]];
        [self.view addSubview:pill];
        [NSLayoutConstraint activateConstraints:@[
            [pill.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:4],
            [pill.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8],
        ]];
        self.czfFloatingWindowControls = pill;
    }

    // 点按置顶（用户定 2026-10-25）：几个小窗口叠在一起时，点哪个
    // 窗口露出的边角就把哪个顶到最上、不被压住。原来 touchesBegan
    // 那条路收不到游客内容（passthrough view）的触摸——触摸直接
    // 进了游客场景；改走手势识别器：识别器挂在容器视图上，游客
    // 内容的触摸也会经过它；只观察不拦截（cancelsTouchesInView=NO），
    // 不改窗口大小和状态，只调层级。标题栏双击最大化不受影响
    // （单击置顶是空操作级，不等双击判定）。
    UITapGestureRecognizer *raiseTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(czfRaiseWindowOnTap)];
    raiseTap.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:raiseTap];
    
    self.view.layer.borderWidth = _isMaximized ? 0.0 : 1.0;
    self.view.layer.borderColor = UIColor.secondarySystemBackgroundColor.CGColor;
    
    [self addChildViewController:_appSceneVC];
    [self.view insertSubview:_appSceneVC.view atIndex:0];
    _appSceneVC.view.translatesAutoresizingMaskIntoConstraints = NO;
    
    [self updateVerticalConstraints];
    [NSLayoutConstraint activateConstraints:@[
        [_appSceneVC.view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_appSceneVC.view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];
    // 3.8.794（第一百二十版）：层级显式定序——客视图必须在内容
    // 容器之上（见下方 czfAssertGuestViewAboveContentContainer
    // 注释）；setup 的权威位置在此，运行时重排后在 KVO 处理里
    // 再重申一次。
    [self czfAssertGuestViewAboveContentContainer];
    
    
    NSUserDefaults *defaults = NSUserDefaults.lcSharedDefaults;

    [defaults addObserver:self forKeyPath:@"LCMultitaskBottomWindowBar" options:NSKeyValueObservingOptionNew context:NULL];
    // czf888StatusDrawer: 宿主滚动/客窗拖动的抽屉通知都到这里。
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(czfStatusBarDrawerNote:) name:@"CZFStatusBarDrawer" object:nil];
    // czf894Smooth: 采样稳定即停，回前台续采一轮（见
    // czfSampleGuestTopColor 稳定计数）。
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(czfBarColorResume) name:UIApplicationDidBecomeActiveNotification object:nil];
    // czf891Smooth: 首采延后 0.7s 避打开动画；前 6 采 1.2s，
    // 之后拉长到 6s，稳定 3 采停（czf894Smooth）。
    [self czfStartBarColorTimer];
    [self updateOriginalFrame];
}

// 3.8.794（第一百二十版）：白屏层级定序——客场景视图必须在内容
// 容器（fixedPositionContentView，3.8.789 起自带 systemBackground
// 实色兜底）之上：容器是不透明的，客视图一旦落到它下面，窗口主
// 体就是一片白（用户 2026-12-02 09:51 真机实报：多任务开 App 一
// 片白）。此前这条层级只靠 UIStackView 内部重排兜底：setup 里容
// 器先 sendSubviewToBack、客视图后 insertSubview:atIndex:0（最
// 底层），平时渲染正常全凭栈视图归位 arranged 子视图时的相对
// 次序；底部栏开关的 KVO 处理在运行时重加 arranged 子视图（栏
// 与玻璃条），次序可被翻转，代码里没有任何一处把这条层级写
// 死。这里在权威位置显式重申：setup 末尾一次、KVO 重排后再一
// 次。用 insertSubview:aboveSubview: 只把客视图提到容器正上
// 方——标题栏、玻璃条、缩放手柄、加载遮罩原本都在容器之上，
// 改后仍在客视图之上，层级关系与此前正常时逐一相同；容器兜底
// 色、窗口几何（3.8.789）、标题栏三钮（3.8.792）一律不动。已
// 在正确位置时是原地重插、无副作用。
- (void)czfAssertGuestViewAboveContentContainer {
    UIView *container = self.contentView.superview;
    UIView *guestView = _appSceneVC.view;
    if (!container || !guestView || guestView.superview != self.view) {
        return;
    }
    [self.view insertSubview:guestView aboveSubview:container];
}


// Stolen from UIKitester
- (UIView *)scaleSliderViewWithTitle:(NSString *)title min:(CGFloat)minValue max:(CGFloat)maxValue value:(CGFloat)initialValue stepInterval:(CGFloat)step {
    UIView *containerView = [[UIView alloc] init];
    containerView.translatesAutoresizingMaskIntoConstraints = NO;
    containerView.exclusiveTouch = YES;

    UIStackView *stackView = [[UIStackView alloc] init];
    stackView.axis = UILayoutConstraintAxisVertical;
    stackView.spacing = 0.0;
    stackView.translatesAutoresizingMaskIntoConstraints = NO;
    [containerView addSubview:stackView];
    
    [NSLayoutConstraint activateConstraints:@[
        [stackView.topAnchor constraintEqualToAnchor:containerView.topAnchor constant:10.0],
        [stackView.bottomAnchor constraintEqualToAnchor:containerView.bottomAnchor constant:-8.0],
        [stackView.leadingAnchor constraintEqualToAnchor:containerView.leadingAnchor constant:16.0],
        [stackView.trailingAnchor constraintEqualToAnchor:containerView.trailingAnchor constant:-16.0]
    ]];
    
    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = [UIFont boldSystemFontOfSize:12.0];
    [stackView addArrangedSubview:label];
    
    _UIPrototypingMenuSlider *slider = [[_UIPrototypingMenuSlider alloc] init];
    slider.minimumValue = minValue;
    slider.maximumValue = maxValue;
    slider.value = initialValue;
    slider.stepSize = step;
    
    NSLayoutConstraint *sliderHeight = [slider.heightAnchor constraintEqualToConstant:40.0];
    sliderHeight.active = YES;
    
    [stackView addArrangedSubview:slider];
    
    [slider addTarget:self action:@selector(scaleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    
    return containerView;
}

- (void)scaleSliderChanged:(_UIPrototypingMenuSlider *)slider {
    self.scaleRatio = slider.value;
    self.appSceneVC.scaleRatio = _scaleRatio;
    if(self.appSceneVC.usesHostingControllerAPI) {
        self.appSceneVC.contentView.transform = CGAffineTransformMakeScale(_scaleRatio, _scaleRatio);
    } else {
        self.appSceneVC.contentView.layer.sublayerTransform = CATransform3DMakeScale(_scaleRatio, _scaleRatio, 1.0);
    }
    __weak typeof(self) weakSelf = self;
    [self.appSceneVC updateFrameWithSettingsBlock:^(UIMutableApplicationSceneSettings *settings) {
        if(weakSelf.isMaximized) {
            [weakSelf updateMaximizedSafeAreaWithSettings:settings];
        } else {
            // it seems some apps don't honor these settings so we don't cover the top of the app
            settings.peripheryInsets = UIEdgeInsetsZero;
            settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
        }
    }];
}

// 收键盘（宿主侧，三个层次缺一不可，上一轮只做了其中
// 半层才没生效）：
// 1) 本视图 + 游客场景视图 endEditing：宿主侧能摸到的
//    响应者链就这两处，单做本视图没用——游客内容不在本
//    视图的响应者链里；
// 2) sendAction resignFirstResponder：键盘焦点在 iOS 18+
//    托管场景下由宿主的事件转交组件（见 AppSceneViewController
//    的事件转交注释）代理，第一响应者实际挂在宿主进程，
//    向空目标发 resign 才能摸到它；只靠游客进程内 endEditing
//    摸不到这一层；
// 3) Darwin 信号：新游客（TweakLoader 含全局信号观察者）
//    收到后在自己进程内 endEditing；老游客（v184 前启动、
//    TweakLoader 里没新观察者）和禁注入 App（TweakLoader
//    的 constructor 直接 return，见 TweakLoader.m）收不到
//    信号，只能靠上面两层宿主侧收——所以信号只是补刀，
//    不能是唯一手段。
// 信号名改发全局 czf.window.minimize，不再只发按 bid 的：
// 上一轮按 self.bundleId 发，但这个 bundleId 来自启动时
// UserDefaults 的 selected，实际是相对包路径（如 Muse.app
// 这类文件夹名，见 LCUtils 的 launchMultitaskGuestApp 与
// LCAppModel 的 selected 赋值），而游客观察者按
// mainBundle.bundleIdentifier（真实 CFBundleIdentifier）
// 订阅，两边名字永远对不上，信号发了等于没发。全局名不
// 依赖 bid：每个游客只收自己窗口的键盘，没键盘的游客
// endEditing 是空操作，不会误伤别的 App；旧按 bid 的名
// 字也一并发出，兼容其它可能在听它的旧实现。
// 调用方都在主线程（按钮动作、Dock 的 main async），不
// 在这里再切线程。
- (void)czfDismissKeyboard {
    [self.view endEditing:YES];
    if (self.appSceneVC.view) {
        [self.appSceneVC.view endEditing:YES];
    }
    [[UIApplication sharedApplication] sendAction:@selector(resignFirstResponder) to:nil from:nil forEvent:nil];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge CFStringRef)@"czf.window.minimize", NULL, NULL, YES);
    if (self.bundleId.length > 0) {
        NSString *minimizeName = [NSString stringWithFormat:@"czf.window.minimize.%@", self.bundleId];
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge CFStringRef)minimizeName, NULL, NULL, YES);
    }
}

// 最小化省电（CZF）：开关在多任务设置页，键 CZFMinPowerSavingEnabled，
// 键不存在 = 开（跟 CZFRestoreWindowState 同款读法）。关了 = 保持旧行为，
// 最小化只藏视图、场景仍是前台。
- (BOOL)czfMinPowerSavingEnabled {
    NSUserDefaults *d = NSUserDefaults.lcSharedDefaults;
    return [d objectForKey:@"CZFMinPowerSavingEnabled"] == nil || [d boolForKey:@"CZFMinPowerSavingEnabled"];
}

- (void)czfApplyMinimizedForeground {
    BOOL background = self.czfMinimized && [self czfMinPowerSavingEnabled];
    [self.appSceneVC czfSetSceneForeground:!background];
}

// 窗口被叫回台前时调：清最小化标记、恢复前台。只由 Swift 侧
// animateViewAppearance（带取消隐藏的恢复路）调，不由单纯调层级的
// bringViewToFront 调——后者不取消隐藏，调了会让藏着的窗口也变前台。
- (void)czfRestoreFromMinimize {
    // C5：恢复接管最终态——进行中的最小化动画若被这次恢复
    // 打断，它的 completion 凭序号认出自己已过时、不再落态。
    self.czfWindowAnimSeq++;
    self.czfMinimized = NO;
    [self czfApplyMinimizedForeground];
    // 第一百四十五版：窗口被叫回台前，外观链一并亲手送达
    // 出现（见 czfDriveAppearance:reason: 处注释）。
    [self czfDriveAppearance:YES reason:@"restore"];
}

// 第一百四十五版 Mori 全白：宿主侧手动外观驱动（v144 报告
// 的备选正式启用，与 v144 的根 VC 视图内挂载并存）。v144
// 把 windowHostingView 挂回 rootVC.view 本体后，823 真机
// 全屏 Mori 仍白、本场尾巴未回收——分支 A（外观转发链仍
// 有断点、客侧 act 仍 0）与分支 B（act 已 1、缺 App 级激
// 活一环）都还活着；本版不再等数据：在多任务窗口显示/回
// 前台的既有点位，对 Decorated→AppSceneViewController→
// hosting 控制器 sceneViewController 整条链手动配平驱动
// begin/endAppearanceTransition，把「出场」从指望容纳链自
// 发转发、改成我们亲手送达。sceneViewController 的出场正
// 是 _UISceneHostingController 进入激活同步的开关——它若
// 收到 viewDidAppear，激活 transition 就有源头；若它收到
// 了仍不激活，分支 A 即被证伪、客侧新探针（act/appState/
// guestDidActive/guestRootAppear）会把分支 B 的缺口点名。
//
// 配平纪律（硬要求）：每个 VC 的已驱动状态用关联对象自
// 记（kCZFAppearanceDrivenKey）；begin 按父→子序、end 按
// 子→父序，在同一次调用内成对完成，绝不留半截转换；目
// 标状态与已记状态相同的 VC 跳过，整链都在目标状态时只
// 记一行 hostAppearDriveSkip（重复 begin/无 begin 的 end
// 一律不发）。animated:NO——同步落定，不与窗口自身的显
// 隐动画抢时序。
//
// 门控：驱动出现须同时满足——未最小化（czfMinimized 为
// NO）、不在 PiP（appSceneVC.shouldIgnoreSceneUpdates 为
// NO）、宿主 App 自身处于 Active（宿主退后台时外观语义
// 跟随系统、不自作主张；回前台后窗口经既有带回路再驱动）。
// 驱动消失不设这些门：它只是把此前 begin 过的转换配平收
// 尾，最小化/关窗时照常执行。PiP 最小化（minimizeWindow-
// PiP）不驱动消失：内容仍在画中画里呈现、场景须保持活
// 跃（与 shouldIgnoreSceneUpdates 同语义），PiP 停后内容
// 回窗、链状态仍是已出现，不需补驱动。legacy 路（uses-
// HostingControllerAPI=NO）没有 sceneViewController、本
// 就不经 hosting 激活同步，整法跳过记一行；经典路与原生
// 窗口模式不经 Decorated，不受影响。
- (BOOL)czfAppearanceDrivenStateOf:(UIViewController *)vc {
    NSNumber *state = objc_getAssociatedObject(vc, &kCZFAppearanceDrivenKey);
    return state ? [state boolValue] : NO;
}

- (void)czfDriveAppearance:(BOOL)appearing reason:(NSString *)reason {
    if (!self.appSceneVC || !self.appSceneVC.usesHostingControllerAPI) {
        return;
    }
    if (appearing) {
        if (self.czfMinimized) {
            return;
        }
        if (self.appSceneVC.shouldIgnoreSceneUpdates) {
            return;
        }
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
            return;
        }
    }
    NSMutableArray<UIViewController *> *chain = [NSMutableArray array];
    [chain addObject:self];
    [chain addObject:self.appSceneVC];
    UIViewController *sceneVC = nil;
    if (@available(iOS 17.0, *)) {
        sceneVC = self.appSceneVC.hostingController.sceneViewController;
    }
    if (sceneVC) {
        [chain addObject:sceneVC];
    }
    NSMutableArray<UIViewController *> *todo = [NSMutableArray array];
    for (UIViewController *vc in chain) {
        if ([self czfAppearanceDrivenStateOf:vc] != appearing) {
            [todo addObject:vc];
        }
    }
    if (todo.count == 0) {
        if (appearing && sceneVC) {
            self.czfAppearanceChainComplete = YES;
        }
        return;
    }
    for (UIViewController *vc in todo) {
        [vc beginAppearanceTransition:appearing animated:NO];
    }
    for (UIViewController *vc in [todo reverseObjectEnumerator]) {
        [vc endAppearanceTransition];
    }
    for (UIViewController *vc in todo) {
        objc_setAssociatedObject(vc, &kCZFAppearanceDrivenKey, @(appearing), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!appearing) {
        self.czfAppearanceChainComplete = NO;
    } else if (sceneVC) {
        BOOL complete = YES;
        for (UIViewController *vc in chain) {
            if (![self czfAppearanceDrivenStateOf:vc]) {
                complete = NO;
                break;
            }
        }
        self.czfAppearanceChainComplete = complete;
    }
}

// 3.8.708 诊断：记 maximize/minimize/close 的调用方（只观察，不改行为）。
// [NSThread callStackSymbols] 的帧含模块名与方法名；只取含
// LiveContainer 的帧、每帧截到 120 字以内、最多 4 帧。标题栏按钮走
// UIKit sendAction（栈里无 Swift 调用方），面板行/带回路走 Swift
// 调用链，双击走 czfTitleBarDoubleTap——三者栈形不同，可直接区分。
- (NSString *)czfTitleBarCallerStack {
    NSArray<NSString *> *symbols = [NSThread callStackSymbols];
    NSMutableArray<NSString *> *frames = [NSMutableArray array];
    for (NSString *s in symbols) {
        if (![s containsString:@"LiveContainer"]) continue;
        NSString *t = s;
        if (t.length > 120) t = [t substringToIndex:120];
        [frames addObject:t];
        if (frames.count >= 4) break;
    }
    return [frames componentsJoinedByString:@" || "];
}

- (void)closeWindow {
    // P0 标题栏修法（3.8.673）诊断：动作入口只打一句，确认按钮
    // 点按是否走到动作（两标志位是 ↗ 卡住的鉴别项）。
    NSLog(@"[CZF-TitleBar] closeWindow maxAnim=%d pipAnim=%d", (int)self.czfMaximizeAnimating, (int)self.czfPiPMinimizeAnimating);
    // P0 hitTest 诊断（3.8.676）：同一句再写进文件日志
    //（NSLog 应用内拿不到，文件日志是判据）。
    [CZFHitTestLog czfHitTestLogLine:[NSString stringWithFormat:@"[CZF-TitleBar] closeWindow maxAnim=%d pipAnim=%d caller=%@", (int)self.czfMaximizeAnimating, (int)self.czfPiPMinimizeAnimating, [self czfTitleBarCallerStack]]];
    self.czfMinimized = NO;
    // 关窗前记下窗口状态，下次打开还原（用户要的核心点）
    [self czfDismissKeyboard];
    // 第一百四十五版：拆窗前把外观链反向配平驱动消失，与
    // 出现侧成对收尾（见 czfDriveAppearance:reason: 处注释）。
    [self czfDriveAppearance:NO reason:@"close"];
    [self czfSaveWindowState];
    _isAppTerminationRequested = true;
    if([_appSceneVC isAppRunning]) {
        [_appSceneVC terminate];
    } else {
        [self appSceneVCAppDidExit:self.appSceneVC];
    }
}

- (void)minimizeWindow {
    // P0 标题栏修法（3.8.673）诊断：动作入口只打一句（放守卫之前，
    // 藏着的窗口被误点也能留痕）。
    NSLog(@"[CZF-TitleBar] minimizeWindow hidden=%d maxAnim=%d pipAnim=%d", (int)self.view.hidden, (int)self.czfMaximizeAnimating, (int)self.czfPiPMinimizeAnimating);
    // P0 hitTest 诊断（3.8.676）：同一句再写进文件日志。
    [CZFHitTestLog czfHitTestLogLine:[NSString stringWithFormat:@"[CZF-TitleBar] minimizeWindow hidden=%d maxAnim=%d pipAnim=%d caller=%@", (int)self.view.hidden, (int)self.czfMaximizeAnimating, (int)self.czfPiPMinimizeAnimating, [self czfTitleBarCallerStack]]];
    if (self.view.hidden) return;
    // 最小化先收键盘：只藏窗口视图收不掉键盘——键盘窗口
    // 不随本视图隐藏而消失，游客切最小化后键盘会继续盖在
    // 宿主界面上。动画开始前就收，键盘边收边淡出，不用等
    // 0.3 秒动画跑完；具体分层见 czfDismissKeyboard 注释。
    // 注意：本函数是所有“窗口消失、宿主界面露出来”的必经
    // 之路——快捷栏最小化全部（MultitaskDockManager 的
    // minimizeAllWindows）、面板的最小化打开、LCMaxOneAppOnStage
    // 的自动最小化都调它；视频里从全屏游客回宿主 App 页
    // 也是点标题栏的最小化按钮走这里，没有别的路能把宿
    // 主页顶到全屏游客前面（顶层切换只会把游客窗口带到
    // 前面，见 MultitaskDockManager 的 bringMultitaskViewToFront）。
    [self czfDismissKeyboard];
    // C5：记下本次最小化动画的序号；completion 里只认最新
    // 序号——被更新的最小化/恢复打断的旧动画不再落态。
    NSInteger czfMinAnimSeq = ++self.czfWindowAnimSeq;
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.alpha = 0;
        self.view.transform = CGAffineTransformMakeScale(0.1, 0.1);
    } completion:^(BOOL finished) {
        if (czfMinAnimSeq != self.czfWindowAnimSeq) return;
        // C5：中断也落确定态——原来 !finished 直接 return，
        // 视图会停在 alpha=0/scale=0.1 却未 hidden、未最小化、
        // 场景仍前台（看着像窗口没了，实际还在前台占位）。
        // finished 仅用于区分是否跑完，不再决定落不落态。
        (void)finished;
        self.view.hidden = YES;
        self.view.transform = CGAffineTransformIdentity;
        [self.view.superview sendSubviewToBack:self.view];
        // 最小化完成才进后台：动画中途改会跟动画抢场景状态。
        // PiP 不走这里（minimizeWindowPiP 另有路），画中画不受影响。
        self.czfMinimized = YES;
        [self czfApplyMinimizedForeground];
        // 第一百四十五版：窗口藏妥，外观链反向配平驱动消失
        //（与出现侧成对，见 czfDriveAppearance:reason: 处
        // 注释；驱动消失不设最小化/PiP 门，它只收尾）。
        [self czfDriveAppearance:NO reason:@"minimize"];
        // 最小化自动关定时器只在有最小化窗口时跑：这里是
        // 所有最小化的必经之路，完成后把定时器踢起来；
        // start 本身幂等，Swift 侧再调也不会叠加。
        [[MultitaskDockManager shared] czfKickMinAutoCloseTimer];
    }];
}

- (void)minimizeWindowPiP {
    // PiP 也一样收键盘：上一轮这条路完全没动，画中画
    // 起来后键盘同样会盖在宿主界面上；PiP 视频本身不受
    // resign 影响（只收第一响应者，不改场景前后台）。
    [self czfDismissKeyboard];
    // 3.8.900（L568-11）：PiP 最小化 0.3 秒淡出中途停 PiP，
    // 窗口直接消失——minimizeWindowPiP 的 completion 原来
    // 无条件置 hidden=YES，不认序号（普通最小化那路 L564-2
    // 已加 C5 序号，这里漏了）。WillStart 调它淡出，0.3 秒
    // 内用户再点 PiP 按钮（WillStop → unminimizeWindowPiP，
    // hidden=NO/alpha=1）或启动失败（L565-4 → 同款恢复），
    // 旧 completion 到点仍把 hidden 置 YES：浮窗没了、窗口
    // 也没了，坞里点回是空窗（内容还在，只是 hidden）。
    // 与 minimizeWindow 同款：淡出记序号、completion 只认
    // 最新序号；unminimize 先加序号作废在途淡出。
    NSInteger czfPiPMinAnimSeq = ++self.czfWindowAnimSeq;
    // 3.8.900（L582-B1）：淡出开始即置位，maximizeWindow
    // 在淡出跑完前凭它拦住（见 maximizeWindow 守卫注释）。
    self.czfPiPMinimizeAnimating = YES;
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.alpha = 0;
    } completion:^(BOOL finished) {
        // 3.8.900（L582-B1）：淡出结束（不论序号新旧）都清
        // 进行中标志——被作废的旧淡出不再拥有窗口状态，标志
        // 不能赖着不走，否则此后最大化永远被拦。
        self.czfPiPMinimizeAnimating = NO;
        if (czfPiPMinAnimSeq != self.czfWindowAnimSeq) return;
        self.view.hidden = YES;
    }];
}

- (void)unminimizeWindowPiP {
    // 3.8.900（L579-B1）：PiP 淡出 0.3 秒内点了最小化时别再把
    // 窗口露出来——minimizeWindow 在淡出中途（hidden 还没置位）
    // 照常跑完、czfMinimized 已置 YES、场景已进后台；WillStop/
    // 启动失败再调这里取消隐藏，窗口会以“最小化标记还在、场景
    // 仍后台”的状态露出来：画面定在最后一帧、客 App 不响应，
    // 只能再最小化一次+叫回才恢复。最小化优先，留在藏着的状态；
    // 叫回路（animateViewAppearance 先调 czfRestoreFromMinimize
    // 清标志）不受影响。注意：这里直接 return、不加序号——加序
    // 号会作废在途最小化动画的 completion（它才负责落
    // hidden=YES），窗会卡在 alpha=0 不藏不显。
    // 3.8.900（L582-B1）：恢复即清淡出进行中标志——窗口
    // 已决定露出来，淡出不再拥有它；放 czfMinimized 守卫
    // 之前，最小化优先那路也清（在途淡出 completion 届时
    // 已是旧序号，同样清，双重保险不冲突）。
    self.czfPiPMinimizeAnimating = NO;
    if (self.czfMinimized) return;
    // 3.8.900（L568-11）：恢复先作废在途的 PiP 淡出（见
    // 上面注释）——不加这一行，completion 仍认旧序号，
    // 到点把刚恢复的窗口重新藏起来。
    self.czfWindowAnimSeq++;
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.hidden = NO;
        self.view.alpha = 1;
    } completion:nil];
}

- (void)maximizeWindow {
    // P0 标题栏修法（3.8.673）诊断：动作入口只打一句。
    NSLog(@"[CZF-TitleBar] maximizeWindow max=%d maxAnim=%d pipAnim=%d", (int)self.isMaximized, (int)self.czfMaximizeAnimating, (int)self.czfPiPMinimizeAnimating);
    // P0 hitTest 诊断（3.8.676）：同一句再写进文件日志。
    [CZFHitTestLog czfHitTestLogLine:[NSString stringWithFormat:@"[CZF-TitleBar] maximizeWindow max=%d maxAnim=%d pipAnim=%d caller=%@", (int)self.isMaximized, (int)self.czfMaximizeAnimating, (int)self.czfPiPMinimizeAnimating, [self czfTitleBarCallerStack]]];
    // C1：重入守卫——还原 0.3 秒动画内标志还没落位时再调，
    // 旧代码会按旧标志再走一次还原、两套动画同改 frame；
    // 现在进行中直接返回，程序化切换（unmaximizeWindow）
    // 也因此不会二次动画。
    if (self.czfMaximizeAnimating) return;
    // 3.8.900（L582-B1）：PiP 淡出 0.3 秒内不最大化——WillStart
    // 已把 hosting 路的 contentView 挪进 PiP、置
    // shouldIgnoreSceneUpdates=YES（PiPManager.m:135-156），
    // 此时最大化：先 bump 序号作废淡出 completion（hidden=YES
    // 永不落位），动画块又把 alpha 写回 1，窗口重新露出来、
    // 内容区却是空的（contentView 还在 PiP 里），直到 PiP 停掉、
    // DidStop 把 contentView 插回才恢复；更糟的是最大化分支
    // 的满屏帧走 updateSettingsWithBlock、而它正被
    // shouldIgnoreSceneUpdates 拦住，帧仍是小窗尺寸、
    // isMaximized 却已同步置 YES——帧与标志脱节（还原分支
    // 是帧与标志同步回小窗、内容同样空）。isPiP 守卫拦不住
    // 这 0.3 秒：WillStart 是“about to start”，
    // isPictureInPictureActive 此时仍是 NO（“currently
    // displayed”要到 DidStart 才 YES），淡出全程它都不可靠；
    // 改认自家标志——minimizeWindowPiP 唯一调用方就是 WillStart，
    // 淡出开始即置位、completion 与 unminimize 负责清。0.3 秒
    // 后淡出跑完再点，正常最大化；与 L579-4 的最小化优先同款：
    // 进行中的动作赢，后到的一下丢掉、不静默改状态。
    if (self.czfPiPMinimizeAnimating) return;
    self.czfMaximizeAnimating = YES;
    // 3.8.900（L564-2）：最大化打断最小化动画会丢窗——minimizeWindow
    // 的 completion 只认 czfWindowAnimSeq，maximizeWindow 原来不加
    // 序号，0.3 秒淡出中点最大化时旧 completion 序号仍对得上，照
    // 常 hidden=YES + czfMinimized=YES + 场景进后台，而 isMaximized
    // 已同步置 YES，窗直接消失。按 C5 同款（czfRestoreFromMinimize）
    // 加序号作废旧 completion；淡出动画已提交到渲染层，completion
    // 作废后模型值仍是 alpha=0/scale=0.1——下面两处动画块里把
    // alpha/transform 写回 1/identity，新动画替换旧轨道，窗淡回
    // 满屏（正常最大化时这两行是空操作）。守卫之后再加序号：
    // 最大化动画进行中又点最小化是用户显式最小化，旧 completion
    // 必须照常落态，不能被这里的序号作废。
    self.czfWindowAnimSeq++;
    void (^updateSettingsBlock)(UIMutableApplicationSceneSettings *settings);

    [self.view layoutIfNeeded];
    if (self.isMaximized) {
        updateSettingsBlock = ^(UIMutableApplicationSceneSettings *settings) {
            [self updateWindowedFrameWithSettings:settings];
        };
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
        CGSize czfSmallSize = [self czfSanitizedSmallSizeWithMaxFrame:maxFrame];
        CGRect newFrame = CGRectMake(self.originalFrame.origin.x * maxFrame.size.width, self.originalFrame.origin.y * maxFrame.size.height, czfSmallSize.width, czfSmallSize.height);
        // C1：切换开始时同步落位，不再等 completion 才置 NO。
        self.isMaximized = NO;
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            // 3.8.900（L564-2）：见函数头注释——打断最小化淡出时把
            // alpha/transform 淡回，旧淡出轨道被新动画替换。
            self.view.alpha = 1;
            self.view.transform = CGAffineTransformIdentity;
            self.view.frame = newFrame;
            self.view.layer.borderWidth = 1;
            self.resizeHandle.alpha = 1;

            [self.appSceneVC updateSettingsWithBlock:updateSettingsBlock];

            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            self.czfMaximizeAnimating = NO;
            [self czfSaveWindowState];
            // 还原成小窗口后重算标题栏布局：2026-11-03 起标题栏
            // 不再随收起 + 最大化自动藏，最大化分支与还原分支
            // 都重算，布局与按钮图标保持同步。
            [self updateVerticalConstraints];
            UIImage *maximizeImage = [UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right.circle"];
            UIImageConfiguration *maximizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
            self.maximizeButton.image = [maximizeImage imageWithConfiguration:maximizeConfig];
        }];
    } else {
        updateSettingsBlock = ^(UIMutableApplicationSceneSettings *settings) {
            [self updateMaximizedFrameWithSettings:settings];
        };
        [self updateOriginalFrame];
        // C1：原始帧必须在标志还是 NO 时存（updateOriginalFrame
        // 在已最大化时直接返回），存完再同步落位为 YES。
        self.isMaximized = YES;
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            // 3.8.900（L564-2）：见函数头注释——打断最小化淡出时把
            // alpha/transform 淡回，旧淡出轨道被新动画替换。
            self.view.alpha = 1;
            self.view.transform = CGAffineTransformIdentity;
            [self updateVerticalConstraints];

            self.view.layer.borderWidth = 0;
            self.resizeHandle.alpha = 0;

            [self.appSceneVC updateSettingsWithBlock:updateSettingsBlock];

            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            self.czfMaximizeAnimating = NO;
            [self czfSaveWindowState];
            UIImage *restoreImage = [UIImage systemImageNamed:@"arrow.down.right.and.arrow.up.left.circle"];
            UIImageConfiguration *restoreConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
            self.maximizeButton.image = [restoreImage imageWithConfiguration:restoreConfig];
        }];
    }
}

- (void)appSceneVCAppDidExit:(AppSceneViewController*)vc {
    // 3.8.900（L577-3）：本窗口的画中画还开着时关窗/客进程死掉，
    // 浮窗不会自己走——关窗只调 terminate/清场景（closeWindow 与
    // appTerminationCleanUp 全程没碰 PiPManager），stopPiP 的调用
    // 方只有菜单开关与带回前台那条 PiP 分支；PiP 的 contentView
    // 还挂在画中画 VC 里、displayingVC 是 weak（窗一拆就置空，
    // 新开 PiP 不受影响），浮窗就一直飘着一张死画面、视频定在
    // 最后一帧，直到用户手动点浮窗自己的关闭按钮。退出到这里
    // 就停掉本窗的 PiP（只认 isPiPWithDecoratedVC:self，别家
    // 窗口的画中画不动）；WillStop/DidStop 照常把 contentView
    // 插回窗口、取消最小化，窗口随后照旧被拿掉。
    // 3.8.900（L601-B#1）：待发中的 PiP 启动也作废——退出时浮窗还没
    // 激活，上面 isPiPWithDecoratedVC 恒为 NO，够不到待发启动；
    // 不作废，0.3 秒后浮窗照常弹出飘死画面。
    [[PiPManager shared] czfCancelPendingPiPStartForVC:vc];
    if ([[PiPManager shared] isPiPWithDecoratedVC:self]) {
        [[PiPManager shared] stopPiP];
    }
    BOOL skipTerminationScreen = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCSkipTerminatedScreen"];
    BOOL isManual = _isAppTerminationRequested;
    if(isManual || skipTerminationScreen) {
        
        MultitaskDockManager *dock = [MultitaskDockManager shared];
        [dock removeRunningApp:self.dataUUID];
        
        self.view.layer.masksToBounds = NO;
        [UIView transitionWithView:self.view duration:0.4 options:UIViewAnimationOptionTransitionCurlUp animations:^{
            self.view.hidden = YES;
        } completion:^(BOOL b){
            [self.view removeFromSuperview];
            // 3.8.496（L15）：视图拿掉后 VC 也要离队——init 时
            // [rootVC addChildViewController:self] 把它挂在主 VC
            // 名下，从没人调过 removeFromParentViewController，
            // 关一个窗就漏一整套 VC（DecoratedVC + AppSceneVC +
            // hostingController + 内容视图），开开关关内存一直涨。
            // 全仓无 childViewControllers 的读取方，离队不影响查找。
            [self removeFromParentViewController];
        }];
        
        if(skipTerminationScreen) {
            [MultitaskRelaunchManager scheduleRelaunchIfNeededWithBundleId:self.appSceneVC.bundleId dataUUID:self.dataUUID isManualTermination:isManual];
        }
    } else {
        UILabel *label = [[UILabel alloc] initWithFrame:self.view.bounds];
        label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        label.lineBreakMode = NSLineBreakByWordWrapping;
        label.numberOfLines = 0;
        label.text = NSLocalizedString(@"lc.multitaskAppWindow.appTerminated", @"");
        label.textAlignment = NSTextAlignmentCenter;
        // 3.8.789：内容容器改自带实色兜底后（见 setupDecoratedView），
        // 文案插到内容容器之上才看得见（原来插最底层、靠根视图实色
        // 当底）；容器本身就是 systemBackground，文案的底与之前一致。
        if (self.contentView.superview) {
            [self.view insertSubview:label aboveSubview:self.contentView.superview];
        } else {
            [self.view insertSubview:label atIndex:0];
        }
    }
}

- (void)appSceneVC:(AppSceneViewController*)vc didInitializeWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        // pidAvailableHandler 只回调一次：AppSceneViewController 可能因
        // “扩展完成 + 请求取消”两次调 didInitializeWithError，第二次再调
        // 会把 Swift 侧已恢复过的 continuation 再恢复一次，直接闪退
        //（3.8.476 真机：EXC_BAD_ACCESS at 0x1e，swift_continuation_throwingResumeWithError）。
        // 取出来就置空，后到的回调读到 nil 不再调；两个 block 都在主队列
        // 串行跑，不会抢。报错弹框与清理不受影响，照常走。
        void (^handler)(NSNumber *, NSError *) = self.pidAvailableHandler;
        self.pidAvailableHandler = nil;
        if(error) {
            [vc appTerminationCleanUp];
            // 初始化失败也要把 PID/错误回给等待方（scene 路径同款）：
            // 原来只弹 alert 不回调，runApp 的 continuation 永不恢复，
            // czfLaunchInFlight 一直 true，下次点启动直接被挡掉。
            if (handler) {
                handler(nil, error);
            }
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"lc.common.error".loc message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleCancel handler:nil]];
            [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.copy".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
                UIPasteboard.generalPasteboard.string = error.localizedDescription;
            }]];
            [self presentViewController:alert animated:YES completion:nil];
        } else {
            self.pid = vc.pid;
            // 先把窗口摆回上次关窗时的位置（启动方在建窗后
            // 强制居中过，这里摆脱它），再让系统按这个 frame
            // 刷新 originalFrame，后续场景更新都以此为准
            [self czfApplySavedWindowStateIfNeeded];
            [self updateOriginalFrame];
            if (handler) {
                handler(@(self.pid), nil);
            }
        }
    });
}

- (void)appSceneVCWillActivateScene:(AppSceneViewController *)vc {
    // Set up initial settings such as frame, safe area, etc
    [self appSceneVC:vc didUpdateFromSettings:vc.presenter.scene.settings.mutableCopy transitionContext:nil lifecycleActionType:0];
    // 第一百四十五版：场景激活点亲手驱动外观链出现——此刻
    // sceneViewController 尚未被 AppSceneVC 收为子 VC
    //（setUpAppPresenter 的 addChildViewController 在本回
    // 调之后），这一遍先驱动 Decorated 与 AppSceneVC 两
    // 环，第三环靠 didUpdateFromSettings 的补齐驱动补上
    //（per-VC 状态自记，不会重复驱动已驱动的环）。
    [self czfDriveAppearance:YES reason:@"willActivate"];
}

- (void)appSceneVC:(AppSceneViewController*)vc didUpdateFromSettings:(UIMutableApplicationSceneSettings *)baseSettings transitionContext:(id)newContext lifecycleActionType:(uint32_t)actionType {
    [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.userInterfaceStyle = baseSettings.userInterfaceStyle;
        settings.interfaceOrientation = baseSettings.interfaceOrientation;
        settings.deviceOrientation = baseSettings.deviceOrientation;
        // 最小化省电：已最小化且开关开时，场景更新也不能把 foreground
        // 刷回 YES，否则下次转屏/改 frame 就失效。宿主路径下这行
        // 本来就被 helper 丢掉，真正生效的是 czfApplyMinimizedForeground
        // 直写的 presenter.scene；这里留着是给 legacy 路径兜底。
        settings.foreground = (self.czfMinimized && [self czfMinPowerSavingEnabled]) ? NO : YES;
        
        if(self.isMaximized) {
            [self updateMaximizedFrameWithSettings:settings];
        } else {
            [self updateWindowedFrameWithSettings:settings];
        }
        // 3.8.789：客场景高 = 窗口高 − 顶部铬合金（玻璃条 + 标题
        // 栏）；玻璃条高 0 时与原公式一字不差。
        // czf900Fullscreen: 藏栏全屏时栏高不扣——原公式恒扣
        // navigationBar.frame 高，栏 hidden 后 frame 残留 44，
        // 客场景矮一截、上下露带看着不全屏（Z 视频）。
        CGFloat czfChromeH = self.navigationBar.hidden ? 0 : (self.navigationBar.frame.size.height + (self.czfStripSpacer.hidden ? 0 : self.czfStripSpacer.frame.size.height));
        CGRect newFrame = CGRectMake(0, 0, self.view.bounds.size.width, self.view.bounds.size.height - czfChromeH/self.scaleRatio);
        
        if(UIInterfaceOrientationIsLandscape(baseSettings.interfaceOrientation)) {
            settings.frame = CGRectMake(0, 0, newFrame.size.height, newFrame.size.width);
        } else {
            settings.frame = CGRectMake(0, 0, newFrame.size.width, newFrame.size.height);
        }
    }];
    // 第一百四十五版：外观链补齐驱动——sceneViewController
    // 在 WillActivate 之后才入链（见 appSceneVCWillActivate-
    // Scene 处注释），设置更新是其后第一个反复到达的既有
    // 点位：链没补齐前每次都试（per-VC 状态自记、只驱动缺
    // 的环），补齐即置 czfAppearanceChainComplete 停手，
    // 不刷屏；最小化中的窗口不试（驱动出现门控同 czfDrive-
    // Appearance，恢复路自会再驱动）。
    if (!self.czfAppearanceChainComplete && !self.czfMinimized) {
        [self czfDriveAppearance:YES reason:@"settings"];
    }
}

- (void)adjustNavigationBarButtonSpacingWithNegativeSpacing:(CGFloat)spacing rightMargin:(CGFloat)margin {
    if (!self.navigationBar) return;
    [self findAndAdjustButtonBarStackView:self.navigationBar withSpacing:spacing rightMargin:margin];
}

- (void)findAndAdjustButtonBarStackView:(UIView *)view withSpacing:(CGFloat)spacing rightMargin:(CGFloat)margin {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:NSClassFromString(@"_UIButtonBarStackView")]) {
            if ([subview respondsToSelector:@selector(setSpacing:)]) {
                [(_UIButtonBarStackView *)subview setSpacing:spacing];
            }
            
            if (subview.superview) {
                for (NSLayoutConstraint *constraint in subview.superview.constraints) {
                    if ((constraint.firstItem == subview && constraint.firstAttribute == NSLayoutAttributeTrailing) ||
                        (constraint.secondItem == subview && constraint.secondAttribute == NSLayoutAttributeTrailing)) {
                        constraint.constant = (constraint.firstItem == subview) ? -margin : margin;
                        break;
                    }
                }
                
                [subview setNeedsLayout];
                [subview.superview setNeedsLayout];
            }
            
            return;
        }
        
        [self findAndAdjustButtonBarStackView:subview withSpacing:spacing rightMargin:margin];
    }
}


- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.3 animations:^{
        BOOL bottomWindowBar = [change[NSKeyValueChangeNewKey] boolValue];
        if(bottomWindowBar) {
            self.navigationItem.leftBarButtonItems = self.navigationItem.rightBarButtonItems;
            self.navigationItem.rightBarButtonItems = nil;
            [self.view addArrangedSubview:self.navigationBar];
        } else {
            self.navigationItem.rightBarButtonItems = self.navigationItem.leftBarButtonItems;
            self.navigationItem.leftBarButtonItems = nil;
            // 3.8.789：条恒在最顶、标题栏紧随其后——切回顶部
            // 栏时把两者的次序一并归位（条是后加的分段，只移栏
            // 会让条落到栏下面）。
            if (self.czfStripSpacer) {
                [self.view removeArrangedSubview:self.czfStripSpacer];
                [self.view insertArrangedSubview:self.czfStripSpacer atIndex:0];
                [self.view removeArrangedSubview:self.navigationBar];
                [self.view insertArrangedSubview:self.navigationBar atIndex:1];
            } else {
                [self.view insertArrangedSubview:self.navigationBar atIndex:0];
            }
        }
        
        [self updateVerticalConstraints];
        // 3.8.794（第一百二十版）：上面刚重加/重排过 arranged 子
        // 视图（栏与玻璃条），客视图与内容容器的层级可能被栈视
        // 图内部归位翻转——显式重申一次（见 setupDecoratedView
        // 下方的 czfAssertGuestViewAboveContentContainer 注释）。
        [self czfAssertGuestViewAboveContentContainer];
        [self adjustNavigationBarButtonSpacingWithNegativeSpacing:-8.0 rightMargin:-4.0];
        
        if(_isMaximized) {
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [self updateMaximizedFrameWithSettings:settings];
            }];
        }
        [self.view layoutIfNeeded];
    }];
}

- (void)czfTitleBarDoubleTap {
    [self maximizeWindow];
}

// 拖动结束时离可用区域边缘 18pt 内就吸过去：贴边放窗口
// 不用小心翼翼对齐。maxFrame 的算法和最大化/还原保持一致
- (void)czfSnapToEdgesIfNeeded {
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
    if (CGRectIsEmpty(maxFrame)) {
        maxFrame = UIScreen.mainScreen.bounds;
    }
    CGRect frame = self.view.frame;
    const CGFloat threshold = 18.0;
    BOOL changed = NO;
    if (fabs(frame.origin.x - CGRectGetMinX(maxFrame)) < threshold) {
        frame.origin.x = CGRectGetMinX(maxFrame);
        changed = YES;
    } else if (fabs(CGRectGetMaxX(frame) - CGRectGetMaxX(maxFrame)) < threshold) {
        frame.origin.x = CGRectGetMaxX(maxFrame) - frame.size.width;
        changed = YES;
    }
    if (fabs(frame.origin.y - CGRectGetMinY(maxFrame)) < threshold) {
        frame.origin.y = CGRectGetMinY(maxFrame);
        changed = YES;
    } else if (fabs(CGRectGetMaxY(frame) - CGRectGetMaxY(maxFrame)) < threshold) {
        frame.origin.y = CGRectGetMaxY(maxFrame) - frame.size.height;
        changed = YES;
    }
    if (changed) {
        [UIView animateWithDuration:0.15 animations:^{
            self.view.frame = frame;
        }];
        [self updateOriginalFrame];
    }
}

- (void)moveWindow:(UIPanGestureRecognizer*)sender {
    if(_isMaximized) return;
    BOOL ended = (sender.state == UIGestureRecognizerStateEnded);

    CGPoint point = [sender translationInView:self.view];
    [sender setTranslation:CGPointZero inView:self.view];
    // czf882StatusDrawer: 客窗往下拉藏状态栏、往上滑显、停下
    // 显示（抽屉）。累计拖动量满 24pt 触发并清零（见属性注释）。
    self.czfDrawerDragAccum += point.y;
    if (self.czfDrawerDragAccum >= 24) {
        self.czfDrawerDragAccum = 0;
        [[NSNotificationCenter defaultCenter] postNotificationName:@"CZFStatusBarDrawer" object:@YES];
    } else if (self.czfDrawerDragAccum <= -24) {
        self.czfDrawerDragAccum = 0;
        [[NSNotificationCenter defaultCenter] postNotificationName:@"CZFStatusBarDrawer" object:@NO];
    }
    if (ended || sender.state == UIGestureRecognizerStateCancelled) {
        // czf883StatusDrawer: 停下不自动显示（同宿主锁存口径），
        // 只清累计量；往上滑才显示。
        self.czfDrawerDragAccum = 0;
    }

    self.view.center = CGPointMake(self.view.center.x + point.x, self.view.center.y + point.y);
    [self updateOriginalFrame];
    if (ended) {
        // 先吸附再存状态：存下来的是吸附后的位置；顺手修了
        // 以前存状态在应用最后一段位移之前的小偏差
        [self czfSnapToEdgesIfNeeded];
        [self czfSaveWindowState];
    }
}

- (void)resizeWindow:(UIPanGestureRecognizer*)sender {
    if(_isMaximized) {
        // 最大化时缩放手势不生效（与基线一致）；顺手清掉可能残留
        // 的待落帧与显示链，不把上一拖的残量带进下一次手势。
        [self czfStopResizeDisplayLink];
        self.czfResizeFramePending = NO;
        return;
    }
    if (sender.state == UIGestureRecognizerStateBegan) {
        // 每拖从当前真实帧起算，待落帧不跨手势残留。
        [self czfStopResizeDisplayLink];
        self.czfResizeFramePending = NO;
    }
    if (sender.state == UIGestureRecognizerStateEnded) {
        [self czfSaveWindowState];
    }

    CGPoint point = [sender translationInView:self.view];
    [sender setTranslation:CGPointZero inView:self.view];

    // 第一百五十六版（优化轮 S-04）：基线逐手势事件直接
    // self.view.frame = frame，客视图层级随每个事件全量重布局，
    // 缩放拖动发涩。改合并落地：事件只做与基线逐字相同的钳制
    // 算术（从待落帧续算，钳制逐事件生效、结果与基线逐值一
    // 致），攒进 czfPendingResizeFrame；真正的帧落地由
    // CADisplayLink 按显示刷新率一帧至多一次——屏幕一帧本就只
    // 渲染一次，刷新率之内落几次帧画面都一样，跟手性不变；
    // Ended/Cancelled/Failed 时同步落完（顺序与基线一致：
    // Ended 先存状态、再落最终帧、再 updateOriginalFrame）。
    // moveWindow: 只改 center、便宜，不在本项，未动。
    CGRect frame = self.czfResizeFramePending ? self.czfPendingResizeFrame : self.view.frame;
    frame.size.width = MAX(50, frame.size.width + point.x);
    frame.size.height = MAX(50, frame.size.height + point.y);
    self.czfPendingResizeFrame = frame;
    self.czfResizeFramePending = YES;

    if (sender.state == UIGestureRecognizerStateEnded ||
        sender.state == UIGestureRecognizerStateCancelled ||
        sender.state == UIGestureRecognizerStateFailed) {
        [self czfFlushPendingResizeFrame];
        [self czfStopResizeDisplayLink];
    } else {
        [self czfStartResizeDisplayLinkIfNeeded];
    }
}

// S-04：显示链回调与收尾落帧共用——把待落帧一次性落到视图并
// 按基线口径刷 originalFrame；无待落帧时空转返回。
- (void)czfFlushPendingResizeFrame {
    if (!self.czfResizeFramePending) return;
    self.czfResizeFramePending = NO;
    self.view.frame = self.czfPendingResizeFrame;
    [self updateOriginalFrame];
}

- (void)czfStartResizeDisplayLinkIfNeeded {
    if (self.czfResizeDisplayLink) return;
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(czfFlushPendingResizeFrame)];
    [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    self.czfResizeDisplayLink = link;
}

- (void)czfStopResizeDisplayLink {
    [self.czfResizeDisplayLink invalidate];
    self.czfResizeDisplayLink = nil;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    // P0 hitTest 诊断（3.8.676）：只记日志。这一行出现 = 触摸
    // 真的递送到了 Decorated 视图；不出现 = 死在更早的递送层。
    UITouch *czfTouch = touches.anyObject;
    if (czfTouch) {
        [CZFHitTestLog czfHitTestLogLine:[NSString stringWithFormat:@"DECOR-TOUCHES-BEGAN pt=%@ winPt=%@ max=%d hid=%d a=%.2f", [CZFHitTestLog czfPointString:[czfTouch locationInView:self.view]], [CZFHitTestLog czfPointString:[czfTouch locationInView:czfTouch.window]], (int)self.isMaximized, (int)self.view.hidden, self.view.alpha]];
    }
    // 标题栏等非游客内容区域：按下就置顶。游客内容（passthrough
    // view）的触摸到不了这里，改走 czfRaiseWindowOnTap 手势识别器。
    [self.view.superview bringSubviewToFront:self.view];
}

// 点按置顶：只调层级（与宿主 bringViewToFront 同款：本视图 + 所在
// 窗口），不改大小、不改最大化状态；已在最上时就是空操作
- (void)czfRaiseWindowOnTap {
    [self.view.superview bringSubviewToFront:self.view];
    UIWindow *window = self.view.window;
    if (window.superview) {
        [window.superview bringSubviewToFront:window];
    }
}

- (void)updateVerticalConstraints {
    [self.view layoutIfNeeded];
    // czf901SingleAnim: 最大化/还原过渡中本函数被外层动画块调用,
    // 再自起一套0.3动画与外层同改frame/约束=双影撕裂(900真机)。
    // 过渡中只同步执行, 继承外层动画; 平时照旧自带动效。
    void (^czfApply)(void) = ^{
        BOOL bottomWindowBar = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"];
        // 用户 2026-11-03 令：最大化最小化栏恢复回来——标题栏
        // 不再随快捷栏收起 + 最大化自动藏（原上游沉浸全屏规则
        // 已废）；收起只收快捷栏本身，不再连带藏标题栏，最大
        // 化时最小化/最大化/关闭按钮一直在。
        // 用户 2026-11-04 13:29 改回：视频为准，收起要全屏满屏
        // （藏标题栏），再点一下显示右上角状态栏加全屏——即
        // 245 的原规则：栏收起且最大化时藏标题栏。
        BOOL hideWindowBar = MultitaskDockManager.shared.isCollapsed && self.isMaximized;
        // 3.8.789：最大化拉满到顶后（窗口帧已含状态栏区，见
        // updateMaximizedSafeAreaWithSettings），玻璃条撑起安全区
        // 顶距盖住状态栏区；标题栏本体保持 44、标题与按钮的落点
        // 与拉满前一字不变（同构实测：独立栏加高后内容不随安全
        // 区下移、会撞状态栏，故用条不用高栏，见 setupDecoratedView
        // 玻璃条注释）。navBarHeight 是「顶部铬合金」总高（条+栏），
        // 客场景的顶锚点与高度公式都按它走，客内容高度不变
        // （窗口高 −(顶距+44) ＝拉满前的可用高）。底部栏模式条恒
        // 0：栏在底部，贴顶与它无关，原样。
        CGFloat stripHeight = (!hideWindowBar && self.isMaximized && !bottomWindowBar) ? self.view.window.safeAreaInsets.top : 0;
        self.czfStripHeightConstraint.constant = stripHeight;
        self.czfStripSpacer.hidden = stripHeight <= 0;
        // 本版（UI 合并版）：共用玻璃背景的钉法与显隐跟栏走——
        // 顶部栏模式钉条顶↔栏底（条高 0 时即栏本体一截），底部
        // 栏模式改钉栏顶↔栏底；藏栏时背景同步藏。重排 arranged
        // 后层级可能翻转，顺手把背景沉回栈底。
        // czf881StripTransparent: 共用玻璃只盖标题栏本体，不再
        // 盖状态栏条——条区全透明，宿主壁纸原样透出（用户视频：
        // 状态栏融入壁纸、无霜带），三钮仍在条下顶栏胶囊里。
        self.czfBgTopToStripConstraint.active = NO;
        self.czfBgTopToBarConstraint.active = YES;
        self.czfSharedBarBackground.alpha = hideWindowBar ? 0 : 1;
        self.czfSharedBarBackground.hidden = hideWindowBar;
        [self.view sendSubviewToBack:self.czfSharedBarBackground];
        CGFloat navBarHeight = hideWindowBar ? 0 : 44 + stripHeight;
        // 3.8.799（第一百二十五版）：标题栏自身的高度约束只给
        // 栏本体（44），不再给「条+栏」总高。原先栏帧高 =
        // navBarHeight（44+条高），栏内容贴在帧顶（3.8.789 实
        // 测），于是栏的半透明背景（超薄模糊+白染色、自带向下
        // 渐隐）顺势多盖住客区顶部一条（条高那么多），在客内
        // 容上方糊出一条蓝色渐变带——用户 2026-12-02 18:13 真
        // 机报「打开APP颜色不统一」（带约 90→140pt，
        // (200,216,228) 渐变到客底色）。同构 harness 复现并定
        // 罪：栏帧 44+条时带出现、栏帧只给 44 时带消失（客区
        // 顶部采样与客内容 Δ=0）。navBarHeight 仍是客顶锚点与
        // 场景高度公式的「顶部铬合金总高」，一字不动；栏帧改
        // 44 后场景公式（栏帧高+条高）也正好等于总高，不再重
        // 复扣一条（此前客场景比客视图矮一条高、底部露兜底）。
        // 底部栏模式条恒 0、总高即 44，此改动对它无影响；非最
        // 大化时条高 0，同样无影响。
        CGFloat barOnlyHeight = hideWindowBar ? 0 : 44;
        self.navigationBar.alpha = hideWindowBar ? 0 : 1;
        self.navigationBar.hidden = hideWindowBar;
        self.czfFloatingWindowControls.hidden = !hideWindowBar;
        self.czfFloatingWindowControls.alpha = hideWindowBar ? 1 : 0;
        if (hideWindowBar) { [self.view bringSubviewToFront:self.czfFloatingWindowControls]; }
        
        // Update safe area insets
        if(self.isMaximized) {
            self.appSceneVC.shouldSkipDebounceOnce = YES;
            __weak typeof(self) weakSelf = self;
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [weakSelf updateMaximizedFrameWithSettings:settings];
            }];
        }
        
        [NSLayoutConstraint deactivateConstraints:self.activatedVerticalConstraints];
        if(bottomWindowBar) {
            self.activatedVerticalConstraints = @[
                [self.appSceneVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor],
                [self.appSceneVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-navBarHeight],
                [self.navigationBar.heightAnchor constraintEqualToConstant:barOnlyHeight]
            ];
        } else {
            self.activatedVerticalConstraints = @[
                [self.appSceneVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:navBarHeight],
                [self.appSceneVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
                [self.navigationBar.heightAnchor constraintEqualToConstant:barOnlyHeight]
            ];
        }
        [NSLayoutConstraint activateConstraints:self.activatedVerticalConstraints];

        [self.view layoutIfNeeded];
    };
    if (self.czfMaximizeAnimating) { czfApply(); }
    else { [UIView animateWithDuration:0.3 animations:czfApply]; }
}

- (UIEdgeInsets)updateMaximizedSafeAreaWithSettings:(UIMutableApplicationSceneSettings *)settings {
    BOOL bottomWindowBar = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"];
    UIEdgeInsets safeAreaInsets = self.view.window.safeAreaInsets;
    if(self.navigationBar.hidden) {
        settings.peripheryInsets = safeAreaInsets;
        safeAreaInsets = UIEdgeInsetsZero;
    } else if(bottomWindowBar) {
        // allow the control bar to overlap the bottom safe area
        safeAreaInsets.bottom = 0;
        settings.peripheryInsets = safeAreaInsets;
        safeAreaInsets.top = safeAreaInsets.left = safeAreaInsets.right = 0;
    } else {
        settings.peripheryInsets = UIEdgeInsetsMake(0, safeAreaInsets.left, safeAreaInsets.bottom, safeAreaInsets.right);
        safeAreaInsets.bottom = safeAreaInsets.left = safeAreaInsets.right = 0;
        // 3.8.789（用户 2026-12-01 点单）：最大化拉满到顶——本函数
        // 的返回值决定窗口帧（updateMaximizedFrameWithSettings），
        // 顶也归零，窗口上沿贴到屏幕顶边、不再露一条壁纸带。
        // 标题栏随之加高一个顶距（见 updateVerticalConstraints），
        // 客内容高度与之前一致（窗口高 −59 −44 ＝现在的窗口高
        // −(59+44)）；客的 peripheryInsets 顶本来就是 0（标题栏
        // 替它挡安全区），不变。
        safeAreaInsets.top = 0;
    }
    
    // scale peripheryInsets to match the scale ratio
    settings.peripheryInsets = UIEdgeInsetsMake(settings.peripheryInsets.top/_scaleRatio, settings.peripheryInsets.left/_scaleRatio, settings.peripheryInsets.bottom/_scaleRatio, settings.peripheryInsets.right/_scaleRatio);
    if(UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) {
        UIInterfaceOrientation currentOrientation = UIApp.statusBarOrientation;
        if(UIInterfaceOrientationIsLandscape(currentOrientation)) {
            safeAreaInsets.top = 0;
        }
        settings.safeAreaInsetsPortrait = LCUIEdgeInsetsRotateToOrientation(settings.peripheryInsets, currentOrientation);

    } else {
        settings.safeAreaInsetsPortrait = UIEdgeInsetsMake(settings.peripheryInsets.top, settings.peripheryInsets.left, settings.peripheryInsets.bottom, settings.peripheryInsets.right);
    }
    
    safeAreaInsets.bottom = 0;
    return safeAreaInsets;
}

- (void)updateMaximizedFrameWithSettings:(UIMutableApplicationSceneSettings *)settings {
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, [self updateMaximizedSafeAreaWithSettings:settings]);
    self.view.frame = maxFrame;
}

- (void)updateWindowedFrameWithSettings:(UIMutableApplicationSceneSettings *)settings {
    UIEdgeInsets safeAreaInsets = self.view.window.safeAreaInsets;
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, safeAreaInsets);
    settings.peripheryInsets = UIEdgeInsetsZero;
    settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
    
    CGSize czfSmallSize = [self czfSanitizedSmallSizeWithMaxFrame:maxFrame];
    CGRect newFrame = CGRectMake(self.originalFrame.origin.x * maxFrame.size.width, self.originalFrame.origin.y * maxFrame.size.height, czfSmallSize.width, czfSmallSize.height);
    CGPoint center = self.view.center;
    CGRect frame = CGRectZero;
    frame.size.width = MIN(newFrame.size.width, maxFrame.size.width);
    frame.size.height = MIN(newFrame.size.height, maxFrame.size.height);
    CGFloat oobOffset = MAX(30, frame.size.width - 30);
    frame.origin.x = MAX(maxFrame.origin.x - oobOffset, MIN(CGRectGetMaxX(maxFrame) - frame.size.width + oobOffset, center.x - frame.size.width / 2));
    frame.origin.y = MAX(maxFrame.origin.y, MIN(center.y - frame.size.height / 2, CGRectGetMaxY(maxFrame) - frame.size.height));
    // czf901SingleAnim: 同上, 过渡中不自起动画抢frame。
    if (self.czfMaximizeAnimating) { self.view.frame = frame; }
    else { [UIView animateWithDuration:0.3 animations:^{ self.view.frame = frame; }]; }
}

// 3.8.586（GEST-4）：还原用的小窗尺寸——originalFrame 被手动拖大（拉角/移窗时存的当前帧）后尺寸会等于最大帧，按它还原算出来还是大窗、看着像没反应；尺寸退化（<=0 或接近最大帧）时回落 setup 同款默认小窗（竖 320×524 / 横 480×364）。
- (CGSize)czfSanitizedSmallSizeWithMaxFrame:(CGRect)maxFrame {
    CGSize s = self.originalFrame.size;
    if (s.width <= 0 || s.height <= 0 || s.width >= maxFrame.size.width - 10 || s.height >= maxFrame.size.height - 10) {
        BOOL isLandscape = UIInterfaceOrientationIsLandscape(UIApp.statusBarOrientation);
        s = CGSizeMake(isLandscape ? 480 : 320, (isLandscape ? 320 : 480) + 44);
    }
    return s;
}

- (void)updateOriginalFrame {
    if(_isMaximized) return;
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
    // save origin as normalized coordinates
    self.originalFrame = CGRectMake(self.view.frame.origin.x / maxFrame.size.width, self.view.frame.origin.y / maxFrame.size.height, self.view.frame.size.width, self.view.frame.size.height);
}

@end
