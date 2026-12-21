#!/usr/bin/env bash
# Install official cross-compile toolchain (+ standalone static ccache) without apt,
# then check minimal host Kbuild prerequisites and install ONLY missing ones if USE_APT allows.
set -euo pipefail

COMMON_SKIP_KVER=1
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

# 1. Always install/verify official cross-compile toolchain & standalone static ccache (zero apt, zero sudo)
"${SCRIPT_DIR}/fetch-toolchain.sh"

# 2. Check minimal host Kbuild & packaging prerequisites
MISSING_ITEMS=()
MISSING_APT_PKGS=()

add_missing() {
  local item="$1"
  local pkg="$2"
  MISSING_ITEMS+=("${item}")
  local existing
  for existing in "${MISSING_APT_PKGS[@]}"; do
    [ "${existing}" = "${pkg}" ] && return 0
  done
  MISSING_APT_PKGS+=("${pkg}")
}

check_cmd_dep() {
  local cmd="$1"
  local pkg="$2"
  command -v "${cmd}" >/dev/null 2>&1 || add_missing "${cmd}" "${pkg}"
}

check_header_dep() {
  local hdr="$1"
  local label="$2"
  local pkg="$3"
  [ -f "${hdr}" ] || add_missing "${label} (${hdr})" "${pkg}"
}

check_cmd_dep gcc gcc
check_header_dep /usr/include/stdio.h "libc headers" libc6-dev
check_cmd_dep make make
check_cmd_dep bc bc
check_cmd_dep bison bison
check_cmd_dep flex flex
check_header_dep /usr/include/openssl/evp.h "OpenSSL headers" libssl-dev
check_cmd_dep patch patch
check_cmd_dep tar tar
check_cmd_dep xz xz-utils
check_cmd_dep curl curl
check_cmd_dep dpkg-deb dpkg
check_cmd_dep depmod kmod
check_cmd_dep mkimage u-boot-tools

if [ "${MENUCONFIG_DEPS:-0}" = "1" ]; then
  check_header_dep /usr/include/ncurses.h "ncurses headers (menuconfig)" libncurses-dev
  check_cmd_dep pkg-config pkg-config
fi

if [ "${#MISSING_ITEMS[@]}" -eq 0 ]; then
  log_info "All host build prerequisites already satisfied (no apt needed)."
  exit 0
fi

log_warn "Missing minimal host build prerequisite(s): ${MISSING_ITEMS[*]}"

USE_APT="${USE_APT:-auto}"
case "${USE_APT}" in
  0|false|no)
    echo "USE_APT=${USE_APT}: skipping apt installation." >&2
    echo "Install the missing host prerequisites manually, e.g. on Debian/Ubuntu:" >&2
    echo "  sudo apt-get update && sudo apt-get install -y --no-install-recommends ${MISSING_APT_PKGS[*]}" >&2
    exit 1
    ;;
  auto|1|true|yes) ;;
  *)
    die "Invalid USE_APT='${USE_APT}' (expected auto, 1, or 0)."
    ;;
esac

if ! command -v apt-get >/dev/null 2>&1; then
  echo "apt-get not found on this system. Please install the missing host prerequisites using your distribution's package manager:" >&2
  echo "  Missing: ${MISSING_ITEMS[*]}" >&2
  exit 1
fi

SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  else
    die "Root privileges required to install missing host package(s): ${MISSING_APT_PKGS[*]} (run as root, install sudo, or install them manually and rerun with USE_APT=0)."
  fi
fi

log_info "Installing minimal missing host package(s) via apt: ${MISSING_APT_PKGS[*]}"
export DEBIAN_FRONTEND=noninteractive
${SUDO} apt-get update
${SUDO} apt-get install -y --no-install-recommends "${MISSING_APT_PKGS[@]}"
log_info "Host build prerequisites ready."
