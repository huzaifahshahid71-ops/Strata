#import "StrataSelfRefresh.h"
#import "idevice.h"
#import "../../LiveContainer/LCMachOUtils.h"
#import <dlfcn.h>
#include <arpa/inet.h>
@import StosSign_CodeSign;

static NSError *StrataRefreshError(NSString *message) {
    return [NSError errorWithDomain:@"StrataRefresh" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}
static BOOL StrataIdeviceFailed(struct IdeviceFfiError *error, NSString *step, NSError **out) {
    if (!error) return NO;
    NSString *message = error->message ? @(error->message) : @"unknown error";
    if (out) *out = StrataRefreshError([NSString stringWithFormat:@"%@: %@ (%d)", step, message, error->code]);
    idevice_error_free(error);
    return YES;
}

@implementation StrataSelfRefresh

+ (NSDictionary<NSString *, NSString *> *)bundleIdentifiersInApp:(NSURL *)app {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    NSString *main = [NSDictionary dictionaryWithContentsOfURL:[app URLByAppendingPathComponent:@"Info.plist"]][@"CFBundleIdentifier"];
    if (main) result[@""] = main;
    NSURL *plugins = [app URLByAppendingPathComponent:@"PlugIns"];
    for (NSURL *ext in [NSFileManager.defaultManager contentsOfDirectoryAtURL:plugins includingPropertiesForKeys:nil options:0 error:nil]) {
        if (![ext.pathExtension isEqualToString:@"appex"]) continue;
        NSString *identifier = [NSDictionary dictionaryWithContentsOfURL:[ext URLByAppendingPathComponent:@"Info.plist"]][@"CFBundleIdentifier"];
        if (identifier) result[[@"PlugIns" stringByAppendingPathComponent:ext.lastPathComponent]] = identifier;
    }
    return result;
}

+ (NSURL *)copyInstalledAppTo:(NSURL *)directory error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *payload = [directory URLByAppendingPathComponent:@"Payload" isDirectory:YES];
    [fm removeItemAtURL:directory error:nil];
    if (![fm createDirectoryAtURL:payload withIntermediateDirectories:YES attributes:nil error:error]) return nil;
    NSURL *destination = [payload URLByAppendingPathComponent:NSBundle.mainBundle.bundleURL.lastPathComponent];
    if (![fm copyItemAtURL:NSBundle.mainBundle.bundleURL toURL:destination error:error]) return nil;
    return destination;
}

static NSDictionary *StrataCurrentEntitlements(NSString *executable) {
    NSString *xml = getExecutableEntitlementXML(executable);
    if (!xml.length) return @{};
    NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:[xml dataUsingEncoding:NSUTF8StringEncoding] options:0 format:NULL error:nil];
    return [plist isKindOfClass:NSDictionary.class] ? plist : @{};
}

static NSURL *StrataExecutable(NSURL *app, NSString *relative) {
    NSURL *bundle = relative.length ? [app URLByAppendingPathComponent:relative] : app;
    NSString *name = [NSDictionary dictionaryWithContentsOfURL:[bundle URLByAppendingPathComponent:@"Info.plist"]][@"CFBundleExecutable"];
    return name.length ? [bundle URLByAppendingPathComponent:name] : nil;
}
+ (NSDictionary<NSString *, NSDictionary *> *)installedEntitlementsInApp:(NSURL *)app {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *relative in [self bundleIdentifiersInApp:app]) result[relative] = StrataCurrentEntitlements(StrataExecutable(app, relative).path);
    return result;
}
+ (BOOL)bundle:(NSString *)relative inApp:(NSURL *)app isSignedWithAnyOf:(NSArray<NSData *> *)certificates {
    NSURL *executable = StrataExecutable(app, relative);
    NSData *data = executable ? [NSData dataWithContentsOfURL:executable options:NSDataReadingMappedIfSafe error:nil] : nil;
    for (NSData *certificate in certificates) {
        // The signature is at the end of the file.
        if (certificate.length && data && [data rangeOfData:certificate options:NSDataSearchBackwards range:NSMakeRange(0, data.length)].location != NSNotFound) return YES;
    }
    return NO;
}

static BOOL StrataSignBundle(NSURL *bundle, const char *p12Path, const char *password, NSURL *_Nullable profile, NSDictionary *_Nullable wanted, NSError **error) {
    NSString *executableName = [NSDictionary dictionaryWithContentsOfURL:[bundle URLByAppendingPathComponent:@"Info.plist"]][@"CFBundleExecutable"];
    NSDictionary *entitlements = !profile ? @{} : wanted ?: executableName ? StrataCurrentEntitlements([bundle URLByAppendingPathComponent:executableName].path) : @{};
    if (profile) {
        NSURL *embedded = [bundle URLByAppendingPathComponent:@"embedded.mobileprovision"];
        [NSFileManager.defaultManager removeItemAtURL:embedded error:nil];
        if (![NSFileManager.defaultManager copyItemAtURL:profile toURL:embedded error:error]) return NO;
    }
    int status = codesign_sign_with_p12_and_mobileprovision(bundle.path.fileSystemRepresentation, p12Path, password, profile.path.fileSystemRepresentation, entitlements);
    if (status != 0) {
        if (error) *error = StrataRefreshError([NSString stringWithFormat:@"Signing %@ failed (%d).", bundle.lastPathComponent, status]);
        return NO;
    }
    return YES;
}

/// Frameworks and loose dylibs inside `container`/Frameworks, innermost first.
static BOOL StrataSignFrameworks(NSURL *container, const char *p12Path, const char *password, NSError **error) {
    NSURL *frameworks = [container URLByAppendingPathComponent:@"Frameworks"];
    for (NSURL *item in [NSFileManager.defaultManager contentsOfDirectoryAtURL:frameworks includingPropertiesForKeys:nil options:0 error:nil]) {
        NSString *ext = item.pathExtension;
        if (![ext isEqualToString:@"framework"] && ![ext isEqualToString:@"dylib"]) continue;
        if ([ext isEqualToString:@"framework"] && !StrataSignFrameworks(item, p12Path, password, error)) return NO;
        if (!StrataSignBundle(item, p12Path, password, nil, nil, error)) return NO;
    }
    return YES;
}

+ (NSDictionary<NSString *, NSDictionary *> *)adoptInstalledIdentityInApp:(NSURL *)app error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *installed = NSBundle.mainBundle.bundleURL;
    NSDictionary *newIDs = [self bundleIdentifiersInApp:app], *oldIDs = [self bundleIdentifiersInApp:installed];
    NSDictionary *oldEntitlements = [self installedEntitlementsInApp:installed];
    NSString *newMain = newIDs[@""], *oldMain = oldIDs[@""];
    if (!newMain.length || !oldMain.length || ![oldEntitlements[@""] count]) {
        if (error) *error = StrataRefreshError(@"The installed Strata's identity couldn't be read. Nothing was changed.");
        return nil;
    }
    NSMutableDictionary *entitlements = [NSMutableDictionary dictionary];
    for (NSString *relative in newIDs) {
        BOOL known = oldIDs[relative] != nil;
        if (relative.length && ![newIDs[relative] hasPrefix:[newMain stringByAppendingString:@"."]]) {
            if (error) *error = StrataRefreshError([NSString stringWithFormat:@"%@ doesn't belong to this Strata.", relative.lastPathComponent]);
            return nil;
        }
        // An extension this Strata doesn't have yet runs with Strata's own permissions, like the installer does it.
        entitlements[relative] = oldEntitlements[known ? relative : @""];
        NSURL *file = [[app URLByAppendingPathComponent:relative] URLByAppendingPathComponent:@"Info.plist"];
        NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfURL:file];
        info[@"CFBundleIdentifier"] = known ? oldIDs[relative] : [oldMain stringByAppendingString:[newIDs[relative] substringFromIndex:newMain.length]];
        // What the installer wrote (the shared group's name, mostly).
        NSURL *source = known ? [installed URLByAppendingPathComponent:relative] : installed;
        NSDictionary *oldInfo = [NSDictionary dictionaryWithContentsOfURL:[source URLByAppendingPathComponent:@"Info.plist"]];
        for (NSString *key in oldInfo) if ([key hasPrefix:@"ALT"]) info[key] = oldInfo[key];
        NSData *data = info ? [NSPropertyListSerialization dataWithPropertyList:info format:NSPropertyListBinaryFormat_v1_0 options:0 error:error] : nil;
        if (![data writeToURL:file options:NSDataWritingAtomic error:error]) return nil;
    }
    NSString *marker = @"Frameworks/InstallerCompatibility.framework";
    NSURL *oldMarker = [installed URLByAppendingPathComponent:marker], *newMarker = [app URLByAppendingPathComponent:marker];
    NSURL *oldCertificate = [oldMarker URLByAppendingPathComponent:@"ALTCertificate.p12"];
    if ([fm fileExistsAtPath:newMarker.path] && [fm fileExistsAtPath:oldCertificate.path]) {
        NSURL *copy = [newMarker URLByAppendingPathComponent:@"ALTCertificate.p12"], *file = [newMarker URLByAppendingPathComponent:@"Info.plist"];
        [fm removeItemAtURL:copy error:nil];
        if (![fm copyItemAtURL:oldCertificate toURL:copy error:error]) return nil;
        NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfURL:file];
        NSDictionary *oldInfo = [NSDictionary dictionaryWithContentsOfURL:[oldMarker URLByAppendingPathComponent:@"Info.plist"]];
        for (NSString *key in oldInfo) if ([key hasPrefix:@"ALT"]) info[key] = oldInfo[key];
        NSData *data = info ? [NSPropertyListSerialization dataWithPropertyList:info format:NSPropertyListBinaryFormat_v1_0 options:0 error:error] : nil;
        if (![data writeToURL:file options:NSDataWritingAtomic error:error]) return nil;
    }
    return entitlements;
}

/// Every framework, dylib and extension anywhere in the app, innermost first.
static NSArray<NSURL *> *StrataNestedCode(NSURL *app) {
    NSMutableArray<NSURL *> *found = [NSMutableArray array];
    for (NSURL *item in [NSFileManager.defaultManager enumeratorAtURL:app includingPropertiesForKeys:nil options:0 errorHandler:nil]) {
        NSString *kind = item.pathExtension.lowercaseString;
        if (![@[@"framework", @"dylib", @"appex"] containsObject:kind]) continue;
        // Some "frameworks" only hold resources; there is nothing in them to sign.
        NSURL *executable = [kind isEqualToString:@"dylib"] ? item : StrataExecutable(item, @"");
        if (executable && [NSFileManager.defaultManager fileExistsAtPath:executable.path]) [found addObject:item];
    }
    return [found sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) { return [@(b.pathComponents.count) compare:@(a.pathComponents.count)]; }];
}
+ (BOOL)signOtherApp:(NSURL *)app p12:(NSData *)p12 password:(NSString *)password profile:(NSData *)profile
applicationIdentifier:(NSString *)applicationIdentifier work:(NSURL *)work error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *secrets = [work URLByAppendingPathComponent:@"signing" isDirectory:YES];
    if (![fm createDirectoryAtURL:secrets withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    BOOL ok = NO;
    @try {
        NSURL *p12URL = [secrets URLByAppendingPathComponent:@"identity.p12"], *profileURL = [secrets URLByAppendingPathComponent:@"app.mobileprovision"];
        // Signing a big app can outlast the screen, and a locked iPhone hides files with complete protection.
        ok = [p12 writeToURL:p12URL options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication error:error] && [profile writeToURL:profileURL options:NSDataWritingAtomic error:error];
        const char *p12Path = p12URL.path.fileSystemRepresentation, *pass = password.UTF8String;
        for (NSURL *item in ok ? StrataNestedCode(app) : @[]) {
            BOOL extension = [item.pathExtension.lowercaseString isEqualToString:@"appex"];
            @autoreleasepool { ok = StrataSignBundle(item, p12Path, pass, extension ? profileURL : nil, @{}, error); }
            if (!ok) break;
        }
        if (ok) ok = StrataSignBundle(app, p12Path, pass, profileURL, @{}, error);
    } @finally {
        [fm removeItemAtURL:secrets error:nil];   // never leave the identity on disk
    }
    if (!ok) return NO;
    NSDictionary *signedWith = [self installedEntitlementsInApp:app];
    for (NSString *relative in signedWith) {
        if ([signedWith[relative][@"application-identifier"] isEqual:applicationIdentifier]) continue;
        if (error) *error = StrataRefreshError(@"The signature didn't come out right, so nothing was installed.");
        return NO;
    }
    return signedWith.count > 0;
}

+ (BOOL)signApp:(NSURL *)app p12:(NSData *)p12 password:(NSString *)password profiles:(NSDictionary<NSString *, NSData *> *)profiles
   entitlements:(NSDictionary<NSString *, NSDictionary *> *)entitlements work:(NSURL *)work error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *secrets = [work URLByAppendingPathComponent:@"signing" isDirectory:YES];
    [fm createDirectoryAtURL:secrets withIntermediateDirectories:YES attributes:nil error:nil];
    NSURL *p12URL = [secrets URLByAppendingPathComponent:@"identity.p12"];
    if (![p12 writeToURL:p12URL options:NSDataWritingAtomic | NSDataWritingFileProtectionComplete error:error]) return NO;
    BOOL ok = YES;
    @try {
        const char *p12Path = p12URL.path.fileSystemRepresentation, *pass = password.UTF8String;
        NSMutableDictionary<NSString *, NSURL *> *profileFiles = [NSMutableDictionary dictionary];
        for (NSString *relative in profiles) {
            NSURL *file = [secrets URLByAppendingPathComponent:[NSString stringWithFormat:@"profile-%lu.mobileprovision", (unsigned long)profileFiles.count]];
            if (![profiles[relative] writeToURL:file options:NSDataWritingAtomic error:error]) { ok = NO; break; }
            profileFiles[relative] = file;
        }
        // Extensions first (their own frameworks, then the extension), then Strata's frameworks, then Strata.
        for (NSString *relative in profiles) {
            if (!ok || relative.length == 0) continue;
            NSURL *bundle = [app URLByAppendingPathComponent:relative];
            ok = StrataSignFrameworks(bundle, p12Path, pass, error) && StrataSignBundle(bundle, p12Path, pass, profileFiles[relative], entitlements[relative], error);
        }
        if (ok) ok = StrataSignFrameworks(app, p12Path, pass, error);
        if (ok) {
            if (!profileFiles[@""]) { if (error) *error = StrataRefreshError(@"No profile for Strata itself."); ok = NO; }
            else ok = StrataSignBundle(app, p12Path, pass, profileFiles[@""], entitlements[@""], error);
        }
    } @finally {
        [fm removeItemAtURL:secrets error:nil];   // never leave the identity on disk
    }
    // Safety check before anything is installed: every signed bundle must keep the App ID it has
    // today, and keep the entitlement keys it has today. A failed check leaves the installed Strata untouched.
    if (ok) {
        NSDictionary *ids = [StrataSelfRefresh bundleIdentifiersInApp:app];
        for (NSString *relative in ids) {
            NSURL *bundle = relative.length ? [app URLByAppendingPathComponent:relative] : app;
            NSString *exec = [NSDictionary dictionaryWithContentsOfURL:[bundle URLByAppendingPathComponent:@"Info.plist"]][@"CFBundleExecutable"];
            NSString *installedExec = [(relative.length ? [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:relative] : NSBundle.mainBundle.bundleURL) URLByAppendingPathComponent:exec ?: @""].path;
            NSDictionary *now = StrataCurrentEntitlements([bundle URLByAppendingPathComponent:exec ?: @""].path);
            NSDictionary *before = StrataCurrentEntitlements(installedExec);
            // An extension that is new in this version is compared with Strata itself.
            if (![NSFileManager.defaultManager fileExistsAtPath:installedExec]) before = StrataCurrentEntitlements(NSBundle.mainBundle.executablePath);
            NSString *appID = now[@"application-identifier"];
            NSSet *missing = [[NSSet setWithArray:before.allKeys] objectsPassingTest:^BOOL(id key, BOOL *stop) { return now[key] == nil; }];
            // With "Use Main Profile" the extensions share Strata's App ID, so compare with today's App ID.
            if (!appID.length || ![appID isEqual:before[@"application-identifier"]] || missing.count) {
                if (error) *error = StrataRefreshError([NSString stringWithFormat:@"Safety check failed for %@ (%@). Nothing was installed.", ids[relative],
                                                        missing.count ? [@"missing " stringByAppendingString:[missing.allObjects componentsJoinedByString:@", "]] : @"wrong App ID"]);
                return NO;
            }
        }
    }
    return ok;
}

+ (NSURL *)zipPayloadIn:(NSURL *)directory error:(NSError **)error {
    dlopen("/System/Library/PrivateFrameworks/PassKitCore.framework/PassKitCore", RTLD_GLOBAL);
    id archiver = [NSClassFromString(@"PKZipArchiver") new];
    NSData *zip = [archiver respondsToSelector:@selector(zippedDataForURL:)] ? [archiver performSelector:@selector(zippedDataForURL:) withObject:directory] : nil;
    if (!zip) { if (error) *error = StrataRefreshError(@"Packing the signed Strata failed."); return nil; }
    NSURL *ipa = [directory.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"Strata-refresh.ipa"];
    return [zip writeToURL:ipa options:NSDataWritingAtomic error:error] ? ipa : nil;
}

static void StrataInstallProgress(uint64_t progress, void *context) {
    void (^block)(double) = (__bridge void (^)(double))context;
    block(MIN(100, progress) / 100.0);
}

/// Opens a session with this iPhone through the loopback VPN. The caller frees both handles.
static BOOL StrataOpenTunnel(NSString *pairingPath, NSString *address, uint16_t port, struct AdapterHandle **adapter,
                             struct RsdHandshakeHandle **handshake, NSError **error) {
    struct sockaddr_in addr = {0};
    addr.sin_len = sizeof(addr); addr.sin_family = AF_INET; addr.sin_port = htons(port);
    if (inet_pton(AF_INET, address.UTF8String, &addr.sin_addr) != 1) {
        if (error) *error = StrataRefreshError([NSString stringWithFormat:@"“%@” isn't a valid device address. Check it in the built-in JIT settings.", address]);
        return NO;
    }
    struct RpPairingFileHandle *pairing = NULL;
    if (StrataIdeviceFailed(rp_pairing_file_read(pairingPath.fileSystemRepresentation, &pairing), @"Reading the pairing file", error)) return NO;
    struct IdeviceFfiError *failure = tunnel_create_rppairing((const idevice_sockaddr *)&addr, sizeof(addr), "Strata", pairing, NULL, NULL, adapter, handshake);
    rp_pairing_file_free(pairing);
    return !StrataIdeviceFailed(failure, @"Connecting to this iPhone (is the VPN connected?)", error);
}

/// The UUIDs of the provisioning profiles installed on this iPhone, or nil when they can't be read.
static NSSet<NSString *> *StrataInstalledProfileUUIDs(struct MisagentClientHandle *client, NSError **error) {
    uint8_t **items = NULL; size_t *lengths = NULL, count = 0;
    if (StrataIdeviceFailed(misagent_copy_all(client, &items, &lengths, &count), @"Reading the installed profiles back", error)) return nil;
    NSMutableSet *uuids = [NSMutableSet set];
    for (size_t i = 0; i < count; i++) {
        NSData *data = [NSData dataWithBytesNoCopy:items[i] length:lengths[i] freeWhenDone:NO];
        NSRange start = [data rangeOfData:[NSData dataWithBytes:"<?xml" length:5] options:0 range:NSMakeRange(0, data.length)];
        if (start.location == NSNotFound) continue;
        NSRange end = [data rangeOfData:[NSData dataWithBytes:"</plist>" length:8] options:0 range:NSMakeRange(start.location, data.length - start.location)];
        if (end.location == NSNotFound) continue;
        NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:[data subdataWithRange:NSMakeRange(start.location, NSMaxRange(end) - start.location)]
                                                                        options:0 format:NULL error:nil];
        NSString *uuid = [plist isKindOfClass:NSDictionary.class] ? plist[@"UUID"] : nil;
        if ([uuid isKindOfClass:NSString.class]) [uuids addObject:uuid.uppercaseString];
    }
    misagent_free_profiles(items, lengths, count);
    return uuids;
}

+ (BOOL)installProfiles:(NSArray<NSData *> *)profiles uuids:(NSArray<NSString *> *)uuids pairingFile:(NSString *)pairingPath
                address:(NSString *)address port:(uint16_t)port progress:(void (^)(double, NSString *))progress error:(NSError **)error {
    if (!profiles.count || profiles.count != uuids.count) {
        if (error) *error = StrataRefreshError(@"There are no profiles to install.");
        return NO;
    }
    struct AdapterHandle *adapter = NULL; struct RsdHandshakeHandle *handshake = NULL;
    struct MisagentClientHandle *client = NULL;
    progress(0, @"Connecting through the VPN…");
    if (!StrataOpenTunnel(pairingPath, address, port, &adapter, &handshake, error)) return NO;
    BOOL ok = NO;
    do {
        if (StrataIdeviceFailed(misagent_connect_rsd(adapter, handshake, &client), @"Opening the profile service", error)) break;
        BOOL installed = YES;
        for (NSUInteger i = 0; i < profiles.count; i++) {
            progress(0.2 + 0.6 * i / profiles.count, @"Installing the new profiles…");
            if (StrataIdeviceFailed(misagent_install(client, profiles[i].bytes, profiles[i].length), @"Installing a profile", error)) { installed = NO; break; }
        }
        if (!installed) break;
        progress(0.85, @"Checking the new profiles…");
        NSSet *present = StrataInstalledProfileUUIDs(client, error);
        if (!present) break;
        BOOL found = YES;
        for (NSString *uuid in uuids) if (![present containsObject:uuid.uppercaseString]) found = NO;
        if (!found) {
            if (error) *error = StrataRefreshError(@"iOS accepted the profiles but doesn't list them, so the refresh isn't confirmed.");
            break;
        }
        ok = YES;
    } while (0);
    if (client) misagent_client_free(client);
    if (handshake) rsd_handshake_free(handshake);
    if (adapter) adapter_free(adapter);
    if (ok) progress(1, @"New profiles installed.");
    return ok;
}

+ (NSString *)deviceIdentifierWithPairingFile:(NSString *)pairingPath address:(NSString *)address port:(uint16_t)port error:(NSError **)error {
    struct AdapterHandle *adapter = NULL; struct RsdHandshakeHandle *handshake = NULL;
    struct LockdowndClientHandle *client = NULL;
    if (!StrataOpenTunnel(pairingPath, address, port, &adapter, &handshake, error)) return nil;
    NSString *identifier = nil;
    if (!StrataIdeviceFailed(lockdownd_connect_rsd(adapter, handshake, &client), @"Asking this iPhone for its ID", error)) {
        plist_t value = NULL;
        if (!StrataIdeviceFailed(lockdownd_get_value(client, "UniqueDeviceID", NULL, &value), @"Reading this iPhone's ID", error) && value) {
            char *text = NULL;
            plist_get_string_val(value, &text);
            if (text) { identifier = @(text); plist_mem_free(text); }
            plist_free(value);
        }
        lockdownd_client_free(client);
    }
    if (handshake) rsd_handshake_free(handshake);
    if (adapter) adapter_free(adapter);
    if (!identifier.length && error && !*error) *error = StrataRefreshError(@"This iPhone didn't tell its ID.");
    return identifier.length ? identifier : nil;
}

+ (BOOL)installIPA:(NSURL *)ipa replacingStrata:(BOOL)replacingStrata pairingFile:(NSString *)pairingPath address:(NSString *)address port:(uint16_t)port
          progress:(void (^)(double, NSString *))progress error:(NSError **)error {
    struct AdapterHandle *adapter = NULL; struct RsdHandshakeHandle *handshake = NULL;
    progress(0, @"Connecting through the VPN…");
    if (!StrataOpenTunnel(pairingPath, address, port, &adapter, &handshake, error)) return NO;

    BOOL ok = NO;
    struct AfcClientHandle *afc = NULL;
    struct InstallationProxyClientHandle *installer = NULL;
    do {
        if (StrataIdeviceFailed(afc_client_connect_rsd(adapter, handshake, &afc), @"Opening the file service", error)) break;
        struct IdeviceFfiError *mkdirError = afc_make_directory(afc, "/PublicStaging");
        if (mkdirError) idevice_error_free(mkdirError);   // already exists
        NSString *remote = replacingStrata ? @"/PublicStaging/Strata-refresh.ipa" : @"/PublicStaging/Strata-app.ipa";
        struct AfcFileHandle *file = NULL;
        if (StrataIdeviceFailed(afc_file_open(afc, remote.UTF8String, AfcWrOnly, &file), @"Creating the upload", error)) break;
        NSFileHandle *reader = [NSFileHandle fileHandleForReadingFromURL:ipa error:error];
        unsigned long long total = [[NSFileManager.defaultManager attributesOfItemAtPath:ipa.path error:nil] fileSize], sent = 0;
        BOOL uploaded = reader != nil;
        while (uploaded) @autoreleasepool {
            NSData *chunk = [reader readDataUpToLength:1 << 20 error:error];
            if (!chunk) { uploaded = NO; break; }
            if (chunk.length == 0) break;
            if (StrataIdeviceFailed(afc_file_write(file, chunk.bytes, chunk.length), @"Uploading", error)) { uploaded = NO; break; }
            sent += chunk.length;
            progress(total ? 0.5 * sent / total : 0, replacingStrata ? @"Uploading the signed Strata…" : @"Uploading the app…");
        }
        [reader closeFile];
        struct IdeviceFfiError *closeError = afc_file_close(file);
        if (closeError) idevice_error_free(closeError);
        if (!uploaded) break;
        if (StrataIdeviceFailed(installation_proxy_connect_rsd(adapter, handshake, &installer), @"Opening the installer", error)) break;
        progress(0.5, @"Installing…");
        void (^step)(double) = ^(double fraction) { progress(0.5 + fraction / 2, @"Installing…"); };
        struct IdeviceFfiError *failure = replacingStrata ? installation_proxy_upgrade_with_callback(installer, remote.UTF8String, NULL, StrataInstallProgress, (__bridge void *)step)
                                                          : installation_proxy_install_with_callback(installer, remote.UTF8String, NULL, StrataInstallProgress, (__bridge void *)step);
        // The uploaded copy would otherwise keep taking space.
        struct IdeviceFfiError *cleanup = replacingStrata ? NULL : afc_remove_path(afc, remote.UTF8String);
        if (cleanup) idevice_error_free(cleanup);
        if (StrataIdeviceFailed(failure, @"Installing", error)) break;
        ok = YES;
    } while (0);
    if (installer) installation_proxy_client_free(installer);
    if (afc) afc_client_free(afc);
    if (handshake) rsd_handshake_free(handshake);
    if (adapter) adapter_free(adapter);
    return ok;
}

+ (NSDictionary<NSString *, NSData *> *)installedApps:(NSArray<NSString *> *)identifiers icons:(NSSet<NSString *> *)icons
                                          pairingFile:(NSString *)pairingPath address:(NSString *)address port:(uint16_t)port error:(NSError **)error {
    if (!identifiers.count) return @{};
    struct AdapterHandle *adapter = NULL; struct RsdHandshakeHandle *handshake = NULL;
    if (!StrataOpenTunnel(pairingPath, address, port, &adapter, &handshake, error)) return nil;
    NSMutableDictionary<NSString *, NSData *> *found = nil;
    struct InstallationProxyClientHandle *installer = NULL;
    struct SpringBoardServicesClientHandle *springboard = NULL;
    do {
        if (StrataIdeviceFailed(installation_proxy_connect_rsd(adapter, handshake, &installer), @"Opening the installer", error)) break;
        NSUInteger wanted = identifiers.count;
        const char **names = calloc(wanted, sizeof(char *));
        for (NSUInteger i = 0; i < wanted; i++) names[i] = identifiers[i].UTF8String;
        void *list = NULL; size_t count = 0;
        struct IdeviceFfiError *failure = installation_proxy_get_apps(installer, NULL, names, wanted, &list, &count);
        free(names);
        if (StrataIdeviceFailed(failure, @"Reading the installed apps", error)) break;
        found = [NSMutableDictionary dictionary];
        plist_t *apps = list;
        for (size_t i = 0; i < count; i++) {
            plist_t value = plist_dict_get_item(apps[i], "CFBundleIdentifier");
            char *text = NULL;
            if (value) plist_get_string_val(value, &text);
            NSString *identifier = text ? @(text) : nil;
            if (text) plist_mem_free(text);
            if ([identifiers containsObject:identifier ?: @""]) found[identifier] = NSData.data;
        }
        if (apps) idevice_plist_array_free(apps, count);
        // Icons are only decoration: without them the list is still right.
        NSArray *pictures = [found.allKeys filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *key, NSDictionary *bindings) { return [icons containsObject:key]; }]];
        if (!pictures.count || StrataIdeviceFailed(springboard_services_connect_rsd(adapter, handshake, &springboard), @"Reading icons", NULL)) break;
        for (NSString *identifier in pictures) {
            void *bytes = NULL; size_t length = 0;
            if (StrataIdeviceFailed(springboard_services_get_icon(springboard, identifier.UTF8String, &bytes, &length), @"Reading an icon", NULL) || !bytes) continue;
            found[identifier] = [NSData dataWithBytes:bytes length:length];
            idevice_data_free(bytes, length);
        }
    } while (0);
    if (springboard) springboard_services_free(springboard);
    if (installer) installation_proxy_client_free(installer);
    if (handshake) rsd_handshake_free(handshake);
    if (adapter) adapter_free(adapter);
    return found;
}

+ (BOOL)deleteApp:(NSString *)identifier pairingFile:(NSString *)pairingPath address:(NSString *)address port:(uint16_t)port error:(NSError **)error {
    NSString *own = NSBundle.mainBundle.bundleIdentifier;
    if (!identifier.length || !own.length || [identifier isEqualToString:own] || [identifier hasPrefix:[own stringByAppendingString:@"."]]) {
        if (error) *error = StrataRefreshError(@"Strata can't delete itself.");
        return NO;
    }
    struct AdapterHandle *adapter = NULL; struct RsdHandshakeHandle *handshake = NULL;
    struct InstallationProxyClientHandle *installer = NULL;
    if (!StrataOpenTunnel(pairingPath, address, port, &adapter, &handshake, error)) return NO;
    BOOL ok = !StrataIdeviceFailed(installation_proxy_connect_rsd(adapter, handshake, &installer), @"Opening the installer", error) &&
              !StrataIdeviceFailed(installation_proxy_uninstall(installer, identifier.UTF8String, NULL), @"Deleting the app", error);
    if (installer) installation_proxy_client_free(installer);
    if (handshake) rsd_handshake_free(handshake);
    if (adapter) adapter_free(adapter);
    return ok;
}

@end
