#!/bin/zsh
set -euo pipefail
compare=${1:A}
pair=${0:A:h}/PairDCPSequence.zsh
out=$(mktemp -d "${TMPDIR:-/tmp}/t8110-dcp-compare.XXXXXXXX")
trap 'print -u2 "Retained DCP comparison fixture in $out"' EXIT
cd "$out"

# Return only the first report, propagate errors from either invocation
# and leave the original short commands untouched.
mkdir first second
export T8110_PAIR_BIN=${compare:h} T8110_RECORD_LAB=/bin/echo T8110_PAIR_LAB=/bin/echo
export T8110_RECORD_DIR=$out/first T8110_PAIR_DIR=$out/second
args=(dcp-frames-metal inputs scale tex)
"$pair" "${args[@]}" 1024 > report
cmp report <(print -r -- "${args[@]}" 1024)
T8110_PAIR_LAB=/usr/bin/false "$pair" "${args[@]}" 82 > report
cmp report <(print -r -- "${args[@]}" 82)
for side in T8110_RECORD_LAB T8110_PAIR_LAB; do
    result=0
    env "$side=/usr/bin/false" "$pair" "${args[@]}" 1024 > report || result=$?
    (( result == 1 ))
done
first=(first/*(/))
second=(second/*(/))
(( $#first == 4 && $#second == 2 ))
rm first/*/{run.json,stdout,stderr} second/*/{run.json,stdout,stderr} report
rmdir first/*(/) second/*(/) first second

profiles=(timing endpoint masked smp masked smp endpoint smp endpoint masked)

# The first interval is one second, the second is three. The time-weighted
# mean loads are 9 and 11. User ticks wrap between the first two samples.
for version in a b; do
    if [[ $version == a ]]; then
        base=0 last=4 idle=23 elapsed=50 offset=1
    else
        base=2 last=5 idle=22 elapsed=40 offset=5000000001
    fi
    for ((i=0; i<=9; i++)); do
        dir="$version/$i"
        mkdir -p "$dir"
        profile=$profiles[$((i+1))]
        flag="--storage-volume-$profile=test.img"
        if (( i == 0 )); then flag=--storage-timing; fi
        start=$((i * 10000000000 + offset))
        mmio=35192
        if [[ $profile == masked ]]; then mmio=35195; fi
        print -r -- "{
          \"arguments\":[\"dcp-frames-metal\",\"inputs\",\"scale\",\"tex\",\"1024\",\"fill\",\"--display-redraw-modes\",\"--called-vdm\",\"--indirect-cdm\",\"--chained-cdm\",\"--frame-compute\",\"$flag\"],
          \"exitStatus\":0,\"executable\":\"$version\",
          \"samples\":[
            {\"uptimeNanoseconds\":$start,\"user\":4294967290,\"system\":0,\"idle\":13,\"nice\":0,\"load1\":$base,\"thermalState\":0},
            {\"uptimeNanoseconds\":$((start+1000000000)),\"user\":0,\"system\":0,\"idle\":16,\"nice\":0,\"load1\":$((base+12)),\"thermalState\":0},
            {\"uptimeNanoseconds\":$((start+4000000000)),\"user\":$last,\"system\":0,\"idle\":$idle,\"nice\":0,\"load1\":$((base+8)),\"thermalState\":0}
          ]}" > "$dir/run.json"
        print -r -- "{
          \"elapsedSeconds\":$elapsed,\"warmFrameMilliseconds\":{\"p50\":10,\"p95\":30,\"p99\":40,\"samples\":1006},
          \"gpuMilliseconds\":{\"samples\":1024,\"p50\":1},\"frames\":1024,\"surfaceChecks\":1024,\"comparisons\":18,
          \"guest\":{\"irqCount\":3275,\"mmio\":$mmio},\"liveDisplay\":{\"replies\":1024,\"checkedBytes\":10428088320},
          \"frameChanges\":1023,\"maxReferenceError\":1}" > "$dir/stdout"
    done
done
"$compare" a b > matched
awk 'NR>1 && $3==1 && $4==9 && $5==11 && $6==50 && $7==55 && $8==50 && $9==40 {m++}
     END {exit !(m==9 && NR==10)}' matched

plutil -replace samples.1.load1 -float 14.1 b/1/run.json
plutil -replace samples.2.idle -integer 21 b/2/run.json
plutil -replace samples.1.thermalState -integer 1 b/3/run.json
"$compare" a b > partial
awk 'NR>1 && $3==($1>3) {m++} END {exit !(m==9 && NR==10)}' partial

function expect_failure() {
    if "$compare" a b > failure.out 2> failure.err; then exit 1; fi
    grep -Fq "$1" failure.err || { head -1 failure.err >&2; return 1; }
}
# An independent SMP invocation can exit on WFI a different number of
# times. The exact comparison still fails and includes both observations.
cores=()
for ((i=0; i<6; i++)); do
    cores+=("{\"id\":$i,\"waits\":32,\"received\":32,\"earlyReturns\":0}")
done
for v in a b; do
    plutil -insert guest.cluster -json "{\"cores\":[${(j:,:)cores}]}" "$v/3/stdout"
done
plutil -replace guest.cluster.cores.0.waits -integer 31 b/3/stdout
result=0
"$compare" a b > failure.out 2> failure.err || result=$?
(( result == 2 ))
grep -Fq 'slot 3 smp' failure.err
grep -Fq '32,32,32,32,32,32 31,32,32,32,32,32' failure.err
awk '$1==3 && $NF==0 {different++} END {exit !(different==1 && NR==10)}' failure.out
plutil -replace guest.cluster.cores.0.received -integer 31 b/3/stdout
expect_failure "report"
plutil -replace guest.cluster.cores.0.received -integer 32 b/3/stdout
plutil -replace guest.cluster.cores.0.earlyReturns -integer 1 b/3/stdout
expect_failure "report"
for v in a b; do plutil -remove guest.cluster "$v/3/stdout"; done
plutil -replace liveDisplay.replies -integer 1023 b/0/stdout
expect_failure "report"
plutil -replace liveDisplay.replies -integer 1024 b/0/stdout
cp b/1/run.json original.json
plutil -insert arguments.11 -string extra b/1/run.json
expect_failure "order"
sed 's/endpoint=test.img/endpoint=other.img/' original.json > b/1/run.json
expect_failure "command"
mv original.json b/1/run.json
plutil -replace liveDisplay.replies -integer 1023 b/1/stdout
expect_failure "report"
plutil -replace liveDisplay.replies -integer 1024 b/1/stdout
plutil -insert guest.extra -integer 1 b/1/stdout
expect_failure "report"
plutil -remove guest.extra b/1/stdout
plutil -replace warmFrameMilliseconds.samples -integer 1005 b/3/stdout
expect_failure "report"
plutil -replace warmFrameMilliseconds.samples -integer 1006 b/3/stdout
plutil -replace exitStatus -integer 1 b/3/run.json
expect_failure "failed command"
plutil -replace exitStatus -integer 0 b/3/run.json
plutil -replace samples.2.uptimeNanoseconds -integer 1 b/3/run.json
expect_failure "samples"
cp b/2/run.json b/3/run.json
expect_failure "order"
mv b/1/run.json b/1/saved
expect_failure "run.json"
rm a/*/{run.json,stdout} b/*/stdout b/[02-9]/run.json b/1/saved matched partial failure.out failure.err
rmdir a/*(/) b/*(/) a b
cd ..
rmdir "$out"
trap - EXIT
print "Verified DCP sequence pairing, load and CPU limits, thermal changes and invalid inputs"
