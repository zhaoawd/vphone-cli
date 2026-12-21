# 宿主机设置

未保存后端时，包括 [iPhone Duo](../machines/iphone-duo.md) 在内的所有机型默认均使用 `hypervisor`。普通启动和 DFU 启动均使用所选后端。

`hypervisor` 在启用 SIP 的情况下运行 `vphone-hv`，无需配置 AMFI 允许列表。如需使用旧版 PV=3 后端，可显式传入 `--backend pv3`，详见[旧版主机设置](legacy-sip-host-setup.md)。

Hypervisor 需要运行 macOS 15.2 或更高版本的实体 Apple Silicon Mac。

## 推荐：Full SIP 方案（`VPhoneHypervisor` / `vphone-hv`）

`VPhoneHypervisor` 随 `VPhone.bundle/Contents/MacOS/vphone-hv` 分发，也可单独构建。它使用 `Hypervisor.framework` 和公开的 `com.apple.security.hypervisor` 授权。虚拟机停止后，虚拟机所有者可直接执行 `vphone-cli cfw install`、`cfw update-environment` 和 `cfw update-kernel`。Launchpad 仍使用特权辅助程序。

### 前置条件

- **保持 Full SIP 启用**（`csrutil status` 输出 `System Integrity Protection status: enabled.`）。
- 独立编译仅需 **Xcode Command Line Tools**（`xcode-select --install`）——运行时无需完整 Xcode、Python 或 Homebrew。

### 在 Full SIP 下使用 `vphone-cli`

```sh
vphone-cli host preflight                         # 在 Full SIP 下校验 vphone-hv（hypervisor）
vphone-cli vm create myphone --template <id>      # 在 Full SIP 下从模板克隆并完成首启
vphone-cli vm launch myphone --backend hypervisor
vphone-cli vm config myphone --backend pv3        # 将单个虚拟机切换至 PV=3 高级安全研究模式
vphone-cli vm config myphone --backend hypervisor # 切回 Full-SIP hypervisor 后端
```

### 独立编译并检查签名授权

```sh
cd VPhoneHypervisor
make clean && make
codesign -d --entitlements - ./vphone-hv
```

签名后的可执行文件仅携带：

```xml
com.apple.security.hypervisor = true
```

### 在 Full SIP 下启动客户机

将固件文件（`.im4p`、`.img4` 或已解包的 `.raw`，程序会自动识别）和 `OpenSEP.bin` 放入目录（如 `./fw`），然后运行：

```sh
# 双核 CloudOS 启动（VirtIO-PCI + Metal ParavirtualizedGraphics + OpenSEP）
./vphone-hv --fw-dir ./fw --smp 2 --png frame.png --wd 16

# 四核 AP SMP（4 AP vCPU + OpenSEP = 5 并发 vCPU）
./vphone-hv --fw-dir ./fw --smp 4 --png frame.png --wd 14

# 双核 XNU 与 TZ0 中的真实 Apple SEPOS 并发运行
./vphone-hv --fw-dir ./fw --smp 2 --sepos-preboot --png frame.png --wd 16

# 通过 PCIe VirtIO-blk 直接挂载 APFS 根分区启动（4 GiB DRAM，无 RAMDisk）
./vphone-hv --fw-dir ./fw --smp 2 --dram-mb 4096 --boot-disk \
  --disk /path/to/Disk.img --boot-manifest-hash <96位Preboot-UUID> --wd 30
```

架构说明与多代 Apple Silicon / 多 CloudOS 实测矩阵详见 [`VPhoneHypervisor` 说明](../../../VPhoneHypervisor/README.md) 与 [Full-SIP 验证报告](../../../Research/Host/sip_free_hypervisor_vphone600_verification.md)。

## 旧版后端：`Virtualization.framework` PV=3（`vphone-vm`）

旧版 `VPhone.bundle`（`vphone-vm`）与 Launchpad PV=3 后端依赖 Apple 私有 `Virtualization.framework` 授权，需要进入 macOS 恢复环境放宽 SIP（`csrutil enable --without debug` 与 `csrutil allow-research-guests enable`）并配合 `vphone-escalator` 允许列表。

相关步骤已完整归档至 **[旧版宿主机设置（放宽 SIP / PV=3，已归档）](legacy-sip-host-setup.md)**。

## 另请参阅

- [旧版宿主机设置（放宽 SIP / PV=3，已归档）](legacy-sip-host-setup.md)
- [快速开始](quick-start.md)
- [创建与运行虚拟机](../machines/create-and-run.md)
- [故障排查](../help/troubleshooting.md)
