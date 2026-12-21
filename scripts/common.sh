#!/usr/bin/env bash
# Shared helpers, preflight checks, toolchain discovery, and environment setup for phicomm-n1-kernel.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

log_info() { echo "=== $* ==="; }
log_warn() { echo "WARN: $*" >&2; }
die()      { echo "ERROR: $*" >&2; exit 1; }

require_cmd() {
  local cmd missing=()
  for cmd in "$@"; do
    command -v "${cmd}" >/dev/null 2>&1 || missing+=("${cmd}")
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    die "Missing required tool(s): ${missing[*]}. Run 'make toolchain' (for cross-compiler/ccache) or 'make deps' to install dependencies."
  fi
}

prepend_path_dir() {
  local dir="$1"
  [ -d "${dir}" ] || return 0
  case ":${PATH}:" in
    *":${dir}:"*) ;;
    *) PATH="${dir}:${PATH}" ;;
  esac
  export PATH
}

detect_host_arch() {
  case "$(uname -m)" in
    x86_64|amd64)   printf '%s' "x86_64" ;;
    aarch64|arm64)  printf '%s' "aarch64" ;;
    *)              printf '%s' "$(uname -m)" ;;
  esac
}

detect_korg_host_arch() {
  case "$(uname -m)" in
    x86_64|amd64)   printf '%s' "x86_64" ;;
    aarch64|arm64)  printf '%s' "arm64" ;;
    *)              printf '%s' "$(uname -m)" ;;
  esac
}

HOST_ARCH="$(detect_host_arch)"
KORG_HOST_ARCH="$(detect_korg_host_arch)"
KORG_CROSSTOOL_BASE="${TOOLCHAIN_BASE_URL:-https://mirrors.edge.kernel.org/pub/tools/crosstool/files/bin/${KORG_HOST_ARCH}}"
KORG_CROSSTOOL_BASE="${KORG_CROSSTOOL_BASE%/}"
TOOLCHAIN_DIR="${TOOLCHAIN_DIR:-${ROOT_DIR}/toolchains}"
TOOLCHAIN_LATEST_CACHE="${TOOLCHAIN_DIR}/.latest-toolchain-kernel.org"
TOOLCHAIN_VER_REQUESTED="${TOOLCHAIN_VER:-latest}"
CCACHE_VER="${CCACHE_VER:-4.14.4}"
TOOLS_BIN="${TOOLCHAIN_DIR}/tools/bin"

default_cross_compile_prefix() {
  printf '%s' "aarch64-linux-"
}

toolchain_name_for_ver() {
  local ver="$1"
  printf 'gcc-%s-nolibc-%s-aarch64-linux' "${ver}" "${KORG_HOST_ARCH}"
}

query_remote_latest_toolchain_ver() {
  local ver=""
  if command -v curl >/dev/null 2>&1; then
    ver="$(curl -fsSL --connect-timeout 6 --max-time 15 --retry 2 "${KORG_CROSSTOOL_BASE}/" 2>/dev/null \
      | grep -oE 'href="[0-9]+\.[0-9]+\.[0-9]+/"' \
      | sed 's/^href="//; s/\/"$//' \
      | sort -V \
      | tail -n1 || true)"
  fi
  printf '%s' "${ver}"
}

fallback_local_toolchain_ver() {
  local ver="" candidate=""
  local prefix
  prefix="$(default_cross_compile_prefix)"

  if [ -s "${TOOLCHAIN_LATEST_CACHE}" ]; then
    candidate="$(head -n1 "${TOOLCHAIN_LATEST_CACHE}" | tr -d '[:space:]')"
    if [ -n "${candidate}" ] \
       && [ -x "${TOOLCHAIN_DIR}/$(toolchain_name_for_ver "${candidate}")/bin/${prefix}gcc" ]; then
      ver="${candidate}"
    fi
  fi

  if [ -z "${ver}" ] && [ -d "${TOOLCHAIN_DIR}" ]; then
    local lead="gcc-"
    local suffix="-nolibc-${KORG_HOST_ARCH}-aarch64-linux"
    local d bn extracted
    ver="$(
      shopt -s nullglob
      for d in "${TOOLCHAIN_DIR}/${lead}"*"${suffix}"; do
        [ -x "${d}/bin/${prefix}gcc" ] || continue
        bn="$(basename "${d}")"
        extracted="${bn#"${lead}"}"
        extracted="${extracted%"${suffix}"}"
        [ -n "${extracted}" ] && printf '%s\n' "${extracted}"
      done | sort -V | tail -n1 || true
    )"
  fi
  printf '%s' "${ver}"
}

activate_local_toolchain() {
  prepend_path_dir "${TOOLS_BIN}"

  local resolved=""
  if [ "${TOOLCHAIN_VER_REQUESTED}" = "latest" ]; then
    resolved="$(fallback_local_toolchain_ver)"
  else
    resolved="${TOOLCHAIN_VER_REQUESTED}"
  fi

  TOOLCHAIN_VER_ACTIVE="${resolved}"
  TOOLCHAIN_NAME=""
  TOOLCHAIN_ROOT=""
  TOOLCHAIN_BIN=""
  if [ -n "${resolved}" ]; then
    TOOLCHAIN_NAME="$(toolchain_name_for_ver "${resolved}")"
    TOOLCHAIN_ROOT="${TOOLCHAIN_DIR}/${TOOLCHAIN_NAME}"
    TOOLCHAIN_BIN="${TOOLCHAIN_ROOT}/bin"
    prepend_path_dir "${TOOLCHAIN_BIN}"
  fi
}

activate_local_toolchain
export ARCH=arm64
export CROSS_COMPILE="${CROSS_COMPILE:-$(default_cross_compile_prefix)}"

if [ "${COMMON_SKIP_KVER:-0}" = "1" ]; then
  # shellcheck disable=SC2317  # 'exit' is reached only when executed instead of sourced
  return 0 2>/dev/null || exit 0
fi

SRC_BASE="${ROOT_DIR}/src"
LATEST_CACHE="${SRC_BASE}/.latest-kver"

classify_kver() {
  local ver="${1:-}"
  if [[ "${ver}" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    printf 'stable'
  elif [[ "${ver}" =~ ^[0-9]+\.[0-9]+-rc[0-9]+$ ]]; then
    printf 'rc'
  elif [[ "${ver}" =~ ^next-[0-9]{8}$ ]]; then
    printf 'next'
  else
    printf ''
  fi
}

latest_cache_file_for_track() {
  case "${1:-stable}" in
    stable)   printf '%s' "${SRC_BASE}/.latest-kver" ;;
    mainline) printf '%s' "${SRC_BASE}/.latest-kver-mainline" ;;
    next)     printf '%s' "${SRC_BASE}/.latest-kver-next" ;;
    *)        printf '%s' "${SRC_BASE}/.latest-kver" ;;
  esac
}

query_remote_latest_kver() {
  local track="${1:-stable}"
  local ver=""
  if command -v curl >/dev/null 2>&1; then
    case "${track}" in
      stable)
        ver="$(curl -fsSL --connect-timeout 5 --max-time 15 --retry 2 https://www.kernel.org/finger_banner 2>/dev/null \
          | awk '/The latest stable version of the Linux kernel is:/ {print $NF; exit}' || true)"
        if [ -z "${ver}" ]; then
          ver="$(curl -fsSL --connect-timeout 5 --max-time 15 --retry 2 https://www.kernel.org/releases.json 2>/dev/null \
            | awk -F'"' '/"latest_stable"/ {found=1} found && /"version"/ {print $4; exit}' || true)"
        fi
        ;;
      mainline)
        ver="$(curl -fsSL --connect-timeout 5 --max-time 15 --retry 2 https://www.kernel.org/finger_banner 2>/dev/null \
          | awk '/The latest mainline version of the Linux kernel is:/ {print $NF; exit}' || true)"
        if [ -z "${ver}" ]; then
          ver="$(curl -fsSL --connect-timeout 5 --max-time 15 --retry 2 https://www.kernel.org/releases.json 2>/dev/null \
            | awk -F'"' '/"moniker"[[:space:]]*:[[:space:]]*"mainline"/ {found=1} found && /"version"/ {print $4; exit}' || true)"
        fi
        ;;
      next)
        ver="$(curl -fsSL --connect-timeout 5 --max-time 15 --retry 2 https://www.kernel.org/finger_banner 2>/dev/null \
          | awk '/The latest linux-next version of the Linux kernel is:/ {print $NF; exit}' || true)"
        if [ -z "${ver}" ]; then
          ver="$(curl -fsSL --connect-timeout 5 --max-time 15 --retry 2 https://www.kernel.org/releases.json 2>/dev/null \
            | awk -F'"' '/"moniker"[[:space:]]*:[[:space:]]*"linux-next"/ {found=1} found && /"version"/ {print $4; exit}' || true)"
        fi
        ;;
    esac
  fi
  printf '%s' "${ver}"
}

fallback_local_kver() {
  local track="${1:-stable}"
  local cache_file
  cache_file="$(latest_cache_file_for_track "${track}")"
  local ver=""
  if [ -s "${cache_file}" ]; then
    ver="$(head -n1 "${cache_file}" | tr -d '[:space:]')"
  fi
  if [ -z "${ver}" ] && [ -d "${SRC_BASE}" ]; then
    case "${track}" in
      stable)
        ver="$(find "${SRC_BASE}" -maxdepth 1 -type d -name 'linux-[0-9]*' -printf '%f\n' 2>/dev/null \
          | sed 's/^linux-//' | grep -E '^[0-9]+\.[0-9]+(\.[0-9]+)?$' | sort -V | tail -n1 || true)"
        ;;
      mainline)
        ver="$(find "${SRC_BASE}" -maxdepth 1 -type d -name 'linux-[0-9]*' -printf '%f\n' 2>/dev/null \
          | sed 's/^linux-//' | grep -E '^[0-9]+\.[0-9]+(-rc[0-9]+)?$' | sort -V | tail -n1 || true)"
        ;;
      next)
        ver="$(find "${SRC_BASE}" -maxdepth 1 -type d -name 'linux-next-*' -printf '%f\n' 2>/dev/null \
          | sed 's/^linux-//' | grep -E '^next-[0-9]{8}$' | sort -V | tail -n1 || true)"
        ;;
    esac
  fi
  if [ -z "${ver}" ] && [ -d "${ROOT_DIR}/out" ]; then
    local lv="${LOCALVERSION--N1}"
    case "${track}" in
      stable)
        ver="$(find "${ROOT_DIR}/out" -maxdepth 1 -mindepth 1 -type d -printf '%f\n' 2>/dev/null \
          | awk -v lv="${lv}" '{
              if (lv != "" && length($0) > length(lv) && substr($0, length($0) - length(lv) + 1) == lv)
                print substr($0, 1, length($0) - length(lv))
              else if (lv == "")
                print $0
            }' \
          | grep -E '^[0-9]+\.[0-9]+(\.[0-9]+)?$' | sort -V | tail -n1 || true)"
        ;;
      mainline)
        ver="$(find "${ROOT_DIR}/out" -maxdepth 1 -mindepth 1 -type d -printf '%f\n' 2>/dev/null \
          | awk -v lv="${lv}" '{
              if (lv != "" && length($0) > length(lv) && substr($0, length($0) - length(lv) + 1) == lv)
                print substr($0, 1, length($0) - length(lv))
              else if (lv == "")
                print $0
            }' \
          | sed -E 's/^([0-9]+\.[0-9]+)\.0(-rc[0-9]+)$/\1\2/' \
          | grep -E '^[0-9]+\.[0-9]+(-rc[0-9]+)?$' | sort -V | tail -n1 || true)"
        ;;
      next)
        ver="$(find "${ROOT_DIR}/out" -maxdepth 1 -mindepth 1 -type d -printf '%f\n' 2>/dev/null \
          | grep -oE 'next-[0-9]{8}' | sort -V | tail -n1 || true)"
        ;;
    esac
  fi
  printf '%s' "${ver}"
}

resolve_kver() {
  local req="${1:-latest}"
  local track=""
  local resolved=""

  case "${req}" in
    latest|stable)   track="stable" ;;
    mainline)        track="mainline" ;;
    next|linux-next) track="next" ;;
  esac

  if [ -n "${track}" ]; then
    resolved="$(query_remote_latest_kver "${track}")"
    if [ -n "${resolved}" ]; then
      if [ -d "${SRC_BASE}" ]; then
        printf '%s\n' "${resolved}" > "$(latest_cache_file_for_track "${track}")" 2>/dev/null || true
      fi
    elif [ "${COMMON_ALLOW_OFFLINE_KVER:-0}" = "1" ]; then
      resolved="$(fallback_local_kver "${track}")"
      if [ -n "${resolved}" ]; then
        log_warn "kernel.org unreachable; falling back to local cached ${track} kernel version '${resolved}'."
      fi
    fi
    [ -n "${resolved}" ] || die "Failed to resolve latest ${track} kernel version from kernel.org (specify KVER explicitly if offline)."
  else
    resolved="${req}"
  fi

  if [ -z "$(classify_kver "${resolved}")" ]; then
    die "Invalid kernel version '${resolved}' (expected KVER=latest|mainline|next, stable like 7.3.8, mainline RC like 7.4-rc6, or linux-next like next-20261209)."
  fi
  printf '%s\n' "${resolved}"
}

derive_krelease_from_src() {
  local src_dir="$1"
  local localver="$2"
  [ -f "${src_dir}/Makefile" ] || return 1

  local v p s e
  v="$(awk -F= '/^[[:space:]]*VERSION[[:space:]]*=/      {gsub(/[[:space:]]/, "", $2); print $2; exit}' "${src_dir}/Makefile")"
  p="$(awk -F= '/^[[:space:]]*PATCHLEVEL[[:space:]]*=/   {gsub(/[[:space:]]/, "", $2); print $2; exit}' "${src_dir}/Makefile")"
  s="$(awk -F= '/^[[:space:]]*SUBLEVEL[[:space:]]*=/     {gsub(/[[:space:]]/, "", $2); print $2; exit}' "${src_dir}/Makefile")"
  e="$(awk -F= '/^[[:space:]]*EXTRAVERSION[[:space:]]*=/ {sub(/^[[:space:]]*/, "", $2); sub(/[[:space:]]*$/, "", $2); print $2; exit}' "${src_dir}/Makefile")"
  [ -n "${v}" ] && [ -n "${p}" ] && [ -n "${s}" ] || return 1

  local lv_files="" f content
  while IFS= read -r f; do
    [ -f "${f}" ] || continue
    case "${f}" in
      *~|*.orig|*.rej) continue ;;
    esac
    content="$(tr -d '\r\n' < "${f}")"
    lv_files="${lv_files}${content}"
  done < <(LC_ALL=C find "${src_dir}" -maxdepth 1 -name 'localversion*' 2>/dev/null | LC_ALL=C sort)

  printf '%s.%s.%s%s%s%s' "${v}" "${p}" "${s}" "${e}" "${lv_files}" "${localver}"
}

query_remote_next_krelease() {
  local kver="$1"
  local localver="$2"
  command -v curl >/dev/null 2>&1 || return 1
  local mf
  mf="$(curl -fsSL --connect-timeout 5 --max-time 15 --retry 2 \
    "https://git.kernel.org/pub/scm/linux/kernel/git/next/linux-next.git/plain/Makefile?h=${kver}" 2>/dev/null | head -n 10 || true)"
  [ -n "${mf}" ] || return 1

  local v p s e
  v="$(printf '%s\n' "${mf}" | awk -F= '/^[[:space:]]*VERSION[[:space:]]*=/      {gsub(/[[:space:]]/, "", $2); print $2; exit}')"
  p="$(printf '%s\n' "${mf}" | awk -F= '/^[[:space:]]*PATCHLEVEL[[:space:]]*=/   {gsub(/[[:space:]]/, "", $2); print $2; exit}')"
  s="$(printf '%s\n' "${mf}" | awk -F= '/^[[:space:]]*SUBLEVEL[[:space:]]*=/     {gsub(/[[:space:]]/, "", $2); print $2; exit}')"
  e="$(printf '%s\n' "${mf}" | awk -F= '/^[[:space:]]*EXTRAVERSION[[:space:]]*=/ {sub(/^[[:space:]]*/, "", $2); sub(/[[:space:]]*$/, "", $2); print $2; exit}')"
  [ -n "${v}" ] && [ -n "${p}" ] && [ -n "${s}" ] || return 1

  printf '%s.%s.%s%s-%s%s' "${v}" "${p}" "${s}" "${e}" "${kver}" "${localver}"
}

compute_deb_pkg_version() {
  local krel="$1"
  local localver="$2"
  local base="${krel}"
  if [ -n "${localver}" ] && [[ "${base}" == *"${localver}" ]]; then
    base="${base%"${localver}"}"
  fi
  # Convert upstream -rcN / -next-YYYYMMDD to Debian-policy-compliant version ordering:
  #   7.4.0-rc6               -> 7.4.0~rc6-1
  #   7.4.0-rc6-next-20261209 -> 7.4.0~rc6+next20261209-1
  #   7.4.0-next-20261209     -> 7.4.0+next20261209-1
  base="$(printf '%s' "${base}" | sed -E \
    -e 's/-rc([0-9]+)/~rc\1/g' \
    -e 's/-next-([0-9]+)/+next\1/g' \
    -e 's/^next-([0-9]+)$/0~next\1/' \
    -e 's/-/./g' \
    -e 's/[^0-9A-Za-z.+:~]/./g')"
  if [[ ! "${base}" =~ ^[0-9] ]]; then
    base="0~${base}"
  fi
  printf '%s-1' "${base}"
}

refresh_krelease_vars() {
  local rel=""
  if [ -f "${SRC_DIR}/Makefile" ]; then
    rel="$(derive_krelease_from_src "${SRC_DIR}" "${LOCALVERSION}" || true)"
  fi

  if [ -z "${rel}" ]; then
    case "${KVER_KIND}" in
      stable)
        if [[ "${KVER}" =~ ^[0-9]+\.[0-9]+$ ]]; then
          rel="${KVER}.0${LOCALVERSION}"
        else
          rel="${KVER}${LOCALVERSION}"
        fi
        ;;
      rc)
        rel="${KVER%%-*}.0-${KVER#*-}${LOCALVERSION}"
        ;;
      next)
        if [ -d "${ROOT_DIR}/out" ]; then
          rel="$(find "${ROOT_DIR}/out" -maxdepth 1 -mindepth 1 -type d -name "*-${KVER}${LOCALVERSION}" -printf '%f\n' 2>/dev/null \
            | sort -V | tail -n1 || true)"
        fi
        if [ -z "${rel}" ] && [ "${COMMON_RESOLVE_REMOTE_KRELEASE:-0}" = "1" ]; then
          rel="$(query_remote_next_krelease "${KVER}" "${LOCALVERSION}" || true)"
        fi
        if [ -z "${rel}" ]; then
          rel="${KVER}${LOCALVERSION}"
        fi
        ;;
    esac
  fi

  KRELEASE="${rel}"
  OUT_DIR="${ROOT_DIR}/out/${KRELEASE}"
  # Debian Policy-compliant lowercase package name + deterministic .deb filename
  DEB_PKG_SUFFIX="$(printf '%s' "${KRELEASE}" | tr '[:upper:]_' '[:lower:]-' | sed 's/[^a-z0-9.+-]/-/g; s/^-*//; s/-*$//')"
  DEB_PKG_NAME="linux-image-${DEB_PKG_SUFFIX}"
  DEB_PKG_VERSION="$(compute_deb_pkg_version "${KRELEASE}" "${LOCALVERSION}")"
  DEB_FILE="linux-image-${KRELEASE}_arm64.deb"
  # U-Boot legacy uImage ih_name is capped at 32 bytes (IH_NMLEN=32)
  UIMAGE_NAME="$(printf '%.32s' "Linux-${KRELEASE}")"
}

KVER_REQUESTED="${KVER:-latest}"
KVER="$(resolve_kver "${KVER_REQUESTED}")" || exit 1
export KVER

KVER_KIND="$(classify_kver "${KVER}")"
export KVER_KIND

if [ "${KVER_KIND}" = "next" ]; then
  KMAJOR="next"
else
  KMAJOR="v${KVER%%.*}.x"
fi
export KMAJOR

LOCALVERSION="${LOCALVERSION--N1}"
export LOCALVERSION
KCFLAGS="${KCFLAGS--mtune=cortex-a53}"
export KCFLAGS

SRC_DIR="${SRC_BASE}/linux-${KVER}"
BUILD_BASE="${ROOT_DIR}/build"
BUILD_DIR="${BUILD_BASE}/linux-${KVER}"
CONFIG_FILE="${ROOT_DIR}/configs/n1.config"
DEFCONFIG_FILE="${ROOT_DIR}/configs/n1.defconfig"
PATCH_DIR="${ROOT_DIR}/patches"

refresh_krelease_vars

DEFAULT_JOBS="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
JOBS="${JOBS:-auto}"
if [ "${JOBS}" = "auto" ]; then
  JOBS="${DEFAULT_JOBS}"
fi
[[ "${JOBS}" =~ ^[1-9][0-9]*$ ]] || die "Invalid JOBS='${JOBS}' (expected auto or positive integer)."

CCACHE="${CCACHE:-auto}"
USE_CCACHE=0
case "${CCACHE}" in
  auto)
    if command -v ccache >/dev/null 2>&1; then
      USE_CCACHE=1
    fi
    ;;
  1|true|yes)
    require_cmd ccache
    USE_CCACHE=1
    ;;
  0|false|no)
    USE_CCACHE=0
    ;;
  *)
    die "Invalid CCACHE='${CCACHE}' (expected auto, 1, or 0)."
    ;;
esac

if [ "${USE_CCACHE}" = "1" ]; then
  export CCACHE_BASEDIR="${CCACHE_BASEDIR:-${ROOT_DIR}}"
  export CCACHE_NOHASHDIR="${CCACHE_NOHASHDIR:-1}"
  export CCACHE_SLOPPINESS="${CCACHE_SLOPPINESS:-file_macro,time_macros}"
  export CCACHE_COMPRESS="${CCACHE_COMPRESS:-1}"
fi

# Invoke kernel Kbuild make without inheriting outer Makefile flags or
# LOCALVERSION. CONFIG_LOCALVERSION in .config is the single source of truth;
# passing LOCALVERSION= prevents Kbuild/setlocalversion from duplicating the
# suffix or appending '+'. Automatically wraps CC/HOSTCC with ccache when active.
kbuild_make() {
  local cc_args=()
  if [ "${USE_CCACHE}" = "1" ]; then
    cc_args=(CC="ccache ${CROSS_COMPILE}gcc" HOSTCC="ccache gcc")
  fi
  env -u MAKEFLAGS -u MFLAGS -u GNUMAKEFLAGS -u MAKELEVEL -u MAKEOVERRIDES -u LOCALVERSION \
    make LOCALVERSION= KCFLAGS="${KCFLAGS}" "${cc_args[@]}" "$@"
}
