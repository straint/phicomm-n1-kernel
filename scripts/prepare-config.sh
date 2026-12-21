#!/usr/bin/env bash
set -euo pipefail

COMMON_ALLOW_OFFLINE_KVER=1
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"
source "${SCRIPT_DIR}/assertions.sh"

ACTION="${1:-prepare}"

require_cmd make awk grep sort "${CROSS_COMPILE}gcc" bison flex

if [ ! -f "${SRC_DIR}/Makefile" ]; then
  die "Kernel source not found at ${SRC_DIR}. Run 'make fetch KVER=${KVER}' first."
fi

mkdir -p "${BUILD_DIR}" "${OUT_DIR}"
CFG="${BUILD_DIR}/.config"
SC="${SRC_DIR}/scripts/config"

write_diff() {
  awk '
  function parse(line, arr,   k, v) {
    if (line ~ /^CONFIG_[A-Za-z0-9_]+=/) {
      split(line, kv, "="); k = kv[1]; v = substr(line, length(k) + 2); arr[k] = v
    } else if (line ~ /^# CONFIG_[A-Za-z0-9_]+ is not set$/) {
      split(line, sp, " "); arr[sp[2]] = "n"
    }
  }
  FNR==NR { parse($0, a); next }
  { parse($0, b) }
  END {
    for (k in a) {
      if (!(k in b)) printf "-%s %s\n", k, a[k]
      else if (a[k] != b[k]) printf " %s %s -> %s\n", k, a[k], b[k]
    }
    for (k in b) {
      if (!(k in a)) printf "+%s %s\n", k, b[k]
    }
  }' "${CONFIG_FILE}" "${CFG}" | sort > "${OUT_DIR}/config-diff.txt"
}

sync_localversion() {
  "${SC}" --file "${CFG}" \
    --set-str LOCALVERSION "${LOCALVERSION}" \
    --disable LOCALVERSION_AUTO
}

# Bridge Kconfig symbol renames across stable <-> linux-next so configs/n1.config stays cross-version portable
sync_renamed_syms() {
  local usb_kcfg="${SRC_DIR}/drivers/net/usb/Kconfig"
  if [ -f "${usb_kcfg}" ]; then
    if grep -q '^config USB_NET_AX88179$' "${usb_kcfg}" \
       && grep -Eq '^CONFIG_USB_NET_AX88179_178A=[ym]$' "${CFG}"; then
      "${SC}" --file "${CFG}" --module USB_NET_AX88179
    elif grep -q '^config USB_NET_AX88179_178A$' "${usb_kcfg}" \
       && grep -Eq '^CONFIG_USB_NET_AX88179=[ym]$' "${CFG}"; then
      "${SC}" --file "${CFG}" --module USB_NET_AX88179_178A
    fi
  fi
}

case "${ACTION}" in
  prepare)
    cp "${CONFIG_FILE}" "${CFG}"
    sync_localversion
    sync_renamed_syms
    kbuild_make -C "${SRC_DIR}" O="${BUILD_DIR}" olddefconfig
    run_config_assertions "${CFG}" "${LOCALVERSION}"
    write_diff
    log_info "Config prepared & assertions PASSED (${KRELEASE})"
    awk '/=y$/{y++} /=m$/{m++} /is not set$/{n++} END{printf "Active %s: =y:%d =m:%d not_set:%d\n", ver, y, m, n}' ver="${KRELEASE}" "${CFG}"
    echo "Config diff vs configs/n1.config: $(wc -l < "${OUT_DIR}/config-diff.txt") lines (${OUT_DIR}/config-diff.txt)"
    ;;
  menuconfig)
    if [ ! -f /usr/include/ncurses.h ] || ! command -v pkg-config >/dev/null 2>&1; then
      die "menuconfig requires ncurses development headers and pkg-config. Run 'make deps MENUCONFIG_DEPS=1' (or install libncurses-dev and pkg-config)."
    fi
    if [ ! -f "${CFG}" ]; then
      cp "${CONFIG_FILE}" "${CFG}"
      sync_localversion
      sync_renamed_syms
      kbuild_make -C "${SRC_DIR}" O="${BUILD_DIR}" olddefconfig
    fi
    kbuild_make -C "${SRC_DIR}" O="${BUILD_DIR}" menuconfig
    echo "Run 'make saveconfig KVER=${KVER}' to validate and persist changes to configs/n1.config and configs/n1.defconfig."
    ;;
  saveconfig)
    [ -f "${CFG}" ] || die "${CFG} does not exist. Run 'make config' or 'make menuconfig' first."
    kbuild_make -C "${SRC_DIR}" O="${BUILD_DIR}" olddefconfig
    run_config_assertions "${CFG}" "${LOCALVERSION}"
    kbuild_make -C "${SRC_DIR}" O="${BUILD_DIR}" savedefconfig
    cp "${CFG}" "${CONFIG_FILE}"
    cp "${BUILD_DIR}/defconfig" "${DEFCONFIG_FILE}"
    log_info "Validated & saved ${CONFIG_FILE} and ${DEFCONFIG_FILE}"
    ;;
  *)
    die "Usage: $0 [prepare|menuconfig|saveconfig]"
    ;;
esac
