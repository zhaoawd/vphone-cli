#!/bin/zsh
set -euo pipefail

# Reproduce the M1 first exits. These are observations and never VM inputs.
lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
for probe in gfx-entry gfx-setup; do
    result=$("$lab" "$probe" "$inputs")
    read_gfx_observation() { print -r -- "$result" | plutil -extract "$1" raw -o - -; }
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    for index in 0 1; do
        [[ $(read_gfx_observation "$index.stop") == systemWrite ]]
        [[ $(read_gfx_observation "$index.mmu") == false ]]
        [[ $(read_gfx_observation "$index.guestSyndrome") == 0x0 ]]
        [[ $(read_gfx_observation "$index.changedDataPages") == 1 ]]
        [[ $(read_gfx_observation "$index.changedTextPages") == 0 ]]
        if [[ $probe == gfx-entry ]]; then
            [[ $(read_gfx_observation "$index.systemRegister") == S3_6_C15_C1_0 && $(read_gfx_observation "$index.pcOffset") == 1224 ]]
        else
            [[ $(read_gfx_observation "$index.handledWrites.0") == S3_6_C15_C1_0 ]]
            [[ $(read_gfx_observation "$index.handledWrites.1") == S3_6_C15_C1_6 ]]
            [[ $(read_gfx_observation "$index.handledWrites.2") == S3_6_C15_C1_5 ]]
            [[ $(read_gfx_observation "$index.systemRegister") == S3_6_C15_C4_2 && $(read_gfx_observation "$index.pcOffset") == 1248 ]]
        fi
    done
    print "$probe reproduced both G14P first exits"
done
