import Foundation

/// Read-only reconstruction of the high address at the isolated GFX exit.
/// This handles the observed 39-bit VA, 36-bit IPA and 16 KiB TTBR1 pages.
/// Block descriptors and tables outside the firmware reservation are rejected.
/// Results never grant permissions and never supply translations to a vCPU.
struct VPhoneGFXWalk: Encodable {
    struct Step: Encodable {
        let entry: String
        let descriptor: String
    }

    let path: [Step]
    let ipa: String

    init(address: UInt64, control: UInt64, root: UInt64, base: UInt64, tables: Data) throws {
        let failure = VPhoneT8110Error("Unsupported GFX translation table or address")
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let limit: UInt64 = 1 << 36
        guard page == 1 << 14, control >> 32 == 1, (control >> 30) & 3 == 1,
              control & (1 << 23) == 0, (control >> 16) & 63 == 25, address | ((1 << 39) - 1) == .max,
              base < limit, base.isMultiple(of: page), root == base,
              tables.count == 8 * Int(page), UInt64(tables.count) <= limit - base else { throw failure }
        var next = root
        var visited = Set<UInt64>()
        var steps = [Step]()
        func hex(_ x: UInt64) -> String { "0x" + String(x, radix: 16) }
        for shift in [36, 25, 14] {
            guard next >= base, next - base <= UInt64(tables.count) - page,
                  visited.insert(next).inserted else { throw failure }
            let index = (address >> shift) & (shift == 36 ? 7 : 2047)
            let entry = next + index * 8
            let descriptor = tables.u64(Int(entry - base))
            guard descriptor & 3 == 3 else { throw failure }
            steps.append(Step(entry: hex(entry), descriptor: hex(descriptor)))
            next = descriptor & 0x0000_FFFF_FFFF_C000
            guard next < limit else { throw failure }
        }
        path = steps
        ipa = hex(next | (address & (page - 1)))
    }
}
