import Testing
import RunePerf
@testable import Rune

@Suite("Launch clock across exec")
struct ProcessImageAgeTests {
    @Test func separatesDirectLoaderTimeFromLauncherTime() {
        let fork: UInt64 = 1_797_000_000_000_000_000
        let mono: UInt64 = 500_000_000_000
        for (before, expected): (UInt64, UInt64) in [(0, 2), (49, 51), (50, 2), (2000, 2)] {
            for real: UInt64 in [0, fork + 80_000_000_000] {
                let actual = PerfLaunch.macOSProcessAgeNS(processStart: fork, nowRealtime: real,
                    nowMonotonic: mono + 2_000_000, imageRealtime: fork + before * 1_000_000, imageMonotonic: mono)
                #expect(actual == expected * 1_000_000)
            }
        }
    }

    @Test func missingClocksAndInvalidKernelFields() {
        let age = PerfLaunch.macOSProcessAgeNS
        #expect(age(1, 2_005_000_001, nil, 2_000_000_001, nil) == 5_000_000)
        #expect(age(1, 2_004_000_001, 8, nil, 4) == 4)
        #expect(age(nil, nil, 1, 100, 2) == 0)
        #expect(age(nil, 9, nil, 4, nil) == 5)
        #expect(age(nil, 9, 5, nil, nil) == nil)
        #expect(age(4, 9, nil, nil, nil) == 5)
        #expect(age(9, 8, nil, nil, nil) == nil)
        #expect(PerfLaunch.macOSProcessStartNS(seconds: 2, microseconds: 999_999) == 2_999_999_000)
        #expect(PerfLaunch.macOSProcessStartNS(seconds: 0, microseconds: 1_000_000) == nil)
        #expect(PerfLaunch.macOSProcessStartNS(seconds: .max, microseconds: 0) == nil)
    }

    #if os(macOS)
    @Test func executableRecordsBothClocksBeforeMain() {
        let image = ProcessTimingProbes.macOSImageStart()
        #expect(image.realtime != nil)
        #expect(image.monotonic != nil)
        #expect(PerfLaunch.processAge() != nil)
    }
    #endif
}
