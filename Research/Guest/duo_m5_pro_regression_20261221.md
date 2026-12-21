# M5 Pro 构建与 Duo 实机回归清单

验收范围为 `duo-integration-20261221` 分支从 `c55d5c0c2` 到 [80ea7ae8c](https://github.com/zhaoawd/vphone-cli/commit/80ea7ae8c993d36cc616a03f2c156008e7457608) 的 5 个提交。清单单独提交。只在隔离的 iOS 27.2 Duo 副本验证。无需合并 main、修改源码或推送。

先执行第 2–4 节，按附录编译探针，再执行第 5 节。按第 6 节安排三次冷启动，在第二、三轮分别执行第 7 节。按第 8 节回传结果。

## 1. 本轮验收范围

| 完成 | 提交 | 验收条件 |
|---|---|---|
| [ ] | `911ebbef8` | VSOCK 没有可用接收缓冲区时保留信用更新，补充缓冲区后能补发。实机连续大图传输完整。 |
| [ ] | `7ad9175da` | 单机上限 511 MiB 时拒绝启动。请求不足 512 MiB 时先按 2048 MiB 计入预算，其他请求向上对齐 16 KiB。边界和旧记录由单元测试覆盖。 |
| [ ] | `c33890a74` | 客户端只关闭写入方向，延迟回复仍完整。客户端完全断开时仍转发 `shell.cancel`。 |
| [ ] | `a1cd18518` | 经实际注册的 `methods.list` 返回完整 guest 目录，234 个名称唯一且与 TSV 一致，显示字段契约通过。 |
| [ ] | `80ea7ae8c` | 启动时先读取持久化铰链配置，再创建定时器。枚举后继续发送采样。带配置冷启动后 `backboardd` 稳定。 |

此前 M5 Pro 数据对应 `c55d5c0c2`。本次提交机用 Xcode 26.4 构建时，`vphone_hv_mmu.c:468,485` 缺少 arm64 TLBI 声明，未产出本次可验证的 Bundle。CoreKit 关闭并行后 1155/1155 通过。此前并行运行时，`VPhoneUserspaceNetworkIntegrationTests` 的启动返回检查和 `VPhoneTCPForwarderTests` 的高 RTT 重传检查有失败，`b687fcd0` 上也复现过，原因未查明。

## 2. 固定版本与工具链

在 M5 Pro 仓库根目录打开独立 zsh 会话。以下命令沿用同一个会话和目录。逐段执行，除明确的拒绝用例外，命令失败时停止相应步骤并保留日志。先确认工作树干净，若分支在其他 worktree 中已检出，就进入那个 worktree。

```zsh
git status --short --branch
git worktree list
git remote get-url origin
git fetch origin duo-integration-20261221
git switch duo-integration-20261221
git merge --ff-only origin/duo-integration-20261221
target=80ea7ae8c993d36cc616a03f2c156008e7457608
git rev-parse HEAD
git merge-base --is-ancestor "$target" HEAD
git log --oneline "c55d5c0c2..$target"
git diff --name-status "$target" HEAD
git diff --exit-code "$target" HEAD -- . ':(exclude)Research/Guest/duo_m5_pro_regression_20261221.md'
git diff --check c55d5c0c2..HEAD
git ls-files '*.py' | wc -l
```

- [ ] `origin` 属于 `zhaoawd/vphone-cli`。记录实际 HEAD。确认它包含 `$target`，日志列出第 1 节的 5 个提交，与 `$target` 相比仅新增本清单，跟踪的 Python 文件数为 0。如果后续提交还改变了其他文件，保留当前工作树，另建隔离 worktree 检出 `$target`，按本清单验证。
- [ ] 优先沿用此前验证的 Xcode 27.1，确认选择的 macOS SDK 提供 `hv_tlbi_op_t` 和三参数 `hv_vcpu_invalidate_tlb`。只记录 SIP 实际状态，不修改系统安全配置。此前记录为 Custom Configuration，Debugging Restrictions disabled。

```zsh
setopt pipefail
umask 077
mkdir -p .build
RUN=$(mktemp -d "$PWD/.build/m5-80ea7ae8c.XXXXXX")
VT=VPhoneExecutable/VPhoneVirtualization/Tests
BUNDLE="$PWD/.build/XcodeBundle/Build/Products/Debug/VPhone.bundle"
CLI="$BUNDLE/Contents/MacOS/vphone-cli"
export VPHONE_KIT_PRODUCTS="$PWD/.build/XcodeKit/Build/Products/Debug"
{ git rev-parse HEAD; sw_vers; uname -m; sysctl -n machdep.cpu.brand_string
  xcode-select -p; xcodebuild -version; xcrun --sdk macosx --show-sdk-version
  csrutil status; df -h .; } | tee "$RUN/host.txt"
sdk=$(xcrun --sdk macosx --show-sdk-path)
grep -nE 'hv_tlbi_op_t|hv_vcpu_invalidate_tlb' "$sdk/System/Library/Frameworks/Hypervisor.framework/Headers/"*.h
```

## 3. 构建和准入

```zsh
xcodebuild -workspace VPhone.xcworkspace -scheme VPhone -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/XcodeBundle \
  build </dev/null >"$RUN/build.log" 2>&1 && tail -n 8 "$RUN/build.log"
```

- [ ] 退出码 0 且日志结尾有 `BUILD SUCCEEDED`。若失败，不使用上次遗留的 Bundle。若长时间停在 `StageBundle.sh`，用 `ps -o pid,ppid,pgid,stat,etime,command -p <PID>` 检查相关进程。若 `stage-package-notices.zsh` 处于 `T` 状态，先结束本次停滞的构建，再通过无 PTY 的执行环境或新会话（`setsid()`）重跑，保留标准输入和日志重定向。

```zsh
zsh VPhoneExecutable/VPhoneVirtualization/Build/ValidateBundle.sh "$BUNDLE" \
  2>&1 | tee "$RUN/admission.log"
codesign --verify --deep --strict --verbose=2 "$BUNDLE" 2>&1 | tee "$RUN/signature.log"
codesign -d --entitlements - --xml "$BUNDLE/Contents/MacOS/vphone-hv" \
  >"$RUN/hv-entitlements.plist"
plutil -p "$RUN/hv-entitlements.plist"
shasum -a 256 "$CLI" "$BUNDLE/Contents/MacOS/vphone-hv" \
  "$BUNDLE/Contents/Resources/guest-resources/vphoned" | tee "$RUN/hashes.txt"
```

- [ ] `Bundle admission passed`，签名验证成功，`vphone-hv` 仅有 `com.apple.security.hypervisor = true`。后续使用上面的绝对路径 `$CLI`。

## 4. 离线回归

```zsh
xcodebuild -project VPhoneKit/VPhoneKit.xcodeproj -scheme VPhoneCoreKitTests \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/XcodeKit -parallel-testing-enabled NO \
  -resultBundlePath "$RUN/CoreKit.xcresult" test >"$RUN/CoreKit.log" 2>&1 \
  && tail -n 8 "$RUN/CoreKit.log"
xcrun xcresulttool get test-results summary --path "$RUN/CoreKit.xcresult" >"$RUN/CoreKit.json"
make -C VPhoneHypervisor OUT="$RUN/hv" test-vsock-credit test-code-copies test-shadow-tlbi \
  2>&1 | tee "$RUN/hv.log"
make -C VPhoneGuestComponents OUT="$RUN/guest" test-hinge 2>&1 | tee "$RUN/hinge.log"
```

```zsh
(
  set -euo pipefail
  for suite in VPhoneDaemon/Tests/run-{display-metrics,methods,point-geometry,element-tap,vsock-listener,vsock-write}-tests.sh \
    VPhoneDaemon/Tests/run-shell-exec-tests.zsh \
    "$VT"/run-{host-shell-relay,rpc-error-relay}-tests.sh \
    "$VT"/run-{automation-screenshot,camera-automation}-tests.zsh; do
    print -r -- "$suite"
    zsh "$suite" 2>&1 | tee "$RUN/$(basename "$suite").log"
  done
  zsh "$VT/run-detach-stop-hint-tests.zsh" "$CLI" 2>&1 | tee "$RUN/detach.log"
)
```

- [ ] CoreKit 无失败，记录实际总数、失败数、跳过数。`VPhoneHostLimitsTests` 本次基线 14 项。若重试，另存结果，保留首次失败。
- [ ] `VSOCK credit recovery passed`，CodeCopy、ShadowTLBI 无 ASan/UBSan 报错。`test-hinge` 同时运行 sweep 和 startup，后者应报告恢复角度及枚举后重复采样。
- [ ] `run-display-metrics-tests.sh` 报告 234 个注册方法。`run-automation-screenshot-tests.zsh` 包含半关闭、完全断开和不完整请求的检查。所有脚本退出码为 0。

## 5. 隔离测试机与拒绝启动检查

- [ ] 首选上次 M5 Pro 的已停机、已确认可丢弃的 APFS 副本。需有 Duo 双屏、已持久化的铰链配置、可用的 guest 服务和英文 Settings。若另做副本，只从已关机的测试基线克隆，确认磁盘、配置和可写资源均指向副本。不要启动原机，不要使用默认机器库。保留原有宿主机限制。
- [ ] 把下面两项换成**隔离库绝对路径和副本名称**。确认 `vm list` 显示的是副本，`vphone.sock` 路径足够短。为避免重名日志混淆，建议用独立名称。通过附录先编译 `$RUN/probe`，然后返回此处。

```zsh
export VPHONE_LIBRARY_ROOT='/absolute/path/to/isolated/machines'
VM='DuoM5Test'
MACHINE="$VPHONE_LIBRARY_ROOT/$VM"
SOCK="$MACHINE/vphone.sock"
print -r -- "$MACHINE"
ls -ld "$MACHINE" "$MACHINE/config.plist" "$MACHINE/Disk.img"
"$CLI" vm list
"$CLI" vm info "$VM"
lsof -nP "$MACHINE/Disk.img"
```

启动前 `lsof` 应无持有者，未匹配时可返回 1。确认副本已停机且没有残留 socket。以下限制只对本次启动命令生效。

```zsh
cap_rc=0
VPHONE_LIMITS_DISABLED=0 VPHONE_MAX_VM_MEMORY_MB=511 VPHONE_CLAMP_MEMORY=1 \
  "$CLI" vm launch "$VM" --detach --timeout 60 >"$RUN/cap-511.log" 2>&1 || cap_rc=$?
print -r -- "exit=$cap_rc"
tail -n 15 "$RUN/cap-511.log"
```

- [ ] 必须非零退出。CLI 输出或该次 VM 日志包含 `exceeding per-VM limit 511 MiB`，且无残留进程、磁盘占用和 socket。超时、预检失败或其他拒绝原因不能算通过。若意外启动，先用 `"$CLI" vm stop "$VM"` 停止副本并记录失败。不必给真实 iOS 配置 512 MiB 启动。

## 6. 冷启动与运行期检查

使用同一副本，依次进行三次启动，不恢复热快照。按轮次保存日志，不并行启动。每轮启动前确认上一轮已完全停机。

```zsh
boot_duo_review() {
  "$CLI" vm launch "$VM" --detach --timeout 180 2>&1 | tee "$RUN/boot-$1.log" || return 1
  [[ -S "$SOCK" ]] || return 1
  "$RUN/probe" "$SOCK" '{"t":"capabilities"}' >"$RUN/capabilities-$1.json"
}
stop_duo_review() {
  "$CLI" vm stop "$VM" 2>&1 | tee "$RUN/stop-$1.log" || return 1
  "$CLI" vm info "$VM"
  [[ ! -S "$SOCK" ]] || return 1
  lsof -nP "$MACHINE/Disk.img" && return 1
  return 0
}
boot_duo_review 1
```

- [ ] **第一轮**。记录 `vphoned` 应答时间、guest 组件版本对齐情况及重启要求。确认 `vphoned` 和铰链组件已同步或已是目标版本，不要求固定安装数量。等待同步结束，确认副本已有持久化配置，再执行 `stop_duo_review 1`。若无法确认同步完成，标记待验证。
- [ ] **第二轮**。执行 `boot_duo_review 2`。确认 `upstream_v1`、`guest_connected=true`，记录设备型号、系统构建号、启动后和操作完成后的 `backboardd` PID。随后运行第 7 节，在铰链配置保存后执行 `stop_duo_review 2`。
- [ ] **第三轮**。执行 `boot_duo_review 3`。在发送新姿态命令前读取当前姿态和进程，核对上轮已保存的状态。复测第 7 节，最后执行 `stop_duo_review 3`。每轮内部 PID 应稳定，跨冷启动无需 PID 相同。检查本轮新增的崩溃报告和重启记录。
- [ ] 若超时或 panic，`--detach` 可能留下运行中的 VM。保存现场，确认目标名称后用 `"$CLI" vm stop "$VM"` 停机。详细日志位于 `~/Library/Logs/vphone-launchpad/`，按本次启动时间查找 `<name>.log` 或 `<name>-<digest>.log`。每次停机确认对应进程退出、磁盘无占用、控制 socket 已清理。

## 7. 第二、三轮分别执行

将 `round` 改为实际轮次，每次使用新的证据目录。以下探针每次发送一个完整 JSON 行并执行 `shutdown(SHUT_WR)`，保留读取方向。检查每条命令的退出码。

```zsh
round=2
E=$(mktemp -d "$RUN/boot-$round.XXXXXX")
duo_probe() { "$RUN/probe" "$SOCK" "$1" >"$E/$2.json" }
duo_probe '{"t":"rpc","method":"device.info","params":{}}' device
duo_probe '{"t":"rpc","method":"processes.list","params":{}}' processes-before
duo_probe '{"t":"rpc","method":"display.metrics","params":{}}' metrics-before
duo_probe '{"t":"rpc","method":"methods.list","params":{}}' catalog
duo_probe '{"t":"rpc","method":"shell.exec","params":{"cmd":"sleep 1 && printf HALF_CLOSE_OK","timeout_ms":10000}}' half-close
```

- [ ] `methods.list` 的 `scope=guest`、`complete=true` 和 234 条唯一名称由探针校验。`guest_capabilities` 是另一份列表。
- [ ] `shell.exec` 在约 1 秒后返回 `HALF_CLOSE_OK`，`exit_code=0`、`cancelled=false`、`timed_out=false`。若副本没有可用 POSIX shell 或 `sleep`，保留返回信息并把真实延迟用例标为未执行，不临时改装 guest。完全断开时的取消行为由离线 socket 用例验证。
- [ ] 解锁并将英文 Settings 置于根页、General 或 Accessibility。相机空闲时执行以下脚本。检查显示脚本生成的 PNG 和 JSON，验证外屏 → 内屏 → 外屏、点击、滑动和返回外屏。

```zsh
zsh "$VT/run-display-live.zsh" "$SOCK" "$E/display" 2>&1 | tee "$E/display.log"
zsh "$VT/run-camera-live.zsh" "$SOCK" 2>&1 | tee "$E/camera.log"
```

- [ ] **大响应**。在副本中准备细节丰富、无敏感信息的静态画面。切到内屏，待 `display.metrics` 和 `display.orientation` 连续三次一致后再截图。参考内屏 ID 7、90°、2853 × 2007，外屏 ID 1、0°、1398 × 2034。刚切换时允许短暂过渡。

```zsh
duo_probe '{"t":"rpc","method":"display.posture","params":{"hinge":"open-flat","orientation":"portrait"}}' open
for i in 1 2 3; do
  sleep 1
  duo_probe '{"t":"rpc","method":"display.metrics","params":{}}' "metrics-$i"
  duo_probe '{"t":"rpc","method":"display.orientation","params":{}}' "orientation-$i"
done
```

检查三组记录。如果方向未稳定，等待并重测。与 `DisplayLiveTests.swift` 一致，内屏必要时可调用 `display.rotation` 并传 `{"orientation":"90"}`。

```zsh
(
  set -euo pipefail
  large_count=0
  for i in {1..10}; do
    png="$E/inner-$i.png"
    duo_probe "{\"t\":\"screenshot\",\"save\":true,\"format\":\"png\",\"path\":\"$png\"}" "shot-$i"
    [[ "$(plutil -extract result.lossless raw -o - "$E/shot-$i.json")" == true ]]
    [[ "$(plutil -extract result.screen.display_id raw -o - "$E/shot-$i.json")" == 7 ]]
    size=$(stat -f '%z' "$png")
    print -r -- "$size $png"
    if (( size > 4194304 )); then (( ++large_count )); fi
    sips -g pixelWidth -g pixelHeight "$png"
  done
  print -r -- "PNG > 4 MiB: $large_count/10"
  (( large_count > 0 ))
) 2>&1 | tee "$E/screenshots.log"
duo_probe '{"t":"rpc","method":"display.posture","params":{"hinge":"closed","orientation":"portrait"}}' closed
duo_probe '{"t":"rpc","method":"processes.list","params":{}}' processes-after
duo_probe '{"t":"capabilities"}' capabilities-after
```

- [ ] 建议连续 10 张内屏 PNG 均可解码，确认 `lossless=true`、ID 和尺寸正确，至少一张原始 PNG **大于 4,194,304 字节**。若均小于阈值，换画面重跑并另存证据。检查后续 RPC 正常，未出现超时、RST 或重连。大图通过不能单独证明 RX 队列曾耗尽，补发行为看 `test-vsock-credit`。
- [ ] 确认回到外屏，核对 `processes-before/after` 的 `backboardd`、`p_comm_base64` 和当前启动周期内的崩溃记录。核对虚拟相机双端帧回执及停止结果。若需与上一轮完整基线对照，补测 `privacy.list`、`ui.system_alert`、`ui.element_at`、`display.auto_lock`、固定位置 set/status/stop，以及 `swipe` 的预览图和 `result.screen`。只在副本操作，结束后停止位置源和相机。

## 8. 回传结果

```zsh
git status --short --branch
git diff --check
print -r -- "$RUN"
```

| 项目 | 回填内容 |
|---|---|
| 环境 | HEAD、芯片、macOS、Xcode、SDK、SIP 实际状态、设备和 guest build |
| 构建 | 构建退出码、准入、签名、hv entitlement、产物摘要 |
| 测试 | 首轮及重试统计、5 项逐项通过 / 失败 / 未执行、原因和对应证据 |
| 实机 | 三轮启动时间、组件同步、各轮 PID、崩溃和重启次数、停止和清理状态 |
| 传输 | 实测成功张数、超过 4 MiB 的张数、最大 PNG 字节数、断连次数、半关闭回包字段 |
| 异常 | 失败命令、首个相关错误、复现条件、日志或 xcresult 路径，原因不明时写“原因未查明” |

截图、应用列表、位置、隐私数据和完整日志仅本地留存，回传前脱敏。未执行项单列。不要将 VM 副本或测试证据加入 Git。

## 建议技能

复现异常时可用 `diagnosing-bugs` 核对首次失败和对照条件。若另行授权修复，可用 `tdd` 先增加最小失败用例。

## 附录 · 编译本地 Unix socket 探针

在第 2 节设置好 `RUN` 后执行一次。探针从仓库根目录读取 `VPhoneDaemon/Tests/methods-catalog.tsv`。编译和模拟回包已在提交机验证，真实 guest 结果按第 7 节记录。

```zsh
cat > "$RUN/probe.swift" <<'SWIFT'
import Darwin
import Foundation

// One newline-delimited JSON request. Keep the read half open until the reply.
typealias JSON = [String: Any]
func require(_ ok: Bool, _ why: String) {
    if !ok { FileHandle.standardError.write(Data((why + "\n").utf8)); exit(1) }
}
require(CommandLine.arguments.count == 3, "usage: probe SOCKET JSON")
let path = Array(CommandLine.arguments[1].utf8) + [UInt8(0)]
var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
require(path.count <= MemoryLayout.size(ofValue: addr.sun_path), "socket path too long")
withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path) }
let fd = socket(AF_UNIX, SOCK_STREAM, 0)
require(fd >= 0, "socket failed")
let rc = withUnsafePointer(to: &addr) { p in
    p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
}
require(rc == 0, "connect failed")
alarm(45)
let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
let request = Data((CommandLine.arguments[2] + "\n").utf8)
let query = try JSONSerialization.jsonObject(with: request) as! JSON
try file.write(contentsOf: request)
require(shutdown(fd, SHUT_WR) == 0, "shutdown failed")
var bytes = Data()
while let chunk = try file.read(upToCount: 65536), !chunk.isEmpty {
    bytes.append(chunk)
    if bytes.contains(10) { break }
}
try file.close()
alarm(0)
try FileHandle.standardOutput.write(contentsOf: bytes)
let reply = try JSONSerialization.jsonObject(with: bytes) as! JSON
require(reply["ok"] as? Bool == true, "RPC failed, inspect response")
let result = reply["result"] as? JSON ?? [:]
if query["t"] as? String == "capabilities" {
    require(reply["protocol"] as? String == "upstream_v1" && reply["guest_connected"] as? Bool == true, "guest not ready")
}
switch query["method"] as? String {
case "shell.exec":
    require(result["exit_code"] as? Int == 0 && result["cancelled"] as? Bool == false &&
            result["timed_out"] as? Bool == false && result["stdout"] as? String == "HALF_CLOSE_OK",
            "half-close failed")
case "methods.list":
    let names = (result["methods"] as? [JSON] ?? []).compactMap { $0["name"] as? String }
    let expected = try String(contentsOfFile: "VPhoneDaemon/Tests/methods-catalog.tsv", encoding: .utf8)
        .split(separator: "\n").map { String($0.prefix { $0 != "\t" }) }
    require(result["scope"] as? String == "guest" && result["complete"] as? Bool == true &&
            names.count == 234 && Set(names).count == names.count && names.sorted() == expected.sorted(), "catalog mismatch")
default: break
}
SWIFT
xcrun --sdk macosx swiftc "$RUN/probe.swift" -o "$RUN/probe"
```
