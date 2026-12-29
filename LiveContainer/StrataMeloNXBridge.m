// Lets MeloNX 2.7's RAM donors work while MeloNX runs as a Strata guest.
// A guest is never really installed, so iOS can't launch its MeloNXRamDonor
// extension. Requests for any "RamDonor" extension are redirected to Strata's
// LiveProcess, which runs StrataMeloNXDonorMain (LiveProcess/StrataMeloNXDonor.m).
// Based on huzaifahshahid71-ops/melonx-livecontainer-ram-bridge (GPLv3), built in
// natively instead of patching a weak dylib into the IPA.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>

@interface NSExtension : NSObject
+ (instancetype)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
- (void)beginExtensionRequestWithInputItems:(NSArray *)items completion:(void (^)(NSUUID *))callback;
@end

static NSString *StrataMLXLiveProcessID;
static const void *StrataMLXRedirectedKey = &StrataMLXRedirectedKey;
static id (*orig_extensionWithIdentifier)(id, SEL, NSString *, NSError **);
static void (*orig_beginExtensionRequest)(id, SEL, NSArray *, id);
static NSString *(*orig_donorBundleIdentifier)(id, SEL);
static dispatch_queue_t StrataMLXWatchQueue;
static volatile bool StrataMLXDonorClassHandled;

static void StrataMLXLog(NSString *message) {
    NSLog(@"[Strata MeloNX bridge] %@", message);
    // Also into the guest's Documents, so it can be read from Files.
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/StrataMeloNXBridge.log"];
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", NSDate.date, message];
    NSFileHandle *file = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!file) { [line writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil]; return; }
    [file seekToEndOfFile];
    [file writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [file closeFile];
}

static BOOL StrataMLXIsDonor(NSString *identifier) {
    return identifier && [identifier rangeOfString:@"RamDonor" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

static id hook_extensionWithIdentifier(id self, SEL _cmd, NSString *identifier, NSError **error) {
    if (!StrataMLXIsDonor(identifier) || !StrataMLXLiveProcessID) return orig_extensionWithIdentifier(self, _cmd, identifier, error);
    NSError *localError = nil;
    id extension = orig_extensionWithIdentifier(self, _cmd, StrataMLXLiveProcessID, &localError);
    StrataMLXLog([NSString stringWithFormat:@"Redirected %@ to %@: %@", identifier, StrataMLXLiveProcessID, extension ? @"ok" : localError.localizedDescription]);
    if (error) *error = localError;
    if (extension) objc_setAssociatedObject(extension, StrataMLXRedirectedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return extension;
}

static void hook_beginExtensionRequest(id self, SEL _cmd, NSArray *items, id completion) {
    if (objc_getAssociatedObject(self, StrataMLXRedirectedKey)) {
        NSExtensionItem *item = items.firstObject;
        NSMutableDictionary *info = [item.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
        info[@"strataRAMRole"] = @"melonxDonor";
        item.userInfo = info;
        StrataMLXLog(@"Starting a MeloNX donor in LiveProcess");
    }
    orig_beginExtensionRequest(self, _cmd, items, completion);
}

// If the guest's PlugIns folder is gone, MeloNX finds no donor; report one anyway.
static NSString *hook_donorBundleIdentifier(id self, SEL _cmd) {
    return orig_donorBundleIdentifier(self, _cmd) ?: @"com.strata.melonx.RamDonor";
}

static void StrataMLXCheckForDonorClass(void) {
    if (StrataMLXDonorClassHandled) return;
    Class donor = objc_getClass("MLXRamDonor");
    if (!donor) return;
    StrataMLXDonorClassHandled = true;
    Method method = class_getClassMethod(donor, NSSelectorFromString(@"donorBundleIdentifier"));
    if (method) {
        orig_donorBundleIdentifier = (NSString *(*)(id, SEL))method_setImplementation(method, (IMP)hook_donorBundleIdentifier);
        StrataMLXLog(@"Found MeloNX's RAM donor manager");
    } else {
        StrataMLXLog(@"MLXRamDonor has no donorBundleIdentifier; is this MeloNX 2.7 or later?");
    }
}

// Hooking inside a dyld callback isn't safe, so check from a queue, twice.
static void StrataMLXImageAdded(const struct mach_header *header, intptr_t slide) {
    if (StrataMLXDonorClassHandled) return;
    dispatch_async(StrataMLXWatchQueue, ^{ StrataMLXCheckForDonorClass(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), StrataMLXWatchQueue, ^{ StrataMLXCheckForDonorClass(); });
}

__attribute__((constructor))
static void StrataMLXBridgeInit(void) {
    // Find Strata's LiveProcess next to this framework (Strata.app/Frameworks/X.framework/X);
    // cache it now, before the guest's bundle replaces the main bundle.
    Dl_info info;
    if (dladdr((const void *)&StrataMLXBridgeInit, &info) && info.dli_fname) {
        NSString *app = @(info.dli_fname).stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        StrataMLXLiveProcessID = [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"PlugIns/LiveProcess.appex/Info.plist"]][@"CFBundleIdentifier"];
    }
    if (!StrataMLXLiveProcessID) return;
    Class extension = NSClassFromString(@"NSExtension");
    Method factory = class_getClassMethod(extension, @selector(extensionWithIdentifier:error:));
    Method begin = class_getInstanceMethod(extension, @selector(beginExtensionRequestWithInputItems:completion:));
    if (!factory || !begin) return;
    orig_extensionWithIdentifier = (id (*)(id, SEL, NSString *, NSError **))method_setImplementation(factory, (IMP)hook_extensionWithIdentifier);
    orig_beginExtensionRequest = (void (*)(id, SEL, NSArray *, id))method_setImplementation(begin, (IMP)hook_beginExtensionRequest);
    StrataMLXWatchQueue = dispatch_queue_create("com.strata.melonx.bridge", DISPATCH_QUEUE_SERIAL);
    _dyld_register_func_for_add_image(StrataMLXImageAdded);
}
