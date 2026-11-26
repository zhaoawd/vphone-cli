#!/bin/zsh
# Use a local Debian image and its matching cached .deb files. The SSH server,
# private keys, mount and fixture exist only inside the disconnected container.
set -euo pipefail
context=${1:?Expected Docker context}
base_image=${2:?Expected local Debian image}
packages=${3:?Expected offline dependency directory}
packages=${packages:A}
probe="${0:a:h}/sshfs-mapping-lifetime.c"
docker --context "$context" run -i --rm --pull=never --network=none --cap-add SYS_ADMIN --device /dev/fuse \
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
sshfs root@127.0.0.1:/qa/source /qa/mount -p 2222 -o ro,IdentityFile=/qa/client,IdentitiesOnly=yes,StrictHostKeyChecking=yes,UserKnownHostsFile=/qa/known_hosts
findmnt --target /qa/mount -o TARGET,FSTYPE,OPTIONS
test "$(findmnt -n -o FSTYPE -T /qa/mount)" = fuse.sshfs
gcc -std=gnu11 -O2 -Wall -Wextra -Werror -pthread /probe.c -o /qa/read-chunks
/qa/read-chunks
fusermount3 -u /qa/mount
if mountpoint -q /qa/mount; then exit 1; fi
echo "SSHFS unmounted"
LINUX
