/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <mach/mach.h>
#import <signal.h>
#import <stdio.h>
#import <string.h>
#import "DonorPool.h"
#import "MemoryHostProtocol.h"

@protocol CrateNSExtensionClass <NSObject>
+ (id)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
+ (id)extensionWithIdentifier:(NSString *)identifier
  excludingDisabledExtensions:(BOOL)exclude
                         error:(NSError **)error;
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

static void donor_error(char *buffer, size_t capacity, NSString *message) {
    if (!buffer || capacity == 0) return;
    const char *text = message.UTF8String ?: "unknown donor error";
    snprintf(buffer, capacity, "%s", text);
}

void *crate_donor_memory_create(size_t bytes, char *errorMessage, size_t errorCapacity) {
    @autoreleasepool {
        if (errorMessage && errorCapacity) errorMessage[0] = '\0';
        if (bytes == 0 || bytes % (16 * 1024) != 0) {
            donor_error(errorMessage, errorCapacity,
                        [NSString stringWithFormat:@"invalid donor size: %zu bytes (must be a nonzero multiple of 16 KiB)", bytes]);
            return NULL;
        }

        // Resolve the embedded extension from the app bundle. LiveContainer's
        // mainBundle identifier can be rewritten, so do not derive it here.
        NSString *identifier = nil;
        NSURL *pluginsURL = NSBundle.mainBundle.builtInPlugInsURL;
        NSError *directoryError = nil;
        NSArray<NSURL *> *plugins = pluginsURL
            ? [[NSFileManager defaultManager] contentsOfDirectoryAtURL:pluginsURL
                                            includingPropertiesForKeys:nil
                                                               options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                 error:&directoryError]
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
            NSString *reason = directoryError
                ? directoryError.localizedDescription
                : (pluginsURL ? @"no embedded .appex ending in .MemoryHost was found"
                              : @"main bundle has no PlugIns directory");
            donor_error(errorMessage, errorCapacity,
                        [NSString stringWithFormat:@"extension discovery failed at %@: %@",
                         pluginsURL.path ?: @"(missing)", reason]);
            return NULL;
        }

        Class<CrateNSExtensionClass> cls =
            (Class<CrateNSExtensionClass>)NSClassFromString(@"NSExtension");
        if (!cls) {
            donor_error(errorMessage, errorCapacity,
                        @"NSExtension private class is unavailable in this process");
            return NULL;
        }
        // LiveContainer's helper-process bridge implements the explicit
        // excludingDisabledExtensions factory. Prefer it so a guest extension
        // that is not registered with SpringBoard can still be resolved by
        // LiveContainer's guest-extension hook. Passing NO includes disabled
        // extensions; the hook resolves the embedded appex inside the guest.
        NSError *extensionError = nil;
        id<CrateNSExtension> extension = nil;
        SEL extendedFactory =
            @selector(extensionWithIdentifier:excludingDisabledExtensions:error:);
        if (class_respondsToSelector((Class)cls, extendedFactory)) {
            extension = [cls extensionWithIdentifier:identifier
                         excludingDisabledExtensions:NO
                                                error:&extensionError];
        }
        // Older iOS / helper-process implementations may only expose the
        // original factory. Keep that path as a compatibility fallback.
        if (!extension) {
            NSError *fallbackError = nil;
            extension = [cls extensionWithIdentifier:identifier error:&fallbackError];
            if (!extension && fallbackError) extensionError = fallbackError;
        }
        if (!extension) {
            donor_error(errorMessage, errorCapacity,
                        [NSString stringWithFormat:@"could not resolve guest extension %@ at %@: %@",
                         identifier, pluginsURL.path ?: @"(missing)",
                         extensionError.localizedDescription ?: @"both NSExtension factories returned nil without an error; LiveContainer did not resolve this embedded extension"]);
            return NULL;
        }
        NSLog(@"[crate-memory] resolved %@ as %@",
              identifier, NSStringFromClass([extension class]));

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

        if (!wait_for(started, timeout)) {
            donor_error(errorMessage, errorCapacity,
                        @"extension launch timed out waiting for beginExtensionRequest completion (15 s)");
            [listener invalidate];
            return NULL;
        }
        if (!request) {
            donor_error(errorMessage, errorCapacity,
                        @"extension launch completed without a request identifier");
            [listener invalidate];
            return NULL;
        }
        if (!wait_for(delegate.connected, timeout)) {
            donor_error(errorMessage, errorCapacity,
                        @"Memory Host launched but did not establish its NSXPC connection within 15 s");
            [extension cancelExtensionRequestWithIdentifier:request];
            [listener invalidate];
            return NULL;
        }

        NSXPCConnection *connection = delegate.connection;
        dispatch_semaphore_t created = dispatch_semaphore_create(0);
        __block mach_port_t entry = MACH_PORT_NULL;
        __block int createResult = KERN_FAILURE;
        __block BOOL xpcFailed = NO;
        id<CrateMemoryHostServer> proxy =
            [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
                xpcFailed = YES;
                donor_error(errorMessage, errorCapacity,
                            [NSString stringWithFormat:@"NSXPC createRegion call failed: %@",
                             error.localizedDescription ?: @"unknown XPC error"]);
                dispatch_semaphore_signal(created);
            }];
        [proxy createRegion:bytes reply:^(xpc_object_t handle, int result) {
            createResult = result;
            if (result == KERN_SUCCESS && handle)
                entry = xpc_dictionary_copy_mach_send(handle, "entry");
            dispatch_semaphore_signal(created);
        }];

        if (!wait_for(created, timeout)) {
            donor_error(errorMessage, errorCapacity,
                        @"timed out waiting for Memory Host to create the Mach memory object (15 s)");
            [extension cancelExtensionRequestWithIdentifier:request];
            [connection invalidate];
            [listener invalidate];
            return NULL;
        }
        if (xpcFailed || entry == MACH_PORT_NULL) {
            if (!xpcFailed) {
                donor_error(errorMessage, errorCapacity,
                            [NSString stringWithFormat:@"Memory Host createRegion failed: kern_return_t=%d (%s)",
                             createResult, mach_error_string(createResult)]);
            }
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
            donor_error(errorMessage, errorCapacity,
                        [NSString stringWithFormat:@"mach_vm_map of donated %zu MiB failed: %d (%s)",
                         bytes >> 20, kr, mach_error_string(kr)]);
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
            NSLog(@"[crate-memory] extension pid %d forced to exit: %@",
                  pid, gone ? @"exited" : @"no exit notification");
        }
        [connection invalidate];
        [listener invalidate];

        if (!replied || !gone) {
            donor_error(errorMessage, errorCapacity,
                        [NSString stringWithFormat:@"donor process did not exit cleanly (exit reply=%@, interruption notification=%@)",
                         replied ? @"yes" : @"no", gone ? @"yes" : @"no"]);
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
