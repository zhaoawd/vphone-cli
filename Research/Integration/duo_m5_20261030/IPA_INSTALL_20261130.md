# AutoPhone 在正式 Duo 上安装 IPA

正式 Duo 分支为 `duo-integration-20261030`。AutoPhone 客户端改动位于本地分支 `codex/duo-ipa-install-preflight`，提交 `6a7a2741a`，基线为 `9c39f34f9`。两个项目的安装契约回归已通过。正式 Duo 实现提交为 `2ba018bf`。隔离 Duo 客体已完成实际 IPA 的暂存、安装、注册回读和清理。

## 安装前检查

AutoPhone 的包安装入口 `packages/store.py::install_package` 与 UI 评测安装入口 `ui_verification_eval_target_live.py::_install_ipa_with_immutable_host_snapshot` 均在写入客体前检查 SpringBoard。原包安装路径依次读取进程身份、运行诊断程序的阳性对照、核对完整区域报告，再读一次进程身份。原客户端会解析逐区记录。其残留判据为出现任意一个 `Tag 255` 区域。

正式 Duo 增加无参数只读 RPC `apps.install_preflight`。客体核对阳性对照、报告结束标记、区域行数和每行格式。检查前后的 SpringBoard 必须具有相同 PID 和启动时间，启动时间精确到微秒。接口返回两次进程身份、计数和判定。AutoPhone 从选定套接字读取宿主和客体能力，核对这些字段后才接受 `clean`。检出残留、缺失阳性对照、进程变化、报告不完整或接口不可用都会在暂存前拒绝安装。已连接且未声明新能力的旧组合继续使用其原检查。[客体实现](../../../VPhoneDaemon/Daemon/GuestInstallPreflight.swift)

客体依赖 AutoPhone 已部署的 `/var/jb/usr/local/bin/autophone-proc-regions`。本次固定的归档产物为 50,784 字节，SHA-256 为 `f0c4402ae9db6f4cb457b2736d162932ba6c0eb6d4660054c60ce4a14d818d3a`。其文件摘要与客户端仓库 `evidence/outputs/autophone-upstream-deployment-20261031/apply-r1/result.json` 和 `apply-r2/result.json` 一致。客体会在运行前验证文件摘要和进程代码签名标识。客体缺少该版本会返回不可用。冷启动后的隔离客体已通过该诊断程序的阳性对照。[诊断调用](../../../VPhoneDaemon/Daemon/GuestAPI+InstallPreflight.swift)

## 构建与验证结果

使用 `food-ordering-v5-full-visual-release.ipa`，应用标识为 `com.autophone.foodorderingdemo.v2`，版本为 `1.0.0 (1)`。文件为 9,957,545 字节，SHA-256 为 `6279b1c468aed04b108c4e4fb9b705b4f8d76d9ddb1b6fa1377c3be7ff0d42e3`。已核对原构建回执和 ZIP 完整性。用原回执的源树摘要执行 `app package add food_ordering_v2`，隔离包仓库登记为槽位 `001`、构建 `bld-fe1d360f918af4596d6c3d4fa37cfc47fd9665b98306338710662dd44ac45d9d`。

| 验证对象 | 执行与结果 |
| --- | --- |
| 正式 Duo 构建 | `xcodebuild -workspace VPhone.xcworkspace -scheme VPhone -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/local-host build` 成功。产物版本为 2.18.0，`codesign --verify --deep --strict` 通过。 |
| 客体逻辑和宿主协议 | `VPhoneDaemon/Tests/run-autophone-shell-tests.zsh` 通过，覆盖阳性对照、完整性、残留、进程变化、七种签名准入结果及安装器成功、失败和清理失败。RPC 目录检查覆盖 212 个方法。安装及预检返回值检查、38 项 RPC 兼容回归、宿主能力和 visionOS 平台回归通过。 |
| AutoPhone 客户端 | 针对包管理、注册回读、UI 安装前检查和 StageGuard 的 11 个 pytest 模块共 432 项通过。新增回归覆盖跨页应用列表、重复注册、失效游标、旧客体回退，以及清理失败时拒绝写成功回执。 |
| 实际 IPA 和本地 Unix 套接字 | 在 `tests/test_duo_ipa_install_flow.py` 中，真实 CLI 登记上述 IPA 并按相同构建 ID 执行安装。测试端核对 `incoming` 和 `staging` 两份文件的摘要，从 IPA 读取实际 `Info.plist`，模拟安装器和 LaunchServices。客户端完成两次注册查询和一次 `Info.plist` 回读。两份暂存文件均已移除。另三个用例验证残留、检查不完整和清理失败。 |
| 首次整机尝试 | 八个本地隔离 Duo 副本的套接字均拒绝连接。对 `duo-panel-geometry-20261119` 运行正式 Bundle 的 `vm launch --headless`，宿主 AMFI 拒绝该 `vphone-vm`，CDHash 为 `7e70d673a09992a675f00954564409edb7020462`。实际 `app package install` 使用同一构建 ID 和该副本的套接字，返回 `springboard_residue_check_failed: ConnectionRefusedError: [Errno 61] Connection refused`。客体写入尚未开始，隔离包仓库中没有目标安装回执。 |

两份暂存文件各有独立的清理责任。客户端移除本次上传的 `incoming` 文件。客体安装器移除交给它的 `staging` 副本及可选证书。两处清理失败均向调用方报告。确认提交后遇到安装超时，客户端不重发安装请求。[客体清理和错误处理](../../../VPhoneDaemon/Daemon/GuestInstallInputs.swift)

## 验证范围

2026-11-30 08:25 在隔离副本 `duo-panel-geometry-20261119` 上执行下列命令。套接字为 `/Users/kolar/github/vphone-cli/.build/duo-ipa-accept/duo-panel-geometry-20261119/vphone.sock`。实测 UDID 为 `0000FE01-C5A51D613717F61A`，运行中的 daemon SHA-256 为 `a75c1dfeafb97f475fe6b35f1646b42f16f4dbe8c21ef0350bbd8ebd66009f24`。

```sh
autophone app package install food_ordering_v2 --slot 001 --build-id bld-fe1d360f918af4596d6c3d4fa37cfc47fd9665b98306338710662dd44ac45d9d --device duo-panel-geometry-20261119
```

| 阶段 | 客体实测结果 |
| --- | --- |
| 安装前检查 | 本次安装回执记录 `clean`。阳性对照通过，目标报告完整，共 956 个区域，`tag255_count=0`。两次读取 SpringBoard 的 PID 均为 37，启动时间均为 `1795998188.868188`。 |
| 暂存 | 安装器接收请求前，分别从客体的 `incoming` 和 `staging` 回传本次 IPA。两份文件均为 9,957,545 字节，SHA-256 均与原包一致。 |
| 安装和注册 | `apps.install` 返回 `registration=user`、`upgraded=false`。前后两次 LaunchServices 查询得到同一应用路径。中间从该路径读取的 `Info.plist` 确认应用为 `com.autophone.foodorderingdemo.v2`，版本为 `1.0.0 (1)`。目标回执为 `verified=true`，构建 ID 与请求一致。 |
| 清理 | 安装后分别列出两个客体暂存目录，均为 0 项。 |

整机验证覆盖 AutoPhone 包管理安装入口。UI 评测入口本次只验证了安装前检查。正式工作树的 `.build/duo-ipa-install-20261130/` 中，`live-identity.json` 记录客体身份，`live-install-receipt.json` 保存 CLI 成功回执，`live-install-events.jsonl` 保存两次摘要核对、注册和清理结果。

正式工作树的 `.build/duo-ipa-install-20261130/` 保存了 `ipa-add.json`、`ipa-wire.xml`、`client-tests.log`、`guest-tests.log`、`release-final.log`、`vm-launch.log` 和 `target-install.log`。客户端仓库对本次提交选择了全量合入 CI。本次执行的是受影响回归，客户端分支仍为本地提交。
