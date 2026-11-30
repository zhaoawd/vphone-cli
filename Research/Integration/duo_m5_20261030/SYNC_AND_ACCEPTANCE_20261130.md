# 正式 Duo 上游同步与分项验收

本次比较使用本地 `main` 的 2.19.0（`5dfd335a`），正式分支起点为 `8d699230`。两者有 68 个上游提交未建立 Git 祖先关系，其中 49 个为非合并提交。Duo 采用逐项移植，后续统计同步进度需要核对代码与实际验收范围。

## 上游差异

| 上游内容 | 正式 Duo 结果 |
| --- | --- |
| #972、#973、#982 | `ecc2bedf` 保持隧道网关连接直连，保留 Duo 的 `vm config --display`。`b02eda7f` 修正 CA 命令参数顺序、安装回执和断连错误。`3f14b21b` 修正网络摘要和 JSON 中的代理凭据脱敏，补入转发、证书域和日志路径回归。 |
| #983、#986 的通用构建修正 | `c2e90e22` 同步注释和夹具描述。`3d8072c2` 在从 `otool` 读取 SDK 版本时完整消费输出，避免生产者提前关闭管道。 |
| #947、#966、#975、#976、#977、#978、#985 及退出清理 | 分离启动、cloudOS 选择、Minimal 27 约束、daemon 唤醒、停机确认、分发、自动锁屏及套接字清理在正式基线已有移植。[各项提交与原验收范围](../../../TASKS.md#2026-11-30-分支归并) |
| 其他上游差异 | #980 属于 watchOS，#986 其余改动针对 visionOS 27。#955 涉及板级配置及开发模式，#957、#968 涉及内存诊断，#988 涉及 RootHide 签名。这些功能本次未合入。#948 的操作文档包含上述诊断命令，完整移植前应与 Duo 实际支持的命令核对。上游的发布版本及公证记录仍以对应上游产物为准，正式 Duo 产物版本为 2.18.0。 |

CoreKit 的 13 组测试首轮执行 251 项，有 1 项失败。停机检查用例期望由 XCTest 单独持有磁盘，实际还发现并发测试启动的模拟 VM 进程持有该文件。`6b272515` 将用例打开的文件描述符设为 `O_CLOEXEC`，相同断言复跑 **251/251**。客体证书库 159 项检查、RPC 返回结构 132 项测试均通过。正式 CLI 帮助显示 `vm ca install <pem-file> [<name>]`，并同时列出 `vm config --display` 与 `--intercept`。

## 构建和整机

正式工作树下的 `.build/duo-sync-219/` 保存命令日志和运行回执。首次构建将依赖目录指向另一个 DerivedData，打包许可清单时找不到 Dynamic。将锁定依赖克隆至新 DerivedData 的默认 `SourcePackages` 后，以下命令成功。Bundle 内记录的构建提交为 `6b272515`。

```sh
xcodebuild -workspace VPhone.xcworkspace -scheme VPhone -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/duo-sync-219/release -disableAutomaticPackageResolution -jobs 4 build
codesign --verify --deep --strict .build/duo-sync-219/release/Build/Products/Release/VPhone.bundle
```

| 验证对象 | 实测结果 |
| --- | --- |
| 新 Release 的宿主预检 | `vphone-cli host preflight` 退出 1，AMFI 拒绝 `vphone-vm`，CDHash 为 `a95be9563565fb114284a295d78d654ddec2b9b6`。该宿主二进制尚无整机结果。 |
| 已准入的正式 Release | 使用此前 IPA 验收的 `.build/local-host/Build/Products/Release/VPhone.bundle`，包内标识为 `74cf7f42-dirty`。运行中 daemon 的 SHA-256 为 `a75c1dfeafb97f475fe6b35f1646b42f16f4dbe8c21ef0350bbd8ebd66009f24`，与新 Release 的 daemon 一致。GUI 测试使用已停机 WDA 测试机的独立 APFS 克隆。 |
| WDA | `Regression/wda-hinge.zsh` 经 HTTP 取得 ready。在 120°、0°、180° 三次设定后，WDA 和 `display.orientation` 的首次回读均与请求角度相同。结果见 `wda.log` 及 `wda/`。 |
| 真实退出清理 | 无窗口 IPA 验收机和 GUI 克隆正常关机后，各自的 `vphone.sock` 均消失，三个状态文件均无打开句柄。GUI 启动进程退出码为 0。IPA 验收机随后恢复无窗口运行，回读锁屏、熄屏及安装前检查 `clean`。结果见 `live.log`、`restored-device.json` 和 `restored-ipa-preflight.json`。 |
| Spotlight | 正式探针在 VM 运行和退出两次均于发键前返回 `Desktop unavailable`。控制台锁屏标志为 1。解锁后使用同一已准入的正式 Bundle 复验。VM 窗口聚焦时未出现宿主搜索面板，切至宿主窗口及 VM 退出后两次均出现。测试前均确认搜索面板未打开。分项日志在正式工作树的 `.build/duo-gui-1130/spotlight-{running,exited}.log`。 |

## 折叠显示与独立环境

用正式工作树的 `Regression/test-f5-duo-merge-gate.zsh` 重放三次已知失败的冷启动录像。18 项中 9 项通过，九次 Safari 展开均检出主屏幕帧，校准和原失败断言全部通过。用 `Regression/f5-duo-merge-gate.mjs --diagnose-round` 单独复核 11 月 28 日名为 `watch-recording-cover28-early` 的录像，结果为 5/6。三次展开共扫描 464 帧，检出主屏幕 0 帧，阳性对照命中 23 帧。两组记录来自不同构建。

上述单轮录像的部署回执记录候选摘要 `b082e81a…`，但采集前后的客体库回执均为基线 `c651e052…`。无法用该轮录像判断提前取帧候选。该轮唯一失败是首次展开的 `orientation_changed_or_unverified`。这次展开有 77 条采样，第 50 条的 `degrees=null`，该笔请求耗时约 1489 ms。相邻两笔为 0°，目标合成方向为 `rot0`。Duo 从 SpringBoard 读取界面方向，另行读取的 `device_degrees=0` 表示设备姿态。此次界面方向不可用的原因未查明。

正式分支的 `Regression/f5-source-report.mjs` 现在为缺失界面方向的采样记录数组下标、发出和收到响应的时间及完整状态。用 `--require-native-continuity` 重放此次录像，六次开合的失败列表与原记录逐项相同，新字段定位到下标 49。证据在 `fold-source.json`。下节是宿主解锁后按候选摘要重新采集的结果。合入仍需同一候选在正常定位配置下三次冷启动、18/18 通过、九次 Safari 展开无主屏幕。

### 解锁后的冷启动复验

本轮使用独立 APFS 克隆和实际复制的候选 Bundle。宿主预检和严格签名校验通过，原 Bundle 的 FoldDisplay 仍为基线摘要。在准备启动中由 Bundle 同步候选库，回读匹配后正常关机。候选预期 SHA-256 为 `b082e81a8b03ccf5a5646756db44f4a3dab775e1290e3a448cce6d4d1e1b63c9`。录像验收增加 `--expected-fold-hash`，在分析画面前检查每一轮采集前后的客体回执。上述 11 月 28 日录像在采集前摘要检查处被拒绝。

首次新采集的 MOV 无法与折叠动作时间窗对齐。本机 Node 的 `process.hrtime.bigint()` 与 Swift 录像器的 `DispatchTime.now().uptimeNanoseconds` 相差约 552 秒。采样器原先将 Node 读数直接作为录像时钟原点。修改后通过本机管道对同一 Swift 时钟取样，用八次往返约束时钟差的区间，并于采集结束复核。该次未对齐的预采保存在 `.build/duo-gui-1130/fold/runs/watch-recording-candidate-1/`，未计入三轮验收。录像时间线及关联测试通过 24 项。验收工具修复为 `05eeeaff`。重新运行三轮已知闪帧录像的回归，仍为 9/18，九次展开均检出主屏幕。采集前和采集后摘要不匹配的两种回归也均按预期拒绝。

三次冷启动均核对 UDID、启动 UUID、daemon 和 21 项库清单。每轮客体根卷只读，无线服务已启用并运行，无显式覆盖，root 和 mobile 定位偏好均无 `GpsSimulatorTestMode`。协调器实测 18 次均为 `.continuousLive`，18 次面板交接全部确认。采样前后时钟差区间逐轮相交。

| 冷启动 | 严格通过 | Safari 展开扫描帧 | 主屏幕检出帧 | 主屏幕阳性对照命中帧 |
| --- | --- | --- | --- | --- |
| 1 | 6/6 | 434 | 0 | 14 |
| 2 | 6/6 | 434 | 0 | 12 |
| 3 | 4/6 | 455 | 0 | 12 |

九次展开均未检出主屏幕，严格连续性为 16/18。第三轮首次合盖有约 202 ms 的重复区间，没有完全落入该区间的目标外屏有效渲染采样。第三次展开有约 200 ms 和 373 ms 两个重复区间，分别有 0 和 1 个完全落入区间的目标内屏有效采样。两项均为 `source_update_unverified`，方向回读一致。现有采样不足以判定重复画面的原因。提前取帧候选未达到合入条件。

正式工作树 `.build/duo-gui-1130/fold/acceptance.json` 保存逐轮、逐动作和阳性对照结果，`runs/watch-recording-calibrated-{1,2,3}/round-1/` 保存 MOV、原始采样和分析报告。三轮均正常关机并释放状态文件。原 IPA 验收机已恢复无窗口运行，回读锁屏、熄屏及 `apps.install_preflight` 的 `clean` 判定。

在正式工作树中可用下列命令复核（zsh）。本轮返回码 1 对应上述两项未通过的断言。

```sh
reg=Research/Integration/duo_m5_20261030/Regression
rounds=(.build/duo-gui-1130/fold/runs/watch-recording-calibrated-{1,2,3}/round-1)
node "$reg/f5-duo-merge-gate.mjs" --expected-fold-hash b082e81a8b03ccf5a5646756db44f4a3dab775e1290e3a448cce6d4d1e1b63c9 "${rounds[@]}"
```

### 九次展开的页面计数与首次合盖的提交记录

按采集前后的 FoldDisplay 摘要和三个启动 UUID 重放上述录像。每次展开从请求前 250 ms 检查至原观察窗口结束。只比较相邻且两帧都能读出页面计数的录像样本。读帧器核对页面回执中的数字、Vision 识别结果和动画绿条的位置。九次展开共取 614 帧，其中 533 帧可读，另 81 帧的计数不确定。

| 冷启动、动作 | 相邻录像帧中的计数 | 原连续性检查 | 与客体日志的时间关系 |
| --- | --- | --- | --- |
| 第 1 轮第 2 次展开 | 193 → 192 | 通过 | 较小计数首帧在请求后 778 ms，落在持帧释放请求的校准时间范围 746–800 ms 内。 |
| 第 3 轮第 1 次展开 | 51 → 50 | 通过 | 较小计数首帧在请求后 765 ms，落在持帧释放请求的校准时间范围 742–797 ms 内。 |
| 第 3 轮第 3 次展开 | 342 → 341 | `source_update_unverified` | 较小计数首帧在请求后 1,013 ms。客体外屏原生截图也读到 341。 |

其余六次展开的可读相邻帧没有检出倒退。前两项中，时间范围相交，导致倒退的图层尚未确定。

第三轮第三次展开的外屏原生截图 `guest-13/14` 均为 342，`guest-15/16` 均为 341。这四次渲染前后均识别为 LCD。第一张内屏截图 `guest-17` 为 341，下一张为 346。第一个重复区间的 7 个录像帧均为 342，期间页面服务器收到计数 346。第二个重复区间的 11 帧均为 341，服务器收到 351 至 354。

按同一 SpringBoard 进程、持帧世代和客体单调时钟核对，`guest-14` 的 12×12 个 RGB 点与交接前的 `excluded_contexts` 提交逐点相同（IOSurface 29）。`guest-15/16` 的同一网格与交接后的 `display_clients` 提交逐点相同（IOSurface 32）。`guest-15` 渲染完成比首条 `inner_hold_page` 记录的起点早约 12 ms。可确认外屏在首次记录内屏持帧提交前已显示较旧的页面。144 个点无法唯一识别整幅图像。展开的单变量对照应优先比较交接后继续提交外屏客户端画面与保留最后一次外屏画面，分别检查计数倒退、停帧时长及主屏幕闪帧。

第三轮首次合盖的 202 ms 重复区间内有 7 个录像帧。三个完整落入该区间的 `lcd_excluding_hold` 提交来自 IOSurface 40、42、43，12×12 RGB 网格各不相同。没有完整落入该区间的目标外屏原生采样。合盖仍需在同一时间窗辨认最上层可见图像，单凭提交次数无法判断哪一帧呈现在外屏。

新回归重放归档。回归通过表示上述已知现象得到复现。三轮整机验收仍为 16/18。完整输出在正式工作树的 `.build/duo-gui-1130/fold/counter-replay/`。以下命令的最后一个参数须为新的输出目录。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
zsh "$reg/test-f5-calibrated-replay.zsh" .build/duo-gui-1130/fold .build/f5-counter-replay
```

### 展开交接后的外屏客户端提交对照

在停机的折叠验收机上创建独立 APFS 副本，给副本设置独立网卡地址。六次冷启动共用该副本，按 A、B、B、A、A、B 顺序运行，每轮在同一 Safari 动画页面交替展开、合盖各三次。归档源码重建的 FoldDisplay 与原候选逐字节相同（`b082e81a…`）。A、B 共用实验 FoldDisplay（SHA-256 `fd5858b4add9a7c3a67512388a248e05d00f30fed2c471e9a236dbf4ec7aad53`）和宿主程序。采集前后核对客体组件清单、只读根卷、无线服务及定位偏好。六个启动 UUID 各不相同。

面板归属转给内屏之后，若这一帧取自外屏 LCD 的 `display_clients` 且没有可提交的内屏帧，A 将外屏画面提交给持帧图层，B 保留上一画面。两组均执行原取帧、内容判断、内屏提交和释放检查。根据同一 SpringBoard 进程和持帧世代的客体日志，A 实际提交 21 次，B 跳过 25 次提交。两组每次展开都触发了各自的处理分支。其中早于第一条 `inner_hold_page` 记录的提交机会分别为 3 和 7 次。18 次合盖均未触发实验条件。18 次展开都确认了面板交接和 `.continuousLive`。

| 观测指标 | A 继续提交（9 次展开） | B 保留上一画面（9 次展开） |
| --- | ---: | ---: |
| 出现页面计数倒退的展开 | 3 | 3 |
| 观察窗口内可读计数帧 / 总帧数 | 491 / 550 | 468 / 547 |
| 两端计数均可读的相邻帧对 | 462 | 439 |
| 每次展开最长计数不变时长，中位数 / 最大值 | 567 / 863 ms | 467 / 733 ms |
| 每次展开最长 64×64 亮度采样不变时长，中位数 / 最大值 | 68 / 300 ms | 37 / 167 ms |
| 出现至少 150 ms 亮度采样不变的展开 | 4 | 1 |
| 主屏幕检出帧 / 扫描帧 | 0 / 1,336 | 0 / 1,325 |
| 每轮主屏幕阳性对照命中帧 | 17、16、17 | 15、15、14 |
| 原展开连续性检查通过 | 5 / 9 | 8 / 9 |

倒退只计展开请求后相邻且数字均可读的录像帧。计数不变和亮度采样不变分别按连续帧首末 PTS 计算。无法读数的帧会截断计数区间。观察窗口内最大相邻帧间隔分别为 58 和 43 ms。主屏幕扫描沿用原验收的较长时间窗，每帧至少识别出三个主屏幕应用标签才算命中。

| 启动顺序 | 第 1 次展开倒退 | 第 2 次展开倒退 | 第 3 次展开倒退 |
| --- | --- | --- | --- |
| 1 A | 未检出 | 未检出 | 未检出 |
| 2 B | 未检出 | 197 → 195 | 未检出 |
| 3 B | 未检出 | 197 → 196 | 未检出 |
| 4 A | 51 → 50 | 未检出 | 未检出 |
| 5 A | 52 → 50 | 202 → 201 | 未检出 |
| 6 B | 未检出 | 195 → 194 | 未检出 |

B 组三轮的较小计数首帧分别在展开请求后 536、727、489 ms，均晚于同次展开第一条 `inner_hold_page`，早于 `native_mode_postflight` 和 `hold_off_request`。第 2 轮第 2 次展开另有两张连续的内屏原生截图（`guest-21/22`）可读到 197 → 195，两次渲染前后均为同一内屏，均只尝试一次。这两张截图晚于录像中首次倒退。现有采样不能确定具体由哪一层呈现旧画面。

本次保留上一画面的样本中，较长的亮度重复较少，页面计数倒退仍在三轮中复现。每组只有三次冷启动，两组在第一条内屏提交前触发实验条件的次数也不同。该结果不足以单独合入保留上一画面的行为。下一项可区分原因的证据是同次展开内屏页首次提交至 `native_mode_postflight` 之间的提交内容，与目标内屏原生截图中的页面计数能否对应。

六轮驱动与 VM 均正常退出，实验开关回写为 0，磁盘、NVRAM 和 SEP 存储最终均无打开句柄。`.build/f5-open-ab/` 保存实验源码差异 `display-clients.diff`、原始录像、各次启动与组件回执、每轮 `metrics-*.json` 和汇总 `comparison.json`。图像回归另行复现已知录像的 935 ms 计数不变和 373 ms 亮度重复。正式工作树中可按以下命令重放六轮。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
lab=.build/f5-open-ab
hash=fd5858b4add9a7c3a67512388a248e05d00f30fed2c471e9a236dbf4ec7aad53
swiftc -parse-as-library "$reg/F5AnimationFrames.swift" -o "$lab/replay-frames"
for id in 1-A 2-B 3-B 4-A 5-A 6-B; do
    node "$reg/f5-opening-client-ab.mjs" "$lab/runs/watch-recording-$id/round-1" "$lab/replay-frames" "$hash" "${id##*-}"
done
```

### 内屏迁移过渡的四阶段图层采集

复核原 A/B 日志后，B 组跳过的 25 次提交中有 18 次发生在 `native_mode_postflight` 之后，7 次发生在之前。A 组的对应次数是 18 和 3。原第 2 轮第 2 次展开中，晚期两次 LCD 采样与计数为 197 的原生内屏 `guest-21.png` 对比，12×12 RGB 网格的每通道平均绝对差为 0.49 和 0.60，最大差为 10 和 14。日志里的 LCD 名称标识采样对象，不能据此判定像素全来自交接前的外屏。旧 B 开关也影响晚期持帧图层的内容提交。

在独立 APFS 副本上保留 B 组显示行为，仅增加 SpringBoard 本地窗口、图层和上下文采集。按来源显示标识 7 或内屏场景筛选窗口，记录窗口类、`contextId`、图层父子顺序、代理类、内容类型，以及模型和呈现层的透明度、隐藏状态。三次冷启动使用相同探针 `5e23dea552ea009d66f4879f967ca1dc2f501dac32801f56da4f546e1f103b1b`，各有三个展开。逐轮复核第二次展开，四个采样均取得，每轮前三个采样各有 28 个窗口、23 个本地 CA 上下文，最后一个采样有 29 个窗口、24 个上下文。

三轮均在显示标识 7 的 `SBMainSwitcherWindow` 里观察到两条路径。一条是 `SBContinuousFoldSubstituteContentLayoutContainerView` 中的 `SBPortalView`，其图层为 `CAPortalLayer`。另一条经过 `SBContinuousFoldResizeMorphOverlayView` 和 `SBContinuousFoldSubstituteContentLayoutContainerView`，其中一个 `UIView` 的图层内容为 `CASlotProxy`。同窗口的 `SBSwitcherSnapshotImageView` 在全部 12 个采样点上，沿其本地祖先链计算的呈现透明度均为零。

| 采样时点 | 缩放过渡中承载 `CASlotProxy` 的图层及其祖先 |
| --- | --- |
| 首次 `inner_hold_page` 通知后 | 三轮呈现透明度均为 1.00。主线程实际开始采集比通知晚 128–161 ms。 |
| 同一通知后 400 ms | 同一节点在三轮的呈现透明度分别为 0.227、0.097、0.113。实际采集比预约时间晚 8–19 ms。 |
| `native_mode_did_change` 回调 | 三轮都出现新的承载节点，其祖先链经过 `BSUIOrientationTransformWrapperView`。模型透明度乘积为 0，部分节点尚无呈现层读数。 |
| `native_mode_postflight` 后 150 ms | 新节点在三轮的呈现透明度分别为 0.855、0.506、0.341。实际采集比预约时间晚 1–22 ms。 |

表中呈现透明度为本地祖先链的透明度乘积，隐藏节点计零；它不能直接说明该层最终占据的像素。窗口树采集由事件触发，未以状态栏亮度触发。客体与宿主时钟的校准范围宽 56–57 ms。三次第二展开的观察窗口分别有 50、59、53 对相邻可读录像帧，均未检出计数倒退。原 B 组内屏截图的 197 → 195 是另一轮录像中的事实。新采集显示缩放过渡中有可区分的两个承载节点，但没有记录 `CASlotProxy` 自身的页面数字，也没有将其变化与同一次倒退直接对应。

第一次采集日志超过单次 4 MiB 读取上限，另行启动副本，按原始起止偏移补齐。第二次已收到全部字节，读取脚本对末段 `next_offset=null` 的处理失败，随后离线重新拼接。两轮保留原驱动退出码 1，分段内容与原采集区间逐字节核对。第三次分段读取成功，首次合盖的交接日志未匹配，驱动退出码也是 1。三次第二展开的交接均已单独确认。三轮 VM 均正常退出，最终状态文件句柄为空。这些采集只用于定位。

另从同一停机源创建副本，只在第二次展开采集 `SBMainSwitcherWindow`，并读取 `CAPortalLayer.sourceLayer`。探针摘要为 `7807f5eabaf346327004bd51823eeeff72df6930198b2af47fcb5529ba92910e`。首次实际采样时有两个 `SBPortalView`，它们引用同一个来源图层（本轮节点 36，代理类 `BSUIOrientationTransformWrapperView`，来源上下文 3355594250）。后续三个采样点剩余的门户仍引用节点 36。切换器窗口自身的上下文是 1310440296。该结果确定了门户引用关系，未取得来源节点的页面数字。

轻量采样每次遍历耗时 1.3–3.1 ms，但首次采集排入主线程后等待了 480 ms；它和预定的第二次采集实际只相隔约 57 ms。这轮同样不能验证附件所述“状态栏尚未全亮”的精确瞬间。四个采样时间范围内的可读录像帧都是 206，第二次展开 44 对相邻可读帧未检出倒退。正式结论保留两类候选：缩放遮罩的旧、新内容节点和门户的来源图层。判断哪一路产生回退，需要同一次倒退前后这两路各自的页面像素或计数。按窗口类名、状态栏亮度或透明度变化均不足以完成该归因。外屏保留策略继续留在实验环境。

完整证据在正式工作树的 `.build/f5-inner-tree/`。其中 `replay/tree-{1,2,3}.json` 保留三轮四阶段窗口树、时钟范围和候选图层，`replay/digits-*.json` 保留对应录像帧和原生 PNG 的计数。轻量轮的 `.build/f5-inner-focus/{tree,counter,digits}.json` 保存门户来源和读帧结果；采集驱动与 VM 均正常退出，第二次展开通过原连续性检查。诊断源码及接入位置存于 `Regression/InnerWindowTreeProbe/`，只用于隔离实验。重放命令的最后一个参数须为新目录。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
zsh "$reg/test-f5-inner-window-tree.zsh" .build/f5-inner-tree .build/f5-tree-replay
```

### 第二次展开的遮罩和门户来源像素

在停机 B 组实验副本的 APFS 克隆上复跑 Safari 计数页。未加像素探针的对照有 48 对相邻可读录像帧，第二次展开未检出倒退。首次探针启动因驱动的工作目录错误而未开始采集。从正式工作树重启驱动后，三个完整冷启动均只在第二次展开读取内屏切换器窗口。缩放遮罩采样目标为过渡遮罩下承载 `CASlotProxy` 的叶图层，门户采样目标为 `SBPortalView` 引用的 `sourceLayer`。探针对本地图层调用 `renderInContext:`，未检出页面色条时对该层的所属视图调用 `drawViewHierarchyInRect:afterScreenUpdates:NO`。两路在主线程顺次读取，每次交换读取顺序，分别记录客体单调时钟。连续采样轮的数字须同时通过 OCR、色条位置和本轮页面计数校验。没有读出的数字留空。

| 连续采样轮次 | 缩放遮罩 | 门户来源 | 同轮内屏与录像 |
| --- | --- | --- | --- |
| 第一轮 `pixels2-B` | 197 | 先为 197，随后为 199 | 内屏截图读到 197；录像未检出倒退 |
| 第二轮 `pixels3-B` | 197 | 先为 197，随后为 200 | 内屏先后读到 197、200；录像未检出倒退 |
| 第三轮 `pixels4-B` | 两个先后出现的遮罩节点均为 203 | 首次为 203，随后三次为 207 | 相邻录像帧 204 → 203，随后两张可读内屏截图均为 203 |

第三轮的 `0-2-open` 保留了 B 组行为，原连续性检查通过。录像在 PTS 24.233333 s 显示 204，24.266667 s 显示 203，之后连续 39 帧显示 203，至 25.533333 s。首个 203 所在时段内，两路初次采样所得 PNG 的 SHA-256 相同。客体至宿主的时钟偏移范围宽 55.879 ms，每个图层读取耗时 11–114 ms，两路采样并非原子操作。

此后，同一客体时钟上，第三、四次配对采样分别位于内屏截图 `guest-21.png` 之前和之后，两次均为遮罩 203、门户来源 207。该截图的显示标识在渲染前后均为 7，计数为 203，其对应的录像帧也均为 203。这段持续画面与遮罩对应。首个回退帧附近两路内容相同，且本轮首张来源可核实的内屏截图在回退后约 0.6 秒才取得，因此这次复现不能单独归因首帧。[探针源码](Regression/InnerWindowTreeProbe/LayerPixels.m) 与 [逐帧重放](Regression/f5-opening-layer-pixels.mjs) 位于回归目录。构建隔离探针时沿用前节的 `capture-sites.diff`，将 `LayerPixels.m` 作为 `FoldDisplayTree.m`，并为该实验的 FoldDisplay 目标链接 UIKit。

正式工作树的 `.build/f5-pair-pixels/verified4/aligned.json` 包含本轮的原始计数、每张 PNG 对应的时间范围及逐帧结果。以下命令重放同一录像，断言倒退、两路首次 PNG 字节一致，以及随后两路计数在同一内屏截图前后的差异。输出目录须为新目录。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
lab=.build/f5-pair-pixels
zsh "$reg/test-f5-opening-layer-pixels.zsh" "$lab/runs/watch-recording-pixels4-B/round-1" \
    --fixture-glyphs "$lab/replay-confirmation"
```

#### 稀疏采样定位 208 → 207

为减少图层重绘对过渡时序的影响，另外从同一停机源克隆，沿用 B 组显示策略，只在第二次展开的首次 `inner_hold_page` 后安排 0、240、510、820 ms 四次读取，排队超过预定时间 165 ms 的读取直接跳过。稀疏轮使用 `InnerWindowTreeProbe/sparse-layer-pixels.diff`。第一轮中门户来源为 206、遮罩为 204，内屏截图读到 204，宿主录像未检出倒退。第二轮中，显示标识 7 的原生截图和宿主录像均复现了 208 → 207。

| 同轮证据 | 实测结果 |
| --- | --- |
| 倒退前的图层 | 前两次配对均为门户来源 208、旧遮罩节点 207。第三次门户来源仍为 208，读取对应录像 PTS 25.290–25.417 s；新遮罩节点在这一次没有可读数字。 |
| 第一个回退帧 | PTS 25.465000 s 为 208，紧接的 25.503333 s 为 207，帧间隔 38.333 ms。 |
| 原生内屏 | `guest-21.png` 为 207、`guest-22.png` 为 208。`guest-23.png` 的前景为 207，背景可见 217；其渲染对应录像 PTS 25.495–25.557 s，覆盖第一个回退帧。三张截图渲染前后的显示标识均为 7。 |
| 倒退后的图层 | 新遮罩节点在 PTS 25.535–25.625 s 读到 207，其 PNG 与旧节点的 207 逐字节相同。在这一采样点，探针找到一个遮罩节点，未找到仍有可读来源的门户。 |

在这次 208 → 207 的两个候选来源中，回退后的前景与缩放遮罩保存的页面相符；切换前的 208 与门户来源相符。倒退出现在本轮 `native_mode_did_change` 和 `native_mode_postflight` 之后。采样校准范围宽 55.528 ms，遮罩和门户顺次读取；没有首个回退帧对应的合成事务中各层的绘制记录。该结果定位了本轮旧页面的内容来源，尚不能确定触发切换的系统回调，也不能将另一轮 204 → 203 的首帧归到同一层。

宿主 Vision 精确识别器在这轮录像首个待测帧报 `e5rtError`，CPU 重试同样失败。随后逐帧检查原录像及内屏 PNG，将人工核对的两张候选图层 PNG 按 SHA-256 固定为 207 和 208 的参照。重放同时核对每个数字的字形、页面绿色色条的位置和宽度、本轮页面回执及原录像 PTS。此重放仅识别这两个数字；背景 217 来自原生截图的人工核对。两张参照分别与录像倒退前后的帧匹配，第二张内屏截图到第三张内屏截图也出现同向变化。`.build/f5-pair-sparse/verified-glyphs2/aligned.json` 保存全部对齐样本。连续采样轮复跑时也遇到同一 Vision 错误。以该轮单独校准的 203、204、207 字形重放后，倒退帧、连续 39 帧 203 和内屏前后的两路计数断言全部通过。两个实验的重放命令均使用宿主的 `ffmpeg` 和 `ffprobe`。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
lab=.build/f5-pair-sparse
zsh "$reg/test-f5-opening-layer-pixels.zsh" "$lab/runs/watch-recording-sparse2-B/round-1" \
    --fixture-glyphs "$lab/replay-confirmation"
```

### 缩放遮罩的创建路径与 postflight 内屏刷新对照

**遮罩身份。** 对照轮 `ref1` 的第二次展开中，两个不同的 `SBContinuousFoldResizeMorphOverlayView`（本轮编号 1、4）分别有不同的叶图层（2、5）。读取这两个叶图层的 `contents`，都得到编号 3 的同一个 `CASlotProxy`。编号来自按对象地址比较的弱引用表，在本次展开内有效。刷新轮只采到一个承载节点。此次证据确认对照轮复用了同一代理对象。数字槽号没有读到，代理对象编号 3 不是系统 `slotID`。

**创建与绑定。** 对 iOS 27.1 的本地 SpringBoard.framework 归档（Mach-O UUID `2D8A59DC-4807-3488-80E6-F3F45D8FE852`）核对了以下调用。测试客体报告构建 `24A94425`，没有采集运行中框架的 UUID。

1. `SBContinuousFoldResizeMorphCoordinator` 的 `beginTransitionForAppLayout:outgoingContentView:bundleIdentifier:sceneIdentifier:` 调用 `sb_generateSnapshotContentsSynchronously`，将结果传给过渡对象的 `setCapturedContents:`，随后调用 `_rebuildInstalledSidesForTransition:`。
2. `registerSide:installInView:underlyingContentView:frame:anchorEdge:forAppLayout:` 和 `_rebuildInstalledSidesForTransition:` 都可调用 `_buildAndInstallOverlayForSide:transition:`。后者读取过渡对象的 `capturedContents`，传给 `SBContinuousFoldResizeMorphOverlayView` 的 `initWithFrame:capturedContents:captureSize:underlyingContentView:anchorEdge:`。
3. 初始化方法将传入的捕获内容交给子视图图层的 `setContents:`。静态路径和同一代理的动态观测吻合。归档中的 `CASlotProxy` 方法符号包括 `initWithName:`，本轮查询的槽号访问器未返回数字。Xcode 系统分析器将本次 UDID 列在离线设备中，未取得两次实例化各自的运行时调用栈。两条可能的创建入口不能据此分配给特定实例。

**揭示时序。** 在两个有效冷启动各自的第二次展开窗口中，探针都只记录到带 `displayContentModeCoordinator:` 参数的揭示判断，各一次返回真、一次返回假，Duo 均原样返回。没有记录到单参数判断将真改成假。附件提出的这一具体触发条件缺少这两轮的运行时支持。清除黑色遮罩以及 SpringBoard 原生过渡的独立影响仍待区分。

**刷新对照。** 在同一个诊断构建中保留 B 组外屏策略，开关只控制展开 `postflight` 后是否继续向内屏持帧层提交。实验组独立采样原目标画面作为撤罩就绪判据，两次就绪后仍按原延迟安排撤罩，观察期间允许内屏继续提交，撤罩时取消观察。两轮的撤罩原因均为 `native panel content drawn`。

| 第二次展开 | postflight 后至撤罩的内屏提交 | postflight 至撤罩 | 宿主相邻帧倒退 | 最长页面计数停留 |
| --- | ---: | ---: | --- | --- |
| 对照 `ref1` | 0 | 481 ms | 219 → 217 | 217 连续 32 帧，1,035 ms |
| 继续刷新 `live1` | 5 | 630 ms | 所读 78 帧中未检出 | 217 连续 54 帧，1,768 ms |

对照轮倒退帧的 PTS 为 26.533333 s，早于本轮 postflight 的 27.061–27.119 s。刷新轮停留于 26.231667 s 开始，postflight 的范围为 27.785–27.842 s，停留至 28.000 s。停止刷新不能解释这两轮停留的起点。原两份录像中，postflight 至撤罩的 236 ms 和 394 ms 可由回执复核，但末次 `inner_hold_page` 没有页面数字，不能从它直接断定最后提交了 208 或 203。两次有效启动不足以估计策略效果。继续刷新保留为隔离实验。

**重放和限制。** 对照、刷新两轮的 76、78 个原始录像帧分别核对了画面数字。Vision 精确读帧返回 `e5rtError`，所以保存人工逐帧标注，并用本轮 Safari 回执及绿色色条位置独立校验。154 帧均匹配。脚本核对整段 MOV 的 SHA-256 和每帧 PTS，再校验两组对象编号、内屏提交和停留断言。证据在正式工作树 `.build/f5-postflight-id/verified.jsonl`。复跑命令如下。

```zsh
node Research/Integration/duo_m5_20261030/Regression/f5-postflight-study.mjs .build/f5-postflight-id
```

原计划按对照、刷新、刷新、对照串行采集。离线全缓存符号分析与第三次采集并行时，宿主报告磁盘空间不足，第三次采集缺少结束回执。随后改用局部读取完成 UI 方法的静态核对。恢复空间后重试，宿主预检报告 AMFI 拒绝当前实验 VM，未取得后两轮录像。两次有效的 VM 均正常退出，恢复后检查克隆磁盘、NVRAM 和 SEP 存储均无打开句柄。隔离构建沿用上一节的稀疏实验基线，改用 `Regression/InnerWindowTreeProbe/MaskIdentity.m`，并应用同目录的 `postflight-refresh.diff`。两组继续使用 B 组开关，诊断开关 `vphone-study-postflight.enabled` 对照组为 0，刷新组为 1。

### 第二次展开中遮罩采样、原生截图与录像的时序

以下时间均为同轮宿主 MOV 的 PTS。原生截图使用渲染起止时间和该轮时钟偏移上下界。只有整个渲染区间都落在同一段已核对的宿主计数内，且两端各保留一个 MOV 时间刻度（1/600 秒），才报告对应计数。原生截图是独立渲染采样，不能标识宿主录像取用了哪一张缓冲区。

| 对照轮证据 | MOV 时间（秒） | 结果 |
| --- | --- | --- |
| 外屏原生截图 `guest-14.png` | 26.141–26.394 | Display 1 和宿主均为 219。 |
| 宿主相邻帧 | 26.500、26.533 | 219 → 217。 |
| 内屏图层树 | 26.645–26.703、26.810–26.868、26.986–27.043 | 三次均只读到遮罩 1、叶图层 2、代理 3。 |
| 内屏原生截图 `guest-15.png` | 26.711–26.813 | Display 7 和宿主均为 217。 |
| 内屏原生截图 `guest-16.png` | 27.027–27.223 | Display 7 为 220，宿主仍为 217。该渲染区间与首次读到遮罩 4 的 `did_change` 样本（27.047–27.105）重叠。 |
| 内屏原生截图 `guest-17.png` | 27.357–27.422 | Display 7 同时可见 217 和 235，宿主仍为 217。同阶段图层采样读到遮罩 4、叶图层 5、代理 3。 |

本轮宿主第一次退回 217，早于首次观测到第二代遮罩至少 0.51 秒。退回之后，图层采样仍多次读到第一代遮罩。外屏 219 与内屏 217 的先后关系与交接时显出旧内屏画面相符。该轮身份探针没有分别记录遮罩与门户的像素，无法确认首个 217 来自哪个图层，也无法据采样时间确定遮罩的创建时刻。随后内屏已出现 220 和叠化画面，宿主仍停留在 217。内屏内容变化与宿主停留可以在同一时段出现。对照轮原有来源验收仍报告 `source_update_unverified`。

刷新轮的内屏 `guest-15.png` 在 27.823–27.938 秒已显示 219，宿主仍为 217。首次 postflight 后提交的时间范围为 27.982–28.040 秒，与宿主恢复至 219 的首帧（28.032 秒）重叠。宿主随后在 28.367 秒已显示 237，早于撤罩请求（28.414–28.472 秒）。本轮宿主在撤罩前已恢复更新。提交回执没有页面计数，不能把某个提交指定为恢复更新的来源。

上节重放脚本校验上述 7 张原生 PNG 的 SHA-256、渲染前后显示器标识及其完整时间区间，并断言宿主倒退、遮罩观测顺序、刷新轮恢复与撤罩的先后关系。数字标注来自图像判读。重放输出保存于 `.build/f5-postflight-id/layer-timing.jsonl`。本次复核未新增冷启动样本，实验 Bundle 的宿主预检仍报告 AMFI 拒绝启动。仍缺同一构建上的第二轮刷新和第二轮对照。

### 已有两轮的主屏幕扫描与持帧取证

固定实验 FoldDisplay 摘要，用 `f5-duo-merge-gate.mjs --diagnose-round --expected-fold-hash` 对两份完整录像分别重放。主屏幕判据为同帧识别至少三个应用标签，阳性对照来自同一录像中 Safari 打开前的主屏幕。扫描从展开请求前最后一帧持续至展开稳定后的面板回读，范围包含上节用于计数的短窗口。

| 第二次展开 | 倒退 | 最长计数停留 | 主屏幕检出 / 扫描帧 | 同轮阳性对照命中帧 |
| --- | --- | --- | --- | ---: |
| `ref1` 对照 | 219 → 217 | 1,035 ms | 0 / 163 | 15 |
| `live1` 刷新 | 未检出 | 1,768 ms | 0 / 165 | 18 |

各轮三次展开的主屏幕扫描分别为 0/497 和 0/467。完整回执为 `.build/f5-postflight-id/home-ref1.json` 和 `home-live1.json`。第二次展开的严格连续性检查在对照轮仍报告 `source_update_unverified`，刷新轮通过。中断的 `live2` 录像可读文件长度为 33,521,434 字节，`ffprobe` 报 `moov atom not found`，缺少正式收尾回执。实验 Bundle 本次宿主预检仍返回 1，AMFI 拒绝 CDHash `4eef5cb9513d6911e5b0ec65e4007ee46e7089d1`。第二轮刷新与第二轮对照仍待实测。

`ref1` 第二次展开的 17 条 `inner_hold_page` 回执交替使用 IOSurface 29、46、43，全部为 `max_rgb=212`。只有外屏提交保存了 12×12 RGB 采样。缓冲区标识会复用，现有数据无法重建这些内屏提交的页码，首个 217 的来源仍未查明。

来源诊断现可在同一条 `inner_hold_page` 回执中保存已提交表面的 256×256 PNG。它沿用稀疏 B 组图层探针，仅在目标世代、原有表面的只读锁内复制采样点，解锁后编码。单独的诊断构建使用 `InnerWindowTreeProbe/HeldPageSample.h` 和 `held-page-pixels.diff`，基线为已应用 `sparse-layer-pixels.diff` 的稀疏实验源码，FoldDisplay 测试目标需链接 ImageIO。增加像素采样及编码可能影响时序，该诊断构建单独复现来源。补齐刷新对照仍使用原实验构建。

重放工具 `f5-opening-layer-pixels.mjs` 的 `--require-held-pages` 参数要求原始提交日志与回执一致，所有内屏提交都包含图像并可读出计数。输出 `aligned.json` 按同轮 PTS 列出持帧、遮罩、门户、内屏原生截图和宿主录像。已通过 iPhoneOS arm64e 源码语法检查；用七张真实归档截图在宿主验证缩略图，每张解码后的 65,536 个采样点与原图对应像素一致。旧 208 → 207 及 204 → 203 录像的回归仍通过，要求持帧像素时旧归档按预期被拒绝。独立的合成回执测试读回 15/15 个已知计数。以上验证覆盖采样和重放，尚无该诊断构建的客体提交图像。

宿主图像回归覆盖带行填充的 BGRA 数据、无效行长度和存储长度、提交后的缓冲区复用及 PNG 往返解码。可在工作树根目录重放。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror \
  -framework Foundation -framework CoreGraphics -framework ImageIO \
  "$reg/InnerWindowTreeProbe/test-held-page-sample.m" -o .build/test-held-page-sample
.build/test-held-page-sample
```

### 四轮 postflight 刷新对照与提交图像实测

实验 Bundle 后续通过宿主正常预检。沿用同一隔离克隆、B 组外屏策略和 FoldDisplay 二进制（SHA-256 `deabafef…60890a`），按对照、刷新、刷新、对照完成四次独立冷启动。录制前后客体库摘要一致，四轮均正常关机。重试时原录像菜单工具的临时路径已不存在，改由同一 VM 进程的「截取」菜单启动、停止原录像器。缺少索引的 `live2` 和未启动录像的 `live4` 均未计入。

| 第二次展开（实测顺序） | postflight 后提交数 | postflight 至撤罩 | 宿主倒退 | 最长计数停留 | 主屏幕检出 / 扫描 | 阳性对照 |
| --- | ---: | ---: | --- | --- | ---: | ---: |
| 对照 `ref1` | 0 | 481 ms | 219 → 217 | 217，1,035 ms | 0 / 163 | 15 帧 |
| 刷新 `live1` | 5 | 630 ms | 未检出 | 217，1,768 ms | 0 / 165 | 18 帧 |
| 刷新 `live5` | 3 | 169 ms | 未检出 | 191，700 ms | 0 / 144 | 19 帧 |
| 对照 `ref2` | 0 | 172 ms | 193 → 192 | 192，298 ms | 0 / 145 | 13 帧 |

四个短窗口共 282 帧。叠化中两组数字重合时按占主导的页面统计，新增两轮共 22 帧以两页色条各自独占区域的绿色强度核对。对照 `ref2` 在 22.802 秒为 193 占主导，22.835 秒变为 192，叠化前后也分别有清晰的 193 和 192。两轮中的三个宽屏叠化帧从原图读取数字，色条未给出唯一读数。较长的主屏幕扫描窗口共 617 帧。两次对照倒退均在 postflight 之前。两次刷新均有实际提交，但两组停留时间交错，每组仅两轮；尚无依据据此采用继续刷新策略。四轮重放命令如下。

```zsh
node Research/Integration/duo_m5_20261030/Regression/f5-postflight-study.mjs \
  .build/f5-postflight-id --require-four-boots
```

来源验证单独使用仓库下已停机的 Duo 实验副本创建 APFS 克隆。只读核对 `~/.vphone/machines` 中五份配置和 `~/.vphone/backups` 中一份配置，均为 1290×2796、未声明 `guestProductType=iPhone19,4`。既有验收机配置为 1398×2034，声明该机型。

第一轮来源采样（`held-ref1`）录到遮罩 195、门户 196，前 13 次提交均可读为 195，末三次为叠化，自动读数为空。宿主没有复现倒退。

第二轮（`held-ref2`）复现宿主 203 → 202。16 次实际提交均取得像素，按时序依次为 202、203、其余 14 次均为 202。203 提交的最晚时间为 24.519 秒，下一次 202 提交的最晚时间为 24.577 秒。对应的相邻录像帧为 24.567 秒的 203 与 24.600 秒的 202。回退已出现在内屏持帧层的提交内容中。随后两次分层采样均读到缩放遮罩 202、门户 203；两次采样之间 Display 7 的 `guest-19.png` 读到 202，宿主也为 202。第一对分层采样在首次退回 202 之后，故可区分停留期间的旧画面来源，尚缺该轮首帧时刻的分层读数。证据保存在 `.build/f5-held/held2-decoded/aligned.json`。

原始 `ref1` 中，交接前最后一次外屏提交（`excluded_contexts`，IOSurface 39）的 12×12 RGB 网格与外屏 `guest-12.png` 的 144 个点逐点一致，该截图显示 217。随后外屏 `guest-14.png` 显示 219，与该提交的网格不同。内屏 `guest-15.png` 也显示 217。只凭页码无法区分这些画面；原始首个倒退帧缺少同期的两路图层像素。四轮重放同时校验两张外屏 PNG 的摘要、显示器标识、采样时序与网格关系。把已知录像帧与原生截图缩放到 240×200，计算全帧 RGB 通道绝对差均值（0–255）。26.500 秒的录像 219 与外屏 219 的差值为 1.96，与内屏 217 为 6.53；26.533 秒的首个倒退帧与内屏 217 为 1.96，与交接前的外屏 217 为 9.43。原始倒退帧的外观最接近所比较的内屏合成截图。该比较无法区分内屏内部的遮罩与门户。

另外按 Safari 真实回执定时触发第二次展开。两次在接到 216 后分别经过 60、59 ms 发出请求。两轮均读到遮罩 217、门户 217，18/18 和 22/22 次内屏提交均为 217，宿主均未检出倒退。两轮均正常关机。定点实验只改变请求时机，独立于四轮刷新对照。

随后两轮在收到 217 后 0、6 ms 展开。两轮均获得两组独立的遮罩 217、门户 218。其第二次遮罩读取期间，原生 Display 7 截图、宿主录像和同期内屏持帧提交均为 217。两轮可读提交分别为「17 次 217、2 次叠化不可读、4 次 218」和「15 次 217、3 次叠化不可读、1 次 218」。这两轮停留在 217 时的前景与缩放遮罩对应，宿主随后推进到 218。两轮均未复现倒退，不能用这一停留段确定历史首帧的唯一图层。定时触发改动见 `Regression/InnerWindowTreeProbe/target-receipt.diff`，原始回执和图像位于 `.build/f5-held`。

将触发改为收到 217 后等待 30 ms。一次冷启动在 `device.info` 就绪前超时，正常关机，未计为样本。重试在实际 31 ms 发出请求。宿主相邻帧从 25.666667 秒的 219 退至 25.700000 秒的 218。实际提交先发生 219 → 218，首条退回 218 的提交最晚为 25.641 秒。两次配对采样均为遮罩 218、门户 219，内屏截图 `guest-47.png` 在两次采样之间为 218。前 15 次提交依序为 218、219、连续 13 次 218；末两次叠化的自动计数为空。

对这轮和先前的 203 → 202 两轮各自逐像素比较：首个回退提交与随后的 12 个提交在缩略图第 69 至 188 行（含全部数字与色条）的解码 RGB 完全相同，并区别于回退前的提交。两轮都确认了持帧层实际提交旧图像，且持续到遮罩与门户可区分的窗口。分层读取首次开始分别晚于录像倒退约 27、52 ms。此项结果验证回退图像的页面内容，未采集逐帧合成事务的来源标识。两轮的提交、色条和数字断言位于 `Regression/test-f5-opening-layer-pixels.zsh`。

在收到 216 后实际经过 35 ms 展开的 `page216phase30-ref9` 中，宿主录像最后一次读到 217 为 24.800 秒，中间六帧的页面计数不可读，25.033 秒读到 216。18 张持帧提交中，首张叠化，其余 17 张均为 216。前两对来源读数均为遮罩 216、门户 218，Display 7 的 `guest-50.png` 为 216。严格的相邻可读帧判据未计入这次下降。

该轮第二次展开还复现了主屏幕闪帧。宿主在 24.800 秒、24.833333 秒连续两帧各检出九个主屏幕应用标签，逐帧图像可见应用图标。该轮第二次展开共扫描 144 帧，阳性对照命中 12 帧。严格检查报告 `safari_home_screen_visible` 与 `source_update_unverified`。该轮使用持帧取证构建，结果单列于 `.build/f5-held/home-phase30.json`；前述四轮刷新对照使用另一构建。

在收到 217 后设置 15 ms 延迟的 `page217phase15-ref10` 中，实测经过 21 ms 发出请求。录像从 217 进入 218，15 次提交为 218，末两次为叠化。第一次分层采样读到遮罩 218、门户 219，原生内屏截图也显示 218。这轮未检出倒退。

### 第二次展开退回 217 的同轮证据

`page216phase45-ref11` 在收到 216 后设置 45 ms 延迟，实测经过 50 ms 发出请求。原生 Display 7 先后读到 218、217。宿主在相邻两帧从 218 退回以 217 为主的叠化画面。取证构建与上述来源实验相同，VM 正常关机。

| 宿主录像时间（秒） | 宿主页计数 | 同轮图层与原生截图 |
| --- | --- | --- |
| 25.453–25.571 | 25.467 起读到 218 | `guest-44.png` 为 218；第三次成功读取门户 218；此时第二个遮罩实例的首张图像不可读。 |
| 25.636667 → 25.666667 | 218 → 217（与 226 叠化） | `guest-45.png` 为 217，其读取区间 25.611–25.671 覆盖首个倒退帧。 |
| 25.705 → 25.733333 | 217 占主导 → 226 占主导 | 第二个遮罩实例在 25.697–25.780 读到 217，其 PNG 与更早的第一个遮罩实例逐字节相同。三次成功的门户采样均为 218。 |

逐帧图可见 217 和 226 两组数字。回归在同一录像中分别取三个色条位置独有的 3×3 像素区域，比较绿色通道均值，并用清晰的 217 和可读的 218 帧校准。25.636667、25.666667、25.705、25.733333 四帧占主导的页依次为 218、217、217、226。普通 OCR 对首个叠化帧无读数。18 次持帧提交为 17 次 217、最后一次 218；该轮未观察到持帧层再次提交 217。

这次退回的 217 与缩放遮罩的页面内容对应，内屏截图与宿主首帧相符。最近一次门户读取结束于首帧前约 96 ms，后一个遮罩实例的成功读取开始于首帧后约 30 ms。现有数据可以区分两个候选来源的已采图像，无法还原单帧合成事务。历史 `ref1` 的 219 → 217 只有合成截图和外屏提交网格，首帧最接近所比较的内屏截图。该历史帧的唯一图层来源仍无法确定。

该轮原有严格检查 6/6 通过，第二次展开主屏幕检出 0/144 帧，阳性对照命中 13 帧。叠化中的页面倒退由上述新增逐帧回归检出。

以下命令从同轮原始录像和采样重放。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
zsh "$reg/test-f5-opening-layer-pixels.zsh" \
  .build/f5-held/runs/watch-recording-page216phase45-ref11-B/round-1 \
  .build/f5-open-ab/original-replay/read-frames .build/f5-held/replay-217-new
```

### 独立环境
| 独立项目 | 本轮验证及剩余条件 |
| --- | --- |
| 恢复与选型 | 原生恢复 73/73，固件目录 21/21，Launchpad 机型与模板脚本通过。默认 IPSW 缓存只有 iOS 27.1（24A94425）。iOS 27.2（24B119）与 cloudOS 27.2（24B115）的实际恢复、恢复后的冷启动和空间峰值仍待实测。 |
| USB、DFU 与指针 | 恢复夹具 libusb 7/7、IOKit 8/8。鼠标模式脚本通过 16 种指针策略组合和跨进程偏好回读。USB 枚举得到两台研究 VM（iPhone19,4、iPhone17,3），本轮无物理 USB／DFU 或独立 iPad 的实测结果。 |
| 配对、签名与发布 | 当前钥匙串查询返回有效签名身份 0 个。新配对、Development 签名与匹配 profile 仍待独立验收。发布前仍需四语手册人工审阅、Developer ID 签名和公证。 |

CoreKit、证书库和 RPC 回归结果见证据目录的 `core-fixed.log`、`trust.log` 和 `schema.log`。折叠复核结果见 `fold-control/report.json` 和 `fold-candidate.json`。独立项目结果见 `restore-tests.log`、`catalog.log`、`product.log`、`templates.log`、`recovery-clients.log` 和 `mouse.log`。
