# 展开时的内屏原生采样

本次重放对象为 `.build/present-id/runs/final/round-1` 的第二、第三次展开。该轮的 FoldDisplay 没有像素标识，SHA-256 前缀为 `4de0ac95`。核对运行中的 daemon 哈希及对应源码后确认，配套 `vphoned` 为旧实验使用的 `f1037665`，包含可选的内屏诊断逻辑，该轮日志未记录逐次布局查询或分层读数。下文分别记录已校准的渲染区间、宿主录像的实际 PTS 和诊断对照。

## 第二次展开为何没有窗口内的内屏图

原生 PNG 串行采集。下表的时间以展开请求发出为零点，单位为 ms。渲染区间由客体单调时钟校准，并与 RPC 起止边界取交集。末笔请求完成后，采样器已到停止时间。

| 原生图 | 缓冲区对应的面板 | RPC 发出／返回 | 渲染区间 | 来源绑定尝试数 |
| --- | --- | --- | --- | ---: |
| guest-9 | LCD | −21／78 | 4–66 | 1 |
| guest-10 | LCD | 94／299 | 114–233 | 1 |
| guest-11 | LCD | 316／791 | 329–435 | 1 |
| guest-12 | 内屏，ID 7 | 807／2600 | 2170–2276 | 2 |

观察窗口在 1989 ms 结束。最后一次请求跨过窗口，第一次渲染后对来源的校验未通过，重试后才取得首张身份稳定的内屏图。实际成功渲染耗时 48 ms，图片上能读到页面编号 198。旧 daemon 只上报最终一次渲染的起止和尝试数，无法将此前超过 1.3 秒的等待精确分摊给第一次绑定、渲染后查询或重试前查询。同轮独立方向请求也用了 1192 ms，返回 `degrees=null`；它没有提供实际旋转的证据。

用独立 VM 计时构建在取得两张有效内屏 PNG 的请求中，分别记录到四次连续布局查询。第二次展开的顺序为 LCD（96 ms）、内屏（111 ms）、内屏（55 ms）、内屏（54 ms）。第三次展开分别为 52、53、56、53 ms。源代码表明，从原始快照到重试渲染之间存在对同一已确定面板的重复查询。这些读数来自后续冷启动，不能用于还原历史请求缺失的明细。

修复让首次渲染后的有效新面板身份直接用于重新渲染。重试仍须取得匹配的渲染后身份。对不可用的布局重新发现面板，对连续两次切换拒绝返回图像。PNG 也使用已有的连续采样布局读取入口，首次等候间隔为 8 ms，布局观察期限不变。旧诊断 daemon 已使用 8 ms，该差异不解释归档失败。

## 第三次展开的纯黑图

`guest-20.png` 来自 LCD。`guest-21.png` 在客体 uptime 48.144969–48.162532 s 渲染，渲染前后的来源均为 ID 7、同一硬件 UUID、同一内屏几何和纵向姿态，只有一次绑定。2007 × 2853 个像素逐个解码，全部 RGB 为 0、alpha 为 255。在校准后的 427–501 ms 区间，宿主录像有两帧，PTS 为 35.666667 和 35.701667 s，两帧都可见，亮度摘要也不同。

此时客体持帧层仍在提交 LCD 图像。该代次首次记录到有内容的内屏页提交在 uptime 48.296201 s，晚于纯黑原生图渲染结束约 134 ms。`guest-22.png` 和 `guest-23.png` 的来源仍为同一内屏，页面编号分别为 322 和 324。已确认黑帧时捕获来源身份完成切换，首次有效内屏页和可辨页面出现在其后。新来源在黑帧之前是否已经实际呈现了同一个 Safari 动画编号，原记录缺少证据。

该次 `source_update_unverified` 对应较早的 180–347 ms 宿主录像重复段。期间测试页上报 319 和 320，只有一张可归属到 LCD 的原生图，没有两张稳定、可见、可比较的目标内屏图。这个严格判定和 427–501 ms 的纯黑帧独立。第二次展开的两个重复段也没有窗口内可归属内屏的图，测试页回报不能替代已呈现的内屏像素。

## 回归与独立 VM

普通 daemon 对照轮（`d76d8f71`）另揭示了验收工具的时钟问题。旧报告直接用宿主墙上时间匹配客体的日志，所测六次交接均输出 `log_mismatch`。使用同一次启动、同一次展开或合盖的客体单调时钟所有权事件校准后，在原录像和原 PNG 上六次均通过。报告仍核对所有权日志以及前、后面板，新增回归覆盖错误启动标识、相反所有者、窗口之外的事件及错误面板。对没有启用时钟与持帧跟踪的历史记录保留原匹配方式。

正式修复版使用 `vphoned` 的 SHA-256 `9eda5f97f73b1d3479d7172838a3f9c39fd27da4ac290b1b5f0c9f83c7122a07` 和原无标识 FoldDisplay `4de0ac95`。每轮记录前核对运行中的 daemon、客体库清单及根卷只读状态，正常关机后记录退出码和状态文件句柄。

| 无标识冷启动轮次 | 三次展开窗口内的目标原生图数 | 展开严格通过 | 目标纯黑 PNG | 重复段内来源更新未证实的展开 |
| --- | --- | ---: | ---: | ---: |
| 1 | 9、5、11 | 0/3 | 1 | 3 |
| 2 | 9、4、11 | 0/3 | 0 | 3 |
| 3 | 10、8、11 | 2/3 | 1 | 1 |
| 4 | 10、7、14 | 1/3 | 0 | 2 |

四个不同的启动 UUID，24/24 次交接确认，原生采样不可用和宿主 MOV 近黑均为 0。12/12 次展开都在原观察窗口内获得内屏原生样本，3/12 次展开通过全部严格检查。两张目标黑帧逐像素均为 RGB=0、alpha=255，发生在已有来源更新未验证的两次展开。最终恢复工作树修复版 daemon 和无标识 FoldDisplay，VM 正常退出，退出码 0，状态文件无打开句柄。

### 对已呈现内屏页的独立读回

另在只读诊断构建中从两个位置采样。第一组在原生捕获读到近黑像素后再读取整屏和内屏最近完成的页；四轮共十二次展开没有取得可归属到展开的目标近黑 PNG，合盖时的旧内屏读数未计入。第二组在持帧层每次读取内屏页时记录页面的亮度和透明度。三次展开的首次页面读取均成功，8 × 8 采样点最大 RGB 为 0、最小 alpha 为 255。分别相隔 27、61、18 ms 后发起的整屏读取，最大 RGB 均为 255，下一次内屏页读取也可见。从首次黑页读取结束到下一笔可见页读取开始，分别相隔 117、168、76 ms。两次渲染并非同一事务，不能从这组对照确定哪个图层产生原始纯黑帧。

两个位置的探针均只用于诊断，没有进入最终组件。保留未改写的纯黑 PNG 供严格检查。原始黑帧缺少该次整屏渲染所属事务的图层状态，具体产生黑态的图层或系统操作尚未查明。

### 重放命令

在独立工作树执行。逐帧 JSON 保留观察窗口以及末笔原生渲染范围内的每一张宿主 MOV 帧。重叠只表示时间相容。未观测到像素的区间保留为空。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
round=.build/present-id/runs/final/round-1
zsh "$reg/test-f5-native-opening-replay.zsh" "$round" "$(mktemp -d)/replay"
zsh VPhoneDaemon/Tests/run-display-capture-tests.sh
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-recording-timeline-tests.sh
```

原生捕获单测覆盖 PNG、亮度栅格、合法黑帧、连续切换、无效绑定、编码顺序和超时。宿主录制时间线的 23 项回归均通过，录制保留了 320 ms 的采集间隔。原始两次展开的逐帧输出位于归档工作树 `codex/duo-opening-continuity-20261119` 的 `.build/native-review/archived-regression/`。正式轮、计时对照和普通 daemon 对照的原始录像、PNG、客体日志与严格报告存放于同一工作树的 `.build/native-review/runs/`。

## 四轮正式录像的离线复核

本节在 `duo-integration-20261030` 工作树重放四轮正式修复版，输入为归档工作树的 `.build/native-review/runs/native-fixed-watch-recording-{1,2,3,4}/round-1/`。四份严格报告均与原报告逐字节相同，退出码均为 1。本次沿用原观察窗口和判据，仅分析归档，不启动 VM。

### 两张纯黑内屏 PNG

两张图均来自第二次展开、持帧代次 7。各自渲染前后的布局均为该轮的内屏 ID 7，硬件 UUID 和纵向几何在渲染前后一致。全幅 2007 × 2853，逐像素均为 RGBA `(0,0,0,255)`。两份 PNG 的文件 SHA-256 相同，解码后的 BGRA SHA-256 也相同（`5288fe15e861d348fc258ce488d46e76dedf3e50e9106ae9882bbc46cf160014`）。

| 正式轮次 | 黑图和绑定次数 | 黑图渲染区间（客体 uptime s） | 从黑图渲染结束到显示模式切换完成回调 | 从黑图渲染结束到下一张可见内屏 PNG 开始渲染 | 与黑图渲染时间相容的宿主 MOV PTS（s） |
| --- | --- | --- | ---: | ---: | --- |
| 1 | `guest-17.png`，2 次 | 37.559736–37.567260 | 148.5 ms | 149.2 ms（`guest-18.png`） | 22.500000、22.533333，均可见 |
| 3 | `guest-16.png`，1 次 | 36.790104–36.794293 | 77.5 ms | 156.9 ms（`guest-17.png`，Safari 编号 181） | 22.400000、22.433333，均可见 |

两次内屏所有权交接分别早于黑图渲染开始约 308 和 432 ms。两次内屏点亮日志均先记录 0→1、随后记录 1→1，位于黑图渲染之前。两次黑图渲染前后均有同代次 `hold_frame_update`，日志来源为 LCD；该代次均未记录 `inner_hold_page`，随后在可见内屏 PNG 开始渲染之后请求释放持帧层。纯黑帧在一次绑定和两次绑定的请求中均出现。

正式捕获路径将清零后的 BGRA 表面交给 `CARenderServerRenderDisplay`，并拒绝仍全为零的表面，之后才进行 PNG 编码。历史窗口遮挡对照在另一冷启动中独立渲染出相同的黑色栅格，其中一次与当轮正式 PNG 的渲染区间重叠 3.143 ms。该对照支持内屏整屏读回能够在 PNG 编码之前产生这种黑色。黑色栅格的摘要相同只能确认像素一致。当前两张 PNG 缺少各自渲染事务的原始表面、服务端层树及遮挡状态，具体产生黑色的图层或服务端合成路径仍未查明。[历史同阶段读回与遮挡对照](OPENING_HOSTS_20261119.md#正式黑页渲染与窗口层级的时间对照)

两张黑图的渲染区间均完整落在各自的非黑 MOV 重复区间。将首帧和末两帧与邻近 PNG 按归一化坐标做 64×64 面积采样，MOV 与前一张 LCD PNG 的 RGB 平均绝对差分别约为 1.18 和 1.17（通道范围 0–255），与下一张可见内屏 PNG 的差分别约为 156.21 和 46.33。两轮各有 3 张和 4 张宿主 JPEG 的采样请求完整落入重复区间，其画面与对应 LCD PNG 的差均约为 1.05。重复结束后的首张 MOV 均为 PTS 22.733333 s，距对应可见内屏 PNG 的差降为 3.24 和 2.19。两条宿主采集路径都支持重复区间内仍显示接近先前 LCD 的画面；像素相似度无法确定宿主消费的具体提交或图层。

### 录像重复区间内的更新证据

四轮的 12 次展开中，9 次各有一个至少 150 ms 的非黑录像重复区间。全尺寸解码这些区间的 105 张 MOV 帧。相邻帧 PTS 最大间隔为 41.666 ms，RGB 最大单通道差值为 6/255。降采样亮度摘要相同的区间也含有不同的完整像素摘要，完整解码仍只测得小幅变化。

| 冷启动／展开 | 重复时长（ms） | MOV 帧数 | 区间内完整的原生内屏样本 | 其他证据 |
| --- | ---: | ---: | --- | --- |
| 1／1 | 166.7 | 6 | 0 | 6 张 MOV 与两张 LCD PNG 均读到 Safari 编号 46 |
| 1／2 | 631.7 | 20 | 1 张纯黑 | 下一张可见内屏 PNG 的渲染时间界跨过重复末端 |
| 1／3 | 166.7 | 6 | 0 | 一张可见的 LCD PNG |
| 2／1 | 430.0 | 14 | 0 | 四张可见的 LCD PNG |
| 2／2 | 500.0 | 16 | 0 | 一笔可见内屏持帧提交完整落在区间内 |
| 2／3 | 235.0 | 8 | 1 张可见 | 重复后的 MOV 先后三帧读到 316、318、318 |
| 3／2 | 633.3 | 20 | 1 张纯黑 | 下一张可见内屏 PNG 的渲染时间界跨过重复末端，重复后 MOV 读到 181、183、183 |
| 4／1 | 198.3 | 7 | 0 | 7 张 MOV 与两张 LCD PNG 均读到 Safari 编号 46，页面上报过 48 |
| 4／2 | 235.0 | 8 | 0 | 三笔可见内屏持帧提交的时间界与末段重叠，均跨越区间末端 |

第 2 轮第 2 次展开的录像重复区间为请求后 364.2–864.2 ms，可见内屏持帧提交日志的校准区间为 718.8–775.0 ms，8×8 采样最大 RGB 为 255。下一笔内屏持帧提交的时间下界为 901.5 ms，已在重复区间之外。这说明重复期间至少有一笔可见内屏页提交给持帧层。日志只记录采样最大值、透明度范围与表面 ID，无法比较两笔提交完整内容，也没有宿主呈现回执。用每轮同一启动的 60 个时钟样本求偏移交集复核后，9 个区间内的样本归属和更新判定均相同。**9 个区间都缺少两次可按原判据证实内容不同的可见内屏读回，第 3 项仍待验收。**

### 本轮离线重放

在 `duo-integration-20261030` 工作树执行，详细输出位于 `.build/duo-opening-review.Mr4vf0rB/`。以各轮 `movie-alignment.json` 的重复区间为输入，逐个调用 `f5-frame-detail.mjs` 的 `inspect`，输出为 `movie-detail-{1,2,3,4}.json`。完整像素与 JPEG 对照以 FFmpeg `scale=64:64:flags=area,format=rgb24` 输出后计算通道平均绝对差；对应 PTS、请求区间和差值保存在 `black-round-pixel-comparison.json` 和 `black-round-host-jpeg.json`。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
runs=../duo-opening-continuity-20261119/.build/native-review/runs
out=$(mktemp -d "$PWD/.build/duo-opening-review.XXXXXXXX")
swiftc -module-cache-path "$out/swift-cache" -parse-as-library "$reg/F5AnimationFrames.swift" -o "$out/read-frames"
for n in 1 2 3 4; do
    round="$runs/native-fixed-watch-recording-$n/round-1"
    refs=()
    if (( n == 1 )); then refs=("$round"/motion/samples/0-2-open/guest-{16,17,18,19}.png); fi
    if (( n == 3 )); then refs=("$round"/motion/samples/0-2-open/guest-{15,16,17,18}.png); fi
    code=0
    node "$reg/f5-source-report.mjs" "$round" --require-native-continuity > "$out/strict-$n.json" || code=$?
    [[ $code == 1 ]] && cmp "$out/strict-$n.json" "$round/source-report.json" || exit 1
    "$out/read-frames" "$round" "${refs[@]}" > "$out/animation-$n.json" || exit 1
done
for n in 1 3; do
    node "$reg/f5-native-opening.mjs" "$runs/native-fixed-watch-recording-$n/round-1" 0-2-open > "$out/black-$n.json"
done
node "$reg/f5-png-pixels.mjs" \
    "$runs/native-fixed-watch-recording-1/round-1/motion/samples/0-2-open/guest-17.png" \
    "$runs/native-fixed-watch-recording-3/round-1/motion/samples/0-2-open/guest-16.png" > "$out/black-pixels.json"
jq -e 'length == 2 and all(.[]; .pixels == 5725971 and .minAlpha == 255 and .maxAlpha == 255 and .maxRGB == 0)' "$out/black-pixels.json"
```
