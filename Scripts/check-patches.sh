#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Check that the GPU stack's patches still apply, in order, to the upstream
# commits the build scripts pin: virglrenderer's and libepoxy's
# (build-virgl.sh) and KosmicKrisp's (build-kk.sh, and build-kk-mac.sh's for
# the Mac harness). The pins and the patch lists are read from those scripts,
# so bumping a pin is checked as it is. Fails, naming the patch, when one
# doesn't apply. Needs git, curl and patch; runs on Linux too, so the patches
# workflow can run it on every change without a Mac.
#
#     ./Scripts/check-patches.sh
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# A variable a build script sets: NAME=value or NAME="value".
pin() {
    sed -n "s/^$2=\"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" "$REPO/Scripts/$1" | head -1
}

# The patches a build script's PATCHES array lists, in its order.
patches_of() {
    sed -n '/^PATCHES=(/,/)/p' "$REPO/Scripts/$1" \
        | grep -o 'patches/[A-Za-z0-9._-]*\.patch' | sed "s#^#$REPO/Scripts/#"
}

# The tree at a commit, without the history: hosts that allow fetching a
# commit by its id do it in one small fetch.
checkout() {  # url commit dir
    git init --quiet "$3"
    git -C "$3" fetch --quiet --depth 1 "$1" "$2"
    git -C "$3" -c advice.detachedHead=false checkout --quiet FETCH_HEAD
}

failed=0
apply() {  # what dir patch...
    local what="$1" dir="$2"
    shift 2
    for p in "$@"; do
        if patch --quiet --forward --batch -p1 -d "$dir" < "$p" > "$WORK/patch.log" 2>&1; then
            echo "ok    $what: $(basename "$p")"
        else
            echo "FAILS $what: $(basename "$p")"
            sed 's/^/      /' "$WORK/patch.log"
            failed=1
            return
        fi
    done
}

virgl_commit="$(pin build-virgl.sh VIRGL_COMMIT)"
echo "virglrenderer ${virgl_commit:0:12}"
checkout https://gitlab.freedesktop.org/virgl/virglrenderer.git "$virgl_commit" "$WORK/virglrenderer"
virgl_patches=()
while IFS= read -r p; do virgl_patches+=("$p"); done < <(patches_of build-virgl.sh)
apply virglrenderer "$WORK/virglrenderer" "${virgl_patches[@]}"

epoxy="$(pin build-virgl.sh EPOXY_VERSION)"
echo "libepoxy $epoxy"
curl --fail --location --silent --show-error --output "$WORK/epoxy.tar.gz" \
    "https://github.com/anholt/libepoxy/archive/refs/tags/$epoxy.tar.gz"
echo "$(pin build-virgl.sh EPOXY_SHA256)  $WORK/epoxy.tar.gz" | shasum -a 256 --check --quiet
tar -xzf "$WORK/epoxy.tar.gz" -C "$WORK"
apply libepoxy "$WORK/libepoxy-$epoxy" "$REPO/Scripts/patches/libepoxy-ios-angle.patch"

mesa_commit="$(pin build-kk.sh MESA_COMMIT)"
[ "$(pin build-kk-mac.sh MESA_COMMIT)" = "$mesa_commit" ] \
    || { echo "build-kk.sh and build-kk-mac.sh pin different Mesa commits"; exit 1; }
echo "Mesa ${mesa_commit:0:12}"
checkout https://gitlab.freedesktop.org/mesa/mesa.git "$mesa_commit" "$WORK/mesa"
git -C "$WORK/mesa" worktree add --quiet --detach "$WORK/mesa-mac" HEAD
kk_patches=()
while IFS= read -r p; do kk_patches+=("$p"); done < <(patches_of build-kk.sh)
apply "KosmicKrisp (iOS)" "$WORK/mesa" "${kk_patches[@]}"
kk_mac_patches=()
while IFS= read -r p; do kk_mac_patches+=("$p"); done < <(patches_of build-kk-mac.sh)
apply "KosmicKrisp (Mac)" "$WORK/mesa-mac" "${kk_mac_patches[@]}"

[ "$failed" = 0 ] || { echo "A patch no longer applies: rebase it on the pinned commit."; exit 1; }
echo "Every patch applies."
