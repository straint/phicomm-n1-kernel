KVER                   ?= latest
LOCALVERSION           ?= -N1
KCFLAGS                ?= -mtune=cortex-a53
JOBS                   ?= auto
CCACHE                 ?= auto
TOOLCHAIN_VER          ?= latest
TOOLCHAIN_DIR          ?= $(CURDIR)/toolchains
USE_APT                ?= auto
MENUCONFIG_DEPS        ?= 0
KEEP_TOOLCHAIN_TARBALL ?= 1
REQUIRE_SHELLCHECK     ?= 0

ENV_VARS := KVER="$(KVER)" LOCALVERSION="$(LOCALVERSION)" KCFLAGS="$(KCFLAGS)" JOBS="$(JOBS)" CCACHE="$(CCACHE)" \
            TOOLCHAIN_VER="$(TOOLCHAIN_VER)" TOOLCHAIN_DIR="$(TOOLCHAIN_DIR)" \
            USE_APT="$(USE_APT)" MENUCONFIG_DEPS="$(MENUCONFIG_DEPS)" KEEP_TOOLCHAIN_TARBALL="$(KEEP_TOOLCHAIN_TARBALL)"

.DEFAULT_GOAL := help

.PHONY: help toolchain deps check latest fetch config menuconfig saveconfig build deb verify all clean distclean purge

help:
	@echo "Phicomm N1 Mainline Linux Kernel Builder"
	@echo ""
	@echo "Usage: make <target> [KVER=latest|mainline|next|<ver>] [LOCALVERSION=-N1] [KCFLAGS='-mtune=cortex-a53'] [JOBS=auto|<N>] [CCACHE=auto|1|0]"
	@echo "                     [TOOLCHAIN_VER=latest|<ver>] [TOOLCHAIN_DIR=toolchains] [USE_APT=auto|1|0]"
	@echo ""
	@echo "Targets:"
	@echo "  toolchain   Download & verify kernel.org crosstool GCC + static ccache (zero apt/sudo)"
	@echo "  deps        Run toolchain setup, check minimal host deps, and install only missing ones"
	@echo "  check       Validate shell scripts (bash -n + shellcheck if available) and baseline configs/n1.config assertions"
	@echo "  latest      Query latest kernel.org Linux and crosstool GCC versions"
	@echo "  fetch       Download, verify, and atomically extract Linux KVER source (stable/mainline/linux-next)"
	@echo "  config      Migrate configs/n1.config -> build/linux-<KVER>/.config (olddefconfig + assertions)"
	@echo "  menuconfig  Open interactive kernel configuration UI (needs ncurses + pkg-config)"
	@echo "  saveconfig  Validate and persist build/linux-<KVER>/.config back to configs/"
	@echo "  build       Build vanilla DTB, apply patches, compile Image/DTB/uImage/modules & .deb"
	@echo "  deb         Repackage linux-image-<KVER><LOCALVERSION>_arm64.deb from out/ artifacts"
	@echo "  verify      Run 7-stage host verification suite (incl. .deb inspection) on out/"
	@echo "  all         Run fetch -> config -> build -> verify end-to-end"
	@echo "  clean       Remove build/ caches and extracted src/linux-* (keep tarballs, toolchains & out/)"
	@echo "  distclean   Remove build/ and downloaded tarballs in src/ & toolchains/ (keep extracted toolchains & out/)"
	@echo "  purge       Remove ALL generated data: build/ src/ toolchains/ out/ (back to pristine source tree)"

toolchain:
	@$(ENV_VARS) ./scripts/fetch-toolchain.sh

deps:
	@$(ENV_VARS) ./scripts/setup-deps.sh

check:
	@bash -n scripts/*.sh
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -x scripts/*.sh && echo "=== shellcheck PASSED ==="; \
	elif [ "$(REQUIRE_SHELLCHECK)" = "1" ]; then \
		echo "ERROR: shellcheck not found but REQUIRE_SHELLCHECK=1" >&2; exit 1; \
	else \
		echo "WARN: shellcheck not found; skipping shell lint (set REQUIRE_SHELLCHECK=1 to enforce)" >&2; \
	fi
	@./scripts/assertions.sh configs/n1.config -N1
	@for f in configs/n1.config configs/n1.defconfig; do \
		dups=$$(grep -oE 'CONFIG_[A-Za-z0-9_]+' "$$f" | sort | uniq -d || true); \
		if [ -n "$$dups" ]; then \
			echo "ERROR: Duplicate CONFIG keys in $$f:" >&2; \
			echo "$$dups" >&2; \
			exit 1; \
		fi; \
	done
	@echo "=== Syntax and duplicate-key checks PASSED ==="

latest:
	@curl -fsSL --connect-timeout 5 https://www.kernel.org/finger_banner \
		| awk '/latest (stable|mainline|longterm|linux-next)/ { if (/latest stable version/) sv=$$NF; if (/latest stable [0-9]/ && $$NF==sv) next; print; n=1 } END { exit !n }' \
		|| curl -fsSL --connect-timeout 5 https://www.kernel.org/releases.json \
		| awk -F'"' '/"moniker"/ {m=$$4} /"version"/ && m {print m, $$4; m=""}'
	@korg_ver=$$(COMMON_SKIP_KVER=1 bash -c 'source ./scripts/common.sh && query_remote_latest_toolchain_ver'); \
	if [ -n "$$korg_ver" ]; then \
		echo "The latest kernel.org crosstool GCC version is:               $$korg_ver"; \
	fi

fetch:
	@$(ENV_VARS) ./scripts/fetch-kernel.sh

config:
	@$(ENV_VARS) ./scripts/prepare-config.sh prepare

menuconfig:
	@$(ENV_VARS) ./scripts/prepare-config.sh menuconfig

saveconfig:
	@$(ENV_VARS) ./scripts/prepare-config.sh saveconfig

build:
	@$(ENV_VARS) ./scripts/build.sh

deb:
	@$(ENV_VARS) ./scripts/package-deb.sh

verify:
	@$(ENV_VARS) ./scripts/verify.sh

all:
	@set -e; \
	eval "$$(KVER="$(KVER)" JOBS="$(JOBS)" bash -c 'source ./scripts/common.sh && printf "RESOLVED_KVER=%q\nRESOLVED_JOBS=%q\n" "$$KVER" "$$JOBS"')"; \
	echo "=== Building Phicomm N1 kernel source: $${RESOLVED_KVER} (LOCALVERSION=$(LOCALVERSION), KCFLAGS=$(KCFLAGS), -j$${RESOLVED_JOBS}, CCACHE=$(CCACHE)) ==="; \
	$(MAKE) fetch config build verify KVER="$${RESOLVED_KVER}" LOCALVERSION="$(LOCALVERSION)" KCFLAGS="$(KCFLAGS)" JOBS="$${RESOLVED_JOBS}" CCACHE="$(CCACHE)" \
		TOOLCHAIN_VER="$(TOOLCHAIN_VER)" TOOLCHAIN_DIR="$(TOOLCHAIN_DIR)"

clean:
	@rm -rf build src/linux-*
	@echo "Cleaned build/ caches and extracted src/linux-*."

distclean: clean
	@rm -rf src/*.tar.xz src/*.tar.gz src/*.asc src/*.tmp src/.latest-kver src/.latest-kver-* \
		toolchains/*.tar.xz toolchains/*.asc toolchains/*.tmp
	@echo "Cleaned downloaded source and toolchain archive caches (extracted toolchains/ kept)."

purge: distclean
	@rm -rf build out src toolchains
	@echo "Purged all caches, toolchains and out/ artifacts."
