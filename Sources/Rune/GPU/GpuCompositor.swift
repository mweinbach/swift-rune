import Foundation
import RuneRef
#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux
#endif

public extension GpuCompositorDevice {
    /// Linux dev_t has split major and minor fields, including high bits.
    static func fromDeviceNumber(_ dev: UInt64) -> Self? {
        let major = UInt32(((dev >> 32) & 0xfffff000) | ((dev >> 8) & 0xfff))
        let minor = UInt32(((dev >> 12) & 0xffffff00) | (dev & 0xff))
        return fromNumbers(major, minor)
    }

    static var current: Self? {
        #if os(Linux) && canImport(CRuneLinux)
        var major: UInt32 = 0, minor: UInt32 = 0
        guard rune_gpu_compositor_device(&major, &minor) != 0 else { return nil }
        return fromNumbers(major, minor)
        #else
        return nil
        #endif
    }

    private static func fromNumbers(_ major: UInt32, _ minor: UInt32) -> Self? {
        #if os(Linux)
        let path = "/sys/dev/char/\(major):\(minor)/device"
        return fromLinks(device: try? FileManager.default.destinationOfSymbolicLink(atPath: path),
                         driver: try? FileManager.default.destinationOfSymbolicLink(atPath: path + "/driver"))
        #else
        return nil
        #endif
    }

    static func fromLinks(device: String?, driver: String?) -> Self? {
        func fileName(_ path: String?) -> String? {
            guard let name = path?.split(separator: "/").last, name != ".", name != ".." else { return nil }
            return String(name)
        }
        let pci: String? = fileName(device).flatMap { name in
            guard name.utf8.count == 12 else { return nil }
            for (i, byte) in name.utf8.enumerated() {
                switch i {
                case 4, 7: guard byte == 58 else { return nil }
                case 10: guard byte == 46 else { return nil }
                default:
                    guard (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
                    else { return nil }
                }
            }
            return name.lowercased()
        }
        let name = fileName(driver)
        guard pci != nil || name != nil else { return nil }
        return Self(pci: pci, driver: name)
    }
}

public extension GpuAdapterPicker {
    static let allowNoGpuEnvironment = "RUNE_ALLOW_NO_GPU"

    static func allowNoGpuTests(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        OracleGPU.allowNoGpu(environment: environment)
    }

    static func skipTestWithoutGpu(_ error: String) throws -> Bool {
        try skipTestWithoutGpu(error, allow: allowNoGpuTests())
    }

    static func isMissingAdapterError(_ error: String) -> Bool {
        error.hasPrefix("no GPU adapter:")
    }

    /// Distinguish a machine without an adapter from a failed device or a
    /// miss on an explicitly named GPU. The caller must opt in to skipping.
    static func skipTestWithoutGpu(_ error: String, allow: Bool) throws -> Bool {
        guard allow && isMissingAdapterError(error) else { throw GpuPickError.noMatch(error) }
        RuneStandardIO.error("skipped: \(error) (\(allowNoGpuEnvironment)=1)\n")
        return true
    }
}
