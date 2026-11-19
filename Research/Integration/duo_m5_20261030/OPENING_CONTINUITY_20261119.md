# 第 3 项 · 展开时的显示连续性

专用分支 `codex/duo-opening-continuity-20261119` 从 `76fb9c6d` 建立。将原工作区已有的 FoldDisplay 持帧候选、双来源切换回归和目标面板采样时间报告移入专用工作树。面板合成帧接替内屏页时，候选在同一 Core Animation 事务中设置父层内容并清空旧子层。构建出的 arm64e 动态库与三轮正式验收保存的动态库 SHA-256 均为 `22e6dc7e0518cdf895b6c0d3380152cd9ef9e19c2a2eea32629587a2e5bd1a45`。

## 正式轮次

用原参数重放 `duo-opening-switch-20261119/watch-recording-{1,2,3}/round-1`。三份报告与归档逐字节相同，严格模式退出码均为 1。18/18 次交接确认，展开严格通过 5/9。一张目标内屏 PNG 近黑，宿主 MOV 近黑帧为 0。

新增的离线工具顺序解码 MOV，逐帧核对归档 PTS，再读取 Safari 测试页的动画数字。数字必须与色块位置、同轮页面回报过的编号相符。数字识别失败或色块不符的帧记为未知。`pageReceipts` 来自测试页绘图后发给宿主的 HTTP 请求，时间通过该轮已有时钟原点换算为 MOV PTS；它只记录宿主收到请求的时刻。下表的帧号是页面内容标识；多笔提交可以使用同一帧号。

| 正式轮次 | 展开重复区间（MOV PTS，秒） | 测得的画面 |
| --- | --- | --- |
| 1 | 9.000000–9.200000 | 两张离场面板 PNG、全部 7 张 MOV 均为 45，区间内没有新的页面回报。 |
| 2 | 22.966667–23.133333 | 区间内 6 张 MOV 均未读到可靠帧号。页面回报 183。 |
| 3 | 23.965000–24.133333 | 全部 6 张 MOV 均为 190；页面回报 191、192。区间后 MOV 在 24.166667 s 仍为 190，24.198333 s 为 191，24.235000 s 为 193。 |

第 3 轮第二次展开的目标内屏 `guest-18.png` 为 190，`guest-19.png` 为 191。按原时钟校准及各自 RPC 边界，后者的渲染区间为 24.040428–24.184584 s，跨过重复区间末端。用该图不能证明编号 191 已在重复区间结束前出现在目标面板。原生命周期记录将持帧撤除日志定位在请求后 1214–1252 ms，该段重复从约 1552 ms 开始。日志记录的是客体发出撤除操作的时间，渲染服务器实际采用它的时刻未知。

## 带诊断采样的对照

- `duo-opening-aux-transaction-20261119/watch-recording-1` 的第二次展开中，留存的内屏页提交像素与重复区间之后 22.533333 s 的 MOV 均读到 184。
- `duo-opening-aux-after-black-20261119/watch-recording-1` 的首次展开中，generation 3 的 LCD 持帧提交 `4c623c37…` 的像素为 45，后续提交 `d9100247…` 和 `9d2a1f77…` 均为 46。8.100000–8.300000 s 的七张宿主 MOV 均为 46；8.333333 s 的下一张为 45。已确认一次画面编号倒序。该样本中的早期提交与后续录像帧显示相同编号，缺少唯一的合成提交标识，仅凭该次录像无法确定倒序帧对应的具体提交。
- 在历史 263 ms 样本中（`duo-opening-root-power-20261119/watch-recording-2`），重复区间的九张 MOV 均未读到可靠帧号，其后依次读到 181、181、183。该记录仍不能指认历史第二笔提交对应的宿主帧。

上述历史重放没有新增冷启动。后续独立 VM 的逐帧对照见下文。首张近黑内屏 PNG 仍缺少与整屏输出同帧的服务端图层状态；上述动画编号未确定其原因。

## 回归

在本工作树执行。变量 `archive` 指向保存原始实验目录的 `.build`。输出目录须为新目录。

```zsh
make -C VPhoneGuestComponents test-fold-display-panel-power test-fold-display-samples test-fold-display-wake test-hinge
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-recording-timeline-tests.sh
reg=Research/Integration/duo_m5_20261030/Regression
zsh "$reg/test-f5-animation-replay.zsh" "$archive" .build/opening-tick-regression
```

四组组件回归通过。将面板接替时清空子层的条件局部还原后，双来源用例在旧页仍存在的断言处失败；恢复候选后通过。录制回归在沙箱内返回 AVFoundation 编码错误 `-11834`，同一命令在宿主环境通过，实际 MOV 保留了 320 ms 采集间隔，22/22 项报告回归通过。五组归档动画帧号断言覆盖可辨内容、未知内容、内屏与宿主的帧号变化，以及带诊断采样的倒序。每次重放均检查解码帧总数及 PTS。

## 展开时过渡图层的来源与实际呈现

原始 46 → 45 样本中，客体日志的 `hold_source` 与 `hold_close_dissolve` 均指向 IOSurface 41。中间已有更新的面板提交，宿主连续七帧显示 46，再显示 45。旧版 `vpCrossfadePanelHoldSwap` 只在合盖时选用最近提交的面板帧。展开时它将起始截图放入最新画面上方的图层，并在 300 ms 内淡出。修复让展开也选用已提交的面板帧，将其移出复用池，直到淡出完成。尚无面板更新时仍使用起始截图。

使用可启动宿主和同一独立 Duo VM 副本，依次部署修复前诊断构建、修复后诊断构建和无标识修复构建。诊断构建将提交序号写入 IOSurface 两行互补的像素，并记录提交类型、代次和表面编号。逐帧解码宿主 MOV，只接受同步字节、校验字节、对比度和客体记录均吻合的序号。混合或未能识别的帧在原始 JSON 中保留为空值。同期宿主 JPEG 的采样较稀疏，未独立捕获完整倒序。下表编号均为本次运行的提交序号。

| 构建 | 展开代次 | 过渡图层选用的提交 | 可辨宿主帧数 | 呈现结果 |
| --- | --- | --- | ---: | --- |
| 修复前 | 3 | 起始帧 4 | 11 | 未观察到倒退 |
| 修复前 | 7 | 起始帧 55 | 32 | 23.263333 s 显示 63，23.296667 s 回到 55，共两帧显示 55 |
| 修复前 | 11 | 起始帧 94 | 22 | 36.861667 s 显示 102，36.896667 s 回到 94，共四帧显示 94 |
| 修复后 | 3 | 面板帧 8 | 14 | 宿主显示 8，全部可辨帧顺序正常 |
| 修复后 | 7 | 面板帧 60 | 23 | 宿主先后显示 59、60、61，全部可辨帧顺序正常 |
| 修复后 | 11 | 面板帧 102 | 12 | 宿主显示 102，全部可辨帧顺序正常 |

修复前代次 11 还读到了 Safari 页面内容倒退。36.630000 s 的提交 96 显示页面编号 319，36.896667 s 的提交 94 显示 318。中间可辨别提交 102，其页面数字未能识别。修复后的三次展开共识别 49 帧。逐帧对照包含两组共 114 张可识别帧的原始时间戳。[展开逐帧记录](Regression/opening-veil-presentations-20261119.tsv)

无标识构建的 FoldDisplay SHA-256 为 `4de0ac95850bb5e9a8efe5f4c78d7ed1fa0ef08c2e50412dc690df42872f340c`。同一 VM 的六次交接全部确认，三次合盖均通过严格检查，三次展开有一次通过。第二次展开在观察窗口中缺少目标面板原生样本，来源更新和方向均无法核实。第三次展开取得一张近黑原生图，来源更新未通过检查。整轮宿主 MOV 的近黑帧为 0。三轮 VM 均正常退出，退出码为 0。后续已查到跨窗口采样及黑帧前后的面板身份、内屏页提交和宿主录像时间。该轮 FoldDisplay 未加标识，配套 daemon 含有独立诊断入口。见[原生采样定向复验](OPENING_NATIVE_20261120.md)。

### 回归与原始证据

单元用例 `testOpeningVeilUsesLastSubmittedPanelFrame` 在旧逻辑的图层内容断言处失败，修复后通过。它同时检验尚无面板更新时的回退和用于淡出的表面移出复用池。面板电源、画面采样、唤醒、铰链和宿主录制时间线回归均通过。诊断标识只在单独编译的测试动态库中启用。用修复工作树重建的诊断动态库与实测版本逐字节相同。

本工作树的 `.build/present-id/runs/{old,fixed,final}/round-1/` 各保留录像、客体日志、原生采样和严格检查报告。诊断版本的 MOV 与 JPEG 分别解码，两套独立输入仅按各自捕获的像素确认提交。以下命令重放同一份录像并核对归档表。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
lab=.build/present-id
for mode in old fixed; do
  node "$reg/f5-submit-frames.mjs" "$lab/runs/$mode/round-1" > "$lab/$mode-mov.json"
  node "$reg/f5-submit-frames.mjs" "$lab/runs/$mode/round-1" --host-samples > "$lab/$mode-jpeg.json"
done
node "$reg/verify-f5-opening-rollback.mjs" "$lab/old-mov.json" "$lab/fixed-mov.json" |
  diff "$reg/opening-veil-presentations-20261119.tsv" -
```
