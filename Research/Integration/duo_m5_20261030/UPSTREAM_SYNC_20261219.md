# Duo 合并 main 与后端回归验证

2026-12-19，macOS 27.0，Apple Silicon，Debug 构建。

## 合并范围

在 `duo-integration-20261030` 的 `22944be4` 上合入 `main` 的 `264294a3`。共同祖先为 `e040851e`。上游共 12 个提交，包含 PR #1060、#1064、#1065 和 #1066。解决了 20 个文件的文本冲突。未改动固件补丁、客户机守护进程或客户机动态库源码。

## 后端选择

| 条件 | 结果 |
| --- | --- |
| `guestProductType=iPhone19,4`，未保存 `backend` | 使用 `pv3`。普通配置编辑保留字段缺省状态。 |
| 其他机型或缺少机型标识，未保存 `backend` | 使用上游默认值 `hypervisor`。虚拟机目录名不参与判断。 |
| 清单已保存 `backend` | 普通启动使用该值。`vm config --display` 保留后端设置。 |
| `vm launch --backend` | 仅覆盖本次启动，优先于清单。 |
| DFU | 始终使用 `pv3`。显式指定 `--dfu --backend hypervisor` 会返回参数错误。 |

Launchpad 在普通启动和模板设置前读取清单，向 `host preflight` 和启动命令传入相同后端。相同 Bundle 版本下，两种后端的并发预检分别处理。只有 PV=3 预检使用原有的 PV=3 宿主机检查。Launchpad 与 Bundle 的接口版本为 `2.22.0`，Launchpad 要求 Bundle 至少为 `2.22.0`。保留已有机器的版本绑定。升级时为绑定旧版的机器选择配套的 Bundle。

后台启动和 Launchpad 等待客户机时先检查 `vphone.sock`，再按需通过 `vphone-vsock.sock` 请求健康状态。两次探测共用剩余等待时间。普通 RPC 保留逐次读取的超时设置。

## 构建与离线验证

| 检查 | 结果 |
| --- | --- |
| VPhone 与 VPhoneLaunchpad | 构建通过。Bundle 校验与 `codesign --verify --deep --strict` 通过，包含 `vphone-vm` 和 `vphone-hv`。 |
| VPhoneCoreKitTests | 94 个套件共 1091 项，串行和默认并发各通过一轮。 |
| VPhoneRestoreTests | 7 个套件共 73 项通过。恢复客户端独立测试的 libusb 和 IOKit 替身分别通过 10 项和 11 项。 |
| [CLI 配置与启动选择](Regression/display-config.zsh) | 旧配置、单次覆盖、已保存后端、DFU、两种后端与三种显示模式的组合、无效操作前后配置一致性均通过。隔离的 CLI 根据缺少的同目录可执行文件验证启动分派。 |
| 后台启动 | 启动锁交接、并发启动拒绝和超时后的停止提示通过。 |
| Launchpad | 17 个独立测试脚本通过，包括后端并发隔离、版本绑定、模板和取消处理。 |
| 显示与输入 | 截图和触控坐标、方向保持、鼠标模式、相机自动化测试通过。合成录屏保留 320 ms 采集间隔，24 项关联测试通过。 |
| 内存与通信 | 客户机内存 344 项、内存转储 24 项、RPC 错误转发 8 项、健康检查 6 项、HTTP 读取 4 项、Shell 转发 6 项均通过。 |
| 其他检查 | 蓝牙 HCI、GUI 定位、启动稳定性、Duo 录屏回执、运行环境清理与显示标记测试通过。 |
| 手册 | 核对中、英、日、韩四种语言的 24 个页面，184 个本地 Markdown 链接均有目标文件。文档站本地构建通过，未发布。 |

### 网络测试复核

首轮用户态网络启动测试超过原有 5 秒时限。原因未查明。单独复测和两轮完整测试均通过，未改变时限。

TCP 代理连接上限测试单独重复 6 轮均失败。本机 `kern.ipc.somaxconn` 为 128。增加临时诊断后，3 轮失败时首次记录的 `SO_ERROR=54` 对应已发起与已接收连接数分别为 196/65、178/46、143/13。测试代理改为每 32 条等待一次接收进度，连续 20 轮通过。测试在发起第 257 条连接前后均检查保留 256 条，并检查第 257 条收到重置。未修改生产代码的 TCP 连接上限。

## 非 Duo 客户机验证

使用已停机的 iOS 27.0.1（24A446）虚拟机的独立 APFS 副本，在副本上关闭客户机网络、定位同步、开发者隧道与硬件蓝牙。运行 `vm launch --headless --detach --timeout 120`，收到 `vphoned` 响应后执行 `vm stop`，检查磁盘、NVRAM 和 SEP 存储文件的句柄。

两轮 Hypervisor 启动分别在 66 秒和 45 秒后收到响应。两次停止都成功。第二次停止后，目录仍有 `vphone-vsock.sock`、`vphone-camera.sock`、`vphone-usb.sock` 和 `vphone-usbmuxd.sock`。启动进程退出后，CLI 现在对这四个路径和 `vphone.sock` 复用 `VPhoneUnixSocket.removeStale`。回归测试检查清理时保留仍在监听的套接字与普通文件。

最终构建复测两轮。`vphoned` 分别在 45 秒和 41 秒后响应，两次启动、两次停止的退出码均为 0。两次停止后，5 个套接字路径均不存在，状态文件均无打开的句柄。核对源虚拟机的 10 个配置和状态文件，inode、修改时间与大小均未变化。已删除临时副本和隔离用户目录。上述运行结果仅覆盖非 Duo 机型。

## Duo 客户机验证

新建独立的 `duo-regression`，使用 4 个 vCPU、4096 MB 内存、64 GB 稀疏磁盘和关闭的客户机网络。使用仓库固件目录中的 iOS 27.2（24B91020）与 cloudOS 26.4（23E5207q）运行 `fw prepare`，恢复目录生成成功。实际清单记录 `guestProductType=iPhone19,4` 和 1398×2034、460 ppi 的外屏参数。清单没有 `backend` 字段，`vm info --json` 返回 `pv3`。

Hypervisor 宿主机预检通过。新构建的 Bundle 和本机已有的 2.15.0 Bundle 在 PV=3 预检时均返回 `AMFI blocked vphone-vm, so the VM could not start.`。新建机器执行 `vm launch duo-regression --dfu` 返回相同错误，退出码为 1。启动前后清单逐字节一致，磁盘和 SEP 存储均无打开的句柄。本机没有可用的 Duo 模板。未改变宿主机安全设置。

默认 PV=3 启动和 DFU 恢复仍需能运行 PV=3 的宿主机。以下实验单独验证 Hypervisor 直接引导 RestoreRamDisk 的路径。

### Hypervisor 直接引导 RestoreRamDisk

本机 `csrutil status` 报告 `unknown (Custom Configuration)`，其中 `Debugging Restrictions: disabled`。实验期间未更改 SIP、AMFI 或允许列表。本轮结果不能作为默认 Full-SIP 配置的验证记录。预检输出见本机 `diagnostics/pv3/preflight.log` 和 `old-preflight.log`。

2026-12-19 至 20 日，在 `duo-integration-20261030` 的 `692a6398` 工作区继续验证。使用上述 `duo-regression`、OpenSEP、已准备的 `hv-restore-fw/` 和该 VM 的 ECID。实验记录位于本机 `.build/duo-20261219/diagnostics/<轮次>/{vm,restore}.log`。原始票据、清单和初始 SEP 存储分别保存在 `ticket.before.shsh`、`config.before.plist` 和 `SEPStorage.before`。

| 实验设置 | 结果 |
| --- | --- |
| Run 6，预先启动 SEPOS | `0x60D` 命中 `/dev/disk0`，IONVRAM 可用。`0x609` 执行 `seputil --restore+art -` 时 SEP ROM 超时，内核在 `_captureiBICKCV` 触发 panic。 |
| Run 7 至 9，由客户机从 SEP ROM 启动 | 旧票据的 `snon` 为 20 个零字节，与 ROM 返回值不同。通过 VM 的 usbmuxd 套接字读取 ROM 的 SepNonce，向 Apple TSS 重新请求 SHSH。新票据下 `seputil` 返回 0，随后 AppleSEPXART 在检查 `_gigalocker_state.available` 时触发 panic。 |
| Run 10 至 12，RestoreRamDisk 的 `sepfw-load-at-boot=0` | `0x609` 通过。`newfs_apfs` 报 `tx_flush sync/barrier failed: 45`。Run 11 记录到 `FLUSH` 后的请求类型为 `0x10000`。接入磁盘写入屏障后，Run 12 的 `format_media` 和 `init_gigalocker` 均返回 0。系统卷元数据传输时主连接中断。 |
| Run 13，复用上次中断的磁盘 | `newfs_apfs -C /dev/disk1` 返回 `already a synthesized APFS device: Resource busy`。随后成对保留失败的 Disk.img 和 SEPStorage，使用同容量空白稀疏磁盘及初始 SEPStorage 重试。 |
| Run 14a，限制 mux 单包负载，按接收窗口发送，在发送锁内更新序列号 | 系统卷元数据传输完成。`disk1` 报 30 次 `memory allocation error`。ASR 写入 9% 时 `restored_external` 收到 SIGBUS。原因未查明。 |
| Run 15，根盘协商 VirtIO 间接描述符 | ASR 进度到 100%，流传输和回读摘要均匹配。`commit_sep_os`、`install_root_hash`、`write_ticket`、`install_kernel_cache` 均返回 0。`0x68B` 验证 `msys` 时报告 `certificate trust evaluation failed` 和 `img4_firmware_execute failed: 80`。 |
| Run 16，按票据补充 `/chosen/chip-epoch=1` | AppleImage4 报告的 `CEPO` 从 `n/a` 变为 `0x1`。封印前 135 个检查点返回 0，包含 `0x688 (populate_preboot_volume)`。`0x68B (seal_system_volume)` 仍返回 6。 |
| Run 17，设置 `mix-n-match-prevention-status=1`，要求组件匹配启动清单 | 客户机报告 `AMNM=0`。传输和回读摘要均匹配。封印前 135 个检查点返回 0，`0x68B` 仍报告相同错误。 |
| Run 18a，使用最终 VPhone.bundle 在独立目录引导原始 cloudOS RestoreRamDisk 和 RestoreTrustCache | 两个组件的 SHA-384 分别与票据的 `rdsk.DGST`、`rtsc.DGST` 相符。其余 5 个引导文件、配置和 SHSH 与 Run 17 一致。ASR 传输和回读摘要均匹配。封印前 135 个检查点返回 0，`0x68B` 仍返回 6。 |
| Run 19，在独立副本补充 `/chosen/manifest-properties/love` | `libignition` 与 AppleImage4 均读到 `23.5.207.5.17,0`。传输和回读摘要均匹配。封印前 135 个检查点返回 0，`0x68B` 仍返回 6。 |
| Run 20，启动器从混合清单读取版本 | 版本字段生效，封印前 135 个检查点返回 0，`0x68B` 返回 6。诊断程序未保存目标响应。 |
| Run 21，按虚拟 USB 的 Bulk OUT 完成顺序重组封印元数据响应 | 流传输和回读摘要均匹配，封印前 135 个检查点返回 0。发送的 `msys` 和票据与本机原件逐字节一致。AppleImage4 报错 80，`0x68B` 返回 6。 |
| Run 22，在 Run 18a 组件组合的基础上改用清单指定的 release KernelCache 和 TXM，沿用版本字段修复 | 完整 Bundle 引导成功，`0x609` 通过。流传输和回读摘要均匹配，封印前 135 个检查点返回 0。封印时仍为 `dr = -1, ct = 0x0, error = 80`，`0x68B` 返回 6。 |
| Run 23，用完整 Bundle 引导 7 个按恢复清单个性化的 IMG4，包含原始 DeviceTree | ASR 到 100%，流传输和回读摘要均匹配。`0x609`、`0x688` 等 135 个检查点返回 0。AppleImage4 验证 `msys` 时仍报错 80，`0x68B` 返回 6。 |
| Run 24，移除直连模式合成 ApNonce 的逻辑，使用与 Run 23 相同的七个引导文件和离线 SHSH | ASR 写入和校验均到 100%，传输和回读摘要均匹配。封印前 135 个检查点返回 0。AppleImage4 验证 `msys` 时仍报错 80，`0x68B` 返回 6。 |

Run 15 和 16 使用同一份 TSS 响应。`ApImg4Ticket` 的 SHA-384 为 `15fbe7be6617dd151c15467d450783ceaf9c6059a1f79d5811a18202fcd72105f9dd338e4201a7cee8e643b1c4f8927c`，与 AppleImage4 日志中的 `CHMH` 一致。`Firmware/141-28898-095.dmg.aea.mtree` 的 SHA-384 与清单中的 `Ap,SystemVolumeCanonicalMetadata.Digest` 和票据中的 `msys.DGST` 一致。用 OpenSEP 固定版本携带的 Apple DDI 根证书公钥核对签发证书的签名，再用签发证书公钥核对 IM4M 的签名，OpenSSL 两次均返回 `Verified OK`。这两项检查仅覆盖签名字节。客户机拒绝该组件的原因未查明。

### PV=3 对照与系统卷封印

本机可用的 PV=3 串口记录为 `~/Library/Logs/vphone-launchpad/autophone-b.log` 第 93 至 95、333 至 336、358 至 381、1181 行。该 VM 使用 cloudOS 26.4（23E5207q）与 iOS 27.0.1（24A446）。记录覆盖普通磁盘启动，未包含恢复阶段的 `seal_system_volume`。Duo 实验使用相同 cloudOS 和不同的 iOS 用户空间。

| 观察项 | PV=3 普通启动 | Run 17 直接恢复 | Run 19 直接恢复 |
| --- | --- | --- | --- |
| AppleImage4 内核扩展 | `349.100.9~2013` | 同左 | 同左 |
| 设置 boot UUID 的错误码 | 78 | 78 | 78 |
| 获取 `cptx`、`c1bt` nonce 的错误码 | 13、6 | 13、6 | 13、6 |
| `libignition` 的硬件目标、启动类型 | `d47ap`、`local` | `vphone600ap`、`ramdisk` | `vphone600ap`、`ramdisk` |
| `secure boot level`、`platform` | `0x0`、`0x2` | `0x0`、`0x2` | `0x0`、`0x2` |
| `libignition` 的系统版本 | `23.5.207.5.17,0` | `n/a` | `23.5.207.5.17,0` |
| 封印时 AppleImage4 的 `love`、`vnum` | 无记录 | 均为 `n/a` | 均为 `23.5.207.5.17,0` |
| 封印时 `i4ct`、`dr`、`error` | 无记录 | `0`、`-1`、`80` | `0`、`-1`、`80` |

通过只读磁盘副本提取 PV=3 Preboot 的 DeviceTree 和备份、Run 17 Preboot 的 DeviceTree。另取原始 cloudOS DeviceTree、`hv-restore-fw/dt.im4p` 和按恢复清单个性化的 `RestoreDeviceTree`。对六个样本的 `/chosen`、`manifest-properties` 和 `manifest-object-properties` 排除 `Unused*` 后，87 项属性的名称、长度、模板标志和属性值 SHA-256 均相同。磁盘模板中的 `image4-cert-type` 为 0，`boot-manifest-hash` 全零，`manifest-properties` 未包含 `love`。这些值不能确定 PV=3 的 iBoot 在恢复时传给内核的属性。见 `diagnostics/pv3/compare-dt-values.log` 和 `*.chosen-values`。

PV=3 和 Run 17 的 DeviceTree 内嵌票据均使用 `ZFE01-SDOM1-TssLive-ManifestKey-RevA-DataCenter`，签发证书 SHA-256 指纹相同。Run 17 Preboot 的 DeviceTree、根哈希、SEP 固件、SPTM、TXM 和静态信任缓存所带 IM4M 均与该 VM 的 `ApImg4Ticket` 逐字节相同。见 `diagnostics/pv3/cert-fingerprints.txt` 和 `embedded.log`。

Run 19 的 `vm.log` 第 4989 至 4994 行确认用户态读取了版本。第 5079 至 5116 行记录 `CHIP_AP_SHA2_384` 对 `msys` 执行载荷验证，`Img4DecodePerformTrustEvaluationWithCallbacks` 返回 `-1`，随后报告 `certificate trust evaluation failed`。单独补齐版本字段不足以解决封印失败。客户机未记录具体的证书拒绝条件，原因未查明。

Run 20、22 和 23 在 `set_device_time` 后使用 2026-02-12，Run 19 和 21 使用 2026-12-19。两种日期均在签发证书和 Apple DDI Secure Boot Root CA - G1 的有效期内，见 `diagnostics/pv3/validity.log`。未修改宿主机时间。

Run 21 单独核对了 `0x68B` 的 `SystemImageCanonicalMetadataFile`。临时诊断程序在虚拟 USB 发送端按序收集该响应，读取至 XML 的 `</plist>` 结束标记。解码所得 IMG4 共 41,607,376 字节，IM4P 共 41,601,525 字节，与原始 `.mtree` 逐字节相同。IM4M 共 5,835 字节，与当前 SHSH 的 `ApImg4Ticket` 逐字节相同。该结果仅覆盖发送端，未读取客户机中 AppleImage4 的输入缓冲区。见 `diagnostics/run21/vm.log` 第 4824 至 4830、5108 至 5114 行和 `msys-check.log`。临时诊断代码未加入 Bundle。

恢复清单的 `RestoreKernelCache` 和 `Ap,RestoreTrustedExecutionMonitor` 指向 release 组件。Run 18a 仍使用 research 组件。使用本次构建的 `personalize_component` 与当前 SHSH 生成恢复组件，逐项核对 IM4P 的 SHA-384 与构建清单、IM4M 的 `DGST`，并核对所带票据。七项 `rkrn`、`rtrx`、`rspt`、`rdtr`、`rdsk`、`rtsc`、`rsep` 均匹配。见 `diagnostics/pv3/check-restore-components.log`。

Run 22 和 23 的 `boot-inputs.sha384` 记录各轮实际引导文件的摘要。Run 23 仅对直接引导的七个文件使用完整恢复身份，系统卷仍取自原有混合恢复目录。提取 Run 19 至 23 的 AppleImage4 `[INFO]` 行和两行解码、信任评估返回值，排除每次启动变化的 boot UUID、kmod 连接标识，统一换行符。五份 `image4-versioned.log` 均为 52 行，内容完全一致。更换这组引导组件不足以解决封印失败。

### ApNonce 与票据对照

[PV=3 虚拟 DFU 实测](../../Restore/virtual_dfu_probe.md)中，`mBoot-20457.1.29` 提供 32 字节 ApNonce 和 20 字节 SepNonce。正常恢复流程在 DFU 阶段从 USB 字符串描述符 1 读取 `NONC`、`SNON`，发送 iBSS 后重连并重新检查 ApNonce。见 `MobileRecoveryCore/libirecovery.c` 和 `MobileRestoreCore/Recovery/dfu.c`。该记录使用另一台 VM，未记录本次系统卷封印过程。

| 样本 | 观察结果 |
| --- | --- |
| PV=3 普通启动样本 `autophone-b` | 只读挂载磁盘副本的 Preboot。原有和备份的 DeviceTree 所带 IM4M 中，`BNCH` 均为 32 字节，均非全零。 |
| 直连 SHSH 和 Run 17 Preboot | 两份 IM4M 的 `BNCH` 均为 32 个零字节。修改前的直连代码在没有 VM 套接字时也返回 32 个零字节并报告成功。 |
| 直连 RestoreRamDisk 的 USB 设备 | ECID 匹配，设备为 `05ac:12ac`。字符串描述符 1 为厂商名，不含 `NONC`、`SNON`。 |
| 直连 `com.apple.mobile.restored` 版本 15 | 服务信息及 `HardwareInfo` 均不含 ApNonce。单独查询 `ApNonce` 和 `ApParameters` 均返回 `-2`，串口报告 `unrecognized key`。再次读取 `HardwareInfo` 成功。 |

在 `diagnostics/duo-nonce-120065.log` 中，客户机先执行 `ramrod_clear_ap_nonce` 并记录 `AP nonce consumed`（第 435 至 459 行），随后等待宿主机（第 642 行）。宿主机恢复日志在清理阶段还会收到较早的串口记录。这里按客户机串口顺序判断时序。Run 23 封印时 AppleImage4 的 `boot nonce`、`entangled boot nonce`、`boot nonce hash` 均为 `n/a`。现有证据不能确定错误 80 是否与 `BNCH` 有关。

本机 `diagnostics/apnonce/` 下的 `bnch.log`、`duo-nonce-3D5077.usb.log` 和 `duo-nonce-3D5077.log` 记录对照结果。此次只比较 PV=3 票据中 `BNCH` 的长度及是否全零。当前 `vphone-hv` 直接引导 RestoreRamDisk，没有经过 DFU。PV=3 的 `vphone-vm` 预检仍被 AMFI 拒绝，见 `preflight7.log`。

在独立副本上两次执行 `restore --get-shsh`。命令识别到正确的 ECID、`vresearch101ap` 和 `23E5207q`。最终 Bundle 的 `apnonce/online7/vm.log` 第 653 至 654 行记录 `unrecognized key 'ApNonce'`，`apnonce/online7/restore.log` 第 18 行报告没有有效的 ApNonce。两次都在发送 TSS 请求前停止。原 SHSH 与配置均未改变。

Run 24 的 `restore.log` 第 21 行记录加载本地 TSS 响应，第 5420 行记录 `populate_preboot_volume` 成功，第 5435 至 5436 行记录系统卷封印失败。客户机 `vm.log` 第 4956 至 4958、5002 至 5008 行记录了 nonce 字段和 AppleImage4 返回值。按 Run 23 的筛选条件比较，两轮的 `image4-versioned.log` 共 52 行，逐字节相同。Run 24 保留了票据中的全零 `BNCH`，未验证使用非全零 `BNCH` 的新票据时能否封印。见 `run24/check.log`。

### 直接恢复入口

恢复入口要求该 VM 目录已有 `hv-restore-fw/` 和按 ECID 命名的 SHSH。启动器计算 `SHA-384(ApImg4Ticket)`，向 `vphone-hv` 传入 `--boot-manifest-hash`。当 VM 只有一个恢复目录、混合清单只有一个构建身份且 `Ap,OSLongVersion` 格式有效时，启动器向恢复环境传入该版本。此模式下仅提供 VM 专用的 usbmuxd 恢复通道，不订阅物理 DFU 和 Recovery 设备。普通磁盘启动和 DFU 的默认后端选择保持不变。

以下命令会抹掉所选实验 VM 的磁盘。先确认没有其他进程使用该 VM。第一个终端启动客户机，在串口出现 `waiting for host to trigger start of restore` 后，第二个终端从同一仓库目录执行恢复。

```zsh
.build/XcodeBundle/Build/Products/Debug/VPhone.bundle/Contents/MacOS/vphone-cli vm launch duo-regression -l .build/duo-20261219 --restore-ramdisk --ecid 0xB4336B9E25C52842 -vvv
.build/XcodeBundle/Build/Products/Debug/VPhone.bundle/Contents/MacOS/vphone-cli restore duo-regression -l .build/duo-20261219 --ecid 0xB4336B9E25C52842 --offline -vv
```

直连在线取票时，CLI 通过 VM 专用套接字核对 `restored` 的服务类型和 `HardwareInfo.UniqueChipID`，查找服务返回的 32 字节 ApNonce，并读取 ROM 提供的 20 字节 SepNonce。缺失、长度错误或全零时停止取票。离线主票据命中时直接使用完整的 TSS 响应，不查询 ApNonce。实测的 util 存储为 32 MiB 内存后端，尚未验证 IONVRAM 跨启动持久化。直接恢复成功后 CLI 将 ECID 写入空的 `machineIdentifier`，已有标识须与请求一致。获取票据或恢复失败时不写入。

### 直连路径回归

| 检查 | 结果 |
| --- | --- |
| VPhoneCoreKitTests | 串行运行 94 个套件共 1096 项通过，含票据选择、启动参数、版本字段、保存 ECID 和已有标识冲突测试。 |
| VPhoneRestoreTests | 7 个套件共 85 项通过，覆盖套接字选择、失效端点、环境变量还原、三种 ApNonce 返回位置、ECID 不匹配、nonce 长度和全零响应。 |
| VPhone Debug 构建 | Bundle 准入检查和 `codesign --verify --deep --strict` 通过。`vphone-hv` 的权限仅有 `com.apple.security.hypervisor`。 |
| [display-config.zsh](Regression/display-config.zsh) | 最终 Bundle 通过，包括 RestoreRamDisk 的后端选择和互斥参数检查。脚本使用配置样本，不启动 Duo 客户机。 |
| RestoreRamDisk 启动 | 完整 Bundle 使用临时配置和空盘启动，传入清单中的系统版本，`libignition` 读取成功。客户机等待恢复时 usbmuxd 套接字可用，关闭后套接字已移除，配置无变化。见 `boot-check5.log`。 |
| 显示、输入与相机测试 | 使用模拟显示、控制接口或本机套接字，截图绑定、触控坐标、方向保持（10/10）、标记像素和相机自动化测试通过。鼠标模式在沙箱内的 `UserDefaults.standard.synchronize()` 断言失败，使用同一脚本的隔离用户目录在沙箱外重跑，16 种组合和跨进程偏好保存均通过。 |

本机 `diagnostics/` 下的 `kit-tests5.log`、`restore-tests7.log`、`bundle7.log`、`display7.log`、`display7-codesign.log` 和 `apnonce/run-*.log` 记录上述结果。另用 `libMobileRestoreCore.a` 核对空组件、缺少 IM4P 标签、长度超出 32 位范围的情况，三项均返回失败。见 `pv3/check-personalize.log`。缺少目标 VM 套接字时，直连 `get_ap_nonce` 返回 `-1`，输出长度为 0，见 `apnonce/check-api-final.log`。

### 当前状态与后续验证

`duo-regression` 保留 Run 17 的磁盘和 SEPStorage，当前未运行。取票实验和 Run 24 前后，原 VM 磁盘和 SEPStorage 的 inode、修改时间和大小相同。SHSH 和 `config.plist` 与各自备份逐字节一致，`machineIdentifier` 仍为空。见 `diagnostics/apnonce/check-original.log`。已清理 Run 18a 至 24 的隔离副本、查询 nonce 使用的临时 VM 及只读比对用的临时磁盘。原始票据、Run 13 的磁盘与 SEPStorage、各轮日志和 Run 21 的元数据响应保留在 `diagnostics/`。

证书校验失败的原因未查明。当前缺少同版本 PV=3 成功封印时的 AppleImage4 用户态日志和运行时 DeviceTree。下一项验证需要在目标 VM 的 DFU 或 Recovery 阶段取得实际 ApNonce，按正常恢复流程向 Apple TSS 取票，核对同一恢复身份下的 `msys` 评估记录和运行时属性。当前未验证 Cryptex 是否完整落盘，未执行 `cfw install`。完整恢复成功后，再核对 ECID，安装 CFW，用 `--backend hypervisor` 验证 Duo 内外屏往返、横竖屏截图、触控坐标、`ui.element_at`、相机、停止与重启。
