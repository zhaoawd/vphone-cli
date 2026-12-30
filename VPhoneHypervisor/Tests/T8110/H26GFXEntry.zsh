#!/bin/zsh
set -euo pipefail

# Reproduce the M1 first exits. These are observations and never VM inputs.
lab=${1:a}
function run_h26_gfx() { "$lab" "h26-$1" "${@:2}" }
inputs=${2:a}
cd "${0:a:h}"
for probe in gfx-entry gfx-setup; do
    result=$(run_h26_gfx "$probe" "$inputs")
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

result=$(run_h26_gfx gfx-permissions "$inputs")
for index in 0 1; do
    [[ $(read_gfx_observation "$index.stop") == systemWrite && $(read_gfx_observation "$index.mmu") == false ]]
    [[ $(read_gfx_observation "$index.permissionSlots") == 1 && $(read_gfx_observation "$index.pcOffset") == 1256 ]]
    [[ $(read_gfx_observation "$index.sprrConfig") == 0x1 && $(read_gfx_observation "$index.rejectedPermissionWrite") == 0xf3 ]]
    [[ $(read_gfx_observation "$index.handledWrites.3") == S3_6_C15_C4_2 ]]
done
print "gfx-permissions reproduced both GFX configuration requests"

result=$(run_h26_gfx gfx-lock "$inputs")
for index in 0 1; do
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.mmu") == false ]]
    [[ $(read_gfx_observation "$index.sprrConfig") == 0xf3 && $(read_gfx_observation "$index.pcOffset") == 1564 ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x0 && $(read_gfx_observation "$index.changedTextPages") == 0 ]]
done
print "gfx-lock reproduced both GFX page table stores"

result=$(run_h26_gfx gfx-tables "$inputs")
for index in 0 1; do
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.mmu") == false ]]
    [[ $(read_gfx_observation "$index.tables.base") == 0 && $(read_gfx_observation "$index.tables.declaredSize") == 0 ]]
    [[ $(read_gfx_observation "$index.pcOffset") == 1688 && $(read_gfx_observation "$index.accessIPA") == 0x20000 ]]
    [[ $(read_gfx_observation "$index.tablePages") == 8 && $(read_gfx_observation "$index.firstDescriptor") == 0x4403 ]]
done
print "gfx-tables reproduced writes to all eight reserved table pages"

result=$(run_h26_gfx gfx-memory "$inputs")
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

for probe in gfx-vectors gfx-tuning gfx-nested; do
    result=$(run_h26_gfx "$probe" "$inputs")
    for index in 0 1; do
        [[ $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 3 ]]
        [[ $(read_gfx_observation "$index.sprrConfig") == 0xf3 && $(read_gfx_observation "$index.permissionSlots") == 1 ]]
        [[ $(read_gfx_observation "$index.handledWrites.5") == S3_6_C15_C1_2 ]]
        [[ $(read_gfx_observation "$index.handledWrites.6") == S3_6_C15_C8_1 ]]
        [[ $(read_gfx_observation "$index.handledWrites.7") == S3_6_C15_C10_2 ]]
        [[ $(read_gfx_observation "$index.handledWrites.8") == S3_6_C15_C1_2 ]]
        [[ $(read_gfx_observation "$index.gfxSetup.control") == 9 ]]
        [[ $(read_gfx_observation "$index.gfxSetup.entry.walk.ipa") == 0x800000aa8 ]]
        [[ $(read_gfx_observation "$index.gfxSetup.vectors.walk.ipa") == 0x800001000 ]]
        [[ $(read_gfx_observation "$index.vectorBase") == 0xffffff8000002000 ]]
        [[ $(read_gfx_observation "$index.gfxTranslation.vectors.ipa") == 0x800002000 ]]
        if [[ $probe == gfx-vectors ]]; then
            [[ $(read_gfx_observation "$index.stop") == systemRead && $(read_gfx_observation "$index.handledReads") == 0 ]]
            [[ $(read_gfx_observation "$index.systemRegister") == S3_0_C15_C3_1 ]]
        else
            [[ $(read_gfx_observation "$index.tuningProfile") == m1-icestorm ]]
            [[ $(read_gfx_observation "$index.handledReads") == 4 && $(read_gfx_observation "$index.handledWrites") == 13 ]]
            [[ $(read_gfx_observation "$index.stop") == guestSynchronous ]]
            if [[ $probe == gfx-tuning ]]; then
                [[ $(read_gfx_observation "$index.pcOffset") == 8192 ]]
                [[ $(read_gfx_observation "$index.guestSyndrome") == 0x2000000 ]]
                [[ $(read_gfx_observation "$index.guestFaultPC") == 0xffffff8000000a94 ]]
            else
                [[ $(read_gfx_observation "$index.pcOffset") == 8704 ]]
                [[ $(read_gfx_observation "$index.guestSyndrome") == 0x96000044 ]]
                [[ $(read_gfx_observation "$index.guestFaultAddress") == 0xa00 ]]
            fi
        fi
    done
    print "$probe verified both G14P vector targets and reproduced the next exit"
done

for probe in gfx-enter gfx-stack gfx-exit gfx-return; do
    result=$(run_h26_gfx "$probe" "$inputs")
    for index in 0 1; do
        [[ $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 3 ]]
        guard_report=$index.gfxGuard
        [[ $(read_gfx_observation "$guard_report.layout.textPages") == $((21 + index * 3)) ]]
        [[ $(read_gfx_observation "$guard_report.layout.dataPages") == 41 ]]
        [[ $(read_gfx_observation "$guard_report.selector") == 1 && $(read_gfx_observation "$guard_report.call") == 2708 ]]
        if [[ $probe == gfx-enter || $probe == gfx-return ]]; then
            [[ $(read_gfx_observation "$index.vectorBase") == 0xffffff8000002000 ]]
            [[ $(read_gfx_observation "$index.guestSyndrome") == 0x86000004 ]]
            [[ $(read_gfx_observation "$index.guestFaultPC") == 0x8000006fc ]]
        else
            [[ $(read_gfx_observation "$index.vectorBase") == 0xffffff8000001000 ]]
            [[ $(read_gfx_observation "$index.guestSyndrome") == 0x0 && $(read_gfx_observation "$index.guestFaultPC") == 0x0 ]]
        fi
        if [[ $probe == gfx-enter ]]; then
            [[ $(read_gfx_observation "$index.stop") == guardedEntry && $(read_gfx_observation "$index.pcOffset") == 2708 ]]
        else
            [[ $(read_gfx_observation "$guard_report.stack") == $((0x58000 + index * 0xc000)) ]]
            [[ $(read_gfx_observation "$guard_report.dataUnchanged") == true ]]
            [[ $(read_gfx_observation "$guard_report.secondary") == 4608 ]]
            if [[ $probe == gfx-stack ]]; then
                [[ $(read_gfx_observation "$index.stop") == systemWrite && $(read_gfx_observation "$index.systemRegister") == S3_6_C15_C8_2 ]]
            else
                [[ $(read_gfx_observation "$guard_report.dispatcher") == 2780 ]]
                if [[ $probe == gfx-exit ]]; then
                    [[ $(read_gfx_observation "$index.stop") == guardedExit && $(read_gfx_observation "$index.pcOffset") == 2776 ]]
                else
                    [[ $(read_gfx_observation "$index.stop") == guardedReentry && $(read_gfx_observation "$index.pcOffset") == 2708 ]]
                    [[ $(read_gfx_observation "$guard_report.returnedTo") == 2712 && $(read_gfx_observation "$guard_report.nextSelector") == 1 ]]
                fi
            fi
        fi
    done
    print "$probe checked both G14P mappings and the isolated GXF configuration"
done

result=$(run_h26_gfx gfx-dispatch "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    guard_report=$index.gfxGuard
    [[ $(read_gfx_observation "$index.stop") == guardedTableWrite && $(read_gfx_observation "$index.pcOffset") == 4608 ]]
    [[ $(read_gfx_observation "$index.vectorBase") == 0xffffff8000001000 ]]
    [[ $(read_gfx_observation "$index.guestSyndrome") == 0x9600004f ]]
    [[ $(read_gfx_observation "$index.guestFaultPC") == $(printf '0xffffff80%08x' $((0x48d68 + index * 0xc000))) ]]
    [[ $(read_gfx_observation "$guard_report.returnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$guard_report.command") == 1 && $(read_gfx_observation "$guard_report.nextSelector") == 1 ]]
    [[ $(read_gfx_observation "$guard_report.request") == $((0x60d80 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$guard_report.aliases.address") == 0xffffff8001fe0000 ]]
    [[ $(read_gfx_observation "$guard_report.aliases.offsets") == 8 ]]
    for i in {0..7}; do
        [[ $(read_gfx_observation "$guard_report.aliases.offsets.$i") == $((49088 + 8 * i)) ]]
    done
    [[ $(read_gfx_observation "$guard_report.pending.address") == $(read_gfx_observation "$index.guestFaultAddress") ]]
    [[ $(read_gfx_observation "$guard_report.pending.offset") == $((0x8090 + index * 24)) ]]
    [[ $(read_gfx_observation "$guard_report.pending.source") == $((0x48d68 + index * 0xc000)) ]]
    page=$((0x48000 + index * 0xc000))
    [[ $(read_gfx_observation "$guard_report.pending.page") == $page ]]
    [[ $(read_gfx_observation "$guard_report.pending.before") == $((0x8000004c3 + page)) ]]
    [[ $(read_gfx_observation "$guard_report.pending.after") == $((0x800000483 + page)) ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 10 ]]
    [[ $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 3 ]]
done
print "gfx-dispatch verified eight table aliases and the first pending guarded write control in both members"

result=$(run_h26_gfx gfx-restrict "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    guard_report=$index.gfxGuard
    [[ $(read_gfx_observation "$index.stop") == guardedTableWrite && $(read_gfx_observation "$index.pcOffset") == 4608 ]]
    [[ $(read_gfx_observation "$index.vectorBase") == 0xffffff8000001000 && $(read_gfx_observation "$guard_report.returnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$index.guestSyndrome") == 0x9600004f ]]
    [[ $(read_gfx_observation "$index.guestFaultPC") == $(printf '0xffffff80%08x' $((0x48d68 + index * 0xc000))) ]]
    [[ $(read_gfx_observation "$guard_report.changes") == 1 ]]
    [[ $(read_gfx_observation "$guard_report.changes.0.kind") == text ]]
    [[ $(read_gfx_observation "$guard_report.changes.0.page") == $((0x48000 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$guard_report.changes.0.after") == $((0x800048483 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$guard_report.pending.kind") == stack ]]
    [[ $(read_gfx_observation "$guard_report.pending.page") == $((0x54000 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$guard_report.pending.offset") == $((0x80a8 + index * 24)) ]]
    [[ $(read_gfx_observation "$guard_report.pending.before") == $((0x60000800054443 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$guard_report.pending.after") == $((0x200008000546c3 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 10 ]]
    [[ $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 3 ]]
done
print "gfx-restrict applied the observed text restriction and stopped before the stack change (control)"

result=$(run_h26_gfx gfx-stack-page "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    guard_report=$index.gfxGuard
    [[ $(read_gfx_observation "$index.stop") == guardedStackWrite && $(read_gfx_observation "$index.pcOffset") == 4608 ]]
    [[ $(read_gfx_observation "$index.vectorBase") == 0xffffff8000001000 && $(read_gfx_observation "$guard_report.returnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$index.guestFaultPC") == $(printf '0xffffff80%08x' $((0x48d18 + index * 0xc000))) ]]
    [[ $(read_gfx_observation "$index.guestFaultAddress") == $(printf '0xffffff80%08x' $((0x57df4 + index * 0xc000))) ]]
    [[ $(read_gfx_observation "$guard_report.changes") == 2 ]]
    [[ $(read_gfx_observation "$guard_report.changes.0.kind") == text && $(read_gfx_observation "$guard_report.changes.1.kind") == stack ]]
    [[ $(read_gfx_observation "$guard_report.changes.1.page") == $((0x54000 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$guard_report.changes.1.after") == $((0x200008000546c3 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$guard_report.stackFault") == 36 && $(read_gfx_observation "$index.guestSyndrome") == 0x9600004f ]]
    ! print -r -- "$result" | plutil -extract "$guard_report.pending" raw -o - - >/dev/null 2>&1
    ! print -r -- "$result" | plutil -extract "$guard_report.el1Fault" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 10 ]]
    [[ $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 3 ]]
done
print "gfx-stack-page verified both GL1 page changes and the expected guardedStackWrite fault at SP +0x24"

result=$(run_h26_gfx gfx-shadow "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
shadow_fault_pcs=(0xffffff80000402d8 0xffffff8000048a50)
shadow_fault_offsets=(262872 297552)
shadow_link_pcs=(0xffffff80000401c0 0xffffff8000048938)
shadow_link_offsets=(262592 297272)
shadow_object_addrs=(0xffffff80000ef2c8 0xffffff80000fb2c8)
for index in 0 1; do
    guard_report=$index.gfxGuard
    shadow=$guard_report.shadow
    fault=$guard_report.el1Fault
    slot=$((index + 1))
    [[ $(read_gfx_observation "$index.stop") == guestSynchronous && $(read_gfx_observation "$index.pcOffset") == 8192 ]]
    [[ $(read_gfx_observation "$index.vectorBase") == 0xffffff8000002000 ]]
    [[ $(read_gfx_observation "$index.guestSyndrome") == 0x96000004 ]]
    [[ $(read_gfx_observation "$index.guestFaultAddress") == 0x40 ]]
    [[ $(read_gfx_observation "$index.guestFaultPC") == ${shadow_fault_pcs[$slot]} ]]
    [[ $(read_gfx_observation "$fault.classification") == nullBaseDisabledTTBR0Read ]]
    [[ $(read_gfx_observation "$fault.stage1Only") == true ]]
    [[ $(read_gfx_observation "$fault.ec") == 37 && $(read_gfx_observation "$fault.write") == false ]]
    [[ $(read_gfx_observation "$fault.dfsc") == 4 && $(read_gfx_observation "$fault.faultKind") == translationL0 ]]
    [[ $(read_gfx_observation "$fault.addressSpace") == ttbr0 && $(read_gfx_observation "$fault.epd0") == true ]]
    [[ $(read_gfx_observation "$fault.epd1") == false && $(read_gfx_observation "$fault.translationDisabled") == true ]]
    [[ $(read_gfx_observation "$fault.ttbr0Base") == 0x0 && $(read_gfx_observation "$fault.far") == 0x40 ]]
    [[ $(read_gfx_observation "$fault.faultPC") == ${shadow_fault_pcs[$slot]} ]]
    [[ $(read_gfx_observation "$fault.faultPCOffset") == ${shadow_fault_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$fault.link") == ${shadow_link_pcs[$slot]} ]]
    [[ $(read_gfx_observation "$fault.linkOffset") == ${shadow_link_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$fault.access.word") == 0xb940410a && $(read_gfx_observation "$fault.access.write") == false ]]
    [[ $(read_gfx_observation "$fault.access.width") == 4 && $(read_gfx_observation "$fault.access.baseRegister") == 8 ]]
    [[ $(read_gfx_observation "$fault.access.targetRegister") == 10 && $(read_gfx_observation "$fault.access.baseValue") == 0x0 ]]
    [[ $(read_gfx_observation "$fault.access.offset") == 64 && $(read_gfx_observation "$fault.access.computedAddress") == 0x40 ]]
    [[ $(read_gfx_observation "$fault.access.matchesFAR") == true ]]
    [[ $(read_gfx_observation "$fault.baseLoad.sourceOffset") == $((shadow_fault_offsets[slot] - 8)) ]]
    [[ $(read_gfx_observation "$fault.baseLoad.objectRegister") == 0 ]]
    [[ $(read_gfx_observation "$fault.baseLoad.objectAddress") == ${shadow_object_addrs[$slot]} ]]
    [[ $(read_gfx_observation "$fault.baseLoad.fieldOffset") == 8 ]]
    [[ $(read_gfx_observation "$fault.baseLoad.loadedValue") == 0x0 && $(read_gfx_observation "$fault.baseLoad.matchesBase") == true ]]
    [[ $(read_gfx_observation "$fault.platformParameters") == 4 ]]
    [[ $(read_gfx_observation "$fault.platformParameters.0.tag") == CpAd && $(read_gfx_observation "$fault.platformParameters.0.value") == 0 ]]
    [[ $(read_gfx_observation "$fault.platformParameters.1.tag") == WrAd && $(read_gfx_observation "$fault.platformParameters.1.value") == 0 ]]
    [[ $(read_gfx_observation "$fault.platformParameters.2.tag") == IOBA && $(read_gfx_observation "$fault.platformParameters.2.value") == 0 ]]
    [[ $(read_gfx_observation "$fault.platformParameters.3.tag") == IOSZ && $(read_gfx_observation "$fault.platformParameters.3.value") == 0 ]]
    [[ $(read_gfx_observation "$shadow.el1Root") == 0x800200000 && $(read_gfx_observation "$shadow.gl1Root") == 0x800220000 ]]
    [[ $(read_gfx_observation "$shadow.el1ASID") == 1 && $(read_gfx_observation "$shadow.gl1ASID") == 2 ]]
    [[ $(read_gfx_observation "$shadow.dispatcherReturnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 11 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 10 ]]
    [[ $(read_gfx_observation "$shadow.updates") == 11 ]]
    for i in {0..7}; do
        [[ $(read_gfx_observation "$shadow.updates.$i.offset") == $((49088 + 8 * i)) ]]
        [[ $(read_gfx_observation "$shadow.updates.$i.el1Before") == rw- && $(read_gfx_observation "$shadow.updates.$i.el1After") == r-- ]]
        [[ $(read_gfx_observation "$shadow.updates.$i.gl1Before") == rw- && $(read_gfx_observation "$shadow.updates.$i.gl1After") == rw- ]]
    done
    [[ $(read_gfx_observation "$shadow.updates.8.offset") == $((0x8090 + index * 24)) ]]
    [[ $(read_gfx_observation "$shadow.updates.8.el1Before") == r-x && $(read_gfx_observation "$shadow.updates.8.el1After") == r-- ]]
    [[ $(read_gfx_observation "$shadow.updates.8.gl1Before") == r-x && $(read_gfx_observation "$shadow.updates.8.gl1After") == r-x ]]
    [[ $(read_gfx_observation "$shadow.updates.9.offset") == $((0x80a8 + index * 24)) ]]
    [[ $(read_gfx_observation "$shadow.updates.9.el1Before") == rw- && $(read_gfx_observation "$shadow.updates.9.el1After") == r-- ]]
    [[ $(read_gfx_observation "$shadow.updates.9.gl1Before") == rw- && $(read_gfx_observation "$shadow.updates.9.gl1After") == rw- ]]
    [[ $(read_gfx_observation "$shadow.updates.10.offset") == $((0x80b0 + index * 24)) ]]
    [[ $(read_gfx_observation "$shadow.updates.10.el1Before") == rw- && $(read_gfx_observation "$shadow.updates.10.el1After") == r-- ]]
    [[ $(read_gfx_observation "$shadow.updates.10.gl1Before") == rw- && $(read_gfx_observation "$shadow.updates.10.gl1After") == rw- ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 12 ]]
    [[ $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 3 ]]
done
print "gfx-shadow completed GL1 command 1 via dual-view shadow tables, returned via GEXIT to EL1, and classified the post-GEXIT null-base +0x40 stage-1 read fault (WrAd/CpAd/IOBA/IOSZ unset)"

result=$(run_h26_gfx gfx-mmio-map "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    guard_report=$index.gfxGuard
    shadow=$guard_report.shadow
    req=$guard_report.mapRequests.0
    mmio=$guard_report.mmioAccess
    slot=$((index + 1))
    [[ $(read_gfx_observation "$index.stop") == memoryRead && $(read_gfx_observation "$index.syndrome") == 0x938a0006 ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x206400040 ]]
    [[ $(read_gfx_observation "$index.pc") == ${shadow_fault_pcs[$slot]} ]]
    [[ $(read_gfx_observation "$index.pcOffset") == ${shadow_fault_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.tables.parameters") == 4 ]]
    [[ $(read_gfx_observation "$index.tables.parameters.2.tag") == WrAd && $(read_gfx_observation "$index.tables.parameters.2.value") == $((0x206400000)) ]]
    [[ $(read_gfx_observation "$index.tables.parameters.3.tag") == CpAd && $(read_gfx_observation "$index.tables.parameters.3.value") == $((0x206000000)) ]]
    ! print -r -- "$result" | plutil -extract "$guard_report.el1Fault" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$guard_report.mapRequests") == 1 ]]
    [[ $(read_gfx_observation "$req.callOffset") == 2708 && $(read_gfx_observation "$req.returnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$req.command") == 16 && $(read_gfx_observation "$req.flags") == 0x21b ]]
    [[ $(read_gfx_observation "$req.virtualAddress") == 0xffffff9100000000 && $(read_gfx_observation "$req.physicalAddress") == 0x206400000 ]]
    [[ $(read_gfx_observation "$req.pageCount") == 8 && $(read_gfx_observation "$req.result") == 0x0 ]]
    [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 11 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 10 ]]
    [[ $(read_gfx_observation "$shadow.initializedTableEntries") == 4096 && $(read_gfx_observation "$shadow.mappedDevicePages") == 8 ]]
    [[ $(read_gfx_observation "$shadow.tableLinks") == 2 ]]
    [[ $(read_gfx_observation "$shadow.tableLinks.0.level") == 1 && $(read_gfx_observation "$shadow.tableLinks.0.offset") == 8 && $(read_gfx_observation "$shadow.tableLinks.0.childPage") == 3 ]]
    [[ $(read_gfx_observation "$shadow.tableLinks.1.level") == 2 && $(read_gfx_observation "$shadow.tableLinks.1.offset") == 50176 && $(read_gfx_observation "$shadow.tableLinks.1.childPage") == 4 ]]
    [[ $(read_gfx_observation "$shadow.updates") == 19 ]]
    for i in {0..7}; do
        upd=$((11 + i))
        [[ $(read_gfx_observation "$shadow.updates.$upd.offset") == $((65536 + 8 * i)) ]]
        [[ $(read_gfx_observation "$shadow.updates.$upd.el1Before") == --- && $(read_gfx_observation "$shadow.updates.$upd.el1After") == rw- ]]
        [[ $(read_gfx_observation "$shadow.updates.$upd.gl1Before") == --- && $(read_gfx_observation "$shadow.updates.$upd.gl1After") == rw- ]]
        [[ $(read_gfx_observation "$shadow.updates.$upd.after") == $((0x0060000206400447 + i * 0x4000)) ]]
    done
    [[ $(read_gfx_observation "$mmio.pc") == ${shadow_fault_pcs[$slot]} && $(read_gfx_observation "$mmio.pcOffset") == ${shadow_fault_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$mmio.syndrome") == 0x938a0006 && $(read_gfx_observation "$mmio.instructionWord") == 0xb940410a ]]
    [[ $(read_gfx_observation "$mmio.virtualAddress") == 0xffffff9100000040 && $(read_gfx_observation "$mmio.physicalAddress") == 0x206400040 ]]
    [[ $(read_gfx_observation "$mmio.write") == false && $(read_gfx_observation "$mmio.width") == 4 && $(read_gfx_observation "$mmio.register") == 10 ]]
    [[ $(read_gfx_observation "$mmio.attrIndex") == 1 && $(read_gfx_observation "$mmio.leafDescriptor") == 0x60000206400447 ]]
    [[ $(read_gfx_observation "$mmio.el1ShadowLeaf") == 0x60000206400c07 ]]
    [[ $(read_gfx_observation "$mmio.el1Permission") == rw- && $(read_gfx_observation "$mmio.gl1Permission") == rw- ]]
    [[ $(read_gfx_observation "$mmio.walk.ipa") == 0x206400040 && $(read_gfx_observation "$mmio.walk.path") == 3 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 14 ]]
    [[ $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-mmio-map completed GL1 command 0x10 (WrAd=0x206400000/CpAd=0x206000000) and reached the first verified Stage-2 GFX ASC MMIO read at IPA 0x206400040"

result=$(run_h26_gfx gfx-asc-control "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
asc_control_offsets=(222240 256920)
for index in 0 1; do
    slot=$((index + 1))
    guard_report=$index.gfxGuard
    shadow=$guard_report.shadow
    [[ $(read_gfx_observation "$index.stop") == systemWrite && $(read_gfx_observation "$index.systemRegister") == S3_3_C14_C2_1 ]]
    [[ $(read_gfx_observation "$index.pcOffset") == ${asc_control_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.io") == 26 ]]
    [[ $(read_gfx_observation "$index.io.0.offset") == 64 && $(read_gfx_observation "$index.io.0.write") == false && $(read_gfx_observation "$index.io.0.value") == 0 ]]
    [[ $(read_gfx_observation "$index.io.5.offset") == 64 && $(read_gfx_observation "$index.io.5.write") == true && $(read_gfx_observation "$index.io.5.value") == 984065 ]]
    [[ $(read_gfx_observation "$index.io.7.offset") == 1024 && $(read_gfx_observation "$index.io.7.write") == true && $(read_gfx_observation "$index.io.7.value") == 1024 ]]
    [[ $(read_gfx_observation "$index.io.9.offset") == 2060 && $(read_gfx_observation "$index.io.9.write") == true && $(read_gfx_observation "$index.io.9.value") == 1610612737 ]]
    for ((i = 0; i < 6; i++)); do
        setIndex=$((10 + i * 2))
        clearIndex=$((setIndex + 1))
        (( $(read_gfx_observation "$index.io.$setIndex.offset") == 0xa00 + 4 * i ))
        (( $(read_gfx_observation "$index.io.$clearIndex.offset") == 0xa80 + 4 * i ))
        [[ $(read_gfx_observation "$index.io.$setIndex.value") == 4294967295 && $(read_gfx_observation "$index.io.$clearIndex.value") == 0 ]]
    done
    [[ $(read_gfx_observation "$index.io.22.offset") == 4096 && $(read_gfx_observation "$index.io.22.value") == 10 ]]
    [[ $(read_gfx_observation "$index.io.23.offset") == 4100 && $(read_gfx_observation "$index.io.23.value") == 10 ]]
    [[ $(read_gfx_observation "$index.io.24.offset") == 4120 && $(read_gfx_observation "$index.io.24.value") == 2 ]]
    [[ $(read_gfx_observation "$index.io.25.offset") == 4120 && $(read_gfx_observation "$index.io.25.value") == 2 ]]
    [[ $(read_gfx_observation "$guard_report.mapRequests") == 1 && $(read_gfx_observation "$shadow.updates") == 19 ]]
    [[ $(read_gfx_observation "$shadow.mappedDevicePages") == 8 ]]
    [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 11 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 10 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 14 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-asc-control reproduced _RTK_dev_asc_config (+0x40=0x000f0401, +0x400=0x400, +0x80c=0x60000001) and _RTK_dev_wrapper_icu writes in both members"

result=$(run_h26_gfx gfx-asc-timer "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
asc_timer_offsets=(251800 286480)
for index in 0 1; do
    slot=$((index + 1))
    [[ $(read_gfx_observation "$index.stop") == memoryRead && $(read_gfx_observation "$index.accessIPA") == 0x206401018 ]]
    [[ $(read_gfx_observation "$index.pcOffset") == ${asc_timer_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.physicalTimerControl") == 0 && $(read_gfx_observation "$index.io") == 26 ]]
    [[ $(read_gfx_observation "$index.pendingIO.offset") == 4120 && $(read_gfx_observation "$index.pendingIO.width") == 4 ]]
    ! print -r -- "$result" | plutil -extract "$index.pendingIO.store" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 14 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-asc-timer reproduced physical timer disable (CNTP_CTL_EL0=0) and IPI read at 0x206401018"

result=$(run_h26_gfx gfx-asc-ipi "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
asc_ipi_offsets=(255872 290552)
for index in 0 1; do
    slot=$((index + 1))
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.accessIPA") == 0x206404100 ]]
    [[ $(read_gfx_observation "$index.pcOffset") == ${asc_ipi_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.physicalTimerControl") == 0 && $(read_gfx_observation "$index.io") == 28 ]]
    [[ $(read_gfx_observation "$index.io.26.offset") == 4120 && $(read_gfx_observation "$index.io.26.write") == false && $(read_gfx_observation "$index.io.26.value") == 0 ]]
    [[ $(read_gfx_observation "$index.io.27.offset") == 4120 && $(read_gfx_observation "$index.io.27.write") == true && $(read_gfx_observation "$index.io.27.value") == 2 ]]
    [[ $(read_gfx_observation "$index.pendingIO.offset") == 16640 && $(read_gfx_observation "$index.pendingIO.width") == 4 && $(read_gfx_observation "$index.pendingIO.store") == 17 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 14 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-asc-ipi reproduced IPI unmask (+0x1018) and INBOX mask write at 0x206404100"

result=$(run_h26_gfx gfx-asc-mailbox "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
asc_mailbox_offsets=(245744 280424)
for index in 0 1; do
    slot=$((index + 1))
    guard_report=$index.gfxGuard
    shadow=$guard_report.shadow
    req1=$guard_report.mapRequests.1
    [[ $(read_gfx_observation "$index.stop") == systemRead && $(read_gfx_observation "$index.systemRegister") == S3_7_C15_C4_0 ]]
    [[ $(read_gfx_observation "$index.pcOffset") == ${asc_mailbox_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.io") == 38 ]]
    [[ $(read_gfx_observation "$index.io.28.offset") == 16640 && $(read_gfx_observation "$index.io.28.value") == 17 ]]
    [[ $(read_gfx_observation "$index.io.33.offset") == 16640 && $(read_gfx_observation "$index.io.33.value") == 4352 ]]
    mask=4294967295
    bit=5
    for i in 29 31 34 36; do
        [[ $(read_gfx_observation "$index.io.$i.offset") == 2708 && $(read_gfx_observation "$index.io.$i.value") == $mask ]]
        clear=$(read_gfx_observation "$index.io.$((i + 1)).value")
        (( clear == 1 << bit ))
        (( bit += 1 ))
        (( mask &= ~clear ))
    done
    [[ $(read_gfx_observation "$guard_report.mapRequests") == 2 ]]
    [[ $(read_gfx_observation "$req1.callOffset") == 2708 && $(read_gfx_observation "$req1.returnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$req1.command") == 16 && $(read_gfx_observation "$req1.flags") == 0x21b ]]
    [[ $(read_gfx_observation "$req1.virtualAddress") == 0xffffff9100020000 && $(read_gfx_observation "$req1.physicalAddress") == 0x206000000 ]]
    [[ $(read_gfx_observation "$req1.pageCount") == 256 && $(read_gfx_observation "$req1.result") == 0x0 ]]
    [[ $(read_gfx_observation "$shadow.initializedTableEntries") == 4096 && $(read_gfx_observation "$shadow.tableLinks") == 2 ]]
    [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 11 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 10 ]]
    [[ $(read_gfx_observation "$shadow.mappedDevicePages") == 264 && $(read_gfx_observation "$shadow.updates") == 275 ]]
    [[ $(read_gfx_observation "$shadow.updates.19.offset") == 65600 && $(read_gfx_observation "$shadow.updates.19.after") == $((0x0060000206000447)) ]]
    [[ $(read_gfx_observation "$shadow.updates.91.offset") == 66176 && $(read_gfx_observation "$shadow.updates.91.after") == $((0x0060000206120447)) ]]
    [[ $(read_gfx_observation "$shadow.updates.274.offset") == 67640 && $(read_gfx_observation "$shadow.updates.274.after") == $((0x00600002063fc447)) ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 14 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-asc-mailbox reproduced INBOX/OUTBOX masks, second GL1 command 0x10 (256-page CpAd mapping), and S3_7_C15_C4_0 read"

asc_aon_offsets=(245704 280384)
for initial in 0 1; do
    result=$(run_h26_gfx "gfx-asc-aon$initial" "$inputs")
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    for index in 0 1; do
        slot=$((index + 1))
        guard_report=$index.gfxGuard
        shadow=$guard_report.shadow
        [[ $(read_gfx_observation "$index.initialAON") == $initial && $(read_gfx_observation "$index.finalAON") == $initial ]]
        [[ $(read_gfx_observation "$index.preLLCFlush") == 256 ]]
        [[ $(read_gfx_observation "$index.handledReads.4") == S3_7_C15_C4_0 && $(read_gfx_observation "$index.handledReads.5") == S3_5_C15_C7_0 ]]
        [[ $(read_gfx_observation "$index.stop") == memoryRead && $(read_gfx_observation "$index.syndrome") == 0x92000006 ]]
        [[ $(read_gfx_observation "$index.accessIPA") == 0x206120008 && $(read_gfx_observation "$index.pcOffset") == ${asc_aon_offsets[$slot]} ]]
        [[ $(read_gfx_observation "$index.io") == 38 && $(read_gfx_observation "$guard_report.mapRequests") == 2 ]]
        [[ $(read_gfx_observation "$shadow.updates") == 275 && $(read_gfx_observation "$shadow.mappedDevicePages") == 264 ]]
        [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 11 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 10 ]]
        [[ $(read_gfx_observation "$index.changedDataPages") == 14 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
    done
done
print "gfx-asc-aon0 and gfx-asc-aon1 verified S3_7_C15_C4_0 / S3_5_C15_C7_0 reads and end-to-end CpAd translation to IPA 0x206120008"

result=$(run_h26_gfx gfx-asc-cpu "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
asc_cpu_svc_offsets=(235504 270184)
asc_cpu_counter_pcs=(0xffffff80000465b0 0xffffff800004ed28)
for index in 0 1; do
    slot=$((index + 1))
    guard_report=$index.gfxGuard
    shadow=$guard_report.shadow
    fault=$guard_report.el1Fault
    [[ $(read_gfx_observation "$index.stop") == guestSynchronous && $(read_gfx_observation "$index.pcOffset") == 8192 ]]
    [[ $(read_gfx_observation "$index.initialAON") == 0 && $(read_gfx_observation "$index.finalAON") == 1 ]]
    [[ $(read_gfx_observation "$index.preLLCFlush") == 256 ]]
    [[ $(read_gfx_observation "$index.gfxCPUIO") == 2 ]]
    [[ $(read_gfx_observation "$index.gfxCPUIO.0.offset") == 1179656 && $(read_gfx_observation "$index.gfxCPUIO.0.write") == false && $(read_gfx_observation "$index.gfxCPUIO.0.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxCPUIO.1.offset") == 333880 && $(read_gfx_observation "$index.gfxCPUIO.1.write") == false && $(read_gfx_observation "$index.gfxCPUIO.1.value") == 844447076722568 ]]
    [[ $(read_gfx_observation "$index.counterReads") == 1 && $(read_gfx_observation "$index.counterTicks") == 0 ]]
    [[ $(read_gfx_observation "$index.counterReturnPC") == ${asc_cpu_counter_pcs[$slot]} ]]
    [[ $(read_gfx_observation "$index.handledReads.6") == S3_3_C14_C0_1 ]]
    [[ $(read_gfx_observation "$index.handledWrites.16") == S3_7_C15_C4_0 && $(read_gfx_observation "$index.handledWrites.17") == S3_7_C15_C4_0 ]]
    [[ $(read_gfx_observation "$fault.classification") == nonDataAbort && $(read_gfx_observation "$fault.ec") == 21 ]]
    [[ $(read_gfx_observation "$fault.esr") == 0x56000000 && $(read_gfx_observation "$fault.faultKind") == ec0x15 ]]
    [[ $(read_gfx_observation "$fault.faultPCOffset") == ${asc_cpu_svc_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.io") == 38 && $(read_gfx_observation "$guard_report.mapRequests") == 2 ]]
    [[ $(read_gfx_observation "$shadow.updates") == 275 && $(read_gfx_observation "$shadow.mappedDevicePages") == 264 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 17 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-asc-cpu completed CpAd +0x120008/+0x51838 reads, finalAON=1, and reached the first RTKit scheduler SVC #0"

result=$(run_h26_gfx gfx-asc-svc "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
asc_svc_offsets=(254336 289016)
for index in 0 1; do
    slot=$((index + 1))
    guard_report=$index.gfxGuard
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.syndrome") == 0x938a0046 ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x206404110 && $(read_gfx_observation "$index.pcOffset") == ${asc_svc_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.pendingIO.offset") == 16656 && $(read_gfx_observation "$index.pendingIO.width") == 4 && $(read_gfx_observation "$index.pendingIO.store") == 1 ]]
    [[ $(read_gfx_observation "$guard_report.el1SVCs") == 1 ]]
    ! print -r -- "$result" | plutil -extract "$guard_report.el1Fault" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.gfxCPUIO") == 2 && $(read_gfx_observation "$index.io") == 50 ]]
    [[ $(read_gfx_observation "$index.initialAON") == 0 && $(read_gfx_observation "$index.finalAON") == 1 && $(read_gfx_observation "$index.counterReads") == 1 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-asc-svc stepped the first RTKit SVC #0 and reached ASC FIFO enable at 0x206404110"

result=$(run_h26_gfx gfx-asc-fifo "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
asc_fifo_wait_offsets=(221712 256392)
asc_fifo_wait_links=(0xffffff8000039818 0xffffff8000041f90)
asc_fifo_send_pcs=(0xffffff800003df5c 0xffffff80000466d4)
asc_fifo_counter_pcs=(0xffffff800003b6e0 0xffffff8000043e58)
for index in 0 1; do
    slot=$((index + 1))
    guard_report=$index.gfxGuard
    shadow=$guard_report.shadow
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$guard_report.el1SVCs") == 4 ]]
    ! print -r -- "$result" | plutil -extract "$guard_report.el1Fault" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.io") == 51 && $(read_gfx_observation "$index.fifoMask") == 4353 ]]
    [[ $(read_gfx_observation "$index.io.50.offset") == 16648 && $(read_gfx_observation "$index.io.50.write") == true && $(read_gfx_observation "$index.io.50.value") == 16 ]]
    [[ $(read_gfx_observation "$index.fifoIO") == 5 ]]
    [[ $(read_gfx_observation "$index.fifoIO.0.offset") == 16656 && $(read_gfx_observation "$index.fifoIO.0.store") == true && $(read_gfx_observation "$index.fifoIO.0.value") == 1 ]]
    [[ $(read_gfx_observation "$index.fifoIO.1.offset") == 16656 && $(read_gfx_observation "$index.fifoIO.1.store") == false && $(read_gfx_observation "$index.fifoIO.1.value") == 131073 ]]
    [[ $(read_gfx_observation "$index.fifoIO.2.offset") == 16660 && $(read_gfx_observation "$index.fifoIO.2.store") == false && $(read_gfx_observation "$index.fifoIO.2.value") == 131073 ]]
    [[ $(read_gfx_observation "$index.fifoIO.3.offset") == 18464 && $(read_gfx_observation "$index.fifoIO.3.width") == 8 && $(read_gfx_observation "$index.fifoIO.3.value") == 4503599628156940 ]]
    [[ $(read_gfx_observation "$index.fifoIO.4.offset") == 18472 && $(read_gfx_observation "$index.fifoIO.4.width") == 8 && $(read_gfx_observation "$index.fifoIO.4.value") == 0 ]]
    [[ $(read_gfx_observation "$index.firstSend.pc") == ${asc_fifo_send_pcs[$slot]} && $(read_gfx_observation "$index.firstSend.syndrome") == 0x92000046 ]]
    [[ $(read_gfx_observation "$index.firstSend.guestSyndrome") == 0x56000000 ]]
    [[ $(read_gfx_observation "$index.toAP") == 1 && $(read_gfx_observation "$index.toAP.0.endpoint") == 0 && $(read_gfx_observation "$index.toAP.0.data") == 4503599628156940 ]]
    [[ $(read_gfx_observation "$index.counterReads") == 2 && $(read_gfx_observation "$index.counterReturnPC") == ${asc_fifo_counter_pcs[$slot]} ]]
    [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 11 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 10 ]]
    [[ $(read_gfx_observation "$shadow.updates") == 275 && $(read_gfx_observation "$shadow.mappedDevicePages") == 264 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-asc-fifo observed passive FIFO enable, RTKit Management HELLO (ep 0, 0x00100000000c000c), and WFI idle in both members"

gfx_hello=0x00100000000c000c
gfx_hello_reply=0x00200000000c000c
gfx_wake=0x0060000000000220
gfx_epmap0=0x0080000000000003
gfx_epmap1=0x0088000100000003
gfx_epmap0_ack=0x0080000000000001
gfx_epmap1_ack=0x0088000100000000
gfx_start_ep1=0x0050000100000002
gfx_iop_pwr_ack=0x0070000000000020
gfx_ap_pwr=0x00b0000000000020
gfx_crashlog_msgs=(0x00108008000f0000 0x00108008000fc000)

for probe in gfx-rtkit-reply gfx-rtkit-wake; do
    result=$(run_h26_gfx "$probe" "$inputs")
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    for index in 0 1; do
        slot=$((index + 1))
        [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
        [[ $(read_gfx_observation "$index.pendingForIOP") == 1 && $(read_gfx_observation "$index.toAP") == 0 ]]
        [[ $(read_gfx_observation "$index.receivedByAP") == 1 && $(read_gfx_observation "$index.receivedByAP.0.endpoint") == 0 ]]
        (( $(read_gfx_observation "$index.receivedByAP.0.data") == gfx_hello ))
        if [[ $probe == gfx-rtkit-reply ]]; then
            [[ $(read_gfx_observation "$index.sentByAP") == 1 && $(read_gfx_observation "$index.receivedByIOP") == 0 ]]
            (( $(read_gfx_observation "$index.sentByAP.0.data") == gfx_hello_reply ))
        else
            [[ $(read_gfx_observation "$index.sentByAP") == 2 && $(read_gfx_observation "$index.receivedByIOP") == 1 ]]
            (( $(read_gfx_observation "$index.sentByAP.0.data") == gfx_wake ))
            (( $(read_gfx_observation "$index.sentByAP.1.data") == gfx_hello_reply ))
            (( $(read_gfx_observation "$index.receivedByIOP.0.data") == gfx_wake ))
        fi
        [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 4 && $(read_gfx_observation "$index.io") == 51 ]]
        [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
    done
    print "$probe left HELLO_REPLY pending without injecting a mailbox IRQ in both members"
done

rtkit_irq_offsets=(222748 257428)
rtkit_event_offsets=(251956 286636)
for probe in gfx-rtkit-irq gfx-rtkit-event; do
    result=$(run_h26_gfx "$probe" "$inputs")
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    for index in 0 1; do
        slot=$((index + 1))
        [[ $(read_gfx_observation "$index.pendingForIOP") == 1 && $(read_gfx_observation "$index.fifoMask") == 4353 ]]
        [[ $(read_gfx_observation "$index.mailboxIRQ.0") == false && $(read_gfx_observation "$index.mailboxIRQ.1") == true ]]
        [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 1 && $(read_gfx_observation "$index.io") == 51 ]]
        if [[ $probe == gfx-rtkit-irq ]]; then
            [[ $(read_gfx_observation "$index.stop") == systemRead && $(read_gfx_observation "$index.systemRegister") == S2_0_C0_C2_2 ]]
            [[ $(read_gfx_observation "$index.pcOffset") == ${rtkit_irq_offsets[$slot]} ]]
        else
            [[ $(read_gfx_observation "$index.stop") == memoryRead && $(read_gfx_observation "$index.accessIPA") == 0x206400818 ]]
            [[ $(read_gfx_observation "$index.pcOffset") == ${rtkit_event_offsets[$slot]} && $(read_gfx_observation "$index.observedMDSCR") == 0xa000 ]]
            [[ $(read_gfx_observation "$index.pendingIO.offset") == 2072 && $(read_gfx_observation "$index.pendingIO.width") == 4 ]]
        fi
        [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
    done
    print "$probe reproduced the GFX receive IRQ entry path in both members"
done

result=$(run_h26_gfx gfx-rtkit-adjacent "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.io") == 55 && $(read_gfx_observation "$index.io.51.offset") == 2072 && $(read_gfx_observation "$index.io.51.value") == 262145 ]]
    [[ $(read_gfx_observation "$index.io.52.offset") == 16640 && $(read_gfx_observation "$index.io.52.value") == 1 ]]
    [[ $(read_gfx_observation "$index.pendingForIOP") == 1 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 1 && $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 4 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-rtkit-adjacent confirmed negative control 0x40001 leaves HELLO_REPLY undrained in both members"

result=$(run_h26_gfx gfx-rtkit-inbox "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.io") == 55 && $(read_gfx_observation "$index.io.51.offset") == 2072 && $(read_gfx_observation "$index.io.51.value") == 262144 ]]
    [[ $(read_gfx_observation "$index.io.52.offset") == 16648 && $(read_gfx_observation "$index.io.52.value") == 16 ]]
    [[ $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.receivedByIOP") == 2 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.0.data") == gfx_wake ))
    (( $(read_gfx_observation "$index.receivedByIOP.1.data") == gfx_hello_reply ))
    [[ $(read_gfx_observation "$index.toAP") == 1 && $(read_gfx_observation "$index.toAP.0.endpoint") == 0 ]]
    (( $(read_gfx_observation "$index.toAP.0.data") == gfx_epmap0 ))
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 6 && $(read_gfx_observation "$index.observedMDSCR") == 0xa000 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-rtkit-inbox delivered 0x40000, consumed HELLO_REPLY, and received EPMAP page 0 (0x3) in both members"

result=$(run_h26_gfx gfx-rtkit-epmap "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.endpointMap.complete") == true && $(read_gfx_observation "$index.endpointMap.pages") == 2 ]]
    [[ $(read_gfx_observation "$index.endpointMap.pages.0") == 3 && $(read_gfx_observation "$index.endpointMap.pages.1") == 3 ]]
    [[ $(read_gfx_observation "$index.endpointMap.endpoints") == 4 ]]
    [[ $(read_gfx_observation "$index.endpointMap.endpoints.0") == 0 && $(read_gfx_observation "$index.endpointMap.endpoints.1") == 1 ]]
    [[ $(read_gfx_observation "$index.endpointMap.endpoints.2") == 32 && $(read_gfx_observation "$index.endpointMap.endpoints.3") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByAP.1.data") == gfx_epmap0 ))
    (( $(read_gfx_observation "$index.receivedByAP.2.data") == gfx_epmap1 ))
    (( $(read_gfx_observation "$index.receivedByIOP.2.data") == gfx_epmap0_ack ))
    (( $(read_gfx_observation "$index.receivedByIOP.3.data") == gfx_epmap1_ack ))
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 8 && $(read_gfx_observation "$index.io") == 59 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-rtkit-epmap completed both EPMAP pages ([0, 1, 32, 33]) in both members"

result=$(run_h26_gfx gfx-rtkit-services "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.requestedSystemEndpoints") == 1 ]]
    [[ $(read_gfx_observation "$index.requestedSystemEndpoints.0") == 1 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.4.data") == gfx_start_ep1 ))
    [[ $(read_gfx_observation "$index.toAP") == 2 ]]
    [[ $(read_gfx_observation "$index.toAP.0.endpoint") == 1 ]]
    (( $(read_gfx_observation "$index.toAP.0.data") == gfx_crashlog_msgs[slot] ))
    [[ $(read_gfx_observation "$index.toAP.1.endpoint") == 0 ]]
    (( $(read_gfx_observation "$index.toAP.1.data") == gfx_iop_pwr_ack ))
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 11 && $(read_gfx_observation "$index.io") == 61 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-rtkit-services started crashlog (ep 1) and observed the 32 KiB _RTK_EXT_SHD_DTA buffer plus IOP power ACK in both members"

result=$(run_h26_gfx gfx-rtkit-power "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 6 ]]
    [[ $(read_gfx_observation "$index.receivedByAP.3.endpoint") == 1 ]]
    (( $(read_gfx_observation "$index.receivedByAP.3.data") == gfx_crashlog_msgs[slot] ))
    (( $(read_gfx_observation "$index.receivedByAP.4.data") == gfx_iop_pwr_ack ))
    (( $(read_gfx_observation "$index.receivedByAP.5.data") == gfx_ap_pwr ))
    (( $(read_gfx_observation "$index.receivedByIOP.5.data") == gfx_ap_pwr ))
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 11 && $(read_gfx_observation "$index.io") == 63 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-rtkit-power verified built-in crashlog, completed IOP/AP power handshakes, and reached RTKit online in both members"

for ep in 32 33; do
    result=$(run_h26_gfx "gfx-rtkit-ep$ep" "$inputs")
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    for index in 0 1; do
        slot=$((index + 1))
        [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
        [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
        [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 7 ]]
        [[ $(read_gfx_observation "$index.receivedByIOP.6.endpoint") == 0 ]]
        (( $(read_gfx_observation "$index.receivedByIOP.6.data") == ((5 << 52) | (ep << 32) | 2) ))
        [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 11 && $(read_gfx_observation "$index.io") == 65 ]]
        [[ $(read_gfx_observation "$index.gfxGuard.shadow.el1RestrictedPages") == 11 && $(read_gfx_observation "$index.gfxGuard.shadow.gl1WritableProtectedPages") == 10 ]]
        [[ $(read_gfx_observation "$index.gfxGuard.shadow.updates") == 275 && $(read_gfx_observation "$index.gfxGuard.shadow.mappedDevicePages") == 264 ]]
        [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
    done
    print "gfx-rtkit-ep$ep delivered STARTEP($ep) on RTKit online and returned cleanly to WFI in both members"
done

gfx_start_ep32=$(( (5 << 52) | (32 << 32) | 2 ))
gfx_start_ep33=$(( (5 << 52) | (33 << 32) | 2 ))
gfx_bad_msg=0x00800fa000000000
gfx_init_msg=0x00810fa000000000
gfx_ppl_magic=0x4b1d000000000002

result=$(run_h26_gfx gfx-uat-boot "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    shadow=$index.gfxGuard.shadow
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.tables.parameters") == 7 ]]
    [[ $(read_gfx_observation "$index.tables.parameters.4.tag") == GptB && $(read_gfx_observation "$index.tables.parameters.5.tag") == PplB && $(read_gfx_observation "$index.tables.parameters.6.tag") == Gx2S ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 8 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.6.data") == gfx_start_ep32 ))
    (( $(read_gfx_observation "$index.receivedByIOP.7.data") == gfx_start_ep33 ))
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 11 && $(read_gfx_observation "$index.io") == 67 ]]
    [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 12 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 11 ]]
    [[ $(read_gfx_observation "$shadow.updates") == 277 && $(read_gfx_observation "$shadow.mappedDevicePages") == 264 && $(read_gfx_observation "$shadow.sharedRegionLinked") == true ]]
    [[ $(read_gfx_observation "$uat.gptbatBase") == 0x800240000 && $(read_gfx_observation "$uat.pplBase") == 0x800244000 && $(read_gfx_observation "$uat.sharedL2Base") == 0x800280000 ]]
    [[ $(read_gfx_observation "$uat.initDataVA") == 0xffffffa000000000 && $(read_gfx_observation "$uat.fenderVA") == 0xffffffa001000000 && $(read_gfx_observation "$uat.fenderPhysical") == 0x204000000 ]]
    [[ $(read_gfx_observation "$uat.pplHandoff.hostMagic") == $gfx_ppl_magic && $(read_gfx_observation "$uat.pplHandoff.iopMagic") == $gfx_ppl_magic ]]
    [[ $(read_gfx_observation "$uat.pplHandoff.magicMatched") == true && $(read_gfx_observation "$uat.pplHandoff.activeContext") == 4294967295 && $(read_gfx_observation "$uat.pplHandoff.sleeping") == 0 ]]
    [[ $(read_gfx_observation "$uat.pplHandoff.dekkerHostFlag") == 0 && $(read_gfx_observation "$uat.pplHandoff.dekkerIOPFlag") == 0 && $(read_gfx_observation "$uat.pplHandoff.dekkerTurn") == 0 ]]
    [[ $(read_gfx_observation "$uat.fwStatus.bannerPrinted") == 0 && $(read_gfx_observation "$uat.fwStatus.initStarted") == 0 && $(read_gfx_observation "$uat.fwStatus.initComplete") == 0 && $(read_gfx_observation "$uat.fwStatus.halted") == 0 ]]
    [[ $(read_gfx_observation "$uat.sharedDataChangedPages") == 0 && $(read_gfx_observation "$uat.gptbatNonzeroBytes") == 0 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-uat-boot verified GptB/PplB/Gx2S patchbay, Dekker PPL handoff, GL1 PplB protection, L1[2] shadow linkage, and STARTEP(32+33)"

agx_crash_offsets=(983040 1032192)
agx_abort_pcs=(252300 286980)
gfx_crashlog_reports=(0x00101008000f0000 0x00101008000fc000)
for probe in gfx-agx-bad-msg gfx-agx-bad-magic gfx-agx-no-host-map; do
    result=$(run_h26_gfx "$probe" "$inputs")
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    case "$probe" in
        gfx-agx-bad-msg)
            expected_msg=$gfx_bad_msg
            expected_size=1392
            expected_text="Unable to grab init data from host"
            ;;
        gfx-agx-bad-magic)
            expected_msg=$gfx_init_msg
            expected_size=1440
            expected_text="Host and FW Interface is mismatched, please ensure the versions are aligned."
            ;;
        gfx-agx-no-host-map)
            expected_msg=$gfx_init_msg
            expected_size=1456
            expected_text="Host-mapped FW allocations are disabled, but FW only supports enabled (init_data_addr=0xffffffa000000000)!"
            ;;
    esac
    for index in 0 1; do
        slot=$((index + 1))
        shadow=$index.gfxGuard.shadow
        uat=$index.gfxUAT
        [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.accessIPA") == 0x206401010 ]]
        [[ $(read_gfx_observation "$index.pcOffset") == ${agx_abort_pcs[$slot]} && $(read_gfx_observation "$index.power") == online ]]
        [[ $(read_gfx_observation "$index.pendingIO.offset") == 4112 && $(read_gfx_observation "$index.pendingIO.width") == 4 && $(read_gfx_observation "$index.pendingIO.store") == 4294967295 ]]
        [[ $(read_gfx_observation "$index.receivedByIOP") == 9 && $(read_gfx_observation "$index.receivedByIOP.8.endpoint") == 32 ]]
        (( $(read_gfx_observation "$index.receivedByIOP.8.data") == expected_msg ))
        [[ $(read_gfx_observation "$index.toAP") == 1 && $(read_gfx_observation "$index.toAP.0.endpoint") == 1 ]]
        (( $(read_gfx_observation "$index.toAP.0.data") == gfx_crashlog_reports[slot] ))
        [[ $(read_gfx_observation "$index.crash.version") == 771 && $(read_gfx_observation "$index.crash.flags") == 2080 ]]
        [[ $(read_gfx_observation "$index.crash.offset") == ${agx_crash_offsets[$slot]} && $(read_gfx_observation "$index.crash.size") == $expected_size ]]
        [[ $(read_gfx_observation "$index.crash.messageID") == 1 && $(read_gfx_observation "$index.crash.message") == "$expected_text" ]]
        [[ $(read_gfx_observation "$index.crash.stacks.0.task") == 2 ]]
        [[ $(read_gfx_observation "$index.gfxCPUIO.2.offset") == 1310728 && $(read_gfx_observation "$index.gfxCPUIO.3.offset") == 1310736 ]]
        [[ $(read_gfx_observation "$index.gfxCPUIO.4.offset") == 1310744 && $(read_gfx_observation "$index.gfxCPUIO.5.offset") == 1331224 ]]
        cpu_io_count=$(read_gfx_observation "$index.gfxCPUIO")
        (( cpu_io_count == 8 || cpu_io_count == 9 ))
        [[ $(read_gfx_observation "$uat.pplHandoff.magicMatched") == true && $(read_gfx_observation "$uat.fwStatus.initStarted") == 0 ]]
        [[ $(read_gfx_observation "$uat.sharedDataChangedPages") == 0 && $(read_gfx_observation "$uat.gptbatNonzeroBytes") == 0 ]]
        [[ $(read_gfx_observation "$shadow.updates") == 277 && $(read_gfx_observation "$shadow.el1RestrictedPages") == 12 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 11 && $(read_gfx_observation "$shadow.sharedRegionLinked") == true ]]
        [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
    done
    print "$probe verified RTKit v0x303 crashlog ($expected_text) in both members"
done

result=$(run_h26_gfx gfx-agx-init "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
agx_fender_offsets=(144444 144440)
agx_fender_pcs=(0xffffff800002343c 0xffffff8000023438)
agx_l1_entries=(0x80007c010 0x800088010)
for index in 0 1; do
    slot=$((index + 1))
    shadow=$index.gfxGuard.shadow
    mmio=$index.gfxGuard.mmioAccess
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == memoryRead && $(read_gfx_observation "$index.syndrome") == 0x93890006 ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x20400001c && $(read_gfx_observation "$index.pcOffset") == ${agx_fender_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 9 && $(read_gfx_observation "$index.receivedByIOP.8.endpoint") == 32 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.8.data") == gfx_init_msg ))
    [[ $(read_gfx_observation "$index.io") == 69 && $(read_gfx_observation "$index.gfxCPUIO") == 2 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$uat.pplHandoff.magicMatched") == true ]]
    [[ $(read_gfx_observation "$uat.fwStatus.bannerPrinted") == 1 && $(read_gfx_observation "$uat.fwStatus.initStarted") == 1 ]]
    [[ $(read_gfx_observation "$uat.fwStatus.initComplete") == 0 && $(read_gfx_observation "$uat.fwStatus.halted") == 0 ]]
    [[ $(read_gfx_observation "$uat.sharedDataChangedPages") == 1 && $(read_gfx_observation "$uat.gptbatNonzeroBytes") == 0 ]]
    [[ $(read_gfx_observation "$mmio.pc") == ${agx_fender_pcs[$slot]} && $(read_gfx_observation "$mmio.pcOffset") == ${agx_fender_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$mmio.syndrome") == 0x93890006 && $(read_gfx_observation "$mmio.virtualAddress") == 0xffffffa00100001c && $(read_gfx_observation "$mmio.physicalAddress") == 0x20400001c ]]
    [[ $(read_gfx_observation "$mmio.write") == false && $(read_gfx_observation "$mmio.width") == 4 && $(read_gfx_observation "$mmio.register") == 9 && $(read_gfx_observation "$mmio.instructionWord") == 0xb9401d29 ]]
    [[ $(read_gfx_observation "$mmio.attrIndex") == 1 && $(read_gfx_observation "$mmio.leafDescriptor") == 0x60000204000447 && $(read_gfx_observation "$mmio.el1ShadowLeaf") == 0x60000204000c07 ]]
    [[ $(read_gfx_observation "$mmio.el1Permission") == rw- && $(read_gfx_observation "$mmio.gl1Permission") == rw- ]]
    [[ $(read_gfx_observation "$mmio.walk.ipa") == 0x20400001c && $(read_gfx_observation "$mmio.walk.path") == 3 ]]
    [[ $(read_gfx_observation "$mmio.walk.path.0.entry") == ${agx_l1_entries[$slot]} && $(read_gfx_observation "$mmio.walk.path.0.descriptor") == 0x800280403 ]]
    [[ $(read_gfx_observation "$mmio.walk.path.1.entry") == 0x800280000 && $(read_gfx_observation "$mmio.walk.path.1.descriptor") == 0x800284403 ]]
    [[ $(read_gfx_observation "$mmio.walk.path.2.entry") == 0x800286000 && $(read_gfx_observation "$mmio.walk.path.2.descriptor") == 0x60000204000447 ]]
    [[ $(read_gfx_observation "$shadow.updates") == 277 && $(read_gfx_observation "$shadow.mappedDevicePages") == 264 ]]
    [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 12 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 11 && $(read_gfx_observation "$shadow.sharedRegionLinked") == true ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-init parsed InitData, updated fwStatus (bannerPrinted=1, initStarted=1), and reached GFenderCfg +0x1c (0x20400001c) in both members"

gfx_quiesce_req=$(( (6 << 52) | 0x201 ))
gfx_quiesce_ack=$(( (7 << 52) | 0x201 ))
uat_idle_links=(0xffffff80000362d8 0xffffff800003ea50)
uat_idle_sources=(296464 345616)
uat_idle_req_offsets=(943664 992816)
result=$(run_h26_gfx gfx-uat-idle "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    shadow=$index.gfxGuard.shadow
    uat=$index.gfxUAT
    cmd=$index.gfxGuard.uatCommands.0
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pc") == 0xffffff8000002994 && $(read_gfx_observation "$index.pcOffset") == 10644 ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${uat_idle_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == quiesced && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 7 && $(read_gfx_observation "$index.receivedByIOP") == 9 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP.8.endpoint") == 0 && $(read_gfx_observation "$index.receivedByAP.6.endpoint") == 0 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.8.data") == gfx_quiesce_req ))
    (( $(read_gfx_observation "$index.receivedByAP.6.data") == gfx_quiesce_ack ))
    [[ $(read_gfx_observation "$index.io") == 85 && $(read_gfx_observation "$index.gfxCPUIO") == 2 && $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 12 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.uatCommands") == 1 ]]
    [[ $(read_gfx_observation "$cmd.callOffset") == 2708 && $(read_gfx_observation "$cmd.returnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$cmd.command") == 2 && $(read_gfx_observation "$cmd.requestOffset") == ${uat_idle_req_offsets[$slot]} && $(read_gfx_observation "$cmd.result") == 0x0 ]]
    [[ $(read_gfx_observation "$shadow.tableLinks") == 3 && $(read_gfx_observation "$shadow.tableLinks.2.level") == 1 ]]
    [[ $(read_gfx_observation "$shadow.tableLinks.2.offset") == 16 && $(read_gfx_observation "$shadow.tableLinks.2.childPage") == -1 ]]
    [[ $(read_gfx_observation "$shadow.tableLinks.2.source") == ${uat_idle_sources[$slot]} ]]
    [[ $(read_gfx_observation "$shadow.tableLinks.2.before") == $((0x800280403)) && $(read_gfx_observation "$shadow.tableLinks.2.after") == 0 ]]
    [[ $(read_gfx_observation "$shadow.sharedRegionLinked") == false && $(read_gfx_observation "$shadow.updates") == 277 ]]
    [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 12 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 11 ]]
    [[ $(read_gfx_observation "$uat.pplHandoff.magicMatched") == true && $(read_gfx_observation "$uat.pplHandoff.sleeping") == 1 ]]
    [[ $(read_gfx_observation "$uat.pplHandoff.dekkerHostFlag") == 0 && $(read_gfx_observation "$uat.pplHandoff.dekkerIOPFlag") == 0 && $(read_gfx_observation "$uat.pplHandoff.dekkerTurn") == 0 ]]
    [[ $(read_gfx_observation "$uat.sharedDataChangedPages") == 0 && $(read_gfx_observation "$uat.gptbatNonzeroBytes") == 0 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 18 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-uat-idle verified IOP_PWR_STATE(0x201) -> IOP_PWR_ACK(0x201), live GL1 command 2 (__rtk_mmu_uat_idle), L1[2] unlink, PplB.sleeping=1, and dead-loop WFI in both members"

agx_ready_pcs=(0xffffff800002ce20 0xffffff8000035598)
agx_ready_offsets=(183840 218520)
agx_ready_l1=(0x80007c008 0x800088008)
agx_ready_l2=(0x800088400 0x800094400)
agx_ready_l3=(0x80008c2c0 0x8000982c0)
result=$(run_h26_gfx gfx-agx-ready "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    shadow=$index.gfxGuard.shadow
    mmio=$index.gfxGuard.mmioAccess
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == memoryRead && $(read_gfx_observation "$index.syndrome") == 0x93cb8006 ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x206140120 && $(read_gfx_observation "$index.pcOffset") == ${agx_ready_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.io") == 77 && $(read_gfx_observation "$index.gfxCPUIO") == 2 && $(read_gfx_observation "$index.gfxFenderIO") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxFenderIO.0.offset") == 28 && $(read_gfx_observation "$index.gfxFenderIO.0.write") == false && $(read_gfx_observation "$index.gfxFenderIO.0.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 17 && $(read_gfx_observation "$index.counterReads") == 17 ]]
    [[ $(read_gfx_observation "$uat.fwStatus.bannerPrinted") == 1 && $(read_gfx_observation "$uat.fwStatus.initStarted") == 1 ]]
    [[ $(read_gfx_observation "$uat.fwStatus.initComplete") == 1 && $(read_gfx_observation "$uat.fwStatus.halted") == 0 ]]
    [[ $(read_gfx_observation "$uat.sharedDataChangedPages") == 2 && $(read_gfx_observation "$uat.gptbatNonzeroBytes") == 0 ]]
    [[ $(read_gfx_observation "$mmio.pc") == ${agx_ready_pcs[$slot]} && $(read_gfx_observation "$mmio.pcOffset") == ${agx_ready_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$mmio.syndrome") == 0x93cb8006 && $(read_gfx_observation "$mmio.virtualAddress") == 0xffffff9100160120 && $(read_gfx_observation "$mmio.physicalAddress") == 0x206140120 ]]
    [[ $(read_gfx_observation "$mmio.write") == false && $(read_gfx_observation "$mmio.width") == 8 && $(read_gfx_observation "$mmio.register") == 11 && $(read_gfx_observation "$mmio.instructionWord") == 0xf940014b ]]
    [[ $(read_gfx_observation "$mmio.attrIndex") == 1 && $(read_gfx_observation "$mmio.leafDescriptor") == 0x60000206140447 && $(read_gfx_observation "$mmio.el1ShadowLeaf") == 0x60000206140c07 ]]
    [[ $(read_gfx_observation "$mmio.walk.path.0.entry") == ${agx_ready_l1[$slot]} && $(read_gfx_observation "$mmio.walk.path.1.entry") == ${agx_ready_l2[$slot]} && $(read_gfx_observation "$mmio.walk.path.2.entry") == ${agx_ready_l3[$slot]} ]]
    [[ $(read_gfx_observation "$shadow.sharedRegionLinked") == true && $(read_gfx_observation "$shadow.updates") == 277 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-ready completed GFenderCfg +0x1c read, fwStatus.initComplete=1, 5 AGX worker spawns, and reached 64-bit CpAd +0x140120 (0x206140120) in both members"

agx_power_pcs=(0xffffff8000035124 0xffffff800003d89c)
agx_power_offsets=(217380 252060)
result=$(run_h26_gfx gfx-agx-power "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    fault=$index.gfxGuard.el1Fault
    shadow=$index.gfxGuard.shadow
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == guestSynchronous && $(read_gfx_observation "$index.pc") == 0xffffff8000002000 && $(read_gfx_observation "$index.pcOffset") == 8192 ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.io") == 77 && $(read_gfx_observation "$index.gfxFenderIO") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 18 ]]
    [[ $(read_gfx_observation "$index.gfxCPUIO.2.offset") == 1311008 && $(read_gfx_observation "$index.gfxCPUIO.2.write") == false && $(read_gfx_observation "$index.gfxCPUIO.2.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxCPUIO.3.offset") == 1311008 && $(read_gfx_observation "$index.gfxCPUIO.3.write") == true && $(read_gfx_observation "$index.gfxCPUIO.3.value") == 0 ]]
    [[ $(read_gfx_observation "$uat.fwStatus.bannerPrinted") == 1 && $(read_gfx_observation "$uat.fwStatus.initStarted") == 1 && $(read_gfx_observation "$uat.fwStatus.initComplete") == 1 && $(read_gfx_observation "$uat.fwStatus.halted") == 0 ]]
    [[ $(read_gfx_observation "$uat.sharedDataChangedPages") == 2 && $(read_gfx_observation "$uat.gptbatNonzeroBytes") == 0 ]]
    [[ $(read_gfx_observation "$fault.classification") == nullBaseDisabledTTBR0Write && $(read_gfx_observation "$fault.stage1Only") == true ]]
    [[ $(read_gfx_observation "$fault.faultPC") == ${agx_power_pcs[$slot]} && $(read_gfx_observation "$fault.faultPCOffset") == ${agx_power_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$fault.far") == 0x100 && $(read_gfx_observation "$fault.esr") == 0x96000044 && $(read_gfx_observation "$fault.write") == true ]]
    [[ $(read_gfx_observation "$fault.access.word") == 0xb901016c && $(read_gfx_observation "$fault.access.write") == true && $(read_gfx_observation "$fault.access.width") == 4 ]]
    [[ $(read_gfx_observation "$fault.access.baseRegister") == 11 && $(read_gfx_observation "$fault.access.targetRegister") == 12 && $(read_gfx_observation "$fault.access.baseValue") == 0x0 && $(read_gfx_observation "$fault.access.offset") == 256 && $(read_gfx_observation "$fault.access.matchesFAR") == true ]]
    [[ $(read_gfx_observation "$shadow.sharedRegionLinked") == true && $(read_gfx_observation "$shadow.updates") == 277 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-power completed 64-bit CpAd +0x140120 RMW, woke agx_power worker, and reached unmapped GCPMS +0x100 (FAR=0x100) in both members"

result=$(run_h26_gfx gfx-agx-idle "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    shadow=$index.gfxGuard.shadow
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == false ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.io") == 77 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    [[ $(read_gfx_observation "$index.gfxFenderIO.0.offset") == $((0xd0401c)) && $(read_gfx_observation "$index.gfxFenderIO.0.write") == false && $(read_gfx_observation "$index.gfxFenderIO.0.value") == 0 ]]
    for ((i = 0; i < 16; i++)); do
        fidx=$((1 + i))
        (( $(read_gfx_observation "$index.gfxFenderIO.$fidx.offset") == 0xd10100 + 4 * i ))
        [[ $(read_gfx_observation "$index.gfxFenderIO.$fidx.write") == true && $(read_gfx_observation "$index.gfxFenderIO.$fidx.value") == 0 ]]
    done
    [[ $(read_gfx_observation "$index.gfxFenderIO.17.offset") == $((0xd01780)) && $(read_gfx_observation "$index.gfxFenderIO.17.write") == true && $(read_gfx_observation "$index.gfxFenderIO.17.value") == $((0x8c21)) ]]
    [[ $(read_gfx_observation "$index.gfxFenderIO.18.offset") == $((0xd61070)) && $(read_gfx_observation "$index.gfxFenderIO.18.write") == false && $(read_gfx_observation "$index.gfxFenderIO.18.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxFenderIO.19.offset") == $((0xd61070)) && $(read_gfx_observation "$index.gfxFenderIO.19.write") == true && $(read_gfx_observation "$index.gfxFenderIO.19.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 24 && $(read_gfx_observation "$index.counterReads") == 17 ]]
    [[ $(read_gfx_observation "$uat.fenderVA") == 0xffffffa001004000 && $(read_gfx_observation "$uat.fenderPhysical") == 0x204d04000 ]]
    [[ $(read_gfx_observation "$uat.fwStatus.bannerPrinted") == 1 && $(read_gfx_observation "$uat.fwStatus.initStarted") == 1 && $(read_gfx_observation "$uat.fwStatus.initComplete") == 1 && $(read_gfx_observation "$uat.fwStatus.halted") == 0 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 3 && $(read_gfx_observation "$uat.gptbatNonzeroBytes") == 0 ]]
    ! print -r -- "$result" | plutil -extract "$uat.fwctrlReadPointer" raw -o - - >/dev/null 2>&1
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$shadow.sharedRegionLinked") == true && $(read_gfx_observation "$shadow.updates") == 277 ]]
    [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 12 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 11 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-idle completed all 4 grounded Fender sub-regions (20 accesses), agx_power case 0/4 (gpuPowerState=4), and converged all 6 AGX threads to idle WFI in both members"

gfx_fwctrl_doorbell=0x0085000000000000
fwctrl_req_offsets=(396256 445408)
for probe in gfx-agx-fwctrl gfx-agx-fwctrl-inactive; do
    result=$(run_h26_gfx "$probe" "$inputs")
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    if [[ $probe == gfx-agx-fwctrl ]]; then
        expected_ctx=64
        expected_rc=0x0
    else
        expected_ctx=1
        expected_rc=0x2
    fi
    for index in 0 1; do
        slot=$((index + 1))
        shadow=$index.gfxGuard.shadow
        uat=$index.gfxUAT
        cmd=$index.gfxGuard.uatCommands.0
        [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
        [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
        [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
        [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
        [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
        (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_fwctrl_doorbell ))
        [[ $(read_gfx_observation "$index.io") == 79 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
        [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 25 && $(read_gfx_observation "$index.counterReads") == 18 ]]
        [[ $(read_gfx_observation "$index.gfxGuard.uatCommands") == 1 ]]
        [[ $(read_gfx_observation "$cmd.callOffset") == 2708 && $(read_gfx_observation "$cmd.returnedTo") == 2712 ]]
        [[ $(read_gfx_observation "$cmd.requestOffset") == ${fwctrl_req_offsets[$slot]} && $(read_gfx_observation "$cmd.command") == 33 ]]
        [[ $(read_gfx_observation "$cmd.contextID") == $expected_ctx && $(read_gfx_observation "$cmd.result") == $expected_rc ]]
        [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.fwctrlReadPointer") == 1 && $(read_gfx_observation "$uat.fwctrlWritePointer") == 1 ]]
        [[ $(read_gfx_observation "$uat.flushSlotContext") == $expected_ctx && $(read_gfx_observation "$uat.flushSlotState") == 2 ]]
        [[ $(read_gfx_observation "$uat.pplHandoff.magicMatched") == true && $(read_gfx_observation "$uat.pplHandoff.dekkerHostFlag") == 0 && $(read_gfx_observation "$uat.pplHandoff.dekkerIOPFlag") == 0 && $(read_gfx_observation "$uat.pplHandoff.dekkerTurn") == 0 ]]
        [[ $(read_gfx_observation "$uat.sharedDataChangedPages") == 4 && $(read_gfx_observation "$uat.gptbatNonzeroBytes") == 0 ]]
        ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
        [[ $(read_gfx_observation "$shadow.sharedRegionLinked") == true && $(read_gfx_observation "$shadow.updates") == 277 ]]
        [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 12 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 11 ]]
        [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
    done
    print "$probe verified ep 0x21 doorbell 0x85 -> fwctrl -> live GL1 command 0x21 (ctx=$expected_ctx, W0=$expected_rc, slot 1->2, rptr 0->1) in both members"
done

result=$(run_h26_gfx gfx-agx-fwctrl-bad-slot "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    shadow=$index.gfxGuard.shadow
    uat=$index.gfxUAT
    cmd=$index.gfxGuard.uatCommands.0
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.accessIPA") == 0x206401010 ]]
    [[ $(read_gfx_observation "$index.pcOffset") == ${agx_abort_pcs[$slot]} && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.pendingIO.offset") == 4112 && $(read_gfx_observation "$index.pendingIO.width") == 4 && $(read_gfx_observation "$index.pendingIO.store") == 4294967295 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_fwctrl_doorbell ))
    [[ $(read_gfx_observation "$index.toAP") == 1 && $(read_gfx_observation "$index.toAP.0.endpoint") == 1 ]]
    (( $(read_gfx_observation "$index.toAP.0.data") == gfx_crashlog_reports[slot] ))
    [[ $(read_gfx_observation "$index.io") == 86 && $(read_gfx_observation "$index.gfxCPUIO") == 11 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 24 && $(read_gfx_observation "$index.gfxGuard.uatCommands") == 1 ]]
    [[ $(read_gfx_observation "$cmd.callOffset") == 2708 && $(read_gfx_observation "$cmd.returnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$cmd.requestOffset") == ${fwctrl_req_offsets[$slot]} && $(read_gfx_observation "$cmd.command") == 33 ]]
    [[ $(read_gfx_observation "$cmd.contextID") == 64 && $(read_gfx_observation "$cmd.result") == 0x80030002 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.fwctrlReadPointer") == 0 && $(read_gfx_observation "$uat.fwctrlWritePointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.flushSlotContext") == 64 && $(read_gfx_observation "$uat.flushSlotState") == 0 ]]
    [[ $(read_gfx_observation "$uat.sharedDataChangedPages") == 3 && $(read_gfx_observation "$uat.gptbatNonzeroBytes") == 0 ]]
    [[ $(read_gfx_observation "$index.crash.version") == 771 && $(read_gfx_observation "$index.crash.flags") == 2080 ]]
    [[ $(read_gfx_observation "$index.crash.offset") == ${agx_crash_offsets[$slot]} && $(read_gfx_observation "$index.crash.size") == 1952 ]]
    [[ $(read_gfx_observation "$index.crash.messageID") == 1 && $(read_gfx_observation "$index.crash.message") == "UAT bad flush: 64 0" ]]
    [[ $(read_gfx_observation "$index.crash.stacks.0.task") == 2 ]]
    [[ $(read_gfx_observation "$shadow.sharedRegionLinked") == true && $(read_gfx_observation "$shadow.updates") == 277 ]]
    [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 12 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 11 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-fwctrl-bad-slot verified negative control: GL1 command 0x21 returned 0x80030002, EL1 aborted with 'UAT bad flush: 64 0', and fwctrl.rptr stayed 0 in both members"

result=$(run_h26_gfx gfx-agx-quiesce "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    shadow=$index.gfxGuard.shadow
    uat=$index.gfxUAT
    cmd=$index.gfxGuard.uatCommands.0
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pc") == 0xffffff8000002994 && $(read_gfx_observation "$index.pcOffset") == 10644 ]]
    [[ $(read_gfx_observation "$index.mmu") == true && $(read_gfx_observation "$index.power") == quiesced ]]
    [[ $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${uat_idle_links[$slot]} ]]
    ! print -r -- "$result" | plutil -extract "$index.coldResets" raw -o - - >/dev/null 2>&1
    ! print -r -- "$result" | plutil -extract "$index.gfxGuard.resumeConfigCall" raw -o - - >/dev/null 2>&1
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.io") == 95 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 25 && $(read_gfx_observation "$index.counterReads") == 20 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 7 && $(read_gfx_observation "$index.receivedByIOP") == 10 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_quiesce_req ))
    (( $(read_gfx_observation "$index.receivedByAP.6.data") == gfx_quiesce_ack ))
    [[ $(read_gfx_observation "$index.gfxGuard.uatCommands") == 1 ]]
    [[ $(read_gfx_observation "$cmd.callOffset") == 2708 && $(read_gfx_observation "$cmd.returnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$cmd.command") == 2 && $(read_gfx_observation "$cmd.requestOffset") == ${uat_idle_req_offsets[$slot]} && $(read_gfx_observation "$cmd.result") == 0x0 ]]
    [[ $(read_gfx_observation "$shadow.tableLinks") == 3 && $(read_gfx_observation "$shadow.tableLinks.2.childPage") == -1 ]]
    [[ $(read_gfx_observation "$shadow.tableLinks.2.source") == ${uat_idle_sources[$slot]} && $(read_gfx_observation "$shadow.tableLinks.2.after") == 0 ]]
    [[ $(read_gfx_observation "$shadow.sharedRegionLinked") == false && $(read_gfx_observation "$shadow.updates") == 277 ]]
    [[ $(read_gfx_observation "$uat.pplHandoff.magicMatched") == true && $(read_gfx_observation "$uat.pplHandoff.sleeping") == 1 ]]
    [[ $(read_gfx_observation "$uat.fwStatus.initComplete") == 1 && $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 3 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-quiesce verified full AGX init -> IOP_PWR_STATE(0x201) -> GL1 command 2 (__rtk_mmu_uat_idle) -> dead-loop WFI in both members"

uat_wake_sources=(296532 345684)
uat_wake_req_offsets=(943712 992864)
result=$(run_h26_gfx gfx-uat-wake "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    shadow=$index.gfxGuard.shadow
    uat=$index.gfxUAT
    cmd0=$index.gfxGuard.uatCommands.0
    cmd1=$index.gfxGuard.uatCommands.1
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.mmu") == true && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 && $(read_gfx_observation "$index.coldResets") == 1 ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == false ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.io") == 144 && $(read_gfx_observation "$index.gfxCPUIO") == 6 && $(read_gfx_observation "$index.gfxFenderIO") == 22 ]]
    [[ $(read_gfx_observation "$index.gfxFenderIO.20.offset") == $((0xd06040)) && $(read_gfx_observation "$index.gfxFenderIO.20.write") == false && $(read_gfx_observation "$index.gfxFenderIO.20.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxFenderIO.21.offset") == $((0xd06040)) && $(read_gfx_observation "$index.gfxFenderIO.21.write") == true && $(read_gfx_observation "$index.gfxFenderIO.21.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 32 && $(read_gfx_observation "$index.counterReads") == 30 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.resumeConfigCall") == 6700 && $(read_gfx_observation "$index.gfxGuard.resumeConfigReturnedTo") == 6704 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 11 && $(read_gfx_observation "$index.receivedByIOP") == 15 ]]
    (( $(read_gfx_observation "$index.receivedByAP.7.data") == gfx_hello ))
    (( $(read_gfx_observation "$index.receivedByAP.8.data") == gfx_epmap0 ))
    (( $(read_gfx_observation "$index.receivedByAP.9.data") == gfx_epmap1 ))
    (( $(read_gfx_observation "$index.receivedByAP.10.data") == gfx_iop_pwr_ack ))
    [[ $(read_gfx_observation "$index.gfxGuard.uatCommands") == 2 ]]
    [[ $(read_gfx_observation "$cmd0.command") == 2 && $(read_gfx_observation "$cmd0.requestOffset") == ${uat_idle_req_offsets[$slot]} && $(read_gfx_observation "$cmd0.result") == 0x0 ]]
    [[ $(read_gfx_observation "$cmd1.callOffset") == 2708 && $(read_gfx_observation "$cmd1.returnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$cmd1.command") == 3 && $(read_gfx_observation "$cmd1.requestOffset") == ${uat_wake_req_offsets[$slot]} && $(read_gfx_observation "$cmd1.result") == 0x0 ]]
    [[ $(read_gfx_observation "$shadow.tableLinks") == 4 && $(read_gfx_observation "$shadow.tableLinks.3.level") == 1 ]]
    [[ $(read_gfx_observation "$shadow.tableLinks.3.offset") == 16 && $(read_gfx_observation "$shadow.tableLinks.3.childPage") == -2 ]]
    [[ $(read_gfx_observation "$shadow.tableLinks.3.source") == ${uat_wake_sources[$slot]} ]]
    [[ $(read_gfx_observation "$shadow.tableLinks.3.before") == 0 && $(read_gfx_observation "$shadow.tableLinks.3.after") == $((0x800280403)) ]]
    [[ $(read_gfx_observation "$shadow.sharedRegionLinked") == true && $(read_gfx_observation "$shadow.updates") == 277 ]]
    [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 12 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 11 ]]
    [[ $(read_gfx_observation "$uat.pplHandoff.magicMatched") == true && $(read_gfx_observation "$uat.pplHandoff.sleeping") == 0 ]]
    [[ $(read_gfx_observation "$uat.pplHandoff.dekkerHostFlag") == 0 && $(read_gfx_observation "$uat.pplHandoff.dekkerIOPFlag") == 0 && $(read_gfx_observation "$uat.pplHandoff.dekkerTurn") == 0 ]]
    [[ $(read_gfx_observation "$uat.fwStatus.initComplete") == 1 && $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 3 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-uat-wake verified cold-reset resume, 0x1a2c GENTER #1, live GL1 command 3 (__rtk_mmu_uat_wake), L1[2] relink, PplB.sleeping=0, GFenderCfg +0x2040 RMW, and post-wake RTKit online WFI in both members"

result=$(run_h26_gfx gfx-uat-wake-fwctrl "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    shadow=$index.gfxGuard.shadow
    uat=$index.gfxUAT
    cmd2=$index.gfxGuard.uatCommands.2
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.mmu") == true && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 && $(read_gfx_observation "$index.coldResets") == 1 ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.io") == 146 && $(read_gfx_observation "$index.gfxCPUIO") == 6 && $(read_gfx_observation "$index.gfxFenderIO") == 22 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 33 && $(read_gfx_observation "$index.counterReads") == 31 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.resumeConfigCall") == 6700 && $(read_gfx_observation "$index.gfxGuard.resumeConfigReturnedTo") == 6704 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 16 && $(read_gfx_observation "$index.receivedByIOP.15.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.15.data") == gfx_fwctrl_doorbell ))
    [[ $(read_gfx_observation "$index.gfxGuard.uatCommands") == 3 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.uatCommands.0.command") == 2 && $(read_gfx_observation "$index.gfxGuard.uatCommands.0.result") == 0x0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.uatCommands.1.command") == 3 && $(read_gfx_observation "$index.gfxGuard.uatCommands.1.result") == 0x0 ]]
    [[ $(read_gfx_observation "$cmd2.callOffset") == 2708 && $(read_gfx_observation "$cmd2.returnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$cmd2.requestOffset") == ${fwctrl_req_offsets[$slot]} && $(read_gfx_observation "$cmd2.command") == 33 ]]
    [[ $(read_gfx_observation "$cmd2.contextID") == 64 && $(read_gfx_observation "$cmd2.result") == 0x0 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.fwctrlReadPointer") == 1 && $(read_gfx_observation "$uat.fwctrlWritePointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.flushSlotContext") == 64 && $(read_gfx_observation "$uat.flushSlotState") == 2 ]]
    [[ $(read_gfx_observation "$uat.pplHandoff.magicMatched") == true && $(read_gfx_observation "$uat.pplHandoff.sleeping") == 0 ]]
    [[ $(read_gfx_observation "$uat.sharedDataChangedPages") == 4 && $(read_gfx_observation "$uat.gptbatNonzeroBytes") == 0 ]]
    [[ $(read_gfx_observation "$shadow.tableLinks") == 4 && $(read_gfx_observation "$shadow.sharedRegionLinked") == true && $(read_gfx_observation "$shadow.updates") == 277 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-uat-wake-fwctrl verified all five reachable GL1 commands (1, 0x10, 2, 3, 0x21) and both GENTER #1 sites (0x0a94, 0x1a2c) in one continuous run in both members"

result=$(run_h26_gfx gfx-uat-wake-bad-reset "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    shadow=$index.gfxGuard.shadow
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == unexpectedReset && $(read_gfx_observation "$index.pc") == 0x8000009c8 && $(read_gfx_observation "$index.pcOffset") == 2504 ]]
    [[ $(read_gfx_observation "$index.mmu") == false && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 && $(read_gfx_observation "$index.coldResets") == 2 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.resumeConfigCall") == 6700 && $(read_gfx_observation "$index.gfxGuard.resumeConfigReturnedTo") == 6704 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.uatCommands") == 2 && $(read_gfx_observation "$shadow.tableLinks") == 4 && $(read_gfx_observation "$shadow.sharedRegionLinked") == true ]]
    [[ $(read_gfx_observation "$uat.pplHandoff.sleeping") == 0 && $(read_gfx_observation "$uat.gpuPowerState") == 4 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-uat-wake-bad-reset verified negative control: post-wake unexpected cold reset with _arm_resume_flag=0xbaadf1ac trapped at __rtk_unexpected_reset (0x8000009c8) in both members"

gfx_ta_doorbell=0x0083000000000000
gfx_devctrl_doorbell=0x0084000000000000
gfx_early_wake_doorbell=0x0087000000000000
gfx_bad_doorbell=0x0088000000000000
gfx_agx_host_notify=0x0042000000000000
gfx_mmu_flush_cmd=0x00000011000b0000

result=$(run_h26_gfx gfx-agx-doorbell-bad "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.accessIPA") == 0x206401010 ]]
    [[ $(read_gfx_observation "$index.pcOffset") == ${agx_abort_pcs[$slot]} && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_bad_doorbell ))
    [[ $(read_gfx_observation "$index.toAP") == 1 && $(read_gfx_observation "$index.toAP.0.endpoint") == 1 ]]
    (( $(read_gfx_observation "$index.toAP.0.data") == gfx_crashlog_reports[slot] ))
    [[ $(read_gfx_observation "$index.io") == 85 && $(read_gfx_observation "$index.gfxCPUIO") == 11 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 24 && $(read_gfx_observation "$index.counterReads") == 20 ]]
    [[ $(read_gfx_observation "$index.crash.version") == 771 && $(read_gfx_observation "$index.crash.flags") == 2080 ]]
    [[ $(read_gfx_observation "$index.crash.offset") == ${agx_crash_offsets[$slot]} && $(read_gfx_observation "$index.crash.size") == 2032 ]]
    [[ $(read_gfx_observation "$index.crash.messageID") == 1 && $(read_gfx_observation "$index.crash.message") == "Msg of type 8 received, which can't be handled!" ]]
    [[ $(read_gfx_observation "$index.crash.stacks.0.task") == 1 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 3 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-doorbell-bad verified negative control: ep 0x21 doorbell type 8 aborted cleanly in both members"

result=$(run_h26_gfx gfx-agx-devctrl-event "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_devctrl_doorbell ))
    [[ $(read_gfx_observation "$index.receivedByAP") == 7 && $(read_gfx_observation "$index.receivedByAP.6.endpoint") == 32 ]]
    (( $(read_gfx_observation "$index.receivedByAP.6.data") == gfx_agx_host_notify ))
    [[ $(read_gfx_observation "$index.io") == 79 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 25 && $(read_gfx_observation "$index.counterReads") == 19 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 6 ]]
    [[ $(read_gfx_observation "$uat.deviceControlReadPointer") == 1 && $(read_gfx_observation "$uat.deviceControlCachedWritePointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.deviceControlWritePointer") == 1 && $(read_gfx_observation "$uat.deviceControlProcessedCount") == 1 ]]
    [[ $(read_gfx_observation "$uat.eventRingReadPointer") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.eventType") == 12 && $(read_gfx_observation "$uat.eventPayload") == 0x4831315441470001 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-devctrl-event verified ep 0x21 0x84 -> DeviceControl cmd 0x29 -> Event RX (0x0c) -> real firmware-initiated ep 0x20 0x0042 AP notification in both members"

result=$(run_h26_gfx gfx-agx-devctrl-bad-cmd "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.accessIPA") == 0x206401010 ]]
    [[ $(read_gfx_observation "$index.pcOffset") == ${agx_abort_pcs[$slot]} && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_devctrl_doorbell ))
    [[ $(read_gfx_observation "$index.toAP") == 1 && $(read_gfx_observation "$index.toAP.0.endpoint") == 1 ]]
    (( $(read_gfx_observation "$index.toAP.0.data") == gfx_crashlog_reports[slot] ))
    [[ $(read_gfx_observation "$index.io") == 86 && $(read_gfx_observation "$index.gfxCPUIO") == 11 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 24 && $(read_gfx_observation "$index.counterReads") == 20 ]]
    [[ $(read_gfx_observation "$index.crash.version") == 771 && $(read_gfx_observation "$index.crash.flags") == 2080 ]]
    [[ $(read_gfx_observation "$index.crash.offset") == ${agx_crash_offsets[$slot]} && $(read_gfx_observation "$index.crash.size") == 2016 ]]
    [[ $(read_gfx_observation "$index.crash.messageID") == 1 && $(read_gfx_observation "$index.crash.message") == "AGFAcceleratorDrainDeviceControlRing: !!! Fatal Error: Unsupported command type ExternalCSRequest" ]]
    [[ $(read_gfx_observation "$index.crash.stacks.0.task") == 2 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 4 ]]
    [[ $(read_gfx_observation "$uat.deviceControlReadPointer") == 0 && $(read_gfx_observation "$uat.deviceControlCachedWritePointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.deviceControlWritePointer") == 1 && $(read_gfx_observation "$uat.deviceControlProcessedCount") == 0 ]]
    [[ $(read_gfx_observation "$uat.eventRingReadPointer") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 0 ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-devctrl-bad-cmd verified negative control: DeviceControl cmd 0x2c aborted cleanly without advancing rptr or Event RX in both members"

result=$(run_h26_gfx gfx-agx-gpu-mmu-trap "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    uat=$index.gfxUAT
    mmio=$index.gfxGuard.mmioAccess
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.syndrome") == 0x93c88046 ]]
    [[ $(read_gfx_observation "$index.pc") == 0xffffff8000003b3c && $(read_gfx_observation "$index.pcOffset") == 15164 ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x204018030 && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_devctrl_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 79 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 24 && $(read_gfx_observation "$index.counterReads") == 18 ]]
    [[ $(read_gfx_observation "$mmio.pc") == 0xffffff8000003b3c && $(read_gfx_observation "$mmio.pcOffset") == 15164 ]]
    [[ $(read_gfx_observation "$mmio.virtualAddress") == 0xffffffa001038030 && $(read_gfx_observation "$mmio.physicalAddress") == 0x204018030 ]]
    [[ $(read_gfx_observation "$mmio.write") == true && $(read_gfx_observation "$mmio.width") == 8 && $(read_gfx_observation "$mmio.register") == 8 && $(read_gfx_observation "$mmio.instructionWord") == 0xf9000148 ]]
    [[ $(read_gfx_observation "$mmio.attrIndex") == 1 && $(read_gfx_observation "$mmio.leafDescriptor") == 0x60000204018447 && $(read_gfx_observation "$mmio.el1ShadowLeaf") == 0x60000204018c07 ]]
    [[ $(read_gfx_observation "$mmio.walk.path.2.entry") == 0x800286070 && $(read_gfx_observation "$mmio.walk.path.2.descriptor") == 0x60000204018447 ]]
    [[ $(read_gfx_observation "$uat.sgxCoreVA") == 0xffffffa001020000 && $(read_gfx_observation "$uat.sgxCorePhysical") == 0x204000000 ]]
    [[ $(read_gfx_observation "$uat.deviceControlReadPointer") == 0 && $(read_gfx_observation "$uat.deviceControlCachedWritePointer") == 1 && $(read_gfx_observation "$uat.deviceControlProcessedCount") == 0 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-gpu-mmu-trap verified negative control: DeviceControl cmd 0x33 trapped cleanly at unmodeled SGX Core +0x18030 (0x204018030, 64-bit W) in both members"

result=$(run_h26_gfx gfx-agx-gpu-mmu-flush "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_devctrl_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 79 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO") == 2 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.0.offset") == $((0x18030)) && $(read_gfx_observation "$index.gfxSGXIO.0.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.0.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.0.value") == gfx_mmu_flush_cmd ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.1.offset") == $((0x18038)) && $(read_gfx_observation "$index.gfxSGXIO.1.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.1.write") == false && $(read_gfx_observation "$index.gfxSGXIO.1.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 25 && $(read_gfx_observation "$index.counterReads") == 18 ]]
    [[ $(read_gfx_observation "$uat.sgxCoreVA") == 0xffffffa001020000 && $(read_gfx_observation "$uat.sgxCorePhysical") == 0x204000000 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 5 ]]
    [[ $(read_gfx_observation "$uat.deviceControlReadPointer") == 1 && $(read_gfx_observation "$uat.deviceControlCachedWritePointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.deviceControlWritePointer") == 1 && $(read_gfx_observation "$uat.deviceControlProcessedCount") == 1 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-gpu-mmu-flush verified isolated SGX Core .mmuFlush model (64-bit W +0x18030 = 0x11000b0000, R +0x18038 = 0) and clean WFI in both members"

result=$(run_h26_gfx gfx-agx-submit-ta-trap "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    uat=$index.gfxUAT
    mmio=$index.gfxGuard.mmioAccess
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.syndrome") == 0x93ca8046 ]]
    [[ $(read_gfx_observation "$index.pc") == 0xffffff8000009204 && $(read_gfx_observation "$index.pcOffset") == 37380 ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x204017608 && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_ta_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 79 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 27 && $(read_gfx_observation "$index.counterReads") == 18 ]]
    [[ $(read_gfx_observation "$mmio.pc") == 0xffffff8000009204 && $(read_gfx_observation "$mmio.pcOffset") == 37380 ]]
    [[ $(read_gfx_observation "$mmio.virtualAddress") == 0xffffffa001037608 && $(read_gfx_observation "$mmio.physicalAddress") == 0x204017608 ]]
    [[ $(read_gfx_observation "$mmio.write") == true && $(read_gfx_observation "$mmio.width") == 8 && $(read_gfx_observation "$mmio.register") == 10 && $(read_gfx_observation "$mmio.instructionWord") == 0xf900012a ]]
    [[ $(read_gfx_observation "$mmio.attrIndex") == 1 && $(read_gfx_observation "$mmio.leafDescriptor") == 0x60000204014447 && $(read_gfx_observation "$mmio.el1ShadowLeaf") == 0x60000204014c07 ]]
    [[ $(read_gfx_observation "$mmio.walk.path.2.entry") == 0x800286068 && $(read_gfx_observation "$mmio.walk.path.2.descriptor") == 0x60000204014447 ]]
    [[ $(read_gfx_observation "$uat.sgxCoreVA") == 0xffffffa001020000 && $(read_gfx_observation "$uat.sgxCorePhysical") == 0x204000000 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 5 ]]
    [[ $(read_gfx_observation "$uat.taRingReadPointer") == 0 && $(read_gfx_observation "$uat.taRingCachedWritePointer") == 0 && $(read_gfx_observation "$uat.taRingWritePointer") == 1 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-submit-ta-trap verified ep 0x21 0x83 work submission -> agx_power -> AGFAPowerHandlePowerUp -> AGFACREInit 64-bit W SGX Core +0x17608 (0x204017608) in both members"

result=$(run_h26_gfx gfx-agx-early-wake-gated "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == false ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_early_wake_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 79 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 25 && $(read_gfx_observation "$index.counterReads") == 18 ]]
    [[ $(read_gfx_observation "$uat.sgxCoreVA") == 0xffffffa001020000 && $(read_gfx_observation "$uat.sgxCorePhysical") == 0x204000000 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 3 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-early-wake-gated verified negative control: ep 0x21 0x87 without cmd 0x0a stays gated at 0x348d8 and returns cleanly to WFI in both members"

result=$(run_h26_gfx gfx-agx-early-wake-trap "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    uat=$index.gfxUAT
    mmio=$index.gfxGuard.mmioAccess
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.syndrome") == 0x93ca8046 ]]
    [[ $(read_gfx_observation "$index.pc") == 0xffffff8000009204 && $(read_gfx_observation "$index.pcOffset") == 37380 ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x204017608 && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 11 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 && $(read_gfx_observation "$index.receivedByIOP.10.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_devctrl_doorbell ))
    (( $(read_gfx_observation "$index.receivedByIOP.10.data") == gfx_early_wake_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 81 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 27 && $(read_gfx_observation "$index.counterReads") == 19 ]]
    [[ $(read_gfx_observation "$mmio.pc") == 0xffffff8000009204 && $(read_gfx_observation "$mmio.pcOffset") == 37380 ]]
    [[ $(read_gfx_observation "$mmio.virtualAddress") == 0xffffffa001037608 && $(read_gfx_observation "$mmio.physicalAddress") == 0x204017608 ]]
    [[ $(read_gfx_observation "$mmio.write") == true && $(read_gfx_observation "$mmio.width") == 8 && $(read_gfx_observation "$mmio.register") == 10 && $(read_gfx_observation "$mmio.instructionWord") == 0xf900012a ]]
    [[ $(read_gfx_observation "$mmio.attrIndex") == 1 && $(read_gfx_observation "$mmio.leafDescriptor") == 0x60000204014447 && $(read_gfx_observation "$mmio.el1ShadowLeaf") == 0x60000204014c07 ]]
    [[ $(read_gfx_observation "$mmio.walk.path.2.entry") == 0x800286068 && $(read_gfx_observation "$mmio.walk.path.2.descriptor") == 0x60000204014447 ]]
    [[ $(read_gfx_observation "$uat.sgxCoreVA") == 0xffffffa001020000 && $(read_gfx_observation "$uat.sgxCorePhysical") == 0x204000000 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 6 ]]
    [[ $(read_gfx_observation "$uat.deviceControlReadPointer") == 1 && $(read_gfx_observation "$uat.deviceControlCachedWritePointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.deviceControlWritePointer") == 1 && $(read_gfx_observation "$uat.deviceControlProcessedCount") == 1 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-early-wake-trap verified two-step ep 0x21 (0x84 cmd 0x0a -> 0x87 early wake) -> agx_power -> AGFACREInit 64-bit W SGX Core +0x17608 (0x204017608) in both members"

gfx_halt_doorbell_ok=0x008604812c004b1d
gfx_halt_doorbell_bad=0x008604812c004b1e

result=$(run_h26_gfx gfx-agx-halt-bad-cookie "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == false ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_halt_doorbell_bad ))
    [[ $(read_gfx_observation "$index.io") == 79 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    ! print -r -- "$result" | plutil -extract "$index.gfxSGXIO" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 24 && $(read_gfx_observation "$index.counterReads") == 18 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 3 ]]
    [[ $(read_gfx_observation "$uat.haltCookie") == 0x4812c004b1d && $(read_gfx_observation "$uat.haltState") == 0 && $(read_gfx_observation "$uat.haltFlag") == 0 ]]
    [[ $(read_gfx_observation "$uat.haltStatusState") == 0 && $(read_gfx_observation "$uat.haltStatusRequested") == 0 && $(read_gfx_observation "$uat.haltStatusAck") == 0 && $(read_gfx_observation "$uat.haltStatusCount") == 0 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-halt-bad-cookie verified negative control: ep 0x21 0x86 with wrong 44-bit cookie was ignored cleanly without changing cookie/state in both members"

result=$(run_h26_gfx gfx-agx-halt-wait "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == hostHaltWait && $(read_gfx_observation "$index.pc") == 0xffffff80000074c8 && $(read_gfx_observation "$index.pcOffset") == 29896 ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_halt_doorbell_ok ))
    [[ $(read_gfx_observation "$index.io") == 81 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 20 ]]
    ! print -r -- "$result" | plutil -extract "$index.gfxSGXIO" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 24 && $(read_gfx_observation "$index.counterReads") == 19 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 5 ]]
    [[ $(read_gfx_observation "$uat.haltCookie") == 0x4812c004b1e && $(read_gfx_observation "$uat.haltState") == 1 && $(read_gfx_observation "$uat.haltFlag") == 1 ]]
    [[ $(read_gfx_observation "$uat.haltStatusState") == 2 && $(read_gfx_observation "$uat.haltStatusRequested") == 1 && $(read_gfx_observation "$uat.haltStatusAck") == 1 && $(read_gfx_observation "$uat.haltStatusCount") == 1 ]]
    [[ $(read_gfx_observation "$uat.observedHaltStates") == 1 && $(read_gfx_observation "$uat.observedHaltStates.0") == 1 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-halt-wait verified DBGWVR0_EL1 watchpoint capture of ep 0x21 0x86 cookie +1, haltState=1, and poll loop at 0x0074c8 without host ACK in both members"

result=$(run_h26_gfx gfx-agx-halt-recover "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 11 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 && $(read_gfx_observation "$index.receivedByIOP.10.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_halt_doorbell_ok ))
    (( $(read_gfx_observation "$index.receivedByIOP.10.data") == gfx_devctrl_doorbell ))
    [[ $(read_gfx_observation "$index.receivedByAP") == 7 && $(read_gfx_observation "$index.receivedByAP.6.endpoint") == 32 ]]
    (( $(read_gfx_observation "$index.receivedByAP.6.data") == gfx_agx_host_notify ))
    [[ $(read_gfx_observation "$index.io") == 91 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 103 ]]
    [[ $(read_gfx_observation "$index.gfxFenderIO.20.offset") == $((0xd01500)) && $(read_gfx_observation "$index.gfxFenderIO.20.write") == false && $(read_gfx_observation "$index.gfxFenderIO.20.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.0.offset") == $((0x17608)) && $(read_gfx_observation "$index.gfxSGXIO.0.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.0.write") == true && $(read_gfx_observation "$index.gfxSGXIO.0.value") == 3 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.23.offset") == $((0x1c058)) && $(read_gfx_observation "$index.gfxSGXIO.23.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.23.write") == true && $(read_gfx_observation "$index.gfxSGXIO.23.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.102.offset") == $((0x10a08)) && $(read_gfx_observation "$index.gfxSGXIO.102.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.102.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.102.value") == 0xa00020c3c ))
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 45 && $(read_gfx_observation "$index.counterReads") == 26 ]]
    [[ $(read_gfx_observation "$uat.sgxCoreVA") == 0xffffffa001020000 && $(read_gfx_observation "$uat.sgxCorePhysical") == 0x204000000 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 10 ]]
    [[ $(read_gfx_observation "$uat.haltCookie") == 0x4812c004b1e && $(read_gfx_observation "$uat.haltState") == 0 && $(read_gfx_observation "$uat.haltFlag") == 1 ]]
    [[ $(read_gfx_observation "$uat.haltStatusState") == 0 && $(read_gfx_observation "$uat.haltStatusRequested") == 0 && $(read_gfx_observation "$uat.haltStatusAck") == 1 && $(read_gfx_observation "$uat.haltStatusCount") == 1 ]]
    [[ $(read_gfx_observation "$uat.observedHaltStates") == 2 && $(read_gfx_observation "$uat.observedHaltStates.0") == 1 && $(read_gfx_observation "$uat.observedHaltStates.1") == 3 ]]
    [[ $(read_gfx_observation "$uat.deviceControlReadPointer") == 1 && $(read_gfx_observation "$uat.deviceControlCachedWritePointer") == 1 && $(read_gfx_observation "$uat.deviceControlWritePointer") == 1 && $(read_gfx_observation "$uat.deviceControlProcessedCount") == 1 ]]
    [[ $(read_gfx_observation "$uat.eventRingReadPointer") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 1 && $(read_gfx_observation "$uat.eventType") == 12 && $(read_gfx_observation "$uat.eventPayload") == 0x4831315441470001 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-halt-recover verified 4-state 0x86 Host Halt Recovery (0->1->2->3->0), AGFACREInit (103 SGX IO), ep 0x21 re-registration, and post-recovery 0x84 cmd 0x29 -> ep 0x20 0x0042 AP notification in both members"

result=$(run_h26_gfx gfx-agx-early-wake-powerup "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == false ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 11 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 && $(read_gfx_observation "$index.receivedByIOP.10.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_devctrl_doorbell ))
    (( $(read_gfx_observation "$index.receivedByIOP.10.data") == gfx_early_wake_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 85 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 102 ]]
    [[ $(read_gfx_observation "$index.gfxFenderIO.20.offset") == $((0xd01500)) && $(read_gfx_observation "$index.gfxFenderIO.20.write") == false && $(read_gfx_observation "$index.gfxFenderIO.20.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.0.offset") == $((0x17608)) && $(read_gfx_observation "$index.gfxSGXIO.0.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.0.write") == true && $(read_gfx_observation "$index.gfxSGXIO.0.value") == 3 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.23.offset") == $((0x1c058)) && $(read_gfx_observation "$index.gfxSGXIO.23.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.23.write") == true && $(read_gfx_observation "$index.gfxSGXIO.23.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.101.offset") == $((0x15200)) && $(read_gfx_observation "$index.gfxSGXIO.101.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.101.write") == true && $(read_gfx_observation "$index.gfxSGXIO.101.value") == 65536 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 28 && $(read_gfx_observation "$index.counterReads") == 19 ]]
    [[ $(read_gfx_observation "$uat.sgxCoreVA") == 0xffffffa001020000 && $(read_gfx_observation "$uat.sgxCorePhysical") == 0x204000000 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 6 ]]
    [[ $(read_gfx_observation "$uat.deviceControlReadPointer") == 1 && $(read_gfx_observation "$uat.deviceControlCachedWritePointer") == 1 && $(read_gfx_observation "$uat.deviceControlWritePointer") == 1 && $(read_gfx_observation "$uat.deviceControlProcessedCount") == 1 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-early-wake-powerup verified two-step 0x84 cmd 0x0a -> 0x87 early wake completing AGFAPowerHandlePowerUp -> AGFACREInit (102 SGX IO + DFenderMGPUCfg +0x1500) cleanly to WFI in both members"

result=$(run_h26_gfx gfx-agx-submit-ta-powerup "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_ta_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 87 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 103 ]]
    [[ $(read_gfx_observation "$index.gfxFenderIO.20.offset") == $((0xd01500)) && $(read_gfx_observation "$index.gfxFenderIO.20.write") == false && $(read_gfx_observation "$index.gfxFenderIO.20.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.0.offset") == $((0x17608)) && $(read_gfx_observation "$index.gfxSGXIO.0.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.0.write") == true && $(read_gfx_observation "$index.gfxSGXIO.0.value") == 3 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.23.offset") == $((0x1c058)) && $(read_gfx_observation "$index.gfxSGXIO.23.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.23.write") == true && $(read_gfx_observation "$index.gfxSGXIO.23.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.102.offset") == $((0x10a08)) && $(read_gfx_observation "$index.gfxSGXIO.102.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.102.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.102.value") == 0xa00020c3c ))
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 29 && $(read_gfx_observation "$index.counterReads") == 23 ]]
    [[ $(read_gfx_observation "$uat.sgxCoreVA") == 0xffffffa001020000 && $(read_gfx_observation "$uat.sgxCorePhysical") == 0x204000000 ]]
    [[ $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 7 ]]
    [[ $(read_gfx_observation "$uat.taRingReadPointer") == 1 && $(read_gfx_observation "$uat.taRingCachedWritePointer") == 1 && $(read_gfx_observation "$uat.taRingWritePointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.taChannelReadPointer") == 1 && $(read_gfx_observation "$uat.taChannelCachedWritePointer") == 1 && $(read_gfx_observation "$uat.taChannelWritePointer") == 1 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-submit-ta-powerup verified ep 0x21 0x83 TA work submission -> AGFAPowerHandlePowerUp -> AGFACREInit (103 SGX IO) -> TA prio-0 ring & channel consumption (rptr 0->1, micro-op 10) -> clean WFI in both members"

cl_trap_pcs=(0xffffff80000156dc 0xffffff80000156d8)
cl_trap_offsets=(87772 87768)
result=$(run_h26_gfx gfx-agx-submit-cl-trap "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    mmio=$index.gfxGuard.mmioAccess
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.syndrome") == 0x938c0046 ]]
    [[ $(read_gfx_observation "$index.pc") == ${cl_trap_pcs[$slot]} && $(read_gfx_observation "$index.pcOffset") == ${cl_trap_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x204010200 && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_ta_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 87 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 111 ]]
    ! print -r -- "$result" | plutil -extract "$index.gfxSGXKicks" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 29 && $(read_gfx_observation "$index.counterReads") == 23 ]]
    [[ $(read_gfx_observation "$mmio.pc") == ${cl_trap_pcs[$slot]} && $(read_gfx_observation "$mmio.pcOffset") == ${cl_trap_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$mmio.virtualAddress") == 0xffffffa001030200 && $(read_gfx_observation "$mmio.physicalAddress") == 0x204010200 ]]
    [[ $(read_gfx_observation "$mmio.write") == true && $(read_gfx_observation "$mmio.width") == 4 && $(read_gfx_observation "$mmio.register") == 12 && $(read_gfx_observation "$mmio.instructionWord") == 0xb901910c ]]
    [[ $(read_gfx_observation "$mmio.attrIndex") == 1 && $(read_gfx_observation "$mmio.leafDescriptor") == 0x60000204010447 && $(read_gfx_observation "$mmio.el1ShadowLeaf") == 0x60000204010c07 ]]
    [[ $(read_gfx_observation "$uat.dagInitFlag") == 0 && $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 8 ]]
    [[ $(read_gfx_observation "$uat.computeRingReadPointer") == 0 && $(read_gfx_observation "$uat.computeChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x0 && $(read_gfx_observation "$uat.workFWStamp32") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 0 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-submit-cl-trap verified negative control: Compute micro-op 3 on .powerUp traps at StartCompute 32-bit W SGX Core +0x10200 (0x204010200) in both members"

result=$(run_h26_gfx gfx-agx-submit-cl-wait "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_ta_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 87 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 132 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.107.offset") == $((0x100f0)) && $(read_gfx_observation "$index.gfxSGXIO.107.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.107.write") == true && $(read_gfx_observation "$index.gfxSGXIO.107.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.123.offset") == $((0x11840)) && $(read_gfx_observation "$index.gfxSGXIO.123.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.123.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.123.value") == 0x100004000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.129.offset") == $((0x10180)) && $(read_gfx_observation "$index.gfxSGXIO.129.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.129.write") == true && $(read_gfx_observation "$index.gfxSGXIO.129.value") == 1 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 1 && $(read_gfx_observation "$kicks.vdmKicks") == 0 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 0 ]]
    [[ $(read_gfx_observation "$kicks.pendingGPUIRQStatus") == 0x0 && $(read_gfx_observation "$kicks.pendingCDMCompleteMask") == 0x0 && $(read_gfx_observation "$kicks.pendingTACompleteMask") == 0x0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 31 && $(read_gfx_observation "$index.counterReads") == 23 ]]
    [[ $(read_gfx_observation "$uat.dagInitFlag") == 0 && $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 8 ]]
    [[ $(read_gfx_observation "$uat.computeRingReadPointer") == 1 && $(read_gfx_observation "$uat.computeRingCachedWritePointer") == 1 && $(read_gfx_observation "$uat.computeRingWritePointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.computeChannelReadPointer") == 1 && $(read_gfx_observation "$uat.computeChannelCachedWritePointer") == 1 && $(read_gfx_observation "$uat.computeChannelWritePointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x0 && $(read_gfx_observation "$uat.workFWStamp32") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 0 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-submit-cl-wait verified StartCompute -> CDM_CTRL_STREAM_START (+0x11840 = 0x100004000) -> CDM_KICK (+0x10180 = 1) -> WaitForIdle WFI without completion IRQ in both members"

result=$(run_h26_gfx gfx-agx-submit-cl-complete "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_ta_doorbell ))
    [[ $(read_gfx_observation "$index.receivedByAP") == 8 ]]
    [[ $(read_gfx_observation "$index.receivedByAP.6.endpoint") == 32 && $(read_gfx_observation "$index.receivedByAP.7.endpoint") == 32 ]]
    (( $(read_gfx_observation "$index.receivedByAP.6.data") == gfx_agx_host_notify ))
    (( $(read_gfx_observation "$index.receivedByAP.7.data") == gfx_agx_host_notify ))
    [[ $(read_gfx_observation "$index.io") == 89 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 161 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.123.offset") == $((0x11840)) && $(read_gfx_observation "$index.gfxSGXIO.123.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.123.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.123.value") == 0x100004000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.129.offset") == $((0x10180)) && $(read_gfx_observation "$index.gfxSGXIO.129.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.129.write") == true && $(read_gfx_observation "$index.gfxSGXIO.129.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.132.offset") == $((0x10a10)) && $(read_gfx_observation "$index.gfxSGXIO.132.write") == false && $(read_gfx_observation "$index.gfxSGXIO.132.value") == $((0x20000)) ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.133.offset") == $((0x10a18)) && $(read_gfx_observation "$index.gfxSGXIO.133.write") == true && $(read_gfx_observation "$index.gfxSGXIO.133.value") == $((0x20000)) ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.134.offset") == $((0x10ad0)) && $(read_gfx_observation "$index.gfxSGXIO.134.write") == false && $(read_gfx_observation "$index.gfxSGXIO.134.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.135.offset") == $((0x10ad8)) && $(read_gfx_observation "$index.gfxSGXIO.135.write") == true && $(read_gfx_observation "$index.gfxSGXIO.135.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.140.offset") == $((0x1a450)) && $(read_gfx_observation "$index.gfxSGXIO.140.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.140.write") == false ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.141.offset") == $((0x18030)) && $(read_gfx_observation "$index.gfxSGXIO.141.write") == true && $(read_gfx_observation "$index.gfxSGXIO.141.value") == $((0x0f0000)) ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 1 && $(read_gfx_observation "$kicks.vdmKicks") == 0 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 1 ]]
    [[ $(read_gfx_observation "$kicks.pendingGPUIRQStatus") == 0x0 && $(read_gfx_observation "$kicks.pendingCDMCompleteMask") == 0x0 && $(read_gfx_observation "$kicks.pendingTACompleteMask") == 0x0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 33 && $(read_gfx_observation "$index.counterReads") == 26 ]]
    [[ $(read_gfx_observation "$uat.dagInitFlag") == 0 && $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 9 ]]
    [[ $(read_gfx_observation "$uat.computeRingReadPointer") == 1 && $(read_gfx_observation "$uat.computeChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x100 && $(read_gfx_observation "$uat.workFWStamp32") == 256 ]]
    [[ $(read_gfx_observation "$uat.eventRingReadPointer") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 2 ]]
    [[ $(read_gfx_observation "$uat.eventType") == 10 && $(read_gfx_observation "$uat.eventPayload") == 0x483133434c000001 && $(read_gfx_observation "$uat.eventStamp64") == 0x100 ]]
    [[ $(read_gfx_observation "$uat.secondEventType") == 1 && $(read_gfx_observation "$uat.secondEventMask") == 0x1 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-submit-cl-complete verified full Compute loop: StartCompute -> CDM_KICK -> IRQ 0x10000 -> FinishCompute -> RetireStamp (stamp64=0x100, fwStamp32=0x100, Event 0x0a + Event 0x01, 2x ep 0x20 0x0042) -> clean WFI in both members"

ta_kick_trap_pcs=(0xffffff80000138e0 0xffffff80000138dc)
ta_kick_trap_offsets=(80096 80092)
result=$(run_h26_gfx gfx-agx-submit-ta-kick-trap "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    mmio=$index.gfxGuard.mmioAccess
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.syndrome") == 0x93d98046 ]]
    [[ $(read_gfx_observation "$index.pc") == ${ta_kick_trap_pcs[$slot]} && $(read_gfx_observation "$index.pcOffset") == ${ta_kick_trap_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x204001930 && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_ta_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 87 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 108 ]]
    ! print -r -- "$result" | plutil -extract "$index.gfxSGXKicks" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 29 && $(read_gfx_observation "$index.counterReads") == 23 ]]
    [[ $(read_gfx_observation "$mmio.pc") == ${ta_kick_trap_pcs[$slot]} && $(read_gfx_observation "$mmio.pcOffset") == ${ta_kick_trap_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$mmio.virtualAddress") == 0xffffffa001021930 && $(read_gfx_observation "$mmio.physicalAddress") == 0x204001930 ]]
    [[ $(read_gfx_observation "$mmio.write") == true && $(read_gfx_observation "$mmio.width") == 8 && $(read_gfx_observation "$mmio.register") == 25 && $(read_gfx_observation "$mmio.instructionWord") == 0xf8286939 ]]
    [[ $(read_gfx_observation "$mmio.attrIndex") == 1 && $(read_gfx_observation "$mmio.leafDescriptor") == 0x60000204000447 && $(read_gfx_observation "$mmio.el1ShadowLeaf") == 0x60000204000c07 ]]
    [[ $(read_gfx_observation "$uat.dagInitFlag") == 0 && $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 8 ]]
    [[ $(read_gfx_observation "$uat.taRingReadPointer") == 0 && $(read_gfx_observation "$uat.taChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x0 && $(read_gfx_observation "$uat.workFWStamp32") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 0 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-submit-ta-kick-trap verified negative control: TA micro-op 0 on .powerUp traps at scheduler TA-active 64-bit W SGX Core +0x1930 (0x204001930) in both members"

result=$(run_h26_gfx gfx-agx-submit-ta-complete "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_ta_doorbell ))
    [[ $(read_gfx_observation "$index.receivedByAP") == 8 ]]
    [[ $(read_gfx_observation "$index.receivedByAP.6.endpoint") == 32 && $(read_gfx_observation "$index.receivedByAP.7.endpoint") == 32 ]]
    (( $(read_gfx_observation "$index.receivedByAP.6.data") == gfx_agx_host_notify ))
    (( $(read_gfx_observation "$index.receivedByAP.7.data") == gfx_agx_host_notify ))
    [[ $(read_gfx_observation "$index.io") == 89 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 181 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.151.offset") == $((0x11800)) && $(read_gfx_observation "$index.gfxSGXIO.151.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.151.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.151.value") == 0x100008000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.155.offset") == $((0x16850)) && $(read_gfx_observation "$index.gfxSGXIO.155.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.155.write") == true && $(read_gfx_observation "$index.gfxSGXIO.155.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.157.offset") == $((0x10a10)) && $(read_gfx_observation "$index.gfxSGXIO.157.write") == false && $(read_gfx_observation "$index.gfxSGXIO.157.value") == 4 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.158.offset") == $((0x10a18)) && $(read_gfx_observation "$index.gfxSGXIO.158.write") == true && $(read_gfx_observation "$index.gfxSGXIO.158.value") == 4 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.159.offset") == $((0x10a40)) && $(read_gfx_observation "$index.gfxSGXIO.159.write") == false && $(read_gfx_observation "$index.gfxSGXIO.159.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.160.offset") == $((0x10a48)) && $(read_gfx_observation "$index.gfxSGXIO.160.write") == true && $(read_gfx_observation "$index.gfxSGXIO.160.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.163.offset") == $((0x168b8)) && $(read_gfx_observation "$index.gfxSGXIO.163.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.163.write") == false ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.164.offset") == $((0x16920)) && $(read_gfx_observation "$index.gfxSGXIO.164.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.164.write") == false ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.165.offset") == $((0x18030)) && $(read_gfx_observation "$index.gfxSGXIO.165.write") == true && $(read_gfx_observation "$index.gfxSGXIO.165.value") == $((0x0f0000)) ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 0 && $(read_gfx_observation "$kicks.vdmKicks") == 1 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 1 ]]
    [[ $(read_gfx_observation "$kicks.pendingGPUIRQStatus") == 0x0 && $(read_gfx_observation "$kicks.pendingCDMCompleteMask") == 0x0 && $(read_gfx_observation "$kicks.pendingTACompleteMask") == 0x0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 33 && $(read_gfx_observation "$index.counterReads") == 26 ]]
    [[ $(read_gfx_observation "$uat.dagInitFlag") == 0 && $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 9 ]]
    [[ $(read_gfx_observation "$uat.taRingReadPointer") == 1 && $(read_gfx_observation "$uat.taChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x200 && $(read_gfx_observation "$uat.workFWStamp32") == 512 ]]
    [[ $(read_gfx_observation "$uat.eventRingReadPointer") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 2 ]]
    [[ $(read_gfx_observation "$uat.eventType") == 10 && $(read_gfx_observation "$uat.eventPayload") == 0x4831335441000001 && $(read_gfx_observation "$uat.eventStamp64") == 0x200 ]]
    [[ $(read_gfx_observation "$uat.secondEventType") == 1 && $(read_gfx_observation "$uat.secondEventMask") == 0x1 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-submit-ta-complete verified full TA loop: StartTA -> VDM_KICK -> IRQ 0x10000 -> FinishTA -> RetireStamp (stamp64=0x200, fwStamp32=0x200, Event 0x0a + Event 0x01, 2x ep 0x20 0x0042) -> clean WFI in both members"

render3d_trap_pcs=(0xffffff80000138e0 0xffffff80000138dc)
render3d_trap_offsets=(80096 80092)
result=$(run_h26_gfx gfx-agx-submit-3d-trap "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    mmio=$index.gfxGuard.mmioAccess
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.syndrome") == 0x93d98046 ]]
    [[ $(read_gfx_observation "$index.pc") == ${render3d_trap_pcs[$slot]} && $(read_gfx_observation "$index.pcOffset") == ${render3d_trap_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x204001920 && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_ta_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 87 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 108 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 0 && $(read_gfx_observation "$kicks.vdmKicks") == 0 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 0 ]]
    ! print -r -- "$result" | plutil -extract "$kicks.render3DKicks" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 29 && $(read_gfx_observation "$index.counterReads") == 23 ]]
    [[ $(read_gfx_observation "$mmio.pc") == ${render3d_trap_pcs[$slot]} && $(read_gfx_observation "$mmio.pcOffset") == ${render3d_trap_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$mmio.virtualAddress") == 0xffffffa001021920 && $(read_gfx_observation "$mmio.physicalAddress") == 0x204001920 ]]
    [[ $(read_gfx_observation "$mmio.write") == true && $(read_gfx_observation "$mmio.width") == 8 && $(read_gfx_observation "$mmio.register") == 25 && $(read_gfx_observation "$mmio.instructionWord") == 0xf8286939 ]]
    [[ $(read_gfx_observation "$mmio.attrIndex") == 1 && $(read_gfx_observation "$mmio.leafDescriptor") == 0x60000204000447 && $(read_gfx_observation "$mmio.el1ShadowLeaf") == 0x60000204000c07 ]]
    [[ $(read_gfx_observation "$uat.dagInitFlag") == 0 && $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 7 ]]
    [[ $(read_gfx_observation "$uat.render3DRingReadPointer") == 0 && $(read_gfx_observation "$uat.render3DChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.render3DStamp64") == 0x0 && $(read_gfx_observation "$uat.render3DFWStamp32") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 0 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-submit-3d-trap verified negative control: 3D micro-op 1 on .submitKick traps at scheduler 3D-active 64-bit W SGX Core +0x1920 (0x204001920) in both members"

result=$(run_h26_gfx gfx-agx-submit-3d-wait "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_ta_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 87 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 183 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.107.offset") == $((0x100e0)) && $(read_gfx_observation "$index.gfxSGXIO.107.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.107.write") == true && $(read_gfx_observation "$index.gfxSGXIO.107.value") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.108.offset") == $((0x1920)) && $(read_gfx_observation "$index.gfxSGXIO.108.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.108.write") == true && $(read_gfx_observation "$index.gfxSGXIO.108.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.112.offset") == $((0x168c0)) && $(read_gfx_observation "$index.gfxSGXIO.112.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.112.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.112.value") == 0x100014000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.133.offset") == $((0x15020)) && $(read_gfx_observation "$index.gfxSGXIO.133.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.133.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.133.value") == 0x10000c000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.176.offset") == $((0x11820)) && $(read_gfx_observation "$index.gfxSGXIO.176.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.176.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.176.value") == 0x100010000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.181.offset") == $((0x10040)) && $(read_gfx_observation "$index.gfxSGXIO.181.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.181.write") == true && $(read_gfx_observation "$index.gfxSGXIO.181.value") == 1 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 0 && $(read_gfx_observation "$kicks.vdmKicks") == 0 && $(read_gfx_observation "$kicks.render3DKicks") == 1 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 0 ]]
    [[ $(read_gfx_observation "$kicks.pendingGPUIRQStatus") == 0x0 && $(read_gfx_observation "$kicks.pending3DCompleteMask") == 0x0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 31 && $(read_gfx_observation "$index.counterReads") == 23 ]]
    [[ $(read_gfx_observation "$uat.dagInitFlag") == 0 && $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 7 ]]
    [[ $(read_gfx_observation "$uat.render3DRingReadPointer") == 1 && $(read_gfx_observation "$uat.render3DRingCachedWritePointer") == 1 && $(read_gfx_observation "$uat.render3DRingWritePointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.render3DChannelReadPointer") == 1 && $(read_gfx_observation "$uat.render3DChannelCachedWritePointer") == 1 && $(read_gfx_observation "$uat.render3DChannelWritePointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.render3DStamp64") == 0x0 && $(read_gfx_observation "$uat.render3DFWStamp32") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 0 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-submit-3d-wait verified Start3D -> ISP_RGN_BASE (+0x15020) / USC_EXEC_BASE_ISP (+0x11820) / TVB (+0x168c0) -> ISP_KICK (+0x10040 = 1) -> WaitForIdle WFI without completion IRQ in both members"

result=$(run_h26_gfx gfx-agx-submit-3d-complete "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_ta_doorbell ))
    [[ $(read_gfx_observation "$index.receivedByAP") == 8 ]]
    [[ $(read_gfx_observation "$index.receivedByAP.6.endpoint") == 32 && $(read_gfx_observation "$index.receivedByAP.7.endpoint") == 32 ]]
    (( $(read_gfx_observation "$index.receivedByAP.6.data") == gfx_agx_host_notify ))
    (( $(read_gfx_observation "$index.receivedByAP.7.data") == gfx_agx_host_notify ))
    [[ $(read_gfx_observation "$index.io") == 89 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 211 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.181.offset") == $((0x10040)) && $(read_gfx_observation "$index.gfxSGXIO.181.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.181.write") == true && $(read_gfx_observation "$index.gfxSGXIO.181.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.183.offset") == $((0x10a10)) && $(read_gfx_observation "$index.gfxSGXIO.183.write") == false && $(read_gfx_observation "$index.gfxSGXIO.183.value") == $((0x400)) ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.184.offset") == $((0x10a18)) && $(read_gfx_observation "$index.gfxSGXIO.184.write") == true && $(read_gfx_observation "$index.gfxSGXIO.184.value") == $((0x400)) ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.185.offset") == $((0x10aa0)) && $(read_gfx_observation "$index.gfxSGXIO.185.write") == false && $(read_gfx_observation "$index.gfxSGXIO.185.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.186.offset") == $((0x10aa8)) && $(read_gfx_observation "$index.gfxSGXIO.186.write") == true && $(read_gfx_observation "$index.gfxSGXIO.186.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.189.offset") == $((0x16038)) && $(read_gfx_observation "$index.gfxSGXIO.189.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.189.write") == false && $(read_gfx_observation "$index.gfxSGXIO.189.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.190.offset") == $((0x16838)) && $(read_gfx_observation "$index.gfxSGXIO.190.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.190.write") == false ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.192.offset") == $((0x16830)) && $(read_gfx_observation "$index.gfxSGXIO.192.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.192.write") == false ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.193.offset") == $((0x18030)) && $(read_gfx_observation "$index.gfxSGXIO.193.write") == true && $(read_gfx_observation "$index.gfxSGXIO.193.value") == $((0x0f0000)) ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 0 && $(read_gfx_observation "$kicks.vdmKicks") == 0 && $(read_gfx_observation "$kicks.render3DKicks") == 1 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 1 ]]
    [[ $(read_gfx_observation "$kicks.pendingGPUIRQStatus") == 0x0 && $(read_gfx_observation "$kicks.pending3DCompleteMask") == 0x0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 33 && $(read_gfx_observation "$index.counterReads") == 26 ]]
    [[ $(read_gfx_observation "$uat.dagInitFlag") == 0 && $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 10 ]]
    [[ $(read_gfx_observation "$uat.render3DRingReadPointer") == 1 && $(read_gfx_observation "$uat.render3DChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.render3DStamp64") == 0x300 && $(read_gfx_observation "$uat.render3DFWStamp32") == 768 ]]
    [[ $(read_gfx_observation "$uat.eventRingReadPointer") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 2 ]]
    [[ $(read_gfx_observation "$uat.eventType") == 10 && $(read_gfx_observation "$uat.eventPayload") == 0x4831343344000001 && $(read_gfx_observation "$uat.eventStamp64") == 0x300 ]]
    [[ $(read_gfx_observation "$uat.secondEventType") == 1 && $(read_gfx_observation "$uat.secondEventMask") == 0x1 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-submit-3d-complete verified full 3D loop: Start3D -> ISP_KICK -> IRQ 0x10000 bit 10 (+0x10aa0) -> Finish3D (+0x16038=1) -> RetireStamp (stamp64=0x300, fwStamp32=0x300, Event 0x0a + Event 0x01, 2x ep 0x20 0x0042) -> clean WFI in both members"

result=$(run_h26_gfx gfx-agx-submit-ta-3d-blocked "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_ta_doorbell ))
    [[ $(read_gfx_observation "$index.io") == 87 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 162 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.151.offset") == $((0x11800)) && $(read_gfx_observation "$index.gfxSGXIO.151.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.151.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.151.value") == 0x100008000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.155.offset") == $((0x16850)) && $(read_gfx_observation "$index.gfxSGXIO.155.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.155.write") == true && $(read_gfx_observation "$index.gfxSGXIO.155.value") == 1 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 0 && $(read_gfx_observation "$kicks.vdmKicks") == 1 && $(read_gfx_observation "$kicks.render3DKicks") == 0 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 33 && $(read_gfx_observation "$index.counterReads") == 24 ]]
    [[ $(read_gfx_observation "$uat.dagInitFlag") == 0 && $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 9 ]]
    [[ $(read_gfx_observation "$uat.taRingReadPointer") == 1 && $(read_gfx_observation "$uat.taChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.render3DRingReadPointer") == 1 && $(read_gfx_observation "$uat.render3DChannelReadPointer") == 2 && $(read_gfx_observation "$uat.render3DChannelWritePointer") == 2 ]]
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x0 && $(read_gfx_observation "$uat.render3DStamp64") == 0x0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 0 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-submit-ta-3d-blocked verified DAG barrier isolation: simultaneous TA + [Barrier, Render3D] kicks TA (vdmKicks=1) while strictly holding 3D (render3DKicks=0, r3dChanR=2) in both members"

result=$(run_h26_gfx gfx-agx-submit-ta-3d-complete "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByIOP") == 10 && $(read_gfx_observation "$index.receivedByIOP.9.endpoint") == 33 ]]
    (( $(read_gfx_observation "$index.receivedByIOP.9.data") == gfx_ta_doorbell ))
    [[ $(read_gfx_observation "$index.receivedByAP") == 10 ]]
    for notify_i in 6 7 8 9; do
        [[ $(read_gfx_observation "$index.receivedByAP.$notify_i.endpoint") == 32 ]]
        (( $(read_gfx_observation "$index.receivedByAP.$notify_i.data") == gfx_agx_host_notify ))
    done
    [[ $(read_gfx_observation "$index.io") == 91 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 290 ]]
    # Stage 1: TA VDM_KICK -> GPU IRQ #1 (bit 2, +0x10a40) -> TA RetireStamp + DAG wakeup
    [[ $(read_gfx_observation "$index.gfxSGXIO.155.offset") == $((0x16850)) && $(read_gfx_observation "$index.gfxSGXIO.155.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.155.write") == true && $(read_gfx_observation "$index.gfxSGXIO.155.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.162.offset") == $((0x10a10)) && $(read_gfx_observation "$index.gfxSGXIO.162.write") == false && $(read_gfx_observation "$index.gfxSGXIO.162.value") == 4 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.164.offset") == $((0x10a40)) && $(read_gfx_observation "$index.gfxSGXIO.164.write") == false && $(read_gfx_observation "$index.gfxSGXIO.164.value") == 1 ]]
    # Stage 2: Automatic DAG wakeup -> 3D active (+0x1920) -> ISP_KICK (+0x10040) -> GPU IRQ #2 (bit 10, +0x10aa0) -> Finish3D (+0x16038=1)
    [[ $(read_gfx_observation "$index.gfxSGXIO.174.offset") == $((0x1920)) && $(read_gfx_observation "$index.gfxSGXIO.174.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.174.write") == true && $(read_gfx_observation "$index.gfxSGXIO.174.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.247.offset") == $((0x10040)) && $(read_gfx_observation "$index.gfxSGXIO.247.width") == 4 && $(read_gfx_observation "$index.gfxSGXIO.247.write") == true && $(read_gfx_observation "$index.gfxSGXIO.247.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.264.offset") == $((0x10a10)) && $(read_gfx_observation "$index.gfxSGXIO.264.write") == false && $(read_gfx_observation "$index.gfxSGXIO.264.value") == $((0x400)) ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.266.offset") == $((0x10aa0)) && $(read_gfx_observation "$index.gfxSGXIO.266.write") == false && $(read_gfx_observation "$index.gfxSGXIO.266.value") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.270.offset") == $((0x16038)) && $(read_gfx_observation "$index.gfxSGXIO.270.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.270.write") == false && $(read_gfx_observation "$index.gfxSGXIO.270.value") == 1 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 0 && $(read_gfx_observation "$kicks.vdmKicks") == 1 && $(read_gfx_observation "$kicks.render3DKicks") == 1 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 2 ]]
    [[ $(read_gfx_observation "$kicks.pendingGPUIRQStatus") == 0x0 && $(read_gfx_observation "$kicks.pendingTACompleteMask") == 0x0 && $(read_gfx_observation "$kicks.pending3DCompleteMask") == 0x0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 37 && $(read_gfx_observation "$index.counterReads") == 29 ]]
    [[ $(read_gfx_observation "$uat.dagInitFlag") == 0 && $(read_gfx_observation "$uat.gpuPowerState") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 10 ]]
    [[ $(read_gfx_observation "$uat.taRingReadPointer") == 1 && $(read_gfx_observation "$uat.taChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.render3DRingReadPointer") == 1 && $(read_gfx_observation "$uat.render3DChannelReadPointer") == 2 ]]
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x200 && $(read_gfx_observation "$uat.workFWStamp32") == 512 ]]
    [[ $(read_gfx_observation "$uat.render3DStamp64") == 0x300 && $(read_gfx_observation "$uat.render3DFWStamp32") == 768 ]]
    [[ $(read_gfx_observation "$uat.eventRingReadPointer") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 4 ]]
    [[ $(read_gfx_observation "$uat.eventType") == 10 && $(read_gfx_observation "$uat.eventPayload") == 0x4831335441000001 && $(read_gfx_observation "$uat.eventStamp64") == 0x200 ]]
    [[ $(read_gfx_observation "$uat.secondEventType") == 1 && $(read_gfx_observation "$uat.secondEventMask") == 0x1 ]]
    [[ $(read_gfx_observation "$uat.thirdEventType") == 10 && $(read_gfx_observation "$uat.thirdEventPayload") == 0x4831343344000001 && $(read_gfx_observation "$uat.thirdEventStamp64") == 0x300 ]]
    [[ $(read_gfx_observation "$uat.fourthEventType") == 1 && $(read_gfx_observation "$uat.fourthEventMask") == 0x2 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-submit-ta-3d-complete verified cross-pipeline TA -> DAG Barrier -> 3D closed loop: single ep 0x21 0x83 -> VDM_KICK -> IRQ bit 2 -> TA RetireStamp (0x200) -> auto DAG wakeup -> ISP_KICK -> IRQ bit 10 -> 3D RetireStamp (0x300) -> 4 Events + 4x ep 0x20 0x0042 -> clean WFI in both members"

result=$(run_h26_gfx gfx-agx-g14-compute-bad-stream "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 ]]
    [[ $(read_gfx_observation "$index.io") == 87 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 132 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.115.offset") == $((0x1a420)) && $(read_gfx_observation "$index.gfxSGXIO.115.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.115.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.115.value") == 0x100004000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.120.offset") == $((0x10070)) && $(read_gfx_observation "$index.gfxSGXIO.120.width") == 8 && $(read_gfx_observation "$index.gfxSGXIO.120.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.120.value") == 0x100000000 ))
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 1 && $(read_gfx_observation "$kicks.vdmKicks") == 0 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == compute-bad-stream && $(read_gfx_observation "$bridge.status") == rejected && $(read_gfx_observation "$bridge.rejectionStage") == cdm ]]
    [[ $(read_gfx_observation "$bridge.cdmStreamBase") == 0x100004000 && $(read_gfx_observation "$bridge.cdmShaderBase") == 0x100000000 ]]
    ! print -r -- "$result" | plutil -extract "$bridge.computeOutputSHA256" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x0 && $(read_gfx_observation "$uat.workFWStamp32") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 31 && $(read_gfx_observation "$index.counterReads") == 23 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-compute-bad-stream verified negative control: malformed CDM at +0x1a420 rejects cleanly and withholds CDM completion IRQ in both members"

result=$(run_h26_gfx gfx-agx-g14-compute-exec "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 8 && $(read_gfx_observation "$index.receivedByIOP") == 10 ]]
    [[ $(read_gfx_observation "$index.io") == 89 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 161 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.115.offset") == $((0x1a420)) && $(read_gfx_observation "$index.gfxSGXIO.115.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.115.value") == 0x100004000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.120.offset") == $((0x10070)) && $(read_gfx_observation "$index.gfxSGXIO.120.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.120.value") == 0x100000000 ))
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 1 && $(read_gfx_observation "$kicks.vdmKicks") == 0 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 1 ]]
    [[ $(read_gfx_observation "$kicks.pendingGPUIRQStatus") == 0x0 && $(read_gfx_observation "$kicks.pendingCDMCompleteMask") == 0x0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == compute && $(read_gfx_observation "$bridge.status") == completed ]]
    [[ $(read_gfx_observation "$bridge.cdmStreamBase") == 0x100004000 && $(read_gfx_observation "$bridge.cdmStreamLength") == 76 && $(read_gfx_observation "$bridge.cdmShaderBase") == 0x100000000 ]]
    [[ $(read_gfx_observation "$bridge.computeLaunches") == 2 && $(read_gfx_observation "$bridge.computeBarriers") == 1 && $(read_gfx_observation "$bridge.computeThreads") == 32 ]]
    [[ $(read_gfx_observation "$bridge.computeOutputAddress") == 0x100010000 && $(read_gfx_observation "$bridge.computeOutputBytes") == 128 ]]
    [[ $(read_gfx_observation "$bridge.computeOutputSHA256") == 81b9bf440e9ec93a8d07257cd734a6333d778ae109aabff2f62f1a7c59c864ca ]]
    [[ $(read_gfx_observation "$bridge.computeSampleOutputs.0") == -1.125000 && $(read_gfx_observation "$bridge.computeSampleOutputs.1") == -0.781250 && $(read_gfx_observation "$bridge.computeSampleOutputs.4") == 0 && $(read_gfx_observation "$bridge.computeSampleOutputs.5") == 0.218750 ]]
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x100 && $(read_gfx_observation "$uat.workFWStamp32") == 256 && $(read_gfx_observation "$uat.eventRingWritePointer") == 2 ]]
    [[ $(read_gfx_observation "$uat.eventType") == 10 && $(read_gfx_observation "$uat.secondEventType") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 33 && $(read_gfx_observation "$index.counterReads") == 26 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-compute-exec verified live StartCompute -> CDM_KICK -> VPhoneG14CDM (vphone_sum + barrier + vphone_limit, 32 threads, 128 B UAT writeback) -> IRQ bit 17 -> RetireStamp 0x100 in both members"

result=$(run_h26_gfx gfx-agx-g14-draw-bad-vdm "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.io") == 87 && $(read_gfx_observation "$index.gfxSGXIO") == 162 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.139.offset") == $((0x16880)) && $(read_gfx_observation "$index.gfxSGXIO.139.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.139.value") == 0x100008000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.146.offset") == $((0x10060)) && $(read_gfx_observation "$index.gfxSGXIO.146.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.146.value") == 0x100000000 ))
    [[ $(read_gfx_observation "$kicks.vdmKicks") == 1 && $(read_gfx_observation "$kicks.render3DKicks") == 0 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == draw-bad-vdm && $(read_gfx_observation "$bridge.status") == rejected && $(read_gfx_observation "$bridge.rejectionStage") == vdm ]]
    [[ $(read_gfx_observation "$bridge.vdmStreamBase") == 0x100008000 && $(read_gfx_observation "$bridge.taShaderBase") == 0x100000000 && $(read_gfx_observation "$bridge.taWidth") == 64 && $(read_gfx_observation "$bridge.taHeight") == 64 ]]
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x0 && $(read_gfx_observation "$uat.render3DStamp64") == 0x0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 0 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 33 && $(read_gfx_observation "$index.counterReads") == 24 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-draw-bad-vdm verified negative control: malformed VDM at +0x16880 rejects at TA and keeps 3D DAG blocked in both members"

result=$(run_h26_gfx gfx-agx-g14-draw-bad-target "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.receivedByAP") == 8 && $(read_gfx_observation "$index.io") == 89 && $(read_gfx_observation "$index.gfxSGXIO") == 267 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.246.offset") == $((0x17040)) && $(read_gfx_observation "$index.gfxSGXIO.246.write") == true ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.247.offset") == $((0x17048)) && $(read_gfx_observation "$index.gfxSGXIO.247.write") == true ]]
    [[ $(read_gfx_observation "$kicks.vdmKicks") == 1 && $(read_gfx_observation "$kicks.render3DKicks") == 1 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 1 ]]
    [[ $(read_gfx_observation "$bridge.workload") == draw-bad-target && $(read_gfx_observation "$bridge.status") == rejected && $(read_gfx_observation "$bridge.rejectionStage") == 3d ]]
    [[ $(read_gfx_observation "$bridge.renderTargetAddress") == 0x100010000 && $(read_gfx_observation "$bridge.renderTargetBytes") == 2048 && $(read_gfx_observation "$bridge.attachmentRangeReleased") == false ]]
    ! print -r -- "$result" | plutil -extract "$bridge.renderOutputSHA256" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x200 && $(read_gfx_observation "$uat.render3DStamp64") == 0x0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 2 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 35 && $(read_gfx_observation "$index.counterReads") == 26 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-draw-bad-target verified negative control: TA retires (0x200) and wakes 3D, undersized +0x17040/+0x17048 attachment (2048 B < 16384 B) rejects cleanly and withholds 3D IRQ in both members"

result=$(run_h26_gfx gfx-agx-g14-draw-render "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 10 && $(read_gfx_observation "$index.receivedByIOP") == 10 ]]
    [[ $(read_gfx_observation "$index.io") == 91 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 294 ]]
    # Grounded hardware registers programmed by unmodified StartTA, Start3D (0x284ac), and Finish3D (0x28768).
    [[ $(read_gfx_observation "$index.gfxSGXIO.139.offset") == $((0x16880)) && $(read_gfx_observation "$index.gfxSGXIO.139.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.139.value") == 0x100008000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.146.offset") == $((0x10060)) && $(read_gfx_observation "$index.gfxSGXIO.146.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.146.value") == 0x100000000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.200.offset") == $((0x15210)) && $(read_gfx_observation "$index.gfxSGXIO.200.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.200.value") == ((64 << 32) | 64) ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.239.offset") == $((0x10068)) && $(read_gfx_observation "$index.gfxSGXIO.239.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.239.value") == 0x100000000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.246.offset") == $((0x17040)) && $(read_gfx_observation "$index.gfxSGXIO.246.write") == true ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.247.offset") == $((0x17048)) && $(read_gfx_observation "$index.gfxSGXIO.247.write") == true ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.277.offset") == $((0x17048)) && $(read_gfx_observation "$index.gfxSGXIO.277.write") == true && $(read_gfx_observation "$index.gfxSGXIO.277.value") == 0 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 0 && $(read_gfx_observation "$kicks.vdmKicks") == 1 && $(read_gfx_observation "$kicks.render3DKicks") == 1 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 2 ]]
    [[ $(read_gfx_observation "$kicks.pendingGPUIRQStatus") == 0x0 && $(read_gfx_observation "$kicks.pendingTACompleteMask") == 0x0 && $(read_gfx_observation "$kicks.pending3DCompleteMask") == 0x0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == draw && $(read_gfx_observation "$bridge.status") == completed ]]
    [[ $(read_gfx_observation "$bridge.vdmStreamBase") == 0x100008000 && $(read_gfx_observation "$bridge.vdmStreamLength") == 112 && $(read_gfx_observation "$bridge.taShaderBase") == 0x100000000 ]]
    [[ $(read_gfx_observation "$bridge.render3DShaderBase") == 0x100000000 && $(read_gfx_observation "$bridge.render3DWidth") == 64 && $(read_gfx_observation "$bridge.render3DHeight") == 64 && $(read_gfx_observation "$bridge.render3DTiles") == 0x1001 ]]
    [[ $(read_gfx_observation "$bridge.renderTargetAddress") == 0x100010000 && $(read_gfx_observation "$bridge.renderTargetBytes") == 16384 ]]
    [[ $(read_gfx_observation "$bridge.meshCount") == 2 && $(read_gfx_observation "$bridge.triangleCount") == 3 && $(read_gfx_observation "$bridge.nonzeroPixels") == 4096 ]]
    [[ $(read_gfx_observation "$bridge.cornerPixelBGRA") == 0xffff8020 && $(read_gfx_observation "$bridge.centerPixelBGRA") == 0xff3e7c46 ]]
    [[ $(read_gfx_observation "$bridge.renderOutputSHA256") == 7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963 ]]
    [[ $(read_gfx_observation "$bridge.attachmentRangeReleased") == true ]]
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x200 && $(read_gfx_observation "$uat.workFWStamp32") == 512 ]]
    [[ $(read_gfx_observation "$uat.render3DStamp64") == 0x300 && $(read_gfx_observation "$uat.render3DFWStamp32") == 768 ]]
    [[ $(read_gfx_observation "$uat.eventRingReadPointer") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 4 ]]
    [[ $(read_gfx_observation "$uat.eventType") == 10 && $(read_gfx_observation "$uat.secondEventType") == 1 && $(read_gfx_observation "$uat.thirdEventType") == 10 && $(read_gfx_observation "$uat.fourthEventType") == 1 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 37 && $(read_gfx_observation "$index.counterReads") == 29 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-draw-render verified live TA -> DAG Barrier -> 3D -> VPhoneG14VDM + VPhoneAGXRenderPass (2 meshes, 3 tris, 64x64 BGRA8 UAT writeback, corner=0xffff8020, center=0xff3e7c46) -> Finish3D attachment release (+0x17048=0) -> RetireStamp 0x300 in both members"

result=$(run_h26_gfx gfx-agx-g14-chain-blocked "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 ]]
    [[ $(read_gfx_observation "$index.io") == 87 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 144 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.121.offset") == $((0x1a420)) && $(read_gfx_observation "$index.gfxSGXIO.121.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.121.value") == 0x100004000 ))
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 1 && $(read_gfx_observation "$kicks.vdmKicks") == 0 && $(read_gfx_observation "$kicks.render3DKicks") == 0 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == chain-blocked && $(read_gfx_observation "$bridge.status") == rejected && $(read_gfx_observation "$bridge.rejectionStage") == cdm ]]
    ! print -r -- "$result" | plutil -extract "$bridge.computeOutputSHA256" raw -o - - >/dev/null 2>&1
    ! print -r -- "$result" | plutil -extract "$bridge.renderOutputSHA256" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$uat.computeChannelReadPointer") == 1 && $(read_gfx_observation "$uat.taChannelReadPointer") == 2 && $(read_gfx_observation "$uat.render3DChannelReadPointer") == 2 ]]
    [[ $(read_gfx_observation "$uat.computeStamp64") == 0x0 && $(read_gfx_observation "$uat.workStamp64") == 0x0 && $(read_gfx_observation "$uat.render3DStamp64") == 0x0 ]]
    [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 0 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 10 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 35 && $(read_gfx_observation "$index.counterReads") == 25 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-chain-blocked verified negative control: single ep 0x21 0x83 scans Compute+TA+3D, malformed CDM rejects Compute and holds both TA and 3D blocked behind dual DAG barriers in both members"

result=$(run_h26_gfx gfx-agx-g14-chain-exec "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 12 && $(read_gfx_observation "$index.receivedByIOP") == 10 ]]
    for ev_idx in 6 7 8 9 10 11; do
        [[ $(read_gfx_observation "$index.receivedByAP.$ev_idx.endpoint") == 32 ]]
        (( $(read_gfx_observation "$index.receivedByAP.$ev_idx.data") == gfx_agx_host_notify ))
    done
    [[ $(read_gfx_observation "$index.io") == 93 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 357 ]]
    [[ $(read_gfx_observation "$index.gfxSGXIO.121.offset") == $((0x1a420)) && $(read_gfx_observation "$index.gfxSGXIO.121.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.121.value") == 0x100004000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.189.offset") == $((0x16880)) && $(read_gfx_observation "$index.gfxSGXIO.189.write") == true ]]
    (( $(read_gfx_observation "$index.gfxSGXIO.189.value") == 0x100008000 ))
    [[ $(read_gfx_observation "$index.gfxSGXIO.308.offset") == $((0x17048)) && $(read_gfx_observation "$index.gfxSGXIO.308.write") == true && $(read_gfx_observation "$index.gfxSGXIO.308.value") == 0 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 1 && $(read_gfx_observation "$kicks.vdmKicks") == 1 && $(read_gfx_observation "$kicks.render3DKicks") == 1 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 3 ]]
    [[ $(read_gfx_observation "$kicks.pendingGPUIRQStatus") == 0x0 && $(read_gfx_observation "$kicks.pendingCDMCompleteMask") == 0x0 && $(read_gfx_observation "$kicks.pendingTACompleteMask") == 0x0 && $(read_gfx_observation "$kicks.pending3DCompleteMask") == 0x0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == chain && $(read_gfx_observation "$bridge.status") == completed ]]
    [[ $(read_gfx_observation "$bridge.computeLaunches") == 1 && $(read_gfx_observation "$bridge.computeThreads") == 7 && $(read_gfx_observation "$bridge.computeOutputAddress") == 0x100014000 && $(read_gfx_observation "$bridge.computeOutputBytes") == 112 ]]
    [[ $(read_gfx_observation "$bridge.computeOutputSHA256") == 0ce0d2b41128beb62e4609766a2697fa892c363b46a7282a31549b7e5408b142 ]]
    [[ $(read_gfx_observation "$bridge.computeSampleOutputs.0") == -1 && $(read_gfx_observation "$bridge.computeSampleOutputs.1") == 1 && $(read_gfx_observation "$bridge.computeSampleOutputs.2") == 0 && $(read_gfx_observation "$bridge.computeSampleOutputs.3") == 1 ]]
    [[ $(read_gfx_observation "$bridge.meshCount") == 2 && $(read_gfx_observation "$bridge.triangleCount") == 3 && $(read_gfx_observation "$bridge.nonzeroPixels") == 4096 ]]
    [[ $(read_gfx_observation "$bridge.cornerPixelBGRA") == 0xffff8020 && $(read_gfx_observation "$bridge.centerPixelBGRA") == 0xff3e7c46 ]]
    [[ $(read_gfx_observation "$bridge.renderOutputSHA256") == 7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963 && $(read_gfx_observation "$bridge.attachmentRangeReleased") == true ]]
    ! print -r -- "$result" | plutil -extract "$bridge.dcpScanout" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$uat.computeStamp64") == 0x100 && $(read_gfx_observation "$uat.computeFWStamp32") == 256 ]]
    [[ $(read_gfx_observation "$uat.workStamp64") == 0x200 && $(read_gfx_observation "$uat.workFWStamp32") == 512 ]]
    [[ $(read_gfx_observation "$uat.render3DStamp64") == 0x300 && $(read_gfx_observation "$uat.render3DFWStamp32") == 768 ]]
    [[ $(read_gfx_observation "$uat.eventRingReadPointer") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 6 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 12 ]]
    [[ $(read_gfx_observation "$uat.eventType") == 10 && $(read_gfx_observation "$uat.eventPayload") == 0x483133434c000001 && $(read_gfx_observation "$uat.eventStamp64") == 0x100 && $(read_gfx_observation "$uat.secondEventType") == 1 && $(read_gfx_observation "$uat.secondEventMask") == 0x1 ]]
    [[ $(read_gfx_observation "$uat.thirdEventType") == 10 && $(read_gfx_observation "$uat.thirdEventPayload") == 0x4831335441000001 && $(read_gfx_observation "$uat.thirdEventStamp64") == 0x200 && $(read_gfx_observation "$uat.fourthEventType") == 1 && $(read_gfx_observation "$uat.fourthEventMask") == 0x2 ]]
    [[ $(read_gfx_observation "$uat.fifthEventType") == 10 && $(read_gfx_observation "$uat.fifthEventPayload") == 0x4831343344000001 && $(read_gfx_observation "$uat.fifthEventStamp64") == 0x300 && $(read_gfx_observation "$uat.sixthEventType") == 1 && $(read_gfx_observation "$uat.sixthEventMask") == 0x4 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 41 && $(read_gfx_observation "$index.counterReads") == 32 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-chain-exec verified live 3-pipe Compute(slot 0, vphone_scale -> 112 B vertices at 0x100014000) -> Barrier -> TA(slot 1) -> Barrier -> 3D(slot 2, 64x64 BGRA8) -> 6 Events + 6x ep 0x20 0x0042 in single ep 0x21 0x83 doorbell in both members"

result=$(run_h26_gfx gfx-agx-g14-chain-dcp "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    dcp=$bridge.dcpScanout
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 12 && $(read_gfx_observation "$index.gfxSGXIO") == 357 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 1 && $(read_gfx_observation "$kicks.vdmKicks") == 1 && $(read_gfx_observation "$kicks.render3DKicks") == 1 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 3 ]]
    [[ $(read_gfx_observation "$bridge.workload") == chain-dcp && $(read_gfx_observation "$bridge.status") == completed ]]
    [[ $(read_gfx_observation "$bridge.computeOutputSHA256") == 0ce0d2b41128beb62e4609766a2697fa892c363b46a7282a31549b7e5408b142 ]]
    [[ $(read_gfx_observation "$bridge.renderOutputSHA256") == 7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963 && $(read_gfx_observation "$bridge.attachmentRangeReleased") == true ]]
    [[ $(read_gfx_observation "$uat.computeStamp64") == 0x100 && $(read_gfx_observation "$uat.workStamp64") == 0x200 && $(read_gfx_observation "$uat.render3DStamp64") == 0x300 && $(read_gfx_observation "$uat.eventRingWritePointer") == 6 ]]
    [[ $(read_gfx_observation "$dcp.dcpStop") == wait && $(read_gfx_observation "$dcp.dcpChangedTextPages") == 0 && $(read_gfx_observation "$dcp.afkPhase") == endReply && $(read_gfx_observation "$dcp.swapEndResult") == 0 ]]
    [[ $(read_gfx_observation "$dcp.planeWrites") == 35 && $(read_gfx_observation "$dcp.planeFirstAddress") == 0x900010000 && $(read_gfx_observation "$dcp.planeSecondAddress") == 0x900010000 ]]
    [[ $(read_gfx_observation "$dcp.displayWidth") == 1080 && $(read_gfx_observation "$dcp.displayHeight") == 2340 && $(read_gfx_observation "$dcp.displayStride") == 4352 && $(read_gfx_observation "$dcp.checkedBytes") == 10183680 ]]
    [[ $(read_gfx_observation "$dcp.layerRect.0") == 28 && $(read_gfx_observation "$dcp.layerRect.1") == 658 && $(read_gfx_observation "$dcp.layerRect.2") == 1024 && $(read_gfx_observation "$dcp.layerRect.3") == 1024 ]]
    [[ $(read_gfx_observation "$dcp.scanoutCornerPixelBGRA") == 0xffff8020 && $(read_gfx_observation "$dcp.scanoutCenterPixelBGRA") == 0xff3e7c46 ]]
    [[ $(read_gfx_observation "$dcp.scanoutSHA256") == d59b5aac182bd116dd9a86a9f9525b0fec531a559dfd572153c0a2a051c9e6e9 && $(read_gfx_observation "$dcp.bytesMatched") == true ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-chain-dcp verified end-to-end cross-subsystem closed loop: live AGX Compute->TA->3D -> 1080x2340 display composite -> unmodified dcp.im4p SWAP_END -> 35 disp0 plane writes -> byte-exact 10,183,680 B dart-dcp readback in both members"

result=$(run_h26_gfx gfx-agx-g14-concurrent-pipes "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 12 && $(read_gfx_observation "$index.receivedByIOP") == 10 ]]
    [[ $(read_gfx_observation "$index.io") == 91 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 349 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 1 && $(read_gfx_observation "$kicks.vdmKicks") == 1 && $(read_gfx_observation "$kicks.render3DKicks") == 1 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 3 ]]
    [[ $(read_gfx_observation "$kicks.maxConcurrentPipes") == 2 && $(read_gfx_observation "$kicks.maxConcurrentCDMSlots") == 1 && $(read_gfx_observation "$kicks.gpuFaultIRQDeliveries") == 0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == concurrent-pipes && $(read_gfx_observation "$bridge.status") == completed ]]
    [[ $(read_gfx_observation "$bridge.computeDispatches") == 1 && $(read_gfx_observation "$bridge.computeLaunches") == 2 && $(read_gfx_observation "$bridge.computeBarriers") == 1 && $(read_gfx_observation "$bridge.computeThreads") == 32 ]]
    [[ $(read_gfx_observation "$bridge.computeOutputAddress") == 0x100014000 && $(read_gfx_observation "$bridge.computeOutputBytes") == 128 ]]
    [[ $(read_gfx_observation "$bridge.computeOutputSHA256") == 81b9bf440e9ec93a8d07257cd734a6333d778ae109aabff2f62f1a7c59c864ca ]]
    [[ $(read_gfx_observation "$bridge.renderFrames") == 1 && $(read_gfx_observation "$bridge.renderOutputSHA256") == 7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963 && $(read_gfx_observation "$bridge.attachmentRangeReleased") == true ]]
    [[ $(read_gfx_observation "$uat.computeStamp64") == 0x100 && $(read_gfx_observation "$uat.workStamp64") == 0x200 && $(read_gfx_observation "$uat.render3DStamp64") == 0x300 ]]
    [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 6 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 12 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 39 && $(read_gfx_observation "$index.counterReads") == 32 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-concurrent-pipes verified concurrent multi-pipe dispatch (maxConcurrentPipes=2: TA+Compute simultaneously in flight -> 3D) in both members"

result=$(run_h26_gfx gfx-agx-g14-multi-slot "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 10 && $(read_gfx_observation "$index.receivedByIOP") == 10 ]]
    [[ $(read_gfx_observation "$index.io") == 89 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 214 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 2 && $(read_gfx_observation "$kicks.vdmKicks") == 0 && $(read_gfx_observation "$kicks.render3DKicks") == 0 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 1 ]]
    [[ $(read_gfx_observation "$kicks.maxConcurrentCDMSlots") == 2 && $(read_gfx_observation "$kicks.maxConcurrentPipes") == 1 && $(read_gfx_observation "$kicks.observedCDMSlots.0") == 0 && $(read_gfx_observation "$kicks.observedCDMSlots.1") == 1 ]]
    [[ $(read_gfx_observation "$bridge.workload") == multi-slot && $(read_gfx_observation "$bridge.status") == completed && $(read_gfx_observation "$bridge.computeDispatches") == 2 ]]
    [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.0") == 3e1750884d3e5e07c4004adae0ab6797eb009184027b16c650efa6226cc7f648 ]]
    [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.1") == be35a357bba2575f3559d3ed33a50c3b62a48ffefa4d44f7d9ba14c87200bd33 ]]
    [[ $(read_gfx_observation "$uat.computeRingReadPointer") == 2 && $(read_gfx_observation "$uat.computeRingWritePointer") == 2 ]]
    [[ $(read_gfx_observation "$uat.computeChannelReadPointer") == 1 && $(read_gfx_observation "$uat.secondComputeChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.computeStamp64") == 0x100 && $(read_gfx_observation "$uat.secondComputeStamp64") == 0x200 ]]
    [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 4 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 11 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 35 && $(read_gfx_observation "$index.counterReads") == 28 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-multi-slot verified concurrent multi-slot CDM allocation (observedCDMSlots=[0,1], maxConcurrentCDMSlots=2, single combined IRQ mask 0x3, distinct vphone_sum/vphone_limit dispatches) in both members"

result=$(run_h26_gfx gfx-agx-g14-multi-frame "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 15 && $(read_gfx_observation "$index.receivedByIOP") == 11 ]]
    [[ $(read_gfx_observation "$index.io") == 101 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 611 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 2 && $(read_gfx_observation "$kicks.vdmKicks") == 2 && $(read_gfx_observation "$kicks.render3DKicks") == 2 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 6 ]]
    [[ $(read_gfx_observation "$kicks.observedCDMSlots.0") == 0 && $(read_gfx_observation "$kicks.observedCDMSlots.1") == 0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == multi-frame && $(read_gfx_observation "$bridge.status") == completed ]]
    [[ $(read_gfx_observation "$bridge.computeDispatches") == 2 && $(read_gfx_observation "$bridge.renderFrames") == 2 && $(read_gfx_observation "$bridge.attachmentRangeReleased") == true ]]
    [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.0") == 0ce0d2b41128beb62e4609766a2697fa892c363b46a7282a31549b7e5408b142 ]]
    [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.1") == 69bafd32621c3d40ec1eedefa8a0d77446c292ab0f57c62fa95210521f155302 ]]
    [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.0") == 7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963 ]]
    [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.1") == a08aa8ddbd9d6d9769fff56eab4a960cf25e7b0f300225844764d4f535408973 ]]
    [[ $(read_gfx_observation "$bridge.cornerPixelBGRA") == 0xffff8020 && $(read_gfx_observation "$bridge.centerPixelBGRA") == 0xff3b8340 ]]
    [[ $(read_gfx_observation "$uat.computeRingReadPointer") == 2 && $(read_gfx_observation "$uat.taRingReadPointer") == 2 && $(read_gfx_observation "$uat.render3DRingReadPointer") == 2 ]]
    [[ $(read_gfx_observation "$uat.computeChannelReadPointer") == 2 && $(read_gfx_observation "$uat.taChannelReadPointer") == 4 && $(read_gfx_observation "$uat.render3DChannelReadPointer") == 4 ]]
    [[ $(read_gfx_observation "$uat.computeStamp64") == 0x200 && $(read_gfx_observation "$uat.workStamp64") == 0x300 && $(read_gfx_observation "$uat.render3DStamp64") == 0x400 ]]
    [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 9 && $(read_gfx_observation "$uat.lastEventType") == 10 && $(read_gfx_observation "$uat.lastEventStamp64") == 0x400 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 13 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 54 && $(read_gfx_observation "$index.counterReads") == 38 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-multi-frame verified 2 sequential Compute->TA->3D frames over 2 ep 0x21 0x83 doorbells (Opcode 2 slot-0 reuse, 6 kicks, 6 IRQs, stamps 0x200/0x300/0x400, 2 distinct verified BGRA8 frames) in both members"

result=$(run_h26_gfx gfx-agx-g14-fault-trap "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == memoryRead && $(read_gfx_observation "$index.pc") == 0xffffff8000006b04 && $(read_gfx_observation "$index.pcOffset") == 27396 ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x2040100e8 && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 ]]
    [[ $(read_gfx_observation "$index.io") == 90 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 134 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 1 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 1 && $(read_gfx_observation "$kicks.gpuFaultIRQDeliveries") == 1 ]]
    [[ $(read_gfx_observation "$bridge.workload") == fault-page && $(read_gfx_observation "$bridge.status") == faulted && $(read_gfx_observation "$bridge.faultedVA") == 0x1000f0000 && $(read_gfx_observation "$bridge.faultInterruptCount") == 1 ]]
    [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 0 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 9 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 31 && $(read_gfx_observation "$index.counterReads") == 24 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-fault-trap verified negative control: unmapped UAT VA 0x1000f0000 triggers real GPU Page-Fault IRQ bit 35 and traps deterministically at AGFARecoverFromFault 0x6b04 (+0x100e8 R32) on .submitG14 in both members"

result=$(run_h26_gfx gfx-agx-g14-fault-recover "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 10 && $(read_gfx_observation "$index.receivedByIOP") == 11 ]]
    for ev_idx in 6 7 8 9; do
        [[ $(read_gfx_observation "$index.receivedByAP.$ev_idx.endpoint") == 32 ]]
        (( $(read_gfx_observation "$index.receivedByAP.$ev_idx.data") == gfx_agx_host_notify ))
    done
    [[ $(read_gfx_observation "$index.io") == 104 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 29 && $(read_gfx_observation "$index.gfxSGXIO") == 431 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 2 && $(read_gfx_observation "$kicks.vdmKicks") == 0 && $(read_gfx_observation "$kicks.render3DKicks") == 0 ]]
    [[ $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 2 && $(read_gfx_observation "$kicks.gpuFaultIRQDeliveries") == 1 ]]
    [[ $(read_gfx_observation "$kicks.observedCDMSlots.0") == 0 && $(read_gfx_observation "$kicks.observedCDMSlots.1") == 1 ]]
    [[ $(read_gfx_observation "$uat.haltState") == 0 && $(read_gfx_observation "$uat.haltStatusState") == 0 && $(read_gfx_observation "$uat.observedHaltStates.0") == 1 && $(read_gfx_observation "$uat.observedHaltStates.1") == 3 ]]
    [[ $(read_gfx_observation "$uat.faultReason") == 3 && $(read_gfx_observation "$uat.faultCount") == 1 && $(read_gfx_observation "$uat.faultChannelID") == 66 && $(read_gfx_observation "$uat.faultReportReason") == 3 ]]
    [[ $(read_gfx_observation "$uat.computeFWStamp32") == 256 && $(read_gfx_observation "$uat.secondComputeStamp64") == 0x200 && $(read_gfx_observation "$uat.secondComputeFWStamp32") == 512 ]]
    [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 4 && $(read_gfx_observation "$uat.eventType") == 4 && $(read_gfx_observation "$uat.eventPayload") == 0x4812c004b1d ]]
    [[ $(read_gfx_observation "$uat.secondEventType") == 1 && $(read_gfx_observation "$uat.secondEventMask") == 0x1 ]]
    [[ $(read_gfx_observation "$uat.thirdEventType") == 10 && $(read_gfx_observation "$uat.thirdEventPayload") == 0x483137434c000002 && $(read_gfx_observation "$uat.thirdEventStamp64") == 0x200 ]]
    [[ $(read_gfx_observation "$uat.fourthEventType") == 1 && $(read_gfx_observation "$uat.fourthEventMask") == 0x2 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 13 ]]
    [[ $(read_gfx_observation "$bridge.workload") == fault-recover && $(read_gfx_observation "$bridge.status") == completed ]]
    [[ $(read_gfx_observation "$bridge.faultedVA") == 0x1000f0000 && $(read_gfx_observation "$bridge.faultInterruptCount") == 1 ]]
    [[ $(read_gfx_observation "$bridge.cdmStreamBase") == 0x100018000 && $(read_gfx_observation "$bridge.cdmStreamLength") == 76 && $(read_gfx_observation "$bridge.computeDispatches") == 1 && $(read_gfx_observation "$bridge.computeLaunches") == 2 && $(read_gfx_observation "$bridge.computeBarriers") == 1 && $(read_gfx_observation "$bridge.computeThreads") == 32 ]]
    [[ $(read_gfx_observation "$bridge.computeOutputAddress") == 0x100010000 && $(read_gfx_observation "$bridge.computeOutputBytes") == 128 && $(read_gfx_observation "$bridge.computeOutputSHA256") == 81b9bf440e9ec93a8d07257cd734a6333d778ae109aabff2f62f1a7c59c864ca ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 54 && $(read_gfx_observation "$index.counterReads") == 47 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-fault-recover verified end-to-end GPU Page-Fault IRQ -> AGFARecoverFromFault (guilty channel 0x42, Event type 4, halt 1->2->3->0, AGFAPowerHandlePowerDown/PowerUp) -> live post-recovery Compute (slot 1, stamp 0x200, 128 B UAT writeback) in both members"

for h18_probe workload delivery_mode expect_irq expect_planes expect_word4 in \
    gfx-agx-g14-multi-frame-dcp-no-irq multi-frame-dcp-no-irq no-irq false 1 1 \
    gfx-agx-g14-multi-frame-dcp multi-frame-dcp display-irq true 2 0 \
    gfx-agx-g14-multi-frame-dcp-live multi-frame-dcp-live live-stream true 2 0; do
    result=$(run_h26_gfx "$h18_probe" "$inputs")
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    for index in 0 1; do
        slot=$((index + 1))
        uat=$index.gfxUAT
        kicks=$index.gfxSGXKicks
        bridge=$index.gfxG14Bridge
        dcp=$bridge.dcpMultiFrameScanout
        [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
        [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
        [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
        [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
        [[ $(read_gfx_observation "$index.receivedByAP") == 15 && $(read_gfx_observation "$index.receivedByIOP") == 11 ]]
        [[ $(read_gfx_observation "$index.io") == 101 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 611 ]]
        # Verify unmodified AGX firmware programmed distinct 3D attachment cache-line targets: 0x1_0001_0000 (Frame 1) and 0x1_0002_0000 (Frame 2), releasing both.
        [[ $(read_gfx_observation "$index.gfxSGXIO.306.offset") == $((0x17040)) && $(read_gfx_observation "$index.gfxSGXIO.306.write") == true ]]
        (( $(read_gfx_observation "$index.gfxSGXIO.306.value") == 0x800002000200 ))
        [[ $(read_gfx_observation "$index.gfxSGXIO.338.offset") == $((0x17048)) && $(read_gfx_observation "$index.gfxSGXIO.338.write") == true && $(read_gfx_observation "$index.gfxSGXIO.338.value") == 0 ]]
        [[ $(read_gfx_observation "$index.gfxSGXIO.563.offset") == $((0x17040)) && $(read_gfx_observation "$index.gfxSGXIO.563.write") == true ]]
        (( $(read_gfx_observation "$index.gfxSGXIO.563.value") == 0x800002000400 ))
        [[ $(read_gfx_observation "$index.gfxSGXIO.594.offset") == $((0x17048)) && $(read_gfx_observation "$index.gfxSGXIO.594.write") == true && $(read_gfx_observation "$index.gfxSGXIO.594.value") == 0 ]]
        [[ $(read_gfx_observation "$kicks.cdmKicks") == 2 && $(read_gfx_observation "$kicks.vdmKicks") == 2 && $(read_gfx_observation "$kicks.render3DKicks") == 2 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 6 ]]
        [[ $(read_gfx_observation "$kicks.observedCDMSlots.0") == 0 && $(read_gfx_observation "$kicks.observedCDMSlots.1") == 0 ]]
        [[ $(read_gfx_observation "$bridge.workload") == $workload && $(read_gfx_observation "$bridge.status") == completed ]]
        [[ $(read_gfx_observation "$bridge.computeDispatches") == 2 && $(read_gfx_observation "$bridge.renderFrames") == 2 && $(read_gfx_observation "$bridge.attachmentRangeReleased") == true ]]
        [[ $(read_gfx_observation "$bridge.renderTargetAddresses.0") == 0x100010000 && $(read_gfx_observation "$bridge.renderTargetAddresses.1") == 0x100020000 ]]
        [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.0") == 0ce0d2b41128beb62e4609766a2697fa892c363b46a7282a31549b7e5408b142 ]]
        [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.1") == 69bafd32621c3d40ec1eedefa8a0d77446c292ab0f57c62fa95210521f155302 ]]
        [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.0") == 7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963 ]]
        [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.1") == a08aa8ddbd9d6d9769fff56eab4a960cf25e7b0f300225844764d4f535408973 ]]
        [[ $(read_gfx_observation "$uat.computeStamp64") == 0x200 && $(read_gfx_observation "$uat.workStamp64") == 0x300 && $(read_gfx_observation "$uat.render3DStamp64") == 0x400 ]]
        [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 9 && $(read_gfx_observation "$uat.lastEventType") == 10 && $(read_gfx_observation "$uat.lastEventStamp64") == 0x400 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 13 ]]
        [[ $(read_gfx_observation "$dcp.deliveryMode") == $delivery_mode && $(read_gfx_observation "$dcp.dcpStop") == wait && $(read_gfx_observation "$dcp.dcpChangedTextPages") == 0 ]]
        [[ $(read_gfx_observation "$dcp.afkPhase") == endReply && $(read_gfx_observation "$dcp.afkSequence") == 11 && $(read_gfx_observation "$dcp.txCursor") == 1792 && $(read_gfx_observation "$dcp.rxCursor") == 1216 ]]
        [[ $(read_gfx_observation "$dcp.displayIRQDelivered") == $expect_irq && $(read_gfx_observation "$dcp.programmedPlanes") == $expect_planes ]]
        [[ $(read_gfx_observation "$dcp.swapEndWord4") == $expect_word4 && $(read_gfx_observation "$dcp.swapEndWord36") == 0 ]]
        [[ $(read_gfx_observation "$dcp.displayWidth") == 1080 && $(read_gfx_observation "$dcp.displayHeight") == 2340 && $(read_gfx_observation "$dcp.displayStride") == 4352 ]]
        [[ $(read_gfx_observation "$dcp.layerRect.0") == 28 && $(read_gfx_observation "$dcp.layerRect.1") == 658 && $(read_gfx_observation "$dcp.layerRect.2") == 1024 && $(read_gfx_observation "$dcp.layerRect.3") == 1024 ]]
        [[ $(read_gfx_observation "$dcp.totalCheckedBytes") == 20367360 && $(read_gfx_observation "$dcp.distinctScanoutFrames") == true ]]
        [[ $(read_gfx_observation "$dcp.swaps.0.frameIndex") == 0 && $(read_gfx_observation "$dcp.swaps.0.swapID") == 1 && $(read_gfx_observation "$dcp.swaps.0.sequence") == 8 ]]
        [[ $(read_gfx_observation "$dcp.swaps.0.agxRenderTargetAddress") == 0x100010000 && $(read_gfx_observation "$dcp.swaps.0.agxRenderSHA256") == 7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963 ]]
        [[ $(read_gfx_observation "$dcp.swaps.0.dcpBufferIndex") == 0 && $(read_gfx_observation "$dcp.swaps.0.dcpLayerAddress") == 0x900010000 ]]
        [[ $(read_gfx_observation "$dcp.swaps.0.planeProgrammed") == true && $(read_gfx_observation "$dcp.swaps.0.planeWrites") == 35 ]]
        [[ $(read_gfx_observation "$dcp.swaps.0.planeFirstAddress") == 0x900010000 && $(read_gfx_observation "$dcp.swaps.0.planeSecondAddress") == 0x900010000 ]]
        [[ $(read_gfx_observation "$dcp.swaps.0.swapEndResult") == 0 && $(read_gfx_observation "$dcp.swaps.0.checkedBytes") == 10183680 && $(read_gfx_observation "$dcp.swaps.0.bytesMatched") == true ]]
        [[ $(read_gfx_observation "$dcp.swaps.0.scanoutCornerPixelBGRA") == 0xffff8020 && $(read_gfx_observation "$dcp.swaps.0.scanoutCenterPixelBGRA") == 0xff3e7c46 ]]
        [[ $(read_gfx_observation "$dcp.swaps.0.scanoutSHA256") == d59b5aac182bd116dd9a86a9f9525b0fec531a559dfd572153c0a2a051c9e6e9 ]]
        [[ $(read_gfx_observation "$dcp.swaps.1.frameIndex") == 1 && $(read_gfx_observation "$dcp.swaps.1.swapID") == 2 && $(read_gfx_observation "$dcp.swaps.1.sequence") == 11 ]]
        [[ $(read_gfx_observation "$dcp.swaps.1.agxRenderTargetAddress") == 0x100020000 && $(read_gfx_observation "$dcp.swaps.1.agxRenderSHA256") == a08aa8ddbd9d6d9769fff56eab4a960cf25e7b0f300225844764d4f535408973 ]]
        [[ $(read_gfx_observation "$dcp.swaps.1.dcpBufferIndex") == 1 && $(read_gfx_observation "$dcp.swaps.1.dcpLayerAddress") == 0x901010000 ]]
        [[ $(read_gfx_observation "$dcp.swaps.1.swapEndResult") == 0 && $(read_gfx_observation "$dcp.swaps.1.checkedBytes") == 10183680 && $(read_gfx_observation "$dcp.swaps.1.bytesMatched") == true ]]
        [[ $(read_gfx_observation "$dcp.swaps.1.scanoutCornerPixelBGRA") == 0xffff8020 && $(read_gfx_observation "$dcp.swaps.1.scanoutCenterPixelBGRA") == 0xff3b8340 ]]
        [[ $(read_gfx_observation "$dcp.swaps.1.scanoutSHA256") == 4cee67e9d9f3cc04e26b5490324ab360a7e9312a17aeea65339aee9cd37c8d20 ]]
        if [[ $expect_irq == true ]]; then
            [[ $(read_gfx_observation "$dcp.displayIRQInput") == bit10 ]]
            [[ $(read_gfx_observation "$dcp.swaps.1.planeProgrammed") == true && $(read_gfx_observation "$dcp.swaps.1.planeWrites") == 34 ]]
            [[ $(read_gfx_observation "$dcp.swaps.1.planeFirstAddress") == 0x901010000 && $(read_gfx_observation "$dcp.swaps.1.planeSecondAddress") == 0x901010000 ]]
        else
            ! print -r -- "$result" | plutil -extract "$dcp.displayIRQInput" raw -o - - >/dev/null 2>&1
            [[ $(read_gfx_observation "$dcp.swaps.1.planeProgrammed") == false ]]
            ! print -r -- "$result" | plutil -extract "$dcp.swaps.1.planeWrites" raw -o - - >/dev/null 2>&1
            ! print -r -- "$result" | plutil -extract "$dcp.swaps.1.planeFirstAddress" raw -o - - >/dev/null 2>&1
        fi
        if [[ $delivery_mode == live-stream ]]; then
            [[ $(read_gfx_observation "$dcp.swaps.0.presentedBeforeNextAGXDoorbell") == true ]]
            [[ $(read_gfx_observation "$dcp.swaps.1.presentedBeforeNextAGXDoorbell") == false ]]
        else
            ! print -r -- "$result" | plutil -extract "$dcp.swaps.0.presentedBeforeNextAGXDoorbell" raw -o - - >/dev/null 2>&1
        fi
        [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 54 && $(read_gfx_observation "$index.counterReads") == 38 ]]
        ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
        [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
    done
    print "$h18_probe verified double-buffered AGX (0x100010000/0x100020000) -> unmodified dcp.im4p ($delivery_mode, planes=$expect_planes, 20,367,360 B dart-dcp verified) in both members"
done

preempt_trap_pcs=(0xffffff80000129d4 0xffffff80000129d0)
preempt_trap_offsets=(76244 76240)
result=$(run_h26_gfx gfx-agx-g14-preempt-trap "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    mmio=$index.gfxGuard.mmioAccess
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == memoryWrite && $(read_gfx_observation "$index.syndrome") == 0x93990046 ]]
    [[ $(read_gfx_observation "$index.pc") == ${preempt_trap_pcs[$slot]} && $(read_gfx_observation "$index.pcOffset") == ${preempt_trap_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x204010088 && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$mmio.virtualAddress") == 0xffffffa001030088 && $(read_gfx_observation "$mmio.physicalAddress") == 0x204010088 ]]
    [[ $(read_gfx_observation "$mmio.write") == true && $(read_gfx_observation "$mmio.width") == 4 && $(read_gfx_observation "$mmio.register") == 25 && $(read_gfx_observation "$mmio.instructionWord") == 0xb9000139 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 11 ]]
    [[ $(read_gfx_observation "$index.io") == 89 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 138 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 1 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == preempt-trap && $(read_gfx_observation "$bridge.status") == idle ]]
    [[ $(read_gfx_observation "$uat.lowPriorityComputeRingReadPointer") == 1 && $(read_gfx_observation "$uat.computeChannelReadPointer") == 1 && $(read_gfx_observation "$uat.secondComputeChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.preemptResumeFlag") == 0 && $(read_gfx_observation "$uat.eventRingWritePointer") == 0 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 11 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 31 && $(read_gfx_observation "$index.counterReads") == 25 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-preempt-trap verified negative control: Priority-0 hiChannel preempting in-flight Priority-1 loChannel traps deterministically at 0x129d4/0x129d0 (32-bit W SGX +0x10088 CDM_PREEMPT) on .submitG14 in both members"

result=$(run_h26_gfx gfx-agx-g14-preempt-resume "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 9 && $(read_gfx_observation "$index.receivedByIOP") == 11 ]]
    [[ $(read_gfx_observation "$index.io") == 95 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 262 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 3 && $(read_gfx_observation "$kicks.cdmPreempts") == 1 && $(read_gfx_observation "$kicks.cdmResumeKicks") == 1 ]]
    [[ $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 3 && $(read_gfx_observation "$kicks.gpuFaultIRQDeliveries") == 0 && $(read_gfx_observation "$kicks.maxConcurrentCDMSlots") == 1 ]]
    [[ $(read_gfx_observation "$kicks.observedCDMSlots.0") == 0 && $(read_gfx_observation "$kicks.observedCDMSlots.1") == 0 && $(read_gfx_observation "$kicks.observedCDMSlots.2") == 0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == preempt-resume && $(read_gfx_observation "$bridge.status") == completed && $(read_gfx_observation "$bridge.computeDispatches") == 2 ]]
    # Cryptographically verify inverted execution order: Priority-0 hiChannel (be35a357...) completed FIRST, preempted Priority-1 loChannel (3e175088...) resumed via +0x10188 and completed SECOND.
    [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.0") == be35a357bba2575f3559d3ed33a50c3b62a48ffefa4d44f7d9ba14c87200bd33 ]]
    [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.1") == 3e1750884d3e5e07c4004adae0ab6797eb009184027b16c650efa6226cc7f648 ]]
    [[ $(read_gfx_observation "$uat.lowPriorityComputeRingReadPointer") == 1 && $(read_gfx_observation "$uat.computeRingReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.computeChannelReadPointer") == 1 && $(read_gfx_observation "$uat.secondComputeChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.computeFWStamp32") == 256 && $(read_gfx_observation "$uat.secondComputeFWStamp32") == 512 && $(read_gfx_observation "$uat.computeStamp64") == 0x100 ]]
    [[ $(read_gfx_observation "$uat.preemptResumeFlag") == 1 && $(read_gfx_observation "$uat.preemptTimestampNonzero") == true ]]
    [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 3 && $(read_gfx_observation "$uat.eventType") == 1 && $(read_gfx_observation "$uat.secondEventType") == 10 && $(read_gfx_observation "$uat.lastEventType") == 10 && $(read_gfx_observation "$uat.lastEventStamp64") == 0x100 ]]
    [[ $(read_gfx_observation "$uat.sharedDataChangedPages") == 13 && $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 43 && $(read_gfx_observation "$index.counterReads") == 29 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-preempt-resume verified cross-priority CDM preemption (+0x10088), FinishCompute -0x170 rewind (resumeFlag=1), inverted completion (hiChannel be35a357... first -> loChannel 3e175088... resumed via +0x10188 second) in both members"

result=$(run_h26_gfx gfx-agx-g14-nonmmu-fault-trap "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    uat=$index.gfxUAT
    mmio=$index.gfxGuard.mmioAccess
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == memoryRead && $(read_gfx_observation "$index.syndrome") == 0x93d58006 ]]
    [[ $(read_gfx_observation "$index.pc") == 0xffffff80000095d8 && $(read_gfx_observation "$index.pcOffset") == 38360 ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x204011100 && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$mmio.virtualAddress") == 0xffffffa001031100 && $(read_gfx_observation "$mmio.physicalAddress") == 0x204011100 ]]
    [[ $(read_gfx_observation "$mmio.write") == false && $(read_gfx_observation "$mmio.width") == 8 && $(read_gfx_observation "$mmio.register") == 21 && $(read_gfx_observation "$mmio.instructionWord") == 0xf9400115 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 10 ]]
    [[ $(read_gfx_observation "$index.io") == 79 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 20 && $(read_gfx_observation "$index.gfxSGXIO") == 6 ]]
    [[ $(read_gfx_observation "$bridge.workload") == nonmmu-fault-trap && $(read_gfx_observation "$bridge.status") == idle ]]
    [[ $(read_gfx_observation "$uat.nonMMUFaultValid") == 0 && $(read_gfx_observation "$uat.nonMMUFaultPipe") == 0 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 6 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 27 && $(read_gfx_observation "$index.counterReads") == 18 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-nonmmu-fault-trap verified negative control: HardwareDataA[+0x1024]=2 traps deterministically at AGFACREInit 0x95d8 (64-bit R SGX +0x11100) on .submitG14Fault in both members"

result=$(run_h26_gfx gfx-agx-g14-nonmmu-fault-recover "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 10 && $(read_gfx_observation "$index.receivedByIOP") == 11 ]]
    [[ $(read_gfx_observation "$index.io") == 104 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 29 && $(read_gfx_observation "$index.gfxSGXIO") == 456 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 2 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 2 && $(read_gfx_observation "$kicks.gpuFaultIRQDeliveries") == 1 && $(read_gfx_observation "$kicks.gpuNonMMUFaultIRQDeliveries") == 1 ]]
    [[ $(read_gfx_observation "$kicks.observedCDMSlots.0") == 0 && $(read_gfx_observation "$kicks.observedCDMSlots.1") == 1 ]]
    [[ $(read_gfx_observation "$uat.nonMMUFaultValid") == 1 && $(read_gfx_observation "$uat.nonMMUFaultPipe") == 2 && $(read_gfx_observation "$uat.faultChannelID") == 66 ]]
    [[ $(read_gfx_observation "$uat.haltState") == 0 && $(read_gfx_observation "$uat.haltCookie") == 0x4812c004b1e && $(read_gfx_observation "$uat.observedHaltStates.0") == 1 && $(read_gfx_observation "$uat.observedHaltStates.1") == 3 ]]
    [[ $(read_gfx_observation "$uat.computeFWStamp32") == 256 && $(read_gfx_observation "$uat.secondComputeStamp64") == 0x200 && $(read_gfx_observation "$uat.secondComputeFWStamp32") == 512 ]]
    [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 4 && $(read_gfx_observation "$uat.eventType") == 4 && $(read_gfx_observation "$uat.eventPayload") == 0x4812c004b1d && $(read_gfx_observation "$uat.sharedDataChangedPages") == 13 ]]
    [[ $(read_gfx_observation "$bridge.workload") == nonmmu-fault-recover && $(read_gfx_observation "$bridge.status") == completed && $(read_gfx_observation "$bridge.faultInterruptCount") == 1 ]]
    [[ $(read_gfx_observation "$bridge.computeOutputSHA256") == 81b9bf440e9ec93a8d07257cd734a6333d778ae109aabff2f62f1a7c59c864ca ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 54 && $(read_gfx_observation "$index.counterReads") == 47 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-nonmmu-fault-recover verified GPU IRQ bit 34 -> AGFARecoverFromFault SGX +0x11108 decode (valid=1, pipe=2 CDM, guilty channel 0x42, skipping MMU +0x17030) -> Host Halt 1->2->3->0 + power-down/up -> post-recovery Compute 2 in both members"

result=$(run_h26_gfx gfx-agx-g14-queue-lifecycle "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 11 && $(read_gfx_observation "$index.receivedByIOP") == 12 ]]
    [[ $(read_gfx_observation "$index.io") == 95 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 219 ]]
    [[ $(read_gfx_observation "$kicks.cdmKicks") == 2 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 2 && $(read_gfx_observation "$kicks.gpuFaultIRQDeliveries") == 0 ]]
    [[ $(read_gfx_observation "$kicks.observedCDMSlots.0") == 0 && $(read_gfx_observation "$kicks.observedCDMSlots.1") == 1 ]]
    [[ $(read_gfx_observation "$uat.queue1Index") == 0 && $(read_gfx_observation "$uat.queue1DestroyedFlag") == 1 ]]
    [[ $(read_gfx_observation "$uat.queue2Index") == 1 && $(read_gfx_observation "$uat.queue2DestroyedFlag") == 0 ]]
    [[ $(read_gfx_observation "$uat.destroyedEventType") == 12 && $(read_gfx_observation "$uat.destroyedEventPayload") == 0x4831315441470001 ]]
    [[ $(read_gfx_observation "$uat.computeRingReadPointer") == 2 && $(read_gfx_observation "$uat.computeFWStamp32") == 256 && $(read_gfx_observation "$uat.secondComputeFWStamp32") == 512 ]]
    [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 5 && $(read_gfx_observation "$uat.eventType") == 10 && $(read_gfx_observation "$uat.lastEventType") == 10 && $(read_gfx_observation "$uat.lastEventStamp64") == 0x200 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 13 ]]
    [[ $(read_gfx_observation "$bridge.workload") == queue-lifecycle && $(read_gfx_observation "$bridge.status") == completed && $(read_gfx_observation "$bridge.computeDispatches") == 2 ]]
    [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.0") == 3e1750884d3e5e07c4004adae0ab6797eb009184027b16c650efa6226cc7f648 ]]
    [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.1") == be35a357bba2575f3559d3ed33a50c3b62a48ffefa4d44f7d9ba14c87200bd33 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 41 && $(read_gfx_observation "$index.counterReads") == 33 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-queue-lifecycle verified live non-0xff Queue 1 (index=0) execution -> DeviceControl 0x29 DestroyQueue (destroyedFlag=1, Event 0x0c) -> rebuilt Queue 2 (index=1) execution in both members"

h20_cl_shas=(
    0ce0d2b41128beb62e4609766a2697fa892c363b46a7282a31549b7e5408b142
    69bafd32621c3d40ec1eedefa8a0d77446c292ab0f57c62fa95210521f155302
    49bb88f8ef27b32a462df4adbb2a457714abae026e08ca9bc7afa84d619e27b1
    eef2e9a5190cc60733bc855e727dfba30039b2bb1a58c26c657df38ac0945c91
    d91fba0cb90e9549bed2652ff4ccbddc43c34322a27899585347705b95fa2fd5
    795ad4c382b8b82df272931588c53ecc71f7d15d4c26957cbd7ffbcf30de9ea8
    699e4510c9f2b13f98eb8797917efc56cb2e73f9aafdeb37a88219968c683d8d
    d789b27f6fe859229eb69bd13a2418465cff70e509ea2afbd6b6a625157cb8a6
)
h20_3d_shas=(
    7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963
    a08aa8ddbd9d6d9769fff56eab4a960cf25e7b0f300225844764d4f535408973
    bfb4efb1282b985f9df4c4de1a3dad95d295c75b4e00278dadc45bc593b78c7d
    83c349f6e845f645b92e3f69af92a67ec0272824d73017fbed09fa0454b33e54
    08673347c59b39bed9d95df41e0549dc1d5668a0848fb0bad0f3c27d9f564cd1
    213c33af638a3dc4e4dd26fd6a0f904827dee6905c1a2967959ec5e3af80e42a
    949d400de5a963ef0fc533ae7bc935f2d8190899f3546c2971b6ce1fd3f700d1
    7adb135f0aefbadd58db3ac11b0bc673d3facf0983bcfc8d93be54d1d88cae50
)
h20_dcp_shas=(
    d59b5aac182bd116dd9a86a9f9525b0fec531a559dfd572153c0a2a051c9e6e9
    4cee67e9d9f3cc04e26b5490324ab360a7e9312a17aeea65339aee9cd37c8d20
    9986e2291959afc991d7453c78aa3ccd7955d6fd11dde451d5c7c5cd1c046be6
    0be30d1deffe1fc71df8c0b6c74d431aac3b43e256a9c4f1b602c4ee8fe988e4
    251eeaf9bc296e28773c12b320c30843d6bf6642ebdc24dc8eb775bf1af6d156
    1a3fc813cdfaaf69152e56ee5d38ea907393d93aac581ba9450f4a197489ec06
    cf116e1f18162bec55eaa3a7ac33879395dbd5b720c8b4f7e55e970504885349
    b2637f14e531a73a91793b736f34448c1dc3cf31c5ad87427070f23958d78da8
)

for h20_probe workload delivery_mode expect_word4 in \
    gfx-agx-g14-stream-cycle stream-cycle none none \
    gfx-agx-g14-stream-cycle-dcp stream-cycle-dcp display-cycle 256 \
    gfx-agx-g14-stream-live-dcp stream-live-dcp live-cycle 0; do
    result=$(run_h26_gfx "$h20_probe" "$inputs")
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    for index in 0 1; do
        slot=$((index + 1))
        uat=$index.gfxUAT
        kicks=$index.gfxSGXKicks
        bridge=$index.gfxG14Bridge
        dcp=$bridge.dcpMultiFrameScanout
        [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
        [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
        [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
        [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
        [[ $(read_gfx_observation "$index.receivedByAP") == 33 && $(read_gfx_observation "$index.receivedByIOP") == 17 ]]
        [[ $(read_gfx_observation "$index.io") == 149 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 2135 ]]
        [[ $(read_gfx_observation "$kicks.cdmKicks") == 8 && $(read_gfx_observation "$kicks.vdmKicks") == 8 && $(read_gfx_observation "$kicks.render3DKicks") == 8 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 24 ]]
        [[ $(read_gfx_observation "$kicks.observedCDMSlots") == 8 && $(read_gfx_observation "$kicks.observedCDMSlots.0") == 0 && $(read_gfx_observation "$kicks.observedCDMSlots.7") == 0 ]]
        [[ $(read_gfx_observation "$bridge.workload") == $workload && $(read_gfx_observation "$bridge.status") == completed ]]
        [[ $(read_gfx_observation "$bridge.computeDispatches") == 8 && $(read_gfx_observation "$bridge.renderFrames") == 8 && $(read_gfx_observation "$bridge.attachmentRangeReleased") == true ]]
        for fidx in 0 1 2 3 4 5 6 7; do
            fslot=$((fidx + 1))
            if (( fidx % 2 == 0 )); then
                expect_agx=0x100010000
                expect_dcp=0x900010000
            else
                expect_agx=0x100020000
                expect_dcp=0x901010000
            fi
            [[ $(read_gfx_observation "$bridge.renderTargetAddresses.$fidx") == $expect_agx ]]
            [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.$fidx") == ${h20_cl_shas[$fslot]} ]]
            [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.$fidx") == ${h20_3d_shas[$fslot]} ]]
            if [[ $delivery_mode != none ]]; then
                [[ $(read_gfx_observation "$dcp.swaps.$fidx.frameIndex") == $fidx && $(read_gfx_observation "$dcp.swaps.$fidx.swapID") == $fslot ]]
                [[ $(read_gfx_observation "$dcp.swaps.$fidx.sequence") == $((8 + fidx * 3)) ]]
                [[ $(read_gfx_observation "$dcp.swaps.$fidx.agxRenderTargetAddress") == $expect_agx ]]
                [[ $(read_gfx_observation "$dcp.swaps.$fidx.agxRenderSHA256") == ${h20_3d_shas[$fslot]} ]]
                [[ $(read_gfx_observation "$dcp.swaps.$fidx.dcpBufferIndex") == $((fidx % 2)) && $(read_gfx_observation "$dcp.swaps.$fidx.dcpLayerAddress") == $expect_dcp ]]
                [[ $(read_gfx_observation "$dcp.swaps.$fidx.planeProgrammed") == true && $(read_gfx_observation "$dcp.swaps.$fidx.planeWrites") == $((fidx == 0 ? 35 : 34)) ]]
                [[ $(read_gfx_observation "$dcp.swaps.$fidx.planeFirstAddress") == $expect_dcp && $(read_gfx_observation "$dcp.swaps.$fidx.planeSecondAddress") == $expect_dcp ]]
                [[ $(read_gfx_observation "$dcp.swaps.$fidx.swapEndResult") == 0 && $(read_gfx_observation "$dcp.swaps.$fidx.checkedBytes") == 10183680 && $(read_gfx_observation "$dcp.swaps.$fidx.bytesMatched") == true ]]
                [[ $(read_gfx_observation "$dcp.swaps.$fidx.scanoutSHA256") == ${h20_dcp_shas[$fslot]} ]]
                if [[ $delivery_mode == live-cycle ]]; then
                    expect_before=$( (( fidx < 7 )) && print true || print false )
                    [[ $(read_gfx_observation "$dcp.swaps.$fidx.presentedBeforeNextAGXDoorbell") == $expect_before ]]
                else
                    ! print -r -- "$result" | plutil -extract "$dcp.swaps.$fidx.presentedBeforeNextAGXDoorbell" raw -o - - >/dev/null 2>&1
                fi
            fi
        done
        [[ $(read_gfx_observation "$uat.computeRingReadPointer") == 8 && $(read_gfx_observation "$uat.taRingReadPointer") == 8 && $(read_gfx_observation "$uat.render3DRingReadPointer") == 8 ]]
        [[ $(read_gfx_observation "$uat.computeChannelReadPointer") == 8 && $(read_gfx_observation "$uat.taChannelReadPointer") == 16 && $(read_gfx_observation "$uat.render3DChannelReadPointer") == 16 ]]
        [[ $(read_gfx_observation "$uat.computeStamp64") == 0x800 && $(read_gfx_observation "$uat.workStamp64") == 0x900 && $(read_gfx_observation "$uat.render3DStamp64") == 0xa00 ]]
        [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 27 && $(read_gfx_observation "$uat.lastEventType") == 10 && $(read_gfx_observation "$uat.lastEventStamp64") == 0xa00 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 13 ]]
        if [[ $delivery_mode == none ]]; then
            ! print -r -- "$result" | plutil -extract "$dcp" raw -o - - >/dev/null 2>&1
        else
            [[ $(read_gfx_observation "$dcp.deliveryMode") == $delivery_mode && $(read_gfx_observation "$dcp.dcpStop") == wait && $(read_gfx_observation "$dcp.dcpChangedTextPages") == 0 ]]
            [[ $(read_gfx_observation "$dcp.afkPhase") == endReply && $(read_gfx_observation "$dcp.afkSequence") == 29 && $(read_gfx_observation "$dcp.txCursor") == 5248 && $(read_gfx_observation "$dcp.rxCursor") == 2752 ]]
            [[ $(read_gfx_observation "$dcp.displayIRQDelivered") == true && $(read_gfx_observation "$dcp.displayIRQInput") == bit10 ]]
            [[ $(read_gfx_observation "$dcp.swapEndWord4") == $expect_word4 && $(read_gfx_observation "$dcp.swapEndWord36") == 0 ]]
            [[ $(read_gfx_observation "$dcp.programmedPlanes") == 8 && $(read_gfx_observation "$dcp.totalCheckedBytes") == 81469440 && $(read_gfx_observation "$dcp.distinctScanoutFrames") == true ]]
        fi
        [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 132 && $(read_gfx_observation "$index.counterReads") == 74 ]]
        ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
        [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
    done
    print "$h20_probe verified 8-frame AGX Opcode-2 ring loop (24 kicks/IRQs, 2135 SGX IO, stamps 0x800/0x900/0xa00, delivery=$delivery_mode) in both members"
done

ta_preempt_trap_pcs=(0xffffff80000127ec 0xffffff80000127e8)
ta_preempt_trap_offsets=(75756 75752)
result=$(run_h26_gfx gfx-agx-g14-ta-preempt-trap "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    mmio=$index.gfxGuard.mmioAccess
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == memoryRead && $(read_gfx_observation "$index.syndrome") == 0x938a0006 ]]
    [[ $(read_gfx_observation "$index.pc") == ${ta_preempt_trap_pcs[$slot]} && $(read_gfx_observation "$index.pcOffset") == ${ta_preempt_trap_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x204016850 && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$mmio.virtualAddress") == 0xffffffa001036850 && $(read_gfx_observation "$mmio.physicalAddress") == 0x204016850 ]]
    [[ $(read_gfx_observation "$mmio.write") == false && $(read_gfx_observation "$mmio.width") == 4 && $(read_gfx_observation "$mmio.register") == 10 && $(read_gfx_observation "$mmio.instructionWord") == 0xb940014a ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 6 && $(read_gfx_observation "$index.receivedByIOP") == 11 ]]
    [[ $(read_gfx_observation "$index.io") == 89 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 163 ]]
    [[ $(read_gfx_observation "$kicks.vdmKicks") == 2 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == ta-preempt-trap && $(read_gfx_observation "$bridge.status") == idle ]]
    [[ $(read_gfx_observation "$uat.lowPriorityTARingReadPointer") == 1 && $(read_gfx_observation "$uat.taRingReadPointer") == 0 && $(read_gfx_observation "$uat.taChannelReadPointer") == 1 && $(read_gfx_observation "$uat.secondTAChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.preemptResumeFlag") == 0 && $(read_gfx_observation "$uat.preemptTimestampNonzero") == false && $(read_gfx_observation "$uat.preemptSavedState0") == 0x0 && $(read_gfx_observation "$uat.preemptSavedState1") == 0x0 ]]
    [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 0 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 11 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 31 && $(read_gfx_observation "$index.counterReads") == 25 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-ta-preempt-trap verified negative control: Priority-0 hiTA preempting in-flight Priority-1 loTA traps deterministically at 0x127ec/0x127e8 (32-bit R SGX +0x16850 VDM_KICK) on .submitG14 in both members"

result=$(run_h26_gfx gfx-agx-g14-ta-preempt-resume "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 9 && $(read_gfx_observation "$index.receivedByIOP") == 11 ]]
    [[ $(read_gfx_observation "$index.io") == 95 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 332 ]]
    [[ $(read_gfx_observation "$kicks.vdmKicks") == 3 && $(read_gfx_observation "$kicks.vdmPreempts") == 1 && $(read_gfx_observation "$kicks.vdmResumeKicks") == 1 ]]
    [[ $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 3 && $(read_gfx_observation "$kicks.gpuFaultIRQDeliveries") == 0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == ta-preempt-resume && $(read_gfx_observation "$bridge.status") == completed && $(read_gfx_observation "$bridge.vdmDispatches") == 2 ]]
    # Cryptographically verify inverted TA execution order: Priority-0 hiTA (0x100018000, 42de89f4...) completed FIRST, preempted Priority-1 loTA (0x100008000, d1e49687...) resumed via +0x16850=5 SECOND.
    [[ $(read_gfx_observation "$bridge.vdmDispatchAddresses.0") == 0x100018000 && $(read_gfx_observation "$bridge.vdmDispatchAddresses.1") == 0x100008000 ]]
    [[ $(read_gfx_observation "$bridge.vdmDispatchSHA256s.0") == 42de89f44bba53f28302f570aad7ffb42177408081a39ea95724bf57cb386a17 ]]
    [[ $(read_gfx_observation "$bridge.vdmDispatchSHA256s.1") == d1e496878f4e01418c83e98f0b71f037cf4f477be80a92f3e2b696b12ba8d201 ]]
    [[ $(read_gfx_observation "$uat.lowPriorityTARingReadPointer") == 1 && $(read_gfx_observation "$uat.taRingReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.taChannelReadPointer") == 1 && $(read_gfx_observation "$uat.secondTAChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.workFWStamp32") == 512 && $(read_gfx_observation "$uat.secondTAFWStamp32") == 768 && $(read_gfx_observation "$uat.workStamp64") == 0x200 ]]
    [[ $(read_gfx_observation "$uat.preemptResumeFlag") == 1 && $(read_gfx_observation "$uat.preemptTimestampNonzero") == true ]]
    [[ $(read_gfx_observation "$uat.preemptSavedState0") == 0x4832315441000001 && $(read_gfx_observation "$uat.preemptSavedState1") == 0x4832315441000002 ]]
    [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 3 && $(read_gfx_observation "$uat.eventType") == 1 && $(read_gfx_observation "$uat.secondEventType") == 10 && $(read_gfx_observation "$uat.lastEventType") == 10 && $(read_gfx_observation "$uat.lastEventStamp64") == 0x200 ]]
    [[ $(read_gfx_observation "$uat.sharedDataChangedPages") == 12 && $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 43 && $(read_gfx_observation "$index.counterReads") == 29 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 20 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-ta-preempt-resume verified cross-priority TA preemption (+0x168b0), FinishTA -0x1a0 rewind & +0x16958/+0x16950 save/restore (resumeFlag=1), inverted completion (hiTA 0x100018000 first -> loTA 0x100008000 resumed via +0x16850=5 second) in both members"

r3d_preempt_trap_pcs=(0xffffff80000125c0 0xffffff80000125bc)
r3d_preempt_trap_offsets=(75200 75196)
result=$(run_h26_gfx gfx-agx-g14-3d-preempt-trap "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    mmio=$index.gfxGuard.mmioAccess
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == memoryRead && $(read_gfx_observation "$index.syndrome") == 0x93890006 ]]
    [[ $(read_gfx_observation "$index.pc") == ${r3d_preempt_trap_pcs[$slot]} && $(read_gfx_observation "$index.pcOffset") == ${r3d_preempt_trap_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.accessIPA") == 0x204010040 && $(read_gfx_observation "$index.power") == online ]]
    [[ $(read_gfx_observation "$mmio.virtualAddress") == 0xffffffa001030040 && $(read_gfx_observation "$mmio.physicalAddress") == 0x204010040 ]]
    [[ $(read_gfx_observation "$mmio.write") == false && $(read_gfx_observation "$mmio.width") == 4 && $(read_gfx_observation "$mmio.register") == 9 && $(read_gfx_observation "$mmio.instructionWord") == 0xb9400129 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 8 && $(read_gfx_observation "$index.receivedByIOP") == 11 ]]
    [[ $(read_gfx_observation "$index.io") == 93 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 344 ]]
    [[ $(read_gfx_observation "$kicks.vdmKicks") == 2 && $(read_gfx_observation "$kicks.render3DKicks") == 2 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 2 ]]
    [[ $(read_gfx_observation "$bridge.workload") == 3d-preempt-trap && $(read_gfx_observation "$bridge.status") == ta-staged && $(read_gfx_observation "$bridge.vdmDispatches") == 2 ]]
    [[ $(read_gfx_observation "$uat.lowPriority3DRingReadPointer") == 1 && $(read_gfx_observation "$uat.render3DRingReadPointer") == 0 && $(read_gfx_observation "$uat.render3DChannelReadPointer") == 2 && $(read_gfx_observation "$uat.second3DChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.workFWStamp32") == 512 && $(read_gfx_observation "$uat.render3DFWStamp32") == 0 && $(read_gfx_observation "$uat.second3DFWStamp32") == 0 ]]
    [[ $(read_gfx_observation "$uat.preemptResumeFlag") == 0 && $(read_gfx_observation "$uat.preemptTimestampNonzero") == false && $(read_gfx_observation "$uat.eventRingWritePointer") == 2 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 14 ]]
    [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 39 && $(read_gfx_observation "$index.counterReads") == 28 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-3d-preempt-trap verified negative control: Priority-0 hi3D preempting in-flight Priority-1 lo3D traps deterministically at 0x125c0/0x125bc (32-bit R SGX +0x10040 ISP_KICK) on .submitG14 in both members"

result=$(run_h26_gfx gfx-agx-g14-3d-preempt-resume "$inputs")
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    slot=$((index + 1))
    uat=$index.gfxUAT
    kicks=$index.gfxSGXKicks
    bridge=$index.gfxG14Bridge
    [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
    [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
    [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
    [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
    [[ $(read_gfx_observation "$index.receivedByAP") == 11 && $(read_gfx_observation "$index.receivedByIOP") == 11 ]]
    [[ $(read_gfx_observation "$index.io") == 99 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 581 ]]
    [[ $(read_gfx_observation "$kicks.vdmKicks") == 2 && $(read_gfx_observation "$kicks.render3DKicks") == 3 && $(read_gfx_observation "$kicks.render3DPreempts") == 1 && $(read_gfx_observation "$kicks.render3DResumeKicks") == 1 ]]
    [[ $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 5 && $(read_gfx_observation "$kicks.gpuFaultIRQDeliveries") == 0 ]]
    [[ $(read_gfx_observation "$bridge.workload") == 3d-preempt-resume && $(read_gfx_observation "$bridge.status") == completed && $(read_gfx_observation "$bridge.vdmDispatches") == 2 && $(read_gfx_observation "$bridge.renderFrames") == 2 && $(read_gfx_observation "$bridge.attachmentRangeReleased") == true ]]
    # Cryptographically verify inverted 3D render order: Priority-0 hi3D (0x100020000, a08aa8dd...) completed FIRST, preempted Priority-1 lo3D (0x100010000, 7affec9e...) resumed via 0x17be8 (+0x10038 |= 0x10) SECOND.
    [[ $(read_gfx_observation "$bridge.renderTargetAddresses.0") == 0x100020000 && $(read_gfx_observation "$bridge.renderTargetAddresses.1") == 0x100010000 ]]
    [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.0") == a08aa8ddbd9d6d9769fff56eab4a960cf25e7b0f300225844764d4f535408973 ]]
    [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.1") == 7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963 ]]
    [[ $(read_gfx_observation "$uat.lowPriority3DRingReadPointer") == 1 && $(read_gfx_observation "$uat.render3DRingReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.render3DChannelReadPointer") == 2 && $(read_gfx_observation "$uat.second3DChannelReadPointer") == 1 ]]
    [[ $(read_gfx_observation "$uat.workFWStamp32") == 512 && $(read_gfx_observation "$uat.render3DFWStamp32") == 768 && $(read_gfx_observation "$uat.render3DStamp64") == 0x300 && $(read_gfx_observation "$uat.second3DFWStamp32") == 1024 ]]
    [[ $(read_gfx_observation "$uat.preemptResumeFlag") == 1 && $(read_gfx_observation "$uat.preemptTimestampNonzero") == true ]]
    [[ $(read_gfx_observation "$uat.preemptSavedState0") == 0x4832313344000001 && $(read_gfx_observation "$uat.preemptSavedState1") == 0x4832313344000002 ]]
    [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 5 && $(read_gfx_observation "$uat.lastEventType") == 10 && $(read_gfx_observation "$uat.lastEventPayload") == 0x4831343344000001 && $(read_gfx_observation "$uat.lastEventStamp64") == 0x300 ]]
    [[ $(read_gfx_observation "$uat.sharedDataChangedPages") == 14 && $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 51 && $(read_gfx_observation "$index.counterReads") == 32 ]]
    ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
    [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
done
print "gfx-agx-g14-3d-preempt-resume verified cross-priority 3D preemption (+0x16020), Finish3D -0x1b8 rewind & +0x16908/+0x168d8 save -> Start3D 0x17be8 (+0x10038 |= 0x10) restore, inverted 3D render (hi3D 0x100020000 a08aa8dd... first -> lo3D 0x100010000 7affec9e... second) in both members"

for h21_probe workload delivery_mode expect_word4 in \
    gfx-agx-g14-stream-wrap stream-wrap none none \
    gfx-agx-g14-stream-wrap-dcp stream-wrap-dcp display-stream 256 \
    gfx-agx-g14-stream-wrap-live-dcp stream-wrap-live-dcp live-stream-wrap 0; do
    result=$(run_h26_gfx "$h21_probe" "$inputs")
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    for index in 0 1; do
        slot=$((index + 1))
        uat=$index.gfxUAT
        kicks=$index.gfxSGXKicks
        bridge=$index.gfxG14Bridge
        dcp=$bridge.dcpMultiFrameScanout
        [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
        [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
        [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
        [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
        [[ $(read_gfx_observation "$index.receivedByAP") == 201 && $(read_gfx_observation "$index.receivedByIOP") == 73 ]]
        [[ $(read_gfx_observation "$index.io") == 597 && $(read_gfx_observation "$index.fifoIO") == 824 && $(read_gfx_observation "$index.gfxCPUIO") == 4 && $(read_gfx_observation "$index.gfxFenderIO") == 21 && $(read_gfx_observation "$index.gfxSGXIO") == 16359 ]]
        [[ $(read_gfx_observation "$kicks.cdmKicks") == 64 && $(read_gfx_observation "$kicks.vdmKicks") == 64 && $(read_gfx_observation "$kicks.render3DKicks") == 64 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 192 ]]
        [[ $(read_gfx_observation "$kicks.observedCDMSlots") == 64 && $(read_gfx_observation "$kicks.observedCDMSlots.0") == 0 && $(read_gfx_observation "$kicks.observedCDMSlots.63") == 0 ]]
        [[ $(read_gfx_observation "$bridge.workload") == $workload && $(read_gfx_observation "$bridge.status") == completed ]]
        [[ $(read_gfx_observation "$bridge.computeDispatches") == 64 && $(read_gfx_observation "$bridge.renderFrames") == 64 && $(read_gfx_observation "$bridge.attachmentRangeReleased") == true ]]
        # Spot-check frames 0, 31 (TX[255]), 32 (TX[0] post-wrap), and 63 (final Frame 64).
        [[ $(read_gfx_observation "$bridge.renderTargetAddresses.0") == 0x100010000 && $(read_gfx_observation "$bridge.renderTargetAddresses.31") == 0x100020000 && $(read_gfx_observation "$bridge.renderTargetAddresses.32") == 0x100010000 && $(read_gfx_observation "$bridge.renderTargetAddresses.63") == 0x100020000 ]]
        [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.0") == 0ce0d2b41128beb62e4609766a2697fa892c363b46a7282a31549b7e5408b142 ]]
        [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.31") == 46c28c306066d54935e3bf2b2490faf579fc2a8b6dd649278451c1b62618b567 ]]
        [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.32") == 7ae75b4b5a2c33138acc542f6175a05697ba440b7e7174acca5528be9e132df9 ]]
        [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.63") == ac35ee4405676485a16fdb5916be9bc6f3a416f9e9c7384e5b7ac516e78038e0 ]]
        [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.0") == 7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963 ]]
        [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.31") == ae2b1e0439febf140af15fa1bd504b17e46e94dd45cc1b28e8388962f470f6be ]]
        [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.32") == 78778c44cd713d8844e0a160bb6764cc9e1ac3a98b946fe25164b0f2c9097416 ]]
        [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.63") == 420a166e20cc13669b8027c417d162b7afc5bee3e3cb66fc2543872de3878bf0 ]]
        # Verify TX ring wrap (224->255->0->32), 32-entry cmdRing wrap (2x/4x/4x -> 0), and 256-entry Event RX ring wrap (128->255->0->67).
        [[ $(read_gfx_observation "$uat.computeRingReadPointer") == 32 && $(read_gfx_observation "$uat.taRingReadPointer") == 32 && $(read_gfx_observation "$uat.render3DRingReadPointer") == 32 ]]
        [[ $(read_gfx_observation "$uat.computeChannelReadPointer") == 0 && $(read_gfx_observation "$uat.taChannelReadPointer") == 0 && $(read_gfx_observation "$uat.render3DChannelReadPointer") == 0 ]]
        [[ $(read_gfx_observation "$uat.computeStamp64") == 0x4000 && $(read_gfx_observation "$uat.workStamp64") == 0x4100 && $(read_gfx_observation "$uat.render3DStamp64") == 0x4200 ]]
        [[ $(read_gfx_observation "$uat.eventRingReadPointer") == 128 && $(read_gfx_observation "$uat.eventRingWritePointer") == 67 && $(read_gfx_observation "$uat.lastEventType") == 10 && $(read_gfx_observation "$uat.lastEventStamp64") == 0x4200 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 14 ]]
        if [[ $delivery_mode == none ]]; then
            ! print -r -- "$result" | plutil -extract "$dcp" raw -o - - >/dev/null 2>&1
        else
            [[ $(read_gfx_observation "$dcp.deliveryMode") == $delivery_mode && $(read_gfx_observation "$dcp.dcpStop") == wait && $(read_gfx_observation "$dcp.dcpChangedTextPages") == 0 ]]
            [[ $(read_gfx_observation "$dcp.afkPhase") == endReply && $(read_gfx_observation "$dcp.afkSequence") == 197 && $(read_gfx_observation "$dcp.txCursor") == 5184 && $(read_gfx_observation "$dcp.rxCursor") == 896 ]]
            [[ $(read_gfx_observation "$dcp.afkTXWraps") == 2 && $(read_gfx_observation "$dcp.afkRXWraps") == 1 ]]
            [[ $(read_gfx_observation "$dcp.displayIRQDelivered") == true && $(read_gfx_observation "$dcp.displayIRQInput") == bit10 ]]
            [[ $(read_gfx_observation "$dcp.swapEndWord4") == $expect_word4 && $(read_gfx_observation "$dcp.swapEndWord36") == 0 ]]
            [[ $(read_gfx_observation "$dcp.programmedPlanes") == 64 && $(read_gfx_observation "$dcp.totalCheckedBytes") == 651755520 && $(read_gfx_observation "$dcp.distinctScanoutFrames") == true ]]
            [[ $(read_gfx_observation "$dcp.swaps") == 64 ]]
            [[ $(read_gfx_observation "$dcp.swaps.0.scanoutSHA256") == d59b5aac182bd116dd9a86a9f9525b0fec531a559dfd572153c0a2a051c9e6e9 && $(read_gfx_observation "$dcp.swaps.0.bytesMatched") == true ]]
            [[ $(read_gfx_observation "$dcp.swaps.31.scanoutSHA256") == 6ca9a4cc66b5122e5618750a77245e72ae1a2d7bbfa5b68b849b1de5b8e15598 && $(read_gfx_observation "$dcp.swaps.31.bytesMatched") == true ]]
            [[ $(read_gfx_observation "$dcp.swaps.32.scanoutSHA256") == 826f0d38b10456f57eb531e36684618a853ca88659b68908654126a820be7b65 && $(read_gfx_observation "$dcp.swaps.32.bytesMatched") == true ]]
            [[ $(read_gfx_observation "$dcp.swaps.63.scanoutSHA256") == 9fa032f372619ef77653b579ead17354d4cb3a2fc3fb1e90cffb9482383385da && $(read_gfx_observation "$dcp.swaps.63.bytesMatched") == true ]]
            if [[ $delivery_mode == live-stream-wrap ]]; then
                [[ $(read_gfx_observation "$dcp.swaps.0.presentedBeforeNextAGXDoorbell") == true && $(read_gfx_observation "$dcp.swaps.62.presentedBeforeNextAGXDoorbell") == true && $(read_gfx_observation "$dcp.swaps.63.presentedBeforeNextAGXDoorbell") == false ]]
            else
                ! print -r -- "$result" | plutil -extract "$dcp.swaps.0.presentedBeforeNextAGXDoorbell" raw -o - - >/dev/null 2>&1
            fi
        fi
        [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == 860 && $(read_gfx_observation "$index.counterReads") == 410 ]]
        ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
        [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
    done
    print "$h21_probe verified 64-frame AGX wraparound stream (TX 224->32, cmdRing ->0, EventRX 128->67, 192 kicks/IRQs, 16359 SGX IO, stamps 0x4000/0x4100/0x4200, delivery=$delivery_mode) in both members"
done

for h22_probe workload expect_resets expect_epoch expect_rejected expect_ap expect_iop expect_io expect_fifo expect_cpuio expect_fender expect_svcs expect_cnt expect_agx_trans in \
    gfx-agx-g14-hv-sink hv-sink 0 1 0 15 11 101 80 4 21 54 38 5 \
    gfx-agx-g14-hv-power-reset hv-power-reset 1 2 1 20 17 168 117 6 23 62 52 10; do
    result=$(run_h26_gfx "$h22_probe" "$inputs")
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    for index in 0 1; do
        slot=$((index + 1))
        uat=$index.gfxUAT
        kicks=$index.gfxSGXKicks
        bridge=$index.gfxG14Bridge
        dcp=$bridge.dcpMultiFrameScanout
        hv=$bridge.hvRuntimeIntegration
        topo=$hv.topology
        [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
        [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
        [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
        [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
        [[ $(read_gfx_observation "$index.receivedByAP") == $expect_ap && $(read_gfx_observation "$index.receivedByIOP") == $expect_iop ]]
        [[ $(read_gfx_observation "$index.io") == $expect_io && $(read_gfx_observation "$index.fifoIO") == $expect_fifo ]]
        [[ $(read_gfx_observation "$index.gfxCPUIO") == $expect_cpuio && $(read_gfx_observation "$index.gfxFenderIO") == $expect_fender && $(read_gfx_observation "$index.gfxSGXIO") == 611 ]]
        if (( expect_resets == 0 )); then
            ! print -r -- "$result" | plutil -extract "$index.coldResets" raw -o - - >/dev/null 2>&1
        else
            [[ $(read_gfx_observation "$index.coldResets") == $expect_resets ]]
            [[ $(read_gfx_observation "$index.gfxGuard.resumeConfigCall") == 6700 && $(read_gfx_observation "$index.gfxGuard.resumeConfigReturnedTo") == 6704 ]]
            [[ $(read_gfx_observation "$index.gfxGuard.uatCommands") == 2 && $(read_gfx_observation "$index.gfxGuard.uatCommands.0.command") == 2 && $(read_gfx_observation "$index.gfxGuard.uatCommands.1.command") == 3 ]]
        fi
        [[ $(read_gfx_observation "$kicks.cdmKicks") == 2 && $(read_gfx_observation "$kicks.vdmKicks") == 2 && $(read_gfx_observation "$kicks.render3DKicks") == 2 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 6 ]]
        [[ $(read_gfx_observation "$bridge.workload") == $workload && $(read_gfx_observation "$bridge.status") == completed ]]
        [[ $(read_gfx_observation "$bridge.computeDispatches") == 2 && $(read_gfx_observation "$bridge.renderFrames") == 2 && $(read_gfx_observation "$bridge.attachmentRangeReleased") == true ]]
        [[ $(read_gfx_observation "$bridge.renderTargetAddresses.0") == 0x100010000 && $(read_gfx_observation "$bridge.renderTargetAddresses.1") == 0x100020000 ]]
        [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.0") == 0ce0d2b41128beb62e4609766a2697fa892c363b46a7282a31549b7e5408b142 ]]
        [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.1") == 69bafd32621c3d40ec1eedefa8a0d77446c292ab0f57c62fa95210521f155302 ]]
        [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.0") == 7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963 ]]
        [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.1") == a08aa8ddbd9d6d9769fff56eab4a960cf25e7b0f300225844764d4f535408973 ]]
        [[ $(read_gfx_observation "$uat.computeRingReadPointer") == 2 && $(read_gfx_observation "$uat.taRingReadPointer") == 2 && $(read_gfx_observation "$uat.render3DRingReadPointer") == 2 ]]
        [[ $(read_gfx_observation "$uat.computeChannelReadPointer") == 2 && $(read_gfx_observation "$uat.taChannelReadPointer") == 4 && $(read_gfx_observation "$uat.render3DChannelReadPointer") == 4 ]]
        [[ $(read_gfx_observation "$uat.computeStamp64") == 0x200 && $(read_gfx_observation "$uat.workStamp64") == 0x300 && $(read_gfx_observation "$uat.render3DStamp64") == 0x400 ]]
        [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 9 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 13 ]]
        [[ $(read_gfx_observation "$dcp.deliveryMode") == live-stream && $(read_gfx_observation "$dcp.dcpStop") == wait && $(read_gfx_observation "$dcp.dcpChangedTextPages") == 0 ]]
        [[ $(read_gfx_observation "$dcp.afkPhase") == endReply && $(read_gfx_observation "$dcp.afkSequence") == 11 && $(read_gfx_observation "$dcp.txCursor") == 1792 && $(read_gfx_observation "$dcp.rxCursor") == 1216 ]]
        [[ $(read_gfx_observation "$dcp.swapEndWord4") == 0 && $(read_gfx_observation "$dcp.swapEndWord36") == 0 ]]
        [[ $(read_gfx_observation "$dcp.programmedPlanes") == 2 && $(read_gfx_observation "$dcp.totalCheckedBytes") == 20367360 && $(read_gfx_observation "$dcp.distinctScanoutFrames") == true ]]
        [[ $(read_gfx_observation "$dcp.swaps.0.scanoutSHA256") == d59b5aac182bd116dd9a86a9f9525b0fec531a559dfd572153c0a2a051c9e6e9 ]]
        [[ $(read_gfx_observation "$dcp.swaps.1.scanoutSHA256") == 4cee67e9d9f3cc04e26b5490324ab360a7e9312a17aeea65339aee9cd37c8d20 ]]
        [[ $(read_gfx_observation "$topo.boardModel") == "iPhone14,4 (D16AP)" && $(read_gfx_observation "$topo.domains") == 3 ]]
        [[ $(read_gfx_observation "$topo.requiresIsolatedCoprocessorVMs") == true && $(read_gfx_observation "$topo.usesUserspaceAIC2") == true ]]
        [[ $(read_gfx_observation "$topo.sgxSuperApertureContainsGFXASC") == true && $(read_gfx_observation "$topo.dartDisplaySharedFaultIRQ") == 469 ]]
        [[ $(read_gfx_observation "$topo.mmioWindowsDisjoint") == true && $(read_gfx_observation "$topo.aicInterruptsDisjoint") == true ]]
        [[ $(read_gfx_observation "$hv.agxColdResets") == $expect_resets && $(read_gfx_observation "$hv.agxHardResets") == 0 ]]
        [[ $(read_gfx_observation "$hv.agxEpoch") == $expect_epoch && $(read_gfx_observation "$hv.displayEpoch") == $expect_epoch ]]
        [[ $(read_gfx_observation "$hv.agxTransitions") == $expect_agx_trans && $(read_gfx_observation "$hv.dcpTransitions") == 6 ]]
        [[ $(read_gfx_observation "$hv.finalAGXState") == agxActive && $(read_gfx_observation "$hv.finalDCPState") == scanningOut ]]
        [[ $(read_gfx_observation "$hv.hostSinkPowered") == true && $(read_gfx_observation "$hv.hostSinkUIVisible") == false ]]
        [[ $(read_gfx_observation "$hv.hostSinkWidth") == 1080 && $(read_gfx_observation "$hv.hostSinkHeight") == 2340 ]]
        [[ $(read_gfx_observation "$hv.hostSinkAcceptedFrames") == 2 && $(read_gfx_observation "$hv.hostSinkRejectedFrames") == $expect_rejected ]]
        [[ $(read_gfx_observation "$hv.publications") == 2 ]]
        [[ $(read_gfx_observation "$hv.publications.0.agxEpoch") == 1 && $(read_gfx_observation "$hv.publications.0.displayEpoch") == 1 ]]
        [[ $(read_gfx_observation "$hv.publications.1.agxEpoch") == $expect_epoch && $(read_gfx_observation "$hv.publications.1.displayEpoch") == $expect_epoch ]]
        [[ $(read_gfx_observation "$hv.publications.0.dcpPlaneAddress") == 0x900010000 && $(read_gfx_observation "$hv.publications.0.bytesMatchedScanout") == true && $(read_gfx_observation "$hv.publications.0.cgImageExported") == true ]]
        [[ $(read_gfx_observation "$hv.publications.1.dcpPlaneAddress") == 0x901010000 && $(read_gfx_observation "$hv.publications.1.bytesMatchedScanout") == true && $(read_gfx_observation "$hv.publications.1.cgImageExported") == true ]]
        [[ $(read_gfx_observation "$hv.publications.0.exportedPixelSHA256") == 64fca874c02425f482a9121f5aecb36d037c14777580a6b41e2eae7e1d136bfe ]]
        [[ $(read_gfx_observation "$hv.publications.1.exportedPixelSHA256") == cb2465c3ba7809b2e20d76860e2ee3afee9e0e387fdaffbc37544049cfb477f2 ]]
        if [[ $(read_gfx_observation "$hv.publications.0.iosurfaceExported") == true ]]; then
            [[ $(read_gfx_observation "$hv.publications.0.iosurfaceBytesPerRow") == 4352 && $(read_gfx_observation "$hv.publications.1.iosurfaceBytesPerRow") == 4352 ]]
            [[ $(read_gfx_observation "$hv.distinctIOSurfaceExportsVerified") == true ]]
        else
            [[ $(read_gfx_observation "$hv.distinctIOSurfaceExportsVerified") == false ]]
        fi
        ! print -r -- "$result" | plutil -extract "$hv.multiprocessCluster" raw -o - - >/dev/null 2>&1
        [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == $expect_svcs && $(read_gfx_observation "$index.counterReads") == $expect_cnt ]]
        ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
        [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
    done
    print "$h22_probe verified 3-domain D16AP runtime topology, live AGX+DCP -> VPhoneDisplaySink host export (resets=$expect_resets, epoch=$expect_epoch, rejected=$expect_rejected) in both members"
done

for h23_probe workload expect_resets expect_epoch expect_rejected expect_stale_worker expect_ap expect_iop expect_io expect_fifo expect_cpuio expect_fender expect_svcs expect_cnt expect_agx_trans in \
    gfx-agx-g14-hv-workers hv-workers 0 1 0 false 15 11 101 80 4 21 54 38 5 \
    gfx-agx-g14-hv-workers-reset hv-workers-reset 1 2 1 true 20 17 168 117 6 23 62 52 10; do
    result=$(run_h26_gfx "$h23_probe" "$inputs")
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    for index in 0 1; do
        slot=$((index + 1))
        uat=$index.gfxUAT
        kicks=$index.gfxSGXKicks
        bridge=$index.gfxG14Bridge
        dcp=$bridge.dcpMultiFrameScanout
        hv=$bridge.hvRuntimeIntegration
        topo=$hv.topology
        mp=$hv.multiprocessCluster
        [[ $(read_gfx_observation "$index.stop") == wait && $(read_gfx_observation "$index.pcOffset") == ${asc_fifo_wait_offsets[$slot]} ]]
        [[ $(read_gfx_observation "$index.wait.irqMasked") == true && $(read_gfx_observation "$index.wait.fiqMasked") == true ]]
        [[ $(read_gfx_observation "$index.wait.link") == ${asc_fifo_wait_links[$slot]} ]]
        [[ $(read_gfx_observation "$index.power") == online && $(read_gfx_observation "$index.pendingForIOP") == 0 && $(read_gfx_observation "$index.toAP") == 0 ]]
        [[ $(read_gfx_observation "$index.receivedByAP") == $expect_ap && $(read_gfx_observation "$index.receivedByIOP") == $expect_iop ]]
        [[ $(read_gfx_observation "$index.io") == $expect_io && $(read_gfx_observation "$index.fifoIO") == $expect_fifo ]]
        [[ $(read_gfx_observation "$index.gfxCPUIO") == $expect_cpuio && $(read_gfx_observation "$index.gfxFenderIO") == $expect_fender && $(read_gfx_observation "$index.gfxSGXIO") == 611 ]]
        if (( expect_resets == 0 )); then
            ! print -r -- "$result" | plutil -extract "$index.coldResets" raw -o - - >/dev/null 2>&1
        else
            [[ $(read_gfx_observation "$index.coldResets") == $expect_resets ]]
            [[ $(read_gfx_observation "$index.gfxGuard.resumeConfigCall") == 6700 && $(read_gfx_observation "$index.gfxGuard.resumeConfigReturnedTo") == 6704 ]]
            [[ $(read_gfx_observation "$index.gfxGuard.uatCommands") == 2 && $(read_gfx_observation "$index.gfxGuard.uatCommands.0.command") == 2 && $(read_gfx_observation "$index.gfxGuard.uatCommands.1.command") == 3 ]]
        fi
        [[ $(read_gfx_observation "$kicks.cdmKicks") == 2 && $(read_gfx_observation "$kicks.vdmKicks") == 2 && $(read_gfx_observation "$kicks.render3DKicks") == 2 && $(read_gfx_observation "$kicks.gpuIRQDeliveries") == 6 ]]
        [[ $(read_gfx_observation "$bridge.workload") == $workload && $(read_gfx_observation "$bridge.status") == completed ]]
        [[ $(read_gfx_observation "$bridge.computeDispatches") == 2 && $(read_gfx_observation "$bridge.renderFrames") == 2 && $(read_gfx_observation "$bridge.attachmentRangeReleased") == true ]]
        [[ $(read_gfx_observation "$bridge.renderTargetAddresses.0") == 0x100010000 && $(read_gfx_observation "$bridge.renderTargetAddresses.1") == 0x100020000 ]]
        [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.0") == 0ce0d2b41128beb62e4609766a2697fa892c363b46a7282a31549b7e5408b142 ]]
        [[ $(read_gfx_observation "$bridge.computeDispatchSHA256s.1") == 69bafd32621c3d40ec1eedefa8a0d77446c292ab0f57c62fa95210521f155302 ]]
        [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.0") == 7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963 ]]
        [[ $(read_gfx_observation "$bridge.renderFrameSHA256s.1") == a08aa8ddbd9d6d9769fff56eab4a960cf25e7b0f300225844764d4f535408973 ]]
        [[ $(read_gfx_observation "$uat.computeRingReadPointer") == 2 && $(read_gfx_observation "$uat.taRingReadPointer") == 2 && $(read_gfx_observation "$uat.render3DRingReadPointer") == 2 ]]
        [[ $(read_gfx_observation "$uat.computeChannelReadPointer") == 2 && $(read_gfx_observation "$uat.taChannelReadPointer") == 4 && $(read_gfx_observation "$uat.render3DChannelReadPointer") == 4 ]]
        [[ $(read_gfx_observation "$uat.computeStamp64") == 0x200 && $(read_gfx_observation "$uat.workStamp64") == 0x300 && $(read_gfx_observation "$uat.render3DStamp64") == 0x400 ]]
        [[ $(read_gfx_observation "$uat.eventRingWritePointer") == 9 && $(read_gfx_observation "$uat.sharedDataChangedPages") == 13 ]]
        [[ $(read_gfx_observation "$dcp.deliveryMode") == zero-copy-workers && $(read_gfx_observation "$dcp.dcpStop") == wait && $(read_gfx_observation "$dcp.dcpChangedTextPages") == 0 ]]
        [[ $(read_gfx_observation "$dcp.afkPhase") == endReply && $(read_gfx_observation "$dcp.afkSequence") == 11 && $(read_gfx_observation "$dcp.txCursor") == 1792 && $(read_gfx_observation "$dcp.rxCursor") == 1216 ]]
        [[ $(read_gfx_observation "$dcp.swapEndWord4") == 0 && $(read_gfx_observation "$dcp.swapEndWord36") == 0 ]]
        [[ $(read_gfx_observation "$dcp.programmedPlanes") == 2 && $(read_gfx_observation "$dcp.totalCheckedBytes") == 20367360 && $(read_gfx_observation "$dcp.distinctScanoutFrames") == true ]]
        [[ $(read_gfx_observation "$dcp.swaps.0.presentedBeforeNextAGXDoorbell") == true && $(read_gfx_observation "$dcp.swaps.1.presentedBeforeNextAGXDoorbell") == false ]]
        [[ $(read_gfx_observation "$dcp.swaps.0.scanoutSHA256") == d59b5aac182bd116dd9a86a9f9525b0fec531a559dfd572153c0a2a051c9e6e9 ]]
        [[ $(read_gfx_observation "$dcp.swaps.1.scanoutSHA256") == 4cee67e9d9f3cc04e26b5490324ab360a7e9312a17aeea65339aee9cd37c8d20 ]]
        [[ $(read_gfx_observation "$topo.boardModel") == "iPhone14,4 (D16AP)" && $(read_gfx_observation "$topo.domains") == 3 ]]
        [[ $(read_gfx_observation "$mp.workerProcessesSpawned") == 2 && $(read_gfx_observation "$mp.distinctWorkerPIDs") == true ]]
        [[ $(read_gfx_observation "$mp.gfxWorkerHVVMIsolated") == true && $(read_gfx_observation "$mp.dcpWorkerHVVMIsolated") == true ]]
        [[ $(read_gfx_observation "$mp.concurrentChildVMsVerified") == true ]]
        [[ $(read_gfx_observation "$mp.gfxMappedWritable") == true && $(read_gfx_observation "$mp.dcpMappedReadOnly") == true && $(read_gfx_observation "$mp.dcpROUpgradeRejected") == true ]]
        [[ $(read_gfx_observation "$mp.sharedDRAMBytes") == 33554432 && $(read_gfx_observation "$mp.sharedDRAMZeroCopyBytes") == 20367360 && $(read_gfx_observation "$mp.wirePixelBytes") == 0 ]]
        [[ $(read_gfx_observation "$mp.apBusPMGRGatesActivated") == 2 && $(read_gfx_observation "$mp.apBusPMGRGatesActivated.0") == 261 && $(read_gfx_observation "$mp.apBusPMGRGatesActivated.1") == 372 ]]
        [[ $(read_gfx_observation "$mp.apAIC2ClaimedIRQs") == 2 && $(read_gfx_observation "$mp.apAIC2ClaimedIRQs.0") == 455 && $(read_gfx_observation "$mp.apAIC2ClaimedIRQs.1") == 610 ]]
        [[ $(read_gfx_observation "$mp.staleWorkerScanoutRejected") == $expect_stale_worker ]]
        [[ $(read_gfx_observation "$hv.agxColdResets") == $expect_resets && $(read_gfx_observation "$hv.agxHardResets") == 0 ]]
        [[ $(read_gfx_observation "$hv.agxEpoch") == $expect_epoch && $(read_gfx_observation "$hv.displayEpoch") == $expect_epoch ]]
        [[ $(read_gfx_observation "$hv.agxTransitions") == $expect_agx_trans && $(read_gfx_observation "$hv.dcpTransitions") == 6 ]]
        [[ $(read_gfx_observation "$hv.finalAGXState") == agxActive && $(read_gfx_observation "$hv.finalDCPState") == scanningOut ]]
        [[ $(read_gfx_observation "$hv.hostSinkAcceptedFrames") == 2 && $(read_gfx_observation "$hv.hostSinkRejectedFrames") == $expect_rejected ]]
        [[ $(read_gfx_observation "$hv.publications.0.agxEpoch") == 1 && $(read_gfx_observation "$hv.publications.1.agxEpoch") == $expect_epoch ]]
        [[ $(read_gfx_observation "$hv.publications.0.exportedPixelSHA256") == 64fca874c02425f482a9121f5aecb36d037c14777580a6b41e2eae7e1d136bfe ]]
        [[ $(read_gfx_observation "$hv.publications.1.exportedPixelSHA256") == cb2465c3ba7809b2e20d76860e2ee3afee9e0e387fdaffbc37544049cfb477f2 ]]
        if [[ $(read_gfx_observation "$hv.publications.0.iosurfaceExported") == true ]]; then
            [[ $(read_gfx_observation "$hv.publications.0.iosurfaceBytesPerRow") == 4352 && $(read_gfx_observation "$hv.publications.1.iosurfaceBytesPerRow") == 4352 ]]
            [[ $(read_gfx_observation "$hv.distinctIOSurfaceExportsVerified") == true ]]
            [[ $(read_gfx_observation "$mp.usedMachMemoryEntry") == true ]]
        else
            [[ $(read_gfx_observation "$hv.distinctIOSurfaceExportsVerified") == false ]]
        fi
        [[ $(read_gfx_observation "$index.gfxGuard.el1SVCs") == $expect_svcs && $(read_gfx_observation "$index.counterReads") == $expect_cnt ]]
        ! print -r -- "$result" | plutil -extract "$index.crash" raw -o - - >/dev/null 2>&1
        [[ $(read_gfx_observation "$index.changedDataPages") == 21 && $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 5 ]]
    done
    print "$h23_probe verified 3-process (--gfx-worker + --dcp-worker + AP) zero-copy shared Mach DRAM scanout (wirePixelBytes=0, dcpROUpgradeRejected=true, resets=$expect_resets, epoch=$expect_epoch) in both members"
done
