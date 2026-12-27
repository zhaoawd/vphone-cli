#!/bin/zsh
set -euo pipefail

# Reproduce the M1 first exits. These are observations and never VM inputs.
lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"

function read_gfx_observation() {
    print -r -- "$result" | plutil -extract "$1" raw -o - -
}

function check_absent_gfx_field() {
    # JSON extraction also fails for present scalar values. Test the
    # key itself so that a wrong type or an explicit null fails too.
    if print -r -- "$result" | plutil -type "$1" - >/dev/null 2>&1; then
        print -u2 "Unexpected GFX observation at $1"
        exit 1
    fi
}

function check_gfx_change() {
    local earlier=$1 pending=$2 applied=$3 field value
    for field in kind source offset page address before after; do
        value=$(print -r -- "$earlier" | plutil -extract "$pending.$field" raw -o - -)
        [[ $(read_gfx_observation "$applied.$field") == "$value" ]]
    done
}

function describe_gfx_member() {
    local index=$1 field value
    local -a fields
    fields=("index=$index")
    for field in member stop pcOffset guestSyndrome guestFaultAddress gfxGuard.shadow.updates; do
        if value=$(read_gfx_observation "$index.$field" 2>/dev/null); then fields+=("$field=$value"); fi
    done
    print -ru2 -- "${(j: :)fields}"
}

function check_gfx_stop() {
    local mode=$1 index=$2 expected=$3
    if [[ $(read_gfx_observation "$index.stop") != "$expected" ]]; then
        print -u2 "$mode expected $expected at member index $index"
        describe_gfx_member "$index"
        exit 1
    fi
}

result=$("$lab" gfx-isolation)
isolation_control=$result
check_absent_gfx_field 4
for index priming syndrome in 0 none 0x93c18047 1 textAndData 0x93c1804f 2 tables 0x93c1804f 3 both 0x93c1804f; do
    [[ $(read_gfx_observation "$index.priming") == "$priming" ]]
    [[ $(read_gfx_observation "$index.tableWriteSyndrome") == "$syndrome" ]]
    [[ $(read_gfx_observation "$index.restrictions") == 11 && $(read_gfx_observation "$index.switches") == 4 ]]
    [[ $(read_gfx_observation "$index.textUnchanged") == true && $(read_gfx_observation "$index.tablesMatchModel") == true ]]
    [[ $(read_gfx_observation "$index.readOnlyAliases") == 8 && $(read_gfx_observation "$index.directWriteFaults") == 16 ]]
    [[ $(read_gfx_observation "$index.el1Denied") == 6 && $(read_gfx_observation "$index.gl1Allowed") == 6 ]]
done
print "gfx-isolation verified four initial access patterns, protected aliases and data and code access"

for probe in gfx-entry gfx-setup; do
    result=$("$lab" "$probe" "$inputs")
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

for probe in gfx-vectors gfx-tuning gfx-nested; do
    result=$("$lab" "$probe" "$inputs")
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
    result=$("$lab" "$probe" "$inputs")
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

result=$("$lab" gfx-dispatch "$inputs")
dispatch_control=$result
check_absent_gfx_field 2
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
    [[ $(read_gfx_observation "$guard_report.changes") == 0 && $(read_gfx_observation "$guard_report.pending.kind") == text ]]
    [[ $(read_gfx_observation "$index.guestFaultAddress") == $(printf '0xffffff8001fe%04x' $((0x8090 + index * 24))) ]]
    check_absent_gfx_field "$guard_report.stackFault"
    check_absent_gfx_field "$guard_report.shadow"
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

result=$("$lab" gfx-restrict "$inputs")
restrict_control=$result
check_absent_gfx_field 2
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    guard_report=$index.gfxGuard
    [[ $(read_gfx_observation "$index.stop") == guardedTableWrite && $(read_gfx_observation "$index.pcOffset") == 4608 ]]
    [[ $(read_gfx_observation "$index.vectorBase") == 0xffffff8000001000 && $(read_gfx_observation "$guard_report.returnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$index.guestSyndrome") == 0x9600004f ]]
    [[ $(read_gfx_observation "$index.guestFaultPC") == $(printf '0xffffff80%08x' $((0x48d68 + index * 0xc000))) ]]
    [[ $(read_gfx_observation "$guard_report.changes") == 1 ]]
    check_gfx_change "$dispatch_control" "$guard_report.pending" "$guard_report.changes.0"
    [[ $(read_gfx_observation "$index.guestFaultAddress") == $(printf '0xffffff8001fe%04x' $((0x80a8 + index * 24))) ]]
    [[ $(read_gfx_observation "$guard_report.pending.address") == $(read_gfx_observation "$index.guestFaultAddress") ]]
    [[ $(read_gfx_observation "$guard_report.pending.source") == $((0x48d68 + index * 0xc000)) ]]
    check_absent_gfx_field "$guard_report.stackFault"
    check_absent_gfx_field "$guard_report.shadow"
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

result=$("$lab" gfx-stack-page "$inputs")
stack_control=$result
check_absent_gfx_field 2
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
for index in 0 1; do
    guard_report=$index.gfxGuard
    [[ $(read_gfx_observation "$index.stop") == guardedStackWrite && $(read_gfx_observation "$index.pcOffset") == 4608 ]]
    [[ $(read_gfx_observation "$index.vectorBase") == 0xffffff8000001000 && $(read_gfx_observation "$guard_report.returnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$index.guestFaultPC") == $(printf '0xffffff80%08x' $((0x48d18 + index * 0xc000))) ]]
    [[ $(read_gfx_observation "$index.guestFaultAddress") == $(printf '0xffffff80%08x' $((0x57df4 + index * 0xc000))) ]]
    [[ $(read_gfx_observation "$guard_report.changes") == 2 ]]
    check_gfx_change "$dispatch_control" "$guard_report.pending" "$guard_report.changes.0"
    check_gfx_change "$restrict_control" "$guard_report.pending" "$guard_report.changes.1"
    [[ $(read_gfx_observation "$guard_report.changes.0.kind") == text && $(read_gfx_observation "$guard_report.changes.1.kind") == stack ]]
    [[ $(read_gfx_observation "$guard_report.changes.1.page") == $((0x54000 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$guard_report.changes.1.after") == $((0x200008000546c3 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$guard_report.stackFault") == 36 && $(read_gfx_observation "$index.guestSyndrome") == 0x9600004f ]]
    check_absent_gfx_field "$guard_report.pending"
    check_absent_gfx_field "$guard_report.shadow"
    [[ $(read_gfx_observation "$index.changedDataPages") == 10 ]]
    [[ $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 3 ]]
done
print "gfx-stack-page verified both GL1 page changes and the expected guardedStackWrite fault at SP +0x24"

result=$("$lab" gfx-shadow "$inputs")
check_absent_gfx_field 2
[[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
shadow_fault_pcs=(0xffffff80000402d8 0xffffff8000048a50)
for index in 0 1; do
    guard_report=$index.gfxGuard
    shadow=$guard_report.shadow
    check_absent_gfx_field "$guard_report.el1Fault"
    [[ $(read_gfx_observation "$guard_report.command") == 1 && $(read_gfx_observation "$guard_report.nextSelector") == 1 ]]
    [[ $(read_gfx_observation "$guard_report.request") == $((0x60d80 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$guard_report.changes") == 0 && $(read_gfx_observation "$guard_report.dataUnchanged") == true ]]
    [[ $(read_gfx_observation "$guard_report.shadowStoreSyndrome") == 0x93c8804f ]]
    [[ $(read_gfx_observation "$index.translationTable") == 0x0 ]]
    [[ $(read_gfx_observation "$index.translationTable1") == $(printf '0x%x' $((0x80007c000 + index * 0xc000))) ]]
    check_absent_gfx_field "$guard_report.pending"
    check_absent_gfx_field "$guard_report.stackFault"
    [[ $(read_gfx_observation "$index.stop") == guestSynchronous && $(read_gfx_observation "$index.pcOffset") == 8192 ]]
    [[ $(read_gfx_observation "$index.vectorBase") == 0xffffff8000002000 ]]
    [[ $(read_gfx_observation "$index.guestSyndrome") == 0x96000004 ]]
    [[ $(read_gfx_observation "$index.guestFaultAddress") == 0x40 ]]
    [[ $(read_gfx_observation "$index.guestFaultPC") == ${shadow_fault_pcs[$((index + 1))]} ]]
    [[ $(read_gfx_observation "$shadow.el1Root") == 0x800200000 && $(read_gfx_observation "$shadow.gl1Root") == 0x800220000 ]]
    [[ $(read_gfx_observation "$shadow.el1ASID") == 1 && $(read_gfx_observation "$shadow.gl1ASID") == 2 ]]
    [[ $(read_gfx_observation "$shadow.dispatcherReturnedTo") == 2712 ]]
    [[ $(read_gfx_observation "$shadow.el1RestrictedPages") == 11 && $(read_gfx_observation "$shadow.gl1WritableProtectedPages") == 10 ]]
    [[ $(read_gfx_observation "$shadow.updates") == 11 ]]
    for i in {0..10}; do
        entry=$shadow.updates.$i
        [[ $(read_gfx_observation "$entry.source") == $((0x48d68 + index * 0xc000)) ]]
        offset=$(read_gfx_observation "$entry.offset")
        [[ $(read_gfx_observation "$entry.address") == $(printf '0xffffff8001fe%04x' "$offset") ]]
    done
    for i in {0..7}; do
        physical=$((0x80007c000 + index * 0xc000 + i * 0x4000))
        [[ $(read_gfx_observation "$shadow.updates.$i.before") == $((physical | 0x6000000000044b)) ]]
        [[ $(read_gfx_observation "$shadow.updates.$i.after") == $((physical | 0x200000000004cb)) ]]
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
    for field in address before after offset source; do
        for i in 8 9; do
            if (( i == 8 )); then previous=$dispatch_control; else previous=$restrict_control; fi
            value=$(print -r -- "$previous" | plutil -extract "$guard_report.pending.$field" raw -o - -)
            [[ $(read_gfx_observation "$shadow.updates.$i.$field") == "$value" ]]
        done
    done
    [[ $(read_gfx_observation "$shadow.updates.10.before") == $((0x60000800058443 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$shadow.updates.10.after") == $((0x200008000586c3 + index * 0xc000)) ]]
    [[ $(read_gfx_observation "$shadow.updates.10.el1Before") == rw- && $(read_gfx_observation "$shadow.updates.10.el1After") == r-- ]]
    [[ $(read_gfx_observation "$shadow.updates.10.gl1Before") == rw- && $(read_gfx_observation "$shadow.updates.10.gl1After") == rw- ]]
    [[ $(read_gfx_observation "$index.changedDataPages") == 12 ]]
    [[ $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.tablePages") == 3 ]]
done
print "gfx-shadow checked 11 restrictions, returned to EL1 and stopped at guest FAR 0x40 in both members"

# Leave gfx-shadow unchanged. Run a second VM and compare the full
# report with its two optional observations removed.
shadow_control=$result
result=$("$lab" gfx-shadow-fault "$inputs")
for index in 0 1; do
    check_gfx_stop gfx-shadow-fault "$index" guestSynchronous
    if ! print -r -- "$result" | plutil -type "$index.gfxGuard.el1Fault" - >/dev/null; then
        print -u2 "Missing GFX EL1 observation for member $index at $(read_gfx_observation "$index.guestFaultPC")"
        exit 1
    fi
done
stripped=$(print -r -- "$result" | plutil -remove 0.gfxGuard.el1Fault -o - - \
    | plutil -remove 1.gfxGuard.el1Fault -o - - | plutil -convert xml1 -o - -)
[[ $stripped == "$(print -r -- "$shadow_control" | plutil -convert xml1 -o - -)" ]]
for index in 0 1; do
    fault=$index.gfxGuard.el1Fault
    offset=$((0x402d8 + index * 0x8778))
    [[ $(read_gfx_observation "$fault.faultPCOffset") == $offset ]]
    [[ $(read_gfx_observation "$fault.linkOffset") == $((offset - 0x118)) ]]
    [[ $(read_gfx_observation "$fault.epd0") == true && $(read_gfx_observation "$fault.ttbr0Base") == 0x0 ]]
    [[ $(read_gfx_observation "$fault.access.word") == 0xb940410a && $(read_gfx_observation "$fault.access.width") == 4 ]]
    [[ $(read_gfx_observation "$fault.access.baseRegister") == 8 && $(read_gfx_observation "$fault.access.targetRegister") == 10 ]]
    [[ $(read_gfx_observation "$fault.access.baseValue") == 0x0 && $(read_gfx_observation "$fault.access.offset") == 64 ]]
    [[ $(read_gfx_observation "$fault.access.computedAddress") == $(read_gfx_observation "$index.guestFaultAddress") ]]
    [[ $(read_gfx_observation "$fault.baseLoad.sourceOffset") == $((offset - 8)) ]]
    [[ $(read_gfx_observation "$fault.baseLoad.objectRegister") == 0 && $(read_gfx_observation "$fault.baseLoad.fieldOffset") == 8 ]]
    [[ $(read_gfx_observation "$fault.baseLoad.objectAddress") == $(printf '0xffffff80%08x' $((0xef2c8 + index * 0xc000))) ]]
    [[ $(read_gfx_observation "$fault.baseLoad.loadedValue") == 0x0 && $(read_gfx_observation "$fault.baseLoad.matchesBase") == true ]]
    [[ $(read_gfx_observation "$fault.platformParameters") == 4 ]]
    for i name width in 0 CpAd 8 1 WrAd 8 2 IOBA 8 3 IOSZ 4; do
        field=$fault.platformParameters.$i
        [[ $(read_gfx_observation "$field.tag") == $name && $(read_gfx_observation "$field.width") == $width ]]
        [[ $(read_gfx_observation "$field.value") == 0 ]]
    done
done
print "gfx-shadow-fault verified the terminal EL1 read, the current slot and four unset input fields"

# Isolate the two loader inputs. Neither probe may service MMIO.
for mode tag value in cpu-input CpAd 8690597888 wrapper-input WrAd 8694792192; do
    result=$("$lab" "gfx-$mode" "$inputs")
    check_absent_gfx_field 2
    [[ $(read_gfx_observation 0.member) == a000 && $(read_gfx_observation 1.member) == b000 ]]
    for index in 0 1; do
        report=$index.gfxGuard
        if [[ $mode == cpu-input ]]; then
            check_gfx_stop "gfx-$mode" "$index" guestSynchronous
        else
            check_gfx_stop "gfx-$mode" "$index" guardedMapRequest
        fi
        [[ $(read_gfx_observation "$index.tables.parameters") == 3 ]]
        [[ $(read_gfx_observation "$index.tables.parameters.2.tag") == "$tag" ]]
        [[ $(read_gfx_observation "$index.tables.parameters.2.initial") == 0 ]]
        [[ $(read_gfx_observation "$index.tables.parameters.2.value") == "$value" ]]
        [[ $(read_gfx_observation "$index.changedTextPages") == 0 && $(read_gfx_observation "$index.changedDataPages") == 12 ]]
        [[ $(read_gfx_observation "$index.tablePages") == 3 ]]
        check_absent_gfx_field "$index.io"
        check_absent_gfx_field "$index.toAP"
        [[ $(print -r -- "$result" | plutil -extract "$report.shadow" xml1 -o - -) == \
           "$(print -r -- "$shadow_control" | plutil -extract "$report.shadow" xml1 -o - -)" ]]
        if [[ $mode == cpu-input ]]; then
            check_absent_gfx_field "$report.mapRequests"
            [[ $(read_gfx_observation "$index.guestSyndrome") == 0x96000004 ]]
            [[ $(read_gfx_observation "$index.guestFaultPC") == ${shadow_fault_pcs[$((index + 1))]} ]]
            [[ $(read_gfx_observation "$index.guestFaultAddress") == 0x40 ]]
            [[ $(read_gfx_observation "$report.el1Fault.access.baseValue") == 0x0 ]]
            [[ $(read_gfx_observation "$report.el1Fault.baseLoad.loadedValue") == 0x0 ]]
            [[ $(read_gfx_observation "$report.el1Fault.platformParameters.0.value") == "$value" ]]
            [[ $(read_gfx_observation "$report.el1Fault.platformParameters.1.value") == 0 ]]
        else
            check_absent_gfx_field "$report.el1Fault"
            [[ $(read_gfx_observation "$index.pcOffset") == 2708 ]]
            [[ $(read_gfx_observation "$report.mapRequests") == 1 ]]
            request=$report.mapRequests.0
            [[ $(read_gfx_observation "$request.callOffset") == 2708 && $(read_gfx_observation "$request.command") == 16 ]]
            [[ $(read_gfx_observation "$request.requestOffset") == $((396144 + index * 0xc000)) ]]
            [[ $(read_gfx_observation "$request.physicalAddress") == 0x206400000 ]]
            [[ $(read_gfx_observation "$request.virtualAddress") == 0xffffff9100000000 ]]
            [[ $(read_gfx_observation "$request.pageCount") == 8 && $(read_gfx_observation "$request.flags") == 0x21b ]]
            check_absent_gfx_field "$request.returnedTo"
            check_absent_gfx_field "$request.result"
        fi
    done
    print "gfx-$mode checked the single $tag input without supplying a device response"
done
result=$shadow_control

# The first invocation of each mode has already passed its field checks.
# Compare complete reports before projecting the archived 13 columns.
function repeat_gfx_reports() {
    local -A controls counts
    controls[gfx-isolation]=$isolation_control
    controls[gfx-dispatch]=$dispatch_control
    controls[gfx-restrict]=$restrict_control
    controls[gfx-stack-page]=$stack_control
    controls[gfx-shadow]=$result
    local -a modes fields rows values args
    modes=(gfx-isolation gfx-dispatch gfx-restrict gfx-stack-page gfx-shadow)
    fields=(member stop guestSyndrome guestFaultPC guestFaultAddress changedTextPages changedDataPages tablePages
            gfxGuard.shadow.updates gfxGuard.shadow.dispatcherReturnedTo gfxGuard.shadow.el1RestrictedPages
            gfxGuard.shadow.gl1WritableProtectedPages vectorBase)
    local expected=884fead9cb4e3e1fee67c61c51a4d13532dea384f6f87913adbf4ad434a20941
    local mode field trial member digest result failed=0
    rows=()
    for mode in "${modes[@]}"; do counts[$mode]=0; done
    for ((trial=1; trial<=200; ++trial)); do
        for mode in "${modes[@]}"; do
            args=("$mode")
            if [[ $mode != gfx-isolation ]]; then args+=("$inputs"); fi
            if (( trial == 1 )); then
                result=${controls[$mode]}
            elif ! result=$("$lab" "${args[@]}"); then
                print -u2 "$mode failed on trial $trial"
                failed=1
                continue
            elif [[ $result != "${controls[$mode]}" ]]; then
                print -u2 "$mode report changed on trial $trial"
                if [[ $mode != gfx-isolation ]]; then
                    describe_gfx_member 0
                    describe_gfx_member 1
                fi
                # Keep a bounded diagnostic. The comparison already failed.
                diff -u <(print -r -- "${controls[$mode]}") <(print -r -- "$result") \
                    | sed -n '3,26p' >&2 || :
                failed=1
                continue
            fi
            counts[$mode]=$(( counts[$mode] + 1 ))
            if [[ $mode == gfx-shadow ]]; then
                for member in 0 1; do
                    values=()
                    for field in "${fields[@]}"; do
                        values+=("$(read_gfx_observation "$member.$field")")
                    done
                    rows+=("${(j:|:)values}")
                done
            fi
        done
        if (( trial % 100 == 0 )); then
            digest=$(printf '%s\n' "${rows[@]}" | shasum -a 256)
            if (( ${#rows} != 200 )) || [[ ${digest%% *} != "$expected" ]]; then
                print -u2 "gfx-shadow through trial $trial has ${#rows} rows in this group, SHA-256 ${digest%% *}"
                failed=1
            else
                print "gfx-shadow trials $((trial - 99)) to $trial matched the 200 archived member rows"
            fi
            rows=()
        fi
    done
    for mode in "${modes[@]}"; do print "$mode matched ${counts[$mode]} of 200 reports"; done
    (( failed == 0 ))
}

if [[ ${3:-} == --repeat ]]; then repeat_gfx_reports; fi
