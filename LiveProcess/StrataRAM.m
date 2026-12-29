// Strata helper-process memory (holder/donor + probe) and the guest C API.
// The donor follows MeloNX 2.7: purgeable memory owned by the donor process,
// shared as xpc_shmem, mapped by the app and remapped to fixed addresses.
#import "StrataRAM.h"
#import <dlfcn.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <os/proc.h>
#import <sys/mman.h>
#import <unistd.h>

// The iOS SDK hides mach/mach_vm.h; the calls are available.
extern kern_return_t mach_vm_allocate(vm_map_t target, mach_vm_address_t *address, mach_vm_size_t size, int flags);
extern kern_return_t mach_vm_deallocate(vm_map_t target, mach_vm_address_t address, mach_vm_size_t size);
extern kern_return_t mach_vm_remap(vm_map_t target, mach_vm_address_t *address, mach_vm_size_t size, mach_vm_offset_t mask, int flags, vm_map_t source, mach_vm_address_t sourceAddress, boolean_t copy, vm_prot_t *currentProtection, vm_prot_t *maxProtection, vm_inherit_t inheritance);
#ifndef VM_FLAGS_PURGABLE
#define VM_FLAGS_PURGABLE 0x2
#endif
#ifndef VM_FLAGS_OVERWRITE
#define VM_FLAGS_OVERWRITE 0x4000
#endif

static uint64_t StrataRAMAvailable(void) { return os_proc_available_memory(); }

static uint64_t StrataRAMFootprint(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return info.phys_footprint;
}

// YES: fill every byte with random data, which iOS can't compress, so the result
// is real usable RAM. NO: one byte per page, which compresses to almost nothing.
static BOOL StrataRAMRandomFill = YES;
static uint64_t StrataRAMRandomState = 0x9E3779B97F4A7C15ULL;

static void StrataRAMTouch(void *region, uint64_t size) {
    if (!StrataRAMRandomFill) {
        volatile uint8_t *bytes = region;
        size_t page = (size_t)getpagesize();
        for (uint64_t offset = 0; offset < size; offset += page) bytes[offset] = 1;
        return;
    }
    uint64_t *words = region, x = StrataRAMRandomState;
    for (uint64_t i = 0, n = size / sizeof(uint64_t); i < n; i++) {
        x ^= x << 13; x ^= x >> 7; x ^= x << 17;  // xorshift64
        words[i] = x;
    }
    StrataRAMRandomState = x;
}

static BOOL StrataRAMEntitled(NSString *name) {
    void *(*create)(CFAllocatorRef) = dlsym(RTLD_DEFAULT, "SecTaskCreateFromSelf");
    CFTypeRef (*copyValue)(void *, CFStringRef, CFErrorRef *) = dlsym(RTLD_DEFAULT, "SecTaskCopyValueForEntitlement");
    if (!create || !copyValue) return NO;
    void *task = create(kCFAllocatorDefault);
    if (!task) return NO;
    CFTypeRef value = copyValue(task, (__bridge CFStringRef)name, NULL);
    CFRelease(task);
    BOOL result = value && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue(value);
    if (value) CFRelease(value);
    return result;
}

NSXPCInterface *StrataMemoryHolderInterface(void) {
    NSXPCInterface *interface = [NSXPCInterface interfaceWithProtocol:@protocol(StrataMemoryHolder)];
    [interface setXPCType:XPC_TYPE_SHMEM forSelector:@selector(allocateChunk:reply:) argumentIndex:0 ofReply:YES];
    return interface;
}

static NSXPCInterface *StrataRAMHostInterface(void) {
    return [NSXPCInterface interfaceWithProtocol:@protocol(StrataRAMHost)];
}

#pragma mark - Holder (donor)

@interface StrataMemoryHolderService : NSObject <StrataMemoryHolder, NSXPCListenerDelegate>
@end

@implementation StrataMemoryHolderService {
    dispatch_queue_t _queue;
    NSMutableArray<NSValue *> *_regions;
    uint64_t _granted;
    uint64_t _budget;
    BOOL _budgetSet;
}
- (instancetype)init {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("com.strata.ram.holder", DISPATCH_QUEUE_SERIAL);
        _regions = [NSMutableArray array];
    }
    return self;
}
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    connection.exportedInterface = StrataMemoryHolderInterface();
    connection.exportedObject = self;
    [connection resume];
    return YES;
}
- (void)allocateChunk:(uint64_t)size reply:(void (^)(xpc_object_t, uint64_t, NSString *))reply {
    dispatch_async(_queue, ^{
        uint64_t length = (size + vm_page_size - 1) & ~((uint64_t)vm_page_size - 1);
        if (!self->_budgetSet) {
            // Pages are charged to this process only when the app writes them, so
            // budget once from what iOS lets this process use (MeloNX: minus 256 MB).
            uint64_t available = StrataRAMAvailable();
            self->_budget = available > StrataRAMHolderHeadroom ? available - StrataRAMHolderHeadroom : 0;
            self->_budgetSet = YES;
        }
        if (length == 0 || self->_granted + length > self->_budget) {
            reply(nil, self->_granted, @"Helper is full");
            return;
        }
        mach_vm_address_t address = 0;
        kern_return_t kr = mach_vm_allocate(mach_task_self(), &address, length, VM_FLAGS_ANYWHERE | VM_FLAGS_PURGABLE);
        if (kr != KERN_SUCCESS) {
            reply(nil, self->_granted, [NSString stringWithFormat:@"Helper allocation failed (%s)", mach_error_string(kr)]);
            return;
        }
        xpc_object_t shmem = xpc_shmem_create((void *)address, (size_t)length);
        if (!shmem) {
            mach_vm_deallocate(mach_task_self(), address, length);
            reply(nil, self->_granted, @"Helper could not share the memory (xpc_shmem_create failed)");
            return;
        }
        [self->_regions addObject:[NSValue valueWithPointer:(void *)(uintptr_t)address]];
        self->_granted += length;
        reply(shmem, self->_granted, nil);
    });
}
- (void)status:(void (^)(uint64_t, uint64_t, uint64_t))reply {
    dispatch_async(_queue, ^{ reply(StrataRAMAvailable(), StrataRAMFootprint(), self->_granted); });
}
@end

static int StrataRAMHolderMain(NSXPCListenerEndpoint *hostEndpoint) {
    static StrataMemoryHolderService *service;
    static NSXPCListener *listener;
    static NSXPCConnection *host;
    service = [StrataMemoryHolderService new];
    listener = [NSXPCListener anonymousListener];
    listener.delegate = service;
    [listener resume];
    host = [[NSXPCConnection alloc] initWithListenerEndpoint:hostEndpoint];
    host.remoteObjectInterface = StrataRAMHostInterface();
    // The holder only lives for Strata; when Strata goes, release everything.
    host.invalidationHandler = ^{ exit(0); };
    host.interruptionHandler = ^{ exit(0); };
    [host resume];
    [(id<StrataRAMHost>)host.remoteObjectProxy holderReady:listener.endpoint pid:getpid()];
    dispatch_main();
}

#pragma mark - Guest C API

@interface StrataShmemDonor : NSObject
@property(nonatomic) NSXPCConnection *connection;
@property(nonatomic) BOOL full;
@property(nonatomic) BOOL dead;
@end
@implementation StrataShmemDonor
@end

static NSMutableArray<StrataShmemDonor *> *StrataShmemDonors;
static NSMutableArray *StrataShmemObjects;
static uint64_t StrataShmemMapped;
static char StrataShmemError[256];
static NSObject *StrataShmemLock;

static void StrataShmemSetError(NSString *message) {
    strlcpy(StrataShmemError, message.UTF8String ?: "unknown error", sizeof(StrataShmemError));
}

void strata_shmem_connect(NSXPCListenerEndpoint *endpoint) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        StrataShmemLock = [NSObject new];
        StrataShmemDonors = [NSMutableArray array];
        StrataShmemObjects = [NSMutableArray array];
    });
    StrataShmemDonor *donor = [StrataShmemDonor new];
    donor.connection = [[NSXPCConnection alloc] initWithListenerEndpoint:endpoint];
    donor.connection.remoteObjectInterface = StrataMemoryHolderInterface();
    __weak StrataShmemDonor *weakDonor = donor;
    donor.connection.invalidationHandler = ^{ weakDonor.dead = YES; };
    donor.connection.interruptionHandler = ^{ weakDonor.dead = YES; };
    [donor.connection resume];
    @synchronized(StrataShmemLock) { [StrataShmemDonors addObject:donor]; }
}

uint32_t strata_shmem_donor_count(void) {
    @synchronized(StrataShmemLock) { return (uint32_t)StrataShmemDonors.count; }
}

// Asks one donor for one chunk; returns the scratch mapping or NULL.
static void *StrataShmemChunk(StrataShmemDonor *donor, uint64_t length, size_t *mappedOut) {
    __block xpc_object_t received = nil;
    __block NSString *failure = nil;
    __block BOOL full = NO;
    id<StrataMemoryHolder> holder = [donor.connection synchronousRemoteObjectProxyWithErrorHandler:^(NSError *error) {
        failure = [NSString stringWithFormat:@"Memory helper stopped responding (%@)", error.localizedDescription];
        donor.dead = YES;
    }];
    [holder allocateChunk:length reply:^(xpc_object_t shmem, uint64_t held, NSString *error) {
        received = shmem;
        if (!shmem) { failure = error ?: @"Memory helper returned no memory"; full = [error isEqual:@"Helper is full"]; }
    }];
    if (!received) {
        if (full) donor.full = YES;
        StrataShmemSetError(failure ?: @"Memory helper returned no memory");
        return NULL;
    }
    void *scratch = NULL;
    size_t mapped = xpc_shmem_map(received, &scratch);
    if (mapped < length || !scratch) {
        StrataShmemSetError([NSString stringWithFormat:@"Shared memory failed to map (%zu of %llu bytes)", mapped, length]);
        return NULL;
    }
    @synchronized(StrataShmemLock) { [StrataShmemObjects addObject:received]; }
    *mappedOut = mapped;
    return scratch;
}

void *strata_shmem_alloc(size_t requested) {
    uint64_t size = ((uint64_t)requested + vm_page_size - 1) & ~((uint64_t)vm_page_size - 1);
    if (!size) { StrataShmemSetError(@"Zero-sized request"); return NULL; }
    NSArray<StrataShmemDonor *> *donors;
    @synchronized(StrataShmemLock) { donors = [StrataShmemDonors copy]; }
    if (!donors.count) { StrataShmemSetError(@"No memory helper connected"); return NULL; }
    // Reserve the whole range first so the result is contiguous at fixed addresses.
    mach_vm_address_t base = 0;
    if (mach_vm_allocate(mach_task_self(), &base, size, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) {
        StrataShmemSetError(@"Could not reserve address space");
        return NULL;
    }
    uint64_t offset = 0;
    while (offset < size) {
        uint64_t length = MIN(StrataRAMHolderChunk, size - offset);
        StrataShmemDonor *donor = nil;
        for (StrataShmemDonor *candidate in donors) if (!candidate.full && !candidate.dead) { donor = candidate; break; }
        if (!donor) {
            BOOL anyDead = NO;
            for (StrataShmemDonor *candidate in donors) anyDead |= candidate.dead;
            StrataShmemSetError(anyDead ? @"Memory helper stopped responding (a helper died)" : [NSString stringWithFormat:@"All %lu helpers are full", (unsigned long)donors.count]);
            break;
        }
        size_t mapped = 0;
        void *scratch = StrataShmemChunk(donor, length, &mapped);
        if (!scratch) {
            if (donor.full || donor.dead) continue;  // try the next helper
            break;
        }
        mach_vm_address_t target = base + offset;
        vm_prot_t current = VM_PROT_NONE, maximum = VM_PROT_NONE;
        kern_return_t kr = mach_vm_remap(mach_task_self(), &target, length, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, mach_task_self(), (mach_vm_address_t)scratch, false, &current, &maximum, VM_INHERIT_SHARE);
        mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)scratch, mapped);
        if (kr != KERN_SUCCESS) {
            StrataShmemSetError([NSString stringWithFormat:@"Shared memory failed to map at a fixed address (%s)", mach_error_string(kr)]);
            break;
        }
        offset += length;
    }
    if (offset < size) {
        mach_vm_deallocate(mach_task_self(), base, size);
        return NULL;
    }
    @synchronized(StrataShmemLock) { StrataShmemMapped += size; }
    return (void *)base;
}

NSArray<NSDictionary *> *strata_shmem_donor_status(void) {
    NSArray<StrataShmemDonor *> *donors;
    @synchronized(StrataShmemLock) { donors = [StrataShmemDonors copy]; }
    NSMutableArray *result = [NSMutableArray array];
    for (StrataShmemDonor *donor in donors) {
        __block NSDictionary *entry = @{@"alive": @NO};
        if (!donor.dead) {
            id<StrataMemoryHolder> holder = [donor.connection synchronousRemoteObjectProxyWithErrorHandler:^(NSError *error) {}];
            [holder status:^(uint64_t available, uint64_t footprint, uint64_t granted) {
                entry = @{@"alive": @YES, @"available": @(available), @"footprint": @(footprint), @"granted": @(granted)};
            }];
        }
        [result addObject:entry];
    }
    return result;
}

uint64_t strata_shmem_mapped_bytes(void) { return StrataShmemMapped; }
const char *strata_shmem_last_error(void) { return StrataShmemError[0] ? StrataShmemError : NULL; }

#pragma mark - Probe

static int StrataRAMProbeMain(NSDictionary *appInfo) {
    NSXPCListenerEndpoint *hostEndpoint = appInfo[StrataRAMHostEndpointKey];
    NSXPCConnection *host = [[NSXPCConnection alloc] initWithListenerEndpoint:hostEndpoint];
    host.remoteObjectInterface = StrataRAMHostInterface();
    host.invalidationHandler = ^{ exit(0); };  // Stop pressed or Strata gone.
    [host resume];
    id<StrataRAMHost> report = host.remoteObjectProxy;
    BOOL helperMode = [appInfo[StrataRAMProbeModeKey] isEqual:@"helper"];
    StrataRAMRandomFill = ![appInfo[@"strataRAMFill"] isEqual:@"compressible"];
    StrataRAMRandomState ^= ((uint64_t)getpid() << 32) ^ mach_absolute_time();
    if (!StrataRAMRandomState) StrataRAMRandomState = 0x9E3779B97F4A7C15ULL;
    uint64_t startAvailable = StrataRAMAvailable();
    BOOL reported = startAvailable > 0;
    NSMutableDictionary *state = [@{
        @"mode": helperMode ? @"helper" : @"app",
        @"pid": @(getpid()),
        @"startAvailable": @(startAvailable),
        @"startFootprint": @(StrataRAMFootprint()),
        @"availableReported": @(reported),
        @"memoryEntitlement": @(StrataRAMEntitled(@"com.apple.developer.kernel.increased-memory-limit")),
        @"debugMemoryEntitlement": @(StrataRAMEntitled(@"com.apple.developer.kernel.increased-debugging-memory-limit")),
        @"ownBytes": @0,
        @"helperBytes": @0,
        @"stage": @"start",
    } mutableCopy];
    void (^send)(NSString *) = ^(NSString *stage) {
        state[@"stage"] = stage;
        state[@"available"] = @(StrataRAMAvailable());
        state[@"footprint"] = @(StrataRAMFootprint());
        [report probeProgress:[state copy]];
    };
    send(@"start");

    if (helperMode) {
        // Map and use helper memory first, while this process still has headroom,
        // so a mapping that does count against this process can't get it killed.
        NSArray *endpoints = appInfo[StrataRAMHolderEndpointKey];
        for (id endpoint in endpoints) if ([endpoint isKindOfClass:NSXPCListenerEndpoint.class]) strata_shmem_connect(endpoint);
        state[@"helpers"] = @(strata_shmem_donor_count());
        NSString *reason = nil;
        uint64_t helperBytes = 0;
        for (int i = 0; i < 160 && !reason; i++) {
            uint64_t before = StrataRAMAvailable();
            if (reported && before < StrataRAMFloor + StrataRAMHolderChunk) { reason = @"Test process ran low on its own memory"; break; }
            void *region = strata_shmem_alloc(StrataRAMHolderChunk);
            if (!region) {
                const char *error = strata_shmem_last_error();
                reason = error ? @(error) : @"Helper returned no memory";
                if ([reason hasPrefix:@"Memory helper stopped"]) state[@"helperDied"] = @YES;
                if ([reason hasPrefix:@"Shared memory failed"]) state[@"mapFailed"] = @YES;
                break;
            }
            StrataRAMTouch(region, StrataRAMHolderChunk);
            helperBytes += StrataRAMHolderChunk;
            state[@"helperBytes"] = @(helperBytes);
            uint64_t after = StrataRAMAvailable();
            if (reported && before > after && before - after > StrataRAMHolderChunk / 2) {
                state[@"sharedCounts"] = @YES;
                reason = @"Shared memory counted against the test process's own limit";
            }
            send(@"helper");
        }
        state[@"helperStopReason"] = reason ?: @"Reached the test's helper cap (40 GB)";
        if (!state[@"sharedCounts"]) state[@"sharedCounts"] = @NO;
        state[@"helperStatus"] = strata_shmem_donor_status();
        state[@"availableAfterHelper"] = @(StrataRAMAvailable());
        state[@"footprintAfterHelper"] = @(StrataRAMFootprint());
    }

    uint64_t ownBytes = 0;
    NSString *ownReason = nil;
    for (;;) {
        if (reported && StrataRAMAvailable() < StrataRAMFloor + StrataRAMProbeChunk) { ownReason = @"Available memory reached about 100 MB"; break; }
        void *region = mmap(NULL, StrataRAMProbeChunk, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        if (region == MAP_FAILED) { ownReason = [NSString stringWithFormat:@"Allocation refused (%s)", strerror(errno)]; break; }
        StrataRAMTouch(region, StrataRAMProbeChunk);
        ownBytes += StrataRAMProbeChunk;
        state[@"ownBytes"] = @(ownBytes);
        send(@"own");
    }
    state[@"ownStopReason"] = ownReason;
    state[@"stage"] = @"finished";
    state[@"available"] = @(StrataRAMAvailable());
    state[@"footprint"] = @(StrataRAMFootprint());
    [report probeFinished:[state copy]];
    // Give the message time to leave before the memory is released.
    sleep(2);
    exit(0);
}

extern int StrataMeloNXDonorMain(NSDictionary *appInfo);

int StrataRAMRoleMain(NSDictionary *appInfo) {
    NSString *role = appInfo[StrataRAMRoleKey];
    if ([role isEqual:@"melonxDonor"]) return StrataMeloNXDonorMain(appInfo);
    if (![appInfo[StrataRAMHostEndpointKey] isKindOfClass:NSXPCListenerEndpoint.class]) return 1;
    if ([role isEqual:@"holder"]) return StrataRAMHolderMain(appInfo[StrataRAMHostEndpointKey]);
    if ([role isEqual:@"probe"]) return StrataRAMProbeMain(appInfo);
    return 1;
}
