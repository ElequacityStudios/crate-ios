/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <mach/mach.h>
#import <signal.h>
#import "DonorPool.h"
#import "MemoryHostProtocol.h"

@protocol CrateNSExtensionClass
+ (id)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
@end

@protocol CrateNSExtension <NSObject>
- (void)beginExtensionRequestWithInputItems:(NSArray *)items
                                 completion:(void (^)(NSUUID *identifier))completion;
- (void)cancelExtensionRequestWithIdentifier:(NSUUID *)identifier;
- (void)setRequestInterruptionBlock:(void (^)(NSUUID *identifier))block;
- (int)pidForRequestIdentifier:(NSUUID *)identifier;
- (void)_kill:(int)signal;
@end

@interface CrateMemoryListener : NSObject <NSXPCListenerDelegate, CrateMemoryHostClient>
@property(nonatomic, strong) NSXPCConnection *connection;
@property(nonatomic, strong) dispatch_semaphore_t connected;
@end

@implementation CrateMemoryListener
- (BOOL)listener:(NSXPCListener *)listener
    shouldAcceptNewConnection:(NSXPCConnection *)connection {
    connection.remoteObjectInterface = CrateMemoryHostServerInterface();
    connection.exportedInterface =
        [NSXPCInterface interfaceWithProtocol:@protocol(CrateMemoryHostClient)];
    connection.exportedObject = self;
    [connection resume];
    self.connection = connection;
    dispatch_semaphore_signal(self.connected);
    return YES;
}
- (void)extensionReady:(int)pid {}
@end

static BOOL wait_for(dispatch_semaphore_t semaphore, int64_t nanoseconds) {
    return dispatch_semaphore_wait(
        semaphore, dispatch_time(DISPATCH_TIME_NOW, nanoseconds)) == 0;
}

void *crate_donor_memory_create(size_t bytes) {
    @autoreleasepool {
        if (bytes == 0 || bytes % (16 * 1024) != 0) return NULL;
        // Do not derive the extension identifier from mainBundle: in
        // LiveContainer that can be the container's dynamic bundle identifier,
        // not the embedded Crate app's identifier. Resolve the actual .appex
        // bundle that was embedded in this app instead.
        NSString *identifier = nil;
        NSURL *pluginsURL = NSBundle.mainBundle.builtInPlugInsURL;
        NSArray<NSURL *> *plugins = pluginsURL
            ? [[NSFileManager defaultManager] contentsOfDirectoryAtURL:pluginsURL
                                            includingPropertiesForKeys:nil
                                                               options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                 error:nil]
            : @[];
        for (NSURL *url in plugins) {
            if (![url.pathExtension isEqualToString:@"appex"]) continue;
            NSBundle *bundle = [NSBundle bundleWithURL:url];
            NSString *candidate = bundle.bundleIdentifier;
            if ([candidate hasSuffix:@".MemoryHost"]) {
                identifier = candidate;
                break;
            }
        }
        if (!identifier) {
            NSLog(@"[crate-memory] no embedded .appex ending in .MemoryHost under %@",
                  pluginsURL.path ?: @"(no PlugIns directory)");
            return NULL;
        }

        Class<CrateNSExtensionClass> cls =
            (Class<CrateNSExtensionClass>)NSClassFromString(@"NSExtension");
        id<CrateNSExtension> extension =
            [cls extensionWithIdentifier:identifier error:nil];
        if (!extension) {
            NSLog(@"[crate-memory] cannot find embedded extension %@", identifier);
            return NULL;
        }

        const int64_t timeout = 15 * NSEC_PER_SEC;
        dispatch_semaphore_t exited = dispatch_semaphore_create(0);
        [extension setRequestInterruptionBlock:^(NSUUID *uuid) {
            dispatch_semaphore_signal(exited);
        }];

        CrateMemoryListener *delegate = [CrateMemoryListener new];
        delegate.connected = dispatch_semaphore_create(0);
        NSXPCListener *listener = [NSXPCListener anonymousListener];
        listener.delegate = delegate;
        [listener resume];

        NSExtensionItem *item = [NSExtensionItem new];
        item.userInfo = @{ @"endpoint": listener.endpoint };
        dispatch_semaphore_t started = dispatch_semaphore_create(0);
        __block NSUUID *request = nil;
        [extension beginExtensionRequestWithInputItems:@[item]
                                            completion:^(NSUUID *uuid) {
            request = uuid;
            dispatch_semaphore_signal(started);
        }];

        if (!wait_for(started, timeout) || !request ||
            !wait_for(delegate.connected, timeout)) {
            NSLog(@"[crate-memory] extension did not start or connect");
            if (request) [extension cancelExtensionRequestWithIdentifier:request];
            [listener invalidate];
            return NULL;
        }

        NSXPCConnection *connection = delegate.connection;
        dispatch_semaphore_t created = dispatch_semaphore_create(0);
        __block mach_port_t entry = MACH_PORT_NULL;
        id<CrateMemoryHostServer> proxy =
            [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
                NSLog(@"[crate-memory] XPC error: %@", error);
                dispatch_semaphore_signal(created);
            }];
        [proxy createRegion:bytes reply:^(xpc_object_t handle, int result) {
            if (result == KERN_SUCCESS && handle)
                entry = xpc_dictionary_copy_mach_send(handle, "entry");
            dispatch_semaphore_signal(created);
        }];

        if (!wait_for(created, timeout) || entry == MACH_PORT_NULL) {
            NSLog(@"[crate-memory] extension could not create %zu bytes", bytes);
            [extension cancelExtensionRequestWithIdentifier:request];
            [connection invalidate];
            [listener invalidate];
            return NULL;
        }

        mach_vm_address_t address = 0;
        kern_return_t kr = mach_vm_map(
            mach_task_self(), &address, bytes, 0, VM_FLAGS_ANYWHERE,
            entry, 0, FALSE, VM_PROT_READ | VM_PROT_WRITE,
            VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE);
        mach_port_deallocate(mach_task_self(), entry);
        if (kr != KERN_SUCCESS) {
            NSLog(@"[crate-memory] mapping donated RAM failed: %d", kr);
            [extension cancelExtensionRequestWithIdentifier:request];
            [connection invalidate];
            [listener invalidate];
            return NULL;
        }

        dispatch_semaphore_t exitReply = dispatch_semaphore_create(0);
        [(id<CrateMemoryHostServer>)[connection remoteObjectProxy]
            exitWithReply:^{ dispatch_semaphore_signal(exitReply); }];
        BOOL replied = wait_for(exitReply, timeout);
        BOOL gone = wait_for(exited, timeout);
        if (!gone) {
            int pid = [extension respondsToSelector:@selector(pidForRequestIdentifier:)]
                ? [extension pidForRequestIdentifier:request] : 0;
            if ([extension respondsToSelector:@selector(_kill:)]) {
                [extension _kill:SIGKILL];
                gone = wait_for(exited, 2 * NSEC_PER_SEC);
            }
            NSLog(@"[crate-memory] extension pid %d forced to exit: %@", pid,
                  gone ? @"exited" : @"no exit notification");
        }
        [connection invalidate];
        [listener invalidate];

        if (!replied || !gone) {
            NSLog(@"[crate-memory] donor process did not exit cleanly; refusing RAM");
            mach_vm_deallocate(mach_task_self(), address, bytes);
            return NULL;
        }

        NSLog(@"[crate-memory] donated %zu MiB; extension exited", bytes >> 20);
        return (void *)address;
    }
}

void crate_donor_memory_free(void *address, size_t bytes) {
    if (address && bytes)
        mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)address, bytes);
}
