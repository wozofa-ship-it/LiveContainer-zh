#if TRANSPARENT_WIDGET_SIDELOAD
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "CZFWidgetClearBackdrop.h"

// v176（移植自 Daymark 1.1.5 的 SideloadWidgetBackdrop，用户
// 2026-12-06 亲点）：「固定 App · 透明」变体（kind
// CZFPinnedAppsClearWidget）的系统级无底。
// v177：按 Daymark 官方《透明小组件接入》文档对齐两处——
// ①本文件整体由侧载构建宏 TRANSPARENT_WIDGET_SIDELOAD 门控
// （WidgetExtension target 的 GCC_PREPROCESSOR_DEFINITIONS
// 定义、Swift 侧同名 Active Compilation Conditions 守 init
// 调用），与 Daymark 的 #if DAYMARK_SIDELOAD 同款；②目标
// kind 改为运行时读扩展 Info.plist 的 TransparentWidgetKinds
// 数组（文档规定的配置点），键缺失/为空才退回内置默认 kind
// CZFPinnedAppsClearWidget，不让 plist 事故把钩子静默弄丢。
//
// 原理：iOS 17+ 公开 API 只有 containerBackgroundRemovable，
// 它只在着色/透明外观等场景摘组件背景，默认（全彩）外观下
// 系统仍垫默认底卡（v165 真机实证）；真正让系统不画底的是
// Chronos 描述符 CHSWidgetDescriptor 上的 transparent 标记，
// 没有公开设置口。本文件在小组件扩展进程里 swizzle
// WidgetKit 私有 XPC 服务端 getAllCurrentDescriptorsWithCompletion:，
// 系统来取描述符时把目标 kind 的那份改成 transparent=YES、
// preferredBackgroundStyle=1、backgroundRemovable=YES 再交回
// 去——系统据此不画底卡，组件内容直接浮在真壁纸上。不需要
// 截图、不需要选壁纸图、不挑摆放位置（代价是只限自签场景：
// 私有类名/私有 setter/运行时 swizzle，商店构建不可用，LC
// 本就是自签分发）。
//
// 安全口径与 Daymark 一致：类、方法、参数个数、setter 响应
// 性逐项自检，任一对不上就原样放行不装钩子；改写走
// NSKeyedArchiver（secure coding）往返，异常兜底回原始描述
// 符集——最坏情况透明变体退回普通底卡，不崩、不白屏。
// Daymark 还把状态写进 App Group plist 供主 App 显示；LC 的
// App Group 是构建变量（自签时被签名工具改写、无固定值可
// 硬编码）且本版删了设置页入口、无消费方，故只留 NSLog。

static NSString *const CZFClearWidgetKind = @"CZFPinnedAppsClearWidget";

// v177：目标 kind 清单以扩展 Info.plist 的 TransparentWidgetKinds
// 数组为准（文档口径，字符串须与 Swift 的 Widget kind 逐字
// 一致）；键缺失、非数组或全为空串时退回内置默认 kind，保证
// 钩子不因 plist 配置事故静默 no-op。
static NSSet<NSString *> *CZFTransparentWidgetKinds(void) {
    static NSSet<NSString *> *kinds = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableSet<NSString *> *set = [NSMutableSet set];
        id configured = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"TransparentWidgetKinds"];
        if ([configured isKindOfClass:NSArray.class]) {
            for (id entry in (NSArray *)configured) {
                if ([entry isKindOfClass:NSString.class] && [(NSString *)entry length] > 0) {
                    [set addObject:(NSString *)entry];
                }
            }
        }
        if (set.count == 0) { [set addObject:CZFClearWidgetKind]; }
        kinds = [set copy];
    });
    return kinds;
}

@interface CZFWidgetClearBackdropArchive : NSObject <NSKeyedArchiverDelegate>
@property(nonatomic) BOOL changed;
@property(nonatomic) BOOL foundClear;
@end

@implementation CZFWidgetClearBackdropArchive

- (id)archiver:(NSKeyedArchiver *)archiver willEncodeObject:(id)object {
    if (self.changed) { return object; }
    Class widgetDescriptor = NSClassFromString(@"CHSWidgetDescriptor");
    SEL kind = NSSelectorFromString(@"kind");
    if (widgetDescriptor == Nil || ![object isKindOfClass:widgetDescriptor] ||
        ![object respondsToSelector:kind] || ![object respondsToSelector:@selector(mutableCopy)]) {
        return object;
    }
    id name = ((id (*)(id, SEL))[object methodForSelector:kind])(object, kind);
    if (![CZFTransparentWidgetKinds() containsObject:name]) { return object; }
    self.foundClear = YES;

    id descriptor = [object mutableCopy];
    SEL transparent = NSSelectorFromString(@"setTransparent:");
    SEL style = NSSelectorFromString(@"setPreferredBackgroundStyle:");
    SEL removable = NSSelectorFromString(@"setBackgroundRemovable:");
    if (![descriptor respondsToSelector:transparent] || ![descriptor respondsToSelector:style]) {
        return object;
    }
    if ([descriptor respondsToSelector:removable]) {
        ((void (*)(id, SEL, BOOL))[descriptor methodForSelector:removable])(descriptor, removable, YES);
    }
    ((void (*)(id, SEL, BOOL))[descriptor methodForSelector:transparent])(descriptor, transparent, YES);
    ((void (*)(id, SEL, NSUInteger))[descriptor methodForSelector:style])(descriptor, style, 1);
    self.changed = YES;
    return descriptor;
}

@end

typedef void (^CZFDescriptorReply)(id);
static void (*originalDescriptors)(id, SEL, CZFDescriptorReply);

static void recordBackdropState(NSString *state) {
    NSLog(@"[LC] Clear widget no-background status: %@", state);
}

static void fetchDescriptors(id extension, SEL selector, CZFDescriptorReply reply) {
    originalDescriptors(extension, selector, ^(id result) {
        id updated = nil;
        @try {
            CZFWidgetClearBackdropArchive *backdrop = [CZFWidgetClearBackdropArchive new];
            NSKeyedArchiver *archive = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
            archive.delegate = backdrop;
            [result encodeWithCoder:archive];
            [archive finishEncoding];
            if (backdrop.changed) {
                NSKeyedUnarchiver *decoder = [[NSKeyedUnarchiver alloc] initForReadingFromData:archive.encodedData error:NULL];
                if (decoder != nil) {
                    decoder.requiresSecureCoding = YES;
                    updated = [[[result class] alloc] initWithCoder:decoder];
                    [decoder finishDecoding];
                }
                recordBackdropState(updated != nil ? @"sent" : @"encodingFailed");
            } else if (backdrop.foundClear) {
                recordBackdropState(@"unsupported");
            }
        } @catch (NSException *exception) {
            updated = nil;
            recordBackdropState(@"encodingFailed");
        }
        reply(updated ?: result);
    });
}

static void installBackdropHandler(BOOL reportIfUnavailable) {
    @synchronized (CZFWidgetClearBackdropArchive.class) {
        if (originalDescriptors != NULL) { return; }
        Class server = NSClassFromString(@"_TtCC9WidgetKit24WidgetExtensionXPCServer14ExportedObject");
        SEL selector = NSSelectorFromString(@"getAllCurrentDescriptorsWithCompletion:");
        Method method = class_getInstanceMethod(server, selector);
        if (method != NULL && method_getNumberOfArguments(method) == 3) {
            originalDescriptors = (void (*)(id, SEL, CZFDescriptorReply))method_getImplementation(method);
            method_setImplementation(method, (IMP)fetchDescriptors);
        } else if (reportIfUnavailable) {
            recordBackdropState(@"unsupported");
        }
    }
}

@implementation CZFWidgetClearBackdropArchive (Registration)

+ (void)load {
    installBackdropHandler(NO);
}

@end

void CZFInstallWidgetClearBackdrop(void) {
    installBackdropHandler(YES);
}
#endif // TRANSPARENT_WIDGET_SIDELOAD
