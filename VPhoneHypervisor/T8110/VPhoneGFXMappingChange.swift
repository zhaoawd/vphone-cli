import Foundation

/// During the first MMU request the guest changes all eight aliases
/// from RW/NX in both banks to R/NX at EL1 and RW/NX at GL1. Derive
/// the range from the faulting address and verify the entire snapshot.
struct VPhoneGFXTableAliases: Encodable, Equatable {
    let address: String
    let offsets: [Int]

    init(far: UInt64, sprr: UInt64, control: UInt64, root: UInt64, before: Data, after: Data) throws {
        let invalid = VPhoneT8110Error("Unexpected GFX page table aliases")
        let size = UInt64(VPhoneDeviceRAM.pageSize)
        func walk(_ va: UInt64, _ bytes: Data) throws -> VPhoneGFXWalk {
            try VPhoneGFXWalk(address: va, control: control, root: root, base: root, tables: bytes)
        }
        let target = try walk(far, after)
        guard before.count == after.count, sprr >> 28 & 15 == 15, sprr >> 52 & 15 == 14,
              target.physical >= root, target.physical - root < after.count,
              far >= target.physical - root else { throw invalid }
        let start = far - (target.physical - root)
        address = "0x" + String(start, radix: 16)
        guard start.isMultiple(of: size), start <= .max - UInt64(before.count - 1) else { throw invalid }
        var expected = before, entries = [Int]()
        for i in stride(from: 0, to: before.count, by: Int(size)) {
            let va = start + UInt64(i), backing = root + UInt64(i)
            let old = try walk(va, before), new = try walk(va, after)
            guard old.plainTables, new.plainTables, old.physical == backing, new.physical == backing,
                  old.leafAddress == new.leafAddress, old.leaf == backing | 0x0060_0000_0000_044B,
                  new.leaf == backing | 0x0020_0000_0000_04CB else { throw invalid }
            let at = Int(old.leafAddress - root)
            expected.putLE(new.leaf, at: at)
            entries.append(at)
        }
        guard expected == after else { throw invalid }
        offsets = entries
    }
}

/// An observed GL1 STR Xt, [Xn, Xm, LSL #3] via a leaf-table alias.
/// This operation can only remove EL1 execute permission from an
/// existing code page. It cannot remap a page or enable writes to code.
struct VPhoneGFXMappingChange: Encodable, Equatable {
    let source, offset, page: Int
    let address: String
    let before, after: UInt64

    init(guarded: Bool, pc: UInt64, instruction: UInt32, far: UInt64,
         virtual: UInt64, physical: UInt64, text: Int, sprr: UInt64,
         control: UInt64, root: UInt64, tables: Data,
         register: (UInt32) throws -> UInt64) throws {
        let bad = VPhoneT8110Error("Unsupported guarded GFX table operation")
        let size = UInt64(VPhoneDeviceRAM.pageSize)
        guard guarded, text >= size, virtual <= .max - UInt64(text),
              pc >= virtual, pc - virtual <= UInt64(text - 4), pc.isMultiple(of: 4),
              instruction & 0xFFE0_FC00 == 0xF820_7800, far.isMultiple(of: 8),
              physical == VPhoneASCPreload.isolatedBase, root >= physical + UInt64(text),
              sprr >> 52 & 15 == 14, sprr >> 48 & 15 == 5, sprr >> 32 & 15 == 6 else { throw bad }
        let rn = instruction >> 5 & 31, rm = instruction >> 16 & 31, rt = instruction & 31
        guard rn != 31, rm != 31, rt != 31 else { throw bad }
        let alias = try register(rn), index = try register(rm), value = try register(rt)
        guard alias.isMultiple(of: size), index < size / 8, far == alias + index * 8 else { throw bad }
        func walk(_ va: UInt64) throws -> VPhoneGFXWalk {
            try VPhoneGFXWalk(address: va, control: control, root: root, base: root, tables: tables)
        }
        let slot = try walk(far)
        guard slot.plainTables, slot.physical >= root, slot.physical - root < tables.count,
              slot.leaf == (slot.physical & ~(size - 1)) | 0x0020_0000_0000_04CB else { throw bad }
        let at = Int(slot.physical - root)
        let old = tables.u64(at)
        let target = old & ~(size - 1)
        guard target >= physical, target - physical < text, old == target | 0x4C3,
              value == target | 0x483 else { throw bad }
        let original = try walk(virtual + (target - physical))
        guard original.plainTables, original.physical == target, original.leaf == old,
              original.leafAddress == slot.physical else { throw bad }
        source = Int(pc - virtual)
        offset = at
        page = Int(target - physical)
        address = "0x" + String(far, radix: 16)
        before = old
        after = value
    }
}
