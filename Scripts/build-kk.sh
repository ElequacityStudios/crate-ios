#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Build KosmicKrisp, Mesa's Vulkan driver on Metal 4 (MIT), from a pinned Mesa
# main commit, for iPhones and iPads, as Frameworks/GPU/KosmicKrisp.framework.
# Venus uses it instead of MoltenVK when the app sets VKR_VULKAN_DRIVER to it
# (virglrenderer-vulkan-driver-path.patch); ANGLE stays on MoltenVK. It gives
# guests geometry shaders, logic ops and provoking vertex, which MoltenVK
# lacks. Phase 1 of docs/GPU-FEATURES.md.
#
#     ./Scripts/build-kk.sh
#
# Needs Scripts/build-kk-mac.sh first: Mesa's build-time compilers (mesa_clc,
# vtn_bindgen2 and kk_clc) come from its Mac build, so this cross build needs
# no LLVM. Needs meson, ninja and pkg-config (Homebrew). iOS 26 or later
# (Metal 4), on A14 GPUs and newer.
#
# Upstream only: merged commits, never open merge requests.
set -euo pipefail

# The same commit as Scripts/build-kk-mac.sh.
MESA_COMMIT=afec8ff30389de8a236233b8b4401a1fd9a43a76
MIN_IOS=26.0

REPO="$(cd "$(dirname "$0")/.." && pwd)"
DEPS="$REPO/.deps"
SRC="$DEPS/src"
WORK="$DEPS/kk-ios-build"
NATIVE="$DEPS/kk-mac-build/build"
VENV="$DEPS/venv-mesa"
DEST="$REPO/Frameworks/GPU"
PATCHES=("$REPO"/Scripts/patches/kosmickrisp-ios-device.patch
         "$REPO"/Scripts/patches/kosmickrisp-ios-vm.patch
         "$REPO"/Scripts/patches/kosmickrisp-link-metal.patch
         "$REPO"/Scripts/patches/kosmickrisp-vertex-order.patch
         "$REPO"/Scripts/patches/kosmickrisp-metal-objects.patch)
PATCH_HASH="$(cat "${PATCHES[@]}" | shasum | cut -c1-8)"
STAMP="KosmicKrisp from Mesa ${MESA_COMMIT:0:12}, ${#PATCHES[@]} patches ($PATCH_HASH), Metal platform"

if [ "$(cat "$DEST/KosmicKrisp.version" 2>/dev/null)" = "$STAMP" ] && [ -d "$DEST/KosmicKrisp.framework" ]; then
    echo "$STAMP already in Frameworks/GPU/"
    exit 0
fi
for tool in src/compiler/clc/mesa_clc src/compiler/spirv/vtn_bindgen2 src/kosmickrisp/clc/kk_clc; do
    [ -x "$NATIVE/$tool" ] || { echo "no $NATIVE/$tool: run TOOLS_ONLY=1 Scripts/build-kk-mac.sh first" >&2; exit 1; }
done
grep -q "^KosmicKrisp from Mesa ${MESA_COMMIT:0:12}," "$NATIVE/tools-version" 2>/dev/null \
    || { echo "Mesa's compilers in $NATIVE aren't from Mesa ${MESA_COMMIT:0:12}: run TOOLS_ONLY=1 Scripts/build-kk-mac.sh" >&2; exit 1; }
[ -x "$VENV/bin/python3" ] || { echo "no $VENV: run Scripts/build-kk-mac.sh first" >&2; exit 1; }
git -C "$SRC/mesa-main" cat-file -e "$MESA_COMMIT^{commit}" 2>/dev/null \
    || { echo "no Mesa $MESA_COMMIT in $SRC/mesa-main: run Scripts/build-kk-mac.sh first" >&2; exit 1; }

quietly() {  # a step's output only when it fails
    "$@" > "$WORK/step.log" 2>&1 || { tail -60 "$WORK/step.log" >&2; return 1; }
}

rm -rf "$WORK"
mkdir -p "$WORK/mesa" "$WORK/tools"
git -C "$SRC/mesa-main" archive "$MESA_COMMIT" | tar -x -C "$WORK/mesa"
for p in "${PATCHES[@]}"; do
    patch --quiet --forward --batch -p1 -d "$WORK/mesa" < "$p"
done
# The build machine's compilers, found by name (-Dmesa-clc=system and
# -Dprecomp-compiler=system).
for tool in src/compiler/clc/mesa_clc src/compiler/spirv/vtn_bindgen2 src/kosmickrisp/clc/kk_clc; do
    ln -s "$NATIVE/$tool" "$WORK/tools/"
done
export PATH="$WORK/tools:$VENV/bin:$PATH"

sysroot="$(xcrun --sdk iphoneos --show-sdk-path)"
target="arm64-apple-ios$MIN_IOS"
flags="'-target', '$target', '-isysroot', '$sysroot'"
links="'-target', '$target', '-isysroot', '$sysroot'"
cat > "$WORK/cross.ini" <<CROSS
[binaries]
c = ['$(xcrun --sdk iphoneos -f clang)']
objc = ['$(xcrun --sdk iphoneos -f clang)']
cpp = ['$(xcrun --sdk iphoneos -f clang++)']
objcpp = ['$(xcrun --sdk iphoneos -f clang++)']
ar = '$(xcrun --sdk iphoneos -f ar)'
strip = '$(xcrun --sdk iphoneos -f strip)'
pkg-config = 'pkg-config'

[built-in options]
c_args = [$flags]
objc_args = [$flags]
cpp_args = [$flags]
objcpp_args = [$flags]
c_link_args = [$links]
objc_link_args = [$links]
cpp_link_args = [$links]
objcpp_link_args = [$links]

[host_machine]
system = 'darwin'
subsystem = 'ios'
kernel = 'xnu'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
CROSS

# Nothing from the Mac's pkg-config: every dependency is in the iOS SDK.
mkdir -p "$WORK/empty-pkgconfig"
export PKG_CONFIG_LIBDIR="$WORK/empty-pkgconfig"
export PKG_CONFIG_PATH=""

# Mesa's "macos" platform is its Metal one: VK_USE_PLATFORM_METAL_EXT, which
# KosmicKrisp's VK_EXT_metal_objects and VK_EXT_external_memory_metal entry
# points need (frame sharing, kosmickrisp-metal-objects.patch, which also
# lets its Metal WSI build for iOS).
echo "==> KosmicKrisp for iOS, Mesa ${MESA_COMMIT:0:12}"
quietly meson setup "$WORK/build" "$WORK/mesa" --cross-file "$WORK/cross.ini" \
    --buildtype release -Dplatforms=macos -Dvulkan-drivers=kosmickrisp -Dgallium-drivers= \
    -Dopengl=false -Dgles1=disabled -Dgles2=disabled -Degl=disabled -Dglx=disabled \
    -Dgbm=disabled -Dllvm=disabled -Dzstd=disabled -Dexpat=disabled -Dxmlconfig=disabled \
    -Dmesa-clc=system -Dprecomp-compiler=system -Dspirv-tools=disabled \
    -Dbuild-tests=false -Dvalgrind=disabled -Dlibunwind=disabled
quietly meson compile -C "$WORK/build"

kk="$WORK/build/src/kosmickrisp/vulkan/libvulkan_kosmickrisp.dylib"
[ -f "$kk" ] || { echo "no $kk" >&2; exit 1; }
mkdir -p "$DEST"
rm -rf "$DEST/KosmicKrisp.framework"
mkdir -p "$DEST/KosmicKrisp.framework"
cp "$kk" "$DEST/KosmicKrisp.framework/KosmicKrisp"
install_name_tool -id @rpath/KosmicKrisp.framework/KosmicKrisp "$DEST/KosmicKrisp.framework/KosmicKrisp"
cat > "$DEST/KosmicKrisp.framework/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.amendez.crate.KosmicKrisp</string>
  <key>CFBundleExecutable</key><string>KosmicKrisp</string>
  <key>CFBundleName</key><string>KosmicKrisp</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
  <key>MinimumOSVersion</key><string>$MIN_IOS</string>
</dict></plist>
PLIST
echo "$STAMP" > "$DEST/KosmicKrisp.version"
echo "$STAMP in Frameworks/GPU/"
otool -L "$DEST/KosmicKrisp.framework/KosmicKrisp" | tail -n +2 | grep -v -E '/usr/lib/|/System/' || true
