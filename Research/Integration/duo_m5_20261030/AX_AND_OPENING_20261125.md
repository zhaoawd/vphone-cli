# Duo 平面 AX 查询与展开连续性

基线为 `ac34a9f5`，宿主 `vphone-vm` CDHash 为 `e70bf801baea2d64d280ae732651f2f5a3fdf885`。独立副本来自停机的 `duo-overall-20261116`。原始失败保存在功能工作树的 `.build/accept-ac34a9f5`。候选实验保存在同一工作树的 `.build/duo-ax-continuity-fix`。

## AX

基线真实点击回归在读取 TapProbe 的第一个控件前返回 `Full application coordinate space unavailable`。分别从内屏、外屏开始均复现，直接使用 App 自报控件坐标的六次点击均收到回执。

在同一前台 App 上顺序请求平面树、嵌套树、平面树。第一项失败。嵌套查询前 application 和 automation 开关均关闭，查询临时启用开关，退出时恢复。它读到外屏窗口原点 (0, 0)、大小 466×678。随后两次平面查询各返回 9 个元素。证据为 `runs/diagnose-ax-nested`。首次诊断误用了 `format` 参数，修正为目录声明的 `nested: true` 后复测。

原双屏路径在 IcliKit 准备 AX 客户端之前读取窗口。候选仅在原生窗口查询返回错误时先发出一个限量 AX 请求，然后重新测量窗口，执行原有的前台 PID、面板、窗口原点及查询前后几何校验。回归先复现首次平面查询失败，修复后 `zsh VPhoneDaemon/Tests/run-element-tap-tests.sh` 的 API 检查 249/249 通过。新副本先从内屏开始，三个控件均通过，合盖时旋转请求失败；随后一次冷启动按外屏、内屏顺序查询并点击，六次均收到 App 回执。见 `runs/cold-tree` 与 `runs/cold-tree-cover-first`。

## 展开

基线三轮严格结果为 4/6、6/6、5/6。三次失败均为展开，原因字段为 `source_update_unverified`。第一轮两个失败样本分别出现 200 ms 和 300、167 ms 的宿主重复区间。第三轮失败样本有一个 167 ms 区间。原报告可用 `node Research/Integration/duo_m5_20261030/Regression/f5-source-report.mjs <round-1目录> --require-native-continuity` 重放。

第一轮首次展开约在请求后 41 ms 开始原生过渡，52 ms 提交外屏持帧，425 ms 开始内屏预热，490 ms 交换所有权。200 ms 重复区间在所有权交换前结束。第二次展开还存在所有权交换后的重复区间。提前预热针对前一种时序，是否足以改善整轮结果待实测。候选维持锁屏和刚唤醒时的排除条件，仅在清醒展开且原生目的场景为内屏时提前请求预热。

仅提前预热时三轮严格通过 5/6、6/6、6/6，展开 9/9，合盖 8/9。失败的合盖出现两个 167 ms 重复区间，均未证实源内容改变。18 次均确认交接，宿主录像无近黑帧。面板测试以 `--panel-source` 指向原实现时，新增的“原生 preflight 前内屏已通电、外屏仍拥有扫描输出”断言失败。相同测试使用候选实现通过。

第二个候选在提前预热的基础上仅调整原生截图的 ImageIO PNG 预滤波，保留像素、源身份校验、PNG 编码和输出大小上限。在宿主上对两张归档样本各重复编码十次，外屏平均耗时从 19.20 ms 降至 14.72 ms，内屏从 36.51 ms 降至 27.91 ms。另一张内屏截图的编码平均耗时从 98.66 ms 降至 86.07 ms，文件从 5,136,739 字节增至 5,300,023 字节。该实验测量的是宿主 ImageIO 耗时，客体整机采样另行统计。

组合候选（daemon SHA-256 前缀 `260959a1`，FoldDisplay `bad5e82a`）三轮独立冷启动分别严格通过 6/6，共 18/18，全部确认交接，无宿主近黑帧。目标内屏相邻原生 PNG 请求起点间隔中位数分别为 94、93、93 ms，仅提前预热的三轮为 110、104、108 ms。宿主负载和原生过渡耗时会变化，三轮结果不能确定每一个历史重复区间的原因。常亮锁屏另外确认交接 6/6，采样退出 0。原始报告在 `runs/watch-recording-filter-{1,2,3}/round-1` 及 `runs/filter-aod/scenario`。

同一组合候选在 `runs/filter-interfaces` 取得两块面板各三笔 AX 定位后的 App 点击回执，固定和流式客体定位回读、流停止、静态图与视频的 v3 呈现回执及测试 App 二维码回调均通过。相机权限通过客体提示授予测试 App。`runs/filter-png/verified` 保存经真实宿主 socket 取得的内屏 2007×2853、外屏 1398×2034 无损 PNG 和 JPEG 预览。未重跑客户端强杀故障注入。

## 正式 Bundle 构建

`xcodebuild -workspace VPhone.xcworkspace -scheme VPhone -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/XcodeBundle build`、Bundle admission 和 `codesign --verify --deep --strict` 均通过。宿主 CDHash 与基线一致。正式 daemon 和 FoldDisplay 的 SHA-256 前缀为 `5f863de1`、`258447f5`，与独立编译产物不同，因此重新部署并验证了正式文件。

| 项目 | 结果 | 运行记录 |
| --- | --- | --- |
| 双屏输入 | 两块面板各以 AX 查找三个控件，App 点击回执 6/6 | `runs/production-interfaces/tap-rows` |
| 显示连续性 | 独立冷启动三轮各 6/6，展开 9/9、合盖 9/9，交接确认 18/18，无宿主近黑帧。内屏原生 PNG 请求间隔中位数依次为 96、95、93 ms | `runs/watch-recording-production-{1,2,3}/round-1` |
| 双屏截图 | 内外屏实际 PNG 非空白，原生尺寸、预览尺寸、稳定来源、无损回执和 AutoPhone 适配器全部通过 | `runs/production-png/verified` |
| AutoPhone | 固定和流式定位客体回读、停止回执、静态图和视频复制回执、App 扫码回调通过 | `runs/production-interfaces` |

正式产物常亮锁屏采样退出 0，六次交接均确认。六份严格报告（组合候选及正式产物各三份）使用原分析脚本重放，输出与退出码均一致。正式截图、接口、三轮录像和常亮复验均正常关机，运行器最终状态文件句柄清单为空。来源 VM 的磁盘、NVRAM 和 SEP 存储的 inode、大小与修改时间与原记录相同。

## 合入 #967、#970、#975 后的复验

本地合并 `f5b82a88` 包含 #967 和 #970；探测请求被取消或客体暂停时均保留原连接状态。#975 的三个提交单独移植为 `cf435b92`、`6b8a1076` 和 `b05a5ed1`。研究文档保留 #975 新增的封印说明；上游另外两处修改注释的段落来自暂缓的 PR，Duo 中没有这些段落。#955、#957 的上游合并点均不在本轮提交历史中。

`b05a5ed1` 的正式 Debug Bundle 构建、Bundle admission 和深度严格签名验证通过。两个固件测试套件共 62 项、元素点击 API 249 项、GUI 定位 88 项、五个 F5 脚本 22 项、宿主截图及摄像头接口回归通过。CLI 的 pause、resume 帮助入口通过。宿主预检拒绝本轮 vphone-vm，CDHash 为 `d39a036e6932fb7d90f5b775a86f7686054f60f6`。该提交的四项整机回归待预检通过后执行。日志和 xcresult 在 `.build/duo-regression-b05a5ed1`。

宿主准入后，同一 CDHash 的正式 Bundle 通过预检。独立 VM 内 daemon 与 FoldDisplay 的 SHA-256 和 Bundle 文件一致。四项整机回归中三项通过。以下目录均相对于 `.build/duo-ax-continuity-fix/runs`。

| 项目 | 结果 | 证据目录 |
| --- | --- | --- |
| 双屏输入 | 内外屏各三个 AX 控件的点击均收到 App 回执，6/6 | `merge-b05-interfaces/tap-rows` |
| 开合连续性 | 三轮严格通过 5/6、6/6、6/6。展开 8/9，合盖 9/9，交接确认 18/18，宿主录像无近黑帧 | `watch-recording-merge-b05-{1,2-retry,3}/round-1` |
| 双屏无损截图 | AutoPhone 和宿主接口均取得原生 PNG，内屏 2007×2853，外屏 1398×2034，无损回执和预览校验通过 | `merge-b05-png/verified` |
| AutoPhone 接口 | 固定和流式定位客体回读通过，停止后状态为 off。静态图和视频均取得 v3 帧复制回执，测试 App 收到预期二维码回调 | `merge-b05-interfaces` |

第一轮第二次展开（`0-2-open`）的录像在请求后约 374 至 539 ms 有一个 165 ms 重复区间。报告在该区间内未找到完整的目标面板采样请求，判为 `source_update_unverified`。首次目标渲染时间范围为请求后约 662 至 726 ms。重复区间内实际显示内容是否更新仍无法确定。三份严格报告使用原脚本和 `--require-native-continuity` 重放，输出和退出码均一致。第二轮首次启动未找到可操作的录像窗口，未采集试次，记录保留于 `watch-recording-merge-b05-2`。补采使用相同脚本及验收标准。

常亮锁屏单独冷启动两次，均在首次展开前未满足常亮状态断言。客体返回 locked=true、screen_off=false、hasBlankedScreen=0、panel-dark=1。两次采样退出码均为 1，均未进入交接测试，原因未查明。记录在 `merge-b05-aod` 和 `merge-b05-aod-retry`。所有九次 VM 运行均退出 0，结束后磁盘、NVRAM、SEP 存储的句柄清单均为空。来源 VM 三个文件的 inode、大小与修改时间与先前记录一致。

## 合并后失败样本的定位

在原 `watch-recording-merge-b05-1/round-1` 上重放严格报告，`0-2-open` 仍返回 `source_update_unverified`。按同一 boot session 和原时钟偏移区间的中点换算，swap 约在请求后 235 ms，hold_close_dissolve 在 548 ms，首个 inner_hold_page 在 630 ms；换算区间宽约 57 ms。两个横跨录像重复区间的截图请求返回的源都是 LCD。未采到重复区间内的目标内屏图像。

在 `watch-recording-diag-timed-open` 给所有权交换的各阶段记录时间。三次展开中，附加内屏图层前的首帧准备（含同步调用渲染服务并检查可见内容）分别耗时约 36、99、51 ms。该操作位于提交淡化之前。原 165 ms 样本没有这个细分观测点，无法把那次的全部耗时归给其中一个调用。原有面板测试增加了原生切换不得同步读取页面的检查，合并版本在宿主运行时命中该断言。

常亮诊断 `diagnose-lock-timing-3` 在冷启动后按一次电源键，2.5 秒检查时已满足全部常亮条件。再过约 4.2 秒、尚未发出任何开合请求，屏幕已恢复亮屏锁定。单次固定延时无法区分未完成锁屏与进入常亮后又被唤醒。继续在独立 VM 按背光请求来源定位，保留原样本及全部判据。

`diag-lock-only-4` 重现无开合亮屏。客体先接受 lock button；约 3.7 秒后，SpringBoard 记录 `AC power change`，将背光从 3 调至 1，随后 hasBlankedScreen 从 1 变为 0。同一启动的宿主日志中，三次电池同步的连接值均为 1。原实现每次同步电量和刷新菜单都调用 setConnectivity，电量和连接值相同时仍写入。老版本新增的电池测试重现了这项重复写入。最初两次失败未记录背光请求来源，不能逐次追溯。

本轮修改在清醒展开的预热阶段，将内屏首帧读取交给后台渲染队列，检查切换代次、持帧代次、页面上下文与尺寸后使用结果。首帧未准备好时，由原有探针继续获取可见页面。电池修改按字段写入变化值；测试覆盖重复同步、仅电量变化、断开和重新接电。原生面板电源、唤醒策略、新电池同步测试、元素点击 API 249 项、定位 88 项、截图和相机接口，以及五个 F5 报告脚本的 23 项测试通过。用原脚本重放 165 ms 录像，完整输出仍与原报告一致，退出码仍为 1。

验证命令包括 `zsh VPhoneGuestComponents/Tests/run-fold-display-panel-power-tests.zsh`、`zsh VPhoneGuestComponents/Tests/run-fold-display-wake-tests.zsh` 和 `zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-battery-sync-tests.zsh`。两项修改的正式 VPhone Debug scheme 构建和深度严格签名校验均通过。宿主预检拒绝新的 vphone-vm，CDHash 为 `49b304b7ab3d6173c4c8fa902517d3052900d0ac`。该构建的双屏输入、开合连续性（含常亮锁屏）、双屏无损截图和 AutoPhone 接口整机回归均待运行。构建与预检日志分别保存在 `.build/duo-ax-continuity-fix/panel-battery-build.log` 和 `panel-battery-preflight.log`。

## 28cb6fb6 准入后的复验

正式 Bundle 的宿主预检通过。独立副本加载的 daemon 和 FoldDisplay 的 SHA-256 前缀分别为 `5f863de1` 和 `d5e6111e`。`runs/fix28cb-interfaces` 的 6 次点击、固定及流式定位、停止、静态图和视频帧复制回执、App 扫码回调通过。`runs/fix28cb-png` 的内外屏原生 PNG 和无损回执通过。三轮冷启动严格通过 5/6、5/6、5/6；三次失败均为展开。首轮第二次展开的重复区间为 233 ms 和 400 ms，交接确认，原生内屏内容更新均未证实。两轮常亮均成功进入预期状态，并维持无开合对照；均在第二次合盖后亮屏。失败目录为 `watch-recording-fix28cb-{1,2,3}` 和 `fix28cb-aod-{1,2}`。

首轮失败时，从客体读取一次 hold_source 诊断栅格用时 230 ms，主线程在读取完成后才提交持帧。改为提交后在后台对同一张只写一次的原始表面采样，保留原渲染时间戳。内屏首帧预读原本与外屏更新共用一个串行队列；独立阻塞外屏队列的测试能复现预读无法完成，改用已有的内屏渲染队列后通过。`watch-recording-queue-{1,2,3}` 三轮分别为 5/6、5/6、6/6，一次合盖和一次展开仍有未证实的重复区间。九次展开均无已准备首帧在交换时提交的记录。新增用例使首次读取返回黑页，随后返回可见页；仅尝试一次时失败。在同一清醒过渡和持帧代次内重试，结束或换代即停止，测试通过。

`queue-aod-{1,2}` 分别在第三次展开后亮屏，背光请求来源均为 AC power change，供电连接没有变化。原有电池修改消除了重复写连接，但仅更新电量仍观察到同类客体请求。客体现在在背光转为 inactive 时读取供电类型，处理常亮时的 AC 唤醒请求时再次读取。两个读数均已知且相同才保留 inactive。新增测试覆盖接电、电池和未知值的九种组合。

### 正式 Bundle 最终复验

构建命令为本页的 VPhone Debug scheme；深度严格签名核验和宿主预检通过。宿主 CDHash 为 `49b304b7ab3d6173c4c8fa902517d3052900d0ac`。客体按正式 Bundle 校验通过的 FoldDisplay SHA-256 为 `c651e052751495cf7f3a0bb87592820747d9967281edd4131886efcdf3cde145`。未更改回归驱动、时间窗口、报告断言或原失败样本。

| 项目 | 结果 | 证据目录 |
| --- | --- | --- |
| 双屏输入 | 内外屏各三个 AX 控件，App 回执 6/6 | `runs/late-ac-interfaces/tap-rows` |
| 开合连续性 | 三轮冷启动严格通过 6/6、6/6、3/6。展开 9/9，合盖 6/9，交接确认 18/18，宿主录像近黑帧 0。常亮冷启动两轮均维持常亮并交接 6/6 | `runs/watch-recording-late-ac-{1,2,3}/round-1`、`runs/late-ac-aod-{1,2}/scenario` |
| 双屏无损截图 | 内屏 2007×2853、外屏 1398×2034；原生尺寸、非空白图像、无损回执和适配器均通过 | `runs/late-ac-png/verified` |
| AutoPhone 接口 | 固定与流式定位回读、停止状态、视频和图像帧复制回执、App 扫码回调通过 | `runs/late-ac-interfaces` |

首轮常亮实测收到 AC power change，锁屏和请求时供电类型均为 AC（1），请求 active（1）后实际维持 inactive（3）。展开 9 次均达到标准。宿主夹具证实黑页稍后转为可见时可完成预读，但此次整机记录不能把展开通过归因于一次具体的预读命中。

开合连续性整项仍未通过。最后一轮的三次清醒合盖分别在请求后约 90–257、83–283、67–232 ms 出现重复区间，三次均为 `source_update_unverified`，区间内可归属目标外屏的不同亮度样本数均为 0。第二次合盖的外屏所有权记录在约 250 ms，客体确认外屏点亮请求在约 352 ms。失败局限于这一轮的合盖；当前样本不能确定这些区间内实际外屏内容是否变化，也不能确定整段延迟的原因。三份严格报告通过 `f5-source-report.mjs --require-native-continuity` 重放，输出和退出码一致。所有最终运行均正常关机，状态文件句柄清单为空，来源 VM 的磁盘、NVRAM 和 SEP 存储元数据与先前记录相同。

## 三次合盖的离线对照

2026-11-26 从 `990a86b7` 的三轮归档重放 `f5-source-report.mjs --require-native-continuity`，退出码依次为 0、0、1。失败集中在第三轮的三次清醒合盖。下表时间相对各次合盖请求，单位为毫秒。所有权和外屏点亮请求取自同一启动的日志。跨时钟对齐保留上下界。

| 第三轮合盖 | 宿主录像重复区间 | 外屏所有权切换估计区间 | 首张外屏原生截图渲染估计区间 | 重复区间内完整的内屏／外屏原生采样数 | 录像帧数 | 相邻解码帧最大 RGB 通道差（0–255） |
| --- | --- | --- | --- | --- | --- | --- |
| 第一次 | 90–257 | 206–262 | 356–422 | 2／0 | 6 | 5 |
| 第二次 | 83–283 | 223–277 | 418–480 | 2／0 | 7 | 4 |
| 第三次 | 67–232 | 176–229 | 354–413 | 1／0 | 6 | 4 |

三个区间各自的全尺寸 RGBA 帧摘要均不同，但像素差异很小；有损录像无法区分源画面变化与编码差异。完全落在区间内的五张原生截图均来自正在退出的内屏，亮度分类均为暗。外屏首张原生截图在三次失败中均晚于重复区间。前两轮六次合盖都通过，外屏首张截图渲染时间下界为 395–639 ms，均晚于第三轮三次中的最早值。仅用首张外屏截图是否较早不能解释通过与失败。

以客体单调时钟计算同一启动、进程和持帧代次中，外屏所有权切换前后最近两条 LCD `hold_frame_update` 的起始时间差。第一轮为 23、24、22 ms，第二轮为 16、141、93 ms，第三轮为 180、218、181 ms。第三轮均观察到较长间隔。该事件记录持帧采样获接受时的状态，无法确认具体表面何时呈现在宿主。待验证假设为外屏持帧更新在交接前后延迟，或宿主继续呈现旧表面。可区分两者的证据是同一代次中请求入队、渲染开始与返回、图层提交和宿主呈现的时间及对应帧标识。现有数据不足以更改生产时序或放宽严格断言。

从功能工作树运行以下命令可以重放。逐次查看解码帧时，将最后的试次名依次换为 `0-2-closed` 和 `0-3-closed`。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
runs=.build/duo-ax-continuity-fix/runs
node "$reg/f5-close-update-gap.mjs" "$runs"/watch-recording-late-ac-{1,2,3}/round-1/hold-report.json
node "$reg/f5-fold-frame-detail.mjs" "$runs/watch-recording-late-ac-3/round-1" 0-1-closed
node "$reg/f5-source-report.mjs" "$runs/watch-recording-late-ac-3/round-1" --require-native-continuity
node --test "$reg/test-f5-hold-report.mjs" "$reg/test-followup-evidence.mjs"
```

## 上游候选验证

本地候选 `ce694a80` 从 `990a86b7` 分批移植 #976、#985、#947、#977、#966、#978。能力缓存保留 `location_owned`、`vcam_receipt_v3`、`methods_list` 和 `display_metrics`。Auto-Lock 改由 profiled 应用，客体读取有效值后返回成功。离线夹具覆盖服务失败、请求未生效、有限时长、Never 和 RPC 参数。真实设备上的生效与恢复仍待运行。

| 验证入口 | 结果 |
| --- | --- |
| VPhone 和 VPhoneLaunchpad 两个 Debug scheme | 均构建成功。首次 Bundle 构建读到旧的 CoreKit 模块并报缺少 VPhoneControlSocket。将 XcodeCommand 产品目录中的旧 Kit 产物移入工作树的独立缓存目录后重建通过。 |
| Bundle 构建检查和 `codesign --verify --deep --strict` | 均通过。沙箱外执行同一 Bundle 的 `vphone-cli host preflight` 返回 1，宿主 AMFI 拒绝该候选。 |
| VPhoneCoreKitTests 定向运行 | 7 个套件共 79 项通过，覆盖控制套接字、分离启动、日志、停止确认、客体就绪查询及固件目录。 |
| daemon、宿主接口与 Launchpad 离线回归 | Auto-Lock 44 项、AX 点击 API 249 项、GUI 定位 88 项、AX 层级、无损截图与摄像头自动化、Launchpad 日志／机型／模板，以及分发脚本的 10 个夹具场景通过。 |

本轮无新客体运行结果。候选整机回归以相同签名的宿主程序和同批客体组件为准。构建和预检日志保存在功能工作树的 `.build/duo-20261126-{bundle-retry,core,launchpad,host-preflight}.log`。本轮未发布。

## 11 月 26 日候选整机复验

实际运行的候选为 `e94b99d1`，生产代码与 `ce694a80` 相同。宿主重新预检通过，CDHash 为 `4eef5cb9513d6911e5b0ec65e4007ee46e7089d1`。从停机验收副本创建独立 APFS 克隆，所有启动均使用工作树内的 `.build/duo26/vm/duo-panel-geometry-20261119`。客体 daemon 和 FoldDisplay 的 SHA-256 前缀为 `60250f32`、`c651e052`。首次启动同步客体组件时记录到根卷可写；随后录像冷启动回读根卷只读。21 个组件条目中，17 个摘要匹配本批 Bundle，4 个基线未安装的可选组件仍为空。以下运行目录均相对于 `.build/duo26/runs`。

| 项目 | 结果 | 运行记录 |
| --- | --- | --- |
| 双屏 AX、定位、摄像头 | 两块面板各 3 次点击，App 回执 6/6。固定与流式定位回读、流停止、图像和视频的 v3 帧复制回执及预期二维码回调通过。 | `candidate-interfaces` |
| 清醒开合 | 三次不同的冷启动严格通过 6/6、5/6、6/6。合盖 9/9、展开 8/9，18 次交接均确认。三份报告逐字节重放一致，退出码为 0、1、0。 | `watch-recording-c26-{1,2,3}` |
| 常亮锁屏 | 两次冷启动的无开合对照及后续采样均通过，分别确认 6/6 次交接。 | `c26-aod-{1,2}` |
| Auto-Lock | 设为 30 秒后，第 32 秒采到锁屏。设为 Never 后，331 秒内所有采样均保持亮屏且未锁定。退出时恢复初始 300 秒，RPC、UserSettings、EffectiveUserSettings 回读一致，低电量模式恢复关闭。 | `c26-autolock/autolock` |
| 双屏无损 PNG | 通过本机客户端适配器和宿主控制套接字验证，内屏为 2007×2853，外屏为 1398×2034。两屏响应均标记无损，JPEG 预览均可解码。首次运行的外部验证解释器路径已失效，改用现有环境加载同一份适配器后复验通过。 | 首次 `c26-png`，通过 `c26-png-retry/verified` |

运行中的隔离副本可用 `auto-lock-runtime.zsh <socket> <新证据目录> roundtrip <客体 daemon SHA-256>` 重放自动锁定测试。10 次启动的 VM 均正常退出，各次关机后检查均未发现仍打开的状态文件。源副本的 Disk.img、nvram.bin 和 SEPStorage 在实验前后的 inode、大小和修改时间一致。

### 失败区间的页面计数器和原生读回

第二轮第二次展开的宿主 MOV 在请求后 1804–1972 ms 显示相同页面计数器。持帧释放请求在 1004–1058 ms。观察窗口在 1867 ms 结束；原断言纳入与窗口相交的整个重复区间。六帧经解码均显示 194，随后三帧依次显示 195、196、196。在重复区间内，测试页面服务器收到 195、196 两次回报。服务器收到回报的时间不能确定对应画面的合成或呈现时间。

同轮三张连续的目标内屏 PNG 依次显示 192、193、194。最后一张的渲染时间边界为请求后 1858–2019 ms，跨越重复区间的结束点，严格报告判为 `source_update_unverified`。该次 `CARenderServerRenderDisplay` 调用用时 106.8 ms，整笔 RPC 为 256.4 ms；此前五次调用各为 4.8–7.9 ms。其余八次通过的展开中，在持帧释放上界之后发出的有效内屏请求，单次渲染的最大耗时约为 10 ms。现有数据能确认这次渲染调用耗时较长，其与宿主画面重复的因果关系未查明。

历史基线的三次合盖重复段分别显示 111、249、377，同期服务器分别收到 113/114、250/251、379/380。候选九次合盖跨所有权切换的持帧更新间隔为 25–77 ms。当前候选的失败出现在展开持帧释放后，不能据此认定历史合盖现象的原因。

另一次冷启动保留相同的页面动画、开合操作、宿主 MOV 和 JPEG 采样，关闭客体原生截图采样。`watch-recording-c26-control/round-1` 中的 `clock.json`（位于 `motion/samples`）记录 `guest_capture: null`，六次交接均确认。三次展开的最长非黑画面重复区间分别约为 33、98、37 ms，三次合盖为 102、100、68 ms，均低于原阈值 150 ms。该次对照没有客体原生帧，不能计入严格通过数。正式三轮中也有两轮全部通过，单次对照不足以判断截图采样是否导致停顿。下一项取证需要把同一页面帧的客体合成提交与宿主呈现关联起来，区分提交前的延迟和提交后的重复呈现。

可用已有工具校验数字识别结果、绿色矩形位置及服务器回报。默认仅分析展开，加入 `--include-closes` 可同时读取合盖。以下命令均在功能工作树运行。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
out=.build/duo26/interval-review
swiftc -module-cache-path "$out/swift-cache" -parse-as-library "$reg/F5AnimationFrames.swift" -o "$out/read-all"
round=.build/duo26/runs/watch-recording-c26-2/round-1
"$out/read-all" "$round" "$round"/motion/samples/0-2-open/guest-{20,21,22}.png
"$out/read-all" .build/duo-ax-continuity-fix/runs/watch-recording-late-ac-3/round-1 --include-closes
```

## 11 月 26 日窗口与前台应用内容核对

沿用 `e94b99d1` 的受测程序，在同一隔离副本增加六次冷启动。以下目录位于 `.build/duo26/runs/watch-recording-c26-*`。各轮正常关机，状态文件句柄检查均为空。源副本的磁盘、NVRAM 与 SEPStorage 的 inode、大小和修改时间前后相同。

| 运行后缀 | 实验设置 | 交接确认 | 原严格判据通过 |
| --- | --- | ---: | ---: |
| `profiler` | 查询 Xcode 与 WDA 连接状态。该轮没有性能记录 | 6/6 | 5/6，第一次合盖失败 |
| `xctrace` | Instruments 等待客体就绪超时 | 6/6 | 5/6，第二次展开失败 |
| `window1` | 首次单窗口选择未匹配实际 VM 标题，保留普通 MOV | 6/6 | 6/6 |
| `window2` | 按 VM PID 和实际标题使用 ScreenCaptureKit 单窗口采样 | 6/6 | 5/6，第一次展开失败 |
| `window3` | 已就绪的开发者服务、68 秒 Animation Hitches 和单窗口采样 | 5/6 | 4/6，第一次和第二次展开失败 |
| `window4` | 按窗口原始尺寸采样 | 6/6 | 6/6 |

**静止外屏也出现画面重复。** 在前三轮正式录像及 `profiler`、`xctrace` 两轮中，取每次开合前一秒、前台为 Safari、角度及亮屏回读保持稳定的窗口。30 个窗口中有四个完整包含至少 150 ms 的非黑重复区间，均在第二次展开请求之前，依次为 200、233、295、233 ms。后三个区间各有一次时间边界完全落在区间内的外屏原生读回。三个读回的页面计数分别为 169、169、168，同期 MOV 分别为 168、168、167。另查未启用原生截图采样的 `control`，六个窗口未检出此类区间。各轮配置和负载不同，目前无法归因于截图采样。

**VM 窗口也能看到重复画面。** `window2` 第一次展开在请求后约 240–473 ms 的八张 MOV 帧全部显示 46。按 WindowServer 显示时间对齐，区间内的 12 张窗口图和紧邻两端的两张也全部显示 46，区间内的外屏原生读回为 46。诊断采集仅选择核对过的 VM 进程和窗口，未采集音频。窗口色块采用实测色值，数字仍须通过 OCR 和色块位置两项校验。

**原严格判据通过的展开中出现过主屏幕。** 在原三轮正式归档中，找出展开请求之后、同代次持帧释放请求下界之前完整落入该时段的内屏原生读回。七张符合面板身份和渲染时间条件，其中四张识别到主屏幕应用标签。在 18 张与这些读取的时间边界相容的 MOV 帧中，15 张识别到至少三个标签，涉及六次按原严格判据通过的展开。下表列出原生图和相容 MOV 的结果。时间相容不能证明两者属于同一次提交。未识别到足够标签的图像保留为未知。

| 正式轮次／展开序号 | 原生图识别到的主屏幕标签数 | 相容 MOV 中识别到主屏幕的帧数 |
| --- | ---: | ---: |
| 1／2 | 0 | 3/3 |
| 1／3 | 9 | 2/2 |
| 2／2 | 0 | 0/3 |
| 2／3 | 9 | 2/2 |
| 3／1 | 0 | 2/2 |
| 3／2 | 9 | 3/3 |
| 3／3 | 9 | 3/3 |

`window3` 的两次展开在请求后约 764–1031 ms、906–1173 ms 出现主屏幕。各取一张渲染时间完整落入重复区间的内屏 PNG、区间中点附近的 MOV 和窗口图，六张图均识别到 Calendar、Camera、Clock 等应用标签。Safari 画面对照没有命中。两次展开前后的前台应用查询均返回 Safari、PID 404。这些回读无法证明过渡中的每一帧都显示 Safari。第二轮正式录像在释放持帧后重复显示 194 的原始失败仍单独保留。

**Instruments 取证范围。** 常规配对校验成功。通过 `devicectl device info ddiServices --no-auto-mount-ddis` 读到兼容、可用的现有开发者磁盘服务后，Xcode 列出在线客体，Animation Hitches 完成采集。导出的 `time-info` 有一行，`device-display-info` 有两行。表面交换、显示队列、合成器区间、帧生命周期和进程表均为零行。未取得可与这些图像一一配对的合成提交，原因未查明。此轮第一次展开的交接检查也未通过。分析保留驱动退出码和现存 MOV 的独立重放结果。

回归脚本读取工作树内的原始图像和时间戳。窗口打开、画面重复及前台内容分别核对。脚本不会更改三轮正式报告。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
zsh "$reg/test-f5-window-replay.zsh" .build/duo26 .build/duo26/trace-review/new-replay
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-recording-timeline-tests.sh
```

现有实验结果、Instruments 表和重放输出保存在 `.build/duo26/trace-review/`。宿主 Spotlight 的真实快捷键尚未验收。只读检查显示当前测试进程已有录屏与辅助功能权限。WDA 的客体端口 8100 在本轮连接时未提供 HTTP 状态。Launchpad 的未签名 Release 构建成功，日志为 `launchpad-release.log`，本轮未进行发布签名或公证。

### Safari 展开的合入条件与视口对照

2026-11-26 已确认两项合入条件。每个候选须在同一隔离副本完成三次独立冷启动，每次清醒展开和合盖各三次。18 次均须通过原生源连续性检查，且 Safari 在九次展开中均不得短暂显示主屏幕。

正式命令读取每轮的原始 MOV、面板和前台应用回执及原生采样。它核对三次启动 UUID 各异、客体身份和组件摘要一致、每次展开前后的 Safari PID 相同。扫描从请求发出时正在显示的录像帧起，到稳定期后的面板回执为止。每帧用 Vision 辨认九个英文主屏幕应用名，至少三个不同名称置信度达到 0.8 即判该次失败。每轮展开前的录像按每六帧取一帧核验主屏幕阳性对照；缺少可读对照不能通过。该识别器适用于当前英文动画页面夹具，标签不足的画面不能据此认定为 Safari。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
node "$reg/f5-duo-merge-gate.mjs" .build/duo26/runs/watch-recording-c26-{1,2,3}/round-1
zsh "$reg/test-f5-duo-merge-gate.zsh" .build/duo26 .build/duo26/merge-review/new-replay
```

第一条是候选验收入口，退出码 0 表示全部通过。第二条在同一份已知失败归档上验证退出码、逐次识别和旧判据；断言符合预期才返回 0。原有 `f5-source-report.mjs --require-native-continuity` 继续单独报告原判据。

| 冷启动 | 阳性对照命中帧 | 三次展开的主屏幕帧数 | 原严格连续性 | 同时通过两项条件 |
| --- | ---: | --- | ---: | ---: |
| 1 | 6 | 16、20、11 | 6/6 | 3/6 |
| 2 | 5 | 14、19、11 | 5/6 | 3/6 |
| 3 | 5 | 14、16、13 | 6/6 | 3/6 |

九次展开共扫描 1,286 帧，134 帧可识别出主屏幕。各次首次命中在请求后 117–269 ms，末次在 450–859 ms。第二轮第二次展开的六帧 194 仍单独触发原判据。主屏幕出现和释放后重复画面的原因均未查明。

在相同客体组件上，另做以下诊断。诊断命令为 `node "$reg/f5-duo-merge-gate.mjs" --diagnose-round <round>`，每次只分析一轮。

| 实验设置 | 三次展开的主屏幕帧数 | 结果及限制 |
| --- | --- | --- |
| 停用原生截图采样 | 7、10、7 | 三次均出现主屏幕。此轮缺少原生连续性读回。 |
| 1 秒铰链扫动 | 15、0、0 | 六次交接确认。第一次展开仍出现主屏幕，另两次未识别到标签。 |
| 10 秒铰链扫动，观察 11.8 秒 | 41、10、16 | 第一次展开交接未确认且有近黑原生帧。此前用短观察窗口采集的轮次未计入。 |
| 原瞬时操作，加网页视口回执 | 13、20、14 | 交接及原严格连续性 6/6；三次展开均显示主屏幕。 |

视口实验只修改测试网页的已有请求体。宿主将每批回执的接收时间与 MOV 的 PTS 对齐。展开前为 382×580 CSS 像素，稳定后为 669×825。在宿主显示已识别主屏幕帧时，三次分别收到 4、5、4 笔回执，页面均报告可见，布局视口和可视视口均为 669×825。期间的页面计数分别为 49–52、180–184、312–315。网页已更新尺寸、继续发送回执；屏幕上此时合成了谁的哪一帧仍待核实。改变扫动时长也未消除问题。仅延长固定持帧会引入需按原连续性判据检查的重复区间。

```zsh
round=.build/duo26/runs/watch-recording-c26-viewport/round-1
node "$reg/f5-duo-merge-gate.mjs" --diagnose-round "$round" > .build/duo26/merge-review/viewport.json
node "$reg/f5-safari-viewport-report.mjs" .build/duo26/merge-review/viewport.json
zsh "$reg/test-f5-safari-viewport.zsh" "$round" .build/duo26/merge-review/new-viewport-replay
```

四次新增扫动／视口采集的独立副本均正常退出，停机时状态句柄为空。原 VM 的磁盘、NVRAM 和 SEP 存储的 inode、大小及修改时间与实验前相同。诊断结果在 `.build/duo26/merge-review/`，原件在 `.build/duo26/runs/`。修复前需要区分内屏首次取得 Safari 画面、过渡层选用的画面和宿主实际呈现的先后顺序。

### FoldDisplay 提交时序与 Snapshot 对照

2026-11-26 在已停机的 27.1 测试副本基础上另建 APFS 克隆。临时 FoldDisplay 只在该克隆运行。沿用既有提交和 IOSurface 的 8×8 只读网格，标明物理面板、预热页、实际内屏页或持帧探测来源，记录提交返回后的客体 uptime。另计 64 个采样点中符合测试页深蓝背景色的点数。该计数只用于归档对照。判定主屏幕仍使用宿主 MOV 的英文应用标签，修复验收仍要求三轮 18/18。

下表来自仅加诊断的同一次冷启动。`内屏页` 指已完成并交给内屏显示图层的页。以不少于 32 个测试页背景色采样点作为本实验的匹配条件。离开面板的三次对照为 49、48、48 个点，各次稳定后的内屏均可识别。时间相对该次展开请求；内屏提交给出客体与宿主的时钟偏移区间。图层提交返回时间不能替代宿主呈现时间。

| 展开 | 首次至末次识别主屏幕的 MOV 时间 | 首次匹配测试页的内屏提交 | 首次提交给内屏持帧层的背景色点数 | 首次被接受为目标内容的背景色点数 |
| --- | --- | --- | ---: | ---: |
| 1 | 493–826 ms，11 帧 | 792–847 ms | 0 | 0 |
| 2 | 589–889 ms，10 帧 | 823–879 ms | 0 | 52 |
| 3 | 418–651 ms，8 帧 | 616–671 ms | 0 | 0 |

三次展开均先开始淡出外屏 Safari 帧，随后宿主显示主屏幕，再观测到匹配 Safari 测试页的内屏提交。FoldDisplay 的目标内容检查只确认画面非黑，因此第一次和第三次展开均接受了未匹配测试页的目标画面。主屏幕出现的显示路径已定位，Safari 场景为何到该时刻才进入内屏合成仍未查明。

将外屏最后一帧保持到原生释放时，三次均未检出主屏幕，三次原连续性检查也均失败。第二次展开的一段 800 ms 录像中，每帧计数为 180，页面回执计数为 185–191。另一候选继续采样外屏原生合成，直到原生过渡完成；三次展开仍分别重复显示 45、182、317，第二次连续两段分别为 430 和 465 ms。这两组读数证实停帧发生在可见的应用内容上。

每种设置各完成一次包含三次展开的冷启动录像。下表限于展开，作为诊断对照。

| 设置 | 三次展开的主屏幕帧数 | 原连续性通过 | 两项同时通过 |
| --- | --- | ---: | ---: |
| 仅加诊断 | 11、10、8 | 2/3 | 0/3 |
| 清除遮罩背景时保留原生内容视图透明度 | 14、11、7 | 1/3 | 0/3 |
| 允许展开沿用原生效果延迟揭示 | 12、28、7 | 2/3 | 0/3 |
| 保持最近一次外屏提交，直到持帧释放 | 0、0、0 | 0/3 | 0/3 |
| 持续采样外屏合成，至原生过渡完成再切内屏 | 0、0、5 | 0/3 | 0/3 |
| 延后切内屏，并在执行原生展开调用时关闭 UIKit 隐式动画 | 5、0、0 | 1/3 | 0/3 |
| 展开启用原生遮罩和淡出，停用自定义清醒持帧和预热 | 0、0、0 | 0/3 | 0/3 |

启用原生遮罩和淡出时，三次展开均检出近黑原生帧，后两次 MOV 也有近黑帧，第一次合盖的交接未确认。第一轮透明度对照的 MOV 缺少结束索引，未计入表格；保留原件后重新冷启动采集，同一 FoldDisplay 摘要的第二份录像正常结束并通过逐帧解码。各轮的采样负载和时钟偏移不同，不能从单轮结果推算各候选的长期发生率。

诊断源码差异、摘要、录像、日志与网页计数保存在工作树的 `.build/safari26/`。下面的重放覆盖首轮时序和保留外屏帧造成的停顿。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
node "$reg/f5-safari-submission-report.mjs" .build/safari26/trace1.json
zsh "$reg/test-f5-safari-submissions.zsh" .build/safari26
```

隔离副本已恢复实验前的 FoldDisplay（`c651e052…`）。恢复后另行冷启动，21 项库和 daemon 的摘要与来源一致、根卷只读、诊断开关为 0，正常关机。18 次启动均以 0 退出，关机后的状态文件句柄为空。两个停机来源的磁盘、NVRAM、SEP 存储的 inode、大小及修改时间均与实验前一致。原面板电源回归通过，宿主录像时间线回归 24/24。

现有候选继续受三轮 18/18 和 Safari 前台内容双重约束。保留原生 Snapshot 是此前确认的产品决策。下一项对照需另行确认是否允许在隔离 VM 的 Safari 展开上评估系统 Live 过渡，以检验前台应用能否在交接期间持续提交可呈现画面。既有 Live 录像的前台是主屏幕，不能据此判断 Safari 的表现。

### Safari Live 试验的样式核验与宿主预检

2026-11-26 用户已批准仅在隔离 VM 中对 Safari 展开试验 `.continuousLive`。原三次冷启动 18/18 的连续性要求及九次展开不得显示主屏幕的要求继续有效。当前有 CoreMotion 铰链中继时，`display.posture` 的 `profile: continuous` 选择铰链的连续扫动方式。是否采用 Live 要从同次动作的 SpringBoard 协调器日志核实。

实验构建放在本工作树 `.build/live26`。驱动在每次展开前核验 Safari 前台 PID，随后请求临时更改应用过渡设置，合盖前请求恢复。诊断组件记录设置的原值和回读值，另有六秒恢复期限。该设置是否能使当前固件上的 Safari 选择 Live 尚待实测。正式 FoldDisplay、vphoned 和合入判据未改动。

样式检查读取同一启动 UUID 的客体时钟样本，将协调器的 `transition_perform` 对齐到每次请求与稳定后面板回执之间。它核对离开面板、前后台应用回执及时间范围内唯一的样式事件。测试三轮既有 Safari 归档，18 次实际样式均为 Snapshot，Live 检查在三轮都返回 1。另以已有主屏幕长扫动归档核对时间匹配，六次实际样式均为 Live。四项单元测试覆盖不同启动、重复事件、面板身份和时间边界。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
node --test "$reg/test-f5-safari-live-style.mjs"
# 每个 Live 实验轮单独核对样式。三轮的连续性与主屏幕检查沿用原验收入口。
node "$reg/f5-safari-live-style.mjs" "$round"
node "$reg/f5-duo-merge-gate.mjs" "$round1" "$round2" "$round3"
```

诊断 Bundle 已构建并通过 `codesign --verify --deep --strict`。普通宿主预检在创建 VM 进程前返回 AMFI 拒绝。上轮原 Bundle、上轮测试 Bundle 和本轮诊断 Bundle 的 `vphone-vm` CDHash 均为 `4eef5cb9513d6911e5b0ec65e4007ee46e7089d1`，三者本次预检均失败。原有两个回滚 Bundle 的预检也失败。上次成功预检在 `.build/safari26/runs/verify-original/preflight.log`，本次在 `.build/live26/*-preflight.log`。未查明宿主从可运行变为拒绝的原因。本轮没有启动 VM 或向客体写入组件，也没有可用于判定 Safari Live 的新录像。

### Safari Live 隔离副本实测

11 月 26 日晚重新执行普通宿主预检。用户提供的 AutoPhone 2.15.0（build 59，`vphone-vm` CDHash `c1cb1b6dcbd62fecc3499362f0e9ea6380e3c771`）通过 Bundle 严格签名检查和宿主预检。前轮使用的 Duo 2.18.0（build 65，CDHash `4eef5cb9513d6911e5b0ec65e4007ee46e7089d1`）这次也通过预检。为保留同一宿主录像和客体组件基线，以下实测全部使用 Duo。宿主预检结果变化的原因未查明。

每次展开前，驱动核验 Safari 前台 PID。每次合盖前恢复过渡设置，并在同一次动作的协调器日志中核对实际样式。下表中的每一行各使用一次独立冷启动。主屏幕识别器逐帧扫描从展开请求至稳定后面板采样结束的窗口，并在同轮录像中检查启动 Safari 前的主屏幕作为阳性对照。

| 实验设置 | 三次展开的实际样式 | 各次展开检出的主屏幕帧 | 同时通过连续性与前台内容检查的开合 |
| --- | --- | --- | --- |
| 将 `appTransitionStyle` 从 1 改为 0 | Snapshot | 14、22、10 | 3/6 |
| 临时关闭 `continuousSnapshotTransitionAvailable` | Live | 0、0、0 | 3/6 |
| 同一 Live 设置，展开时停用自定义持帧和原生内容观察 | Live | 0、0、0 | 1/6 |
| 同一 Live 设置，保留持帧并临时关闭 `morphBlurEnabled` | Live | 0、0、0 | 6/6 |

以上四轮的三次合盖样式均为 Snapshot。仅关闭 Snapshot 可用性时，第一次展开的 MOV 连续约 267 ms 显示 Safari 页内计数 49，同期网页已报告 52、54；第二次展开也有约 300 ms 的重复区间。停用持帧和原生内容观察后，三次展开均未通过原连续性检查。关闭模糊的单轮初验共扫描 459 张展开帧，阳性对照命中 7 帧。单轮成功后，另取三次冷启动执行原合入检查。

预检、实验源码、构建产物、样式报告、原始 MOV 与逐帧报告保存在本工作树的 `.build/live26/`。用于三轮验收的 FoldDisplay SHA-256 为 `7ba8a8de955786a534bf267776da7806cf65521c16d953bf4db1721e2bde4e52`。可使用以下命令分别重放协调器样式和三轮合入检查。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
lab=$PWD/.build/live26
rounds=("$lab"/runs/watch-recording-morph-formal-{1,2,3}/round-1)
for round in "${rounds[@]}"; do node "$reg/f5-safari-live-style.mjs" "$round"; done
TMPDIR="$lab" node "$reg/f5-duo-merge-gate.mjs" "${rounds[@]}"
```

三次正式冷启动的 18 次面板交接均已确认，九次展开均为 Live，九次合盖均为 Snapshot。原连续性与前台内容两项同时通过 16/18，分轮为 5/6、6/6、5/6。九次展开共扫描 1,361 帧，未检出主屏幕；三轮的主屏幕阳性对照分别命中 5、6、5 帧。原连续性展开 8/9、合盖 8/9，未达到 18/18。完整报告在 `.build/live26/formal-content.json`。

| 失败动作 | 请求、画面与时间证据 | 结论 |
| --- | --- | --- |
| 第一轮第一次合盖 | 铰链请求 28 ms 返回成功。协调器开始 Snapshot 的时间边界为请求后 1,778–1,833 ms，另两轮的首次合盖分别为 9–63 ms 和 4–61 ms。本轮外屏约在 2,008 ms 取得所有权，原观察窗口为 1,854 ms。 | 稳定后交接已确认，窗口内未取得目标外屏原生帧，目标方向缺少证明。协调器开始前的延迟原因未查明。 |
| 第三轮第二次展开 | 请求后约 1,161–1,696 ms，17 帧 MOV 和两张内屏原生 PNG 均显示页面计数 193，服务器同期收到 203–207。 | 可见画面停顿约 535 ms。服务器回执只能证明页面脚本执行；当前记录缺少这些页面帧首次提交到合成器的时间。 |

此外，保留模糊、使用内屏已有显示上下文直接呈现的单轮对照，三次展开也未检出主屏幕，连续性和内容合计 3/6。第一次合盖的交接日志未确认，保留驱动失败结果；第二、三次展开分别有约 372、163 ms 的重复。该轮 MOV 正常结束，离线使用原始驱动状态和 `--diagnose-round` 生成报告。

样式检查现要求同轮合盖明确为 `.continuousSnapshot`。合盖若为 Live、未知样式或有多次事件，检查失败。新增用例覆盖这几种情况。对上述 18 次正式动作重新执行样式检查，结果一致。

可用前述 `F5AnimationFrames.swift` 生成的工具重放第三轮的 MOV、PNG 与服务器回执，结果存于 `.build/live26/formal-3-ticks.json`。

```zsh
.build/duo26/interval-review/read-all .build/live26/runs/watch-recording-morph-formal-3/round-1
node --test Research/Integration/duo_m5_20261030/Regression/test-f5-{hold-report,source-report,safari-live-style}.mjs
```

同一三轮候选另行冷启动复测常亮锁屏，`aod-morph/scenario/sample-exit.txt` 为 0，6/6 次开合的交接均确认，均未触发清醒持帧。

最后一轮在关闭模糊的 Live 设置下，改用同一个已呈现的内屏图层上下文。FoldDisplay 摘要为 `37cdf04fecf13a5dcf3d96f73dce1e7ce68c5261cc81f0b716283ce87fa9988c`。交接 6/6，三次展开均未检出主屏幕，阳性对照命中 6 帧。两项条件合计通过 4/6。第二次展开的 MOV 在请求后约 299 ms 出现一帧近黑画面，第一次合盖在原观察窗口内没有目标外屏原生帧。报告在 `.build/live26/host-morph-diagnostic.json`。该设置未进入三轮验收。

隔离副本已恢复原 FoldDisplay（`c651e052…`），另一次冷启动核对了全部 21 项库和 daemon 摘要、只读根卷及诊断开关 0。19 个实际启动的 VM 进程均正常退出，关机后未见状态文件句柄。两个停机来源的磁盘、NVRAM 和 SEP 存储元数据均与先前记录一致。仓库自带的录像时间线回归 24/24；使用同一 Swift 时钟测试程序执行全部 F5 单元用例，29/29 通过。

若继续定位，下一项建议是把同一 Safari 页面帧的绘制和合成时间与 MOV 中的计数对齐，并对首次合盖记录铰链事件从提供方送达到过渡协调器开始的时间。两项取证分别涉及 Safari 的 Web 检查器时间线和 FoldDisplay 以外的铰链事件源，需要扩大当前仅针对 FoldDisplay 和 Safari 展开设置的诊断范围。

### 首次合盖的铰链回执、服务重启与 Safari 检查器

11 月 26 日在同一隔离副本重新检查了普通宿主预检、配对设备身份和客体设置。宿主能识别该副本的 UDID，Web Inspector 服务可以建立连接。客体 Safari 高级设置中，Web Inspector 和 Remote Automation 的开关均关闭。Web Inspector 是设备级开关；启用后，其他 Safari 页也可供检查。未改变开关或附加页面，本轮没有 WebKit 绘制和合成时间线。初始设置截图为 `.build/inspect26/advanced.jpg`。[WebKit 的 iOS 检查器说明](https://webkit.org/web-inspector/enabling-web-inspector/) [绘制与合成时间线说明](https://webkit.org/web-inspector/timelines-tab/)

原三轮使用同一 FoldDisplay（`7ba8a8de…`）。每轮的首次合盖回执都有铰链提供方发布的时间、当前角度和累计分发次数。代码在提交角度事件后发布状态，RPC 在取得状态后返回。读取前一次展开与本次合盖的状态，可核对同一服务从 180° 到 0°、分发次数增加、失败次数未增加。提供方回执给出源端已处理的时间；客户端收到姿态另查 CoreMotion 日志。直接读取磁盘上的偏好文件可能暂时仍为 180°，未用作 0° 送达的证据。

| 原正式冷启动 | watchdog 终止旧 locationd 与首次合盖的关系 | 提供方回执到 Snapshot 协调器开始 | 结果 |
| --- | --- | ---: | --- |
| 第一轮 | 回执比终止晚 211 ms | 1,777 ms | 外屏在原窗口结束后取得所有权 |
| 第二轮 | 回执比终止早 639 ms | 6 ms | 首次合盖通过 |
| 第三轮 | 回执比终止早 670 ms | 3 ms | 首次合盖通过 |

三个 watchdog 事件均来自隔离副本 `/var/log/vphoned.log`，已与各次客体 daemon PID 和请求时间匹配。三轮首次合盖 RPC 的往返分别为 28、38、41 ms。原失败轮的主要延迟在源端回执与开始过渡之间。三个正式轮没有录制 CoreMotion 的接收事件，无法回溯原轮中继内部的确切送达时间。

另做三轮冷启动，记录 CoreMotion 和 SpringBoard 的既有系统日志。前两轮在首次合盖请求之前已收到关闭姿态，Snapshot 过渡分别比提供方回执早 181、337 ms。第三轮的协调器在回执后 46 ms 开始。三轮都记录到 watchdog 终止原 locationd，随后新的 locationd 初始化铰链中继。它们与原轮共同表明冷启动期间的接收方状态会影响首次合盖。导致 watchdog 探测超时的内部原因未查明。

新增诊断录像用原判据分别通过 3/6、3/6、6/6。第二轮第一次合盖的驱动未确认交接，驱动退出码保留为 1。第一轮第一次展开确认为 Live；MOV 第 363、364 帧均识别出九个主屏幕标签，逐帧查看可见 Safari 计数和主屏幕图标同时呈现。对应 PTS 为 12.100、12.135 秒，分别在请求后约 509、544 ms。本轮阳性对照命中 12 帧。因此上轮九次展开均未检出的结果不足以认定 Live 设置已稳定消除主屏幕。原先 535 ms 的页面停顿仍缺少 WebKit 侧的绘制和合成记录。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
zsh "$reg/test-f5-first-close-replay.zsh"
TZ=Asia/Shanghai node "$reg/f5-first-close-report.mjs" \
    .build/live26/runs/watch-recording-morph-formal-1/round-1 .build/inspect26/daemon-watchdog.log
```

定向对照使用同一 Safari 测试页和显示构建，先保持展开，观察到旧 locationd PID 变为新 PID 后发出首次合盖。单次发送后，协调器在第一笔提供方回执后 1,679 ms 开始。第二轮在回执后 311、760 ms 再次发送当前 0°，协调器在 1,752 ms 开始。第三轮共发送十次，从第一笔至最后一笔共 2,480 ms，协调器在 1,684 ms 开始。三个副本会话最后均确认外屏。相同角度重发在这三轮没有缩短首次合盖的等待，不采用为修复。它们是定位实验，未计入正式通过数。原始事件、时间和面板回读保存在 `.build/live26/runs/hinge-after-restart-{single,repeat,window}/target/`。

下一步拟在隔离副本比较 vphoned 的 CoreLocation 存活探测与新 locationd 的姿态中继就绪时刻。若要调整 watchdog 的启动探测或恢复行为，其影响还包括定位服务恢复，需确认这一实验范围。Safari 侧建议临时开启隔离副本的设备级 Web Inspector，按测试页随机 URL 选中唯一目标，结束后关回并核对。正式门槛继续同时要求连续性 18/18 和九次展开均无主屏幕。

最后一次恢复后的冷启动 `verify-after-window` 确认原 21 项库、daemon 摘要、只读根卷和诊断标记 0。该轮正常关机，状态文件句柄为空。与上轮归档一起核对的 38 次实际 VM 启动均正常退出，两个停机来源的磁盘、NVRAM 和 SEP 存储元数据未变。F5 回归 29/29 通过，本节三轮首次合盖的归档重放也已通过。

## 11 月 27 日首次探测与 Safari 绘制时间

原 daemon 的两次定向冷启动均在观察到 locationd PID 变化后立即合盖。在仅观察、查询后重发当前角度两轮中，原生协调器分别在首个 0° 提供方回执后 1,758、1,690 ms 开始。CoreLocation 查询与之后的 PID 核对分别耗时 2,173、2,083 ms，均返回定位服务关闭。第二轮再次发送当前角度晚于过渡开始。该查询完成时刻无法用作更早的同步信号。原始数据在 `.build/live26/runs/ready27-{observe,sync}/target/`。

另在设备设置中打开隔离副本的 Web Inspector，只连接与本轮随机 URL 完全匹配的 Safari 测试页。第一页时间线记录了事件，但所有时间戳均为零；重放程序按预期拒绝该记录。第二次先执行 `Page.enable`，再开始 Timeline。检查器时间与 442 个页面计数及其 HTTP 回执匹配，记录到 1,176 个不同开始时刻的 Paint 和 5,165 个不同开始时刻的 Composite。三次展开窗口内各有 49、48、47 个 Paint 和 185、178、195 个 Composite。对应的绘制事件最大间隔为 295、314、206 ms，合成事件最大间隔为 296、229、149 ms。该轮原连续性通过 6/6，三个展开窗口共扫描 438 帧，未检出主屏幕，同轮阳性对照命中 5 帧；未复现历史 535 ms 停顿。WebKit 事件所属的页面计数可与 HTTP 回执核对；缺少历史失败发生时的 WebKit 时间线，原因未查明。第二轮结束时，已从设置截图确认 Web Inspector 和 Remote Automation 均关闭。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
node "$reg/f5-safari-timeline.mjs" .build/live26/runs/watch-recording-timeline27-b/round-1
node --test "$reg/test-f5-safari-timeline.mjs"
```

提前探测的隔离候选仅修改 Duo 的首次 CoreLocation 存活探测调度，将首次查询从启动后 15 秒移到后台队列就绪时。单次查询仍允许 10 秒，卡死后的恢复条件、重试上限和后续检查间隔沿用原实现。受测 daemon 摘要为 `421d05e7831e6af4e68e56c70e75d510af339fbede6866aac82a4d1057aadced`，FoldDisplay 仍为 `7ba8a8de…`。三轮正式采样使用关闭检查器后的原 10 Hz Safari 测试页，不附加铰链取样和 WebKit 时间线。所有轮次按启动顺序归档。

三轮的首次合盖均通过严格连续性，协调器分别在提供方回执后 6、5、7 ms 开始。三轮都记录到 watchdog 因无应答而重启 locationd。三次第二次展开的回执分别在重启后 2,174、1,143、561 ms，协调器分别在回执后 24、1,645、1,886 ms 开始。后两轮原观察窗口内缺少目标内屏样本和方向证据，稳定后均确认内屏交接。单独提前第一次探测未消除重启期间的交接延迟。三轮的正式结果为 16/18。九次展开共扫描 1,345 帧，未检出主屏幕，每轮阳性对照均命中 5 帧。常亮锁屏对照六次均确认交接，查询定位服务返回原值 `enabled=false`。

```zsh
rounds=(.build/live26/runs/watch-recording-early27-{1,2,3}/round-1)
for round in "${rounds[@]}"; do
    TZ=Asia/Shanghai node "$reg/f5-first-close-report.mjs" "$round" .build/trace27/early-formal-watchdog.log
    TZ=Asia/Shanghai node "$reg/f5-first-close-report.mjs" "$round" .build/trace27/early-formal-watchdog.log 0-2-open
    node "$reg/f5-safari-live-style.mjs" "$round"
done
TMPDIR="$PWD/.build/trace27" node "$reg/f5-duo-merge-gate.mjs" "${rounds[@]}"
```

第二个隔离候选在首次探测后记录逐笔起止时间，计划在启动后的头 15 秒每隔 1 秒复查。第一轮进程 PID 124 的首笔记录从系统日期 00:22:01.981 至 00:25:44.252，客体单调时钟只从 3.074 秒增加到 6.497 秒。用于选择调度间隔的 `Date().timeIntervalSince(started)` 因系统校时超过 15 秒，第二次探测实际在单调时钟 21.548 秒才启动。该实现未按设定执行启动期复查。第三个候选改用 `ProcessInfo.processInfo.systemUptime` 计算启动时长，保留每次查询的 10 秒超时，另行冷启动验证。

按系统日期调度的三轮合计 17/18，九次展开扫描 1,323 帧，未检出主屏幕，三轮阳性对照各命中 6 帧。第三轮第二次展开在请求后约 1,503–1,772 ms 重复显示计数 204，共九帧。期间一张目标内屏原生 PNG 显示 205，服务器收到计数 205、206、207。过渡层已在请求后约 902 ms 释放。至少一个已在内屏可读的新计数尚未出现在同期 MOV 中。由于只有一张原生样本完整落在区间内，无法确定后续各帧在何处停留。重放数据在 `.build/trace27/startup27-3-counters.json`，正式报告在 `.build/trace27/startup27-formal.json`。

单调时钟候选的 daemon 摘要为 `5288204ad66823c31b2f60fdcf84e92c479ed46563008032320129a43dffbea8`。第一轮的首次查询在客体 uptime 6.526 秒返回，第二次在 7.692 秒开始。缩短启动期复查间隔已生效。前两轮第一次展开的 180° 回执分别在 watchdog 重启后 561、249 ms，原生 Live 过渡分别在回执后 2,569、2,933 ms 才开始。原驱动均以 1 退出。第三轮相应回执在重启后 4,588 ms，过渡在回执后约 3 ms 开始，但另有 400 ms 的 MOV 重复。录像显示计数 52，服务器在该区间收到 57–60，没有完整落在区间内的目标内屏读数。三轮的首次合盖均通过。仅调整检测时间在各组中改变了受影响的操作，仍无法保证在服务重启期间发出的动作于原窗口内交接。

正式入口保留前两轮的驱动退出码 1，拒绝该组。逐轮诊断通过数为 5/6、5/6、5/6。九次展开共扫描 1,296 帧，未检出主屏幕，三轮阳性对照分别命中 6、4、5 帧。400 ms 重复位于展开请求后约 679–1,079 ms，共 13 帧，该轮在约 1,305 ms 释放过渡层。与前一组的 268 ms 重复位于不同阶段。单独冷启动的常亮锁屏六次均交接，定位服务查询返回 `enabled=false`。

最后一次定向采集在同一冷启动、同一测试页上同时记录 WebKit 与 FoldDisplay 的内屏页提交。回执匹配到 440 个页面计数。WebKit 有 1,178 个 Paint 和 5,189 个 Composite；FoldDisplay 有 494 笔同次启动的内屏页提交。三次展开的原观察窗口内分别有 114、84、119 笔完全落在窗口内的内屏提交，客体与宿主时钟偏移区间宽度均约 55 ms。原连续性 6/6，三次展开扫描 442 帧，未检出主屏幕，阳性对照命中 5 帧。此轮没有复现停顿，不能把该轮提交间隔用于解释此前失败。数据在 `.build/live26/runs/watch-recording-pages27/round-1/` 和 `.build/trace27/pages-{timeline,intervals,content}.json`。

已从设置截图核实 Web Inspector 和 Remote Automation 均关闭。`verify-post-pages27` 冷启动核实恢复原 daemon 和全部 21 项库、根卷只读、诊断标记为 0。累计核对的 65 次会话均正常退出，磁盘、NVRAM 和 SEP 存储没有遗留句柄，两个来源副本的停机元数据与先前记录一致。F5 离线回归 30/30，原三轮首次合盖归档重放通过。

下一步建议在隔离副本以系统工具采集 locationd 无应答时的线程栈，记录重启后 CoreMotion 铰链订阅首次建立的时间。现有提供方回执和 CoreLocation 查询均无法证明新接收方此时可以处理姿态；服务内部的阻塞点和订阅时间缺少直接证据。此项需要把诊断对象从 watchdog 和铰链提供方扩展到系统服务。六项上游改动继续留在候选分支。

## 11 月 27 日 locationd 线程栈与 CoreMotion 铰链订阅

在 27.1（24A94425）隔离副本向旧 locationd 发出 `location.services` 查询。查询超过 1.2 秒仍无回应时，用客体系统的 `spindump` 对已核对的 locationd PID 单独采样一秒，间隔 20 ms。三次独立冷启动的查询均未在 15 秒客户端观察窗口内返回。三份栈分别包含 51、50、50 个采样。用 Xcode DeviceSupport 中与报告二进制 UUID 匹配的库符号化后，三份报告均显示以下等待关系。

- `AriHost` 队列经 `ice::Client::start()` 进入 `AriHost::RegisterClient` 和 `Ari::AriClientXpc::registerClient`，停在 `_dispatch_semaphore_wait_slow`。
- `CLInternalServiceSilo` 等待同一 PID 内的 `AriHost` 线程。其他查询线程的等待链包含 `com.apple.locationd.synchronous`。该进程在此期间仍能转发铰链事件。
- 已定位到 ARI 注册等待。采样没有给出注册对端为何没有及时完成请求的证据。27.0 旧归档中的主线程与定位队列互相等待，不能直接用于解释本次结果。

保持原 watchdog 设置，在观察到 locationd 更换 PID 后送出合盖。按启动身份、watchdog PID、旧 locationd PID、新 locationd 打开 Crane 的日志、SpringBoard CoreMotion 的服务绑定和同一 SpringBoard 的 Snapshot 协调器事件核对。下表的“绑定”取 `Device,usagePage,65292,usage,33,hidserviceref,old,…,new,…` 首次更新事件，同时要求同次恢复中已观察到新服务可用。该时间是消费者绑定的日志时间。

| 冷启动 | watchdog 重启至绑定 | 0° 提供方回执至绑定 | 绑定至过渡开始 |
| --- | ---: | ---: | ---: |
| first | 2,780 ms | 2,228 ms | 25 ms |
| stack | 2,420 ms | 1,970 ms | 7 ms |
| sample | 2,858 ms | 2,200 ms | 32 ms |
| repeat | 2,529 ms | 2,023 ms | 19 ms |
| radio | 2,472 ms | 1,919 ms | 26 ms |

前两轮用于校准采样入口，取得订阅日志，未取得线程栈。后三轮同时取得有效线程栈。再做两次冷启动作为时序对照：分别在消费者绑定后 15、12 ms 取得 0° 回执，协调器在回执后 18、16 ms 开始。两轮的稳定面板均为外屏。定向对照按绑定时刻安排合盖，用于区分等待位置；正式验收仍从原操作请求计时。

另在隔离副本将首次 watchdog 探测推迟到 60 秒，单次检查超时保持 10 秒。旧 PID 79 在开机第 17 秒和第 50 秒的栈中仍是同一条 `AriHost` 线程等待注册。两次定位查询都超过 15 秒，随后 watchdog 仍因无应答而重启该进程。新 PID 461 返回 `enabled=false`。该设置没有消除启动阻塞，未作为修复候选。实验 daemon 摘要为 `c36236da20fa2e1f36f791f3209edba87b1da4ba2e844a399481ea856f51623a`。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
for name in first stack sample repeat radio; do
    TZ=Asia/Shanghai node "$reg/f5-relay-recovery.mjs" ".build/live26/runs/relay27-$name-observe" \
        .build/relay27/relay27-radio-observe-watchdog.log
done
node --test "$reg/test-f5-relay-recovery.mjs"
```

线程栈、符号化结果、提供方回执和服务日志位于各轮的 `target/`。重启日志位于 `.build/relay27/`。匹配版本的 libARI 包含服务名 `com.apple.commcenter.ari.rt.xpc`。下一步建议只读核对 CommCenter 侧的服务就绪、请求接收和应答时刻。该服务名是调查线索，现有证据不足以认定 CommCenter 已收到请求或内部阻塞。历史 535 ms 的 Safari 停帧仍是独立的未决问题。本轮没有产生满足合入条件的产品候选。

最后一次冷启动 `verify-relay27-final` 已确认恢复原 daemon 和全部 21 项库，根卷只读，诊断标记为 0。五份栈报告已归档在宿主，客体的五个临时路径均已不存在。累计核对的 79 次 VM 会话均正常退出，未遗留状态文件句柄，两个停机来源副本的元数据与原记录一致。F5 离线回归 31/31 通过，既有三轮首次合盖归档重放通过。

## 11 月 27 日 CommCenter 的 ARI 端点与 GNSS 初始化

实验使用原 daemon 和 21 项基线库，只在 `duo-panel-geometry-20261119` 上读取启动日志、CommCenter 的 launchd 描述和定位状态。冷启动时按副本 UDID 订阅日志，分别识别客户端连接、服务端监听和等待应答的事件。客体启动期间会校时，端点观察跨度和查询耗时使用宿主单调时钟。旧 PID、新 PID 以及跨重启才完成的查询分别记录。

CommCenter 的启动配置声明 `com.apple.commcenter.ari.rt.xpc` 为 Mach 服务。`services.status` 确认该进程正在运行。在三轮独立冷启动中，`services.print` 给出以下端点状态。普通电话服务的服务端监听和客户端活动提供同进程对照。

| 运行目录（`.build/live26/runs/`） | 采样次数 | ARI 端点 `active = 1` | `com.apple.commcenter.xpc` 的 `active = 1` |
| --- | ---: | ---: | ---: |
| `ari27-endpoint-three` | 33 | 0 | 33 |
| `ari27-follow-four` | 84 | 0 | 84 |
| `ari27-gnss-six` | 84 | 0 | 84 |

后两轮分别覆盖 82.940 秒和 80.278 秒。第一轮的 CommCenter 单进程栈包含 50 个样本。同一进程在启动时记录基带尚未达到 `kOnline` 所需状态。旧 locationd 和重启后的 locationd 都记录了连接 ARI 端点并等待注册应答。在 `ari27-peer-two` 可看到 CommCenter 为旧 PID 79 注册了普通电话事件；该记录属于另一服务。ARI 端点在所有观察时刻均未报告活动，未取得匹配该注册的服务端接收或应答记录。消息是否在 Mach 端口排队、是否曾在采样间隔内被消费，现有证据不能判定。

`ari27-follow-four` 中，旧 PID 79 的定位查询在 7,001 ms 达到客户端超时，查询结束时 PID 仍为 79。另一次在 PID 更换期间返回。新 PID 419 保持不变时，三次查询均返回原值 `enabled=false`，耗时分别为 2、2、1 ms。`ari27-gnss-six` 中，新 PID 412 的三次查询分别耗时 1、1、2 ms。两轮的 ARI 端点均持续报告相同状态。上述查询从 vphoned 发起。另在 `ari27-fresh-eight` 用两个新启动的客体客户端各查一次：旧 PID 79 保持不变时，单次求值超过四秒；新 PID 424 保持不变时，另一个客户端返回 `enabled=false`。这复现了独立客户端的差异。较早的 `ari27-fresh-seven` 只采到前半段，未计为完整对照。

从隔离客体只读取得的 locationd 与历史采样的映像 UUID 均为 `8E046C0B-6416-3AF3-8B37-08812FF95C42`。旧 `AriHost` 栈中多个帧所在函数引用了 `CLGnssProvider`、`CLGnssController`、`CLNilrInterfaceController`、`Constructing CLIceController` 和 `Starting ICE client`。运行日志也在同一 PID 下依次记录 GNSS 设备构造、ICE 控制器构造、启动 ICE 客户端、等待 ARI 注册应答。新 PID 也走了这些步骤。ARI 活动状态不足以单独解释新旧进程间的查询差异。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
for run in ari27-follow-four ari27-gnss-six; do
    node "$reg/f5-ari-endpoint.mjs" ".build/live26/runs/$run"
done
node --test "$reg/test-f5-ari-endpoint.mjs"
```

`GpsSimulatorTestMode` 出现在受测映像的 GNSS 控制器初始化函数中，同一函数包含进入模拟模式时关闭若干定位辅助功能的日志。待验证假设是该模式会改变对 ICE 的启动依赖。下一项实验建议仅在隔离副本临时改变这个设置，验证配置确实生效，比较旧 locationd 的首次定位查询、ARI 等待和首次合盖，再恢复原配置。该项会改变客体定位行为，超出本轮只读授权。它仅用于判断阻塞是否来自 GNSS 初始化，不能以模拟模式下的开合替代正式候选验收。

本轮八次隔离 VM 启动均已正常退出。最后一次核对了基线 daemon、全部 21 项库、只读根卷和诊断标记 0。连同既有归档累计核对 87 次会话，均无遗留状态文件句柄，两个停机来源副本的元数据与记录一致。F5 离线回归 33/33，既有三轮首次合盖归档重放通过。本轮没有产品代码变更或新增正式开合验收成绩。

## 11 月 28 日 GNSS 模拟模式与首次合盖

使用停机隔离 VM 的另一份 APFS 副本，机器状态在 `.build/gps28/vm/`，每轮数据在 `.build/live26/runs/gps28-*/`。同一组的 FoldDisplay、vphoned、Safari 测试页和 watchdog 设置相同。独立客体客户端在旧 locationd 存活时首次查询定位状态，超时为 4 秒。铰链提供方的 0° 回执和同次启动的 SpringBoard Snapshot 协调器日志用于测量合盖。定向实验没有运行九次展开的录像判定。

root 偏好域原来没有 `GpsSimulatorTestMode`。临时写入后文件回读为真，下一次冷启动的旧、新进程均未记录启用标记。已恢复原键状态。24A94425 的 GNSS 控制器读取 `com.apple.locationd` 域，偏好读取使用 `mobile` 和 `kCFPreferencesCurrentHost`。在 `/var/mobile/Library/Preferences/com.apple.locationd.plist` 的原始键不存在时临时加入该键，冷启动后旧进程和重启后的新进程都明确记录 `#Warning,GpsSimulatorTestMode,1`。模式生效后两者仍然启动 ICE 客户端并进入 ARI 注册应答等待。

将三份正常配置无应答栈按匹配映像 UUID 再核对，`CLInternalServiceSilo` 中的 locationd 帧均为映像内相同位置（十进制偏移 2406200、2393948）。包含首帧的函数引用 `-[CLInternalService getGnssBandsInUseWithReplyBlock:]` 和 `_CLDaemonGetGnssBandsInUse`。三份报告的内核等待关系均指向本进程的 `AriHost` 线程。由此可将排队的定位状态查询与正在占用同一串行队列的 GNSS 频段查询区分开。定向读取 locationd 与 CommCenter 的普通启动日志未取得该频段请求的调用方 PID；仓库产品代码中也未找到此方法或 C 接口的直接调用。

| 首次合盖实验 | 正常配置 | 模拟模式 |
| --- | --- | --- |
| 客体开机约 32 秒合盖，回执至原 SpringBoard 协调器启动 | 4 ms（恢复后）；启用实验前的正常样本为 7 ms | 37 ms |
| 观察到 locationd 更换 PID 后立即合盖，回执至协调器启动 | 1,824 ms | 1,878 ms |
| 旧 locationd 存活时，独立客户端的首次定位状态查询 | 4 秒超时 | 4 秒超时 |
| 重启时合盖，两次面板回读 | 均为外屏 LCD | 均为外屏 LCD |

固定时刻的模拟模式试验中，SpringBoard 从 PID 37 变为 456，首笔诊断回读没有面板名称。已记录的 37 ms 仅指原协调器开始，不能证明画面连续。第二组模拟模式的 SpringBoard PID 保持为 37；尚无依据将前一次进程更换归因于模拟模式。第二组的首次正常启动曾因设备状态查询超时而在写入设置前正常关机；已保留该轮记录，表中使用随后第一轮取得有效开合样本的对照。两组均不能代替三次冷启动、18 次连续性和九次展开的正式录像判定。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
for name in mobile-sim-restore mobile-normal-restored mobile-relay-normal-set-retry mobile-relay-sim-restore; do
    node "$reg/f5-gps-simulator.mjs" ".build/live26/runs/gps28-$name"
done
node --test "$reg/test-f5-gps-simulator.mjs"
```

在恢复正常定位配置后的两次冷启动中，旧 locationd 均记录了 `getGnssBandsInUseWithReplyBlock:` 事务创建事件。`gps28-peer-id-one` 中，在该事件前最近一次激活的同步连接来自 PID 203（searchpartyd），相隔约 2.8 ms。`gps28-peer-id-two` 中最近的同步连接来自 PID 181（symptomsd），相隔 27 µs，附近另有多个连接。两轮日志中的事务对象地址均不同于对应连接地址，未取得请求与某个客户端的直接关联。匹配构建的 CommCenter 主程序导入表也未发现 `CLCopyGnssBandsInUse`。这些证据不能确定频段查询的调用方。下一步建议在正常定位配置下，仅对发出这笔 API 请求的客体客户端记录进程身份、时间及调用栈，与服务端事务核对；该步骤将扩展当前诊断的进程范围。

隔离副本已恢复 root 与 mobile 域的原始键状态（均不存在），已核对原 daemon、全部 21 项库、只读根卷和 FoldDisplay 诊断标记 0。两轮有效模拟模式实验结束后，索引中均无本轮时间对应的 SpringBoard 或 jetsam 报告，单次 SpringBoard 更换进程的原因未查明。正常模式下独立定位查询在 watchdog 恢复后返回原值 `enabled=false`。原实验来源 VM 的磁盘、NVRAM 和 SEP 存储元数据与本轮开始时一致。F5 离线回归 35/35，原三轮首次合盖归档重放通过。本轮未修改产品代码，六项上游改动仍留在候选分支。

## 11 月 28 日 GNSS 频段查询的客户端

在正常定位配置下，`gps28-caller-one` 冷启动于客体时间 08:21:58.629334 记录到 `WirelessRadioManagerd(CoreLocation)[54]` 主动调用 `CLCopyGnssBandsInUse`。进程查询确认其可执行文件为 `/usr/sbin/WirelessRadioManagerd`。同一 PID 的 CoreLocation 队列在 50 个样本中均停留在该函数内，同一线程栈包含 `xpc_connection_send_message_with_reply_sync`。匹配映像 UUID 后用 Xcode DeviceSupport 符号核对了这两个函数。另两轮只监听活动日志时未捕获该客户端事件，不能据此判断该轮没有请求。

另做两次冷启动，对已识别的客户端和 locationd 在同一个一秒窗口取样，间隔 20 ms。每轮按两端的进程和线程 ID 核对内核报告的等待目标。两轮中，客户端均在等待旧 locationd 的 `CLInternalServiceSilo`，该队列均在等待同一 locationd 的 `AriHost` 注册线程。内部服务队列包含与前次匹配构建一致的频段请求栈帧。这些记录直接确认了阻塞链中的客户端。它对首次查询超时和合盖延迟的影响仍需干预对照。

| 冷启动 | 开机后取样时间 | 客户端 CoreLocation 线程 | locationd 内部服务线程 | locationd ARI 线程 | 样本 |
| --- | ---: | --- | --- | --- | ---: |
| `gps28-joined-one` | 20 s | 0x704 | 0xb2d | 0x9e0 | 50 |
| `gps28-joined-two` | 17 s | 0x8af | 0xb17 | 0xa0f | 50 |

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
symbols="$HOME/Library/Developer/Xcode/iOS DeviceSupport/iPhone19,4 27.1 (24A94425)/arm64e.x1/Symbols"
for run in gps28-joined-one gps28-joined-two; do
    node "$reg/f5-gnss-caller.mjs" ".build/live26/runs/$run" "$symbols"
done
node --test "$reg/test-f5-gnss-caller.mjs"
```

仓库的 iOS 27 可选精简配置已列入 `com.apple.WirelessRadioManager`。下一项实验建议在单独的隔离副本中只暂时停用该服务，保持正常定位配置，并在恢复服务后重复对照。对比指标为 GNSS 频段请求、旧 locationd 的首次查询、watchdog 重启和同一启动时刻的首次合盖。如果停用后不再重启，首次合盖以同一开机时间为基准。停用系统服务超出本轮只读范围。其余服务及正式定位、连续性和主屏幕验收仍按原条件执行。

本轮五次会话均正常关机。F5 离线回归 36/36 通过，既有三轮首次合盖归档重放通过。没有新增产品改动或正式开合验收成绩。

## 11 月 28 日单项无线服务冷启动对照

从已停机的 `.build/gps28/vm/` 创建 APFS 副本，仅在新副本上改变 `com.apple.WirelessRadioManager` 的启用状态。保持系统定位设置、原 vphoned 和 watchdog 配置。各轮分别核对 root、mobile 偏好域的 `GpsSimulatorTestMode` 键、该服务的 launchd 状态和其他服务的覆盖项。独立客体客户端查询定位开关，超时 4 秒。将首次合盖安排在客体开机第 29 秒，记录发送前的 uptime、铰链提供方的 0° 回执，以及同一 SpringBoard 首次开始 Snapshot 过渡的时刻。

临时停用期间另取三次不同启动 UUID 的冷启动录像，每次展开和合盖各三次。使用原生帧采样、原铰链操作和已有门限。九次展开均确认使用 Live，九次合盖均确认使用 Snapshot。每轮的三次展开分别扫描 453、453、465 帧，均未检出主屏幕，同轮阳性对照分别命中 11、9、12 帧。18 次面板交接均已确认，严格连续性分别通过 **1/6、2/6、6/6，合计 9/18**，展开 5/9、合盖 4/9。九个失败动作均有至少一段重复画面未能证实目标面板内容更新。录像只代表停用无线服务的实验配置。

第一轮首次合盖的 12 张连续录像帧均显示页面计数 146，跨 363 ms。同期服务器收到 148、150。完全落入该区间的四次原生取样均来自退出的内屏，分类为暗。第二轮第二次展开的 268 ms 区间内，录像和一张内屏图均显示 211，服务器已收到 218、219、220。页面回报不能证明对应数字已提交到目标面板。第三轮六次均通过，三轮没有支持将所有重复区间归于同一原因。

录像归档在 `.build/live26/runs/watch-recording-wrm28-off-formal-{1,2,3}/round-1`，合入判定在 `.build/wrm28/formal.json`，逐帧计数在 `.build/wrm28/counters-{1,2}.json`。

| 冷启动时无线服务 | 首次定位查询 | 原 locationd PID → 约 62 秒时 PID | 观察期 watchdog 重启 | 合盖前 uptime | 0° 回执至过渡开始 |
| --- | --- | --- | ---: | ---: | ---: |
| 原状态，启用 | 4 秒超时 | 79 → 421 | 1 | 29.07 s | 1,284 ms |
| 停用，第一次 | 返回 `enabled=false` | 78 → 78 | 0 | 29.37 s | 16 ms |
| 停用，第二次 | 返回 `enabled=false` | 78 → 78 | 0 | 29.61 s | 18 ms |
| 恢复启用 | 4 秒超时 | 79 → 432 | 1 | 29.08 s | 2,043 ms |

四轮的初始 locationd 均记录到正在等待 ARI 注册应答，约 62 秒时的独立定位查询均返回 `enabled=false`。停用的两轮均核对了服务未加载、未运行、无对应进程，其余六项 launchd 覆盖值与基线一致。该干预和恢复对照表明，该服务的启动参与了本构建的首次定位阻塞。停用它不能解释或修复全部画面连续性失败。

在第二次停用对照的 62 秒查询返回后，经服务接口恢复启用，再加载原只读系统卷上核对过标签和可执行文件的单个任务。PID 458 在客体时间 08:50:13.972672 调用 `CLCopyGnssBandsInUse`，PID 78 在 08:50:13.972879 记录到相应请求事务。在开机第 64.74、71.02 秒开始的两次查询均超过 4 秒，当时 locationd 仍为 PID 78。第 77.31 秒另一次查询由新进程存活期间返回。恢复无线服务时一并完成了这一轮的延后启动对照。单纯等待定位可用后再启动该服务，仍可复现阻塞。

额外的隔离诊断构建 `a26bdf58` 仅记录 FoldDisplay 已有取样的起止、渲染结果、可见性判断和提交条件。该轮连续性 6/6。三次合盖都记录到四个主要上下文渲染成功而可见性检查失败，随后又取得可见画面。该现象在通过轮也可观察到，不能据此认定它造成正式轮中的重复。该轮使用不同构建，未并入三轮成绩。诊断录像为 `watch-recording-wrm28-probe`。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
runs=.build/live26/runs
node "$reg/f5-radio-service-control.mjs" "$runs"/wrm28-{normal-stage,off-one,off-restore,normal-restored}
TMPDIR="$PWD/.build/wrm28" node "$reg/f5-duo-merge-gate.mjs" "$runs"/watch-recording-wrm28-off-formal-{1,2,3}/round-1
```

恢复时同次启动的 vphoned PID 122 在 08:50:26.845 记录因无应答终止 PID 78。服务进程 PID 458 在三次查询时均在运行。结果支持将后续无线实验限制到单项频段查询；若要改变该查询的行为，须另行确认。显示实验可在保持无线服务正常启用时，单独检验 Safari 合盖的 Live 样式是否减少合盖前半段的重复画面。此前授权的 Live 范围限于展开。两项实验均应独立进行，保留原验收条件。

通过 `services.enable` 恢复后，服务运行正常，launchd 为该标签保留了显式启用覆盖项；实验前没有该项。保留已停机的实验状态后，用未改动的来源重新克隆隔离机器状态。最后一次冷启动 `wrm28-original-overrides` 核对全部服务覆盖项与原始对照完全相同、服务 PID 54 正在运行、两个定位偏好键均不存在、原 daemon 和全部 21 个库一致、根卷只读、诊断标记为 0。本轮 14 次 VM 会话均正常退出，磁盘、NVRAM 和 SEP 存储无遗留句柄。来源副本三项状态文件的 inode、大小和修改时间与实验前一致。F5 离线用例 36/36 通过，三轮既有首次合盖归档重放通过。

## 11 月 28 日单次频段查询与 Safari 合盖 Live 对照

本轮从已恢复的停机副本单独克隆机器状态至 `.build/query28/vm/`。在 `query28-inspect` 冷启动中，`com.apple.WirelessRadioManager` 已启用，服务正在运行，无该标签的显式覆盖项，两个定位偏好域均无 `GpsSimulatorTestMode`。

从受测 VM 只读取得 `WirelessRadioManagerd`，映像 UUID 为 `9FFDC048-3D9E-30AA-9283-23ABC81BFAF4`。受测主程序仅有一处直接调用 `CLCopyGnssBandsInUse`。初始化逻辑检查 `CTSacDriverNeedGpsFreq`、`AntennaTuningForGpsBB20`、`SacPolicySupport`。任一项满足时，该路径注册 `CLGnssBandsChangedNotification`，并单独向队列提交初始查询。仅抑制后续通知仍会执行初始查询。`EnhancedCoreLocationGnssBandUse` 在另一处选择基带上报方法 `updateGpsbandsInfoForBB` 或 `updateGpsbandsInfoForBBv2`。上述三个能力也供其他无线逻辑使用。仓库内的定位接口实现定位状态查询、位置模拟和回读，没有匹配到仅改变无线服务这笔查询应答的接口。本轮在这些已查证位置没有找到单项干预入口，未更改无线配置，未取得抑制该请求后的定位或首次合盖数据。证据位于 `.build/live26/runs/query28-inspect/target/` 和 `.build/query28/radio.asm`。

无线服务保持启用，在隔离副本另行验证 Safari。第一组复用 FoldDisplay `7ba8a8de`。此实验在合盖和展开时均暂时关闭 `continuousSnapshotTransitionAvailable` 和 `morphBlurEnabled`，因此不能单独归因于样式。三次冷启动的分轮诊断分别为 1/6、5/6、5/6。协调器日志确认九次合盖和八次展开实际采用 `.continuousLive`。第三轮首次展开采用 `.continuousSnapshot`，发生在本次临时设置复原后约 420 ms。该动作的交接日志未能匹配，第三轮驱动退出码为 1，原三轮验收命令拒绝这些输入。分轮结果只用于定位失败动作。

三轮九次展开分别扫描 471、466、454 帧，同轮主屏幕阳性对照分别命中 15、11、11 帧。第三轮首次展开显示主屏幕，录像第 482 至 514 帧连续命中九个主屏幕应用标签，首末命中帧相距 1.065 秒；第 497 帧可见应用图标和 Dock。其余八次展开未检出主屏幕。该次展开前后均核对到同一 Safari 进程，因此仅用前台应用标识或动作后的截图不足以验收。第一轮第二次合盖已确认采用 Live，仍有约 368 ms 的重复区间，录像和目标面板采样均显示页面计数 314，同期测试页回执为 322–325。页面计数差异发生的位置仍待定位。

复验使用下列命令。样式检查默认要求展开 Live、合盖 Snapshot，只有显式指定 `--live-close` 才要求两个方向全部为 Live。保留原生画面连续性和逐帧主屏幕检查的原阈值。

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
runs=.build/live26/runs
node "$reg/f5-safari-live-style.mjs" "$runs/watch-recording-query28-both-live-3/round-1" --live-close
TMPDIR="$PWD/.build/query28" node "$reg/f5-duo-merge-gate.mjs" "$runs"/watch-recording-query28-both-live-{1,2,3}/round-1
TMPDIR="$PWD/.build/query28" node "$reg/f5-duo-merge-gate.mjs" --diagnose-round "$runs/watch-recording-query28-both-live-3/round-1"
```

第二组单独检验合盖样式。隔离 FoldDisplay `9e400ac8` 在合盖时保留原来的 `morphBlurEnabled=true`，展开沿用既有实验配置。测试驱动在稳定后的面板与前台应用回读完成后才撤销标记。新宿主包未通过当前机器的 AMFI 启动预检。使用原有宿主，经项目的 `environment.install` 仅在隔离客体安装该 FoldDisplay，收到须重启的回执，未重启任何服务进程。随后冷启动时宿主自动将磁盘上的 FoldDisplay 同步为 `7ba8a8de`，采样前后根卷均为可写。相同启动 UUID 的 SpringBoard PID 37 仍记录了新构建独有的六次设置回读。三次合盖的模糊开关均为开启；三次展开均按既有配置关闭。每个动作都匹配该进程唯一一次预期的 Live 过渡。组件身份仅能从运行中日志确认，此轮仅作诊断。

该轮确认交接 6/6，按原条件逐项检查通过 5/6。三次展开共扫描 470 帧，均未检出主屏幕，阳性对照命中 11 帧。首次合盖有两段重复。第一段从合盖请求发出后约 895 ms 开始，持续 267 ms，录像计数为 150，期间接收到页面计数 154，没有完全位于区间内的目标外屏采样。第二段从请求发出后约 1,395 ms 开始，持续 400 ms；13 帧录像及两张窗口内的原生外屏 PNG 显示模糊的测试页，两张 PNG 的亮度摘要相同，页面回执为 159–161。模糊画面中的数字未能可靠识别。两段均发生在本次持帧释放（请求后约 2,033 ms）之前。即便协调器已选择 Live，目标外屏采样和宿主录像仍可同时出现重复。导致外屏内容未更新的原因未查明。

恢复后的独立冷启动 `query28-style-final` 中，原始 locationd PID 79 首次定位查询超过 4 秒，日志中仍可见 ARI 注册等待。合盖前读到同一 PID 79，铰链回执为 10:31:53.676，协调器在 10:31:53.693 开始合盖过渡，延迟 17 ms；watchdog 在 10:31:54.007 记录终止 PID 79。启动后 62.30 秒的复测在新 PID 430 存活期间返回定位原值 `enabled=false`。本例表明首次定位查询超时可以与及时进入合盖过渡同时发生。此轮使用原始 FoldDisplay，没有干预频段查询。

最终冷启动核对无线服务正常运行（PID 54）、六项 launchd 覆盖与原副本完全一致、两个定位偏好域均无模拟键、原 daemon 和 21 项库摘要一致、根卷只读、诊断标记为 0。本轮启动成功的 12 次 VM 会话均正常退出，磁盘、NVRAM 和 SEP 存储的最终句柄检查为空。未启动 VM 的预检目录单独保留。来源副本三项文件的 inode、大小和修改时间与实验前一致。F5 离线测试 38/38 通过，三轮历史首次合盖归档重放通过。

```zsh
r=.build/live26/runs/watch-recording-query28-controlled-diagnostic/round-1
node "$reg/f5-safari-live-style.mjs" "$r" --live-close --check-settings
TMPDIR="$PWD/.build/query28" node "$reg/f5-duo-merge-gate.mjs" --diagnose-round "$r"
node "$reg/f5-gps-simulator.mjs" "$runs/query28-style-final"
```

## 11 月 28 日首次合盖外屏的画面来源

无线服务保持运行，两个定位偏好域保持原值。重放 `watch-recording-query28-controlled-diagnostic` 的首次合盖时，取与该动作同一启动 UUID、同一 SpringBoard PID、同一持帧世代的事件。仅计客体取样的完整校准时间范围落在宿主重复区间内的记录。400 ms 区间内有七条 `hold_frame_update`，涉及三个 IOSurface，均在持帧图层提交之后记录。七条记录的 8×8 网格最大 RGB 均为 210，与两张原生外屏 PNG 在同一位置取样所得的最大值相同。旧日志未标记实际渲染分支，单个最大值也不能唯一识别图像。较早的 267 ms 区间内没有时间范围完整落入的提交记录，应单独判断。

在隔离 FoldDisplay `cd833e84` 中，为既有取帧分支记录实际采用的渲染路径，并在已有只读 IOSurface 锁内记录 12×12 个 RGB 像素。保持原有提交、内容判断和持帧释放逻辑。另一已通过启动预检的基线宿主驱动该诊断轮，自动同步后客体磁盘组件与 SpringBoard 已加载的实验组件不同，本轮仅作归因。首次合盖再次出现 467 ms 重复（15 张宿主帧）。该区间内三次提交均从四个可显示上下文的列表取帧，使用三个不同 IOSurface，三个网格逐字节相同。稍后采集且完整位于区间内的外屏原生截图 `guest-18.png` 的 144 个 RGB 像素、432 个通道值与三次提交逐点相同。同期没有使用备用窗口列表。这次复现将重复定位到进入持帧图层的合成内容；单凭网格仍无法区分列表中哪个上下文产生了这幅画面。原 400 ms 区间和本次 467 ms 区间来自不同冷启动。

将原 400 ms 和新 467 ms 各区间的首、中、末宿主帧与相应外屏 PNG 按面积缩小到 64×64 后对比，三帧每通道平均绝对误差分别约为 1.93/255 和 1.93/255；区间结束 750 ms 后的对照帧分别约为 24.69/255 和 24.69/255。录像与外屏原生采样有相近的图像内容，渲染路径仍须用独立对照识别。

在 `watch-recording-cover28-full-retry` 中，合盖所有权切换后，持帧改用排除自身的完整 LCD 合成结果，原内容判断、降级路径和释放条件沿用基线。首次、第二次合盖仍分别重复 200、233 ms。这两个区间内可确认的更新均取自原上下文列表。在 `watch-recording-cover28-effect` 中，以完整 LCD 为基线，在独立比较表面上另行排除 `SBContinuousFoldController` 标识的外屏效果窗口，再恢复完整 LCD 取样。八组对照中有三组前后基线网格相同，额外排除效果窗口的网格也相同。其他组前后基线有变化；比较使用相继发起的渲染，共用比较表面，不能排除所有时刻该窗口的贡献。该轮首次合盖的另一个 400 ms 重复区间，排除持帧自身的完整 LCD 仍提供四次相同网格，其中两次早于与其逐点相同的目标外屏 PNG。

`watch-recording-cover28-early` 原计划验证将完整 LCD 取帧提前至 Live 合盖开始。11 月 30 日复核发现，部署回执记录候选 `b082e81a…`，但该录像的 `environment.json` 和 `environment-after.json` 均记录基线 `c651e052…`。下列结果仅描述该轮观测。该次三次合盖均无达到 150 ms 的重复，逐项通过 3/3。整轮 5/6；首次展开有一条 `degrees=null` 的 SpringBoard 回读。三次展开扫描 464 帧均未检出主屏幕。四个构建或设置不同的诊断轮分别为 2/6、2/6、2/6、5/6，不能合计作同一候选的验收。按最新推进顺序暂停该候选的三轮验收，未采用提前释放持帧的方案。

在 `watch-recording-cover28-root` 的首次合盖，独立表面顺序绘制全部四个可显示上下文、主屏的 `UIRootSceneWindow` 上下文、其余三个上下文、再绘制全部四个。第三组取样的两次完整基线一致。单独绘制根场景的 144 个 RGB 点与完整基线全部相同，只绘制其余三个上下文的最大 RGB 为 0。这个结果将重复画面的输入定位到根场景合成树。它不区分根场景内部的 Safari 场景和系统过渡子层，也不能单独判定当时物理外屏的最上层。

### 首次合盖的持帧可见性对照

`watch-recording-cover28-visible` 只执行一次准备展开和一次首次合盖。仅在 Live 合盖的 FoldDisplay 持帧图层上增加品红与青色标记，再短暂隐藏和恢复该层。原生过渡配置保持原值。时间均从合盖请求发出起算。

| 观测 | 时间 | 含义 |
| --- | --- | --- |
| 宿主连续 14 帧重复 | 521–954 ms，首末相距 433 ms | 第一张呈现标记的录像帧在此区间之后。 |
| 宿主可见成对标记 | 987–1,321 ms，共 11 帧 | 该时段的外屏确实呈现了 FoldDisplay 持帧图层。标记首次出现时，页面中央区域仍与前一帧相同。 |
| 持帧设为透明后 | 1,354、1,387、1,421、1,454 ms | 四帧宿主录像为近黑，标记消失。两张同段原生外屏截图也为近黑。提前撤下持帧会在该时点露出黑屏。 |
| 请求恢复持帧 | 客体时钟换算范围为 1,451–1,510 ms | 约 1 ms 后原有逻辑已请求释放。录像未再次呈现标记，没有第二个可见对照段。 |

这些时间能够识别实际显示过持帧图层的时段，也能确认隐藏它的直接后果。433 ms 重复区间内没有从可见持帧切到可见底层的对照，原 400 ms 的最终呈现无法唯一归因给持帧或系统过渡层。已停止同类显示实验，保留原显示合入条件。完整报告和录像按上述目录名保存在 `.build/live26/runs/`，逐点对照和分轮结果在 `.build/cover28/`。可从当前工作树重放：

```zsh
reg=Research/Integration/duo_m5_20261030/Regression
zsh "$reg/test-f5-closing-source-replay.zsh"
node "$reg/f5-closing-visibility.mjs" .build/live26/runs/watch-recording-cover28-visible/round-1
```

**构建产物与恢复。** 为提前取帧构建和可见性对照准备 Bundle 时，复制了指向工作树 Debug Bundle 的符号链接，两次组件写入实际修改了该构建产物。先前报告的独立包预检不能证明独立包可用。可见性轮的只读根卷和该轮组件摘要有实际回执；这轮未用于合入验收。中间两次名为“恢复”的会话仍指向被替换的产物。最终从已有构建缓存按实验前的完整 SHA-256 恢复 FoldDisplay `c651e052751495cf7f3a0bb87592820747d9967281edd4131886efcdf3cde145`，重新封装并通过 Bundle 严格签名校验和项目准入检查，宿主 VM 可执行文件的 CDHash 为 `4eef5cb9513d6911e5b0ec65e4007ee46e7089d1`。在 `cover28-corrected-final` 独立冷启动中，原 daemon 和 21 项库清单均与实验前归档相同、根卷只读、诊断标记为 0，无线服务正常运行、服务覆盖原样，两个定位域均无模拟键。隔离副本已正常关机；已核对来源磁盘、NVRAM 和 SEP 存储的 inode、大小和修改时间。未变更宿主安全设置。
