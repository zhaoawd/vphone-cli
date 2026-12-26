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

result=$("$lab" gfx-permissions "$inputs")
for index in 0 1; do
    [[ $(read_gfx_observation "$index.stop") == systemWrite && $(read_gfx_observation "$index.mmu") == false ]]
    [[ $(read_gfx_observation "$index.permissionSlots") == 1 && $(read_gfx_observation "$index.pcOffset") == 1256 ]]
    [[ $(read_gfx_observation "$index.sprrConfig") == 0x1 && $(read_gfx_observation "$index.rejectedPermissionWrite") == 0xf3 ]]
    [[ $(read_gfx_observation "$index.handledWrites.3") == S3_6_C15_C4_2 ]]
done
print "gfx-permissions reproduced both GFX configuration requests"

result=$("$lab" gfx-lock "$inputs")
for index in 0 1; do
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.mmu") == false ]]
    [[ $(read_gfx_observation "$index.sprrConfig") == 0xf3 && $(read_gfx_observation "$index.pcOffset") == 1564 ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x0 && $(read_gfx_observation "$index.changedTextPages") == 0 ]]
done
print "gfx-lock reproduced both GFX page table stores"

result=$("$lab" gfx-tables "$inputs")
for index in 0 1; do
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.mmu") == false ]]
    [[ $(read_gfx_observation "$index.tables.base") == 0 && $(read_gfx_observation "$index.tables.declaredSize") == 0 ]]
    [[ $(read_gfx_observation "$index.pcOffset") == 1688 && $(read_gfx_observation "$index.accessIPA") == 0x20000 ]]
    [[ $(read_gfx_observation "$index.tablePages") == 8 && $(read_gfx_observation "$index.firstDescriptor") == 0x4403 ]]
done
print "gfx-tables reproduced writes to all eight reserved table pages"

result=$("$lab" gfx-memory "$inputs")
for index in 0 1; do
    [[ $(read_gfx_observation "$index.stop") == systemWrite && $(read_gfx_observation "$index.mmu") == true ]]
    [[ $(read_gfx_observation "$index.tables.declaredSize") == 131072 && $(read_gfx_observation "$index.tablePages") == 3 ]]
    [[ $(read_gfx_observation "$index.tables.parameters.0.tag") == PTPB && $(read_gfx_observation "$index.tables.parameters.1.tag") == PTPS ]]
    base=$(read_gfx_observation "$index.tables.base")
    (( base == 0x800000000 + $(read_gfx_observation "$index.tables.offset") ))
    [[ $(read_gfx_observation "$index.translationTable1") == $(printf '0x%x' $base) ]]
    [[ $(read_gfx_observation "$index.firstDescriptor") == $(printf '0x%x' $((base + 0x4403))) ]]
    [[ $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.changedDataPages") == 4 ]]
    [[ $(read_gfx_observation "$index.guestFaultPC") == 0x8000006fc && $(read_gfx_observation "$index.guestSyndrome") == 0x86000004 ]]
    [[ $(read_gfx_observation "$index.pc") == 0xffffff8000000710 && $(read_gfx_observation "$index.systemRegister") == S3_6_C15_C1_2 ]]
    [[ $(read_gfx_observation "$index.gfxTranslation.x3") == 0xafe && $(read_gfx_observation "$index.gfxTranslation.x24") == 0x0 ]]
    [[ $(read_gfx_observation "$index.gfxTranslation.pc.ipa") == 0x800000710 ]]
    [[ $(read_gfx_observation "$index.gfxTranslation.vectors.ipa") == 0x800000000 ]]
    [[ $(read_gfx_observation "$index.gfxTranslation.pc.path.2.descriptor") == 0x8000004c3 ]]
done
print "gfx-memory reproduced both G14P TTBR1 and high virtual PC observations"
