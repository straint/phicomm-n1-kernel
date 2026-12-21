#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

mkdir -p "${SRC_BASE}"

case "${KVER_KIND}" in
  stable)
    printf '%s\n' "${KVER}" > "$(latest_cache_file_for_track stable)" 2>/dev/null || true
    ;;
  rc)
    printf '%s\n' "${KVER}" > "$(latest_cache_file_for_track mainline)" 2>/dev/null || true
    ;;
  next)
    printf '%s\n' "${KVER}" > "$(latest_cache_file_for_track next)" 2>/dev/null || true
    ;;
esac

cd "${SRC_BASE}"

extract_archive_atomically() {
  local tarball="$1"
  shift
  local candidates=("$@")

  if [ -f "${SRC_DIR}/Makefile" ]; then
    return 0
  fi

  rm -rf "${SRC_DIR}"
  local tmp_extract="${SRC_DIR}.extract.$$"
  trap 'rm -rf "${tmp_extract}"' EXIT
  mkdir -p "${tmp_extract}"
  log_info "Extracting ${tarball}"
  tar -xf "${tarball}" -C "${tmp_extract}"

  local found="" c
  for c in "${candidates[@]}"; do
    if [ -f "${tmp_extract}/${c}/Makefile" ]; then
      found="${tmp_extract}/${c}"
      break
    fi
  done
  [ -n "${found}" ] || die "Extracted archive missing expected Makefile (checked: ${candidates[*]})"

  mv "${found}" "${SRC_DIR}"
  rmdir "${tmp_extract}"
  trap - EXIT
}

download_cgit_snapshot() {
  local tarball="$1"
  shift
  local urls=("$@")

  require_cmd curl tar gzip

  if [ -f "${tarball}" ]; then
    if gzip -t "${tarball}" >/dev/null 2>&1; then
      log_info "Using cached verified snapshot: ${tarball}"
      return 0
    fi
    log_warn "Cached snapshot ${tarball} failed gzip integrity check; re-downloading."
    rm -f "${tarball}"
  fi

  log_info "Note: kernel.org cgit snapshots for mainline -rc / linux-next do not publish sha256sums.asc; verifying gzip integrity over HTTPS."
  local url
  for url in "${urls[@]}"; do
    log_info "Downloading ${url}"
    rm -f "${tarball}.tmp"
    if curl -fL --retry 5 --retry-all-errors --connect-timeout 15 -o "${tarball}.tmp" "${url}"; then
      if gzip -t "${tarball}.tmp" >/dev/null 2>&1; then
        mv -f "${tarball}.tmp" "${tarball}"
        return 0
      fi
      log_warn "Downloaded snapshot from ${url} failed gzip integrity check."
      rm -f "${tarball}.tmp"
    else
      log_warn "Download failed from ${url}"
      rm -f "${tarball}.tmp"
    fi
  done

  die "Failed to download valid kernel snapshot ${tarball}."
}

case "${KVER_KIND}" in
  stable)
    require_cmd curl sha256sum tar xz grep
    BASE_URL="https://cdn.kernel.org/pub/linux/kernel/${KMAJOR}"
    SUM_FILE="sha256sums-${KMAJOR}.asc"
    TARBALL="linux-${KVER}.tar.xz"

    if [ -s "sha256sums.asc" ] && grep -Eq " ${TARBALL}$" sha256sums.asc; then
      SUM_FILE="sha256sums.asc"
    elif [ ! -s "${SUM_FILE}" ] || ! grep -Eq " ${TARBALL}$" "${SUM_FILE}"; then
      log_info "Downloading ${BASE_URL}/sha256sums.asc"
      curl -fL --retry 5 --retry-all-errors -o "${SUM_FILE}.tmp" "${BASE_URL}/sha256sums.asc"
      mv -f "${SUM_FILE}.tmp" "${SUM_FILE}"
    fi

    EXPECTED="$(grep -E " ${TARBALL}$" "${SUM_FILE}" || true)"
    [ -n "${EXPECTED}" ] || die "${TARBALL} not found in ${SUM_FILE} (${BASE_URL})"
    echo "Expected checksum: ${EXPECTED}"

    if [ ! -f "${TARBALL}" ] || ! printf '%s\n' "${EXPECTED}" | sha256sum -c - >/dev/null 2>&1; then
      log_info "Downloading ${BASE_URL}/${TARBALL}"
      curl -fL --retry 5 --retry-all-errors -C - -o "${TARBALL}" "${BASE_URL}/${TARBALL}"
    fi

    printf '%s\n' "${EXPECTED}" | sha256sum -c -
    extract_archive_atomically "${TARBALL}" "linux-${KVER}"
    ;;

  rc)
    TARBALL="linux-${KVER}.tar.gz"
    download_cgit_snapshot "${TARBALL}" \
      "https://git.kernel.org/torvalds/t/linux-${KVER}.tar.gz" \
      "https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git/snapshot/linux-${KVER}.tar.gz"
    extract_archive_atomically "${TARBALL}" "linux-${KVER}"
    ;;

  next)
    TARBALL="linux-${KVER}.tar.gz"
    download_cgit_snapshot "${TARBALL}" \
      "https://git.kernel.org/pub/scm/linux/kernel/git/next/linux-next.git/snapshot/linux-next-${KVER}.tar.gz"
    extract_archive_atomically "${TARBALL}" "linux-next-${KVER}" "linux-${KVER}"
    ;;

  *)
    die "Unsupported KVER_KIND='${KVER_KIND}' for KVER='${KVER}'."
    ;;
esac

refresh_krelease_vars
log_info "Source ready: ${SRC_DIR} (kernelrelease: ${KRELEASE})"
