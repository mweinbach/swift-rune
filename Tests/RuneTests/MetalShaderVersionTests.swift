import Testing
#if canImport(Darwin)
import RunePerf
#endif
@testable import Rune

@Suite("Metal language fallback")
struct MetalShaderVersionTests {
    typealias Version = MetalShaderVersion

    @Test func backendAndShaderChoiceUseTheCachedProductVersion() {
        #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
        #expect(GpuBackendPolicy.hostOSMajorVersion() == RunePerf.osVersion()?.major)
        #else
        #expect(GpuBackendPolicy.hostOSMajorVersion() == nil)
        #endif
    }

    @Test func osCeilingsAndVersionOrdering() {
        let versions: [(UInt32, Version)] = [
            (0, .init(3, 0)), (11, .init(2, 3)), (12, .init(2, 4)),
            (13, .init(3, 0)), (14, .init(3, 1)), (15, .init(3, 2)),
            (25, .init(3, 2)), (26, .init(4, 0)), (.max, .init(4, 0))
        ]
        for (major, version) in versions {
            #expect(Version.select(osMajor: major, supportsMetal3: true) == version)
            #expect(Version.select(osMajor: major, supportsMetal3: false) == min(version, Version(3, 1)))
        }
        for entry in Version.versions {
            #expect(Version(encoded: entry.encoded) == entry)
        }
        #expect(Version(4, 0).fallbackSequence == Version.versions)
        #expect(Version(3, 1).fallbackSequence == [Version(3, 1), Version(3, 0), Version(2, 4), Version(2, 3)])
        #expect(Version(2, 2).fallbackSequence == [Version(2, 2)])
        #expect(Version(3, 7).fallbackSequence.dropFirst() == Version.versions.dropFirst())
        #expect(Version.parseOSMajor(" 15.3.1 ") == 15)
        #expect(Version.parseOSMajor(".11") == 0)
        #expect(Version.parseOSMajor("-1.2") == 0)
        #expect([0, 13, 14, 15, 16, 17, 18, 25, 26].map(Version.normalizedIOSMajor) == [0, 11, 11, 12, 13, 14, 15, 15, 26])
    }

    @Test func retriesOnlyLanguageErrors() throws {
        for message in ["compiler failed to build request", "Invalid value 'metal4.0' for -std=", "Unsupported Language Version",
                        "language version invalid", "Language version not supported"] {
            #expect(Version.isVersionRejection(message))
        }
        for message in ["unknown identifier", "invalid value", "unused -std=", "unsupported texture binding"] {
            #expect(!Version.isVersionRejection(message))
        }
        var tried: [Version] = []
        let first = try Version(4, 0).compileWithFallback { value in
            tried.append(value)
            return 17
        }
        #expect(first.result == 17 && first.version == Version(4, 0))
        #expect(tried == [Version(4, 0)])
        tried = []
        let compiled = try Version(3, 2).compileWithFallback { value in
            tried.append(value)
            if value > Version(3, 0) {
                throw Version.AttemptError.compile(raw: "compiler failed to build request", formatted: "unsupported version")
            }
            return "shader"
        }
        #expect(compiled.version == Version(3, 0) && compiled.result == "shader")
        #expect(tried == [Version(3, 2), Version(3, 1), Version(3, 0)])
    }

    @Test func translationAndSourceFailuresPreserveTheOriginalDiagnostic() {
        typealias Failure = Version.AttemptError
        func error(_ failures: [Failure]) -> String {
            var index = 0
            let attempt = Result {
                try Version(3, 0).compileWithFallback { _ -> Int in
                    guard index < failures.count else { return 0 }
                    defer { index += 1 }
                    throw failures[index]
                }
            }
            switch attempt {
            case .success: return "unexpected success"
            case .failure(let failure): return String(describing: failure)
            }
        }
        let version = Failure.compile(raw: "invalid language version", formatted: "old driver")
        let source = Failure.compile(raw: "bad swizzle", formatted: "line 42")
        #expect(error([source]) == "line 42")
        #expect(error([.translate("shader parse failed")]) == "shader parse failed")
        #expect(error([version, .translate("shader parse failed")]) == "old driver")
        #expect(error([version, source]) == "line 42 (after downgrading from MSL 3.0 to 2.4; initial error: old driver)")
        #expect(error([version, version, version]) == "old driver (also rejected MSL 2.4, 2.3)")
    }
}
