# 第二次展开的整屏读回、图层状态和帧标识

在 `duo-integration-20261030` 上使用 iOS 27.1 的独立 APFS 副本。每轮复用 Safari 动态测试页，保留首次展开和合盖作准备，第二次展开为诊断目标，末次合盖用于还原姿态。运行 `vphone-vm` 的 SHA-256 为 `120957620766af69553703ccf9d2417f3a3398fc34dc2884ba04f74d454a8b88`，与已验证宿主逐字节一致。运行的 `vphoned` 为 `9eda5f97f73b1d3479d7172838a3f9c39fd27da4ac290b1b5f0c9f83c7122a07`。

## 整屏读回和图层状态

诊断库在 SpringBoard 主线程回调中读取内屏场景根下面的宿主层，随后向 `CARenderServerRenderDisplay` 请求内屏整屏，读回表面后再次检查宿主层。图层记录包括上下文 ID、窗口类、层序、有效不透明度、裁剪范围和遮罩。探针同时读 `CARenderServerGetFrameCounterByIndex` 的索引 0 和 1。计数、图层和整屏像素各自记录。独立请求之间没有原子版本绑定。

| 录制目录 | FoldDisplay SHA-256 前缀 | 诊断整屏样本 | 原生内屏 PNG 数 | 第二次展开严格报告 |
| --- | --- | --- | ---: | --- |
| `watch-recording-3` | `3a06bad5` | 1 张纯黑，下一张可见；探针未找到嵌套的场景根 | 2 | 336.7 ms 的重复区间内更新未证实 |
| `watch-recording-4` | `8c80bfc7` | 3 次，均可见并取得前后图层状态 | 7 | 通过 |
| `watch-recording-5` | `8c80bfc7` | 5 次，均可见并取得前后图层状态 | 5 | 通过 |
| `watch-recording-6` | `8c80bfc7` | 6 次，均可见并取得前后图层状态 | 4 | 通过 |

### 纯黑产生在 PNG 编码之前

第一次有效录制中，第二次展开在内屏所有权交接后 313.6 ms 开始诊断整屏渲染，客体 uptime 区间为 33.454448–33.460082 s。日志在 PNG 编码前从返回的 IOSurface 读到 8×8 采样点最大 RGB 为 0、最小 alpha 为 255。导出的 `vphone-f5-sync-7-0-full.png` 解码后 5,725,971 个像素全部为 RGBA `(0,0,0,255)`。这次复现确认整屏渲染返回的像素已是黑色。

该渲染的校准区间为宿主 MOV PTS 22.022505–22.082729 s。时间相容的两张 MOV 帧位于 22.033333 和 22.066667 s，均可见。该轮的重复区间开始于 22.098333 s，晚于黑色整屏渲染上界。原生采样器在该轮第二次展开取得的两张内屏 PNG 均可见，两者和探针独立读取。

修正查找后，14 次读取各自的前后宿主层清单一致，分别有 17 或 19 个宿主。可见的整屏读回时，`SBWindowSceneAuxiliaryContentWindow` 的宿主层有效不透明度也为 1。判断遮挡还需该帧的单层像素。两版探针读取的索引 1 均为 0。黑色读回前后索引 0 均为 1192，该值未与内屏绑定。黑色样本缺少图层状态，带图层状态的样本未读回纯黑。**本轮未取得同一内屏合成帧的整屏像素和图层状态，具体产生黑色的图层仍未查明。** [此前的辅助内容窗口对照](OPENING_HOSTS_20261119.md#辅助内容窗口的时间对照)

## 客体提交和宿主呈现

另用带像素标识的 FoldDisplay 构建 `afe49e85` 录制两轮。标识写在持帧路径将要提交的表面上。同一次启动内用代次、表面 ID 和日志顺序将标识关联到提交后的 `inner_hold_page` 或 `hold_frame_update`，再从 MOV 和 JPEG 解码标识。校验不通过的宿主帧保留为未知。提交的时间上下界包含主客体时钟偏移的不确定性。

第一轮第二次展开（代次 7）有一段 235.0 ms 的重复，MOV PTS 为 22.031667–22.266667 s。区间的 8 张 MOV 帧均解码为提交 **59**。客体日志将 59 绑定到 LCD 持帧表面 72，同一表面也被选作展开淡出层。第一笔记录到的可见内屏页提交 **61** 的校准下界是 22.278496 s，晚于重复末端 11.8 ms。同代次共记录 10 笔可见内屏页提交（61–70）。MOV 在区间结束后分别于 22.433333、22.466667 和 22.500000 s 首次读到内屏页标识 68、69、70。第二次展开的 JPEG 采样解码到 59、60 和 72。

第二轮第二次展开没有满足原门槛的重复区间。原生采样器的 `guest-19.png` 再次得到 5,725,971 个全黑、不透明像素，来源前后均绑定内屏 ID 7。该渲染时间与 PTS 22.406667 和 22.441667 s 的两张宿主帧相容，两张均解码为 LCD 持帧提交 **75**，对应表面 38。该代次没有记录到 `inner_hold_page`。这次黑图与上一轮的 235 ms 重复来自不同启动。

此次标记对照能确认第一轮的重复区间持续呈现同一笔 LCD 提交，以及后续三笔内屏页提交在 MOV 中的对应帧。原严格报告仍保留第一轮的 `source_update_unverified` 和第二轮的 `near_black_native`。第 3 项继续待验收。

## 运行和证据

前两次录制准备分别遇到宿主自动同步普通资源、`/tmp` 与 `/private/tmp` 的套接字路径校验不一致，两次均未进入有效采样。将诊断库配入本地测试 Bundle，并以规范路径启动后重跑。第一版探针的可见 PNG 超过单次 RPC 读取上限，第二版按偏移分段导出。第一版的完整黑色 PNG 和 MOV 均已导出。各次成功录制分别以同一录像起点、原亮度阈值和原严格判据重放。

六份 `f5-source-report.mjs --require-native-continuity` 的重放输出及退出码均与采集时一致，确认交接 24/24。两轮的 MOV、JPEG 标识和第二次展开时间对照各自重放一致。`node --test` 执行 `test-f5-source-report.mjs` 与 `test-f5-handoff-report.mjs`，11/11 项通过。

探针源码、日志、对照 PNG、实际 PTS 和原生报告在本工作树 `.build/duo-frame-capture.3BZXLeO7/`。整屏和图层来自 `capture-runs/`，逐轮校准及摘要在 `capture-summary.json`。标识录像与原生采样来自 `tagged-runs/`，逐帧解码和提交校准分别见 `tagged-*-mov.json`、`tagged-*-jpeg.json` 和 `tagged-*-second-open.json`。

从本工作树重放标识录像和两张纯黑 PNG。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
lab=.build/duo-frame-capture.3BZXLeO7
out=$(mktemp -d "$PWD/.build/duo-frame-replay.XXXXXXXX")
for n in 1 2; do
    round="$lab/tagged-runs/watch-recording-$n/round-1"
    node "$reg/f5-submit-frames.mjs" "$round" > "$out/tagged-$n-mov.json"
    node "$reg/f5-submit-frames.mjs" "$round" --host-samples > "$out/tagged-$n-jpeg.json"
    node "$lab/verify-tagged.mjs" "$round" "$out/tagged-$n-mov.json" > "$out/tagged-$n-second-open.json"
done
node "$reg/f5-png-pixels.mjs" \
    "$lab/capture-runs/watch-recording-3/paired-png/vphone-f5-sync-7-0-full.png" \
    "$lab/tagged-runs/watch-recording-2/round-1/motion/samples/0-2-open/guest-19.png"
```

独立副本已恢复普通 FoldDisplay `4de0ac95` 并经冷启动核对根卷只读、诊断开关为 0、客体库清单匹配基线。最后一次正常关机退出码为 0，状态文件无打开句柄。作为复制来源的原停机副本目录、磁盘、NVRAM、SEP 存储及两项配置的 inode、大小、修改时间前后核对一致。证据见 `verify-baseline/`、`source-{before,after}.stat` 及 `final-handles.txt`。
