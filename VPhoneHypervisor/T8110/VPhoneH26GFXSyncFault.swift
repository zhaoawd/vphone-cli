import Foundation

// MARK: - Post-GEXIT EL1 Synchronous Fault Classification

/// Read-only decoder and classifier for an EL1 synchronous exception observed
/// at the guest vector table. Separates architectural Stage-1 translation and
/// register/memory facts from unverified peripheral or MMIO assumptions.
struct VPhoneH26GFXSyncFault: Encodable, Equatable {
    enum Classification: String, Encodable, Equatable {
        case nullBaseDisabledTTBR0Read
        case nullBaseDisabledTTBR0Write
        case disabledTTBR0Read
        case disabledTTBR0Write
        case stage1TranslationRead
        case stage1TranslationWrite
        case stage1PermissionRead
        case stage1PermissionWrite
        case stage1OtherDataAbort
        case nonDataAbort
    }

    enum AddressSpace: String, Encodable, Equatable {
        case ttbr0
        case ttbr1
    }

    struct DecodedInstruction: Equatable {
        let word: UInt32
        let write: Bool
        let width: Int
        let baseRegister: Int
        let targetRegister: Int
        let offset: UInt64
    }

    struct Access: Encodable, Equatable {
        let word: String
        let write: Bool
        let width: Int
        let baseRegister: Int
        let targetRegister: Int
        let baseValue: String
        let offset: UInt64
        let computedAddress: String
        let matchesFAR: Bool
    }

    struct BaseLoad: Encodable, Equatable {
        let sourceOffset: Int
        let objectRegister: Int
        let objectAddress: String
        let fieldOffset: UInt64
        let loadedValue: String
        let matchesBase: Bool
    }

    struct PlatformParameter: Encodable, Equatable {
        let tag: String
        let offset: Int
        let width: Int
        let value: UInt64
    }

    static let platformParameterSpecs: [(tag: String, width: Int)] = [
        ("CpAd", 8),
        ("WrAd", 8),
        ("IOBA", 8),
        ("IOSZ", 4),
    ]

    let classification: Classification
    let stage1Only: Bool
    let faultPC: String
    let faultPCOffset: Int?
    let link: String?
    let linkOffset: Int?
    let far: String
    let esr: String
    let ec: UInt32
    let write: Bool?
    let dfsc: UInt32?
    let faultKind: String
    let addressSpace: AddressSpace
    let epd0: Bool
    let epd1: Bool
    let translationDisabled: Bool
    let ttbr0Base: String
    let access: Access?
    let baseLoad: BaseLoad?
    let platformParameters: [PlatformParameter]

    init(elr: UInt64, esr: UInt64, far: UInt64, spsr: UInt64,
         tcr: UInt64, ttbr0: UInt64, spEL0: UInt64, spEL1: UInt64,
         virtual: UInt64, text: Data,
         platformParameters: [PlatformParameter] = [],
         register: (UInt32) throws -> UInt64,
         readWord64: (UInt64) throws -> UInt64?) throws {
        let ec = UInt32((esr >> 26) & 0x3F)
        let isDataAbort = ec == 0x25
        let isWrite: Bool? = isDataAbort ? ((esr & 0x40) != 0) : nil
        let dfsc: UInt32? = isDataAbort ? UInt32(esr & 0x3F) : nil

        let faultKind: String
        if let dfsc {
            switch dfsc {
            case 0x04 ... 0x07: faultKind = "translationL\(dfsc - 4)"
            case 0x08 ... 0x0B: faultKind = "accessFlagL\(dfsc - 8)"
            case 0x0C ... 0x0F: faultKind = "permissionL\(dfsc - 12)"
            case 0x21: faultKind = "alignment"
            default: faultKind = "dfsc0x" + String(dfsc, radix: 16)
            }
        } else {
            switch ec {
            case 0x00: faultKind = "unknownInstruction"
            case 0x21: faultKind = "instructionAbortSameEL"
            default: faultKind = "ec0x" + String(ec, radix: 16)
            }
        }

        let addressSpace: AddressSpace = ((far >> 55) & 1) != 0 ? .ttbr1 : .ttbr0
        let epd0 = ((tcr >> 7) & 1) != 0
        let epd1 = ((tcr >> 23) & 1) != 0
        let translationDisabled = (addressSpace == .ttbr0 && epd0) || (addressSpace == .ttbr1 && epd1)
        let ttbr0Base = Self.hex(ttbr0 & 0x0000_FFFF_FFFF_FFFE)

        let faultPCOffset = Self.textOffset(of: elr, virtual: virtual, count: text.count)
        let linkRegister = try register(30)
        let linkOffset = Self.textOffset(of: linkRegister, virtual: virtual, count: text.count)
        let link: String? = linkOffset == nil ? nil : Self.hex(linkRegister)

        let activeSP: UInt64? = switch spsr & 0xF {
        case 4: spEL0
        case 5: spEL1
        default: nil
        }

        var decodedAccess: Access?
        var accessBaseVal: UInt64?
        var resolvedBaseLoad: BaseLoad?

        if isDataAbort, let esrWrite = isWrite, let pcOffset = faultPCOffset,
           let decoded = Self.decodeUnsignedOffsetLoadStore(text.u32(pcOffset)) {
            let baseVal: UInt64?
            if decoded.baseRegister == 31 {
                baseVal = activeSP
            } else {
                baseVal = try register(UInt32(decoded.baseRegister))
            }
            if let baseVal {
                let (computed, overflow) = baseVal.addingReportingOverflow(decoded.offset)
                let matchesFAR = !overflow && computed == far && decoded.write == esrWrite
                decodedAccess = Access(word: Self.hex(UInt64(decoded.word)),
                                       write: decoded.write,
                                       width: decoded.width,
                                       baseRegister: decoded.baseRegister,
                                       targetRegister: decoded.targetRegister,
                                       baseValue: Self.hex(baseVal),
                                       offset: decoded.offset,
                                       computedAddress: Self.hex(computed),
                                       matchesFAR: matchesFAR)
                accessBaseVal = baseVal
                if matchesFAR, decoded.baseRegister < 31 {
                    resolvedBaseLoad = try Self.findBaseLoad(pcOffset: pcOffset,
                                                             baseRegister: decoded.baseRegister,
                                                             baseValue: baseVal,
                                                             activeSP: activeSP,
                                                             text: text,
                                                             register: register,
                                                             readWord64: readWord64)
                }
            }
        }

        let classification: Classification
        if !isDataAbort {
            classification = .nonDataAbort
        } else if let dfsc, let esrWrite = isWrite {
            switch dfsc {
            case 0x04 ... 0x07:
                if addressSpace == .ttbr0 && epd0 {
                    if let decodedAccess, decodedAccess.matchesFAR, accessBaseVal == 0 {
                        classification = esrWrite ? .nullBaseDisabledTTBR0Write : .nullBaseDisabledTTBR0Read
                    } else {
                        classification = esrWrite ? .disabledTTBR0Write : .disabledTTBR0Read
                    }
                } else {
                    classification = esrWrite ? .stage1TranslationWrite : .stage1TranslationRead
                }
            case 0x0C ... 0x0F:
                classification = esrWrite ? .stage1PermissionWrite : .stage1PermissionRead
            default:
                classification = .stage1OtherDataAbort
            }
        } else {
            classification = .stage1OtherDataAbort
        }

        self.classification = classification
        stage1Only = isDataAbort
        faultPC = Self.hex(elr)
        self.faultPCOffset = faultPCOffset
        self.link = link
        self.linkOffset = linkOffset
        self.far = Self.hex(far)
        self.esr = Self.hex(esr)
        self.ec = ec
        write = isWrite
        self.dfsc = dfsc
        self.faultKind = faultKind
        self.addressSpace = addressSpace
        self.epd0 = epd0
        self.epd1 = epd1
        self.translationDisabled = translationDisabled
        self.ttbr0Base = ttbr0Base
        access = decodedAccess
        baseLoad = resolvedBaseLoad
        self.platformParameters = platformParameters
    }

    // MARK: - Instruction Decoding & Base-Pointer Provenance

    /// Decode an ARM64 unsigned-offset scalar 32-bit or 64-bit load/store:
    /// `LDR/STR Wt, [Xn|SP, #pimm]` or `LDR/STR Xt, [Xn|SP, #pimm]`.
    static func decodeUnsignedOffsetLoadStore(_ word: UInt32) -> DecodedInstruction? {
        let opcode = word & 0xFFC0_0000
        let write: Bool
        let width: Int
        let scale: UInt64
        switch opcode {
        case 0xB940_0000: (write, width, scale) = (false, 4, 2)
        case 0xB900_0000: (write, width, scale) = (true, 4, 2)
        case 0xF940_0000: (write, width, scale) = (false, 8, 3)
        case 0xF900_0000: (write, width, scale) = (true, 8, 3)
        default: return nil
        }
        let imm12 = UInt64((word >> 10) & 0xFFF)
        let rn = Int((word >> 5) & 31)
        let rt = Int(word & 31)
        return DecodedInstruction(word: word, write: write, width: width,
                                  baseRegister: rn, targetRegister: rt, offset: imm12 << scale)
    }

    /// Inspect up to 4 preceding straight-line loads for `LDR X<baseRegister>, [X<obj>, #imm]`
    /// to verify whether the base register came directly from a zeroed device-object slot.
    private static func findBaseLoad(pcOffset: Int, baseRegister: Int, baseValue: UInt64,
                                     activeSP: UInt64?, text: Data,
                                     register: (UInt32) throws -> UInt64,
                                     readWord64: (UInt64) throws -> UInt64?) throws -> BaseLoad? {
        var clobbered = Set<Int>()
        for step in 1 ... 4 {
            let offset = pcOffset - step * 4
            guard offset >= 0, offset <= text.count - 4 else { break }
            let word = text.u32(offset)
            let opcode = word & 0xFFC0_0000
            if opcode == 0xF940_0000 {
                let rt = Int(word & 31)
                let rn = Int((word >> 5) & 31)
                let fieldOffset = UInt64((word >> 10) & 0xFFF) << 3
                if rt == baseRegister {
                    guard !clobbered.contains(rn) else { return nil }
                    let objectAddress: UInt64
                    if rn == 31 {
                        guard let activeSP else { return nil }
                        objectAddress = activeSP
                    } else {
                        objectAddress = try register(UInt32(rn))
                    }
                    let (slotVA, overflow) = objectAddress.addingReportingOverflow(fieldOffset)
                    guard !overflow, let loaded = try readWord64(slotVA) else { return nil }
                    return BaseLoad(sourceOffset: offset,
                                    objectRegister: rn,
                                    objectAddress: hex(objectAddress),
                                    fieldOffset: fieldOffset,
                                    loadedValue: hex(loaded),
                                    matchesBase: loaded == baseValue)
                }
                if rt != 31 { clobbered.insert(rt) }
                continue
            }
            // Allow intervening straight-line scalar loads (32-bit LDR / LDRB) into other registers.
            if opcode == 0xB940_0000 || opcode == 0x3940_0000 {
                let rt = Int(word & 31)
                guard rt != baseRegister else { return nil }
                if rt != 31 { clobbered.insert(rt) }
                continue
            }
            break
        }
        return nil
    }

    // MARK: - RTKit Platform Parameter Inspection

    /// Read the four platform MMIO initialization tags (`CpAd`, `WrAd`, `IOBA`, `IOSZ`)
    /// from an immutable `_rtk_patchbay` section without modifying any bytes.
    static func platformParameters(in preload: Data, section: VPhoneASCPreload.Section) throws -> [PlatformParameter] {
        guard section.offset >= 0, section.size > 0,
              section.offset <= preload.count, section.size <= preload.count - section.offset else {
            throw VPhoneT8110Error("Invalid RTKit patchbay section bounds")
        }
        let args = try VPhoneRTKitParameters(preload[section.offset ..< section.offset + section.size])
        return try platformParameterSpecs.map { spec in
            switch spec.width {
            case 8:
                let rel = try args.wordOffset(spec.tag)
                return PlatformParameter(tag: spec.tag, offset: section.offset + rel,
                                         width: 8, value: try args.word(spec.tag))
            case 4:
                let rel = try args.uint32Offset(spec.tag)
                return PlatformParameter(tag: spec.tag, offset: section.offset + rel,
                                         width: 4, value: UInt64(try args.uint32(spec.tag)))
            default:
                throw VPhoneT8110Error("Unsupported RTKit platform parameter width")
            }
        }
    }

    private static func textOffset(of address: UInt64, virtual: UInt64, count: Int) -> Int? {
        guard count >= 4, address >= virtual, address.isMultiple(of: 4),
              address - virtual <= UInt64(count - 4) else { return nil }
        return Int(address - virtual)
    }

    private static func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
}
