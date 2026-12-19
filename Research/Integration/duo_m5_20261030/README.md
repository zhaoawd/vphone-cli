# iPhone Duo / M5 integration, 2026-10-30

2026-12-19: [main integration, Duo backend selection and regression results](UPSTREAM_SYNC_20261219.md).

2026-11-16 status: [overall progress and remaining validation](OVERALL_PORT_20261116.md#当前整体进度).

2026-11-02 follow-up: [ui.tap_element active-panel coordinates](ELEMENT_TAP.md).
Offline regressions, the full bundle build and 324 App button/touch receipts pass
on an independent iOS 27.1 Duo VM in native and compatibility layouts. Coverage
includes both panels, supported rotations, book posture and fold round trips.
Unsupported directions and the existing Home Screen foreground-verification
blocker are recorded separately in that evidence document.
Subsequent Home Screen and auto-lock daemon changes have local regression
coverage; their guest runtime acceptance is pending. The earlier App acceptance
does not validate these later changes. See [review follow-up](REVIEW_FOLLOWUP_20261102.md).

## 2026-11-19 AutoPhone 接口核对（首轮）

Duo 基线为 `7637fe8e`，参照分支为 `autophone/release@bb533bd7`。调用方核对自 AutoPhone `69fba6e41` 的 `autophone/device/uds.py`、`upstream_wire.py`、`upstream_media.py`、`autophone/location/system.py` 和 `autophone/workflow/ui_verification/ui_verification_collection.py`。

| 接口 | Duo 结果与验证范围 |
| --- | --- |
| `capabilities` | 顶层返回协议名、连接状态、命令表、客体能力和屏幕参数。连接和断连已用测试替身验证。 |
| `screenshot` | 全屏纵向、显示对象和几何稳定、帧尺寸匹配时直接将显示帧编码为 PNG，写入成功后返回路径和 `result.lossless=true`。旋转、裁剪和采样期间几何变化走既有 JPEG 路径。显式 `save:false` 仅返回预览。 |
| `location_current`、`location_stop` | 能力查询按客体 `location` 能力声明这两项。调用方分别映射到现有 `location.current`、`location.clear`。前者的秒数参数兼容回归已通过，真实客体定位读数及清除效果未验收。 |
| `location`、`location_source_set`、`location_stream_start`、`location_stream_push`、`location_source_control`、`location_source_status`、`location_source_stop` | AutoPhone 宿主能力表将这些命令列为不可用。按来源管理定位、流控制和对应回执未接入。 |
| `camera_present`、`camera_status`、`camera_stop`、二维码元数据 | AutoPhone 摄像头命令、v3 回执和二维码元数据投递未接入。既有摄像头数据传输、帧几何与会话生命周期回归通过。 |

截图回归命令为 `zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-automation-screenshot-tests.zsh`，已加入 CI。测试核对 PNG 解码像素、JPEG 预览、路径和回执。另使用真实 AutoPhone 截图适配器，经临时 Unix 套接字调用使用测试帧的宿主处理代码。1290×2796 sRGB PNG 通过。旋转回退因缺少无损回执被拒。2007×2853 内屏测试帧生成 669×951 预览，调用方固定要求 430×932 并报告 `GeometryDrift`。此次未启动 VM。当前工作树的运行日志位于 `.build/autophone-compat/`。

### Duo 面板截图复测

**已完成新构建宿主直启整机验证（2026-11-23）。** 首轮记录时，截图修复提交 `f9b75b4c` 构建的 `vphone-vm` 启动预检返回 `AMFI blocked`，当时仅以测试进程转发客体 RPC 至既有宿主完成验证。

2026-11-23 基于 `duo-integration-20261030@444fc92a` 完成 `VPhone` scheme 完整构建并通过深度严格签名校验（`vphone-vm` SHA-256 `13dd135f…`、CDHash `6437fb6c618304fcf0d545af3565b4af8009dac0`；内置 `vphoned` `a2d105d0…`、`libvphonefolddisplay.dylib` `4e6e88bc…`），经用户授权完成 AMFI 准入并通过 `vphone-cli host preflight` 与离线宿主截图回归（`run-automation-screenshot-tests.zsh`）。在停机来源 `duo-panel-geometry-20261119` 的独立 APFS 克隆副本上先同步内置客体组件，再由新构建 `vphone-vm` 直接冷启动（Boot UUID `F93F0B39-95C8-46DB-975D-A069C24FBF33`，`root_read_only=true`），不经任何测试转发进程，由 AutoPhone 正式 `VphonePngScreenshotAdapter` 及 `upstream_v1` 线协议直连真实 `vphone.sock` 实采内外屏：

| 面板 | 显示 ID | 原生无损 PNG | JPEG 预览 | 直连实采与回执校验 |
| --- | ---: | --- | --- | --- |
| 内屏 | 7 | 2007×2853（sRGB，SHA-256 `10486cb4…`） | 669×951 | `VphonePngScreenshotAdapter` 与直连 `screenshot` 均通过，`result.lossless=true`、`result.screen` 匹配，独立 `display.capture_active` 核对 `source==source_after` 且像素非纯色 |
| 外屏 | 1 | 1398×2034（sRGB，SHA-256 `e7cac000…`） | 466×678 | `VphonePngScreenshotAdapter` 与直连 `screenshot` 均通过，`result.lossless=true`、`result.screen` 匹配，独立 `display.capture_active` 核对 `source==source_after` 且像素非纯色 |

`capabilities` 返回 `protocol=upstream_v1`、`guest_connected=true` 及全部 26 项宿主命令可用；验收后已归位合盖纵向并正常关机（`vm-exit-code=0`）。停机来源 `duo-panel-geometry-20261119` 元数据前后一致（`source-vm-before.stat == source-vm-after.stat`），来源与克隆副本均为 0 打开句柄。完整原图、预览、回执、能力表与汇总保存在 `.build/duo-host-png-live.20261123/runs/verify-direct-png-8/verified/`。

以下保留 2026-11-19 既有宿主转发验证记录：

独立副本 `duo-panel-geometry-20261119` 在同一次启动中切换了内外屏。宿主配置为 1398×2034，展开后客体活动面板为 2007×2853。Duo 宿主现在从 `display.capture_active` 的同一份纵向原生帧保存 PNG 和生成 JPEG 预览，并在 `result.screen` 返回像素宽高、预览缩小倍数和显示 ID。原生帧不满足条件时，JPEG 回退须通过前后两次活动面板几何校验，回执不声明无损。AutoPhone 优先按本次截图的面板信息校验预览，其次使用 `capabilities.screen`。两处均缺失时沿用 430×932。

| 面板 | 显示 ID | 原生 PNG | JPEG 预览 | 校验结果 |
| --- | ---: | --- | --- | --- |
| 内屏 | 7 | 2007×2853 | 669×951 | AutoPhone 正式截图适配器通过，PNG 与本次客体原始 PNG 的 SHA-256 一致 |
| 外屏 | 1 | 1398×2034 | 466×678 | AutoPhone 正式截图适配器通过，PNG 与本次客体原始 PNG 的 SHA-256 一致 |

两次采集均为亮屏纵向，PNG 带有 sRGB 声明。测试进程运行构建自生产源码的截图处理函数，实时转发客体 RPC 至既有 Duo 宿主承载的独立 VM。最终构建通过，AMFI 启动预检拒绝了新构建的 `vphone-vm`，因此新二进制直接启动后的整机链路仍待验证。该工作树的 `.build/panel-geometry/verified-AXkrGP/` 保存原图、预览、来源信息、回执和摘要。宿主离线回归沿用上方的截图测试命令，AutoPhone 协议和正式采集回归分别见 `tests/test_upstream_wire.py` 和 `tests/test_ui_verification_collection.py`。

### 定位、摄像头与二维码接口复核

参照分支为 `origin/autophone/release@bb533bd7`。调用方为 AutoPhone `9d50b4f8b` 的 `upstream_wire.py`、`upstream_media.py`、`location/system.py` 和 `duty_via_camera.py`。所有宿主命令均通过原有 VM Unix 套接字访问。

| AutoPhone 接口 | Duo 行为 | 验证范围 |
| --- | --- | --- |
| `location`、`location_current`、`location_stop` | 通过客体 `location.set/current/clear` 设置、读取和清除。设置成功须读回新鲜的模拟位置，并与请求经纬度匹配。 | 客体回读、坐标不符及清除失败回归，AutoPhone 协议回归 |
| `location_source_set/control/status/stop`、`location_stream_start/push` | 支持 WGS84 固定位置和流式位置。每次投递按来源代号和序号确认，重复投递复用回执。控制器处理暂停、恢复、超时、持久化和 GUI 来源接管。 | 来源控制器、宿主命令处理、客体所有权、GUI 切换和断连恢复回归 |
| `camera_present/status/stop` | 支持图片、循环视频、保留末帧及中性帧覆盖。v3 成功回执核对同一 `generation` 和 `presentation_id` 下的客体帧发布与像素复制。 | 宿主命令、陈旧回执、同代号更换画面、发布和复制回归 |
| 二维码 | 从当前虚拟相机帧解码，在已启用 QR 的 `AVCaptureMetadataOutput` 上向委托队列投递。停止会话、移除输出、更换委托、类型或画面后，丢弃过期回调。 | 宿主 Core Image 解码真实生成的二维码。会话和委托使用测试替身。 |

摄像头 v3 共享内存帧头由 64 字节扩展为 256 字节。客体部署需要同一构建的 `vphoned`、`libvcamcaptured.dylib` 和 `libcamfix.dylib`。摄像头发布命令要求客体声明 `vcam_receipt_v3` 且相机通道已连接。来源定位命令要求客体声明 `location_owned`。

| 回归命令 | 本次结果 |
| --- | --- |
| `xcodebuild -project VPhoneKit/VPhoneKit.xcodeproj -scheme VPhoneCoreKitTests -only-testing:VPhoneCoreKitTests/SystemLocationControllerTests test` | 68 项通过 |
| `zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-gui-location-tests.sh` | 88 项检查通过 |
| `zsh VPhoneDaemon/Tests/run-logic-tests.sh`、`run-methods-tests.sh`、`run-result-schema-check.sh` | 客体逻辑 1328 项、方法目录 207 项及结果结构检查通过 |
| `zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-camera-automation-tests.zsh`；`make -C VPhoneGuestComponents test-vcam-copy-receipt test-camfix-metadata` | 宿主回执、实际像素复制及 22 项二维码检查通过 |
| `make -C VPhoneGuestComponents test-camfix-geometry test-camfix-session-reference test-vcam-dataplane test-vcam-drive-gate test-vcam-prewarm`；`zsh VPhoneGuestComponents/Tests/run-systemhook-camera-tests.zsh` | 既有摄像头回归通过 |
| AutoPhone 独立工作树运行 `pytest -q tests/test_upstream_media.py tests/test_upstream_location.py tests/test_system_location.py tests/test_qr_artifact.py tests/test_duty_via_camera.py tests/test_platform_operation_scan_camera.py tests/test_upstream_wire.py` | 185 项通过 |
| `zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-automation-screenshot-tests.zsh`；`xcodebuild -workspace VPhone.xcworkspace -scheme VPhone -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/XcodeBundle build` | 截图回归、完整 bundle 构建通过 |

本次没有在运行中的 Duo 客体内验收 CoreLocation 读数或应用扫码回调。新 `vphone-vm` 的截图整机验证继续列为待验证。运行日志位于该工作树的 `.build/media-port/`。

### 2026-11-19 独立 Duo VM 整机验收

本轮使用 `autophone/release@bb533bd7` 工作树中已能启动的宿主、Duo `2bfcd9ee` 的客体构建和 AutoPhone `9d50b4f8b`。宿主通过 `--config` 指向独立 VM `duo-panel-geometry-20261119`，通过 `--vphoned-bin` 指向本次构建的守护进程。客体启动后，`device.info` 报告的运行中守护进程 SHA-256 与构建一致。从客体 `/usr/lib` 读回的 `libvcamcaptured.dylib` 和 `libcamfix.dylib` 也与配套构建逐字节相同，沿用已安装副本。

| 项目 | 测试方法 | 结果 |
| --- | --- | --- |
| 定位回读 | AutoPhone 经 VM 套接字分别调用 `location_source_set` 和 `location`，再独立调用 `location_current` | 依次读回 WGS84 坐标 `32.012345, 118.065432` 和 `32.054321, 118.012345`。两次均为 `fresh=true`、`simulated=true`。固定定位源停止和直接定位清除均成功。 |
| 摄像头 v3 回执 | AutoPhone 先投递白色中性帧，再用两次 `camera_present` 投递不同二维码，每次独立查询 `camera_status` | 两次呈现的 `presentation_id` 不同。每次回执中的 `generation` 和 `presentation_id` 均与查询匹配。呈现时，客体发布帧序号与动态库复制帧序号分别为 2/2 和 7/7。 |
| 应用扫码回调 | 前台测试应用通过标准相机权限提示，使用 `vphone:vcam:0` 和 `AVCaptureMetadataOutput` 读取虚拟摄像头 | 同一应用进程先后收到两次 `org.iso.QRCode` 委托回调。每次 `stringValue` 均与当次随机输入逐字匹配。应用只从摄像头接收二维码。 |

测试应用构建命令为 `zsh VPhoneGuestComponents/Tests/CameraQRProbe/build.zsh "$OUT"`，其中 `OUT` 是独立的绝对输出目录。通过 `apps.install` 和 `apps.launch` 安装并启动该 IPA，授权后读取应用数据目录中的 `Documents/callback.json`。待应用报告 `ready` 后，经 AutoPhone 的 `upstream_v1` 接口投递测试图。逐张比较输入值、同次呈现的复制回执和应用写出的回调，再投递下一张。

验收结束后，摄像头经中性帧覆盖后停止，定位服务和锁屏恢复到验收前状态，测试应用已卸载，VM 正常关机。新构建的 Duo `vphone-vm` 直接启动后的内外屏无损截图仍待验证。构建哈希、实际读数、回执与回调见[实测数据](autophone-media-live-20261119.json)。原始请求结果保存在本工作树的 `.build/duo-media-live.bWPXOF/`。

### 2026-11-19 流式定位整机验收

使用同一发布宿主、独立 Duo VM 和配套客体构建。AutoPhone 的 `SystemLocationClient` 经 `upstream_v1` 启动流式定位，依次投递序号 0、1、2 的三个 WGS84 坐标。每次投递后独立调用 `location_current`，三次读数均与当次坐标相符，经纬度误差均小于 `1e-7` 度，且均报告 `fresh=true` 和 `simulated=true`。

| 检查 | 实测结果 |
| --- | --- |
| 序号重放及冲突 | 原样重发序号 1，投递序号仍为 1。修改坐标重发序号 1、从序号 1 跳到 3 均返回 `location_sequence_conflict`。 |
| 暂停与恢复 | 控制器依次返回 `paused` 和 `running`。恢复后投递序号 2，客体读回第三个坐标。 |
| 超时策略 | `hold` 配置为 3 秒，停止投递后观察到 `holding`，主动停止后为 `off`。`stop` 配置为 1.5 秒，停止投递后观察到 `off`，`generation` 为空。 |

验收结束时定位源为 `off`，定位服务恢复到原先的关闭状态，VM 正常关机。各次回读与错误响应见[流式定位实测数据](autophone-stream-live-20261119.json)。完整记录在本工作树的 `.build/duo-stream-live.D8LuuE/stream.json`。

### 2026-11-19 循环视频、切码与停止后的回调

在独立 VM `duo-panel-geometry-20261119` 中完成两轮整机验收。每轮重新启动扫码测试应用并生成五个随机值。宿主取自 `autophone/release@bb533bd7`，客体三个构建产物的 SHA-256 均与 Duo `2bfcd9ee` 一致。AutoPhone `9d50b4f8b` 通过 VM 套接字调用 `camera_present/status/stop`。测试应用在串行委托队列记录每次 QR 回调，同时每 250 ms 更新运行状态和客体单调时钟。回调和帧复制时间均使用客体 `CLOCK_MONOTONIC`。

| 操作 | 两轮实测结果 |
| --- | --- |
| 呈现循环视频 | 2 秒 H.264，1280×720，30 FPS，前后各 1 秒分别显示 A 和 B。每轮仅呈现一次，应用均依次收到 A、B、A、B、A。两次状态查询按同一 `generation` 和 `presentation_id` 返回 v3 复制回执。第一轮发布与复制帧序号均从 2 增至 128，第二轮均从 281 增至 406。 |
| 从视频切换到静态码 C，再切到 D | 两次切换均收到对应新码。从各次新呈现的客体复制回执时间起，应用日志中没有更早的码。C、D 各保持至少 4 秒。 |
| D 上调用 `camera_stop(policy: neutral)` | 新的中性帧取得复制回执；覆盖期间和随后 `keep_last` 停流后的观察窗口各约 5 秒，应用无新增回调。再次呈现 E，原应用进程收到 E。 |
| E 上直接调用 `camera_stop(policy: keep_last)` | 两轮均返回 `streaming=false`、`role=qr`、`guest_frame_cleared=false`。测试应用持续运行，约 5 秒内无新增回调。这一结果仅覆盖已收到过 E 且持续运行的扫码会话。 |

两轮的完整应用回调序列均为 A、B、A、B、A、C、D、E。验收后均以白色中性帧覆盖末帧并停止，最终 `source=off`、`role=neutral`。已卸载测试应用、恢复锁屏并正常关闭 VM。新构建的 Duo 宿主内外屏无损截图继续待验证。

可运行 `node Research/Integration/duo_m5_20261030/Regression/verify-camera-loop-callbacks.mjs` 重新核对两轮[整机回执和应用日志](autophone-camera-loop-20261119.json)。完整会话文件位于本工作树的 `.build/duo-camera-loop.UFEn0D/`。宿主 `run-camera-automation-tests.zsh` 通过。另运行 `make -C VPhoneGuestComponents test-camfix-metadata test-vcam-copy-receipt`，沙箱内的元数据测试出现 18 项失败；同一命令在宿主环境重跑后，22 项元数据检查及像素复制回归均通过。沙箱内失败的原因未查明。

### 2026-11-19 停流后重建扫码会话与重启应用

使用已能启动的发布宿主 `bb533bd7`、Duo 客体构建 `2bfcd9ee` 和 AutoPhone `9d50b4f8b`。在独立 VM 上分别执行下表四组操作，每组两次，第二轮颠倒执行顺序。每次均使用独立随机码，先确认原会话已读到该码，再调用停流接口。中性帧对照组先调用 `camera_stop(policy: neutral)`，核对新呈现的 v3 客体复制回执后，使用该呈现的代号调用 `keep_last`。

| 停流前的末帧 | 同进程重建扫码会话 | 终止并重启应用 |
| --- | --- | --- |
| 二维码 | 2/2 次读到当次旧码，各收到一次回调 | 2/2 次读到当次旧码，各收到一次回调 |
| 已确认复制的中性帧 | 0/2 次读到旧码，无 QR 回调 | 0/2 次读到旧码，无 QR 回调 |

重建时，测试应用停止原 `AVCaptureSession` 并创建新的会话和元数据输出。回调携带输出所属的会话标识。重启组另核对前台进程 PID 已变化。每个新会话持续运行至少 5 秒，计入首次读取日志前已到达的新会话回调。8 个窗口结束时，宿主仍报告 `source=off` 和 `streaming=false`。此后才投递另一枚随机码作为阳性对照，8 个新会话均成功读回。

直接 `keep_last` 返回 `guest_frame_cleared=false`，客体末帧中的二维码可被新会话再次读取。需要防止下一次扫码读到旧码时，应先确认中性帧已复制，再停止中性帧。验收结束后摄像头为 `off`、末帧角色为 `neutral`，已卸载测试应用、恢复锁屏并正常关闭 VM。新 Duo 宿主截图仍待验证。

运行 `node Research/Integration/duo_m5_20261030/Regression/verify-camera-session-callbacks.mjs` 可复核[8 组实测数据](autophone-camera-session-20261119.json)中的会话标识、回执、观察时长及阳性对照。前轮循环视频证据复核、宿主摄像头自动化回归、22 项元数据检查和像素复制回归均通过。完整运行文件位于本工作树的 `.build/duo-camera-session.oxBHeu/`。

### 2026-11-19 AutoPhone 扫码退出清理

AutoPhone 独立分支提交 `04f35624a`。生产入口 `scan_duty_camera` 调用 `DutyStateController.scan`。正常返回、协作取消和读取扫码结果时抛出异常均经过 `VirtualCamera.session` 的清理，随后关闭扫码页。旧实现即使中性帧覆盖失败，也会继续尝试停止当前画面。

修复后，AutoPhone 对本次持有的 `generation` 和 `presentation_id` 请求 `camera_stop(policy: neutral)`，核对新中性呈现的 v3 发布与复制回执，再以该中性呈现的身份请求 `keep_last`，并核对 `off` 和 `role=neutral`。回执缺失、版本不符或呈现身份不符时不发最终停流请求。正常返回路径遇到摄像头清理失败会报告阻断。协作取消时，已持有呈现的释放仍经过目标套接字、阶段、租约和 fencing 检查。旧 v2 客体可尝试覆盖中性帧，但无法提供本轮要求的 v3 确认。

使用上一轮已能启动的宿主、独立 Duo VM 和同一客体构建，通过正式扫码控制器投递合成二维码。扫码应用实际运行在客体内。测试夹具提供业务状态与取消触发点，使用真实 Assignment 取消、StageGuard 和 DeviceWriteFence 代码，本地模拟控制面租约应答。异常组在应用读到二维码后抛出 `RuntimeError`。本轮未执行线上业务，也未模拟宿主断电或强制终止 AutoPhone 进程。

| 扫码退出 | 同进程重建会话 | 重启应用 | 退出结果 |
| --- | --- | --- | --- |
| 正常结束 | 0 次旧码回调 | 0 次旧码回调 | 正常返回 |
| 协作取消 | 0 次旧码回调 | 0 次旧码回调 | 保留 `AssignmentCancelled` |
| 异常退出 | 0 次旧码回调 | 0 次旧码回调 | 保留注入的 `RuntimeError` |

最终代码的 6 组均先取得中性帧复制回执，再确认停流。每个新会话均观察至少 5 秒，此后投递的随机对照码均被同一会话读回。摄像头最终为 `off`、`neutral`，已卸载测试应用、恢复锁屏并关闭 VM。新宿主内外屏无损截图继续待验证。

相关回归覆盖 `test_duty_via_camera`、`test_live_duty_adapters`、`test_upstream_media`、`test_platform_operation_scan_camera`、`test_assignment_cancel_cleanup`、`test_assignment_cancel_quiesce`、`test_stage_guard` 和 `test_upstream_wire`。pytest 通过 268 项，1 项 PostgreSQL 集成测试因未配置测试 DSN 跳过。改动文件通过 Ruff。最终实测见[停流请求、复制回执和应用回调](autophone-scan-exit-20261119.json)，原始记录在本工作树的 `.build/duo-camera-exit.Kl3W9q/final/`。

### 2026-11-19 AutoPhone 投递二维码后被强杀

在独立 VM `duo-panel-geometry-20261119` 上使用已能启动的 `bb533bd7` 宿主、`2bfcd9ee` 客体和 `04f35624a` AutoPhone 客户端。每组均启动独立的 AutoPhone 子进程，通过正式 `DutyStateController.scan` 投递本轮随机二维码。客体测试应用的 AVFoundation 委托确认读到该码后，父进程向该子进程发送 `SIGKILL` 并等待退出，四次子进程返回码均为 `-9`。此时宿主仍报告原二维码的 `generation`、`presentation_id` 和 `streaming=true`。

随后以新 AutoPhone 进程重新获得同一把测试设备锁，调用同一扫码流程。使用扫码测试应用代替业务应用；打开扫码页对应重建实际采集会话或启动该应用。分别在宿主单调时钟上记录中性帧请求返回与打开扫码页请求，在客体时钟上记录新会话的全部扫码回调。

| 强杀后、下次扫码前的客体状态 | 重复次数 | 打开扫码页之前取得中性帧 v3 复制回执 | 新会话读到旧码 | 随后读到新码 |
| --- | --- | --- | --- | --- |
| 保留原应用进程，下次扫码时重建会话 | 2 | 2/2 | 0/2 | 2/2 |
| 关闭原应用，下次扫码时启动新应用进程 | 2 | 2/2 | 0/2 | 2/2 |

四组均观察到原二维码仍在投递，再收到与新中性呈现身份匹配的 `presentation_frame_copied` 回执，随后才调用 `open_scan_entry`。打开后各观察至少 5 秒，期间无 QR 回调，再经正式扫码流程投递新码，四个新会话均读到本轮新值。此次未复现旧码读取，未修改生产代码。结束时摄像头为 `off`、末帧为 `neutral`，已卸载测试应用、恢复锁屏并正常关闭 VM。新 Duo 宿主内外屏无损截图仍待验证。

可运行 `node Research/Integration/duo_m5_20261030/Regression/verify-scan-sigkill.mjs` 复核[四组进程退出、回执时序与应用回调](autophone-scan-sigkill-20261119.json)。逐请求记录位于本工作树的 `.build/duo-scan-kill.ka7DxA/`。AutoPhone 的 `test_duty_via_camera.py`、`test_live_duty_adapters.py` 和 `test_upstream_media.py` 共 112 项通过。

### 2026-11-19 强杀恢复时中性帧回执超时或仍指向旧呈现

继续使用独立 Duo VM `duo-panel-geometry-20261119`、发布宿主 `bb533bd7` 和客体构建 `2bfcd9ee`。各组均在客体测试应用读到随机码后强杀投递该码的 AutoPhone 子进程，核对退出码为 `-9`，且宿主仍在投递同一二维码。新进程通过本地测试套接字调用真实摄像头接口。测试转发器在收到真实宿主回执后延迟或替换响应，让正式 AutoPhone UDS 解码器与扫码控制器处理故障。超时组使用 1.5 秒的客户端时限。此处验证的是客户端收到异常回执时的行为；客体实际完成了中性帧复制。

| 中性帧故障 | AutoPhone `04f35624a` 的结果 | 修复后开页次数（保留应用／重启应用） |
| --- | --- | --- |
| 回执超过客户端时限 | 阻止开页 | 0/1、0/1 |
| 返回本次呈现信息，但复制回执取自上一枚二维码 | 阻止开页 | 0/1、0/1 |
| 外层和复制回执均返回新 `generation`，两处 `presentation_id` 却沿用旧码的 ID | 错误打开扫码页并投递新码 | 0/1、0/1 |

AutoPhone 独立提交 `32a9e6077` 在覆盖已知呈现时，将中性帧 v3 回执与覆盖前的呈现 ID 比对。被拒绝的 ID 也不能用于清理时确认停流。修复后 6 组故障均在 `open_scan_entry` 前阻断，也未投递新二维码或发出 `keep_last`。撤除故障后，6 次重试均先收到与本次新中性呈现绑定的 v3 复制回执，再打开扫码页。每个新会话均观察至少 5 秒，期间没有 QR 回调，随后全部读到当次新的随机码。最终摄像头为 `off`、末帧为 `neutral`。测试应用已卸载，VM 已恢复锁屏并正常关机。新 Duo 宿主截图仍待验证。

比较修复前后结果可查看[故障与重试记录](autophone-scan-receipt-fault-20261119.json)。在该工作树运行 `node Research/Integration/duo_m5_20261030/Regression/verify-scan-receipt-fault.mjs .build/duo-receipt-fault.AhTt9j` 可用原始日志复核并重新生成记录。AutoPhone 相关 pytest 回归通过 271 项，1 项 PostgreSQL 测试因未配置测试 DSN 跳过。改动文件通过 Ruff。

### 2026-11-19 强杀恢复时客体未复制中性帧或仍提供旧回执

独立 Duo VM `duo-panel-geometry-20261119` 使用发布宿主 `bb533bd7` 和 AutoPhone `32a9e6077`。客体 `vphoned`、`libvcamcaptured.dylib`、`libcamfix.dylib` 的 SHA-256 均与独立 Duo 工作树的构建产物一致。每组先由 AVFoundation 测试应用读到本轮随机二维码，再强杀投递二维码的 AutoPhone 子进程，核对退出码为 `-9` 且原二维码仍在投递。恢复进程通过正式 `DutyStateController.scan` 和宿主套接字扫码。业务状态和打开扫码页的动作由测试适配器提供。

暂停复制组在首次恢复前向独立客体的 `cameracaptured` 发送 `SIGSTOP`，直至扫码被阻止后发送 `SIGCONT`。旧回执组在暂停期间将已映射的回执文件改名，在原路径复制一份当时的有效旧二维码回执，然后在扫码前恢复进程。接收端持续向原映射写入真实复制结果，`vphoned` 从常规路径读取固定的旧回执。每组同时读取客体发布帧和复制回执文件的头部，并保留宿主原始响应。

| 故障 | 重试时的应用状态 | 中性帧发布帧号 | 客体实际复制帧号 | 常规路径回执帧号 | 重试开页前中性帧复制帧号 | 投递新码前观察时长 |
|---|---|---:|---:|---:|---:|---:|
| 暂停复制 | 原进程重建扫码会话 | 143 | 127 | 127 | 162 | 5006.633 ms |
| 暂停复制 | 重启应用 | 248 | 232 | 232 | 269 | 5003.784 ms |
| 固定旧回执 | 原进程重建扫码会话 | 336 | 336 | 319 | 355 | 5002.279 ms |
| 固定旧回执 | 重启应用 | 440 | 440 | 423 | 459 | 5019.081 ms |

四组在故障期间均收到宿主错误 `two-level camera copy receipt unavailable`。AutoPhone 以 `virtual_camera_unavailable` 阻止开页，也未投递二维码或执行 `keep_last`。恢复进程或还原原回执文件后，四组重试均在开页前取得新中性帧的 v3 复制回执。新会话在表中观察时段内均无扫码回调，随后各收到一次本轮新码，最终均以 `source=off`、`role=neutral` 停流。验收结束后已恢复客体回执文件、卸载测试应用并关闭独立 VM。新宿主的内外屏无损截图继续待验证。

[四组验收记录](autophone-scan-guest-copy-20261119.json) 包含呈现 ID、客体复制时间、开页请求时间和扫码回调。可在独立 Duo 工作树运行 `node Research/Integration/duo_m5_20261030/Regression/verify-scan-guest-copy.mjs .build/duo-guest-copy.32Cgv2/verified` 重新核对原始记录。同目录上一级的 `accept.py` 是本次外部整机测试驱动。首次预跑时系统信任提示遮挡了测试应用的会话重建按钮，该次未计入。关闭提示后完整重跑四组。AutoPhone 相关回归命令为 `python -m pytest -q tests/test_duty_via_camera.py tests/test_live_duty_adapters.py tests/test_platform_operation_scan_camera.py tests/test_assignment_cancel_cleanup.py`，135 项通过，1 项因缺少 PostgreSQL 测试 DSN 跳过。

## Inputs

| Input | Ref | Commit |
| --- | --- | --- |
| Target upstream baseline | main | 39324ee7fcbb1d909bfa293f6188a8ef752ba734 |
| First local Duo branch | duo-m5-v1.4 | 5899d88256054a77095d2f6f5667316af41b09b7 |
| Local two-display work | duo-m5-v1.5 | aeffd68e0d366e3d248746084ce6bc7115839512 |
| Latest local Duo work | duo-m5-v1.6 | 3f9a15624b438e132e81093ec8b5740cbe4facf8 |
| Common ancestor of baseline and latest local work | — | 2a8ee8b06f89698ff1c4e2578a38236e0d11bbf1 |

`/Users/kolar/github/vphone-cli-up` owns the three source worktrees below
`/Users/kolar/vphone-duo-m5/src`. Its `main` matches the target baseline.
`vphone-duo-m5` itself is an experiment directory, not a Git repository.
Local experimental branches are imported into the target repository without
rewriting their history. The source repositories and run directories are inputs.

Relative to the common ancestor, the local work changes 197 files, including
32 code/build/test files. Fifteen paths overlap changes on current upstream.
These counts describe path overlap, not confirmed merge conflicts.

## Integration decisions

| Change | Source | Decision / verification needed |
| --- | --- | --- |
| M5 X1 compatibility and guest dual displays | Upstream and earlier local merges | Keep current upstream implementation; do not reintroduce older versions. |
| Static outer/inner display selection and configuration persistence | 5899d882 | Ported with persistence/clone tests and a CLI regression; invalid options are checked before unrelated config writes. |
| Experimental inner display node and host multi-display knobs | a103f424, 49116af3, 3b99165c | Preserve source history and reveal notes; evaluate separately from the default fold model. |
| Experimental panel mounting and window-frame correction | c5629f5b, 78b79d0f | Retained upstream orientation behavior; ported the independent frame restoration after toolbar installation. New window acceptance is pending. |
| Experimental vphoned display-association injection | bf02a819 | Keep inactive unless a new reproduction establishes a requirement. |
| SpringBoard touch diagnostics | b4680ceb and subsequent trace commits | Preserve diagnostic sources and evidence without enabling them by default. |
| Optional inner cutout correction | b18c8f48, 9c8f2873 | Ported as a reversible, Duo-only, iOS 27.1 guest-library patch; off in standard, skipped while the fold library is installed. Catalog and resource paths tested; VM on/off/on accepted 2026-10-31 (`F6.md`): taps reach apps only with it on. |
| Previous-frame hold across fold transitions | fb41cd6b | Ported to the current compositor 2026-11-13 (user decision), with the scanout kept lit across the hand-over. F5 on a fresh clone: 0/18 transitions black against 10/18 for the control. See `ACCEPTANCE.md`, "F5 上一帧保持验证". |
| Plans, probes, and regression scripts | source plan folder and run/fold214 | Eight historical plan documents plus 29 current historical scripts/small results preserved; 602 run files indexed by hash. Ten native probe inputs preserved; maintained builds and regressions use explicit/new paths. |

The latest upstream already changes the same fold transition hooks used by the
local hold, and changes how the inner display's own pages are composited.
Replacing the upstream file with the local file would remove those updates.

## Historical evidence and limits

The source record is
`duo-m5-v1.6:vphone2_M5_Duo_v1.4_2026-10-27/PLAN.md`, section 13.9.
The source folder's `MANIFEST.json` hashes were checked and all six entries
matched their files at inspection. `VALIDATION.json` explicitly covers document
structure, JSON parsing, and shell syntax; its `all_passed` is not VM acceptance.

Read-only inspection confirmed these historical logs:

- `test-fold214-VPhoneCoreKitTests.log`: 664 tests in 69 suites passed.
- `test-fold214-foldguard.log`: seven checks passed.
- `test-fold214-FirmwarePatcherTests.log`: test run failed. The source notes
  attribute 134 failures to unavailable firmware samples; classification of the
  individual failures remains to be checked.
- `run/fold214/f6/cold1/results.txt`: five successful cold boots on the v1.6
  candidate, cdhash `39c2349e0a83c687f85a8f1e08cb0df5e8d9c9b9`.
- `run/fold214/f6/hostreboot/results.txt`: two successful cold boots after a host
  restart; the first crash baseline was empty. The log includes a correction
  distinguishing inherited reports from new crashes.

Historical outstanding items: application cart/navigation continuity; injected
edge-gesture routing; successful full export/import. The source reports an
archive without sparse records and an import stopped for insufficient space.
The responsible archive operation has not yet been determined.

No historic pass is a pass for this integration branch. New results must record
source SHA, bundle hash, guest patch receipt, commands, and tested machine.

## Validation strategy

1. Build the upstream `VPhone` scheme and run owning Xcode test schemes before
   code changes; store full logs and `.xcresult` under `.build`.
2. Add tests for retained display configuration behavior, including invalid
   inputs and keeping unrelated VM configuration unchanged.
3. Run patch declaration/selection/catalog tests for optional guest changes.
4. Reproduce archive sparseness with small isolated files through the existing
   `VPhoneArchiveKitTests` framework before attempting a full VM transfer.
5. Build/sign/validate the complete candidate bundle. Prepare VM A/B acceptance
   for display model, input, folds, keyboard/focus, lock/power, cold starts,
   idle, networking, audio, snapshots, and transfer.
6. Request approval for concrete actions affecting existing machines, host
   privilege state, or the remote repository after authorized preparations.

## Progress

- Imported the three source branches and created isolated worktree.
- Read upstream `AGENTS.md` and `Skills/authoring-patch-sets/SKILL.md`.
- Ported the display choices and the independent toolbar/frame correction.
- Kept current upstream fold ownership/rendering/wake logic intact. The source
  hold and earlier topology/touch experiments remain in imported history.
- Built the upstream baseline and final integrated bundle; admission,
  deep/strict signature verification, and the final CLI regression passed.
  Exact hashes, commands and evidence paths are in `validation.json`.
- CoreKit: baseline 663 passed; retained display behavior 668 passed.
- Patch catalogue: 25 passed, including opt-in/version gates and preset parity.
- Firmware baseline: 779 tests, 134 fixture-related issues. All 128 failed
  names match the historical v1.6 log; details are in
  `baseline-firmware-failures.json`. Candidate: 780 tests, the same 134 issue
  records and no new/removed failing names, recorded in
  `candidate-firmware-comparison.json`. The full suite remains failed until
  its required firmware inputs are available.
- ArchiveKit: baseline 102 passed; repaired transfer regression and full suite
  103 passed. See [sparse archive investigation](SPARSE_ARCHIVES.md).
- FoldGuard: seven passed. CLI display regression and five RPC request
  encoding checks passed. Device/simulator probe builds passed; the host CSSC
  probe returned six correct results. Guest probe results are recorded below;
  no simulator was launched.
- Historical scripts retain their original paths and behavior; they are
  evidence, not maintained execution entrypoints. Maintained helpers are in
  `Regression/` and `Probes/build.zsh`. Detailed F3/F4/F5/F6 harness adaptation
  remains part of runtime acceptance.
- After authorized source shutdown and isolated cloning, the user ran the
  prepared root CFW/AMFI steps successfully. Baseline and candidate headless
  fold/rotation/lock regressions passed. Both installed all five native probes
  through installd and passed six CSSC correctness checks, eight geometry
  samples and four focused-field checks. The app-owned geometry/focus results
  match exactly. Diagnostic reports were later triaged
  ([DIAGNOSTICS.md](DIAGNOSTICS.md)); windowed, transition-frame and
  keyboard-mode checks are in [WINDOWED.md](WINDOWED.md); cold boots, full
  transfer, snapshots, long idle, static display/cutout, host restart,
  network/audio, the KFC X1 fix and F2 cart continuity are in [F6.md](F6.md),
  with its open issues and uncovered items. See [new runtime evidence](RUNTIME.md),
  `runtime-validation.json`, and [the setup record](ACCEPTANCE.md).

The imported source history is reachable from the integration branch through
a history-only merge after selective implementation. Its tree was checked
byte-identical to the preceding integration tree. This retains old experiments
without replacing current upstream implementations. `main` is unchanged and
no remote push has been made.

The final candidate was built clean at `a71f2360`; later validation-record
commits change documentation only. On 2026-10-31 the candidate was rebuilt at `ea05ba81` for one
code change, `db111457` (early foldable board-tree check in `cfw
update-environment`). Only `vphone-cli` changed; `vphone-vm` (CDHash
`8b353497…`) and the guest resources are byte-identical. All VM evidence
through the display matrix was taken on `a71f2360`, kept at
`.build/XcodeDuo-a71f2360`. The baseline build at `d3af6081` differs
from upstream `39324ee7` only by this integration's initial planning documents.
The baseline and candidate fold-display guest libraries have identical SHA-256
hashes. The original worktree status digest still matches the pre-operation
digest, and all four source worktrees remain clean.

Historical documents/results are preserved byte for byte, including Markdown
hard line breaks and trailing spaces in original log lines. Whitespace checks
exclude `Historical/**`; managed source and new documentation pass them.
