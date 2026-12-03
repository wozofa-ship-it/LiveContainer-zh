#import "LCSharedUtils.h"
#import "FoundationPrivate.h"
#import "UIKitPrivate.h"
#import "utils.h"
@import MachO;
// 第一百一十七版：文件打点通道用 POSIX 直写（open/write/fsync；
// 第一百二十一版起去掉 fsync、只 open/write/close，见追加函数注）。
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

extern NSUserDefaults *lcUserDefaults;
extern NSString *lcAppUrlScheme;
extern NSBundle *lcMainBundle;

NSString* FBSOpenApplicationOptionKeyActivateAsClassic = @"__ActivateAsClassic";
NSString* FBSOpenApplicationOptionKeyPayloadURL = @"__PayloadURL";

@implementation LCSharedUtils

+ (NSString*) teamIdentifier {
    static NSString* ans = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
#if !TARGET_OS_SIMULATOR
        void* taskSelf = SecTaskCreateFromSelf(NULL);
        CFErrorRef error = NULL;
        // 3.8.412：SecTaskCreateFromSelf 可能返回 NULL（扩展进程），
        // SecTaskCopyValueForEntitlement 也可能返回 NULL；CFGetTypeID(NULL)
        // 与 CFRelease(NULL) 都会崩。先判空再用。
        CFTypeRef cfans = taskSelf ? SecTaskCopyValueForEntitlement(taskSelf, CFSTR("com.apple.developer.team-identifier"), &error) : NULL;
        if(cfans && CFGetTypeID(cfans) == CFStringGetTypeID()) {
            ans = (__bridge NSString*)cfans;
        }
        if (taskSelf) CFRelease(taskSelf);
#endif
        if(!ans) {
            // the above seems not to work if the device is jailbroken by Palera1n, so we use the public api one as backup
            // https://stackoverflow.com/a/11841898
            NSString *tempAccountName = @"bundleSeedID";
            NSDictionary *query = @{
                (__bridge NSString *)kSecClass : (__bridge NSString *)kSecClassGenericPassword,
                (__bridge NSString *)kSecAttrAccount : tempAccountName,
                (__bridge NSString *)kSecAttrService : @"",
                (__bridge NSString *)kSecReturnAttributes: (__bridge NSNumber *)kCFBooleanTrue,
            };
            CFDictionaryRef result = nil;
            OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, (CFTypeRef *)&result);
            if (status == errSecItemNotFound)
                status = SecItemAdd((__bridge CFDictionaryRef)query, (CFTypeRef *)&result);
            if (status == errSecSuccess) {
                status = SecItemDelete((__bridge CFDictionaryRef)query); // remove temp item
                NSDictionary *dict = (__bridge_transfer NSDictionary *)result;
                NSString *accessGroup = dict[(__bridge NSString *)kSecAttrAccessGroup];
                NSArray *components = [accessGroup componentsSeparatedByString:@"."];
                NSString *bundleSeedID = [[components objectEnumerator] nextObject];
                ans = bundleSeedID;
            }
        }
    });
    return ans;
}

+ (NSString *)appGroupID {
    static dispatch_once_t once;
    static NSString *appGroupID = @"Unknown";
    dispatch_once(&once, ^{
        // 3.8.412：teamIdentifier 可能为 nil——扩展进程里 SecTask
        // 拿不到 team、钥匙串兜底又没有 keychain entitlement，
        // teamIdentifier 直接返回 nil；这时 stringByAppendingString:
        // 传 nil 会抛 NSInvalidArgumentException，扩展启动就崩，
        // 分享从 398 起一直死在这（411 加的不带后缀组根本走不到，
        // 数组构造那行先崩了）。只 team 非空才加带后缀组。
        NSMutableArray<NSString *> *possibleAppGroups = [NSMutableArray array];
        NSString *teamID = [self teamIdentifier];
        if (teamID.length > 0) {
            [possibleAppGroups addObject:[@"group.com.SideStore.SideStore." stringByAppendingString:teamID]];
            [possibleAppGroups addObject:[@"group.com.rileytestut.AltStore." stringByAppendingString:teamID]];
        }
        // 3.8.411：Release 的 entitlements 是不带团队后缀的
        // （Global.xcconfig 里 DEVELOPMENT_TEAM_SUFFIX[Release]
        // 为空，APP_GROUP_* = group.com.*.SideStore/AltStore），
        // 只试带后缀的两组永远命中不了，全靠后面 SecTask 读
        // entitlement 兜底；扩展进程里 SecTask 一旦拿不到，
        // App Group 就解析成 Unknown，收件箱写不进、分享
        // 就死在这。把不带后缀的两组也放进候选，entitlements
        // 是哪种就命中哪种，不再只依赖 SecTask 兜底。
        [possibleAppGroups addObject:@"group.com.SideStore.SideStore"];
        [possibleAppGroups addObject:@"group.com.rileytestut.AltStore"];
        
        // we prefer app groups with "Apps" in it, which indicate this app group is actually used by the store.
        for (NSString *group in possibleAppGroups) {
            NSURL *path = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group];
            if(!path) {
                continue;
            }
            NSURL *bundlePath = [path URLByAppendingPathComponent:@"Apps"];
            if ([NSFileManager.defaultManager fileExistsAtPath:bundlePath.path]) {
                // This will fail if LiveContainer is installed in both stores, but it should never be the case
                appGroupID = group;
                return;
            }
        }
        
        // if no "Apps" is found, we choose a valid group
        for (NSString *group in possibleAppGroups) {
            NSURL *path = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group];
            if(!path) {
                continue;
            }
            appGroupID = group;
            return;
        }
        
        // if no possibleAppGroup is found, we detect app group from entitlement file
        // Cache app group after importing cert so we don't have to analyze executable every launch
        NSString *cached = [lcUserDefaults objectForKey:@"LCAppGroupID"];
        if (cached && [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:cached]) {
            appGroupID = cached;
            return;
        }
        CFErrorRef error = NULL;
        void* taskSelf = SecTaskCreateFromSelf(NULL);
        // L10-14：3.8.412 同款——扩展进程里 SecTaskCreateFromSelf 可能返回
        // NULL，未判空就调 SecTaskCopyValueForEntitlement / CFRelease(NULL)
        // 会崩；同文件上方 teamIdentifier 已守，这里补齐。另 value 须是
        // NSArray 才能调 .count（entitlement 正常恒为数组，防脏数据）。
        CFTypeRef value = taskSelf ? SecTaskCopyValueForEntitlement(taskSelf, CFSTR("com.apple.security.application-groups"), &error) : NULL;
        if (taskSelf) CFRelease(taskSelf);
        
        if(!value || CFGetTypeID(value) != CFArrayGetTypeID()) {
            return;
        }
        NSArray* appGroups = (__bridge NSArray *)value;
        if(appGroups.count > 0) {
            appGroupID = [appGroups firstObject];
        }
    });
    return appGroupID;
}

+ (NSURL*) appGroupPath {
    static NSURL *appGroupPath = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        appGroupPath = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]];
    });
    return appGroupPath;
}

+ (NSString *)certificatePassword {
    NSUserDefaults* nud = NSUserDefaults.lcSharedDefaults;
    NSString *pwd = [nud objectForKey:@"LCCertificatePassword"];
    if (!pwd) {
        pwd = [NSUserDefaults.standardUserDefaults objectForKey:@"LCCertificatePassword"];
    }
    return pwd;
}

+ (BOOL)launchToGuestAppWithClassicMode:(NSUInteger)classicMode {
    // 第十六版：经典交接留痕——交接开始先立待确认标记（要打开
    // 的 App = 当前 selected 原值 + 时间）。guest 跳进 main 前
    // 由 LCBootstrap 清掉；下次宿主冷启动标记还在 = 上次那个
    // App 没起来，CZFLaunchFailureLog 会把它转成一条启动失败
    // 记录。所有经典交接都经此入口（JIT 确认在调用本方法之前
    // 完成，取消不会走到这里、不会误立）；只多写一个
    // UserDefaults 键，不改交接逻辑与时序。
    NSString *czfPendingApp = [lcUserDefaults stringForKey:@"selected"];
    if (czfPendingApp) {
        [lcUserDefaults setObject:@{@"bundle": czfPendingApp, @"time": @([[NSDate date] timeIntervalSince1970])} forKey:@"CZFPendingClassicLaunch"];
    }
    // 宿主交接：只有客真正起起来才自杀。原来 completion 不看
    // success，失败也 SIGKILL——客没起、宿主也死了，启动静默
    // 丢掉、没有任何报错。失败时宿主活着，失败原因写进 "error"
    //（LCTabView.checkLastLaunchError 现成通道，下次进页即弹）；
    // 成功时先清掉它，别让一次失败的旧文案在后来成功启动后冒出来。
    void (^killHost)(void) = ^{
        [lcUserDefaults removeObjectForKey:@"error"];
        // syscall(SYS_ptrace, PT_DENY_ATTACH, 0, 0, 0);
        __asm__ __volatile__ (
                              "mov x0, #31\n"
                              "mov x16, #26\n"
                              "svc #0x80"
                              );
        // 3.8.900（L583-A3）：经典交接成功、宿主自杀前立标志——客退出、宿主重回前台时预热（prewarmIfNeeded）见标志即知这是有意的经典交接、不是宿主崩溃，不把核心恢复回来（否则核心无限空转、永不自动停）；失败路不走 killHost，不立标志，崩溃恢复不受影响。
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"CZFClassicGuestLaunched"];
        raise(SIGKILL);
    };
    void (^reportFailure)(NSError *) = ^(NSError *error) {
        NSString *detail = error.localizedDescription ?: @"未知错误";
        NSLog(@"[LC] launchToGuestApp failed: %@", error);
        [lcUserDefaults setObject:[NSString stringWithFormat:@"启动客 App 失败：%@", detail] forKey:@"error"];
    };

    if (!self.certificatePassword) {
        NSString *urlScheme = nil;
        NSString *tsPath = [NSString stringWithFormat:@"%@/../_TrollStore", NSBundle.mainBundle.bundlePath];
        if (!access(tsPath.UTF8String, F_OK)) {
            urlScheme = @"apple-magnifier://enable-jit?bundle-id=%@";
        }

        if(urlScheme) {
            NSURL *launchURL = [NSURL URLWithString:[NSString stringWithFormat:urlScheme, NSBundle.mainBundle.bundleIdentifier]];
            UIApplication *application = [NSClassFromString(@"UIApplication") sharedApplication];
            [application openURL:launchURL options:@{} completionHandler:^(BOOL success) {
                if (success) {
                    killHost();
                } else {
                    reportFailure(nil);
                }
            }];
            return YES;
        }
    }

    _LSOpenConfiguration *configuration = [[PrivClass(_LSOpenConfiguration) alloc] init];
    if(classicMode) {
        NSMutableDictionary* dict = [NSMutableDictionary new];
        dict[FBSOpenApplicationOptionKeyActivateAsClassic] = @(classicMode);
        configuration.frontBoardOptions = dict;
    }
    LSApplicationWorkspace* workspace = [PrivClass(LSApplicationWorkspace) defaultWorkspace];

    // 两次是串行重试（原来 for 循环两次并行齐发，第二发根本
    // 不是重试）：第一发失败才发第二发，两发都失败才报失败。
    __block NSInteger attemptsLeft = 1;
    __block void (^tryOpen)(void);
    tryOpen = ^{
        [workspace openApplicationWithBundleIdentifier:NSUserDefaults.lcMainBundle.bundleIdentifier
                                         configuration:configuration
                                     completionHandler:^(BOOL success, NSError* error) {
            NSLog(@"success=%d error=%@", success, error);
            if (success) {
                killHost();
            } else if (attemptsLeft > 0) {
                attemptsLeft--;
                tryOpen();
            } else {
                reportFailure(error);
            }
        }];
    };
    tryOpen();
    return YES;
}

+ (BOOL)launchToGuestAppWithURL:(NSURL *)url {
    NSURLComponents* components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if(![components.host isEqualToString:@"livecontainer-launch"]) return NO;

    NSString* launchBundleId = nil;
    NSString* openUrl = nil;
    NSString* containerFolderName = nil;
    for (NSURLQueryItem* queryItem in components.queryItems) {
        if ([queryItem.name isEqualToString:@"bundle-name"]) {
            launchBundleId = queryItem.value;
        } else if ([queryItem.name isEqualToString:@"open-url"]){
            NSData *decodedData = [[NSData alloc] initWithBase64EncodedString:queryItem.value options:0];
            openUrl = [[NSString alloc] initWithData:decodedData encoding:NSUTF8StringEncoding];
        } else if ([queryItem.name isEqualToString:@"container-folder-name"]) {
            containerFolderName = queryItem.value;
        }
    }
    if(launchBundleId) {
        if (openUrl) {
            [lcUserDefaults setObject:openUrl forKey:@"launchAppUrlScheme"];
        }
        
        // Attempt to restart LiveContainer with the selected guest app
        [lcUserDefaults setObject:launchBundleId forKey:@"selected"];
        // L10-13：链接不带 container-folder-name 时 containerFolderName
        // 为 nil（横幅/网格“复制启动链接”在 App 未选容器时就是不带
        // 容器参数的，见 LCAppBannerViewController:660 / CZFAppGridView:716
        // 的 else 分支；LCBootstrap 交接的无容器分支同款），直接
        // setObject:nil 会抛 NSInvalidArgumentException、客端进程当场
        // 崩掉。删掉旧键：留着上次启动的旧容器会用错容器；删掉后
        // LiveContainerMain 会走 findDefaultContainerWithBundleId 补默认容器。
        if (containerFolderName) {
            [lcUserDefaults setObject:containerFolderName forKey:@"selectedContainer"];
        } else {
            [lcUserDefaults removeObjectForKey:@"selectedContainer"];
        }
        bool isSharedApp = false;
        NSBundle *appBundle = [self findBundleWithBundleId:launchBundleId isSharedAppOut:&isSharedApp];
        NSDictionary *appInfo = [NSDictionary dictionaryWithContentsOfFile:
            [appBundle.bundlePath stringByAppendingPathComponent:@"LCAppInfo.plist"]];
        NSUInteger classicMode = [appInfo[@"classicMode"] boolValue]
            ? [appInfo[@"LCClassicModeCache"][@"defaultClassicMode"] unsignedIntegerValue]
            : 0;
        return [self launchToGuestAppWithClassicMode:classicMode];
    }
    
    return NO;
}

+ (void)setWebPageUrlForNextLaunch:(NSString*) urlString {
    [lcUserDefaults setObject:urlString forKey:@"webPageToOpen"];
}

+ (NSURL*)containerLockPath {
    static dispatch_once_t once;
    static NSURL *infoPath;
    
    dispatch_once(&once, ^{
        infoPath = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveContainer/containerLock.plist"];
    });
    return infoPath;
}

+ (BOOL)isLCSchemeInUse:(NSString*)lc {
    NSURL* infoPath = [self containerLockPath];
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:infoPath.path];
    if (!info) {
        return NO;
    }
    
    NSNumber* num57 = info[lc];
    if(![num57 isKindOfClass:NSNumber.class]) {
        return NO;
    }
    
    uint64_t val57 = [num57 longLongValue];
    audit_token_t token;
    token.val[5] = val57 >> 32;
    token.val[7] = val57 & 0xffffffff;
    
    errno = 0;
    csops_audittoken(token.val[5], 0, NULL, 0, &token);
    return errno != ESRCH;
}

+ (NSString*)getContainerUsingLCSchemeWithFolderName:(NSString*)folderName {
    NSURL* infoPath = [self containerLockPath];
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:infoPath.path];
    if (!info) {
        return nil;
    }
    
    NSDictionary* appUsageInfo = info[folderName];
    if (!appUsageInfo) {
        return nil;
    }
    uint64_t val57 = [appUsageInfo[@"auditToken57"] longLongValue];
    audit_token_t token;
    token.val[5] = val57 >> 32;
    token.val[7] = val57 & 0xffffffff;
    
    errno = 0;
    csops_audittoken(token.val[5], 0, NULL, 0, &token);
    return errno==ESRCH ? nil : appUsageInfo[@"runningLC"];
}

// lc can be something like livecontainer or livecontainer2.liveprocess, such that one LC can jump to another LC hosting the multitask app when user presses run while it's running
+ (void)setContainerUsingByLC:(NSString*)lc folderName:(NSString*)folderName auditToken:(uint64_t)val57 {
    NSURL* infoPath = [self containerLockPath];
    
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:infoPath.path];
    if (!info) {
        info = [NSMutableDictionary new];
    }
    
    if(val57 == 0) {
        audit_token_t token;
        mach_msg_type_number_t size = TASK_AUDIT_TOKEN_COUNT;
        
        kern_return_t kr = task_info(mach_task_self(), TASK_AUDIT_TOKEN, (task_info_t)&token, &size);
        if (kr != KERN_SUCCESS) {
            NSLog(@"Error getting task audit_token");
        }
        val57 = token.val[7] | ((uint64_t)token.val[5] << 32);
    }
    info[folderName] = @{
        @"runningLC": lc,
        @"auditToken57": @(val57)
    };
    
    info[lc] = @(val57);

    [info writeBinToFile:infoPath.path atomically:YES];
}

// move app data to private folder to prevent 0xdead10cc https://forums.developer.apple.com/forums/thread/126438
// This method is here for backward compatability, 0xdead10cc is already resolved.
+ (void)moveSharedAppFolderBack {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *libraryPathUrl = [fm URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask]
        .lastObject;
    NSURL *docPathUrl = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask]
        .lastObject;
    NSURL *appGroupFolder = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveContainer"];
    
    NSError *error;
    NSString *sharedAppDataFolderPath = [libraryPathUrl.path stringByAppendingPathComponent:@"SharedDocuments"];
    if(![fm fileExistsAtPath:sharedAppDataFolderPath]){
        return;
    }
    // move all apps in shared folder back
    NSArray<NSString *> * sharedDataFoldersToMove = [fm contentsOfDirectoryAtPath:sharedAppDataFolderPath error:&error];
    
    // something went wrong with app group
    if(!appGroupFolder && sharedDataFoldersToMove.count > 0) {
        [lcUserDefaults setObject:@"LiveContainer 无法访问 App 分组，没能把共享 App 的数据移回去。更多信息请看 LiveContainer 设置里的「免JIT模式诊断」页。" forKey:@"error"];
        return;
    }
    
    for(int i = 0; i < [sharedDataFoldersToMove count]; ++i) {
        NSString* destPath = [appGroupFolder.path stringByAppendingPathComponent:[NSString stringWithFormat:@"Data/Application/%@", sharedDataFoldersToMove[i]]];
        if([fm fileExistsAtPath:destPath]) {
            [fm
             moveItemAtPath:[sharedAppDataFolderPath stringByAppendingPathComponent:sharedDataFoldersToMove[i]]
             toPath:[docPathUrl.path stringByAppendingPathComponent:[NSString stringWithFormat:@"FOLDER_EXISTS_AT_APP_GROUP_%@", sharedDataFoldersToMove[i]]]
             error:&error
            ];
            
        } else {
            [fm
             moveItemAtPath:[sharedAppDataFolderPath stringByAppendingPathComponent:sharedDataFoldersToMove[i]]
             toPath:destPath
             error:&error
            ];
        }
    }
    
}

+ (NSBundle*)findBundleWithBundleId:(NSString*)bundleId isSharedAppOut:(bool*)isSharedAppOut {
    NSString *docPath = [NSString stringWithFormat:@"%s/Documents", getenv("LC_HOME_PATH")];
    
    NSURL *appGroupFolder = nil;
    
    NSString *bundlePath = [NSString stringWithFormat:@"%@/Applications/%@", docPath, bundleId];
    NSBundle *appBundle;
    if([NSFileManager.defaultManager fileExistsAtPath:bundlePath]) {
        appBundle = [[NSBundle alloc] initWithPath:bundlePath];
    }

    // not found locally, let's look for the app in shared folder
    if (!appBundle) {
        appGroupFolder = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveContainer"];
        
        bundlePath = [NSString stringWithFormat:@"%@/Applications/%@", appGroupFolder.path, bundleId];
        if([NSFileManager.defaultManager fileExistsAtPath:bundlePath]) {
            appBundle = [[NSBundle alloc] initWithPath:bundlePath];
        }
        if(appBundle) {
            *isSharedAppOut = true;
        }
    } else {
        *isSharedAppOut = false;
    }
    return appBundle;
}

// This method is here for backward compatability, preferences is direcrly saved to app's preference folder.
+ (void)dumpPreferenceToPath:(NSString*)plistLocationTo dataUUID:(NSString*)dataUUID {
    NSFileManager* fm = [[NSFileManager alloc] init];
    NSError* error1;
    
    NSDictionary* preferences = [lcUserDefaults objectForKey:dataUUID];
    if(!preferences) {
        return;
    }
    
    [fm createDirectoryAtPath:plistLocationTo withIntermediateDirectories:YES attributes:@{} error:&error1];
    for(NSString* identifier in preferences) {
        NSDictionary* preference = preferences[identifier];
        NSString *itemPath = [plistLocationTo stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.plist", identifier]];
        if([preference count] == 0) {
            // Attempt to delete the file
            [fm removeItemAtPath:itemPath error:&error1];
            continue;
        }
        [preference writeToFile:itemPath atomically:YES];
    }
    [lcUserDefaults removeObjectForKey:dataUUID];
}

+ (NSString*)findDefaultContainerWithBundleId:(NSString*)bundleId {
    // find app's default container
    NSURL* appGroupFolder = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveContainer"];
    
    NSString* bundleInfoPath = [NSString stringWithFormat:@"%@/Applications/%@/LCAppInfo.plist", appGroupFolder.path, bundleId];
    NSDictionary* infoDict = [NSDictionary dictionaryWithContentsOfFile:bundleInfoPath];
    return infoDict[@"LCDataUUID"];
}

+ (NSArray<NSString*>*)lcUnorderedUrlSchemes {
    NSArray<NSString *> *defaultSchemes = @[@"livecontainer", @"livecontainer2", @"livecontainer3"];
    return defaultSchemes;
}

+ (NSArray<NSString*>*)lcUrlSchemes {
    NSArray<NSString *> *defaultSchemes = [self lcUnorderedUrlSchemes];
    NSSet<NSString *> *allowedSchemes = [NSSet setWithArray:defaultSchemes];
    NSMutableArray<NSString *> *result = [NSMutableArray array];

    id savedValue = [NSUserDefaults.lcSharedDefaults objectForKey:@"LCMultiLaunchPriority"];
    if([savedValue isKindOfClass:NSArray.class]) {
        for(id value in (NSArray *)savedValue) {
            if(![value isKindOfClass:NSString.class]) {
                continue;
            }

            NSString *scheme = [(NSString *)value lowercaseString];
            if(![allowedSchemes containsObject:scheme] || [result containsObject:scheme]) {
                continue;
            }

            [result addObject:scheme];
        }
    }

    for(NSString *scheme in defaultSchemes) {
        if(![result containsObject:scheme]) {
            [result addObject:scheme];
        }
    }

    return result;
}
@end

#pragma mark - 第一百一十二版：证书套件读预热

// v110 刷盘后的第一份可信打点（用户 2026-12-01 21:32 实测，
// 涂料配色经典启动）确证：客进程死点落在 invokeAppMain 的
// enter 之后、afterWait 之前，窗口里第一个动作就是
// certificatePassword 读共享套件 LCCertificatePassword。
// LiveContainerMain 里只建了套件对象、没读过任何键（经典路
// selectedApp 在场时 do-while 提前 break，扩展启动那几行套件
// 读根本轮不到），所以那是本进程对套件域的首次按键读——本机
// 容器身份损坏（宿主改过包名、双份 LC 并存、containerURL 实
// 测为空）时，守护进程对这个域的惰性激活可能久不回话，进程
// 被看门狗无声杀掉；「第二次点能开」与第一次尝试把守护进程
// 问热了吻合。本函数让宿主 UI 进程在启动时（CZFPrewarm 后台
// 队列）先把同一条路走一遍：经同一个 certificatePassword 入
// 口建同一套件对象、实读同一键。幂等、结果丢弃、失败静默——
// 预热不成最多退回客侧原状；客侧另有 LCBootstrap 的限时兜底
// （CZFClassicCertificatePasswordBounded）接着。
void CZFPrewarmCertSuiteRead(void) {
    [LCSharedUtils certificatePassword];
}

#pragma mark - 第一百零五版：经典启动装载段打点

// 第一百一十七版：文件打点通道。defaults 通道的每步写入含
// 全域 synchronize、经 cfprefsd 落盘，而本机偏好/容器守护
// 链路已证损坏（小组件自检 containerURL 为空、宿主改过包
// 名、双份 LC 并存），写入本身有久等/丢步嫌疑（v114 判读表
// 里「死在打点写入本身」一直无法排除）；且旧通道产出的记录
// 不带版本、无法自证是哪一版留的。本通道改走 app-group 容
// 器内的普通文件：每步一行、同格式 "epochMs|step|extra"，
// open/write 直写，不经 NSUserDefaults、不经
// cfprefsd。路径由 LiveContainerMain 在进 invokeAppMain 前
// 经 CZFClassicTraceFilePrepare 备好（lcAppGroupPath 全局在
// 那时尚未赋值，用的是 LCSharedUtils 现成的 appGroupPath
// ——同一容器、同值）。v117 时旧 defaults 通道保留同写保底。
// 第一百一十九版：defaults 同写撤掉、打点改纯文件（理由见
// LCSharedUtils.h 的 v119 注）。标记不再由打点逐步现读：
// LiveContainerMain 入口读一次、经 CZFClassicTraceSetMarker
// 存下面两个进程全局，打点只查全局。收集端仍 file 优先、
// defaults 回落，v118 及更早的旧记录照常能读。
static NSString *czfClassicTraceFilePath = nil;
static BOOL czfClassicTraceMarkerArmed = NO;
static long long czfClassicTraceMarkerMs = 0;
// 第一百二十二版实验：标记「在场」信号独立保存（见下方
// CZFClassicTraceSetMarker 注）——LCBootstrap 的两个限时兜底
// （证书密码读、containerURL）靠 CZFClassicTraceMarkerPresent
// 判经典路，v122 只关打点写入，这一信号保持原口径不变。
// 第一百二十四版起 sleep 门控也查它；第一百二十七版打点武
// 装恢复后它仍是同一口径，两个用途互不影响。
static BOOL czfClassicTraceMarkerPresentFlag = NO;

void CZFClassicTraceSetMarker(BOOL present, double markerTimeSeconds) {
    czfClassicTraceMarkerPresentFlag = present;
    // 第一百二十二版实验（单变量二分）：武装曾恒置未武装，打
    // 点全关、客进程装载路回到无打点状态做对照——真机仍死，
    // 其后用户发来的崩溃日志（3.8.795）定案：死点是 invokeAppMain
    // 的 sleep(100) 被 20 秒启动看门狗杀（0x8BADF00D），打点洗
    // 清；第一百二十四版已给 sleep 加经典标记门控、经典路不再
    // 睡。第一百二十七版：实验结论已定，武装恢复原口径——按
    // 标记在场存 present。通道形态仍是 v117–v121 定版的纯文件
    // （open/write/close、无 fsync、无 defaults 读写）。残留症
    // 状是「首开死、二开成」，第一下死在 afterWaitRead 之后、
    // 清标记之前的后半段，本版在那段补步进（见 LCBootstrap
    // invokeAppMain 的 v127 注），下次失败记录直接点名死步。
    czfClassicTraceMarkerArmed = present;
    czfClassicTraceMarkerMs = (long long)(markerTimeSeconds * 1000.0);
}

BOOL CZFClassicTraceMarkerPresent(void) {
    return czfClassicTraceMarkerPresentFlag;
}

void CZFClassicTraceFilePrepare(NSString *appGroupPath) {
    if (appGroupPath.length == 0) {
        czfClassicTraceFilePath = nil;
        return;
    }
    // 文件名与 CZFLaunchFailureLog.swift 收集端的字面量对齐，
    // 改名须两处一起改。
    czfClassicTraceFilePath = [appGroupPath stringByAppendingPathComponent:@"CZFClassicLoadTrace.log"];
}

// 追加一行到打点文件。本程头两步（mainEntry / enter）写前先
// 清旧账：文件首行时间早于本次标记（留着上一程的步进）就整
// 表截断重记，与 defaults 通道在 enter 清旧数组同口径；
// mainEntry 也查，是因为它排在 enter 之前——defaults 侧 enter
// 的清账会连刚写的 mainEntry 一起丢（旧数组首条是旧步进时整
// 表丢弃），文件通道在这里先截断反而能把 mainEntry 保住。
// 路径没备好（非 LiveContainerMain 进程里的零星打点，如
// SecItem 探针在扩展进程）就静默跳过，defaults 通道照常。
static void CZFClassicTraceFileAppendLine(NSString *entry, NSString *step, long long markerMs) {
    NSString *path = czfClassicTraceFilePath;
    if (!path) {
        return;
    }
    const char *cpath = path.fileSystemRepresentation;
    if ([step isEqualToString:@"mainEntry"] || [step isEqualToString:@"enter"]) {
        int rfd = open(cpath, O_RDONLY);
        if (rfd >= 0) {
            char buf[32];
            ssize_t n = read(rfd, buf, sizeof(buf) - 1);
            close(rfd);
            if (n > 0) {
                buf[n] = '\0';
                if (strtoll(buf, NULL, 10) < markerMs - 1000) {
                    truncate(cpath, 0);
                }
            }
        }
    }
    int fd = open(cpath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) {
        return;
    }
    NSString *line = [entry stringByAppendingString:@"\n"];
    const char *bytes = line.UTF8String;
    if (bytes) {
        write(fd, bytes, strlen(bytes));
        // 第一百二十一版：去掉 v117 起每步一次的 fsync。本机
        // 存储/容器链路已证损坏（见上注），v119 撤掉 defaults
        // 同写后窗口早段只剩这处同步刷盘，真机仍卡死约 20 秒
        // 被看门狗杀——数据每次都落盘可读（历次记录都收集得
        // 到），卡的是刷盘确认本身。write 写入的数据在进程被
        // 杀后仍在内核页缓存里、同次开机内宿主冷启动收集得
        // 到；fsync 只防断电/崩溃丢数据，与「被杀后留痕」这
        // 个用途无关，故撤掉，只 open/write/close。
    }
    close(fd);
}

// 打点只在经典路新进程里活：宿主交接时立的待确认标记不在场
// （多任务客、宿主自身）就直接返回，什么都不写。标记状态查
// 进程全局（LiveContainerMain 入口经 CZFClassicTraceSetMarker
// 存好），本函数全程不碰偏好服务：组一行、走文件追加（含头
// 两步的清旧账截断，口径见 CZFClassicTraceFileAppendLine）。
// 文件路径没备好（非 LiveContainerMain 进程里的零星打点）时
// 追加函数静默跳过，与 v118 及之前的表现一致。
void CZFClassicTraceAddWithExtra(NSString *step, NSString *extra) {
    if (!czfClassicTraceMarkerArmed) {
        return;
    }
    long long nowMs = (long long)([NSDate date].timeIntervalSince1970 * 1000.0);
    NSString *entry = [NSString stringWithFormat:@"%lld|%@|%@", nowMs, step, extra ?: @""];
    CZFClassicTraceFileAppendLine(entry, step, czfClassicTraceMarkerMs);
}

void CZFClassicTraceAdd(NSString *step) {
    CZFClassicTraceAddWithExtra(step, nil);
}

#pragma mark - 第一百三十七版：多任务场景挂接探针 [MT]

// 与经典通道的分工：经典通道靠待确认标记门控、多任务路恒为
// 空操作，够不到多任务场景挂接的时序。本通道专记多任务路：
// 宿主递场景（setUpAppPresenter 建没建成、presenter/sceneID/
// foreground/frame）、呈现视图挂载（contentView frame/子视图
// 数）、定序断言分支、客进程入口里程碑、客侧场景连接钩子进
// 出。判读目标是把 Mori 全白一次分清「没递到／递到没连／连
// 上没画」三段（考古报告第四章探针表 P1/P2/P3/P4）。
// 形态与经典通道同款：app-group 容器内普通文件、每步一行
// "epochMs|step|extra"、open/write/close、不 fsync（理由同
// v121 注）。step 在此统一加 "[MT]" 前缀，收集端据此与经典
// 步进区分。门控不查经典标记，改双上限防刷屏：本进程最多
// 写 400 条、文件超 512KB 停写（宿主冷启收集后删文件、计数
// 自然重置）。路径取不到（appGroup 解析失败）静默跳过；本
// 函数只写日志，绝不改任何调用方的逻辑、参数与返回值。
static int czfMTTraceCount = 0;
static NSString *czfMTTraceFilePath = nil;

void CZFMTTraceAdd(NSString *step, NSString *extra) {
    if (czfMTTraceCount >= 400) {
        return;
    }
    if (!czfMTTraceFilePath) {
        NSString *groupPath = [LCSharedUtils appGroupPath].path;
        if (groupPath.length == 0) {
            return;
        }
        // 文件名与 CZFLaunchFailureLog.swift 收集端的字面量
        // 对齐，改名须两处一起改。
        czfMTTraceFilePath = [groupPath stringByAppendingPathComponent:@"CZFMTTrace.log"];
    }
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:czfMTTraceFilePath error:nil];
    if ([attrs[NSFileSize] unsignedLongLongValue] > 512 * 1024) {
        return;
    }
    czfMTTraceCount++;
    long long nowMs = (long long)([NSDate date].timeIntervalSince1970 * 1000.0);
    NSString *entry = [NSString stringWithFormat:@"%lld|[MT]%@|%@", nowMs, step, extra ?: @""];
    const char *cpath = czfMTTraceFilePath.fileSystemRepresentation;
    int fd = open(cpath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) {
        return;
    }
    NSString *line = [entry stringByAppendingString:@"\n"];
    const char *bytes = line.UTF8String;
    if (bytes) {
        write(fd, bytes, strlen(bytes));
    }
    close(fd);
}
