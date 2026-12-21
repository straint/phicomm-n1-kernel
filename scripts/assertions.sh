#!/usr/bin/env bash
# Shared kernel configuration assertions for Phicomm N1 (Amlogic S905D / meson-gxl).
# Used by prepare-config.sh, verify.sh, and 'make check'.

REQUIRED_SYMS=(
  # SoC, eMMC, Gigabit Ethernet, Thermal/CPUFreq
  ARCH_MESON DWMAC_MESON STMMAC_ETH REALTEK_PHY MESON_GXL_PHY MDIO_BUS_MUX_MESON_GXL MMC_MESON_GX
  ARM_MHU ARM_SCPI_PROTOCOL ARM_SCPI_CPUFREQ COMMON_CLK_SCPI SENSORS_ARM_SCPI
  SERIAL_MESON SERIAL_MESON_CONSOLE SERIAL_DEV_BUS
  # USB Host, Storage, Generic HID, USB/IP, USB NICs, Phone Tethering, USB Serial
  USB_DWC3 USB_XHCI_HCD USB_STORAGE USB_UAS USB_HID HID_GENERIC
  USBIP_CORE USBIP_VHCI_HCD USBIP_HOST
  USB_RTL8152 "USB_NET_AX88179|USB_NET_AX88179_178A" USB_NET_CDCETHER USB_NET_CDC_NCM USB_NET_RNDIS_HOST USB_IPHETH
  USB_SERIAL_CH341 USB_SERIAL_CP210X USB_SERIAL_FTDI_SIO USB_SERIAL_PL2303
  # HDMI Console & Onboard Wi-Fi / Bluetooth
  DRM_MESON DRM_MESON_DW_HDMI FRAMEBUFFER_CONSOLE
  BRCMFMAC BRCMFMAC_SDIO BT BT_HCIUART BT_HCIUART_BCM
  # Containers, Routing, Firewall, VPN
  CGROUP_BPF MEMCG NAMESPACES OVERLAY_FS VETH BRIDGE BRIDGE_NETFILTER VLAN_8021Q MACVLAN IPVLAN VXLAN SECCOMP
  NF_TABLES NF_FLOW_TABLE NFT_TPROXY IP_NF_IPTABLES IP_SET WIREGUARD TUN TCP_CONG_BBR
  # Filesystems, NAS, Integrity (fs-verity), Block Crypto/RAID
  EXT4_FS BTRFS_FS XFS_FS F2FS_FS EXFAT_FS NTFS3_FS SQUASHFS EROFS_FS FUSE_FS
  CIFS SMB_SERVER NFS_FS NFSD DM_CRYPT BLK_DEV_MD
  FS_VERITY FS_VERITY_BUILTIN_SIGNATURES
  # Virtualization & 32-bit Compat
  KVM VIRTUALIZATION VIRTIO VIRTIO_BLK VIRTIO_NET COMPAT
  # Scheduler, Memory, ARM64 Cortex-A53 Tuning, Security, BPF
  NO_HZ_IDLE HZ_300 PREEMPT_LAZY PREEMPT_DYNAMIC CPU_IDLE_GOV_TEO PSI
  ARM64_VA_BITS_39 ARM64_CONTPTE
  ZSWAP ZSWAP_DEFAULT_ON ZRAM LRU_GEN SECURITY_APPARMOR IKCONFIG_PROC BPF_JIT BPF_JIT_ALWAYS_ON
)

FORBIDDEN_SYMS=(
  # Unrelated SoCs & Buses
  ARCH_ROCKCHIP ARCH_SUNXI PCI ACPI ATA BLK_DEV_NVME SOUND MEDIA_SUPPORT
  WLAN_VENDOR_REALTEK WLAN_VENDOR_INTEL WLAN_VENDOR_ATH WLAN_VENDOR_MEDIATEK
  DRM_ROCKCHIP DRM_SUN4I DRM_PANFROST DRM_LIMA DRM_ETNAVIV DRM_PANTHOR
  STAGING USB_DWC2
  # Disabled Legacy / Unused Networking & Tunnels
  NET_KEY IPV6_SIT IPV6_TUNNEL
  IP_VS IP_SCTP RDS TIPC L2TP OPENVSWITCH BATMAN_ADV MPLS WWAN GNSS
  # Disabled Unused ARMv8.1-v9.6 Extensions, Bare-Metal Irrelevant Boot/Guest, & Legacy CPUIdle
  ARM64_PTR_AUTH ARM64_PTR_AUTH_KERNEL ARM64_BTI ARM64_SVE ARM64_SME ARM64_MTE ARM64_GCS ARM64_LSUI ARM64_PSEUDO_NMI ARM_RMM_RSI
  CPU_IDLE_GOV_MENU EFI DMI PARAVIRT
  # Disabled Bloat, Heavy Debug, Unused Security/IPC
  DEBUG_INFO DEBUG_INFO_DWARF5 DEBUG_INFO_BTF DEBUG_INFO_BTF_MODULES SCHED_CLASS_EXT
  HZ_PERIODIC SECURITY_SELINUX NETLABEL ANDROID_BINDER_IPC
  DAMON KSM MEMORY_FAILURE DYNAMIC_DEBUG TEST_BPF MEMTEST STMMAC_SELFTESTS BT_SELFTEST
)

REQUIRED_EXACT=(
  "CONFIG_NR_CPUS=4"
  "CONFIG_CMA_SIZE_MBYTES=32"
)

# Expected loadable modules (.ko / .ko.xz / .ko.zst) verified in packaged tarball
EXPECTED_MODULES=(
  brcmfmac hci_uart wireguard nf_tables nf_flow_table tcp_bbr
  r8152 "ax88179|ax88179_178a" cdc_ether cdc_ncm rndis_host ipheth
  usbip-core usbip-host vhci-hcd
  zram ksmbd ntfs3 dm-crypt nfsd cifs
  veth bridge macvlan ipvlan vxlan
)

run_config_assertions() {
  local cfg="$1"
  local expected_localversion="${2-}"
  local sym kv failed=0

  if [ ! -f "${cfg}" ]; then
    echo "ASSERT FAILED: Config file not found: ${cfg}" >&2
    return 1
  fi

  for sym in "${REQUIRED_SYMS[@]}"; do
    if ! grep -Eq "^CONFIG_(${sym})=[ym]$" "${cfg}"; then
      echo "ASSERT FAILED: CONFIG_${sym} is NOT enabled in ${cfg}!" >&2
      grep -E "CONFIG_(${sym})\b" "${cfg}" >&2 || true
      failed=1
    fi
  done

  for sym in "${FORBIDDEN_SYMS[@]}"; do
    if grep -Eq "^CONFIG_${sym}=[ym]$" "${cfg}"; then
      echo "ASSERT FAILED: CONFIG_${sym} is still enabled in ${cfg}!" >&2
      grep -E "^CONFIG_${sym}=" "${cfg}" >&2 || true
      failed=1
    fi
  done

  for kv in "${REQUIRED_EXACT[@]}"; do
    if ! grep -Fxq -- "${kv}" "${cfg}"; then
      echo "ASSERT FAILED: Expected '${kv}' in ${cfg}!" >&2
      grep -E "^${kv%%=*}=" "${cfg}" >&2 || true
      failed=1
    fi
  done

  if [ -n "${expected_localversion}" ] || [ "${2+set}" = "set" ]; then
    if ! grep -Fxq -- "CONFIG_LOCALVERSION=\"${expected_localversion}\"" "${cfg}"; then
      echo "ASSERT FAILED: CONFIG_LOCALVERSION is not \"${expected_localversion}\" in ${cfg}!" >&2
      grep -E "CONFIG_LOCALVERSION\b" "${cfg}" >&2 || true
      failed=1
    fi
  fi

  if grep -Eq "^CONFIG_LOCALVERSION_AUTO=y$" "${cfg}"; then
    echo "ASSERT FAILED: CONFIG_LOCALVERSION_AUTO is enabled in ${cfg}!" >&2
    failed=1
  fi

  return "${failed}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -euo pipefail
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  CFG_ARG="${1:-${SCRIPT_DIR}/../configs/n1.config}"
  if [ "$#" -ge 2 ]; then
    run_config_assertions "${CFG_ARG}" "$2"
  else
    run_config_assertions "${CFG_ARG}"
  fi
  echo "=== Config assertions PASSED: ${CFG_ARG} ==="
fi
