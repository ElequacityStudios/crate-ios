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
- KosmicKrisp has `VK_EXT_external_memory_metal`. That may make handing
  Venus images to the desktop's GL simpler than it would be with MoltenVK.

### 6. Release
- CI that builds KosmicKrisp from a pinned Mesa commit, next to VENUS.md
  item 6.
- THIRD_PARTY_NOTICES: Mesa is MIT.
- CTS on the devices.
- The MoltenVK fallback setting.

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
