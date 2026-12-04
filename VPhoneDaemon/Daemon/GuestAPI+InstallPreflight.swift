import CryptoKit
import Darwin
import Foundation

extension GuestAPI {
    private static let installPreflightLock = NSLock()

    static func installPreflight() throws -> [String: Any] {
        guard GuestRuntimePlatform.installPreflightCapabilities.contains(GuestInstallPreflight.capability) else {
            throw GuestAPIError.unavailable("AutoPhone install preflight requires an iOS guest")
        }
        guard installPreflightLock.try() else { throw GuestAPIError.unavailable("Install preflight is busy") }
        defer { installPreflightLock.unlock() }
        do {
            return try GuestInstallPreflight.inspect(identity: GuestSpringBoardIdentity.current, control: {
                try installDiagnosticOutput(["--self-test"], limit: 4096)
            }, report: { pid in
                try installDiagnosticOutput([String(pid), "regions"], limit: 16 * 1024 * 1024)
            })
        } catch GuestInstallPreflight.Failure.control {
            throw GuestAPIError.operationFailed("Install preflight positive control failed")
        } catch GuestInstallPreflight.Failure.incomplete {
            throw GuestAPIError.operationFailed("Install preflight observation is incomplete")
        } catch GuestInstallPreflight.Failure.changed {
            throw GuestAPIError.operationFailed("SpringBoard changed during install preflight")
        } catch GuestInstallPreflight.Failure.unavailable {
            throw GuestAPIError.unavailable("The admitted AutoPhone installation diagnostic is unavailable")
        } catch {
            throw GuestAPIError.operationFailed("Could not obtain an independent SpringBoard observation")
        }
    }

    private static func installDiagnosticOutput(_ args: [String], limit: Int) throws -> Data {
        let path = "/var/jb/usr/local/bin/autophone-proc-regions"
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw GuestInstallPreflight.Failure.unavailable }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size == 50_784,
              let bytes = try input.read(upToCount: 50_785), bytes.count == 50_784,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()
                  == "f0c4402ae9db6f4cb457b2736d162932ba6c0eb6d4660054c60ce4a14d818d3a"
        else { throw GuestInstallPreflight.Failure.unavailable }
        var output = Data()
        var errors = Data()
        let run = try runProgram("autophone-proc-regions", args, timeout: 5, isInstallDiagnostic: true) { stdout, stderr in
            GuestProcessOutput.drain(stdout, into: &output, limit: limit + 1)
            GuestProcessOutput.drain(stderr, into: &errors, limit: 4097)
        }
        guard run.exitCode == 0, !run.timedOut, errors.isEmpty, !output.isEmpty, output.count <= limit
        else { throw GuestInstallPreflight.Failure.incomplete }
        return output
    }
}
