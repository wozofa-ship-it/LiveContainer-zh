#import <Foundation/Foundation.h>

extern int extract(NSString* fileToExtract, NSString* extractionPath, NSProgress* progress);

// 第七十二版：备份单文件导入专用安全解压。与 extract 的区别：
// 解压前先整包校验每个条目名——绝对路径、含 .. 分量、符号/硬
// 链接目标跑出解压目录的，整包拒绝（返回 2），一个文件都不落
// 地；校验全过后才用 libarchive 的 SECURE_* 标志流式解压（返
// 回 0 成功、1 解压失败，error 带原因）。extract 本人不调用它，
// IPA 安装路行为一字不变。
extern int czfExtractZipSecurely(NSString* fileToExtract, NSString* extractionPath, NSProgress* progress, NSError** error);

// 第 1 条（硬核优化 A 组）：只读 Payload/*.app/Info.plist 这一条目
// 并返回其内容，不建临时目录、不落盘；找不到/读失败返回 nil。
extern NSData * _Nullable czfExtractIpaInfoPlist(NSString *ipaPath);

// 3.8.670（F-2）：只读 Payload/*.app/embedded.mobileprovision
// 这一条目并返回其内容（安装前预览取签名用），与上面同款流式
// 循环与路径校验；上限放宽到 1MB（mobileprovision 约 10KB 级）。
// 未签名包没有这一条目，返回 nil，不拦安装。
extern NSData * _Nullable czfExtractIpaMobileProvision(NSString *ipaPath);
