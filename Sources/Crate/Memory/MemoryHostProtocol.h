/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <xpc/xpc.h>

extern kern_return_t mach_vm_map(vm_map_t target, mach_vm_address_t *address,
                                 mach_vm_size_t size, mach_vm_offset_t mask,
                                 int flags, mem_entry_name_port_t object,
                                 memory_object_offset_t offset, boolean_t copy,
                                 vm_prot_t cur_protection, vm_prot_t max_protection,
                                 vm_inherit_t inheritance);
extern kern_return_t mach_vm_deallocate(vm_map_t target, mach_vm_address_t address,
                                        mach_vm_size_t size);

@protocol CrateMemoryHostServer
- (void)createRegion:(uint64_t)bytes
               reply:(void (^)(xpc_object_t handle, int result))reply;
- (void)exitWithReply:(void (^)(void))reply;
@end

@protocol CrateMemoryHostClient
- (void)extensionReady:(int)pid;
@end

static inline NSXPCInterface *CrateMemoryHostServerInterface(void) {
    NSXPCInterface *interface =
        [NSXPCInterface interfaceWithProtocol:@protocol(CrateMemoryHostServer)];
    [interface setXPCType:XPC_TYPE_DICTIONARY
              forSelector:@selector(createRegion:reply:)
            argumentIndex:0
                 ofReply:YES];
    return interface;
}
