import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

/// Native Metal shading language selection. A newer OS can run a Metal 2
/// device whose compiler still accepts at most MSL 3.1.
public struct MetalShaderVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let major: UInt8
    public let minor: UInt8

    public init(_ major: UInt8, _ minor: UInt8) {
        self.major = major
        self.minor = minor
    }

    public init(encoded: UInt16) {
        self.init(UInt8(encoded >> 8), UInt8(truncatingIfNeeded: encoded))
    }

    public var encoded: UInt16 { UInt16(major) << 8 | UInt16(minor) }
    public var description: String { "\(major).\(minor)" }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.encoded < rhs.encoded }

    public static let metal2Maximum = Self(3, 1)
    public static let builtinMinimum = Self(3, 0)
    public static let versions = [Self(4, 0), Self(3, 2), Self(3, 1), Self(3, 0), Self(2, 4), Self(2, 3)]

    public static func parseOSMajor(_ version: String) -> UInt32 {
        let component = version.prefix(while: { $0 != "." })
        return UInt32(component.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    public static func normalizedIOSMajor(_ major: UInt32) -> UInt32 {
        switch major {
        case 0: 0
        case 1...14: 11
        case 15: 12
        case 16: 13
        case 17: 14
        case 18...25: 15
        default: major
        }
    }

    public static func select(osMajor: UInt32, supportsMetal3: Bool) -> Self {
        let preferred: Self = switch osMajor {
        case 0, 13: Self(3, 0)
        case 1...11: Self(2, 3)
        case 12: Self(2, 4)
        case 14: Self(3, 1)
        case 15...25: Self(3, 2)
        default: Self(4, 0)
        }
        return supportsMetal3 ? preferred : min(preferred, metal2Maximum)
    }

    public var fallbackSequence: [Self] { [self] + Self.versions.filter { $0 < self } }

    public static func isVersionRejection(_ error: String) -> Bool {
        let text = error.lowercased()
        return (text.contains("invalid value") && text.contains("-std="))
            || text.contains("compiler failed to build request")
            || (text.contains("language version")
                && (text.contains("invalid") || text.contains("unsupported") || text.contains("not supported")))
    }

    public enum AttemptError: Error, Sendable {
        case translate(String)
        case compile(raw: String, formatted: String)
    }

    /// Only version rejections are retryable. A source error after a
    /// downgrade preserves the first diagnostic and the attempted version.
    public func compileWithFallback<T>(_ attempt: (Self) throws -> T) throws -> (result: T, version: Self) {
        var first: String?
        var rejected: [String] = []
        func exhausted(_ message: String) -> GpuValidationError {
            let suffix = rejected.isEmpty ? "" : " (also rejected MSL \(rejected.joined(separator: ", ")))"
            return GpuValidationError(message + suffix)
        }

        for candidate in fallbackSequence {
            do {
                return (try attempt(candidate), candidate)
            } catch AttemptError.translate(let message) {
                throw exhausted(first ?? message)
            } catch AttemptError.compile(let raw, let formatted) {
                if !Self.isVersionRejection(raw) {
                    guard let first else { throw GpuValidationError(formatted) }
                    throw GpuValidationError("\(formatted) (after downgrading from MSL \(self) to \(candidate); initial error: \(first))")
                }
                if first == nil { first = formatted }
                else { rejected.append(candidate.description) }
            }
        }
        throw exhausted(first ?? "Metal rejected MSL \(self)")
    }
}

#if canImport(Metal)
public extension MetalShaderVersion {
    static func selected(on device: MTLDevice) -> Self {
        var major = GpuBackendPolicy.hostOSMajorVersion() ?? 0
        #if os(iOS) || os(tvOS)
        major = normalizedIOSMajor(major)
        #elseif os(visionOS)
        if major < 26 { major = major >= 2 ? 15 : 14 }
        #endif
        return select(osMajor: major, supportsMetal3: device.supportsFamily(.metal3))
    }

    /// The SDK's language version field uses a 16-bit shift for the major.
    /// Build options are fresh on every attempt, leaving caller defaults alone.
    static func makeLibrary(source: String, on device: MTLDevice) throws -> MTLLibrary {
        try makeLibrary(source: source, on: device) { _ in }
    }

    static func makeLibrary(
        source: String, on device: MTLDevice, configure: (MTLCompileOptions) -> Void
    ) throws -> MTLLibrary {
        let start = selected(on: device)
        return try start.compileWithFallback { candidate in
            let raw = UInt(candidate.major) << 16 | UInt(candidate.minor)
            guard let version = MTLLanguageVersion(rawValue: raw) else {
                throw AttemptError.compile(raw: "unsupported language version",
                                           formatted: "SDK does not support MSL \(candidate)")
            }
            let options = MTLCompileOptions()
            // Keep fallback MSL aligned with precompile-metal-shaders.sh.
            options.preserveInvariance = true
            configure(options)
            options.languageVersion = version
            do {
                return try device.makeLibrary(source: source, options: options)
            } catch {
                let message = (error as NSError).localizedDescription
                throw AttemptError.compile(raw: message, formatted: message)
            }
        }.result
    }
}
#endif
