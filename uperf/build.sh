#!/usr/bin/env bash
# Build the pinned full uperf-linux port in the Ubuntu ARM64 container.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
OUT=${DEB_OUT:-${1:-$HERE/../../../build/userspace/debs}}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
WORK=${UPERF_BUILD_DIR:-$(dirname "$OUT")/uperf-build}
mkdir -p "$WORK"
WORK=$(cd "$WORK" && pwd)
VERSION=$(sed -n 's/^Version: //p' "$HERE/packaging/control")
(cd "$HERE/upstream" && sha256sum -c SHA256SUMS)
rm -rf "$WORK/source" "$WORK/build" "$WORK/pkg"
mkdir -p "$WORK/source" "$WORK/pkg"
rm -rf "$WORK/ppd-source" "$WORK/ppd-build"
mkdir -p "$WORK/ppd-source"
(cd "$HERE/ppd" && sha256sum -c SHA256SUMS)
tar -xjf "$HERE/ppd/power-profiles-daemon-0.30.tar.bz2" --strip-components=1 -C "$WORK/ppd-source"
patch --batch --fuzz=0 -d "$WORK/ppd-source" -p1 < "$HERE/ppd/0001-uperf-backend.patch"
tar -xzf "$HERE/upstream/uperf-linux-0.1.2.tar.gz" --strip-components=1 -C "$WORK/source"
for patch_file in "$HERE"/patches/*.patch; do
    patch --batch --fuzz=0 -d "$WORK/source" -p1 < "$patch_file"
done
cp "$HERE/config/iceland.json" "$WORK/source/config/iceland.json"
podman run --rm --platform linux/arm64 \
    -v "$WORK:/work" -v "$HERE:/port:ro" \
    --entrypoint /bin/bash "${BASE_IMAGE:-docker.io/library/ubuntu:26.04}" \
    -euo pipefail -c '
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
apt-get update
apt-get install -y --no-install-recommends build-essential cmake ninja-build \
    pkg-config libjson-c-dev libglib2.0-dev libsystemd-dev libdbus-1-dev \
    libpolkit-gobject-1-dev libgtk-4-dev libadwaita-1-dev dpkg-dev \
    meson libgudev-1.0-dev libupower-glib-dev libxml2-utils dbus-daemon \
    python3-dbusmock python3-gi systemd-dev
meson setup /work/ppd-build /work/ppd-source --prefix=/usr --libexecdir=libexec \
    -Dtests=false -Dpylint=disabled -Dmanpage=disabled -Dbashcomp=disabled
meson compile -C /work/ppd-build
cmake -S /work/source -B /work/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr -DBUILD_GUI=ON -DBUILD_TESTS=ON \
    -DUPERF_DEVICE_CONFIG=/work/source/config/iceland.json
cmake --build /work/build --parallel 4
ctest --test-dir /work/build --output-on-failure
/work/build/test_config_file /work/source/config/iceland.json
# Test the real PPD backend and real uperf D-Bus implementation on a private bus.
mkdir -p /usr/share/uperf-linux /var/lib/power-profiles-daemon
touch /usr/share/uperf-linux/system-profiles
python3 /work/source/tests/test_system_profiles.py /work/ppd-build/src/power-profiles-daemon /work/build/system_profile_backend
DESTDIR=/work/pkg cmake --install /work/build --strip
install -Dm755 /work/ppd-build/src/power-profiles-daemon /work/pkg/usr/libexec/uperf-power-profiles-daemon
strip /work/pkg/usr/libexec/uperf-power-profiles-daemon
install -Dm644 /port/ppd/50-uperf.conf /work/pkg/usr/lib/systemd/system/power-profiles-daemon.service.d/50-uperf.conf
install -Dm644 /port/ppd/ORIGIN /work/pkg/usr/share/doc/uperf-linux/PPD-ORIGIN
install -Dm644 /work/ppd-source/COPYING /work/pkg/usr/share/doc/uperf-linux/PPD-COPYING
touch /work/pkg/usr/share/uperf-linux/system-profiles
mkdir -p /work/pkg/DEBIAN /work/pkg/usr/share/doc/uperf-linux
cp /port/packaging/control /work/pkg/DEBIAN/control
cp /work/source/packaging/debian/{postinst,prerm,postrm,conffiles} /work/pkg/DEBIAN/
chmod 0755 /work/pkg/DEBIAN/{postinst,prerm,postrm}
cp /work/source/LICENSE /work/pkg/usr/share/doc/uperf-linux/copyright
cp /port/upstream/REVISION /port/README.md /port/STOCK-POLICY.md \
    /port/stock-policy-reference.json /work/pkg/usr/share/doc/uperf-linux/
cd /work/build
mkdir -p debian
printf "Source: uperf-linux\nSection: utils\nPriority: optional\nMaintainer: Iceland mainline <dev@localhost>\n\n" > debian/control
cat /port/packaging/control >> debian/control
deps=$(dpkg-shlibdeps -O -e/work/pkg/usr/bin/uperf-linux \
    -e/work/pkg/usr/bin/uperfctl -e/work/pkg/usr/bin/uperf-wizard \
    -e/work/pkg/usr/bin/uperf-gui -e/work/pkg/usr/libexec/uperf-power-profiles-daemon | sed -n "s/^shlibs:Depends=//p")
test -n "$deps"
printf "Depends: %s, polkitd, systemd, power-profiles-daemon (>= 0.30)\n" "$deps" >> /work/pkg/DEBIAN/control
'
dpkg-deb --root-owner-group --build "$WORK/pkg" "$WORK/uperf-linux_${VERSION}_arm64.deb"
cp "$WORK/uperf-linux_${VERSION}_arm64.deb" "$OUT/"
printf 'Built %s/uperf-linux_%s_arm64.deb\n' "$OUT" "$VERSION"
