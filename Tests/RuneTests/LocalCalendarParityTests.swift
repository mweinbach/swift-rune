// rune-core/src/time/local_tests.rs
import Foundation
import Testing
@testable import Rune

struct LocalCalendarParityTests {
    @Test func explicitOffsetsCrossCalendarBoundaries() {
        #expect(LocalTime.atOffset(epochMs: 1_709_249_445_000, offset: 7_200) ==
                LocalTime(year: 2024, month: 3, day: 1, hour: 1, minute: 30, second: 45, offset: 7_200))
        #expect(LocalTime.atOffset(epochMs: -1, offset: 0) ==
                LocalTime(year: 1969, month: 12, day: 31, hour: 23, minute: 59, second: 59, offset: 0))
    }

    #if os(Linux)
    @Test func isolatedTimeZoneChanges() throws {
        // TZ is process-global. Run the transitions in an isolated process
        // so other Swift tests never observe or inherit temporary changes.
        let marker = "RUNE_TEST_LOCALTIME_CHILD"
        if ProcessInfo.processInfo.environment[marker] != "1" {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            var args = ["--filter", "isolatedTimeZoneChanges", "--no-parallel"]
            if CommandLine.arguments.contains("--testing-library") {
                args += ["--testing-library", "swift-testing"]
            }
            child.arguments = args
            var env = ProcessInfo.processInfo.environment
            env[marker] = "1"
            env["TZ"] = "UTC"
            child.environment = env
            try child.run()
            child.waitUntilExit()
            #expect(child.terminationReason == .exit && child.terminationStatus == 0)
            return
        }
        let summer: Int64 = 1_719_835_200_000
        let winter: Int64 = 1_705_320_000_000
        func check(_ summerOffset: Int32, _ winterOffset: Int32) {
            #expect(LocalTime.at(epochMs: summer) == LocalTime.atOffset(epochMs: summer, offset: summerOffset))
            #expect(LocalTime.at(epochMs: winter) == LocalTime.atOffset(epochMs: winter, offset: winterOffset))
        }
        check(0, 0)
        setenv("TZ", "EST5EDT,M3.2.0,M11.1.0", 1)
        check(-14_400, -18_000)
        setenv("TZ", "JST-9", 1)
        check(32_400, 32_400)
        setenv("TZ", "", 1)
        check(0, 0)
        if FileManager.default.fileExists(atPath: "/usr/share/zoneinfo/America/New_York") {
            setenv("TZ", "America/New_York", 1)
            check(-14_400, -18_000)
        }
    }
    #endif
}
