import Foundation

/// Pure-Swift Apple Silicon 4-bit SPRR shadow stage-1 page-table synthesizer
/// for running unmodified D16AP TXM (GL0) on standard ARMv8-A EL1/EL0 HVF.
/// Reads SPTM's authoritative guest TTBR1 page tables and translates each leaf
/// PTE's 4-bit SPRR index via live `(SPRR_PERM_EL0, SPRR_PERM_EL1)` into
/// standard ARM64 `{UXN, PXN, AP[2:1]}` bits with `nG = 1` for ASID isolation.
struct VPhoneAPShadow: Sendable {
    static let pageSize = VPhoneDeviceRAM.pageSize
    static let arenaPages = 256
    static let arenaBytes = arenaPages * pageSize // 4 MiB

    private static let paMask: UInt64 = 0x0000_FFFF_FFFF_C000
    private static let permMask: UInt64 = (UInt64(3) << 6) | (UInt64(3) << 53)
    private static let tableAttrMask: UInt64 = 0xF800_0000_0000_0000
    private static let nonGlobalBit: UInt64 = UInt64(1) << 11

    let arenaBase: UInt64
    let arenaSize: Int
    private(set) var guestTTBR0: UInt64 = 0
    private(set) var guestTTBR1: UInt64 = 0
    private(set) var active = false
    private(set) var rebuilds = 0
    private(set) var lastPagesUsed = 0
    private(set) var lastLeafCount = 0
    private var nextASID: UInt64 = 1
    private var bankIndex = 0
    private struct BankKey: Equatable, Sendable {
        var guestTTBR1: UInt64 = 0
        var tcr: UInt64 = 0
        var sprr0: UInt64 = 0
        var sprr1: UInt64 = 0
        var guarded: Bool = false
        var rootPA: UInt64 = 0
        var pagesUsed: Int = 0
        var leafCount: Int = 0
        var valid: Bool = false
    }
    private var bankCache = [BankKey(), BankKey()]
    private(set) var cacheHits = 0

    mutating func invalidateCache() {
        bankCache[0].valid = false
        bankCache[1].valid = false
    }

    init(arenaBase: UInt64, arenaSize: Int = Self.arenaBytes) throws {
        let page = UInt64(Self.pageSize)
        guard arenaBase.isMultiple(of: page), arenaSize >= 16 * Self.pageSize,
              arenaSize.isMultiple(of: Self.pageSize),
              UInt64(arenaSize) <= UInt64.max - arenaBase else {
            throw VPhoneT8110Error("Invalid AP shadow page-table arena")
        }
        self.arenaBase = arenaBase
        self.arenaSize = arenaSize
    }

    /// Extract the 4-bit Apple Silicon SPRR index from a guest leaf/block PTE:
    /// `AP[2:1]` (bits [7:6]) in the upper two bits, `{UXN, PXN}` (bits [54:53]) in the lower two.
    static func sprrIndex(pte: UInt64) -> Int {
        Int(((pte >> 4) & 0xC) | ((pte >> 53) & 0x3))
    }

    /// Translate Apple Silicon 4-bit SPRR nibbles `(n0, n1)` into standard ARM64
    /// leaf permission bits `{UXN (54), PXN (53), AP[2:1] (7:6)}`, or `nil` when unmapped.
    /// In guarded mode (`guarded == true`), GL1 uses the upper 2 bits of `n1` (falling back
    /// to lower 2 bits); in normal EL1 (`guarded == false`), EL1 uses `n1 & 3` with
    /// Apple encodings `7 -> ---` and `9 -> --x` (matching `VPhoneSPRR.permission`).
    static func decodeSPRRPermBits(n0: UInt32, n1: UInt32, guarded: Bool = true) -> UInt64? {
        if n0 != 0 {
            if n0 == 0x7 || n0 == 0xD {
                return (1 << 6) | (1 << 53) // EL0 RWX, PXN=1
            }
            let p0 = (n0 & 3) != 0 ? (n0 & 3) : ((n0 >> 2) & 3)
            if p0 == 3 { return (1 << 6) | (1 << 54) | (1 << 53) } // EL0 RW, NX
            if p0 == 1 { return (3 << 6) | (1 << 53) }             // EL0 RX, PXN=1
            return (3 << 6) | (1 << 54) | (1 << 53)                // EL0 RO, NX
        }
        if !guarded {
            if n1 == 7 { return nil }
            if n1 == 9 { return (2 << 6) | (1 << 54) }             // EL1 RX (--x)
            switch n1 & 3 {
            case 3: return (1 << 54) | (1 << 53)                   // EL1 RW, NX
            case 1: return (2 << 6) | (1 << 54)                    // EL1 RX
            case 2: return (2 << 6) | (1 << 54) | (1 << 53)        // EL1 RO, NX
            default: return nil
            }
        }
        if n1 != 0 {
            let hi1 = (n1 >> 2) & 3
            let lo1 = n1 & 3
            if (hi1 == 3 && lo1 == 1) || (hi1 == 1 && lo1 == 3) {
                return 1 << 54 // EL1 RWX
            }
            let p1 = hi1 != 0 ? hi1 : lo1
            if p1 == 3 { return (1 << 54) | (1 << 53) }            // EL1 RW, NX
            if p1 == 1 { return (2 << 6) | (1 << 54) }             // EL1 RX
            return (2 << 6) | (1 << 54) | (1 << 53)                // EL1 RO, NX
        }
        return nil
    }

    /// Translate one guest leaf/block descriptor using live `(sprr0, sprr1)`.
    static func translateLeaf(_ pte: UInt64, sprr0: UInt64, sprr1: UInt64, guarded: Bool = true) -> UInt64 {
        let idx = sprrIndex(pte: pte)
        let n0 = UInt32((sprr0 >> (idx * 4)) & 0xF)
        let n1 = UInt32((sprr1 >> (idx * 4)) & 0xF)
        guard let perm = decodeSPRRPermBits(n0: n0, n1: n1, guarded: guarded) else { return 0 }
        return (pte & ~permMask) | perm | nonGlobalBit
    }

    mutating func recordGuestRoots(ttbr0: UInt64, ttbr1: UInt64) {
        if !active {
            guestTTBR0 = ttbr0
            guestTTBR1 = ttbr1
        } else {
            let ttbr1PA = ttbr1 & Self.paMask
            if ttbr1PA < arenaBase || ttbr1PA >= arenaBase + UInt64(arenaSize) {
                guestTTBR1 = ttbr1
            }
            if (ttbr0 & 0x0000_FFFF_FFFF_FFFF) != (guestTTBR0 & 0x0000_FFFF_FFFF_FFFF) {
                guestTTBR0 = ttbr0
            }
        }
    }

    mutating func deactivate() -> (ttbr0: UInt64, ttbr1: UInt64)? {
        guard active else { return nil }
        active = false
        return (guestTTBR0, guestTTBR1)
    }

    /// Rebuild a shadow TTBR1 hierarchy in the reserved arena from `guestTTBR1` and
    /// live `(sprr0, sprr1)`. Places the fresh ASID in `TTBR0_EL1[63:48]` when
    /// `TCR_EL1.A1 == 0` (D16AP default) or `TTBR1_EL1[63:48]` when `A1 == 1`.
    mutating func rebuild(guestTTBR0: UInt64, guestTTBR1: UInt64, tcr: UInt64, sprr0: UInt64, sprr1: UInt64,
                          guarded: Bool = true,
                          readU64: (UInt64) -> UInt64?,
                          writeZeroPage: (UInt64) -> Void,
                          writeU64: (UInt64, UInt64) -> Void) throws -> (ttbr0: UInt64, ttbr1: UInt64) {
        guard ((tcr >> 30) & 3) == 1 else {
            throw VPhoneT8110Error("Unsupported TTBR1 granule for AP shadow tables")
        }
        let t1sz = (tcr >> 16) & 0x3F
        guard t1sz >= 17 && t1sz <= 28 else {
            throw VPhoneT8110Error("Unsupported T1SZ \(t1sz) for AP shadow tables")
        }
        let rootPA = guestTTBR1 & Self.paMask
        guard rootPA != 0 else { throw VPhoneT8110Error("Missing guest TTBR1 root") }
        let l1Count = 1 << (64 - Int(t1sz) - 36)
        let bankPages = (arenaSize / Self.pageSize) / 2
        let bankBase = arenaBase + UInt64(bankIndex * bankPages * Self.pageSize)
        var usedPages = 0
        func allocPage() throws -> UInt64 {
            guard usedPages < bankPages else {
                throw VPhoneT8110Error("AP shadow page-table arena exhausted (\(bankPages) pages)")
            }
            let pa = bankBase + UInt64(usedPages * Self.pageSize)
            usedPages += 1
            writeZeroPage(pa)
            return pa
        }

        let shadowL1 = try allocPage()
        var leaves = 0
        for i1 in 0 ..< l1Count {
            guard let l1Desc = readU64(rootPA + UInt64(i1 * 8)), (l1Desc & 3) == 3 else { continue }
            let guestL2 = l1Desc & Self.paMask
            let shadowL2 = try allocPage()
            writeU64(shadowL1 + UInt64(i1 * 8), (l1Desc & ~Self.paMask & ~Self.tableAttrMask) | shadowL2 | 3)
            for i2 in 0 ..< 2048 {
                guard let l2Desc = readU64(guestL2 + UInt64(i2 * 8)), (l2Desc & 1) != 0 else { continue }
                if (l2Desc & 3) == 1 {
                    let translated = Self.translateLeaf(l2Desc, sprr0: sprr0, sprr1: sprr1, guarded: guarded)
                    writeU64(shadowL2 + UInt64(i2 * 8), translated)
                    if translated != 0 { leaves += 1 }
                    continue
                }
                guard (l2Desc & 3) == 3 else { continue }
                let guestL3 = l2Desc & Self.paMask
                let shadowL3 = try allocPage()
                writeU64(shadowL2 + UInt64(i2 * 8), (l2Desc & ~Self.paMask & ~Self.tableAttrMask) | shadowL3 | 3)
                for i3 in 0 ..< 2048 {
                    guard let l3Desc = readU64(guestL3 + UInt64(i3 * 8)), (l3Desc & 3) == 3 else { continue }
                    let translated = Self.translateLeaf(l3Desc, sprr0: sprr0, sprr1: sprr1, guarded: guarded)
                    writeU64(shadowL3 + UInt64(i3 * 8), translated)
                    if translated != 0 { leaves += 1 }
                }
            }
        }
        let asid = nextASID
        nextASID = (nextASID % 254) + 1
        let writtenSlot = bankIndex
        bankIndex ^= 1
        bankCache[writtenSlot].valid = false
        self.guestTTBR0 = guestTTBR0
        self.guestTTBR1 = guestTTBR1
        active = true
        rebuilds += 1
        lastPagesUsed = usedPages
        lastLeafCount = leaves
        let asidInTTBR1 = ((tcr >> 22) & 1) != 0
        if asidInTTBR1 {
            return (guestTTBR0, (asid << 48) | shadowL1)
        }
        return ((asid << 48) | (guestTTBR0 & 0x0000_FFFF_FFFF_FFFF), shadowL1)
    }

    /// High-throughput direct-RAM variant of `rebuild` with a precomputed 16-entry SPRR
    /// permission table. Produces bit-identical shadow page tables and counters while
    /// avoiding per-entry closure overhead during high-frequency XNU SPTM calls.
    mutating func rebuildDirect(guestTTBR0: UInt64, guestTTBR1: UInt64, tcr: UInt64,
                                sprr0: UInt64, sprr1: UInt64, guarded: Bool = true,
                                useCache: Bool = false,
                                ramBase: UInt64, ramSize: Int,
                                ramPointer: UnsafeMutableRawPointer) throws -> (ttbr0: UInt64, ttbr1: UInt64) {
        if useCache {
            for slot in 0 ..< 2 {
                let entry = bankCache[slot]
                if entry.valid && entry.guestTTBR1 == guestTTBR1 && entry.tcr == tcr &&
                    entry.sprr0 == sprr0 && entry.sprr1 == sprr1 && entry.guarded == guarded {
                    let asid = nextASID
                    nextASID = (nextASID % 254) + 1
                    bankIndex = slot ^ 1
                    self.guestTTBR0 = guestTTBR0
                    self.guestTTBR1 = guestTTBR1
                    active = true
                    cacheHits += 1
                    lastPagesUsed = entry.pagesUsed
                    lastLeafCount = entry.leafCount
                    let asidInTTBR1 = ((tcr >> 22) & 1) != 0
                    if asidInTTBR1 {
                        return (guestTTBR0, (asid << 48) | entry.rootPA)
                    }
                    return ((asid << 48) | (guestTTBR0 & 0x0000_FFFF_FFFF_FFFF), entry.rootPA)
                }
            }
        }
        guard ((tcr >> 30) & 3) == 1 else {
            throw VPhoneT8110Error("Unsupported TTBR1 granule for AP shadow tables")
        }
        let t1sz = (tcr >> 16) & 0x3F
        guard t1sz >= 17 && t1sz <= 28 else {
            throw VPhoneT8110Error("Unsupported T1SZ \(t1sz) for AP shadow tables")
        }
        let rootPA = guestTTBR1 & Self.paMask
        let ramSizeU64 = UInt64(ramSize)
        let pageSizeU64 = UInt64(Self.pageSize)
        guard rootPA != 0, rootPA >= ramBase, rootPA - ramBase <= ramSizeU64 - pageSizeU64 else {
            throw VPhoneT8110Error("Missing guest TTBR1 root")
        }
        var permTable = (UInt64(0), UInt64(0), UInt64(0), UInt64(0),
                         UInt64(0), UInt64(0), UInt64(0), UInt64(0),
                         UInt64(0), UInt64(0), UInt64(0), UInt64(0),
                         UInt64(0), UInt64(0), UInt64(0), UInt64(0))
        withUnsafeMutableBytes(of: &permTable) { raw in
            let dst = raw.bindMemory(to: UInt64.self)
            for idx in 0 ..< 16 {
                let n0 = UInt32((sprr0 >> (idx * 4)) & 0xF)
                let n1 = UInt32((sprr1 >> (idx * 4)) & 0xF)
                if let perm = Self.decodeSPRRPermBits(n0: n0, n1: n1, guarded: guarded) {
                    dst[idx] = perm | Self.nonGlobalBit
                }
            }
        }
        let l1Count = 1 << (64 - Int(t1sz) - 36)
        let bankPages = (arenaSize / Self.pageSize) / 2
        let bankBase = arenaBase + UInt64(bankIndex * bankPages * Self.pageSize)
        var usedPages = 0
        func allocPage() throws -> (pa: UInt64, ptr: UnsafeMutablePointer<UInt64>) {
            guard usedPages < bankPages else {
                throw VPhoneT8110Error("AP shadow page-table arena exhausted (\(bankPages) pages)")
            }
            let pa = bankBase + UInt64(usedPages * Self.pageSize)
            usedPages += 1
            guard pa >= ramBase, pa - ramBase <= ramSizeU64 - pageSizeU64 else {
                throw VPhoneT8110Error("AP shadow page outside RAM")
            }
            let ptr = ramPointer.advanced(by: Int(pa - ramBase))
            memset(ptr, 0, Self.pageSize)
            return (pa, ptr.assumingMemoryBound(to: UInt64.self))
        }
        func tablePtr(_ pa: UInt64) -> UnsafePointer<UInt64>? {
            guard pa >= ramBase, pa.isMultiple(of: pageSizeU64), pa - ramBase <= ramSizeU64 - pageSizeU64 else {
                return nil
            }
            return UnsafeRawPointer(ramPointer.advanced(by: Int(pa - ramBase))).assumingMemoryBound(to: UInt64.self)
        }

        let (shadowL1PA, shadowL1) = try allocPage()
        let guestL1 = UnsafeRawPointer(ramPointer.advanced(by: Int(rootPA - ramBase))).assumingMemoryBound(to: UInt64.self)
        var leaves = 0
        try withUnsafeBytes(of: &permTable) { permRaw in
            let perms = permRaw.bindMemory(to: UInt64.self)
            let invPermMask = ~Self.permMask
            let keepTableMask = ~Self.paMask & ~Self.tableAttrMask
            for i1 in 0 ..< l1Count {
                let l1Desc = UInt64(littleEndian: guestL1[i1])
                guard (l1Desc & 3) == 3, let guestL2 = tablePtr(l1Desc & Self.paMask) else { continue }
                let (shadowL2PA, shadowL2) = try allocPage()
                shadowL1[i1] = ((l1Desc & keepTableMask) | shadowL2PA | 3).littleEndian
                for i2 in 0 ..< 2048 {
                    let l2Desc = UInt64(littleEndian: guestL2[i2])
                    let low2 = l2Desc & 3
                    if low2 == 0 { continue }
                    if low2 == 1 {
                        let idx = Int(((l2Desc >> 4) & 0xC) | ((l2Desc >> 53) & 0x3))
                        let perm = perms[idx]
                        if perm != 0 {
                            shadowL2[i2] = ((l2Desc & invPermMask) | perm).littleEndian
                            leaves += 1
                        }
                        continue
                    }
                    guard low2 == 3, let guestL3 = tablePtr(l2Desc & Self.paMask) else { continue }
                    let (shadowL3PA, shadowL3) = try allocPage()
                    shadowL2[i2] = ((l2Desc & keepTableMask) | shadowL3PA | 3).littleEndian
                    for i3 in 0 ..< 2048 {
                        let l3Desc = UInt64(littleEndian: guestL3[i3])
                        if (l3Desc & 3) != 3 { continue }
                        let idx = Int(((l3Desc >> 4) & 0xC) | ((l3Desc >> 53) & 0x3))
                        let perm = perms[idx]
                        if perm != 0 {
                            shadowL3[i3] = ((l3Desc & invPermMask) | perm).littleEndian
                            leaves += 1
                        }
                    }
                }
            }
        }
        let asid = nextASID
        nextASID = (nextASID % 254) + 1
        let writtenSlot = bankIndex
        bankIndex ^= 1
        if useCache {
            bankCache[writtenSlot] = BankKey(
                guestTTBR1: guestTTBR1, tcr: tcr, sprr0: sprr0, sprr1: sprr1,
                guarded: guarded, rootPA: shadowL1PA, pagesUsed: usedPages,
                leafCount: leaves, valid: true
            )
        } else {
            bankCache[writtenSlot].valid = false
        }
        self.guestTTBR0 = guestTTBR0
        self.guestTTBR1 = guestTTBR1
        active = true
        rebuilds += 1
        lastPagesUsed = usedPages
        lastLeafCount = leaves
        let asidInTTBR1 = ((tcr >> 22) & 1) != 0
        if asidInTTBR1 {
            return (guestTTBR0, (asid << 48) | shadowL1PA)
        }
        return ((asid << 48) | (guestTTBR0 & 0x0000_FFFF_FFFF_FFFF), shadowL1PA)
    }
}
