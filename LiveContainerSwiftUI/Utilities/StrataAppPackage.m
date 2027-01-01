#import "StrataAppPackage.h"
#include "archive.h"
#include "archive_entry.h"
#include <mach-o/loader.h>
#include <mach-o/fat.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>

static NSError *StrataPackageError(NSString *message) {
    return [NSError errorWithDomain:@"StrataAppPackage" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}
static struct archive *StrataOpenArchive(NSURL *file) {
    struct archive *reader = archive_read_new();
    archive_read_support_format_zip(reader);
    if (archive_read_open_filename(reader, file.path.fileSystemRepresentation, 1 << 16) == ARCHIVE_OK) return reader;
    archive_read_free(reader);
    return NULL;
}
/// The entry's path below the package, or nil when it isn't a plain path inside it.
static NSString *StrataEntryPath(struct archive_entry *entry) {
    const char *raw = archive_entry_pathname_utf8(entry) ?: archive_entry_pathname(entry);
    NSString *path = raw ? @(raw) : nil;
    if (!path.length || [path hasPrefix:@"/"] || [path.pathComponents containsObject:@".."]) return nil;
    return path;
}

@implementation StrataAppPackage

+ (NSDictionary *)infoOfIPA:(NSURL *)ipa unpackedSize:(unsigned long long *)unpackedSize error:(NSError **)error {
    struct archive *reader = StrataOpenArchive(ipa);
    if (!reader) { if (error) *error = StrataPackageError(@"This file isn't an app package (.ipa)."); return nil; }
    NSDictionary *info = nil;
    unsigned long long total = 0;
    struct archive_entry *entry;
    int status;
    while ((status = archive_read_next_header(reader, &entry)) >= ARCHIVE_WARN && status != ARCHIVE_EOF) {
        total += MAX(0, archive_entry_size(entry));
        NSArray<NSString *> *parts = StrataEntryPath(entry).pathComponents;
        if (info || parts.count != 3 || ![parts[0] isEqualToString:@"Payload"] || ![parts[1].pathExtension isEqualToString:@"app"] || ![parts[2] isEqualToString:@"Info.plist"]) continue;
        NSMutableData *data = [NSMutableData data];
        char buffer[16384]; la_ssize_t count;
        while ((count = archive_read_data(reader, buffer, sizeof buffer)) > 0 && data.length < 8 << 20) [data appendBytes:buffer length:count];
        id plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:nil];
        if ([plist isKindOfClass:NSDictionary.class]) info = plist;
    }
    archive_read_free(reader);
    if (status != ARCHIVE_EOF) { if (error) *error = StrataPackageError(@"This app package is damaged or incomplete."); return nil; }
    if (!info[@"CFBundleIdentifier"]) { if (error) *error = StrataPackageError(@"There is no app in this file."); return nil; }
    if (unpackedSize) *unpackedSize = total;
    return info;
}

/// The entitlements in a program's signature. Reads nothing outside `program`, which can be any file.
static NSDictionary *StrataProgramEntitlements(NSData *program) {
    const uint8_t magic[] = {0xfa, 0xde, 0x71, 0x71};
    NSData *marker = [NSData dataWithBytes:magic length:sizeof magic];
    NSUInteger end = program.length;
    for (int tries = 0; tries < 16; tries++) {
        // The signature is at the end of the file.
        NSRange found = [program rangeOfData:marker options:NSDataSearchBackwards range:NSMakeRange(0, end)];
        if (found.location == NSNotFound) return nil;
        end = found.location;
        uint32_t length = 0;
        if (program.length - found.location < 8) continue;
        [program getBytes:&length range:NSMakeRange(found.location + 4, 4)];
        length = OSSwapBigToHostInt32(length);
        if (length <= 8 || length > program.length - found.location || length > 1 << 20) continue;
        id plist = [NSPropertyListSerialization propertyListWithData:[program subdataWithRange:NSMakeRange(found.location + 8, length - 8)] options:0 format:NULL error:nil];
        if ([plist isKindOfClass:NSDictionary.class]) return plist;
    }
    return nil;
}
+ (NSArray<NSString *> *)appGroupsOfIPA:(NSURL *)ipa info:(NSDictionary *)info mentioned:(BOOL *)mentioned {
    *mentioned = NO;
    NSString *name = info[@"CFBundleExecutable"], *identifier = info[@"CFBundleIdentifier"];
    struct archive *reader = [name isKindOfClass:NSString.class] && [identifier isKindOfClass:NSString.class] ? StrataOpenArchive(ipa) : NULL;
    if (!reader) return @[];
    NSURL *copy = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    BOOL complete = NO;
    struct archive_entry *entry;
    int status;
    while ((status = archive_read_next_header(reader, &entry)) >= ARCHIVE_WARN && status != ARCHIVE_EOF) {
        NSArray<NSString *> *parts = StrataEntryPath(entry).pathComponents;
        if (parts.count != 3 || ![parts[0] isEqualToString:@"Payload"] || ![parts[1].pathExtension isEqualToString:@"app"] || ![parts[2] isEqualToString:name]) continue;
        int file = open(copy.path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0600);
        if (file < 0) break;
        complete = archive_read_data_into_fd(reader, file) == ARCHIVE_OK;
        close(file);
        break;
    }
    archive_read_free(reader);
    NSData *program = complete ? [NSData dataWithContentsOfURL:copy options:NSDataReadingMappedAlways error:nil] : nil;
    NSArray *groups = StrataProgramEntitlements(program ?: [NSData data])[@"com.apple.security.application-groups"];
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    if ([groups isKindOfClass:NSArray.class]) for (id group in groups) if ([group isKindOfClass:NSString.class] && [group length]) [result addObject:group];
    if (!result.count && program) {
        NSData *usual = [[@"group." stringByAppendingString:identifier] dataUsingEncoding:NSUTF8StringEncoding];
        *mentioned = [program rangeOfData:usual options:0 range:NSMakeRange(0, program.length)].location != NSNotFound;
    }
    [NSFileManager.defaultManager removeItemAtURL:copy error:nil];
    return result;
}

+ (NSData *)iconOfIPA:(NSURL *)ipa info:(NSDictionary *)info {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *key in @[@"CFBundleIcons", @"CFBundleIcons~ipad"]) {
        NSDictionary *icons = info[key];
        NSDictionary *primary = [icons isKindOfClass:NSDictionary.class] ? icons[@"CFBundlePrimaryIcon"] : nil;
        NSArray *files = [primary isKindOfClass:NSDictionary.class] ? primary[@"CFBundleIconFiles"] : nil;
        if ([files isKindOfClass:NSArray.class]) [names addObjectsFromArray:files];
    }
    if ([info[@"CFBundleIconFiles"] isKindOfClass:NSArray.class]) [names addObjectsFromArray:info[@"CFBundleIconFiles"]];
    if ([info[@"CFBundleIconFile"] isKindOfClass:NSString.class]) [names addObject:info[@"CFBundleIconFile"]];
    struct archive *reader = names.count ? StrataOpenArchive(ipa) : NULL;
    if (!reader) return nil;
    NSData *best = nil;
    struct archive_entry *entry;
    int status;
    while ((status = archive_read_next_header(reader, &entry)) >= ARCHIVE_WARN && status != ARCHIVE_EOF) {
        NSArray<NSString *> *parts = StrataEntryPath(entry).pathComponents;
        if (parts.count != 3 || ![parts[0] isEqualToString:@"Payload"] || ![parts[1].pathExtension isEqualToString:@"app"] || ![parts[2].pathExtension.lowercaseString isEqualToString:@"png"]) continue;
        BOOL named = NO;
        for (id name in names) if ([name isKindOfClass:NSString.class] && [name length] && [parts[2] hasPrefix:[name stringByDeletingPathExtension]]) named = YES;
        if (!named) continue;
        NSMutableData *data = [NSMutableData data];
        char buffer[16384]; la_ssize_t count;
        while ((count = archive_read_data(reader, buffer, sizeof buffer)) > 0 && data.length < 4 << 20) [data appendBytes:buffer length:count];
        if (data.length > best.length) best = data;   // the biggest file is the sharpest icon
    }
    archive_read_free(reader);
    return best;
}

+ (NSURL *)unpackIPA:(NSURL *)ipa into:(NSURL *)directory progress:(void (^)(double))progress error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm removeItemAtURL:directory error:nil];
    if (![fm createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:error]) return nil;
    struct archive *reader = StrataOpenArchive(ipa);
    if (!reader) { if (error) *error = StrataPackageError(@"This file isn't an app package (.ipa)."); return nil; }
    struct archive *writer = archive_write_disk_new();
    archive_write_disk_set_options(writer, ARCHIVE_EXTRACT_PERM | ARCHIVE_EXTRACT_TIME | ARCHIVE_EXTRACT_SECURE_NODOTDOT | ARCHIVE_EXTRACT_SECURE_SYMLINKS);
    // The writer checks for symlinks in the whole path, so it gets one without any ("/var" is a symlink).
    char resolved[PATH_MAX];
    NSString *root = realpath(directory.path.fileSystemRepresentation, resolved) ? @(resolved) : directory.path;
    unsigned long long size = [[fm attributesOfItemAtPath:ipa.path error:nil] fileSize];
    NSString *problem = nil;
    struct archive_entry *entry;
    int status;
    while (!problem && (status = archive_read_next_header(reader, &entry)) != ARCHIVE_EOF) @autoreleasepool {
        if (status < ARCHIVE_WARN) { problem = @"This app package is damaged or incomplete."; break; }
        NSString *path = StrataEntryPath(entry);
        if (!path) { problem = @"This app package contains an unsafe path."; break; }
        if (![path hasPrefix:@"Payload/"]) continue;   // artwork and metadata aren't needed
        archive_entry_set_pathname(entry, [root stringByAppendingPathComponent:path].UTF8String);
        archive_entry_set_perm(entry, archive_entry_perm(entry) | (archive_entry_filetype(entry) == AE_IFDIR ? 0755 : 0644));
        if (archive_write_header(writer, entry) < ARCHIVE_WARN) { problem = @(archive_error_string(writer) ?: "The app couldn't be unpacked."); break; }
        const void *block; size_t length; la_int64_t offset;
        while ((status = archive_read_data_block(reader, &block, &length, &offset)) == ARCHIVE_OK) {
            if (archive_write_data_block(writer, block, length, offset) < ARCHIVE_WARN) { problem = @(archive_error_string(writer) ?: "The iPhone may be full."); break; }
        }
        if (!problem && status != ARCHIVE_EOF) problem = @"This app package is damaged or incomplete.";
        if (!problem && archive_write_finish_entry(writer) < ARCHIVE_WARN) problem = @(archive_error_string(writer) ?: "The iPhone may be full.");
        if (size) progress(MIN(1.0, (double)archive_filter_bytes(reader, -1) / size));
    }
    archive_read_free(reader);
    if (archive_write_free(writer) != ARCHIVE_OK && !problem) problem = @"The app couldn't be unpacked completely.";
    NSURL *payload = [directory URLByAppendingPathComponent:@"Payload"], *app = nil;
    for (NSURL *item in [fm contentsOfDirectoryAtURL:payload includingPropertiesForKeys:nil options:0 error:nil]) if ([item.pathExtension isEqualToString:@"app"]) app = item;
    if (!problem && !app) problem = @"There is no app in this file.";
    if (problem) { if (error) *error = StrataPackageError([@"Unpacking failed: " stringByAppendingString:problem]); return nil; }
    return app;
}

+ (BOOL)packPayloadIn:(NSURL *)directory toIPA:(NSURL *)ipa error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm removeItemAtURL:ipa error:nil];
    struct archive *writer = archive_write_new();
    archive_write_set_format_zip(writer);
    archive_write_zip_set_compression_store(writer);
    NSString *problem = archive_write_open_filename(writer, ipa.path.fileSystemRepresentation) == ARCHIVE_OK ? nil : @"the package couldn't be created";
    NSDirectoryEnumerator *items = [fm enumeratorAtPath:directory.path];   // paths relative to `directory`
    for (NSString *path in items) {
        if (problem) break;
        @autoreleasepool {
            NSString *full = [directory.path stringByAppendingPathComponent:path];
            struct stat info;
            if (![path isEqualToString:@"Payload"] && ![path hasPrefix:@"Payload/"]) { [items skipDescendants]; continue; }
            if (lstat(full.fileSystemRepresentation, &info) != 0) { problem = @"a file couldn't be read"; continue; }
            struct archive_entry *entry = archive_entry_new();
            archive_entry_copy_stat(entry, &info);
            archive_entry_set_pathname_utf8(entry, S_ISDIR(info.st_mode) ? [path stringByAppendingString:@"/"].UTF8String : path.UTF8String);
            if (S_ISLNK(info.st_mode)) archive_entry_set_symlink_utf8(entry, [fm destinationOfSymbolicLinkAtPath:full error:nil].UTF8String);
            if (archive_write_header(writer, entry) < ARCHIVE_WARN) problem = @(archive_error_string(writer) ?: "writing failed");
            else if (S_ISREG(info.st_mode)) {
                NSInputStream *stream = [NSInputStream inputStreamWithFileAtPath:full];
                [stream open];
                static const NSUInteger capacity = 1 << 18;
                uint8_t *buffer = malloc(capacity);
                NSInteger count; long long written = 0;
                while ((count = [stream read:buffer maxLength:capacity]) > 0) {
                    if (archive_write_data(writer, buffer, count) != count) { problem = @(archive_error_string(writer) ?: "the iPhone may be full"); break; }
                    written += count;
                }
                if (!problem && written != info.st_size) problem = @"a file couldn't be read completely";
                free(buffer); [stream close];
            }
            archive_entry_free(entry);
        }
    }
    if (archive_write_close(writer) != ARCHIVE_OK && !problem) problem = @"the iPhone may be full";
    archive_write_free(writer);
    if (!problem) return YES;
    [fm removeItemAtURL:ipa error:nil];
    if (error) *error = StrataPackageError([@"Packing the app failed: " stringByAppendingString:problem]);
    return NO;
}

static BOOL StrataSliceEncrypted(const uint8_t *bytes, size_t length) {
    if (length < sizeof(struct mach_header_64)) return NO;
    const struct mach_header_64 *header = (const void *)bytes;
    size_t offset = header->magic == MH_MAGIC_64 ? sizeof(struct mach_header_64) : header->magic == MH_MAGIC ? sizeof(struct mach_header) : 0;
    if (!offset) return NO;
    for (uint32_t i = 0; i < header->ncmds && offset + sizeof(struct load_command) <= length; i++) {
        const struct load_command *command = (const void *)(bytes + offset);
        if (command->cmdsize < sizeof(struct load_command)) return NO;
        // The first fields of the 32- and 64-bit commands are the same.
        if ((command->cmd == LC_ENCRYPTION_INFO_64 || command->cmd == LC_ENCRYPTION_INFO) && offset + sizeof(struct encryption_info_command) <= length) {
            if (((const struct encryption_info_command *)command)->cryptid) return YES;
        }
        offset += command->cmdsize;
    }
    return NO;
}
+ (BOOL)isEncrypted:(NSURL *)app {
    NSMutableArray<NSURL *> *bundles = [NSMutableArray arrayWithObject:app];
    for (NSURL *item in [NSFileManager.defaultManager enumeratorAtURL:app includingPropertiesForKeys:nil options:0 errorHandler:nil]) {
        if ([@[@"framework", @"appex"] containsObject:item.pathExtension.lowercaseString]) [bundles addObject:item];
    }
    for (NSURL *bundle in bundles) @autoreleasepool {
        NSString *name = [NSDictionary dictionaryWithContentsOfURL:[bundle URLByAppendingPathComponent:@"Info.plist"]][@"CFBundleExecutable"];
        NSData *data = name.length ? [NSData dataWithContentsOfURL:[bundle URLByAppendingPathComponent:name] options:NSDataReadingMappedIfSafe error:nil] : nil;
        const uint8_t *bytes = data.bytes;
        if (data.length < sizeof(struct fat_header)) continue;
        const struct fat_header *fat = (const void *)bytes;
        if (OSSwapBigToHostInt32(fat->magic) != FAT_MAGIC) { if (StrataSliceEncrypted(bytes, data.length)) return YES; continue; }
        const struct fat_arch *slices = (const void *)(fat + 1);
        uint32_t count = OSSwapBigToHostInt32(fat->nfat_arch);
        for (uint32_t i = 0; i < count && (size_t)(slices + i + 1) - (size_t)bytes <= data.length; i++) {
            uint32_t offset = OSSwapBigToHostInt32(slices[i].offset);
            if (offset < data.length && StrataSliceEncrypted(bytes + offset, data.length - offset)) return YES;
        }
    }
    return NO;
}
@end
