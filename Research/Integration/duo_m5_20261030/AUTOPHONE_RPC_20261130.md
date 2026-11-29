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
| IPA 完整安装 | `autophone/packages/store.py` 调用 `autophone/device/upstream_install.py` 和 `springboard_residue.py` 独立检查 SpringBoard 残留。暂存准备和清理可以独立通过。完整安装仍需取得这项前置检查的实际结果。 |
| 辅助功能、锁屏状态、卸载 | `autophone/device/guest_ax_probe.py`、`lock_state_helper.py`、`app_uninstall_helper.py` 有校验并运行客户端提供的客体程序的流程。该部分尚未适配，已有 Duo 同类接口的行为也未在这些调用方验收。 |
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
