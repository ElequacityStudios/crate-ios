/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <mach/mach.h>
#import <os/proc.h>
#import <sys/mman.h>
#import "../Crate/Memory/MemoryHostProtocol.h"

@interface CrateMemoryHost : NSObject <CrateMemoryHostServer>
@end

@implementation CrateMemoryHost {
    NSMutableArray<NSNumber *> *_entries;
}

- (instancetype)init {
    if ((self = [super init])) _entries = [NSMutableArray array];
    return self;
}

- (void)createRegion:(uint64_t)bytes
               reply:(void (^)(xpc_object_t, int))reply {
    memory_object_size_t size = bytes;
    mach_port_t entry = MACH_PORT_NULL;
    vm_prot_t flags = VM_PROT_READ | VM_PROT_WRITE | MAP_MEM_NAMED_CREATE;
    kern_return_t kr = mach_make_memory_entry_64(
        mach_task_self(), &size, 0, flags, &entry, MACH_PORT_NULL);
    xpc_object_t handle = xpc_dictionary_create(NULL, NULL, 0);
    if (kr == KERN_SUCCESS) {
        xpc_dictionary_set_mach_send(handle, "entry", entry);
        [_entries addObject:@(entry)];
    }
    NSLog(@"[crate-memory] create %llu MiB: kr=%d, footprint=%llu MiB",
          bytes >> 20, kr, (uint64_t)os_proc_available_memory() >> 20);
    reply(handle, kr);
}

- (void)exitWithReply:(void (^)(void))reply {
    reply();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{ exit(0); });
}
@end

@interface CrateMemoryHostHandler : NSObject <NSExtensionRequestHandling>
@end

static NSXPCConnection *memoryConnection;
static CrateMemoryHost *memoryServer;

@implementation CrateMemoryHostHandler
- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {
    NSExtensionItem *input = context.inputItems.firstObject;
    NSDictionary *userInfo = input.userInfo;
    NSXPCListenerEndpoint *endpoint = userInfo[@"endpoint"];
    if (![endpoint isKindOfClass:NSXPCListenerEndpoint.class]) {
        NSLog(@"[crate-memory] request has no listener endpoint");
        return;
    }
    memoryServer = [CrateMemoryHost new];
    memoryConnection = [[NSXPCConnection alloc] initWithListenerEndpoint:endpoint];
    memoryConnection.exportedInterface = CrateMemoryHostServerInterface();
    memoryConnection.exportedObject = memoryServer;
    memoryConnection.remoteObjectInterface =
        [NSXPCInterface interfaceWithProtocol:@protocol(CrateMemoryHostClient)];
    [memoryConnection resume];
    [(id<CrateMemoryHostClient>)memoryConnection.remoteObjectProxy
        extensionReady:getpid()];
}
@end

// NSExtension request items normally reject NSXPCListenerEndpoint during
// decoding. This private decoder hook is required to pass the endpoint.
static BOOL crate_allow_endpoint_class(id self, SEL command, Class cls,
                                       id key, BOOL allowingInvocations) {
    return YES;
}

__attribute__((constructor)) static void crate_allow_endpoint_decoding(void) {
    Class decoder = NSClassFromString(@"NSXPCDecoder");
    Method method = class_getInstanceMethod(
        decoder, NSSelectorFromString(@"_validateAllowedClass:forKey:allowingInvocations:"));
    if (method) method_setImplementation(method, (IMP)crate_allow_endpoint_class);
}
