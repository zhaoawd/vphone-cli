#!/bin/zsh
# Use a local Debian image and its matching cached .deb files. The SSH server,
# private keys, mount and fixture exist only inside the disconnected container.
# Optional fourth argument: extracted Debian ARM64 Swift 6.2+ toolchain.
set -euo pipefail
(( $# == 3 || $# == 4 )) || { print -u2 'Expected context, local image, offline packages and optionally a Swift toolchain'; exit 2; }
context=${1:?Expected Docker context}
base_image=${2:?Expected local Debian image}
packages=${3:?Expected offline dependency directory}
packages=${packages:A}
reg=${0:a:h}
probe="$reg/sshfs-mapping-lifetime.c"
swift_mounts=()
if (( $# == 4 )); then
    toolchain=${4:A}
    [[ -x "$toolchain/usr/bin/swiftc" ]]
    root=$(git -C "$reg" rev-parse --show-toplevel)
    cache="$root/VPhoneExecutable/VPhoneCommand/FirmwarePatcher/DyldSharedCache"
    scratch=$(mktemp -d)
    trap 'rm -f "$scratch/Probe.swift"; rmdir "$scratch"' EXIT
    # Keep the three production function bodies verbatim, including the platform conditional.
    method() {
        awk -v signature="$2" '
            index($0, signature) == 1 { count++; copying=1 }
            copying { print }
            copying && /^    }$/ { copying=0 }
            END { if (count != 1 || copying) exit 1 }
        ' "$1"
    }
    {
        cat "$reg/SSHFSPlannerProbe.swift" "$root/VPhoneExecutable/VPhoneCommand/VPhonePatchKit/Binary/BinaryBuffer.swift"
        print 'extension Probe {'
        method "$cache/Patchers/DyldSharedCacheArm64eX1BootstrapPatcher.swift" '    private static func planImages('
        print '}'
        print 'extension DyldSharedCacheChunkSet {'
        method "$cache/DyldSharedCacheChunkSet.swift" '    func withScopedMappedReads<'
        method "$cache/DyldSharedCacheChunkSet.swift" '    private func readBytes('
        print '}'
    } > "$scratch/Probe.swift"
    swift_mounts=(--mount "type=bind,source=$toolchain,target=/opt/swift,readonly"
                  --mount "type=bind,source=$scratch/Probe.swift,target=/Probe.swift,readonly")
fi
docker --context "$context" run -i --rm --pull=never --network=none --cap-add SYS_ADMIN --device /dev/fuse \
    "${swift_mounts[@]}" \
    --mount "type=bind,source=$packages,target=/packages,readonly" \
    --mount "type=bind,source=$probe,target=/probe.c,readonly" \
    --entrypoint /bin/sh "$base_image" -s <<'LINUX'
set -eu
export DEBIAN_FRONTEND=noninteractive
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
chmod 755 /usr/sbin/policy-rc.d
apt-get -y --no-install-recommends install /packages/*.deb >/tmp/install.log 2>&1 || { tail -30 /tmp/install.log; exit 1; }
mkdir -p /qa/mount /qa/source /run/sshd
uname -srmo
sshfs --version
getconf _NPROCESSORS_ONLN
ssh-keygen -q -t ed25519 -N '' -f /qa/client
cp /qa/client.pub /qa/authorized_keys
chmod 600 /qa/authorized_keys
printf 'Port 2222\nListenAddress 127.0.0.1\nHostKey /etc/ssh/ssh_host_ed25519_key\nAuthorizedKeysFile /qa/authorized_keys\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin prohibit-password\nSubsystem sftp internal-sftp\n' > /qa/sshd.conf
/usr/sbin/sshd -f /qa/sshd.conf -E /qa/sshd.log
awk '{print "[127.0.0.1]:2222",$1,$2}' /etc/ssh/ssh_host_ed25519_key.pub >/qa/known_hosts
i=0
for char in A B C D; do
    head -c 4096 /dev/zero | tr '\000' "$char" > "/qa/source/chunk-$i"
    i=$((i+1))
done
if test -f /Probe.swift; then
    export PATH="/opt/swift/usr/bin:$PATH"
    swiftc --version
    swiftc -swift-version 6 -parse-as-library /Probe.swift -o /qa/planner
    for id in $(seq 0 12); do
        awk -v n="$id" 'BEGIN { printf "%c", n+1 }' > "/qa/source/job-$id"
        truncate -s 65536 "/qa/source/job-$id"
    done
fi
sshfs root@127.0.0.1:/qa/source /qa/mount -p 2222 -o ro,IdentityFile=/qa/client,IdentitiesOnly=yes,StrictHostKeyChecking=yes,UserKnownHostsFile=/qa/known_hosts
findmnt --target /qa/mount -o TARGET,FSTYPE,OPTIONS
test "$(findmnt -n -o FSTYPE -T /qa/mount)" = fuse.sshfs
findmnt -n -o VFS-OPTIONS -T /qa/mount | tr ',' '\n' | grep -qx ro
gcc -std=gnu11 -O2 -Wall -Wextra -Werror -pthread /probe.c -o /qa/read-chunks
/qa/read-chunks
if test -x /qa/planner; then
    cpus=$(/qa/planner cpus)
    test "$cpus" -gt 4
    for round in 1 2 3; do
        /qa/planner 1 1 -1
        /qa/planner 2 2 -1
        /qa/planner 13 4 -1
        /qa/planner 13 4 11
    done
    # Restrict to two allowed CPUs. Linux Foundation may also account for cgroup quotas.
    pair=$(awk '/^Cpus_allowed_list:/ {
        n = split($2, ranges, ",")
        for (i=1; i<=n; i++) {
            len = split(ranges[i], ends, "-")
            for (cpu=ends[1]+0; cpu <= ends[len]+0; cpu++) {
                if (++seen == 2) { print first "," cpu; exit }
                first = cpu
            }
        }
        exit 1
    }' /proc/self/status)
    visible=$(taskset -c "$pair" /qa/planner cpus)
    limit=$visible
    if test "$limit" -gt 4; then limit=4; fi
    echo "affinity=$pair Foundation CPUs=$visible"
    for round in 1 2 3; do
        taskset -c "$pair" /qa/planner 13 "$limit" 11 affinity
    done
fi
fusermount3 -u /qa/mount
if mountpoint -q /qa/mount; then exit 1; fi
echo "SSHFS unmounted"
LINUX
