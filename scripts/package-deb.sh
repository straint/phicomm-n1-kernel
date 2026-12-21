#!/usr/bin/env bash
set -euo pipefail

COMMON_ALLOW_OFFLINE_KVER=1
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

require_cmd dpkg-deb tar sha256sum du awk

[ -d "${OUT_DIR}" ] || die "Output directory not found: ${OUT_DIR}. Run 'make build' first."
for req in Image uImage meson-gxl-s905d-phicomm-n1.dtb "modules-${KRELEASE}.tar.gz" "config-${KRELEASE}" "System.map-${KRELEASE}"; do
  [ -f "${OUT_DIR}/${req}" ] || die "Missing build artifact ${OUT_DIR}/${req}"
done

PKG_ROOT="$(mktemp -d)"
trap 'rm -rf "${PKG_ROOT}"' EXIT

STAGE_SHARE="${PKG_ROOT}/usr/lib/phicomm-n1-kernel/${KRELEASE}"
mkdir -p "${PKG_ROOT}/DEBIAN" "${PKG_ROOT}/lib/modules" "${STAGE_SHARE}"

tar -xzf "${OUT_DIR}/modules-${KRELEASE}.tar.gz" -C "${PKG_ROOT}/lib/modules"
cp "${OUT_DIR}/Image" "${STAGE_SHARE}/Image"
cp "${OUT_DIR}/uImage" "${STAGE_SHARE}/uImage"
cp "${OUT_DIR}/meson-gxl-s905d-phicomm-n1.dtb" "${STAGE_SHARE}/meson-gxl-s905d-phicomm-n1.dtb"
cp "${OUT_DIR}/config-${KRELEASE}" "${STAGE_SHARE}/config-${KRELEASE}"
cp "${OUT_DIR}/System.map-${KRELEASE}" "${STAGE_SHARE}/System.map-${KRELEASE}"

INSTALLED_KB="$(du -sk "${PKG_ROOT}" | awk '{print $1}')"

cat > "${PKG_ROOT}/DEBIAN/control" <<EOF
Package: ${DEB_PKG_NAME}
Version: ${DEB_PKG_VERSION}
Section: kernel
Priority: optional
Architecture: arm64
Maintainer: Phicomm N1 Kernel Builder <root@localhost>
Installed-Size: ${INSTALLED_KB}
Recommends: kmod, initramfs-tools, u-boot-tools
Provides: linux-image
X-Kernel-Release: ${KRELEASE}
Description: Mainline Linux kernel ${KRELEASE} for Phicomm N1 (Amlogic S905D)
 Custom mainline ARM64 Linux kernel, stripped modules, and device tree
 (meson-gxl-s905d-phicomm-n1.dtb) tailored for Phicomm N1 (2 GiB RAM, 4x A53).
EOF

cat > "${PKG_ROOT}/DEBIAN/postinst" <<EOF
#!/bin/sh
set -eu

KRELEASE="${KRELEASE}"
STAGE="/usr/lib/phicomm-n1-kernel/\${KRELEASE}"

if [ "\${1:-}" != "configure" ]; then
  exit 0
fi

for cmd in depmod update-initramfs mkimage df awk; do
  if ! command -v "\${cmd}" >/dev/null 2>&1; then
    echo "ERROR: Missing required command '\${cmd}' on target system." >&2
    exit 1
  fi
done

if [ ! -f "/boot/vmlinuz-\${KRELEASE}" ]; then
  BOOT_AVAIL_KB="\$(df -Pk /boot 2>/dev/null | awk 'NR==2 {print \$4}' || true)"
  if [ -n "\${BOOT_AVAIL_KB}" ] && [ "\${BOOT_AVAIL_KB}" -lt 32768 ]; then
    echo "ERROR: Insufficient free space on /boot (\${BOOT_AVAIL_KB} KiB < 32768 KiB)." >&2
    exit 1
  fi
fi

mkdir -p /boot/dtb/amlogic
cp -f --remove-destination "\${STAGE}/config-\${KRELEASE}" "/boot/config-\${KRELEASE}"
cp -f --remove-destination "\${STAGE}/System.map-\${KRELEASE}" "/boot/System.map-\${KRELEASE}"
cp -f --remove-destination "\${STAGE}/Image" "/boot/vmlinuz-\${KRELEASE}"
cp -f --remove-destination "\${STAGE}/meson-gxl-s905d-phicomm-n1.dtb" /boot/dtb/amlogic/meson-gxl-s905d-phicomm-n1.dtb

UPDATED_IMAGE=0
if [ -L /boot/Image ]; then
  ln -sfn "vmlinuz-\${KRELEASE}" /boot/Image
  UPDATED_IMAGE=1
elif [ -f /boot/Image ]; then
  cp -f --remove-destination "\${STAGE}/Image" /boot/Image
  UPDATED_IMAGE=1
fi

if [ -L /boot/zImage ]; then
  ln -sfn "vmlinuz-\${KRELEASE}" /boot/zImage
  UPDATED_IMAGE=1
elif [ -f /boot/zImage ]; then
  cp -f --remove-destination "\${STAGE}/Image" /boot/zImage
  UPDATED_IMAGE=1
fi

if [ -L /boot/uImage ] || [ -f /boot/uImage ]; then
  cp -f --remove-destination "\${STAGE}/uImage" /boot/uImage
  UPDATED_IMAGE=1
fi

if [ "\${UPDATED_IMAGE}" = "0" ]; then
  cp -f --remove-destination "\${STAGE}/Image" /boot/Image
fi

depmod "\${KRELEASE}"
if [ -f "/boot/initrd.img-\${KRELEASE}" ]; then
  update-initramfs -u -k "\${KRELEASE}"
else
  update-initramfs -c -k "\${KRELEASE}"
fi

mkimage -A arm64 -O linux -T ramdisk -C gzip -n "uInitrd-\${KRELEASE}" \
  -d "/boot/initrd.img-\${KRELEASE}" "/boot/uInitrd-\${KRELEASE}"

if [ -L /boot/uInitrd ]; then
  ln -sfn "uInitrd-\${KRELEASE}" /boot/uInitrd
else
  cp -f --remove-destination "/boot/uInitrd-\${KRELEASE}" /boot/uInitrd
fi

if [ -f /boot/uEnv.txt ]; then
  if grep -Eq '^(LINUX|INITRD)=/(vmlinuz|uInitrd)-' /boot/uEnv.txt; then
    sed -i -E \
      -e "s|^(LINUX=/vmlinuz-).*|\1\${KRELEASE}|" \
      -e "s|^(INITRD=/uInitrd-).*|\1\${KRELEASE}|" \
      /boot/uEnv.txt
    echo "Updated versioned LINUX/INITRD entries in /boot/uEnv.txt -> \${KRELEASE}"
  fi
fi

sync
exit 0
EOF

cat > "${PKG_ROOT}/DEBIAN/prerm" <<EOF
#!/bin/sh
set -eu

KRELEASE="${KRELEASE}"

case "\${1:-}" in
  remove)
    if [ "\$(uname -r 2>/dev/null || true)" = "\${KRELEASE}" ] && [ "\${FORCE_REMOVE_RUNNING_KERNEL:-0}" != "1" ]; then
      echo "ERROR: Refusing to remove currently running kernel (\${KRELEASE}). Reboot into another kernel first." >&2
      exit 1
    fi
    ;;
esac
exit 0
EOF

cat > "${PKG_ROOT}/DEBIAN/postrm" <<EOF
#!/bin/sh
set -eu

KRELEASE="${KRELEASE}"

case "\${1:-}" in
  remove|purge)
    rm -f "/boot/vmlinuz-\${KRELEASE}" \
          "/boot/initrd.img-\${KRELEASE}" \
          "/boot/uInitrd-\${KRELEASE}" \
          "/boot/config-\${KRELEASE}" \
          "/boot/System.map-\${KRELEASE}"
    rm -rf "/lib/modules/\${KRELEASE}" "/usr/lib/phicomm-n1-kernel/\${KRELEASE}"
    for link in /boot/Image /boot/zImage /boot/uInitrd; do
      if [ -L "\${link}" ] && [ ! -e "\${link}" ]; then
        echo "WARN: \${link} points to a removed kernel; ensure an active kernel is installed before rebooting!" >&2
      fi
    done
    ;;
esac
exit 0
EOF

chmod 0755 "${PKG_ROOT}/DEBIAN/postinst" "${PKG_ROOT}/DEBIAN/prerm" "${PKG_ROOT}/DEBIAN/postrm"

log_info "Packaging ${OUT_DIR}/${DEB_FILE} (${DEB_PKG_NAME} ${DEB_PKG_VERSION})"
dpkg-deb --root-owner-group -Zxz --build "${PKG_ROOT}" "${OUT_DIR}/${DEB_FILE}"

# Refresh SHA256SUMS so standalone 'make deb' also keeps checksums consistent
(
  cd "${OUT_DIR}"
  FILES=(
    Image
    uImage
    meson-gxl-s905d-phicomm-n1.dtb
    "modules-${KRELEASE}.tar.gz"
    "config-${KRELEASE}"
    "System.map-${KRELEASE}"
    "${DEB_FILE}"
  )
  [ -f meson-gxl-s905d-phicomm-n1-vanilla.dtb ] && FILES+=(meson-gxl-s905d-phicomm-n1-vanilla.dtb)
  [ -f config-diff.txt ] && FILES+=(config-diff.txt)
  sha256sum "${FILES[@]}" > SHA256SUMS
)
