@import CommonCrypto;
@import MachO;

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LCAppInfo.h"
#import "LCUtils.h"
#import "../../LiveContainer/LCSharedUtils.h"
#import "../../LiveContainer/Localization.h"

// 图标进程内缓存（H-6）：原来只有实例级 _cachedIcon/_cachedIconDark，
// LCAppInfo 每次扫包都新建实例，实例缓存活不过一次扫描；磁盘缓存
// （LCAppIconLight/Dark.png）又要读盘解码。加一层 NSCache，键与
// 磁盘缓存同口径（bundle 路径 + 明/暗），命中直接返回；清除图标
// 缓存时一并逐出。
static NSCache<NSString *, UIImage *> *LCAppInfoIconCache(void) {
    static NSCache<NSString *, UIImage *> *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 200;
    });
    return cache;
}

// 第一百二十八版：图标生成兜底解析——IconServices 生成返 nil
// 时（用户 2026-12-02 19:18 实报：刚装完的 GitVault 在网格里
// 一直是占位灰块，同页其他 App 图标正常），按 Info.plist 的图
// 标声明自己找图，找到就走原路存盘缓存（LCAppIconLight/Dark
// .png），下次起全走快路径。两路：
// ① 松散图标文件：CFBundleIcons / CFBundleIcons~ipad 的
//    CFBundlePrimaryIcon → CFBundleIconFiles（旧式再加
//    CFBundleIconFile），逐个试 @3x/@2x/.png 后缀，高分优先；
// ② Asset Catalog：CFBundleIconName（缺省 AppIcon）用
//    NSBundle 按名取图（与本地 IPA 文件夹 extractIpaInfo 的
//    已验证路同款），明暗按 traitCollection 选变体。
// 两路都取不到才返 nil，调用方保持占位（cell 侧另有重试）。
static UIImage *CZFFallbackIconFromBundleContents(NSString *bundlePath, NSDictionary *infoPlist, BOOL isDarkIcon) {
    if (bundlePath.length == 0 || ![infoPlist isKindOfClass:NSDictionary.class]) {
        return nil;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSString *> *baseNames = [NSMutableArray array];
    for (NSString *iconsKey in @[@"CFBundleIcons", @"CFBundleIcons~ipad"]) {
        NSDictionary *icons = infoPlist[iconsKey];
        NSDictionary *primary = [icons isKindOfClass:NSDictionary.class] ? icons[@"CFBundlePrimaryIcon"] : nil;
        NSArray *files = [primary isKindOfClass:NSDictionary.class] ? primary[@"CFBundleIconFiles"] : nil;
        if ([files isKindOfClass:NSArray.class]) {
            for (id f in files) {
                if ([f isKindOfClass:NSString.class]) {
                    [baseNames addObject:f];
                }
            }
        }
    }
    if ([infoPlist[@"CFBundleIconFile"] isKindOfClass:NSString.class]) {
        [baseNames addObject:infoPlist[@"CFBundleIconFile"]];
    }
    for (NSString *base in baseNames) {
        NSArray<NSString *> *candidates;
        if (base.pathExtension.length > 0) {
            candidates = @[base];
        } else {
            candidates = @[
                [base stringByAppendingString:@"@3x.png"],
                [base stringByAppendingString:@"@2x.png"],
                [base stringByAppendingString:@".png"],
                [base stringByAppendingString:@"@3x"],
                [base stringByAppendingString:@"@2x"],
            ];
        }
        for (NSString *name in candidates) {
            NSString *path = [bundlePath stringByAppendingPathComponent:name];
            if ([fm fileExistsAtPath:path]) {
                UIImage *img = [UIImage imageWithContentsOfFile:path];
                if (img) {
                    return img;
                }
            }
        }
    }
    NSString *iconName = nil;
    NSDictionary *icons = infoPlist[@"CFBundleIcons"];
    NSDictionary *primary = [icons isKindOfClass:NSDictionary.class] ? icons[@"CFBundlePrimaryIcon"] : nil;
    if ([primary isKindOfClass:NSDictionary.class] && [primary[@"CFBundleIconName"] isKindOfClass:NSString.class]) {
        iconName = primary[@"CFBundleIconName"];
    } else if ([infoPlist[@"CFBundleIconName"] isKindOfClass:NSString.class]) {
        iconName = infoPlist[@"CFBundleIconName"];
    }
    NSBundle *bundle = [NSBundle bundleWithPath:bundlePath];
    if (bundle) {
        UITraitCollection *traits = [UITraitCollection traitCollectionWithUserInterfaceStyle:isDarkIcon ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight];
        NSArray<NSString *> *names = iconName ? @[iconName, @"AppIcon"] : @[@"AppIcon"];
        for (NSString *name in names) {
            UIImage *img = [UIImage imageNamed:name inBundle:bundle compatibleWithTraitCollection:traits];
            if (img) {
                return img;
            }
        }
    }
    return nil;
}


@implementation LCAppInfo

- (instancetype)initWithBundlePath:(NSString*)bundlePath {
    self = [super init];
    self.isShared = false;
	if(self) {
        _bundlePath = bundlePath;
        _infoPlist = [NSMutableDictionary dictionaryWithContentsOfFile:[NSString stringWithFormat:@"%@/Info.plist", bundlePath]];
        _info = [NSMutableDictionary dictionaryWithContentsOfFile:[NSString stringWithFormat:@"%@/LCAppInfo.plist", bundlePath]];
        if(!_info) {
            _info = [[NSMutableDictionary alloc] init];
        }
        if(!_infoPlist) {
            _infoPlist = [[NSMutableDictionary alloc] init];
        }
        
        // migrate old appInfo
        if(_infoPlist[@"LCPatchRevision"] && [_info count] == 0) {
            NSArray* lcAppInfoKeys = @[
                @"LCPatchRevision",
                @"LCOrignalBundleIdentifier",
                @"LCDataUUID",
                @"LCTweakFolder",
                @"LCJITLessSignID",
                @"LCSelectedLanguage",
                @"LCExpirationDate",
                @"LCTeamId",
                @"isJITNeeded",
                @"isLocked",
                @"isHidden",
                @"doUseLCBundleId",
                @"doSymlinkInbox",
                @"bypassAssertBarrierOnQueue",
                @"signer",
                @"LCOrientationLock",
                @"cachedColor",
                @"LCContainers",
                @"hideLiveContainer",
                @"jitLaunchScriptJs"
            ];
            for(NSString* key in lcAppInfoKeys) {
                _info[key] = _infoPlist[key];
                [_infoPlist removeObjectForKey:key];
            }
            [_infoPlist writeBinToFile:[NSString stringWithFormat:@"%@/Info.plist", bundlePath] atomically:YES];
            [self save];
        }
        
        // fix bundle id and execName if crash when signing
        if (_infoPlist[@"LCBundleIdentifier"]) {
            _infoPlist[@"CFBundleExecutable"] = _infoPlist[@"LCBundleExecutable"];
            _infoPlist[@"CFBundleIdentifier"] = _infoPlist[@"LCBundleIdentifier"];
            [_infoPlist removeObjectForKey:@"LCBundleExecutable"];
            [_infoPlist removeObjectForKey:@"LCBundleIdentifier"];
            [_infoPlist writeBinToFile:[NSString stringWithFormat:@"%@/Info.plist", bundlePath] atomically:YES];
        }

        _autoSaveDisabled = false;
    }
    return self;
}

- (void)setBundlePath:(NSString*)newBundlePath {
    _bundlePath = newBundlePath;
}

- (NSMutableArray<NSString *>*)urlSchemes {
    // O-27：惰性缓存一次——_infoPlist 初始化后只读不写（setBundlePath
    // 只换路径、不重载 plist；CFBundleURLTypes 全仓无人改），scheme
    // 表不会变，无需失效。深链/JIT 全量扫 App 时每 App 原来都重走
    // 一遍 CFBundleURLTypes。调用方只读返回的数组（contains /
    // addObjects(from:) 与 removeObjects(in:) 的实参），无人原地
    // 改它，直接返回缓存实例。并发各算各的、同内容，后写胜出，
    // 与 _cachedIcon 同款无锁写法。
    if (_cachedURLSchemes) {
        return _cachedURLSchemes;
    }
    // find all url schemes
    NSMutableArray* urlSchemes = [[NSMutableArray alloc] init];
    int nowSchemeCount = 0;
    // 坏包兜底：CFBundleURLTypes 里混进非数组/非字典/非字符串时，
    // 原来直接发消息给错误类型（unrecognized selector）或在
    // Swift 侧 as! 闪退，且每次冷启动都崩；逐层验类型，坏的跳过。
    if ([_infoPlist[@"CFBundleURLTypes"] isKindOfClass:[NSArray class]]) {
        NSArray* urlTypes = _infoPlist[@"CFBundleURLTypes"];

        for(int i = 0; i < [urlTypes count]; ++i) {
            NSDictionary* nowUrlType = [urlTypes objectAtIndex:i];
            if (![nowUrlType isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            if (!nowUrlType[@"CFBundleURLSchemes"]){
                continue;
            }
            NSArray *schemes = nowUrlType[@"CFBundleURLSchemes"];
            if (![schemes isKindOfClass:[NSArray class]]) {
                continue;
            }
            for(int j = 0; j < [schemes count]; ++j) {
                NSString *scheme = [schemes objectAtIndex:j];
                if (![scheme isKindOfClass:[NSString class]]) {
                    continue;
                }
                [urlSchemes insertObject:scheme atIndex:nowSchemeCount];
                ++nowSchemeCount;
            }
        }
    }

    _cachedURLSchemes = urlSchemes;
    return urlSchemes;
}

- (NSString*)displayName {
    // 多开自定义名：优先于包内原名。列表、备份文件夹、恢复匹配
    // 全走 displayName，所以一个自定义名就同时分清了 App 和备份，
    // 不用各处另起一套名字；没设时原样走包内名，老 App 不变。
    // 3.8.492（L10）：坏包兜底（urlSchemes 同款，L0 只修了那
    // 处）：CFBundleDisplayName/CFBundleName/CFBundleExecutable
    // 若不是字符串（手改过的 Info.plist），直接 return 会把
    // NSNumber 交给 Swift 的 String 桥接当场闪退，且冷启动扫
    // 包每次都崩；逐层验类型，非字符串就往下一档落。
    NSString* custom = _info[@"LCCustomDisplayName"];
    if ([custom isKindOfClass:[NSString class]] && ![custom isEqualToString:@""]) {
        return custom;
    }
    if ([_infoPlist[@"CFBundleDisplayName"] isKindOfClass:[NSString class]]) {
        return _infoPlist[@"CFBundleDisplayName"];
    } else if ([_infoPlist[@"CFBundleName"] isKindOfClass:[NSString class]]) {
        return _infoPlist[@"CFBundleName"];
    } else if ([_infoPlist[@"CFBundleExecutable"] isKindOfClass:[NSString class]]) {
        return _infoPlist[@"CFBundleExecutable"];
    } else {
        return @"App 已损坏，请重新安装";
    }
}

- (NSString*)version {
    // 3.8.492（L10）：同 displayName 的坏包兜底——非字符串
    // 的版本号不直接返回，落到 CFBundleVersion 再落 Unknown。
    NSString* version = _infoPlist[@"CFBundleShortVersionString"];
    if (![version isKindOfClass:[NSString class]]) {
        version = _infoPlist[@"CFBundleVersion"];
    }
    if([version isKindOfClass:[NSString class]]) {
        return version;
    } else {
        return @"Unknown";
    }
}

// 构建号（只升 build 的更新靠它检出）：读 CFBundleVersion，
// 缺省按 0（比较时缺 build 即 0，与 czfIsNewerVersion 对齐）。
- (NSString*)buildVersion {
    NSString* build = _infoPlist[@"CFBundleVersion"];
    if ([build isKindOfClass:[NSString class]]) {
        return build;
    } else {
        return @"0";
    }
}

// 最低系统要求：读已解析的 Info.plist 的 MinimumOSVersion
//（与装前预览同键同源，复用 _infoPlist、不重读文件）；
// 非字符串或缺失返回 nil，详情页据此整行不显，不编造默认值。
- (NSString*)minimumOSVersion {
    NSString* minOS = _infoPlist[@"MinimumOSVersion"];
    if ([minOS isKindOfClass:[NSString class]]) {
        return minOS;
    } else {
        return nil;
    }
}

- (NSString*)bundleIdentifier {
    NSString* ans = nil;
    if([self doUseLCBundleId]) {
        ans = _info[@"LCOrignalBundleIdentifier"];
    } else {
        ans = _infoPlist[@"CFBundleIdentifier"];
    }
    // 3.8.492（L10）：同 displayName 的坏包兜底——非字符串
    // 的 Bundle ID 不直接返回，落 Unknown（Swift 侧 String
    // 桥接非字符串对象会闪退；原来只判了 nil）。
    if([ans isKindOfClass:[NSString class]]) {
        return ans;
    } else {
        return @"Unknown";
    }
}

- (NSString*)dataUUID {
    return _info[@"LCDataUUID"];
}

- (NSString*)tweakFolder {
    return _info[@"LCTweakFolder"];
}

- (void)setDataUUID:(NSString *)uuid {
    _info[@"LCDataUUID"] = uuid;
    [self save];
}

- (void)setTweakFolder:(NSString *)tweakFolder {
    _info[@"LCTweakFolder"] = tweakFolder;
    [self save];
}

- (NSString*)selectedLanguage {
    return _info[@"LCSelectedLanguage"];
}

- (void)setSelectedLanguage:(NSString *)selectedLanguage {
    if([selectedLanguage isEqualToString: @""]) {
        _info[@"LCSelectedLanguage"] = nil;
    } else {
        _info[@"LCSelectedLanguage"] = selectedLanguage;
    }
    
    [self save];
}

- (NSString*)bundlePath {
    return _bundlePath;
}

- (NSMutableDictionary*)info {
    return _info;
}

- (UIImage*)iconIsDarkIcon:(BOOL)isDarkIcon {
    // 第五十五版：有自定义图标时明暗都返它（用户选的图不分
    // 明暗），排在所有缓存之前查，免得旧默认图标从任一层
    // 缓存漏回来。
    UIImage *czfCustom = [self czfCustomIcon];
    if (czfCustom) {
        return czfCustom;
    }
    // H-6：先查进程内 NSCache（键 = bundle 路径 + 明/暗，与磁盘
    // 缓存 LCAppIconLight/Dark.png 同口径），命中直接返回，不再
    // 读盘解码。
    NSString *czfCacheKey = [_bundlePath stringByAppendingString:isDarkIcon ? @"#dark" : @"#light"];
    UIImage *czfCachedIcon = [LCAppInfoIconCache() objectForKey:czfCacheKey];
    if (czfCachedIcon) {
        return czfCachedIcon;
    }
    // if icon is already loaded in memory, return it
    if(_cachedIcon && !isDarkIcon) {
        return _cachedIcon;
    } else if (_cachedIconDark && isDarkIcon) {
        return _cachedIconDark;
    }
    
    // check if icon is cached on disk
    UIImage* uiIcon;
    NSString* cachedIconPath;
    if(isDarkIcon) {
        cachedIconPath = [_bundlePath stringByAppendingPathComponent:@"LCAppIconDark.png"];
    } else {
        cachedIconPath = [_bundlePath stringByAppendingPathComponent:@"LCAppIconLight.png"];
    }
    NSURL* cachedIconUrl = [NSURL fileURLWithPath:cachedIconPath];
    
    if([NSFileManager.defaultManager fileExistsAtPath:cachedIconPath]) {
        CGImageRef imageRef = loadCGImageFromURL(cachedIconUrl);
        // 3.8.492（L10）：loadCGImageFromURL 返 retained 的
        // CGImageRef（头注释写明调用方负责 CFRelease），
        // UIImage 只 retain 不接管——原来从不释放，每次磁盘
        // 命中漏一张 CGImage。建完 UIImage 立刻放掉。
        if (imageRef) {
            uiIcon = [UIImage imageWithCGImage:imageRef];
            CFRelease(imageRef);
        }
    }
    
    // generate and save icon cache to disk
    if(!uiIcon) {
        uiIcon = [UIImage generateIconForBundleURL:[NSURL fileURLWithPath:_bundlePath] style:isDarkIcon hasBorder:YES];
        // 第一百二十八版：IconServices 生成返 nil 时走兜底解析
        // （见 CZFFallbackIconFromBundleContents）——刚装完的
        // App 若生成赶上装机写盘/签名未稳会返 nil，原来就永
        // 久占位；兜底按 Info.plist 声明找松散图/资产目录图，
        // 找到同样存盘，之后全走快路径。
        if(!uiIcon) {
            uiIcon = CZFFallbackIconFromBundleContents(_bundlePath, _infoPlist, isDarkIcon);
        }
        saveCGImage([uiIcon CGImage], cachedIconUrl);
    }
    
    // cache icon to memory
    if(isDarkIcon) {
        _cachedIconDark = uiIcon;
    } else {
        _cachedIcon = uiIcon;
    }
    // H-6：同时进进程内缓存（uiIcon 为 nil 时不进，NSCache 不收 nil）。
    if (uiIcon) {
        [LCAppInfoIconCache() setObject:uiIcon forKey:czfCacheKey];
    }

    return uiIcon;

}

- (void)clearIconCache {
    NSString* lightModeIconPath = [_bundlePath stringByAppendingPathComponent:@"LCAppIconLight.png"];
    NSString* darkModeIconPath = [_bundlePath stringByAppendingPathComponent:@"LCAppIconDark.png"];
    [NSFileManager.defaultManager removeItemAtPath:lightModeIconPath error:nil];
    [NSFileManager.defaultManager removeItemAtPath:darkModeIconPath error:nil];
    [self setCachedColor:nil];
    [self setCachedColorDark:nil];
    _cachedIcon = nil;
    _cachedIconDark = nil;
    // H-6：清除时一并逐出进程内缓存，否则“清除图标缓存”后
    // 内存里还是旧图。
    [LCAppInfoIconCache() removeObjectForKey:[_bundlePath stringByAppendingString:@"#light"]];
    [LCAppInfoIconCache() removeObjectForKey:[_bundlePath stringByAppendingString:@"#dark"]];
}

// 3.8.602（L136）：App 变了时整表清掉共享图标缓存——键是
// bundle 路径 + 明/暗，覆盖安装/恢复重装都是同路径原位
// 替换，新 LCAppInfo 解图标会直接命中旧图标；per-instance
// 的 clearIconCache 只能清自己的路径，refreshAfterAppChanged
// 不知道是哪个 App 变了，只能整表清（下次按需从磁盘 png
// 重读，代价极小）。
+ (void)czfClearSharedIconCache {
    [LCAppInfoIconCache() removeAllObjects];
}

// 自定义图标（第五十五版，第六十二版迁存储）：覆盖图不再存
// 客 App 的 .app 包内——覆盖安装/更新会把整个 .app 换掉，图
// 跟着 LCAppIconLight/Dark.png 缓存一起丢、要重设。改存与
// Applications 同级的 CZFCustomIcons 目录：本地店在宿主
// Documents 下、共享店在 App Group 的 LiveContainer 下，都在
// 宿主数据区里，客 App 重装不动。键 = 所在店（由 bundlePath
// 往上两级推）+ .app 文件夹名（即 relativeBundlePath 的值）：
// 文件夹名重装时不变、同店内唯一（扫描按文件夹名枚举）；不
// 用 bundleId 做键——同一 bundleId 可同时装在本地店与共享
// 店，且 bundleIdentifier() 还会随 doUseLCBundleId 变口径。
// 读序：新位置优先、旧位置（包内 CZFCustomIcon.png）兜底，
// 老用户已设的图不丢；写只写新位置、写成后顺手删旧残留；
// 恢复默认两处都清。bundlePath 推不出店根（上一级不是
// Applications，如临时解压路径、内置 SideStore）时全部回落
// 旧位置，行为与第五十五版逐字一致。
// 进程内缓存复用同一 NSCache，键 = 路径 + #custom。设置/清除
// 时调 clearIconCache 把默认图标的实例/磁盘/进程内缓存一并
// 逐出，恢复默认后重新生成，不留旧图。
- (NSString *)czfCustomIconStoragePath {
    NSString *czfParent = [_bundlePath stringByDeletingLastPathComponent];
    if (![[czfParent lastPathComponent] isEqualToString:@"Applications"]) {
        return nil;
    }
    NSString *czfRoot = [czfParent stringByDeletingLastPathComponent];
    NSString *czfFileName = [[_bundlePath lastPathComponent] stringByAppendingString:@".png"];
    return [[czfRoot stringByAppendingPathComponent:@"CZFCustomIcons"] stringByAppendingPathComponent:czfFileName];
}

- (NSString *)czfCustomIconPath {
    return [_bundlePath stringByAppendingPathComponent:@"CZFCustomIcon.png"];
}

- (BOOL)czfHasCustomIcon {
    NSFileManager *czfFM = NSFileManager.defaultManager;
    NSString *czfStorage = [self czfCustomIconStoragePath];
    if (czfStorage && [czfFM fileExistsAtPath:czfStorage]) {
        return YES;
    }
    return [czfFM fileExistsAtPath:[self czfCustomIconPath]];
}

- (UIImage *)czfCustomIcon {
    NSString *czfCustomKey = [_bundlePath stringByAppendingString:@"#custom"];
    UIImage *czfCached = [LCAppInfoIconCache() objectForKey:czfCustomKey];
    if (czfCached) {
        return czfCached;
    }
    // 新位置优先、旧位置兜底：任一处读出图就用，读不出（文件
    // 坏了）继续试下一处。
    NSString *czfStorage = [self czfCustomIconStoragePath];
    NSArray<NSString *> *czfCandidates = czfStorage ? @[czfStorage, [self czfCustomIconPath]] : @[[self czfCustomIconPath]];
    for (NSString *czfPath in czfCandidates) {
        if (![NSFileManager.defaultManager fileExistsAtPath:czfPath]) {
            continue;
        }
        UIImage *czfImage = [UIImage imageWithContentsOfFile:czfPath];
        if (czfImage) {
            [LCAppInfoIconCache() setObject:czfImage forKey:czfCustomKey];
            return czfImage;
        }
    }
    return nil;
}

- (BOOL)czfSetCustomIconWithImage:(UIImage *)image {
    if (!image || image.size.width <= 0 || image.size.height <= 0) {
        return NO;
    }
    // 居中裁正方形再缩到 240×240 存 PNG：图标最大显示也就
    // 网格大图标，全尺寸原图（动辄几 MB）不落盘。
    CGSize czfTarget = CGSizeMake(240, 240);
    CGFloat czfScale = MAX(czfTarget.width / image.size.width, czfTarget.height / image.size.height);
    CGSize czfScaled = CGSizeMake(image.size.width * czfScale, image.size.height * czfScale);
    UIGraphicsBeginImageContextWithOptions(czfTarget, NO, 1.0);
    [image drawInRect:CGRectMake((czfTarget.width - czfScaled.width) / 2, (czfTarget.height - czfScaled.height) / 2, czfScaled.width, czfScaled.height)];
    UIImage *czfProcessed = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    NSData *czfData = czfProcessed ? UIImagePNGRepresentation(czfProcessed) : nil;
    if (!czfData) {
        return NO;
    }
    // 第六十二版：只写新位置（先建目录）；写成后顺手删旧位置
    // 残留，免得日后新位置被清掉时旧图又冒出来。新位置写不进
    // （或推不出店根）时回落旧位置，与第五十五版同口径，设图
    // 这件事不会比以前更差。
    NSString *czfStorage = [self czfCustomIconStoragePath];
    BOOL czfWroteStorage = NO;
    if (czfStorage) {
        [NSFileManager.defaultManager createDirectoryAtPath:[czfStorage stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
        czfWroteStorage = [czfData writeToFile:czfStorage atomically:YES];
    }
    if (czfWroteStorage) {
        [NSFileManager.defaultManager removeItemAtPath:[self czfCustomIconPath] error:nil];
    } else if (![czfData writeToFile:[self czfCustomIconPath] atomically:YES]) {
        return NO;
    }
    [LCAppInfoIconCache() setObject:czfProcessed forKey:[_bundlePath stringByAppendingString:@"#custom"]];
    [self clearIconCache];
    return YES;
}

- (void)czfRemoveCustomIcon {
    // 第六十二版：新旧两处都清，恢复默认后任一处都不留图。
    NSString *czfStorage = [self czfCustomIconStoragePath];
    if (czfStorage) {
        [NSFileManager.defaultManager removeItemAtPath:czfStorage error:nil];
    }
    [NSFileManager.defaultManager removeItemAtPath:[self czfCustomIconPath] error:nil];
    [LCAppInfoIconCache() removeObjectForKey:[_bundlePath stringByAppendingString:@"#custom"]];
    [self clearIconCache];
}

- (void)czfDeleteStoredCustomIconFile {
    // 第六十七版：删 App 时收口第六十二版登记的孤儿图——自定义
    // 图标迁到宿主数据区后，删 App 只删 .app 包，新位置的那张
    // PNG 没人清，会一直留着。只按既有店根推导算出这一个文件
    // 删掉（不存在即无操作，删失败静默，不许拖累删 App 主流
    // 程）；不扫目录、不动别的 App 的图；缓存与旧位置都不碰
    // （旧位置在包内随删自灭，实例本身也随即释放）。
    NSString *czfStorage = [self czfCustomIconStoragePath];
    if (czfStorage) {
        [NSFileManager.defaultManager removeItemAtPath:czfStorage error:nil];
    }
}

- (UIImage *)generateLiveContainerWrappedIconWithStyle:(GeneratedIconStyle)style {
    // 第五十五版：加主屏幕/保存图标也用自定义图标打底，
    // 与各列表面同图；没设时原样走包内生成。
    UIImage* icon = [self czfCustomIcon];
    if (!icon) {
        icon = [UIImage generateIconForBundleURL:[NSURL fileURLWithPath:_bundlePath] style:style hasBorder:NO];
    }
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"LCFrameShortcutIcons"]) {
        return icon;
    }

    UIImage *lcIcon = [UIImage imageNamed:@"AppIcon60x60@2x"];
    CGFloat iconXY = (lcIcon.size.width - 40) / 2;
    UIGraphicsBeginImageContextWithOptions(lcIcon.size, NO, 0.0);
    [lcIcon drawInRect:CGRectMake(0, 0, lcIcon.size.width, lcIcon.size.height)];
    CGRect rect = CGRectMake(iconXY, iconXY, 40, 40);
    [[UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:7] addClip];
    [icon drawInRect:rect];
    UIImage *newIcon = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return newIcon;
}

- (NSDictionary *)generateWebClipConfigWithContainerId:(NSString*)containerId iconStyle:(GeneratedIconStyle)style{
    NSString* appClipUrl;
    // .app 文件夹名可能含空格，直接拼出的 Web Clip 链接点开就断；
    // 先 percent-encoding，接收侧 URLComponents queryItems 会解回原名。
    // L60-1：URLQueryAllowedCharacterSet 会放行 &（query 分隔符），
    // 名里带 &（如 H&M.app）时接收侧会从 & 处切断；把 & 排除。
    NSMutableCharacterSet *czfQueryValueAllowed = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
    [czfQueryValueAllowed removeCharactersInString:@"&"];
    NSString *encodedName = [self.bundlePath.lastPathComponent stringByAddingPercentEncodingWithAllowedCharacters:czfQueryValueAllowed];
    if (!encodedName) { encodedName = self.bundlePath.lastPathComponent; }
    if(containerId) {
        appClipUrl = [NSString stringWithFormat:@"livecontainer://livecontainer-launch?bundle-name=%@&container-folder-name=%@", encodedName, containerId];
    } else {
        appClipUrl = [NSString stringWithFormat:@"livecontainer://livecontainer-launch?bundle-name=%@", encodedName];
    }
    
    UIImage* icon = [self generateLiveContainerWrappedIconWithStyle:style];
    // 3.8.492（L10）：图标生成失败时 icon 为 nil（坏包调不通
    // IconServices），UIImagePNGRepresentation(nil) 得 nil，
    // 下面字典字面量里 @"Icon": nil 直接抛异常闪退；调用方
    // （banner/grid 两处 guard let）拦不住方法内部的 crash。
    // 生成失败就给空数据，Web Clip 照常建，图标缺失而已。
    NSData *iconData = UIImagePNGRepresentation(icon);
    if (!iconData) {
        iconData = [NSData data];
    }
    
    NSDictionary *payload = @{
        @"FullScreen": @YES,
        @"Icon": iconData,
        @"IgnoreManifestScope": @YES,
        @"IsRemovable": @YES,
        @"Label": self.displayName,
        @"PayloadDescription": [NSString stringWithFormat:@"Web Clip for launching %@ (%@) in LiveContainer", self.displayName, self.bundlePath.lastPathComponent],
        @"PayloadDisplayName": self.displayName,
        @"PayloadIdentifier": self.bundleIdentifier,
        @"PayloadType": @"com.apple.webClip.managed",
        @"PayloadUUID": NSUUID.UUID.UUIDString,
        @"PayloadVersion": @(1),
        @"Precomposed": @NO,
        @"toPayloadOrganization": @"LiveContainer",
        @"URL": appClipUrl
    };
    return @{
        @"ConsentText": @{
            @"default": [NSString stringWithFormat:@"This profile installs a web clip which opens %@ (%@) in LiveContainer", self.displayName, self.bundlePath.lastPathComponent]
        },
        @"PayloadContent": @[payload],
        @"PayloadDescription": payload[@"PayloadDescription"],
        @"PayloadDisplayName": self.displayName,
        @"PayloadIdentifier": self.bundleIdentifier,
        @"PayloadOrganization": @"LiveContainer",
        @"PayloadRemovalDisallowed": @(NO),
        @"PayloadType": @"Configuration",
        @"PayloadUUID": @"345097fb-d4f7-4a34-ab90-2e3f1ad62eed",
        @"PayloadVersion": @(1),
    };
}

- (void)save {
    if(!_autoSaveDisabled) {
        [_info writeBinToFile:[NSString stringWithFormat:@"%@/LCAppInfo.plist", _bundlePath] atomically:YES];
    }

}

- (void)patchExecAndSignIfNeedWithCompletionHandler:(void(^)(bool success, NSString* errorInfo))completetionHandler progressHandler:(void(^)(NSProgress* progress))progressHandler forceSign:(BOOL)forceSign {
    [NSUserDefaults.standardUserDefaults setObject:@(YES) forKey:@"SigningInProgress"];
    NSString *appPath = self.bundlePath;

    NSMutableDictionary *info = _info;
    NSMutableDictionary *infoPlist = _infoPlist;
    if (!info) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SigningInProgress"];
        completetionHandler(NO, @"Info.plist not found");
        return;
    }
    NSFileManager* fm = NSFileManager.defaultManager;
    NSString *execPath = [NSString stringWithFormat:@"%@/%@", appPath, _infoPlist[@"CFBundleExecutable"]];
    
    // Update patch
    int currentPatchRev = 7;
    bool needPatch = [info[@"LCPatchRevision"] intValue] < currentPatchRev;
    if (needPatch || forceSign) {
        // copy + atomic replace to avoid EXC_BAD_ACCESS (SIGKILL - CODESIGNING)
        NSString *backupPath = [NSString stringWithFormat:@"%@/%@_LiveContainerPatchBackUp", appPath, _infoPlist[@"CFBundleExecutable"]];
        NSError *err = nil;
        // 三步原来都不查错：上次在这三步之间崩溃会留下旧备份，
        // 下次 copy 因目标已存在直接失败，接着 remove 照样把
        // 可执行文件删掉、move 再把旧备份（可能是旧版二进制）
        // 挪回来；磁盘满时 copy 失败同款——删完主程序就没了，
        // 只能重装 IPA。先清残留备份，任何一步失败都直接报错。
        // 3.8.599（L133-2）：最后一步 remove + move
        // 仍留一个窗口——两步之间被杀/闪退，主程序已删、备份还
        // 在原地，下次签名先清残留备份再拷主程序，主程序不存在
        // 直接报错、只能重装 IPA（L132 备份最后一步同款）。
        // 换位改原子 replaceItemAtURL（appex 补丁同文件 :629
        // 同款）：成功时备份原子落位、旧文件删掉，与 remove +
        // move 结果一致（新 inode 落位，不触 CODESIGNING 映射）；
        // 失败时主程序原样不动，不再需要回挪。
        [fm removeItemAtPath:backupPath error:nil];
        if (![fm copyItemAtPath:execPath toPath:backupPath error:&err]) {
            [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SigningInProgress"];
            completetionHandler(NO, err.localizedDescription ?: @"签名失败：无法备份可执行文件");
            return;
        }
        if (![fm replaceItemAtURL:[NSURL fileURLWithPath:execPath] withItemAtURL:[NSURL fileURLWithPath:backupPath] backupItemName:nil options:0 resultingItemURL:nil error:&err]) {
            [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SigningInProgress"];
            completetionHandler(NO, err.localizedDescription ?: @"签名失败：无法替换可执行文件");
            return;
        }
    }
    
    bool is32bit = false;
    if (needPatch) {
        __block bool has64bitSlice = NO;
        __block bool isEncrypted = false;
        NSString *error = LCParseMachO(execPath.UTF8String, false, ^(const char *path, struct mach_header_64 *header, int fd, void* filePtr) {
            if(header->cputype == CPU_TYPE_ARM64) {
                has64bitSlice |= YES;
                int patchResult = LCPatchExecSlice(path, header, ![self dontInjectTweakLoader]);
                if(patchResult & PATCH_EXEC_RESULT_NO_SPACE_FOR_TWEAKLOADER) {
                    info[@"LCTweakLoaderCantInject"] = @YES;
                    info[@"dontInjectTweakLoader"] = @YES;
                }
                if(patchResult & (PATCH_EXEC_RESULT_SEG_COUNT_MISMATCH | PATCH_EXEC_RESULT_MISALIGNED_LINKEDIT_STRING_POOL)) {
                    info[@"segCountMismatch"] = @YES;
                }
            }
            isEncrypted |= LCIsMachOEncrypted(header);
        });
        is32bit = !has64bitSlice;
        if (isEncrypted) {
            error = @"The app you tried to install is encrypted. Please provide decrypted app.";
        }
        if (error) {
            [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SigningInProgress"];
            completetionHandler(NO, error);
            return;
        }
        self.is32bit = is32bit;
        if (!is32bit) {
            LCPatchAppBundleFixupARM64eSlice([NSURL fileURLWithPath:appPath]);
        } else {
            self.isJITNeeded = YES;
            self.classicMode = YES;
            self.spoofSDKVersion = YES;
        }
        error = [self patchGuestExtensions];
        if (error) {
            [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SigningInProgress"];
            completetionHandler(NO, error);
            return;
        }
        info[@"LCPatchRevision"] = @(currentPatchRev);
        forceSign = true;
        
        [self save];
    }

    if (!LCSharedUtils.certificatePassword || self.is32bit || self.dontSign) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SigningInProgress"];
        completetionHandler(YES, nil);
        return;
    }

    // check if iOS think this app's signature is valid, if so, we can skip any further signature check
    NSString* executablePath = [appPath stringByAppendingPathComponent:infoPlist[@"CFBundleExecutable"]];
    // 当前证书团队：验签缓存必须同时认团队（见下文），重签完也要记它。
    // 证书读不出时为 nil，缓存退回只认大小+时间的旧行为，不让启动变慢。
    NSString *currentTeam = nil;
    if (LCUtils.certificateData && LCSharedUtils.certificatePassword) {
        currentTeam = [LCUtils getCertTeamIdWithKeyData:LCUtils.certificateData password:LCSharedUtils.certificatePassword];
    }
    if(!forceSign) {
        // 验签缓存：可执行文件大小+修改时间未变则跳过全量验签（大 App 逐页验签耗时）。
        // 但大小+时间不认团队：游客被别的团队重签过（比如换了证书），缓存照样命中、
        // 跳过重签，插件（本证书签的）进游客就报团队不一致弹窗。所以缓存必须同时认
        // 团队：存下来的团队 ≠ 当前证书团队时，一律重签对齐；旧记录没存团队时也视为
        // 不命中，升级后第一次启动重签一次自愈。
        NSDictionary *execAttrs = [fm attributesOfItemAtPath:executablePath error:nil];
        NSNumber *execSize = execAttrs[NSFileSize];
        NSDate *execMtime = execAttrs[NSFileModificationDate];
        if (execSize && execMtime
            && [info[@"LCLastVerifiedExecSize"] isEqual:execSize]
            && [info[@"LCLastVerifiedExecMtime"] isEqual:execMtime]
            && (currentTeam == nil || [info[@"LCLastVerifiedExecTeam"] isEqualToString:currentTeam])) {
            [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SigningInProgress"];
            completetionHandler(YES, nil);
            return;
        }
        // 缓存没命中时不再用“通用验签通过”当跳过理由：通用验签只认签名有效、
        // 不认团队，旧团队签的游客也能通过，跳过就永远不对齐。能重签时一律走重签；
        // 没证书重签不了时，才退回通用验签（保住没证书游客的旧启动行为）。
        if (!LCUtils.certificateData) {
            bool signatureValid = checkCodeSignature(executablePath.UTF8String);
            if(signatureValid) {
                if (execSize && execMtime) {
                    info[@"LCLastVerifiedExecSize"] = execSize;
                    info[@"LCLastVerifiedExecMtime"] = execMtime;
                    // 第一百三十版：指纹刚落盘＝这批文件刚被验过/签过
                    // 且从未执行，置首开预热待办（启动路取走后预热）。
                    info[@"CZFSignPrewarmPending"] = @YES;
                    [self save];
                }
                [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SigningInProgress"];
                completetionHandler(YES, nil);
                return;
            }
        }
    }
    
    if (!LCUtils.certificateData) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SigningInProgress"];
        completetionHandler(NO, @"lc.signer.noCertificateFoundErr");
        return;
    }
    
    // Sign app if JIT-less is set up
        NSURL *appPathURL = [NSURL fileURLWithPath:appPath];
            void (^signCompletionHandler)(BOOL success, NSError *error)  = ^(BOOL success, NSError *_Nullable error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SigningInProgress"];
                    if(!success) {
                        completetionHandler(NO, error.localizedDescription);
                    } else {
                        bool signatureValid = checkCodeSignature(executablePath.UTF8String);
                        if(signatureValid) {
                            // 重签完把指纹记下来：大小+时间+当前团队，下次启动直接命中缓存、
                            // 不再重复重签；团队对不上时缓存不命中、自动再对齐。
                            NSDictionary *newAttrs = [fm attributesOfItemAtPath:executablePath error:nil];
                            NSNumber *newSize = newAttrs[NSFileSize];
                            NSDate *newMtime = newAttrs[NSFileModificationDate];
                            if (newSize && newMtime) {
                                info[@"LCLastVerifiedExecSize"] = newSize;
                                info[@"LCLastVerifiedExecMtime"] = newMtime;
                                if (currentTeam) {
                                    info[@"LCLastVerifiedExecTeam"] = currentTeam;
                                }
                                // 第一百三十版：同上，刚重签完置首开预热
                                // 待办——装完就签的包靠它在第一次打开时
                                // 也能预热（那种包启动时指纹是命中的）。
                                info[@"CZFSignPrewarmPending"] = @YES;
                                [self save];
                            }
                            completetionHandler(YES, [error localizedDescription]);
                        } else {
                            completetionHandler(NO, @"lc.signer.latestCertificateInvalidErr");
                        }
                    }
                    
                });
            };
            
            __block NSProgress *progress = [LCUtils signAppBundleWithZSign:appPathURL completionHandler:signCompletionHandler];

            if (progress) {
                progressHandler(progress);
            }
}

// 第一百三十版：首开预热待办的取走——patchExecAndSignIfNeed
// 两处存指纹点在（重）签/验签落盘时置 CZFSignPrewarmPending，
// 启动路（LCAppModel.runApp 交接前）调本方法取走：置着就清掉
// 落盘并返 YES，调用方随即跑下面的全包预热；没置位返 NO、
// 零动作。为什么不用「启动前后指纹变没变」当触发：安装路装
// 完就签一遍、指纹在装机时已落盘，第一次打开时指纹是命中
// 的、启动前后不变——正是用户报的「刚装完首开死」那种包，
// 靠指纹变化判定永远轮不到预热。待办标记把「刚签完、从未
// 执行」这个状态本身存下来，装机签的与启动时重签的两路都
// 覆盖。改 _info＋save，须在主线程调（调用方已包 MainActor）。
- (BOOL)czfTakeSignPrewarmPending {
    if (![_info[@"CZFSignPrewarmPending"] boolValue]) {
        return NO;
    }
    [_info removeObjectForKey:@"CZFSignPrewarmPending"];
    [self save];
    return YES;
}

// 第一百三十版：首开校验预热本体——把客包的逐页验签＋冷页
// 载入提前在宿主进程里跑完。机制：刚（重）签完的客包全部
// Mach-O 从未执行，客进程首启要在 20 秒启动看门狗预算内
// dlopen 时逐页验签＋冷载入，本机热等级高时第一下可能烧满
// 被杀、第二下全热稳过（深挖报告 firstopen-audit.md 头号
// 嫌疑）。这里对主可执行、Frameworks 内的框架本体与 dylib、
// PlugIns 内的 appex 可执行、包根目录 dylib 逐个走与签名
// 判定同源的 checkCodeSignature（F_ADDFILESIGS_RETURN＋
// F_CHECK_LV，内核侧完成整文件验签、已验页状态记在 vnode
// 上跨进程生效），再顺读一遍文件把页带进页缓存。返回实际
// 预热的文件数。只读盘、不写文件、不改任何状态；只用 init
// 后不变的 _bundlePath＋磁盘读（不碰 _info/_infoPlist），
// 可在后台线程调。
- (NSInteger)czfPrewarmCodeSignatures {
    NSString *appPath = self.bundlePath;
    if (appPath.length == 0) {
        return 0;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSString *> *targets = [NSMutableArray array];
    // 主可执行（Info.plist 从盘读）
    NSDictionary *mainInfo = [NSDictionary dictionaryWithContentsOfFile:[appPath stringByAppendingPathComponent:@"Info.plist"]];
    NSString *mainExec = [mainInfo isKindOfClass:NSDictionary.class] ? mainInfo[@"CFBundleExecutable"] : nil;
    if ([mainExec isKindOfClass:NSString.class] && mainExec.length > 0) {
        [targets addObject:[appPath stringByAppendingPathComponent:mainExec]];
    }
    // Frameworks：框架本体＋dylib
    NSString *frameworksPath = [appPath stringByAppendingPathComponent:@"Frameworks"];
    for (NSString *name in [fm contentsOfDirectoryAtPath:frameworksPath error:nil]) {
        NSString *full = [frameworksPath stringByAppendingPathComponent:name];
        if ([name.pathExtension isEqualToString:@"framework"]) {
            NSString *bin = [full stringByAppendingPathComponent:name.stringByDeletingPathExtension];
            if ([fm fileExistsAtPath:bin]) {
                [targets addObject:bin];
            }
        } else if ([name.pathExtension isEqualToString:@"dylib"]) {
            [targets addObject:full];
        }
    }
    // 包根目录 dylib（注入件若落在此处一并带上）
    for (NSString *name in [fm contentsOfDirectoryAtPath:appPath error:nil]) {
        if ([name.pathExtension isEqualToString:@"dylib"]) {
            [targets addObject:[appPath stringByAppendingPathComponent:name]];
        }
    }
    // PlugIns：appex 可执行
    NSString *pluginsPath = [appPath stringByAppendingPathComponent:@"PlugIns"];
    for (NSString *name in [fm contentsOfDirectoryAtPath:pluginsPath error:nil]) {
        if (![name.pathExtension isEqualToString:@"appex"]) {
            continue;
        }
        NSString *appexPath = [pluginsPath stringByAppendingPathComponent:name];
        NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:[appexPath stringByAppendingPathComponent:@"Info.plist"]];
        NSString *exec = [plist isKindOfClass:NSDictionary.class] ? plist[@"CFBundleExecutable"] : nil;
        if ([exec isKindOfClass:NSString.class] && exec.length > 0) {
            [targets addObject:[appexPath stringByAppendingPathComponent:exec]];
        }
    }
    NSInteger warmed = 0;
    uint8_t *buffer = malloc(1024 * 1024);
    for (NSString *path in targets) {
        checkCodeSignature(path.fileSystemRepresentation);
        NSInputStream *stream = [NSInputStream inputStreamWithFileAtPath:path];
        [stream open];
        while ([stream read:buffer maxLength:1024 * 1024] > 0) {
        }
        [stream close];
        warmed++;
    }
    free(buffer);
    return warmed;
}

- (NSString *)patchGuestExtensions {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *pluginsPath = [self.bundlePath stringByAppendingPathComponent:@"PlugIns"];
    NSArray *plugins = [fm contentsOfDirectoryAtPath:pluginsPath error:nil];
    for (NSString *name in plugins) {
        if (![name.pathExtension isEqualToString:@"appex"]) continue;
        NSString *bundlePath = [pluginsPath stringByAppendingPathComponent:name];
        NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:@"Info.plist"]];

        // copy remove rename
        NSString *executable = plist[@"CFBundleExecutable"];
        // 3.8.492（L10）：坏包兜底——appex 的 Info.plist 缺失
        // 或 CFBundleExecutable 不是字符串时，下面
        // stringByAppendingPathComponent: 接非字符串对象会闪退；
        // 与本函数其余失败路同款，直接返回错误串，不继续。
        if (![executable isKindOfClass:[NSString class]] || executable.length == 0) {
            return [@"%@ is missing its executable name" localizeWithFormat:name];
        }
        NSString *path = [bundlePath stringByAppendingPathComponent:executable];
        NSString *temporaryPath = [path stringByAppendingString:@".lcpatch"];
        NSError *fileError = nil;
        [fm removeItemAtPath:temporaryPath error:nil];
        if (![fm copyItemAtPath:path toPath:temporaryPath error:&fileError]) return fileError.localizedDescription;
        
        __block BOOL hasARM64 = NO;
        __block BOOL encrypted = NO;
        __block BOOL mismatch = NO;
        NSString *error = LCParseMachO(temporaryPath.fileSystemRepresentation, false, ^(const char *slicePath, struct mach_header_64 *header, int fd, void *filePtr) {
            if (header->cputype != CPU_TYPE_ARM64) return;
            hasARM64 = YES;
            encrypted |= LCIsMachOEncrypted(header);
            if (!encrypted) {
                int patchResult = LCPatchExecSlice(path.fileSystemRepresentation, header, false);
                mismatch |= (patchResult & (PATCH_EXEC_RESULT_SEG_COUNT_MISMATCH | PATCH_EXEC_RESULT_MISALIGNED_LINKEDIT_STRING_POOL)) != 0;
            }
        });
        if (!error && (!hasARM64 || encrypted)) {
            error = [@"%@ requires a decrypted arm64 executable" localizeWithFormat:name];
        }
        if (!error && ![fm replaceItemAtURL:[NSURL fileURLWithPath:path] withItemAtURL:[NSURL fileURLWithPath:temporaryPath] backupItemName:nil options:0 resultingItemURL:nil error:&fileError]) {
            error = fileError.localizedDescription;
        }
        [fm removeItemAtPath:temporaryPath error:nil];
        if (error) return error;
        // Keep extension-specific loader information separate from the app's.
        [@{@"segCountMismatch": @(mismatch)} writeToFile:[bundlePath stringByAppendingPathComponent:@"LCAppExtension.plist"] atomically:YES];
    }
    return nil;
}

- (bool)isJITNeeded {
    if(_info[@"isJITNeeded"] != nil) {
        return [_info[@"isJITNeeded"] boolValue];
    } else {
        return NO;
    }
}

- (bool)helperProcessesSupport {
    // Preserve settings saved before this feature was renamed.
    return [_info[@"helperProcessesSupport"] boolValue];
}

- (void)setHelperProcessesSupport:(bool)enabled {
    _info[@"helperProcessesSupport"] = @(enabled);
    [self save];
}
- (void)setIsJITNeeded:(bool)isJITNeeded {
    _info[@"isJITNeeded"] = [NSNumber numberWithBool:isJITNeeded];
    [self save];
    
}

- (bool)classicMode {
    return [_info[@"classicMode"] boolValue];
}

- (void)setClassicMode:(bool)classicMode {
    _info[@"classicMode"] = @(classicMode);

    if(classicMode) {
        [self defaultClassicMode];
    } else {
        _info[@"LCClassicModeCache"] = nil;
        [self save];
    }
}

- (NSUInteger)defaultClassicMode {
    if(!self.classicMode) {
        return 0;
    }

    NSInteger systemMajorVersion = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
    NSDictionary *cache = _info[@"LCClassicModeCache"];
    NSNumber *cachedMode = cache[@"defaultClassicMode"];
    NSNumber *cachedSystemMajorVersion = cache[@"systemMajorVersion"];
    if([cachedMode isKindOfClass:NSNumber.class] &&
       [cachedSystemMajorVersion isKindOfClass:NSNumber.class] &&
       cachedSystemMajorVersion.integerValue == systemMajorVersion) {
        return cachedMode.unsignedIntegerValue;
    }

    NSError *error = nil;
    NSNumber *mode = LCGetDefaultClassicMode([NSURL fileURLWithPath:self.bundlePath]);

    _info[@"LCClassicModeCache"] = @{
        @"defaultClassicMode": mode,
        @"systemMajorVersion": @(systemMajorVersion),
    };
    [self save];
    return mode.unsignedIntegerValue;
}

- (bool)isLocked {
    if(_info[@"isLocked"] != nil) {
        return [_info[@"isLocked"] boolValue];
    } else {
        return NO;
    }
}
- (void)setIsLocked:(bool)isLocked {
    _info[@"isLocked"] = [NSNumber numberWithBool:isLocked];
    [self save];
    
}

- (bool)isHidden {
    if(_info[@"isHidden"] != nil) {
        return [_info[@"isHidden"] boolValue];
    } else {
        return NO;
    }
}
- (void)setIsHidden:(bool)isHidden {
    _info[@"isHidden"] = [NSNumber numberWithBool:isHidden];
    [self save];
    
}

- (bool)doSymlinkInbox {
    if(_info[@"doSymlinkInbox"] != nil) {
        return [_info[@"doSymlinkInbox"] boolValue];
    } else {
        return NO;
    }
}
- (void)setDoSymlinkInbox:(bool)doSymlinkInbox {
    _info[@"doSymlinkInbox"] = [NSNumber numberWithBool:doSymlinkInbox];
    [self save];
    
}

- (bool)hideLiveContainer {
    if(_info[@"hideLiveContainer"] != nil) {
        return [_info[@"hideLiveContainer"] boolValue];
    } else {
        return NO;
    }
}
- (void)setHideLiveContainer:(bool)hideLiveContainer {
    _info[@"hideLiveContainer"] = [NSNumber numberWithBool:hideLiveContainer];
    [self save];
}

- (bool)dontInjectTweakLoader {
    if(_info[@"dontInjectTweakLoader"] != nil) {
        return [_info[@"dontInjectTweakLoader"] boolValue];
    } else {
        return NO;
    }
}
- (void)setDontInjectTweakLoader:(bool)dontInjectTweakLoader {
    if([_info[@"dontInjectTweakLoader"] boolValue] == dontInjectTweakLoader) {
        return;
    }
    
    _info[@"dontInjectTweakLoader"] = [NSNumber numberWithBool:dontInjectTweakLoader];
    // we have to update patch to achieve this
    _info[@"LCPatchRevision"] = @(-1);
    [self save];
}

- (bool)dontLoadTweakLoader {
    if(_info[@"dontLoadTweakLoader"] != nil) {
        return [_info[@"dontLoadTweakLoader"] boolValue];
    } else {
        return NO;
    }
}
- (void)setDontLoadTweakLoader:(bool)dontLoadTweakLoader {
    _info[@"dontLoadTweakLoader"] = [NSNumber numberWithBool:dontLoadTweakLoader];
    [self save];
}

- (bool)doUseLCBundleId {
    if(_info[@"doUseLCBundleId"] != nil) {
        return [_info[@"doUseLCBundleId"] boolValue];
    } else {
        return NO;
    }
}
- (void)setDoUseLCBundleId:(bool)doUseLCBundleId {
    _info[@"doUseLCBundleId"] = [NSNumber numberWithBool:doUseLCBundleId];
    NSString *infoPath = [NSString stringWithFormat:@"%@/Info.plist", self.bundlePath];
    if(doUseLCBundleId) {
        _info[@"LCOrignalBundleIdentifier"] = _infoPlist[@"CFBundleIdentifier"];
        _infoPlist[@"CFBundleIdentifier"] = NSBundle.mainBundle.bundleIdentifier;
    } else if (_info[@"LCOrignalBundleIdentifier"]) {
        _infoPlist[@"CFBundleIdentifier"] = _info[@"LCOrignalBundleIdentifier"];
        [_info removeObjectForKey:@"LCOrignalBundleIdentifier"];
    }
    [_infoPlist writeBinToFile:infoPath atomically:YES];
    [self save];
}

- (bool)fixFilePickerNew {
    if(_info[@"fixFilePickerNew"] != nil) {
        return [_info[@"fixFilePickerNew"] boolValue];
    } else {
        return NO;
    }
}

- (void)setFixFilePickerNew:(bool)fixFilePickerNew {
    _info[@"fixFilePickerNew"] = @(fixFilePickerNew);
    [self save];
}

- (bool)fixLocalNotification {
    if(_info[@"fixLocalNotification"] != nil) {
        return [_info[@"fixLocalNotification"] boolValue];
    } else {
        return NO;
    }
}

- (void)setFixLocalNotification:(bool)fixLocalNotification {
    _info[@"fixLocalNotification"] = @(fixLocalNotification);
    [self save];
}

- (bool)fixBackgroundTaskIdentifiers {
    return [_info[@"fixBackgroundTaskIdentifiers"] boolValue];
}

- (void)setFixBackgroundTaskIdentifiers:(bool)fixBackgroundTaskIdentifiers {
    _info[@"fixBackgroundTaskIdentifiers"] = @(fixBackgroundTaskIdentifiers);
    [self save];
}

- (LCOrientationLock)orientationLock {
    return (LCOrientationLock) [((NSNumber*) _info[@"LCOrientationLock"]) intValue];
}
- (void)setOrientationLock:(LCOrientationLock)orientationLock {
    _info[@"LCOrientationLock"] = [NSNumber numberWithInt:(int) orientationLock];
    [self save];
}

- (MultitaskSpecified)multitaskSpecified {
    return (LCOrientationLock) [((NSNumber*) _info[@"MultitaskSpecified"]) intValue];
}
- (void)setMultitaskSpecified:(MultitaskSpecified)multitaskSpecified {
    _info[@"MultitaskSpecified"] = [NSNumber numberWithInt:(int) multitaskSpecified];
    [self save];
}

- (UIColor*)cachedColor {
    if(_info[@"cachedColor"] != nil) {
        NSData *colorData = _info[@"cachedColor"];
        NSError* error;
        UIColor *color = [NSKeyedUnarchiver unarchivedObjectOfClass:UIColor.class fromData:colorData error:&error];
        if (!error) {
            return color;
        } else {
            NSLog(@"[LC] failed to get color %@", error);
            return nil;
        }
    } else {
        return nil;
    }
}

- (void)setCachedColor:(UIColor*) color {
    if(color == nil) {
        _info[@"cachedColor"] = nil;
    } else {
        NSError* error;
        NSData *colorData = [NSKeyedArchiver archivedDataWithRootObject:color requiringSecureCoding:YES error:&error];
        // 3.8.492（L10）：归档失败时 colorData 为 nil——原来
        // 先 setObject(nil) 再查 error，setObject:forKey: 接
        // nil 直接抛异常；失败时不写（旧色保留），只记日志。
        if (colorData) {
            [_info setObject:colorData forKey:@"cachedColor"];
        }
        if(error) {
            NSLog(@"[LC] failed to set color %@", error);
        }

    }
    [self save];
}

- (UIColor*)cachedColorDark {
    if(_info[@"cachedColorDark"] != nil) {
        NSData *colorData = _info[@"cachedColorDark"];
        NSError* error;
        UIColor *color = [NSKeyedUnarchiver unarchivedObjectOfClass:UIColor.class fromData:colorData error:&error];
        if (!error) {
            return color;
        } else {
            NSLog(@"[LC] failed to get color %@", error);
            return nil;
        }
    } else {
        return nil;
    }
}

- (void)setCachedColorDark:(UIColor*)color {
    if(color == nil) {
        _info[@"cachedColorDark"] = nil;
    } else {
        NSError* error;
        NSData *colorData = [NSKeyedArchiver archivedDataWithRootObject:color requiringSecureCoding:YES error:&error];
        // 3.8.492（L10）：同 setCachedColor——归档失败时不
        // setObject(nil)，旧色保留，只记日志。
        if (colorData) {
            [_info setObject:colorData forKey:@"cachedColorDark"];
        }
        if(error) {
            NSLog(@"[LC] failed to set color %@", error);
        }

    }
    [self save];
}

- (NSArray<NSDictionary*>* )containerInfo {
    return _info[@"LCContainers"];
}

- (void)setContainerInfo:(NSArray<NSDictionary *> *)containerInfo {
    _info[@"LCContainers"] = containerInfo;
    [self save];
}

- (bool)is32bit {
    if(_info[@"is32bit"] != nil) {
        return [_info[@"is32bit"] boolValue];
    } else {
        return NO;
    }
}
- (void)setIs32bit:(bool)is32bit {
    _info[@"is32bit"] = [NSNumber numberWithBool:is32bit];
    [self save];
    
}
- (bool)is32bitEmulator {
    return [_infoPlist[@"LC32BitTranslationLayer"] boolValue];
}

- (bool)dontSign {
    if(_info[@"dontSign"] != nil) {
        return [_info[@"dontSign"] boolValue];
    } else {
        return NO;
    }
}
- (void)setDontSign:(bool)dontSign {
    _info[@"dontSign"] = [NSNumber numberWithBool:dontSign];
    [self save];
    
}

- (NSString *)jitLaunchScriptJs {
    if (self.is32bit && LCUtils.isTXMScriptRequired) {
        return LCUtils.base64EncodedUniversalJITScript;
    }
    return _info[@"jitLaunchScriptJs"];
}

- (void)setJitLaunchScriptJs:(NSString *)jitLaunchScriptJs {
    if (jitLaunchScriptJs.length > 0) {
        _info[@"jitLaunchScriptJs"] = jitLaunchScriptJs;
    } else {
        [_info removeObjectForKey:@"jitLaunchScriptJs"];
    }
    if (!_autoSaveDisabled) [self save];
}

- (NSString *)selected32BitEmulator {
    return _info[@"selected32BitEmulator"];
}

- (void)setSelected32BitEmulator:(NSString *)selected32BitEmulator {
    if (selected32BitEmulator.length > 0) {
        _info[@"selected32BitEmulator"] = selected32BitEmulator;
    } else {
        [_info removeObjectForKey:@"selected32BitEmulator"];
    }
    if (!_autoSaveDisabled) [self save];
}

- (bool)spoofSDKVersion {
    if(!_info[@"spoofSDKVersion"]) {
        return false;
    } else {
        return [_info[@"spoofSDKVersion"] unsignedIntValue] != 0;
    }
}

- (void)setSpoofSDKVersion:(bool)doSpoof {
    if(!doSpoof) {
        _info[@"spoofSDKVersion"] = 0;
    } else {
        NSString *execPath = [NSString stringWithFormat:@"%@/%@", _bundlePath, _infoPlist[@"CFBundleExecutable"]];
        __block uint32_t sdkVersion = 0;
        LCParseMachO(execPath.UTF8String, true, ^(const char *path, struct mach_header_64 *header, int fd, void *filePtr) {
            sdkVersion = dyld_get_sdk_version((const struct mach_header *)header);
        });
        // Hardcode spoofed SDK to iOS 11 if lower, as lower causes `Error in compatibility flow` crashes
        // for 32-bit apps, eg LiveExec32 has special hooks to fix issues, might cherry pick here later if needed
        uint32_t minSDK = self.is32bit ? 0x20000 : 0xb0000;
        if ((self.is32bit || sdkVersion) && sdkVersion < minSDK) {
            sdkVersion = minSDK;
        }
        NSLog(@"[LC] sdkversion = %8x", sdkVersion);
        _info[@"spoofSDKVersion"] = [NSNumber numberWithUnsignedInt:sdkVersion];
    }
    [self save];
}

- (NSDate*)lastLaunched {
    return _info[@"lastLaunched"];
}

- (void)setLastLaunched:(NSDate*)lastLaunched {
    _info[@"lastLaunched"] = lastLaunched;
    [self save];
}

- (NSDate*)installationDate {
    return _info[@"installationDate"];
}

- (void)setInstallationDate:(NSDate*)installationDate {
    _info[@"installationDate"] = installationDate;
    [self save];
}

- (NSString*)customDisplayName {
    return _info[@"LCCustomDisplayName"];
}

- (void)setCustomDisplayName:(NSString *)customDisplayName {
    if (!customDisplayName || [customDisplayName isEqualToString:@""]) {
        _info[@"LCCustomDisplayName"] = nil;
    } else {
        _info[@"LCCustomDisplayName"] = customDisplayName;
    }
    [self save];
}

- (NSString*)remark {
    return _info[@"remark"];
}

- (void)setRemark:(NSString *)remark {
    if([remark isEqualToString: @""]) {
        _info[@"remark"] = nil;
    } else {
        _info[@"remark"] = remark;
    }
    [self save];
}

@end
