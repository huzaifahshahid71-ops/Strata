// Strata helper-process memory: a holder process owns touched memory and
// shares it as xpc_shmem chunks; a probe process measures how far memory goes.
// Shared between LiveProcess (holder, probe, guest C API) and the Strata app.
#pragma once
#import <Foundation/Foundation.h>
#import <xpc/xpc.h>

NS_ASSUME_NONNULL_BEGIN

static NSString *const StrataRAMRoleKey = @"strataRAMRole";          // "holder" or "probe"
static NSString *const StrataRAMHostEndpointKey = @"strataRAMHost";  // NSXPCListenerEndpoint of Strata
static NSString *const StrataRAMHolderEndpointKey = @"strataRAMHolder"; // NSArray of holder endpoints
static NSString *const StrataRAMProbeModeKey = @"strataRAMMode";     // "app" or "helper"
static const uint64_t StrataRAMHolderChunk = 256ull << 20;
static const uint64_t StrataRAMProbeChunk = 64ull << 20;
static const uint64_t StrataRAMFloor = 100ull << 20;
// MeloNX 2.7 method: up to 4 donors, each keeps 256 MB of headroom.
static const NSUInteger StrataRAMMaxHolders = 4;
static const uint64_t StrataRAMHolderHeadroom = 256ull << 20;

// Exported by Strata to its test processes.
@protocol StrataRAMHost
- (void)holderReady:(NSXPCListenerEndpoint *)endpoint pid:(int)pid;
- (void)probeProgress:(NSDictionary *)info;
- (void)probeFinished:(NSDictionary *)info;
@end

// Exported by the memory holder.
@protocol StrataMemoryHolder
// MeloNX method: allocates purgeable memory owned by the holder (not touched
// here) and returns it as an xpc_shmem. Pages are charged to the owner when the
// app first writes them. On failure shmem is nil; held is the total granted.
- (void)allocateChunk:(uint64_t)size reply:(void (^)(xpc_object_t _Nullable shmem, uint64_t held, NSString *_Nullable error))reply;
- (void)status:(void (^)(uint64_t available, uint64_t footprint, uint64_t granted))reply;
@end

NSXPCInterface *StrataMemoryHolderInterface(void);

// Runs the holder or probe role; never returns for the holder.
int StrataRAMRoleMain(NSDictionary *appInfo);

// C API for guests (ports). Connect each holder (donor) endpoint, then ask for
// memory; it is reserved contiguously and filled with 256 MB donor chunks,
// moving to the next donor when one is full (as MeloNX does).
__attribute__((visibility("default"))) void strata_shmem_connect(NSXPCListenerEndpoint *endpoint);
__attribute__((visibility("default"))) uint32_t strata_shmem_donor_count(void);
__attribute__((visibility("default"))) NSArray<NSDictionary *> *strata_shmem_donor_status(void);
__attribute__((visibility("default"))) void *_Nullable strata_shmem_alloc(size_t size);
__attribute__((visibility("default"))) uint64_t strata_shmem_mapped_bytes(void);
__attribute__((visibility("default"))) const char *_Nullable strata_shmem_last_error(void);

NS_ASSUME_NONNULL_END
