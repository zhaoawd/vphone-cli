# Duo 显示同步记录（2026-11-04）

基线为 `c51ae5ab`。本轮合入上游四项：

| 上游内容 | Duo 提交 | 合入范围 |
| --- | --- | --- |
| #788 | `1ebba9e6` | 由 backboardd 发布内屏 3× 缩放；保留 SpringBoard 对早期读值的处理 |
| #799 | `08345fbc` | 发布内屏为内建显示屏，供进程外的 FrontBoard 和 XCTest 读取 |
| #800 | `a6588534` | 处理 WebDriverAgent 发来的铰链事件 |
| #801 | `668bb10e` | 为支持常亮显示的 iPhone 添加设备树标记，并使 Duo 窗口区分常亮锁屏与熄屏 |

发布内屏缩放时复用 `VPhoneDuoInnerPointScale`；现有 AX 点击和自动锁屏文件未变。#801 沿用 `preboot-cfw-devicetree_iphone_product`，未新增补丁标识符或预设。补丁行为与上游运行结果记录在 [补丁比较](../../0_binary_patch_comparison.md#always-on-display-2026-11-02)。本分支未引入 HomeView、iOS 17 或 OpenGL ES 的相邻改动。

## 离线验证

| 命令或检查 | 结果 | 日志（工作区 `.build/`） |
| --- | --- | --- |
| `xcodebuild -workspace VPhone.xcworkspace -scheme FirmwarePatcherTests test`，限定 iPhone 产品描述、三组折叠设备树和补丁目录 | 39 项通过 | `duo-display-firmware-tests.log` |
| `make -C VPhoneGuestComponents test-hinge` | 铰链测试通过 | `duo-display-hinge-tests.log` |
| `zsh VPhoneDaemon/Tests/run-logic-tests.sh` | 403 项通过，含常亮显示的 MobileGestalt 答复 | `duo-display-logic-tests.log` |
| `zsh VPhoneDaemon/Tests/run-element-tap-tests.sh` | 原生显示和 AX 上下文检查、几何 31 项、API 236 项通过 | `duo-display-element-tap-tests.log` |
| `zsh VPhoneDaemon/Tests/run-auto-lock-tests.sh` | 81 项通过 | `duo-display-auto-lock-tests.log` |
| `xcodebuild -workspace VPhone.xcworkspace -scheme VPhone -configuration Debug build` | 构建和 bundle admission 通过 | `duo-display-build.log` |
| `codesign --verify --deep --strict --verbose=2 <bundle>` | 通过 | `duo-display-codesign.log` |
| `zsh Research/Integration/duo_m5_20261030/Regression/display-config.zsh <vphone-cli> <evidence-dir>` | 三种显示配置与拒绝路径通过 | `duo-display-cli-config.log` |

构建包为 `.build/XcodeDuoDisplay/Build/Products/Debug/VPhone.bundle`。Xcode 命令的完整参数见日志。工作区没有 `ipsws/ref_extract`，本轮未执行完整固件参考样本测试。

## 隔离副本与运行条件

从已停止的 iOS 27.1（24A94425）Duo 候选机通过同卷 APFS 文件克隆得到只用于复制的 seed，再用 `vm clone --new-identity` 创建 `duo-sync-storage` 和 `duo-sync-display`。它们位于 `.build/duo-display-acceptance/machines/`，分别使用首批和本批构建。原机与各副本的磁盘 inode 不同；原机的配置、补丁收据、SEP 和 NVRAM 哈希在复制前后相同。两个验收副本的 SEP 和 NVRAM 与 seed 一致，身份在首次启动时生成。

两版 `host preflight` 均报告 AMFI 拒绝。验收目录内的 `prepare-root.zsh --check` 已验证签名、二进制哈希、磁盘 inode 和停止状态。`--apply` 由用户在终端运行：仅更新这两个隔离副本的 guest 环境，并通过包内的 `vphone-escalator` 放行这两个签名，随后重跑宿主预检。脚本不会启动 VM。

## 运行时验收（2026-11-04）

管理员脚本执行成功，两台隔离副本均通过宿主预检并启动。两台客户机通过
`device.info` 回报的 vphoned SHA-256 均与各自 bundle 内的程序一致。原始证据
保存在工作区 `.build/duo-display-acceptance/`。

| 项目 | 结果 | 证据目录或文件 |
| --- | --- | --- |
| X1 旧日志迁移 | 两台副本均从 215449 个页记录迁移出 24834397 条指令记录。两台启动后，客户机的 `.vphone-dsc-undo.words` 均为 298012849 字节，JSON 为 3260 字节 | `root-*/{storage,display}-update.log`、`{storage,display}-dyld-cache-list.json` |
| 窗口、折叠、旋转 | `vm-smoke.zsh` 通过 6 轮折叠、6 个受支持的旋转组合、2 个预期拒绝和熄屏折叠保持锁定。SpringBoard 与 backboardd 的 PID 未变 | `display-smoke/` |
| 内屏类型与缩放 | vphoned 在内屏启用时读取到 `displayType=0`、`pointScale=3`，原生画布为 669×951 点 | `display-tap-native/02-open-flat/portrait-displays.json` 及对应 TapProbe 回执 |
| AX 点击 | `element-tap.zsh` 对原生布局和 SDK 26.4 声明的兼容布局分别通过 18 组旋转与姿态、162 次真实控件点击；每种布局另有 6 个预期拒绝，未计入通过数。兼容布局的内外屏画布均为 375×667 点 | `display-tap-native/`、`display-tap-compat/` |
| WDA 的 HID 铰链请求 | 无私有 HID 权限的本地探针按 WDA 的格式发出三个事件；角度依次为 120°、0°、180°，写回的接受计数从 0 到 3，发送失败计数仍为 0。没有运行 WDA HTTP 端点 | `hinge-client-probe/main.m`、`display-hinge-client/` |
| 常亮锁屏和唤醒 | 第一次启动后缓存含两项常亮显示答复，没有写入 flipbook 答复。重启后锁屏第 10 秒，SpringBoard 报告锁定和屏幕关闭，面板状态为 1，宿主轮询使用的 `display.orientation.screen_off` 为 false。截图显示调暗的锁屏；唤醒并解锁成功 | `display-first-gestalt.plist`、`display-reboot-verdict.json`、`display-always-on/` |

两台隔离副本均已正常关机，未发现仍占用磁盘、SEP 或 NVRAM 文件的进程。
已保存 [常亮锁屏回归脚本](Regression/always-on.zsh)。本轮未对共享缓存执行
真实回滚，未测量完整固件恢复的峰值磁盘占用。宿主窗口日志确认负责启动的
进程没有辅助功能权限，覆盖了未授权路径；已授权时快捷键的焦点切换尚未验证。

## X1 回滚与恢复树发布验证（2026-11-04）

从 `duo-sync-storage` 只读导出 80 个真实缓存文件及两个撤销日志；逐文件核对
传输大小。以下命令仅对工作区内的导出副本运行：

1. `cfw patch-dsc-revert --dry-run` 识别出 228326 条启动闭包和 24606071 条
   其余 X1 指令记录。
2. `cfw patch-dsc-revert` 只指定这两个 X1 补丁，重算 34 个分片的
   215442 个签名槽，并移除这两个补丁的撤销记录。
3. 依次运行 `cfw patch-arm64e-x1-bootstrap-cache` 和
   `cfw patch-arm64e-x1-cache`，对比初始 SHA-256。80 个文件中 78 个
   一致，分片 `.01` 和 `.40` 不一致。
4. 从隔离客户机重新导出两个分片，确认它们仍与初次导出哈希一致。差异由以下
   4 个指令和各分片一个 32 字节签名槽组成：

| 分片 | 文件偏移 | 补丁 |
| --- | --- | --- |
| `.01` | 1897532、1897536、1897540 | `dyld-boot-xpc_lwcr` |
| `.40` | 103076044 | `dyld-boot-lockdown_mode` |

原始 JSON 记录将这 4 条指令归于表中两个补丁，但迁移后的
`.vphone-dsc-undo.words` 同时将它们归于 `dyld-boot-arm64e_x1_bootstrap`。
`convertingRunsToWords` 把旧 X1 页记录与当前缓存的每处差异都归于 X1，
其中包含同页其他补丁的修改。只回滚 X1 时也撤销了这 4 条指令。
对照实验仅补跑 `cfw patch-xpc-lwcr` 和 `cfw patch-lockdown-mode`，
随后全部 80 个文件的 SHA-256 与初始值一致。修复及已迁移日志的验证见下文。
复现证据见 `.build/duo-display-acceptance/real-cache-roundtrip/`
中的 `difference-details.json`、`reapplied-diff.txt` 和 `control-diff.txt`。
隔离副本已关机，回滚实验没有写入其客户机磁盘。

恢复树发布使用 Duo 实际恢复树的 232 个文件，共 13,441,690,754 字节。
用 #804 前后的 `VPhoneConfinedDirectory.replaceFile` 分别写回同一 APFS
卷上的两个预先克隆的目录，并通过 `df -k` 采样卷可用容量：

| 实现 | 发布时间 | 观测到的峰值额外占用 |
| --- | ---: | ---: |
| #804 前，复制 | 3.36 秒 | 13.52 GB |
| #804 后，克隆 | 0.062 秒 | 未观察到增加 |

两个输出目录的 232 个文件均与输入 SHA-256 一致。该测量覆盖文件发布，不
覆盖 Cryptex 解密与合并、DFU 恢复或创建 VM 的总磁盘峰值。采样日志和工具
源码见 `.build/duo-display-acceptance/restore-publication/`。

WDA HTTP 尚未执行：未在工作区、本机搜索索引或 Appium 缓存找到可启动的
WebDriverAgentRunner，本机未查到有效的代码签名身份。后续使用一套能在
显示隔离副本运行的 Runner，依据 [WDA 铰链端点文档](https://github.com/appium/WebDriverAgent/blob/master/docs/hinge-angle.md)
逐个 POST 120、0、180，同时核对 WDA GET 与 vphoned `display.orientation`。
宿主快捷键仍待在授权辅助功能的终端中启动显示副本，分别在 VM 窗口获得焦点、
切到宿主应用、退出 VM 后测试已配置的 Spotlight 快捷键。

### X1 撤销归属修复

转换旧页日志和修复既有 `.words` 日志使用同一规则：仅当另一补丁的
JSON 记录覆盖同一映射位置的完整指令、且记录的原值相同，才从 X1
撤销项中移除该指令。原值不同的记录继续保留。安装和环境更新在应用
补丁之前处理日志，直接回滚也会先处理，以免先移除用于判定归属的记录。

`xcodebuild -workspace VPhone.xcworkspace -scheme FirmwarePatcherTests test`
限定撤销日志、字级撤销和旧实现检测三个套件。旧实现触发 3 条失败断言；
修复后 25 项测试通过。完整 `VPhone` Debug 构建、bundle admission 和
`codesign --verify --deep --strict` 均通过。

对已迁移的真实日志，修复移除 4 条误归属记录，第二次运行无改动。用原始
未修复的日志直接调用回滚，再仅重新应用两个 X1 补丁，80 个缓存文件的
SHA-256 全部与输入一致。证据见
`.build/duo-display-acceptance/x1-ownership-fixed/migrated-evidence/`。

从旧格式隔离副本另行导出 4,445,306,789 字节的原始 JSON 日志和缓存。
转换 215,449 条页记录后保留 24,834,393 条指令记录，生成的 `.words` 文件为
298,012,801 字节。两条路径的回滚预览和回滚后缓存 SHA-256 均一致。
旧格式路径仅重新应用两个 X1 补丁后，全部 80 个文件的 SHA-256 也与输入一致。
证据见 `.build/duo-display-acceptance/x1-ownership-fixed/legacy-evidence/`。
所有写入均发生在导出文件的副本中；旧格式隔离副本已正常关机。
此修复校正日志归属，不能自动补回旧版本已经误回滚的其他补丁指令。

## WebDriverAgent

2026-11-29 在 iOS 27.1 Duo 隔离副本上测试了 Appium v16.15.3 的官方 Runner。以下 11 月 29 日的 WDA、构建和 Spotlight 日志路径均为**历史证据路径**。本次核对时，旧工作区中已找不到原目录。11 月 30 日使用正式 Release 另行复验，其运行条件和日志见[正式 Release 的整机复验](SYNC_AND_ACCEPTANCE_20261130.md#正式-release-6b272515-的整机复验)。

### 两次安装失败

| 安装路径 | 操作与结果 | 历史证据（相对旧工作区的 `.build/wda-hinge-20261129/`） |
| --- | --- | --- |
| `ideviceinstaller` → `installd` | 解锁副本，通过 `ideviceinstaller` 安装保留官方签名的 Runner。传输完成后，`installd` 在 `VerifyingApplication` 阶段返回 `ApplicationVerificationFailed`（`0xe8008001`），报告无法验证签名。当时宿主查得有效代码签名身份为 0，官方归档中未发现 `embedded.mobileprovision`。 | 初始应用、进程、端口和角度检查在 `trial.aG5A0O/`。安装回执在 `trial.FHkH6i/install.log`。 |
| vphoned 的 `apps.install` | 在新副本上用相同官方 app 以 `User` 类型注册，返回 `ok=false`。IcliKit 将 Runner 的 `.xctest` 当作 app extension 检查，判定插件标识符不满足宿主标识符加句点的前缀要求。失败后，`apps.list` 中没有 Runner，8100 端口的 `GET /status` 连接失败。 | `trial.zclolJ/rpc-install-error.log`、`trial.zclolJ/after-apps.json`、`trial.zclolJ/after-status-error.txt`。 |

`apps.install` 的错误原文如下。

```text
plug-in com.facebook.WebDriverAgentRunner does not extend the app identifier com.facebook.WebDriverAgentRunner.xctrunner
```

两轮均未发出铰链 HTTP 请求。第一轮读到的 0° 是启动后的初始角度。下述成功轮次均通过 `apps.install` 安装。11 月 29 日记录中没有 `installd` 成功安装该 Runner 的回执。

### 修复后首次成功

IcliKit 1.0.0 的修复将容器标识符枚举限制为 `PlugIns/*.appex`，对每个 app extension 保留宿主标识符和点号前缀检查。首次成功轮次采用以下步骤。

1. 在新隔离副本上读取 `device.info`，核对运行中的 vphoned 与候选程序的 SHA-256 相同。
2. 用 `apps.install` 安装同一官方 Runner。安装成功，`plugins` 和 `unregistered_plugins` 均为空。用 `apps.launch` 启动 Runner，等待 `GET /status` 返回 HTTP 200 且 `value.ready=true`。
3. 向同一副本的 `/wda/device/hingeAngle` 依次 POST 120°、0°、180°。每次 POST 后分别读取 WDA GET 的 `value` 和 vphoned 的 `display.orientation.fold_angle`。三个角度的两路首次回读均与请求一致。[铰链回归脚本](Regression/wda-hinge.zsh)

首次成功轮次的历史证据目录为 `.build/wda-hinge-20261129/trial.lFSWjG/`。其中 `rpc-install.json` 记录安装回执，`angles/status.json` 记录就绪状态，`angles/{120,0,180}/` 保存逐次请求和回读。

### vphoned 构建、验签与整机复验

独立 `vphoned` scheme 和完整 Bundle 均从锁定的 SwiftPM 依赖生成源码副本。运行 `zsh VPhoneDaemon/Tests/run-standalone-build-tests.zsh <新证据目录>`，从空 DerivedData 构建 iOS Debug 产物，检查最终二进制含有 `IcliKit.containerAppExtensionIDs(of:owner:)` 符号，并核对原始 IcliKit checkout 干净。脚本在实际用于构建的依赖副本上验证三种输入，分别排除 XCTest 包、接受合法 app extension、拒绝标识符前缀缺少句点边界的 app extension。历史构建日志和符号表位于 `.build/standalone-icli.WzTQp7/final-regression/`。[独立构建回归脚本](../../../VPhoneDaemon/Tests/run-standalone-build-tests.zsh)

据 11 月 29 日记录，完整 Bundle 首次复测时，Xcode 在签名后重新生成了 `Info.plist`，严格验签失败。将生成的 `Info.plist` 声明为打包阶段的输入后，从新的 DerivedData 重新构建。iOS 和 tvOS 的 vphoned 均含上述符号，bundle admission 和 `codesign --verify --deep --strict` 通过。历史构建日志为 `.build/standalone-icli.WzTQp7/final-bundle.log`。

完整 Debug Bundle 的 daemon 和单独构建的 daemon 分别在隔离副本上通过回归。每轮都核对了运行中 daemon 的哈希。`GET /status` 返回 HTTP 200 和 `ready=true`。三个请求的 POST 和 GET 均返回 HTTP 200。

| 请求角度 | WDA 首次 GET | vphoned 首次回读 |
| ---: | ---: | ---: |
| 120° | 120° | 120° |
| 0° | 0° | 0° |
| 180° | 180° | 180° |

整机复验的历史证据均位于旧工作区的 `.build/wda-hinge-20261129/`。完整 Debug Bundle 的回执在 `trial.e9PP18/`。独立构建轮次将未签名的 iOS Debug 产物复制并按项目打包流程签名，再核对客体 `device.info` 的 `agent.binary_hash` 与签名副本相同。输入哈希在 `standalone.dXghs1/inputs.sha256`，逐次 HTTP 和 RPC 回执在 `standalone.dXghs1/trial.rCow2l/angles/`。

## 宿主 Spotlight 快捷键

2026-11-29 在 macOS 27.2（26B123）和 Core Bundle 2.18.0 上，用独立的 iOS 27.1 VM 测试了 ⌘Space。VM 窗口聚焦时，发键后三秒内宿主搜索面板未出现。VM 运行时切至宿主测试窗口，以及 VM 正常退出后聚焦宿主窗口，两次发键均打开了搜索面板。验收范围为宿主对合成按键的响应，未采集客体键盘事件。

1. 解锁宿主桌面，确认 Spotlight 快捷键为 ⌘Space，且测试进程具备辅助功能和事件发送权限。在仓库根目录运行 `xcrun swiftc Research/Integration/duo_m5_20261030/Regression/HostSpotlight.swift -o .build/host-spotlight`。
2. 通过 `vphone-cli vm launch --library-root <隔离库> <副本名>` 启动带窗口的副本。VM 就绪后，在另一终端运行 `.build/host-spotlight running <vphone-vm 的 PID> <窗口标题中的副本名>`。探针先后聚焦 VM 和宿主测试窗口，核对前台 PID、焦点窗口和可见搜索控件。仅观察 Spotlight 进程名称或未确认焦点的尝试不计入结果。
3. 正常关闭 VM，沿用第 2 步的 PID 运行 `.build/host-spotlight exited <同一 PID>`。探针确认原进程已退出，再聚焦宿主测试窗口并发送 ⌘Space。[快捷键回归探针](Regression/HostSpotlight.swift)

11 月 29 日的历史证据目录为 `.build/spotlight-20261129/trial.D4qNvL/`，其中 `running.log` 和 `exited.log` 记录焦点与面板状态，`boot.log` 和 `shutdown.json` 记录 VM 启停。11 月 30 日正式 Release 的 WDA 与 Spotlight 分项日志见[整机复验记录](SYNC_AND_ACCEPTANCE_20261130.md#正式-release-6b272515-的整机复验)。
