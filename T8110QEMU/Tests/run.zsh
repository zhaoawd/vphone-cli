#!/bin/zsh
# Host-only regressions. No external QEMU checkout or firmware required.
set -euo pipefail
cd "${0:a:h:h}"
for script in Scripts/*.zsh Tests/*.zsh; do
    zsh -n "$script"
done
for suite in psci devices worker-init sep-ipc scripts; do
    zsh "Tests/$suite.zsh"
done
