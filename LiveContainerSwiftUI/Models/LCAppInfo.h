#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LCUtils.h"

typedef NS_ENUM(NSInteger, LCOrientationLock){
    Disabled = 0,
    Landscape = 1,
    Portrait = 2
};

typedef NS_ENUM(NSInteger, MultitaskSpecified){
    MultitaskSpecifiedDefault = 0,
    MultitaskSpecifiedNo = 1,
    MultitaskSpecifiedYes = 2
};


@interface LCAppInfo : NSObject {
    NSMutableDictionary* _info;
    NSMutableDictionary* _infoPlist;
    NSString* _bundlePath;
    NSMutableArray<NSString *>* _cachedURLSchemes;
}
@property NSString* relativeBundlePath;
@property bool isShared;
@property bool isJITNeeded;
@property bool helperProcessesSupport;
@property bool classicMode;
@property (nonatomic, readonly) NSUInteger defaultClassicMode;
@property bool isLocked;
@property bool isHidden;
@property bool doSymlinkInbox;
@property bool hideLiveContainer;
@property bool dontLoadTweakLoader;
@property bool dontInjectTweakLoader;
@property LCOrientationLock orientationLock;
@property MultitaskSpecified multitaskSpecified;
@property bool fixFilePickerNew;
@property bool fixLocalNotification;
@property bool fixBackgroundTaskIdentifiers;
@property bool doUseLCBundleId;
@property NSString* selectedLanguage;
@property NSString* dataUUID;
@property NSString* tweakFolder;
@property NSArray<NSDictionary*>* containerInfo;
@property bool autoSaveDisabled;
@property bool dontSign;
@property bool spoofSDKVersion;
@property (nonatomic, strong) NSString* jitLaunchScriptJs;
@property (nonatomic, strong) NSString* selected32BitEmulator;
@property NSDate* lastLaunched;
@property NSDate* installationDate;
@property NSString* remark;
@property NSString* customDisplayName;
@property bool is32bit;
@property(readonly) bool is32bitEmulator;
@property UIColor* cachedColor;
@property UIColor* cachedColorDark;
@property UIImage* cachedIcon;
@property UIImage* cachedIconDark;

- (void)setBundlePath:(NSString*)newBundlePath;
- (NSMutableDictionary*)info;
- (UIImage*)iconIsDarkIcon:(BOOL)isDarkIcon;
- (void)clearIconCache;
// 自定义图标（第五十五版，第六十二版迁存储）：用户从相册选图覆盖
// 该 App 的显示图标，存宿主数据区与 Applications 同级的
// CZFCustomIcons 目录（按所在店 + .app 文件夹名分文件），客 App
// 覆盖安装/更新不丢；旧位置（包内 CZFCustomIcon.png）只作读兜底。
// 纯显示层，不动客 App 本体与签名。
- (BOOL)czfHasCustomIcon;
- (UIImage *)czfCustomIcon;
- (BOOL)czfSetCustomIconWithImage:(UIImage *)image;
- (void)czfRemoveCustomIcon;
// 第六十七版：删 App 专用——只删新位置（宿主数据区 CZFCustomIcons）
// 的那张孤儿图，静默失败；旧位置在 .app 包内随删 App 一并消失。
- (void)czfDeleteStoredCustomIconFile;
+ (void)czfClearSharedIconCache;
- (NSString*)displayName;
- (NSString*)bundlePath;
- (NSString*)bundleIdentifier;
- (NSString*)version;
- (NSString*)buildVersion;
- (NSString*)minimumOSVersion;
- (NSMutableArray<NSString *>*)urlSchemes;
- (instancetype)initWithBundlePath:(NSString*)bundlePath;
- (UIImage *)generateLiveContainerWrappedIconWithStyle:(GeneratedIconStyle)style;
- (NSDictionary *)generateWebClipConfigWithContainerId:(NSString*)containerId iconStyle:(GeneratedIconStyle)style;
- (void)save;
- (void)patchExecAndSignIfNeedWithCompletionHandler:(void(^)(bool success, NSString* errorInfo))completetionHandler progressHandler:(void(^)(NSProgress* progress))progressHandler  forceSign:(BOOL)forceSign;
// 第一百三十版：首开校验预热——待办标记取走（置位点在 patchExecAndSignIfNeed 两处存指纹处）＋全包验签预热本体，见 .m 实现处注释。
- (BOOL)czfTakeSignPrewarmPending;
- (NSInteger)czfPrewarmCodeSignatures;
@end
