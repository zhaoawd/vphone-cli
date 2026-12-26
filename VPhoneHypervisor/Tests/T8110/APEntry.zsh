#!/bin/zsh
set -euo pipefail

# M1 observations for the lab's unpersonalized AP mapping. No firmware
# address in these checks is used to construct or run the guest.
lab=${1:a}
inputs=${2:a}
cd "${0:a:h}"
map=$("$lab" ap-map "$inputs")
monitor=$(print -r -- "$map" | plutil -extract monitorBase raw -o - -)
entry=$(print -r -- "$map" | plutil -extract entry raw -o - -)
read_ap_observation() { print -r -- "$result" | plutil -extract "$1" raw -o - -; }
for probe in ap-entry ap-setup ap-dram ap-sprr; do
    result=$("$lab" "$probe" "$inputs")
    [[ $(read_ap_observation member) == SPTM ]]
    (( $(read_ap_observation resetIPA) == entry ))
    [[ $(read_ap_observation mmu) == false ]]
    [[ $(read_ap_observation guestSyndrome) == 0x0 ]]
    if [[ $probe == ap-dram || $probe == ap-sprr ]]; then
        [[ $(read_ap_observation changedDataPages) == 5 ]]
        [[ $(read_ap_observation changedTextPages) == 1 ]]
    else
        [[ $(read_ap_observation changedDataPages) == 0 ]]
        [[ $(read_ap_observation changedTextPages) == 0 ]]
    fi
    if [[ $probe == ap-entry ]]; then
        [[ $(read_ap_observation stop) == systemWrite ]]
        [[ $(read_ap_observation systemRegister) == S2_0_C1_C0_4 ]]
        [[ $(read_ap_observation syndrome) == 0x622807e0 ]]
        (( $(read_ap_observation pcOffset) == 0x9f000 ))
    elif [[ $probe == ap-setup ]]; then
        [[ $(read_ap_observation handledWrites.0) == S2_0_C1_C0_4 ]]
        [[ $(read_ap_observation osLocked) == false ]]
        [[ $(read_ap_observation stop) == memoryWrite ]]
        [[ $(read_ap_observation syndrome) == 0x93c0804f ]]
        (( $(read_ap_observation pcOffset) == 0x9f080 ))
        (( $(read_ap_observation accessIPA) - monitor == 0x9e010 ))
    elif [[ $probe == ap-dram ]]; then
        [[ $(read_ap_observation handledWrites.0) == S2_0_C1_C0_4 ]]
        [[ $(read_ap_observation stop) == systemWrite ]]
        [[ $(read_ap_observation systemRegister) == S3_6_C15_C1_0 ]]
        [[ $(read_ap_observation syndrome) == 0x6231bc02 ]]
        (( $(read_ap_observation pcOffset) == 0x9f6c4 ))
    else
        [[ $(read_ap_observation handledWrites.0) == S2_0_C1_C0_4 ]]
        [[ $(read_ap_observation handledWrites.1) == S3_6_C15_C1_0 ]]
        [[ $(read_ap_observation handledWrites.2) == S3_6_C15_C1_6 ]]
        [[ $(read_ap_observation handledWrites.3) == S3_6_C15_C1_0 ]]
        [[ $(read_ap_observation stop) == systemRead ]]
        [[ $(read_ap_observation systemRegister) == S3_6_C15_C12_4 ]]
        [[ $(read_ap_observation syndrome) == 0x6239bc19 ]]
        (( $(read_ap_observation pcOffset) == 0x9f77c ))
    fi
    print "$probe reproduced SPTM $(read_ap_observation stop) exit"
done
