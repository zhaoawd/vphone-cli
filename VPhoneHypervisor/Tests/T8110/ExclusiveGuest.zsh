#!/bin/zsh
set -euo pipefail
lab=${1:a}
cd "${0:a:h}"
result=$("$lab" exclusive)
exclusive_field() { print -r -- "$result" | plutil -extract "trials.$1.$2" raw -o - -; }
for i in 0 1 2 3 4 5; do
    mode=$(exclusive_field $i mode)
    attempts=$(exclusive_field $i attempts)
    count=$(exclusive_field $i successful)
    traps=$(exclusive_field $i counterTraps)
    [[ $(exclusive_field $i word) == $count ]]
    case $mode in
        plain|virtual) (( count > 0 && traps == 0 )) ;;
        physical) (( traps == attempts && count == 0 )) ;;
        clear) (( count == 0 && traps == 0 )) ;;
        before) (( count > 0 && traps == attempts )) ;;
        debug)
            (( count > 0 && count < attempts && traps == 0 ))
            [[ $(exclusive_field $i loadTraps) == 1 && $(exclusive_field $i steps) == 1 ]]
            ;;
        *) exit 1 ;;
    esac
    print "exclusive $mode $count/$attempts stores and $traps counter traps"
done

result=$("$lab" exclusive-model)
for i in 0 1 2 3 4 5 6; do
    mode=$(exclusive_field $i mode)
    attempts=$(exclusive_field $i attempts)
    count=$(exclusive_field $i successful)
    traps=$(exclusive_field $i counterTraps)
    word=$(exclusive_field $i word)
    [[ $(exclusive_field $i loadTraps) == $attempts ]]
    (( $(exclusive_field $i steps) > attempts ))
    case $mode in
        plain|virtual) (( count == attempts && traps == 0 && word == count )) ;;
        physical|before) (( count == attempts && traps == attempts && word == count )) ;;
        clear) (( count == 0 && word == 0 && $(exclusive_field $i cleared) == attempts )) ;;
        same) (( count == 0 && word == 0 && $(exclusive_field $i conflicts) == attempts )) ;;
        changed) (( count == 0 && word == attempts && $(exclusive_field $i conflicts) == attempts )) ;;
        *) exit 1 ;;
    esac
    print "exclusive-model $mode $count/$attempts stores, final word $word"
done
