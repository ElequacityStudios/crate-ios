/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

#import <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Creates a host mapping backed by a memory object made by CrateMemoryHost.
/// Returns NULL if the extension cannot create the region or exit cleanly.
/// The returned mapping remains valid until crate_donor_memory_free.
void *crate_donor_memory_create(size_t bytes, char *error_message, size_t error_capacity);
void crate_donor_memory_free(void *address, size_t bytes);

#ifdef __cplusplus
}
#endif
