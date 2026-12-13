#!/usr/bin/env bash
# ubuntu_desktop preset deb builder: SENSORS, from source, automatically.
#
# Called by ../../build.sh (DEB_OUT=WORK/debs) before the rootfs stages.
# Replays the sensor package build inside a one-shot stock ubuntu:26.04
# arm64 container:
#   1. verify the pinned inputs (upstream/ + foreign/ SHA256SUMS)
#   2. install build deps incl. the pinned foreign debs (libssc, fastrpc)
#   3. dpkg-buildpackage iceland-sensors (native arm64)
#   4. dpkg-source -x the pinned iio-sensor-proxy .dsc, apply the
#      SSC patch series, the single-line Build-Depends rewrite, compat 13
#      and the overlay changelog, build
#   5. collect iceland-sensors_*.deb + iio-sensor-proxy_*iceland*.deb and
#      the runtime foreign debs into DEB_OUT
#
# Sources live IN THIS REPO at ../../sensor-pkgs/ — fully self-contained.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEB_OUT="${DEB_OUT:?set by build.sh}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SENSOR_SRC="${HERE}/../../sensor-pkgs"
BASE="${BASE_IMAGE:-docker.io/library/ubuntu:26.04}"

log() { printf '[sensors-build] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

command -v podman >/dev/null 2>&1 || die "podman not found"
[ -d "${SENSOR_SRC}/iceland-sensors" ] || die "sensor sources not found at ${SENSOR_SRC}"
[ -f "${SENSOR_SRC}/iio-sensor-proxy-overlay/0001-ssc-claim-race.patch" ] || die "ssc patch missing"
[ -f "${SENSOR_SRC}/upstream/SHA256SUMS" ] || die "upstream pins missing"
[ -f "${SENSOR_SRC}/foreign/SHA256SUMS" ] || die "foreign pins missing"

# pin verification happens on the host: the container only ever sees the
# exact files that passed the sums
( cd "${SENSOR_SRC}/upstream" && sha256sum -c SHA256SUMS >/dev/null ) || die "upstream pin mismatch"
( cd "${SENSOR_SRC}/foreign" && sha256sum -c SHA256SUMS >/dev/null ) || die "foreign pin mismatch"
log "pins verified (upstream + foreign)"
SENSORS_VERSION=$(dpkg-parsechangelog -l "${SENSOR_SRC}/iceland-sensors/debian/changelog" -SVersion)
ISP_VERSION=$(dpkg-parsechangelog -l "${SENSOR_SRC}/iio-sensor-proxy-overlay/changelog" -SVersion)

STAGE="$(dirname "${DEB_OUT}")/sensors-build/staging"
CACHE="$(dirname "${DEB_OUT}")/sensors-build/apt-cache"
ISP_STAGE_SRC="$(dirname "${DEB_OUT}")/sensors-build/isp-src"
mkdir -p "${STAGE}" "${CACHE}/archives/partial" "${CACHE}/lists/partial" "${DEB_OUT}"

# Unpack iio-sensor-proxy .dsc on the host so guest tar never has to run
# under qemu-user when building on x86_64 hosts.
rm -rf "${ISP_STAGE_SRC}"
dpkg-source -x "${SENSOR_SRC}/upstream/iio-sensor-proxy_3.9-1.dsc" "${ISP_STAGE_SRC}" >/dev/null

log "building in a one-shot stock ${BASE} (linux/arm64) container"
# MIRROR=... (e.g. the TUNA ubuntu-ports mirror) also speeds up the build
# dependency download inside the container
EXTRA_ENV=()
if [ -n "${MIRROR:-}" ]; then
    EXTRA_ENV=(-e "MIRROR=${MIRROR}")
fi
podman run --rm \
    --security-opt seccomp=unconfined \
    --platform linux/arm64 \
    "${EXTRA_ENV[@]}" \
    -v "${SENSOR_SRC}:/src:ro" \
    -v "${ISP_STAGE_SRC}:/isp-src:ro" \
    -v "${STAGE}:/stage" \
    -v "${CACHE}/archives:/var/cache/apt/archives" \
    -v "${CACHE}/lists:/var/lib/apt/lists" \
    --entrypoint /bin/bash \
    "${BASE}" -euo pipefail -c '
# ---- inside the one-shot arm64 container -----------------------------------
[ "$(uname -m)" = aarch64 ] || { echo "not aarch64" >&2; exit 1; }
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
B=/src; S=/stage

if [ -n "${MIRROR:-}" ]; then
    printf "deb %s resolute main restricted universe multiverse\n" "${MIRROR}" \
        > /etc/apt/sources.list
fi

apt-get update
apt-get install -y --no-install-recommends build-essential fakeroot \
    debhelper dpkg-dev meson ninja-build pkg-config libglib2.0-dev \
    libgudev-1.0-dev libpolkit-gobject-1-dev libudev-dev systemd-dev \
    /src/foreign/libssc-dev_*_arm64.deb /src/foreign/gir1.2-ssc-2_*_arm64.deb \
    /src/foreign/libssc2_*_arm64.deb /src/foreign/libssc-bin_*_arm64.deb \
    /src/foreign/fastrpc-support_*_arm64.deb \
    /src/foreign/libfastrpc1_*_arm64.deb >/dev/null

# Wrap dpkg-deb --build inside the emulated container: guest tar stat fails
# under qemu-user ("Cannot stat: Function not implemented"), just like in
# fastcharge/build.sh. Non-build calls pass through to /usr/bin/dpkg-deb.
rm -rf "${S}/deb-trees"
mkdir -p "${S}/deb-trees"
cat > /usr/local/bin/dpkg-deb <<\SHIM
#!/bin/sh
set -e
is_build=0
for a in "$@"; do
    case "$a" in -b|--build) is_build=1 ;; esac
done
if [ "$is_build" -eq 0 ]; then
    exec /usr/bin/dpkg-deb "$@"
fi
p1=""; p2=""
for a in "$@"; do
    case "$a" in
        -*) continue ;;
        *) p1="$p2"; p2="$a" ;;
    esac
done
[ -n "$p1" ] && [ -n "$p2" ] || exec /usr/bin/dpkg-deb "$@"
if [ -d "$p2" ]; then
    pkg=$(awk -F": " "/^Package:/{print \$2; exit}" "$p1/DEBIAN/control")
    ver=$(awk -F": " "/^Version:/{print \$2; exit}" "$p1/DEBIAN/control")
    arch=$(awk -F": " "/^Architecture:/{print \$2; exit}" "$p1/DEBIAN/control")
    ver=${ver#*:}
    out_base="${pkg}_${ver}_${arch}.deb"
    out_path="${p2%/}/${out_base}"
else
    out_base=$(basename "$p2")
    out_path="$p2"
fi
rm -rf "/stage/deb-trees/${out_base}"
cp -a "$p1" "/stage/deb-trees/${out_base}"
touch "$out_path"
SHIM
chmod +x /usr/local/bin/dpkg-deb

echo "== build iceland-sensors (native arm64)"
rm -rf /tmp/iceland-sensors
cp -a "${B}/iceland-sensors" /tmp/iceland-sensors
cd /tmp/iceland-sensors
dpkg-buildpackage -us -uc -b
mv /tmp/iceland-sensors_*_all.deb "${S}/"

echo "== unpack + patch + build iio-sensor-proxy with SSC lifecycle fixes"
cd /tmp
rm -rf isp
cp -a /isp-src isp
mkdir -p isp/debian/patches
touch isp/debian/patches/series
while IFS= read -r patch; do
    [ -n "$patch" ] || continue
    cp "${B}/iio-sensor-proxy-overlay/$patch" isp/debian/patches/
    grep -qxF "$patch" isp/debian/patches/series \
        || echo "$patch" >> isp/debian/patches/series
done < "${B}/iio-sensor-proxy-overlay/series"
# relax Debian pins for an Ubuntu 26.04 native build; single-line stanza
# without build profiles (multiline trips dpkg-checkbuilddeps here)
python3 - <<PY
import re
p = "isp/debian/control"
s = open(p).read()
new = ("Build-Depends: debhelper (>= 13), libgudev-1.0-dev, meson, "
       "ninja-build, pkg-config, libglib2.0-dev, libpolkit-gobject-1-dev, "
       "libssc-dev (>= 0.4.0)")
s = re.sub(r"Build-Depends:.*?(?=\n\S)", new, s, count=1, flags=re.S)
open(p, "w").write(s)
PY
echo 13 > isp/debian/compat
cat "${B}/iio-sensor-proxy-overlay/changelog" isp/debian/changelog > /tmp/isp-changelog
mv /tmp/isp-changelog isp/debian/changelog
cd isp
dpkg-checkbuilddeps
dpkg-buildpackage -us -uc -b > "${S}/iio-sensor-proxy-build.log" 2>&1 || {
    tail -100 "${S}/iio-sensor-proxy-build.log"
    exit 1
}
mkdir -p "${S}/debug"
mv /tmp/iio-sensor-proxy-dbgsym_*_arm64.ddeb "${S}/debug/"
mv /tmp/iio-sensor-proxy_*_arm64.deb "${S}/"
echo "== container build done"
'

log "packing staged sensor debs with host dpkg-deb"
for tree in "${STAGE}/deb-trees/"*.deb; do
    [ -d "$tree" ] || continue
    name="$(basename "$tree")"
    rm -f "${STAGE}/${name}"
    dpkg-deb --root-owner-group --build "$tree" "${STAGE}/${name}"
done

# runtime deb set: the two freshly built ones + the pinned foreign runtime
# debs (libssc-dev / gir are build-time only and stay out of the image)
rm -f "${DEB_OUT}"/iceland-sensors_*.deb "${DEB_OUT}"/iio-sensor-proxy_*iceland*.deb \
      "${DEB_OUT}"/libssc2_* "${DEB_OUT}"/libssc-bin_* "${DEB_OUT}"/fastrpc-support_* "${DEB_OUT}"/libfastrpc1_*
cp -f "${STAGE}/iceland-sensors_${SENSORS_VERSION}_all.deb" \
      "${STAGE}/iio-sensor-proxy_${ISP_VERSION}_arm64.deb" "${DEB_OUT}/"
cp -f "${SENSOR_SRC}"/foreign/libssc2_*_arm64.deb "${SENSOR_SRC}"/foreign/libssc-bin_*_arm64.deb \
      "${SENSOR_SRC}"/foreign/fastrpc-support_*_arm64.deb "${SENSOR_SRC}"/foreign/libfastrpc1_*_arm64.deb \
      "${DEB_OUT}/"
( cd "${DEB_OUT}" && sha256sum iceland-sensors_*.deb iio-sensor-proxy_*iceland*.deb \
    libssc2_* libssc-bin_* fastrpc-support_* libfastrpc1_* | tee sensors-debs.SHA256SUMS )
log "done: $(ls "${DEB_OUT}" | grep -cE "iceland-sensors_|iio-sensor-proxy_|libssc|fastrpc") debs in ${DEB_OUT}"
