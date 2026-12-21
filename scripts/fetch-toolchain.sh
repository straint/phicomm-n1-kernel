#!/usr/bin/env bash
# Download, verify SHA256, and atomically extract the official kernel.org crosstool
# ARM64 cross-compile toolchain (nolibc, aarch64-linux-, ~49 MiB) plus standalone
# static ccache binary without apt or sudo.
#
# Downloads from mirrors.edge.kernel.org by default (or TOOLCHAIN_BASE_URL if set).
set -euo pipefail

COMMON_SKIP_KVER=1
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

require_cmd curl sha256sum tar xz grep sed awk sort

case "${HOST_ARCH}" in
  x86_64|aarch64) ;;
  *)
    die "Unsupported host architecture '$(uname -m)' for kernel.org crosstool (supported: x86_64, aarch64)."
    ;;
esac

resolve_target_toolchain_ver() {
  local req="${TOOLCHAIN_VER_REQUESTED}"
  local resolved=""
  if [ "${req}" = "latest" ]; then
    resolved="$(query_remote_latest_toolchain_ver)"
    if [ -z "${resolved}" ]; then
      resolved="$(fallback_local_toolchain_ver)"
      if [ -n "${resolved}" ]; then
        log_warn "Remote kernel.org crosstool registry unreachable; falling back to local cached toolchain '${resolved}'."
      fi
    fi
    [ -n "${resolved}" ] || die "Failed to resolve latest kernel.org crosstool version (specify TOOLCHAIN_VER=<ver> explicitly if offline)."
  else
    resolved="${req}"
  fi

  if [[ ! "${resolved}" =~ ^[0-9A-Za-z._-]+$ ]]; then
    die "Invalid TOOLCHAIN_VER='${resolved}'."
  fi
  printf '%s' "${resolved}"
}

RESOLVED_VER="$(resolve_target_toolchain_ver)"
PREFIX="$(default_cross_compile_prefix)"
TARGET_NAME="$(toolchain_name_for_ver "${RESOLVED_VER}")"
TARGET_ROOT="${TOOLCHAIN_DIR}/${TARGET_NAME}"
TARGET_BIN="${TARGET_ROOT}/bin"

TARBALL="${KORG_HOST_ARCH}-gcc-${RESOLVED_VER}-nolibc-aarch64-linux.tar.xz"
SHA_REMOTE_NAME="sha256sums.asc"
SHA_LOCAL_FILE="korg-${KORG_HOST_ARCH}-${RESOLVED_VER}-sha256sums.asc"
BASE_URL="${KORG_CROSSTOOL_BASE}/${RESOLVED_VER}"

mkdir -p "${TOOLCHAIN_DIR}"

if [ -x "${TARGET_BIN}/${PREFIX}gcc" ]; then
  log_info "Toolchain (kernel.org crosstool ${RESOLVED_VER}, ${HOST_ARCH}) already installed: ${TARGET_ROOT}"
else
  cd "${TOOLCHAIN_DIR}"

  # 1. Fetch & parse SHA256 checksum manifest
  log_info "Fetching checksum: ${BASE_URL}/${SHA_REMOTE_NAME}"
  if ! curl -fsSL --connect-timeout 10 --max-time 30 --retry 3 --retry-all-errors \
    -o "${SHA_LOCAL_FILE}.tmp" "${BASE_URL}/${SHA_REMOTE_NAME}"; then
    rm -f "${SHA_LOCAL_FILE}.tmp"
    die "Failed to fetch SHA256 checksum manifest from ${BASE_URL}/${SHA_REMOTE_NAME}."
  fi
  tr -d '\r' < "${SHA_LOCAL_FILE}.tmp" > "${SHA_LOCAL_FILE}.clean"
  rm -f "${SHA_LOCAL_FILE}.tmp"
  EXPECTED_HASH="$(awk -v f="${TARBALL}" '$1 ~ /^[0-9a-fA-F]{64}$/ { name=$2; sub(/^\*/, "", name); if (name == f) { print tolower($1); exit } }' "${SHA_LOCAL_FILE}.clean")"
  if [ -z "${EXPECTED_HASH}" ]; then
    rm -f "${SHA_LOCAL_FILE}.clean"
    die "Failed to obtain SHA256 checksum for ${TARBALL} (kernel.org crosstool ${RESOLVED_VER})."
  fi
  mv -f "${SHA_LOCAL_FILE}.clean" "${SHA_LOCAL_FILE}"
  EXPECTED_LINE="${EXPECTED_HASH}  ${TARBALL}"
  echo "Expected checksum: ${EXPECTED_LINE}"

  # 2. Download tarball with resume & checksum verification
  if [ ! -f "${TARBALL}" ] || ! printf '%s\n' "${EXPECTED_LINE}" | sha256sum -c - >/dev/null 2>&1; then
    log_info "Downloading ${BASE_URL}/${TARBALL}"
    DOWNLOADED=0
    if curl -fL --connect-timeout 10 --retry 3 --retry-all-errors -C - \
      -o "${TARBALL}" "${BASE_URL}/${TARBALL}"; then
      if printf '%s\n' "${EXPECTED_LINE}" | sha256sum -c - >/dev/null 2>&1; then
        DOWNLOADED=1
      else
        log_warn "Checksum mismatch after resumed download; retrying fresh download"
        rm -f "${TARBALL}"
        if curl -fL --connect-timeout 10 --retry 3 --retry-all-errors \
          -o "${TARBALL}" "${BASE_URL}/${TARBALL}" \
          && printf '%s\n' "${EXPECTED_LINE}" | sha256sum -c - >/dev/null 2>&1; then
          DOWNLOADED=1
        fi
      fi
    fi
    if [ "${DOWNLOADED}" != "1" ]; then
      rm -f "${TARBALL}"
      die "Failed to download verified ${TARBALL} from ${BASE_URL}/${TARBALL}."
    fi
  fi

  printf '%s\n' "${EXPECTED_LINE}" | sha256sum -c -

  # 3. Atomically extract toolchain into TARGET_ROOT
  rm -rf "${TARGET_ROOT}"
  TMP_EXTRACT="${TARGET_ROOT}.extract.$$"
  trap 'rm -rf "${TMP_EXTRACT}"' EXIT
  mkdir -p "${TMP_EXTRACT}"
  log_info "Extracting ${TARBALL} -> ${TARGET_ROOT}"
  tar -xf "${TARBALL}" -C "${TMP_EXTRACT}"

  EXTRACTED_DIR=""
  if [ -x "${TMP_EXTRACT}/gcc-${RESOLVED_VER}-nolibc/aarch64-linux/bin/${PREFIX}gcc" ]; then
    EXTRACTED_DIR="${TMP_EXTRACT}/gcc-${RESOLVED_VER}-nolibc/aarch64-linux"
  fi

  if [ -z "${EXTRACTED_DIR}" ]; then
    GCC_FOUND="$(find "${TMP_EXTRACT}" -maxdepth 4 -type f -name "${PREFIX}gcc" | head -n1 || true)"
    if [ -n "${GCC_FOUND}" ]; then
      EXTRACTED_DIR="$(dirname "$(dirname "${GCC_FOUND}")")"
    fi
  fi
  [ -n "${EXTRACTED_DIR}" ] && [ -x "${EXTRACTED_DIR}/bin/${PREFIX}gcc" ] \
    || die "Extracted archive missing bin/${PREFIX}gcc"

  mv "${EXTRACTED_DIR}" "${TARGET_ROOT}"
  rm -rf "${TMP_EXTRACT}"
  trap - EXIT

  if [ "${KEEP_TOOLCHAIN_TARBALL:-1}" = "0" ]; then
    rm -f "${TARBALL}" "${SHA_LOCAL_FILE}"
  fi
fi

if [ "${TOOLCHAIN_VER_REQUESTED}" = "latest" ]; then
  printf '%s\n' "${RESOLVED_VER}" > "${TOOLCHAIN_LATEST_CACHE}" 2>/dev/null || true
fi

"${TARGET_BIN}/${PREFIX}gcc" --version | head -n1

# Install standalone static ccache binary (zero apt, zero glibc dependency) if ccache is absent
install_static_ccache() {
  local want_ccache="${CCACHE:-auto}"
  case "${want_ccache}" in
    0|false|no) return 0 ;;
  esac

  if command -v ccache >/dev/null 2>&1; then
    log_info "ccache already available: $(command -v ccache) ($(ccache --version | head -n1))"
    return 0
  fi

  local ccache_ver="${CCACHE_VER}"
  local ccache_tar="ccache-${ccache_ver}-linux-${HOST_ARCH}-musl-static.tar.xz"
  local ccache_url="https://github.com/ccache/ccache/releases/download/v${ccache_ver}/${ccache_tar}"
  local expected_sha="${CCACHE_SHA256:-}"

  if [ -z "${expected_sha}" ] && [ "${ccache_ver}" = "4.14.4" ]; then
    case "${HOST_ARCH}" in
      x86_64)  expected_sha="fd8e69ccb112308b60e4d2af96dab4f862f92118d115a10510bd6bfd8f52285b" ;;
      aarch64) expected_sha="d8b20d0a43eba8c22b83c6a22ab5f752493f9daf510fc5c1439231ec622b36fb" ;;
    esac
  fi

  mkdir -p "${TOOLCHAIN_DIR}" "${TOOLS_BIN}"
  cd "${TOOLCHAIN_DIR}"

  local need_download=1
  if [ -f "${ccache_tar}" ] && [ -n "${expected_sha}" ]; then
    if printf '%s  %s\n' "${expected_sha}" "${ccache_tar}" | sha256sum -c - >/dev/null 2>&1; then
      need_download=0
    fi
  fi

  if [ "${need_download}" = "1" ]; then
    log_info "Downloading standalone static ccache ${ccache_ver} (${HOST_ARCH})"
    if ! curl -fL --connect-timeout 10 --retry 5 --retry-all-errors \
      -o "${ccache_tar}.tmp" "${ccache_url}"; then
      rm -f "${ccache_tar}.tmp"
      case "${want_ccache}" in
        1|true|yes) die "Failed to download standalone ccache (${ccache_url}) and CCACHE=${want_ccache} requires it." ;;
      esac
      log_warn "Failed to download standalone ccache (${ccache_url}); continuing without ccache."
      return 0
    fi
    mv -f "${ccache_tar}.tmp" "${ccache_tar}"
  fi

  if [ -n "${expected_sha}" ]; then
    printf '%s  %s\n' "${expected_sha}" "${ccache_tar}" | sha256sum -c -
  else
    log_warn "No pinned SHA256 for custom CCACHE_VER=${ccache_ver}; set CCACHE_SHA256 to enforce checksum verification."
  fi

  local tmp_cc
  tmp_cc="$(mktemp -d "${TOOLCHAIN_DIR}/.ccache.extract.XXXXXX")"
  trap 'rm -rf "${tmp_cc:-}"' RETURN
  tar -xf "${ccache_tar}" -C "${tmp_cc}"
  local bin_src
  bin_src="$(find "${tmp_cc}" -maxdepth 2 -type f -name ccache | head -n1 || true)"
  [ -n "${bin_src}" ] || die "Extracted ${ccache_tar} missing ccache binary."
  install -m 0755 "${bin_src}" "${TOOLS_BIN}/ccache.tmp"
  mv -f "${TOOLS_BIN}/ccache.tmp" "${TOOLS_BIN}/ccache"
  rm -rf "${tmp_cc}"
  trap - RETURN

  if [ "${KEEP_TOOLCHAIN_TARBALL:-1}" = "0" ]; then
    rm -f "${ccache_tar}"
  fi

  log_info "Standalone ccache ready: ${TOOLS_BIN}/ccache ($("${TOOLS_BIN}/ccache" --version | head -n1))"
}

install_static_ccache

# Export local toolchain & tool paths to subsequent GitHub Actions steps if running in CI
if [ -n "${GITHUB_PATH:-}" ]; then
  {
    printf '%s\n' "${TARGET_BIN}"
    [ -d "${TOOLS_BIN}" ] && printf '%s\n' "${TOOLS_BIN}"
  } >> "${GITHUB_PATH}"
fi

log_info "Toolchain setup complete: ${TARGET_BIN} (CROSS_COMPILE=${PREFIX})"
