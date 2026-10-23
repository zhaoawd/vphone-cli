# 快照恢复修复记录（2026-10-24）

## 问题与修复

审查对象为 `4b5117d6` 引入的快照恢复代码。此次修改不涉及固件二进制补丁。

| 问题 | 修复 |
| --- | --- |
| 日志中的路径未经校验就用于 rename/unlink，可越出 VM 目录 | 在恢复写入前校验快照名称、配置中的状态文件名称、完整日志文件集合、重复项、原文件集合及日志版本；拒绝符号链接、硬链接及超过 1 MiB 的日志 |
| 成功 revert 后递归清理中断，后续恢复可能混合快照状态和旧状态 | 新日志保存原文件/候选文件身份及 reverting、committed、rolledBack 状态；先同步目录和完成状态，再持久移除日志，最后清理备份 |
| create/revert 在文件占用检查前自动恢复 | 两条路径均在自动恢复前调用 requireStopped |
| Python 锁入口未检查待恢复快照 | 新锁和继承锁入口均检查 `.snapshot-revert-*/SnapshotRevertJournal.plist`，包括无效或悬空链接日志；恢复仍由 Swift 路径处理 |

文件身份用于区分尚未替换、已替换和已恢复的文件，包含设备号、inode、大小和修改时间。它不构成内容签名或真实 VM 验收证据。

## 旧日志兼容

旧日志没有提交状态和文件身份。恢复必须能从保留的原文件、尚未放置的候选文件及当前文件确定每个成员的状态。先验证完整集合，再将确定的身份写入新日志，随后执行恢复。

若旧日志同时缺少某个原文件备份和候选文件，无法区分清理中断与其他状态，恢复会拒绝并保留现场，不修改部分成员。原有旧日志测试补齐真实生产流程会留下的未放置候选文件；没有放宽恢复结果断言。

## 验证结果

- 修复前：新增 Swift 测试复现目录外文件删除、占用拒绝前修改磁盘、旧日志部分清理后混合状态。Python 新用例复现 pending 快照仍允许 `boot` 后续命令执行。
- 修复后：77 项 Swift 测试通过，覆盖 BundleSnapshotsTests、BundleActivityTests、VMLockTests、BundleGuardTests、DiskRebaseTests。新增故障注入覆盖提交完成后中断、清理部分完成后中断、回滚恢复部分文件后再次恢复。
- Python：`PYTHONPATH=scripts .venv/bin/python -B -m unittest tests.test_vm_lock`，10 项通过，覆盖新锁、继承锁及移除日志后的正常准入。
- `git diff --check` 通过。

共享 `.build` 被另一个 SwiftPM 进程占用，因此 Swift 验证使用独立的 `/private/tmp/vphone-snapshot-fix-tests` 包。该包复制当前 VPhoneCore、VPhoneArchiveKit 和 VPhoneCoreTests 源码，使用本地已缓存的 ArchiveKit 源码及 libarchive 二进制依赖，没有替换快照实现或锁实现。执行命令：

```sh
CLANG_MODULE_CACHE_PATH=/private/tmp/vphone-snapshot-fix-tests/modules \
SWIFT_MODULECACHE_PATH=/private/tmp/vphone-snapshot-fix-tests/modules \
swift test --disable-sandbox --package-path /private/tmp/vphone-snapshot-fix-tests \
  --filter 'BundleSnapshotsTests|BundleActivityTests|VMLockTests|BundleGuardTests|DiskRebaseTests'
```

沙箱内扩展验证有三个 Unix socket 绑定用例失败；沙箱外同组选取的 77 项测试全部通过。测试只使用临时文件、APFS 克隆及本机测试 socket，未启动或修改真实 VM。未运行全量 Swift/Python 套件，未验证断电恢复。
