#!/bin/zsh
# Finite and Never timers, profiled restart, and cold-boot persistence.
# Changes Auto-Lock only on the disposable Duo acceptance guest.
set -euo pipefail
source "${0:a:h}/host-request.zsh"
source "${0:a:h}/rpc-request.zsh"
repo="${0:a:h:h:h:h:h}"
socket="${1:?usage: auto-lock-runtime.zsh <acceptance-socket> <evidence-directory> <observe|roundtrip|profiled|after-reboot>}"
out="${2:?evidence directory required}"
mode="${3:?observe, roundtrip, profiled, or after-reboot required}"
expected="${4:-}"
[[ "$socket" == "$repo/.build/"* && -S "$socket" && "$out" == "$repo/.build/"* ]]
rpc() { vphone_host_request "$socket" "$(vphone_rpc_request "$@")"; }
guest_dir=/var/mobile/Library/UserConfigurationProfiles
prefs() {
    local label="$1" leaf
    rpc display.auto_lock > "$out/$label-readback.json"
    rpc files.list "{\"path\":\"$guest_dir\"}" > "$out/$label-files.json"
    for leaf in UserSettings EffectiveUserSettings; do
        vphone_host_request "$socket" "$(jq -nc --arg p "$guest_dir/$leaf.plist" --arg l "$out/$label-$leaf.plist" \
            '{t:"pull",path:$p,local:$l}')" > "$out/$label-$leaf-pull.json"
        plutil -extract restrictedValue.maxInactivity json -o "$out/$label-$leaf-maxInactivity.json" "$out/$label-$leaf.plist"
    done
}
has_value() {
    local label="$1" expected="$2"
    jq -e --argjson n "$expected" '.result.auto_lock_seconds==$n and .result.never==($n==2147483647)' "$out/$label-readback.json" >/dev/null &&
        jq -se --argjson n "$expected" 'length==2 and all(.[]; .value==$n)' "$out/$label-"*-maxInactivity.json >/dev/null
}
new_device_info() {
    rpc device.info > "$1"
    if [[ -n "$expected" ]]; then
        [[ ${#expected} == 64 && "$expected" != *[^0-9a-f]* ]] || return 1
        jq -e --arg name "${socket:h:t}" --arg sha "$expected" \
            '.result.device_name.name == $name and .result.agent.binary_hash == $sha' "$1" >/dev/null
    else
        jq -e '.result.device_name.name=="duo-sync-ax-idle"' "$1" >/dev/null
    fi
}
if [[ "$mode" == after-reboot ]]; then
    [[ -f "$out/device-before.json" && ! -e "$out/device-after-reboot.json" ]]
    new_device_info "$out/device-after-reboot.json"
    jq -se '.[0].result.boot_session_uuid!=.[1].result.boot_session_uuid and
        .[0].result.agent.binary_hash==.[1].result.agent.binary_hash' "$out/device-before.json" "$out/device-after-reboot.json" > "$out/reboot-verdict.json"
    prefs after-reboot
    has_value after-reboot 2147483647
    jq -e '.result.lock_screen_minimum_seconds==2147483647' "$out/after-reboot-readback.json" > "$out/reboot-never-verdict.json"
    print 'Never persisted across cold boot in both plists and the RPC readback.'
    exit 0
fi
[[ ( "$mode" == observe || "$mode" == roundtrip || "$mode" == profiled ) && ! -e "$out" ]]
mkdir "$out"
cp "${0:a}" "$out/driver.zsh"
git -C "$repo" rev-parse HEAD > "$out/source-sha.txt"
new_device_info "$out/device-before.json"

sample() {
    local label="$1" elapsed="$2"
    rpc device.screen | jq -c --argjson elapsed "$elapsed" '{elapsed_s:$elapsed,locked:.result.locked,screen_off:.result.screen_off}' >> "$out/$label-samples.jsonl"
}
observe_finite() {
    local start elapsed
    rpc display.auto_lock.set '{"seconds":30}' > "$out/finite-set.json"
    jq -e '.result.auto_lock_seconds==30 and .result.never==false' "$out/finite-set.json" >/dev/null || return 1
    prefs finite
    has_value finite 30 || return 1
    rpc screen.unlock '{"timeout":30}' > "$out/finite-unlock.json"
    rpc input.button '{"name":"home"}' > "$out/finite-last-input.json"
    start=$SECONDS
    while (( (elapsed=SECONDS-start) <= 50 )); do
        sample finite "$elapsed"
        if tail -1 "$out/finite-samples.jsonl" | jq -e '.locked==true' >/dev/null; then break; fi
        sleep 2
    done
    jq -se 'length>1 and .[0].locked==false and .[0].screen_off==false and
        .[-1].locked==true and .[-1].elapsed_s>=25 and .[-1].elapsed_s<=45' "$out/finite-samples.jsonl" > "$out/finite-verdict.json"
}
observe_never() {
    local start elapsed
    rpc screen.unlock '{"timeout":30}' > "$out/never-unlock.json"
    rpc display.auto_lock.set '{"never":true}' > "$out/never-set.json"
    jq -e '.result.auto_lock_seconds==2147483647 and .result.never and .result.lock_screen_minimum_seconds==2147483647' "$out/never-set.json" >/dev/null || return 1
    prefs never
    has_value never 2147483647 || return 1
    rpc input.button '{"name":"home"}' > "$out/never-last-input.json"
    start=$SECONDS
    while true; do
        elapsed=$((SECONDS-start))
        sample never "$elapsed"
        tail -1 "$out/never-samples.jsonl" | jq -e '.locked==false and .screen_off==false' >/dev/null || return 1
        (( elapsed < 330 )) || break
        sleep 5
    done
    jq -se 'length>1 and .[-1].elapsed_s>=330 and all(.[]; .locked==false and .screen_off==false)' "$out/never-samples.jsonl" > "$out/never-verdict.json"
}
observe_profiled() {
    local before_pid after_pid i label=com.apple.managedconfiguration.profiled
    prefs before-profiled
    has_value before-profiled 2147483647 || return 1
    rpc services.status "{\"label\":\"$label\"}" > "$out/profiled-before.json" || return 1
    before_pid=$(jq -er '.result | select(.loaded and .running and .pid>1) | .pid' "$out/profiled-before.json") || return 1
    rpc services.kickstart "{\"label\":\"$label\",\"kill\":true,\"force\":true}" > "$out/profiled-kickstart.json" || return 1
    for i in {1..20}; do
        rpc services.status "{\"label\":\"$label\"}" > "$out/profiled-after.json" || return 1
        if after_pid=$(jq -er --argjson before "$before_pid" '.result | select(.running and .pid>1 and .pid!=$before) | .pid' "$out/profiled-after.json"); then break; fi
        sleep 1
    done
    [[ -n "$after_pid" ]] || return 1
    sleep 5
    prefs after-profiled
    has_value after-profiled 2147483647 || return 1
    jq -n --argjson before "$before_pid" --argjson after "$after_pid" --slurpfile a "$out/before-profiled-files.json" --slurpfile b "$out/after-profiled-files.json" '
        def effective($x): $x[0].result.entries[] | select(.name=="EffectiveUserSettings.plist") | .mtime;
        {pid_before:$before,pid_after:$after,effective_mtime_before:effective($a),effective_mtime_after:effective($b),effective_mtime_changed:(effective($a)!=effective($b))}' > "$out/profiled-verdict.json"
}
if [[ "$mode" == profiled ]]; then
    observe_profiled
    print 'Never persisted across profiled restart; see file timestamp evidence.'
    exit 0
fi
if [[ "$mode" == roundtrip ]]; then
    prefs baseline
    initial_seconds=$(jq -er '.result.auto_lock_seconds | numbers | select(. > 0)' "$out/baseline-readback.json")
    rpc power.low_power_mode > "$out/baseline-power.json"
    initial_power=$(jq -c '.result.enabled | booleans' "$out/baseline-power.json")
    [[ "$initial_power" == true || "$initial_power" == false ]]
    restore_settings() {
        local failed=0
        rpc display.auto_lock.set "{\"seconds\":$initial_seconds}" > "$out/restored-set.json" || failed=1
        rpc power.low_power_mode "{\"enabled\":$initial_power}" > "$out/restored-power.json" || failed=1
        prefs restored || failed=1
        jq -es '.[0].result == .[1].result' "$out"/{baseline,restored}-readback.json > "$out/restored-verdict.json" || failed=1
        jq -e --argjson expected "$initial_power" '.result.enabled == $expected' "$out/restored-power.json" >/dev/null || failed=1
        return "$failed"
    }
    trap 'rc=$?; restore_settings || rc=1; exit "$rc"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    rpc power.low_power_mode '{"enabled":false}' > "$out/low-power.json"
    jq -e '.result.enabled == false' "$out/low-power.json" >/dev/null
    failed=0
    observe_finite || failed=1
    observe_never || failed=1
    exit "$failed"
fi
prefs baseline
rpc power.low_power_mode '{"enabled":false}' > "$out/low-power.json"
jq -e '.result.enabled==false' "$out/low-power.json" >/dev/null
rpc screen.unlock '{"timeout":30}' > "$out/unlock-initial.json"
rpc display.posture '{"hinge":"closed"}' > "$out/posture.json"
rpc display.rotation '{"orientation":"portrait"}' > "$out/rotation.json"
failed=0
if observe_finite; then print '30 s Auto-Lock passed.'; else print -u2 '30 s Auto-Lock failed.'; failed=1; fi
if observe_never; then print 'Never stayed awake for at least 330 s.'; else print -u2 'Never idle check failed.'; failed=1; fi
if observe_profiled; then print 'Never persisted across profiled restart; see file timestamp evidence.'; else print -u2 'profiled restart or persistence was not verified.'; failed=1; fi
(( failed == 0 ))
