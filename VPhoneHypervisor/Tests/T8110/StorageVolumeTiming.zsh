#!/bin/zsh
set -euo pipefail

# StorageVolume.zsh supplies a disposable image and the default 2/3/4-step reports.
lab=${1:a}
inputs=${2:a}
out=${3:a}
cd "${0:a:h}"
scratch=$(mktemp -d "$out/steps.XXXXXXXX")
image="$scratch/observed.img"
report="$scratch/observed.json"
errors="$scratch/rejected.err"
expected="$scratch/expected.plist"
observed="$scratch/observed.plist"
ready=$((0xDE71CE55))

function check_volume_steps() {
    local profile=$1 boot=$2 enable=$3 readSteps=$4
    local mode=storage-volume steps="$2,$3,$4" reason="" result=0
    if [[ $profile != volume ]]; then mode+="-$profile"; fi
    if (( boot > 4 )); then
        reason=boot
        (( ++bootTimeouts ))
    elif (( enable > 4 )); then
        reason=enable
        (( ++enableTimeouts ))
    elif (( readSteps > 4 )); then
        reason=read
        (( ++readTimeouts ))
    fi
    print -r -- "$mode --steps=$steps" > "$scratch/case"
    "$lab" "$mode" "$inputs" "$out/test.img" "$image" "--steps=$steps" > "$report" 2> "$errors" || result=$?
    if [[ -n $reason ]]; then
        [[ $result == 1 && ! -e "$image" && ! -s "$report" ]]
        grep -Fxq "vphone-t8110-lab: EL1 ANS $reason timeout after 4 steps" "$errors"
        return
    fi

    # Each boot or enable wait adds a status read. Waiting for an IRQ adds no MMIO.
    [[ $result == 0 && ! -s "$errors" ]]
    cmp "$out/readback.img" "$image"
    local base=$(plutil -extract mmio raw -o - "$out/$profile.json")
    local bootStatus="[" csts="[0," i
    for ((i=0; i<boot; i++)); do bootStatus+="0,"; done
    for ((i=0; i<enable; i++)); do csts+="0,"; done
    plutil -convert xml1 -o "$expected" "$out/$profile.json"
    plutil -replace mmio -integer $((base + boot + enable - 5)) "$expected"
    plutil -replace timing.steps -json "[$steps]" "$expected"
    plutil -replace timing.bootStatus -json "$bootStatus$ready]" "$expected"
    plutil -replace timing.csts -json "${csts}1,0]" "$expected"
    if [[ $profile != volume ]] && (( boot == 0 )); then
        plutil -replace timing.management.7.status -integer "$ready" "$expected"
    fi
    plutil -convert xml1 -o "$observed" "$report"
    diff -u "$expected" "$observed"
    rm -f "$image"
    (( ++successes ))
}

for profile in endpoint ap-first volume masked; do
    successes=0
    bootTimeouts=0
    enableTimeouts=0
    readTimeouts=0
    if [[ ${4:-} == --all-delays ]]; then
        for b in {0..5}; do
            for e in {0..5}; do
                for r in {0..5}; do check_volume_steps "$profile" "$b" "$e" "$r"; done
            done
        done
        (( successes == 125 && bootTimeouts == 36 && enableTimeouts == 30 && readTimeouts == 25 ))
    else
        check_volume_steps "$profile" 0 0 0
        check_volume_steps "$profile" 4 4 4
        check_volume_steps "$profile" 5 4 4
        check_volume_steps "$profile" 4 5 4
        check_volume_steps "$profile" 4 4 5
    fi
    print "Verified $profile cases (success=$successes bootTimeout=$bootTimeouts enableTimeout=$enableTimeouts readTimeout=$readTimeouts)"
done
for flag in --steps= --steps=1,2 --steps=1,2,3,4 --steps=1,,2 --steps=6,0,0 --steps=1,-1,2 \
            --steps=1,2,+3 --steps=1,2,00 --steps=0,1,a --other=1,2,3; do
    result=0
    "$lab" storage-volume "$inputs" "$out/test.img" "$image" "$flag" > "$report" 2> "$errors" || result=$?
    [[ $result == 1 && ! -e "$image" && ! -s "$report" ]]
    grep -Fxq 'vphone-t8110-lab: Expected --steps=boot,enable,read with values 0...5' "$errors"
done
print "Verified invalid delay option rejection and no output on failure"
rm -f "$report" "$errors" "$expected" "$observed" "$scratch/case"
rmdir "$scratch"
