#!/bin/zsh
# Run on a disposable, cold-booted Duo guest initially in the closed position.
set -euo pipefail
source "${0:a:h}/host-request.zsh"
source "${0:a:h}/rpc-request.zsh"
root=$(git rev-parse --show-toplevel)
socket=$(vphone_acceptance_socket "$root" "${1:?absolute acceptance socket}")
out=${2:?fresh output directory}
resources=${3:?matching guest resources directory}
mkdir "$out"
rpc() { vphone_host_request "$socket" "$(vphone_rpc_request "$@" | jq -c .screen=false)"; }
caps() { vphone_host_request "$socket" '{"t":"capabilities"}' | jq -e 'select(.guest_connected) | .guest_capabilities'; }
owners=/var/mobile/Library/Caches/vphone-folddisplay.log
caps > "$out/caps-before.json"
jq -e 'contains(["display_metrics","display_orientation","device_pose","ui_inspection","location_owned","methods_list","vcam_receipt_v3"])' "$out/caps-before.json" >/dev/null
rpc device.info | jq '.result | {boot_session_uuid,agent}' > "$out/identity.json"
rpc environment.status | jq -er '.result.libraries[] | select(.name=="libvphonehinge.dylib") | .sha256' > "$out/hinge.sha"
[[ $(jq -r .agent.binary_hash "$out/identity.json") == $(shasum -a 256 "$resources/vphoned" | cut -d' ' -f1) ]]
[[ $(<"$out/hinge.sha") == $(shasum -a 256 "$resources/libvphonehinge.dylib" | cut -d' ' -f1) ]]
rpc display.orientation | jq -e '.result.fold_angle == 0' >/dev/null
rpc screen.unlock '{"timeout_ms":10000}' >/dev/null
rpc apps.launch '{"bundle_id":"com.apple.Preferences"}' >/dev/null
for position in open closed; do
    # No test requests during this interval. The provider freshness limit is 10 seconds.
    sleep 12
    rpc files.read '{"path":"/var/mobile/Library/Preferences/com.apple.backboardd.plist","binary":true}' |
        jq -er '.result | select(.truncated==false) | .content' | base64 -D |
        plutil -extract VPhoneHingeStatus json -o - - |
        jq -e 'select(.enumerated and .pid>0) | {pid,updated_at,current_angle,dispatched,report_interval_us,service_id}' > "$out/$position-before.json"
    offset=$(rpc files.read "$(jq -nc --arg p "$owners" '{path:$p,limit:1}')" | jq -er '.result.total')
    angle=0; panel=cover
    if [[ $position == open ]]; then angle=180; panel='inner display'; fi
    rpc display.posture "$(jq -nc --arg hinge "$position" '{hinge:$hinge,orientation:1}')" |
        jq -e '.result | {angle,source,hinge_hid}' > "$out/$position-reply.json"
    jq -e --argjson angle "$angle" --slurpfile before "$out/$position-before.json" '
        .angle==$angle and .source=="coremotion" and (.hinge_hid |
        .applied and .provider_running and .provider.enumerated and
        .provider.current_angle==$angle and .provider.pid==$before[0].pid and
        .provider.service_id==$before[0].service_id and $before[0].current_angle!=$angle and
        $before[0].report_interval_us==0 and (.provider.updated_at-$before[0].updated_at)>10)' "$out/$position-reply.json" >/dev/null
    seen=0
    for i in {1..15}; do
        rpc files.read "$(jq -nc --arg p "$owners" --argjson o "$offset" '{path:$p,offset:$o}')" |
            jq -er '.result | select(.truncated==false) | .content' > "$out/$position-owner.log"
        if rg -q "^[0-9]+[.][0-9]+ inner display: panel owned by the ${panel}$" "$out/$position-owner.log"; then seen=1; break; fi
        sleep 0.4
    done
    [[ $seen == 1 ]]
    rpc apps.foreground | jq -e '.result | select(.verified and .bundle_id=="com.apple.Preferences") | .pid' > "$out/$position-app.pid"
    for run in 1 2; do
        rpc ui.tree '{"nested":true,"max_depth":2,"max_elements":128}' |
            jq -e --argjson pid "$(<"$out/$position-app.pid")" '.result |
                select(.format=="nested" and .pid==$pid and .count>1 and (.roots|length)==1) |
                {pid,count,status,truncation_reasons,roots:(.roots|length),queries,readiness}' > "$out/$position-tree-$run.json"
    done
done
caps > "$out/caps-after.json"
cmp "$out/caps-before.json" "$out/caps-after.json"
rpc display.orientation | jq -e '.result.fold_angle == 0' >/dev/null
print 'PASS idle hinge, coordinator ownership, repeated AX hierarchy and guest capabilities'
