#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Build the Mac harness's GPU libraries with Venus on KosmicKrisp, Mesa's
# Vulkan driver on Metal 4, from a pinned Mesa main commit (MIT). Phase 0 of
# docs/GPU-FEATURES.md: whether KosmicKrisp's geometry shaders, logic ops and
# provoking vertex reach a guest through Venus, before any iOS port.
#
#     ./Scripts/build-kk-mac.sh
#
# Writes $DEST (by default ~/Repos/crate-gpu-kk): the same libraries as
# Scripts/build-venus-mac.sh, with its virglrenderer patches, plus
# libvulkan_kosmickrisp.dylib. ANGLE stays on MoltenVK. Venus uses KosmicKrisp
# only when the process has VKR_VULKAN_DRIVER=$DEST/lib/libvulkan_kosmickrisp.dylib
# (virglrenderer-vulkan-driver-path.patch); unset, Venus is on MoltenVK as
# before.
#
# TOOLS_ONLY=1 builds only what Scripts/build-kk.sh needs from here, Mesa's
# build-time compilers, without the rest of the harness: the frameworks
# workflow does that.
#
# Needs what Scripts/build-venus-mac.sh needs, plus Homebrew's llvm, libclc,
# spirv-llvm-translator and spirv-tools, which build Mesa's mesa_clc to
# precompile KosmicKrisp's CL kernels. Python's mako, pyyaml and packaging go
# in a virtual environment in .deps. macOS 26 or later (Metal 4).
#
# Upstream only: merged commits, never open merge requests.
set -euo pipefail

# main, 2026-11-28: KosmicKrisp has geometry shaders, provoking vertex, logic
# ops and cull distance. Transform feedback's limits are in, the extension
# isn't.
MESA_COMMIT=afec8ff30389de8a236233b8b4401a1fd9a43a76

REPO="$(cd "$(dirname "$0")/.." && pwd)"
DEPS="$REPO/.deps"
SRC="$DEPS/src"
WORK="$DEPS/kk-mac-build"
VENV="$DEPS/venv-mesa"
DEST="${DEST:-$HOME/Repos/crate-gpu-kk}"
# Venus frames shared with the desktop's GL (virglrenderer-metal-share.patch)
PATCHES=("$REPO"/Scripts/patches/kosmickrisp-metal-objects.patch)
PATCH_HASH="$(cat "${PATCHES[@]}" | shasum | cut -c1-8)"
STAMP="KosmicKrisp from Mesa ${MESA_COMMIT:0:12}, ${#PATCHES[@]} patches ($PATCH_HASH)"

quietly() {  # a step's output only when it fails
    local log="$WORK/step.log"
    "$@" > "$log" 2>&1 || { tail -40 "$log" >&2; exit 1; }
}

# The rest of the harness, with the driver-path patch, first.
if [ -z "${TOOLS_ONLY:-}" ]; then
    DEST="$DEST" "$REPO/Scripts/build-venus-mac.sh"
    # $DEST is shared by every checkout, the compilers in .deps aren't: skip
    # only when this checkout has them too.
    if grep -qxF "$STAMP" "$DEST/kk-version" 2>/dev/null && [ -f "$DEST/lib/libvulkan_kosmickrisp.dylib" ] \
            && grep -qxF "$STAMP" "$WORK/build/tools-version" 2>/dev/null; then
        echo "$STAMP already in $DEST"
        exit 0
    fi
fi

LLVM="$(brew --prefix llvm 2>/dev/null || true)"
for f in llvm libclc spirv-llvm-translator spirv-tools; do
    brew list --versions "$f" > /dev/null || { echo "KosmicKrisp's build needs Homebrew's $f" >&2; exit 1; }
done

mkdir -p "$SRC" "$WORK"
dir="$SRC/mesa-main"
if [ ! -d "$dir/.git" ]; then
    git init --quiet "$dir"
    git -C "$dir" remote add origin https://gitlab.freedesktop.org/mesa/mesa.git
fi
git -C "$dir" cat-file -e "$MESA_COMMIT^{commit}" 2>/dev/null \
    || git -C "$dir" fetch --quiet --depth 1 origin "$MESA_COMMIT"
git -C "$dir" checkout --quiet --detach "$MESA_COMMIT"

# Mesa needs Python 3.10 or later; macOS's own python3 is older.
py=""
for v in 3.14 3.13 3.12 3.11 3.10; do
    py="$(command -v "python$v" || true)"
    [ -n "$py" ] && break
done
[ -n "$py" ] || { echo "Mesa's build needs Python 3.10 or later" >&2; exit 1; }
"$VENV/bin/python3" -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null \
    || { rm -rf "$VENV"; "$py" -m venv "$VENV"; }
"$VENV/bin/python3" -c 'import mako, yaml, packaging' 2>/dev/null \
    || quietly "$VENV/bin/python3" -m pip install --quiet mako pyyaml packaging

echo "==> KosmicKrisp, Mesa ${MESA_COMMIT:0:12}"
rm -rf "$WORK/build" "$WORK/mesa"
mkdir -p "$WORK/mesa"
git -C "$dir" archive "$MESA_COMMIT" | tar -x -C "$WORK/mesa"
for p in "${PATCHES[@]}"; do
    patch --quiet --forward --batch -p1 -d "$WORK/mesa" < "$p"
done
export PATH="$VENV/bin:$LLVM/bin:$PATH"
export PKG_CONFIG_PATH="$(brew --prefix)/lib/pkgconfig:$LLVM/lib/pkgconfig"
quietly meson setup "$WORK/build" "$WORK/mesa" --buildtype release \
    -Dplatforms=macos -Dvulkan-drivers=kosmickrisp -Dgallium-drivers= \
    -Dopengl=false -Dzstd=disabled -Dbuild-tests=false --prefer-static
quietly meson compile -C "$WORK/build"
# What Scripts/build-kk.sh checks before using this build's compilers.
echo "$STAMP" > "$WORK/build/tools-version"
if [ -n "${TOOLS_ONLY:-}" ]; then
    echo "Mesa's build-time compilers in $WORK/build"
    exit 0
fi

kk="$WORK/build/src/kosmickrisp/vulkan/libvulkan_kosmickrisp.dylib"
[ -f "$kk" ] || { echo "no $kk" >&2; exit 1; }
cp "$kk" "$DEST/lib/"
install_name_tool -id @rpath/libvulkan_kosmickrisp.dylib "$DEST/lib/libvulkan_kosmickrisp.dylib"
codesign --force --sign - "$DEST/lib/libvulkan_kosmickrisp.dylib" 2>/dev/null
echo "$STAMP" > "$DEST/kk-version"
echo "$STAMP in $DEST"
otool -L "$DEST/lib/libvulkan_kosmickrisp.dylib" | tail -n +2 | grep -v -E '/usr/lib/|/System/' || true
