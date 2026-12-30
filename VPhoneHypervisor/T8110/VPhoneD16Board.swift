import Foundation

struct VPhoneD16Device: Encodable {
    struct Window: Encodable {
        let index: Int
        let base: UInt64
        let size: UInt64
    }

    let compatible: String
    let windows: [Window]
    let interrupts: [UInt32]
    let mappers: [String]
    let clockGates: [UInt32]
    let powerGates: [UInt32]

    var base: UInt64 { windows[0].base }
    var size: UInt64 { windows[0].size }
}

struct VPhoneDARTMapper: Encodable, Hashable {
    let controller: String
    let stream: UInt32
    let streamCount: UInt32
    let base: UInt64
    let size: UInt64
}

struct VPhoneANSLayout: Encodable {
    let nvme, sart: VPhoneD16Device.Window
    let irq, queueEntries, sartVersion: UInt32
    let sartPowerOffset: UInt32
}

/// Immutable board data, taken from the Customer tree before any VM-specific edits.
struct VPhoneD16Board: Encodable {
    let width: Int
    let height: Int
    let cpuTypes: [String]
    let cpus: VPhoneCPUClusterLayout
    let devices: [String: VPhoneD16Device]
    let dartMappers: [String: VPhoneDARTMapper]
    let pmgr: VPhonePMGRLayout
    let storage: VPhoneANSLayout
    let templateSize: Int

    var aic: VPhoneD16Device { devices["aic"]! }
    var uart: VPhoneD16Device { devices["uart0"]! }

    init(directory: URL) throws {
        let firmware = try VPhoneD16Firmware(manifest: Data(contentsOf: directory.appendingPathComponent("BuildManifest.plist")))
        let image = try Data(contentsOf: directory.appendingPathComponent(firmware.treePath))
        try firmware.verifyTree(image)
        self = try VPhoneD16Firmware.decoded(image) { try Self(raw: $0) }
    }

    init(raw: UnsafeBufferPointer<UInt8>) throws {
        guard let root = vphone_dt_parse(raw.baseAddress, raw.count) else {
            throw VPhoneT8110Error("Malformed D16AP tree")
        }
        defer { vphone_dt_free(root) }
        templateSize = vphone_dt_serialize_template(root, nil)
        guard templateSize == raw.count else { throw VPhoneT8110Error("Unexpected trailing device tree data") }
        var encoded = [UInt8](repeating: 0, count: templateSize)
        guard vphone_dt_serialize_template(root, &encoded) == templateSize, encoded.elementsEqual(raw) else {
            throw VPhoneT8110Error("Lossy device tree round trip")
        }
        let tree = Node(root)
        let bus = try tree.child("arm-io")
        guard try tree.string("model") == "iPhone14,4", try tree.string("compatible") == "D16AP",
              try bus.string("compatible") == "arm-io,t8110"
        else { throw VPhoneT8110Error("Device tree is not D16AP") }
        let cpus = try tree.child("cpus").children()
        cpuTypes = try cpus.map { try $0.string("cluster-type") }
        let display = try bus.child("disp0")
        width = try Int(display.word("canvas-width"))
        height = try Int(display.word("canvas-height"))
        guard width == 1125, height == 2436, cpuTypes == ["E", "E", "E", "E", "P", "P"] else {
            throw VPhoneT8110Error("Unexpected D16AP display or CPU topology")
        }

        let ranges = try bus.words("ranges", UInt64.self)
        guard ranges.count.isMultiple(of: 3), !ranges.isEmpty else { throw VPhoneT8110Error("Invalid arm-io ranges") }
        let names = ["aic", "uart0", "pmgr", "smc", "ans", "sart-ans", "sep", "dart-sep", "mtp", "dart-mtp",
                     "sgx", "gfx-asc", "dcp", "disp0", "dart-dcp", "dart-disp0", "scaler0", "dart-scaler"]
        let aicHandle = try bus.child("aic").word("AAPL,phandle")
        var mappers: [UInt32: String] = [:]
        var dart: [String: VPhoneDARTMapper] = [:]
        for device in bus.children() {
            let name = try device.string("name")
            let mapperNodes: [Node]
            switch name {
            case "sart-ans", "mapper-gfx-asc": mapperNodes = [device]
            case "dart-sep", "dart-dcp", "dart-disp0", "dart-scaler", "dart-mtp": mapperNodes = device.children()
            default: continue
            }
            for mapper in mapperNodes {
                let handle = try mapper.word("AAPL,phandle")
                guard mappers[handle] == nil else { throw VPhoneT8110Error("Duplicate mapper") }
                let mapperName = try mapper.string("name")
                mappers[handle] = mapperName
                if name.hasPrefix("dart-") {
                    let stream = try mapper.word("reg"), count = try device.word("sid-count")
                    let base = try device.scalar("vm-base"), size = try device.scalar("vm-size")
                    guard try device.string("compatible") == "dart,t8110", try device.word("page-size") == 16384,
                          stream < count, try device.words("sid", UInt32.self).contains(stream),
                          base < 1 << 36, size > 0, size <= (1 << 36) - base, dart[mapperName] == nil else {
                        throw VPhoneT8110Error("Invalid stream or aperture for \(mapperName)")
                    }
                    dart[mapperName] = VPhoneDARTMapper(controller: name, stream: stream, streamCount: count,
                                                       base: base, size: size)
                }
            }
        }
        var result: [String: VPhoneD16Device] = [:]
        for name in names {
            let node = try bus.child(name)
            let windows = try node.windows(ranges: ranges)
            let interrupts = try node.words("interrupts", UInt32.self, optional: true)
            if !interrupts.isEmpty, try node.word("interrupt-parent") != aicHandle {
                throw VPhoneT8110Error("Unexpected interrupt controller for \(name)")
            }
            let links = try node.words("iommu-parent", UInt32.self, optional: true).map { handle in
                guard let mapper = mappers[handle] else { throw VPhoneT8110Error("Unknown mapping for \(name)") }
                return mapper
            }
            result[name] = try VPhoneD16Device(compatible: node.string("compatible"), windows: windows,
                                              interrupts: interrupts, mappers: links,
                                              clockGates: node.words("clock-gates", UInt32.self, optional: true),
                                              powerGates: node.words("power-gates", UInt32.self, optional: true))
        }
        guard result["aic"]?.compatible == "aic,2", result["uart0"]?.compatible == "uart-1,samsung",
              result["sgx"]?.compatible == "gpu,t8110", result["gfx-asc"]?.mappers == ["mapper-gfx-asc"],
              result["disp0"]?.mappers == ["mapper-disp0", "mapper-disp0-piodma"],
              result["dcp"]?.mappers == ["mapper-dcp"], result["ans"]?.mappers == ["sart-ans"]
        else { throw VPhoneT8110Error("Incompatible D16AP devices") }
        let power = try bus.child("pmgr")
        guard let controller = result["pmgr"], controller.compatible == "pmgr1,t8110" else {
            throw VPhoneT8110Error("Invalid PMGR controller")
        }
        pmgr = try VPhonePMGRLayout(records: Data(power.bytes("devices")),
                                    registers: power.words("ps-regs", UInt32.self), windows: controller.windows)
        let coreOffset = UInt64(try power.word("misc-cores-offset"))
        let cores = try cpus.enumerated().map { index, node -> VPhoneCPUClusterLayout.Core in
            let affinity = try node.word("reg")
            let cluster = Int(try node.word("cluster-id"))
            let registers = try node.words("cpu-impl-reg", UInt64.self)
            guard try node.word("cpu-id") == index, affinity >> 8 == cluster, node.has("no-aic-ipi-required"),
                  registers.count == 2, registers[0].isMultiple(of: 8), registers[1] >= 8,
                  registers[0] <= UInt64.max - registers[1] else { throw VPhoneT8110Error("Invalid CPU topology") }
            return try .init(id: index, cluster: cluster, index: Int(affinity & 255), affinity: affinity,
                             model: node.string("compatible"), implementation: registers[0], span: registers[1])
        }
        guard cores.map(\.affinity) == [0, 1, 2, 3, 0x100, 0x101], Set(cores.map(\.implementation)).count == 6,
              coreOffset.isMultiple(of: 4), coreOffset + 16 <= controller.size else {
            throw VPhoneT8110Error("Invalid D16AP CPU identities or PMGR region")
        }
        self.cpus = VPhoneCPUClusterLayout(cores: cores, start: controller.base + coreOffset)
        let ans = try bus.child("ans"), sart = try bus.child("sart-ans")
        let vector = Int(try ans.word("nvme-interrupt-idx"))
        let queueEntries = try ans.word("nvme-queue-entries")
        let version = try sart.word("sart-version")
        let powerOffset = try sart.word("sart-power-reg-offset")
        guard try ans.string("role") == "ANS2", ans.has("nvme-linear-sq"), queueEntries == 64,
              let controller = result["ans"], controller.interrupts.indices.contains(vector), vector >= 4,
              let nvme = controller.windows.first(where: { $0.index == 3 }), nvme.size >= 0x29124,
              let filter = result["sart-ans"], filter.compatible == "sart,coastguard", version == 3,
              let bank = filter.windows.first(where: { $0.index == 0 }), bank.size >= 0xC0,
              let shared = filter.windows.first(where: { $0.index == 2 }), shared.base == nvme.base,
              sart.has("sart-power-managed"), UInt64(powerOffset) + 4 <= shared.size else {
            throw VPhoneT8110Error("Unexpected ANS2 or SART topology")
        }
        storage = VPhoneANSLayout(nvme: nvme, sart: bank, irq: controller.interrupts[vector],
                                  queueEntries: queueEntries, sartVersion: version, sartPowerOffset: powerOffset)
        devices = result
        dartMappers = dart
        for name in names { _ = try powerPath(name) }
    }
}

extension VPhoneD16Board {
    /// Build a disposable tree from this board. Keep the original device
    /// topology and platform properties, with no PCC merge or identity data.
    static func handoff(_ original: Data, base: UInt64, size: UInt64, regions: [VPhoneAPMemory.Region],
                        references: [String: UInt64], includeBootProperties: Bool = false,
                        uatCarveoutBase: UInt64? = nil, includeDARTIDs: Bool = false,
                        markBootCPURunning: Bool = false, seedEntropy: Bool = false,
                        seedNVRAM: Bool = false, includePlatformProperties: Bool = false) throws -> Data {
        guard let root = original.withUnsafeBytes({
            vphone_dt_parse($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }) else { throw VPhoneT8110Error("Missing AP template tree") }
        defer { vphone_dt_free(root) }
        let tree = Node(root)
        let memory = try tree.child("memory"), chosen = try tree.child("chosen")
        let map = try chosen.child("memory-map")
        guard try tree.word("#address-cells") == 2, try tree.word("#size-cells") == 2,
              try memory.scalar("reg") == 0, try chosen.word("chip-id") == 0, try chosen.word("board-id") == 0 else {
            throw VPhoneT8110Error("Expected a D16AP restore template")
        }
        vphone_dt_set_range(memory.pointer, "reg", base, size)
        for (key, value) in [("board-id", UInt32(8)), ("chip-id", UInt32(0x8110))] {
            withUnsafeBytes(of: value.littleEndian) { vphone_dt_set_prop(chosen.pointer, key, $0.baseAddress, 4) }
            guard try chosen.word(key) == value else { throw VPhoneT8110Error("Failed to set \(key)") }
        }
        if includeBootProperties {
            for (key, value) in [("dram-base", base), ("dram-size", size)] {
                withUnsafeBytes(of: value.littleEndian) { vphone_dt_set_prop(chosen.pointer, key, $0.baseAddress, 8) }
            }
            let ctrrDisabled: UInt32 = 0
            withUnsafeBytes(of: ctrrDisabled.littleEndian) {
                vphone_dt_set_prop(chosen.pointer, "kernel-ctrr-to-be-enabled", $0.baseAddress, 4)
            }
        }
        var additions = [(String, UInt64, UInt64)]()
        for region in regions { additions.append((region.name, region.address, UInt64(region.length))) }
        for name in references.keys.sorted() { additions.append((name, references[name]!, 0)) }
        if includeBootProperties {
            additions.append(("slide", 0, 0))
            for absent in ["CL4-rx", "CL4-ro", "CL4-rw", "CL4-le", "CL4-dummypage", "CL4-entry", "CL4-virt",
                           "AuxKC-ro", "AuxKC-rx", "AuxKC-rw", "AuxKC-le"] {
                additions.append((absent, UInt64.max, 0))
            }
        }
        for (key, address, count) in additions {
            guard key.utf8.count < 32, !map.has(key) else { throw VPhoneT8110Error("Unexpected memory-map key") }
            vphone_dt_set_range(map.pointer, key, address, count)
            guard try map.words(key, UInt64.self) == [address, count] else { throw VPhoneT8110Error("Invalid \(key)") }
        }
        if let carveout = uatCarveoutBase {
            let sgx = try tree.child("arm-io").child("sgx")
            // 24A437 SPTM uat_bootstrap_parse_dt (+0xab678..+0xab9d0) expects these 4 iBoot UAT carveouts
            // outside [dram-base, dram-base + dram-size), page-aligned, with L2 region size == 16 KiB.
            let uatProps: [(String, UInt64)] = [
                ("gfx-shared-region-base", carveout),
                ("gfx-shared-region-size", 0x4_0000),
                ("gfx-shared-l2-region-base", carveout + 0x4_0000),
                ("gfx-shared-l2-region-size", 0x4000),
                ("gpu-region-base", carveout + 0x4_4000),
                ("gpu-region-size", 0x4000),
                ("gfx-handoff-base", carveout + 0x4_8000),
                ("gfx-handoff-size", 0x4000),
            ]
            for (key, value) in uatProps {
                withUnsafeBytes(of: value.littleEndian) { vphone_dt_set_prop(sgx.pointer, key, $0.baseAddress, 8) }
            }
        }
        if includeDARTIDs {
            // 24A437 SPTM t8110dart_bootstrap_instance (+0xc7ac0) requires a unique u32 `dart-id` (< 0x100)
            // on every `/arm-io/dart-*` node (`compatible == "dart,t8110"`), normally populated by iBoot.
            let bus = try tree.child("arm-io")
            var nextDartID: UInt32 = 0
            for child in bus.children() {
                if child.has("compatible"), (try? child.string("compatible")) == "dart,t8110" {
                    let id = nextDartID
                    withUnsafeBytes(of: id.littleEndian) { vphone_dt_set_prop(child.pointer, "dart-id", $0.baseAddress, 4) }
                    nextDartID += 1
                }
            }
        }
        if markBootCPURunning {
            // 24A437 XNU ml_parse_cpu_topology (0xfffffff00a373b10..0xc18) selects boot_cpu by
            // matching `/cpus/cpu*/state == "running"`; the restore template leaves every CPU "waiting".
            let cpu0 = try tree.child("cpus").child("cpu0")
            let running = Array("running\0".utf8)
            running.withUnsafeBytes { vphone_dt_set_prop(cpu0.pointer, "state", $0.baseAddress, UInt32($0.count)) }
            guard try cpu0.string("state") == "running" else {
                throw VPhoneT8110Error("Failed to mark /cpus/cpu0 running")
            }
        }
        if seedEntropy {
            // 24A437 SPTM (0xfffffff0270b22d8) copies /chosen/random-seed (256 bytes) into sptm_args;
            // XNU PE_get_random_seed (0xfffffff00a9f0eb4) rejects an all-zero seed.
            var state: UInt64 = 0xD16A_24A4_3700_0001
            var seed = Data(capacity: 256)
            for _ in 0 ..< 32 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                z ^= z >> 31
                withUnsafeBytes(of: z.littleEndian) { seed.append(contentsOf: $0) }
            }
            seed.withUnsafeBytes { vphone_dt_set_prop(chosen.pointer, "random-seed", $0.baseAddress, UInt32($0.count)) }
        }
        if seedNVRAM {
            // 24A437 XNU IODTNVRAM (0xfffffff00a967780..0x7c18) and IONVRAMCHRPHandler
            // (0xfffffff00a96ab2c..0xd154) require /chosen/nvram-bank-size == proxy length
            // and a valid CHRP v1 bank header (0x5A "nvram" + Adler-32 + 0x71 "common").
            let proxyLength = (try chosen.bytes("nvram-proxy-data")).count
            guard proxyLength >= 0x40, proxyLength.isMultiple(of: 16) else {
                throw VPhoneT8110Error("Missing or malformed /chosen/nvram-proxy-data in D16AP tree")
            }
            let proxySize = UInt32(proxyLength)
            let bankCount: UInt32 = 1
            let bank = Self.emptyCHRPBank(size: proxyLength)
            bank.withUnsafeBytes { vphone_dt_set_prop(chosen.pointer, "nvram-proxy-data", $0.baseAddress, proxySize) }
            withUnsafeBytes(of: proxySize.littleEndian) { vphone_dt_set_prop(chosen.pointer, "nvram-bank-size", $0.baseAddress, 4) }
            withUnsafeBytes(of: bankCount.littleEndian) { vphone_dt_set_prop(chosen.pointer, "nvram-bank-count", $0.baseAddress, 4) }
            guard try chosen.word("nvram-bank-size") == proxySize, try chosen.word("nvram-bank-count") == bankCount else {
                throw VPhoneT8110Error("Failed to set /chosen NVRAM bank metadata")
            }
        }
        if includePlatformProperties {
            // Mirror iBoot 24 MHz clock frequencies, AIC2 iack offset (0x8000), and PMGR
            // voltage-states%u tables (H26 D16AP platform bring-up).
            let timebaseHz: UInt64 = 24_000_000
            let freq32 = UInt32(timebaseHz).littleEndian
            let freq64 = timebaseHz.littleEndian
            let cpu0 = try tree.child("cpus").child("cpu0")
            for key in ["clock-frequency", "memory-frequency", "bus-frequency",
                        "peripheral-frequency", "fixed-frequency", "timebase-frequency"] {
                withUnsafeBytes(of: freq64) { vphone_dt_set_prop(cpu0.pointer, key, $0.baseAddress, 8) }
            }
            let bus = try tree.child("arm-io")
            withUnsafeBytes(of: freq32) { vphone_dt_set_prop(tree.pointer, "clock-frequency", $0.baseAddress, 4) }
            withUnsafeBytes(of: freq32) { vphone_dt_set_prop(bus.pointer, "usbphy-frequency", $0.baseAddress, 4) }
            let aic = try bus.child("aic")
            let iackOffset = VPhoneAIC2.iackOffset.littleEndian
            withUnsafeBytes(of: iackOffset) { vphone_dt_set_prop(aic.pointer, "aic-iack-offset", $0.baseAddress, 8) }
            let pmgr = try bus.child("pmgr")
            let defaultStates: [UInt32] = [
                600_000_000, 700,
                900_000_000, 800,
                1_200_000_000, 900,
                1_500_000_000, 1000,
            ]
            var statesBytes = Data(capacity: defaultStates.count * 4)
            for s in defaultStates {
                withUnsafeBytes(of: s.littleEndian) { statesBytes.append(contentsOf: $0) }
            }
            let zeroPlaceholder = Data(count: 8)
            func populateVoltageStates(_ name: String) {
                let existing = try? Data(pmgr.bytes(name))
                if existing == nil || existing == zeroPlaceholder {
                    statesBytes.withUnsafeBytes {
                        vphone_dt_set_prop(pmgr.pointer, name, $0.baseAddress, UInt32($0.count))
                    }
                }
            }
            if let perfDomains = try? Data(pmgr.bytes("perf-domains")),
               perfDomains.count >= 28, perfDomains.count.isMultiple(of: 28) {
                for off in stride(from: 0, to: perfDomains.count, by: 28) {
                    populateVoltageStates("voltage-states\(perfDomains[off])")
                }
                populateVoltageStates("voltage-states9")
            }
        }
        guard try memory.words("reg", UInt64.self) == [base, size] else { throw VPhoneT8110Error("Invalid AP RAM range") }
        var bytes = Data(count: vphone_dt_serialize(root, nil))
        let count = bytes.withUnsafeMutableBytes { vphone_dt_serialize(root, $0.bindMemory(to: UInt8.self).baseAddress) }
        guard bytes.count == count else { throw VPhoneT8110Error("Inconsistent runtime tree length") }
        _ = try bytes.withUnsafeBytes { try Self(raw: $0.bindMemory(to: UInt8.self)) }
        return bytes
    }

    /// Build a minimal valid CHRP v1 NVRAM bank (`0x5A` "nvram" header + generation 1 +
    /// Adler-32 over `[0x14 ..< size]` + `0x71` "common" partition) matching XNU's
    /// `IONVRAMCHRPHandler::unserializeImage`.
    static func emptyCHRPBank(size: Int) -> Data {
        var bank = Data(count: size)
        func putPartition(at offset: Int, signature: UInt8, length: Int, name: String) {
            let blocks = UInt16(length / 16)
            bank[offset] = signature
            bank[offset + 2] = UInt8(blocks & 0xFF)
            bank[offset + 3] = UInt8(blocks >> 8)
            for (i, byte) in name.utf8.enumerated() where i < 12 {
                bank[offset + 4 + i] = byte
            }
            var sum: UInt32 = 0
            for i in 0 ..< 16 where i != 1 { sum += UInt32(bank[offset + i]) }
            while sum > 0xFF { sum = (sum >> 8) + (sum & 0xFF) }
            bank[offset + 1] = UInt8(sum)
        }
        putPartition(at: 0x00, signature: 0x5A, length: 0x20, name: "nvram")
        putPartition(at: 0x20, signature: 0x71, length: size - 0x20, name: "common")
        let generation = UInt32(1).littleEndian
        withUnsafeBytes(of: generation) { bank.replaceSubrange(0x14 ..< 0x18, with: $0) }
        var s1: UInt32 = 1
        var s2: UInt32 = 0
        for i in 0x14 ..< size {
            s1 = (s1 + UInt32(bank[i])) % 65521
            s2 = (s2 + s1) % 65521
        }
        let adler = ((s2 << 16) | s1).littleEndian
        withUnsafeBytes(of: adler) { bank.replaceSubrange(0x10 ..< 0x14, with: $0) }
        return bank
    }

    static func bootFields(_ raw: UnsafeBufferPointer<UInt8>) throws -> [String: VPhoneD16BootPlan.Field] {
        _ = try Self(raw: raw)
        guard let root = vphone_dt_parse(raw.baseAddress, raw.count) else { throw VPhoneT8110Error("Invalid tree") }
        defer { vphone_dt_free(root) }
        var fields: [String: VPhoneD16BootPlan.Field] = [:]
        func collect(_ node: Node, _ path: String) throws {
            var index: UInt32 = 0
            var template = false
            while let key = vphone_dt_prop_name_at(node.pointer, index, &template) {
                index += 1
                let name = String(cString: key)
                let property = path + "/" + name
                guard template || (path == "/chosen/memory-map" && name != "name" && name != "AAPL,phandle")
                    || ["/memory/reg", "/chosen/board-id", "/chosen/chip-id"].contains(property) else { continue }
                let bytes = try node.bytes(name)
                guard fields[property] == nil else { throw VPhoneT8110Error("Ambiguous property \(property)") }
                fields[property] = .init(bytes: bytes.count, template: template, zero: bytes.allSatisfy { $0 == 0 })
            }
            for child in node.children() {
                try collect(child, path + "/" + child.string("name"))
            }
        }
        try collect(Node(root), "")
        return fields
    }
}

private struct Node {
    let pointer: OpaquePointer
    init(_ pointer: OpaquePointer) { self.pointer = pointer }

    func children() -> [Node] {
        var nodes: [Node] = []
        while let child = vphone_dt_child_at(pointer, UInt32(nodes.count)) { nodes.append(Node(child)) }
        return nodes
    }

    func child(_ name: String) throws -> Node {
        let matches = try children().filter { try $0.string("name") == name }
        guard matches.count == 1 else { throw VPhoneT8110Error("Expected one device tree child named \(name)") }
        return matches[0]
    }

    func bytes(_ name: String, optional: Bool = false) throws -> UnsafeRawBufferPointer {
        var size: UInt32 = 0
        let data = vphone_dt_prop(pointer, name, &size)
        guard data != nil || optional else { throw VPhoneT8110Error("Missing device tree property \(name)") }
        return UnsafeRawBufferPointer(start: data, count: Int(size))
    }

    func has(_ name: String) -> Bool {
        // Boolean properties can have zero length and no value pointer.
        var index: UInt32 = 0
        while let key = vphone_dt_prop_name_at(pointer, index, nil) {
            if String(cString: key) == name { return true }
            index += 1
        }
        return false
    }

    func string(_ name: String) throws -> String {
        let value = try bytes(name)
        return String(decoding: value.prefix { $0 != 0 }, as: UTF8.self)
    }

    func word(_ name: String) throws -> UInt32 {
        let values = try words(name, UInt32.self)
        guard values.count == 1 else { throw VPhoneT8110Error("Expected one cell for \(name)") }
        return values[0]
    }

    func scalar(_ name: String) throws -> UInt64 {
        let values = try words(name, UInt32.self)
        guard values.count == 1 || values.count == 2 else { throw VPhoneT8110Error("Invalid \(name) scalar") }
        return UInt64(values[0]) | (values.count == 2 ? UInt64(values[1]) << 32 : 0)
    }

    func words<T: FixedWidthInteger>(_ name: String, _ type: T.Type, optional: Bool = false) throws -> [T] {
        let data = try bytes(name, optional: optional)
        guard data.count.isMultiple(of: MemoryLayout<T>.size) else { throw VPhoneT8110Error("Invalid \(name) size") }
        return stride(from: 0, to: data.count, by: MemoryLayout<T>.size).map {
            T(littleEndian: data.loadUnaligned(fromByteOffset: $0, as: T.self))
        }
    }

    func windows(ranges: [UInt64]) throws -> [VPhoneD16Device.Window] {
        let reg = try words("reg", UInt64.self)
        guard reg.count.isMultiple(of: 2), reg.count >= 2, reg[1] != 0 else { throw VPhoneT8110Error("Invalid reg") }
        var windows: [VPhoneD16Device.Window] = []
        for index in stride(from: 0, to: reg.count, by: 2) where reg[index + 1] != 0 {
            let address = reg[index], length = reg[index + 1]
            guard let r = stride(from: 0, to: ranges.count, by: 3).first(where: {
                address >= ranges[$0] && length <= ranges[$0 + 2] && address - ranges[$0] <= ranges[$0 + 2] - length
            }) else { throw VPhoneT8110Error("Unmapped register bank in \(try string("name"))") }
            let (base, overflow) = ranges[r + 1].addingReportingOverflow(address - ranges[r])
            guard !overflow, length <= UInt64.max - base else { throw VPhoneT8110Error("Physical window overflow") }
            windows.append(.init(index: index / 2, base: base, size: length))
        }
        return windows
    }
}
