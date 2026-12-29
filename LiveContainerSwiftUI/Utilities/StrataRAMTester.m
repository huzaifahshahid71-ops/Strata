#import "StrataRAMTester.h"
#import "../../LiveProcess/StrataRAM.h"
#import "../../LiveContainer/FoundationPrivate.h"
#import "LCUtils.h"
#import <Metal/Metal.h>
#import <os/proc.h>
#import <sys/sysctl.h>

typedef NS_ENUM(NSInteger, StrataRAMPhase) {
    StrataRAMPhaseIdle,
    StrataRAMPhaseAppOnly,
    StrataRAMPhaseHolderStart,
    StrataRAMPhaseWithHelper,
};

static NSString *StrataGB(uint64_t bytes) { return [NSString stringWithFormat:@"%.2f GB", bytes / 1073741824.0]; }
static uint64_t StrataNum(NSDictionary *d, NSString *key) { return [d[key] unsignedLongLongValue]; }

@class StrataRAMTester;
@interface StrataRAMLink : NSObject <StrataRAMHost>
@property(nonatomic, weak) StrataRAMTester *tester;
@property(nonatomic) NSInteger generation;
@property(nonatomic) NSInteger phase;
@property(nonatomic, copy) NSString *role;
@end

@interface StrataRAMTester () <NSXPCListenerDelegate>
- (void)link:(StrataRAMLink *)link holderReady:(NSXPCListenerEndpoint *)endpoint pid:(int)pid;
- (void)link:(StrataRAMLink *)link progress:(NSDictionary *)info;
- (void)link:(StrataRAMLink *)link finished:(NSDictionary *)info;
- (void)linkEnded:(StrataRAMLink *)link;
@end

@implementation StrataRAMLink
- (void)holderReady:(NSXPCListenerEndpoint *)endpoint pid:(int)pid {
    dispatch_async(dispatch_get_main_queue(), ^{ self.role = @"holder"; [self.tester link:self holderReady:endpoint pid:pid]; });
}
- (void)probeProgress:(NSDictionary *)info {
    dispatch_async(dispatch_get_main_queue(), ^{ self.role = @"probe"; [self.tester link:self progress:info]; });
}
- (void)probeFinished:(NSDictionary *)info {
    dispatch_async(dispatch_get_main_queue(), ^{ self.role = @"probe"; [self.tester link:self finished:info]; });
}
@end

@implementation StrataRAMTester {
    NSXPCListener *_listener;
    NSMutableSet<NSXPCConnection *> *_connections;
    NSInteger _generation;
    StrataRAMPhase _phase;
    NSExtension *_probe;
    NSMutableArray<NSExtension *> *_holders;
    NSMutableArray<NSXPCListenerEndpoint *> *_holderEndpoints;
    NSDictionary *_last;
    BOOL _probeDone;
    NSDate *_holderEnded;
    NSString *_holderEndReason;
    NSDictionary *_resultA;
    NSDictionary *_resultB;
    NSDate *_started;
    NSString *_holderShortfall;
}

+ (NSURL *)reportURL {
    NSURL *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject;
    return [documents URLByAppendingPathComponent:@"ram-test.txt"];
}

+ (NSDictionary *)systemInfo {
    char machine[64] = {0};
    size_t size = sizeof(machine);
    sysctlbyname("hw.machine", machine, &size, NULL, 0);
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    uint64_t gpu = 0;
    if (@available(iOS 16.0, *)) gpu = device.recommendedMaxWorkingSetSize;
    NSDictionary *bundle = NSBundle.mainBundle.infoDictionary;
    NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
    return @{
        @"physical": @(NSProcessInfo.processInfo.physicalMemory),
        @"gpuWorkingSet": @(gpu),
        @"strataAvailable": @(os_proc_available_memory()),
        @"model": @(machine),
        @"ios": [NSString stringWithFormat:@"%ld.%ld.%ld", (long)os.majorVersion, (long)os.minorVersion, (long)os.patchVersion],
        @"strata": bundle[@"StrataRevision"] ? [NSString stringWithFormat:@"%@ (r%@)", bundle[@"StrataMarketingVersion"] ?: @"5.0", bundle[@"StrataRevision"]] : [NSString stringWithFormat:@"%@ (%@)", bundle[@"CFBundleShortVersionString"] ?: @"?", bundle[@"CFBundleVersion"] ?: @"?"],
    };
}

- (void)emit:(NSString *)status bytes:(uint64_t)bytes report:(NSString *)report {
    if (!self.onUpdate) return;
    NSMutableDictionary *state = [@{@"running": @(_running), @"status": status ?: @"", @"currentBytes": @(bytes)} mutableCopy];
    if (report) state[@"report"] = report;
    self.onUpdate(state);
}

#pragma mark Flow

- (void)start {
    if (_running) return;
    _running = YES;
    _generation++;
    _resultA = _resultB = nil;
    _holderEndpoints = [NSMutableArray array];
    _holders = [NSMutableArray array];
    _holderEnded = nil;
    _holderShortfall = nil;
    _holderEndReason = nil;
    _started = NSDate.date;
    _connections = [NSMutableSet set];
    _listener = [NSXPCListener anonymousListener];
    _listener.delegate = self;
    [_listener resume];
    [self launchProbe:@"app"];
}

- (void)stop {
    if (!_running) return;
    if (_phase == StrataRAMPhaseAppOnly && !_probeDone && _last) _resultA = [self resultFromLast:@"Stopped by you"];
    if (_phase == StrataRAMPhaseWithHelper && !_probeDone && _last) _resultB = [self resultFromLast:@"Stopped by you"];
    [self finishWithNote:@"Stopped before the test finished."];
}

- (void)launchProbe:(NSString *)mode {
    _phase = [mode isEqual:@"helper"] ? StrataRAMPhaseWithHelper : StrataRAMPhaseAppOnly;
    _probeDone = NO;
    _last = nil;
    NSMutableDictionary *extra = [@{StrataRAMProbeModeKey: mode, @"strataRAMFill": _compressibleFill ? @"compressible" : @"random"} mutableCopy];
    if (_holderEndpoints.count) extra[StrataRAMHolderEndpointKey] = [_holderEndpoints copy];
    [self emit:_phase == StrataRAMPhaseAppOnly ? @"A. App only: starting test process…" : @"B. App + helper: starting test process…" bytes:0 report:nil];
    _probe = [self launchRole:@"probe" extra:extra];
    NSInteger generation = _generation;
    StrataRAMPhase phase = _phase;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (generation == self->_generation && phase == self->_phase && !self->_last && !self->_probeDone) {
            [self probeEnded:@"The test process did not start within 20 seconds"];
        }
    });
}

- (void)launchHolder {
    _phase = StrataRAMPhaseHolderStart;
    NSUInteger index = _holderEndpoints.count;
    [self emit:[NSString stringWithFormat:@"B. App + helper: starting memory helper %lu of %lu…", (unsigned long)index + 1, (unsigned long)StrataRAMMaxHolders] bytes:0 report:nil];
    NSExtension *holder = [self launchRole:@"holder" extra:@{}];
    if (holder) [_holders addObject:holder];
    NSInteger generation = _generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (generation == self->_generation && self->_phase == StrataRAMPhaseHolderStart && self->_holderEndpoints.count == index) {
            [self holdersDoneOrFailed:@"did not start within 15 seconds"];
        }
    });
}

// Go on with the helpers that started; fail B only if none did.
- (void)holdersDoneOrFailed:(NSString *)reason {
    if (_holderEndpoints.count) {
        _holderShortfall = [NSString stringWithFormat:@"Helper %lu %@", (unsigned long)_holderEndpoints.count + 1, reason];
        [self launchProbe:@"helper"];
    } else {
        _resultB = @{@"failed": [@"The memory helper " stringByAppendingString:reason]};
        [self finishWithNote:nil];
    }
}

- (NSExtension *)launchRole:(NSString *)role extra:(NSDictionary *)extra {
    NSError *error = nil;
    NSString *identifier = LCUtils.liveProcessBundleIdentifier;
    NSExtension *extension = identifier ? [NSExtension extensionWithIdentifier:identifier error:&error] : nil;
    NSInteger generation = _generation;
    StrataRAMPhase phase = _phase;
    __weak typeof(self) weakSelf = self;
    if (!extension) {
        NSString *reason = error.localizedDescription ?: @"LiveProcess extension not found. Reinstall Strata with Keep All Extensions.";
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf process:role ended:reason generation:generation phase:phase]; });
        return nil;
    }
    extension.preferredLanguages = @[];
    NSMutableDictionary *info = [@{StrataRAMRoleKey: role, StrataRAMHostEndpointKey: _listener.endpoint} mutableCopy];
    [info addEntriesFromDictionary:extra];
    NSExtensionItem *item = [NSExtensionItem new];
    item.userInfo = info;
    [extension setRequestInterruptionBlock:^(NSUUID *uuid) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf process:role ended:nil generation:generation phase:phase]; });
    }];
    [extension setRequestCancellationBlock:^(NSUUID *uuid, NSError *cancelError) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf process:role ended:cancelError.localizedDescription generation:generation phase:phase]; });
    }];
    [extension beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *requestID) {
        if (!requestID) dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf process:role ended:@"iOS refused to start the test process" generation:generation phase:phase]; });
    }];
    return extension;
}

- (void)process:(NSString *)role ended:(NSString *)reason generation:(NSInteger)generation phase:(StrataRAMPhase)phase {
    if (generation != _generation || !_running) return;
    if (![role isEqual:@"holder"] && phase != _phase) return;
    if ([role isEqual:@"holder"]) {
        if (!_holderEnded) { _holderEnded = NSDate.date; _holderEndReason = reason; }
        if (_phase == StrataRAMPhaseHolderStart) {
            [self holdersDoneOrFailed:[@"stopped before it was ready" stringByAppendingString:reason ? [@": " stringByAppendingString:reason] : @""]];
        }
        return;
    }
    [self probeEnded:reason];
}

- (NSDictionary *)resultFromLast:(NSString *)note {
    NSMutableDictionary *result = [(_last ?: @{}) mutableCopy];
    result[@"endedEarly"] = note;
    return result;
}

- (void)probeEnded:(NSString *)reason {
    if (_probeDone) return;
    _probeDone = YES;
    NSString *note = reason ?: @"Killed by iOS (or crashed) — last value received is shown";
    if (!_last) {
        [self record:@{@"failed": note}];
    } else {
        [self record:[self resultFromLast:note]];
    }
}

- (void)record:(NSDictionary *)result {
    if (_phase == StrataRAMPhaseAppOnly) {
        _resultA = result;
        [_probe _kill:SIGKILL];
        _probe = nil;
        // Let iOS reclaim the first test's memory before B starts.
        NSInteger generation = _generation;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (generation == self->_generation && self->_running) [self launchHolder];
        });
    } else if (_phase == StrataRAMPhaseWithHelper) {
        _resultB = result;
        [self finishWithNote:nil];
    }
}

- (void)finishWithNote:(NSString *)note {
    _generation++;
    _phase = StrataRAMPhaseIdle;
    [_probe _kill:SIGKILL];
    for (NSExtension *holder in _holders) [holder _kill:SIGKILL];
    [_holders removeAllObjects];
    _probe = nil;
    for (NSXPCConnection *connection in _connections) [connection invalidate];
    [_connections removeAllObjects];
    [_listener invalidate];
    _listener = nil;
    _running = NO;
    NSString *report = [self composeReport:note];
    NSURL *url = StrataRAMTester.reportURL;
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:url.path];
    NSData *data = [[report stringByAppendingString:@"\n\n"] dataUsingEncoding:NSUTF8StringEncoding];
    if (handle) { [handle seekToEndOfFile]; [handle writeData:data]; [handle closeFile]; }
    else [data writeToURL:url atomically:YES];
    [self emit:note ? @"Stopped" : @"Finished" bytes:0 report:report];
}

#pragma mark Report

- (NSString *)composeReport:(NSString *)note {
    NSDictionary *sys = StrataRAMTester.systemInfo;
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:@"Strata RAM test — %@", [formatter stringFromDate:_started ?: NSDate.date]]];
    [lines addObject:[NSString stringWithFormat:@"Device: %@ · iOS %@ · Strata %@", sys[@"model"], sys[@"ios"], sys[@"strata"]]];
    [lines addObject:[NSString stringWithFormat:@"Total RAM: %@", StrataGB(StrataNum(sys, @"physical"))]];
    [lines addObject:[NSString stringWithFormat:@"GPU memory limit (Metal recommendedMaxWorkingSetSize): %@ — the helper does not raise this", StrataGB(StrataNum(sys, @"gpuWorkingSet"))]];
    [lines addObject:_compressibleFill
        ? @"Fill: one byte per page (compresses to almost nothing, so totals can pass physical RAM)"
        : @"Fill: random data (can't be compressed, so totals are real usable RAM)"];
    if (note) [lines addObject:note];
    [lines addObject:@""];

    NSDictionary *a = _resultA;
    uint64_t limitA = 0;
    if (!a) {
        [lines addObject:@"A. App only: not run"];
    } else if (a[@"failed"]) {
        [lines addObject:[@"A. App only: failed — " stringByAppendingString:a[@"failed"]]];
    } else {
        limitA = StrataNum(a, @"startAvailable") + StrataNum(a, @"startFootprint");
        [lines addObject:[NSString stringWithFormat:@"A. App only: %@ reached", StrataGB(StrataNum(a, @"ownBytes"))]];
        [lines addObject:[@"   Stopped: " stringByAppendingString:a[@"endedEarly"] ?: a[@"ownStopReason"] ?: @"?"]];
        if ([a[@"availableReported"] boolValue]) {
            [lines addObject:[NSString stringWithFormat:@"   At start: %@ available, %@ in use → process limit about %@", StrataGB(StrataNum(a, @"startAvailable")), StrataGB(StrataNum(a, @"startFootprint")), StrataGB(limitA)]];
        } else {
            [lines addObject:@"   iOS did not report available memory for the test process."];
        }
        [lines addObject:[NSString stringWithFormat:@"   Signed entitlements in test process: increased memory %@, debugging memory %@", [a[@"memoryEntitlement"] boolValue] ? @"yes" : @"no", [a[@"debugMemoryEntitlement"] boolValue] ? @"yes" : @"no"]];
    }

    NSDictionary *b = _resultB;
    if (!b) {
        [lines addObject:@"B. App + helper: not run"];
    } else if (b[@"failed"]) {
        [lines addObject:[@"B. App + helper: failed — " stringByAppendingString:b[@"failed"]]];
    } else {
        uint64_t own = StrataNum(b, @"ownBytes"), helper = StrataNum(b, @"helperBytes");
        [lines addObject:[NSString stringWithFormat:@"B. App + helper: %@ total (own %@ + helper %@)", StrataGB(own + helper), StrataGB(own), StrataGB(helper)]];
        [lines addObject:[NSString stringWithFormat:@"   Method: MeloNX 2.7 (purgeable memory owned by the helper, xpc_shmem, remapped to fixed addresses); helpers started: %@ of %lu", b[@"helpers"] ?: @(_holderEndpoints.count), (unsigned long)StrataRAMMaxHolders]];
        if (_holderShortfall) [lines addObject:[@"   " stringByAppendingString:_holderShortfall]];
        if (b[@"availableAfterHelper"]) [lines addObject:[NSString stringWithFormat:@"   Test process after helper memory: %@ available, %@ in use", StrataGB(StrataNum(b, @"availableAfterHelper")), StrataGB(StrataNum(b, @"footprintAfterHelper"))]];
        NSArray *helperStatus = b[@"helperStatus"];
        for (NSUInteger i = 0; i < helperStatus.count; i++) {
            NSDictionary *h = helperStatus[i];
            [lines addObject:[h[@"alive"] boolValue]
                ? [NSString stringWithFormat:@"   Helper %lu: gave %@, its own use %@, %@ left", (unsigned long)i + 1, StrataGB(StrataNum(h, @"granted")), StrataGB(StrataNum(h, @"footprint")), StrataGB(StrataNum(h, @"available"))]
                : [NSString stringWithFormat:@"   Helper %lu: not responding (killed?)", (unsigned long)i + 1]];
        }
        if (b[@"sharedCounts"]) [lines addObject:[NSString stringWithFormat:@"   Helper memory counted against the test process: %@", [b[@"sharedCounts"] boolValue] ? @"yes — the trick does not work here" : @"no"]];
        if (b[@"helperStopReason"]) [lines addObject:[@"   Helper chunks stopped: " stringByAppendingString:b[@"helperStopReason"]]];
        if (b[@"ownStopReason"]) [lines addObject:[@"   Own memory stopped: " stringByAppendingString:b[@"ownStopReason"]]];
        NSString *first;
        if (b[@"endedEarly"]) {
            first = _holderEnded ? @"the helper process died first, then the test process ended" : [@"the test process ended: " stringByAppendingString:b[@"endedEarly"]];
        } else if ([b[@"helperDied"] boolValue]) {
            first = @"the helper process died first";
        } else if ([b[@"mapFailed"] boolValue]) {
            first = @"the shared region failed to map";
        } else {
            first = @"nothing was killed; both stopped at their safety margin";
        }
        [lines addObject:[@"   What failed first: " stringByAppendingString:first]];
        if (a && !a[@"failed"]) {
            int64_t gain = (int64_t)(own + helper) - (int64_t)StrataNum(a, @"ownBytes");
            [lines addObject:[NSString stringWithFormat:@"   Gain over A: %@%@", gain >= 0 ? @"+" : @"-", StrataGB((uint64_t)llabs(gain))]];
        }
    }

    [lines addObject:@""];
    if (limitA >= (4800ull << 20)) {
        [lines addObject:[NSString stringWithFormat:@"Increased memory limit active: yes (limit about %@)", StrataGB(limitA)]];
    } else if (limitA > 0 && limitA < (3700ull << 20)) {
        [lines addObject:[NSString stringWithFormat:@"Increased memory limit active: probably not (limit about %@; about 3 GB means the standard limit)", StrataGB(limitA)]];
    } else if (limitA > 0) {
        [lines addObject:[NSString stringWithFormat:@"Increased memory limit active: unclear (limit about %@)", StrataGB(limitA)]];
    }
    return [lines componentsJoinedByString:@"\n"];
}

#pragma mark Links

- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    StrataRAMLink *link = [StrataRAMLink new];
    link.tester = self;
    NSInteger generation = _generation;
    link.generation = generation;
    link.phase = _phase;
    NSXPCInterface *interface = [NSXPCInterface interfaceWithProtocol:@protocol(StrataRAMHost)];
    NSSet *plist = [NSSet setWithObjects:NSDictionary.class, NSArray.class, NSString.class, NSNumber.class, nil];
    [interface setClasses:plist forSelector:@selector(probeProgress:) argumentIndex:0 ofReply:NO];
    [interface setClasses:plist forSelector:@selector(probeFinished:) argumentIndex:0 ofReply:NO];
    connection.exportedInterface = interface;
    connection.exportedObject = link;
    __weak typeof(self) weakSelf = self;
    __weak NSXPCConnection *weakConnection = connection;
    void (^ended)(void) = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            StrataRAMTester *tester = weakSelf;
            if (weakConnection) [tester->_connections removeObject:weakConnection];
            [tester linkEnded:link];
        });
    };
    connection.invalidationHandler = ended;
    connection.interruptionHandler = ended;
    dispatch_async(dispatch_get_main_queue(), ^{ [self->_connections addObject:connection]; });
    [connection resume];
    return YES;
}

- (void)link:(StrataRAMLink *)link holderReady:(NSXPCListenerEndpoint *)endpoint pid:(int)pid {
    if (link.generation != _generation || _phase != StrataRAMPhaseHolderStart) return;
    [_holderEndpoints addObject:endpoint];
    if (_holderEndpoints.count < StrataRAMMaxHolders) [self launchHolder];
    else [self launchProbe:@"helper"];
}

- (void)link:(StrataRAMLink *)link progress:(NSDictionary *)info {
    if (link.generation != _generation || link.phase != _phase || _probeDone) return;
    _last = info;
    uint64_t own = StrataNum(info, @"ownBytes"), helper = StrataNum(info, @"helperBytes");
    NSString *status = _phase == StrataRAMPhaseAppOnly
        ? [NSString stringWithFormat:@"A. App only: %@", StrataGB(own)]
        : [NSString stringWithFormat:@"B. App + helper: %@ (helper %@, own %@)", StrataGB(own + helper), StrataGB(helper), StrataGB(own)];
    [self emit:status bytes:own + helper report:nil];
}

- (void)link:(StrataRAMLink *)link finished:(NSDictionary *)info {
    if (link.generation != _generation || link.phase != _phase || _probeDone) return;
    _probeDone = YES;
    _last = info;
    [self record:info];
}

- (void)linkEnded:(StrataRAMLink *)link {
    if (link.generation != _generation || !_running) return;
    if ([link.role isEqual:@"holder"]) {
        [self process:@"holder" ended:nil generation:link.generation phase:StrataRAMPhaseHolderStart];
    } else if ([link.role isEqual:@"probe"] && link.phase == _phase) {
        [self probeEnded:nil];
    }
}
@end
