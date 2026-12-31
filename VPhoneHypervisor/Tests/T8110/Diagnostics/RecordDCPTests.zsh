#!/bin/zsh
set -euo pipefail

if [[ ${1:-} == --fixture ]]; then
    print -r -- "$2"
    print -ru2 -- "diagnostic $3"
    exit "$3"
fi

recorder=${1:A}
out=$(mktemp -d "${TMPDIR:-/tmp}/t8110-dcp-record.XXXXXXXX")
export T8110_RECORD_LAB=/bin/zsh T8110_RECORD_DIR=$out
trap 'print -u2 "Retained recorder fixture in $out"' EXIT
for rc in 0 1 17; do
    result=0
    "$recorder" "${0:A}" --fixture "report $rc" "$rc" > "$out/$rc.out" 2> "$out/$rc.err" || result=$?
    [[ $result == "$rc" ]]
    cmp "$out/$rc.out" <(print -r -- "report $rc")
    cmp "$out/$rc.err" <(print -r -- "diagnostic $rc")
done
records=("$out"/*(/N))
(( $#records == 3 ))
for dir in "${records[@]}"; do
    meta=$dir/run.json
    rc=$(plutil -extract exitStatus raw -o - "$meta")
    [[ $(plutil -extract arguments.2 raw -o - "$meta") == "report $rc" ]]
    cmp "$out/$rc.out" "$dir/stdout"
    cmp "$out/$rc.err" "$dir/stderr"
    (( $(plutil -extract samples raw -o - "$meta") >= 2 ))
    for field in uptimeNanoseconds user system idle nice thermalState load1; do
        plutil -extract "samples.0.$field" raw -o - "$meta" >/dev/null
    done
    (( $(plutil -extract samples.0.uptimeNanoseconds raw -o - "$meta") < $(plutil -extract samples.1.uptimeNanoseconds raw -o - "$meta") ))
    rm "$dir"/{stdout,stderr,run.json} "$out/$rc".{out,err}
    rmdir "$dir"
done
rmdir "$out"
trap - EXIT
print "Verified DCP recorder preserves independent reports, errors and exit status"
