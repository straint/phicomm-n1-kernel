# Phicomm N1 Mainline Linux Kernel Builder

面向 **斐讯 Phicomm N1（Amlogic S905D / `meson-gxl`，4×Cortex-A53 / 2 GiB RAM / 8 GiB eMMC，ARM64）** 的主线 Linux 内核快速编译、`.deb` 一体化打包与自动化验证发布环境，适用于 Armbian / Debian。

## 项目亮点

* **零污染快速编译环境**：直接从 `kernel.org` 官方源下载并校验 `crosstool` ARM64 交叉编译工具链（`nolibc`，约 49 MiB）与独立静态 `ccache`（零 `apt` / 零 `sudo`），仅按需最小化检查宿主机 Kbuild 依赖；支持 `x86_64` 与 `aarch64` 宿主机，采用 `out-of-tree` 隔离构建 + `ccache` 增量加速。
* **多主线分支一键构建**：原生支持 `stable` / `longterm`（`cdn.kernel.org` + `sha256sums.asc` 严格校验）、`mainline -rc` 与 `linux-next`（`git.kernel.org` cgit 快照 + `gzip` 完整性校验）；支持离线缓存回退与跨版本 Kconfig 符号迁移（如 `AX88179` 符号重命名自动桥接）。
* **Cortex-A53 与 2 GiB 内存深度定制**：基线配置针对 N1 实际硬件精准裁剪，仅保留必要驱动与核心业务能力，并内置正/反向配置断言（[scripts/assertions.sh](scripts/assertions.sh)）防止升级主线版本时发生配置漂移。
* **幂等补丁与 7 阶段质量门禁**：补丁按序原子化幂等应用（自动识别上游已合入的修复），编译完成后自动执行 7 阶段独立校验（校验和、配置断言、镜像头、DTB diff、`depmod` 零未解析符号、关键模块抽检、`.deb` 完整度校验）。
* **安全省心的 `.deb` 部署**：一键产出 `linux-image-<KRELEASE>_arm64.deb`，内置 `postinst`/`prerm`/`postrm` 维护钩子，兼容软链接与 FAT32 `/boot` 分区布局、自动更新 `uInitrd` 与 `uEnv.txt`，并防止误删当前运行中内核。

---

## 内核配置调整详解

基线配置位于 [configs/n1.config](configs/n1.config)（`savedefconfig` 精简视图位于 [configs/n1.defconfig](configs/n1.defconfig)，便于 Git diff 审阅；当前基线约 `1728 =y` / `608 =m`）。全部调整围绕 N1 的 **4 核 ARMv8.0-A Cortex-A53 + 2 GiB RAM + 8 GiB eMMC** 硬件特性展开：

### 1. 硬件平台与外设精准保留

| 类别 | 保留的关键配置 / 驱动 | 说明 |
| :--- | :--- | :--- |
| **SoC 核心与温控** | `ARCH_MESON`, `ARM_MHU`, `ARM_SCPI_PROTOCOL`, `ARM_SCPI_CPUFREQ`, `COMMON_CLK_SCPI`, `SENSORS_ARM_SCPI` | 仅保留 Amlogic 平台与 SCPI/MHU 时钟、温控及变频支持 |
| **板载存储与基础总线** | `MMC_MESON_GX`, `SERIAL_MESON` (+ Console), `SERIAL_DEV_BUS`, `I2C_MESON`, `SPI_MESON_SPICC`/`SPIFC`, `PWM_MESON`, `NVMEM_MESON_EFUSE`, `MESON_WATCHDOG` | 支持板载 8 GiB eMMC、串口调试控制台、看门狗及基础片上总线 |
| **板载有线与无线** | `DWMAC_MESON`, `STMMAC_ETH`, `REALTEK_PHY` (+ HWMON), `MESON_GXL_PHY`, `MDIO_BUS_MUX_MESON_GXL`; `BRCMFMAC` (`SDIO`), `BT`, `BT_HCIUART` (`BCM`) | 完整支持板载千兆网卡（RTL8211F）及板载 Broadcom Wi-Fi / 蓝牙 |
| **HDMI 控制台显示** | `DRM_MESON`, `DRM_MESON_DW_HDMI`, `FRAMEBUFFER_CONSOLE`, `CEC_MESON_AO`, `DRM_DW_HDMI_CEC` | 保留 HDMI 控制台与 CEC，禁用不存在的 `DRM_MESON_DW_MIPI_DSI` |
| **USB 2.0 Host 与扩展** | `USB_DWC3`, `USB_XHCI_HCD`, `USB_STORAGE`, `USB_UAS`, `USB_HID`, `HID_GENERIC`, `HIDRAW`, `UHID`, `USBIP_CORE`/`VHCI_HCD`/`HOST` | 支持 U 盘 / 移动硬盘（UASP）、通用 HID 键鼠外设及 USB/IP 共享 |
| **常见 USB 网卡与串口** | `r8152`, `ax88179` (`ax88179_178a`), `CDC_ETHER`, `CDC_NCM`, `RNDIS_HOST`, `USB_IPHETH`; `CH341`, `CP210X`, `FTDI_SIO`, `PL2303` | 支持常见 USB 有线网卡、Android/iOS 手机 USB 共享网络与常见 USB 转串口芯片 |

### 2. Cortex-A53（ARMv8.0-A）微架构与运行时调优

| 优化维度 | 关键配置项 / 参数 | 调整目的与收益 |
| :--- | :--- | :--- |
| **编译器与代码优化** | `KCFLAGS="-mtune=cortex-a53"`, `CC_OPTIMIZE_FOR_PERFORMANCE=y` | 针对 Cortex-A53 顺序双发射微架构进行指令调度优化 |
| **指令集与勘误精简** | 关闭 `ARM64_PTR_AUTH` / `ARM64_PTR_AUTH_KERNEL`；仅保留 6 项 A53 勘误（`819472`/`824069`/`826319`/`827319`/`843419`/`845719`） | 避免在 ARMv8.0-A 上生成无效的 PAC 分支保护指令占用 A53 I-Cache，同时移除 40+ 非 A53 勘误补丁开销 |
| **页表与 TLB** | `ARM64_4K_PAGES=y`, `ARM64_VA_BITS_39=y`, `ARM64_CONTPTE=y` | 采用 3 级页表（39 位虚拟地址空间）与连续 PTE 映射，降低 2 GiB 设备上的 TLB miss 与页表内存占用 |
| **CPU 与调度策略** | `NR_CPUS=4`, 关闭 `HOTPLUG_CPU`/`SUSPEND`/`HIBERNATION`; `NO_HZ_IDLE=y`, `HZ_300=y`, `PREEMPT_LAZY=y`, `PREEMPT_DYNAMIC=y` | 贴合 4 核常电盒子场景，减少每核静态数组开销；兼顾网络吞吐与交互响应，支持启动参数动态切换抢占模式 |
| **空闲与变频调度器** | `CPU_IDLE_GOV_TEO=y`（关闭 `CPU_IDLE_GOV_MENU`）, `CPU_FREQ_DEFAULT_GOV_SCHEDUTIL=y` | 使用现代 TEO 空闲调度器与 `schedutil` 变频器，降低轻载抖动与功耗 |
| **2 GiB 内存专项优化** | `CMA_SIZE_MBYTES=32`, `LRU_GEN_ENABLED=y` (MGLRU), `PSI=y`, `ZSWAP_DEFAULT_ON=y` (`zstd`), `ZRAM=m` (`zstd` + writeback/multi-comp), `TRANSPARENT_HUGEPAGE_MADVISE=y` | 将 CMA 收缩至 32 MiB（相比常见 256 MiB 配置额外释放约 224 MiB 常规内存）；启用 MGLRU 与 `zstd` 内存压缩，显著提升小内存多容器稳定性 |
| **硬件与指令集加密加速** | `CRYPTO_DEV_AMLOGIC_GXL=y`, `CRYPTO_AES_ARM64_CE_BLK=y`, `CRYPTO_AES_ARM64_CE_CCM=y`, `CRYPTO_GHASH_ARM64_CE=y`, `CRYPTO_CHACHA20POLY1305=y` | 充分利用 S905D 片上硬件加密引擎与 ARM64 加密扩展，加速 VPN / 磁盘加密 / TLS |

### 3. 保留的核心业务能力

* **Docker 与容器生态**：完整 `CGROUPS`（`MEMCG`、`CGROUP_BPF`、`CPUSETS`、`CFS_BANDWIDTH`、`BLK_CGROUP`）、`NAMESPACES`（含 `USER_NS`）、`OVERLAY_FS`、`VETH` / `BRIDGE` / `BRIDGE_NETFILTER` / `VLAN_8021Q` / `MACVLAN` / `IPVLAN` / `VXLAN`、`SECCOMP`、`SECURITY_APPARMOR`。
* **旁路由 / 软路由 / VPN / QoS**：原生 `NF_TABLES` + `NF_FLOW_TABLE`（流表加速）+ `NFT_TPROXY`、兼容传统 `IP_NF_IPTABLES` / `IP6_NF_IPTABLES` / `IP_SET` / `EBTABLES`；内置 `WIREGUARD`、`TUN`、`PPP` / `PPPOE` / `PPTP`、IPsec（`XFRM` / `ESP`）、`MPTCP`；支持 `TCP_CONG_BBR` 与 `CAKE` / `FQ_CODEL` 主动队列管理。
* **轻 NAS 与存储**：本地文件系统完整支持 `EXT4`、`BTRFS`、`XFS`、`F2FS`、`VFAT`、`EXFAT`、`NTFS3`、`SQUASHFS`、`EROFS`、`FUSE`；网络存储支持 `CIFS`、内核态 SMB 服务端 `SMB_SERVER`（`ksmbd`）、`NFS` / `NFSD`；支持 `DM_CRYPT` / LVM / `BLK_DEV_MD`（软 RAID）与 `FS_VERITY`。
* **虚拟化、兼容与可观测性**：启用 `KVM` + `Virtio`、32 位 ARM 用户态兼容（`COMPAT`）、`IKCONFIG_PROC`（运行中可通过 `/proc/config.gz` 导出配置）、`BPF_JIT_ALWAYS_ON`、`KPROBES` / `UPROBES` / `PERF_EVENTS` 与 `IO_URING`。

### 4. 深度裁剪清单（减体积、提编译速度）

下列冗余子系统已全部禁用，并由 [scripts/assertions.sh](scripts/assertions.sh) 的 `FORBIDDEN_SYMS` 持续守护：

* **无关平台与硬件总线**：非 Meson 平台（Rockchip / Sunxi / Qualcomm / ARM 服务器等）、无关 GPU 驱动（Panfrost / Lima / Etnaviv / Panthor）、`PCI`、`ACPI`、`ATA`（SATA）、`BLK_DEV_NVME`（保留 NVMe-oF/TCP，移除本地 PCIe NVMe）、`USB_DWC2`（USB 从机模式）、`STAGING`。
* **裸机无关启动与非 A53 架构特性**：`EFI`、`DMI`、`PARAVIRT`、`ARM_RMM_RSI`；ARMv8.1～v9.6 扩展（`ARM64_PTR_AUTH`、`BTI`、`SVE`、`SME`、`MTE`、`GCS`、`LSUI`、`PSEUDO_NMI` 等）。
* **音频、视频采集与特种外设**：`SOUND`、`MEDIA_SUPPORT`（V4L2 / DVB）、非 Broadcom 的 150+ 无线网卡驱动、特种游戏手柄/厂商专属 HID、大量无关 LED/背光芯片驱动。
* **冷门网络与隧道协议**：`IP_VS`、`IP_SCTP`、`RDS`、`TIPC`、`L2TP`、`OPENVSWITCH`、`BATMAN_ADV`、`MPLS`、`WWAN`、`GNSS`、`NET_KEY`（PF_KEY）、`IPV6_SIT`、`IPV6_TUNNEL`。
* **重型调试、冗余安全与内存机制**：`DEBUG_INFO` / `DEBUG_INFO_DWARF5` / `DEBUG_INFO_BTF`、`DYNAMIC_DEBUG`、`SCHED_CLASS_EXT`、`HZ_PERIODIC`、`SECURITY_SELINUX`、`NETLABEL`、`ANDROID_BINDER_IPC`、`DAMON`、`KSM`、`MEMORY_FAILURE` 及各类内核自测项（`TEST_BPF`、`MEMTEST`、`STMMAC_SELFTESTS`、`BT_SELFTEST`）。

### 5. 随附内核补丁（`patches/`）

构建时按文件名顺序幂等、原子化应用，不会残留 `.orig`/`.rej` 文件：

1. [0001-arm64-dts-amlogic-phicomm-n1-tweaks.patch](patches/0001-arm64-dts-amlogic-phicomm-n1-tweaks.patch)：禁用 N1 硬件上并不存在的 `sd_emmc_b`（MicroSD 卡槽）与 `ir`（红外接收器）节点，避免无效卡槽轮询与幽灵设备初始化（上游主线 DTS 已包含千兆网口 `eee-broken-1000t` 与 `amlogic,tx-delay-ns = <2>`）。
2. [0002-drm-meson-register-blend-mode-property.patch](patches/0002-drm-meson-register-blend-mode-property.patch)：为 `meson_primary_plane` 注册 `DRM_MODE_BLEND_PREMULTI` 属性，消除 Linux 7.x 的 DRM 模式校验警告。若目标源码（如新版 `linux-next`）已合并上游修复，构建脚本会自动识别并跳过。

---

## 快速开始

### 1. 宿主机环境准备

支持 **`x86_64`** 或 **`aarch64`** 架构的 Linux 宿主机（推荐 Debian / Ubuntu）。

* **交叉编译工具链与 `ccache`**：自动从 `mirrors.edge.kernel.org` 下载并校验官方 `kernel.org crosstool`（`aarch64-linux-`）与静态 `ccache`，解压至 `toolchains/`，全程零 `apt` / 零 `sudo`（支持通过 `TOOLCHAIN_BASE_URL` 自定义镜像源）。
* **最小宿主机 Kbuild 依赖**：`gcc`、`libc6-dev`、`make`、`bc`、`bison`、`flex`、`libssl-dev`、`patch`、`tar`、`xz-utils`、`curl`、`dpkg`、`kmod`、`u-boot-tools`（`dtc` 会自动复用内核编译产出的 `scripts/dtc/dtc`，无需单独安装）。

```bash
# 方式 A：下载官方交叉编译工具链 + 静态 ccache，并仅在缺项时最小化补装宿主机依赖
make deps

# 方式 B：严格禁止调用 apt，仅下载工具链并打印缺失的宿主机依赖清单（适用于非 Debian 系或无 sudo 环境）
make deps USE_APT=0

# 方式 C：仅下载/更新官方交叉编译工具链与静态 ccache
make toolchain

# 离线静态自检：检查所有脚本语法、配置基线正/反向断言与重复 CONFIG 键
make check
```

> 如需运行交互式 `make menuconfig`，额外执行 `make deps MENUCONFIG_DEPS=1`（需要 `libncurses-dev` 与 `pkg-config`）。

### 2. 查询版本与一键编译

```bash
# 查询 kernel.org 最新 stable / mainline / longterm / linux-next 及最新 crosstool GCC 版本
make latest

# 默认编译最新稳定版（KVER=latest LOCALVERSION=-N1，自动启用 ccache，输出 .deb 并执行 7 阶段校验）
make all

# 编译最新 mainline（如 7.4-rc6）或最新 linux-next（如 next-20261209）
make all KVER=mainline
make all KVER=next

# 指定具体版本、自定义后缀或并发线程数
make all KVER=7.3.8 LOCALVERSION=-N1 JOBS=4
make all KVER=7.4-rc6
make all KVER=next-20261209
```

---

## 完整用法参考

### Make 目标速查表

| 目标 | 说明 |
| :--- | :--- |
| `make help` | 显示帮助信息与默认参数（默认目标） |
| `make toolchain` | 下载校验 `kernel.org crosstool` GCC 与静态 `ccache`（零 `apt`/`sudo`） |
| `make deps` | 执行 `toolchain` 并检查最小宿主机依赖，仅在缺项且允许 `USE_APT` 时补装 |
| `make check` | 离线校验 `scripts/*.sh` 语法（装了 `shellcheck` 时一并执行 `shellcheck -x`）、`configs/n1.config` 断言与重复键 |
| `make latest` | 查询 `kernel.org` 最新各分支内核版本与最新 `crosstool` GCC 版本 |
| `make fetch` | 下载、校验并原子化解压 `KVER` 内核源码到 `src/linux-<KVER>` |
| `make config` | 将 `configs/n1.config` 迁移至 `build/linux-<KVER>/.config`（`olddefconfig` + 断言校验 + 生成 `config-diff.txt`） |
| `make menuconfig` | 启动交互式内核配置界面（需 `libncurses-dev` 与 `pkg-config`） |
| `make saveconfig` | 校验当前构建配置并持久化回 `configs/n1.config` 与 `configs/n1.defconfig` |
| `make build` | 先编原版 DTB、幂等应用补丁、编译 `Image`/`DTB`/`uImage`/`modules` 并自动打包 `.deb` |
| `make deb` | 仅基于 `out/<KRELEASE>/` 已有产物重新封装 `.deb` 并刷新 `SHA256SUMS` |
| `make verify` | 对 `out/<KRELEASE>/` 执行 7 阶段独立校验 |
| `make all` | 端到端依次执行 `fetch -> config -> build -> verify` |
| `make clean` | 清理 `build/` 与已解压的 `src/linux-*`（保留下载压缩包、`toolchains/`、`ccache` 与 `out/` 成品） |
| `make distclean` | 在 `clean` 基础上额外删除 `src/` 与 `toolchains/` 下的下载缓存压缩包（保留已解压工具链与 `out/` 成品） |
| `make purge` | 彻底清理：删除 `build/`、`src/`、`toolchains/` 与 `out/`，恢复为纯净源码树（`ccache` 需另行 `ccache -C`） |

### 常用环境变量参数

| 变量 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `KVER` | `latest` | 目标内核版本：支持 `latest`（或 `stable`）、`mainline`、`next`（或 `linux-next`），或显式版本号（如 `7.3.8`、`7.4-rc6`、`next-20261209`） |
| `LOCALVERSION` | `-N1` | 内核版本后缀（写入 `CONFIG_LOCALVERSION`，且强制禁用 `CONFIG_LOCALVERSION_AUTO`） |
| `KCFLAGS` | `-mtune=cortex-a53` | 传递给 Kbuild 的额外编译器优化参数 |
| `JOBS` | `auto` | 并行编译任务数（`auto` 自动检测 CPU 核心数，或指定正整数） |
| `CCACHE` | `auto` | `ccache` 开关：`auto`（检测到则启用）、`1`（强制启用；静态 `ccache` 下载失败时直接报错）、`0`（禁用） |
| `TOOLCHAIN_VER` | `latest` | 指定 `kernel.org crosstool` GCC 版本（如 `16.2.0`） |
| `TOOLCHAIN_DIR` | `$(CURDIR)/toolchains` | 本地交叉编译工具链与静态 `ccache` 存放目录 |
| `TOOLCHAIN_BASE_URL` | kernel.org 官方源 | 自定义 `crosstool` 下载镜像根路径 |
| `USE_APT` | `auto` | `make deps` 是否允许通过 `apt-get` 安装缺失宿主机包（`auto`/`1`/`0`） |
| `MENUCONFIG_DEPS` | `0` | 设为 `1` 时 `make deps` 会检查/安装 `menuconfig` 所需依赖 |
| `KEEP_TOOLCHAIN_TARBALL` | `1` | 设为 `0` 时在工具链解压完成后自动删除下载压缩包以节省空间 |
| `REQUIRE_SHELLCHECK` | `0` | 设为 `1` 时 `make check` 找不到 `shellcheck` 会直接失败（CI 中启用） |

### 交互式微调内核配置并持久化

```bash
make deps MENUCONFIG_DEPS=1
make fetch KVER=latest
make menuconfig KVER=latest
make saveconfig KVER=latest   # 自动 olddefconfig + 断言校验 + 回写 configs/n1.config 与 configs/n1.defconfig
make build verify KVER=latest
```

> 提示：如果主动开启/关闭了受 [scripts/assertions.sh](scripts/assertions.sh) 保护的配置项（例如开启某项被禁用的驱动或裁剪某项必需项），请同步更新 `REQUIRED_SYMS` / `FORBIDDEN_SYMS` 后再执行 `make saveconfig`。

---

## 构建产物与 7 阶段质量验证

编译完成后，所有交付产物均位于 `out/<KRELEASE>/`：

* `linux-image-<KRELEASE>_arm64.deb`：一体化 Debian 内核安装包（推荐使用）。
* `Image` / `uImage`：ARM64 原生镜像与 U-Boot 镜像（加载/入口地址 `0x01080000`）。
* `meson-gxl-s905d-phicomm-n1.dtb` / `meson-gxl-s905d-phicomm-n1-vanilla.dtb`：打补丁后的 N1 设备树与上游原版对照设备树。
* `modules-<KRELEASE>.tar.gz`：已 strip 的完整内核模块归档。
* `config-<KRELEASE>` / `config-diff.txt` / `System.map-<KRELEASE>`：最终生效配置、相对基线的变更差异与符号表。
* `SHA256SUMS`：上述产物的 SHA-256 校验清单。

`make verify`（[scripts/verify.sh](scripts/verify.sh)）会在宿主机上执行 7 阶段独立校验：
1. **SHA256SUMS 与产物完整性**：确认全部必需交付物存在且校验和匹配。
2. **生效配置断言**：对打包的 `config-<KRELEASE>` 执行全套正/反向配置断言与 `LOCALVERSION` 校验。
3. **镜像头校验**：校验 `Image` 偏移 `0x38` 处的 ARM64 魔数（`ARM\x64`）、内置 `Linux version <KRELEASE>` 字符串与 `uImage` 头部信息。
4. **DTB 反编译与补丁校验**：反编译验证 `phicomm,n1`、`eee-broken-1000t`，并与 `vanilla.dtb` 做 `diff` 确认 DTS 补丁已生效。
5. **模块符号依赖校验**：通过 `depmod -a -e` 对解压的模块树与 `System.map` 做全量依赖检查（确保零未解析符号）。
6. **关键模块抽检**：核对 Wi-Fi/BT、WireGuard、`nf_tables`/`nf_flow_table`、BBR、USB 网卡、USB/IP、ZRAM、ksmbd、NTFS3、容器虚拟网络等关键 `.ko` 模块均已正确打包。
7. **`.deb` 包结构与权限校验**：校验包元数据（`Package`/`Architecture`/`X-Kernel-Release`）、`postinst`/`prerm`/`postrm` 可执行权限、`root/root` 属主及全部负载文件路径。

---

## 在 Phicomm N1 上安装与管理（Armbian / Debian）

将 `out/<KRELEASE>/linux-image-<KRELEASE>_arm64.deb`（或 GitHub Releases 下载的 `.deb`）拷贝到 N1 本机即可通过 `dpkg` 统一管理。建议首次更换内核前先备份 `/boot`：

```bash
# 可选：若一并拷贝了 SHA256SUMS，先校验文件完整性
sha256sum --ignore-missing -c SHA256SUMS

# 安装新内核并重启生效
sudo dpkg -i linux-image-<KRELEASE>_arm64.deb
sudo reboot
```

### `.deb` 维护钩子自动完成的工作

* **安装时（`postinst`）**：
  * 检查目标机必要命令（`depmod`、`update-initramfs`、`mkimage`）及 `/boot` 至少 32 MiB 可用空间。
  * 安装模块至 `/lib/modules/<KRELEASE>`，写入 `/boot/vmlinuz-<KRELEASE>`、`/boot/config-<KRELEASE>`、`/boot/System.map-<KRELEASE>` 与 `/boot/dtb/amlogic/meson-gxl-s905d-phicomm-n1.dtb`。
  * 自动兼容软链接与 FAT32 `/boot` 分区：同步更新 `/boot/Image`、`/boot/zImage`、`/boot/uImage`，生成 `initrd.img-<KRELEASE>` 与 `uInitrd-<KRELEASE>` 并同步 `/boot/uInitrd`。
  * 若 `/boot/uEnv.txt` 中包含版本化的 `LINUX=/vmlinuz-...` / `INITRD=/uInitrd-...` 条目，自动将其更新至新版本。
* **卸载时（`prerm` / `postrm`）**：
  * 默认拒绝卸载当前正在运行的内核（`uname -r`），防止误操作导致系统无法启动（如需强制卸载可设置 `FORCE_REMOVE_RUNNING_KERNEL=1`）。
  * 彻底回收 `/boot/*-<KRELEASE>`、`/lib/modules/<KRELEASE>` 与 `/usr/lib/phicomm-n1-kernel/<KRELEASE>` 空间，并在 `/boot/Image`、`zImage`、`uInitrd` 出现悬空软链接时发出告警。

```bash
# 查看已安装的内核包并清理不再需要的旧版本（非当前运行内核）
dpkg -l 'linux-image-*'
sudo dpkg --purge linux-image-<旧包名>
```

---

## GitHub Actions 自动化 CI/CD

* **Push / PR 静态检查**（[.github/workflows/check.yml](.github/workflows/check.yml)）：在每次提交或 PR 时（也可手动触发）秒级执行 `make check`，校验脚本语法、`shellcheck` 与配置基线断言。
* **每日自动巡检、构建与发布**（[.github/workflows/build-release.yml](.github/workflows/build-release.yml)）：
  * 每日 `02:20 UTC`（北京时间 `10:20`）自动查询 `kernel.org` 最新稳定版；若对应 GitHub Release（`v<KRELEASE>`）已存在则约 5 秒跳过。
  * 发现新版本时自动恢复/缓存 `toolchains/` 与 `~/.cache/ccache`，执行完整编译与 7 阶段校验，上传保留 14 天的构建 Artifact 并自动发布含 `.deb`、镜像、DTB、模块与 `SHA256SUMS` 的 GitHub Release。
  * 支持在 Actions 页面手动触发 `workflow_dispatch`，可指定 `kver`（`latest`/`mainline`/`next`/具体版本）、`localversion`（仅允许 `A-Z a-z 0-9 . _ + -`，留空即使用 `-N1`）、`publish_release` 及 `force_rebuild`（重建并替换已有 Release 的全部附件）。
* **Actions 版本自动更新**（[.github/dependabot.yml](.github/dependabot.yml)）：Dependabot 每月检查一次 workflow 引用的 actions，有新版本时合并提交一个 PR。

> [!NOTE]
> 仓库连续 60 天没有提交时，GitHub 会自动停用 `schedule` 定时触发。届时请到仓库的 **Actions → Build & Release Kernel** 页面点击 **Enable workflow** 重新启用。

---

## 项目目录结构

```text
phicomm-n1-kernel/
├── .github/
│   ├── dependabot.yml      # 每月自动检查并升级 workflow 中的 actions 版本
│   └── workflows/
│       ├── check.yml       # Push/PR 秒级脚本语法、shellcheck 与配置断言检查
│       └── build-release.yml # 每日自动巡检、ccache 缓存编译、7 阶段校验与 Release 发布
├── .shellcheckrc           # shellcheck 配置（跟随 source、忽略跨脚本共享变量的 SC2034）
├── Makefile                # 统一入口与参数管理
├── configs/
│   ├── n1.config           # 完整内核配置基线
│   └── n1.defconfig        # savedefconfig 精简视图（便于审阅 diff）
├── patches/                # 按文件名顺序自动原子化、幂等应用的内核补丁
│   ├── 0001-arm64-dts-amlogic-phicomm-n1-tweaks.patch
│   └── 0002-drm-meson-register-blend-mode-property.patch
├── scripts/
│   ├── common.sh           # 环境初始化、官方工具链发现、版本解析、Kbuild/ccache 包装与离线回退
│   ├── assertions.sh       # 正/反向配置项断言与关键模块清单
│   ├── fetch-toolchain.sh  # 下载校验 kernel.org crosstool GCC 与静态 ccache
│   ├── setup-deps.sh       # 安装工具链并按需最小化检查/补装宿主机 Kbuild 依赖
│   ├── fetch-kernel.sh     # 下载、校验并原子化解压内核源码（stable/longterm/mainline/linux-next）
│   ├── prepare-config.sh   # olddefconfig 迁移、跨版本符号桥接、断言校验、menuconfig/saveconfig
│   ├── build.sh            # 编译原版/补丁 DTB、Image、uImage、modules 并调用 .deb 打包
│   ├── package-deb.sh      # 封装一体化 linux-image-<KRELEASE>_arm64.deb（含 N1 /boot 钩子）
│   └── verify.sh           # 7 阶段独立产物校验
├── toolchains/             # 本地官方交叉编译工具链与静态 ccache（构建生成）
├── src/                    # 内核源码与版本查询缓存（构建生成）
├── build/linux-<KVER>/     # 按版本隔离的 out-of-tree 编译目录（构建生成）
└── out/<KRELEASE>/         # 最终交付产物：.deb、Image、uImage、DTB、modules.tar.gz、SHA256SUMS
```
