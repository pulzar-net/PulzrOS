#!/usr/bin/env bash
#
# Build an OpenWrt release's ImageBuilder for a device on a source-only target,
# with a newer kernel than the release has for it.
#
#   scripts/device-imagebuilder-graft.sh <board> <out-dir>
#
# scripts/device-imagebuilder.sh comes here for a board whose openwrt/ has a
# graft. That one adds a device to a target the release builds, and takes
# every kmod from downloads.openwrt.org. That does not work for the
# GL-SFT1200, for two reasons:
#
#   * siflower/sf19a2890 is source-only. The release publishes no ImageBuilder,
#     no config.buildinfo and no kmods for it, only the userland feeds for its
#     architecture (mipsel_24kc_24kf).
#   * The GL-SFT1200's switch, a MaxLinear GSW150, needs the lantiq_gswip
#     GSW1xx series from Linux 7.x, backported to OpenWrt main's 6.18 by the
#     GL-SFT1200 upstream work. The release's siflower target is 6.12.
#
# So the tree is the release tag, with the kernel side (target/linux/siflower,
# the generic 6.18 patches and config, and the kernel packages) grafted from
# the pinned commits in boards/<maker>/<board>/openwrt/graft. Userland is the release's
# exactly: the ImageBuilder installs it from the release's feeds, so a
# PulzrOS image for this board runs the same ucode, netifd and fw4 as every
# other. The kernel and every kmod are built here and carried in the
# ImageBuilder's own packages/, since nothing upstream has them.
#
# boards/<maker>/<board>/openwrt/ holds the graft, and optionally a DTS and a patch
# against the grafted tree for anything the grafted target does not have. The
# board's OPENWRT_PROFILE is the device's name in the image recipe.
#
# Linux, on a case-sensitive filesystem.

set -euo pipefail

BOARD="${1:?usage: device-imagebuilder-graft.sh <board> <out-dir>}"
OUT="$(mkdir -p "${2:?usage: device-imagebuilder-graft.sh <board> <out-dir>}" && cd "$2" && pwd)"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The board's directory from its id: boards/<maker>/<folder>/ (boards/common/board-dir).
BOARD_DIR="$("${REPO_ROOT}/boards/common/board-dir" "${BOARD}")" || exit 1
DEVICE_DIR="${BOARD_DIR}/openwrt"
[ -f "${DEVICE_DIR}/openwrt.patch" ] || { echo "${BOARD_DIR#"${REPO_ROOT}/"} has no device support (openwrt/)" >&2; exit 1; }
VERSION="$(BOARDS_DIR="${REPO_ROOT}/boards" bash -c ". '${BOARD_DIR}/board.conf'; echo \"\${OPENWRT_VERSION}\"")"
TARGET="$(BOARDS_DIR="${REPO_ROOT}/boards" bash -c ". '${BOARD_DIR}/board.conf'; echo \"\${OPENWRT_TARGET}\"")"
SUBTARGET="$(BOARDS_DIR="${REPO_ROOT}/boards" bash -c ". '${BOARD_DIR}/board.conf'; echo \"\${OPENWRT_SUBTARGET}\"")"
PROFILE="$(BOARDS_DIR="${REPO_ROOT}/boards" bash -c ". '${BOARD_DIR}/board.conf'; echo \"\${OPENWRT_PROFILE}\"")"
ROOT="${REPO_ROOT}/.build/device/${BOARD}"
mkdir -p "${ROOT}"

SRC="${OPENWRT_SRC:-${ROOT}/openwrt}"
GRAFTS="${ROOT}/grafts"
REPO="https://downloads.openwrt.org/releases/${VERSION}"

log() { printf '\033[36m==>\033[0m %s\n' "$*"; }
die() { printf '\033[31merror\033[0m %s\n' "$*" >&2; exit 1; }

# OpenWrt's configure scripts refuse root without this.
[ "$(id -u)" = 0 ] && export FORCE_UNSAFE_CONFIGURE=1

if [ ! -d "${SRC}/.git" ]; then
  log "Cloning OpenWrt v${VERSION}"
  # A cache-restored dl/ recreates ${SRC} without a .git, so clone beside it.
  rm -rf "${SRC}.tmp"
  git clone --depth 1 --branch "v${VERSION}" https://github.com/openwrt/openwrt.git "${SRC}.tmp"
  [ -d "${SRC}/dl" ] && mv "${SRC}/dl" "${SRC}.tmp/dl"
  rm -rf "${SRC}"
  mv "${SRC}.tmp" "${SRC}"
fi
cd "${SRC}"
[ "$(git describe --tags --exact-match 2>/dev/null)" = "v${VERSION}" ] \
  || die "${SRC} is not a checkout of v${VERSION}"

# Back to the pristine tag, keeping dl/, the feeds and the build dirs.
git checkout -q -- .
git clean -fdq -e /package/feeds -- target package

# One sparse, shallow checkout per pinned commit, of only the paths named.
graft() {
  local url="$1" commit="$2"; shift 2
  local dir="${GRAFTS}/${commit}"
  if [ ! -d "${dir}/.git" ]; then
    rm -rf "${dir}"; mkdir -p "${dir}"
    git -C "${dir}" init -q
    git -C "${dir}" remote add origin "${url}"
    git -C "${dir}" sparse-checkout set --no-cone "${@/#//}"
    git -C "${dir}" fetch -q --depth 1 --filter=blob:none origin "${commit}"
    git -C "${dir}" checkout -q FETCH_HEAD
  fi
  local path
  for path in "$@"; do
    [ -e "${dir}/${path}" ] || die "${path} is not in ${url} at ${commit}"
    rm -rf "${path}"
    mkdir -p "$(dirname "${path}")"
    cp -R "${dir}/${path}" "${path}"
  done
}

devices=""
dir="${DEVICE_DIR}/"
device="${PROFILE}"
log "Applying ${device}"
while read -r url commit paths; do
  case "${url}" in ''|'#'*) continue ;; esac
  log "  grafting ${paths} from ${url} at ${commit:0:9}"
  # shellcheck disable=SC2086
  graft "${url}" "${commit}" ${paths}
done < "${dir}graft"
ls "${dir}"*.dts* >/dev/null 2>&1 && cp "${dir}"*.dts* "target/linux/${TARGET}/dts/"
[ -f "${dir}openwrt.patch" ] && git apply "${dir}openwrt.patch"
devices="${devices} ${device}"
[ -n "${devices// }" ] || die "no devices found"

log "Installing the release's feeds"
# Any published target's feeds.buildinfo names the same feed commits; this
# target publishes none of its own.
curl -fsSL -o feeds.conf "${REPO}/targets/ramips/mt76x8/feeds.buildinfo"
./scripts/feeds update -a >/dev/null
./scripts/feeds install -a >/dev/null
# Mosquitto from ours (sdk/packages/mosquitto), as sdk/build.sh builds it for
# every other board: the release's recipe no longer fetches (mosquitto.org
# re-rolled 2.0.23's tarball) and the release indexes rebuilt since have no
# mosquitto, which pulzr-mqtt needs; mipsel_24kc_24kf lost it 2026-12-15.
./scripts/feeds uninstall mosquitto >/dev/null
cp -r "${REPO_ROOT}/sdk/packages/mosquitto" package/pulzr-mosquitto

log "Configuring"
{
  echo "CONFIG_TARGET_${TARGET}=y"
  echo "CONFIG_TARGET_${TARGET}_${SUBTARGET}=y"
  echo "CONFIG_TARGET_MULTI_PROFILE=y"
  echo "# CONFIG_TARGET_ALL_PROFILES is not set"
  for d in ${devices}; do
    echo "CONFIG_TARGET_DEVICE_${TARGET}_${SUBTARGET}_DEVICE_${d}=y"
  done
  # Every kmod and every package built per target (dropbear among them), as
  # the release's buildbot builds them, since the ImageBuilder is their only
  # source: a target's packages are published with its kmods, and this
  # target publishes neither.
  echo "CONFIG_ALL_KMODS=y"
  echo "CONFIG_ALL_NONSHARED=y"
  # The release's version and repository, so the ImageBuilder installs the
  # release's userland and an image says which release it is. VERSIONOPT is
  # only offered with IMAGEOPT; without it defconfig drops the lot, and the
  # files come out without the version in their names, which is the name
  # PulzrOS's build.sh downloads the ImageBuilder by.
  echo "CONFIG_IMAGEOPT=y"
  echo "CONFIG_VERSIONOPT=y"
  echo "CONFIG_VERSION_FILENAMES=y"
  echo "CONFIG_VERSION_DIST=\"OpenWrt\""
  echo "CONFIG_VERSION_NUMBER=\"${VERSION}\""
  echo "CONFIG_VERSION_REPO=\"${REPO}\""
  echo "CONFIG_IB=y"
  echo "# CONFIG_IB_STANDALONE is not set"
  echo "# CONFIG_SDK is not set"
  echo "# CONFIG_MAKE_TOOLCHAIN is not set"
  # No BPF toolchain: it is LLVM, built from source for hours, and nothing
  # this ImageBuilder installs needs it. The choice is only offered with
  # DEVEL; without it the setting is dropped and LLVM is built anyway.
  echo "CONFIG_DEVEL=y"
  echo "CONFIG_BPF_TOOLCHAIN_NONE=y"
  # A RAM-only image, for a first boot from the bootloader that writes nothing.
  echo "CONFIG_TARGET_ROOTFS_INITRAMFS=y"
  # -Os. GL's U-Boot loads 3 MiB of the kernel slot, and at -O2 this kernel is
  # about 200 KB over it. The upstream series makes it this target's default
  # in config/Config-kernel.in, which the graft does not carry.
  echo "CONFIG_KERNEL_CC_OPTIMIZE_FOR_SIZE=y"
  echo "CONFIG_PACKAGE_libmosquitto-ssl=m"
  echo "CONFIG_PACKAGE_mosquitto-ssl=m"
  echo "CONFIG_PACKAGE_mosquitto-client-ssl=m"
} > .config
make defconfig >/dev/null
# busybox as every other board's: the release's configuration with the
# shell's login banner compiled out (scripts/busybox-quiet-config.sh, which
# needs the release's defaults from the defconfig above; sdk/build.sh proves
# the result differs in that line alone, and build.sh checks the image
# carries it).
sh "${REPO_ROOT}/scripts/busybox-quiet-config.sh" .config >> .config
make defconfig >/dev/null

for d in ${devices}; do
  grep -qx "CONFIG_TARGET_DEVICE_${TARGET}_${SUBTARGET}_DEVICE_${d}=y" .config \
    || die "device ${d} did not survive defconfig; is its recipe in the patch valid?"
done
grep -q '^CONFIG_LINUX_6_18=y' .config || die "the graft did not make this a 6.18 target"
grep -q '^CONFIG_VERSION_FILENAMES=y' .config || die "defconfig dropped the version options"
grep -q '^CONFIG_BUSYBOX_CONFIG_FEATURE_SH_EXTRA_QUIET=y' .config || die "defconfig dropped busybox's FEATURE_SH_EXTRA_QUIET"

log "Building the toolchain and the kernel"
make download -j8 >/dev/null
make -j"$(nproc)" tools/install toolchain/install
# Verbose and single-threaded on failure, or the log says only "target/linux
# failed to build".
make -j"$(nproc)" target/linux/compile || make -j1 V=s target/linux/compile

log "Building the kmods and the images"
# A kmod that fails to build costs nothing unless an image needs it, and then
# `make image` says which.
make -j"$(nproc)" IGNORE_ERRORS=m || make -j1 V=s IGNORE_ERRORS=m

bin="bin/targets/${TARGET}/${SUBTARGET}"

# The ImageBuilder ships with the kernel, libc and base-files in packages/,
# and a repositories file naming this target's packages and kmods on
# downloads.openwrt.org, which do not exist. Every package built for the
# target goes into packages/, and those two lines go.
ib="$(ls "${bin}"/openwrt-imagebuilder-*.tar.zst)"
ibname="$(basename "${ib}" .tar.zst)"
stage="$(mktemp -d)"
log "Adding the target's packages and kmods to the ImageBuilder"
tar --use-compress-program=unzstd -xf "${ib}" -C "${stage}"
cp "${bin}"/packages/*.apk "${stage}/${ibname}/packages/"
# And the busybox built above with its login banner compiled out. It is a
# base-feed package, so it lands in bin/packages/<arch>/base/, not with the
# target's; left there, the ImageBuilder installed the release's busybox from
# the arch feed, and every GL-SFT1200 image since the quiet busybox failed
# build.sh's check that it carries ours.
quiet="$(ls bin/packages/*/base/busybox-[0-9]*.apk 2>/dev/null | head -n1)"
[ -n "${quiet}" ] || die "the build made no busybox package in bin/packages/*/base"
cp "${quiet}" "${stage}/${ibname}/packages/"
# And mosquitto, ours (above), from the packages feed's directory.
for p in libmosquitto-ssl mosquitto-ssl mosquitto-client-ssl; do
  apk="$(ls bin/packages/*/*/"${p}"-[0-9]*.apk 2>/dev/null | head -n1)"
  [ -n "${apk}" ] || die "the build made no ${p} package"
  cp "${apk}" "${stage}/${ibname}/packages/"
done
sed -i "\|/targets/${TARGET}/${SUBTARGET}/|d" "${stage}/${ibname}/repositories"
( cd "${stage}" && tar -cf - "${ibname}" ) | zstd -qf -T0 -19 -o "${ib}"
rm -rf "${stage}"
log "$(ls "${bin}"/packages/*.apk | wc -l) packages added"

cp "${bin}"/openwrt-imagebuilder-*.tar.zst "${bin}"/*-initramfs-kernel.bin \
   "${bin}"/*-squashfs-sysupgrade.bin "${bin}"/*-squashfs-factory.img "${OUT}/"
( cd "${OUT}" && sha256sum -b -- *.tar.zst *.bin *.img > sha256sums )
log "Artifacts in ${OUT}:"
cat "${OUT}/sha256sums"
