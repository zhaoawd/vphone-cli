#!/bin/zsh
# Run with the isolated recorder active. The caller owns trace enable/restore and the MOV.
set -euo pipefail
reg=${0:a:h:h}
root=${reg:h:h:h:h}
lab="$root/.build/f5-owned"
sock="$lab/machine/duo-panel-geometry-20261119/vphone.sock"
trial=${1:A}
ipa=${2:A}
clock="$reg/f5-clock.mjs"
[[ "$trial" == "$lab"/runs/*/round-1 && -d "$trial" && ! -e "$trial/motion" ]]
[[ "$ipa" == "$lab"/fixture*/FrameReceipt.ipa && -f "$ipa" ]]
source "$reg/host-request.zsh"
rpc() {
    vphone_host_request "$sock" "$(jq -cn --arg m "$1" --argjson p "$2" '{t:"rpc",method:$m,params:$p,screen:false}')"
}
bundle=org.vphone.research.FrameReceipt
agent=60250f32b1579bbd5cafa30a07a0c028d647ee821e89ec1726d5ce59f2404185
rpc device.info '{}' | jq -e --arg h "$agent" '.result.agent.binary_hash==$h and .result.device_name.name=="duo-panel-geometry-20261119"' >/dev/null
rpc apps.search "$(jq -cn --arg q "$bundle" '{query:$q}')" > "$trial/fixture-before.json"
guest="/var/mobile/Media/duo-frame-$(uuidgen).ipa"
rpc files.write "$(jq -cn --arg p "$guest" --arg b "$(base64 -i "$ipa")" '{path:$p,content:$b,encoding:"base64"}')" > "$trial/stage.json"
cleanup_stage() {
    rpc files.remove "$(jq -cn --arg p "$guest" '{path:$p,force:true}')" > "$trial/stage-cleanup.json"
}
trap cleanup_stage EXIT
rpc apps.install "$(jq -cn --arg p "$guest" '{path:$p}')" > "$trial/install.json"
jq -e --arg b "$bundle" '.result.bundle_id==$b' "$trial/install.json" >/dev/null
cleanup_stage
trap - EXIT
shasum -a 256 "$ipa" > "$trial/fixture.sha256"
mkdir "$trial/motion"
rpc files.read '{"path":"/var/mobile/Library/Caches/vphone-folddisplay.log","limit":0}' > "$trial/fixture-log-start.json"
offset=$(jq -er '.result.size' "$trial/fixture-log-start.json")
node "$clock" "$sock" "$trial/motion/samples" "$agent" --settle=2400 --observe=1800 \
    --lock-rotation --match-panel-orientation --check-panel --frame-receipt "--app=$bundle" --guest=native --guest-clock portrait
pid=$(jq -er '.pid|select(.>0)' "$trial/motion/samples/block-0-app-launch.json")
rpc apps.data_dir "$(jq -cn --arg b "$bundle" '{bundle_id:$b}')" > "$trial/container.json"
dir=$(jq -er '.result.data_path' "$trial/container.json")
rpc files.read "$(jq -cn --arg p "$dir/Documents/frames-$pid.tsv" '{path:$p,limit:2097152}')" |
    jq -er '.result|select(.truncated==false and .encoding=="utf8")|.content' > "$trial/receipts.tsv"
rpc files.read '{"path":"/var/mobile/Library/Caches/vphone-folddisplay.log","limit":0}' > "$trial/fixture-log-end.json"
end=$(jq -er '.result.size' "$trial/fixture-log-end.json")
(( end>offset ))
while (( offset<end )); do
    length=$(( end-offset < 1048576 ? end-offset : 1048576 ))
    next=$((offset+length))
    rpc files.read "$(jq -cn --argjson o "$offset" --argjson n "$length" '{path:"/var/mobile/Library/Caches/vphone-folddisplay.log",offset:$o,limit:$n,binary:true}')" |
        jq -er --argjson n "$next" '.result|select(.encoding=="base64" and (.next_offset // .total)==$n)|.content' |
        base64 -d >> "$trial/motion/folddisplay.log"
    offset=$next
done
node "$reg/f5-handoff-report.mjs" "$trial/motion/samples" "$trial/motion/folddisplay.log" --require-handoff > "$trial/motion/handoff.tsv"
