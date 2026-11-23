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

## SpringBoard 写入路径与修复

独立 VM 的后续写入追踪限于 `SBWindowSceneAuxiliaryContentWindow` 及它自身的 `CALayer`。内屏辅助窗口先收到 `setBackgroundColor:`，同一调用内窗口层收到不透明黑色。`SpringBoard.framework` 的调用方返回地址为 `__TEXT + 0x3132b4`，反汇编对应 `-[SBWindowSceneAuxiliaryContentController _updateAuxiliaryContentWithContinuationLockProvider:]` 内调用 `setBackgroundColor:` 的下一条指令。这次追踪与上文的提交 392 来自不同冷启动，建立了同一窗口属性的 SpringBoard 写入路径。

追踪轮中，第一次合盖时客体 uptime 27.589160 s 写入黑色，27.708555 s 所有权交给外屏，随后又收到三次黑色写入。第二次展开于 34.186344 s 再写入黑色，34.336531 s 收到清除调用，34.523702 s 所有权交给内屏。这一轮未出现黑图。上一轮的同次服务端读回确认，原生清除也可能晚于内屏交接。

FoldDisplay 在清醒状态下，先在目标为内屏的展开预检清除该辅助窗口的不透明纯黑背景，再在交接给内屏时清除可能重新写入的背景。清除经窗口的 `setBackgroundColor:` 提交，禁用隐式动画。两处均限定为内屏场景内的同类窗口，并沿用已有的熄屏和点亮后一秒保护。回归覆盖展开预检、预检后重写、合盖目标、其他窗口、非不透明纯黑背景、熄屏和刚点亮。新增断言在旧 FoldDisplay 失败，应用修复后通过。

## 修复后的冷启动复验

先用从生产源码单独编译的候选 `386a5ff4` 连续执行三轮，每轮冷启动后运行 Safari 动态页面和同一次宿主录像 `MOV`，每轮三次展开、三次合盖。该构建额外链接了 IOSurface、QuartzCore 和 ImageIO。随后用仓库 Makefile 构建的候选另行复验。严格报告使用原采样窗口和阈值。

| 冷启动目录 | 确认交接 | 展开严格通过 | 窗口内内屏原生 PNG | 目标原生近黑帧 | 宿主近黑帧 |
| --- | ---: | ---: | ---: | ---: | ---: |
| `watch-recording-2` | 6/6 | 3/3 | 27 | 0 | 0 |
| `watch-recording-3` | 6/6 | 1/3 | 26 | 0 | 0 |
| `watch-recording-4` | 6/6 | 1/3 | 30 | 0 | 0 |
| `watch-recording-5`（Makefile 构建 `afcc1285`） | 6/6 | 3/3 | 31 | 0 | 0 |

四轮合计确认交接 24/24，12/12 次展开在原观察窗口内取得内屏原生 PNG，合计 114 张。目标原生截图和宿主 MOV 均无近黑帧，原生读回无不可用，方向检查通过。12 次展开均记录 `inner_auxiliary_background_cleared`，严格通过 8/12。Makefile 构建的 6 次交接均通过严格检查。

整个观察窗口内每次展开均取得不同的可见内屏亮度读回。其中四次展开报告 `source_update_unverified`。对应的四段宿主重复区间持续约 167–365 ms，均没有一张完整渲染时段落在区间内的内屏 PNG。

按客体 uptime 校准持帧日志后，四段中有三段在首笔非黑 `inner_hold_page` 的时间下界之前结束。`watch-recording-3` 的第二次展开中，重复区间为请求后 424–624 ms，首笔非黑内屏持帧提交区间为 632–687 ms，首张身份稳定的可见内屏 PNG 渲染区间为 797–866 ms。同轮第三次展开的首笔非黑内屏持帧提交区间 322–377 ms，完整落在 225–391 ms 的重复区间内。普通追踪只记录客体提交，不含宿主画面中的提交标识，无法确认该区间呈现了哪笔提交。第 3 项仍待验收。

以候选 `386a5ff4` 运行锁屏常亮回归。无折叠对照保持常亮，6/6 次姿态切换前后均为锁屏和 `screen_off`，`hasBlankedScreen` 与 `panel-dark` 状态均为 1。6/6 次所有权交接确认，未记录清除黑色背景。熄屏和刚点亮的分支另由 FoldDisplay 单测覆盖。

## 修复回归命令与证据

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
lab=.build/duo-aux-fix.G755Oi1N
make -C VPhoneGuestComponents OUT="$PWD/$lab/make" \
    "$PWD/$lab/make/stage/folddisplay/libvphonefolddisplay.dylib"
make -C VPhoneGuestComponents test-fold-display-wake test-fold-display-panel-power
zsh VPhoneDaemon/Tests/run-display-capture-tests.sh
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-recording-timeline-tests.sh
node --test "$reg/test-f5-source-report.mjs" "$reg/test-f5-handoff-report.mjs"
for n in 2 3 4 5; do
    round="$lab/runs/watch-recording-$n/round-1"
    node "$reg/f5-hold-report.mjs" "$round"
    node "$reg/f5-source-report.mjs" "$round" --require-native-continuity
done
```

FoldDisplay 唤醒和面板电源单测、原生捕获单测、宿主时间线 23/23 项、采样报告 11/11 项均通过。上文纯黑样本的基线重放仍报 `near_black_native` 与 `source_update_unverified`。`panel-before.log` 保存旧代码的失败断言，`baseline.json` 保存原黑图重放，`framework-nm.txt`、`update-auxiliary.asm` 和 `runs/watch-recording-1/round-1/motion/folddisplay.log` 保存写入调用的定位证据。`open-repeat-alignment.jsonl` 保存四个展开失败区间与客体提交的时间核对。`runs/watch-aod/` 保存锁屏常亮证据。

四份严格报告重放与原报告及退出码一致。独立 VM 已恢复基线 FoldDisplay `4de0ac95`，冷启动核对客体库清单、根卷只读及诊断开关为 0，正常关机退出 0。复制来源的目录与五个状态文件的 inode、大小和修改时间前后一致，两个副本均无打开的状态文件句柄。证据在 `restore/verify-aux-make/`、`source-{before,after}.stat` 和 `final-handles.txt`。

## 预热和原生效果的过渡范围

后续预热候选 `be7e5d7d` 将首个可见内屏持帧同步提交到交接路径。该版四轮录像可重放，展开严格通过 11/12、合盖 12/12，目标原生截图及宿主录像均无近黑帧。唯一失败的宿主重复区间跨越折叠请求，范围为请求前 121 ms 至请求后 179 ms。现有证据无法确定 Safari 页面的更新情况是否造成这段重复。

回归夹具复现了旧过渡的完成回调清除新一轮内屏预热，以及下一次折叠覆盖 SpringBoard 原始压暗与模糊开关。修复为每次原生过渡分配独立世代。内屏预热只接受当前过渡上下文的展开预检，过时的完成回调无法清理新的过渡。效果方向由 `swapTargetWindowScene` 判定。清醒展开只关闭当时开启的压暗与模糊开关，并在完成、被下一次过渡取代、屏幕变暗或超时后恢复原值。

仓库 Makefile 构建的 FoldDisplay `40e5c366` 在独立 Duo VM 复验三轮。三轮展开／合盖严格结果依次为 3/3 和 3/3、3/3 和 3/3、2/3 和 3/3。18/18 次交接确认，展开窗口内共取得 88 张内屏 PNG。所有方向检查通过，目标原生截图和宿主录像无近黑帧，截图无不可用。9 次清醒展开均依次记录关闭效果、预热、恢复效果，关闭和恢复的开关位均为 15。9 次合盖均未记录这些操作。

第三轮第二次展开在请求后 375–742 ms 出现约 367 ms 的宿主亮度摘要重复。重复区间内的原生外屏图 `guest-14.png` 与历史暗色外屏图的亮度摘要相同，完整像素解码最大 RGB 分量为 37。交接前的多笔外屏持帧以及交接时使用的淡出层，采样网格的最大 RGB 分量为 35。首笔非黑内屏持帧提交的校准区间为 694–748 ms，和宿主重复区间末尾重叠。首张内屏原生 PNG 在 901–962 ms 渲染。日志记录在重复开始前关闭四项根设置，并在完成回调中恢复。当前记录未绑定宿主帧与渲染提交，暗色外屏画面的具体图层及过渡读取的效果配置仍未查明。

旧代码的两项失败断言保存在 `.build/duo-fold-scope.PGQyoZzZ/` 的 `prewarm-before.log` 和 `effects-before.log`。修复后的 FoldDisplay 唤醒和面板电源单测、原生捕获单测、宿主时间线 23/23 项、采样报告 11/11 项均通过。使用上一节的严格报告和持帧报告命令重放同目录 `runs/watch-recording-{1,2,3}/round-1`，三份重放与原报告及退出码一致。

锁屏常亮回归的 6/6 次交接均确认，姿态切换前后保持锁屏和常亮，未触发预热和效果修改。独立 VM 已恢复基线 FoldDisplay `4de0ac95`，根卷只读、诊断开关为 0，正常关机。复制来源的状态文件元数据前后一致，两个副本均无打开的状态文件句柄。证据见 `runs/watch-aod/`、`restore/verify-fold-scoped/` 和 `source-{before,after}.stat`。

## 残留暗色外屏与持帧采样

重放 `d6551d32` 第三轮的第二次展开，原严格报告保留 `source_update_unverified`。将重复区间起点、中段、末端各一张 MOV 帧与同期原生外屏 PNG 缩放至 64×64 后比较，RGB 平均绝对差均为 1.18/255。重复区间之后的一张对照帧与这张 PNG 的差为 19.60/255。缩放像素支持暗色外屏图与这段宿主呈现的内容对应，当前录像未携带客体提交标识。

在独立 VM 的诊断轮记录 `SBContinuousFoldController` 的外屏和内屏效果。外屏效果控制器读取的四项开关位为 0，与根设置一致。外屏的渐变视图不透明度仍约为 0.95，模糊视图仍有一个滤镜。该轮的原生效果延迟方法带 `displayContentModeCoordinator:` 参数，对外屏返回 false，对内屏返回 true。原钩子只查找单参数签名。该方法的两个返回结果区分了原生延迟策略和外屏暗色输出。

第 4 轮第二次展开在客体 uptime 33.414379 s 读到外屏持帧采样最大 RGB 35。使用同一渲染队列和 `CARenderServerSnapshot`，以排除持帧自身上下文为基线，再依次排除外屏折叠效果窗口和辅助内容窗口。每个对照都是单独的服务端合成请求，最后一笔基线仍为暗色。

| 排除的上下文 | 客体 uptime（s） | 8×8 采样最大 RGB |
| --- | --- | ---: |
| 持帧 `357986914` | 33.417349–33.494061 | 35 |
| 持帧和外屏折叠效果窗口 `1843019429` | 33.504498–33.525063 | 255 |
| 持帧和外屏辅助内容窗口 `2257854785` | 33.536419–33.594784 | 35 |
| 持帧 `357986914` | 33.606050–33.616416 | 35 |

四次读回的最小 alpha 均为 255，目标表面的 seed 均已更新。对照将该次复现的暗色输出定位到外屏折叠效果窗口。窗口内部各子层对最终像素的贡献未单独测量。该诊断轮第二次展开仍有一段约 165 ms 的宿主亮度摘要重复，诊断额外渲染仅用于归因。

修复在清醒展开、外屏仍持有扫描输出且过渡上下文匹配时，从原生控制器读取该窗口的上下文。持帧采样按服务端的上下文排除模式绘制底下的实时内容，同时排除持帧自身。交接和过渡收尾撤下排除规则，世代检查拒绝已开始的旧采样。原生折叠窗口仍留在原合成树。iOS 27.1 的双参数效果延迟钩子只读取窗口身份，始终保留原生返回值。

早期候选 `f0b3e84c` 同时修改了双参数方法在清醒折叠时的返回值，三轮中的合盖严格通过 6/9。最终实现保留原生判断。对照未单独验证返回值与各合盖失败的因果关系。

早期候选第 6 轮的第二次展开仍有一个约 233 ms 的非暗色宿主重复区间，发生在持帧释放请求时间上界约 592 ms 之后。抽查区间内的 MOV 画面为 Safari 页面编号 189。同一时段宿主收到页面 190、191 的绘图回执。跨越区间起点的内屏 PNG 为 189，区间结束后的下一张内屏 PNG 和后续 MOV 画面均为 193。绘图回执记录页面执行，未携带服务端合成提交标识。这个区间的客体提交和宿主呈现之间仍缺少对应关系。

早期候选第 8 轮在两次展开的交换入口与 `hold_follow_owner` 之间各记录一笔最大 RGB 为 35 的未过滤外屏更新。回归在 `vpPanelHoldFollowOwner` 实际调用链上延迟内屏持帧的安装，复现此时采样队列重新读取原生外屏。最终实现将排除规则保留到内屏持帧安装结束，在这段交接期间继续显示最后一张已过滤的帧。

### 最终构建复验

仓库 Makefile 生成并通过严格签名检查的 FoldDisplay `ab2df245` 完成两轮有效冷启动录像。交接确认 12/12，展开 6/6、合盖 5/6 通过原严格检查。展开窗口内取得 70 张原生内屏 PNG。目标 PNG 和宿主录像无近黑帧。六次展开均实际使用了窗口排除，58 笔排除后的持帧更新中，8×8 采样最大 RGB 的最低值为 183。两轮均未复现最大 RGB 为 35 的暗色持帧更新或该暗色停帧。

第 15 轮第二次合盖在请求后 52–214 ms 有约 162 ms 的宿主亮度摘要重复，未取得完整落入区间的外屏渲染。该次所有权交换入口的校准范围为请求后 158–213 ms，合盖未使用该外屏效果排除路径。严格报告保留 `source_update_unverified`，第 3 项仍待验收。

第 9–12 轮宿主窗口标题只显示 `VPhone`，旧录像驱动拒绝启动。第 13 轮在同一独立进程上未能通过原生激活调用。补录前按宿主 PID、命令行里的独立 VM 配置和客体名称核对目标，通过该进程的原生菜单执行录制。第 14、15 轮均只有一个录像起点并按原参数出具报告。第 9–13 轮均未计入录像复验。

两份严格报告重放与原报告及退出码一致。外屏排除和交接竞态的旧断言分别保存在 `.build/duo-cover-source.uT5QfAcy/` 的 `cover-before.log` 和 `swap-before.log`。修复后的 FoldDisplay 唤醒和面板电源单测、原生捕获单测、宿主时间线 23/23 项、采样与标识报告 12/12 项均通过。完整对照见 `exclusion-contrast.jsonl`，最终复验见 `final-scope.json` 及 `runs/watch-recording-{14,15}/`。

锁屏常亮的 6/6 次交接确认，前后均保持锁屏和常亮，未使用外屏效果排除。独立 VM 已恢复基线 FoldDisplay `4de0ac95`，冷启动核对根卷只读、诊断开关为 0 后正常关机。复制来源及五个状态文件的 inode、大小和修改时间前后一致，两个副本均无打开的状态文件句柄。证据见 `runs/watch-aod-swap/`、`restore/verify-cover-swap/` 和 `source-{before,after}.stat`。

## 观察者遍历前跟随所有权切换

`SBDisplayContentModeCoordinator` 在 `_displayContentModeChangedWithContext:` 中先更新 `primaryWindowScene`，随后遍历无序 `NSMapTable` `_observersToProxies`。若离场场景的辅助窗口观察者先于 SpringBoard 的主切换回调执行，会在共享扫描输出所有权完成交接前把画面切空或拖长持帧断档。

修复在 `FoldDisplayPanel.m` 中挂钩 `-[SBDisplayContentModeCoordinator _observationProxies]`（校验签名 `@16@0:8`），在主线程且 `vpInnerOwnedPanel` 与实际 `primaryWindowScene` 已分歧时立即执行 `vpHandlePrimarySwap()`（持帧并更新面板所有权），原 `vpFollowPrimarySwap` 仅在尚未跟随时补做一次持帧。同时在 `vpShowInnerDisplay(NO)` 移除内屏根层时包裹禁用隐式动画的 `CATransaction` 并显式 `flush`。`FoldDisplayPanelPowerTests.m` 新增 `testSwapFollowsOwnershipBeforeObserverLoop`，覆盖切换前枚举、清醒合盖、清醒展开与熄屏合盖。旧代码在 line 721 断言失败（`.build/duo-swap-order.MviWThvk/swap-order-before.log`），应用修复后唤醒与面板电源单测（`swap-order-after.log`）、原生捕获单测及宿主时间线 23/23 项均通过。

### 独立冷启动复验与恢复

由仓库 Makefile 构建并通过严格签名校验的候选 `4e6e88bc`（`libvphonefolddisplay.dylib`）部署到从停机来源 `duo-display-continuity-20261117` APFS 克隆的独立副本，固定宿主 `vphone-vm` 为 `12095762`、`vphoned` 为 `208c61ea`。`stageboot` 冷启动确认 `4e6e88bc` 生效、其余 20 项库不变且根卷只读后，连续执行三轮独立冷启动录像（采集时宿主负载为 16.6–18.9）：

| 冷启动目录 | Boot UUID | 确认交接 | 展开严格通过 | 合盖严格通过 | 窗口内目标 PNG（开/合） | 目标近黑 / 宿主近黑 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `watch-recording-1` | `E9732535…` | 6/6 | 1/3 | 1/3 | 11 / 24 | 0 / 0 |
| `watch-recording-2` | `3FD2572C…` | 6/6 | 2/3 | 3/3 | 30 / 50 | 0 / 0 |
| `watch-recording-3` | `B155C2A2…` | 6/6 | 1/3 | 2/3 | 17 / 23 | 0 / 0 |

三轮合计确认交接 18/18，`_observationProxies` ABI 均命中（0 次 ABI 降级告警，18 次切换均记录 `swaps=1` 无重复持帧）。窗口内共取得 155 张目标原生 PNG（展开 58 张、合盖 97 张），目标原生 PNG 与宿主 MOV 均无近黑帧，0 次原生不可用，0 次暗色外屏探针（33 笔过滤后的展开持帧更新最小最大 RGB 为 255）。严格检查合计 10/18（展开 4/9、合盖 6/9）：

- 第 2 轮合盖 3/3 严格通过，三次合盖 `swap → hold_follow_owner` 仅 10.1–12.8 ms，无 ≥150 ms 宿主重复区间；唯一失败项 `0-2-open` 的重复区间（请求前 105 ms 至请求后 129 ms）跨越折叠请求且早于 `hold_on`（170 ms）。
- 第 3 轮三次合盖均无 ≥150 ms 宿主重复区间；`0-1-closed` 因本次铰链过渡延迟（`hold_on` 1242 ms、所有权切换 1688 ms）导致目标外屏 PNG 落在 1.8 s 观察窗口之后（`missing_target_native_samples` 与随之触发的 `orientation_changed_or_unverified`）。
- 第 1 轮在 16.6 高负载下 `max_request_ms` 达 444–989 ms、Safari 帧间隔最高 378 ms，四次交接报 `source_update_unverified`。第 3 项仍待验收。

三份 `f5-hold-report.mjs` 与 `f5-source-report.mjs --require-native-continuity` 重放均与原报告及退出码逐字节一致。

锁屏常亮回归（`watch-aod-swap-order`，UUID `B8F948C1…`）的 `f5-clock.mjs --aod` 退出 0：无折叠对照及 6/6 次开合前后均保持锁屏、`screen_off=true`、`hasBlankedScreen=1` 与 `panel-dark=1`，所有 AOD 切换均记录 `eligible=false`（未触发清醒持帧、外屏效果排除或辅助窗口背景清除）。`f5-handoff-report.mjs --require-handoff` 确认 5/6（退出码 1）：`0-2-open` 在请求后 20 ms 交接至内屏、201 ms 释放交接，但在 2400 ms 稳定期末尾出现一次 SpringBoard 短暂 `cover → inner display` 抖动（`cover@2357 ms` 落入 2500 ms 判定窗，约 2900 ms 回到内屏）。

独立克隆副本已通过冻结 `REVIEWED/VPhone.bundle` 恢复基线 FoldDisplay `a96179b7`，冷启动 `verify-swap-order` 核对全部 21 项库一致、根卷只读、`trace=0` 后正常关机（`exit=0`）。停机来源副本 `duo-display-continuity-20261117` 目录及五个状态文件的设备号、inode、大小与修改时间前后完全一致，来源副本与克隆副本均无打开句柄。证据在 `.build/duo-swap-order.MviWThvk/`（`runs/watch-recording-{1,2,3}/`、`runs/watch-aod-swap-order/`、`runs/verify-swap-order/`、`swap-order-3rounds.json`、`source-vm-{before,after}.stat` 与 `final-handles.txt`）。

### 低负载独立冷启动复验与收口

在宿主低负载状态下，对同一提交 `f7604b17` 的候选 `4e6e88bc`（固定宿主 `vphone-vm` `12095762`、`vphoned` `208c61ea`）另建独立实验目录 `.build/duo-swap-order-lowload.20261123/`，从停机来源 `duo-display-continuity-20261117` 重新 APFS 克隆独立副本并完成部署（`deploy-lowload`）与冷启动预检（`stageboot-lowload`，UUID `91F20739…`，确认 `4e6e88bc` 生效、其余 20 项库不变且 `root_read_only=true`），随后连续执行三轮独立冷启动录像（采集期宿主 1 分钟负载 3.17–4.25、5 分钟负载 2.49–3.64）：

| 冷启动目录 | Boot UUID | 宿主负载（前 / 后） | 确认交接 | 展开严格通过 | 合盖严格通过 | 窗口内目标 PNG（开/合） | 目标近黑 / 宿主近黑 |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| `watch-recording-1` | `C00A0D64…` | 3.65 / 4.14 | 6/6 | 3/3 | 3/3 | 33 / 59 | 0 / 0 |
| `watch-recording-2` | `C29462E8…` | 3.87 / 4.25 | 6/6 | 3/3 | 3/3 | 35 / 59 | 0 / 0 |
| `watch-recording-3` | `F2F2761B…` | 3.17 / 4.08 | 6/6 | 3/3 | 3/3 | 33 / 58 | 0 / 0 |

三轮合计确认交接 18/18，**严格连续性验收 18/18 全部通过（展开 9/9、合盖 9/9，三轮 `strict-exit=0`）**。全部 18 次开合均命中 `_observationProxies` ABI（0 次 ABI 降级告警、18/18 次 `swaps=1` 无重复持帧），窗口内共取得 277 张目标原生 PNG（展开 101 张、合盖 176 张），0 张目标近黑 PNG、0 帧宿主 MOV 近黑帧、0 次原生不可用、0 次 ≥150 ms 宿主重复区间、0 次暗色外屏探针（43 笔排除外屏效果后的展开持帧更新最小最大 RGB 均为 255）。`swap → hold_follow_owner` 延迟合盖为 6.25–25.59 ms（前两轮 6.25–9.60 ms）、展开为 23.21–60.06 ms；采样 `max_request_ms` 为 198–400 ms。三份 `f5-hold-report.mjs` 与 `f5-source-report.mjs --require-native-continuity` 重放均与原报告及退出码（0）逐字节一致。

低负载锁屏常亮回归首轮 `watch-aod-lowload`（UUID `8F77577F…`）在无折叠对照组等待期尚未触发任何折叠时出现一次开机早期锁屏唤醒（`folddisplay.log` 无折叠事件，同期 `boot.log` 记录电量 45%→44% 与 USB 电源同步），保留原现场后执行 `watch-aod-lowload-2`（UUID `1D39164C…`，宿主负载 2.99–4.95）：`f5-clock.mjs --aod` 通过（`sample-exit=0`），无折叠对照及 6/6 次开合前后均保持锁屏、`screen_off=true`、`hasBlankedScreen=1` 与 `panel-dark=1`，所有 AOD 切换均记录 `eligible=false`（0 次清醒持帧、0 次外屏效果排除、0 次辅助窗口背景清除、0 次 ABI 降级告警）；`f5-handoff-report.mjs --require-handoff` 确认 **6/6**（`exit=0`，重放逐字节一致），交接耗时 15–43 ms，未复现高负载下的稳定期末尾抖动。

独立克隆副本已通过冻结 `REVIEWED/VPhone.bundle` 执行 `restore-lowload` 恢复基线 FoldDisplay `a96179b7`，冷启动 `verify-lowload`（UUID `76F2E82D…`）核对全部 21 项库一致、`root_read_only=true`、`trace=0` 后正常关机（`vm-exit-code=0`）。停机来源副本 `duo-display-continuity-20261117` 目录及五个状态文件的设备号、inode、大小与修改时间前后完全一致（`source-vm-before.stat == source-vm-after.stat`），来源副本与克隆副本均无打开句柄。证据留存于 `.build/duo-swap-order-lowload.20261123/`（`runs/watch-recording-{1,2,3}/`、`runs/watch-aod-lowload{,-2}/`、`runs/verify-lowload/`、`swap-order-lowload-3rounds.json`、`replay-{hold,source}-{1,2,3}.json`、`replay-aod-handoff.tsv` 与 `source-vm-{before,after}.stat`）。第 3 项完成验收收口。
