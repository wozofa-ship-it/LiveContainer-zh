//
//  LocationSpoof.m
//  LiveContainer
//
//  每容器虚拟定位（3.8.754，功能⑤第一阶段）：容器设置里开
//  开关 + 填经纬度，客端启动时 LCBootstrap 读
//  LCContainerInfo.plist 调 LocationSpoofHookInit 装钩子。
//  与 DeviceFingerprint.m 并列的独立文件，不改任何现有钩子
//  与现有启动链；开关默认关，没开的容器根本不会调到这里，
//  行为与现状逐字一致。
//
//  覆盖面（CoreLocation 的标准出口）：
//  - CLLocationManager 的 location 属性（同步读当前定位）
//  - delegate 回调 locationManager:didUpdateLocations:
//    ——startUpdatingLocation、requestLocation、重大位置变化
//    监控（startMonitoringSignificantLocationChanges）都经
//    这一条回调送达，一并覆盖
//  - 旧回调 locationManager:didUpdateToLocation:fromLocation:
//    （只换新位置，旧位置原样）
//  第七十八版补强两项：
//  - 朝向伪造（可选子开关）：CLLocationManager 的 heading
//    属性 + delegate 回调 locationManager:didUpdateHeading:
//    都换成伪造 CLHeading（运行时动态子类覆写只读属性，见
//    下）；没开朝向开关时这两个出口原样透传真实值。
//  - 热切换：装钩时记住 $HOME/LCContainerInfo.plist 的路径
//    与 mtime，每次造伪装值前 stat 一次，mtime 变了才重读
//    整组值（含开关本身与朝向）；文件不在（扩展路）就维持
//    启动值，与旧行为一致。
//  仍没覆盖（如实登记）：区域监控（region monitoring）的
//  didEnterRegion/didExitRegion 等回调传的是 CLRegion 不是
//  坐标、事件由系统按真实位置产生，伪造进出等于凭空制造
//  或压制事件（客 App 多接提醒/自动化/签到，误触发不可
//  控），且 monitoredRegions 等状态查询仍是真实一套、事
//  件与状态会互相矛盾——风险高，维持不做（伪装位置的
//  course 字段已置无效，见下）。
//
//  失败安全（硬要求）：坐标在 LCBootstrap 侧已校验过一遍，
//  这里装钩前再验一次（范围合法才装，NaN/无穷会被范围比
//  较自然拒掉）；CoreLocation 类拿不到（dlopen 兜底后仍无）
//  就不装；每个钩子体内 @try 包裹，造伪装位置失败/任何异
//  常都回落到原实现 + 原始参数。钩子自身绝不许让客 App 崩。
//  全程运行时取类、不链接 CoreLocation（与 DeviceFingerprint.m
//  拿 AdSupport.framework 同款：dlopen + objc_getClass）。
//
@import Foundation;
@import ObjectiveC;
#import "Tweaks.h"
#include <dlfcn.h>
#include <stdlib.h>
#include <sys/stat.h>

// 与 CLLocationCoordinate2D 布局一致的本地定义（不引
// CoreLocation 头文件）：两个 double，经纬度。
typedef struct {
    double latitude;
    double longitude;
} CZFCoordinate;

static BOOL czfLocationSpoofEnabled = NO;
static double czfSpoofedLatitude = 0;
static double czfSpoofedLongitude = 0;
static Class czfCLLocationClass = Nil;

// 朝向伪造（第七十八版）：独立子开关，角度按 CLHeading
// 口径（0=北、90=东，0<=deg<360）；trueHeading 与
// magneticHeading 报同一个设定值（磁差随地点而变，伪造
// 场景无从编造当地磁差，报同值是通行口径）。
static BOOL czfHeadingSpoofEnabled = NO;
static double czfSpoofedHeading = 0;
static Class czfCLHeadingClass = Nil;
static Class czfFakeHeadingClass = Nil;

// 热切换（第七十八版）：状态锁 + plist 路径/mtime 缓存。
// 锁对象惰性建（装钩与设朝向都在启动期单线程调用，即便
// 锁还是 nil，@synchronized(nil) 也只是不加锁、不会崩）。
static NSObject *czfSpoofStateLock = nil;
static NSString *czfInfoPlistPath = nil;
static long long czfInfoPlistMtimeSec = -1;
static long czfInfoPlistMtimeNsec = -1;

// 校验一组经纬度是否合法（与装钩前二次校验同口径：NaN 的
// 范围比较恒 false 会被自然拒掉）。
static BOOL czfCoordinateValid(double latitude, double longitude) {
    return latitude >= -90.0 && latitude <= 90.0 && longitude >= -180.0 && longitude <= 180.0;
}

// 热切换重读：plist 文件 mtime 没变就直接返回（一次 stat、
// 零解析，定位回调再频繁也轻）；变了才整组换值——开关被
// 关掉就停伪造、经纬度/朝向按新值走；读不到文件内容（可
// 能正写一半）不更新 mtime，下次回调重试。文件路径没记
// 上（扩展路 $HOME 下没有这个文件）时永不触发，维持启动
// 值、与旧行为逐字一致。
static void czfRefreshSpoofValuesIfNeeded(void) {
    if (czfInfoPlistPath == nil) return;
    struct stat st;
    if (stat(czfInfoPlistPath.fileSystemRepresentation, &st) != 0) return;
    long long sec = (long long)st.st_mtimespec.tv_sec;
    long nsec = st.st_mtimespec.tv_nsec;
    @synchronized (czfSpoofStateLock) {
        if (sec == czfInfoPlistMtimeSec && nsec == czfInfoPlistMtimeNsec) return;
    }
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:czfInfoPlistPath];
    if (![info isKindOfClass:NSDictionary.class]) return;
    NSNumber *latNum = [info[@"spoofedLatitude"] isKindOfClass:NSNumber.class] ? info[@"spoofedLatitude"] : nil;
    NSNumber *lonNum = [info[@"spoofedLongitude"] isKindOfClass:NSNumber.class] ? info[@"spoofedLongitude"] : nil;
    NSNumber *headingNum = [info[@"spoofedHeading"] isKindOfClass:NSNumber.class] ? info[@"spoofedHeading"] : nil;
    @synchronized (czfSpoofStateLock) {
        czfInfoPlistMtimeSec = sec;
        czfInfoPlistMtimeNsec = nsec;
        if ([info[@"spoofLocation"] boolValue] && latNum != nil && lonNum != nil
            && czfCoordinateValid(latNum.doubleValue, lonNum.doubleValue)) {
            czfLocationSpoofEnabled = YES;
            czfSpoofedLatitude = latNum.doubleValue;
            czfSpoofedLongitude = lonNum.doubleValue;
        } else {
            czfLocationSpoofEnabled = NO;
        }
        double heading = headingNum != nil ? headingNum.doubleValue : -1.0;
        // 第八十版（v79 体检 NOTE-1）：校验与冷启
        // LocationSpoofSetHeading 同口径——360 归一到 0 启用；
        // 此前热重读路只有 0<=deg<360，plist 被外部写成恰 360
        // 时冷启按 0 度启用、热重读却关掉，两路不一致。缺键
        // 时 heading 为 -1、NaN 时范围比较恒 false 且 != 360，
        // 都落 else 关启用，与原行为一致。
        BOOL headingValid = (heading >= 0.0 && heading < 360.0) || heading == 360.0;
        if ([info[@"spoofHeading"] boolValue] && headingValid) {
            czfHeadingSpoofEnabled = YES;
            czfSpoofedHeading = (heading == 360.0) ? 0.0 : heading;
        } else {
            czfHeadingSpoofEnabled = NO;
        }
    }
}

// 锁内快照当前经纬度（未启用回 NO）。
static BOOL czfCurrentSpoofCoordinate(double *outLatitude, double *outLongitude) {
    @synchronized (czfSpoofStateLock) {
        if (!czfLocationSpoofEnabled) return NO;
        *outLatitude = czfSpoofedLatitude;
        *outLongitude = czfSpoofedLongitude;
        return YES;
    }
}

// 造一个伪装 CLLocation：经纬度是设定值；水平精度 5 米
// （良好 GPS 定位的常见量级）；海拔 0、垂直精度 -1、航向
// 与速度 -1——CLLocation 语义里这几项负数即“无效”，不编
// 造假的移动数据；时间戳取调用当下（客 App 常查时间戳新
// 鲜度，旧时间戳会被当过期定位丢弃）。初始化器走
// objc_msgSend 直调（公开初始化器
// initWithCoordinate:altitude:horizontalAccuracy:
// verticalAccuracy:course:speed:timestamp:）。
static id czfMakeSpoofedLocation(void) {
    czfRefreshSpoofValuesIfNeeded();
    double latitude, longitude;
    if (!czfCurrentSpoofCoordinate(&latitude, &longitude) || czfCLLocationClass == Nil) return nil;
    @try {
        CZFCoordinate coord;
        coord.latitude = latitude;
        coord.longitude = longitude;
        id loc = ((id (*)(id, SEL))objc_msgSend)((id)czfCLLocationClass, @selector(alloc));
        if (loc == nil) return nil;
        loc = ((id (*)(id, SEL, CZFCoordinate, double, double, double, double, double, id))objc_msgSend)(
            loc,
            @selector(initWithCoordinate:altitude:horizontalAccuracy:verticalAccuracy:course:speed:timestamp:),
            coord, 0.0, 5.0, -1.0, -1.0, -1.0, [NSDate date]);
        return loc;
    } @catch (NSException *exception) {
        return nil;
    }
}

// --- 伪造 CLHeading（第七十八版）---
// CLHeading 没有公开初始化器，通行造法是动态子类覆写只
// 读属性：运行时以 CLHeading 为父类建一个子类，7 个属性
// getter 全换成下面的函数（角度读当前设定快照、精度报 5
// 表示有效、原始磁场分量 x/y/z 报 0、时间戳取当下），注
// 册后 alloc/init 即是可用的 CLHeading 实例（isKindOfClass
// 照样成立）。全程 @try 兜底，造不出来回 nil、调用方透传
// 真实朝向。
static double czfFakeHeadingDegrees(id self, SEL _cmd) {
    @synchronized (czfSpoofStateLock) {
        return czfSpoofedHeading;
    }
}
static double czfFakeHeadingAccuracy(id self, SEL _cmd) { return 5.0; }
static double czfFakeHeadingZero(id self, SEL _cmd) { return 0.0; }
static id czfFakeHeadingTimestamp(id self, SEL _cmd) { return [NSDate date]; }

static BOOL czfBuildFakeHeadingClass(void) {
    if (czfFakeHeadingClass != Nil) return YES;
    if (czfCLHeadingClass == Nil) return NO;
    Class sub = objc_allocateClassPair(czfCLHeadingClass, "CZFLocationSpoofHeading", 0);
    if (sub == Nil) {
        // 同名类已注册过（重复装钩路）就直接取现成的。
        sub = objc_getClass("CZFLocationSpoofHeading");
        if (sub == Nil) return NO;
        czfFakeHeadingClass = sub;
        return YES;
    }
    class_addMethod(sub, @selector(trueHeading), (IMP)czfFakeHeadingDegrees, "d@:");
    class_addMethod(sub, @selector(magneticHeading), (IMP)czfFakeHeadingDegrees, "d@:");
    class_addMethod(sub, @selector(headingAccuracy), (IMP)czfFakeHeadingAccuracy, "d@:");
    class_addMethod(sub, @selector(x), (IMP)czfFakeHeadingZero, "d@:");
    class_addMethod(sub, @selector(y), (IMP)czfFakeHeadingZero, "d@:");
    class_addMethod(sub, @selector(z), (IMP)czfFakeHeadingZero, "d@:");
    class_addMethod(sub, @selector(timestamp), (IMP)czfFakeHeadingTimestamp, "@@:");
    objc_registerClassPair(sub);
    czfFakeHeadingClass = sub;
    return YES;
}

static id czfMakeSpoofedHeading(void) {
    czfRefreshSpoofValuesIfNeeded();
    BOOL enabled;
    @synchronized (czfSpoofStateLock) {
        enabled = czfHeadingSpoofEnabled;
    }
    if (!enabled) return nil;
    @try {
        if (!czfBuildFakeHeadingClass()) return nil;
        id heading = ((id (*)(id, SEL))objc_msgSend)((id)czfFakeHeadingClass, @selector(alloc));
        if (heading == nil) return nil;
        heading = ((id (*)(id, SEL))objc_msgSend)(heading, @selector(init));
        return heading;
    } @catch (NSException *exception) {
        return nil;
    }
}

// --- CLLocationManager 本体出口 ---
static IMP czfOrigLocationIMP = NULL;
static IMP czfOrigHeadingIMP = NULL;
static IMP czfOrigSetDelegateIMP = NULL;

static id czfHook_Heading(id self, SEL _cmd) {
    @try {
        id spoofed = czfMakeSpoofedHeading();
        if (spoofed != nil) return spoofed;
    } @catch (NSException *exception) {
        // 落到下面调原实现
    }
    if (czfOrigHeadingIMP != NULL) {
        return ((id (*)(id, SEL))czfOrigHeadingIMP)(self, _cmd);
    }
    return nil;
}

static id czfHook_Location(id self, SEL _cmd) {
    @try {
        id spoofed = czfMakeSpoofedLocation();
        if (spoofed != nil) return spoofed;
    } @catch (NSException *exception) {
        // 落到下面调原实现
    }
    if (czfOrigLocationIMP != NULL) {
        return ((id (*)(id, SEL))czfOrigLocationIMP)(self, _cmd);
    }
    return nil;
}

// --- delegate 回调换实现 ---
// delegate 是客 App 自己的类（每个 App 都不一样），钩法：
// hook 住 CLLocationManager 的 setDelegate:，有人设 delegate
// 时顺手把那个类的两个定位回调换成下面的替换实现。原实现
// 按（类, SEL）存表，替换实现里按 self 的类逐级往父类找
// （swizzle 挂在父类、self 是子类实例时也找得到）。同一类
// 只换一次（换过的类记名）。方法是从父类继承来的时候用
// class_addMethod 在本类上落替换实现，不动父类的 Method
// （免得殃及其他共用父类的类）。
static NSMutableDictionary *czfDelegateOrigIMPs = nil;
static NSMutableSet *czfSwizzledDelegateClassNames = nil;

static NSString *czfOrigKey(Class cls, SEL sel) {
    return [NSString stringWithFormat:@"%s|%s", class_getName(cls), sel_getName(sel)];
}

static IMP czfLookupDelegateOrig(Class cls, SEL sel) {
    Class c = cls;
    while (c != Nil) {
        NSValue *v = czfDelegateOrigIMPs[czfOrigKey(c, sel)];
        if (v != nil) return (IMP)[v pointerValue];
        c = class_getSuperclass(c);
    }
    return NULL;
}

static IMP czfInstallDelegateHook(Class cls, SEL sel, IMP newIMP) {
    Method m = class_getInstanceMethod(cls, sel);
    if (m == NULL) return NULL;
    BOOL direct = NO;
    unsigned int count = 0;
    Method *list = class_copyMethodList(cls, &count);
    if (list != NULL) {
        for (unsigned int i = 0; i < count; i++) {
            if (method_getName(list[i]) == sel) { direct = YES; break; }
        }
        free(list);
    }
    if (direct) {
        return method_setImplementation(m, newIMP);
    }
    IMP orig = method_getImplementation(m);
    if (class_addMethod(cls, sel, newIMP, method_getTypeEncoding(m))) {
        return orig;
    }
    return NULL;
}

static void czfHook_didUpdateLocations(id self, SEL _cmd, id manager, NSArray *locations) {
    IMP orig = czfLookupDelegateOrig(object_getClass(self), _cmd);
    if (orig == NULL) return;
    NSArray *forward = locations;
    @try {
        id spoofed = czfMakeSpoofedLocation();
        if (spoofed != nil) forward = @[spoofed];
    } @catch (NSException *exception) {
        forward = locations;
    }
    ((void (*)(id, SEL, id, NSArray *))orig)(self, _cmd, manager, forward);
}

static void czfHook_didUpdateToLocation(id self, SEL _cmd, id manager, id newLocation, id oldLocation) {
    IMP orig = czfLookupDelegateOrig(object_getClass(self), _cmd);
    if (orig == NULL) return;
    id forward = newLocation;
    @try {
        id spoofed = czfMakeSpoofedLocation();
        if (spoofed != nil) forward = spoofed;
    } @catch (NSException *exception) {
        forward = newLocation;
    }
    ((void (*)(id, SEL, id, id, id))orig)(self, _cmd, manager, forward, oldLocation);
}

static void czfHook_didUpdateHeading(id self, SEL _cmd, id manager, id newHeading) {
    IMP orig = czfLookupDelegateOrig(object_getClass(self), _cmd);
    if (orig == NULL) return;
    id forward = newHeading;
    @try {
        id spoofed = czfMakeSpoofedHeading();
        if (spoofed != nil) forward = spoofed;
    } @catch (NSException *exception) {
        forward = newHeading;
    }
    ((void (*)(id, SEL, id, id))orig)(self, _cmd, manager, forward);
}

static void czfSwizzleLocationDelegate(id delegate) {
    if (delegate == nil) return;
    Class cls = object_getClass(delegate);
    if (cls == Nil) return;
    NSString *classKey = [NSString stringWithUTF8String:class_getName(cls)];
    if ([czfSwizzledDelegateClassNames containsObject:classKey]) return;
    [czfSwizzledDelegateClassNames addObject:classKey];
    SEL selLocations = @selector(locationManager:didUpdateLocations:);
    if (class_getInstanceMethod(cls, selLocations) != NULL) {
        IMP orig = czfInstallDelegateHook(cls, selLocations, (IMP)czfHook_didUpdateLocations);
        if (orig != NULL) {
            czfDelegateOrigIMPs[czfOrigKey(cls, selLocations)] = [NSValue valueWithPointer:(void *)orig];
        }
    }
    // 朝向回调（第七十八版）：与定位回调同款挂法；朝向开
    // 关没开时 czfMakeSpoofedHeading 回 nil、原样透传。
    SEL selHeading = @selector(locationManager:didUpdateHeading:);
    if (class_getInstanceMethod(cls, selHeading) != NULL) {
        IMP orig = czfInstallDelegateHook(cls, selHeading, (IMP)czfHook_didUpdateHeading);
        if (orig != NULL) {
            czfDelegateOrigIMPs[czfOrigKey(cls, selHeading)] = [NSValue valueWithPointer:(void *)orig];
        }
    }
    SEL selToLocation = @selector(locationManager:didUpdateToLocation:fromLocation:);
    if (class_getInstanceMethod(cls, selToLocation) != NULL) {
        IMP orig = czfInstallDelegateHook(cls, selToLocation, (IMP)czfHook_didUpdateToLocation);
        if (orig != NULL) {
            czfDelegateOrigIMPs[czfOrigKey(cls, selToLocation)] = [NSValue valueWithPointer:(void *)orig];
        }
    }
}

static void czfHook_SetDelegate(id self, SEL _cmd, id delegate) {
    if (czfOrigSetDelegateIMP != NULL) {
        ((void (*)(id, SEL, id))czfOrigSetDelegateIMP)(self, _cmd, delegate);
    }
    @try {
        czfSwizzleLocationDelegate(delegate);
    } @catch (NSException *exception) {
        // delegate 已按原样设好，换回调失败不影响定位本身
    }
}

static IMP czfReplaceInstanceMethod(Class cls, SEL sel, IMP newIMP) {
    if (cls == Nil || sel == NULL || newIMP == NULL) return NULL;
    Method m = class_getInstanceMethod(cls, sel);
    if (m == NULL) return NULL;
    return method_setImplementation(m, newIMP);
}

void LocationSpoofHookInit(double latitude, double longitude) {
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;

    // 装钩前二次校验：纬度 -90...90、经度 -180...180 才装；
    // NaN 的范围比较恒为 false、无穷超界，都会在这里被拒，
    // 不合法直接不装钩子（客端读真实定位）。
    if (!(latitude >= -90.0 && latitude <= 90.0 && longitude >= -180.0 && longitude <= 180.0)) {
        return;
    }

    Class managerClass = objc_getClass("CLLocationManager");
    czfCLLocationClass = objc_getClass("CLLocation");
    if (managerClass == Nil || czfCLLocationClass == Nil) {
        dlopen("/System/Library/Frameworks/CoreLocation.framework/CoreLocation", RTLD_NOW);
        managerClass = objc_getClass("CLLocationManager");
        czfCLLocationClass = objc_getClass("CLLocation");
    }
    if (managerClass == Nil || czfCLLocationClass == Nil) return;
    // 朝向类拿不到只影响朝向伪造，定位伪造照常装。
    czfCLHeadingClass = objc_getClass("CLHeading");

    if (czfSpoofStateLock == nil) czfSpoofStateLock = [NSObject new];
    czfSpoofedLatitude = latitude;
    czfSpoofedLongitude = longitude;
    czfDelegateOrigIMPs = [NSMutableDictionary dictionary];
    czfSwizzledDelegateClassNames = [NSMutableSet set];
    czfLocationSpoofEnabled = YES;

    czfOrigLocationIMP = czfReplaceInstanceMethod(managerClass, @selector(location), (IMP)czfHook_Location);
    czfOrigHeadingIMP = czfReplaceInstanceMethod(managerClass, @selector(heading), (IMP)czfHook_Heading);
    czfOrigSetDelegateIMP = czfReplaceInstanceMethod(managerClass, @selector(setDelegate:), (IMP)czfHook_SetDelegate);

    // 热切换（第七十八版）：经典启动路里 $HOME 已被重定向
    // 到容器数据夹、LCContainerInfo.plist 就在那儿（启动时
    // 读的正是它）；文件在就记下路径与 mtime 当重读源。扩
    // 展路 $HOME 下没这个文件，记不上、维持启动值。
    const char *homeDir = getenv("HOME");
    if (homeDir != NULL && homeDir[0] != '\0') {
        NSString *path = [[NSString stringWithUTF8String:homeDir] stringByAppendingPathComponent:@"LCContainerInfo.plist"];
        struct stat st;
        if (stat(path.fileSystemRepresentation, &st) == 0) {
            czfInfoPlistPath = [path copy];
            czfInfoPlistMtimeSec = (long long)st.st_mtimespec.tv_sec;
            czfInfoPlistMtimeNsec = st.st_mtimespec.tv_nsec;
        }
    }
}

// 设朝向（第七十八版）：LCBootstrap 在装钩后调，值来自同
// 一份 plist；角度 0<=deg<360 才启用（360 归一到 0；NaN
// 范围比较恒 false 自然拒），没设/非法就保持未启用、
// heading 行为与没有这个功能时逐字一致。运行中改值走
// 上面的 plist 重读路，不经这里。
void LocationSpoofSetHeading(bool enabled, double degrees) {
    if (czfSpoofStateLock == nil) czfSpoofStateLock = [NSObject new];
    BOOL valid = (degrees >= 0.0 && degrees < 360.0) || degrees == 360.0;
    @synchronized (czfSpoofStateLock) {
        if (enabled && valid) {
            czfHeadingSpoofEnabled = YES;
            czfSpoofedHeading = (degrees == 360.0) ? 0.0 : degrees;
        } else {
            czfHeadingSpoofEnabled = NO;
        }
    }
}
