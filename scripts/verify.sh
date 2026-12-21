#!/usr/bin/env bash
set -euo pipefail

COMMON_ALLOW_OFFLINE_KVER=1
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"
source "${SCRIPT_DIR}/assertions.sh"

require_cmd sha256sum dpkg-deb tar depmod mkimage awk grep diff dd od

if [ ! -d "${OUT_DIR}" ]; then
  if [ -d "${ROOT_DIR}/out" ]; then
    AVAILABLE="$(find "${ROOT_DIR}/out" -maxdepth 1 -mindepth 1 -type d -printf '%f ' 2>/dev/null || true)"
    [ -n "${AVAILABLE}" ] && log_warn "Available builds in out/: ${AVAILABLE}"
  fi
  die "Output directory not found: ${OUT_DIR}"
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

log_info "1. SHA256SUMS & Artifact Presence (${OUT_DIR})"
for req_file in \
  Image \
  uImage \
  meson-gxl-s905d-phicomm-n1.dtb \
  "modules-${KRELEASE}.tar.gz" \
  "config-${KRELEASE}" \
  "System.map-${KRELEASE}" \
  "${DEB_FILE}" \
  SHA256SUMS; do
  [ -f "${OUT_DIR}/${req_file}" ] || die "Missing expected artifact: ${OUT_DIR}/${req_file}"
done
(cd "${OUT_DIR}" && sha256sum -c SHA256SUMS)

echo ""
log_info "2. Packaged Kernel Config Assertions (config-${KRELEASE})"
run_config_assertions "${OUT_DIR}/config-${KRELEASE}" "${LOCALVERSION}"
echo "Config assertions PASSED."

echo ""
log_info "3. Kernel Image & U-Boot uImage Verification"
if command -v file >/dev/null 2>&1; then
  file "${OUT_DIR}/Image"
fi
IMG_MAGIC="$(dd if="${OUT_DIR}/Image" bs=1 skip=56 count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')"
if [ "${IMG_MAGIC}" != "41524d64" ]; then
  die "Image missing ARM64 Linux magic 'ARM\\x64' at offset 0x38 (got: ${IMG_MAGIC:-<empty>})."
fi
printf '%s\n' 'ARM64 Linux Image header magic verified (ARM\x64 at offset 0x38).'
STRINGS_BIN=""
if command -v strings >/dev/null 2>&1; then
  STRINGS_BIN="strings"
elif command -v "${CROSS_COMPILE}strings" >/dev/null 2>&1; then
  STRINGS_BIN="${CROSS_COMPILE}strings"
else
  die "Missing 'strings' (and '${CROSS_COMPILE}strings'). Run 'make toolchain' or install binutils."
fi
"${STRINGS_BIN}" "${OUT_DIR}/Image" | awk -v rel="${KRELEASE}" 'index($0, "Linux version " rel " ") { if (!f) { print; f = 1 } } END { exit !f }'
UIMAGE_INFO="$(mkimage -l "${OUT_DIR}/uImage")"
printf '%s\n' "${UIMAGE_INFO}"
grep -Fq "${UIMAGE_NAME}" <<< "${UIMAGE_INFO}" || die "uImage header name does not match ${UIMAGE_NAME}"

echo ""
log_info "4. DTB Decompile & Patch Verification"
DTC_BIN=""
if command -v dtc >/dev/null 2>&1; then
  DTC_BIN="dtc"
elif [ -x "${BUILD_DIR}/scripts/dtc/dtc" ]; then
  DTC_BIN="${BUILD_DIR}/scripts/dtc/dtc"
else
  die "Missing 'dtc' (not in PATH and ${BUILD_DIR}/scripts/dtc/dtc not found). Build kernel first or install device-tree-compiler."
fi
"${DTC_BIN}" -q -I dtb -O dts -o "${TMP_DIR}/patched.dts" "${OUT_DIR}/meson-gxl-s905d-phicomm-n1.dtb"
grep -n 'compatible = "phicomm,n1"' "${TMP_DIR}/patched.dts"
grep -n 'eee-broken-1000t' "${TMP_DIR}/patched.dts"
if [ -f "${OUT_DIR}/meson-gxl-s905d-phicomm-n1-vanilla.dtb" ]; then
  "${DTC_BIN}" -q -I dtb -O dts -o "${TMP_DIR}/vanilla.dts" "${OUT_DIR}/meson-gxl-s905d-phicomm-n1-vanilla.dtb"
  echo "--- Diff (vanilla -> patched) ---"
  if diff -u "${TMP_DIR}/vanilla.dts" "${TMP_DIR}/patched.dts"; then
    die "Patched DTB is identical to vanilla DTB (expected DTS tweaks to be applied)!"
  fi
fi

echo ""
log_info "5. Module Dependency Check (depmod -a -e)"
mkdir -p "${TMP_DIR}/rootfs/lib/modules"
tar -xzf "${OUT_DIR}/modules-${KRELEASE}.tar.gz" -C "${TMP_DIR}/rootfs/lib/modules"
[ -d "${TMP_DIR}/rootfs/lib/modules/${KRELEASE}" ] || die "Modules archive does not unpack to ${KRELEASE}/"
depmod -a -e -b "${TMP_DIR}/rootfs" -F "${OUT_DIR}/System.map-${KRELEASE}" "${KRELEASE}"
echo "depmod completed with exit code 0 (zero unresolved symbols)"

echo ""
log_info "6. Critical Module Spot Check"
tar -tzf "${OUT_DIR}/modules-${KRELEASE}.tar.gz" > "${TMP_DIR}/modlist.txt"
MOD_COUNT="$(grep -cE '\.ko(\.(xz|zst|gz))?$' "${TMP_DIR}/modlist.txt" || true)"
echo "Total kernel modules packaged: ${MOD_COUNT}"
for mod in "${EXPECTED_MODULES[@]}"; do
  if grep -Eq "/(${mod})\.ko(\.(xz|zst|gz))?$" "${TMP_DIR}/modlist.txt"; then
    echo "  [OK] ${mod}.ko"
  else
    echo "  [MISSING] ${mod}.ko" >&2
    exit 1
  fi
done

echo ""
log_info "7. Debian Package (.deb) Metadata & Payload Verification (${DEB_FILE})"
DEB_INFO="$(LC_ALL=C dpkg-deb -I "${OUT_DIR}/${DEB_FILE}")"
grep -Fxq " Package: ${DEB_PKG_NAME}" <<< "${DEB_INFO}" || die ".deb Package header mismatch"
grep -Fxq " Architecture: arm64" <<< "${DEB_INFO}" || die ".deb Architecture header mismatch"
grep -Fxq " X-Kernel-Release: ${KRELEASE}" <<< "${DEB_INFO}" || die ".deb X-Kernel-Release header mismatch"
for hook in postinst prerm postrm; do
  grep -Eq "[0-9]+ bytes, *[0-9]+ lines *\* *${hook}\b" <<< "${DEB_INFO}" \
    || die ".deb missing executable maintainer script: ${hook}"
done
LC_ALL=C dpkg-deb -c "${OUT_DIR}/${DEB_FILE}" > "${TMP_DIR}/deb-contents.txt"
for entry in \
  "./usr/lib/phicomm-n1-kernel/${KRELEASE}/Image" \
  "./usr/lib/phicomm-n1-kernel/${KRELEASE}/uImage" \
  "./usr/lib/phicomm-n1-kernel/${KRELEASE}/meson-gxl-s905d-phicomm-n1.dtb" \
  "./usr/lib/phicomm-n1-kernel/${KRELEASE}/config-${KRELEASE}" \
  "./usr/lib/phicomm-n1-kernel/${KRELEASE}/System.map-${KRELEASE}" \
  "./lib/modules/${KRELEASE}/"; do
  grep -Fq "${entry}" "${TMP_DIR}/deb-contents.txt" || die ".deb missing payload entry: ${entry}"
done
if awk '!/^d/ && !/ root\/root / { found = 1 } END { exit !found }' "${TMP_DIR}/deb-contents.txt"; then
  die ".deb contains non-root-owned entries!"
fi
echo ".deb metadata, maintainer hooks, root ownership, and payloads verified."

echo ""
log_info "ALL VERIFICATION CHECKS PASSED (${KRELEASE})"
