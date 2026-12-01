# Geometry shaders and the other missing GPU features: the plan

Written 2026-11-28, on the local `venus` branch. Nothing here is pushed or
merged.

## The goal

Guests get the GPU features Metal lacks, so that:
- **Blender draws on the GPU.** Its Vulkan backend needs geometry shaders,
  logic ops and provoking-vertex control.
- **Desktop OpenGL 3.2-4.6 apps run on the GPU** through Zink, Mesa's OpenGL
  on Vulkan, in the guest.
- **Later, translation layers** such as DXVK find what they need:
  transform feedback and geometry shaders, among others.

## Where we are

Measured on the iPad Pro (M4) through Venus on MoltenVK main 5189f8de. The
guest sees none of these:
- geometry shaders;
- transform feedback;
- logic ops;
- provoking-vertex control;
- cull distance;
- 64-bit floats in shaders;
- sparse resources;
- pipeline statistics queries;
- wide lines;
- null descriptors.

Every one is a MoltenVK gap. Metal has no geometry stage, no transform
feedback and no logic ops, and MoltenVK doesn't emulate them. Venus passes the
host's device through as it is.

Because of geometry shaders:
- ANGLE stops at OpenGL ES 3.1, so virgl gives the guest desktop GL 2.1.
- Zink stops at GL 3.1. Mesa's Zink docs list `geometryShader` for 3.2, and
  `VK_EXT_transform_feedback` for 3.0.

## The decision: KosmicKrisp, not MoltenVK

KosmicKrisp is Mesa's Vulkan driver on Metal 4. It's by LunarG, MIT licensed,
and Vulkan-conformant on macOS.

| Feature | MoltenVK main | KosmicKrisp 26.2.7 | KosmicKrisp main (afec8ff3, 2026-11-28) |
| --- | --- | --- | --- |
| Geometry shaders | no | no | **yes** |
| Transform feedback | no | limits only | limits only, extension not on yet |
| Logic ops | no | yes | yes |
| Provoking vertex | no | no | **yes** |
| Cull distance | no | yes | yes |
| Null descriptors (robustness2) | no | yes | yes |
| Tessellation | yes, no isolines | yes | yes |
| 64-bit floats | no | no | no |
| iOS | yes | no | no |

**Why KosmicKrisp.** It emulates geometry shaders and tessellation with Mesa's
`poly` library (`src/poly`). That library is the compute-based emulation
written for Asahi Linux's drivers on the same Apple GPUs.

**Why not MoltenVK.** Adding the same features to MoltenVK would mean writing
geometry-shader emulation from scratch, into SPIRV-Cross's Metal backend and
into MoltenVK's draw path.

**What KosmicKrisp costs us:**
- An iOS port. Its docs say iOS isn't supported yet, but was "taken into
  consideration during development to support A14 Bionic GPUs and upwards".
- Transform feedback, if upstream hasn't finished it by the time we need it.

**The port looks small in code:**
- One device lookup, `MTLCopyAllDevices`, is macOS only. iOS has
  `MTLCreateSystemDefaultDevice`.
- `registryID` needs checking.
- The rest is Metal 4, which iOS 26 has.
- Most of the work is building Mesa for iOS.

## Phases

**Where they stand (2026-12-01):** 0, 1, 5 and 6 are done: crate-ios 0.2.0
shipped Venus, KosmicKrisp and frame sharing, tested on the Mac, the iPad,
the Duo and the iPhone 16. Next, as the owner decided: 2, 3 and 4, in that
order.

| Phase | Status |
|---|---|
| 0. Mac harness | Done |
| 1. KosmicKrisp on iOS | Done: the iPad, the Duo and the iPhone 16 pass |
| 2. Transform feedback | After the release. First check whether Mesa main has finished it |
| 3. Desktop OpenGL through Zink | After the release; needs 2 |
| 4. ANGLE on KosmicKrisp | After the release; optional |
| 5. Frame sharing | Done on the Mac, the iPad, the Duo and the iPhone 16 |
| 6. Release | Done: crate-ios v0.2.0 (2026-12-01) |

Loose ends kept for later:
- a fullscreen Venus app under labwc (the engine can't scan out a Venus blob);
- relative mouse mode, for Blender's Continuous Grab;
- GNOME stops drawing after `pkill vkcube` once (not reproduced since);
- the Duo's 6 GiB limit: a 4 GiB guest was killed while apt filled its
  cache, and Blender adds about 2.3 GiB at its peak.

### 0. On the Mac harness first (days, no device)
- Build KosmicKrisp from Mesa main for macOS.
- Make the harness's virglrenderer load it instead of MoltenVK for Venus.
  ANGLE stays on MoltenVK.
- Then check, on the Arch and Ubuntu test guests:
  - vulkaninfo through Venus shows geometry shaders, logic ops and
    provoking vertex. That proves Venus passes them through.
  - Level 2: the CTS subset, compared with the MoltenVK baseline.
  - Level 3 and the apps: vkcube, vkmark, SuperTuxKart, Godot.
  - **Blender's Vulkan backend on the GPU.** It's the first target, because
    it doesn't need transform feedback.
  - Zink in the guest: which GL version it reports.
- **Gate:** Blender draws on the GPU, with no regressions against MoltenVK.

**Phase 0 result (2026-11-28, Mac M3, hvf): the gate passed.** On branch
`venus-kosmickrisp`; KosmicKrisp from Mesa main afec8ff3.
- **What the guest sees.** Through Venus the guest's Vulkan has geometry
  shaders, logic ops, provoking vertex, cull distance and null descriptors.
  ANGLE stays on MoltenVK in the same process.
- **Blender 5.0.1 draws on the GPU** (Ubuntu GNOME):
  - its window and viewport, in rendered mode;
  - an EEVEE render of the default scene in 6.6 s, against 3 min 5 s on
    the CPU before.
- **CTS subset (25,559 cases) through Venus:**
  - KosmicKrisp: 10,892 pass, 1 fail, 0 crashes.
  - MoltenVK: 10,245 pass, 15 fail, 98 crashes and 82 timeouts.
  - The fail is `info.device_memory_properties`. Upstream vkr's
    memory-type spoof drops DEVICE_LOCAL from a type in a DEVICE_LOCAL
    heap. It isn't KosmicKrisp's: it passes natively.
- **New groups, 1,319 cases:** 938 pass, 0 fail.
  - geometry: 182 pass;
  - clipping.user_defined: 256 pass;
  - logic_op: 464 pass;
  - provoking_vertex: 36 pass.
- **Natively, with no Venus:** KosmicKrisp passes all 168 cases MoltenVK
  fails.
- **What KosmicKrisp lacks against MoltenVK** (510 cases, all
  NotSupported, none failing):
  - a second queue (multi_queue);
  - some formats for copies and clears;
  - wireframe (`fillModeNonSolid`).
- **Apps, same guest, nothing else running:**

  | App | MoltenVK | KosmicKrisp |
  | --- | --- | --- |
  | vkmark in X11 | 818 | 985 |
  | SuperTuxKart race | 107.8 fps | 111.7 fps |
- **Zink on Venus:** GL 2.1 / ES 2.0 until transform feedback (phase 2).
  The desktop stays on virgl (ES 3.1).
- **A host crash, found and fixed:**
  - On the Mac, every guest-mappable allocation is shm imported as host
    memory. KosmicKrisp can't put an optimally tiled image there (no Metal
    heap).
  - Venus binds asynchronously, so the failed bind went unseen, and the next
    vkCmdCopyImage crashed crate-run. `memory.pipeline_barrier.graphics.*`
    triggered it.
  - `virglrenderer-image-host-import.patch` keeps such images off the
    host-visible types and stops the guest context if a bind still fails.
- **Harness:**
  - `Scripts/build-kk-mac.sh` builds it into `~/Repos/crate-gpu-kk`.
  - Venus uses it with `VKR_VULKAN_DRIVER` (virglrenderer-vulkan-driver-path).
  - KosmicKrisp links Homebrew's shared SPIRV-Tools there. iOS needs it
    static.

### 1. KosmicKrisp on iOS (a few weeks)
- **Build:**
  - A meson cross build of Mesa for iOS.
  - `mesa_clc` built for the Mac, with LLVM and libclc, to precompile
    KosmicKrisp's CL kernels.
  - Static SPIRV-Tools for iOS.
- **Code changes:**
  - Find the device without `MTLCopyAllDevices`.
  - Check every Metal call is available on iOS 26.
- **Packaging:**
  - KosmicKrisp as a framework in the app.
  - A virglrenderer patch that loads it for Venus, like
    `virglrenderer-ios-moltenvk`.
- **Fallback:** MoltenVK stays, for iOS before 26 and as a setting.
- **Memory:** KosmicKrisp's heaps and residency sets under the iOS memory
  limit, next to the 8 GiB Venus window.
- **Gate:** levels 0-3 and Blender on the Duo, the iPad and the iPhone 16.

**Phase 1 (2026-11-29): the iPad Pro (M4, iOS 27.1) first, then the Duo
(A20 Pro, iOS 27.3) and the iPhone 16 (A18, iOS 27.2.1).** Blender runs on
the GPU from its icon on all three.
- **What's done:**
  - KosmicKrisp builds for iOS (`Scripts/build-kk.sh`): no LLVM, since
    Mesa's build-time compilers come from the Mac build.
  - It needed three small patches:
    - the device comes from `MTLCreateSystemDefaultDevice`;
    - `vm_*` replaces `mach_vm_*`;
    - Metal is linked.
  - The app sets `VKR_VULKAN_DRIVER` to it when the GPU has Metal 4
    (`--venus-driver=moltenvk` keeps MoltenVK). crate.log says "gpu: Venus
    on KosmicKrisp".
  - virglrenderer moved to upstream main 8d49ed66, with our patches
    reworked. That changed nothing on either driver in the Mac A/B.
- **What the guest gets:** through Venus, the iPad's Ubuntu (Mesa 26.2.4)
  has geometryShader, logicOp, tessellation, VK_EXT_provoking_vertex,
  shaderCullDistance and conditional rendering. SuperTuxKart plays well.
- **Blender** draws on the GPU but was slow: 10-15 fps in the viewport, on
  the iPad and the Mac alike.
  - **The cause is KosmicKrisp.** Blender takes flat inputs from the last
    vertex (VK_EXT_provoking_vertex) and draws its UI with triangle fans.
    Metal takes the first vertex and has no fans.
  - KosmicKrisp reorders such draws on compute. That ends the render pass
    and starts a new one each time, about 900 Metal passes a frame.
  - X11, vsync and the compositor's copy were each measured and ruled out.
- **The fix, `kosmickrisp-vertex-order.patch`:** a direct draw whose
  primitives are known when it's recorded no longer reorders on compute.
  That covers fans and last-vertex flat draws, with or without an index
  buffer, unless primitive restart is on in a strip or a fan.
  - The draw goes to Metal as a list without an index buffer.
  - Every hardware vertex shader reads a small struct at argument table
    slot 3. When the struct says so, the shader works out which of the
    draw's indices its list vertex is, in Vulkan's order with the
    provoking vertex rotated first, and reads that index itself.
  - Draws that need no reordering keep a zeroed struct, bound once.
  - Indirect, multi-draw, predicated and restart draws still go through
    compute. In Blender that's about 1% of them.
- **Results:**

  | ms a frame | Before | Fix | Mac before → fix |
  |---|---|---|---|
  | Solid | 96-100 | 40 | 104 → 37 |
  | Material Preview | 64 | 30 | 66 → 24 |

  The first part, for draws without an index buffer, took the iPad to 67
  and 46. The rest of what's left is mostly getting each frame onto the
  screen: on the iPad, DRAW_WIN takes 3 ms and DRAW_WIN_SWAP 40, with
  gnome-shell busy for 27-40 ms of CPU each frame. That's GNOME's copy of
  every Vulkan frame (frame sharing, part 5).
- **Blender can't orbit by dragging** unless Preferences > Input > Continuous
  Grab is off. It locks the pointer and reads relative motion. The guest's
  pointer is crate's absolute tablet, so a locked pointer gets no motion.
  With it off, middle-drag and the navigation gizmo orbit (Mac harness,
  through crate's VNC).
- **Dragging lagged until the pointer paused:** under GNOME, run Blender
  with `MESA_VK_WSI_PRESENT_MODE=fifo`. With frame sharing (phase 5) it
  isn't needed: Blender's default mode keeps up too.
  - Blender's default present mode doesn't wait for the compositor. With
    the wl_shm path, every commit costs gnome-shell a full-window copy, and
    that kept its main thread too busy to paint while the pointer moved.
  - Measured on the Mac with `BACKEND=jit`, which matches the iPad: 0
    screen updates during a continuous drag, and 290 ms from a burst of
    movement to the screen.
  - With FIFO (`wp_fifo_v1`): 22 updates a second, every Blender frame,
    and 114 ms.
  - Input itself is fast: iPad to the guest takes 1-2 ms, gnome-shell to
    Blender 60 ms at most, and crate's host side a few ms per frame.
- **Checks, all identical to stock:**
  - On the Mac: about 28,400 broad cases, and 7,400 cases picked for this
    work (fans, provoking vertex, input assembly, primitive restart, draw
    parameters, index robustness).
  - A scratch pixel test of 97 scenes: every topology, both provoking
    modes, no index buffer and 8, 16 and 32-bit indices, instancing, and
    sequences that mix reordered and plain draws. A driver without the
    reorder fails 31 of them.
  - The flat-shading cases pass on the iPad too.
- **Two traps found on the way:**
  - KosmicKrisp writes NIR shifts as MSL shifts without masking the count.
    NIR may drop an `& 31` that it assumes the hardware applies. The patch
    uses constant shifts only.
  - `build_draw_data` takes the index buffer even from a draw marked
    non-indexed, so a draw that drops its indices must clear the buffer
    and the index size too.
- **Ruled out:** Metal 4's per-vertex fragment input (`vertex_value<T>`)
  returns junk on M3 (macOS 26.5) and M4 (iOS 27.1), so flat inputs can't
  pick their vertex in the fragment shader.

### 2. Transform feedback (none, or a few weeks)
- KosmicKrisp main fills in the limits but doesn't turn the extension on.
  Watch Mesa main.
- If it hasn't landed when phase 1 ends, write it in KosmicKrisp. Asahi's
  Vulkan driver (`src/asahi/vulkan`) does transform feedback on the same
  library.
- Offering it upstream is the owner's call.
- Zink needs it for GL 3.0 and up, and DXVK needs it too.

### 3. Desktop OpenGL for apps through Zink (about a week, after 2)
- Zink in the guest, on Venus, on KosmicKrisp. All of Zink's listed
  requirements up to GL 4.6 are in KosmicKrisp main, except transform
  feedback.
- **Choosing Zink:** per app (`MESA_LOADER_DRIVER_OVERRIDE=zink`) or for
  everything but the compositor. Decide after measuring.
- **Frames:** Zink's frames reach the desktop by the same CPU copy as Vulkan
  apps, which makes VENUS.md item 9 (frame sharing) more important.
- **Gate:** Blender's OpenGL backend, a GL 3.3 game, and Minecraft without
  the version override.

### 4. ANGLE on KosmicKrisp too (optional, decide after 1)
- With geometry shaders, ANGLE could offer ES 3.2, which raises what virgl
  gives the guest's desktop.
- It would also mean one Metal driver in the app instead of two.

### 5. Frame sharing (VENUS.md item 9)
Done on the Mac harness, the iPad, the Duo and the iPhone 16.
Guest Venus hands
the compositor dma-bufs, and the compositor's GL reads Venus's memory in
place. No CPU copy.

- **How:**
  - KosmicKrisp exports the Metal objects behind the device, an image and
    a memory (`VK_EXT_metal_objects`, kosmickrisp-metal-objects.patch).
  - vkr offers the guest `VK_EXT_external_memory_dma_buf` and backs those
    allocations with KosmicKrisp's Metal heaps
    (`VK_EXT_external_memory_metal`). Their blobs are a new resource kind
    that holds the Metal objects. The render server is threads of the same
    process, so it hands them to vrend as a pointer
    (virglrenderer-metal-share.patch).
  - The guest's WSI copies each frame on the GPU into a linear buffer and
    gives the compositor that (Mesa's prime blit: Venus has no DRM
    modifiers here). vrend makes a linear texture over the buffer.
    MoltenVK wraps it on ANGLE's device, and `EGL_ANGLE_vulkan_image`
    gives GL an EGLImage of it.
  - KosmicKrisp only: with MoltenVK as Venus's driver, the guest keeps the
    CPU copy. `VKR_NO_METAL_SHARE=1` turns it off.
- **Blender orbit drag under GNOME** (Mac, `BACKEND=jit`, same method as
  phase 1):

  | | CPU copy (wl_shm) | Frame sharing |
  |---|---|---|
  | Blender's default present mode | 0 updates/s, 290 ms | 59/s, 53 ms |
  | FIFO | 22/s, 114 ms | 59/s, 61 ms |
  | Blender redraws | 22/s | 60/s |
  | gnome-shell, while dragging | 85-100% of a core | 20% |

  - Xfce on Xorg did 60/s and 52 ms. crate's readback counter sees about
    40 real frames a second in both: VNC re-sends some.
- **On the iPad** (Ubuntu under GNOME, orbiting by hand): Blender redraws
  120 times a second while dragging (the display's rate; it was 22), and
  gnome-shell takes 23-25% of a core (it took 85-100%). It feels native.
  - iOS needs KosmicKrisp built with Mesa's Metal platform: without it,
    Mesa leaves `vkExportMetalObjectsEXT` out though the extension is
    listed. vkr checks for the entry point and keeps the copy without it.
- **Also checked:** vkcube at 60 fps with FIFO and 1,000 with mailbox,
  fullscreen vkmark at 59, KDE Plasma on Wayland (Debian 13).
- **No direct scanout.** Neither GNOME nor KWin put a fullscreen Venus
  buffer on the display plane: both composite it (no
  `SET_SCANOUT_BLOB`). crate's engine can't show a Venus blob as a
  scanout yet, so a compositor that does (wlroots, labwc) is untested.
- **On the Duo and the iPhone 16:** Blender orbits smoothly from its icon,
  and vkcube's frames all arrive as dma-bufs (none through wl_shm).
- **X11 froze the desktop, fixed (iPad, Arch Xfce, 2026-11-30).**
  - What happened: the first vkcube on Xorg left the screen frozen for good.
    vkcube had drawn its frames, but Xorg's GL context was dead.
  - Why: Mesa's X11 WSI thinks Xorg is on another GPU, because its same-GPU
    check knows only PCI and crate's virtio-gpu is on the platform bus.
    So the prime blit asks for memory that isn't device-local, a
    host-visible type. Shared memory can't be mapped, so the buffer's
    resource was never made, and Xorg's import of it stopped Xorg's
    context.
  - Fix (virglrenderer-metal-share.patch): what the guest makes for
    dma-buf export is offered no host-visible type, and exporting one
    fails at allocation, where the app sees the error. Wayland was
    already on the device-local type.
  - After the fix: vkcube at 60 fps with FIFO and about 294 with mailbox
    or immediate (Xorg 5-8% of a core), SuperTuxKart at 114 fps, and the
    desktop alive throughout.
  - Ubuntu GNOME with the fix (iPad), as before: vkcube's frames all
    dma-bufs, SuperTuxKart at 112 fps, Blender 17 ms per redraw in Solid
    and 22 in Material Preview.
- **Left:** labwc fullscreen; a Vulkan app importing a shared dma-buf
  (offered as export only, and refused cleanly).

### 6. Release
**Released (2026-12-01), each attested by its own workflow:**
- the app: crate-ios v0.2.0 (7), from f7837d3;
- the engine: crate v0.2.0 (`venus` and `venus-fixes` merged in PR #6);
- the frameworks: frameworks-2026.12.01, with KosmicKrisp and
  virglrenderer's Venus;
- the images: catalog 2026.12.01-8 (Arch `vulkan-virtio`, Ubuntu's Mesa
  26.2 from -proposed, Debian `"venus": false`, Arch Xfce's autologin);
- the website: the Blender guide, and the repository's About links the site.

Before it, the app's `main` was 0.1.5 with virgl only, and the engine's
`main` v0.1.1. The release shipped Venus, KosmicKrisp and frame sharing
together, with VENUS.md's "Before shipping" list. The notes below are the
record of how it got there.

**Where it stands (2026-11-30): branch `venus-release`, 0.2.0 (7), local.**
- Done in the app:
  - The branch is `venus-frame-sharing` rebased on main.
  - Each VM has "Vulkan on the GPU" in its settings: Debian 13 starts with
    it off (by imageID, or the catalog's `venus` field), the rest on.
  - Settings > Graphics picks KosmicKrisp or MoltenVK.
  - The notices and PROVENANCE cover KosmicKrisp, virglrenderer main,
    MoltenVK main and venus-protocol, and every patch has a header.
  - `Scripts/check-patches.sh` and the `patches` workflow check every
    patch against its pin.
  - The frameworks workflow builds and releases KosmicKrisp.
- **Review by four independent reviewers** (engine correctness, engine
  memory safety, the patches, the app and its scripts). Every finding was
  checked against the code before fixing.
  - Fixed in the app's patches:
    - Frame sharing's imports had a host use-after-free and guest-controlled
      Metal texture bounds.
    - The build scripts let `patch` reverse an already-applied patch.
  - Fixed in the engine (local branch `venus-fixes`, 4 commits on `venus`,
    with the owner's OK):
    - The first VM decided Venus for the whole launch.
    - An unmapping counted as settled while the machine stopped.
    - A destroyed context's ring fences were never answered.
    - A blob scanout could read past its mapping.
    - hvf mapped part of a blob.
  - Left: ids after a lost-GPU reset; window pointer alignment; unmap
    latency.
- **Checked on the iPad with all of it:**
  - Debian KDE with Vulkan off first: llvmpipe only, desktop fine.
  - Then Ubuntu in the same launch: Venus, frames all dma-bufs, three
    vkcubes killed mid-frame, then SuperTuxKart at 113 fps and Blender at
    18/23 ms.
  - Arch Xfce on X11: 59 fps FIFO, about 295 unthrottled.
- **Before it can be released, with the owner's go-ahead:**
  - The engine's `venus` and `venus-fixes` into crate main, then a
    release, with `fetch-crate.sh` pinned to it.
  - The frameworks workflow's release (repository public), with
    `fetch-frameworks.sh` pinned to it.
  - The images: `vulkan-virtio` for Arch, and Mesa 26.2 plus
    `mesa-vulkan-drivers` for Ubuntu.
  - The Release build on the Duo, the iPad and the iPhone 16, and a long
    run.
  - One install on iOS 18-25, if a device has it: KosmicKrisp.framework
    declares iOS 26.
- **The Release build passes on the Duo, the iPad and the iPhone 16** (owner,
  2026-11-30).
- **A host crash on KDE, found by the local image tests (Mac, 2026-11-30),
  fixed (23dd965).**
  - vkcube under KWin picks a 10-bit format about half the time. With
    XRGB2101010, frame sharing gave ANGLE Vulkan's A2R10G10B10 (Metal's
    BGR10A2), which ANGLE's GL can't texture from. The bind failed with
    GL_INVALID_ENUM, and acquiring the empty texture crashed crate-run
    inside ANGLE.
  - It predates the review fixes (A/B: 1 crash in 3 runs before, 2 in 3
    after). The iPad's earlier KDE run picked the other 10-bit order.
  - Now the image is given to ANGLE as RGB10_A2
    (EGL_TEXTURE_INTERNAL_FORMAT_ANGLE), Vulkan still reading the memory in
    its own order, and an image ANGLE refuses fails the import instead.
  - Arch KDE: 5 runs out of 5 pass on the Mac, colours right. On the iPad, 12
    runs out of 12, 6 of them with XRGB2101010, every frame a dma-buf.
- **The images build and boot locally (Mac, crate-run on hvf with Venus on
  KosmicKrisp):**
  - Ubuntu GNOME: Mesa 26.2.4 and libdrm 2.4.134 from -proposed (libdrm
    had to join Mesa in the pin). Venus, vkcube at 60 fps, all 6 buffers
    dma-bufs.
  - Arch KDE: Venus, vkcube at 60 fps.
  - Arch Xfce: Venus, vkcube on X11 at 60 fps.
  - Found on the way: Arch Xfce's autologin never worked. The build deleted
    the PAM line that skips the password, so LightDM's autologin always
    failed. Fixed in the images branch (4cdf956) and checked on the guest.
- **Blender stays out of the images (owner, 2026-11-30).** It would add about
  590 MB installed and 180 MB to the download, from Ubuntu 26.04's package
  metadata: Blender and its data are 206 MB, and 143 libraries it links for
  import, export and video (GDAL, OpenVDB, DCMTK, FFmpeg...) are the rest.
  - Instead, a Blender page on crate's website, linked from the README, says
    how to install it.
  - The Ubuntu image only gets what makes that work: Mesa 26.2 (from
    resolute-proposed, pinned to `src:mesa`, as on the iPad) and
    `mesa-vulkan-drivers`. No Blender launcher: with frame sharing its
    default present mode is the faster one (FIFO was for the CPU copy), and
    the guide has people set its Vulkan backend in Preferences, which
    persists. A launcher forcing `--gpu-backend vulkan` could fail in a VM
    with Vulkan on the GPU off.
  - Local branches, not pushed:
    - images repo `gpu-vulkan` (e674466): Arch `vulkan-virtio`, Ubuntu's
      Mesa from -proposed with a build check for 26.2 or later, and the
      catalog's `"venus": false` for Debian;
    - website repo `blender-guide` (ac742c5): the Blender guide, Vulkan in
      Features, Debian's default in Known issues;
    - here: the README links the website and the guide.
  - Ubuntu 26.04 still ships Mesa 26.0.8 (26.2.4 is in -proposed). The
    stock image has no Vulkan driver at all, so Venus breaks nothing there.
    But `apt install blender` brings `mesa-vulkan-drivers` 26.0 through
    Recommends, whose Venus device can't draw to a window, as on Debian.
    So the image needs Mesa 26.2 before the Blender page applies.
- CI that builds KosmicKrisp from a pinned Mesa commit, next to VENUS.md
  item 6.
- THIRD_PARTY_NOTICES: Mesa is MIT.
- CTS on the devices.
- The MoltenVK fallback setting.
- **The other catalog images,** on one device the owner picks: Debian 13
  and Arch, each with KDE and with Xfce. Known traps:
  - Debian 13's Mesa 25.0.7 has no swapchains through Venus, and the
    debian-kde greeter came up solid magenta in Venus mode (fine with
    virgl alone).
  - Arch splits the Venus driver into `vulkan-virtio`, which the images
    don't install.
  - So a guest without Mesa 26.2 needs the app to fall back to virgl, or
    the image needs a newer Mesa.
- **Arch passes with `vulkan-virtio` (iPad, 2026-11-30).**
  - Stock Arch (Mesa 26.2.6) has no Vulkan driver at all, so both
    desktops behave as with virgl alone.
  - After `pacman -Syu` and `vulkan-virtio` (Mesa 26.3.1):
    - KDE on Wayland: vkcube at 60/s with FIFO and about 1,300/s with
      mailbox, every frame a dma-buf; SuperTuxKart at 114 fps.
    - Xfce on X11: the same after the X11 fix above.
  - Arch Linux ARM doesn't package Blender, which passed on Ubuntu on all
    three devices.
  - KDE throttles windows behind its lock screen to about 18 frames a
    second. Check `org.freedesktop.ScreenSaver.GetActive` before
    measuring.
  - Images: add `vulkan-virtio` to the Arch images.
- **Debian runs without Venus (owner, 2026-11-29).** Measured on the iPad:
  stock Debian 13 KDE draws its desktop fine with Venus on, but its Venus
  device has no swapchain, so a windowed Vulkan app picks it and fails
  (vkcube), where with virgl alone it would fall back to llvmpipe.
  - Add a "no Venus" flag: a catalog field the images set for Debian, kept
    per VM at install. VMs already installed from `debian-kde` or
    `debian-xfce` (the machine keeps its `imageID`) get it too.
  - Debian gets Venus back once Debian 13 can get Mesa 26.2 normally
    (backports has 26.1.6 today; only sid has 26.2).
- **Memory, measured on the iPad:** KosmicKrisp costs the same as MoltenVK.
  vkcube adds about 260 MiB over the idle desktop on either, and a
  SuperTuxKart race about 860 MiB, within run-to-run noise. Blender in
  Material Preview adds 1.7-1.8 GiB (2.3 at its peak); it has no MoltenVK
  number, since it can't run there.

## Risks

- **KosmicKrisp is young.** Its geometry shaders landed after 26.2. Phase 0's
  CTS run is where we find out how solid they are.
- **iOS is new ground for it.** Possible trouble:
  - Metal 4 differences on iOS;
  - the memory limit;
  - the virtual address space.
- **Emulated geometry shaders run as compute,** so they're slower than a native
  stage. That's fine for Blender and most apps, which use them lightly.
- **Two Metal-backed Vulkan drivers in one process:** ANGLE on MoltenVK and
  Venus on KosmicKrisp. Each is loaded privately by path. Check for symbol
  clashes.
- **iOS 26 and later only,** because of Metal 4. MoltenVK stays as the
  fallback.

## Rules

- **Clean room:**
  - KosmicKrisp and `poly` are merged Mesa code (MIT), so we may read and
    build on them.
  - Unmerged MRs stay off-limits.
- **Branches:**
  - Local branches only.
  - Nothing is pushed or merged without the owner.
  - The owner tests on the Duo, the iPad and the iPhone 16 first.
