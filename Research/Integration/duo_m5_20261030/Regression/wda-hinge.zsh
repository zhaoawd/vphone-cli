#!/bin/zsh
set -euo pipefail
source "${0:a:h}/host-request.zsh"
socket=${1:?usage: wda-hinge.zsh <isolated-vphone.sock> <new-evidence-directory>}
out=${2:?new evidence directory required}
mkdir "$out"

rpc() {
    vphone_host_request "$socket" "$(jq -nc --arg method "$1" '{t:"rpc",method:$method,params:{},screen:false}')"
}
rpc device.info > "$out/device.json"
ip=$(jq -er '[.result.network.addresses[] | select(test("^en0 [0-9]+\\.")) | split(" ")[1]] | select(length == 1) | first' "$out/device.json")
url="http://$ip:8100"
request() {
    local dest=$1 route=$2
    shift 2
    local code
    code=$(curl --noproxy '*' --max-time 9 --connect-timeout 3 --silent --show-error \
        -o "$dest.json" -w '%{http_code}' "$@" "$url/$route") || return 1
    print -r -- "$code" > "$dest.http"
    [[ $code == 200 ]]
}
request "$out/status" status
jq -e '.value.ready == true and (.value.build | type == "object")' "$out/status.json" >/dev/null
for angle in 120 0 180; do
    dest="$out/$angle"
    mkdir "$dest"
    request "$dest/post" wda/device/hingeAngle -H 'Content-Type: application/json' --data "{\"angle\":$angle}"
    jq -e 'has("value") and .value == null' "$dest/post.json" >/dev/null
    matched=0
    for attempt in {1..5}; do
        read_ok=1
        request "$dest/get-$attempt" wda/device/hingeAngle || read_ok=0
        rpc display.orientation > "$dest/orientation-$attempt.json"
        if (( read_ok )) && jq -e -s --argjson angle "$angle" \
            '.[0].value == $angle and .[1].result.fold_angle == $angle' \
            "$dest/get-$attempt.json" "$dest/orientation-$attempt.json" >/dev/null; then
            matched=1
            print -r -- "requested=$angle WDA=$angle vphoned=$angle attempt=$attempt"
            break
        fi
        sleep 0.3
    done
    (( matched )) || { print -u2 -- "No matching pair for $angle degrees"; exit 1; }
done
