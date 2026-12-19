# ReDroid for PVE (redroid-pve)

<p align="center">
  <b>面向 Proxmox VE (PVE) 的原生 Android 13 (AOSP) 容器解决方案</b><br>
  秒级冷启 · 独立局域网 IP · 支持非特权安全隔离 · 消除 Docker 嵌套开销 · 支持秒级快照
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache%202.0-blue.svg" alt="License"></a>
  <a href="https://github.com/hqw700/redroid-pve/releases"><img src="https://img.shields.io/github/v/release/hqw700/redroid-pve?color=brightgreen" alt="Release"></a>
  <a href="README_EN.md"><img src="https://img.shields.io/badge/Language-English-orange.svg" alt="English README"></a>
</p>

<p align="center">
  <img src="assets/preview.png" width="95%" alt="ReDroid for PVE Preview (Proxmox VE + scrcpy)" />
</p>

---

维护与接手文档见 [文档入口](docs/README.md)，包括架构、运行接口、原生 PVE 排障、管理台接入和开发发布；AI 编程代理先读 [AGENTS.md](AGENTS.md)。当前运行时为 API 1 / 1.2.1，镜像版本独立管理；下方 v0.0.4 模板已包含配套 DHCP、蜂窝移动网络与虚拟 Wi-Fi 补丁，旧镜像不会因升级宿主运行时而自动获得新网络支持。

也可以搭配 [ScrcpyOverWebRTC（CloudPhone 管理台）](https://github.com/hqw700/ScrcpyOverWebRTC)，通过网页开通 PVE 原生云手机并进行投屏与操作，流程见下方“CloudPhone 管理台开通与网页控制”。

## 1. 架构特性与收益对比

在传统方案中，在 PVE 运行 ReDroid 需要采用 **Docker-in-LXC (PVE ➔ Ubuntu LXC ➔ Docker ➔ ReDroid)** 嵌套架构。本项目通过重构根文件系统、自愈 APEX 动态链接、User Namespace 隔离与宿主机安全加固 Hook，实现了 **Android 直接作为 PVE 原生容器运行**，并支持以**非特权模式 (`unprivileged: 1`)** 启动：

| 评估维度 | 传统 Docker-in-LXC 嵌套方案 | 本项目：PVE 原生容器方案 (`redroid-pve`) |
| :--- | :--- | :--- |
| **拓扑层级** | PVE ➔ Ubuntu CT ➔ Docker ➔ ReDroid (3层) | **PVE ➔ ReDroid CT (1层)** |
| **安全隔离** | 必须 `--privileged` 运行，具备全部宿主能力 | **支持非特权模式 (`unprivileged: 1`)，降低逃逸风险** |
| **冷启动耗时** | 约 30 ~ 50 秒 (需先拉起 Ubuntu 守护进程与 dockerd) | **约 5 秒 (直接拉起 Android /init 渲染至桌面)** |
| **内存底噪开销** | 额外浪费 1.5GB+ 供 Ubuntu 宿主与 Docker 守护驻留 | **零多余驻留内存，内存多开密度提升 30%+** |
| **网络模式** | 繁琐的 Docker NAT 端口映射 (`-p 5001:5555...`) | **局域网原生独立 IP (基于 vmbr0 桥接，5555 直连)** |
| **生命周期控制** | PVE 面板无法感知容器启停，无法做精细资源配额 | **PVE Web 面板直接开机、关机、重启与动态配额** |
| **存储备份与快照** | 无法单机快照，备份宿主会造成全量虚拟机重复备份 | **支持 PVE 单实例秒级快照 (LVM-Thin/ZFS)、秒级回滚与备份** |

---

## 2. 快速部署指南 (3 步开箱即用)

### 第 1 步：下载预编译好的 PVE 容器模板

登录到您的 PVE 宿主机终端，将预编译的高压缩比模板（`.tar.zst`，约 600MB）下载到 PVE 模板缓存目录：

```bash
# 登录 PVE 宿主机 (root 权限)
cd /var/lib/vz/template/cache/

# 下载发布的 v0.0.4 Android 13 x86_64 模板镜像 (约 639 MiB)
wget https://github.com/hqw700/redroid-pve/releases/download/v0.0.4/redroid13_x86_64_pve_template_v0.0.4.tar.zst
wget https://github.com/hqw700/redroid-pve/releases/download/v0.0.4/redroid13_x86_64_pve_template_v0.0.4.tar.zst.sha256
sha256sum -c redroid13_x86_64_pve_template_v0.0.4.tar.zst.sha256
```

v0.0.4 使用运行时 1.2.0 / API 1；变更与验收范围见[中文发布说明](docs/releases/v0.0.4.zh-CN.md)。

---

### 第 2 步：初始化 PVE 宿主机加固 Hook

克隆本仓库并在 PVE 宿主机上执行一键环境初始化：

```bash
# 克隆仓库
git clone --branch v0.0.4 https://github.com/hqw700/redroid-pve.git /root/redroid-pve

# 执行一键加固与环境初始化
cd /root/redroid-pve
./deploy/install-hooks.sh
```

> **该脚本自动完成：**
> 1. 开启 PVE `local` 存储对 `snippets` 的支持；
> 2. 部署关键的安全加固挂载 Hook（杜绝容器破坏 PVE 宿主机 `pmxcfs` 或休眠物理机）；
> 3. 安装 `pve-create-redroid` 到系统命令路径。
> 4. 加载内核自带的 `binder_linux`，确认 BinderFS 可用并配置开机加载；内核缺少支持时明确失败。
>
> 从运行时 1.2.1 起，先在同一套新版脚本中运行 `sudo ./deploy/uninstall-hooks.sh --dry-run`，核对后去掉 `--dry-run` 执行。上面的 v0.0.4 标签未包含卸载器。旧版本清理和共享配置保护见[卸载与恢复](docs/operations.md#卸载与恢复)。

---

### 第 3 步：一键创建并拉起 Android 容器

直接执行一键创建命令（传入容器 ID、局域网静态 IP 和默认网关，**默认采用非特权安全模式**）：

```bash
# 语法: pve-create-redroid <容器VMID> <静态IP/掩码> <默认网关> [CPU核数] [内存MB] [SwapMB] [磁盘GB] [模板路径] [非特权标志]
# 示例 1：默认以非特权模式 (unprivileged: 1) 创建 CT 201
pve-create-redroid 201 192.168.100.201/24 192.168.100.1 8 4096 1024 32 /var/lib/vz/template/cache/redroid13_x86_64_pve_template_v0.0.4.tar.zst

# 示例 2：以特权模式 (unprivileged: 0) 创建（若需要直通特殊内核节点）
pve-create-redroid 201 192.168.100.201/24 192.168.100.1 8 4096 1024 32 /var/lib/vz/template/cache/redroid13_x86_64_pve_template_v0.0.4.tar.zst 0
```

命令会启动容器并轮询 Android 开机状态，实际耗时取决于镜像、主机和资源，以 `sys.boot_completed=1` 为准。失败时先查看 PVE 任务日志，不要据此自动删除已有 CT。

---

### 第 4 步：连接与预览控制

在局域网内任意客户端电脑（Mac / Windows / Linux）终端中，直接通过原生 ADB 即可连接与投屏：

```bash
# 1. 局域网直连 Android 实例 (标准 5555 端口)
adb connect 192.168.100.201:5555

# 2. 原生低延迟画面投屏与键盘触控 (推荐开源工具 scrcpy)
scrcpy -s 192.168.100.201:5555
```

<p align="center">
  <img src="assets/settings_screen.png" width="45%" alt="Android 13 Settings (Unprivileged Mode)" />
  <img src="assets/unprivileged_screen.png" width="45%" alt="Android 13 Launcher (Unprivileged Mode)" />
</p>

---

### 可选：CloudPhone 管理台开通与网页控制

[ScrcpyOverWebRTC](https://github.com/hqw700/ScrcpyOverWebRTC) 提供 CloudPhone 管理台，可与本项目的 Android 模板和官方运行时配合，集中开通、启停和查看 PVE 云手机，并通过浏览器进行 WebRTC 投屏与键盘、触控操作。管理台部署方式见[该项目说明](https://github.com/hqw700/ScrcpyOverWebRTC#readme)。

1. **准备 PVE 节点**：安装本项目官方运行时，将匹配的 Android 模板下载到节点的模板存储。使用支持本项目运行接口的 CloudPhone 版本；DHCP 需配套镜像，并通过实际模板能力检查。
2. **接入集群**：进入管理台的“PVE 容器编排 → PVE 集群设置”，配置目标节点的 PVE API 与 SSH 连接，确认连接指向同一节点，并完成运行环境预检。
3. **开通实例**：点击“开通新实例”，选择集群、镜像模板、系统盘存储、CPU/内存、分辨率与 GPU 模式，配置网桥及 DHCP 或静态地址，核对概览后提交。
4. **管理与控制**：在 PVE 实例列表查看任务结果、资源和启停状态；待 Android 开机、网络就绪且 Agent 注册后，进入“虚机”页面查看画面并打开浏览器直控。

本项目维护 Android/PVE 基础运行规则；CloudPhone 管理台维护资源编排、自己的 Agent 与连接配置。原生 PVE 创建、启停和 ADB/scrcpy 路径仍可独立使用，管理台及其 Agent 是可选集成。接入细节见[管理台接入契约](docs/integrations.md)。

**开通原生云手机：选择模板、规格、显示参数与网络。**

![CloudPhone 开通 PVE 原生云手机，选择 redroid-pve 模板、宿主 GPU 和 DHCP](assets/cloudphone-provision.png)

**PVE 实例管理：查看节点资源、实例状态并执行启停。**

![CloudPhone PVE 实例管理与云手机侧边控制面板](assets/cloudphone-pve-instances.png)

**虚机列表与浏览器直控：查看多台设备画面并操作选中的云手机。**

![CloudPhone 虚机列表和 WebRTC 浏览器控制界面](assets/cloudphone-web-control.png)

截图由实际管理台提供，节点、地址、资源和显示参数仅为示例；管理台预设与原生脚本默认值分别管理。画面展示不代表所有应用或硬件组合均已验收，兼容范围仍以[版本发布说明](docs/releases/v0.0.4.zh-CN.md)为准。

---

## 3. 非特权运行模式 (`unprivileged: 1`) 技术深度解析

在以往的实践中，Android 容器必须依赖 `--privileged` 运行，否则在 Linux 6.x / PVE 8.x 环境下会遭遇各种内核崩溃与权限拒绝。本项目深入 AOSP 源码，攻克了四大核心壁垒，实现了完整的非特权安全运行：

1. **User Namespace 下原生 BinderFS 兼容 (`0002-patch`)**：
   Linux 内核自 5.0 起原生允许在非特权 userns 下挂载 `binderfs`，但 AOSP 官方 `init.rc` 硬编码了 `stats=global` 选项（此选项要求宿主全局 `CAP_SYS_ADMIN`）。本项目移除此限制后，非特权容器内部可原生、独立创建并管理全套 `binder`、`hwbinder` 与 `vndbinder`。
2. **解除进程优先级与调度配额阻断 (`RLIMIT_NICE: 40`)**：
   Android Framework（`SystemServer.java`）在初始化时强制尝试通过 `Process.setThreadPriority()` 提升系统线程优先级为负值（如 `-2`、`-10`）。非特权环境下 Linux 默认禁止降低 nice 值，会导致抛出 `SecurityException` 崩溃自杀。通过在 LXC 配置注入 `lxc.prlimit.nice: 40`，赋予容器最高优先级调度范围，原生化解冲突。
3. **消除属性存储区溢出导致的 SIGBUS 闪退 (`autodev 128MB`)**：
   Android Bionic 属性存储区（Property Area）每个上下文文件需分配 128KB 共享内存。LXC 默认 `autodev` 分配的 `/dev` tmpfs 仅 500KB，创建第 5 个属性上下文时即耗尽空间，在写内存时触发缺页致命异常 `SIGBUS (signal 7)`。本项目显式为 `/dev` 提供 128MB tmpfs，彻底消除隐患。
4. **移除 BpfMap 构造函数硬编码 `abort()` 缺陷 (`0005-patch`)**：
   在非特权容器下宿主 eBPF 被安全策略限制，上层系统库（如 `libmeminfo`、`libgpuwork`）本具备回退降级逻辑，但底层 `BpfMap.h` 的构造函数硬编码了 `if (mMapFd < 0) abort();`，导致 `gpuservice` 与 `system_server` 崩溃死循环。本项目将其修正为标准降级返回，实现无 eBPF 场景下的平稳运行。

---

## 4. 核心启动参数定制

Android 的启动参数在容器配置文件中通过 **`lxc.init.cmd`** 指定。

编辑配置文件：`nano /etc/pve/lxc/<VMID>.conf`，修改对应行后重启容器（`pct reboot <VMID>`）即可生效：

```ini
lxc.init.cmd: /init androidboot.hardware=redroid androidboot.redroid_gpu_mode=guest androidboot.redroid_width=1080 androidboot.redroid_height=1920 androidboot.redroid_dpi=320 ro.boot.redroid_fps=60
```

| 参数项 | 说明 | 推荐可选值 |
| :--- | :--- | :--- |
| **`androidboot.hardware`** | **必填**，硬件平台标识 | `redroid` |
| **`androidboot.redroid_gpu_mode`** | 图形渲染模式 | **`guest`**：纯 CPU 软件渲染（SwiftShader，零宿主 GPU 依赖，极其通用安定）<br>**`host`**：直通宿主机 GPU 硬件渲染（需宿主机挂载 `/dev/dri`） |
| **`androidboot.redroid_width`** | 屏幕横向分辨率 | 常用：`1080`、`720` |
| **`androidboot.redroid_height`** | 屏幕纵向分辨率 | 常用：`1920`、`1280` |
| **`androidboot.redroid_dpi`** | 屏幕像素密度 DPI | 常用：`320`、`480`、`240` |
| **`ro.boot.redroid_fps`** | 屏幕刷新率帧率 | 常用：`60`、`30` |

---

## 5. 关键安全加固原理 (为什么需要 Hook？)

在特权容器（`unprivileged: 0`）模式或部分直通场景下，Android 容器直接共享宿主机的 `/sys` 虚拟文件系统，存在两大系统级冲突，本项目的加固 Hook 充当了坚固的**护城河**：

1. **防止 Android 破坏 PVE 集群文件系统 (`pmxcfs`)**：
   * PVE 宿主机的 `/etc/pve` 及 Web 认证由基于 FUSE 运行的 `pmxcfs` 承载。
   * Android 原生存储守护进程 `vold` 在初始化以及关机时，会执行 `AbortFuseConnections()` 扫描 `/sys/fs/fuse/connections` 并向所有控制节点写入 `1`。
   * **防御**：`redroid-pve-hook.sh` 在挂载期用只读的独立 1MB tmpfs 覆盖容器内的 `/sys/fs/fuse`，彻底切断 `vold` 破坏宿主机的通道。
2. **防止 Android 休眠物理宿主机**：
   * Android 电源服务（`system_suspend`）息屏时会向 `/sys/power/state` 写入 `mem`，特权容器下会直接导致整台 PVE 物理服务器睡眠断网。
   * **防御**：Hook 将容器内的 `/sys/power/state` 重定向绑定到虚拟空文件，封死休眠指令。
3. **输入设备直通与网络自愈**：
   * 自动在容器内创建 `/dev/uinput` 设备节点（授权 0666），保障 `scrcpy` 鼠标触控与按键无缝映射；
   * `redroid-hook.sh` 在容器 `post-start` 阶段利用 `nsenter` 毫秒级写入静态 IP，避免 Android 触发 `IpClient` NPE 崩溃死循环。

---

## 6. 多版本与多架构支持规划 (Roadmap)

本项目计划逐步扩展对更多主流 Android 版本及 CPU 架构的支持：

| Android 版本 | API 级别 | x86_64 架构 | ARM64 架构 | 状态 |
| :---: | :---: | :---: | :---: | :---: |
| **Android 13** | API 33 | ✅ 官方支持 (支持非特权) | 🔄 规划中 | **验收范围见 v0.0.4 发布说明** |
| **Android 11** | API 30 | 🔄 适配中 | 🔄 规划中 | 极低内存挂机首选 |
| **Android 14** | API 34 | 🔄 规划中 | 🔄 规划中 | 高版本兼容性首选 |
| **Android 15** | API 35 | ⏳ 评估中 | ⏳ 评估中 | 前沿特性跟进 |

---

## 7. 从源码自主编译指南 (开发者)

如果希望基于官方 AOSP 源码完全自主编译包含非特权适配补丁的模板：

```bash
# 1. 初始化 AOSP 13.0.0_r82
repo init -u https://android.googlesource.com/platform/manifest -b android-13.0.0_r82 --depth=1 --git-lfs
git clone https://github.com/remote-android/local_manifests.git .repo/local_manifests -b 13.0.0
repo sync -c -j16

# 2. 打入官方 redroid 基础补丁
git clone https://github.com/remote-android/redroid-patches.git
./redroid-patches/apply-patch.sh .

# 3. 打入本项目 PVE 与非特权适配补丁 (统一自动化脚本，支持自动探测与幂等跳过)
git clone https://github.com/hqw700/redroid-pve.git
./redroid-pve/apply-patch.sh .
# 注：如需还原卸载补丁，可执行: ./redroid-pve/apply-patch.sh -R .

# 4. 编译系统
source build/envsetup.sh
lunch redroid_x86_64-userdebug
m -j$(nproc)

# 5. 将打包脚本放到实际 AOSP 根目录，使路径检测正确
install -m 0755 /path/to/redroid-pve/build/mk-pve-template.sh ./mk-pve-template.sh
# 运行前先阅读 docs/development.md：脚本会更新 latest，且可能自动分发至 pve-155h
# 仅在已确认允许这些输出和分发动作时执行
bash ./mk-pve-template.sh redroid13_x86_64_pve_candidate.tar.zst
```

---

## 8. 许可证

本项目采用 [Apache-2.0 License](LICENSE) 开源协议。
ReDroid 是 [remote-android](https://github.com/remote-android) 组织的开源项目，遵循其官方许可协议。

## 面向原生 PVE 和管理台的统一运行接口（API 1）

运行脚本单独版本化；已有静态网络功能不要求重编镜像，DHCP 的镜像升级要求见下文。先执行 `sudo ./deploy/install-hooks.sh`；安装时保留 `local` 存储已有 content，只追加 `snippets`。

```bash
pve-configure-redroid --version
pve-configure-redroid 201 --gpu-mode guest --width 720 --height 1280 --dpi 320 --fps 60 --json
pve-configure-redroid 201 --gpu-mode guest --dry-run --json
pve-create-redroid 202 192.168.100.202/24 192.168.100.1 4 4096 1024 32 "" 1 guest --no-start
```

`pve-configure-redroid` 只为已有的**停止容器**应用官方运行配置：读取实际特权模式、更新 Android/PVE 运行规则，保留无关挂载和快照，不创建、不启停、不销毁容器。遇到其他 PVE hookscript 时明确拒绝覆盖，需先安排 Hook 链接。额外启动参数限定为独立的 `androidboot.*=value` 或 `ro.boot.*=value`。宿主 GPU 模式要求渲染节点存在；无 GPU 主机使用 guest 模式。

原生 PVE 界面用户创建停止的 CT 后应用该配置，即可继续在 PVE 中正常启停，不需要 CloudPhone 或 Agent。命令行 `pve-create-redroid` 保留原有位置参数及非特权默认值，但现在遇到已有 VMID 会拒绝执行，不再自动销毁；`--no-start` 方便调用方追加集成挂载后再自行启动。

第三方管理台通过 PVE API 管理 CPU/内存/磁盘，调用此官方配置接口，然后仅添加自己的集成挂载。Android 基础设备、GPU、网络、FUSE 和启动适配始终由本仓库维护。

回归测试：`python3 -m unittest discover -s tests -v`。单元测试不能替代真实 PVE 上的硬件与开机验证。

原生创建脚本可用 `--storage <存储ID> --bridge <网桥名>` 指定系统盘存储和网桥，也可设置 `REDROID_PVE_STORAGE`、`REDROID_PVE_BRIDGE`；未指定时保留原有 `local-lvm` / `vmbr0` 默认值。

### DHCP 自动获取 IPv4（运行脚本 1.1.1 + 镜像网络 API 1）

DHCP 获取、续租、租约过期、DNS 和路由由 **Android 自带的 IpClient/DhcpClient** 管理。PVE 只提供网卡；容器停止时，这些进程随容器退出，没有宿主 DHCP 守护进程需要维护。不依赖 CloudPhone 或 Agent，也不要求新版 PVE 的 `host-managed` 功能。

DHCP 需要镜像同时包含补丁 `0007-native-dhcp-ipconfigstore.patch` 和 `0008-alarm-fallback-listener-delivery.patch`。旧版镜像中的 ipconfigstore 只会写静态配置；**仅更新宿主脚本不足以启用 DHCP**。原有静态网络继续兼容。

```bash
# 检查下载到 PVE 的实际镜像，旧镜像会明确拒绝
pve-configure-redroid --check-dhcp --template /var/lib/vz/template/cache/redroid-dhcp.tar.zst
# 地址、网关和 DNS 都由现有 DHCP 服务提供
pve-create-redroid 203 dhcp - 4 4096 0 32 /var/lib/vz/template/cache/redroid-dhcp.tar.zst
# 指定资源时，用 - 占据原网关参数位置；也支持 --no-start
pve-create-redroid 204 dhcp - 4 4096 0 32 /var/lib/vz/template/cache/redroid-dhcp.tar.zst 1 guest --no-start --bridge vmbr0
# 查询实际地址；等待获取成功，超时返回非零状态
pve-configure-redroid 203 --network-status --wait-network 40
```

原生 PVE 界面中选择 DHCP 后，在停止的 CT 上执行 `pve-configure-redroid <VMID> --json`。它会从 `net0` 推导 `androidboot.redroid_net_mode=dhcp`，并移除宿主 DHCP 管理标志，保证只有 Android 一个 DHCP 客户端。不要同时填写静态网关。接入网桥/VLAN 必须能访问 DHCP 服务。

原生创建命令在分配磁盘之前检查镜像；挂载 Hook 还会在启动前再次校验镜像能力，避免 GUI 用户绕过检查后因旧镜像启动失败。现有位置参数、默认静态地址和非特权默认值保持兼容。实现、升级及验收见 [网络说明](docs/networking.md)。
