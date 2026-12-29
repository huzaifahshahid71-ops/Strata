// MeloNX 2.7 RAM donor, run inside Strata's LiveProcess.
// MeloNX (a Strata guest) asks for its "RamDonor" extension; Strata's guest hooks
// (LiveContainer/StrataMeloNXBridge.m) redirect that to LiveProcess with
// strataRAMRole = "melonxDonor". This answers MeloNX's own XPC donor protocol.
// Protocol and donor logic from MeloNX (GPLv3, Stossy11 and contributors), via
// huzaifahshahid71-ops/melonx-livecontainer-ram-bridge (GPLv3).
#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <os/proc.h>
#import <xpc/xpc.h>

extern kern_return_t mach_vm_allocate(vm_map_t target, mach_vm_address_t *address, mach_vm_size_t size, int flags);
extern kern_return_t mach_vm_deallocate(vm_map_t target, mach_vm_address_t address, mach_vm_size_t size);

@interface NSXPCListenerEndpoint (StrataMeloNXDonor)
@property (nonatomic, setter=_setEndpoint:) xpc_object_t _endpoint;
@end

static NSMutableArray<NSValue *> *StrataMLXRegions;

static xpc_object_t StrataMLXCreateRegion(uint64_t size, const char **error) {
    if (size == 0) { *error = "Refusing to create a zero sized region"; return nil; }
    mach_vm_address_t address = 0;
    if (mach_vm_allocate(mach_task_self(), &address, size, VM_FLAGS_ANYWHERE | VM_FLAGS_PURGABLE) != KERN_SUCCESS) {
        *error = "mach_vm_allocate failed";
        return nil;
    }
    xpc_object_t shmem = xpc_shmem_create((void *)address, (size_t)size);
    if (!shmem) {
        mach_vm_deallocate(mach_task_self(), address, size);
        *error = "xpc_shmem_create returned NULL";
        return nil;
    }
    [StrataMLXRegions addObject:[NSValue valueWithPointer:(void *)(uintptr_t)address]];
    [StrataMLXRegions addObject:[NSValue valueWithPointer:(void *)(uintptr_t)size]];
    return shmem;
}

static void StrataMLXReleaseRegions(void) {
    for (NSUInteger i = 0; i + 1 < StrataMLXRegions.count; i += 2) {
        mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)(uintptr_t)StrataMLXRegions[i].pointerValue, (mach_vm_size_t)(uintptr_t)StrataMLXRegions[i + 1].pointerValue);
    }
    [StrataMLXRegions removeAllObjects];
}

static uint64_t StrataMLXFootprint(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return info.phys_footprint;
}

static void StrataMLXHandle(xpc_connection_t channel, xpc_object_t message) {
    if (xpc_get_type(message) != XPC_TYPE_DICTIONARY) return;
    const char *op = xpc_dictionary_get_string(message, "op");
    if (!op) return;
    xpc_object_t reply = xpc_dictionary_create_reply(message);
    if (!reply) return;
    if (!strcmp(op, "create")) {
        const char *error = NULL;
        xpc_object_t shmem = StrataMLXCreateRegion(xpc_dictionary_get_uint64(message, "size"), &error);
        if (shmem) xpc_dictionary_set_value(reply, "shmem", shmem);
        else xpc_dictionary_set_string(reply, "error", error);
    } else if (!strcmp(op, "release")) {
        StrataMLXReleaseRegions();
    } else if (!strcmp(op, "available")) {
        xpc_dictionary_set_uint64(reply, "available", (uint64_t)os_proc_available_memory());
    } else if (!strcmp(op, "phys_footprint")) {
        xpc_dictionary_set_uint64(reply, "phys_footprint", StrataMLXFootprint());
    } else {
        xpc_dictionary_set_string(reply, "error", "Unknown operation");
    }
    xpc_connection_send_message(channel, reply);
}

int StrataMeloNXDonorMain(NSDictionary *appInfo) {
    id wrapper = appInfo[@"endpoint"];
    if (![wrapper isKindOfClass:NSXPCListenerEndpoint.class]) { NSLog(@"[Strata MeloNX donor] no endpoint"); return 1; }
    xpc_object_t inner = ((NSXPCListenerEndpoint *)wrapper)._endpoint;
    if (!inner || xpc_get_type(inner) != XPC_TYPE_ENDPOINT) { NSLog(@"[Strata MeloNX donor] empty endpoint"); return 1; }
    StrataMLXRegions = [NSMutableArray array];
    static xpc_connection_t channel;
    channel = xpc_connection_create_from_endpoint((xpc_endpoint_t)inner);
    dispatch_queue_t queue = dispatch_queue_create("com.strata.melonx.donor", DISPATCH_QUEUE_SERIAL);
    xpc_connection_set_target_queue(channel, queue);
    xpc_connection_set_event_handler(channel, ^(xpc_object_t event) {
        if (xpc_get_type(event) == XPC_TYPE_ERROR) exit(0);  // MeloNX went away
        StrataMLXHandle(channel, event);
    });
    xpc_connection_resume(channel);
    // XPC connections are lazy: MeloNX only sees this donor once a message arrives.
    xpc_object_t hello = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(hello, "op", "hello");
    xpc_connection_send_message(channel, hello);
    NSLog(@"[Strata MeloNX donor] ready, pid %d", getpid());
    dispatch_main();
}
