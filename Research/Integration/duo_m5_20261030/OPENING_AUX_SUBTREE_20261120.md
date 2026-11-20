# 第二次展开黑帧的辅助窗口子树与提交

独立 Duo VM 的第 8 轮冷启动确认，第二次展开的黑色来自 `SBWindowSceneAuxiliaryContentWindow` 窗口层的不透明黑色背景。该上下文在前一次合盖后约 184 ms 的提交 392 写入黑色背景。第二次展开的五次服务端读回保留该背景，提交 511 移除了背景，下一次整屏读回可见。窗口子树在这六次渲染中均无 `contents` 表面，控制器根视图始终为 `opacity 0`。此前的服务端上下文排除对照已核实该窗口参与合成时实际遮挡下层内容。[窗口排除对照](OPENING_RENDER_SERVER_20261120.md#上下文排除对照)

## 同一次整屏渲染的采集点

在 iOS 27.1.0 的 `backboardd` 内，整屏 `RenderDisplaySurface` 请求通过 Core Animation 渲染通知分发到 `WindowServer::Server::render_display`。在原渲染回调前后各注册一个诊断观察者。通过目标 2007×2853 IOSurface 的 ID 筛选请求，比较回调前后及请求者返回后的 surface seed。序列化目标仅为辅助窗口的 `CALayerHost` 和被承载的上下文子树。由同一个渲染请求的目标 ID、写入后的 seed 和请求起止时刻配对像素和子树。IOSurface ID 可以复用，每个配对均限定在该请求的时间窗内。

第 8 轮的六次请求均由 seed 0 变为 2，服务端完成回调和 SpringBoard 回读均为 2。每次请求前后的上下文、commit seed、changed seed 和根层 ID 一致。辅助窗口上下文为 `2023702006`，宿主层 ID 为 `15871772599693449856`，父上下文为 `1912994954`。诊断使用相同服务端渲染对象的序列化器，在回调中保存该子树。取证覆盖已提交的服务端图层属性和本次目标像素。GPU 绘制命令和命令使用的内部纹理未采集。

首轮沿用全树日志入口，未得到配对的子树。随后三轮以原生通知配对窗口根层，验证了渲染时序和关联字段。第 5 轮配对到三个黑色读回，但 `CARenderShow` 日志在窗口节点前截断。第 7、8 轮改由服务端序列化器直接保存完整的目标子树。第 7 轮的八次读回均可见，第 8 轮取得五次黑色和一次恢复样本。

## 黑色背景的提交时序

提交号为该窗口上下文的 commit seed。changed seed 更新时留存服务端根层，异步读回只接受两个 seed 仍匹配的记录。下表时间为客体 uptime。

| 时间（s） | commit / changed seed | 窗口层与整屏结果 |
| --- | --- | --- |
| 26.250219 | 380 / 7 | 窗口层无 `backgroundColor`。 |
| 26.479525 | | 前一次合盖，所有权交给外屏。 |
| 26.663268 | 392 / 8 | 窗口层出现 `backgroundColor (0 0 0 1 0)`，RGB 为 0，alpha 为 1，根视图仍为 `opacity 0`。 |
| 33.160379 | | 第二次展开，所有权交给内屏。 |
| 33.356543–33.704994 | 506、507、509、510、510 / 8 | 五次配对的整屏读回均为黑色，窗口层的黑色背景保持。窗口层 `non-clear` 区域为 2007×2853，image seed 为 2145。宿主层 image seed 为 2409。 |
| 33.756330 | 511 / 9 | 服务端提交移除窗口层的 `backgroundColor`。 |
| 33.810019 | 512 / 9 | 下一次配对整屏可见，窗口层的 `non-clear` 区域消失。宿主层 image seed 变为 2550。 |

五次黑色读回的 64 点采样均为 RGB 0、alpha 255。首张诊断整屏 PNG 解码后 5,725,971 个像素全为 RGBA `(0,0,0,255)`。同期的单窗捕获读到 636,219 个不透明黑像素，其余像素全透明。控制器根视图的 image seed 1589 和 `opacity 0` 在五个黑帧和首个恢复样本中一致。六份子树均未列出内容表面，已定位的直接来源是窗口层的背景属性。提交 392 的 SpringBoard 调用方未在本轮采集。

同轮原生 `guest-19.png` 前后均绑定内屏 ID 7，也全部为不透明黑像素。其渲染区间 33.673124–33.699494 s 与第五次诊断渲染区间重叠约 20.3 ms。两条采集使用独立整屏命令。该轮第二次展开原严格报告保留 `near_black_native` 与 `source_update_unverified`，宿主 MOV 无近黑帧。第 3 项仍待验收。

## 复验与恢复

八轮第二次展开均确认所有权交接，七轮在原观察窗口内取得原生内屏 PNG。只有一轮通过全部严格检查。八份原严格报告按原阈值和观察窗口重放一致。诊断构建临时改变采样间隔并增加渲染工作，结果用于定位来源。

本工作树 `.build/duo-aux-subtree.3e2lq6qm/` 保存诊断源码和逐轮证据。第 8 轮完整子树在 `runs/watch-recording-8/round-1/motion/folddisplay.log` 的 `[DEBUG-subtree-raw]` 行，渲染与提交回调在 `round-1/motion/samples/0-2-open/server-live-log.json`，像素在 `paired-png/`。配对结果在 `observations.json`。整屏黑帧的诊断库 SHA-256 前缀为 `e43bf091` 和 `9a0d15bb`。宿主与 vphoned 的 SHA-256 和上一轮一致。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
lab=.build/duo-aux-subtree.3e2lq6qm
run="$lab/runs/watch-recording-8"
node "$lab/compare-subtrees.mjs" "$lab"/runs/watch-recording-{1,2,3,4,5,6,7,8}
node "$reg/f5-png-pixels.mjs" "$run"/paired-png/*.png "$run/round-1/motion/samples/0-2-open/guest-19.png"
node "$reg/f5-source-report.mjs" "$run/round-1" --require-native-continuity
zsh VPhoneDaemon/Tests/run-display-capture-tests.sh
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-recording-timeline-tests.sh
```

原生捕获单测和宿主时间线 23 项回归通过。独立 VM 恢复了普通 FoldDisplay `4de0ac95`，冷启动核对根卷只读与诊断开关为 0，正常关机。作为复制来源的原停机副本目录及五个状态文件的 inode、大小和修改时间核对一致。两个副本的状态文件均无打开句柄。证据见 `verify-subtree/` 和 `source-{before,after}.stat`。
