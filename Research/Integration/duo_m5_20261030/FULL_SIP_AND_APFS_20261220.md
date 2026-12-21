# Duo 的 Hypervisor DFU 恢复、普通用户安装与 SIP 验证范围

2026-12-20。对照上游 [3.0.0](https://github.com/Lakr233/vphone-cli/releases/tag/3.0.0)、[3.1.0](https://github.com/Lakr233/vphone-cli/releases/tag/3.1.0) 和 [3.1.1](https://github.com/Lakr233/vphone-cli/releases/tag/3.1.1)。代码比对以 3.1.1（`ca6644837`）为准。本地 `duo-integration-20261030` 的 HEAD 为 `692a6398`。比对时，工作区的恢复实验和两个未跟踪文件与本地保存的 `1290e322c` 一致。

上游 3.0 统一了启动与恢复后端。3.1 增加了普通用户安装与更新固件的路径。两项改动可以分别验证。上游 3.1 的 Launchpad 仍通过特权辅助程序执行部分固件操作。下文的免 `sudo` 结论仅适用于独立 CLI。

## 集成前的启动与恢复

上游要求实体 Apple Silicon Mac、M3 或更新芯片、macOS 15.2 或更高版本。`vphone-cli` 调用同一 Bundle 内的 `vphone-hv`。后者使用 [Hypervisor.framework 的公开授权](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.hypervisor)，由用户态虚拟机监控器管理虚拟 CPU、内存和虚拟设备。网络由 `VPhoneUserspaceNetwork` 处理。该路径不依赖 PV=3 私有授权或 AMFI 允许列表。

| 阶段 | 上游 3.1.1 | 本地 Duo 集成前 |
| --- | --- | --- |
| 普通启动 | 从 Preboot 提取固件到 `hv-fw/`，由 `vphone-hv` 直接加载 | 已有实现。`VPhoneBackend.default(for:)` 对 `iPhone19,4` 仍选 `pv3`。已恢复且已完成安装的机器可用 `vm launch <name> --backend hypervisor` 单次覆盖。 |
| 从 IPSW 恢复 | `vphone-hv` 以 DFU 模式运行 OpenAVB，使用 OpenSEP 和每台机器独立的 VirtualUSB 接口 | `main.swift`、`VPhoneVirtualMachineLaunchCommand` 和 `VPhoneHypervisorBootPlanner.validateUnsupportedOptions` 限制 Hypervisor DFU。`VPhoneVirtualMachineCreator.requireDFULauncher()` 和 `VPhonePCCGPURecovery` 显式选择 PV=3。 |
| 安装与更新 | 普通用户可执行 `cfw install`、`cfw update-environment` 和 `cfw update-kernel` | `VPhoneCustomFirmwareInstaller.elevate` 和 `run` 都要求 root，挂载调用 `/sbin/mount_apfs`。 |
| 恢复镜像合并 | `minimal` 支持普通用户重建镜像 | `VPhoneFirmwareCommand` 对需要合并恢复镜像的选择检查 `geteuid()`。 |

上游 [创建流程](https://github.com/Lakr233/vphone-cli/blob/3.1.1/VPhoneExecutable/VPhoneCommand/VPhoneCommand/VirtualMachine/VPhoneVirtualMachineCreator.swift#L572-L628) 用 `VPhoneBootCommand(config:dfu:)` 启动 DFU，按 VM 目录和 ECID 探测设备，再调用 `VPhoneRestoreService.restore`。[VPhoneUSBSocketScope](https://github.com/Lakr233/vphone-cli/blob/3.1.1/VPhoneExecutable/VPhoneCommand/VPhoneRestore/VPhoneRestore/Support/VPhoneUSBSocketScope.swift) 将 DFU 和 Recovery 通信送到 `vphone-usb.sock`，将 Restore OS 的 usbmuxd 通信送到 `vphone-usbmuxd.sock`。恢复成功后使旧的 `hv-fw/` 缓存失效。空白磁盘的 DFU 启动无需预先读取 Preboot。

本地[直接引导 RestoreRamDisk 的 Run 24](UPSTREAM_SYNC_20261219.md) 在 `0x68B (seal_system_volume)` 失败，原因未查明。该轮未执行 `cfw install`。安装阶段的 APFS 回写无法验证该失败的原因。上游[恢复记录](https://github.com/Lakr233/vphone-cli/blob/3.1.1/Research/Restore/hypervisor_blk_indirect_descriptors.md)在 M4、macOS 27.2、12 GB 客户机内存下，使用同一机型和固件组合（`iPhone19,4`、`24B91020`、`23E5207q`）完成 DFU 恢复。该记录中的 VirtIO 间接描述符修复针对 `fixup_var` 内存分配错误。

## APFS 文件操作与权限

上游继续使用 macOS 原生 APFS 驱动完成文件增删、目录操作和块分配。新增的 Swift 代码负责读取和回写未加密卷中 inode 的 UID、GID 和权限位。宿主机仍会挂载镜像。若要求镜像完全不进入宿主机文件系统，这套实现不满足该要求。

1. [安装器](https://github.com/Lakr233/vphone-cli/blob/3.1.1/VPhoneExecutable/VPhoneCommand/VPhoneCommand/Firmware/VPhoneCustomFirmwareInstaller.swift#L408-L545) 优先在同卷的私有工作目录中克隆 `Disk.img`。挂载前分别读取 System、xART 和存在的 Preboot 卷，建立 `VPhoneAPFSOwnershipLedger`。部分流程允许克隆失败后原地操作，不能把失败回滚视为所有路径的保证。
2. 普通用户用 `diskutil mount` 和 `nosuid,nodev,noowners,nobrowse` 挂载。`noowners` 下的 `stat` 不能提供客户机真实属主，新建文件在磁盘上可能是 `99:99`。[VPhoneConfinedDirectory](https://github.com/Lakr233/vphone-cli/blob/3.1.1/VPhoneKit/VPhoneCoreKit/Process/VPhoneConfinedDirectory.swift) 通过目录文件描述符和 `openat` 限制路径访问，按 inode 记录目标权限。安装器还从 AppleArchive 头读取归档文件的权限。
3. 卸载卷并弹出磁盘后，[VPhoneAPFSInodeTable](https://github.com/Lakr233/vphone-cli/blob/3.1.1/VPhoneKit/VPhoneCoreKit/Firmware/VPhoneAPFSInodeTable.swift#L193-L332) 更新 inode 的定长字段，按节点格式处理校验和并执行 `fsync`。使用克隆时，安装器成功后通过重命名替换原镜像。加密卷返回 `encryptedVolumeUnsupported`。此过程不访问受 SEP 保护的 Data 和 User 卷。
4. `minimal` 还需要在恢复前按源镜像分区结构创建区分大小写的 APFS 目标镜像，合并文件，重建 `mtree` 中的权限并封印。3.1.1 的 #1116 在普通启动时传递系统卷根哈希和快照名。该修复针对首启阶段。

## 本机验证

macOS 27.0，Xcode 26.4，普通用户。宿主机 `csrutil status` 为 `unknown (Custom Configuration)`，其中 `Debugging Restrictions: disabled`。本次未更改宿主机设置，未启动或恢复现有 VM。

| 检查 | 结果 |
| --- | --- |
| 工作区已有 Debug Bundle | `codesign` 列出的 `vphone-hv` 授权只有 `com.apple.security.hypervisor`。`host preflight --backend hypervisor` 通过。`vm launch` 同时指定 `--dfu --backend hypervisor` 时，参数检查拒绝执行。 |
| 上游 3.1.1 的独立 VPhoneKit 副本 | `APFSInodeTableTests` 与 `ConfinedDirectoryTests` 共 20 项通过。 |
| 本地 `1290e322c` 的独立 VPhoneKit 副本 | 仅移入下列四个文件的差异，同一组 20 项通过。包含 GPT 多卷、无分区容器、多层 B 树的写入与 `fsck_apfs -n` 检查、加密卷拒绝、模拟封印节点及路径访问限制。 |
| 合并范围 | `git merge-tree --write-tree --name-only --no-messages 1290e322c ca6644837` 列出 80 个冲突文件，其中 30 个在 `Documents/`。对 #1100 第一父提交至合并提交的代码和测试差异逐文件执行 `git apply --check`，18 个中 15 个通过。其余为 `VPhoneCustomFirmwareInstaller.swift`、`VPhoneVirtualMachineCreateCommand.swift`、`VPhoneVirtualMachineCreator.swift`。 |

可在含这两个提交的仓库中导出已验证的四个文件差异。以下命令只检查差异能否应用，不写入工作树。

```sh
git diff 1290e322c ca6644837 -- \
  VPhoneKit/VPhoneCoreKit/Firmware/VPhoneAPFSInodeTable.swift \
  VPhoneKit/VPhoneCoreKit/Process/VPhoneConfinedDirectory.swift \
  VPhoneKit/VPhoneCoreKitTests/Firmware/APFSInodeTableTests.swift \
  VPhoneKit/VPhoneCoreKitTests/Process/ConfinedDirectoryTests.swift | git apply --check
```

## 建议集成顺序

1. **先验证标准 DFU 恢复。** 比对时 `codex/duo-dfu1072` 已在合并 #1072，索引仍有 16 个未解决文件。优先对照 #1067、#1072、#1082（长套接字路径）和 #1089（VirtIO 间接描述符）。在空白测试机上验证 `vm launch --dfu` 和 `vm create` 都启动 `vphone-hv`，确认恢复日志出现 `Status: Restore Finished`。保留直接引导 RestoreRamDisk 的实验记录。
2. **接入普通用户安装。** 对照 #1100、#1106、#1111 和 #1116。除上述四个文件外，在安装器接入分卷权限记录和卸载后的回写，保留 Duo 对视频解码器与缓存元数据成对更新的克隆检查。同步迁移 PCC 只读挂载、Cryptex 合并、更新流程及 CLI 帮助。验证安装与两种更新后的权限、失败时原镜像状态、再启动及 `vphoned` 健康检查。
3. **验证 Duo 后再切换默认值。** 在完整 SIP、非 root 环境验证从 IPSW 创建、模板克隆、内外屏切换、截图、触控、相机、停止和重启。上游 #1088 删除了 `--backend`、PV=3 和桥接网络。若保留本地双后端，需同步调整 Launchpad 的 DFU 预检、模板和启动参数。若采用上游单后端，需同步迁移 Launchpad 与 Bundle 的版本约束及原有机器配置。

## Duo 集成与实测

本分支按组件移植上游 3.1.1（`ca6644837`），保留 PV=3、Duo 双屏与 AutoPhone 的现有接口。Launchpad 与 Bundle 采用本分支配套版本 2.23.0。上游 3.1.1 的单后端 CLI 不接受本分支的 `--backend` 参数。

### 标准 DFU 恢复

实验使用独立机器目录、64 GB 空白磁盘、4 个虚拟 CPU 和 8 GiB 内存。固件来自此前准备的 iPhone19,4 恢复目录，沿用已有的补丁计划。此次未重新下载或修补 IPSW。主机为 macOS 27.0，`csrutil status` 报告自定义配置，调试限制已关闭。本轮不能验证完整 SIP。

1. 使用 3.1.1 对应的 OpenAVB 和 OpenSEP，执行 `vphone-cli vm launch duo1 --backend hypervisor --dfu`。使用标准 DFU 流程，未使用 `--restore-ramdisk`。
2. 在同一独立机器库内执行 `vphone-cli restore duo1`。DFU 和 Recovery 使用机器目录内的 `vphone-usb.sock`，Restore OS 使用 `vphone-usbmuxd.sock`。
3. `0x068B seal_system_volume` 于 11:15:47 UTC 开始，11:17:11 UTC 结束。客户机记录 `CHECKPOINT FINAL-MONITOR:(SUCCESS)`。恢复命令输出 `Status: Restore Finished`，退出码为 0。恢复记录为 iOS 27.2（24B91020）与 cloudOS 26.4（23E5207q），补丁收据记录 106 项启动链补丁。
4. 停机后克隆测试机目录，单独保留恢复完成、尚未安装 CFW 时的磁盘和 SEPStorage。此前直接引导 RestoreRamDisk 的失败原因未查明。

### 主机预检与后端选择

本机的 `machdep.cpu.brand_string` 返回 `Apple M1`。单独移植上游的嵌套 EL2 检查后，`host preflight --backend hypervisor` 在刚完成标准 DFU 的同一台主机返回 `vphone-hv needs an Apple M3 chip or newer.`。本分支的 `vphone_hv_main.c` 调用 `hv_vm_create(NULL)`。本次移植保留 macOS 15.2、嵌套虚拟机环境和启动程序检查，不把嵌套 EL2 查询结果作为拒绝启动的条件。此结果不能推断其他芯片或固件组合的兼容性。

独立 CLI 的普通启动和 DFU 启动均按本次 `--backend`、清单 `backend`、机型默认值的顺序选择。Duo 未指定后端时仍使用 PV=3。对新机器可用 `vm create <name> --device iPhone19,4 --backend hypervisor` 指定后端。对已停止的机器，`vm config <name> --backend hypervisor` 保存选择。上述实测使用分步命令，未运行端到端的 `vm create` 或模板克隆。

### 普通用户安装与更新

安装使用已有的 `standard` 选择。下列命令由同一非 root 账号运行，未执行 `sudo`。安装后检查恢复记录和 `hv-fw/root_hash.img4`，后者为 6,078 字节。在停止的虚拟机上，分别对安装后和两项更新后的磁盘制作 APFS 克隆，只读挂载克隆以取得文件的 inode 编号，卸载并弹出后使用 `VPhoneAPFSInodeTable.readVolumeInodes` 从磁盘读取实际权限。

| 操作 | 结果 |
| --- | --- |
| `cfw install duo1 --keep-artifacts` | 退出码 0。System 卷含 477,684 条 inode 记录，`/usr/bin/vphoned` 的 UID、GID、权限分别为 0、0、0755。 |
| `vm launch duo1 --headless` | 使用已保存的 Hypervisor 后端。客户机 `device.info` 返回 iPhone19,4、iOS 27.2.0 和 24B91020。虚拟相机测试收到前后摄像头的帧，AutoPhone 进程查询成功。两次双屏测试均超时，`display.orientation` 的 `degrees` 为空，`display.capture_active` 返回 `FrontBoard did not provide an active layout`。随后 `vm stop duo1` 和启动进程均以 0 退出。 |
| `cfw update-kernel duo1` | 退出码 0。日志报告 `Preboot kernelcache already matches the patched one`，没有改写不同版本的内核。 |
| `cfw update-environment duo1` | 退出码 0。System 卷含 477,679 条 inode 记录，`/usr/bin/vphoned` 的 UID、GID、权限仍为 0、0、0755。 |

### 更新后启动与双屏

第二次使用图形界面启动。客户机连接到 `vphoned`，CoreAnimation 枚举到外屏 ID 1 和内屏 ID 7。初期的 `display.layout` 报告 `geometry_available = 0`、`interface_orientation = 0`，两张 `screen.screenshot` 截图为黑屏。控制接口间歇性报告 `incompatible guest API`。停止时客户机完成 APFS 卸载，主机在 15 秒等待期结束后关闭虚拟机。

第三次启动使用 6 个虚拟 CPU、8 GiB 内存和无窗口模式。将上游 #1115 的健康检查调度优先级移植到本地队列，保留请求合并、超时和队列上限。主机对非 200 的健康检查响应单独报告 HTTP 状态码。`/v1/health` 与 `device.info` 中的 `binary_hash` 均匹配本次构建的 `.vphoned.signed`。本轮同时改变了多个条件，前两轮超时及黑屏的原因未查明。

客户机仍在初始语言选择页。`display.orientation` 起初返回空值，约 3 分 40 秒后返回 0°，`display.capture_active` 也返回有效结果。`run-display-live.zsh` 所需的 `com.apple.Preferences` 启动请求被拒绝，完整的“设置”测试未通过。另在初始界面分步调用 `display.posture`、`display.metrics`、`display.orientation`、`screenshot` 和 `display.geometry`。等待内屏的第一次 15 秒检查超时，后续读到折叠角 180°，角度和尺寸均匹配。未放宽仓库中该测试的超时或几何校验。

| 屏幕 | 屏幕 ID | 输入方向 | PNG 像素 | JPEG 预览像素 |
| --- | --- | --- | --- | --- |
| 外屏 | 1 | 0° | 1398×2034 | 466×678 |
| 内屏 | 7 | 90° | 2853×2007 | 951×669 |
| 折回外屏 | 1 | 0° | 1398×2034 | 466×678 |

无窗口模式通过 `input.touch` 发送滑动事件。内外屏均返回预览，但前后截图未观察到语言列表位移。直接调用 `input.swipe` 返回成功，外屏列表仍未移动。

第四次启动在独立构建中对照窗口模式使用的 VirtIO 触控设备。确认外屏已唤醒且显示语言列表后，在外屏从 (555, 1530) 滑动到 (555, 1005)，持续 700 ms。操作前、操作后和延迟复查的三张 PNG 的 SHA-256 均为 `059fa068d7d3fd9556e98b490dd59093abac1fe2df61acaecdede27f609591d7`。此改动未改善实测结果，已撤回。两条路径在初始设置页都未确认滑动生效，原因未查明。未代用户完成系统设置。Duo 的默认后端保持不变。

### AutoPhone 和虚拟相机

- `processes.list` 在独立客户机返回 SpringBoard、backboardd 和 vphoned 的进程记录。自动化接口返回有效的内外屏无损截图和 JPEG 预览。未运行外部 AutoPhone 客户端。
- `run-camera-live.zsh` 使用合成图片验证了前后摄像头回执。新版客户机上的两路帧编号都是 243，停止后 5.28 秒内保持不变。
- 原始 `--video` 用例以 15 fps 播放，前三次没有在 8 秒内检测到足够的亮度变化，分别为 0、2、0 次。前两轮日志记录相机通道重连。将临时测试副本的目标帧率改为 5 fps 后，两种停止策略均通过。随后复测原始 15 fps 程序，两路均检测到 3 次亮度变化。先替换中性画面再停止时，帧从 293 变为 320，停止后第 321 帧保持 5.21 秒。直接使用 `keep_last` 时，帧从 324 变为 381，停止后保持 5.18 秒。此前失败的原因未查明。未改变仓库中的帧率或计时条件。
- 最后两轮均通过 `vm stop duo1` 停机。末轮记录 `ApplePSCI - system off` 和 `Guest stopped (stopped)`，测试机目录中的控制和虚拟设备套接字均已清理。

### 构建与测试

- `VPhone` 和 Launchpad Debug 构建成功，Bundle 校验通过。未安装或替换用户的 Launchpad 和机器库。
- `VPhoneRestoreTests` 92 项、`VPhoneCoreKitTests` 1,103 项、`CryptexRootlessMergeTests` 11 项通过。APFS 临时镜像测试包含 `fsck_apfs` 校验。
- `test-power-source`、`test-blkio` 通过。普通构建、ASan/UBSan 与 TSan 测试均跳过了缺少 `qemu-nbd` 的可选互操作用例。
- Launchpad 的 Bundle 名称、启动准入、固件准入、模板测试均通过。双屏 CLI 配置回归、自动化截图、相机、AutoPhone Shell、健康检查以及客户机截图、布局、尺寸测试通过。客户机截图测试在沙箱内报告硬件 UUID 绑定失败，同一脚本在沙箱外通过，原因未查明。

## Hypervisor 触控复查

### 对照与复现

继续使用独立测试机 `duo1` 和 iOS 27.2（24B91020），未重新恢复系统。本轮只操作初始设置的语言列表和国家或地区选择页。对照上游 3.1.1 的 [#1098](https://github.com/Lakr233/vphone-cli/pull/1098)，对应窗口输入 `d52df95b1` 和客户机触摸屏注册 `de4580339`。

- PV=3 在 `VPhoneVirtualMachine.swift` 配置 `_VZUSBTouchScreenConfiguration`。iOS 26 及以上的普通窗口触控使用 `_VZMultiTouchEvent`。较早版本在客户机支持触控时使用 `input.touch`。单指边缘手势优先使用支持 `touch_edge` 的客户机。无窗口自动化直接使用 `input.touch`。
- Hypervisor 的 `vphone_hv_pci_media.c` 提供 `VirtIO Multi-Touch`。实测 `device.input_devices` 将其列为鼠标（用法页 1、用法 2）。更新前的测试机缺少触摸屏（用法页 13、用法 4）。窗口模式在 iOS 27.2 上把普通单指手势发送至 VirtIO。无窗口模式已使用客户机注入，但缺少供 backboardd 分派事件的触摸屏服务。
- 第五次启动时，外屏语言列表中从 (555, 1530) 滑到 (555, 1005)，持续 700 ms。比较左上角 (255, 900)、大小 600×900 的 PNG 区域，变化像素数为 0。直接调用 `input.swipe`，使用相同位置的点坐标，变化像素数仍为 0。实验排除了未显示列表的启动画面。
- 第六次启动仅更新客户机。HID 设备列表出现一个 `vphone touchscreen`，用法页 13、用法 4，`DisplayIntegrated` 为真。重复同一无窗口滑动，区域内变化 29,153 个像素，Español 行从约 457 点移至 188 点。AutoPhone MCP 点击 English 后显示国家或地区列表，点击返回后再次显示语言列表。
- 同一次启动，内屏滑动使 English 行从约 256 点移到 91 点。AutoPhone MCP 客户端报告 `upstream screenshot geometry/format refused: jpeg (951, 669), expected (466, 678)`。独立截图带有 `result.screen`，输入回执仅带 JPEG，客户端使用了 `capabilities.screen` 的配置尺寸。已执行的手势不能因预览校验失败而重放。

### 修复及验证方法

- `vp_touchscreen_start` 使用客体设备清单判断是否需要触摸屏。已有触摸屏时直接返回。首次枚举未出现目标设备时监听 HID 服务注册，收到后再核对清单。这样不依赖驱动加载时间，也不会仅凭空清单对 PV=3 注册触摸屏。iOS 16.6 原有标志文件继续独立生效。没有增加固件补丁或预设。
- 窗口在手指按下时选择路径。Hypervisor 连接到支持触控的 vphoned 后使用 `input.touch` 或 `input.touch2`。PV=3 保留原有版本判断。两种后端的 Duo 预览均由同一次活动面板截图生成 JPEG 和屏幕描述。未获得预览时保留原有的输入成功结果。没有修改 `capabilities.screen`、RPC 返回值、折叠显示路由或坐标变换。
- AutoPhone 使用相邻项目已安装的 `vphone-mcp`，指向独立机器的 `vphone.sock`。MCP 的虚拟环境缺少 Pillow，测试进程使用同一 AutoPhone 项目的已有依赖。协议为 `upstream_v1`，使用本地设备锁。未修改 AutoPhone 仓库及其安装环境。

### 窗口视图与回执

第七次启动使用窗口模式。启动后的 HID 查询先返回 6 个服务，VirtIO 驱动就绪后出现一个触摸屏。主机和客户机代理的 SHA-256 一致。内屏滑动回执的 951×669 JPEG 已通过未修改的 AutoPhone 校验。外屏和内屏的 `display.geometry` 均显示 `view_bounds` 和 `display_rect` 为 [0, 0, 0, 0]。此时 `VPhoneDisplayGeometry.normalizedPoint` 对任何输入都返回 (0, 0)。在语言列表外屏回归中，English、Español、Français、Deutsch、Русский 行的位移均为 0 点。

第八次启动只修改主机窗口的视图布局。Hypervisor 复用 `VZVirtualMachineView` 子类，但没有关联 VZ 机器。初始化时启用 `translatesAutoresizingMaskIntoConstraints`，使容器指定的视图尺寸参与 AppKit 布局。PV=3 的分支不变。启动时的外屏触控区域为 487.994×710 点。两次启动的 `vphoned` 哈希均为 `a8d4c24add3a3d85ec7ffbec19c3b893cd454629be1cf4daf11f3a7c89fde816`。

回归测试入口如下。最后一项只在独立测试机的初始语言列表已显示后运行。它会核对视图、屏幕编号、PNG、附带 JPEG 和至少两行文字的同向位移。已完成设置的测试机仍可用原来的英文“设置”用例。

```sh
zsh VPhoneDaemon/Tests/run-touchscreen-tests.sh
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-orientation-hold-tests.sh
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-automation-screenshot-tests.zsh
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-display-live.zsh "$socket" "$evidence" --setup-languages
```

### 第八次启动的窗口与 AutoPhone 实测

| 面板 | 输入方向 | 回执 JPEG | 滑动前后同名行的位移 |
| --- | --- | --- | --- |
| 外屏 ID 1 | 0° | 466×678 | 4 行上移 283–285 点 |
| 内屏 ID 7 | 90° | 951×669 | 3 行下移 268–270 点 |
| 折回外屏 ID 1 | 0° | 466×678 | 4 行上移 315–317 点 |

`run-display-live.zsh --setup-languages` 使用 Vision 读取截图中的文字坐标。测试要求在同一页面至少两行同向移动 60 点以上，位移差不超过 12 点。第八次启动的证据保存在本地 `.build/duo31/touch/live8`。

独立的 AutoPhone MCP 进程在外屏和内屏分别通过预览坐标 (114, 214) 和 (381, 258) 点击 English。两次都进入国家或地区选择页。外屏经 AutoPhone 点击 (418, 197) 返回，前后语言列表 JPEG 内容相同。内屏经原生窗口点击返回。内屏 AutoPhone 以 50 ms 和 700 ms 进行滑动，列表均有位移。第八次停机时客户机记录文件系统卸载，主机在 15 秒等待期结束后关闭虚拟机。

### 快速拖动

在 AppKit 窗口直接测试拖动时，部分拖动选中了起始行。独立 AppKit 测试视图使用相同起止坐标，收到 1–2 个移动事件，从按下到抬起用时不到 1 ms。使用 `input.touch_sequence` 在内屏做对照，每次都发送按下、一次移动、抬起。语言列表顶部从 (475, 256) 拖至 (475, 460)，不插入间隔时客户机报告总时长 0 ms，进入了 English 对应的地区页。返回后在按下和移动后分别等待 20 ms，总时长 48 ms，停留在语言列表。另一组从 (475, 225) 拖至 (475, 500)，总时长 4 ms 时选中 Română，总时长 48 ms 时向列表顶部滚动。

第九次启动在 Hypervisor 窗口的有序输入队列中对按下、首次移动、抬起分别设置 20 ms 的最短间隔。窗口从 (190, 603) 拖至 (189, 423) 的两次实测分别选中 Français 和滚动列表。该方案未能稳定消除误触，已撤回。单次误触时窗口实际收到的完整事件序列未记录，原因未查明。

第十次启动使用的实现只处理 Hypervisor 窗口的单指手势。若首次位移出现在按下后 1/60 秒内，且任一轴的位移达到该轴长度的 4%，则把该段线性分为 5 段。每个补充的移动事件在前一事件返回后等待 12 ms 发送。若首次位移只出现在抬起时，则在抬起前补上终点的移动事件。点击、小幅移动、后续移动、PV=3 及无窗口输入均不插入上述事件。阈值是本分支为稀疏事件设计的参数，尚未在其他主机或固件上验证。

### 最新构建复验与回归（第十一至第十三次启动）

使用同一套最新 Debug 构建（`vphoned` SHA-256 `a8d4c24add3a3d85ec7ffbec19c3b893cd454629be1cf4daf11f3a7c89fde816`，`vphone-hv` 构建于 21:10 后无改动）在独立测试机 `duo1` 上复验。恢复检查时，原第十次启动在 Apple 徽标处停滞且 FrontBoard 未返回初始布局，已通过 `vm stop duo1` 正常关停。第十二次启动期间同时运行了网站构建，再次出现 `IOFence: blocking wait timed out` 且未通过就绪检查，经 `vm stop duo1` 正常停机（`ApplePSCI - system off`）。第十一次与第十三次启动均未并发重负载，分别在 1 分 48 秒与约 1 分钟内就绪，HID 列表确认 `vphone touchscreen`（用法页 13、用法 4、`DisplayIntegrated = true`），窗口外屏触控区为 `487.994×710` 点。

- **快速拖动复验。** 当前终端进程未获得 macOS 辅助功能投递权限（`CGPreflightPostEventAccess() == false`），无法直接向 AppKit 窗口注入系统级鼠标拖动事件。除 `OrientationHoldTests`（26/26）覆盖 `DragStart` 与后端路由外，本次提取 `VPhoneGuestControl.DragStart` 与 12 ms 有序队列逻辑，通过 `vphone-vsock.sock` 对运行中的 `duo1` 直接重放三类 `<1 ms` 合并拖动：`coalesced1`（按下 + 单次大位移移动 + 抬起）、`coalesced0`（仅抬起携带位移）和 `coalesced2`（按下 + 两次移动 + 抬起）。第十三次启动在外屏连续 4 轮（总时长 105–128 ms，证据 `.build/duo31/touch/fast13-cover-rep1..4`）及内屏连续 6 轮（总时长 112–127 ms，证据 `.build/duo31/touch/fast13-inner-rep1..6`）全部正常滚动语言列表，未出现误选起始行；第十一次启动外屏重放（`drag11-cover-c1/c0`、`fast11-d1/d0/d2`）结果一致。真实 macOS 窗口的手工或已授权桌面自动化快速拖动仍有待人工或授权会话抽检。
- **外屏、内屏、再次合盖回归。** `run-display-live.zsh --setup-languages` 在第十一次启动（`.build/duo31/touch/live11`）和第十三次启动（`.build/duo31/touch/live13`）均全部通过：

| 启动 | 外屏 ID 1（`1398×2034` / `466×678`） | 内屏 ID 7（`2853×2007` / `951×669`，90°） | 折回外屏 ID 1（`1398×2034` / `466×678`） |
| --- | --- | --- | --- |
| 第十一次（`live11`） | 4 行上移 307–308 点 | 3 行下移 353–355 点 | 4 行上移 321–322 点 |
| 第十三次（`live13`） | 3 行上移 458–459 点 | 6 行下移 183–187 点 | 4 行下移 244–245 点 |

- **AutoPhone MCP 复验。** 独立 `vphone-mcp`（`upstream_v1`，`local_lock`）在第十三次启动的内屏（`inside13`、`short13`，JPEG `951×669`）完成截图、700 ms 上下滑动、点击 English 进入国家或地区页、点击 `(204, 72)` 返回语言页及 50 ms 快速上下滑动；折回外屏后（`cover13`，JPEG `466×678`）完成截图、700 ms 滑动、点击 English 进入国家或地区页及点击 `(418, 197)` 返回语言页；第十一次启动外屏（`cover11`）亦通过。所有内联预览均通过未修改的 AutoPhone 几何校验。第十三次启动停机时日志记录 `ApplePSCI - system off` 与 `[vphone] Guest stopped (stopped)`，`display-posture.plist` 恢复为 `closed`，控制与虚拟设备套接字均已清理。
- **PV=3、离线套件与遗留边界。** 本次复跑通过的离线与单元测试包括：`run-touchscreen-tests.sh`（覆盖 PV=3 延迟 USB 驱动不误注册虚拟触摸屏）、`run-orientation-hold-tests.sh`（26/26，覆盖 PV=3 在 iOS 18.6/26.5/27.2 保持原有分版本触控路由）、`run-automation-screenshot-tests.zsh`、`run-camera-automation-tests.zsh`、`run-mouse-mode-tests.sh`、`run-health-probe-tests.sh`、`run-display-layout-tests.sh`、`run-display-metrics-tests.sh`、`run-homepod-hid-tests.sh`、`run-autophone-shell-tests.zsh`、`run-health-tests.sh`、`display-config.zsh`、Launchpad 七组脚本（`BundleNames`、`LaunchAdmission`、`FirmwareAdmission`、`Templates`、`HostPolicy`、`LauncherPolicy`、`MachineRefresh`）、`codesign --verify --deep --strict`、`host preflight --backend hypervisor` 以及 `npm --prefix VPhoneWebsite run build`（同步 415 页、9 张图片，构建成功）。实机 PV=3 启动仍因当前 `vphone-vm`（CDHash `b2e3d3f348ee259b97e4f5d40b4ac7beef93cf54`）未加入 AMFI 允许列表而被拒，本次未执行 `sudo vphone-escalator allow`、未替换已安装的正式版 Launchpad（2.15.0），亦未修改宿主机 SIP。`duo1` 继续停留在初始设置语言列表，未代用户完成系统设置，完整系统界面（如“设置”主/详情双栏）验证仍待后续在已激活或克隆镜像上补测。

## M5 Pro 完整 SIP 实机验证与缺陷修复

2026-12-20 至 21 日，在 Apple M5 Pro、macOS 27.2（`26B123`）、Xcode 27.1（`27A9269`）、**完整 SIP（`csrutil status: enabled`）**、非 root 账号下，于独立机器库（`.build/m5-fullsip-20261220/machines`）对 `duo-integration-20261030`（自 `fe9fbd6d` 起步）完成端到端补验，复用本地缓存的 `iPhone19,4` 27.2（`24B91020`）与 `cloudOS` 26.4（`23E5207q`）IPSW，未触碰既有 `~/.vphone/machines/` 与已安装的 Launchpad。

### 端到端 `vm create` 与模板克隆（Full SIP、非 root）

1. **首轮 `vm create duo-m5-a --device iPhone19,4 --backend hypervisor`**：
   - `fw prepare`、`fw patch`、Hypervisor 标准 DFU 恢复（`Status: Restore Finished`）、免 `sudo` `cfw install`（含 APFS inode 权限回写与 `hv-fw` 预置）、免 `sudo` 离线裁剪（`standard/1/en,zh,zh-Hans` 删除 1.06 GB）以及 Template setup boot 的快照删除（`orig-fs.disabled.rn-*`）、跳过 Setup Assistant 与首次数据迁移稳定（230 s）均在 Full SIP 非 root 下直接通过。
   - 在 `c. remove system apps` 暴露出一处 **Swift 6.4 / Xcode 27.1 编译器特化符号碰撞缺陷**：`GuestSystemAppPolicy.validateBundleID` 的 `bundleID.unicodeScalars.allSatisfy(allowed.contains)` 将内联后的否定谓词特化到与 `GuestAutoPhoneShell.swift`、`GuestAutoPhonePackageInbox.swift` 中 `unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)` 完全相同的弱符号 `_$sSTsE8contains5whereS2b7ElementQzKXE_tKFSS17UnicodeScalarViewV_Tg504$ss7d2O6E38VSbs5Error_pIgydzo_ADSbsAE_pIegndzo_TRs0D0O0E0VSbs0J0_pIgydzo_Tf1cn_n`。链接器按首个 `.o` 折叠后，将 `validateBundleID` 的 `allSatisfy` 语义反转为 `contains`，导致全部 10 个合法 `com.apple.*` ID 被误报为 `is not a bundle identifier`。
   - **修复与复验**：将 `GuestSystemAppPolicy.validateBundleID` 改为显式 ASCII `utf8.allSatisfy` 闭包，并将 `GuestAutoPhoneShell.swift`、`GuestAutoPhonePackageInbox.swift` 的 `CharacterSet.contains` 参数改为显式闭包。重编后核对全部 `VPhoneDaemon` 目标 `.o` 文件已无碰撞的 `UnicodeScalarView` `_TR.*Tf1cn_n` 符号（新版 `vphoned` SHA-256 `f8387b5b52afcf4c8ff792ea09198ddc64ec6d0c4415daca6af9fbe2c60cab50`）。
2. **模板冻结与二次克隆**：
   - 对未完成构建执行 `vm template setup .building-13b02b31a9f1-... --backend hypervisor --window`：1 m 14 s 完成并冻结模板 `13b02b31a9f1`（19.70 GB；10/10 系统应用移除、137 项服务禁用、20 s 重启校验、4 s 停机）。
   - 执行 `vm create duo-m5-a --device iPhone19,4 --backend hypervisor` 自动命中模板 `13b02b31a9f1` 完成克隆与首启 `vphoned` 握手（总耗时 15 s）；执行 `vm create duo-m5-b --template 13b02b31a9f1 --backend hypervisor --skip-first-boot` 完成瞬时克隆（耗时 0.151 s）。两台机器均记录 `backend=hypervisor`、`bootROM=openavb`、`sepROM=opensep`、`templateMatch=current`。

### 英文 Settings 双栏界面回归与 `injectSwipe` 步进修复

- 在窗口模式启动 `duo-m5-a`（`vphoned` 13 s 就绪）运行 `run-display-live.zsh`（完整英文 Settings 双栏回归）时，定位到两处问题并一并修复：
  1. **GCD 尾段定时器合并导致慢滑甩动**：`VPhoneVirtualMachineView.injectSwipe` 在 `t = 0` 一次性提交 50 个 `DispatchQueue.main.asyncAfter`（步长 16 ms），受 GCD 默认 10% 容差（800 ms 末尾约 80 ms）影响，本机实测第 42–50 步被合并成 `dt = 0.0 ms` 的突发脉冲，且末步落在 837.7 ms，把 200 pt / 800 ms 慢滑放大为 677–900 pt 惯性甩动。改为基于 `ContinuousClock` 与 `tolerance: .milliseconds(2)` 逐帧步进，并在 `VPhoneHostAutomationServer.swipe` 统一收口 `waitForQueuedInput()` 后，末步实测稳定为 `dt ≈ 14–20 ms`。
  2. **iOS 27.2 详情栏滚动后标题滚出视口**：实测截图确认 iOS 27.2 内屏 `General` / `Accessibility` 滚动后顶部标题栏不驻留文字。在 `DisplayLiveTests.Page` 中补充与外屏 `Settings` 一致的“同列至少 3 个特征行”识别兜底，未放宽像素、几何、方向或位移校验。
- 修复并重编后，在 `duo-m5-a` 窗口模式背靠背完成两轮 `run-display-live.zsh` 全流程回归（证据 `.build/m5-fullsip-20261220/evidence/settings-live-10` 与 `settings-live-11`）：

| 轮次 | 外屏 ID 1（`1398×2034` / `466×678`） | 内屏 ID 7（`2853×2007` / `951×669`，90°） | 折回外屏 ID 1 |
| --- | --- | --- | --- |
| `settings-live-10` | `Settings` 8 行 `-179 ~ -180 pt` | 侧栏点击 `General → Accessibility`；`Accessibility` 5 行 `-184 ~ -185 pt` | 通过（`view_bounds 487.994×710`） |
| `settings-live-11` | `Accessibility` 3 行 `-362 pt` | 侧栏点击 `Accessibility → General`；`General` 4 行 `-300 ~ -301 pt` | 通过（`view_bounds 487.994×710`） |

### 实体 macOS AppKit 窗口快速拖动与虚拟摄像头复验

- **实体 AppKit 窗口快速拖动（`CGEvent`）**：在具备 `CGPreflightPostEventAccess() == true` 的会话中定位前台 `vphone-hv` 实体窗口（`duo-m5-a`），向内容区直接投递真实系统级 `CGEvent` 鼠标事件（外屏 `488×710` 窗口 4 轮、内屏旋转 `710×488` 窗口 4 轮，覆盖 `coalesced1` `0.02–0.03 ms`、`coalesced0` `0.02–0.03 ms`、`coalesced2` `3.68–3.75 ms`，拖幅为视口高度 8%），8/8 全部正常滚动 `Settings > General` 列表（外屏位移 `-394 / +373 / +394 pt` 及有序索引推进 `7.0 → 17.0`；内屏位移 `-437 / +377 / -408 / +467 pt`），无一例误触进入子页面（证据 `.build/m5-fullsip-20261220/evidence/real-appkit-fast-drag-4`）。
- **虚拟摄像头与干净停机**：同一次 Full SIP 启动下 `run-camera-live.zsh` 静态图（前后摄帧号 `2`，保持 5.07 s）及 `--video` 15 fps 循环视频两种停止策略（`5 → 25` 含 3 次亮度变化、中性帧替换后帧 `26` 保持 5.06 s；`29 → 49` 含 3 次亮度变化、直接 `keep_last` 后帧 `49` 保持 5.06 s）一次通过。`vm stop duo-m5-a` 正常卸载全部 APFS 卷并记录 `ApplePSCI - system off` 与 `[vphone] Guest stopped (stopped)`，`display-posture.plist` 恢复为 `closed`，无残留套接字。
- **离线套件复跑**：`run-system-maintenance-tests.sh`（148/148 + 13/13）、`run-autophone-shell-tests.zsh`、`run-touchscreen-tests.sh`、`run-orientation-hold-tests.sh`（26/26）、`run-automation-screenshot-tests.zsh`、`display-config.zsh`、`codesign --verify --deep --strict` 全部通过。未在本机 Full SIP 宿主机上改动 SIP 或放行 `vphone-vm` 跑 PV=3。

### 上游 3.1.1 PR #1120 页级 `PAuth_LR` 降级移植与 M5 实机复验

2026-12-21，在 `duo-integration-20261030` 上移植上游 3.1.1 PR #1120（`c153c170`，含 `7e6a9121`、`d886ae58`；本地提交 `655bf3c4`），为 `LaunchHook/VPhoneX1Exception.c` 与 `VPhoneX1Lowering.{h,c}` 补齐页级 `PAuth_LR` 成对降级，并在同一台 M5 Pro（Full SIP `enabled`、非 root）与隔离机器 `duo-m5-a` 上完成实机复验：

- **构建与单测**：`make -C VPhoneGuestComponents test-x1-lowering` 通过（`X1LoweringTests: PASS`，`-Wall -Wextra -Werror`）；`VPhone` scheme（Debug, arm64）36 s 增量重编通过，`Bundle admission passed` 与 `codesign --verify --deep --strict` 通过；封入的 `launchdhook-vphone.dylib` 为 `109,392` B（SHA-256 `12ce6c85834d0a87b3ea657b044b01cfe7c12f94ce01f64cc7ff089eee4c6444`），`vphoned` 维持 `f8387b5b52afcf4c8ff792ea09198ddc64ec6d0c4415daca6af9fbe2c60cab50`。
- **免 `sudo` 更新与 `locationd` 稳定性对照**：
  - 执行 `cfw update-environment duo-m5-a`（41 s，退出码 0）并重生成 `hv-fw/`（`C8F8E86A2514…`）；启动后确认客体 `/usr/lib/launchdhook-vphone.dylib` 为 `109,392` B、`0755`。
  - 修复前同一机器的 `CrashReporter` 中留有 `locationd-2026-12-20-235807.ips`（59,927 B）与 `locationd-2026-12-21-001204.ips`（10,000 B）两份崩溃记录。
  - 修复后执行 `vm launch duo-m5-a --backend hypervisor --headless --detach`：12 s 收到 `vphoned` 响应（`iOS 27.2.0`，`192.168.127.3`）；`locationd` 启动于初始 PID `66`（晚于 `SpringBoard` PID `37` 仅 0.13 s），`location.services` 即时响应（`enabled: false`）；`display.posture` `open`（`180°`，`source: "coremotion"`，`dispatch_failures: 0`）→ `closed`（`0°`）往返后 `locationd` 仍保持 PID `66`，整轮启动日志无任何 `locationd watchdog` 击杀记录，`CrashReporter` 无新增 `locationd-*.ips`。
- **干净停机**：`vm stop duo-m5-a` 正常卸载全部 APFS 卷并记录 `ApplePSCI - system off` 与 `[vphone] Guest stopped (stopped)`，`display-posture.plist` 复位为 `closed`，机器目录无残留套接字。
