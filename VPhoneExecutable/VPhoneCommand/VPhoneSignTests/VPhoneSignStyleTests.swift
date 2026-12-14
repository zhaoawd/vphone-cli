import Foundation
import MachO
import Testing
@testable import VPhoneSign

/// The Apple-shaped ad-hoc signature, the escape hatch, and what happens to a
/// file that is not a Mach-O.
@Suite("Signature styles and failure")
struct VPhoneSignStyleTests {
    /// `codesign --verify` rejects ldid's ad-hoc output — no ad-hoc flag, no
    /// CMS blob — and rejects this signer's `.ldid` output for the same two
    /// reasons, which is the point. `.appleAdHoc` is the shape it accepts,
    /// kept for anything that has to satisfy the host rather than the guest.
    @Test
    func `the Apple ad-hoc style passes codesign --verify`() throws {
        let codesign = URL(fileURLWithPath: "/usr/bin/codesign")
        for source in try VPhoneSignFixtures.fixtures {
            let directory = try VPhoneSignFixtures.temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let name = source.lastPathComponent
            let file = try VPhoneSignFixtures.sign(source, in: directory, style: .appleAdHoc)

            let result = try VPhoneSignFixtures.run(codesign, ["--verify", "-vvv", file.path])
            #expect(result.status == 0, "\(name): \(result.error)")
            #expect(result.error.contains("valid on disk"), "\(name): \(result.error)")
        }
    }

    @Test
    func `the Apple ad-hoc style sets the flag and writes the empty wrapper`() throws {
        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try VPhoneSignFixtures.sign(
            VPhoneSignFixtures.url("hello-arm64"),
            in: directory,
            style: .appleAdHoc,
        )

        for slice in try VPhoneSignBlobs(fileAt: file).slices {
            let directoryBlob = try #require(slice[0])
            // CodeDirectory.flags is the fourth big-endian word
            let flags = UInt32(bigEndian: directoryBlob.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self)
            })
            #expect(flags == 0x2, "the ad-hoc flag is not set")
            #expect(slice[0x10000]?.count == 8, "the empty CMS wrapper is missing")
            #expect(slice[2]?.count == 12, "the requirements blob is not empty")
            #expect(slice[0x1000] == nil, "an Apple ad-hoc signature has one CodeDirectory")
        }
    }

    // MARK: - Refusing rather than corrupting

    @Test
    func `a file that is not a Mach-O is refused`() throws {
        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("script.sh")
        try Data("#!/bin/sh\necho hello\n".utf8).write(to: file)
        #expect(throws: VPhoneSignError.self) {
            try VPhoneSigner.sign(fileAt: file, options: .init(identifier: "script.sh"))
        }
        // and it is still the file it was
        #expect(try Data(contentsOf: file) == Data("#!/bin/sh\necho hello\n".utf8))
    }

    @Test
    func `a truncated Mach-O is refused rather than signed over garbage`() throws {
        let whole = try Data(contentsOf: VPhoneSignFixtures.url("hello-arm64"))
        #expect(throws: VPhoneSignError.self) {
            _ = try VPhoneSigner.sign(whole.prefix(whole.count / 3), options: .init(identifier: "x"))
        }
    }

    /// A Java class file opens with the four bytes of a fat Mach-O. Reading
    /// the next two as an architecture count is how a signer ends up writing
    /// over something it does not understand.
    @Test
    func `something that only starts like a fat Mach-O is refused`() throws {
        var file = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0x41])
        file.append(Data(count: 512))
        #expect(throws: VPhoneSignError.self) {
            _ = try VPhoneSigner.sign(file, options: .init(identifier: "x"))
        }
    }

    /// `VPhoneMachOImage.armCPUTypes` is ARM only, deliberately: page size,
    /// the `__LINKEDIT` alignment and the deployment-target load commands all
    /// differ on x86, and nothing here exercises any of it. Signing such a
    /// slice on a guess is worse than saying so — and this is the rule that
    /// took the old corpus of fat system binaries out of this suite, so it is
    /// worth one test of its own.
    @Test
    func `an x86_64 slice is refused rather than signed on a guess`() throws {
        // MH_MAGIC_64, CPU_TYPE_X86_64, CPU_SUBTYPE_X86_64_ALL, MH_EXECUTE,
        // then ncmds/sizeofcmds/flags/reserved, all zero
        var header = Data()
        for word: UInt32 in [0xFEED_FACF, 0x0100_0007, 0x0000_0003, 0x0000_0002, 0, 0, 0, 0] {
            withUnsafeBytes(of: word.littleEndian) { header.append(contentsOf: $0) }
        }
        #expect(throws: VPhoneSignError.self) {
            _ = try VPhoneSigner.sign(header, options: .init(identifier: "x"))
        }
    }

    /// `sign(_:options:)` takes any `Data`, and a slice of one keeps its
    /// parent's indices. Every offset in the signer counts from the start of
    /// the file, so a slice that starts anywhere else has to be handled
    /// before the first byte is read.
    @Test
    func `a Data slice that does not start at zero signs the same as a copy`() throws {
        let whole = try Data(contentsOf: VPhoneSignFixtures.url("hello-arm64"))
        let padded = Data(count: 7) + whole
        let slice = padded[7...]
        #expect(slice.startIndex == 7, "the slice was rebased, so this proves nothing")
        let fromSlice = try VPhoneSigner.sign(slice, options: .init(identifier: "x"))
        let fromCopy = try VPhoneSigner.sign(whole, options: .init(identifier: "x"))
        #expect(fromSlice == fromCopy)
    }

    @Test
    func `directories and symbolic links are rejected before signing`() throws {
        let manager = FileManager.default
        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? manager.removeItem(at: directory) }
        let file = try VPhoneSignFixtures.copy(VPhoneSignFixtures.url("hello-arm64"), into: directory, as: "binary")
        let original = try Data(contentsOf: file)
        let link = directory.appendingPathComponent("link")
        try manager.createSymbolicLink(at: link, withDestinationURL: file)

        #expect(throws: POSIXError(.EINVAL)) { try VPhoneSigner.sign(fileAt: directory) }
        #expect(throws: POSIXError(.ELOOP)) { try VPhoneSigner.sign(fileAt: link) }
        #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == file.path)
        #expect(try Data(contentsOf: file) == original)
        #expect(try manager.contentsOfDirectory(atPath: directory.path).sorted() == ["binary", "link"])
    }

    @Test
    func `a FIFO is rejected without waiting for a writer`() throws {
        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fifo = directory.appendingPathComponent("pipe")
        try #require(mkfifo(fifo.path, 0o600) == 0)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { done.signal() }
            #expect(throws: POSIXError(.EINVAL)) { try VPhoneSigner.sign(fileAt: fifo) }
        }
        if done.wait(timeout: .now() + 3) == .timedOut {
            Issue.record("signing blocked while opening or reading the FIFO")
            // Release a blocking reader even when testing a regressed implementation.
            let writer = open(fifo.path, O_WRONLY | O_NONBLOCK)
            if writer >= 0 { close(writer) }
            _ = done.wait(timeout: .now() + 3)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["pipe"])
    }

    @Test
    func `failed rename removes only the temporary created by this signing operation`() throws {
        let manager = FileManager.default
        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? manager.removeItem(at: directory) }
        let file = try VPhoneSignFixtures.copy(VPhoneSignFixtures.url("hello-arm64"), into: directory, as: "binary")
        let original = try Data(contentsOf: file)
        let saved = directory.appendingPathComponent("original")
        let sibling = directory.appendingPathComponent(".vphonesign.keep")
        let sentinel = Data("unrelated".utf8)
        try sentinel.write(to: sibling)
        // Change the destination after the signer reads the source. A regular
        // file cannot be renamed over a directory, even when running as root.
        let identity = FakeCMSIdentity {
            let manager = FileManager.default
            if !manager.fileExists(atPath: saved.path) {
                try manager.moveItem(at: file, to: saved)
                try manager.createDirectory(at: file, withIntermediateDirectories: false)
            }
        }
        do {
            try VPhoneSigner.sign(fileAt: file, options: .init(style: .ldid, identity: identity))
            Issue.record("rename unexpectedly succeeded")
        } catch VPhoneSignError.signingFailed(let reason) {
            #expect(reason.hasPrefix("cannot replace \(file.path):"))
        }
        #expect(try Data(contentsOf: saved) == original)
        #expect(try Data(contentsOf: sibling) == sentinel)
        #expect(try manager.contentsOfDirectory(atPath: file.path).isEmpty)
        #expect(try manager.contentsOfDirectory(atPath: directory.path).sorted() == [".vphonesign.keep", "binary", "original"])
    }

    /// Signing a read-only file is the normal case, not the exception:
    /// everything unpacked out of an IPSW is mode 444, and the whole CFW
    /// pipeline signs those in place.
    @Test
    func `a read-only file is signed and keeps its mode`() throws {
        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // not through the shared helper: the mode has to be set between the
        // copy and the signature
        let file = try VPhoneSignFixtures.copy(
            VPhoneSignFixtures.url("hello-arm64"),
            into: directory,
            as: "binary",
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)

        try VPhoneSigner.sign(fileAt: file, options: .init(identifier: "binary"))
        let after = try FileManager.default.attributesOfItem(atPath: file.path)
        let mode = after[.posixPermissions] as? NSNumber
        #expect(mode?.int16Value == 0o444)
        for key in [FileAttributeKey.ownerAccountID, .groupOwnerAccountID] {
            #expect(try #require(after[key] as? NSNumber) == #require(before[key] as? NSNumber))
        }
        #expect(try VPhoneSignBlobs(fileAt: file).slices.allSatisfy { $0[0] != nil })
        // nothing left beside it
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(left == ["binary"], "a temporary was left behind: \(left)")
    }

    @Test(arguments: ["binary", String(repeating: "a", count: 220)])
    func `signing preserves an unrelated sibling with the legacy temporary name`(name: String) throws {
        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try VPhoneSignFixtures.copy(VPhoneSignFixtures.url("hello-arm64"), into: directory, as: name)
        let sibling = directory.appendingPathComponent(".\(name).vphonesign")
        let contents = Data("existing sibling".utf8)
        try contents.write(to: sibling)

        try VPhoneSigner.sign(fileAt: file)

        #expect(try Data(contentsOf: sibling) == contents)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == [sibling.lastPathComponent, name])
    }

    @Test
    func `concurrent signers each publish a complete file`() async throws {
        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try VPhoneSignFixtures.copy(VPhoneSignFixtures.url("hello-arm64"), into: directory, as: "binary")
        let results = try await withThrowingTaskGroup(of: Data.self) { group in
            for i in 0 ..< 8 {
                group.addTask { try VPhoneSigner.sign(fileAt: file, options: .init(identifier: "candidate-\(i)")) }
            }
            var results: [Data] = []
            for try await signed in group { results.append(signed) }
            return results
        }
        #expect(try results.contains(Data(contentsOf: file)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["binary"])
    }

    // MARK: - RootHide library ad-hoc upgrade detection

    private struct FakeCMSIdentity: VPhoneSigningIdentity {
        let commonName = "Test Signer"
        let teamIdentifier = "TEAM123456"
        var beforeSigning: @Sendable () throws -> Void = {}
        func cms(codeDirectory _: Data, cdHashes _: [Data]) throws -> Data {
            try beforeSigning()
            return Data(repeating: 0x30, count: 64)
        }
    }

    @Test(arguments: VPhoneSignFatSliceTests.legacyCPUTypes)
    func `needsAdHocLibraryResign looks past a preserved 32-bit-header slice`(cpuType: Int32) throws {
        let dylib = try Data(contentsOf: VPhoneSignFixtures.url("hello-dylib"))
        let ldidDylib = try VPhoneSigner.sign(dylib, options: .init(identifier: "hello-dylib", style: .ldid))
        let legacy = VPhoneSignFatSliceTests.thin32(cpuType)
        #expect(VPhoneSigner.needsAdHocLibraryResign(in: VPhoneSignFatSliceTests.fat([ldidDylib, legacy])))
        #expect(VPhoneSigner.needsAdHocLibraryResign(in: VPhoneSignFatSliceTests.fat([legacy, ldidDylib])))
    }

    @Test
    func `needsAdHocLibraryResign leaves a fat file with an i386 slice alone`() throws {
        let dylib = try Data(contentsOf: VPhoneSignFixtures.url("hello-dylib"))
        let ldidDylib = try VPhoneSigner.sign(dylib, options: .init(identifier: "hello-dylib", style: .ldid))
        let i386 = VPhoneSignFatSliceTests.thin32(CPU_TYPE_X86)
        #expect(!VPhoneSigner.needsAdHocLibraryResign(in: VPhoneSignFatSliceTests.fat([i386, ldidDylib])))
    }

    @Test
    func `needsAdHocLibraryResign flags ldid dylibs and leaves ad-hoc, CMS and executables alone`() throws {
        let dylib = try Data(contentsOf: VPhoneSignFixtures.url("hello-dylib"))
        let executable = try Data(contentsOf: VPhoneSignFixtures.url("hello-arm64"))

        // ldid-signed dylib (flags == 0, no CMS) needs upgrade to CS_ADHOC.
        let ldidDylib = try VPhoneSigner.sign(dylib, options: .init(identifier: "hello-dylib", style: .ldid))
        #expect(VPhoneSigner.needsAdHocLibraryResign(in: ldidDylib))

        // After Apple ad-hoc re-sign, it no longer needs upgrade and passes codesign --verify.
        let adHocDylib = try VPhoneSigner.sign(ldidDylib, options: .init(identifier: "hello-dylib", style: .appleAdHoc))
        #expect(!VPhoneSigner.needsAdHocLibraryResign(in: adHocDylib))

        // Real CMS-signed dylib is left untouched.
        let cmsDylib = try VPhoneSigner.sign(
            dylib,
            options: .init(identifier: "hello-dylib", style: .ldid, identity: FakeCMSIdentity()),
        )
        #expect(!VPhoneSigner.needsAdHocLibraryResign(in: cmsDylib))

        // Executables (MH_EXECUTE) are never flagged so app remap classification stays intact.
        let ldidExecutable = try VPhoneSigner.sign(executable, options: .init(identifier: "hello-arm64", style: .ldid))
        #expect(!VPhoneSigner.needsAdHocLibraryResign(in: ldidExecutable))

        // Non-Mach-O input is ignored.
        #expect(!VPhoneSigner.needsAdHocLibraryResign(in: Data("#!/bin/sh\n".utf8)))

        // Non-zero startIndex Data slices work without rebasing copies.
        let padded = Data(count: 13) + ldidDylib
        #expect(VPhoneSigner.needsAdHocLibraryResign(in: padded[13...]))
        let paddedAdHoc = Data(count: 13) + adHocDylib
        #expect(!VPhoneSigner.needsAdHocLibraryResign(in: paddedAdHoc[13...]))

        // Truncated SuperBlob (< 44 bytes) safely requests upgrade instead of trapping.
        var truncatedSuperBlob = Data()
        for word: UInt32 in [0xFADE_0CC0, 20, 1, 0, 20] {
            var be = word.bigEndian
            withUnsafeBytes(of: &be) { truncatedSuperBlob.append(contentsOf: $0) }
        }
        #expect(VPhoneCodeSignature.needsAdHocUpgrade(in: truncatedSuperBlob))
    }

    @Test(arguments: [false, true])
    func `upgradeAdHocLibrary preserves CMS-signed slices byte for byte in universal dylibs`(
        cmsFirst: Bool,
    ) throws {
        let baseDylib = try Data(contentsOf: VPhoneSignFixtures.url("hello-dylib"))
        var arm64Raw = baseDylib
        arm64Raw.storeLittleEndian(UInt32(CPU_SUBTYPE_ARM64_ALL), at: 8)
        var arm64eRaw = baseDylib
        arm64eRaw.storeLittleEndian(UInt32(CPU_SUBTYPE_ARM64E), at: 8)

        let entitlements = try PropertyListSerialization.data(
            fromPropertyList: ["com.example.fixture": true], format: .xml, options: 0,
        )
        let ldidArm64 = try VPhoneSigner.sign(
            arm64Raw,
            options: .init(identifier: "com.example.ldid", entitlements: entitlements, style: .ldid),
        )
        let cmsArm64e = try VPhoneSigner.sign(
            arm64eRaw,
            options: .init(identifier: "com.example.cms", style: .ldid, identity: FakeCMSIdentity()),
        )
        let expectedUpgradedArm64 = try VPhoneSigner.sign(
            ldidArm64,
            options: .init(identifier: "com.example.ldid", mergesExisting: true, style: .appleAdHoc),
        )
        let mixed = Self.fat([cmsFirst ? cmsArm64e : ldidArm64, cmsFirst ? ldidArm64 : cmsArm64e])

        #expect(VPhoneSigner.needsAdHocLibraryResign(in: mixed))

        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("mixed.dylib")
        try mixed.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)

        #expect(try VPhoneSigner.upgradeAdHocLibrary(fileAt: file))

        let upgraded = try Data(contentsOf: file)
        #expect(!VPhoneSigner.needsAdHocLibraryResign(in: upgraded))
        #expect(try VPhoneSigner.entitlements(in: upgraded) == VPhoneSigner.entitlements(in: ldidArm64))
        let before = try FileManager.default.attributesOfItem(atPath: file.path)
        // Second pass is a no-op and preserves the upgraded file verbatim.
        #expect(try !VPhoneSigner.upgradeAdHocLibrary(fileAt: file))
        #expect(try Data(contentsOf: file) == upgraded)

        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(try #require(attrs[.systemFileNumber] as? NSNumber) == #require(before[.systemFileNumber] as? NSNumber))
        #expect((attrs[.posixPermissions] as? NSNumber)?.int16Value == 0o444)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["mixed.dylib"])

        // Independently extract both slices via lipo and verify the CMS slice is
        // byte-for-byte identical while the ldid slice was upgraded to Apple ad-hoc.
        let extractedArm64 = directory.appendingPathComponent("arm64.dylib")
        let extractedArm64e = directory.appendingPathComponent("arm64e.dylib")
        let thinArm64 = try VPhoneSignFixtures.run(
            URL(fileURLWithPath: "/usr/bin/lipo"),
            [file.path, "-thin", "arm64", "-output", extractedArm64.path],
        )
        #expect(thinArm64.status == 0, "\(thinArm64.error)")
        let thinArm64e = try VPhoneSignFixtures.run(
            URL(fileURLWithPath: "/usr/bin/lipo"),
            [file.path, "-thin", "arm64e", "-output", extractedArm64e.path],
        )
        #expect(thinArm64e.status == 0, "\(thinArm64e.error)")

        #expect(try Data(contentsOf: extractedArm64e) == cmsArm64e)
        #expect(try Data(contentsOf: extractedArm64) == expectedUpgradedArm64)
        #expect(try VPhoneSigner.identifier(ofFileAt: extractedArm64) == "com.example.ldid")
    }

    @Test(arguments: [true, false])
    func `upgradeAdHocLibrary preserves arm64_32 slices byte for byte while upgrading ldid arm64`(
        arm64_32First: Bool,
    ) throws {
        let baseDylib = try Data(contentsOf: VPhoneSignFixtures.url("hello-dylib"))
        let ldidArm64 = try VPhoneSigner.sign(
            baseDylib,
            options: .init(identifier: "com.example.watch-dylib", style: .ldid),
        )
        let expectedUpgradedArm64 = try VPhoneSigner.sign(
            ldidArm64,
            options: .init(identifier: "com.example.watch-dylib", mergesExisting: true, style: .appleAdHoc),
        )
        let arm64_32 = VPhoneSignFatSliceTests.thin32(CPU_TYPE_ARM64_32)
        let mixed = VPhoneSignFatSliceTests.fat(arm64_32First ? [arm64_32, ldidArm64] : [ldidArm64, arm64_32])

        #expect(VPhoneSigner.needsAdHocLibraryResign(in: mixed))

        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("watch-mixed.dylib")
        try mixed.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)

        #expect(try VPhoneSigner.upgradeAdHocLibrary(fileAt: file))

        let upgraded = try Data(contentsOf: file)
        #expect(!VPhoneSigner.needsAdHocLibraryResign(in: upgraded))
        // Second pass is a no-op and preserves the upgraded file verbatim.
        #expect(try !VPhoneSigner.upgradeAdHocLibrary(fileAt: file))
        #expect(try Data(contentsOf: file) == upgraded)

        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.int16Value == 0o444)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["watch-mixed.dylib"])

        let archs = try VPhoneSignFixtures.run(URL(fileURLWithPath: "/usr/bin/lipo"), ["-archs", file.path])
        #expect(archs.status == 0, "\(archs.error)")
        let expectedArchs = arm64_32First ? "arm64_32 arm64" : "arm64 arm64_32"
        #expect(String(decoding: archs.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == expectedArchs)

        let extractedArm64 = directory.appendingPathComponent("arm64.dylib")
        let extractedArm64_32 = directory.appendingPathComponent("arm64_32.dylib")
        let thinArm64 = try VPhoneSignFixtures.run(
            URL(fileURLWithPath: "/usr/bin/lipo"),
            [file.path, "-thin", "arm64", "-output", extractedArm64.path],
        )
        #expect(thinArm64.status == 0, "\(thinArm64.error)")
        let thinArm64_32 = try VPhoneSignFixtures.run(
            URL(fileURLWithPath: "/usr/bin/lipo"),
            [file.path, "-thin", "arm64_32", "-output", extractedArm64_32.path],
        )
        #expect(thinArm64_32.status == 0, "\(thinArm64_32.error)")

        #expect(try Data(contentsOf: extractedArm64_32) == arm64_32)
        #expect(try Data(contentsOf: extractedArm64) == expectedUpgradedArm64)
        #expect(try VPhoneSigner.identifier(ofFileAt: extractedArm64) == "com.example.watch-dylib")

        let directoryBlob = try #require(VPhoneSignBlobs(fileAt: extractedArm64).slices.first?[0])
        let flags = UInt32(bigEndian: directoryBlob.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self)
        })
        #expect(flags == 0x2, "upgraded arm64 slice should carry CS_ADHOC")
    }

    @Test(arguments: [false, true])
    func `upgrade keeps non-library and already ad-hoc slices intact`(executable: Bool) throws {
        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("mixed")
        let dylib = try Data(contentsOf: VPhoneSignFixtures.url("hello-dylib"))
        let ldid = try VPhoneSigner.sign(dylib, options: .init(identifier: "library"))
        var other = try Data(contentsOf: VPhoneSignFixtures.url(executable ? "hello-arm64" : "hello-dylib"))
        other.storeLittleEndian(UInt32(CPU_SUBTYPE_ARM64E), at: 8)
        let preserved = try VPhoneSigner.sign(
            other, options: .init(identifier: "preserved", style: executable ? .ldid : .appleAdHoc),
        )
        let legacy = VPhoneSignFatSliceTests.thin32(CPU_TYPE_ARM64_32)
        let expected = try VPhoneSigner.sign(ldid, options: .init(identifier: "library", style: .appleAdHoc))
        let input = executable ? [legacy, ldid, preserved] : [preserved, ldid, legacy]
        let output = executable ? [legacy, expected, preserved] : [preserved, expected, legacy]
        try VPhoneSignFatSliceTests.fat(input).write(to: file)
        #expect(try VPhoneSigner.upgradeAdHocLibrary(fileAt: file))
        #expect(try Data(contentsOf: file) == VPhoneSignFatSliceTests.fat(output))
    }

    @Test
    func `two library slices keep distinct identifiers when both need upgrading`() throws {
        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("two-libraries")
        let dylib = try Data(contentsOf: VPhoneSignFixtures.url("hello-dylib"))
        var bundle = dylib
        bundle.storeLittleEndian(UInt32(CPU_SUBTYPE_ARM64E), at: 8)
        bundle.storeLittleEndian(UInt32(MH_BUNDLE), at: 12)
        let inputs = try [dylib, bundle].enumerated().map { index, image in
            try VPhoneSigner.sign(image, options: .init(identifier: "slice-\(index)"))
        }
        try VPhoneSignFatSliceTests.fat(inputs).write(to: file)
        #expect(try VPhoneSigner.upgradeAdHocLibrary(fileAt: file))
        let slices = try VPhoneMachOFile(data: Data(contentsOf: file)).slices
        #expect(try slices.map { try $0.embeddedIdentifier() } == ["slice-0", "slice-1"])
        #expect(!VPhoneSigner.needsAdHocLibraryResign(fileAt: file))
    }

    @Test
    func `a malformed library leaves the source and its directory intact`() throws {
        let directory = try VPhoneSignFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("truncated")
        let data = try Data(contentsOf: VPhoneSignFixtures.url("hello-dylib")).prefix(32)
        try data.write(to: file)
        #expect(throws: VPhoneSignError.self) { try VPhoneSigner.upgradeAdHocLibrary(fileAt: file) }
        #expect(try Data(contentsOf: file) == data)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["truncated"])
    }

    private static func fat(_ images: [Data]) -> Data {
        var header = Data()
        header.appendBigEndian(FAT_MAGIC)
        header.appendBigEndian(UInt32(images.count))
        var body = Data()
        let headerSize = 8 + images.count * MemoryLayout<fat_arch>.size
        for image in images {
            let cpu: UInt32 = image.littleEndianValue(at: 4)
            let subtype: UInt32 = image.littleEndianValue(at: 8)
            let alignment: UInt32 = 14
            let offset = (headerSize + body.count).aligned(to: 1 << Int(alignment))
            body.append(Data(count: offset - headerSize - body.count))
            body.append(image)
            for field in [cpu, subtype, UInt32(offset), UInt32(image.count), alignment] {
                header.appendBigEndian(field)
            }
        }
        return header + body
    }
}
