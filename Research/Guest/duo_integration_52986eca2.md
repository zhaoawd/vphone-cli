# 1221 分支合入 3.4.5 及上游更新

本轮从 `duo-integration-20261221` 的 `454cfc6e2` 合入 `origin/main` 的 `52986eca2`。共同祖先为上次合入的 `976138905`，本地 `main` 同步快进 32 个提交（含 14 个合并提交）。上游共修改 100 个文件，其中 15 个文件与本分支改动重叠，3 个文件发生冲突。Bundle 版本从 3.4.1（83）更新为 3.4.5（87），Launchpad 营销版本同步为 3.4.5，helper 版本保持 23。

## 实现差异与采纳建议

| 对象 | 差异与原因 | 采纳结果 |
| --- | --- | --- |
| 分离启动提示与参数转义（#1340） | 上游合入了从 1221 拆出的 `vm launch --detach` 停止提示与库路径标准化修复，使用 `libraryArguments` 与收紧无引号字符集的 `shellWord`。1221 原先单独维护 `VPhoneShellCommand.swift`，并在 `runDetached` 中执行主机资源限额预检。 | 采用上游 `libraryArguments` 与 `shellWord`，移除已被替代的 `VPhoneShellCommand.swift`，保留 `checkHostLimits(for:)`。`run-detach-stop-hint-tests.zsh` 采用上游真实 CLI 跨目录重放测试，并显式将 `VPHONE_MAX_*` 置零以隔离外部限额环境变量。 |
| 运行时网络模式切换（#1336） | 上游支持运行中在 `nat`、`tunnel` 与 `none` 间切换网络模式，动态替换 VirtIO-net 后端描述符、更新来宾网络策略与端口转发并刷新窗口副标题。1221 在应用委托与自动化服务中维护双屏截图、系统位置控制与主机配额生命周期。 | 完整采用上游运行时网络模式切换、暂停状态延迟下发网络策略及代理配置清理确认；保留 1221 的自动化命令集、位置源重连和退出配额释放。 |
| 主机着色器缓存与刷新率（#1339、#1345、#1346） | 上游合入后端刷新率传递测试（#1339，对应本分支 `454cfc6e2`），将主机着色器缓存路径接入 `PGDeviceDescriptor`，在本地磁盘退出时先于主线程销毁后端以刷写 GPU 任务缓存，并在 DFU 模式省略缓存路径。 | 采用上游会话参数、主线程销毁顺序与锁保护的 `finishShaderCache(releaseLock:)`；`BackendBootArgumentsTests` 采用上游超集用例，同时覆盖启动参数、60/120 Hz 刷新率及着色器缓存路径。 |
| 来宾代理与相机时间轴（#1335、#1338、#1347） | 上游为 `vphoned` 补充 iOS 27.3 所需的 `system-job-bootstrap` 权限，将初始软件包安装源收敛为核心引导源与 OwnGoal 源，并为 `CamFix` 数据输出帧改用主机时钟时间轴。1221 在 `CamFix` 中维护帧序号、`presentation_id` 回执与二维码识别输出。 | 全部采用上游改动。`cfx_delivery_timing_locked` 仅用于 `cfx_build_oriented_cmsb` 的数据输出时间轴，与 1221 的双路回执和二维码元数据路径互不影响。 |
| CSSC 缺页防护与 Launchpad 自更新（#1334、#1341、#1342、#1337、#1344、#1348） | 上游为内核态 TPRO 指令读取补充页面回收后的异常回退，并为公证版 Launchpad 增加手动检查与替换自更新流程，版本推进至 3.4.5。 | 直接采用上游虚拟化修复、Launchpad 自更新实现、四语文档和版本号，保留 `VPHONE_SDK_HAS_HOST_TLBI` 条件编译与 `VPhoneRemoveFile` 兼容层。 |

## 回馈上游状态与建议

- **已合入上游：** 分离启动停止提示与路径转义（#1340）、后端刷新率传递测试（#1339）已进入 `main`，本分支已切换至上游实现，无需继续维护本地副本。
- **待评估独立回馈项：** 前台应用查询优先保留可信直接 PID、watchOS 无补丁计划时的刷新率测试说明、默认关闭的主机并发与内存限额（`VPhoneHostLimits`）仍可按需独立拆出评审。
- **保留在 1221 分支：** AutoPhone 专用接口、Duo 静态内外屏选项、相机双路呈现回执与旧安装记录兼容迁移继续留在本分支。

## 合并检查与验证

静态对照覆盖全部 100 个上游修改文件：85 个无重叠文件与 `52986eca2` 逐字节一致；12 个自动合并文件相对 `454cfc6e2` 的改动与上游相对 `976138905` 的改动具有一致的零上下文稳定 patch ID；3 个冲突文件及移除的 `VPhoneShellCommand.swift` 均已逐行核对。

| 验证对象 | 结果 |
| --- | --- |
| Debug 构建与签名 | `VPhone.bundle`（3.4.5 / 87）构建、`Build/ValidateBundle.sh` 准入校验及 `codesign --verify --deep --strict` 通过。 |
| 虚拟化与后端测试 | `CsscTests`、本机 Metal `GpuTaskTests`、`SnapshotTests`（含 `test_pci_net_set_fd_runtime_swap`）、`TLBIStubTests` 及 `BackendBootArgumentsTests`（4 项）全部通过。 |
| 来宾代理与组件测试 | `VPhoneDaemon` 逻辑测试（4588 项）、`VCamDataPlaneTests`（133 项）、`VCamCopyReceiptTests`、`CamFixMetadataOutputTests`（24 项）全部通过。 |
| 界面、CLI 与核心库测试 | 五语虚拟机菜单测试、Launchpad 五语 30 个表单高度测试（含自更新表单）、分离启动停止提示重放测试、双屏自动化截图与输入绑定测试全部通过；`VPhoneCoreKitTests` 100 个套件 1232/1233 项通过（含网络模式、端口转发、着色器缓存与主机限额；仅 1 项依赖 `/dev/rdisk*` 权限的 `fsck_apfs` 用例在非 root 下报 `Operation not permitted`）。 |
