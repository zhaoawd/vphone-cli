# 第二次展开的服务端合成与辅助内容窗口

独立 Duo VM 的三轮冷启动中，两轮在第二次展开复现了全黑的内屏整屏读回。两轮均只有排除 `SBWindowSceneAuxiliaryContentWindow` 上下文后才取得可见整屏。第三轮通过同一接口排除 `SBStatusBarWindow`，整屏仍为纯黑。该结果确认辅助内容窗口的服务端输出实际遮挡了两次复现中的内屏整屏内容。该窗口为何在展开过渡期间输出纯黑，原因未查明。

## 服务端采集点

检查与 VM 匹配的 iOS 27.1.0 QuartzCore。`CA::WindowServer::Server::render_display_to_target` 为整屏请求构造一个 `CA::Render::Update`。服务端采用上下文过滤条件，调用 `Update::add_context` 和 `added_all_contexts`，再调用渲染目标。在释放 Update 前，`CA_PRINT_TREE` 分支将该 Update 的渲染时间和根列表交给 `print_layer_trees`。`CA_DUMP_SNAPSHOTS` 分支可将同次调用的渲染目标交给 `CAIOSurfaceWriteToFileWithSuffix`。本机的 `os_variant_has_internal_diagnostics("com.apple.coreanimation")` 返回 false，第二、三轮从请求者的目标 IOSurface 读回像素，通过 `logs.syslog` 采集 `backboardd` 的 `CADebug` 渲染树。按掩码临时开启图层树输出，回读标志均为 `[0, 32, 0]`。

| 冷启动 | 黑色读回的客体 uptime（s） | 对应渲染树时间（s） | IOSurface ID / seed |
| --- | --- | --- | --- |
| 2 | 35.190056–35.220346 | 35.190072 | 70 / 2 |
| 2 | 35.572285–35.658489 | 35.572298 | 66 / 2 |
| 3 | 32.841230–32.867563 | 32.841250 | 83 / 2 |

三个时间窗各有一条符合内屏快照根几何的树。树时间均在请求开始后 13–20 µs，内屏根由 669×951 点缩放到 2007×2853 像素，树中可核对开头两个宿主上下文 ID。SpringBoard 读取的图层宿主清单在首个黑色样本前后均相同，共 16 个上下文。三条树消息均在约 32 KiB 处截断，未包含辅助内容窗口条目。日志没有输出与调用者 IOSurface 共用的 Update seed。当前采集点可按内屏根和渲染时间对齐树的开头与整屏像素，目标上下文的完整同帧状态仍缺失。

## 上下文排除对照

每轮从 SpringBoard 按窗口类对应上下文 ID，保持窗口和几何属性，连续请求完整快照、仅排除辅助内容窗口的快照、完整快照。排除调用使用 `CARenderServerSnapshot` 的 `kCASnapshotModeExcludeContextList`，上下文过滤在服务端组装 Update 时生效。第三轮随后通过相同排除模式请求仅去掉状态栏的快照。各项为独立合成请求。

| 冷启动 | 辅助内容窗口上下文 | 各快照所用客体 uptime（s） | 完整 → 排除辅助窗口 → 完整 | 排除状态栏 |
| --- | ---: | --- | --- | --- |
| 1 | 1018195332 | 34.962373–35.019012 | 三张均可见，RGBA 摘要相同 | |
| 2 | 3038101614 | 35.280522–35.401048 | 全黑 → 可见 → 全黑 | |
| 3 | 1370773441 | 32.909303–32.961582 | 全黑 → 可见 → 全黑 | 全黑，上下文 287927390 |

第二、三轮的完整对照图全部为 5,725,971 个不透明黑像素，RGBA SHA-256 相同，均以 `5288fe15` 开头。排除辅助内容窗口的两张图均恢复可见内容。单独渲染该上下文时，两轮都取得 636,219 个不透明黑像素和 5,089,752 个全透明黑像素。该请求使用单窗坐标，整屏的遮挡结论来自上下文排除对照。

第二轮另从原生采样取得 `guest-20.png`，来源前后均为内屏 ID 7，RGBA 摘要与黑色对照图相同。原生请求在客体 uptime 35.888158–35.892556 s 执行，晚于该轮的对照。当前证据覆盖两次诊断复现的遮挡。此前两张正式复验黑图和本轮原生采样 `guest-20.png` 均缺少对应时刻的完整服务端图层记录。

## 宿主录像时间对照

第二轮第二次展开出现两个宿主亮度摘要重复区间，分别持续 366.666 ms 和 801.667 ms。原生黑 PNG 对应 PTS 23.547301–23.606664 s，位于第二个重复区间（22.900000–23.701667 s）中。该时段的 MOV 帧可见。第一笔记录到的可见内屏页提交（IOSurface 78）校准为 PTS 23.703940–23.758949 s，最早比重复段结束晚约 2.3 ms。本轮宿主录制未携带提交标识，两个重复区间的逐帧呈现归属仍未知。此前独立标识轮确认了另一次展开的 235 ms 重复区间持续呈现 LCD 提交 59。[提交标识与 235 ms 重复区间](OPENING_FRAME_ID_20261120.md#客体提交和宿主呈现)

三轮确认交接 12/12，6/6 次展开在原窗口内取得目标内屏 PNG，5/6 次展开通过原严格检查，MOV 近黑帧为 0。第二轮第二次展开保留 `near_black_native`、`source_update_unverified` 和 `orientation_changed_or_unverified`。探针增加了渲染和日志工作，以上结果用于定位遮挡，第 3 项仍待验收。

## 重放与恢复

本工作树 `.build/duo-render-server.ePPqgi3M/` 保存探针、`observations.json`、三轮的日志、PNG 和 MOV。每轮的服务端快照位于 `runs/watch-recording-N/paired-png/`。实时服务端树位于第二、三轮的 `round-1/motion/samples/0-2-open/server-live-log.json`。三轮使用的 FoldDisplay SHA-256 前缀依次为 `735c1bfc`、`1e57393e`、`83482b9f`。宿主和 vphoned 的 SHA-256 与前一轮记录一致。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
lab=.build/duo-render-server.ePPqgi3M
node "$lab/summarize-renders.mjs" "$lab"/runs/watch-recording-{1,2,3}
for n in 1 2 3; do
    node "$reg/f5-source-report.mjs" "$lab/runs/watch-recording-$n/round-1" --require-native-continuity
done
zsh VPhoneDaemon/Tests/run-display-capture-tests.sh
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-recording-timeline-tests.sh
node --test "$reg/test-display-marker-pixels.mjs"
```

三轮严格报告重放与采集时逐字节一致，退出码依次为 0、1、0。像素与日志摘要重放一致。原生捕获单测、含实际 MOV 的宿主时间线 23 项回归及像素标识检查均通过。宿主沙箱内的首次单测分别未通过捕获断言和 AVFoundation 编码，使用本机权限重跑通过。

独立 VM 已恢复普通 FoldDisplay `4de0ac95`，冷启动核对库清单、根卷只读和诊断开关 0 后正常关机。源副本目录和五个状态文件的 inode、大小与修改时间核对一致，两个副本的状态文件均无打开句柄。证据在 `verify-server/`、`source-{before,after}.stat` 和 `final-handles.txt`。
