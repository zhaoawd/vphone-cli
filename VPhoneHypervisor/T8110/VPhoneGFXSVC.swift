import Foundation

/// A single vCPU's EL1 vector observer. Only the breakpoint moves.
/// The firmware executes the vector entry and the rest of its handler.
struct VPhoneGFXSVC {
    private let base, entry: UInt64
    private let text: Data
    private let limit: Int
    private var saved: (elr: UInt64, spsr: UInt64)?
    private(set) var completed = 0
    var pending: Bool { saved != nil }

    init(base: UInt64, text: Data, vector: UInt64?, limit: Int) throws {
        let invalid = VPhoneT8110Error("Unsupported GFX EL1 SVC vector")
        guard let vector, vector >= base, vector.isMultiple(of: 0x800),
              text.count >= 0x800, base <= UInt64.max - UInt64(text.count),
              vector - base <= text.count - 0x800, limit == 1 || limit == 4 else { throw invalid }
        // SUB SP, SP, #imm12. The first instruction falls through.
        let word = text.u32(Int(vector - base))
        guard word & 0xFFC0_03FF == 0xD100_03FF, word >> 10 & 0xFFF != 0 else { throw invalid }
        self.base = base
        self.text = text
        entry = vector
        self.limit = limit
    }

    mutating func next(pc: UInt64, vector: UInt64, watched: UInt64,
                       esr: UInt64, elr: UInt64, spsr: UInt64) -> UInt64? {
        guard vector == entry, pc == watched, esr == 0x5600_0000,
              spsr & 0x1F == 4, completed < limit else { return nil }
        if let saved {
            guard pc == entry + 4, saved.elr == elr, saved.spsr == spsr else { return nil }
            self.saved = nil
            completed += 1
            return entry
        }
        guard pc == entry, elr.isMultiple(of: 4), elr >= base + 4, elr - base < text.count,
              text.u32(Int(elr - base) - 4) == 0xD400_0001 else { return nil }
        saved = (elr, spsr)
        return entry + 4
    }
}
