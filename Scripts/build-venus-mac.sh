#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Build the Mac development harness's GPU libraries with Venus: virglrenderer
# (MIT) from a pinned upstream main commit, with Venus and its in-process
# render server; MoltenVK (Apache-2.0) from a pinned main commit; and libepoxy
# (MIT). With ANGLE's Mac build, they give crate on a Mac both the guest's
# OpenGL (virgl) and its Vulkan (Venus). The engine's Venus work is tested
# against them before anything runs on an iPhone. See crate's docs/VENUS.md.
#
#     ./Scripts/build-venus-mac.sh
#
# Writes $DEST (by default ~/Repos/crate-gpu-venus): lib/ holds
# libvirglrenderer.1.dylib, libepoxy.0.dylib, ANGLE's libEGL.dylib and
# libGLESv2.dylib, and libMoltenVK.dylib; include/ the virglrenderer header. A
# process loading them needs DYLD_LIBRARY_PATH=$DEST/lib. There is no Vulkan
# loader there on purpose: virglrenderer then opens libMoltenVK.dylib itself.
#
# Needs ANGLE's Mac build ($ANGLE_OUT, with libEGL.dylib and libGLESv2.dylib)
# and its headers ($ANGLE_INCLUDE); meson, ninja and pkg-config (Homebrew);
# and Python's PyYAML. MoltenVK's first build takes about 15 minutes.
#
# Upstream only: main commits that are merged, never open merge requests.
set -euo pipefail

EPOXY_VERSION=1.5.10
EPOXY_SHA256=a7ced37f4102b745ac86d6a70a9da399cc139ff168ba6b8002b4d8d43c900c15
# main, 2026-11-23: macOS Venus, Metal memory sharing (!1685), the thread
# render-server mode (!1626) and the shm-based memory export rework are in.
VIRGL_COMMIT=8d49ed66381342722a3ef49b05cbf34b826cdf21
# main, 2026-10-13: after pull request 2834 (host pointer imports), which
# virglrenderer's Metal memory sharing needs. Not in 1.4.2.
MOLTENVK_COMMIT=5189f8de86ec365860f63bf1da736815cfaea5cd

REPO="$(cd "$(dirname "$0")/.." && pwd)"
DEPS="$REPO/.deps"
SRC="$DEPS/src"
WORK="$DEPS/venus-mac-build"
ANGLE_OUT="${ANGLE_OUT:-$HOME/Repos/angle/out/mac-arm64}"
ANGLE_INCLUDE="${ANGLE_INCLUDE:-$HOME/Repos/angle/include}"
DEST="${DEST:-$HOME/Repos/crate-gpu-venus}"
# The cursor patch isn't needed on main: upstream fixed the same bug
# (4e19e999, "fix cases of wrong cursor orientation").
VIRGL_PATCHES=("$REPO"/Scripts/patches/virglrenderer-angle-integer-attribs.patch
               "$REPO"/Scripts/patches/virglrenderer-border-clamp.patch
               "$REPO"/Scripts/patches/virglrenderer-apple-socket-hup.patch
               "$REPO"/Scripts/patches/virglrenderer-null-ctx0.patch
               "$REPO"/Scripts/patches/virglrenderer-apple-keep-passed-socket.patch
               "$REPO"/Scripts/patches/virglrenderer-vulkan-driver-path.patch
               "$REPO"/Scripts/patches/virglrenderer-image-host-import.patch
               "$REPO"/Scripts/patches/virglrenderer-metal-share.patch)
# The patches' own hash too, so changing one rebuilds.
PATCH_HASH="$(cat "${VIRGL_PATCHES[@]}" "$REPO"/Scripts/patches/libepoxy-*-angle.patch | shasum | cut -c1-8)"
STAMP="libepoxy $EPOXY_VERSION, virglrenderer ${VIRGL_COMMIT:0:12}, MoltenVK ${MOLTENVK_COMMIT:0:12}, ${#VIRGL_PATCHES[@]} patches ($PATCH_HASH)"

if [ "$(cat "$DEST/version" 2>/dev/null)" = "$STAMP" ]; then
    echo "$STAMP already in $DEST"
    exit 0
fi
for f in "$ANGLE_OUT/libEGL.dylib" "$ANGLE_OUT/libGLESv2.dylib" "$ANGLE_INCLUDE/EGL/egl.h"; do
    [ -e "$f" ] || { echo "no $f: build ANGLE for the Mac first" >&2; exit 1; }
done
python3 -c 'import yaml' 2>/dev/null || { echo "virglrenderer's build needs PyYAML: python3 -m pip install pyyaml" >&2; exit 1; }

# A clone of $1 in $SRC/$2 at commit $3.
checkout() {
    local url="$1" dir="$SRC/$2" commit="$3"
    [ -d "$dir/.git" ] || git clone --quiet "$url" "$dir"
    git -C "$dir" cat-file -e "$commit^{commit}" 2>/dev/null || git -C "$dir" fetch --quiet origin
    git -C "$dir" checkout --quiet --detach "$commit"
}
fetch() {  # url file sha256
    [ -f "$SRC/$2" ] || curl --fail --location --silent --show-error --output "$SRC/$2" "$1"
    echo "$3  $SRC/$2" | shasum -a 256 --check --quiet
}
mkdir -p "$SRC"
fetch "https://github.com/anholt/libepoxy/archive/refs/tags/$EPOXY_VERSION.tar.gz" \
      "libepoxy-$EPOXY_VERSION.tar.gz" "$EPOXY_SHA256"
checkout https://gitlab.freedesktop.org/virgl/virglrenderer.git virglrenderer-main "$VIRGL_COMMIT"
checkout https://github.com/KhronosGroup/MoltenVK.git MoltenVK-main "$MOLTENVK_COMMIT"

# Each build step runs quietly and shows its output only when it fails.
mkdir -p "$WORK"
quietly() {
    "$@" > "$WORK/step.log" 2>&1 || { cat "$WORK/step.log" >&2; return 1; }
}

MVK="$SRC/MoltenVK-main"
MVK_DYLIB="$MVK/Package/Release/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib"
if [ "$(cat "$MVK/crate-built" 2>/dev/null)" != "$MOLTENVK_COMMIT" ] || [ ! -f "$MVK_DYLIB" ]; then
    echo "==> MoltenVK ${MOLTENVK_COMMIT:0:12}"
    # Not --parallel-build: that kills its whole process group on exit, this
    # script with it.
    (cd "$MVK" && quietly ./fetchDependencies --macos && quietly make macos)
    [ -f "$MVK_DYLIB" ] || { echo "no $MVK_DYLIB" >&2; exit 1; }
    echo "$MOLTENVK_COMMIT" > "$MVK/crate-built"
fi

rm -rf "$WORK/libepoxy-$EPOXY_VERSION" "$WORK/virglrenderer" "$WORK/epoxy" "$WORK/virgl" "$WORK/prefix"
tar -xf "$SRC/libepoxy-$EPOXY_VERSION.tar.gz" -C "$WORK"
patch --quiet --forward --batch -p1 -d "$WORK/libepoxy-$EPOXY_VERSION" < "$REPO/Scripts/patches/libepoxy-ios-angle.patch"
patch --quiet --forward --batch -p1 -d "$WORK/libepoxy-$EPOXY_VERSION" < "$REPO/Scripts/patches/libepoxy-mac-angle.patch"
mkdir -p "$WORK/virglrenderer"
git -C "$SRC/virglrenderer-main" archive "$VIRGL_COMMIT" | tar -x -C "$WORK/virglrenderer"
# Venus's protocol headers come from a meson subproject, fetched by its wrap.
for p in "${VIRGL_PATCHES[@]}"; do
    patch --quiet --forward --batch -p1 -d "$WORK/virglrenderer" < "$p"
done

prefix="$WORK/prefix"
mkdir -p "$prefix/lib/pkgconfig"
# Only what this build installs: never Homebrew's libepoxy.
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
export PKG_CONFIG_PATH=""

echo "==> libepoxy $EPOXY_VERSION"
quietly meson setup "$WORK/epoxy" "$WORK/libepoxy-$EPOXY_VERSION" \
    --prefix "$prefix" --buildtype release --default-library shared \
    -Dc_args="-I$ANGLE_INCLUDE" \
    -Degl=yes -Dglx=no -Dx11=false -Dtests=false -Ddocs=false
quietly meson compile -C "$WORK/epoxy"
quietly meson install -C "$WORK/epoxy"

echo "==> virglrenderer ${VIRGL_COMMIT:0:12}, with Venus"
# check-gl-errors off, as in Scripts/build-virgl.sh. The render server runs
# as a thread and so do its workers, as an iOS app needs: the harness tests
# the way the phone runs.
quietly meson setup "$WORK/virgl" "$WORK/virglrenderer" \
    --prefix "$prefix" --buildtype release --default-library shared \
    -Dc_args="-I$ANGLE_INCLUDE" -Dobjc_args="-I$ANGLE_INCLUDE" \
    -Dplatforms=egl -Dvenus=true -Drender-server-mode=thread -Drender-server-worker=thread \
    -Dvideo=false -Dtests=false -Dfuzzer=false -Dtracing=none -Dcheck-gl-errors=false
quietly meson compile -C "$WORK/virgl"
quietly meson install -C "$WORK/virgl"

rm -rf "$DEST"
mkdir -p "$DEST/lib" "$DEST/include"
cp "$prefix/lib/libvirglrenderer.1.dylib" "$prefix/lib/libepoxy.0.dylib" "$DEST/lib/"
cp "$ANGLE_OUT/libEGL.dylib" "$ANGLE_OUT/libGLESv2.dylib" "$MVK_DYLIB" "$DEST/lib/"
cp -R "$prefix/include/virgl" "$DEST/include/"
# Found through DYLD_LIBRARY_PATH or an rpath, never by an absolute path.
for lib in "$DEST"/lib/*.dylib; do
    install_name_tool -id "@rpath/$(basename "$lib")" "$lib" 2>/dev/null
done
install_name_tool -change "$prefix/lib/libepoxy.0.dylib" @rpath/libepoxy.0.dylib "$DEST/lib/libvirglrenderer.1.dylib"
install_name_tool -add_rpath @loader_path "$DEST/lib/libvirglrenderer.1.dylib"
for lib in "$DEST"/lib/*.dylib; do
    codesign --force --sign - "$lib" 2>/dev/null
done
echo "$STAMP" > "$DEST/version"
echo "$STAMP in $DEST"
