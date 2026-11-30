#import "unarchive.h"

#include "archive.h"
#include "archive_entry.h"
#include <limits.h>
#include <unistd.h>

static int
copy_data(struct archive *ar, struct archive *aw, NSProgress *progress)
{
  int r;
  const void *buff;
  size_t size;
  la_int64_t offset;

  for (;;) {
    r = archive_read_data_block(ar, &buff, &size, &offset);
    if (r == ARCHIVE_EOF)
      return (ARCHIVE_OK);
    if (r < ARCHIVE_OK)
      return (r);
    r = archive_write_data_block(aw, buff, size, offset);
    if (r < ARCHIVE_OK) {
      fprintf(stderr, "%s\n", archive_error_string(aw));
      return (r);
    }
    progress.completedUnitCount += size;
  }
}

// 第 1 条（硬核优化 A 组）：安装预览只读 Payload/*.app/Info.plist
// 这一条目，流式读进内存直接返回，不建临时目录、不落盘。
// 其余条目用 archive_read_data_skip 跳过（不解压）；数据块用
// copy_data 同款 archive_read_data_block 循环读。
NSData * _Nullable czfExtractIpaInfoPlist(NSString *ipaPath)
{
    struct archive *a;
    struct archive_entry *entry;
    int r;
    NSMutableData *data = nil;

    a = archive_read_new();
    archive_read_support_format_all(a);
    archive_read_support_filter_all(a);
    if ((r = archive_read_open_filename(a, ipaPath.fileSystemRepresentation, 10240))) {
        archive_read_free(a);
        return nil;
    }
    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(a));
        if (r < ARCHIVE_WARN) {
            archive_read_close(a);
            archive_read_free(a);
            return nil;
        }
        NSString *path = [NSString stringWithUTF8String:archive_entry_pathname(entry)];
        // Payload/<Name>.app/Info.plist：中间只允许一段 .app 目录
        BOOL isInfoPlist = NO;
        if ([path hasPrefix:@"Payload/"] && [path hasSuffix:@".app/Info.plist"]) {
            NSString *middle = [path substringWithRange:NSMakeRange(8, path.length - 8 - 15)];
            if ([middle rangeOfString:@"/"].location == NSNotFound && middle.length > 4) {
                isInfoPlist = YES;
            }
        }
        if (!isInfoPlist) {
            archive_read_data_skip(a);
            continue;
        }
        // Info.plist 只有几 KB；超过 4MB 当异常包，拒绝进内存。
        la_int64_t entrySize = archive_entry_size(entry);
        if (entrySize > 4 * 1024 * 1024) {
            archive_read_close(a);
            archive_read_free(a);
            return nil;
        }
        data = [NSMutableData dataWithCapacity:(NSUInteger)(entrySize > 0 ? entrySize : 0)];
        for (;;) {
            const void *buff;
            size_t size;
            la_int64_t offset;
            r = archive_read_data_block(a, &buff, &size, &offset);
            if (r == ARCHIVE_EOF)
                break;
            if (r < ARCHIVE_OK) {
                archive_read_close(a);
                archive_read_free(a);
                return nil;
            }
            [data appendBytes:buff length:size];
        }
        break;
    }
    archive_read_close(a);
    archive_read_free(a);
    return data;
}

// 3.8.670（F-2）：只读 Payload/*.app/embedded.mobileprovision
// 这一条目，流式读进内存直接返回，不建临时目录、不落盘。
// 与 czfExtractIpaInfoPlist 同款循环与路径校验；上限 1MB
//（mobileprovision 约 10KB 级）；找不到返回 nil。
NSData * _Nullable czfExtractIpaMobileProvision(NSString *ipaPath)
{
    struct archive *a;
    struct archive_entry *entry;
    int r;
    NSMutableData *data = nil;

    a = archive_read_new();
    archive_read_support_format_all(a);
    archive_read_support_filter_all(a);
    if ((r = archive_read_open_filename(a, ipaPath.fileSystemRepresentation, 10240))) {
        archive_read_free(a);
        return nil;
    }
    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(a));
        if (r < ARCHIVE_WARN) {
            archive_read_close(a);
            archive_read_free(a);
            return nil;
        }
        NSString *path = [NSString stringWithUTF8String:archive_entry_pathname(entry)];
        // Payload/<Name>.app/embedded.mobileprovision：中间只允许一段 .app 目录
        BOOL isProvision = NO;
        if ([path hasPrefix:@"Payload/"] && [path hasSuffix:@".app/embedded.mobileprovision"]) {
            NSString *middle = [path substringWithRange:NSMakeRange(8, path.length - 8 - 29)];
            if ([middle rangeOfString:@"/"].location == NSNotFound && middle.length > 4) {
                isProvision = YES;
            }
        }
        if (!isProvision) {
            archive_read_data_skip(a);
            continue;
        }
        // mobileprovision 约 10KB 级；超过 1MB 当异常包，拒绝进内存。
        la_int64_t entrySize = archive_entry_size(entry);
        if (entrySize > 1 * 1024 * 1024) {
            archive_read_close(a);
            archive_read_free(a);
            return nil;
        }
        data = [NSMutableData dataWithCapacity:(NSUInteger)(entrySize > 0 ? entrySize : 0)];
        for (;;) {
            const void *buff;
            size_t size;
            la_int64_t offset;
            r = archive_read_data_block(a, &buff, &size, &offset);
            if (r == ARCHIVE_EOF)
                break;
            if (r < ARCHIVE_OK) {
                archive_read_close(a);
                archive_read_free(a);
                return nil;
            }
            [data appendBytes:buff length:size];
        }
        break;
    }
    archive_read_close(a);
    archive_read_free(a);
    return data;
}

int extract(NSString* fileToExtract, NSString* extractionPath, NSProgress* progress)
{
    struct archive *a;
    struct archive *ext;
    struct archive_entry *entry;
    int flags;
    int r;

    /* Select which attributes we want to restore. */
    flags = ARCHIVE_EXTRACT_TIME;
    flags |= ARCHIVE_EXTRACT_PERM;
    flags |= ARCHIVE_EXTRACT_ACL;
    flags |= ARCHIVE_EXTRACT_FFLAGS;

    // Calculate decompressed size
    a = archive_read_new();
    archive_read_support_format_all(a);
    archive_read_support_filter_all(a);
    if ((r = archive_read_open_filename(a, fileToExtract.fileSystemRepresentation, 10240))) {
        archive_read_free(a);
        return 1;
    }
    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(a));
        if (r < ARCHIVE_WARN) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        progress.totalUnitCount += archive_entry_size(entry);
    }
    archive_read_close(a);
    archive_read_free(a);

    // Re-open the archive and extract
    a = archive_read_new();
    archive_read_support_format_all(a);
    archive_read_support_filter_all(a);
    if ((r = archive_read_open_filename(a, fileToExtract.fileSystemRepresentation, 10240))) {
        archive_read_free(a);
        return 1;
    }
    ext = archive_write_disk_new();
    archive_write_disk_set_options(ext, flags);
    archive_write_disk_set_standard_lookup(ext);

    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r == ARCHIVE_EOF)
            break;
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(a));
        if (r < ARCHIVE_WARN)
            break;
        
        NSString* currentFile = [NSString stringWithUTF8String:archive_entry_pathname(entry)];
        NSString* fullOutputPath = [extractionPath stringByAppendingPathComponent:currentFile];
        //printf("extracting %@ to %@\n", currentFile, fullOutputPath);
        archive_entry_set_pathname(entry, fullOutputPath.fileSystemRepresentation);
        
        r = archive_write_header(ext, entry);
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(ext));
        else if (archive_entry_size(entry) > 0) {
            r = copy_data(a, ext, progress);
            if (r < ARCHIVE_OK)
                fprintf(stderr, "%s\n", archive_error_string(ext));
            if (r < ARCHIVE_WARN)
                break;
        }
        r = archive_write_finish_entry(ext);
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(ext));
        if (r < ARCHIVE_WARN)
            break;
    }
    archive_read_close(a);
    archive_read_free(a);
    archive_write_close(ext);
    archive_write_free(ext);

    // O-2 修法：第二遍循环正常走完以 ARCHIVE_EOF 退出；中途 break
    //（读头/拷数据/收尾失败）时 r 是错误码，损坏、截断的 IPA 不能
    // 当成解包成功。之前无条件 return 0，坏包一路往下报的全是错的错。
    return (r == ARCHIVE_EOF) ? 0 : 1;
}

// 第七十二版：备份单文件导入专用安全解压（声明见 unarchive.h）。
// 第 1 遍只读条目头做整包校验，任一条目不合格整包拒绝、什么都不
// 落地：
//   - 条目名为空、绝对路径（/ 开头）、任一路径分量是 ..
//   - 拼到解压目录后标准化仍跑出解压目录（兜底上面分量检查的
//     边角写法）
//   - 符号链接/硬链接的目标是绝对路径，或相对条目所在目录解析
//     后跑出解压目录
// 第 2 遍才真正解压：与 extract 同款流式 copy_data，但写盘选项
// 加 SECURE_NODOTDOT / SECURE_NOABSOLUTEPATHS / SECURE_SYMLINKS，
// 就算校验有漏网，libarchive 自己也会拒绝写出目录外的文件。
// 写盘走相对路径（chdir 进解压目录、条目名不改写，第七十四版
// 修复——绝对路径改写会与 NOABSOLUTEPATHS 冲突，见第 2 遍注）。
static BOOL czfResolvedPathIsInside(NSString *resolvedPath, NSString *destStd) {
    return [resolvedPath isEqualToString:destStd] || [resolvedPath hasPrefix:[destStd stringByAppendingString:@"/"]];
}

int czfExtractZipSecurely(NSString* fileToExtract, NSString* extractionPath, NSProgress* progress, NSError** error) {
    NSString *destStd = [extractionPath stringByStandardizingPath];
    struct archive *a;
    struct archive_entry *entry;
    int r;

    // 第 1 遍：整包校验。
    a = archive_read_new();
    archive_read_support_format_all(a);
    archive_read_support_filter_all(a);
    if ((r = archive_read_open_filename(a, fileToExtract.fileSystemRepresentation, 10240))) {
        if (error) {
            // code 3 = 打不开/不是有效压缩文件（调用方按 code 分文案，
            // 与下面解压中途失败的 code 1 分开，第七十四版）。
            *error = [NSError errorWithDomain:@"CZFZipExtract" code:3 userInfo:@{NSLocalizedDescriptionKey: @"文件打不开或不是有效的压缩文件"}];
        }
        archive_read_free(a);
        return 1;
    }
    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r < ARCHIVE_OK) {
            if (error) {
                const char *msg = archive_error_string(a);
                fprintf(stderr, "czfExtractZipSecurely pass1: %s\n", msg ? msg : "(no message)");
                *error = [NSError errorWithDomain:@"CZFZipExtract" code:1 userInfo:@{NSLocalizedDescriptionKey: @"文件已损坏，无法读取"}];
            }
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        const char *rawName = archive_entry_pathname(entry);
        NSString *name = rawName ? [NSString stringWithUTF8String:rawName] : nil;
        BOOL unsafe = NO;
        if (name.length == 0 || [name hasPrefix:@"/"]) {
            unsafe = YES;
        }
        if (!unsafe) {
            for (NSString *component in [name componentsSeparatedByString:@"/"]) {
                if ([component isEqualToString:@".."]) { unsafe = YES; break; }
            }
        }
        if (!unsafe) {
            NSString *joined = [[extractionPath stringByAppendingPathComponent:name] stringByStandardizingPath];
            if (!czfResolvedPathIsInside(joined, destStd)) unsafe = YES;
        }
        if (!unsafe) {
            mode_t fileType = archive_entry_filetype(entry);
            const char *rawLink = NULL;
            if (fileType == AE_IFLNK) rawLink = archive_entry_symlink(entry);
            if (fileType == AE_IFREG && archive_entry_hardlink(entry)) rawLink = archive_entry_hardlink(entry);
            if (rawLink) {
                NSString *target = [NSString stringWithUTF8String:rawLink];
                if (target.length == 0 || [target hasPrefix:@"/"]) {
                    unsafe = YES;
                } else {
                    // 链接目标相对链接所在目录解析（硬链接目标相对
                    // 解压根解析，libarchive 的口径）。
                    NSString *baseDir = (fileType == AE_IFLNK) ? [name stringByDeletingLastPathComponent] : @"";
                    NSString *resolved = [[[extractionPath stringByAppendingPathComponent:baseDir] stringByAppendingPathComponent:target] stringByStandardizingPath];
                    if (!czfResolvedPathIsInside(resolved, destStd)) unsafe = YES;
                }
            }
        }
        if (unsafe) {
            if (error) {
                *error = [NSError errorWithDomain:@"CZFZipExtract" code:2 userInfo:@{NSLocalizedDescriptionKey: @"包含不安全的路径"}];
            }
            archive_read_close(a);
            archive_read_free(a);
            return 2;
        }
        if (progress) progress.totalUnitCount += archive_entry_size(entry);
    }
    archive_read_close(a);
    archive_read_free(a);

    // 第 2 遍：带 SECURE 标志流式解压（与 extract 同款两段式）。
    int flags = ARCHIVE_EXTRACT_TIME;
    flags |= ARCHIVE_EXTRACT_PERM;
    flags |= ARCHIVE_EXTRACT_ACL;
    flags |= ARCHIVE_EXTRACT_FFLAGS;
    flags |= ARCHIVE_EXTRACT_SECURE_NODOTDOT;
    flags |= ARCHIVE_EXTRACT_SECURE_NOABSOLUTEPATHS;
    flags |= ARCHIVE_EXTRACT_SECURE_SYMLINKS;

    a = archive_read_new();
    archive_read_support_format_all(a);
    archive_read_support_filter_all(a);
    if ((r = archive_read_open_filename(a, fileToExtract.fileSystemRepresentation, 10240))) {
        if (error) {
            *error = [NSError errorWithDomain:@"CZFZipExtract" code:3 userInfo:@{NSLocalizedDescriptionKey: @"文件打不开或不是有效的压缩文件"}];
        }
        archive_read_free(a);
        return 1;
    }
    struct archive *ext = archive_write_disk_new();
    archive_write_disk_set_options(ext, flags);
    archive_write_disk_set_standard_lookup(ext);

    // 第七十四版修复（v73 体检 FAIL）：写盘改走相对路径——先
    // chdir 进解压目录、条目名保持原样不再改写。旧写法把条目名
    // 改写成「extractionPath + 条目名」的绝对路径再写盘，与
    // SECURE_NOABSOLUTEPATHS 自相矛盾：App 调用点传的恒是临时
    // 目录的绝对路径，首个条目就被 libarchive 以 "Path is
    // absolute" 判失败，任何合法包都解不开。相对路径下
    // NODOTDOT / SYMLINKS 两标志照常兜底（NOABSOLUTEPATHS 留
    // 着，对相对名不再触发）。chdir 是进程级状态：存原 cwd、
    // 解压结束（无论成败）在函数出口统一恢复；chdir 失败直接
    // 按解压失败返回、不写任何文件。
    char czfOldCwd[PATH_MAX];
    BOOL czfHasOldCwd = getcwd(czfOldCwd, sizeof(czfOldCwd)) != NULL;
    if (chdir(extractionPath.fileSystemRepresentation) != 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"CZFZipExtract" code:1 userInfo:@{NSLocalizedDescriptionKey: @"解压失败，文件可能已损坏或手机空间不足"}];
        }
        archive_write_free(ext);
        archive_read_close(a);
        archive_read_free(a);
        return 1;
    }

    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(a));
        if (r < ARCHIVE_WARN)
            break;
        r = archive_write_header(ext, entry);
        if (r < ARCHIVE_OK) {
            fprintf(stderr, "%s\n", archive_error_string(ext));
            if (r < ARCHIVE_WARN) break;
        } else if (archive_entry_size(entry) > 0) {
            r = copy_data(a, ext, progress);
            if (r < ARCHIVE_OK)
                fprintf(stderr, "%s\n", archive_error_string(ext));
            if (r < ARCHIVE_WARN)
                break;
        }
        r = archive_write_finish_entry(ext);
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(ext));
        if (r < ARCHIVE_WARN)
            break;
    }
    archive_read_close(a);
    archive_read_free(a);
    archive_write_close(ext);
    archive_write_free(ext);
    if (czfHasOldCwd) chdir(czfOldCwd);
    if (r != ARCHIVE_EOF) {
        if (error) {
            *error = [NSError errorWithDomain:@"CZFZipExtract" code:1 userInfo:@{NSLocalizedDescriptionKey: @"解压失败，文件可能已损坏或手机空间不足"}];
        }
        return 1;
    }
    return 0;
}
