#!/usr/bin/env bash
set -euo pipefail

COMMON_ALLOW_OFFLINE_KVER=1
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"
source "${SCRIPT_DIR}/assertions.sh"

require_cmd gcc make patch tar sha256sum dpkg-deb mkimage bc bison flex \
  "${CROSS_COMPILE}gcc" "${CROSS_COMPILE}ld" "${CROSS_COMPILE}objcopy" "${CROSS_COMPILE}strip"

if [ ! -f "${SRC_DIR}/Makefile" ]; then
  "${SCRIPT_DIR}/fetch-kernel.sh"
  refresh_krelease_vars
fi

if [ ! -f "${BUILD_DIR}/.config" ]; then
  "${SCRIPT_DIR}/prepare-config.sh" prepare
elif ! grep -Fxq -- "CONFIG_LOCALVERSION=\"${LOCALVERSION}\"" "${BUILD_DIR}/.config" \
     || grep -Eq "^CONFIG_LOCALVERSION_AUTO=y$" "${BUILD_DIR}/.config"; then
  log_info "Syncing CONFIG_LOCALVERSION='${LOCALVERSION}' in ${BUILD_DIR}/.config"
  "${SRC_DIR}/scripts/config" --file "${BUILD_DIR}/.config" \
    --set-str LOCALVERSION "${LOCALVERSION}" \
    --disable LOCALVERSION_AUTO
  kbuild_make -C "${SRC_DIR}" O="${BUILD_DIR}" olddefconfig
  run_config_assertions "${BUILD_DIR}/.config" "${LOCALVERSION}"
fi

mkdir -p "${OUT_DIR}"

# 1. Build vanilla upstream N1 DTB before any unapplied DTS patch is applied
shopt -s nullglob
NEED_VANILLA_DTB=0
for p in "${PATCH_DIR}"/*.patch; do
  if grep -q 'arch/arm64/boot/dts/' "${p}" \
     && ! patch -d "${SRC_DIR}" -p1 -R -f --dry-run < "${p}" >/dev/null 2>&1; then
    NEED_VANILLA_DTB=1
    break
  fi
done

if [ "${NEED_VANILLA_DTB}" = "1" ]; then
  log_info "Building vanilla upstream N1 DTB"
  kbuild_make -C "${SRC_DIR}" O="${BUILD_DIR}" -j"${JOBS}" amlogic/meson-gxl-s905d-phicomm-n1.dtb
  cp "${BUILD_DIR}/arch/arm64/boot/dts/amlogic/meson-gxl-s905d-phicomm-n1.dtb" \
     "${OUT_DIR}/meson-gxl-s905d-phicomm-n1-vanilla.dtb"
fi

# 2. Apply all patches/*.patch atomically in sorted order (idempotent, zero .orig/.rej litter)
for p in "${PATCH_DIR}"/*.patch; do
  pname="$(basename "${p}")"
  if patch -d "${SRC_DIR}" -p1 -R -f --dry-run < "${p}" >/dev/null 2>&1; then
    log_info "Patch already applied: ${pname}"
  elif [ "${pname}" = "0002-drm-meson-register-blend-mode-property.patch" ] \
       && [ -f "${SRC_DIR}/drivers/gpu/drm/meson/meson_plane.c" ] \
       && grep -q 'drm_plane_create_blend_mode_property' "${SRC_DIR}/drivers/gpu/drm/meson/meson_plane.c"; then
    log_info "Patch already upstream: ${pname} (skipping)"
  else
    log_info "Applying patch: ${pname}"
    if ! patch -d "${SRC_DIR}" -p1 -N -f --dry-run < "${p}"; then
      die "Patch ${pname} failed dry-run on Linux ${KVER} (source tree left untouched). Inspect and update ${p}."
    fi
    patch -d "${SRC_DIR}" -p1 -N -f --no-backup-if-mismatch < "${p}"
  fi
done
shopt -u nullglob

# 3. Cross-compile Image, patched DTB, and modules
if [ "${USE_CCACHE}" = "1" ]; then
  log_info "Cross-compiling Linux ${KRELEASE} (-j${JOBS}, ccache enabled, KCFLAGS='${KCFLAGS}')"
else
  log_info "Cross-compiling Linux ${KRELEASE} (-j${JOBS}, KCFLAGS='${KCFLAGS}')"
fi
kbuild_make -C "${SRC_DIR}" O="${BUILD_DIR}" -j"${JOBS}" \
  Image amlogic/meson-gxl-s905d-phicomm-n1.dtb modules

BUILT_RELEASE="$(kbuild_make -s -C "${SRC_DIR}" O="${BUILD_DIR}" kernelrelease)"
log_info "Built kernel release: ${BUILT_RELEASE}"
if [ "${BUILT_RELEASE}" != "${KRELEASE}" ]; then
  die "Built kernel release (${BUILT_RELEASE}) does not match expected (${KRELEASE})."
fi

# 4. Install stripped modules into temporary staging dir and archive
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

kbuild_make -C "${SRC_DIR}" O="${BUILD_DIR}" \
  INSTALL_MOD_PATH="${STAGE_DIR}" \
  INSTALL_MOD_STRIP=1 \
  modules_install

rm -f "${STAGE_DIR}/lib/modules/${BUILT_RELEASE}/build" \
      "${STAGE_DIR}/lib/modules/${BUILT_RELEASE}/source"

# 5. Collect release artifacts
cp "${BUILD_DIR}/arch/arm64/boot/Image" "${OUT_DIR}/Image"
cp "${BUILD_DIR}/arch/arm64/boot/dts/amlogic/meson-gxl-s905d-phicomm-n1.dtb" \
   "${OUT_DIR}/meson-gxl-s905d-phicomm-n1.dtb"
cp "${BUILD_DIR}/.config" "${OUT_DIR}/config-${BUILT_RELEASE}"
cp "${BUILD_DIR}/System.map" "${OUT_DIR}/System.map-${BUILT_RELEASE}"

mkimage -A arm64 -O linux -T kernel -C none \
  -a 0x01080000 -e 0x01080000 \
  -n "${UIMAGE_NAME}" \
  -d "${OUT_DIR}/Image" \
  "${OUT_DIR}/uImage"

tar -czf "${OUT_DIR}/modules-${BUILT_RELEASE}.tar.gz" \
  -C "${STAGE_DIR}/lib/modules" "${BUILT_RELEASE}"

# 6. Build all-in-one Debian package & write SHA256SUMS
"${SCRIPT_DIR}/package-deb.sh"

if [ "${USE_CCACHE}" = "1" ]; then
  log_info "ccache summary"
  ccache -s || true
fi

log_info "Build complete: ${OUT_DIR}"
ls -lh "${OUT_DIR}"
