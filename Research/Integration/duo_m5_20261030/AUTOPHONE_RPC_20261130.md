# 正式 Duo 的 AutoPhone RPC 兼容验证

2026 年 11 月 30 日，核对 `autophone-internal` 远端 `main`（`9c39f34f9`）、远端 `feat/public-platform-core`（`b12d9d6cf`）及本地 Duo 客户端 `codex/duo-preview-geometry`（`32a9e6077`）。下列业务路径均相对 `autophone-internal`。实现和回归位于 vphone-cli 的 `duo-integration-20261030`。

## 客户端调用与正式 Duo 的处理

`DeviceSession.shell` 和直接使用 `device/shell.py` 的业务都经 `device/uds.py` 请求宿主能力。宿主返回 `commands.shell=true` 后，`device/upstream_wire.py` 才会把逻辑命令 `shell` 作为 `shell.exec` 发出。AutoPhone 与 MCP 解码器均要求结果包含字符串 `stdout`、`stderr`，整数 `exit_code` 和布尔值 `timed_out`、`stdout_truncated`、`stderr_truncated`。MCP 的这项映射是协议层证据。

| RPC | 业务与代码位置 | 正式 Duo 的处理 |
| --- | --- | --- |
| `shell.exec` | 设备诊断 `autophone/application/doctor.py`、启动会话识别 `autophone/rig/upstream_bringup.py`、时间与守护进程身份 `autophone/execution/world_identity.py`、`autophone/device/runtime_observation.py` | 返回真实有效 UID、启动会话 UUID、Unix 时间、时区偏移和名称。守护进程身份提供当前 PID、启动时间、可执行文件路径、SHA-256 和启动会话 UUID。 |
| `shell.exec` | 字体大小和粗体设置采集 `autophone/observation/vphone_text_size.py`、`autophone/observation/vphone_rendering_environment.py` | 按调用方格式返回 UIKit 和 Accessibility 两个指定偏好文件是否存在。文件存在时，客户端继续通过原有文件读取接口解析设置值。 |
| `shell.exec` | 前台恢复及应用启动回退 `autophone/execution/foreground.py`、`autophone/execution/engine/actions.py`、`autophone/location/delivery_approach.py`、`autophone/rig/maintenance.py` | 两种客户端使用的 `uiopen --bundleid` 写法都调用 `apps.launch`。只有收到正 PID 和已核实的前台状态，才返回成功。 |
| `shell.exec` | 打开 URL 的 `CaseContext.open_url`。主分支和本地 Duo 还含 `tools/probes/location/adapters/baidu_route_ui_probe.py` 及 `kfc_map_url_simulator.py` | 通过 `apps.open_url` 提交 HTTP、HTTPS、百度路线与导航、百度和高德取餐页面链接。保留原始查询串，返回系统的打开结果。进入指定页面及导航状态仍由客户端自行验证。 |
| `shell.exec` | IPA 安装暂存 `autophone/packages/store.py` | 准备 `/var/mobile/Media/autophone/incoming` 并设置客户端需要的权限。按客户端生成的 UUID 文件名清理单个 IPA，重复清理成功。目录替换成符号链接时操作失败。 |
| `shell.cancel` | 三个分支的业务代码均未检出直接请求。旧 vphone `autophone/release` 的 `VPhoneHostAutomationServer.swift` 在客户连接中断时发出此 RPC。`tools/phase1/upstream_compat.py` 也包含断连检查。 | 本轮操作不启动命令子进程。响应超时返回 `timed_out=true`。已提交给系统的操作可能稍后完成。正式 Duo 没有声明 `shell.cancel`。 |
| `agent.health` | 三个分支均未检出直接请求。`autophone/device/session.py` 的设备就绪探针先检查 `capabilities.guest_connected`，再请求运行中的应用列表。`autophone/application/doctor.py` 另读本地 `vsock_health` 状态文件。 | 沿用现有 `capabilities`、`apps.list` 和客体 HTTP 健康接口。正式 Duo 没有声明 `agent.health`。 |

只有连接到报告 `autophone_shell_operations_v1` 的 iOS 客体时，宿主才公布 `commands.shell=true`。新能力表示上表列出的原生操作。其他命令返回 RPC 错误 `unavailable`，无效参数返回 `invalid_param`。原生操作出错时保留非零退出码及错误信息。标准输出和错误输出各以 64 KiB 为上限。旧客体和断连状态的 `commands.shell` 均为 `false`。

## 仍依赖其他客体操作的业务

| 业务 | 已查证的位置和影响 |
| --- | --- |
| IPA 完整安装 | 正式 Duo 已通过安装前检查、两份暂存文件摘要核对、安装注册和清理的整机验收。[构建和结果](IPA_INSTALL_20261130.md) |
| 辅助功能、锁屏状态、卸载 | Duo 已通过客户端锁屏、`food_ordering_v2` 基线首页辅助功能和该应用的容器卸载验收。通用 `guest_ax_probe.py` 的 `guest_axruntime` 后端仍待适配。见本页 12 月 3 日的两份整机记录。 |
| Rig 准备、维护与版本核对 | `autophone/device/upstream_endpoints.py`、`autophone/rig/upstream_bringup.py`、`autophone/execution/app_frida_hygiene.py`、`autophone/application/release_compat.py` 还包含独立进程检查、外部工具版本检查和恢复步骤。UID、守护进程自身身份和启动会话回读只覆盖表中对应部分。 |
| 场景准备与 UI 验证 | `autophone/scenario/home_ad_fixture.py` 和 `autophone/workflow/ui_verification/` 的部分路径仍依赖应用数据准备、动态脚本或进程终止回退。其执行结果未纳入本轮兼容范围。 |

## 回归结果

| 验证 | 结果与覆盖范围 |
| --- | --- |
| `VPhoneDaemon/Tests/run-autophone-shell-tests.zsh` | 客体原生实现的 UID、时钟、进程身份、偏好文件、应用及 URL 调度、暂存读写和重复清理通过。另覆盖符号链接、前台确认失败、无效命令和参数、UTF-8 截断、超时及未注册方法。两个多行请求的文本指纹取自上表主分支。脚本已加入构建工作流。 |
| 客户端协议回放 | 以同一 Swift 测试程序的 `--wire` 入口回放真实 AutoPhone 与 MCP 编解码器。主分支各 16 例，公开版各 12 例，本地 Duo 的 AutoPhone 16 例，共 72 例通过。主分支和 Duo 的额外四例使用各自代码生成的地图链接。 |
| 本地 Unix 套接字 | AutoPhone 主分支的真实客户端完成 11 次能力查询及 11 次 `shell.exec`，覆盖设备诊断、时钟、显示偏好、守护进程身份、应用与链接、暂存及不支持的请求。测试使用临时套接字和文件目录。宿主协议由测试端响应，应用打开回调使用替身。 |
| 现有协议回归 | `run-methods-tests.sh` 检查 211 个方法，零失败。`ResultSchemaCheck --method shell.exec` 通过。`run-rpc-compatibility-tests.zsh` 38/38，`run-rpc-error-relay-tests.sh` 8/8。`run-automation-screenshot-tests.zsh` 的宿主能力测试与 `run-visionos-runtime-tests.sh` 通过。 |
| Release 构建和整机条件 | `xcodebuild -workspace VPhone.xcworkspace -scheme VPhone -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/local-host -jobs 4 build` 成功。`codesign --verify --deep --strict` 通过。对最终 Bundle 运行 `vphone-cli host preflight` 时，AMFI 拒绝 `vphone-vm`，CDHash 为 `133b323cc331700c051f0e46713c953eba7607a9`。本轮没有启动真实 Duo 客体，尚无前台切换、地图路由及完整安装的整机证据。 |

正式工作树的 `.build/duo-autophone-rpc-20261130/` 保留了本次构建、客户端协议回放、Unix 套接字及宿主预检日志。

## 2026-11-30 前台恢复、网页、地图与设备诊断的整机验收

在已安装 `food_ordering_v2` 的隔离 Duo 上执行 AutoPhone 客户端提交 `6a7a2741a` 的 `ForegroundKeeper._uiopen`、`CaseContext.open_url` 和只读配置探针。验收持有该设备的 ScreenLock。完成后实测客体已恢复锁屏、熄屏。

| 验证 | 结果 |
| --- | --- |
| 应用前台恢复 | 进入 Safari 后通过 AutoPhone 恢复 `com.autophone.foodorderingdemo.v2`。RunningBoard 确认它在前台，PID 在切换前后均为 679。 |
| Safari 网页 | 使用客体所在的 VM 网桥提供临时 HTTP 页面。两轮客户端测试均从服务端收到与测试路径和查询参数完全相同的请求，并在客体辅助功能树读到测试标题。另一次已保存的回归使用每轮随机的页面标记，验证了同样的结果。 |
| 地图 URL | LaunchServices 对 `baidumap`、`iosamap` 和 `amapuri` 均返回 0 个处理程序。三个 URL 的 `shell.exec` 均返回非零退出码，客户端报告 `StepFailure`，测试应用仍在前台。地图应用内路线和取餐页的成功路径待安装相应应用后验证。 |
| 身份和显示偏好 | 三项 shell 只读探测退出码均为 0。客体 UID 为 0，回读 daemon PID 121、摘要与启动 UUID 与 `device.info` 一致。渲染环境探针返回 `UICTContentSizeCategoryL`、`bold_text=false`。 |
| 客户端前台判定 | 锁屏时，Duo 返回 `bundle_id=com.apple.springboard, pid=0, verified=false, source=unavailable`。客户端 `6a7a2741a` 将该响应当作有效的前台读数。一次网页切换中也采集到该未确认响应，随后辅助功能树已能读到网页标题。修复后的回归结果见下文。 |

可在同一隔离机、持有设备锁时运行下列回归。参数依次为套接字、预期 UDID 和客体所在网桥的宿主 IPv4 地址。回归会恢复锁屏并核对状态。[整机回归](Regression/autophone-foreground-live.mjs)

```sh
node Research/Integration/duo_m5_20261030/Regression/autophone-foreground-live.mjs "$VPHONE_SOCK" "$EXPECTED_UDID" "$VM_BRIDGE_IP"
```

修复前客户端前台保活和激活测试共 67 项通过，原用例未覆盖锁屏响应。补入该响应后，在旧实现上复现了误判。AutoPhone 提交 `c2697606c` 将来源不可用或明确未验证的读数送入已有降级分支。旧协议返回已知来源且省略 `verified` 时仍可识别前台应用。

隔离 Duo 上，修复后的客户端在锁屏时拒绝了 SpringBoard 占位值。解锁并打开测试应用后，客户端读到 `com.autophone.foodorderingdemo.v2`，与客体返回的 `pid=679, source=runningboard, verified=true` 一致。恢复锁屏后回读 `locked=true, screen_off=true`，客户端再次拒绝占位值。分项证据保存在正式工作树 `.build/duo-foreground-live-20261130/keeper-fixed-live.jsonl`。

在 AutoPhone 工作树运行以下命令，94 项通过。覆盖前台保活、状态驱动激活、API 冒烟和入口边界。结果见同一证据目录的 `keeper-final.log`。

```sh
pytest -q -p no:cacheprovider tests/test_foreground_keeper.py tests/test_state_driver_foreground_activation.py tests/test_api_smoke_flows.py tests/test_entrypoint_boundaries.py -m 'not live_device and not live_frida'
```

## 2026-12-03 AutoPhone 客户端锁屏验收

AutoPhone 功能分支 `feat/duo-lock-state` 的本地提交为 `b60b1481f`，基于 `280a7d133`。工作树为 `/Users/kolar/github/autophone-internal/.claude/worktrees/duo-lock-state`。Duo 上的锁屏探针使用 AutoPhone 的固定只读 RPC 注册表，通过完整的客体方法目录核对方法。它在读取两项 Darwin 通知前后核对 SpringBoard 的 PID 和启动时间，用客体时钟计算进程年龄。原有的启动等待、复读、熄屏判定和旧客体辅助程序路径均保留。通知读取或身份核对失败时返回状态未知。

- 在显示组件已恢复基线的隔离 Duo 上，旧基线客户端适配的三次通知读数依次为 `(1,1)`、`(0,0)`、`(1,1)`，分别对应锁屏熄屏、解锁亮屏、重新锁屏熄屏。三次 `device.info.lock` 回读一致，SpringBoard PID 均为 37。原始读数位于 `.build/duo-v10-1203/runs/baseline-lock-client/client-live.json`。
- 更新到上述 AutoPhone 基线后，在同一克隆上通过已保存的整机用例。该用例持有设备锁，核对指定 UDID 和无密码的初始锁屏状态，经过真实解锁和电源键重新锁屏，检查客户端与客体的状态。整机结果在 `.build/duo-v10-1203/final-lock-live.log`，方法目录核对在 `runs/baseline-after-v12/lock-catalog.json`。本轮没有测密码输入或隔离解除的整机流程。
- `test_lock_state_helper.py`、`test_upstream_wire.py`、`test_stage_guard.py`、`test_device_unlock.py`、`test_run_lockscreen_readiness.py` 共 205 项通过。另有 `test_owned_guest_observations.py` 和 `test_owned_foreground_witness.py` 共 107 项通过。上述两组均排除真实设备和 Frida 用例。曾因修改状态驱动文件的说明文字导致 App 绑定摘要校验失败，恢复该文件原文后通过。
- AutoPhone 基线已有 `food_ordering_v2` 专用的固定辅助功能树读取，本轮执行的是其宿主回归。锁屏验收克隆中未安装该应用。通用 `guest_axruntime`、卸载及其余 Rig/UI 流程仍需各自的适配或整机证据。该克隆对百度路线、高德两种取餐链接再次返回零个处理程序。

在 AutoPhone 工作树可运行以下整机回归。`VM_DIR` 取隔离 VM 的绝对路径，`AUTOPHONE_DISPOSABLE_DUO_LOCK_UDID` 取该机器的预期 UDID，客体启动后须已锁屏、熄屏且未设置密码。

```sh
AUTOPHONE_VPHONE_PROTOCOL=upstream_v1 python -m pytest -q -p no:cacheprovider \
  -m live_device tests/test_duo_lock_state_live.py
```

## 2026-12-03 专用测试应用卸载与首页辅助功能

AutoPhone 本地提交 `182aa4369`。测试仅使用从停机来源创建的 APFS 隔离副本，应用标识为 `com.autophone.foodorderingdemo.v2`。各测试核对预期 UDID，持有设备的 ScreenLock，并按安装回执核对数据容器路径。客户端通过客体方法目录确认支持固定的注册查询和卸载操作。卸载前核对 User 注册类型及两个容器路径，卸载后核对删除回执和注册状态。

| 验证 | 结果 |
| --- | --- |
| 卸载和删除数据 | 三份测试构建分别通过整机卸载用例。每次先写入随机标记并读回，随后核对应用注册消失，从两个父目录的完整列表确认应用包容器和数据容器均已删除。再次卸载均返回 `already_absent`。第一份卸载后另行冷启动，启动 UUID 已改变，注册及原两个容器仍不存在。 |
| 辅助功能的启动条件 | 构建 `bld-e90c2107…`、`bld-c7ac7d7a…` 的 Info.plist 均缺少 `UIApplicationSceneManifest`。第二份启动后回到 SpringBoard，崩溃报告记录 `EXC_BREAKPOINT (SIGTRAP)`，触发线程位于 UIKit 的 `___UIApplicationEvaluateRuntimeIssueForNoSceneLifecycleAdoption_block_invoke`。 |
| 首页数据准备 | 改用带场景清单的 `upstream-d0-dish-default-scene`，IPA SHA-256 为 `03a220c0cda038825b41c1fa31b0362188a4ad5ce07f3437019bd57cb43f02b7`。全新安装时应用位于已确认的前台，平面辅助功能树在开启和关闭可见性筛选时均为 0 项。同次启动的系统设置页为 11 项。该测试应用的首页源码仅在基线选择加载完成后渲染。 |
| 客户端首页读取 | 在该应用的 Documents 中写入基线选择文件后重新启动，应用返回本轮随机标识、预期注册表摘要和基线版本 `mutation_epoch=0`。客户端在前台 PID 813 读取到 20 个具名元素，20 个均有通过几何检查的可操作点。`home.header.location`、`home.recommendation.title` 各匹配一次。用例退出前核对锁屏和熄屏。该项覆盖首页读取，未执行这 20 个控件的点击。 |

AutoPhone 工作树中运行以下命令。宿主回归共 336 项通过。整机命令的两行分别执行首页读取和卸载。预先设置 `VM_DIR`、`AUTOPHONE_VPHONE_PROTOCOL=upstream_v1`、两项测试各自的预期 UDID 和数据容器变量。首页用例要求刚安装的上述构建，无已有选择文件，客体无密码且已锁屏熄屏。最后的卸载会删除该次安装与测试数据。

```zsh
python -m pytest -q -p no:cacheprovider tests/test_{app_uninstall_helper,owned_guest_observations,stage_guard,upstream_wire,lock_state_helper}.py -m 'not live_device and not live_frida'

AUTOPHONE_DISPOSABLE_DUO_AX_UDID="$EXPECTED_UDID" AUTOPHONE_AX_DATA_CONTAINER="$EXPECTED_DATA_CONTAINER" \
  python -m pytest -q -s -p no:cacheprovider -m live_device tests/test_duo_owned_ax_live.py
AUTOPHONE_DISPOSABLE_DUO_UNINSTALL_UDID="$EXPECTED_UDID" AUTOPHONE_UNINSTALL_DATA_CONTAINER="$EXPECTED_DATA_CONTAINER" \
  python -m pytest -q -s -p no:cacheprovider -m live_device tests/test_duo_app_uninstall_live.py
```

证据位于主检出目录的 `.build/duo-uninstall-1203/`。冷启动回读见 `runs/post-uninstall/cold-verification.json`，最终首页与卸载用例见 `runs/post-uninstall/scene/{baseline-live,uninstall-live}.log`。两次关机退出码均为 0，副本状态文件无打开句柄。来源的 Disk.img、nvram.bin、SEPStorage、config.plist 在测试前后的 inode、大小和修改时间一致。

## 2026-12-05 通用辅助功能、地图与 Rig 宿主验证

Duo 基线为 `f9dc3547`，AutoPhone 功能分支为 `182aa4369`。在 AutoPhone 工作树运行以下四组离线回归，共 64 项通过。地图用例验证 URL 构造及参数解析，UI 完整流程用例使用模拟数据。本轮未启动客体。

```zsh
python -m pytest -q -p no:cacheprovider tests/test_stage3_guest_axruntime.py tests/test_kfc_map_url_simulator.py tests/test_rig_prepare_home_reset.py tests/test_ui_verification_complete_flow.py -m 'not live_device and not live_frida'
```

- **通用辅助功能**。使用 AutoPhone 的 `scripts/build_guest_ax_probe.sh` 和 iPhoneOS 27.1 SDK 构建 arm64、arm64e 双架构探针，`codesign --verify --strict` 通过。构建产物和摘要记录位于正式 Duo 工作树的 `.build/autophone-ax-1205/`。在未缓存部署时，`GuestAxProbeRunner.ensure_deployed` 先经 `shell.exec` 发送带条件判断的文件摘要命令。`GuestAutoPhoneShell.parse` 没有该操作，未匹配命令会返回 `unavailable`。此判断来自两端源码，本轮未采集该请求的客体回执。Duo 的 `VPhoneDaemon/Tests/run-autophone-shell-tests.zsh` 已通过。后续客户端适配可复用 `accessibility.tree`，通用路径仍须核对前台 PID、锁屏、遮挡、坐标和应用版本的契约。
- **地图**。读取 `autophone-internal/packages` 中 137 份 IPA 的主应用 Info.plist，全部可解析，声明 `baidumap`、`iosamap` 或 `amapuri` 的包为 0 份。`packages/amap/manifest.json` 的安装包列表为空。百度路线、高德取餐页仍缺目标应用和可验证的测试路线或取餐数据。
- **Rig 和 UI**。本轮覆盖首页复位和 UI 完整流程的宿主用例。12 月 3 日卸载验收使用的隔离机目录已不在原路径。后续整机测试须指定隔离副本，并记录目标应用版本、初始数据和实际页面结果。

## 通用 guest_axruntime 整机验收

2026-12-05，AutoPhone 在 `feat/duo-lock-state` 提交 `fe7347c3e`（基线 `182aa4369`）完成客户端适配。`AxSession.open()/refresh()/snapshot()` 在 `upstream_v1` 上使用 Duo 的 `accessibility.tree`。客户端在采集前后核对前台应用、PID、锁屏和显示几何，按实际比例将元素中心换算为原生像素，并通过 `ui.element_at` 在相应点坐标检查命中。元素身份和矩形匹配、启用且可点击时才报告可操作。客户端对未验证的坐标变换返回 `AxUnavailable`。

使用已安装的 `2.19.0-local.73013af7` 启动停机来源 `.build/duo-formal-76178042/machine` 的独立 APFS 克隆。客体为 `iPhone19,4`、iOS 27.1.0（`24A94425`），启动 UUID 为 `57FFB0AF-E5E6-4D6A-97BD-57339A28E3C1`，客体 daemon 摘要为 `edd81cba…`。测试持有设备锁并核对预期 UDID。应用为英文系统设置 `com.apple.Preferences` 1.0（`2027.0.10.401`），初始页面为设置首页，客体无密码。

| 验证 | 整机结果 |
| --- | --- |
| 前台 PID | 设置 PID 为 470，快照中的应用和 PID 均匹配，读取到 11 个元素。显式传入 PID 471 时客户端拒绝读取。 |
| 锁屏 | 客体电源键触发锁屏，`device.screen` 确认后 `refresh()` 拒绝读取。初版用例在按键后固定等待 0.8 秒读取，未确认锁屏；最终用例使用 `input.button` 并在 8 秒内轮询锁屏回执。 |
| 遮挡 | 从右上角下滑后客体仍解锁，前台仍为 PID 470。命中回执为 `AX hit belongs to a different foreground process; retry`，`snapshot()` 拒绝返回设置树。关闭遮挡并恢复设置后，同一 PID 再次读取成功。 |
| 坐标 | 外屏纵向为 466 × 678 点，比例为 3。“通用”的矩形约为 `(20, 520.333, 362, 52)` 点，原生像素中心为 `(603, 1639)`。该点命中 `com.apple.settings.general`。通过宿主输入发送实际点击后，设置打开“通用”，客体树出现“关于本机”（`About`）。返回手势后再次读到设置首页。 |

在 AutoPhone 功能工作树运行以下回归。宿主共 259 项通过，其中本轮新增 22 项。最终整机用例 1 项通过，耗时 20.06 秒。修改涉及的 Python 文件通过 Ruff。整机覆盖上述外屏纵向设置页、控制中心手势与无密码锁屏；内屏、旋转、其他系统遮挡及密码锁屏尚无本轮整机证据。

```zsh
python -m pytest -q -p no:cacheprovider tests/test_duo_generic_ax.py tests/test_stage3_guest_axruntime.py tests/test_owned_guest_observations.py tests/test_stage_guard.py tests/test_upstream_wire.py -m 'not live_device and not live_frida'

VM_DIR="$ISOLATED_VM_DIR" AUTOPHONE_DISPOSABLE_DUO_AX_UDID="$EXPECTED_UDID" AUTOPHONE_VPHONE_PROTOCOL=upstream_v1 \
  python -m pytest -q -s -p no:cacheprovider -m live_device tests/test_duo_generic_ax_live.py
```

客体最终报告锁屏、熄屏，正常关机后 VM 进程退出码为 0。`lsof` 检查克隆的 `Disk.img`、`nvram.bin` 和 `SEPStorage` 均无打开句柄。宿主回归、整机回归与关机回执分别保存在主检出目录 `.build/ax-duo-1205/{final-host.log,final-live.log,shutdown.json}`。

## 2026-12-05 隔离 Duo 的 Rig 准备与点餐 UI 回归

AutoPhone 通用 AX 适配和回归提交为 `fe7347c3e`，Duo 首轮验收记录为 `03c0dd93`。本轮保留的客户端增量为 `08f66ef6b`。客体使用 iOS 27.1（24A94425），隔离机 UDID 为 `0000FE01-C5A51D613717F61A`，本次启动 UUID 为 `5AF1F6F7-0F4B-4DBC-8A58-B68B091232BB`。以下文件均位于宿主 vphone-cli 主工作目录的 `.build/rig-ui-1205.Hmizp8/`。

| 检查 | 结果 | 证据 |
| --- | --- | --- |
| Rig 准备 | 在隔离副本补齐安装前检查所需的已固定摘要诊断程序。经包库安装 `com.autophone.foodorderingdemo.v2` 1.0.0 (1)，构建 `bld-d0bf9b082e192ac641034ac1c463a13ecfc761c3299fecc19aea729380862cbc`。应用接入检查 10/10。Rig 复用已运行的 VM，前后宿主 PID 均为 41286。正式 `prepare_run` 返回 `guest_ready`，OCR 在应用 PID 808 读到“立即下单”，健康守护进程为 `healthy` 且已注册 `on_down`。未触发故障恢复，流程不要求 Frida。 | `install-retry.log`、`onboarding.json`、`rig.log`、`rig-preparation.json` |
| 首页加购 | R1 首次因购物车中心返回空 AX 元素而中断。客户端现将该节点标为不可点击，继续核对其他节点。黄金路径 `20261205-181109-food_ordering_v2-215857` 经独立验证器核对八个阶段。首页实点推荐按钮后购物袋 2 → 3，清理后恢复 2。草稿 R2、R3 单独执行，两项通过。 | `empty-hit-red.log`、`golden-verify.json`、`draft23.log` |
| 配送地址、饮食偏好 | R7–R18 共 12 项在子页读取 AX 时受阻。地址页两次逐点取证，`address.brand` 中心返回 `AX hit belongs to a different foreground process; retry`；返回按钮、地址选项、确认按钮中心均命中应用 PID。错误回复未提供命中 PID，原因未查明。 | `registered-ui.log`、`address-hits.json` |
| 菜品规格、优惠券 | R19–R33 共 15 项在首页购物车入口失败。外屏购物车边界为 (410, 3, 38, 38) pt，中心 (429, 22) pt 返回空元素。九点采样中，上方三个点命中相同 PID、标识和边界。备用点试验中的 R19、R25 随后在 AX 核验受阻，R1 也未通过，故撤回试验。 | `cart-hits.json`、`alt-live.log`、`golden-final.log` |
| 首页正式视觉验收 | 产品观测含 25 个稳定标识。按该构建的完整配置采集时，AX 无法寻址 `home.header.cart_badge`。独立截图生成了 1398×2034 PNG，但当前 Bundle 的截图回复未通过正式采集器的无损检查。v2app 的既有首页参考图为 1290×2796。本轮无通过的像素比较。 | `ui-full.log`、`duo-home.png`、`seed/duo-rig-seed_product-observation.json` |
| 首页录制草稿 | R4–R6 联合试跑在执行前被录制资产校验拒绝，首个缺项为 R4 的 `trace.json`（录制 ID 含 `b45abe`）。 | `draft.log` |

另列地图前置条件。客体对 `baidumap://map/direction`、`iosamap://webview/amaponline`、`amapuri://webview/amaponline` 均返回 0 个处理程序。本地包库 137 份 IPA 的主应用均未声明这些 scheme。百度路线仍缺可安装的处理程序和已核实的路线数据，高德取餐页仍缺可安装的处理程序和可复验的取餐数据。证据见 `maps.json`、`map-inventory.json`。

主要复验命令（先选择隔离客体、隔离状态目录与已登记构建）：

```sh
python -m autophone.cli --app food_ordering_v2 --device duo run --golden-path food-ordering-home-bag-add --no-auto-login
python -m autophone.cli --app food_ordering_v2 knowledge golden-path verify food-ordering-home-bag-add 20261205-181109-food_ordering_v2-215857 --out-root "$AUTOPHONE_STATE_DIR/runs/platform"
python -m autophone.cli --app food_ordering_v2 --device duo run --ids R2 R3 --draft-cases --no-auto-login
python -m autophone.cli --app food_ordering_v2 --device duo run --ids R{7..33} --no-auto-login
```

保留版本的宿主 AX、Rig、协议与首页定向回归 226 项通过，详见 `retained-regression.log`。客体对旧 shell 进程查询返回不支持，部分动作跳过了 SpringBoard 身份比对。

最终提交对应的 R1 复跑 `20261205-182437-food_ordering_v2-376b25` 再次通过独立验证（`golden-restored-verify.json`）。同一版本在设置页拒绝错误前台 PID、锁屏和控制中心遮挡，成功按原生像素坐标打开 General 并读到 About（`live-restored.log`）。健康守护进程已停止。关机前客体回读 `locked=true`、`screen_off=true`，关机请求被接受，VM 宿主进程正常退出。`lsof` 核对 Disk.img、nvram.bin 和 SEPStorage 均无打开句柄。见 `health-stop.json`、`shutdown.json` 和 `handles-after.txt`。

## 2026-12-05 点餐页安全区与 AX 命中对照

隔离机为 `0000FE01-C5A51D613717F61A`。按安装收据回溯 `food_ordering_v2` 的源码提交 `eba2cc658ac8d7528be1ef4c56ea07bf25eb317b`，IPA SHA-256 为 `03a220c0cda038825b41c1fa31b0362188a4ad5ce07f3437019bd57cb43f02b7`。本轮原始回执在宿主 vphone-cli 主工作目录下的 `.build/duo-ui-hit-1205/`。

| 布局 | 购物车中心与显示范围命中 | 地址页品牌中心与显示范围命中 |
| --- | --- | --- |
| 外屏纵向，466 × 678 pt | (429, 22) 返回 `ok=true`、`source=ax`、`element={}` | (416.67, 91) 返回 `AX hit belongs to a different foreground process; retry` |
| 内屏纵向，669 × 951 pt | (632, 104) 命中 `home.header.cart` | (620, 114) 命中 `address.brand` |
| 恢复外屏纵向 | (429, 22) 再次返回空元素 | (416.67, 91) 再次返回同一错误 |

坐标均为客体点坐标，使用 3 倍比例对齐到最近的原生像素。内屏纵向和恢复外屏时，前台应用都为 PID 547。地址页返回按钮在两种布局下均能核验身份。最初的外屏观测见 `outer.json`，同进程切换见 `inner-guest.json` 和 `closed.json`。内屏横向（951 × 669 pt）也复现了空命中与品牌中心错误，见 `open-flat.json`。

**布局原因。** 该版首页 `app/(tabs)/index.tsx` 仅应用顶部安全区，地址页 `app/delivery-address.tsx` 仅应用顶部和底部安全区。Duo 外屏右侧安全区宽 84 pt，起于 x=382 pt。两个元素中心均落在该区域，截图可见右侧时间和电量。内屏纵向的安全区移至顶部，两个中心都能跨通道核验。历史 GeoProbe 对照和本轮同 PID 的往返测试支持该布局归因。[面板安全区实测](Historical/phase2/README.md)

**原生回复的边界。** `vp_ax_display_hit_for_functions` 在显示级命中查询返回 nil 时产生空元素。已安装 daemon 对缺少底层元素、元素类型错误、取 PID 失败或 PID 不匹配使用相同错误文本。由该回复无法确定地址页命中对象的实际 PID。没有将系统栏指定为一个已识别的进程，也没有将被遮挡位置作为可点击点。

**客户端回归。** AutoPhone `4124d1b85` 保留锁屏、前台 PID、面板与元素校验。新增回归覆盖同页中先有合法命中、后有未验证 PID 的情况；损坏的命中回复也须拒绝整次采集。三个损坏回复用例在修复前全部失败。宿主定向回归 136 项通过，见 `red.log` 和 `host.log`。Duo 的 `VPhoneDaemon/Tests/run-element-tap-tests.sh` 通过，含原生显示、PID、空命中、31 项几何检查与 249 项 API 检查。

**内屏执行限制。** 内屏纵向可以经客体 `input.tap` 打开地址页并返回。原 RunService 入口的内屏批次 `20261205-183106-food_ordering_v2-19933b` 中，R1 点击后计数保持 2，R7 采集截图时抛出 `active display geometry changed or is unavailable`，批次中止。宿主输入使用自身像素视口，客体输入使用当前面板的点坐标。这次内屏对照仅验证命中和导航。

### 点餐应用修复与外屏复验

点餐应用分支 `codex/duo-food-safe-area` 在精确基线 `eba2cc6` 上提交 `1ace092`。首页沿用顶部安全区并添加左右两边，个人页、地址、偏好、菜品和优惠券页保留原先的上下边距规则并添加系统左右边距。购物车页本来就使用四边安全区。新回归在旧布局上六项失败，修改后应用测试 `node --test tests/*.test.cjs` 共 88 项通过。日志见 `app-red.log`、`app-suite-in-build.log`。

通过 AutoPhone 的 `build_eval_release_ipa` 编译 Release IPA，经隔离包库登记并按精确 Build ID 装入同一客体。应用版本仍为 1.0.0 (1)，Build 为 `bld-5ac9d30f952683c9411863018829369df9279ecb74dbffdcd763f2ce153bdb08`，IPA SHA-256 为 `569cbf0ce0ac5755ba962c44ea58fdce1004f27ee68edf8c81b610d3355225e0`。客体回读的构建标记摘要 `3d4d3e62…` 与构建回执一致。临时 AutoPhone 检出位于 `.build/duo-ui-hit-1205/candidate-client`，仅该检出的应用配置绑定了新 Build。可在 `release2/build-receipt.json`、`register.log` 和 `install-candidate.log` 核对。

[页面中心命中回归](Regression/food-ordering-header-hits.mjs) 在持有设备锁、应用位于首页时运行。它核对客体 UDID、锁屏、前台 PID、显示几何和中心命中的元素身份，经同样核对的导航按钮进入地址页并恢复首页。命令如下：

```sh
node Research/Integration/duo_m5_20261030/Regression/food-ordering-header-hits.mjs "$VM_DIR/vphone.sock" "$EXPECTED_DUO_UDID"
```

旧版在外屏两项不通过，内屏纵向两项通过；在外屏安装新包后两项均通过。购物车中心为 (345, 22) pt，品牌中心为 (332.67, 91) pt，两者相较旧版均向左移动 84 pt，并命中同一应用 PID 835 和各自的标识、标签、角色及边界。证据见 `current-regression.json`、`open-flat-regression.json`、`closed-regression.json` 和 `fixed-regression.json`。

旧构建外屏批次 `20261205-183338-food_ordering_v2-2764e2` 完整选中 R1、R7–R33。R1 通过，12 项受阻，15 项失败。新构建使用相同设备、用例编号、配方和首页初始购物袋数量 2。两次运行的正式报告位于宿主主工作目录的 `.build/rig-ui-1205.Hmizp8/state/runs/platform/20261205/`。

新构建外屏批次 `20261205-184700-food_ordering_v2-87d182` 共 28 项，13 项通过、15 项断言失败、0 项受阻、0 项跳过。`build-identity.json` 确认 `match.state=exact`。命令为 `python -m autophone.cli --app food_ordering_v2 --device duo run --ids R1 R{7..33} --no-auto-login`（zsh）。

| 流程 | 通过 | 失败与实际断言 |
| --- | --- | --- |
| 首页加购与配送地址 | R1、R7–R12 | 全部通过。覆盖地址草稿取消、确认、重启与连续确认。 |
| 饮食偏好 | | R13–R18 在可见 AX 树中未找到 `preferences.summary`。 |
| 菜品规格 | R32 | R19–R24 均已从购物车进入菜品详情，未找到 `dish.quantity.value`。 |
| 优惠券 | R27–R31 | R25 未找到商品金额 `coupons.bill.goods`，R26 未找到优惠金额 `coupons.bill.discount`，R33 未找到校验错误 `coupons.error`。 |

修复前后的两批结果均保留。后续验证应在对应滚动视图内寻找目标，滚动后重新取树并核对 PID、页面身份和元素，再执行原有断言。R33 的错误提示还有“确认时拒绝”的状态前置，需独立核对。

批次结束后，在三个页面分别保持前台 PID，核对滚动起点和终点命中本页元素，再发送真实上滑手势。偏好摘要、菜品数量和优惠券商品金额三者在滚动前均未进入可见树，滚动后分别读到“微辣 · 无忌口 · ¥40 内”、“1”和“¥64”。同次滚动也使 `coupons.bill.discount` 出现在可见树；该探针没有执行 R26 选券后的金额断言，也没有构造 R33 的拒绝状态。证据见 `preferences-scroll.json`、`dish-scroll.json`、`coupons-scroll.json`。以上单独观测未计入批次通过数。

R1 另按黄金路径单独运行 `20261205-192147-food_ordering_v2-0ff575`，独立验证器返回 `passed`（`final-golden-verify.json`）。系统设置页整机回归通过错误 PID 拒绝、真实点击、控制中心遮挡及锁屏检查（`final-controls.log`）。启动会话 `4CF93512-F8D4-45E1-9240-A586224CCB3C` 在外屏合盖、客体锁屏和熄屏后正常关机。VM 进程退出码为 0，磁盘、NVRAM 与 SEPStorage 均无打开句柄（`shutdown.json`、`handles-after.txt`）。

## 2026-12-05 点餐滚动视图与确认拒绝验证

本轮继续使用隔离 Duo 的外屏纵向布局（466 × 678 pt，3 倍），点餐应用来自 `1ace092`。批次 `20261205-201505-food_ordering_v2-23e6af` 在原 28 项中选择上轮失败的 15 项。运行收据按客体构建标记精确匹配 `bld-5ac9d30f952683c9411863018829369df9279ecb74dbffdcd763f2ce153bdb08`。

当预期元素未出现在可见 AX 树时，客户端只在已知的偏好、菜品或优惠券滚动区域中寻找属于该页的锚点。起点和终点均须在本次快照中唯一且可命中。手势使用锚点的原生像素坐标；手势后客户端重新核对 PID、刷新 AX 树，并执行原标识、文本、选择状态或启用状态断言。每次查找最多滚动三次，相同起止点不重复。可见元素字段不匹配时仍按原断言失败。R13 在 PID 483 上由 (573, 1494) 滑至 (573, 858) 后读到“微辣 · 无忌口 · ¥40 内”。各用例的 `shots/R*_*-flow.json` 保存手势与后续断言。

宿主运行 `python -m pytest -q tests/test_food_ordering_{address,preferences,dish,coupons}_flow.py tests/test_duo_generic_ax.py`，125 项通过。两项读回测试分别核对正确标签通过、错误标签失败，均只发送一次滚动。正式设备入口为 `python -m autophone.cli --app food_ordering_v2 --device duo run --ids R33 R{13..26} --no-auto-login`；运行器按用例库顺序执行。原始日志位于宿主主工作目录的 `.build/duo-scroll-1205/`，批次收据位于 `.build/rig-ui-1205.Hmizp8/state/runs/platform/20261205/`。

批次结果为 14/15。R13–R22、R24–R26 和 R33 通过。R23 实际读到数量 6 和“同一规格最多 9 份”，随后在返回按钮的 AX 刷新阶段达到 300 秒上限。该批次未完成 R23 的购物车数量和金额断言。

R33 在 PID 1078 上预览满减券时读到 ¥61。测试状态通道返回一条标准份购物车记录，数量为 1。点击确认后，客户端在优惠券页由 (573, 1539) 滑至 (573, 858)，读到“订单金额变化，请重新选择优惠券”。同页“不使用优惠券”带 selected 状态，应付为 ¥37。返回购物车后，商品、包装、配送、优惠、实付金额依次为 ¥32、¥2、¥3、¥0、¥37，优惠券入口为“优惠券，不使用优惠券”。同批收据为 `shots/R33_coupons-flow.json`。

针对 R23，菜品配方将同屏连续的只读断言放到同一份新 AX 快照上逐项校验。各次点击仍使用原有的实时命中校验。快照缺少元素或字段不符时，逐项走原有刷新和断言流程。点餐宿主测试与通用 AX 测试在独立于设备的环境中运行 `python -m pytest -q tests/test_food_ordering*.py tests/test_duo_generic_ax.py`，367 项通过，四个改动文件通过 Ruff。宿主命令若继承设备批次的 upstream_v1 环境，会使部分模拟测试因缺少显式 socket 绑定失败；宿主测试与设备运行的环境应分别设置。

AutoPhone 本地提交为 `3deb87b96`。单独运行 `python -m autophone.cli --app food_ordering_v2 --device duo run --ids R23 --no-auto-login`，批次 `20261205-205634-food_ordering_v2-747741` 在原时限内通过，耗时 277.186 秒。PID 1107 在超限拒绝后返回首页，读到“袋 4”；进入购物车后读到数量 4、小计 ¥164。同批收据为 `shots/R23_dish-flow.json`。上轮已通过的 13 项、本轮首批通过的 14 项和 R23 单项复跑共覆盖原 28 项。地图路线和取餐页另列，本轮再次查询三个 URL，处理程序数均为 0（`maps.json`）。

R1 黄金路径批次 `20261205-210128-food_ordering_v2-640253` 经独立验证器判为 passed。前七个阶段均为 present；promotion 为 missing，由独立 Promotion Gate 决定。Settings PID 589 的回归在 466 × 678 pt 外屏按原生像素 (603, 1639) 点击进入“通用”，读到“关于本机”，随后恢复设置首页。控制中心遮挡时收到前台 PID 不匹配，锁屏时请求被拒绝。证据为 `final-golden-verify.json` 与 `final-controls.log`。会话 `8446B3FD-BBD3-481A-8622-6D28D1B59152` 在客体锁屏和熄屏后关机，VM 进程退出码为 0，lsof 未发现 Disk.img、nvram.bin 或 SEPStorage 的打开句柄。

## 2026-12-05 首页录制、原生截图与视觉验收

本轮原始证据目录为主工作树的 `.build/duo-visual-1205/`。隔离机为 `0000FE01-C5A51D613717F61A`。历史录制和当前安全区修复构建分别核对。

### R4–R6 录制回放

从本机归档 `~/project-archives/autophone/experiments/food-ordering-r4-r6-recordings-20261129/` 恢复三份原始 trace 到隔离状态目录。逐份核对归档清单中的文件摘要、草稿配方文件摘要及配方绑定的规范化录制摘要。安全区修复构建因 `recording_build_mismatch` 被拒。通过包库安装录制绑定的 `bld-d0bf9b082e192ac641034ac1c463a13ecfc761c3299fecc19aea729380862cbc` 后执行：

```sh
python -m autophone.cli --app food_ordering_v2 --device duo run --ids R4 R5 R6 --draft-cases --no-auto-login
```

首批 `20261205-211421-food_ordering_v2-019261` 三项失败。R4 首页检查点使用 466×678 JPEG 预览，Vision OCR 将“首页”识别为“首爽”。同页 1398×2034 原生截图读到全部五个首页词项。AutoPhone `9c2b535f9` 改为使用 upstream 截图请求保存的原生 JPEG，并核对请求路径、预览几何和返回的面板尺寸。在 `20261205-211703-food_ordering_v2-d396b6` 中，三份未改动的草稿均通过，R6 执行了显式清理。相关测试 `python -m pytest -q tests/test_native_checkpoint_frame.py tests/test_*operation_run*.py tests/test_recording_case_recipe.py` 共 86 项通过，Ruff 通过。

R4 的冻结配方只断言点击后仍为首页。隔离外屏上，同一历史构建的原坐标 (70, 120) pt 命中 `home.hero.headline`。另按真实 AX 标识 `home.brand.wordmark` 找到“Food AI”边界 (21, 44, 120, 34) pt，在 PID 438 核实中心 (81, 61) pt 命中标题后点击，首页签名仍命中“首页、换个口味、立即下单、发现、订单”。原录制结果和标题命中补测分别留证。可在已持有隔离设备锁且首页位于前台时运行 `node Regression/food-ordering-header-hits.mjs <socket> <UDID> --home-title`。见 `drafts-native-final.log`、`brand-recorded.json`、`title-regression-recorded.json`。

### 首页正式视觉采集与像素参考

恢复安全区修复构建 `bld-5ac9d30f952683c9411863018829369df9279ecb74dbffdcd763f2ce153bdb08` 后，已从实际安装的应用包读回构建标记并与 IPA 比对。点餐应用的 `home.default.fixture-v1` StateSpec 声明了 25 个运行时元素和 3 个 AX 交叉核对锚点，分别为配送位置、推荐菜品标题和主操作按钮。通用靶 A 采集器要求全部元素在 AX 树中可寻址，因 `home.header.cart_badge` 拒绝。点餐 D0 采集器按本应用的 StateSpec 核对两组元素。

D0 在外屏连续三次生成 ActualSnapshot。每份均含 25 个运行时元素，3 个 AX 锚点、截图 OCR 和像素样式采集均通过。活动面板为 466×678 pt，缩放 3 倍，保存的无损 sRGB PNG 为 1398×2034。样本位于 `d0-1/`、`d0-2/`、`d0-3/`，可使用同目录 `collect-d0.py <新目录名>` 在隔离 Rig 上复验。此前记录的截图无损检查问题在本轮活动面板采集上已通过。

扫描本机 AutoPhone、点餐仓库及 AutoPhone 归档，481 个可读的 `expected-full.png` 均为 1290×2796。用户确认当前没有适用于 Duo 外屏和该首页状态的已验收参考图或设计导出。像素比较待此输入到位，三份 ActualSnapshot 均未设为期望基线。证据为 `reference-inventory.json`、`channels.json`。

### 地图路线与取餐页

隔离客体再次查询三个 URL scheme，处理程序数均为 0。读取 AutoPhone、点餐和隔离候选包库的 167 份 IPA 文件，全部成功解析主应用 Info.plist，无一声明 baidumap、iosamap 或 amapuri。用户确认当前没有目标 IPA、路线或取餐测试数据。地图路线与取餐页的成功路径尚未验收。见 `maps.json`、`packages.json`。

收尾时已再次恢复安全区修复构建，在 PID 490 核实 Food AI 标题中心点击与五个首页词项。Settings 回归通过原生坐标点击、前台与控制中心遮挡检查及锁屏拒绝。隔离客体锁屏、熄屏后正常关机，VM 进程退出码为 0，磁盘、NVRAM 和 SEPStorage 均无打开句柄。见 `brand-candidate.json`、`final-controls.log`、`shutdown.json`、`handles-final.txt`。

## 2026-12-05 AutoPhone 标题日常回归与 D0 采集入口

AutoPhone 分支 `feat/duo-lock-state` 的本地提交为 `ef1bd784d`。从该工作树直接执行 `apps.food_ordering_v2.duo_home`，输入为隔离 Rig 环境、预期 UDID 和新证据目录。入口读取该目标的已验证安装收据，比对包库 IPA 与已装应用的构建标记，持有设备锁并冷启动到首页。此次使用隔离 Duo `0000FE01-C5A51D613717F61A` 和安全区修复构建 `bld-5ac9d30f952683c9411863018829369df9279ecb74dbffdcd763f2ce153bdb08`。宿主主工作树证据目录为 `.build/duo-home-entry/`。

### R4 标题命中

新增 `tests/test_duo_home.py`，宿主用例进入日常 unit 门禁，整机用例进入 pytest 的 live_device 层。它们独立于历史 R4 录制。宿主覆盖主标题误命中、命中其他 PID、派发前前台 PID 变化、锁屏、遮挡及边界变化；这些失败路径均验证点击派发数为零。点餐与通用 AX、D0 范围相关的宿主定向测试共 49 项通过，改动的 Python 文件通过 Ruff。

整机命令 `python -m pytest -q -s tests/test_duo_home.py -m live_device` 返回 1 项通过。PID 530 上，首页主标题中心 (201, 104) pt 的 AX 命中为 `home.hero.headline`，触发标题检查拒绝。随后按 `home.brand.wordmark` 取中心 (81, 61) pt，核对前台 PID、命中标签、角色、边界及可点击性后派发点击。点击后同一 PID 的原生截图命中冻结首页签名的全部五个词项。独立运行 `title` 入口在 PID 483 得到相同结果。见 `title-live.log`、`title/result.json`、`title/home.png`。

### D0 仓库入口

设置隔离设备的 `VM_DIR`、`AUTOPHONE_VPHONE_PROTOCOL=upstream_v1`、Rig 状态及项目包库后运行：

```sh
python -m apps.food_ordering_v2.duo_home capture --udid "$DUO_UDID" --out "$RUN_DIR/d0"
```

两次独立冷启采集分别在 PID 563、568 完成。每份快照均含 StateSpec 的全部 25 个元素，配送位置、菜品标题和主操作按钮通过 AX 交叉核对。取证前后面板读数相同，逻辑尺寸为 466×678 pt，缩放 3 倍，两份 sRGB 无损 PNG 均为 1398×2034。逐文件复算 SHA-256 均为 `fe6192ac01775e2a914dc8d48d1c11975ed6191de11b67e3bb77e82ade857c1f`，与各自快照及面板收据一致。每次采集窗口的前后状态指纹相同。原件为 `d0-first/actual/` 和 `d0-second/actual/`。正式像素比较仍缺独立的 Duo 外屏参考图。

收尾另在 Settings 使用真实控制中心遮挡复核前台命中拒绝；恢复后检查原生坐标点击，锁屏时请求被拒。隔离机在锁屏、熄屏后关机，VM 进程退出码为 0，Disk.img、nvram.bin 与 SEPStorage 均无打开句柄。见 `final-controls.log`、`shutdown.json` 与 `handles.txt`。

## Duo 外屏首页布局基线 v1

用户确认以本轮 `d0-first/actual/actual-full.png` 作为后续布局回归基线。AutoPhone `feat/duo-lock-state` 提交 `5d09ee9c9` 将未裁剪、未重编码的原图与 ExpectedSnapshot 存于 `apps/food_ordering_v2/baselines/duo-outer-home-v1/`。状态为 `home.default.fixture-v1`，尺寸 1398×2034，原图 SHA-256 为 `fe6192ac01775e2a914dc8d48d1c11975ed6191de11b67e3bb77e82ade857c1f`。

排除区使用原图像素坐标，原点在左上，右、下边界不包含在内。时钟区域为 [1176, 1332) × [255, 300)，充电状态区域为 [1188, 1320) × [318, 429)。其余 2,821,860 个像素逐一比较，颜色通道容差及允许变化像素比例均为零。应用内容与右侧安全区的分界位于 x=1146，整条分界线和两个排除区以外的右侧留白均参与比较。

对另一轮冷启动的 `d0-second/actual` 执行以下命令，返回 `passed`，变化像素为 0。报告位于宿主主工作树 `.build/duo-home-entry/baseline-confirmation/finding-set.json`。四组对照测试中，同时修改时钟和充电读数范围内的像素通过；修改内容边界两侧、指示器旁的安全区或主操作按钮像素均失败。与点餐首页宿主测试合计 16 项通过。本次复验使用已保存的整机快照。

```sh
python -m autophone.cli ui-verification compare \
  apps/food_ordering_v2/baselines/duo-outer-home-v1 "$RUN_DIR/d0/actual" \
  --out "$RUN_DIR/comparison"
```

## Duo 外屏首页日常视觉回归

AutoPhone `feat/duo-lock-state` 提交 `461fe69ec` 将已冻结的 v1 基线接入 `duo_home capture`。每次冷启动重新采集 D0、核对前台 PID 和面板后，入口使用同一轮的 ActualSnapshot 执行比较。退出前写入 `result.json` 和 `comparison/finding-set.json`；像素差异还生成 `comparison/a-diff/render-diff.png`，命令以状态码 1 退出。原有像素容差与两个动态读数排除区沿用冻结配置。

使用已配置的隔离 Rig，运行 `python -m pytest -q -s tests/test_duo_home.py -m live_device`。首页标题和 D0 自动比较均通过，2 项共用时 27.39 秒。受测构建为 `bld-5ac9d30f952683c9411863018829369df9279ecb74dbffdcd763f2ce153bdb08`。D0 在 PID 448 下取得 25 个元素、3 个 AX 锚点和 1398×2034 原生截图。PNG SHA-256 为 `9ba0faaabd3245d821db6c92ae31697378d448645878be7c4712e6d9a119a782`，2,821,860 个受检像素差异为 0。pytest 将本轮证据保存到 Rig 状态目录 `runs/duo-home/b9cc8210f63c41cfb30038de1d73cf79/`，供测试退出后复查。

负对照仅在独立进程中选用临时参考副本，将右侧安全区 (1350, 380) px 的一个像素反色。再次冷启采集（PID 485），同一入口返回 1，报告显示 1 个变化像素。复核保留的 1398×2034 差异图，仅该坐标有差异。负对照产物位于宿主主工作树 `.build/duo-daily-compare/negative-capture/`，含原始截图、摘要、完整报告及差异图。正式基线 PNG 摘要仍为 `fe6192ac01775e2a914dc8d48d1c11975ed6191de11b67e3bb77e82ade857c1f`。本轮宿主相关单元测试 16 项通过，改动的 Python 文件通过 Ruff。

Settings 整机复核通过遮挡拒绝、原生坐标点击和锁屏拒绝。隔离机锁屏、熄屏后正常关机，VM 进程退出码为 0；Disk.img、nvram.bin 和 SEPStorage 均无打开句柄。见 `.build/duo-daily-compare/` 中的 `daily.log`、`controls.log`、`shutdown.json` 和 `handles.txt`。

## 2026-12-06 通用 POSIX `shell.exec` 与完整 Rig、双屏整机验收

提交 `908f543b` 将 `2.19.0-ap.1`（`0a25a3e7`）的通用 POSIX `shell.exec` / `shell.cancel`、客体连接关闭取消钩子、宿主并发连接限制与 `ClientState` 断连取消转发及 `capabilities` `shell` 能力区分移植到 Duo 分支，同时保留 Duo 无 1 MiB 写截断的大响应路径和无 bootstrap 场景的 `GuestAutoPhoneShell` 原生白名单操作。

### 受测构建与隔离环境

- **Bundle**：`VPhone.bundle` Debug 构建（`VPhoneBuildHash=908f543b`，`ValidateBundle.sh` 与 `codesign --verify --deep --strict` 通过），安装至 Launchpad 为 `2.19.0-local.7066b7f9`（保留原默认 Bundle 未变）；`vphone-cli` CDHash `6752bc148bbd9db2d846bfe452daf210c94c576c`，`vphone-vm` CDHash `9871238b33bf14c41e4e0f55a0729f524d5aa6c4`，客体 `vphoned` SHA-256 `10557c500a58721b6b42d6054cda56a1584ecb2eed7105e10ec1421060a44e31`。
- **隔离 Duo**：在 `/Users/kolar/github/vphone-cli/.build/duo-rig-20261206` 使用缓存 IPSW（`iPhone19,4` iOS `27.1.0` `24A94425` + `cloudOS 26.4` `23E5207q`）恢复 `duo-overall-20261116`（`standard` 预设、`--no-template`，11/11 全步通过，UDID `0000FE01-2A622E66063EE50D`）。证据目录位于正式 Duo 工作树 `.build/duo-rig-acceptance-20261206/`。

### 分阶段实机结果

| 阶段 | 启动会话 UUID | 验证项与实机结果 | 证据文件 |
| --- | --- | --- | --- |
| 纯净无 bootstrap + 同启双屏原图 | `F3A6EA41-4F0A-4A75-93CC-D6D16109F4CE` | `capabilities` 返回 `commands.shell=true`、`shell.available=false`（仅 `autophone_shell_operations_v1`）；原生 `id -u` 与 `ps -A -o pid=,comm=` 返回统一 8 字段 Schema，任意命令与 `cwd` 返回 `unavailable`。同启采集无损外屏 `1398×2034`（`display_id=1`, `2,886,336` 字节, SHA-256 `ce4690ffc1127cf6393524357eecb38f7de0c49095b1672f4859f61ae65c6515`）与无损内屏 `2007×2853`（`display_id=7`, `5,211,859` 字节, SHA-256 `294b5296f7f062945bfae569f18386a08822b426a111e2bb81bc453e8a029db6`）。`followup-orientation.mjs` 8/8 通过（`inner-0/90/180` 1.1–1.2 MiB PNG 经 `vphone.sock` Base64 返回无截断）。 | `pure-capabilities.json`、`outer-raw.png`、`inner-raw.png`、`followup-orientation-r2/results.json` |
| rootless POSIX + `upstream_compat.py` | `5BFF2EF3-E08D-457E-BAA3-6578B5D98D50` | 安装 rootless Irisin 及 `dpkg`/`dash`/`coreutils`/`grep` 后，`capabilities` 实时切换为 `shell.available=true`（含 `shell_exec`）。实测 `cwd=/var/jb/tmp` 返回 `/private/var/jb/tmp`、`cwd=/dev/null` 返回 `shell.exec: Not a directory`（实机确认 `vphoned_shell_exec.c` `addchdir_np` 绑定）、200 ms 超时返回 `exit_code=137, timed_out=true`。运行 `tools.phase1.upstream_compat` 全部通过（`"accepted": true`），覆盖 2 MiB 文件传输、64 KiB 输出截断、断连进程组清理（`cleaned_pids=[424, 423]`）与并发探针（`0.318s`）。 | `post-sh-capabilities.json`、`live-shell-cwd-ok.json`、`live-shell-enotdir.json`、`upstream-compat-out/result.json` |
| 完整 Rig 首次准备 + 端点复用 | `177132AA-CF6E-4C78-8854-2020B3F905BA` | 配置 `127.0.0.1:22245→22` 与 `127.0.0.1:37045→27042` 转发，经用户授权推送并逐字节核验 8 份规范 Dropbear/Frida 负载。首次 `bring_up` 返回 `endpoints.action="prepared"`、`accepted=true`、`ssh="SSH-2.0-dropbear_2020.81"`、`frida_udid="0000FE01-2A622E66063EE50D"`（`crypto_selftest` 全部通过）。同会话二次 `bring_up` 返回 `endpoints.action="kept"` 并复验 SSH/Frida 握手，Frida 远程枚举 227 个进程含 `vphoned` 与 `SpringBoard`。 | `rig-bringup-first.json`、`rig-bringup-second.json`、`rig/runtime/endpoints/177132AA-…/receipt.json` |

### 收尾确认

隔离机已干净停机，`lsof +D` 为 `0`，`127.0.0.1:22245` / `37045` 监听数为 `0`，`vsock_health` 守护进程已停止，临时 VM 目录 `/Users/kolar/github/vphone-cli/.build/duo-rig-20261206` 与临时负载副本已删除。
