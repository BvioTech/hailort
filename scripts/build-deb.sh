#!/usr/bin/env bash
# Build HailoRT .deb packages using dpkg-deb.
#
# Produces in ./dist/:
#   libhailort4_<ver>_arm64.deb       – runtime shared library
#   libhailort-dev_<ver>_arm64.deb    – headers + cmake config
#   hailortcli_<ver>_arm64.deb        – command-line tool
#   hailort-service_<ver>_arm64.deb   – hailort_service daemon
#
# Requirements: cmake (>=3.5), build-essential, git
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARCH=arm64
MA=aarch64-linux-gnu
BUILD="$REPO_ROOT/build"
STAGE="$BUILD/stage"
DIST="$REPO_ROOT/dist"

# Read version from cmake source (single source of truth)
_cmake="$REPO_ROOT/hailort/libhailort/CMakeLists.txt"
MAJOR=$(grep -m1 'set(HAILORT_MAJOR_VERSION' "$_cmake" | grep -oP '\d+')
MINOR=$(grep -m1 'set(HAILORT_MINOR_VERSION' "$_cmake" | grep -oP '\d+')
REV=$(grep -m1   'set(HAILORT_REVISION_VERSION' "$_cmake" | grep -oP '\d+')
VERSION="$MAJOR.$MINOR.$REV"

echo "=== Building HailoRT $VERSION for Debian 12 $ARCH ==="

rm -rf "$BUILD" "$DIST"
mkdir -p "$BUILD/cmake" "$DIST"

# ── Configure ──────────────────────────────────────────────────────────────
cmake -S "$REPO_ROOT" -B "$BUILD/cmake" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr \
    -DCMAKE_INSTALL_LIBDIR="lib/$MA" \
    -DCMAKE_INSTALL_SYSCONFDIR=/etc \
    -DHAILO_BUILD_SERVICE=ON

# ── Build ──────────────────────────────────────────────────────────────────
cmake --build "$BUILD/cmake" -j"$(nproc)"

# ── Stage all targets ──────────────────────────────────────────────────────
DESTDIR="$STAGE" cmake --install "$BUILD/cmake"

# Fix ExecStart path in the staged service unit (upstream defaults to /usr/local/bin)
sed -i 's|/usr/local/bin/hailort_service|/usr/bin/hailort_service|g' \
    "$STAGE/usr/lib/systemd/system/hailort.service"

# ── Helper ────────────────────────────────────────────────────────────────
_mkpkg() {
    local name="$1"
    local dir="$BUILD/${name}_${VERSION}_${ARCH}"
    rm -rf "$dir"
    mkdir -p "$dir/DEBIAN"
    echo "$dir"
}

_control() {
    local dir="$1" pkg="$2" section="$3" depends="$4" desc="$5"
    cat >"$dir/DEBIAN/control" <<EOF
Package: $pkg
Version: $VERSION
Architecture: $ARCH
Maintainer: doctor <doctor@bvio.ai>
Section: $section
Priority: optional
Depends: $depends
Description: $desc
EOF
}

# ── Package: libhailort4 ───────────────────────────────────────────────────
PKG_LIB4=$(_mkpkg libhailort4)
mkdir -p "$PKG_LIB4/usr/lib/$MA"

# Versioned real file + soname symlink (libhailort.so.4 and libhailort.so.4.23.0)
for f in "$STAGE/usr/lib/$MA"/libhailort.so.*; do
    cp -aP "$f" "$PKG_LIB4/usr/lib/$MA/"
done

_control "$PKG_LIB4" libhailort4 libs \
    "libc6, libstdc++6, libgcc-s1, libatomic1" \
    "HailoRT runtime library for Hailo-8 neural processor"

cp "$REPO_ROOT/debian/libhailort4.postinst" "$PKG_LIB4/DEBIAN/postinst"
cp "$REPO_ROOT/debian/libhailort4.postrm"   "$PKG_LIB4/DEBIAN/postrm"
chmod 755 "$PKG_LIB4/DEBIAN/postinst" "$PKG_LIB4/DEBIAN/postrm"

# ── Package: libhailort-dev ───────────────────────────────────────────────
PKG_DEV=$(_mkpkg libhailort-dev)
mkdir -p "$PKG_DEV/usr/lib/$MA/cmake"
mkdir -p "$PKG_DEV/usr/include"

# Unversioned .so symlink (linker stub)
cp -aP "$STAGE/usr/lib/$MA/libhailort.so"         "$PKG_DEV/usr/lib/$MA/"
# Headers
cp -a  "$STAGE/usr/include/hailo"                  "$PKG_DEV/usr/include/"
# CMake config
cp -a  "$STAGE/usr/lib/$MA/cmake/HailoRT"          "$PKG_DEV/usr/lib/$MA/cmake/"

_control "$PKG_DEV" libhailort-dev libdevel \
    "libhailort4 (= $VERSION)" \
    "HailoRT development files (headers and cmake config)"

# ── Package: hailortcli ───────────────────────────────────────────────────
PKG_CLI=$(_mkpkg hailortcli)
mkdir -p "$PKG_CLI/usr/bin"

cp "$STAGE/usr/bin/hailortcli" "$PKG_CLI/usr/bin/"

if [ -d "$STAGE/usr/share/bash-completion" ]; then
    mkdir -p "$PKG_CLI/usr/share"
    cp -a "$STAGE/usr/share/bash-completion" "$PKG_CLI/usr/share/"
fi

_control "$PKG_CLI" hailortcli utils \
    "libhailort4 (= $VERSION)" \
    "HailoRT command-line utility for Hailo-8 neural processor"

# ── Package: hailort-service ──────────────────────────────────────────────
PKG_SVC=$(_mkpkg hailort-service)
mkdir -p "$PKG_SVC/usr/bin"
mkdir -p "$PKG_SVC/usr/lib/systemd/system"
mkdir -p "$PKG_SVC/usr/lib/tmpfiles.d"
mkdir -p "$PKG_SVC/etc/default"

cp "$STAGE/usr/bin/hailort_service"                             "$PKG_SVC/usr/bin/"
cp "$STAGE/usr/lib/systemd/system/hailort.service"             "$PKG_SVC/usr/lib/systemd/system/"
cp "$STAGE/etc/default/hailort_service"                        "$PKG_SVC/etc/default/"

# tmpfiles.d: create /run/hailo on boot (for the PID file)
cat >"$PKG_SVC/usr/lib/tmpfiles.d/hailort.conf" <<'EOF'
d /run/hailo 0755 root root -
EOF

_control "$PKG_SVC" hailort-service admin \
    "libhailort4 (= $VERSION)" \
    "HailoRT multi-process service daemon for Hailo-8 neural processor"

cp "$REPO_ROOT/debian/hailort-service.postinst" "$PKG_SVC/DEBIAN/postinst"
cp "$REPO_ROOT/debian/hailort-service.prerm"    "$PKG_SVC/DEBIAN/prerm"
cp "$REPO_ROOT/debian/hailort-service.postrm"   "$PKG_SVC/DEBIAN/postrm"
chmod 755 "$PKG_SVC/DEBIAN/postinst" "$PKG_SVC/DEBIAN/prerm" "$PKG_SVC/DEBIAN/postrm"

# ── Build .deb files ──────────────────────────────────────────────────────
for pkg in "$PKG_LIB4" "$PKG_DEV" "$PKG_CLI" "$PKG_SVC"; do
    name=$(basename "$pkg")
    dpkg-deb --build --root-owner-group "$pkg" "$DIST/${name}.deb"
    echo "Built: $DIST/${name}.deb  ($(du -sh "$DIST/${name}.deb" | cut -f1))"
done

echo ""
echo "=== Done: $(ls "$DIST"/*.deb | wc -l) packages ==="
ls -lh "$DIST"/*.deb
