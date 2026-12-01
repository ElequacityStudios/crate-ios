# Venus: guest Vulkan on the iPhone's GPU

Where the Venus work stands on 2026-11-15, what is on which branch, and what is
left before it ships. The plan and test levels are in crate's `docs/VENUS.md`
on crate's local `venus` branch (~/Repos/crate-wt/venus, not pushed); this is
the app's and the host libraries' side, and the whole roadmap.

**Status: checkpointed, not published.** Everything below is on local `venus`
branches. Nothing is pushed or merged, and none of it is on `main`; merging,
pushing and publishing wait for the owner.

## How it works

A guest app's Vulkan goes to Mesa's Venus driver in the guest, through the
engine's virtio-gpu (blobs, context init, one ring per guest app), to
virglrenderer's Venus renderer in the app, then to MoltenVK and Metal. The
guest's desktop keeps using OpenGL the way it always has (virgl, ANGLE,
MoltenVK). A Vulkan app's frames reach that desktop by a CPU copy for now.

| Piece | Version | Changes |
| --- | --- | --- |
| crate (engine) | local `venus` branch, 21 commits on 0.1.1 | written from specs: VIRTIO 1.3, virglrenderer's API, Mesa's Venus docs |
| virglrenderer | upstream main, 01637fc (2026-11-11) | 7 patches on iOS, 5 on the Mac harness |
| MoltenVK | upstream main, 5189f8de | none |
| ANGLE | 9addc298 | the OpenGL patches from before Venus |
| libepoxy | 1.5.10 | 2 patches (ANGLE's names; desktop GL looked up in ANGLE) |
| guest Mesa | 26.2 or later (Arch 26.2.7; Ubuntu 26.2.4 in -proposed) | none |

virglrenderer patches, in `Scripts/patches/`:

| Patch | Fixes | Code lines |
| --- | --- | --- |
| `virglrenderer-ios-moltenvk` | finds MoltenVK in the app's frameworks (iOS) | 7 |
| `virglrenderer-ios-shared-memory` | iOS refuses `shm_open`; temporary files instead (iOS) | 38 |
| `virglrenderer-apple-socket-hup` | a dead context's fences never retired on Apple: guest apps hung | 1 |
| `virglrenderer-null-ctx0` | crash on a reset after the GL context was lost | 2 |
| `virglrenderer-apple-keep-passed-socket` | macOS unix GC broke passed context sockets: random `vkCreateInstance` failures | 17 |
| `virglrenderer-angle-integer-attribs`, `-border-clamp` | ANGLE differences (OpenGL, from before Venus) | 7 |

The app asks for Venus (`CRATE_GPU_VENUS`), keeps plain virgl behind
`--gpu=virgl`, and sets `MVK_CONFIG_RESUME_LOST_DEVICE=1` so a GPU fault or
hang costs frames instead of the guest's desktop.

## What is done

- **Tests.** Levels 0-3 pass on the Mac (hvf and jit), on the Duo (A20 Pro)
  and on the iPhone 16 (A18). Level 2, a 25,559-case CTS subset: 0 broken
  against MoltenVK natively. Arch hides only maintenance8/9 (guest Mesa).
- **Real apps.**
  - vkmark: all 13 scenes.
  - Godot 4.7.2: Forward+ 3D with shadows, SSAO and glow.
  - SuperTuxKart 1.5: its Vulkan renderer averages 96 fps on the Mac, and it
    plays smoothly on the Duo; on the iPhone 16 it draws through Venus.
  - PPSSPP 1.20 on Vulkan.
- **Robustness.** Restarts, GPU resets, killed apps, the GPU lost (engine),
  GPU recovery on iOS (MoltenVK resume). 0 `vkCreateInstance` failures in
  29,936 starts after the socket fix.
- **Overhead (Mac, Arch Xfce, hvf).**
  - Idle footprint: 738 MB with Venus vs 744 MB without.
  - glmark2 (desktop OpenGL): 1132 vs 1183, one run each.
  - A Vulkan app's memory comes back when it exits.

## What is left

### Before shipping
Shipped in crate-ios 0.2.0 (2026-12-01); GPU-FEATURES.md's phase 6 has
the versions. The list is kept as the record.

1. **Release builds and devices.** A Release build with every patch, tried
   on the Duo, the iPhone 16 and the iPad. On the iPad (M4), the Debug build
   runs SuperTuxKart 1.5 on Vulkan through Venus in Ubuntu GNOME (8 GiB),
   with Mesa 26.2.4 from resolute-proposed (2026-11-28).
2. **Guest images, built locally first.**
   - Arch: add `vulkan-virtio`.
   - Ubuntu: add `mesa-vulkan-drivers`, and Mesa 26.2 once it leaves
     -proposed.
   - Debian: Mesa 26.2. Built from source works; a package is still needed.
   - The images repository (arm64-desktop-images) last, with the owner's
     go-ahead.
3. **Venus mode on old guest Mesa.** Debian 13's KDE login screen is solid
   magenta in Venus mode and fine in virgl mode. Its Mesa 25.0.7 OpenGL
   driver mishandles the blob/context-init features. Fix it, or fall back to
   virgl for such guests.
4. **Hardening on iOS.**
   - Why ANGLE's queue timed out twice on the Duo, under heavy Venus load,
     about 5 minutes in. It's survivable now.
   - Report `VK_ERROR_DEVICE_LOST` to the Venus app whose own work iOS killed
     (with resume on, it isn't told): MoltenVK settings per instance
     (VK_EXT_layer_settings) in vkr.
   - Memory limits under heavy Vulkan use (jetsam).
   - Whether the file-backed shared memory adds flash writes.
   - A multi-hour run on a device.
5. **Release plumbing.**
   - `release-frameworks.sh` and the frameworks release built from
     virglrenderer main and MoltenVK main with the patches.
   - THIRD_PARTY_NOTICES and PROVENANCE.
   - Merging the engine's and the app's `venus` branches (owner's call).
6. **A workflow that builds Venus from upstream.** CI that checks out the
   pinned virglrenderer and MoltenVK main commits, applies the patches,
   builds the iOS and Mac libraries, and fails when a patch stops applying.
   Then bumping the pins becomes a reviewed change rather than a hand build.
7. **Code review by several reviewers.** Independent reviews of:
   - the engine's Venus changes (crate `venus`, about 3,800 lines);
   - the patches;
   - the app changes.
   Each reviewer gets a dimension: correctness, concurrency and memory safety
   (blob mapping, the window, unmapping while CPUs hold translations), error
   paths, the clean-room record. Findings are checked before anything is
   fixed.

### Performance
8. **Engine efficiency review.** Measure first, then look at:
   - the GPU thread's 500 µs fence poll;
   - blob map and unmap cost on hvf and jit;
   - the fixed ~3-4 ms per frame vkmark shows whatever the scene;
   - guest `vn_relax` sleeps against host wakeups.
9. **Sharing Venus frames with the guest's OpenGL.** Done with KosmicKrisp
   on the Mac, the iPad, the Duo and the iPhone 16 (GPU-FEATURES.md
   phase 5).
   - Without it, guest Venus offers no dma-buf, so Mesa copies every frame
     on the CPU: about 250 fps for vkmark on Xfce, 32 on GNOME Wayland, and
     costliest on a phone. That's still the case on MoltenVK.
   - The route: KosmicKrisp's Metal heaps and `VK_EXT_metal_objects`, a
     Metal resource kind in virglrenderer, and MoltenVK's texture import on
     ANGLE's device with `EGL_ANGLE_vulkan_image`. No IOSurface.
10. **Zero-copy scanout** (engine), if a frame-cost number from the Duo calls
    for it.

### Features Metal lacks
11. **Geometry shaders, transform feedback, logic ops, provoking vertex.**
    These are needed for Blender on the GPU and for desktop GL 3.2-4.6 apps
    through Zink. The plan is GPU-FEATURES.md: move Venus from MoltenVK to
    Mesa's KosmicKrisp, which has geometry shaders on Mesa main, and port it
    to iOS.

### Not planned
- **Upstream contributions.** The three Apple fixes (socket-hup, null-ctx0,
  keep-passed-socket) are new: none of the open MRs (!1617, !1618, !1586,
  !1696) has them. Parked by the owner.

## Rules that still apply

- **Clean room.**
  - Merged upstream code only.
  - Open MRs (virglrenderer !1617, !1618, !1586, !1696) and UTM's patches are
    off-limits.
  - The engine comes from specifications, never from VMM code.
- **Branches.**
  - The work stays on local `venus` branches: never pushed, never merged
    without the owner's permission.
  - App fixes happen on `main`, in their own worktrees, so none of this goes
    with them.
- **Test guests and tools.**
  - Guests: ~/Repos/crate-venus-guest (Debian), -arch (Arch Xfce) and
    -ubuntu (Ubuntu GNOME).
  - Libraries: ~/Repos/crate-gpu-venus (the Mac's).
  - Tools: the side-session notes folder's venus-tools/.
