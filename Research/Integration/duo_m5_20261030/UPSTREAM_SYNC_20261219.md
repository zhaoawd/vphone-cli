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

实际 DFU 恢复和 Duo 客户机验收仍需能启动 PV=3 的宿主机或已恢复的 Duo 副本。验收时分别验证默认 PV=3 和显式 Hypervisor 的启动、内外屏往返、横竖屏截图、触控坐标、`ui.element_at`、相机、停止与重启。
