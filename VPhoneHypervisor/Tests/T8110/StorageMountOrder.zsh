#!/bin/zsh
set -euo pipefail

# Called from StorageMount.zsh after the read-only mounts have been
# ejected. These separate HTTP sessions have a controlled request order.
function check_ans_mount_order() {
    local profile=endpoint mountSteps=2,3,4 trial i block offset result field
    local count firstBlock last
    count=$(ans_reference volume.metadata.blocks)
    (( count > 1 && $(ans_reference volume.metadata.blocks.0) == 0 ))
    firstBlock=$(ans_reference "volume.metadata.blocks.$((count-1))")
    (( firstBlock > 0 ))
    for trial in split reordered; do
        start_ans_mount "$medium" "$trial"
        for ((i=count-1; i>0; i--)); do
            block=$(ans_reference "volume.metadata.blocks.$i")
            (( block > 0 ))
            offset=$((block * 4096))
            "${client[@]}" --fail --range "$offset-$((offset + 4095))" "$url" > "$out/page"
            dd if="$out/control.img" bs=4096 skip="$block" count=1 2>/dev/null | cmp - "$out/page"
        done
        # The bytes concatenate to NXSB, but neither response contains a full block.
        "${client[@]}" --fail --range 0-2047 "$url" > "$out/halves"
        "${client[@]}" --fail --range 2048-4095 "$url" >> "$out/halves"
        dd if="$out/control.img" bs=4096 count=1 2>/dev/null | cmp - "$out/halves"
        if [[ $trial == reordered ]]; then
            # A complete header now arrives in a two-command range. A
            # later one-page repeat must keep the first response number.
            "${client[@]}" --fail --range 0-135167 "$url" > "$out/prefix"
            dd if="$out/control.img" bs=4096 count=33 2>/dev/null | cmp - "$out/prefix"
            last=$(( $(wc -l < "$session") - 1 ))
            "${client[@]}" --fail --range 0-4095 "$url" | cmp - "$out/halves"
        fi
        mv "$session" "$out/$trial.ranges"
        result=0
        wait_ans_mount || result=$?
        if [[ $trial == split ]]; then
            [[ $result == 1 && ! -s "$out/$trial.json" && ! -e "$out/$trial.img" ]]
            grep -Fxq 'vphone-t8110-lab: ANS mount missing complete metadata block 0' "$out/lab.err"
        else
            (( result == 0 ))
        fi
    done
    profile=reordered
    cmp "$out/control.img" "$out/reordered.img"
    check_ans_stepped "$out/reordered.json" "$mountSteps"
    check_ans_root_responses "$last" "before the duplicate"
    (( $(ans_result volume.mount.root.firstRead.block) == firstBlock ))
    (( $(ans_result volume.mount.root.firstResponses.0) == last ))
    (( $(ans_result volume.mount.root.responseEvents.0) == 10 + last + 1 ))
    (( $(ans_result volume.mount.requests) == last + 1 ))
    for field in directory volumeUUID; do
        plutil -extract "volume.mount.root.$field" xml1 -o "$out/observed.plist" "$out/reordered.json"
        plutil -extract "volume.mount.root.$field" xml1 -o "$out/reference.plist" "$out/endpoint.json"
        cmp "$out/observed.plist" "$out/reference.plist"
    done
    print "Verified reverse metadata reads, split header rejection and first complete response despite a duplicate"
}
