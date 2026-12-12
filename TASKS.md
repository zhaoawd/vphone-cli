# Duo M5 当前任务

## 2026-12-12 本地集成与剩余工作

### 11 个分支组合构建与全新安装

本地组合分支 `codex/local-integration-20261212`（`4fdabcb0`）与上轮临时索引生成的 Git 树相同（`985b6fbe`）。组合分支和 Duo（`ea3500a4`）分别构建了 Debug `VPhone` 与 `VPhoneLaunchpad`。组合分支的许可清单回归和 17 个 Launchpad 测试脚本全部通过。

使用已安装的 Launchpad 执行 `bundle install-local --keep-default`。两个 Bundle 均通过策略检查、宿主预检和严格签名验证。Duo 安装为 `2.19.0-local.7b4ca4b0`，组合版安装为 `2.19.0-local.c03a923f`。分别核对了 207 和 206 个普通文件的内容、所有者和可读权限，以及各 5 个符号链接的目标。两份许可清单均为 `root 0644`。

- **Duo 全新安装**　`fresh12` 使用 `iPhone19,4`、iOS 27.1 `24A94425`、cloudOS 26.4 `23E5207q`、`standard` 和 `--no-template`。创建流程 11 步全部通过。宿主、来宾环境和启动链均绑定本次安装的 Duo 版本。首次启动和无头冷启动的 `vphoned` 摘要均与 Bundle 一致。冷启动 5 秒后应答，外屏为 1398 × 2034，输入方向为 0°。
- **关机状态**　已安装的 Launchpad 首次停止 `fresh12` 后，返回值及紧接着的列表仍显示 `running`，当时控制套接字已消失，日志退出码为 0。刷新确认 `stopped` 后才执行冷启动。冷启动后关机直接返回 `stopped`，退出码为 0。

- **组合版全新安装**　`4fdabcb0` 的首次尝试在 `installCFW` 前因磁盘空间不足停止。可用空间恢复至 142 GiB 时，原隔离库与固件副本已不在原路径。重新获取下文所列的 Apple 固件，核对长度、机型和构建号，`unzip -tq` 通过。在新隔离库使用 `vm create rc12`、`iPhone17,3`、iOS 27.0 RC `24A435`、cloudOS 26.4 `23E5207q`、`standard` 和 `--no-template` 重新安装。创建流程 11 步均通过，宿主、来宾环境与启动链均绑定 `2.19.0-local.c03a923f`。
- **首次启动与冷启动**　首次启动后执行 `guest rpc rc12 device.info`，正常关机并确认停止，再执行 `vm start rc12 --headless --wait --timeout 120`。冷启动 6 秒后 `vphoned` 应答，`display.geometry` 返回 1179 × 2556、输入方向 0°。两次 `device.info` 返回同一设备、不同启动会话，构建号均为 `24A435`，`agent.binary_hash` 均匹配已安装的 `vphoned`。两次关机均返回 `stopped`、`panicked: false`、`controlSocket: null`，退出码均为 0。复核 5 台既有 VM 的版本绑定与默认 Bundle 均未改变。
- **恢复阶段日志**　上轮 `fresh12` 和首次创建 `rc12` 均在系统恢复成功后的自动重启中记录一次 `initproc failed to start`，未列出具体缺失文件。本次重新创建 `rc12` 在同一阶段也出现一次，日志为 `Library not loaded: /usr/lib/libSystem.B.dylib`。该阶段位于来宾环境安装前，见[宿主存储说明](Research/Host/disk_space.md#open-items)和 [Launchpad 的 stopDFU](VPhoneLaunchpad/VPhoneLaunchpad/Machines/VPhoneLaunchpadCreationPipeline.swift)。安装后的首次启动和冷启动日志均未发现 panic。

### 整机导入与冷启动

- **复现**　组合版 `4fdabcb0` 使用 `vm export` 导出已关机的 `fresh12`，默认 Zstd 归档为 11,940,199,601 字节。两次导入均报告 `Write failed` 并自动清理暂存目录。第二次采样时，逻辑长度停在 18,765,205,504 字节，分配量从约 18.8 GB 增长到 26.6 GB。发送取消信号后仍观察到可用空间降至约 117 MiB，写入失败后自动清理。源盘在该位置之后有一段 43,223,633,920 字节的空洞。小型样本未复现空间耗尽。
- **修订与回归**　[稀疏写入](VPhoneKit/VPhoneArchiveKit/Archive/VPhoneArchiveExtractor.swift)在支持空洞的卷上先为新建的空普通文件设置逻辑长度，避免跨过长空洞时再扩展部分写入的文件。只对启用稀疏恢复的导入生效。[新增测试](VPhoneKit/VPhoneArchiveKitTests/BundleTransferTests.swift)在数据块写入期间检查逻辑长度和采样分配量，并比较内容。旧实现首块长度断言失败，修订后通过。独立分支 `6f831ed8` 和 Duo `5166f680` 各通过 ArchiveKit 默认 7 个套件 108 项。本轮未启用可选的 64 GiB 合成盘和旧机克隆测试。
- **整机复测**　合入修订的组合版 `dcb7a186` 重新构建了 Debug Bundle 和 Launchpad，Bundle 严格签名验证通过。用构建目录的 CLI 将同一归档导入另一测试库，命名为 `imported12`。导入期间采样最高分配量为 19,492,409,344 字节。首次启动前，[校验脚本](Research/Integration/duo_m5_20261030/Regression/verify-imported-vm.zsh)对 10 个关键文件和磁盘逐字节比较通过。两盘逻辑长度均为 64,000,000,000 字节，实际分配量分别为 19,840,409,600 和 19,450,331,136 字节，另行核对的秒级修改时间一致。脚本也拒绝了单字节差异和丢失空洞的同内容样本。
- **启动结果**　原机保持关机。使用独立套接字的 Duo Debug Launchpad 启动副本，宿主、来宾和启动链均保留 `ea3500a4` 对应版本。无头启动 6 秒后应答，来宾摘要与 Bundle 一致，外屏为 1398 × 2034。关机直接返回 `stopped`、`panicked: false`、`controlSocket: null`，日志退出码为 0。此次验证的是组合版的归档传输与 Duo 副本的启动。未在非 APFS 卷上复测。

### 早期整机验收范围

**`93e2b3e8` 已通过 `cam57` 无头整机验收。** 启动预检阻塞已解除。外屏与横向内屏截图、触控、双摄回执、二维码回调和循环视频停流均通过。此次更新了宿主程序与来宾环境，沿用原启动链。未复测有窗口 GUI 或混合版本切换。

`duo-integration-20261030` 已包含上游 `41d8e2fa`。在 `57ed03c8` 上完成五个代码与测试提交，最后一个为 `63e5e452`。无头验收使用已安装的 `93e2b3e8`。构建 `9f5bdb8a` 已作为新版本并行安装，默认版本未变。远端 Duo 本次核对为 `0280787f`。

### 功能与验证结果

| 功能 | 结果 | 验证范围与限制 |
| --- | --- | --- |
| [#1042 稀疏磁盘导入](https://github.com/Lakr233/vphone-cli/pull/1042) | `cb9471b5` 已同步 `70f3c8b0`。新增真实盘回归后，独立分支 `3e3267cd` 的 ArchiveKit 7 个套件、107 项全部通过，含 64 GiB 合成盘与真实盘克隆。 | 仅 VM 导入启用稀疏恢复。已补测 APFS 真实盘克隆和完整 VM 导入后的冷启动。未测非 APFS 卷。 |
| 双摄停流与旧版兼容 | `90abcdf2`、`63e5e452` 增加自动化和隔离 VM 回归。`93e2b3e8` 的双摄回执、二维码和两种循环视频停流方式均通过。 | 混合版本拒绝与恢复由 `57ed03c8` 宿主与 `908f543b` 来宾验证。未在新宿主上复测混合版本或暂停委托队列切摄。 |
| [#1040 截图与触控](https://github.com/Lakr233/vphone-cli/pull/1040) | `19cd7378` 已适配 `c886f72c`。裁切、格式冲突、截图期间切屏和预览映射回归通过。`93e2b3e8` 经实际宿主套接字验证双屏无损截图、点击、滑动和合盖回切。 | 覆盖无头模式下的外屏和横向内屏。窗口模式未在此版本复测。 |
| [#1041 DSC 撤销](https://github.com/Lakr233/vphone-cli/pull/1041) | `c88d32d2` 已同步 `265619f3` 的无匹配提前返回和两种撤销顺序测试。Duo 与独立分支各通过 6 个套件 43 项，含此前缺少 `24A435` 样本的 15 项。此前 5 组 CLI 检查通过。 | 保留 Duo 安装器处理旧记录的逻辑。组合版 `4fdabcb0` 已通过 `24A435` 全新安装和冷启动。两种撤销顺序由测试套件覆盖。 |
| [#1038 环境更新](https://github.com/Lakr233/vphone-cli/pull/1038) | `636abe5a` 独立分支记录 93 项通过。Duo 已验证缺失计划时拒绝更新和有效计划正对照。 | 后续合并保留 Duo 对旧计划的兼容处理。 |
| [#1039 蓝牙](https://github.com/Lakr233/vphone-cli/pull/1039) | `d5302aab` 涉及的 3 个文件与 Duo 一致。既有 CSR8510 A10 隔离机扫描记录包含 4 台设备。 | 未覆盖实际蓝牙配对。 |

2026-12-12 的 GitHub 查询显示 [#1025](https://github.com/Lakr233/vphone-cli/pull/1025) 已合并。本轮复核时上游 `main` 为 `41d8e2fa`。上表五个 PR 均处于开放状态，均已结束草稿阶段，远端 CI 通过，审阅和评论数均为 0。本地后续提交未推送。

**本地分支组合检查**　以该上游版本为基线，在单独的 Git 索引依次应用 #1038 至 #1042 的本地功能分支和下方六个独立分支。截图说明已在本地 #1040 中。11 个分支共涉及 57 个文件，未发现合并冲突，`git diff --cached --check` 通过。组合后的四语手册各 35 页，侧栏各 34 项且顺序一致，897 个本地链接目标均存在。后续以相同 Git 树完成整包构建，见上文。

### `24A435` 原始缓存回归

从[固件目录](VPhoneKit/VPhoneCoreKit/Firmware/VPhoneFirmwareCatalog.swift)所列的 Apple 地址取得 `iPhone17,3_27.0_24A435_Restore.ipsw`，文件长度 12,343,962,229 字节。`BuildManifest.plist` 的 `ProductBuildVersion` 为 `24A435`。使用 `ipsw extract --dyld --dyld-arch arm64e` 提取原始缓存。主缓存 SHA-256 为 `f9980b666544e474403111579951f2cd706259858a8b0b8760ad9fd924ed687c`。

本次重新下载的 IPSW SHA-256 为 `b8bee6fd5ff4be2b63c6ad016fb5cdde875c04eb30053c4ad0da193b1a20629b`。在已安装版本对应的 `4fdabcb0` 上，使用主工作树保留的原始缓存执行下方 `FirmwarePatcherTests` 命令。6 个套件共 43 项全部通过，测试前后 80 个文件的 SHA-256 均一致。

在 Duo `0be78f05` 和独立分支 `265619f3` 上，通过 `TEST_RUNNER_VPHONE_DSC_PRISTINE` 指定同一份缓存。两次均使用项目已有的固定参考值，未开启可选跳过。各自的 43 项测试均通过。79 个分片、103 个映射、416 次读取均符合预期，其中 206 次读取恰好结束于映射边界。包含 `.symbols` 在内的 80 个文件在两轮测试前后的 SHA-256 清单均一致。

在两个工作树的 `ipsws/ref_extract/dsc_pristine` 中保留 APFS 克隆，均已逐文件核对摘要。Duo 清除样本路径和跳过选项后，单独复跑 `DyldSharedCacheFlatAddressingTests` 和 `DyldSharedCacheCodeSignatureTests`，默认目录上的 15 项均通过。原始固件与缓存未纳入 Git。

### `93e2b3e8` 无头整机验收

**环境与版本**　隔离机 `cam57` 使用 `iPhone19,4`、iOS 27.1 `24A94425`、cloudOS 26.4 `23E5207q` 和 standard 预设。`launchpad.json` 中的 `bundle`、`guestEnvironment` 均为 `2.19.0-local.a8232c4b`，`bootChain` 保留 `2.19.0-local.850b3674`。这次验证覆盖已有 VM 的版本切换与来宾环境更新，未验证用新 Bundle 从头恢复。

**启动与退出**　构建目录首次预检返回 `AMFI blocked vphone-vm`。据本轮验收报告，安装后 Launchpad 的策略检查和预检均通过，默认 Bundle 未变。`vphoned` 在 6 秒内应答，运行时摘要与 Bundle 一致，具备 `vcam_dual_receipt_v3` 和 `display_capture_active`。已独立复核构建目录和已安装副本的 `VPhoneBuildHash`、两个可执行文件的 CDHash 及 `host preflight`。两份 Bundle 内的 `vphoned` 与隔离机暂存的 `.vphoned.signed` 具有相同的 SHA-256 摘要。维护日志确认来宾环境更新完成。启动日志记录了连接、截图、摄像头呈现与停流，最后为 `[vphone] Guest stopped` 和 `vm launch exited with status 0`。套接字已关闭。

下表数值来自本轮验收报告。临时测试程序与截图已清理，以下记录未重新测量。双摄与二维码已有 [实时回归脚本](VPhoneExecutable/VPhoneVirtualization/Tests/run-camera-live.zsh)，后续在 `f25019fa` 补充了可重复运行的显示、手势和循环视频测试，结果单独记录。

| 检查项 | 设置与结果 |
| --- | --- |
| 外屏与合盖回切 | `closed`，ID 1，`input_orientation = 0`。无损 PNG 1398 × 2034，预览 466 × 678。滑动 `(700, 1500) → (700, 500)` 后平均像素差 13.64。内屏测试后合盖，截图尺寸和输入方向恢复为外屏值。 |
| 横向内屏 | `open`，ID 7，`input_orientation = 90`。`screenshot_pixels = [2853, 2007]`，无损 PNG 2853 × 2007，预览 951 × 669。 |
| 内屏点击与滑动 | 按正向截图坐标点击 `(480, 1423)`，设置从 General 切换到 Accessibility。滑动 `(330, 1600) → (330, 500)` 后左栏显示从 Display & Brightness 到 Privacy & Security 的条目。报告记录了截图目视核对，两次平均像素差分别为 9.34、6.07。 |
| 双摄复制回执 | 前后摄像头均停在帧号 2、序号 8，5.053 秒内未变化。 |
| 二维码回调 | 前台 `CameraQRProbe` 收到匹配回调后切换至中性帧并停流。两路帧号 7、序号 28，5.054 秒内未变化。复制完成后 5.156 秒内新增回调为 0。 |
| 循环视频，中性帧后停流 | 1 秒、15 fps 的 H.264 MOV 循环播放超过片长。两路从帧号 14、序号 56 推进到帧号 40、序号 160。`neutral` 后执行 `keep_last`，两路停在帧号 41、序号 164，与 `camera.receipt` 一致，5.055 秒内无晚到帧。 |
| 循环视频，直接停流 | 同一规格的循环视频直接执行 `keep_last`。两路停在帧号 68、序号 272，5.066 秒内无晚到帧。 |

**坐标依据**　无头模式内屏另返回 `capture_pixels = [2034, 1398]`。[宿主实现](VPhoneExecutable/VPhoneVirtualization/UI/VPhoneHostAutomationServer.swift) 通过 [来宾接口](VPhoneExecutable/VPhoneVirtualization/UI/GuestCommunication/VPhoneGuestControl.swift) 解码 `screen.screenshot` 的 JPEG 得到此值，随后根据活动面板和方向计算 `screenshot_pixels`。两次采样的尺寸差异原因未查明。验收按 `screenshot_pixels` 核对正向 PNG 和输入坐标。

**已安装版本的整包校验问题**　构建目录的 `codesign --verify --deep --strict` 通过。当前用户校验已安装整包时返回 `Permission denied`，分别校验 `vphone-cli`、`vphone-vm` 均通过。安装副本中仅 `Contents/Resources/Licenses/packages/manifest.tsv` 无法读取，属主为 root，权限为 `0600`。其余 226 个常规文件内容与 5 个符号链接目标均与构建目录一致。本机原地排序可将清单权限从 `0644` 改为 `0600`。隔离副本中仅改变清单可读性即可复现并消除校验错误。未修改已安装副本。

### 早期对照与回归

- **稀疏磁盘**　使用相同的 `BundleTransferTests` 对比 `57ed03c8` 和修复版。Zstd、XZ 各测试 16、32、48、64 KiB 四种空洞，每个合成盘含 256 个空洞。原实现的 8 组均在导入后分配完整逻辑长度，64 KiB 组从 4,112 KiB 增至 20,496 KiB。改为按文件偏移对齐到 4 KiB 后，8 组均保持 4,112 KiB。64 GiB 尾部空洞用例前后均为 20 KiB。测试日志有一条 `VPhoneProcessRunner` 线程优先级告警，未测量其性能影响。
- **真实磁盘归档**　Duo `0bcab8fd` 新增显式启用的 [BundleTransferTests](VPhoneKit/VPhoneArchiveKitTests/BundleTransferTests.swift) 用例。使用已停止且无磁盘占用的 `cam57`，将 `Disk.img` 的 APFS 克隆放入独立测试 VM 目录。只修改克隆的时间戳。使用 Zstd 导出，导入另一临时库，逐字节比较数据、核对逻辑长度、修改时间和空洞保留。第一次会话中断，未计入结果。复跑时，Duo 原盘与导入盘逻辑长度均为 64,000,000,000 字节，实际分配由 20,997,500,928 字节变为 20,605,616,128 字节。原盘 inode、大小、块数、修改时间及状态变更时间未变。该轮未开启 64 GiB 合成盘。独立分支 `3e3267cd` 同时开启两项，真实盘导入后实际分配为 20,622,376,960 字节，64 GiB 合成盘前后均为 20,480 字节。两轮真实盘测试的逐字节比较、修改时间及原盘元数据检查均通过。两轮实际分配差异的原因未查明。没有启动导入盘，未测试真实盘的 XZ 归档。
- **隔离机**　使用已安装的 `2.19.0-local.850b3674`（`57ed03c8`）单独创建 `cam57`，机型 `iPhone19,4`，iOS 27.1 `24A94425`，cloudOS 26.4 `23E5207q`，standard。创建日志中有一条 DFU 阶段的 `initproc failed to start` panic，原因未查明。创建流程最终 11 项通过。测试结束已正常关停，保留隔离库供复测。
- **同版本双摄**　每轮核对前后摄像头发布和复制记录的 `generation`、`presentation_id`、帧号，核对 `camera.receipt` 的时间等于两路复制时间的较大值。中性帧后执行 `keep_last`。前三轮前后帧号分别为 2/2、4/4、6/6，序号分别为 8、16、24，各观察至少 5.05 秒，无变化。
- **混合版本**　在有效呈现保持期间切换来宾版本，按运行中二进制摘要和能力列表核对版本。旧版仅支持 `vcam_receipt_v3`，同一所有者请求中性帧停流得到 `neutral stop requires dual-camera copy receipts`，原呈现和视频流保持。恢复 `57ed03c8` 并核对摘要后，帧号 2/2、序号 8 保持约 5.059 秒。
- **应用回调**　在隔离机前台运行仓库的 `CameraQRProbe`。三轮各投递一个新码，收到匹配回调后切换至中性帧并停流。前后帧号分别为 7/7、12/12、14/14。依据来宾单调时钟，同一扫描会话的心跳在双路复制完成后分别持续 5.233、5.163、5.132 秒，三轮新增回调均为 0。最后复跑普通停流，帧号 16/16、序号 64 保持 5.053 秒。
- **显示与触控**　用测试程序运行从新宿主代码提取的处理逻辑，经隔离机转发真实显示与触控 RPC。外屏 ID 1 的 PNG 为 1398 × 2034。内屏 ID 7 旋转 90°，原始图为 2007 × 2853，输出为 2853 × 2007，预览为 951 × 669。两屏均返回无损标记且与 `display.geometry` 一致。用内屏截图坐标 `(330, 1464)` 点击后，设置从 General 切换至 Accessibility。实际点击为一次交互检查，切屏和异常回包另由固定测试覆盖。
- **撤销记录**　原 CLI 对无匹配项仍尝试读取不存在的缓存文件，5 组中该组失败。修复后无匹配的普通执行和 `--dry-run` 均保留原日志，另 4 组迁移及撤销顺序组合均通过。

### 2026-12-12 分支审阅与修复

以下候选均为本地分支。未推送或创建 PR。通过已有 Launchpad 安装新 Bundle，未替换已安装的 Launchpad。

| 分支与提交 | 结果 | 验证范围与限制 |
| --- | --- | --- |
| `codex/signer-atomic-slice-upgrades`（`8460706b`） | Duo 为 `592b1aae`。旧实现签名 FIFO 时等待 3 秒仍未返回，签名时将符号链接替换为普通文件。改用非阻塞打开并检查文件描述符，拒绝目录、FIFO 和末级符号链接。独立分支 44 项、Duo 42 项通过。 | 模拟 CMS 回调在读取后移走测试文件，原路径改为目录，触发真实 `rename` 失败。原文件内容和同前缀的无关文件保持不变，未残留临时文件。未测真实证书和跨用户属主。 |
| `codex/launchpad-live-preflight`（`0363900c`） | Duo 为 `a50d97f0`。两个分支的 Debug 构建和各 17 个测试脚本通过，含 20 个启动检查用例及关机时的刷新回归。 | 已通过两份 Debug 构建完成实际无头启动，详情见下。独立分支最低版本仍为 2.16.0，Duo 仍为 2.18.0，保留 Duo 的 `pingWithin`。 |
| `codex/swift-methods-live-stub`（`7a88ad18`） | Duo 为 `ee0f11ee`。旧夹具错误接受携带 JSON 的 GET，返回 200 并记入调用。新夹具返回 405，不消耗场景回复，日志与选取回复使用同一把锁。 | 独立快照的回环测试 147 项通过，含原有 145 项。仅验证测试服务器。 |
| `codex/package-notice-manifest-mode`（`a220c1da`） | Duo 为 `9f5bdb8a`。新增断言在旧脚本上失败。排序后显式设置清单为 `0644`，回归通过。Debug Bundle 准入和整包签名校验通过，清单与旧版逐字节一致。 | 新版本安装后通过普通用户整包校验。旧版 `93e2b3e8` 仍保留原权限，作为失败对照。 |
| `codex/manual-sidebar-order`（`4beeea82`） | 上游基线的中、日、韩目录中蓝牙页顺序与英文不同。独立分支只移动这三个目录项，四语各 34 项顺序一致。 | 该差异在 `41d8e2fa` 已存在。Duo 早前已修复，未重复应用。 |
| `codex/manual-cloudos-guidance`（`1efb3e30`） | 四语手册按设备与系统版本说明推荐 cloudOS，核对上游目录与 CLI 表头。 | 仅包含固件选择说明。 |
| `codex/manual-screenshot-followup`（`1ce229d6`） | 四语截图说明保留常规显示器的格式、预览与坐标规则。 | 已从 `c886f72c` 快进合入本地 `pr/screenshot-display-binding`。普通显示器说明采用正文，不包含 Duo 专属段落。 |

**安装与启动实测**　`9f5bdb8a` 通过已安装的 Launchpad 执行 `bundle install-local --keep-default`，生成 `2.19.0-local.b9181fe6`，默认版本仍为 `2.19.0-local.7066b7f9`。策略与宿主预检均通过。[安装校验脚本](Research/Integration/duo_m5_20261030/Regression/verify-installed-bundle.zsh) 在旧副本的 `root 0600` 清单上失败。新副本清单为 `root:wheel 0644`，207 个普通文件均为 root 所有、其他用户可读，内容及 5 个符号链接目标与构建目录一致。普通用户执行 `codesign --verify --deep --strict` 通过。

- Duo Debug Launchpad 使用独立控制套接字。新旧 Bundle 的来宾资源逐项比较一致，临时将隔离机 `cam57` 绑定至新宿主，保留来宾环境与启动链。连续三次无头启动，`vphoned` 在 6、4、4 秒后应答，摘要均匹配。第三次观察到该实例启动 `host preflight --quiet`，随后经 launcher 和新 Bundle 的 CLI 启动 VM。三次均正常退出，状态码 0。原绑定文件已逐字节复核。
- 独立分支 Debug Launchpad 用 `vm write-manifest` 生成仅有清单的隔离夹具。夹具因缺少 ROM 退出，状态码 1。同会话再启动绑定到同版本 `2.19.0-local.a8232c4b` 的 `cam57`，4 秒后应答。复测失败和恢复期间观察到 3 个独立的宿主预检进程。一次 `vm stop` 的即时响应仍为 `running`，原因未查明。实际关机日志退出码 0，后续 `vm list` 确认为 `stopped`。
- 两份 Debug 构建均报告 `hostReady: false`，未用它们安装或升级 helper。实际启动使用已安装、预检通过的版本。未复测窗口渲染、同版本并发启动或发布签名。此次安装的 Bundle 不含后续签名器提交。

**关机与刷新并发**　原始实机日志缺少刷新时序，无法确定当时的具体触发顺序。隔离复现使用实际 `stopMachine`、`stop`、`state(of:)` 与刷新入口，暂停模拟的磁盘占用扫描。旧扫描已采到运行状态时，关机后的刷新因 `isRefreshing` 直接返回，5 次均在关机后报告 `running`。不重叠时报告 `stopped`。修复后，主动请求等待一次尚未采样的扫描，多个请求可共用下一次扫描，定时轮询复用正在进行的扫描。[回归](VPhoneLaunchpad/Tests/MachineRefreshTests.swift) 先在旧的刷新逻辑下失败，修复后通过。原隔离复现连续 100 次均报告 `stopped`。

两个分支分别以独立控制套接字启动 Debug Launchpad，绑定不变。对已关机的 `cam57` 各执行三轮 `vm start --headless --wait` 和 `vm stop`。关机期间独立分支和 Duo 分别执行 71、52 次 `vm list`。六次停机回复均为 `state: stopped`、`panicked: false`、`controlSocket: null`。后续列表确认已停止，日志退出码均为 0。原始绑定逐字节一致。未覆盖真实强制停机。

**启动检查失效**　模拟中让旧检查挂起，将模拟宿主状态改为失败后清除该版本缓存。旧实现只探测一次，后发请求仍成功。修复后同版本的完整检查与启动检查一并失效，新请求发起第二次探测并返回失败。旧结果未写回，其他版本不受影响。用实际调用方的代码片段做隔离模拟，单个版本失效后队列继续处理下一台机器，任务本身取消时停止整组启动。

**四语手册复核**　用户提供的 Gemini 反馈覆盖 `77a7c448..592b1aae` 的 12 份增量文档及对应本地分支。仓库提交 `ca84dd61`、`a5faa756`、`88523e4b` 记载 Gemini 4 Argon 用于复核文档和本地化。已核对源码、界面字符串及原始差异，修订见 Duo `a061c9bf` 和上表三个本地分支。未推送或更新远端 PR。

- 截图说明明确 `display_id` 与 `point_scale` 位于 `result.screen`，无损标记为 `result.lossless`。Duo 保留两项并列说明，普通显示器分支删除单项列表和标题。简体中文文件操作统一使用“存储”。
- Core Bundle 手册对齐四语 Skip 按钮，精简中日文说明。固件手册在本轮原始差异中引导读者按 `recommended cloudOS` 列选择版本，并删除 Minimal 条目中的重复举例。Duo 原文已有三个正式版的配对和 Minimal 例外，正文未新增 RC 与正式版对照。
- 修订后运行 `npm --prefix VPhoneWebsite run build`，同步 367 页和 9 张图片。Duo 的 144 份文档路径、每语种 35 个侧栏项、916 个本地链接目标和四语按钮渲染检查通过。基于 `41d8e2fa` 在临时索引组合应用六个独立分支及本地截图功能分支，无冲突。除普通显示器列表前缀外，36 个通用段落逐字一致。组合结果每种语言有 34 个侧栏项，788 个手册内链接目标通过检查。未检查网页锚点或外链。

### 固定整机回归（`f25019fa`）

在已有的 `cam57` 上直接启动 `93e2b3e8`，通过实际宿主套接字测试。已正常关机，进程退出码 0。以下与前一轮临时程序的结果分开记录。

- [双屏脚本](VPhoneExecutable/VPhoneVirtualization/Tests/run-display-live.zsh) 解析原始 PNG、预览 JPEG、输入附图和几何字段。第一次外屏滑动后 Settings 标题移出画面，测试无法识别页面。增加多个独立列表项识别后，两轮通过。第一轮从 General 切换到 Accessibility，第二轮反向切换。两轮均通过外屏和内屏列表位移检查及合盖回切。此次内屏滑动验证右侧详情列表，前一轮验证左侧栏。
- [循环视频用例](VPhoneExecutable/VPhoneVirtualization/Tests/CameraLoopTests.swift) 生成 1 秒 15 fps 的 H.264 MOV，核对双路同帧复制及后摄画面中心至少三次明暗切换。两轮中性帧后停流分别冻结在帧号 24 和 79，直接停流分别冻结在帧号 47 和 104。每次停流后均核对回执并每秒采样一次，观察至少 5.04 秒，未发现晚到帧。当前 SDK 对测试使用的部分 AVAssetWriter 接口给出弃用警告。
- 普通停流复测两路均停在帧号 49。二维码复测两路停在帧号 54，收到预期回调，复制后 5.148 秒无新增回调。

### 回归入口

以下为 Duo 工作树内的复测命令。`OUT` 为独立的绝对输出目录，`SOCKET` 为隔离机的 `vphone.sock` 路径。显示测试需要英文 Settings，`DISPLAY_OUT` 应为独立的空证据目录绝对路径。实时测试需要已构建的 Debug VPhoneCoreKit、隔离机套接字和空闲的虚拟摄像头。`--qr` 还要求前台运行已获虚拟摄像头权限的 `CameraQRProbe`。混合版本通过脚本第二参数指定旧版来宾二进制的 SHA-256，脚本本身不切换软件。元数据测试在沙箱内 24 项有 20 项失败，宿主运行同一命令 24 项全部通过，沙箱内失败原因未查明。

```sh
# STOPPED_VM_DISK 指向已关机且无占用的隔离机 Disk.img，需与测试临时目录位于同一 APFS 卷。
TEST_RUNNER_VPHONE_SPARSE_DISK_FIXTURE="${STOPPED_VM_DISK:?}" \
TEST_RUNNER_VPHONE_LARGE_SPARSE_TRANSFER=1 xcodebuild -project VPhoneKit/VPhoneKit.xcodeproj \
  -scheme VPhoneArchiveKitTests -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/XcodeKit -disableAutomaticPackageResolution -skipPackageUpdates test
xcodebuild -workspace VPhone.xcworkspace -scheme VPhoneSignTests -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/XcodeBundle -disableAutomaticPackageResolution -skipPackageUpdates test
zsh scripts/tests/stage-package-notices-tests.zsh
zsh Research/Integration/duo_m5_20261030/Regression/verify-installed-bundle.zsh "$BUILT_BUNDLE" "$INSTALLED_BUNDLE"
# 在两机都已停止、导入机尚未启动时运行
zsh Research/Integration/duo_m5_20261030/Regression/verify-imported-vm.zsh "$LIB/fresh12" "$IMPORTS/imported12"
zsh VPhoneDaemon/Tests/run-methods-live-stub-tests.sh
zsh VPhoneLaunchpad/Tests/LaunchAdmissionTests.sh
zsh VPhoneLaunchpad/Tests/MachineRefreshTests.sh
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-camera-automation-tests.zsh
make -C VPhoneGuestComponents test-vcam-copy-receipt
make -C VPhoneGuestComponents test-camfix-metadata
zsh VPhoneGuestComponents/Tests/CameraQRProbe/build.zsh "$OUT"
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-camera-live.zsh "$SOCKET"
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-camera-live.zsh "$SOCKET" --qr
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-camera-live.zsh "$SOCKET" --video
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-automation-screenshot-tests.zsh
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-display-live.zsh "$SOCKET" "$DISPLAY_OUT"
xcodebuild -workspace VPhone.xcworkspace -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/XcodeBundle -disableAutomaticPackageResolution -skipPackageUpdates \
  -scheme FirmwarePatcherTests -only-testing:FirmwarePatcherTests/DyldSharedCacheUndoLogTests \
  -only-testing:FirmwarePatcherTests/DyldSharedCacheUndoWordsTests \
  -only-testing:FirmwarePatcherTests/DyldSharedCacheOutdatedImplementationTests \
  -only-testing:FirmwarePatcherTests/DyldSharedCacheBatchedPageRunTests \
  -only-testing:FirmwarePatcherTests/DyldSharedCacheFlatAddressingTests \
  -only-testing:FirmwarePatcherTests/DyldSharedCacheCodeSignatureTests test
xcodebuild -workspace VPhone.xcworkspace -scheme VPhone -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/XcodeBundle \
  -disableAutomaticPackageResolution -skipPackageUpdates build
swift Research/Integration/duo_m5_20261030/Regression/DSCUnmatchedRevert.swift \
  .build/XcodeBundle/Build/Products/Debug/VPhone.bundle/Contents/MacOS/vphone-cli
codesign --verify --deep --strict .build/XcodeBundle/Build/Products/Debug/VPhone.bundle
.build/XcodeBundle/Build/Products/Debug/VPhone.bundle/Contents/MacOS/vphone-cli host preflight
npm --prefix VPhoneWebsite run build
```

### 建议顺序

1. [x] 完成 `93e2b3e8` 在现有隔离机的无头启动、双屏输入、双摄和循环视频停流验收。保留[早期 RPC 验收](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md)作对照。
2. [x] 完成本轮签名器、Launchpad、Swift 测试服务器与许可清单审阅。已修复启动缓存失效、测试服务器请求方法和许可清单权限问题。
3. [x] 保存双屏、手势和循环视频回归并在无头模式下复跑。GUI 和混合版本切换仍保留此前的验证范围。
4. [x] 签名器失败路径、已安装 Bundle 权限和新 Launchpad 的实际启动及失败后恢复均已验证。
5. [x] 取得 `24A435` 原始 DSC。依赖样本的 15 项和含两种撤销顺序的 28 项回归均通过。
6. [x] 已按用户提供的 Gemini 复核意见修订四语手册并合入本地功能分支。
7. [x] 核对 `72ae74d5`、`6d4757c6`、`bafb9693`、`8828d2b8` 的新增内容。当前记录已省略这四个提交涉及的 4 个设备 UDID、2 个相机呈现 UUID 及 7 个截短标识，本机构建路径改为以用户主目录为起点。以 `41d8e2fa` 为基线复查上述七个候选分支的提交消息和差异，未匹配到这些标识或对应的用户目录前缀。原提交历史保留这些值，未做全仓敏感信息审计。

8. [x] 构建 11 个分支的组合版本，完成 Duo 全新安装、冷启动及真实归档导入后的副本启动。
9. [x] 组合版 `4fdabcb0` 已通过 `24A435` 原始缓存回归、全新安装、首次启动和独立冷启动。

自用范围内继续延后 Developer ID 签名与公证、物理 USB/DFU 恢复。

## 2026-12-12 四语手册 Argon 审阅与修复（覆盖 `9ce049e0..77a7c448` 全部增量）

- **审阅范围**：自 2026-12-06 签核基线（`9ce049e0`）以来的全部 16 份增量文件（`Documents/{en,zh,ja,ko}/{README,firmware/compatibility,launchpad/core-bundles,machines/bluetooth-hci}.md`），以及全库 144 份文件（36 页 × 4 语）的结构、侧边栏顺序与相对链接校验。
- **检出并修复的缺陷（8 份文件）**：
  1. `Documents/{zh,ja,ko}/README.md`：将 `machines/bluetooth-hci.md` 从 `automation-api.md` 后调整至 `cryptexes.md` 后，与英文源 35 页侧边栏顺序 4/4 完全一致。
  2. `Documents/{zh,ja,ko}/firmware/compatibility.md`：修正 `17,3_27.0.1_24A446` 行的表格文风与术语统一（韩文去除混用的平语体 `확인했다./읽었다.`，日韩统一回本页既定术语 `kernelcache ミックス`/`kernelcache 믹스`）；将 `Which cloudOS to use` 段多余拆行合并回单段以与英文源逐行对齐（171L × 4），去除原文未出现的“正式版/정식 버전”增译，并准确还原 `pairs ... with` 及“26.4 内核客户机必须重建”的语义。
  3. `Documents/{zh,ja}/machines/bluetooth-hci.md`：第 52 行 `live guest` 由“真机客户机”/「実機のゲスト」修正为“运行中的客户机”/「稼働中のゲスト」，避免与物理真机混淆。
  4. `Documents/{en,zh,ja,ko}/launchpad/core-bundles.md` 与其余行逐行核对 0 缺陷。
- **验证结果**：四语目录树 36/36 对称、侧边栏 35/35 顺序 4/4 一致、4 个增量页面行数逐一齐平（`76 / 171 / 107 / 96`）、全库 916 处相对链接 0 断链、标题/表格/代码块/Alert 0 偏差；`npm --prefix VPhoneWebsite run build`（`sync-docs.mjs` + Rspress）本地全量构建通过（`synced 367 pages, 9 images`，7.16 s，0 错误）。待用户最终人工签核后即可发布/推送。

## 2026-12-12 `bafb9693` 有窗口（GUI）模式实机验收（窗口渲染、开合实时面板交接与 Camera 菜单多路切源）

受测 Bundle 为干净 `bafb9693` 工作树构建的 `VPhone` Debug Bundle（`VPhoneBuildHash=bafb9693`，`ValidateBundle.sh` 与 `codesign --verify --deep --strict` 通过，`vphone-cli` CDHash `9473bf7e444c36979f480951b2ac70be223863df`，`vphone-vm` CDHash `80cee7f869c57362993a79c6912178069695a036`），装入 Launchpad 为 `2.19.0-local.f554f0df`（保留原默认 Bundle `2.19.0-local.7066b7f9`，并清理上一轮脏构建 `2.19.0-local.556c7f20`）。在独立隔离库 `.build/duo-e2e-f4625cd1` 使用缓存 IPSW（`iPhone19,4` 27.1 `24A94425` + `cloudOS 26.4` `23E5207q`，`standard` 预设，`--no-template`）恢复隔离机 `duo-gui`（11/11 步通过），以**有窗口模式**启动并完成三项实机验收：

- **有窗口渲染与实时开合面板交接（`display.posture` + `#1022` 对账）**：
  - `display.geometry` 全程确认 `windowed: true`；外屏态窗口实际几何 `488×762`（`display_rect: 487.99×710`、`capture_pixels: 1398×2034`、`view_rotation: 0`、`device.screen: 466×678 @3x`），展开内屏态窗口实时重排为 `710×540`（`view_rotation: 270`、`input_orientation: 90`、`device.screen: 951×669 @3x`、`VPhone Duo Inner` `display_id=7` `2007×2853`）。
  - 连续执行 2 轮完整开合（Settings 展开 → 合盖、Safari 展开 → 合盖），客体开启 `vphone-folddisplay-trace.enabled` 拉取 `vphone-folddisplay.log` 实证 4 次交接均依次经过 `primary swap target inner/cover` → `panel owned by inner/cover` → `shown=1/0` → `hold_follow_owner` → `native_mode_did_change` → `native_mode_postflight` → `target_content_detected (grid_valid: true, max_rgb: 255)`，4/4 全部以 `hold off (native panel content drawn)` 收敛（耗时 `1873 / 1234 / 1529 / 1262 ms`，0 次超时）。
  - 实拍 macOS 窗口截图（外屏锁屏/Settings/Safari、内屏锁屏与内屏双栏 Settings）目视确认画面清晰、工具栏折叠图标随姿态切换且无黑屏；另记录边界行为：内屏处于横屏 `rot90`（`frontboard_interface_orientation=4`）时，`vphone.sock` `screenshot` 按既有设计拒绝未验证方向映射的旋转态（`active display geometry changed or is unavailable`），需通过 `display.capture_active` 或竖屏态获取无损原图。
- **GUI Camera 菜单 `setSources` 多路切源**：
  - 预置红/绿两路独立 MOV 源（后置 `red-source.mov`、前置 `green-source.mov`），通过 macOS 系统菜单 `功能 › 摄像头`（`摄像头服务：已连接`）真实点击驱动完整生命周期并逐阶段拉取客体双路 `vphone-vcam-frame{,-front}.shm` 与 `config.plist` 对账：
    1. `开始流式传输`：后置 `seq=296 / frame=74` `mean_rgb=(160.5, 6.3, 25.5)`（红），前置 `seq=296 / frame=74` `mean_rgb=(33.8, 190.0, 34.5)`（绿）。
    2. `添加来源 › 测试图案`：`config.plist` 增至 3 路来源。
    3. `视频文件：green-source.mov › 后置摄像头` + `测试图案 › 前置摄像头`（触发 `setSources`）：后置实时切绿 `seq=868 / frame=217` `mean_rgb=(33.8, 190.0, 34.5)`，前置实时切测试图案 `seq=880 / frame=220` `mean_rgb=(124.1, 124.1, 124.3)`，`config.plist` 同步持久化。
    4. `视频文件：red-source.mov › 前置摄像头`（触发 `setSources`）：后置保持绿 `seq=1184 / frame=296`，前置实时切红 `seq=1196 / frame=299` `mean_rgb=(160.5, 6.3, 25.5)`。
    5. `测试图案 › 移除来源` + `停止流式传输`：`config.plist` 回落至 2 路来源，菜单恢复 `开始流式传输`，间隔 1.2 s 两次拉取双路 SHM 确认均精确冻结（后置 `seq=1288 / frame=322`、前置 `seq=1296 / frame=324`，0 帧晚到）。
- **收尾与证据**：全程 `SpringBoard`、`backboardd`、`cameracaptured`、`vphoned`、`vphone-vm` 0 崩溃；`duo-gui` 已干净停机（`lsof +D` 0 句柄），临时目录 `.build/duo-e2e-f4625cd1` 已删除，Launchpad 运行中 VM 为 0。完整几何 JSON、窗口与客体截图、SHM 样本、`vphone-folddisplay.log` 与宿主日志归档于工作树 `.build/e2e-gui-bafb9693-20261212/`。

## 2026-12-12 修复 `libvphonebthci.dylib` 在 `arm64e.x1`（Duo 27.1 `24A94425`）上的定位失败并完成 `CSR8510 A10` 实机闭环

- **根因**：`iPhone19,4` 27.1（`24A94425`）的 `/usr/sbin/bluetoothd` 为 `arm64e.x1` 切片，函数入口指令为 `PACIBSPPC`（`0xdac1a7fe`；全镜像 27,369 处，含 `BTVirtualTransportRegisterCBs` `0x1003bcf40`、`lock` `0x100003a30`、`unlock` `0x100010f84`）。`libvphonebthci.dylib` 构造函数在 `bluetoothd` 主程序执行前扫描 `__TEXT,__text`（早于 M5 上的按需 X1 异常降级，原生 M6 宿主更不会降级），而 `VPhoneBTHCILocator.c` 仅匹配 `PACIBSP`（`0xd503237f`），导致定位返回 0、五个回调槽位全空且未创建 `/private/var/mobile/vphone-bthci.sock`，进而触发 `bluetoothd` `SIGABRT`。
- **修复与单测**：`VPhoneGuestComponents/BTHCITransport/VPhoneBTHCILocator.c` 改为统一识别 `PACIBSP`（`0xd503237f`）、`PACIBSPPC`（`0xdac1a7fe`）与 `PACNBIBSPPC`（`0xdac187fe`）入口，并在 `findFunction` 窗口内遇到下一个入口指令时提前终止避免相邻短函数误报；`Tests/BTHCITransportTests.c` 补充 `24A94425` 实机指令字、`PACNBIBSPPC`、混合降级/未降级入口及前邻短函数回归；同步更新 `Research/Guest/bluetooth_hci_transport.md`。
- **离线验证**：直接对真实 `24A94425` `bluetoothd` 运行 `VPhoneBTHCILocate` 唯一命中（`slots=0x100c30328`、`lock=0x100003a30`、`unlock=0x100010f84`）；`BTHCITransportTests` 与 `BTHCIShimTests` 全部通过；`VPhone` Debug Bundle 构建、`ValidateBundle.sh` 与 `codesign --verify --deep --strict` 通过。
- **实机闭环（隔离 Duo 27.1 + `CSR8510 A10` `0a12:0001`）**：将本地构建装入 Launchpad（`2.19.0-local.556c7f20`，保留原默认 Bundle `2.19.0-local.7066b7f9`），在独立库 `.build/duo-e2e-bt` 恢复隔离机 `duo-bt`（`iPhone19,4` 27.1 `24A94425` + `cloudOS 26.4` `23E5207q`，`+system-bluetoothd-exp-hci_transport -system-bluetoothd-cfw-btvc_le_connection`），开启 `--hardware-bluetooth --bluetooth-capture` 无头启动并验证：
  - 首启清理与蓝牙启动全程 **0 次 `bluetoothd` 崩溃**，`com.apple.bluetoothd`（PID `81`）持续在线，`/private/var/mobile/vphone-bthci.sock` 正常建立（权限 `0600`），`device.info` 秒回无阻塞。
  - 宿主日志确认 `[bluetooth-hci] using CSR8510 A10 (0a12:0001, serial none, location 0x02100000)`、`[bluetooth-hci] guest connected` 及 `0x0c5b`/`0x0c63`/LE 事件掩码适配。
  - 解锁进入「设置 › 蓝牙」实测蓝牙开关为开且显示可被发现，扫描直接发现 4 台周边真实设备（3 台 BLE + 1 台 Classic BR/EDR）。
  - `bluetooth-hci.btsnoop` 累计捕获 **5,396** 包（`txCmd=153`、`rxEvt=5,243`；`cmdComplete ok=144 / err=0`、`cmdStatus ok=9 / err=0`；`leAdvReports=5,082`、`inquiryResults=1`）。
  - 收尾：`duo-bt` 已干净停机（`lsof +D` 0 句柄），临时目录 `.build/duo-e2e-bt` 已删除，证据归档于工作树 `.build/e2e-bthci-x1-20261212/`。

## 2026-12-11 `f4625cd1` 隔离 Duo VM 端到端验收记录

**隔离 Duo VM 整机端到端验收三项重点全部通过（存在下述未覆盖边界）。** 受测 Bundle 为干净 `f4625cd1` 工作树构建的 `VPhone` Debug Bundle（`VPhoneBuildHash=f4625cd1`，`codesign --verify --deep --strict` 通过，`vphone-cli` CDHash `9473bf7e444c36979f480951b2ac70be223863df`，`vphone-vm` CDHash `79e39690a909890a183d86870f4fd65e5f543a79`）。此前直接对构建目录运行 `vphone-cli host preflight` 报 `AMFI blocked vphone-vm`；本轮通过 `vphone-launchpad-cli bundle install-local ... --keep-default` 装入 Launchpad 为 `2.19.0-local.5191c627`（保留原默认 Bundle `2.19.0-local.7066b7f9` 未变，helper 放行与预检均通过）。

因默认机器库中无现成 Duo 副本且历史 Duo 机器库目录已不存在，本轮在独立隔离库 `~/github/vphone-cli/.build/duo-e2e-f4625cd1` 使用本地缓存 IPSW（`iPhone19,4` iOS `27.1` `24A94425` + `cloudOS 26.4` `23E5207q`、`standard` 预设、`--no-template`）新建隔离 Duo VM `duo`（11/11 步全部通过）。未启动或修改任何既有 VM。

| 验收项 | 实机端到端验收结果（隔离 Duo 27.1） | 仍未覆盖项 |
| --- | --- | --- |
| 切屏重启后配置仍保留 | **通过（含物理 USB 蓝牙直通）。** 1）基础隔离机 `duo`：写入 1536 MiB 弹性内存下限（`minimumMemorySize=1610612736`）、`holdsDeveloperTunnel=true`、`bluetoothCapture=true` 及双独立 `cameraSources`（后置 `videoFile` + 前置 `testPattern`），用 `2.19.0-local.5191c627` CLI 依次 `--display inner` → `outer` → `fold` 并三轮冷启动（三次启动会话不同），每次重启后屏幕几何（`2007×2853` / `1398×2034`）、客体 `device.screen`、CoreDevice tunnel 及双摄发现（`vphone:vcam:0`/`vphone:vcam:1`）均正常。<br>2）硬件蓝牙隔离机 `duo-bt`（`+system-bluetoothd-exp-hci_transport -system-bluetoothd-cfw-btvc_le_connection`）：接入标准 USB 蓝牙适配器 `CSR8510 A10`（`0a12:0001`，`0xE0/0x01/0x01`），完整开启 `--hardware-bluetooth --bluetooth-capture --memory-min 1536 --developer-tunnel on` 与双独立 `cameraSources`，再次完成 `inner` → `outer` → `fold` 三轮切屏冷启动（三次启动会话不同）。三轮切屏前后及停机后移除 `screenConfig` 的 `config.plist` 均与基线逐字节一致；每轮启动日志均确认 `[bluetooth-hci] using CSR8510 A10 (0a12:0001, serial none, location 0x02100000)`、`[bluetooth-hci] capture .../bluetooth-hci.btsnoop` 与 CoreDevice tunnel，且均新建 `0600` 权限有效 `btsnoop` 文件。<br>附实机蓝牙边界发现：a）Broadcom `BCM20702A0`（`0a5c:21ec`）为厂商自定义类 `0xFF/0x01/0x01`，不在当前 `VPhoneUSBBluetoothDongles`（`0xE0/0x01/0x01`）匹配范围内；b）`duo-bt`（`iPhone19,4` 27.1 `24A94425`）上 `installCFW` 已修补 `bluetoothd` chipset（`0x4ff91c: 0x1770 -> 0`）且 `libvphonebthci.dylib` 已载入 `arm64e.x1` `bluetoothd`，但客体未创建 `/private/var/mobile/vphone-bthci.sock`，`bluetoothd` 随后在 `com.apple.bluetooth.root` 触发 `SIGABRT`（`abort_with_payload`），故三轮 `btsnoop` 仅含 16 B 文件头（0 包）且该状态下 `device.info` 会阻塞超时。 | 三轮均为 `--headless`，未覆盖有窗口（GUI）渲染及折叠/展开实时面板交接；客体 `bluetoothd` 在 `iPhone19,4` 27.1（`arm64e.x1`）上未拉起 `vphone-bthci.sock` 导致实机双向 HCI 扫描/配对流量尚未打通（须另行排查 `VPhoneBTHCILocate` 对 24A94425 `bluetoothd` 的匹配）。 |
| 前后摄像头中性帧回执 | **通过。** 在 `fold` 会话（探针 PID `825`）分别实测 `camera_stop(policy="neutral")` 与显式 `camera_present(role="neutral")`，停流冻结后直接拉取客体四份 SHM（`vphone-vcam-frame{,-front}.shm` 与 `vphone-vcam-observe{,-front}.shm`）并与 `camera.receipt` 对账：<br>1) `policy="neutral"`：前后发布与复制帧号均为 `707`，后置复制 `151368506000 ns`、前置复制 `151368701000 ns`（晚 195 µs），v3 对外回执与 `camera.receipt` 的 `libvcam_observed_at_ns` 均精确为 `151368701000`（`max(back, front)`）；后续 5.25 s 内 0 条二维码回调，客体帧均值亮度 `255`。<br>2) 显式 `camera_present(role="neutral")`：前后帧号均为 `708`，后置 `157074941000 ns`、前置 `157075315000 ns`（晚 374 µs），v3 回执与 `camera.receipt` 均精确为 `157075315000`。 | 未在运行客体中人为截短或冻结单侧 `observe.shm` 做非对称单侧故障注入（单侧未复制拒绝回执由客体单测 `test-vcam-copy-receipt` 覆盖）。 |
| 切换摄像头或停流后无旧二维码回调、无旧帧 | **通过。** 客体双摄探针（`AVCaptureMetadataOutput` + `AVCaptureVideoDataOutput`）实测：<br>1) 切摄去重与重置：`Back → Front`（`switch_epoch 1 → 2`）后 `vphone:vcam:1` 正常收到 `QR-A`，切换后旧后置 0 条回调。<br>2) 暂停委托队列切摄竞态：`Front`（`cam=1`）暂停 `metadataQueue` 后投递 `QR-B`（`frame=712`），`camfix.log` 实证已入队 `[metadata] delivered QR cam=1 frame=712`；随即覆盖白色中性帧并在恢复前切至 `Back`（`cam=0`，`switch_epoch 3`），恢复后 3 s 内 `QR-B` 委托回调为 `0`（确认被绑定复核丢弃），随后 `QR-C`（`frame=752`）在 `Back` 正常回调 1 次。<br>3) 切摄视频帧：`Back` 暗红帧（亮度 `56`）切至 `Front` 白色中性帧（亮度 `255`），1.5 s 内 0 帧暗帧回流。<br>4) 15 fps 循环双二维码 MOV 停流：双码（`VID-1`/`VID-2`）正常回调、帧号 `779 → 812`；中途 `camera_stop(policy="keep_last")` 后 5.25 s 两次拉取前后发布 SHM，两路均冻结在 `frame_index=812`、`seq=3248`（0 帧晚到）且 0 条新增二维码回调；中途 `camera_stop(policy="neutral")`（帧号 `832`）后 5.25 s 内 0 条旧二维码回调且均值亮度 `255`；停流后投递 `QR-D`（`frame=875`）正常恢复。全程无探针、`cameracaptured`、`vphoned` 或 `SpringBoard` 崩溃报告。 | 未在真实 `vphone-vm` 进程内人为卡住视频解码线程制造阻塞停流竞态（由宿主套接字对测试 `run-camera-automation-tests.zsh` 覆盖）；未测 GUI Camera 菜单 `setSources` 切换多路来源；未复测 `iPhone19,4` 27.2 或其他机型配对；四语文档 Argon 审阅仍待进行。 |

**收尾与证据**：两台隔离机（`duo` 与 `duo-bt`）均已正常停机，`lsof +D` 均确认 0 打开句柄，临时 VM 目录 `~/github/vphone-cli/.build/duo-e2e-f4625cd1` 与 `~/github/vphone-cli/.build/duo-e2e-bt` 已删除，Launchpad 仍保留原默认 Bundle 且运行中 VM 为 0。完整离线与实机证据归档于工作树 `.build/e2e-f4625cd1-20261211/`（含 `live/display-reboot/display-reboot-report.json`、`live/display-reboot-bt/display-reboot-bt-report.json`、`live/display-reboot-bt/bluetoothd-crash.ips`、`live/camera-e2e/camera-e2e-report.json`、`live/guest-logs/{vphone-vcam,vcamcaptured,camfix}.log` 及各阶段 plist/SHM/btsnoop 快照）。

## 2026-12-11 合并评审修复（基于 `207b50c6`）

| 问题 | 修改和回归结果 |
| --- | --- |
| 切屏重写无关配置 | `updating(screenConfig:)` 复制原清单并只修改屏幕。原实现未通过非默认配置的往返断言。修复后，临时机器依次切换 inner、outer、fold，双摄来源、1536 MiB 下限、硬件蓝牙和捕获开关均保留。`vm config --help` 与参数校验引用同一下限。 |
| 双摄复制回执过早成功 | 原接收器只复制后置帧即通过确认。现在前后摄像头分别写入复制记录，vphoned 核对两个发布槽、复制记录、呈现 UUID、代号、各自的帧序号和发布者启动时间。回归覆盖先复制任一侧、独立计数、同代号替换呈现及截短前置或后置记录。v3 返回后置帧序号和两侧较晚的复制时间。 |
| 切换摄像头后投递旧二维码 | 在测试委托队列暂停期间切换前后绑定，原回调断言失败。CamFix 现在在实际投递前复核绑定，切换后重置去重状态。同一呈现和二维码在新绑定上可正常投递。 |
| 解码期间停止后仍发送旧帧 | 通过套接字对暂停取帧、停止呈现、恢复取帧。原实现发出了旧帧。发送前重新核对代次后，接收端无数据。 |
| 旧补丁组绕过预设范围校验 | `fw set-patches` 使用同一组迁移后的标识校验作用域并计算选择。在 minimal 上允许或屏蔽旧组均报错，既有 `PatchSelection.plist` 逐字节保持原值。标准预设的单项例外和导出往返通过。 |

- Xcode 定向测试通过。CoreKit 的 `FoldableGuestDisplayTests`、`ManifestTests`、`CameraSourceListTests` 共 53 项，FirmwarePatcher 的 `VPhonePatchScopeTests`、`FirmwarePatchSelectionCompatibilityTests` 共 12 项。CI 新增切屏用例，并将作用域测试过滤器从文件名修正为实际套件名。
- 客体与宿主回归通过。`make -C VPhoneGuestComponents test-vcam-copy-receipt test-vcam-cameras test-camfix-session-reference test-camfix-geometry test-camfix-metadata` 覆盖双摄回执、61 项摄像头索引检查、会话引用、1183 项几何检查和 24 项二维码检查。`run-camera-automation-tests.zsh` 覆盖宿主命令和解码期间停止的实际套接字写入。
- `VPhone` Debug Bundle 构建、`ValidateBundle.sh`、`codesign --verify --deep --strict` 均通过。`vphone-escalator` 与 `libvphone-kmutil-shim.dylib` 均包含 `arm64e` 和 `arm64e.x1`。构建和定向测试日志保存在本工作树的 `.build/review-*.log`。
- 本地 CLI 回归入口为 `Research/Integration/duo_m5_20261030/Regression/display-config.zsh` 和同目录的 `test-patch-selection-cli.mjs`。两者均使用隔离配置。`run-logic-tests.sh` 为 1438 项、0 失败。`run-methods-tests.sh` 为 220 个方法名、0 失败。`run-result-schema-check.sh` 最终校验退出 0。
- 英、中、日、韩兼容性手册已同步 iPhone17,3 三个正式版的 cloudOS 配对及 27.0.1 验证记录。`npm --prefix VPhoneWebsite run build` 本地生成四语页面。此次未启动实际 VM。双摄和折叠面板的客体运行验收，以及发布前的 Argon 译文审阅仍待进行。


## 2026-12-11 上游 `main`（`41d8e2fa`）30 提交同步、语义适配与全量验证

- **同步范围**：本地 `main` 快进至 `upstream/main` / `origin/main`（`41d8e2fa`，较 `b86c5e22` 新增 30 个提交 / 13 个 PR）；独立 PR 分支 `pr/screenshot-display-binding` 与 `fix/cfw-update-environment-require-plan` 已无冲突变基至最新 `main`（`fix/trustcache-preserve-flags` 已作为上游 `#1025` 合入）。在合并提交 `ccb2bb85` 中将全部 13 个上游 PR 合入 `duo-integration-20261030`：`#1001`（半虚拟化 HEVC 解码回压保活 `libvphonevideodecode.dylib`）、`#1012`（`iPhone17,3` iOS 27.0/27.0.1/27.2 配对 cloudOS 27.2 内核）、`#1014`（前后双虚拟摄像头独立源与侧别路由）、`#1020`（按预设所含补丁集收敛覆盖范围 `VPhonePatchScope`）、`#1022`（Duo 折叠合盖 scanout 交接与漏回调对账）、`#1025`（精确 CDHash 匹配保留原 TrustCache 标志）、`#1028`（M6 原生 X1 宿主运行 `ARM64E_X1` 客体与双切片 `arm64e` + `arm64e.x1` 工具链）、`#1029`（客体墙钟跳变下按单调启动时长解锁）、`#1030`/`#1033`/`#1034`（弹性 VirtIO 内存气球、闭环回收、1.5 GiB 下限与空闲轮询抑制）、`#1031`（27 系 `vresearch101` `ml_grade_binary` 放行 `ARM64E_X1` 与原生 X1 宿主 `minimal` 预设）、`#1032`（TCP 转发器 EOF 暂停宿主读防止 `CLOSE_WAIT` 空转）。`git merge-base --is-ancestor main HEAD` 通过，`main...ccb2bb85` 差值为 `0 / 388`。
- **冲突处理与语义对齐**：
  - **双虚拟摄像头 × Duo 自动化回执与二维码元数据（`#1014`）**：`VPhoneCameraServer.swift` 将 `VPhoneCameraSourceList` 多路前/后置源（`"cams"` 帧头）与 Duo 瞬态 `VPhoneCameraAutomation` 呈现源（`gen`/`role`/`fi`/`presentation_id`）融合；`vphoned_vcam.m`、`VCamFrameProtocol.h`、`VCamFrameReceiver.m` 改为按 `VPHONE_VCAM_CAMERA_COUNT` 维护独立共享内存槽并在 `VPHONE_VCAM_CAMERA_BACK` 槽位维护二级复制回执 `vphone_vcam_observe_header_t`；`CamFixPrivate.h`、`CamFixFrameSource.m`、`CamFixSupport.m`、`CamFixMetadataOutput.m`、`libcamfix.m` 将帧索引与 `presentation_id` 按摄像头下标参数化，修正 `cfx_output_vcam_index` 自动合并回退分支，并在 `run-camera-automation-tests.zsh` 补编 `VPhoneCameraSource.swift`。
  - **折叠显示面板接管（`#1022`）**：`FoldDisplayPanel.m` 完整保留 Duo 姿态过渡/预热/保持状态机，同时接入 `vpPrimarySceneFromSwap` 与 1.5s 30Hz `vpCheckPanelOwner` 漏回调对账，在过渡和重置时清空 `vpPrimarySceneFromSwap`；`FoldDisplayPanelPowerTests.m` 补齐内屏身份桩函数与 `_FBSScene`/`settings`/`displayConfiguration`/`identity` 夹具键。
  - **原生 X1 降级与补丁作用域（`#1020`/`#1028`/`#1031`）**：将 Duo 拆出的 `arm64eX1AccessibilityRemaining` 并入 `arm64eX1UserspaceLoweringPatches` 并在 `VPhoneCustomFirmwareInstaller.swift` 叠加 `!nativeX1` 门控；拆分 `FirmwarePatchSelectionCompatibility.migratedOverrides(blocked:allowed:)`，保持未知补丁覆盖的可清理（`clearable`）诊断；同步更新 `FirmwareX1TXMSyncPreflightTests.swift` 四元组 `.unknownPatch` 匹配。
  - **客体组件、预设与脚本构建**：在 `VPhoneGuestComponents/Makefile`、`ValidateBundle.sh` 及非 iOS 预设 plist 中同时保留 `innercutoutfix`（针对 Xcode 27 `iPhoneOS27.1.sdk` 局部抑制 `UIScreen.mainScreen` 弃用告警）与 `videodecode`；在 `VPhoneLaunchpad/Tests/PatchScopeTests.sh` 补入 `VPhoneMachineLaunchLock.swift`；在 `.github/workflows/build.yml` 接入 `#1001`/`#1014`/`#1020`/`#1028`/`#1030`/`#1031` 新增测试套件。
- **验证结果（全部通过）**：
  - `VPhone` Debug Bundle 构建、`ValidateBundle.sh` 准入、`codesign --verify --deep --strict` 及 `vphone-escalator` / `libvphone-kmutil-shim.dylib` 的 `arm64e arm64e.x1` 双架构检查通过；`VPhoneLaunchpad` Debug 构建通过。
  - 原同步记录按所选套件列为 `FirmwarePatcherTests` 14 套件 / 198 项、`VPhoneCoreKitTests` 6 套件 / 115 项。当日 18:25 和 18:19 保存的 `.xcresult` 分别记录 230 成功、5 跳过、0 失败和 141 成功、0 失败。两种统计口径的对应关系未核实。
  - `VPhoneGuestComponents` 全目标编译及 13 组回归（折叠屏 3 组、视频解码 2 组、双虚拟摄像头/回执/二维码/几何 8 组）全部通过；宿主 `run-camera-automation-tests.zsh` 与 `run-automation-screenshot-tests.zsh` 通过。
  - `VPhoneDaemon/Tests` 的 `run-logic-tests.sh`（1438 checks）、`run-methods-tests.sh`（220 names + 44/44 self-test）、`run-result-schema-check.sh`（0 漂移）全部通过。
  - `VPhoneLaunchpad/Tests` 的 `PatchScopeTests`、`ControlTests`、`LaunchAdmissionTests`、`ConsoleLogPathTests`、`MachineSnapshotsTests`、`TemplatesTests` 6 组全部通过；仓库 `git ls-files '*.py'` 为空。

## 2026-12-08 上游 `main`（`b86c5e22`）同步与 CI 对齐

- **同步范围**：本地 `main` 快进至 `upstream/main` / `origin/main`（`b86c5e22`），并在合并提交 `cf9cf539` 中合入 4 个上游 PR：`#1021`（引用 `vphone-guest-control` skill YAML frontmatter）、`#1004`（Launchpad 启动失败后失效 preflight 缓存并保留重检状态）、`#1006`（主机 USB 蓝牙适配器直通 HCI 传输）、`#1024`（26.x / 18.x 内核上 iOS 27 AFSC LZ4 → LZVN 回退）。`git merge-base --is-ancestor main HEAD` 通过，`main...HEAD` 差值为 `0 / 386`。
- **冲突处理与语义对齐**：
  - `Skills/vphone-guest-control/references/rpc-methods.md` 保留 `/v1/bluetooth-hci` 说明与 Duo RPC 契约更新。
  - `FirmwarePatchSetCatalog.swift` 将 `bluetoothHCITransport` 并入 `experimentalPreset` 屏蔽列表。
  - `VPhoneCustomFirmwareInstaller.swift` 与 `FirmwareGuestPatchResolution.swift` 采用上游 `FirmwareGuestPatchResolution.effectiveEnabled(...)`，并将其内部解析切至 `FirmwarePatchSetCatalog.resolve(...)`，保证旧 X1 Accessibility patch 迁移在安装器与蓝牙告警路径一致生效。
  - `VPhoneVirtualMachineLaunchCommand.swift` 与 `VPhoneVirtualMachineAppDelegate.swift` 同时保留宿主机并发/内存限额与蓝牙 dongle 选择/失配警告；`VPhoneGuestComponents/Makefile` 同时保留 `innercutoutfix` 与 `bthci`。
  - `VPhoneLaunchpadCoreBundle.swift` 与 `VPhoneLaunchpadMachineLibrary.swift` 保留 `VPhoneLaunchpadSharedChecks` 去重（`check(_:)` 调整为 internal `async throws`），在非零退出 `invalidateCheck(_:)` 后调用 `try? await bundles.check(version)`。
- **CI 对齐**：将 `#1006` 新增的 10 个 `VPhoneCoreKitTests` 套件（9 个蓝牙套件 + `VPhoneGuestEnvironmentTests`）以及 `#1006`/`#1024` 新增的 `CustomFirmwareBluetoothHCITransportTests`、`DyldSharedCacheAFSCLZ4FallbackTests` 加入 `.github/workflows/build.yml` 的 `-only-testing:` 列表（`test-bthci`、`run-hci-server-tests.sh`、`run-usb-hci-tests.sh` 已随合并接入）。
- **验证结果（全部通过）**：
  - `VPhone` Debug Bundle 构建 + `ValidateBundle.sh` 通过；`VPhoneLaunchpad` Debug 构建通过。
  - `FirmwarePatcherTests`（8 套件 / 134 项测试）与 `VPhoneCoreKitTests`（11 套件 / 132 项测试）通过。
  - `make -C VPhoneGuestComponents test-bthci`、`run-hci-server-tests.sh`、`run-usb-hci-tests.sh`、`VPhoneDaemon/Tests/run-logic-tests.sh`（1438 checks）、`run-methods-tests.sh`（220 names）、`VPhoneLaunchpad/Tests/LaunchAdmissionTests.sh`（13/13）全部通过。
  - 本轮未在物理 USB 蓝牙适配器上做实机硬件透传测试；新增四语文档 `Documents/{en,zh,ja,ko}/machines/bluetooth-hci.md` 随上游 `#1006` 完整同步，四语各 36 份对称。

## 2026-12-06 当前待办

### AutoPhone 宿主套接字与双屏截图

- 宿主按连接方的有效 UID 检查 Unix 套接字。普通 RPC 在分发前拒绝与第一行一起读到的额外字节。交互终端继续接收预输入。
- 宿主回归用本地套接字逐字节核对超过 1 MiB 的 JSON 响应，并检查单请求拒绝和终端预输入。截图回归使用外屏（1398×2034）与内屏（2007×2853）夹具，核对显示 ID、落盘 PNG 和预览尺寸。专用操作回归覆盖前台校验失败只启动一次，以及超时回执。
- 核对 `autophone-internal@b1b2e299e` 的 `bring_up` 和 `ensure_endpoints`。前者使用已有的启动 UUID 查询，后者使用固定的 `ps -A -o pid=,comm=`。Duo 现在通过原生进程清单回答该查询。空清单、缺少必要字段、无法确认完整名称或输出超过 64 KiB 时返回非零退出码，避免客户端将不完整结果当成端点缺失。
- 宿主读取未收到换行符的 JSON 时，旧实现会在读超时后分发请求。修复后的套接字回归覆盖读超时、换行前 EOF、完整请求后关闭写端，以及大响应写入期间客户端断开后继续服务下一条请求。原生操作已提交后可能晚于响应期限完成。
- `vphone-vm` 和 `vphoned` Debug 构建、`run-autophone-shell-tests.zsh`、`run-automation-screenshot-tests.zsh` 和 219 项方法目录检查通过。客户端 `tests/test_upstream_bringup.py` 的端点判断子集通过 5 例，使用模拟进程表和准备函数。缓存固件的 BuildManifest 构建号为 iOS `24A94425` 和 cloudOS `23E5207q`。本轮没有重建 VM，也没有实测端点首次准备、已有端点握手或双屏原图。
- 当前工作树仍使用专用操作。通用 POSIX 执行、双后端路由、客体工作目录和断连后的进程回收尚未实现。完整 Rig 启动与隔离 Duo 双屏原图尚未现场验收。

本轮将 `autophone-internal@b1b2e299e` 的 `VPhoneDeviceSession`、`ensure_endpoints` 和上游协议编解码接到临时 Unix 套接字。测试服务提供能力声明，并将每条 RPC 原样送入 Duo 的 `vphoned --wire <进程表.json>` 测试程序。测试替换了原生进程数据和端点准备函数。七种输入各发出一次能力查询和一次 `shell.exec`：

| 模拟进程表 | 客户端结果 | 准备函数调用次数 |
| --- | --- | --- |
| 只有 launchd | 进入首次准备 | 1 |
| 两个预期端点 | 复用 | 0 |
| 只有 SSH、只有 Frida、存在外来 SSH 服务（三例） | 拒绝接管 | 0 |
| 缺少路径且名称可能截断、空表（两例） | 进程查询失败 | 0 |

并发回归连续两轮占满四个原生执行槽。每次查询超时返回 137 和空标准输出；在原生调用结束前，第五次查询被拒绝，释放后四个槽均可再次使用。双屏夹具增加固定像素纹理。外屏 1398×2034 和内屏 2007×2853 的原生 PNG 均超过 1 MiB，逐字节核对落盘内容、显示 ID 和预览尺寸通过。复验命令为 `zsh VPhoneDaemon/Tests/run-autophone-shell-tests.zsh` 和 `zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-automation-screenshot-tests.zsh`。在本仓库工作树和默认机器库中未找到可用于本轮采集的隔离 Duo。

缓存中的 iOS `24A94425` 和 cloudOS `23E5207q` 两份 IPSW 均通过 `unzip -tq` 的全归档 CRC 校验。日志位于当前工作树的 `.build/rig-ios-archive-check.log` 和 `.build/rig-cloudos-archive-check.log`。

**2026-12-06 通用 POSIX `shell.exec` 移植、双后端路由与隔离 Duo 27.1 整机 Rig + 双屏验收（已通过）。** 提交 `908f543b` 按评审结论完成 `0a25a3e7` 移植并收紧 4 项约束：
- **客体侧（`VPhoneDaemon`）**：移植 `vphoned_shell_exec.c`、`VPhoneShellExec.h`、`GuestShellCommand.swift` 及 `GuestHyperTextHandler.swift` 连接关闭取消钩子；统一 `shell.exec` 入参校验与双后端分发优先级（无 `cwd` 且命中 Duo 专用白名单走 `GuestAutoPhoneShell`，其余在 `/var/jb/bin/sh` 可用时走 `GuestShellCommands`，否则返回 `unavailable`）；双后端统一 8 字段 Schema（补 `cancelled`、`request_id`），同步更新 `methods-catalog.tsv`（220 项）、`result-producers.tsv`（`shell.exec` 双 producer 与 `shell.cancel`）及 `.github/workflows/build.yml`。离线门禁全绿：`run-shell-exec-tests.zsh`（21 项含无 `sh` 回退与双后端路由）、`run-autophone-shell-tests.zsh`、`run-methods-tests.sh`（220 项 0 失败 + 44/44 自检）、`run-methods-live-stub-tests.sh`（145/145）、`run-rpc-compatibility-tests.zsh`（38/38）、`run-result-schema-check.sh`（0 漂移）、iOS `vphoned` Debug 构建通过。
- **宿主侧（`VPhoneVirtualization`）**：保留既有 `getpeereid` 同 UID、`typedAhead.isEmpty` 拒绝、未闭合帧丢弃与**无 1 MiB 截断大响应写路径**；增量补齐 64 并发连接上限、`shell.exec` 的 `request_id` 注入 + `ClientState` 断连转发 `shell.cancel`，以及 `capabilities` 的 `commands.shell` / 顶层 `shell`（`available` 区分 `shell_exec` 与仅专用操作）。`run-automation-screenshot-tests.zsh` 全通过（含外屏 `1398×2034` / 内屏 `2007×2853` >1 MiB PNG、普通请求 `SHUT_WR`、`shell.exec` 断连取消转发及双能力 `capabilities`）。`autophone-internal` `tests/test_upstream_bringup.py` 13/13 通过。
- **打包与隔离 Duo 27.1 整机实测**：干净构建 `VPhone.bundle`（`VPhoneBuildHash=908f543b`、`vphoned` SHA-256 `10557c500a58721b6b42d6054cda56a1584ecb2eed7105e10ec1421060a44e31`、`codesign --verify --deep --strict` 与 `ValidateBundle.sh` 通过），装入 Launchpad 为 `2.19.0-local.7066b7f9`（保留原默认 Bundle），在隔离库 `~/github/vphone-cli/.build/duo-rig-20261206` 恢复 `duo-overall-20261116`（`iPhone19,4` iOS `27.1.0` `24A94425` + `cloudOS 26.4` `23E5207q`，`standard` 预设 11/11 全通），按“纯净态 → rootless POSIX → Rig 端点”顺序一次收齐全部现场证据（归档于 `.build/duo-rig-acceptance-20261206/`）：
  - **纯净无 bootstrap 态 + 同启双屏原图 + `followup-orientation.mjs`**（启动会话 `F3A6EA41-4F0A-4A75-93CC-D6D16109F4CE`）：`capabilities` 报告 `commands.shell=true`、`shell.available=false`；原生 `id -u` 与 `ps -A -o pid=,comm=` 通过，任意命令与 `cwd` 返回 `unavailable`；同启无损原图外屏 `1398×2034`（`display_id=1`, `2,886,336` 字节, SHA-256 `ce4690ff…`）与内屏 `2007×2853`（`display_id=7`, `5,211,859` 字节, SHA-256 `294b5296…`）均 `lossless: true`；`followup-orientation.mjs` 8/8 通过（`inner-0/90/180` 1.1–1.2 MiB PNG 经 `vphone.sock` Base64 返回无截断）。
  - **rootless POSIX + `upstream_compat.py` 整机探测**（启动会话 `5BFF2EF3-E08D-457E-BAA3-6578B5D98D50`）：安装 rootless Irisin 与 `dash`/`coreutils` 后 `capabilities` 实时切换至 `shell.available=true`（含 `shell_exec`）；`cwd=/var/jb/tmp` 返回 `/private/var/jb/tmp`，`cwd=/dev/null` 返回 `shell.exec: Not a directory`（实机确认 `addchdir_np` 映射）；`tools.phase1.upstream_compat` 全部通过（`"accepted": true`，含 2 MiB 文件传输、64 KiB 截断、137 超时、断连进程组清理 `cleaned_pids=[424, 423]` 及并发探针 `0.318s`）。
  - **完整 Rig 首次准备 + 复用端点握手**（启动会话 `177132AA-CF6E-4C78-8854-2020B3F905BA`，端口转发 `127.0.0.1:22245→22`、`127.0.0.1:37045→27042`，经用户授权部署 8 份规范 Dropbear/Frida 负载并逐字节核验 SHA-256）：首次 `bring_up` 返回 `action="prepared"`、`accepted=true`、`ssh="SSH-2.0-dropbear_2020.81"`、`frida_udid="0000FE01-2A622E66063EE50D"`（回执见 `.build/duo-rig-acceptance-20261206/rig/runtime/endpoints/177132AA-CF6E-4C78-8854-2020B3F905BA-1796572446/receipt.json`）；同会话二次 `bring_up` 返回 `action="kept"` 并复验 SSH/Frida 握手，Frida 远程枚举 227 个进程含 `vphoned` 与 `SpringBoard`。
  - **收尾**：隔离机干净停机，`lsof` 零句柄、`22245`/`37045` 零监听、零残留进程，临时 VM 与负载副本已清理。详见 [通用 POSIX shell 与 Rig 整机验收](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#2026-12-06-通用-posix-shellexec-与完整-rig-双屏整机验收)。

### main 同步状态

本地 `main` 已从 `ee2d6450` 快进至 `upstream/main` 的 `7b60519b`。Duo 合并提交 `9ce049e0` 的两个父提交为原 Duo `1aeddf37` 和上游 `7b60519b`。`git merge-base --is-ancestor upstream/main 9ce049e0` 通过。本次仅更新本地分支。

### #1018 和 #1019 验证结果

- **#1018 四语手册与 KDK 说明。** `git diff --exit-code main 9ce049e0 -- Documents/{en,zh,ja,ko}/{launchpad/launchpad-cli,machines/package-environment}.md` 通过，8 页均与上游一致，相对链接目标均存在。KDK 笔记已按 Duo 修订。对照第一父提交，`VPhoneLaunchpadBundleStore.swift` 内容一致，`minimumBundleComponents` 仍为 `(2, 18, 0)`。
- **#1019 文件模式。** `git diff --raw --no-abbrev 1aeddf37 9ce049e0 -- VPhoneDaemon/Tests` 显示 6 个脚本均从 `100644` 改为 `100755`，各自的 Git blob ID 与合入前一致。6 个脚本均通过可执行位检查及 `zsh -n`。
- **CI 与宿主回归。** 方法目录检查移到 Bundle 构建前。已解析工作流，确认目录检查、自检和 HTTP 夹具各调用一次。在 `VPhoneDaemon/Tests/` 下运行 `zsh run-methods-tests.sh`（219 个方法，0 失败）、`zsh run-methods-tests.sh --self-test`（44/44）、`./run-methods-live-stub-tests.sh`（145/145）、`./run-process-output-tests.sh` 和 `./run-process-pipe-tests.sh`，全部通过。`git diff --check` 通过。本轮未构建完整 Bundle，未运行整机恢复或客体测试。

### 旧 VM 缺少补丁计划时的环境更新

旧 Duo 27.1 克隆曾在 `cfw update-environment` 读取不到补丁计划后应用全部客体补丁，随后 SpringBoard 崩溃并进入恢复模式。安装器实际读取的文件名为 `PatchPlan.plist`。现在环境更新先从虚拟机目录读取并解码该文件。缺失、读取失败或解码失败时，命令在打开 `Disk.img` 和写入收据之前退出，并提示从该虚拟机对应的备份恢复计划。

宿主回归 `VPhoneVirtualMachinePatchPlanTests` 使用临时目录。修复前三种无效输入均返回空计划，未触发预期错误。修复后这三项均被拒绝，合法空选择和非空选择均可读取。5 个参数化用例通过，已加入 CI 的 `FirmwarePatcherTests`。本轮未在旧克隆上执行需要管理员权限的更新或启动验证。

复验命令为 `xcodebuild -workspace VPhone.xcworkspace -scheme FirmwarePatcherTests -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/XcodeBundle -only-testing:FirmwarePatcherTests/VPhoneVirtualMachinePatchPlanTests test`。标准 `VPhone` Debug Bundle 构建通过，`codesign --verify --deep --strict` 通过，包内 CLI 的 `cfw update-environment --help` 已显示对补丁计划的要求。

**CLI 入口复验（4/4 通过）。** 受测 Debug Bundle 的 `VPhoneBuildHash=f7b71109`，严格签名校验通过。经 macOS 管理员认证后，对[回归脚本](Research/Integration/duo_m5_20261030/Regression/test-environment-plan-cli.zsh)创建的四个无磁盘夹具逐一运行包内 `vphone-cli cfw update-environment <夹具名> -l <隔离库>`。

| 夹具 | 退出码 | 实际结果 |
| --- | ---: | --- |
| `missing`（缺少计划） | 1 | 计划读取失败，报告 `PatchPlan.plist does not exist`。 |
| `malformed`（无效 plist） | 1 | 计划解码失败，报告 `DecodingError.dataCorrupted`。 |
| `wrong-schema`（空字典） | 1 | 计划解码失败，报告 `Key 'Preset' not found`。 |
| `valid`（`standard`，记录的启用列表为空） | 64 | 成功读取计划，继续到磁盘检查，报告该夹具缺少 `Disk.img`。 |

四个夹具运行前后的 15 个文件相对路径和 SHA-256 逐项一致，均未生成 `Disk.img`。本机原始输出和前后摘要位于 Duo 工作树的 `.build/environment-plan-auth.mQlWRquV/{cli.log,before.sha256,after.sha256}`。本次只验证了 CLI 前置检查。旧 Duo 27.1 整机启动仍未复验，原记录的两个源目录和 Launchpad 配置的 `.build/duo955-272` 库均不存在。

**2026-12-06 旧机副本与备份核对。** 目标是既有的 `iPhone19,4`、iOS 27.1（`24A94425`）系统盘及对应的机器状态。除上述路径外，`.build/duo-formal-76178042/machine` 也已不在原位置。

| 查证位置 | 结果 |
| --- | --- |
| `~/.vphone/machines` 与 `~/.vphone/backups` | 三台机器及 `pre-h-reconciliation` 快照的恢复记录均为 27.0.1（`24A446`）。`vm-2607` 与其备份的恢复树均为 `iPhone17,3` 26.1（`23B85`）。 |
| `~/vphone-duo-m5/export` | 导出目录为空。`run/PROGRESS.md` 记录 `duo-m5-728.tzst` 和对应导入机于 10 月 28 日删除。`run/fold214/f6/export/export.log` 记录曾导出 `duo-m5-fold214.txz`，原路径现无此文件。 |
| 本机快照与外接介质 | `diskutil apfs listSnapshots /System/Volumes/Data` 返回数据卷无快照。`tmutil destinationinfo` 返回未配置备份目的地。外接 FAT32 卷已使用约 99 MiB，只读检查可访问目录后已卸载，未发现候选。 |
| 恢复固件与测试夹具 | 已读取缓存 IPSW 的 `BuildManifest.plist`，确认机型为 `iPhone19,4`、构建号为 `24A94425`。旧仓库导入测试目录中的 13 个 `Disk.img` 均为 0 字节。 |
| `~/vphone-cli-archive-20261031/retained-records-and-inputs.tar.gz` | 文件由 root 所有，普通用户读取返回 `Permission denied`。已请求管理员认证以只读列出成员，尚未取得清单，归档内容待核实。 |

查找范围包括项目工作树、可读的用户目录、本机临时目录及已挂载的 Recovery 卷。macOS 拒绝列出废纸篓及 Google Drive 本地目录，这两处是否有副本尚未核实。

**2026-12-06 Duo 27.1 实机克隆整机复验（已通过）。** 因既有历史目录均已清理而本机已缓存匹配的 `iPhone19,4` 27.1（`24A94425`）与 `cloudOS 26.4`（`23E5207q`）IPSW，改用本机已验收的 `f7b71109` Debug Bundle（安装至 Launchpad 为 `2.19.0-local.57bd0c27`，保留原默认 Bundle 未变；`vphone-cli` CDHash `6752bc14…`、`vphone-vm` CDHash `fda1beb3…`、包内 `vphoned` SHA-256 `60abf03083ae37e2ad6f751931f7b996c814edf398a516c044dde3d2cb6008ae`）在隔离库 `~/github/vphone-cli/.build/duo-plan-verify` 现场恢复 `duo271-seed`（`standard` 预设、`--no-template`，11/11 全步通过；基线 `device.info`：`iPhone19,4`、iOS `27.1.0` `24A94425`）。停机确认 `lsof` 零句柄后，经 APFS 独立克隆得到 `duo271-noplan`（`Disk.img` inode `425645735 → 425647920`）并移除 `PatchPlan.plist`，复现无补丁计划的 Duo 27.1 虚拟机：

- **缺少计划拒绝更新（`duo271-noplan`）：** 经 Launchpad root helper 运行 `vphone-launchpad-cli cfw update-environment duo271-noplan` 以退出码 `1` 拒绝，输出 `Error: Invalid format: cfw update-environment requires a readable PatchPlan.plist. ... (PatchPlan.plist does not exist.)`。执行前后 `Disk.img`（`ino=425647920, size=64000000000, blocks=39528816, mtime=1796547616, ctime=1796547640`）与全部目录项的 `stat`、以及全部 11 个非磁盘文件（含 `PatchReceipt.plist`）的 SHA-256 逐项一致，`PatchPlan.plist` 仍不存在。前后快照已保留于本工作树 `.build/duo-plan-verify-evidence/noplan-{before,after}.{stat,sha256}`。
- **同一无计划克隆冷启动（`duo271-noplan`）：** 无窗口冷启动后 `vphoned` 在 7 秒内应答，`device.info` 与 `agent.self_identity` 返回 `iPhone19,4`、iOS `27.1.0`（`24A94425`）、新启动会话 `boot_id=5A3DB4E7-7BA4-4CA9-A83D-64B0A473379F`、`vphoned` `pid=94` 与一致摘要 `60abf030…`；客体 `ps` 确认 `SpringBoard`（`pid=37`）与 `backboardd`（`pid=61`）正常运行，未进入 Device Recovery。
- **有效计划正对照（`duo271-seed`）：** 保留有效 `PatchPlan.plist` 执行 `cfw update-environment` 返回 `status=0`（`Patch preset: standard (223 patches on)`），随后冷启动 7 秒应答，返回 `iPhone19,4`、iOS `27.1.0`（`24A94425`）与新启动会话 `16A870CE-B021-4F81-B0FB-F436816FFB14`。
- **清理与边界说明：** 两台临时机均已干净停机（`lsof` 零句柄）并删除磁盘目录。本次复验在现场恢复后移除 `PatchPlan.plist` 的真实 Duo 27.1 克隆上完成；root 所有的 10 月 30 日归档 `~/vphone-cli-archive-20261031/retained-records-and-inputs.tar.gz`（1.3 GiB）未开启，且不再阻塞该缺陷的整机复验。

### Duo 待办

- [x] **旧 Duo 27.1 整机复验。** 已使用缓存 `iPhone19,4` 27.1（`24A94425`）+ `cloudOS 26.4` 现场恢复隔离种子并在移除 `PatchPlan.plist` 的独立克隆上完成整机拒绝更新、文件零改动与冷启动验证（另含保留有效计划正对照），临时机已停机清理。
- [x] **四语手册 Argon 人工签核。** 2026-12-06 已对上次 140 份文档预审后的全部增量（`1aeddf37..HEAD`，共 12 个文件 `+20/-8` 行：`{en,zh,ja,ko}/{launchpad/core-bundles,launchpad/launchpad-cli,machines/package-environment}.md`）完成四语逐行语义对照、目录 1:1 对称（每语 35 份）及全部相对链接目标校验，0 缺陷，并经用户确认签核放行（`VPhoneWebsite/node_modules` 本机未安装，站点构建由 CI 覆盖）。

**外部依赖（2026-12-06 已与用户确认，不阻塞本地 Duo 分支）：**

- [ ] **Developer ID 签名与公证（仅自用豁免）。** 用户确认当前仅本机自用，暂不对外分发；维持本地未签名 / ad-hoc 构建筑基，待对外发布且具备付费 `Developer ID Application` 证书后再执行签名与公证。
- [ ] **物理 USB / DFU 恢复验收（暂无备用真机，延后）。** 用户确认当前暂无可擦除的备用物理测试设备，待具备可用测试机并获擦除授权后再补测。

隔离 Duo 描述文件热重载、iPad 输入与窗口行为、SE 3 / iOS 18、cloudOS 18 和 26 临时恢复均已有验收记录，受测构建为 `f7a2ed15`。下方各日期保留当时的执行记录。[独立环境验收与手册预审](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#2026-12-06-独立环境补齐与四语手册预审验收)

## 2026-12-06 上游 `main`（`ee2d6450`）全量同步与历史对齐

正式 Duo 分支 `duo-integration-20261030` 已完成上游 `main`（`ee2d6450`）全量逐 PR 移植与双父历史对齐合并提交（`21789cae`，`git merge-base duo-integration-20261030 main` = `ee2d6450`），在保留全部 Duo 双屏、RootHide、`agent.self_identity` 与纯 Swift 约束的前提下补齐 Phase 0 及 11 个新增 PR：

- **已合入提交链（基线 `d6a6fa83` → `21789cae`）**：
  - Phase 0：`58439b2f`（删除 `VPhoneCustomFirmwareMachOVerbsCommand.swift` 重复 `case`，对齐 `AGENTS.md` `minimal` 客体 `devicectl` 说明）、`409203b2`（补齐 `#955` 四语 `launchpad-cli.md` 片段）。
  - 网络与签名：`37c16a96`（`#1011` 隧道 SOCKS5 UDP / DNS 拦截）、`b9bcb0e9`（`#1007` Fat Binary 保留 Watch `arm64_32` 切片，保留 `#988` `upgradeAdHocLibrary` / `rewriteAtomically` 并补 `[arm64_32, ldid arm64]` 回归）。
  - Launchpad 与宿主 UI：`db04384c`（`#990` IPSW ZIP64 偏移溢出修复）、`f3aeba35`（`#994` Device 菜单 Right Click Presses Home）、`65fd427b`（`#993` Install Bootstrap OwnGoal 软件包勾选与轮询）、`7cf6dc48`（`#991` 方案 A 移除 `--ipsw`，维持 `2.19.0` 与 `minimumBundleComponents = (2, 18, 0)`）、`ba62c015`（`#996` Launchpad 新建向导与 CLI `--bootstrap` / `--bootstrap-packages`）。
  - 客体 Daemon 与 AX：`370fb9a6`（`#992` RootHide 登录 shell 切换至 bootstrap `zsh`）、`cf00b3ac`（`#1015` `processes.spawn` 从 `jbroot` 解析 `launchctl`）、`7adb924a`（`#1017` `apps.open_url` / `apps.launch` scheme 授权检查与 `approve` 参数）、`e1a642f6`（`#997` `accessibility.{get,set}`、`ui.element.*` 与主屏/锁屏 AX 树；守住全部 6 条 Duo 红线：双屏 AX 路由、`VPAxFunctions.getPid`、`PineBoard`/锁屏前景、原生 `vphoned_icli_ax.m` 链接、纯 Swift `MethodsLiveStubServer.swift` 零 Python、219 项方法目录与 schema 零漂移）。
  - CI 与历史对齐：`07090c3f`（`.github/workflows/build.yml` 接入 `#993`/`#997`/`#1011` 宿主测试）、`21789cae`（`git merge --no-ff -s ours ee2d6450` 历史对齐）。
- **宿主全量构建与回归通过**：
  - `VPhone` Debug Bundle 构建通过并自动通过 `ValidateBundle.sh` 与 `codesign --verify --deep --strict`（验收树 `07090c3f` `VPhoneBuildHash` 无 `-dirty`）；`VPhoneLaunchpad` Debug（`CODE_SIGNING_ALLOWED=NO`）构建通过。
  - 单元测试与脚本全绿：`VPhoneCoreKitTests`（938/938，82 suites）、`VPhoneSignTests`（39/39，4 suites）、Launchpad 5 组（`IPSWCache`/`Templates` 13 组/`Control`/`BundleNames`/`MachineProductType`）、`run-bootstrap-packages-status-tests.sh`（11/11）、`run-automation-screenshot-tests.zsh`、`run-accessibility-settings-tests.sh`（90.91%）、`run-element-tests.sh`（99.53%）、`run-hierarchy-tests.sh`（99.49%）、`run-element-tap-tests.sh`（31 几何 + 249 API）、`run-autophone-shell-tests.zsh`、`run-rpc-compatibility-tests.zsh`（38/38）、`run-logic-tests.sh`（1438/1438）、`run-point-geometry-tests.sh`、`run-methods-tests.sh`（219 方法，0 失败）及 `--self-test`（44/44）、`run-methods-live-stub-tests.sh`（145/145）、`run-result-schema-check.sh`（0 漂移）、`run-standalone-build-tests.zsh`（iOS 独立 `vphoned` 链接通过）。
  - 仓库卫生：`git ls-files '*.py'` 为空；四语 `Documents/{en,zh,ja,ko}` 目录树 1:1 对称（各 35 文件）；两份 `Localizable.xcstrings` JSON 合法。
- **已完成 Phase 5.2 隔离 Duo 实机抽测**（构建 `f7a2ed15` 装入本机 Launchpad `2.19.0-local.59ffb36c`，`vphone-vm` CDHash `fda1beb3…`，客体 `vphoned` SHA-256 `ff4d5b1a519f4d3bad61aca8ccb3018f713a98f82f195b1a5a4bd95dbbb964e1`；隔离 APFS 克隆自停机源 `.build/ax-duo-1205/duo` 与 `.build/duo-roothide-988-76178042/machine`，受测机型 `iPhone19,4` iOS 27.1.0 `24A94425`，停机无残留句柄并已清理临时克隆）：
  - [x] `accessibility.get` / `accessibility.set`：`unavailable=[]`，`reduce_motion`（`false → true → false`）与 `text_size`（`"l" → "xl" → "l"`）写入、回读与复原均通过。
  - [x] 外屏 + 内屏双屏 AX 与 `ui.element.*`：锁屏与主屏 SpringBoard（`pid=37`）平面（20 图标）/ 嵌套（`nested:true` 含 `path`）`accessibility.tree` 通过；外屏（`display_id=1`, `466×678`）验证 `ui.element_at (233, 578)`、`ui.element.{attributes,focus}`、`ui.tap_element` 打开 Settings（`pid=572`）、`ui.element.set_value` 按 `path` 写入 `UISearchBarTextField="About"` 及 `ui.element.activate` 激活 `com.apple.settings.general`；展开内屏（`display.posture open`, `display_id=7`, `951×669`）验证平面/嵌套 `accessibility.tree`、`ui.element_at (603.5, 329.7)` 命中右栏 `com.apple.settings.general.about`、`ui.element.attributes` 与 `ui.tap_element` 全通过。
  - [x] `agent.self_identity`：实机回读 `binary_sha256=ff4d5b1a…`、`boot_id=C5B56CB4-A6E2-4040-BD3C-7411A39B0213`、`pid=270`，与包内 `vphoned` 及 `device.info` 逐项一致。
  - [x] `apps.open_url`：无 `bundle_id` 的 `shell.exec` `uiopen --url https://example.com` 返回 `exit_code=0`；`bundle_id="com.apple.mobilesafari"` 在 iOS 27.1 上 `isPromptExempt` 免弹窗直接返回 `"URL launched"`；第三方 App `com.autophone.foodorderingdemo.v2` 默认（未传 `approve`）返回 `"You must tap Open on the phone"`，传 `"approve":true` 直接返回 `"URL launched"` 并切至前台（`pid=393, verified=true`）。
  - [x] `processes.spawn`：`ps -p 1 -o pid,comm` 返回 `exit_code=0`（`/bin/ps`）；在 rootless `/var/jb` 无 `launchctl` 客体正确返回 `unavailable`；在 RootHide 克隆（`.jbroot-000114514191980C`）成功解析并执行 `.jbroot-000114514191980C/bin/launchctl list`（`exit_code=0`, 23,269 字节，含 `com.apple.SpringBoard`）；已移除的 `log` 返回 `invalid_param`（`executable must be one of launchctl, ps`）。
  - [x] `vm config --network tunnel --intercept socks5://127.0.0.1:1080 --intercept-udp --intercept-dns 1.1.1.1` 与 `vm info` / `vm info --json`：正确写入并回显 `interceptUDP:true`、`interceptDNS:"1.1.1.1"`。
  - [x] GUI `Device > Right Click Presses Home`（中文菜单 `设备 > 右键点击按下主屏幕按钮`）：实机窗口菜单开关往返 `off → ✓ → off`，持久化键 `com.vphone.bundle` / `rightClickSendsHome` 复原为 `0`。
  - 在受测构建 `f7a2ed15` 上，缺少 `PatchPlan.plist` 的旧 Duo 27.1 克隆运行 `cfw update-environment` 时输出 `No patch plan recorded; applying every guest patch`。随后 SpringBoard 启动崩溃，客体进入 Device Recovery。同轮记录中，通过绑定的 Bundle 启动并由 `vphone-vm` 热更新 `vphoned` 时，客体正常引导。
- **已完成 Phase 5.4 清理**：已移除 7 个已合入旧分支（`codex/case1-standard-display-binding`、`feat/guest-self-identity`、`codex/duo-local-20261119` 及 4 个 `ahead=0` 旧 `codex/duo-*` 分支）、4 个旧工作树及正式工作树内 2 个未跟踪诊断脚本（`HostSpotlightProbe.swift`、`record-launch-snapshot.zsh`），根工作树已切回干净 `main`（`ee2d6450`）。

## 2026-12-05 整体进度

正式 Duo 分支为 `duo-integration-20261030`，最新验收记录提交为 `de70f720`；2.19.0 分项同步的对照提交为本地 `main` 的 `5dfd335a`，后续上游同步含 `upstream/main` #1016（`36bb0e56` / `b4a9ec94`）。整机受测构建按各自受测提交记录（`76178042`、`2.19.0-local.3bb248fc`、`8ecae2b2`、`1bddd251`）。

| 项目 | 结果与证据 |
| --- | --- |
| 折叠显示 | 已修复 Safari 原生快照开合。三次独立冷启动均为 6/6，展开、合盖各 9/9。2,538 个受检录像帧未检出主屏幕，未检出近黑或页码倒退。正式工作树的 Debug Bundle 构建和签名校验通过，包内显示库与验收库逐字节一致。[三轮验收与复算命令](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#safari-原生快照最终验收) |
| 2.19.0 及上游分项移植 | #948、#955、#957、#968、#986、#988 及上游 #1016 均已合入并完成对应整机验收：干净构建 `76178042` 完成 #957/#968 全项与 #988 RootHide 三层整机验收；`69602e84` / `25d11b45`（`2.19.0-local.3bb248fc`）修复 `TrustCache` AMFID 标志并在 `iPhone17,3` 27.2/27.2 `minimal` 验通 #955 全流程（Duo `iPhone19,4` 27.2 `minimal` 属 M5 Pro `FEAT_PAuth_LR=0` 平台边界，已归档）；`7780cbdb` / `1bddd251` 完成 #986 Vision Pro 27.2.1 原生桌面、Settings 与 Safari 整机复验；`8ecae2b2` 完成 #1016 在独立 Duo（`duo1016`）上的 `arm64e` Metal 探针实机验收。[76178042 与 RootHide](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#干净正式构建-76178042-的-957968-与-988-整机验收) · [#955 Minimal](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#955-移植trustcache-amfid-标志修复与-iphone173-272-minimal-整机验收) · [#986 Vision Pro](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#986-vision-pro-272-受限显示-ipclaunchpad-截断修复与原生桌面整机验收) · [#1016 Metal 探针](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#干净正式构建-8ecae2b2-与-1016-duo-实机-metal-探针验收duo1016) |
| AutoPhone | 隔离 Duo 已完成无密码锁屏/解锁、专用应用卸载与首页 20 元素读取、`guest_axruntime` 通用辅助功能（宿主 259 + 整机 1）、Rig 就绪、点餐页安全区修正（`1ace092` / `4124d1b85`）、点餐 UI 回归 R1/R7–R33（28/28）与 R4–R6 录制复跑（3/3）、R4 标题日常回归与 D0 可重复冷启动采集，以及用户确认的 D0 外屏首页布局基线 v1（`5d09ee9c9`，2,821,860 受检像素 0 差异）与日常视觉回归（含单像素负对照）。`vphone` 侧 `shell.exec` / `apps.open_url` URL 调度与无处理程序拒绝已完成；百度路线与高德取餐页的业务 E2E 归属 `autophone-internal`，不作为本仓库待办。[通用 AX](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#通用-guest_axruntime-整机验收) · [点餐 UI 回归](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#2026-12-05-点餐滚动视图与确认拒绝验证) · [日常视觉回归](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#duo-外屏首页日常视觉回归) |
| 已有环境验收 | Release `6b272515` 已通过 WDA 三个铰链角度的双路回读、Spotlight 三种焦点状态、GUI 与无窗口退出清理。Linux 生产调度函数在只读 SSHFS 上完成 15 轮、126 个合成任务，映射均已释放。[Release 复验](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#正式-release-6b272515-的整机复验) · [Linux 并发回归](Research/Integration/duo_m5_20261030/CACHE_LIFECYCLE_20261115.md#2026-11-28-正式-duo-的-linux-调度器并发回归) |

### 截至上游 `ee2d6450` 的验收记录

- [x] **折叠显示。** Safari 默认原生快照的 18 次开合、面板与唤醒回归、Debug Bundle 构建及组件一致性核对均已完成。
- [x] **#957/#968 已安装 Duo 构建。** `3b7d25e2` 的物理 ELF、计算器 Mach-O core 与逐线程保存的寄存器已从文件复核。另在本地测试页的渲染进程中采到 1 个运行中线程，LLDB 的线程 ID、PC、SP、LR 均与转储元数据一致。转储前已暂停的 VM 保持暂停，恢复后客体在同一启动会话继续运行。
- [x] **正式构建复验。** 已提交工作树并构建干净正式 Debug `76178042`（CDHash `3c870109…`），经本机 Launchpad（`2.19.0-local.ae372fb6`）放行并同步客体 `vphoned`（`edd81cba…`）后，完整复验 `5a7db83b` 进程原名核对（`p_comm_base64` 与不匹配拒绝）、物理内存 ELF、计算器运行/暂停态 core 及 WebKit 渲染进程 `live_threads=1`（LLDB 实测 PC/SP/LR 逐项一致）。
- [x] **#988 整机验收。** 在独立 APFS 克隆的 RootHide 客体（Irisin 5.1.8，`.jbroot-000114514191980C`）上使用正式构建 `76178042` 完成三层端到端验收：上游 `ellekit 1.2-3` 经 `dpkg -i` 安装并由 `vphoned` 重签 3 个通用动态库全部 6 个切片（`flags=0x0 → 0x2`）；`VPhone988Probe.dylib` 由 `launchdhook-vphone.dylib` 原子改写并在高信任应用 `Calculator` 内 `dlopen` 执行且无 TXM selector 38 崩溃；`SystemHook-vphone.dylib` 独立实测 root 直接修复与 `mobile` 非特权 `skipped=incompatible-signature`（`errno=13`）防崩路径。
- [x] **#955 Duo 冷启动、#986 创建参数。** 正式 Duo 连续两次冷启动均保持已开启的 Developer Mode。已修复 Launchpad CLI 在另一个工作目录使用本地固件相对路径的问题；客体与 cloudOS 两个参数均经已构建 CLI 的套接字请求核对。[差异、验收与范围](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#duo-的-developer-mode-与固件创建参数)
- [x] **#955 Minimal 整机验收。** 已补全移植上游 #955 剩余两项提交 `56cbd924`（`filesystem-exp-internal_release_type`）与 `3d554956`（`llb-exp-nvram_scrub_bypass`，提交 `69602e84`，53/53 单元测试通过），并定位修复 27.2 `TrustCache.withConstraintCategories` 丢失 `cryptexctl` 扫描重复项原始标志位（如 `amfid` 的 `0x01` `CS_TRUST_CACHE_AMFID`，触发内核 `tokenIsTrusted`/`StaticPlatformPolicy<2>` `EBADEXEC`）的真实缺陷（新增 `TrustCacheTests` 用例，四组共 61/61 通过）。使用含修复的新构建 `2.19.0-local.3bb248fc` 在短路径库 `~/github/vphone-cli/.build/duo955-272` 上经 Launchpad 完成非 X1 机型 `iPhone17,3` 27.2（`24B119`）/ cloudOS 27.2（`24B115`）`minimal` 整机闭环（`i173-955-v2`）：85 项补丁与 10 秒首次冷启动、Developer Mode 三次冷启动全流程（关闭 → `developer_mode.enable` → PreBoard 确认启用 → Boot 3 持久化 `AMFI: Developer Mode Is On`）、UDID 实读与 lockdown 配对、Xcode Personal Team 自动注册与签名（`Duo955Check-i173-v2.ipa` SHA-256 `0e7bd633…`）、`ideviceinstaller` 走 `installd` 安装（`Install: Complete`）、`apps.launch` 启动运行（`pid=493`、`frontmost_verified=true`、内核 `AMFI: profile validated the code signature`、`Documents/tap-probe.json` 与截图均一致）及无句柄停机。同期记录硬件边界：Duo `iPhone19,4` 27.2（`24B91020`）/ 27.2 `minimal`（`duo955-minimal`）可完成无拦截恢复，但在 M5 Pro（`FEAT_PAuth_LR=0`）上因 `arm64e.x1` 用户态且 `minimal` 不含 X1 lowering 于 PID 1 崩溃（`errno 86` `EBADARCH`）。[实测证据与修复记录](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#955-移植trustcache-amfid-标志修复与-iphone173-272-minimal-整机验收)
- [x] **#986 Vision Pro 专项。** 已补全移植 27.2 四项受限显示服务 IPC 适用版本与创建文档（提交 `7780cbdb`，`FirmwarePatcherTests` 85/85、`test-visionos-ipc`/`test-visionos-preferences`、`run-visionos-runtime-tests.sh` 及 4 组 Launchpad 测试全通过），并定位修复 `fw patches --json` 超 4,000 行触发 Launchpad 2.19.x 截断的回归（提交 `1bddd251`，改单行紧凑 JSON 并将 collector 上限提至 32,000 行）。使用干净构建 `1bddd251`（Launchpad `2.19.0-local.73013af7`）在 M5 Pro 本机完成 `RealityDevice14,1` visionOS 27.2.1（`24N124`）+ cloudOS 27.2（`24B115`）端到端整机复验（`vp272-986`）：创建/恢复/`cfw install`（含全部 6 项 `--allow`）、首启数据迁移（`data_migration_done=true`）、写入 `PluginDenyList`/`ForceNoBuddy` 后冷重启，宿主 `1280x720` 帧缓冲实拍确认原生 Home View 图标网格、Settings › General › About（`Apple Vision Pro`、`visionOS 27.2.1`）与 Safari 实网加载 `apple.com`，停机后 `lsof` 零句柄。[整机证据与截屏](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#986-vision-pro-272-受限显示-ipclaunchpad-截断修复与原生桌面整机验收)
- [x] **后续上游 #1016 评估、移植与 Duo 实机验收。** 已评估 `upstream/main` #1016（`36bb0e56` / `b4a9ec94`，`AppleParavirt*CommandEncoder` 直接 `-endEncoding` 垫片）完全适用于 Duo，并无冲突移植提交为 `8ecae2b2`。宿主 ASan/UBSan 回归（5 项）与 iOS `arm64e` `SystemHook-vphone.dylib` 交叉编译通过（无 `libobjc` 依赖）；已重编干净无 `-dirty` 的 `8ecae2b2` Bundle（Launchpad `2.19.0-local.dff540fa`），经 `cfw update-environment` 部署至独立 Duo 克隆 `duo1016`（`iPhone19,4` iOS 27.1 `24A94425`）并完成实机 `arm64e` Metal 探针验收：`SystemHook-vphone.dylib`（`894fa377…`）与 `vphoned`（`3c43ed1c…`）哈希逐字节一致，三个 `AppleParavirt*CommandEncoder` 均报告 `directEndEncoding=1`、`classAddMethod=0`、`owner=/usr/lib/SystemHook-vphone.dylib`，blit（`match=1`）/render/parallel 均 `status=4`、`error=nil`，`UnionOpenPlatform` 同款错误 swizzle 压测 `didAdd=0, hookCalls=1, match=1, status=4`，停机无残留句柄。[评估与实机证据](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#干净正式构建-8ecae2b2-与-1016-duo-实机-metal-探针验收duo1016)
- [x] **AutoPhone 通用辅助功能。** Duo 的 `accessibility.tree` 已接入 `guest_axruntime`。宿主回归 259 项、隔离 Duo 整机回归 1 项通过。[通用辅助功能整机验收](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#通用-guest_axruntime-整机验收)
- [x] **AutoPhone Rig 准备与首页加购。** 隔离 Duo 完成包库安装、应用接入检查、Rig 健康守护和首页 OCR 就绪验证。R1 黄金路径通过独立复核，草稿 R2、R3 单独通过。[Rig 与 UI 整机验收](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#2026-12-05-隔离-duo-的-rig-准备与点餐-ui-回归)
- [x] **点餐页右侧安全区与命中。** 同 PID 内外屏往返确认布局原因。点餐应用 `1ace092` 修正左右安全区，外屏购物车与地址页品牌中心均命中正确元素；AutoPhone `4124d1b85` 保留前台 PID 和遮挡校验。[点餐页命中与回归记录](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#2026-12-05-点餐页安全区与-ax-命中对照)
- [x] **点餐 UI 功能回归。** 隔离 Duo 外屏的 R1、R7–R33 分批累计 28/28 通过。前批通过 13 项，本轮通过剩余 15 项。R23 单独复跑在 277.186 秒内验证超限拒绝及购物车 4 份、¥164；R33 验证金额变化后拒绝使用优惠券及购物车实付 ¥37。[滚动、拒绝状态与分批结果](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#2026-12-05-点餐滚动视图与确认拒绝验证)
- [x] **R4–R6 首页录制。** 三份原始 trace 已核对摘要，按录制绑定构建复跑 3/3 通过。R4 原坐标在 Duo 外屏命中首页主标题，另按 AX 标识完成 Food AI 标题中心点击及首页签名复核。[录制与命中证据](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#r4r6-录制回放)
- [x] **AutoPhone 标题日常回归与 D0 入口。** R4 标题正负例已接入 pytest；隔离 Duo 确认主标题中心被拒绝、Food AI 中心点击后仍为首页。仓库内 D0 命令连续两次完成独立冷启动采集，均通过状态、面板与快照摘要核对。[回归入口与实测](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#2026-12-05-autophone-标题日常回归与-d0-采集入口)
- [x] **Duo 外屏首页布局基线。** 用户已确认 1398×2034 D0 原图。AutoPhone 提交 `5d09ee9c9` 冻结 v1；另一轮冷启动快照在 2,821,860 个受检像素中差异为 0。仅排除时钟和充电动态读数，右侧安全区变化拒绝通过。[基线、排除范围与复验命令](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#duo-外屏首页布局基线-v1)
- [x] **Duo 外屏首页日常视觉回归。** 每次 D0 采集自动比对 v1 基线。隔离 Duo 当轮 2,821,860 个受检像素差异为 0；右侧安全区单像素负对照返回 1，保留原始截图、差异图与报告。[日常回归与失败证据](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#duo-外屏首页日常视觉回归)
- [x] **独立客体开发签名。** iPhone17,3 恢复目标的隔离克隆通过既有配对校验、匹配描述文件重新注册及导出比对、开发签名 IPA 安装和前台启动。[实测与原始回执](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#开发签名描述文件与应用启动)
- [x] **本地分发检查。** 未签名 Release Launchpad 构建成功。Cask 11/11、许可声明回归和已有 Release Bundle 的严格验签通过。四语手册各 35 页，相对路径一致。[本地分发检查](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#本地分发检查)
- [x] **首次配对与描述文件热重载。** 独立 Vision Pro 完成 CoreDevice 首次配对并建立连接。独立 iPhone 在同一启动会话内验证撤销描述文件后拒绝启动、恢复授权后新进程进入前台。[命令与对照结果](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#独立客体首次配对与描述文件热重载复验)
- [x] **独立环境（虚拟客体与临时恢复闭环）。** 使用已验收构建 `2.19.0-local.59ffb36c`（`f7a2ed15`）在 macOS 27.2（`26B123`）上补齐全部可执行的独立环境实测：① 隔离 Duo（`iPhone19,4`、`0000FE01-C5A51D613717F61A`）经 Xcode Personal Team `3AA3QL69MQ` 自动注册并签发匹配描述文件 `0ac941fd-7a9f-4d8d-a8c6-499cff56bb59`，`ideviceinstaller` 走 `installd` 安装 `Duo955Check-duo.ipa`（SHA-256 `fbfd90eb…`，100% Complete），同会话 `9F552476-…` 内完成授权启动（`pid=592`）→ 移除拒绝（`launch refused`）→ 装回即起（`pid=637, frontmost_verified=true`）；② 独立 iPad（`iPad16,1` iPadOS 27.0.1 `24A446` + `cloudOS 26.4` `23E5207q`，8 vCPU、`--no-template`）11/11 全流程恢复启动，实测 GUI `设备 > 显示区域上的鼠标` 切换使 `mouse_uses_pointer` 实时 `true → false → true`、宿主 CGEvent 滚轮滚动 Settings 左侧栏（`Camera` `y: 624.5 → 100.5`）、宿主指针点击切换右栏至 `Display & Brightness` 及窗口旋转（`[1488,2266] → [2266,1488]`）；③ 独立 SE 3 / iOS 18（`iPhone14,6` iOS 18.6.2 `22G100` + `cloudOS 26.1` `23B85` + `cloudOS 18.6` `22G86` GPU 驱动，8 vCPU）11/11 全流程恢复启动，验证 `750×1334 @ 2x`、`mouse_uses_pointer=false`、Settings（`pid=448`）与 `accessibility.tree`；④ `cloudOS 26.1 (23B85)` 8 vCPU `VPhonePCCGPURecovery` 临时 VM 恢复与 GPU 驱动抽取、以及 `cloudOS 18.6 (22G86)` 1 vCPU 临时 VM 恢复（`ECID 0x51F92E57A1977214`、`Status: Restore Finished`、0 陷阱）均通过。临时机均已停机清理。[补齐实测记录](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#2026-12-06-独立环境补齐与四语手册预审验收)
- [ ] **外部硬件与发布门禁（硬外部依赖）。** 仅余三项需外部物理硬件/凭证/人工签核的事项：① **物理 USB / DFU 恢复**（本机未接入物理 iOS/DFU 设备，`xcrun devicectl list devices` 仅见离线 `ikolar`）；② **Developer ID 签名与公证**（钥匙串有效 `Developer ID Application` 身份为 `0`）；③ **四语手册 Argon 正式人工签核**（已完成全部 140 份文档 105/105 结构/参数/链接预审并补齐 `Documents/{zh,ja,ko}/networking/overview.md` 缺失的 `Addons/SOCKS5/README.md` 条目，0 缺陷待审）。

> 说明：此前误挂在本清单的「百度路线与高德取餐页」属 `autophone-internal` 上层业务 E2E，已从 `vphone-cli` 待办移出；`vphone` 侧的 `shell.exec` / `apps.open_url` URL 调度与无 handler 拒绝已完成验收。

## 2026-12-03 Duo 显示与 AutoPhone

- 折叠交接沿用三次冷启动共 18 次开合的原验收。v9 录像复算为 16/18。隔离候选 v10、v11、v12 分别为 11/18、14/18、13/18。三者的录像均无计数倒退，但都有未能确认画面源持续更新的区间，v11、v12 还各有一次合盖近黑。18/18 仍待完成，候选均未合入。[实验与证据](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#2026-12-03-合盖交接)
- AutoPhone 本地分支 `feat/duo-lock-state` 已通过锁屏、解锁和再次锁屏验收，三次读数均与客体一致。[锁屏验收](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#2026-12-03-autophone-客户端锁屏验收)
- 专用测试应用 `food_ordering_v2` 在隔离 Duo 上通过卸载和数据删除验收，首轮另经冷启动复查。按应用基线配置后，客户端在首页读到 20 个具名辅助功能元素。12 月 5 日已完成通用 AX、Rig 就绪和首页加购验证，其余 UI 与地图缺项见当前清单。[整机结果与复验命令](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md#2026-12-03-专用测试应用卸载与首页辅助功能)
- 12 月 3 日检查时，宿主钥匙串有效签名身份中有 1 个 Development 身份，Developer ID Application 身份为 0。MobileDevice 和 Xcode UserData 的默认 provisioning profile 目录均不存在。USB 树中带 iPhone 标签的是 Research Environment Virtual Machine，本次未发现物理 iPad 或 DFU 设备。默认 IPSW 缓存仅有 iPhone 27.1。四语手册各有 35 个 Markdown 文件，相对路径一致。新配对、开发签名与热重载、独立设备与固件验收、Argon 人工审阅、Developer ID 签名与公证仍待完成。

## main 2.19.0 分项同步（2026-12-02）

**#986 固件选择与验证。** 修复前，IPSW 缓存能从文件名读出 `RealityDevice14,1`，但设备类别为 `Unknown`，缺少 visionOS 标题。修复后，原始文件名、缓存文件名及改名后的 ZIP64 清单夹具均可识别，显示 `visionOS 27.2.1 (24N124)`。Duo 2.19 的 `fw catalog --json` 没有列出此机型，CLI 创建时需显式指定两份固件来源；Vision Pro 自动独立恢复，传入 `--slim off` 会被拒绝。[创建参数与验证范围](Research/Firmware/visionos_bringup.md#firmware-selection-in-duo-launchpad-219)

新增 IPSW 回归先在原实现复现标题断言失败。修改后 `IPSWCacheTests.sh`、`MachineProductTypeTests.sh`、`TemplatesTests.sh` 和未签名的 Launchpad Debug 构建均通过。本机默认 IPSW 缓存仅有 iPhone 27.1；在默认 VM 库未找到对应的 Vision Pro 恢复树。27.2 IPC 和原生桌面冷启动仍待验收。

本轮以正式 Duo 的 `211c499f` 为起点，对照 `main` 的 `5dfd335a`。五项功能仍有差异。

| 上游 PR | 本轮合入内容 | 剩余差异 |
| --- | --- | --- |
| #955 | CLI 功能目录与 Launchpad 预览同步了上游对 Userspace debugging 和 Developer Mode 调试范围的说明。 | 启动时的 NVRAM 清理策略、Developer Mode 跨重启持久化及离线激活客体的个人团队签名策略。 |
| #957 | 现有 core 保存流程接入上游的空间检查、单机转储互斥、按偏移写入稀疏文件及 JSON 写入。保存面板及五种语言的提示已同步。 | 整机物理内存映像、指定进程转储、相应控制接口与界面。 |
| #968 | | 进程 core 的逐线程寄存器状态及其验收，依赖 #957 的进程转储。 |
| #986 | 补录上游在同一 visionOS 版本上更换 cloudOS 后的显示结果，以及宿主原生桌面和客体兼容表面的观察范围。 | 27.2 显示服务 IPC 适配、对应的创建流程及 Duo 冷启动验收。 |
| #988 | | RootHide 动态库签名自动改写、安装与加载集成。通用文件替换在前次已合入。 |

回归命令 `zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-memory-dump-tests.sh` 通过 20 项检查。新增用例核对指定偏移的写入位置、写入字节数、前后数据及超出文件偏移表示范围时的错误。该回归使用合成文件。未启动客体。

macOS arm64 的 `VPhone` 和 `VPhoneLaunchpad` Debug scheme 均构建成功。Bundle 通过 `ValidateBundle.sh` 与 `codesign --verify --deep --strict`。两个产物均通过 `stage-package-notices.zsh --check … --require-notices`。包内 CLI 的 `fw patches --preset minimal --json` 已回读新的调试范围说明。Launchpad 构建关闭签名。构建日志位于本工作树的 `.build/main219-dec02-*-verified.log`。

## 对照 main 2.19.0 的分项合入（更新至 2026-12-01）

上游基线为 `5dfd335a`，正式 Duo 的合入起点为 `90b29774`。

| 提交 | 合入内容 |
| --- | --- |
| `034932cb` | #955 的设备树 syscfg、XS Max 目标板型、固件清单选择和客体代理内存上限。 |
| `bdda32fa` | #980 的 watchOS 27.2 配对、kernelcache 配置、扬声器配置文件选择、测试和四语兼容表。 |
| `92563060` | #986 的 Vision Pro 识别、独立恢复、宿主窗口信息、摄像头轮询、GPU 配置、虚拟显示产品、无头服务及可选的无窗口迁移。 |
| `ba49150a` | Bundle 与 Launchpad 版本更新到 2.19.0，四语下载页同步上游发行记录。#948 同步机器操作、安装、连接重试、RPC 说明和评测用例，保留 Duo 的双屏几何与 RPC 兼容约定。 |
| `1232a1d1` | #988 的通用文件替换修复。签名器使用独立临时文件并原子替换目标。回归覆盖原有同名文件、只读权限、所有者、组和八个并发签名调用。 |
| `988e96dc` | 补入 #955 的 trusted darwinOS 应用开发限制、#986 的上游冷启动观察和截图、#948 的客体操作说明及评测断言。 |
| `51ef5290` | #955 的系统卷与 OS cryptex 版本文件路径定义已同步，安装器沿用原有两个路径。#948 的客体操作说明补齐首次启动选项约束，以及区分两个安装阶段完成状态的方法。 |
| `c45488d7` | #948 按 Duo 已实现的功能完成同步。补齐首次启动的两阶段安装、IPA 安装与清理、宿主预检、暂停及诊断边界，保留双屏截图与输入坐标、RPC 兼容约定。 |

**#948 验证。** 对照了上游提交 `8765392b` 涉及的全部 10 个文件。宿主截图回归通过，RPC 兼容回归通过 38 项，方法目录检查覆盖 212 个名称，零失败。37 个本地 Markdown 链接及锚点检查通过，9 个评测用例通过 JSON 结构检查。本轮未运行模型评测，也未启动真实客体验证。

**验证。** 在独立工作树构建 macOS arm64 Debug 的 `VPhone` 和 `VPhoneLaunchpad` scheme，Launchpad 关闭签名。Bundle 记录的提交为 `ba49150a`，通过 `codesign --verify --deep --strict`。`vphone-cli fw catalog --json` 返回 Watch7,18 的 watchOS 27.2 与 cloudOS 27.2（24B115）配对。`fw patches --json` 返回板级配置和无窗口迁移的声明。FirmwarePatcherTests 八组定向回归通过 135 项，跳过 4 项，失败 0 项。跳过项需要成对的 Apple 设备树及 watchOS 音频样本。CoreKit 的 FirmwareCatalogReportTests 通过 21 项。Launchpad 的 MachineProductTypeTests、BundleNamesTests 和 TemplatesTests 脚本通过。本轮未执行固件恢复或冷启动。折叠显示沿用下节的验收条件。

第二轮使用同名文件用例在修复前复现文件丢失，修复后 `VPhoneSignTests` 四组共 32 项通过。两个 Debug scheme 构建通过。提交 `988e96dc` 的 Bundle 通过严格签名校验。用其 `vphone-cli sign --apple-adhoc` 签名只读夹具后，文件通过系统签名校验，权限、所有者、组和旁边的原有文件均保持原值。所有者与组检查使用当前构建用户，未测试跨用户所有权变更。四语文档站经 `npm run build` 构建通过，产物包含上游 visionOS 截图。文档站检查发现的两处本机绝对链接已改为原始 Duo 提交链接。本轮未在客体运行新签名器，也未复验上游 visionOS 桌面。

12 月 1 日通过 `git ls-remote` 核对 `upstream/main` 与 `origin/main` 均为 `5dfd335a`。`51ef5290` 的 `CustomFirmwareBuildVersionTests` 共 6 项通过，含真实 plist 夹具。Debug Bundle 构建及严格签名校验通过。使用包内 `cfw patch-build-version` 验证了试运行保留原值、写入指定构建号，以及重复执行后 SHA-256 一致。本轮未执行整机安装或冷启动。

## 其余五个上游 PR 的接手记录（2026-12-01）

上游 `main` 为 `5dfd335a`。以下每项均以 #948 完成后的 Duo 提交 `c45488d7` 为基线。冲突文件来自逐个 PR 的三方试合并，比较范围包含该 PR 已分项移植的内容。文件数只表示 Git 报告的冲突，不能据此判断还有多少功能未合入。路径均相对于仓库根目录。

复核单个 PR 时，将 `pr` 设为该节的上游合并提交，再运行以下命令。

```sh
git merge-tree --write-tree --name-only --no-messages --merge-base="${pr}^1" c45488d7 "$pr"
```

有冲突时命令退出码为 1，首行是结果树对象，后续各行是冲突文件。

### #955（上游 `041e0ffa`）

**已合入。** `034932cb` 合入设备树 syscfg、XS Max 板型、恢复清单选择和客体代理内存上限。`988e96dc` 同步 trusted darwinOS 与 Xcode 应用开发限制说明。`51ef5290` 同步系统卷与 OS cryptex 的 `SystemVersion.plist` 路径。

**剩余差异。** `3d554956` 的 LLB/iBoot NVRAM 处理及 Developer Mode 跨重启持久化，`56cbd924` 的内部发行类型及离线激活客体的个人团队应用签名策略。对应预设、测试和文档仍有差异。Duo 尚无这两项行为的运行验证。

**冲突文件（16 个）**

```text
AGENTS.md
Documents/en/launchpad/launchpad-cli.md
Documents/ja/launchpad/launchpad-cli.md
Documents/ko/launchpad/launchpad-cli.md
Documents/zh/launchpad/launchpad-cli.md
Documents/zh/machines/cryptexes.md
Research/0_binary_patch_comparison.md
Research/Firmware/trusted_darwinos_cryptexes.md
VPhoneExecutable/VPhoneCommand/FirmwarePatcher/PatchSets/FirmwarePatchSetCatalog.swift
VPhoneExecutable/VPhoneVirtualization/Resources/patches_presets/homepod-mini.plist
VPhoneExecutable/VPhoneVirtualization/Resources/patches_presets/homeview.plist
VPhoneExecutable/VPhoneVirtualization/Resources/patches_presets/standard.plist
VPhoneExecutable/VPhoneVirtualization/Resources/patches_presets/tvos-4k.plist
VPhoneExecutable/VPhoneVirtualization/Resources/patches_presets/tvos.plist
VPhoneExecutable/VPhoneVirtualization/Resources/patches_presets/visionos.plist
VPhoneLaunchpad/VPhoneLaunchpad/Application/VPhoneLaunchpadPreview.swift
```

### #957（上游 `ed3abee9`）

**已合入。** 此 PR 的新增功能无移植提交。Duo 早先的 `d1dd4992` 已支持基础 `memory.dump`，`618232fb` 支持保留用户的暂停状态。

**剩余差异。** 整机物理 RAM 和指定进程的驻留内存转储，以及对应的宿主界面、符号资源、四语文档和测试均未作为此 PR 合入。Duo 的现有 socket 处理器只实现原有 core 格式，没有 `process.dump`。

**冲突文件（1 个）**

```text
VPhoneExecutable/VPhoneVirtualization/UI/VPhoneHostAutomationServer.swift
```

### #968（上游 `febc44d7`）

**已合入。** 此 PR 无移植提交。

**剩余差异。** `11800564` 为 #957 的进程转储增加每个线程的寄存器状态、输出和测试。Duo 缺少 #957 的进程转储入口，原有 core 中的 vCPU 状态不覆盖该功能。此处的文件清单按 #968 单独对比；先改变 #957 的合入状态会改变冲突结果。

**冲突文件（11 个）**

```text
Documents/en/machines/memory-dumps.md
Documents/ja/machines/memory-dumps.md
Documents/ko/machines/memory-dumps.md
Documents/zh/machines/memory-dumps.md
Research/Host/process_memory_dump.md
VPhoneExecutable/VPhoneVirtualization/Tests/GuestMemoryTests.swift
VPhoneExecutable/VPhoneVirtualization/Tests/run-guest-memory-tests.sh
VPhoneExecutable/VPhoneVirtualization/UI/VPhoneHostAutomationServer.swift
VPhoneExecutable/VPhoneVirtualization/UI/VirtualMachine/GuestMemory/VPhoneGuestDebugStub.swift
VPhoneExecutable/VPhoneVirtualization/UI/VirtualMachine/GuestMemory/VPhoneGuestMemoryDumps.swift
VPhoneExecutable/VPhoneVirtualization/UI/VirtualMachine/GuestMemory/VPhoneKernelSymbols.swift
```

### #986（上游 `5f883028`）

**已合入。** `3d8072c2` 修正 `otool` 输出读取。`92563060` 合入 Vision Pro 机型识别、恢复选择、宿主窗口信息、摄像头轮询调整、GPU 与虚拟显示配置、客体服务和可选的无窗口迁移。`988e96dc` 收录上游冷启动观察和截图。

**剩余差异。** 27.2 的受限显示服务 IPC 适配仍有差异（`27dd90ac`、`79e6db17` 及后续调整）。尚未完整移植依赖这些设置的创建说明。visionOS 27.2.1（24N124）与 cloudOS 27.2（24B115）的原生桌面、Settings 和 Safari 结果来自上游，Duo 尚未复验。

**冲突文件（3 个）**

```text
Research/0_binary_patch_comparison.md
VPhoneExecutable/VPhoneCommand/FirmwarePatcher/PatchSets/FirmwarePatchSetCatalog.swift
VPhoneLaunchpad/VPhoneLaunchpad/Control/VPhoneLaunchpadControlCommands.swift
```

### #988（上游 `893bf2cc`）

**已合入。** `1232a1d1` 合入签名器通用文件替换修复及回归，覆盖独立临时文件、并发写入和文件元数据。

**剩余差异。** `708f87ed`、`93ba3ae5` 涉及的 RootHide 动态库签名识别与自动改写、客体安装及加载路径集成、相应测试和构建接入仍未合入。`1232a1d1` 的新增回归覆盖通用文件替换行为。

**冲突文件（2 个）**

```text
VPhoneExecutable/VPhoneCommand/VPhoneSign/Signing/VPhoneSigner.swift
VPhoneExecutable/VPhoneCommand/VPhoneSignTests/VPhoneSignStyleTests.swift
```

## 折叠候选的页面连续性验收与时序对照

- [x] 正式候选验收已接入逐帧页码。已知三处展开倒退均被检出，历史候选按新检查通过 14/18，原检查通过 16/18。
- [x] 同机基线与合盖提前释放各三轮，首次合盖最长页码停留中位数分别为 632、232 ms。提前释放候选通过 12/18，保留在实验环境。
- [x] 展开渐隐缩短到 33 ms，两轮共六次展开中四次倒退；一次 347 → 346 可由同轮外屏原生截图复核。历史 342 → 341 的外屏网格对应关系重放通过。[页码验收与时序对照](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#合盖释放与展开渐隐的单变量对照)
- [x] 保持末帧后直接切换、目标帧提前就绪后直接切换各三轮，分别通过 4/18、1/18。前者九次展开均未检出相邻可读页码倒退，最长停留 968 ms。后者五次展开在释放请求后倒退。两组均已恢复，动画改动保留在实验环境。[直接切换验收与复跑命令](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#保持末帧后直接切换的隔离对照)

- [x] 自有 App 的 10 次冷启动、60 次开合已按提交帧号、呈现回调、内屏截图与宿主录像对齐。Safari 第二次展开撤层后的 193 → 192 对应缩放遮罩 192，同轮门户为 193。回归保留这一来源差异及两个候选内容相同时的限制。[逐帧证据与回归](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#撤层后旧页的自有-app-与-safari-对照)
- [x] 重放六次 Safari 冷启动的 18 次展开。普通撤层前读到 10 对相邻内屏页码，仅一对前进；提前撤层的九次展开均有两次内屏提交，但均未在覆盖区间完整采到内屏截图。另两次带提交图像的冷启动确认，连续两次内屏提交的页码前进后，第三次提交和宿主均可在实际撤层前倒退。[覆盖区间、反例及复跑命令](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#撤层前的内屏截图与提交页码)
- [x] 在同一次展开中区分目标应用内容与仍显示旧页的缩放遮罩，核对遮罩退出时序并完成新候选 Safari 三次冷启动验收。归档确认 `SBContinuousFoldResizeMorphOverlayView` 在 `postflight` 后仍滞留 520–603 ms。双向目标屏遮罩抑制 + 双向 `0.85s` 线性渐隐的 v9（`a97aea9f…`）通过 **16/18**（**18/18 原生连续性全通过、0/18 停帧、0/18 近黑、0/2,591 主屏幕闪帧**；**展开连续三代 v7/v8/v9 达成 27/27 全通过**；仅余 2 处合盖 `hold_close_dissolve` 后 21/78 ms 的 1 帧倒退）。候选保留在隔离环境，已恢复 `b082e81a…` 基线。[遮罩抑制三轮验收与复跑命令](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#抑制内屏缩放遮罩与-postflight-立即撤层的隔离验收)
- v9 合盖录像出现两处一帧页码倒退（122 → 121、410 → 409）。两次均在渐隐事件后，现有日志无法确定倒退帧来自哪一层。[事件与录像时间对照](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#v9-两次倒退与客体事件的时间对应)

## 当前待办：隔离 Duo 第二次展开

- [x] 对齐 B 组两次有效冷启动的 154 个宿主录像帧和 7 张原生截图。对照轮的 219 → 217 比首次采到第二代缩放遮罩早至少 0.51 秒，倒退后仍有三次采样只见第一代遮罩。随后内屏已显示 220，宿主仍为 217。刷新轮的宿主在撤罩请求前已从 217 推进到 219、237。[同轮时序与回归断言](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#第二次展开中遮罩采样原生截图与录像的时序)
- [x] 已补测两份完整录像的主屏幕闪帧。第二次展开在对照轮为 0/163 帧，刷新轮为 0/165 帧，两轮阳性对照分别命中 15、18 帧。[扫描与持帧取证验证](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#已有两轮的主屏幕扫描与持帧取证)
- [x] **补齐冷启动对照。** 同一构建的四轮已完成。两轮对照均在 postflight 前倒退，最长停留 1,035、298 ms。两轮刷新未检出倒退，最长停留 1,768、700 ms。四轮第二次展开主屏幕检出 0/617 帧，每轮阳性对照均命中。每组两轮，继续刷新保留在实验环境。[四轮结果及复现记录](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#四轮-postflight-刷新对照与提交图像实测)
- [x] **核对持帧层实际提交。** 独立复现中 16/16 次提交均取得图像，持帧层先从 203 回到 202，随后宿主相邻帧出现同向倒退。停留期间，遮罩为 202，门户为 203，内屏和宿主均为 202。
- [x] **复现退回 217，区分两个候选图层的页面内容。** 新冷启动中，宿主相邻帧从 218 退回以 217 为主的叠化帧。覆盖首帧的内屏截图为 217，两个遮罩实例先后保存同一张 217，门户三次读到 218。旧画面与缩放遮罩对应。原始 219 → 217 当时缺少分层像素，只能确认首帧最接近同轮内屏合成截图。另一次定点展开在 144 帧中检出连续两帧主屏幕。[同轮原始证据及复跑命令](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#第二次展开退回-217-的同轮证据)

## 首次合盖与正式 Release 待办

- [x] 第三轮首次合盖的 202 ms 内，七个宿主帧均为 122。三次区间内提交中，宿主帧最接近第一份网格；停帧后首帧才接近第三份网格和同期内屏截图。已接入三轮归档回归。[七帧的页面计数和像素差](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#首次合盖停留在-122-的七帧)
- [x] 两次带标记的首次合盖均复现页码 122 跨过交接，分别持续 233、433 ms。第一轮先只见内屏镜像标记，随后两组标记同帧，再只见持帧标记；同轮 Display 1 截图也读到 122。两次透明窗口对照确认持帧层参与页面呈现。历史七帧缺少分层标记，唯一来源仍无法回溯。[首次合盖的可见图层对照](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#首次合盖的可见图层对照)
- [x] 正式 Release `6b272515` 通过原路径预检和两次隔离冷启动。WDA 三个角度首次双路回读均通过，Spotlight 三种焦点状态通过，GUI 与无窗口进程正常退出，套接字消失且三个状态文件均无句柄。[正式包整机复验](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#正式-release-6b272515-的整机复验)

## 2026-11-30 上游同步、正式构建与折叠复验

正式 Duo 已移植上游网络网关直连、代理信息脱敏、客体 CA 命令修正及构建脚本修正。新 Release `6b272515` 已构建并通过严格签名校验，授权后该构建通过原路径预检，WDA、Spotlight 和退出清理均已在该构建上实测通过。提前取帧候选经摘要核对，三次冷启动严格通过 16/18，九次 Safari 展开共检查 1,323 帧，均未检出主屏幕。第三轮首次合盖和第三次展开仍有重复画面，候选保留在隔离环境。[本轮提交、运行条件及分项结果](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md)

离线重放在九次展开中确认三次相邻录像帧的页面计数倒退，其中两次原连续性检查通过。第三轮第三次展开的外屏原生截图已从 342 回到 341，交接后的外屏客户端提交与较旧画面的 RGB 网格一致。首次合盖的重复区间内有三次内容不同的持帧提交，后续带标记冷启动的可见图层结果见上节。[页面计数、像素采样与回归命令](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#九次展开的页面计数与首次合盖的提交记录)

隔离 Duo 已完成展开交接后的外屏 `display_clients` 单变量对照。六次冷启动、每组九次展开，继续提交与保留上一画面均有 3/9 次页面计数倒退。至少 150 ms 的亮度重复分别见于 4/9 和 1/9 次展开，主屏幕检出均为 0 帧。保留上一画面的三次倒退均发生在第二次展开、首次内屏持帧提交之后。该策略保留在实验副本。下一项证据是这段时间内提交的内屏页内容与原生内屏画面的对应关系。[实验设置、分轮数据与回归入口](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#展开交接后的外屏客户端提交对照)

内屏四阶段采集已完成。三轮完整窗口树和一轮仅采切换器窗口的探针均保留 B 组行为。已定位 `SBMainSwitcherWindow` 内的缩放过渡遮罩，以及两个引用同一来源的门户。四轮的第二次展开共检查 206 对相邻可读录像帧，未复现旧录像的倒退。当时的窗口树未包含候选图层的页面计数。[图层类型、透明度、调度延迟与复跑命令](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#内屏迁移过渡的四阶段图层采集)

隔离 B 组的第二次展开已分别复现 204 → 203 和 208 → 207。稀疏采样轮的门户来源连续三次读到 208，两个先后出现的缩放遮罩节点持有同一张 207。内屏前景和相邻录像帧都从 208 回到 207。两个候选中，旧画面与缩放遮罩对应。触发切换的合成事务仍待确认；204 → 203 那轮的首帧附近两路内容相同。两次复现均通过原连续性检查，外屏策略继续留在隔离环境。[图层像素、同轮对齐与回归命令](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#稀疏采样定位-208--207)

前两轮对照在第二次展开中观察到不同遮罩实例的叶图层引用同一个 `CASlotProxy`。静态绑定点位于遮罩初始化方法中的 `setContents:`。两轮实测均走带 coordinator 的揭示判断并保留原返回值。继续刷新组在 postflight 后提交了 5 页，但页面仍连续 54 帧停在 217。后续两轮已通过宿主预检并完成采集，四轮汇总见当前待办。[创建路径、同轮 PTS 与实验回执](Research/Integration/duo_m5_20261030/SYNC_AND_ACCEPTANCE_20261130.md#缩放遮罩的创建路径与-postflight-内屏刷新对照)

## 2026-11-30 AutoPhone IPA 安装

正式 Duo 和 AutoPhone 客户端已接入只读的 SpringBoard 安装前检查。隔离 Duo 上已完成 `food_ordering_v2` Release IPA 的整机安装。两份客体暂存文件与原包摘要一致，LaunchServices 注册和 `Info.plist` 回读通过，安装后两个暂存目录均为 0 项。[依赖、构建标识与分项结果](Research/Integration/duo_m5_20261030/IPA_INSTALL_20261130.md)

## 2026-11-30 AutoPhone RPC 兼容

正式 Duo 已适配 AutoPhone 通过 `shell.exec` 发出的客体诊断、显示偏好文件检查、应用前台恢复、网页和地图链接、IPA 暂存目录准备及单文件清理。客户端就绪探针使用 `capabilities` 和 `apps.list`。在已核对的三个客户端分支中均未发现业务直接发送 `shell.cancel` 或 `agent.health`。

五套客户端编解码器共通过 72 个协议用例。隔离 Duo 上已验证应用前台恢复、Safari 网页请求和页面内容、地图无处理程序时的拒绝行为，以及客体身份和显示偏好探针。地图应用内的成功路径仍待验证。AutoPhone 客户端 `c2697606c` 已修复锁屏时的前台误判。隔离 Duo 实测确认，锁屏时客户端忽略 SpringBoard 占位值，解锁后可识别 RunningBoard 已确认的测试应用。[业务调用与整机证据](Research/Integration/duo_m5_20261030/AUTOPHONE_RPC_20261130.md)

## 2026-11-30 分支归并

`main` 跟随上游。本地 `main` 从 `5be63853` 快进了 73 个提交，与 `upstream/main`、`origin/main` 同指 2.19.0（`5dfd335a`）。本仓库的 Duo 和 AutoPhone 功能开发集中在 `duo-integration-20261030`。可用 `git worktree list` 定位正式工作树。

| 正式提交 | 合入内容 | 验证 |
| --- | --- | --- |
| `edd3596a` | 合入 11 月 26 日候选。新增空闲后的铰链回归，分离启动回归改用隔离主目录的日志路径。 | 原先分批验收的六项生产改动在两个分支相同。本次合并只改动两份回归脚本，均通过语法检查。五个本地 `codex/duo-*` 分支的尖端均已进入正式历史。 |
| `6f19974b` | 修复 IcliKit 将 WDA 的 `.xctest` 识别成 app extension 的问题。独立 daemon 和完整 Bundle 使用同一修复。纳入 WDA 铰链和宿主 Spotlight 回归探针。 | 独立 daemon 从空 DerivedData 构建成功，三种扩展分类用例通过。最终 Release Bundle 的 iOS、tvOS daemon 均含修复符号。Spotlight 探针编译通过。11 月 29 日旧工作树中 WDA 的 120°、0°、180° 回读和三种 Spotlight 焦点状态均有整机记录。[WDA 与 Spotlight 验收](Research/Integration/duo_m5_20261030/UPSTREAM_DISPLAY_SYNC_20261104.md#webdriveragent) |
| `d56cc94e` | 适配上游 `5560f4c8` 的 `vphone.sock` 退出清理。保留 Duo 双屏参数和 `0600` 权限，清理前核对套接字的设备号和 inode。 | 五组 CoreKit 测试 36/36 通过，包含真实本地套接字的监听、关闭和同路径替换。截图与摄像头回归通过。GUI 定位 88 项检查全部通过。 |

正式工作树从 `VPhone` scheme 构建的 Release Bundle 版本为 2.18.0，`codesign --verify --deep --strict` 通过。宿主预检显示 AMFI 拒绝本次构建的 `vphone-vm`（CDHash `865a18cad0935e31a08637243864649cebc71193`）。这套组合的 WDA、Spotlight 和 VM 真实退出清理仍待整机复验。本轮构建、Xcode 测试结果及宿主预检日志在正式工作树的 `.build/duo-consolidation-20261130/`。

| 其余来源 | 处理结果和待办 |
| --- | --- |
| `autophone/release`、`codex/autophone-dual-host-20261101` | 双宿主分支已在旧单屏基线 `2.15.0-ap.2` 中。正式 Duo 已移植定位、摄像头和无损截图。旧宿主协议拒绝大于 1 MiB 的响应，整体移植会改变 Duo 的截图响应行为。三个旧版 RPC 的实际调用及本轮适配见上节。 |
| 旧 Duo 工作树 | 启动稳定性脚本、显示报告和相关记录已在正式分支。剩余折叠显示实验继续以正常定位配置下三次冷启动、18/18 次开合严格通过、九次 Safari 展开均无主屏幕闪现为合入条件。 |
| `origin/codex/autophone-local-validation` | 独有提交 `6bf10707` 记录 11 月 5 日的单屏验收，保留作历史参考。扫码恢复的调用方修复位于另一仓库 `autophone-internal`。 |
| 上游 `main` 2.19.0 | 除上表的套接字适配外，正式 Duo 继续沿用此前分批合入的上游改动。按 Git 祖先关系，`main` 尚有 68 个提交不在正式 Duo 历史中，其中包含已单独移植的内容。在 `d56cc94e` 对完整 `main` 运行 `git merge-tree`，有 18 个冲突文件，涉及客体 API、虚拟机控制、版本配置及文档等。 |

## 2026-11-28 当前状态

Duo 的对照基线为 `990a86b7`，本轮评估使用本地远程跟踪引用 `origin/main`（`0d495a8a`）。本地 `main` 指向 `5be63853`，落后该引用 67 个提交。`codex/duo-main-20261126` 已纳入 #947、#966、#976、#977、#978、#985。此前候选组合的整机受测提交为 `e94b99d1`，生产代码与 `ce694a80` 相同。本地正式 Duo（`duo-integration-20261030`）已分别合入全部六项。四项后续合入的提交、回归结果与待验范围见下表。

| 项目 | 当前证据 | 下一步及完成条件 |
| --- | --- | --- |
| 清醒开合连续性 | 首次合盖复现中，四个显示上下文合成的持帧输入与外屏原生截图的 144 个 RGB 点逐点相同。单独采样主屏根场景可以重现该输入。可见性对照确认证据窗口内隐藏持帧会露出近黑画面，标记首次出现在 433 ms 重复区间结束之后。 | 暂停同类显示实验和 GNSS 单项对照。持帧与系统过渡层对原 400 ms 最终呈现的贡献尚未区分。[外屏取帧与可见性对照](Research/Integration/duo_m5_20261030/AX_AND_OPENING_20261125.md#首次合盖的持帧可见性对照) |
| 展开时的前台应用画面 | 此前一次 Snapshot 展开连续 33 帧显示主屏幕。名为 cover28-early 的一轮 Live 诊断中（录像期间客体回读为基线库），合盖 3/3，展开 2/3；三次展开扫描 464 帧均未检出主屏幕。 | 显示合入条件保持为正常定位配置下三次冷启动 18/18 严格通过，且九次 Safari 展开均无主屏幕。当前无合格的三轮结果。 |
| 上游候选的其余整机回归 | 同一 CDHash 已通过宿主预检。双屏 AX 点击 6/6、双屏无损 PNG、定位、摄像头与扫码均通过。常亮锁屏两轮共 12/12 次交接。Auto-Lock 的 30 秒、Never 及恢复原值均通过。 | 本批候选的上述项目已验收。后续若修改显示路径，复测受影响项目。[候选整机复验](Research/Integration/duo_m5_20261030/AX_AND_OPENING_20261125.md#11-月-26-日候选整机复验) |
| 独立环境及分发 | OrbStack 的 Debian 容器已通过生产调度函数的只读 SSHFS 回归。15 个 CPU 上，13 个任务的实测并发峰值为 4；固定在两个 CPU 后，仍创建 4 个读取器，实测峰值为 2。15 轮结束后映射均归零。本轮 WDA 端口未提供服务。已确认宿主测试进程有辅助功能权限，Spotlight 已启用 ⌘Space。Launchpad 未签名 Release 构建成功，正式 Duo 的完整 Release Bundle 已在本地构建并通过严格签名校验。 | 其余验收包括独立 iPad、其他固件、物理 USB／DFU、新配对、Development 签名与 profile、WDA 和宿主快捷键。发布前另需四语手册 Argon 审阅、Developer ID 签名及公证。 |

11 月 28 日本地构建使用 `VPhone` scheme、`Release` 配置和 macOS arm64 目标，生产源码为 `0dd361ac`。构建内 `ValidateBundle.sh` 通过，随后对 `.build/local-host/Build/Products/Release/VPhone.bundle` 运行 `codesign --verify --deep --strict --verbose=2`，退出码为 0。构建与校验日志在 `.build/remaining28/{release,release-seal}.log`。宿主快捷键前置检查确认当前控制台测试进程有辅助功能权限，已启用的 Spotlight 快捷键是 ⌘Space；VM 窗口聚焦、宿主窗口聚焦及 VM 退出后三种真实行为待测。

### 四项正式提交及合入后回归

各项均在前一项定向回归通过后合入。每个正式提交的稳定 patch ID 均与对应候选提交相同。

| 改动 | 正式提交 | 合入后验证 |
| --- | --- | --- |
| #947 分离启动 | `ded9dea5` | CoreKit 五组定向测试 37/37、Launchpad 日志路径测试通过。隔离副本上分离启动脚本 11/11，覆盖就绪、退出、超时、日志权限、停机后重启与磁盘读取者。 |
| #977 停机确认 | `4a56616a` | `BundleActivityTests` 21/21。真实停机后立即重启成功。只读对照中，同一个读取进程在停机返回后仍持有磁盘；最终磁盘、NVRAM 和 SEP 存储均无打开句柄。 |
| #976 daemon 空闲优化 | `3f23963a` | AX 层级测试通过。两次不同 boot UUID，各静置 12 秒后展开，再静置 12 秒后合盖。提供方均无持续采样，四次已应用回执均有相应的协调器面板归属记录。设置应用八次 AX 查询均得到其前台 PID 和 3 个节点，均达到设定的遍历深度上限。每轮前后客体能力列表一致。 |
| #966 新机 cloudOS 选择 | `9651e835` | 固件目录 21/21，机型、模板和创建计划测试通过。正式 CLI 的目录交由 Launchpad 的生产选择函数处理，iPhone17,3 的 iOS 26.5、27.0.1、27.2 三组结果符合预期。27.2 的 Standard 选择 cloudOS 26.4，Minimal 选择 27.2（24B115）。iOS 27.2（24B119）与 cloudOS 27.2（24B115）的实际恢复及恢复后冷启动保留为待验。 |

最终 VPhone Debug Bundle 和关闭代码签名的 Launchpad Debug 构建均通过。正式工作树 `.build/local-admission/` 保存各项构建日志、测试回执和 `four-patch-ids.txt`。宿主整机测试使用各项正式提交编译的 CLI；配套的 VM 程序使用此前通过预检的原路径。#976 在隔离客体内回读的 vphoned 和铰链库 SHA-256 均与本次正式构建一致。最终副本已停机，来源副本三个状态文件的 inode、大小和修改时间与测试前一致。

复跑入口为 `VPhoneCoreKitTests` 的五组分离启动测试、`BundleActivityTests`、`FirmwareCatalogReportTests`，以及 `VPhoneLaunchpad/Tests/{ConsoleLogPathTests,MachineProductTypeTests,TemplatesTests}.sh` 和 `VPhoneDaemon/Tests/run-hierarchy-tests.sh`。整机复跑沿用候选提交 `8d5c534b` 的 `run-detach-launch-live.sh` 和 `guest-idle-hinge.zsh`；分离启动脚本使用工作树内的专用日志目录。

FoldDisplay 继续暂停。显示合入仍要求正常定位配置下三次冷启动，18/18 次开合通过原连续性检查，且九次 Safari 展开均不得短暂显示主屏幕。上述铰链和 AX 回归只计入 #976。

## 六项上游改动的独立合入评估（合入前记录）

以本地正式 Duo 的 `2157bb76` 为基线，六个移植提交各自单独执行 `git apply --cached --check` 均通过。另从该基线分别导出对应的项目源码，只应用该项改动，在六份独立目录执行下表测试。此前的组合整机证据保留其适用范围。六项均未修改 FoldDisplay；#976 改动了铰链状态读写，与首次合盖的输入链路有关。其余五项没有发现以修复画面重复为前置条件的代码依赖。

| 改动 | 范围及现有证据 | 建议的独立合入依据 |
| --- | --- | --- |
| #978 Homebrew cask（`ce694a80`） | 修改分发脚本、手册及工作流。独立本地服务器夹具 10/10 通过。 | 正式 Duo 提交 `e23d5f60`。合入后分发夹具 10/10 通过。启用发布另按发布配置和翻译审阅处理。 |
| #985 Auto-Lock（`ec278ce3`） | 修改 daemon 自动锁定设置及 profiled 所需 entitlement。独立回归 44/44；同批 daemon 在隔离客体已验证 30 秒、Never、恢复至 300 秒及有效值回读。 | 正式 Duo 提交 `5655a9f9`。合入后 Auto-Lock 回归 44/44 通过。 |
| #966 新机 cloudOS 选择（`ab40a6cc`） | 修改固件目录、Launchpad 新机配置和模板匹配。独立固件目录测试 21/21，机型选择和模板脚本均通过。 | 可独立评审合入。证据覆盖配置解析和创建计划；实际使用新配对完成恢复仍需对应固件。 |
| #977 确认 VM 停机（`5a806159`） | 修改 CLI 停机确认及 CoreKit 状态文件、控制套接字检查。独立 BundleActivity 21/21。虽与 #947 共用 CLI 文件，补丁可独立应用，CoreKit 独立编译通过。 | 用一次真实 `vm stop` 后立即重新启动验证 CLI 集成，并核对句柄释放；同时保留不能将无关读取进程作为 VM 终止的测试。 |
| #947 分离启动（`2d6cd4c2`） | 涉及 CLI、CoreKit、Launchpad 的启动、就绪、日志路径和会话生命周期。独立五个 CoreKit 套件 37/37，Launchpad 日志路径脚本通过。 | 用隔离 VM 执行已有 `run-detach-launch-live.sh`，核对父进程退出后的运行、就绪／失败回执、日志和停止后重启。与 #977 可共用整机环境，保留各自结果。 |
| #976 daemon 空闲优化（`b69151d3`） | 修改能力缓存、AX 遍历、铰链服务心跳及姿态状态的新鲜度判断。独立 hierarchy 测试通过，组合候选已有双屏 AX 6/6 和铰链回执。 | 建议单独复测静置后首次开合的提供方状态、回执和协调器送达，并检查 AX 缓存及 Duo 能力。当前没有证据将该改动与重复帧建立因果关系。 |

单项测试工具分别是 `scripts/tests/brew-cask-tests.zsh`、`VPhoneDaemon/Tests/run-auto-lock-tests.sh`、`VPhoneLaunchpad/Tests/{MachineProductTypeTests,TemplatesTests,ConsoleLogPathTests}.sh`、`VPhoneDaemon/Tests/run-hierarchy-tests.sh` 及 `VPhoneCoreKitTests` 定向套件。源码副本和完整日志位于候选工作树 `.build/cover28/independent/`。以上独立源码测试先于本次正式 Duo 合入。

### 11 月 28 日本地合入及候选复核

正式工作树依次应用 #978、#985，每次提交后分别运行 `zsh scripts/tests/brew-cask-tests.zsh`（10/10）及 `zsh VPhoneDaemon/Tests/run-auto-lock-tests.sh`（44/44）。两次提交的稳定 patch ID 分别与对应的候选提交相同。工作树内的 `.build/local-admission/` 保存日志。其余四项在新的正式基线 `5655a9f9` 上各自通过 `git apply --check`。

| 候选改动 | 本次新增证据 | 合入判断及验证范围 |
| --- | --- | --- |
| #947 分离启动 | 现有 `run-detach-launch-live.sh` 在隔离副本上 11/11 通过。覆盖父进程退出后客体就绪、超时、重复启动、子进程退出、模拟 panic 日志、日志权限、停机再启动及短时／长时读者。 | 建议合入。独立源码的 CoreKit 37/37；整机使用六项组合的候选 Debug Bundle。测试脚本按 Foundation 的隔离主目录选择日志目录，权限测试在工作树内执行。 |
| #977 停机确认 | 停机后立即重新启动成功。补做一次停机时的只读进程对照，CLI 报告该进程的 PID 并返回 stopped；随后检查该进程仍持有同一磁盘的只读句柄。读者自然退出，最终检查 Disk.img、nvram.bin、SEPStorage 均无打开句柄。 | 建议合入。独立源码 BundleActivity 21/21，加上组合候选的真实启停。 |
| #976 空闲时的 daemon 行为 | 两个不同 boot UUID，各在静置 12 秒后首次展开，再静置 12 秒后合盖。四次采样间隔均为 0，提供方状态时间戳至新回执均超过 10 秒；同一轮每项请求前后的提供方 PID 和 service ID 相同。4/4 次 CoreMotion 回执报告目标角度、applied 和 provider_running。每次请求后读取的新增日志都记录了协调器的面板归属变化。两轮前后的能力列表各自一致，设置应用两屏共 8/8 次有界 AX 查询均返回同一轮的前台 PID 和 3 个节点；第二轮的 4 次查询均记录 max_depth。 | 建议合入。已核对 vphoned 和铰链库与受测 Bundle 的 SHA-256。面板归属来自协调器 primaryWindowScene 的回读；此项只验证姿态送达和 AX。 |
| #966 新机 cloudOS 选择 | 将候选 CLI 的 `fw catalog --json` 送入 Launchpad 实际的 `defaultCloudOS(restoredSystem:)`。iPhone17,3 的 26.5、27.0.1、27.2 在 Standard 下均选 26.4；Minimal 仅在 27.2 选自身的 27.2（24B115）。27.0.1 有需要 27 内核的约束，但目录未列出匹配镜像。机型、模板及创建计划夹具均通过。 | 建议按配置选择范围合入。实际恢复与冷启动待验；本机 IPSW 缓存中的 iPhone 固件为 27.1（24A94425），该项的真实配对需要 iPhone17,3 27.2（24B119）和 cloudOS 27.2（24B115）。 |

候选回归脚本提交为 `8d5c534b`。在候选工作树运行 `run-detach-launch-live.sh` 及 `Research/Integration/duo_m5_20261030/Regression/guest-idle-hinge.zsh`，运行日志、两轮回执和目录选择结果在 `.build/duo-admit28/`。来源副本的磁盘、NVRAM、SEP 存储 inode、大小及修改时间在试验前后相同。正式 Duo 的 FoldDisplay 持续暂停；仍须在正常定位配置下三次冷启动、18/18 次开合通过原连续性检查，且九次 Safari 展开均不得短暂显示主屏幕。

## 2026-11-25 整机回归（较早构建）

基线为 `ac34a9f5`。双屏坐标点击 6/6，两屏首次平面 AX 查询失败。三轮显示交接确认 18/18，严格连续性 15/18。原始 PNG、MOV、请求和报告保存在 `.build/accept-ac34a9f5/runs`。修复的实验设置和验收边界见[本轮记录](Research/Integration/duo_m5_20261030/AX_AND_OPENING_20261125.md)。五个上游 PR 的合并取决于四项整机复验。

正式 Debug Bundle 的四项整机复验通过。两块面板通过 AX 定位的点击回执 6/6，展开和合盖严格连续性 18/18，双屏无损 PNG、定位及摄像头扫码通过。正式文件的运行证据在 `.build/duo-ax-continuity-fix/runs/`。

## 2026-11-20 功能分支状态

Duo 功能分支为 `duo-integration-20261030`。本地已纳入合并提交 `ea7515ba`，其中汇总了当前候选、原工作区的冷启动回归及黑帧诊断记录。

1. [x] 本批 main 已在独立 Duo 工作树合并，合并提交为 `7637fe8e`。
2. [x] AutoPhone 定位、摄像头和二维码已验收。独立 Duo VM 已验证固定与流式定位回读、静态图与循环视频的 v3 复制回执、应用扫码回调，以及异常退出和强杀后的旧码保护。见[接口与整机验收记录](Research/Integration/duo_m5_20261030/README.md#2026-11-19-独立-duo-vm-整机验收)。

3. [x] 展开时的显示连续性。已修复展开过渡图层重用起始画面造成的倒退。独立 VM 上，带提交标识的三次展开在修复前有两次倒退，修复后可识别的呈现均保持顺序。已修复原生截图切屏重试时对新面板的重复查询。四轮无标识复验中，12/12 次展开均在窗口内获得内屏原生图，3/12 次通过严格检查。两次内屏输出纯黑，九次录像重复段内未证实目标来源内容更新。见[原生采样复验](Research/Integration/duo_m5_20261030/OPENING_NATIVE_20261120.md)。见[候选回归与帧号核对](Research/Integration/duo_m5_20261030/OPENING_CONTINUITY_20261119.md)。

候选的前三轮正式复验中，展开严格通过 5/9。带诊断采样的归档记录到一次宿主动画帧号从 46 回到 45。该阶段的记录见 `7f9add2e`。

第 3 项离线复核已完成。两张纯黑内屏 PNG 均在所有权交接之后、模式切换完成回调之前渲染。同期的宿主 MOV 和 JPEG 均与此前 LCD 画面接近。具体产生黑色的图层未查明。九个重复区间中有一个记录到一笔可见内屏持帧提交，九个区间均缺少两次可比较的可见内屏读回。下一次定向取证需要同一合成帧的整屏和图层状态，以及可与宿主呈现关联的提交标识。[正式录像离线复核](Research/Integration/duo_m5_20261030/OPENING_NATIVE_20261120.md#四轮正式录像的离线复核)

独立副本定向复现确认，第二次展开的内屏 IOSurface 在 PNG 编码前已为纯黑。黑色样本缺少与整屏同一合成帧的图层记录，具体图层仍未查明。标记轮中，235 ms 重复区间的 8 张 MOV 帧均呈现 LCD 提交 59，第一笔可见内屏页提交 61 在区间结束后，后续提交 68–70 已与 MOV 帧对应。独立副本已恢复普通组件并正常关机。[第二次展开定向复现](Research/Integration/duo_m5_20261030/OPENING_FRAME_ID_20261120.md)

使用 `render_display_to_target` 的服务端渲染树对齐两轮黑色整屏读回。两轮排除 `SBWindowSceneAuxiliaryContentWindow` 后都恢复可见，前后完整快照仍全黑。同接口排除状态栏的对照仍全黑。确认辅助内容窗口遮挡这两次复现。日志在该窗口条目前截断，窗口为何输出黑色仍未查明，第 3 项继续待验收。[服务端合成与遮挡对照](Research/Integration/duo_m5_20261030/OPENING_RENDER_SERVER_20261120.md)

第二次展开的同请求采集确认黑色来自 `SBWindowSceneAuxiliaryContentWindow` 窗口层的背景。一次冷启动中，前一次合盖后的上下文提交 392 写入不透明黑色背景，第二次展开时五次同请求整屏读回均为黑色。提交 511 移除该背景，下一次整屏读回可见。子树无 `contents` 表面，控制器根视图始终为 `opacity 0`。提交 392 的 SpringBoard 调用方未定位，第 3 项仍待验收。[辅助窗口子树与提交记录](Research/Integration/duo_m5_20261030/OPENING_AUX_SUBTREE_20261120.md)

后续追踪定位到 `SBWindowSceneAuxiliaryContentController` 写入辅助窗口的不透明黑色背景。FoldDisplay 在清醒展开预检和交接到内屏时清除该背景。独立 VM 四轮冷启动确认交接 24/24，12/12 次展开在窗口内取得内屏原生 PNG，共 114 张，目标原生截图与宿主录像均无近黑帧。展开严格通过 8/12，另外四次的宿主录像重复区间仍缺少已配对的内屏内容更新证据。锁屏常亮 6/6 次交接通过。第 3 项仍待验收。[修复与冷启动复验](Research/Integration/duo_m5_20261030/OPENING_AUX_SUBTREE_20261120.md#修复后的冷启动复验)

展开预热和 SpringBoard 压暗、模糊开关的清理已绑定到原生过渡，相关回归通过。独立 VM 三轮冷启动确认交接 18/18，展开严格通过 8/9、合盖 9/9，目标截图和宿主录像均无近黑帧。第三轮第二次展开仍有约 367 ms 的重复区间，期间未取得内屏 PNG。同一外屏亮度摘要此前也出现过，即使本轮的四项 SpringBoard 开关已关闭。第 3 项仍待验收。待核对实际产生暗色外屏画面的图层和过渡读取的效果配置。[预热范围与剩余重复区间](Research/Integration/duo_m5_20261030/OPENING_AUX_SUBTREE_20261120.md#预热和原生效果的过渡范围)

服务端排除对照确认了外屏折叠效果窗口的遮挡。清醒展开时，持帧采样排除该窗口，交接时保留上一张已过滤的帧直至内屏图层装好。最终构建两轮有效冷启动录像中，展开严格通过 6/6、合盖 5/6，交接确认 12/12，无近黑帧。第二轮第二次合盖仍有约 162 ms 的宿主重复，区间内未取得目标外屏更新证据。第 3 项仍待验收。[暗色外屏对照与修复](Research/Integration/duo_m5_20261030/OPENING_AUX_SUBTREE_20261120.md#残留暗色外屏与持帧采样)

FoldDisplay 新增 `_observationProxies` 钩子，在 SpringBoard 遍历无序 `_observersToProxies` 前先跟随 `primaryWindowScene` 所有权切换，并在移除内屏根层时以禁动画 `CATransaction` 立即提交刷新；相关单测、捕获与时间线 23/23 项回归通过。候选 `4e6e88bc` 在高负载（16.6–18.9）下的三轮独立冷启动录像确认交接 18/18、0 近黑帧、0 暗色外屏探针、0 不可用，严格通过 10/18（合盖 6/9、展开 4/9；第 2 轮合盖 3/3 且 `swap → hold_follow_owner` 仅 10.1–12.8 ms，第 3 轮合盖均无 ≥150 ms 宿主重复）。AOD 回归 6/6 保持常亮且未触发清醒持帧（`0-2-open` 稳定期末尾出现一次短暂 `cover → inner` 抖动致 `handoff.tsv` 5/6 确认）。独立副本已恢复基线并验证只读根卷、停机来源未改动且无句柄残留。第 3 项仍待验收。[观察者顺序修复与三轮复验](Research/Integration/duo_m5_20261030/OPENING_AUX_SUBTREE_20261120.md#观察者遍历前跟随所有权切换)

低负载复验完成收口：同一提交 `f7604b17` 的候选 `4e6e88bc` 在宿主低负载（1 分钟负载 3.17–4.25）下于新 APFS 克隆副本完成三轮独立冷启动录像，确认交接 18/18、**严格连续性 18/18 全部通过（展开 9/9、合盖 9/9，三轮 `strict-exit=0`）**，窗口内目标原生 PNG 277 张（开 101 / 合 176），0 近黑帧、0 不可用、0 次 ≥150 ms 宿主重复区间、0 暗色外屏探针（43 笔过滤持帧最大 RGB 均为 255）、18/18 命中 `_observationProxies` ABI 且 `swaps=1`；三轮报告重放逐字节一致。低负载 AOD 回归首轮于折叠前对照组期因开机早期锁屏唤醒中止，复跑 `watch-aod-lowload-2` 通过 `f5-clock.mjs --aod`（`sample-exit=0`）及 `f5-handoff-report.mjs --require-handoff` **6/6 确认**（`exit=0`，交接 15–43 ms，无清醒持帧与抖动）。克隆副本已恢复基线 `a96179b7` 并冷启动核对 21 项库一致、`root_read_only=true`、`trace=0`、正常关机，停机来源元数据不变且无打开句柄。第 3 项验收收口。[低负载独立冷启动复验与收口](Research/Integration/duo_m5_20261030/OPENING_AUX_SUBTREE_20261120.md#低负载独立冷启动复验与收口)

4. [x] 新构建 `vphone-vm` 直启采内外屏无损 PNG（2026-11-23）：基于 `444fc92a` 完成完整 `VPhone.bundle` 构建、严格签名、AMFI 准入（CDHash `6437fb6c…`）与离线截图回归；在 `duo-panel-geometry-20261119` 的独立 APFS 克隆副本上直启新 `vphone-vm` 冷启动（UUID `F93F0B39…`，`root_read_only=true`，`vphoned` `a2d105d0…`，`FoldDisplay` `4e6e88bc…`），经真实 `vphone.sock` 由 AutoPhone `VphonePngScreenshotAdapter` 与直连 `screenshot` 实采内屏 2007×2853（ID 7，预览 669×951）和外屏 1398×2034（ID 1，预览 466×678）sRGB 无损 PNG 均通过（`lossless=true`），正常关机且停机来源未改动、无打开句柄。见[面板截图复测](Research/Integration/duo_m5_20261030/README.md#duo-面板截图复测)。

## 2026-11-19 维护清单（合并前评估）

`main` 跟随上游，Duo 和 AutoPhone 功能由 `duo-integration-20261030` 维护。本地 `main`、`origin/main`、`upstream/main` 已对齐到 `6def288b`。Duo 与新 main 的共同祖先仍为 `13169405`。

| 待办 | 当时的证据与完成条件 |
| --- | --- |
| 接入本批上游改动 | 相对共同祖先，main 有 53 个提交，含 12 个第一父链上的 PR 合并。以 Duo 已提交版本 `5b229227` 预演合并，有 3 个冲突文件：`FirmwarePatchSetCatalog.swift`、`FirmwarePatchSetCatalogTests.swift`、`Research/0_binary_patch_comparison.md`。集成时需核对目录和预设的既有选择、Duo 的显示与输入，以及 AutoPhone 依赖的设备身份和宿主接口。预演未包含工作区的显示候选。 |
| 在 Duo 核对 AutoPhone 接口并补齐差异 | 功能来源分支 `autophone/release` 为 `bb533bd7`，Duo 未包含该分支头。其宿主接口包含 `capabilities`、摄像头呈现／状态／停止、定位源与流控制，以及纵向无损 PNG 回执。Duo 宿主源码未检出这些同名命令分支或无损回执。逐项核对调用方请求、应答与客体回读，并用 Duo 候选复验定位、摄像头／二维码和截图。11 月 5 日点餐验收及三个 App 的六次启动记录位于 `origin/codex/autophone-local-validation`，设备为 `autophone-a`。 |
| 展开时的显示连续性 | 持帧候选的三次正式冷启动确认交接 18/18，展开严格通过 5/9。出现 1 张近黑目标内屏 PNG，宿主 MOV 近黑帧为 0。候选暂缓合入，停止追加同类冷启动。重启排查的条件为取得同帧的服务端图层与合成结果、可复验的黑页对照，或能将目标内容提交与宿主呈现配对的新证据。见[正式验收与阻塞项](Research/Integration/duo_m5_20261030/RELIABILITY_123_20261116.md#展开持帧修复收口与合入阻塞项)。 |
| 独立环境验收和分发 | 待验收项目包括新配对、Development 签名与匹配 profile、独立 iPad 指针和滚轮、旧固件与 27.2、Linux FUSE／并发、物理 USB／DFU、WDA HTTP 和宿主快捷键。发布前仍有四语手册 Argon 审阅、Release 构建、Developer ID 签名和公证。具体条件见下文及[第 5–7 项记录](Research/Integration/duo_m5_20261030/FOLLOWUP_567_20261116.md)。 |

## 2026-11-16 归并基线

当时的上游基线为 `13169405`（2.17.1），完整归并保存为 `7e18551b`。以下保留各阶段的执行和验收记录。

## 整体接入优先

当前显示交接跟进（2026-11-17）：[x] 重放历史原生采样并核对三次 `source_changed`、两张近黑 PNG 和方向回读；[x] 调整源校验时机，增加一次重新绑定和短间隔亮度采样；[x] 独立副本三轮共 18/18 次交接，14 次重新绑定成功，0 次不可用，完成正常关机；[ ] 近黑原生图和方向过渡原因未查明，严格连续性验收仍失败。短间隔采样确认 400 ms 摘要重复段内内屏从全零亮度恢复。见 [显示交接回归](Research/Integration/duo_m5_20261030/RELIABILITY_123_20261116.md#2026-11-17-显示交接回归)。

显示连续性追加诊断：[x] 冷启动复现黑帧和方向过渡，将黑帧与内屏点亮请求及模式变化回调对齐；[x] 检验铰链与方向发送顺序及虚拟内屏持续通电，保留失败证据；[x] 取得方向稳定时多次原生源内容变化证据，包含两个 MOV 亮度重复区间；[x] 对齐内屏合成页与原生截图，合成页已出现全零网格；[x] 恢复原库、核对根只读并关机；[ ] 确认合成页黑态及方向过渡的具体触发条件，修复并通过三轮完整验收。见 [追加诊断](Research/Integration/duo_m5_20261030/RELIABILITY_123_20261116.md#显示连续性追加诊断)。

显示场景诊断已对齐主场景交换、Snapshot 遮罩、模式回调与内屏页。已复现新铰链状态与旧设备方向同时进入姿态处理，以及撤除内屏方向锁后转为横向。方向修复候选三轮 18/18 次交接全程采样为纵向，0 次不可用，0 个 MOV 近黑帧。三轮严格报告仍失败，四张目标内屏 PNG 为纯黑，九次交接缺少 MOV 重复区间内的同源更新证据。待确认黑态的具体触发操作并修复。见 [内屏场景提交与方向仲裁](Research/Integration/duo_m5_20261030/RELIABILITY_123_20261116.md#内屏场景提交与方向仲裁)。

当前任务（用户明确要求解决第 5–7 项）：[x] DriverKit 选择／Preboot 修复冲突核对与一致化；[x] 保留原沙盒失败、完成独立测试身份的派生进程验收；[ ] 第 7 项部分完成：实际 LLDB 附加／读写／恢复、原地址 inline hook、现有 CoreDevice 配对的协议往返已通过。仅使用冻结 Bundle 和 `duo-overall-20261116`。详见 [第 5–7 项记录](Research/Integration/duo_m5_20261030/FOLLOWUP_567_20261116.md)。

DriverKit 的 live DeviceTree 属性为 `01000000`，原备份没有该属性；停机后经公开选择命令移除一项冲突覆盖，pending=0，plan／receipt 字节不变。独立冷启动 `cold-run.ywGia8F6` 再次核对属性、文件摘要及原组件通过。独立 RemapContext 使用 no-sandbox／no-container，在无 custom-trust 的新 PID 中通过 20/20 remap、80 aliases、两种库和两种子进程 exit=0；原 RemapProbe 的 executable 摘要未变，原断言及同 PID 642 的 process-fork 拒绝保留。LLDB 实际写入后运行中回读 41→73→41，原地址 hook 42→91→42，生成任务均卸载；现有 CoreDevice 配对两轮通知往返均为 3/3。

第 7 项保留的问题：修改后的 alias 恢复 RX 返回 2，真实 LLDB 上下文及单独增加 dynamic-codesigning 的对照均未解决，原因未查明；传统 lockdown validate 返回 Trust 响应等待，未建立新配对。宿主有效签名身份为 0、目标无已装 provisioning profile；用户确认暂无 Development CMS App／匹配 profile，明确保留注册／热重载正向验收缺口。来源副本、宿主安全设置及生产补丁未改动；收尾状态见上述记录。

上一轮执行顺序（用户明确指定 1 → 2 → 3）已完成本轮检查：[x] AX 修复独立冷启动；[x] 显示交接／方向最小复现与受控像素验证；[x] 启动稳定性两组三次有界冷启动。第 2、3 项的有限通过不计为历史间歇问题已修复。目标仍为 `duo-overall-20261116`，使用冻结 VM 和已测 AX daemon，结束后恢复原 daemon／marker／设置；未执行擦除恢复、来源副本操作或发布。

最新结果：候选冷启动 `cold-run.EnCziTP5` 核对独立 boot UUID 和 daemon hash 后，AX 9/9×3、原脚本实际点击 6/6、命中 15/15／锁屏拒绝通过。六种支持姿态的原生 PNG 有 24/24 个颜色点匹配 App 测得的窗口→固定坐标；Safari 恢复循环 3/3，通过不替代所有 App 的方向保证。两组各六次交接均确认，MOV 观察窗口无近黑帧；最长缩略亮度摘要重复约 465／440 ms。连续原生组仍有目标内屏近黑截图 2 次、unavailable 3 次，以及过渡期 0°↔90°变化；完整原因未查明。

启动稳定性：原 daemon 的无变化重设和首次实际展开各 3/3 冷启动通过，六个不同 boot UUID，固定 CDHash 六次预检均通过；首次 posture 分别约 32–37 ms／98–285 ms。RPC 未连接、姿态超时和 AMFI 拒绝均未复现，旧原因未查明。六轮均恢复合盖纵向、Auto-Lock 300 秒、锁屏／熄屏与低电量原值后正常退出 0，无状态句柄。AX／显示轮的 shell 收尾曾因编辑运行中驱动出现解析错误，原错误与 VM exit=0 分开保留。见 [顺序验收与诊断](Research/Integration/duo_m5_20261030/RELIABILITY_123_20261116.md)。

当前后续（用户要求继续推进）：内屏普通 App 的 AX 默认过滤已修复，App 直接 posix_spawn EPERM 已取得同 PID 的沙盒 process-fork 拒绝日志；鼠标菜单／偏好／指针策略自动化回归已补齐。实际 iPad pointer 外观和滚轮仍需独立 iPad guest。复用 `duo-overall-20261116` 和冻结 VM 宿主进行无恢复诊断，候选只临时切换 daemon；已恢复原 daemon／标记／设置，正常关机 exit=0、无状态句柄。独立系统、发布、宿主新增安全变更和擦除恢复不由该步骤自动授权。

后续完成记录：`cold-run.qYvDOWMq` 上，原 daemon 的最小复现三次均为未过滤 9／默认 4；候选 daemon 三次均为 9／9，原 `patch-port-touch.mjs` 不改断言通过 6/6 实际点击，独立 AX 命中 15/15 与锁屏拒绝通过。真实 RPC 派发新增回归在旧实现有两项失败，修改后 244 项通过，原生几何及点坐标回归通过。完整 Bundle／严格签名及 UI 返回结构检查通过。仅普通 App 的双显示查询按 App 边界重新计算 visible，并校验查询期间 PID／前台／面板／App 尺寸；单显示与 SpringBoard 原路径保持。

App 直接启动本轮仍失败：RemapProbe PID 2927 的两次 EPERM 与内核 `Sandbox: RemapProbe(2927) deny(1) process-fork` 对应，原 aggregate 断言继续失败。该次 20 项 remap 仍通过；本轮没有移除 App 沙盒或修改 TXM。鼠标模式回归编译真实菜单方法／偏好／策略代码，覆盖默认与非法值、模式单选、视图更新、16 组策略及新进程读取持久化 Touch，已接入 CI；真实 iPad 工作流未计为通过。详见 [后续诊断与修复](Research/Integration/duo_m5_20261030/FOLLOWUP_AX_SPAWN_20261116.md)。

用户当前方向：优先完成剩余功能组的生产接入，细节诊断和扩展验收后置。以下为建议执行顺序，固定上游仍为 `13169405`；具体差异见 `UPSTREAM_REMAINDER_20261115.md`，历史状态由下文较新的生产记录更新。

- [x] 固定当前接入基线：75 个文件的已实现／已验证改动保存为本地提交 `119f1529`，保留测试与研究记录。
- [x] 第一组生产接入，#909＋#911：PCC OS image GPU 提取、版本匹配／AEA 回退、临时恢复 vCPU 策略和 SE 3／transport 依赖已完成；相关回归通过，旧固件运行验收后置。
- [x] 第二组生产接入，#921：SPTM 组件、语义补丁、pipeline、PatchKit／Launchpad 目录、预设和 drift 已完成，cloudOS 18 版本门槛与相关回归通过；旧固件多 vCPU 运行验收后置。
- [x] 第三组生产接入，#920：鼠标模式、偏好持久化、菜单及 iPad pointer／touch 已接入，保留 Duo 坐标转换；编译与静态回归通过，组合副本两面板原生 VZ 触摸 6/6 通过。鼠标菜单切换与 iPad pointer 外观未验收。
- [x] 第四组生产接入，#926：QuartzCore planner、声明、CLI、安装／撤销已接入，保留共享缓存修改归属；92 项相关回归、实际 DSC 离线应用／撤销和组合副本分支／旧 undo 归属核对通过。不将其作为已有显示诊断的已确认修复。
- [x] 前四组接入收尾：目录、预设、CLI、收据、Launchpad 与 2.18 版本契约已核对；upstream → main → Duo 归并、完整 Bundle／Launchpad 构建及本轮 Duo 组合验收已执行。原 AX 过滤和 App 直接 posix_spawn 失败继续单列。
- [x] 最后一组生产接入，#900：trusted darwinOS／persistent Cryptex 的 RPC、菜单、cryptexctl 来源、恢复回退、manifest／TSS 和信任缓存依赖已接入。27 项 CoreKit、95 项补丁／目录、200 方法契约、spool、schema、完整 Bundle／Launchpad 与严格签名通过；实际独立系统运行验收后置，不加入 Duo 27.1 默认计划。

每组保留编译、补丁选择／版本门槛、兼容／撤销等必要回归。可以集中执行实际组合验收，不要求完成所有独立设备和扩展工作流后才继续下一组生产接入。

前四组生产接入已分别提交为 `c040e52c`、`4ba8aad6`、`931cc136`、`add61aef`。完整 Bundle、深度严格签名、CLI 目录和 framebuffer verb 通过；Launchpad 和版本契约回归通过。组合候选采用 2.18 系列，最低 Bundle 版本同步提高。Duo 实际 framebuffer／输入组合验收仍待候选准备。独立推进最后一组 Cryptex 的生产接入，不将其加入 Duo 默认计划。见 [整体接入记录](Research/Integration/duo_m5_20261030/OVERALL_PORT_20261116.md)。

归并代码与静态校验完成：Cryptex 保存为 `6b60c43e`，版本／组合校验保存为 `6ad8f6f1`；本记录随 `main=13169405` → Duo 的本地合并提交保存。保留本地 AX／坐标、旧收据、spool、取消／连接代次保护、静态内屏和 FoldDisplay。归并后方法 203／0、逻辑 1,262／0、49 项 CoreKit、188 项补丁／目录、补充 166 项、136 项 Swift stub、56 项模板／ProcessRunner、方向 10/10、元素点击和 guest 测试通过；完整 Bundle／Launchpad、严格签名与实际 CLI 往返通过。新隔离副本 `duo-overall-20261116` 已准备，实际 Duo DSC 的试运行、应用、重复应用、字节级撤销及旧 owner 归属验证通过。原失败日志保留，临时只读挂载已清理。9 项环境更新及两次冷启动组合验收尚未执行；最终候选 AMFI 准入保留批准门。无新恢复或 guest 安装。

用户已批准最终候选（`7e18551b`／2.18.0，VM CDHash `5f3f79e7c4eaf331b1f0a438fcddf9042835ce19`）对新副本 `duo-overall-20261116` 的 AMFI 准入、一次环境更新及两次冷启动组合验收。197 个候选文件／严格签名和目标元数据核对通过，状态文件无句柄。管理员认证／安装会话已启动，日志为 `.build/overall-port-20261116/REVIEWED/root-approved.log`；同一范围不再询问批准。原副本与 TXM 来源副本不启动或更新。

组合运行入口已保存为 `Regression/overall-runtime.zsh`、`overall-checks.zsh` 和 `overall-candidate.mjs`。入口固定审核 Bundle／目标，单独核对 Bundle 197 个文件、CDHash 和严格签名，不把获批更新导致的目标元数据变化计为 Bundle 损坏。现有原生输入、AX、方向、remap／受控 exec、原设置恢复断言继续保留；失败不计为通过。候选校验和脚本语法检查通过。截至本次检查，原管理员会话 `42115` 仍存在，系统认证进程存在，安装日志尚未创建；未重复启动准入或安装。需完成现有系统认证窗口后继续九项补丁核对和两次冷启动。

上述等待为历史状态，用户随后完成系统认证，同一会话的准入与一次环境更新均退出 0。九项环境补丁全部 applied=true／pending=false，非 Guest 收据不变；继承的 DeviceTree DriverKit restore 漂移仍保留。实际七项 DSC 的 14 条写入原始值匹配更新前来源、当前字节均已改变；GLES 标记存在，GPU compiler identity 与实际插件匹配，GPU bundle 严格签名通过。QuartzCore 实际分支匹配候选，23 条规范化基线记录（含新 framebuffer 记录）保持，X1 word store 与独立验证过的规范化基线逐字节相同，包含迁移的 8 条原始指令。

两次冷启动 `cold-run.7fsGjEjo`／`cold-run.1q6rKAtH` 均核对最终 daemon、21 项库、DriverKit／HID、36 项 AX 文件与原备份、pairing 文件及根只读。两轮各 20/20 remap、80 个 alias、两种外部 dylib 和两种受控 exec 通过；实际 App 签名均不含 custom-trust，App 直接 posix_spawn 两种签名仍为 EPERM，aggregate 保持失败。首轮缺少 TapProbe、且实际 Trust 提示阻断 Home 的前提失败保留；第二轮安装已有生成探针、拒绝提示并核对 20 次消失后，原生输入 6/6、AX 15/15／锁屏拒绝及 8 项方向／拒绝／原生来源检查通过。内屏 AX 默认过滤仍缺少 tap-8，原断言保持失败。两轮均恢复合盖纵向、Auto-Lock 300 秒、锁屏／熄屏及低电量原值，正常关机 exit=0、无状态句柄。只读挂载已清理，前后连接镜像列表相同；来源副本未启动或更新。

本轮执行、首轮前提失败、DSC 规范化比较和 GPU 签名布局检查的原失败均保留于 `.build/overall-port-20261116/`，命令和范围见 [组合验收记录](Research/Integration/duo_m5_20261030/OVERALL_PORT_20261116.md)。没有擦除恢复、推送或发布。整体生产接入完成；独立系统、完整鼠标模式／pointer、显示内容方向像素验证和协议／调试细节仍为后置项目。

后置清单继续保留：首次姿态超时、间歇启动／AMFI 拒绝的历史原因，显示交接近黑原生截图、摘要重复与方向过渡细节；LLDB、CMS／真实 profile 热重载、local pairing 协议、App 沙盒内派生进程验收；独立 iPad 指针／滚轮／窗口流程、旧固件矩阵、27.2、Linux FUSE／并发、物理 USB／DFU、WDA 与宿主快捷键。发布准备另列四语手册审阅、Release 产物、Developer ID 签名和 notarization。

## 2026-11-16 生产移植

固定上游 `13169405`，起点 `c07ee974`。本轮修改工作树，未推送或发布。旧评估条目保留当时状态，以本节为当前进度。

- [x] DriverKit：运行树、Preboot 修复、设备族排除及回归通过。新副本两次冷启动均有 driverkitd／HID dext 和 Virtual USB Touch Screen；两面板原生 VZ 触摸 6/6 通过。
- [x] local pairing：语义发现、安装与撤销接线、合成负例及真实 27.1 镜像签名／重复应用通过；实际协议连接和真实 iOS 18 输入未验收。
- [x] X1：完整转换／可选安装器、35 项独立 AX＋HomePop、旧选择／备份／收据兼容及只读审计。36 项真实备份共 3,168 条指令的转换、签名、重复应用和撤销通过；两次冷启动的 36/36 实际文件匹配候选，原备份不变，收据迁移通过。12 项 debug-library 实际文件无剩余 X1，严格签名 12/12，原始备份共 31,013 条待转换指令；LLDB 未验收。
- [x] TXM：native remap／profile、旧 ID 兼容、precheck 优先级及两条静态候选。8 个生产组合通过，显式 precheck 保持旧标准输出。工作树 standard 候选跟随上游 native remap；仅切换 TXM 的新副本已完成恢复和下列运行范围，不等于其他启动链开关或完整 standard 已验收。
- [x] 完整 2.16.0 Bundle、admission、深度严格签名、Launchpad 构建、15 个 suite／164 项回归和 CLI 存盘／导出往返通过；CI 已接入。
- [x] 已批准的运行验收：`a91b9e15…` AMFI 准入、宿主预检、新副本 `duo-patches-20261116` 环境更新、收据和两次冷启动均通过。显式保留旧 precheck、关闭 remap；不能计为 native remap 验收。21 项环境库、原 daemon、根只读、两面板原生输入、AX 命中 15/15 和锁屏拒绝通过。KFC 前台 PID 在 15 秒内保持，Food AI 有可点击 AX 元素。两轮均恢复合盖纵向、Auto-Lock 120 秒、锁屏／熄屏和低电量原值后正常关机，退出 0、无状态句柄；未执行恢复。
- [x] 内屏普通 App 的 AX 发现修复：原 4/9 失败由桥接层 Main 边界过滤解释；按 App 坐标空间修复后，热更新和独立冷启动均 9/9×3，原 `patch-port-touch.mjs` 断言与六次实际点击通过。原失败证据保留，单显示／SpringBoard 原路径不变。
- [x] TXM 候选准备：新身份副本 `duo-txm-remap-20261116` 的 126 项固件比较仅 TXM 不同，payload 匹配生产静态 remap 候选；来源关闭的三个启动链项继续关闭，RestoreRamDisk 沿用来源文件。原比较失败及重新生成产物保留。
- [x] TXM 独立运行验收的已测范围：用户批准新副本 DFU／擦除恢复／停止／CFW 安装和运行验收后执行完成。默认签名、仅移除 custom-trust、再次冷启动后各 20/20 remap、80 个 alias，实际 RX、字节比较与执行通过；两种外部 dylib 均构造器=1／返回 73。ldid／Apple ad-hoc 两种 standalone 的受控 exec 注入均在两轮通过，自身路径匹配、exit=0，临时作业已卸载。原始 VM 和旧验收副本未启动。
- [x] TXM 擦除恢复：绑定新副本 ECID `0x0C5CF189506BC959` 的恢复成功，记录 iOS 27.1／cloudOS 26.4 和 102 项启动链补丁；TXM 收据含 remap、不含 precheck。随后仅停止该副本的 DFU 进程，退出 0。
- [x] TXM CFW 安装：用户完成系统管理员认证后，同一安装会话成功退出 0；日志记录完整安装成功，无 `[!]`／failed／Error。安装后 remap 为 enabled/planned/applied，precheck 三项均 false，二者 pending=false。
- [x] TXM 冷启动与清理：同一 CDHash 的宿主拒绝在有效授权内重新准入后通过；拒绝原因未查明。两次冷启动、36/36 AX 文件、21 项库、根只读和 pairing 文件核对通过。实际 Preboot TXM 的 IM4P 与 payload 均完全匹配候选。两轮恢复稳定快照的合盖纵向、Auto-Lock 300 秒、锁屏／熄屏及低电量原值后正常关机，VM exit=0、无句柄；离线只读挂载已清理，前后镜像清单相同。
- [ ] TXM 验证限制：首次姿态 RPC 超时历史原因未查明，两组六次启动未复现；App 直接 posix_spawn 两种签名均 EPERM，后续日志确认该次 App 被沙盒拒绝 process-fork，原 aggregate 断言保持失败，独立 exec 注入不替代该路径。CMS／真实 profile 热重载、修改后私有代码／inline hook、LLDB 和其他 injector／系统／版本未覆盖。
- [ ] 其他设备／旧固件、SPTM、鼠标／framebuffer 项目按原差异清单独立推进；trusted darwinOS 不加入 Duo 默认计划。

来源、迁移规则、失败与修复、命令和未覆盖范围见 [生产移植记录](Research/Integration/duo_m5_20261030/PATCH_PORT_20261116.md)。静态证据为 `.build/upstream-port-20261116/saved-run.a1thV043/`；实际运行证据为同级 `cold-run.acMbD9pf/` 和 `cold-run.jM0hDUCb/`。新副本保留候选补丁及生成的 TapProbe，来源与原始副本未启动。

## 历史待办与执行记录（当前状态以开头最新记录为准）

上一批实现与验收截至 `f168cb8b`；三个本地提交为 `cc3f1d85`（网页摄像头及复现资产）、`06bcf315`（构建配置与 notice 门禁）、`f168cb8b`（GUI／摄像头验收和回滚记录）。其后 3–5 的范围评估和离线回归保存为 `316fa62c`、`98426587`、`a22078e7`；本轮运行记录另行保存，未推送或发布。上游同步目标仍为已固定的 `13169405`，本次未刷新远端。

前两项评估完成，后续按以下顺序推进；生产移植与评估分别记录：

前两项结果：固定 `origin/main=13169405`，#924 的 35 项路径与 Duo 聚合 AX 目录重叠；直接新增／删除声明的旧选择兼容问题已复现。#919／#923 缺少 #831 native remap 和 profile 修正依赖，直接重命名也拒绝旧选择。65 项 X1／撤销／目录／预检测试和参考 TXM 的 8 个上游内存策略组合通过；显式 precheck 输出与当前标准策略逐字节相同。本轮仅新增测试与研究资产，未启动 VM、移植生产补丁或改变预设。证据目录 `.build/x1-txm-preflight-20261115/saved-run.NrAzph31/`；见 [差异、方案和验证限制](Research/Integration/duo_m5_20261030/X1_TXM_PREFLIGHT_20261115.md)。

1. [x] #924 评估：独立 AX 插件清单、聚合目录重叠、旧选择负例、可选安装器依赖和迁移方案已保存。实际独立声明／审计移植及 35 项真实镜像验收未完成。
2. [x] #919／#923 评估：依赖、版本／默认选择、优先级和参考 TXM 的 8 个组合已验证；旧选择改名负例已保存。native remap 生产移植和实际启动／注入／remap 验收未完成。
3. [x] 其余上游差异评估：#867／#877 DriverKit、#900 Cryptex、#909／#911 旧固件与 PCC GPU、#910 pairing、#920／#926 鼠标与 framebuffer、#921 SPTM 的最终差异、依赖、适用范围和验收目标已保存。实际生产移植另列。见 [差异清单](Research/Integration/duo_m5_20261030/UPSTREAM_REMAINDER_20261115.md)。
4. [ ] 显示与启动诊断继续：全尺寸 RGBA 分析和两轮新 MOV 已完成。连续原生采样轮 6/6 交接确认，但第 3 次合盖采到 5 个近黑样本；取消连续原生采样的对照 6/6 确认、无近黑样本，最长相同缩略亮度区间约 700 ms。两轮均有方向变化，单轮对照不证明原因。候选矩阵早期出现 Safari 方向／恢复失败；补充前台稳定与截图可用性检查后，最终 6 项支持姿态及 2 项明确拒绝、来源和恢复 8/8 通过，最小循环 3 次未复现原失败。产品原因未确定，内容方向像素验证仍未完成。间歇冷启动失败仍缺少 guest 失败时状态。见 [诊断记录](Research/Integration/duo_m5_20261030/DISPLAY_BOOT_DIAGNOSIS_20261115.md)。
5. [ ] 验证缺口：新身份 CFW 副本的完整安装、environment update、System 工作镜像卸载、收据和实际冷启动已完成；保存版摄像头脚本已在 VM 通过原生 14/14、WKWebView 10/10、Safari 10/10 变化摘要。foundation 已恢复原 daemon／标记、21 项原库，冷启动核对根只读与 Auto-Lock 120 秒后正常关机，无状态句柄。Linux FUSE／并发、物理 USB／DFU 与恢复空间峰值、27.2 独立候选仍未验收。见 [验证结果与环境限制](Research/Integration/duo_m5_20261030/VALIDATION_GAPS_20261115.md)。

本轮 3–5 状态：第 3 项评估完成；第 4 项保存了新的失败、对照和方向复现，完整原因未查明；第 5 项的 CFW／卸载与保存版摄像头实际验收完成，独立环境项目保留。证据目录为 `.build/followup-3-5-20261115/` 与 `.build/host-webcam-distribution-20261115/`。用户已批准并完成当前 `974031b5…` 宿主准入与新副本全量安装，不再等待同范围批准。原副本 `duo-rpc-accept-205443` 未启动，新 CFW 副本保留候选安装和恢复树；回归完成后恢复原设置并正常关机。没有推送或发布。

发布准备另行跟踪：四语手册 Argon 审阅、Release 产物及 Developer ID 签名／notarization 未完成；当前 Debug 构建和本地验收不替代发布验收。

前两项的生产移植与剩余验收：

- [x] X1：完整转换／可选安装器、旧选择／备份／收据迁移、35 项独立声明＋HomePop、只读审计及实际安装验收完成。Duo 共享缓存撤销归属保持。内屏 AX 过滤限制与 LLDB 未验收另列。
- [x] TXM：#831、profile、旧 ID／收据迁移及 #919／#923 生产实现与 8 个静态组合完成；新副本已按独立批准恢复并完成原始代码 remap／简单注入及两次冷启动，实际 Preboot 字节匹配。CMS／真实 profile、修改后代码和 App 直接 posix_spawn 等限制见本节当前记录；guest 更新仍不替换 TXM。

上一批完成：真实新宿主 GUI × 旧 daemon 的五类面板刷新／筛选通过；#906 原生／WKWebView／Safari 变化帧通过；#861／#869／#870／#888 构建环境、固定依赖、许可证和分发门禁已集成。完整 Bundle 构建、严格签名、Launchpad Debug 构建和相关正反回归通过，版本保持 2.15.2。当次新宿主实际预检通过，未新增 AMFI allowlist；本轮准入前重新预检被拒绝，用户批准后当前宿主已准入。测试 App 已注销归档并保留数据；隔离副本已恢复原 daemon／标记、21 项库，冷启动核对根只读和 Auto-Lock 原值 120 秒后正常关机，无状态句柄。证据目录 `.build/host-webcam-distribution-20261115/`；见 [验收记录](Research/Integration/duo_m5_20261030/HOST_WEBCAM_DISTRIBUTION_20261115.md)。未推送、发布或执行 Developer ID 签名。

本轮完成：五项 RPC 契约修改与候选验收通过（名称／单位兼容、错误码／未知参数、列表分页、进程输出暂存、输入观察）；197 方法、38 项兼容回归、1148 项逻辑、132 项 schema、109 项 fixture 和 687 项 CoreKit 测试通过。候选实际冷启动的 91 次回复 schema、Trust 拒绝、AX 15/15 和来源恢复通过。已恢复原 daemon／标记和 21 项库。一次原组件冷启动未连接 RPC；按用户批准对该副本发出 SIGINT 后重试冷启动，原组件、原标记、21 项库、根只读和原 Auto-Lock 120 秒均核对通过，随后正常关机，无状态句柄。该次启动异常原因未查明。证据目录 `.build/rpc-contract-next-20261115/`；见 [本轮记录](Research/Integration/duo_m5_20261030/RPC_CONTRACT_NEXT_20261115.md)。

本轮五项 RPC 基础集成完成：方法类型与完整目录、声明驱动准入／派发、Duo 适配、目录／生产者漂移回归、完整 Bundle 与隔离副本验收。#841／#857／#884／#892 已移植；195 项目录、36 项目录自测、130 项提取器、正式 release 漂移、Swift HTTP fixture 109 项和相关组件回归通过。原生 AX PID 漏声明已由真实回复复现并修复。最终 c1d320… 候选的 VM 212 项目录／接口检查、15 项实际回复 schema、AX 15/15、锁屏拒绝、worker 119→491 后原生来源恢复通过。两份拷贝均已恢复原 daemon／标记、冷启动核对 21 项库和根只读后正常关机，无状态句柄；原副本未启动，宿主准入未变。详见 [本轮验收](Research/Integration/duo_m5_20261030/RPC_FOUNDATION_20261115.md)。

恢复来源与 RPC 预检完成：恢复重试来源确认为 #854，当前实现与上游对应文件相同；扩展 IOKit 回归后 libusb 7/7、IOKit 8/8 通过，旧源码分别复现 6、7 项失败。RPC 同步预检编译生成 203 项上游与 12 项 Duo 局部声明，记录 8 项差异；直接复现上游准入拒绝 Duo `never:true`。24 项预检、固定上游 1262 项离线逻辑通过。详见 [来源与预检](Research/Integration/duo_m5_20261030/RPC_SYNC_PREFLIGHT_20261115.md)。该记录为历史预检；后续基础生产移植及五项契约迁移已完成，以前述实际验收记录为准。

缓存生命周期集成完成：#853／#897／#865 的最终改动已集成。29 项固件测试和 15 项 C 检查、完整 Bundle 构建及严格签名通过；旧实现失败证据已保存。真实缓存两份副本的规划输出及 82 项归一化结果完全相同，其他补丁 22 条记录保留。新隔离副本禁用宿主自动更新后，候选更新和冷启动持久化通过；恢复原 daemon／标记后的再次冷启动、21 项库、根只读和正常关机均核对通过。未修改宿主准入。实际 CFW 安装／System 卸载和 Linux FUSE/并发尚未验收。详见 [集成验收](Research/Integration/duo_m5_20261030/CACHE_LIFECYCLE_20261115.md)。

后续整理完成：现有源码按依赖拆成 13 项本地提交，CI、共享回归和记录分别整理。评审复现并修复 #899 重启等待的两次状态读取竞态，47 项状态机测试通过；新隔离副本的原生重启与真实关机对照均通过，后者恰好补启动一次。历史诊断入口遗漏孤立 VM 关机的问题也由失败回归复现并修复，CI 增加该项检查。完整 Bundle 构建、admission 和严格签名通过。当前未推送或发布；详见 CHANGE_REVIEW_20261114.md。

三项修复验收完成（2026-11-14）：最终候选 T2 的完整 Bundle 构建、严格签名、Bundle admission 和相关回归通过。实际 VM 的 15 点 AX／锁屏拒绝、四次 AOD 开合与 240 个采样点、两个真正熄屏唤醒对照、重启后的原生来源自动恢复均通过。Home 六次 10 秒原生 Live 和冷启动 Safari 六次原生 Snapshot 交接均确认，观察窗口无近黑样本。用户选择保留 Snapshot；最长约 432 ms 的重复亮度样本仍存在，其全部原因未查明。过渡中采到方向变化，不计为全程固定纵向。隔离副本已恢复原 daemon 和 FoldDisplay，第二次冷启动核对 21 项库、根只读、trace=0、低电量和旋转锁原值后正常关机，无状态文件句柄。源码与最终候选留存供审阅，详见 FIXES_20261114.md。

- [x] 内屏 `ui.element_at`：修复实际 display ID 命中及普通 App PID 解析；最终 15/15 目标命中，锁屏拒绝通过。见 [修复验收](Research/Integration/duo_m5_20261030/FIXES_20261114.md)。
- [x] 常亮锁屏：修复 daemon 主动唤醒、原生 unlock 选项与独立背光请求；四次开合和无姿态对照的 240 个样本保持 AOD，真正熄屏开合仍唤醒锁屏。
- [x] 动态交接与来源恢复：代次变化自动重建 API worker；最终原生 Live／Snapshot 各六次交接均确认，观察窗口无近黑样本。保留用户选择的原生 Snapshot；约 432 ms 的重复亮度区间仍存在，完整原因未查明。最终原组件、21 项库、根只读和正常关机已核对。

## 上游同步

- [x] #853、#897 DSC 映射生命周期；#865 缓存 worker。最终上游版本已集成，Duo X1 撤销归属保持，真实缓存比较和隔离 VM 冷启动／恢复通过。未覆盖范围见集成验收。
- [x] 恢复连接重试的上游提交定位：#854 `f20bf92a`，当前已由 `3b4ac980` 集成；补充 IOKit 分支回归。实际 USB/DFU 验收仍单独跟踪。#849 是 Remote Pairing 预设改动。
- [x] #899 模板重启的实际 VM 验收：新身份隔离副本验证原生重启总启动 1 次；真实关机对照验证状态 0 退出后恰好补启动一次。47 项状态机回归、库摘要、根只读和正常关机核对通过。见 [评审与验收](Research/Integration/duo_m5_20261030/CHANGE_REVIEW_20261114.md)。
- [x] RPC 目录、类型和契约的同步评估（#841、#857、#884、#892、#908、#914–#916）：依赖、最终兼容提交、8 项 Duo 声明差异及可执行预检已保存。
- [x] RPC 目录与类型基础生产移植／验收（#841、#857、#884、#892）：195 方法、原生生产者／实际回复校验、完整 Bundle、CI 入口接入、旧准入宿主＋新 daemon 的 VM 验收及回滚完成。
- [x] RPC 契约五项实现与候选验收（#908、#914–#916）：名称／单位兼容、错误码／未知参数、分页、输出暂存和 observe；保留 Duo AX、Auto-Lock `never` 与生命周期。
- [x] 本轮隔离副本最终清理：用户批准异常停止后重试，原组件／标记、21 项库、根只读和 Auto-Lock 原值均通过；最终正常关机，无状态句柄。一次原组件启动未连接的原因未查明。
- [x] 新宿主 GUI × 旧 daemon 实测；#906 网页摄像头路径；#861/#869/#870/#888 构建分发。Bundle／Launchpad 版本仍为 2.15.2，最低 Bundle 2.15.0；Bundle 严格签名、实际 notice 门禁、Launchpad 构建和兼容策略回归通过。未执行 Developer ID 发布签名或 notarization。
- [x] #924 X1、#919／#923 TXM 与其余 9 组 DriverKit、Cryptex、旧固件、启动链和设备改动的范围评估完成，方案与预检已保存。生产移植及独立设备实测仍待完成；文档站发布另行处理。

## 需要独立环境或权限

| 项目 | 现状及继续条件 |
| --- | --- |
| 当前宿主与完整 CFW | 用户已批准 `974031b5…` 准入及新身份副本完整安装；预检、两条安装命令、System 工作镜像卸载、收据及两次实际冷启动已通过。foundation 临时库已回滚；原副本未启动。 |
| Linux FUSE／并发 | 正式调度函数在只读 SSHFS 上完成 15 轮、126 个合成任务，六次注入失败均确认归属，结果顺序正确且映射全部释放。原四线程 C 夹具另行通过。[运行条件、命令与证据范围](Research/Integration/duo_m5_20261030/CACHE_LIFECYCLE_20261115.md#2026-11-28-正式-duo-的-linux-调度器并发回归) |
| USB/DFU 恢复重试、恢复空间峰值 | 客户端 libusb 7/7、IOKit 8/8、原生恢复 72/72 通过。实际验收需要独立目标；涉及擦除的恢复须先获明确批准。 |
| 27.2 铰链与音频、GLES、独立 RPC 候选 | 三个候选预检仍被 AMFI 拒绝。当前 27.1 的局部 RPC 验收已完成；不替代独立候选。见 [候选和运行条件](Research/Integration/duo_m5_20261030/ACCEPTANCE.md#后续独立候选)。 |
| WDA HTTP、宿主快捷键 | 分别需要运行中的 WebDriverAgentRunner 和已获辅助功能权限的宿主环境。 |
| KFC 登录会员点击、应用辅助功能启用来源 | 历史观察，尚无定位证据。见 [F6 记录](Research/Integration/duo_m5_20261030/F6.md)。 |
| 新身份副本的 Trust 提示 | 本轮基础 daemon 与最终候选上提示均已消失；最终候选两次实际提示各验证 20 次后续消失采样。未稳定复现历史失败，原因未查明；未改写点击实现。见 [本轮记录](Research/Integration/duo_m5_20261030/RPC_CONTRACT_NEXT_20261115.md)。 |

## 已完成证据

- [Duo 运行验收](Research/Integration/duo_m5_20261030/ACCEPTANCE.md)：连接稳定性、异常响应、慢响应、断连方向、显示与输入、窗口采样。内屏左横屏边缘手势使用旋转后的面板坐标，复测 3/3。
- [AX 与 Auto-Lock](Research/Integration/duo_m5_20261030/ELEMENT_TAP.md)：30 秒、Never、冷启动，以及同次启动中按 launchd 标签重启 `profiled` 后观察到有效设置更新，测试后恢复原值。
- #917 shell JSON 状态行修复：旧实现复现失败，修复后 6 项通过并接入 CI；完整 Bundle 构建和严格签名通过。
- #907 Launchpad CLI：允许 `--no-template --slim on|off`，其他模板专用开关仍拒绝；旧实现复现失败，模板参数和计划回归、Launchpad Debug 构建均通过。同步四语手册。
- #899 模板重启：guest 在请求重启后正常退出时，宿主只补启动一次。CoreKit 模板设置回归 46/46、完整 Debug Bundle 构建和严格签名均通过。#907、#899 日志位于 `.build/launchpad-907.FUmycAhy/`。
- [截至 2026-11-13 的执行记录](Research/Integration/duo_m5_20261030/WORK_LOG_20261113.md)：保留原清单的提交、命令、日志、历史验收范围和授权来源。旧状态以当前清单为准。

当前任务的验证使用隔离副本。删除数据、变更宿主安全设置、修改其他仓库或原始 VM、发布和推送前，须核对当前任务的明确授权。构建和大体积证据留在 `.build`。四语手册发布前按仓库约定完成 Argon 审阅。
