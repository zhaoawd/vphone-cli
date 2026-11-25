#!/bin/zsh
# vphone-tier: build
set -euo pipefail

root=${0:a:h:h:h:h}
source=${1:-$root/VPhoneExecutable/VPhoneVirtualization/UI/VirtualMachine/VPhoneVirtualMachine.swift}
out="$root/.build/battery-sync-tests"
mkdir -p "$out"
# Record setter calls on a source initialized as a full battery on AC.
cat > "$out/main.swift" <<'SWIFT'
final class Battery {
    var charges: [Double] = []
    var connections: [Int] = []
    func setCharge(_ value: Double) { charges.append(value) }
    func setConnectivity(_ value: Int) { connections.append(value) }
}
func Dynamic(_ object: AnyObject) -> Battery { object as! Battery }
final class Machine {
    init(_ source: Battery) { batterySource = source }
SWIFT
awk '/^    private var batterySource:/,/^    \/\/\/ The in-process network/ {print}
     /^    func setBattery\(/,/^    }$/ {print}' "$source" >> "$out/main.swift"
cat >> "$out/main.swift" <<'SWIFT'
}
let source = Battery()
let machine = Machine(source)
machine.setBattery(charge: 100, connectivity: 1)
machine.setBattery(charge: 78, connectivity: 1)
machine.setBattery(charge: 78, connectivity: 1)
precondition(source.charges == [78] && source.connections.isEmpty, "Charge sync reissued a power-source change")
machine.setBattery(charge: 78, connectivity: 2)
machine.setBattery(charge: 77, connectivity: 2)
machine.setBattery(charge: 77, connectivity: 1)
precondition(source.charges == [78, 77] && source.connections == [2, 1], "Real battery changes must propagate once")
print("Battery charge and connectivity synchronization passed")
SWIFT
xcrun swiftc -module-cache-path "$out/module-cache" "$out/main.swift" -o "$out/test"
"$out/test"
