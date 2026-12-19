# ReDroid for PVE (redroid-pve)

<p align="center">
  <b>Native Android 13 (AOSP) Container Solution for Proxmox VE (PVE)</b><br>
  5s Cold Boot · Native LAN IP · Unprivileged Mode Support · Zero Docker Nesting · Instant Snapshots
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache%202.0-blue.svg" alt="License"></a>
  <a href="https://github.com/hqw700/redroid-pve/releases"><img src="https://img.shields.io/github/v/release/hqw700/redroid-pve?color=brightgreen" alt="Release"></a>
  <a href="README.md"><img src="https://img.shields.io/badge/Language-%E4%B8%AD%E6%96%87-red.svg" alt="Chinese README"></a>
</p>

<p align="center">
  <img src="assets/preview.png" width="95%" alt="ReDroid for PVE Preview (Proxmox VE + scrcpy)" />
</p>

---

See the [maintainer documentation (Chinese)](docs/README.md) for architecture, runtime APIs, native PVE troubleshooting, controller integration, and development/release procedures. Coding agents should read [AGENTS.md](AGENTS.md). The current runtime is API 1 / 1.2.1; image versions are independent. The v0.0.4 template below includes the matching DHCP, cellular, and virtual Wi-Fi patches. Updating the host runtime does not add new network capabilities to an older image.

You can also use [ScrcpyOverWebRTC (the CloudPhone console)](https://github.com/hqw700/ScrcpyOverWebRTC) to provision native PVE cloud phones and control them from a browser. See “Provisioning and browser control with CloudPhone” below.

## 1. Architecture & Performance Comparison

In traditional deployments, running ReDroid on Proxmox VE requires **Docker-in-LXC nesting** (`PVE ➔ Ubuntu LXC ➔ Docker Daemon ➔ ReDroid`). 

`redroid-pve` eliminates this overhead entirely by running **Android directly as a native PVE LXC container**, with support for **unprivileged mode (`unprivileged: 1`)**:

| Metric | Traditional Docker-in-LXC | This Project: Native PVE LXC (`redroid-pve`) |
| :--- | :--- | :--- |
| **Topology Layers** | PVE ➔ Ubuntu CT ➔ Docker ➔ ReDroid (3 layers) | **PVE ➔ ReDroid CT (1 layer)** |
| **Security Isolation** | Requires `--privileged` mode (risk of container escape) | **Support for Unprivileged Mode (`unprivileged: 1`)** |
| **Cold Boot Time** | ~30 - 50 seconds (booting Ubuntu + dockerd first) | **~5 seconds (direct Android /init to desktop)** |
| **RAM Overhead** | Wastes 1.5GB+ per VM for Ubuntu & Docker daemons | **Zero wasted RAM, container density increases 30%+** |
| **Networking** | Complex Docker NAT port mapping (`-p 5001:5555`) | **Native independent LAN IP via vmbr0 (direct port 5555)** |
| **Lifecycle Control** | Invisible to PVE Web UI; no granular resource quota | **Native PVE Web UI start/stop/restart & CPU/RAM quotas** |
| **Snapshots & Backup**| Cannot snapshot single Android without freezing all | **Instant PVE snapshots (LVM-Thin/ZFS), rollback & backups** |

---

## 2. Quick Start (3 Steps)

### Step 1: Download Pre-built PVE Template

Log into your PVE host (as root) and download the pre-built, highly compressed template (`.tar.zst`, ~600MB):

```bash
cd /var/lib/vz/template/cache/

# Download the v0.0.4 Android 13 x86_64 template image (~639 MiB)
wget https://github.com/hqw700/redroid-pve/releases/download/v0.0.4/redroid13_x86_64_pve_template_v0.0.4.tar.zst
wget https://github.com/hqw700/redroid-pve/releases/download/v0.0.4/redroid13_x86_64_pve_template_v0.0.4.tar.zst.sha256
sha256sum -c redroid13_x86_64_pve_template_v0.0.4.tar.zst.sha256
```

v0.0.4 uses runtime 1.2.0 / API 1. See the [release notes](docs/releases/v0.0.4.en.md) for changes and acceptance.

---

### Step 2: Initialize PVE Host Security Hooks

Clone this repository on your PVE host and run the one-click initializer:

```bash
git clone --branch v0.0.4 https://github.com/hqw700/redroid-pve.git /root/redroid-pve
cd /root/redroid-pve
./deploy/install-hooks.sh
```

> **What this does:**
> 1. Enables `snippets` content support on PVE `local` storage;
> 2. Deploys security hooks that shield PVE's `pmxcfs` FUSE and prevent Android from suspending the physical host;
> 3. Installs `pve-create-redroid` into `/usr/local/bin`.
> 4. Loads the kernel's `binder_linux` module, verifies BinderFS and enables loading at boot; fails explicitly if the running kernel lacks support.
>
> Runtime 1.2.1 adds removal support. From the complete new bundle, preview with `sudo ./deploy/uninstall-hooks.sh --dry-run`, then omit `--dry-run` to proceed. The v0.0.4 tag above lacks the uninstaller. For older installs use `--legacy --dry-run` first. Any dependent CT, including stopped CTs, blocks removal. See [recovery notes](docs/operations.md#卸载与恢复).

---

### Step 3: Create & Launch Container

Run the creation command with your desired VMID, static IP/CIDR, and gateway (**defaults to unprivileged secure mode**):

```bash
# Syntax: pve-create-redroid <VMID> <StaticIP/CIDR> <Gateway> [Cores] [RAM_MB] [Swap_MB] [Disk_GB] [Template] [Unprivileged]
# Example 1: Create CT 201 in Unprivileged Mode (unprivileged: 1, default)
pve-create-redroid 201 192.168.100.201/24 192.168.100.1 8 4096 1024 32 /var/lib/vz/template/cache/redroid13_x86_64_pve_template_v0.0.4.tar.zst

# Example 2: Create CT 201 in Privileged Mode (unprivileged: 0, for special kernel pass-through)
pve-create-redroid 201 192.168.100.201/24 192.168.100.1 8 4096 1024 32 /var/lib/vz/template/cache/redroid13_x86_64_pve_template_v0.0.4.tar.zst 0
```

The command starts the CT and polls Android readiness. Actual startup time depends on the image, host and resources; verify `sys.boot_completed=1`. Read the PVE task log on failure instead of automatically deleting an existing CT.

---

### Step 4: Connect & Control

From any computer on your local network (Mac / Windows / Linux):

```bash
# 1. Connect via ADB
adb connect 192.168.100.201:5555

# 2. Low-latency screen mirror & touch/keyboard control (using scrcpy)
scrcpy -s 192.168.100.201:5555
```

<p align="center">
  <img src="assets/settings_screen.png" width="45%" alt="Android 13 Settings (Unprivileged Mode)" />
  <img src="assets/unprivileged_screen.png" width="45%" alt="Android 13 Launcher (Unprivileged Mode)" />
</p>

---

### Optional: Provisioning and browser control with CloudPhone

[ScrcpyOverWebRTC](https://github.com/hqw700/ScrcpyOverWebRTC) provides the CloudPhone console. Together with this project's Android templates and official runtime, it lets you provision, start, stop and monitor PVE cloud phones, then use WebRTC screen streaming and keyboard/touch control from a browser. See the [CloudPhone project instructions](https://github.com/hqw700/ScrcpyOverWebRTC#readme) for console deployment.

1. **Prepare the PVE node**: Install the official runtime and download a matching Android template to the node's template storage. Use a CloudPhone version that supports this project's runtime interface. DHCP requires a matching image and a capability check against the actual template.
2. **Connect the cluster**: Open “PVE 容器编排 → PVE 集群设置” (PVE orchestration → cluster settings). Configure the node's PVE API and SSH connections, confirm that both reach the same node, and complete the runtime preflight checks.
3. **Provision an instance**: Click “开通新实例” (create instance). Select the cluster, template, disk storage, CPU/memory, resolution and GPU mode. Choose a bridge and DHCP or static addressing, review the configuration, and submit.
4. **Manage and control**: Check task results, resources and power state in the PVE instance list. Once Android has booted, networking is ready and the Agent is registered, open “虚机” (devices) to view the screen and control the selected cloud phone in your browser.

This project maintains the Android/PVE runtime rules. CloudPhone owns resource orchestration, its Agent and connection configuration. Native PVE creation, power controls and ADB/scrcpy remain usable independently; the console and its Agent are optional integrations. See the [controller integration contract](docs/integrations.md).

**Provision a native cloud phone: choose the template, resources, display and networking.**

![CloudPhone provisioning form with a redroid-pve template, host GPU and DHCP](assets/cloudphone-provision.png)

**Manage PVE instances: inspect node resources, instance state and power controls.**

![CloudPhone PVE instance management and cloud phone control panel](assets/cloudphone-pve-instances.png)

**Device list and browser control: view multiple screens and operate the selected cloud phone.**

![CloudPhone device list and WebRTC browser control](assets/cloudphone-web-control.png)

These screenshots show an actual console. Nodes, addresses, resources and display settings are examples; console presets and native script defaults are managed separately. Screen previews do not establish acceptance for every application or hardware combination. See the [release notes](docs/releases/v0.0.4.en.md) for the tested scope.

---

## 3. Unprivileged Mode (`unprivileged: 1`) Deep Dive

Traditionally, Android containers required `--privileged` due to host kernel security barriers. This project solved four fundamental challenges to achieve production-grade unprivileged execution:

1. **Native BinderFS under User Namespace (`0002-patch`)**:
   Linux kernels 5.0+ allow unprivileged userns mounting of `binderfs`. However, AOSP's `init.rc` hardcodes `stats=global` which requires global `CAP_SYS_ADMIN`. Removing this option allows the container to independently create and manage `binder`, `hwbinder`, and `vndbinder`.
2. **Eliminating Priority Scheduling Blocks (`RLIMIT_NICE: 40`)**:
   Android `SystemServer` elevates thread priorities to negative values (e.g. -2, -10). Without permission, Linux throws `SecurityException`. Configuring `lxc.prlimit.nice: 40` provides the required negative nice quota cleanly.
3. **Preventing SIGBUS Crashes on Property Areas (`autodev 128MB`)**:
   Android Bionic property areas allocate 128KB per context file. LXC's default 500KB tmpfs causes a memory write page fault `SIGBUS (signal 7)` on the 5th context. Providing a 128MB tmpfs completely resolves this.
4. **Fixing BpfMap Constructor Hardcoded `abort()` (`0005-patch`)**:
   When host eBPF maps cannot be accessed inside an unprivileged container, upstream libraries have fallback logic, but `BpfMap.h` hardcoded `if (mMapFd < 0) abort();`. Replacing it with a safe return allows `gpuservice` and `system_server` to boot smoothly without eBPF.

---

## 4. Boot Parameter Customization

Boot arguments are configured via **`lxc.init.cmd`** in `/etc/pve/lxc/<VMID>.conf`:

```ini
lxc.init.cmd: /init androidboot.hardware=redroid androidboot.redroid_gpu_mode=guest androidboot.redroid_width=1080 androidboot.redroid_height=1920 androidboot.redroid_dpi=320 ro.boot.redroid_fps=60
```

| Parameter | Description | Recommended Values |
| :--- | :--- | :--- |
| **`androidboot.hardware`** | **Required**, hardware platform | `redroid` |
| **`androidboot.redroid_gpu_mode`** | Graphics rendering mode | **`guest`**: CPU software rendering (SwiftShader, 100% reliable)<br>**`host`**: GPU hardware passthrough (requires `/dev/dri`) |
| **`androidboot.redroid_width`** | Screen width | `1080`, `720` |
| **`androidboot.redroid_height`** | Screen height | `1920`, `1280` |
| **`androidboot.redroid_dpi`** | Screen DPI | `320`, `480`, `240` |
| **`ro.boot.redroid_fps`** | Target FPS | `60`, `30` |

---

## 5. Security & Isolation Hooks

1. **PVE Cluster Filesystem (`pmxcfs`) Protection**:
   * Android `vold` scans `/sys/fs/fuse/connections` and writes `1` to abort connections upon shutdown or initialization.
   * `redroid-pve-hook.sh` overrides `/sys/fs/fuse` with a 1MB read-only tmpfs.
2. **Preventing Host Sleep**:
   * Android `system_suspend` writes `mem` to `/sys/power/state`. Hook binds it to a dummy virtual file.
3. **Input & Network Self-healing**:
   * Automatically prepares `/dev/uinput` for input control.
   * Injects network routes via `nsenter` to avoid `IpClient` NPE crashes.

---

## 6. Multi-version & Multi-arch Roadmap

| Android Version | API Level | x86_64 | ARM64 | Status |
| :---: | :---: | :---: | :---: | :---: |
| **Android 13** | API 33 | ✅ Supported (Unprivileged) | 🔄 Planned | **See v0.0.4 acceptance scope** |
| **Android 11** | API 30 | 🔄 Adapting | 🔄 Planned | Best for ultra-low memory |
| **Android 14** | API 34 | 🔄 Planned | 🔄 Planned | Modern compatibility |
| **Android 15** | API 35 | ⏳ Evaluating | ⏳ Evaluating | Cutting edge |

---

## 7. Building from Source

```bash
# 1. Initialize AOSP 13.0.0_r82
repo init -u https://android.googlesource.com/platform/manifest -b android-13.0.0_r82 --depth=1 --git-lfs
git clone https://github.com/remote-android/local_manifests.git .repo/local_manifests -b 13.0.0
repo sync -c -j16

# 2. Apply upstream ReDroid patches
git clone https://github.com/remote-android/redroid-patches.git
./redroid-patches/apply-patch.sh .

# 3. Apply redroid-pve unprivileged adaptation patches (unified script with auto-detection & idempotency)
git clone https://github.com/hqw700/redroid-pve.git
./redroid-pve/apply-patch.sh .
# Note: To revert patches, run: ./redroid-pve/apply-patch.sh -R .

# 4. Build system
source build/envsetup.sh
lunch redroid_x86_64-userdebug
m -j$(nproc)

# 5. Place the packaging helper at the actual AOSP root for correct path detection
install -m 0755 /path/to/redroid-pve/build/mk-pve-template.sh ./mk-pve-template.sh
# First read docs/development.md: the helper updates latest and may copy to pve-155h
# Run only when these outputs and distribution actions are authorized
bash ./mk-pve-template.sh redroid13_x86_64_pve_candidate.tar.zst
```

---

## 8. License

Apache-2.0 License. See [LICENSE](LICENSE).
ReDroid is an open-source project by [remote-android](https://github.com/remote-android).

## Runtime interface for PVE users and controllers (API 1)

The deployment runtime is versioned independently of the Android image. Install it with `sudo ./deploy/install-hooks.sh`; existing `local` storage content settings are preserved while adding `snippets`.

```bash
pve-configure-redroid --version
pve-configure-redroid 201 --gpu-mode guest --width 720 --height 1280 --dpi 320 --fps 60 --json
pve-configure-redroid 201 --gpu-mode guest --dry-run --json
pve-create-redroid 202 192.168.100.202/24 192.168.100.1 4 4096 1024 32 "" 1 guest --no-start
```

`pve-configure-redroid` applies the official runtime profile to an existing **stopped** CT. It detects the CT's privilege mode, owns Android/PVE runtime keys, retains unrelated bind mounts and snapshot sections, and does not create, start, stop, or destroy containers. An unrelated PVE hookscript is rejected instead of overwritten. Extra boot arguments must be individual `androidboot.*=value` or `ro.boot.*=value` tokens. GPU host mode requires the selected render node; use guest mode without GPU hardware.

Native PVE GUI users can apply this profile after creating a stopped CT, then use PVE's normal power controls. No CloudPhone or remote-control Agent is required. `pve-create-redroid` retains its positional arguments and native default of unprivileged mode, but now refuses an existing VMID instead of deleting it. `--no-start` leaves the new CT stopped for optional integrations.

Controllers should manage CPU/memory/storage through PVE, call this shared profile interface, append only their own integration mounts, and then start the CT. Never maintain a separate copy of Android device/network/FUSE/boot logic.

Run regression tests with `python3 -m unittest discover -s tests -v`. Hardware boot tests remain necessary on a real PVE host.

The native create script accepts `--storage <storage-id> --bridge <bridge-name>`, or the `REDROID_PVE_STORAGE` and `REDROID_PVE_BRIDGE` environment variables. Defaults remain `local-lvm` and `vmbr0` for existing callers.

### Automatic IPv4 through DHCP (runtime 1.1.1 + image network API 1)

**Android's native IpClient/DhcpClient** owns acquisition, renewal, expiry, DNS and routes. PVE provides the interface. Stopping the CT terminates its network processes; no host DHCP daemon is created. No CloudPhone, Agent, or recent PVE `host-managed` feature is required.

The image must include both `0007-native-dhcp-ipconfigstore.patch` and `0008-alarm-fallback-listener-delivery.patch` (listener alarms without a kernel alarm driver). Older ipconfigstore binaries only generate static configuration: **updating host scripts alone cannot enable DHCP**. Existing static networking remains compatible.

```bash
pve-configure-redroid --check-dhcp --template /var/lib/vz/template/cache/redroid-dhcp.tar.zst
pve-create-redroid 203 dhcp - 4 4096 0 32 /var/lib/vz/template/cache/redroid-dhcp.tar.zst
# Use - in the gateway position when supplying resource arguments.
pve-create-redroid 204 dhcp - 4 4096 0 32 /var/lib/vz/template/cache/redroid-dhcp.tar.zst 1 guest --no-start --bridge vmbr0
# Read actual addresses; exit nonzero if acquisition times out.
pve-configure-redroid 203 --network-status --wait-network 40
```

For a CT created through the native PVE GUI, select DHCP and apply `pve-configure-redroid <VMID> --json` while stopped. The profile derives `androidboot.redroid_net_mode=dhcp` from `net0` and removes the host DHCP management flag so that Android is the only DHCP client. Omit a static gateway; the selected bridge/VLAN must reach a DHCP server.

The create command checks image support before allocating resources. The mount hook checks again before Android starts, including GUI-created CTs. Existing positional arguments, static defaults and the native unprivileged default remain compatible. See [networking notes](docs/networking.md) for implementation, upgrades and acceptance details.
