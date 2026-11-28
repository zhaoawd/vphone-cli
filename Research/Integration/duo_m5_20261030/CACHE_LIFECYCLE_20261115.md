# DSC 映射和缓存 worker 集成，2026-11-14–15

集成与本地验收完成。起点为 `03813395`，集成目标固定为本地 `origin/main` 的 `13169405`，未推送或发布。29 项固件测试、15 项 C 检查、完整 Bundle 构建及严格签名通过。新隔离副本已恢复原 daemon 和标记，第二次冷启动核对后正常关机。

## 来源与范围

| 来源 | 最终提交 | 内容 |
| --- | --- | --- |
| [#853](https://github.com/Lakr233/vphone-cli/pull/853) | `2fdcf16c` | 每个镜像规划后清理 mappedChunks；Linux 并发上限 4，macOS 保留原 CPU 上限 |
| [#897](https://github.com/Lakr233/vphone-cli/pull/897) | `aa3d1ed9` | 符号导出查询和 guest volume 操作范围使用 autoreleasepool |
| [#865](https://github.com/Lakr233/vphone-cli/pull/865) | `ea5990ec` | 按已打开缓存与执行路径的设备号／inode 判断路径别名，验证 pending 标记与镜像后确认 |

读取了 PR 正文及本地最终合并差异。#865 的最终版本没有扩大到任意早期启动标记修复；历史 pending-marker 故障的全部原因没有由该 PR 确认。本轮也不将先前缓存路径实际是目录的问题归因于路径别名。

使用 `Skills/authoring-patch-sets/SKILL.md` 核对声明与撤销要求。本轮没有新增 patch、preset 或替换指令；必须保留 Duo `31933ff2` 的 X1 撤销归属行为，并更新补丁对照记录。

## 已有验证

证据目录：`.build/cache-lifecycle-20261114/`。

- 新增 macOS 自身 VM region 观测，同时保留 Linux `/proc/self/maps` 观测。合成缓存的每镜像范围在成功与抛错后均复现残留映射，日志 `mapping-before.log`。基线只增加透传 scope 入口以编译测试，未执行任何清理；最终实现已替换为上游 defer 清理。
- 真实只读 DSC 为 `.build/duo-next/gles-cache-24A94425/`。导出符号查询完成并释放 resolver 后，旧实现仍持有映射；`resolver-before-suite.log` 共记录三个失败断言。测试环境需使用 `TEST_RUNNER_VPHONE_DSC_LIFETIME_REFERENCE` 传入 Xcode 测试进程。
- 修复后，映射、实际符号查询、X1 bootstrap、普通 undo 及过时实现判定共 18 项通过：`mapping-after.log`。
- 独立补跑实际名称 `DyldSharedCacheUndoWordsTests`，11 项通过，包括同页其他补丁归属保持和已有 X1 sidecar 修复：`undo-words-after.log`。前一条命令中的 `DyldSharedCacheWordUndoTests` 名称不匹配，未计为该组执行证据。
- 上游身份 helper 12/12 通过。提取生产确认函数的额外 fixture 在旧函数失败 2/3，修复后 3/3 通过；检查路径别名、不同 inode 和符号链接 pending 标记。fixture 只将 UID 谓词改为测试文件所有者，真实 mode/type/no-follow 操作保留；生产 UID 0 要求未放宽。日志 `identity-helper.log`、`confirmation-before.log`、`confirmation-after.log`。
- 完整 Bundle 构建、构建内 admission、深度严格签名通过。候选 daemon SHA-256 为 `8572e0f9c69bc319d85d1d59c1d441dd2d2c4dc41d68ed675dec47d7df9e63ab`。

## 真实 DSC 副本比较

证据目录：`.build/cache-lifecycle-20261114/cache-compare.RCooFNnB/`。将参考缓存 APFS 克隆为两份，分别运行旧、新 CLI 的 X1 bootstrap dry-run 和 undo words 归一化。

- 两份规划日志完全相同：38 个镜像、0 次重写、0 个未遍历候选。参考缓存已经过 X1 降级；本项不覆盖真实缓存的非零指令重写，非零写入由 X1 bootstrap 合成测试覆盖。
- 归一化后全部 82 项文件的旧、新 SHA-256 完全相同，缓存 chunk 未变，其他补丁的 22 条记录保持不变。日志记录 1 个旧 X1 page run 转为 24,834,393 条指令记录。
- 参考缓存全部 82 项摘要仍与比较前保存的清单一致。Duo `31933ff2` 的同页其他补丁归属保持逻辑未改动。

## 实际缓存 worker 验收与恢复

仅使用新身份隔离副本 `duo-cache-worker-20261114`。原验收副本 `duo-rpc-accept-205443` 本轮未启动。宿主程序使用既有已准入的基线 `vphone-vm`，guest 库使用原版本。启动参数 `--vphoned-bin` 指向不存在的专用路径，禁用宿主 daemon 自动更新，避免其覆盖冷启动结果；未修改宿主 AMFI。

| 阶段 | 证据目录后缀 | launchd start_time | 结果 |
| --- | --- | --- | --- |
| 更新 | `worker-install.nhq11PUk` | `1794676822.028108` | 原 worker 经 `agent.apply_update` 替换为候选；确认标记为候选 SHA-256，pending 不存在 |
| 冷启动 | `worker-cold.P4ebb7Yl` | `1794676890.022307` | worker 119 为候选；确认标记保持候选 SHA-256，pending 不存在 |
| 恢复 | `worker-rollback.CzUw7XvF` | `1794676979.054051` | 原 daemon 和原标记恢复 |
| 恢复后冷启动 | `worker-restored.5XmzPYqE` | `1794677086.018145` | worker 116 为原 daemon；标记与初始快照相同 |

四阶段均核对 21 项库不变、根文件系统只读，随后通过 RPC 正常关机，状态文件无打开句柄。最终另行用 `lsof` 核对原副本和测试副本的 `Disk.img`、`nvram.bin`、`SEPStorage`，均无打开句柄。原 daemon SHA-256 为 `446925b66b983e6395bc2c6715885f1eae1d1836cee014a3df136f468540419b`。

冷启动进程清单中，worker 119 和 proxy 67 的可执行路径均报告为 `/private/var/root/Library/Caches/vphoned`；配置缓存路径为 `/var/root/Library/Caches/vphoned`。这是进程接口报告的路径，不将其等同于未经单独记录的 `_NSGetExecutablePath` 返回值。路径别名对确认函数的影响另有旧实现失败、修复后通过的 fixture 证据。

## 回归入口

身份 helper 与生产确认函数：

```zsh
zsh VPhoneDaemon/Tests/run-cached-binary-identity-tests.sh
zsh VPhoneDaemon/Tests/run-cached-binary-confirmation-tests.sh
```

映射、符号与撤销回归（本地真实 DSC 路径需存在；CI 未设置该变量时跳过真实 DSC 项）：

```zsh
TEST_RUNNER_VPHONE_DSC_LIFETIME_REFERENCE="$PWD/.build/duo-next/gles-cache-24A94425" \
xcodebuild -workspace VPhone.xcworkspace -scheme FirmwarePatcherTests \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/duo-sync-20261113/XcodeBundle \
  -disableAutomaticPackageResolution -parallel-testing-enabled NO -jobs 4 test \
  -only-testing:FirmwarePatcherTests/DyldSharedCacheMappingLifetimeTests \
  -only-testing:FirmwarePatcherTests/DyldSharedCacheArm64eX1BootstrapTests \
  -only-testing:FirmwarePatcherTests/DyldSharedCacheUndoLogTests \
  -only-testing:FirmwarePatcherTests/DyldSharedCacheUndoWordsTests \
  -only-testing:FirmwarePatcherTests/DyldSharedCacheOutdatedImplementationTests
```

正式保存入口位于同目录 `Regression/`：`dsc-lifecycle-compare.zsh`、`cache-worker-runtime.zsh`、`cache-worker-check.mjs`。更新、冷启动与恢复使用 `.build` 中的工作驱动；恢复后冷启动实际使用正式入口。VM 驱动固定测试副本、候选和基线摘要；依次接受 `install`、`cold`、`rollback`、`restored`，每轮均正常关机，原标记快照重复执行时不覆盖。运行前须保留当前明确对象与动作的授权。大体积证据和候选保留在 `.build`，不随源码提交。

CI 已加入 5 个准确名称的固件测试 suite 和两项 C 测试入口。完整 Bundle 日志为 `bundle-build.log`，严格签名日志为 `bundle-signature.log`。

本轮未执行实际 CFW 安装／System 卸载，也未运行 Linux 的 FUSE/SSHFS 及并发上限验收。新构建宿主 VM 程序未另行准入运行；实际 VM 验收使用已准入宿主程序和新 daemon。上述上游其他设备实测不计为本地结果。

### OrbStack 的 Linux SSHFS 验收

2026-11-26 启动已有 OrbStack。引擎没有已登记的用户 Linux 发行版，测试使用已有 arm64 Debian 12 容器镜像 `pgvector/pgvector:pg17`（本机镜像 ID 前缀 `494dff7e67e7`）。测试依赖来自 Debian 软件包，包括 sshfs、openssh-server、gcc 和 libc6-dev。软件包预先下载到工作树缓存，实际挂载测试在断网临时容器中运行。容器只读挂入软件包目录及 C 夹具，使用自己的回环 SSH 服务、文件和临时密钥。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
zsh "$reg/test-sshfs-mapping-lifetime.zsh" orbstack pgvector/pgvector:pg17 .build/duo26/sshfs-check/packages
```

内核为 `7.2.12-orbstack-00394-gbecdd6130068`，15 个在线 CPU，SSHFS 3.7.3，FUSE 3.14.0。`findmnt` 确认为只读 `fuse.sshfs`。四个线程各自映射一份 4,096 字节文件，关闭文件描述符后逐字节核对内容。八轮中共读取 32 次，另做 16 次缺失文件读取并核对 ENOENT。每轮从 `/proc/self/maps` 读到同时存在的四个映射，释放后均为零。最后成功卸载并核对挂载点已消失。日志为 `.build/duo26/sshfs-check/verified.log`。

这些结果覆盖 SSHFS 上的并发映射和释放。测试线程数由夹具指定。生产缓存规划器的 Linux 调度分支尚缺运行时并发峰值证据。

### 2026-11-28 正式 Duo 的 Linux 调度器并发回归

正式分支基线为 `0dd361ac`。回归入口从该工作树逐字提取 `planImages`、`readBytes` 和 `withScopedMappedReads` 三个生产函数，并在 Linux 原生编译。镜像扫描回调改用合成文件读取：每个任务在只读 SSHFS 上读取独立文件并校验首字节，记录任务仍在执行时的重叠数，并从 `/proc/self/maps` 独立统计映射。首批任务在读取后短暂停留，以观测满负载。生产函数负责创建读取器、分配任务、保存结果和释放映射。

测试使用已有的 OrbStack Debian 12 arm64 镜像，网络关闭，SSH 服务仅监听容器回环。Swift 6.2.3 的 Linux 工具链经 Swift 6.x 发布签名验证后从工作树只读挂载。原三参数入口也已单独复跑，仍通过映射、失败读取与卸载检查。[Swift 官方 Debian 12 工具链与签名](https://www.swift.org/install/linux/debian/12/)

| 实验设置 | 任务数 | 每轮创建的读取器 | 任务重叠峰值 | 同时映射的文件峰值 |
| --- | ---: | ---: | ---: | ---: |
| Foundation 报告 15 个 CPU | 1 | 1 | 1 | 1 |
| 同上 | 2 | 2 | 2 | 2 |
| 同上，全部读取成功 | 13 | 4 | 4 | 4 |
| 同上，第 11 号任务映射后抛错 | 13 | 4 | 4 | 4 |
| 进程限定在 CPU 0、1，第 11 号任务映射后抛错 | 13 | 4 | 2 | 2 |

每行各运行三轮。15 轮共处理 126 个任务，六次注入的错误均保留在原任务的结果位置。每轮均核对任务恰好执行一次、结果顺序与输入一致、结束后残留映射为零，最终卸载成功。此次观测覆盖生产函数在 SSHFS 上的并发分配与读取生命周期。完整安装器、真实固件解码、网络请求数和远端 SFTP 句柄数均未测量。

限制进程 CPU 亲和性后，Foundation 仍报告 15。首次对照等待四个任务同时进入时超时。随后保留默认环境的峰值断言，对亲和性对照分别计数已创建的读取器和已进入的任务，三轮均观测到 4 个读取器、2 个同时映射。另一次只读检查将 cgroup 配额也限定为两个 CPU（`cpu.max` 为 `200000 100000`），Foundation 仍报告 15。生产代码按 Foundation 报告的 CPU 数计算读取器上限；本机没有覆盖 Foundation 自身报告少于四个 CPU 的分支。

在仓库根目录运行，下述路径指向该正式工作树缓存。第四个参数为已解包的 Debian ARM64 Swift 工具链，软件包目录在原离线依赖的基础上补充了 `libncurses6`。三参数用法只运行原 C 夹具。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
zsh "$reg/test-sshfs-mapping-lifetime.zsh" orbstack pgvector/pgvector:pg17 \
  .build/sshfs-scheduler/packages .build/sshfs-scheduler/swift-6.2.3
```

完整记录位于 `.build/sshfs-scheduler/` 下的 `observed.log`、`original-3-args.log` 和 `quota-visible.log`。首次亲和性对照保存在 `run2.log`。Swift 6.0.3 无法解析现有源码的尾逗号，编译记录保存在 `run1.log`。
