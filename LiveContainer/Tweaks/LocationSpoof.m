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
//  没覆盖（如实登记）：区域监控（region monitoring）的
//  didEnterRegion/didExitRegion 等回调传的是 CLRegion 不是
//  坐标、伪造进出事件是另一回事，本阶段不动；航向回调
//  didUpdateHeading 传 CLHeading，同样不动（伪装位置的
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

// 造一个伪装 CLLocation：经纬度是设定值；水平精度 5 米
// （良好 GPS 定位的常见量级）；海拔 0、垂直精度 -1、航向
// 与速度 -1——CLLocation 语义里这几项负数即“无效”，不编
// 造假的移动数据；时间戳取调用当下（客 App 常查时间戳新
// 鲜度，旧时间戳会被当过期定位丢弃）。初始化器走
// objc_msgSend 直调（公开初始化器
// initWithCoordinate:altitude:horizontalAccuracy:
// verticalAccuracy:course:speed:timestamp:）。
static id czfMakeSpoofedLocation(void) {
    if (!czfLocationSpoofEnabled || czfCLLocationClass == Nil) return nil;
    @try {
        CZFCoordinate coord;
        coord.latitude = czfSpoofedLatitude;
        coord.longitude = czfSpoofedLongitude;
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

// --- CLLocationManager 本体两个出口 ---
static IMP czfOrigLocationIMP = NULL;
static IMP czfOrigSetDelegateIMP = NULL;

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

    czfSpoofedLatitude = latitude;
    czfSpoofedLongitude = longitude;
    czfDelegateOrigIMPs = [NSMutableDictionary dictionary];
    czfSwizzledDelegateClassNames = [NSMutableSet set];
    czfLocationSpoofEnabled = YES;

    czfOrigLocationIMP = czfReplaceInstanceMethod(managerClass, @selector(location), (IMP)czfHook_Location);
    czfOrigSetDelegateIMP = czfReplaceInstanceMethod(managerClass, @selector(setDelegate:), (IMP)czfHook_SetDelegate);
}
