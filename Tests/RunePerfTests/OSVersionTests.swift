import Testing
@testable import RunePerf

@Suite("Process OS version")
struct OSVersionTests {
    @Test func dottedNumbersStopAtTheFirstSuffixGapOrOverflow() {
        typealias Fields = (UInt32?, UInt32?, UInt32?)
        let examples: [(String, Fields)] = [
            ("26.2", (26, 2, nil)), ("15.4.1", (15, 4, 1)), ("27.0.1", (27, 0, 1)),
            ("24.04", (24, 4, nil)), ("41", (41, nil, nil)),
            (" 14.7.1\n", (14, 7, 1)), ("6.8.0-45-generic", (6, 8, 0)),
            ("6.8-rc1.2", (6, 8, nil)), ("15.4.1.99", (15, 4, 1)),
            ("", (nil, nil, nil)), ("  ", (nil, nil, nil)), ("rolling", (nil, nil, nil)),
            ("15.bad.1", (15, nil, nil)), ("15..1", (15, nil, nil)),
            ("99999999999999999999.1", (nil, nil, nil)), ("1.4294967296", (1, nil, nil))
        ]
        for (source, want) in examples {
            let got = OSVersion.dotted(source)
            #expect(got == want, "Source \(source)")
        }
    }

    @Test func platformVersionsPreserveReleaseStringsAndSeparateWindowsBuilds() throws {
        for (name, release) in [("macOS", "26.2"), ("macOS", "15.4.1"), ("iOS", "27.0.1"),
                                ("Android", "15"), ("Android", "8.1.0")] {
            let value = try #require(OSVersion.product(name, version: release + "\n"))
            #expect(value.name == name)
            #expect(value.version == release)
            #expect((value.major, value.minor, value.patch) == OSVersion.dotted(release))
            #expect(value.build == nil)
            #expect(String(describing: value) == "\(name) \(release)")
            #expect(OSVersion.product(name, version: " ") == nil)
        }
        for build: UInt32 in [19045, 26100] {
            let info = OSVersion.windows(major: 10, minor: 0, build: build)
            #expect(info.description == "Windows 10.0.\(build)")
            #expect(info.name == "Windows" && info.major == 10 && info.minor == 0)
            #expect(info.patch == nil && info.build == build)
        }
        let kernel = try #require(OSVersion.unix(name: "Linux", release: "6.8.0-45-generic"))
        #expect(kernel.description == "Linux 6.8.0-45-generic")
        #expect(kernel.major == 6 && kernel.minor == 8 && kernel.patch == 0)
        #expect(OSVersion.unix(name: "Android", release: "6.1.75-android14-11")?.description == "Android 6.1.75-android14-11")
        #expect(OSVersion.unix(name: "", release: "") == nil)
    }

    @Test func distroReleaseParsesEscapesAndLineEndingsWithoutInvokingAShell() throws {
        let ubuntu = try #require(OSVersion.osRelease("""
        # Empty lines and distribution-specific keys are fine.

        PRETTY_NAME="Ubuntu 24.04.1 LTS"
        NAME="Ubuntu"
        VERSION_ID="24.04"
        VERSION="24.04.1 LTS (Noble Numbat)"
        """))
        #expect(ubuntu.name == "Ubuntu" && ubuntu.version == "24.04")
        #expect(ubuntu.major == 24 && ubuntu.minor == 4 && ubuntu.patch == nil)
        #expect(ubuntu.description == "Ubuntu 24.04")
        let alpine = OSVersion.osRelease("NAME='Alpine Linux'\r\nVERSION_ID=3.20.3\r\n")
        #expect(alpine?.description == "Alpine Linux 3.20.3")
        #expect(alpine?.patch == 3)
        let double = try #require(OSVersion.osRelease("NAME=\"Foo \\\"Bar\\\" \\$1 \\\u{60}ok\\\u{60} \\\\ \\n\"\nVERSION_ID=\"1.0\""))
        #expect(double.name == "Foo \"Bar\" $1 \u{60}ok\u{60} \\ \\n")
        let single = OSVersion.osRelease("NAME='Literal \\\" \\$ \\\\ \\n'\nVERSION_ID='2.0'")
        #expect(single?.name == "Literal \\\" \\$ \\\\ \\n")
        let unquoted = OSVersion.osRelease("NAME=Custom\\ Linux\\ \\(Dev\\)\\ \\\\x\nVERSION_ID=9\\.1\n")
        #expect(unquoted?.name == "Custom Linux (Dev) \\x")
        #expect(unquoted?.version == "9.1")
    }

    @Test func rollingReleasesAndPartialFilesUseTheBestAvailableFields() {
        let cases = [
            ("NAME=\"Fedora Linux\"\nVERSION_ID=41\nPRETTY_NAME=\"Fedora Linux 41 (Workstation)\"", "Fedora Linux 41"),
            ("NAME=\"Arch Linux\"\nPRETTY_NAME=\"Arch Linux\"\nBUILD_ID=rolling", "Arch Linux"),
            ("NAME=\"Debian GNU/Linux\"\nPRETTY_NAME=\"Debian GNU/Linux trixie/sid\"", "Debian GNU/Linux trixie/sid"),
            ("PRETTY_NAME=\"Ubuntu 24.04.1 LTS\"\nVERSION_ID=\"24.04\"", "Ubuntu 24.04.1 LTS"),
            ("PRETTY_NAME=\"CustomOS\"\nVERSION_ID=\"2.1\"", "CustomOS 2.1"),
            ("NAME=\"OS2\"\nVERSION_ID=\"2\"", "OS2 2"),
            ("NAME=\"OS2 2\"\nVERSION_ID=\"2\"", "OS2 2"),
            ("VERSION_ID=\"24.04\"", "Linux 24.04")
        ]
        for (source, want) in cases { #expect(OSVersion.osRelease(source)?.description == want) }
        for source in ["", "# comments only\n", "NAME=\"\"\nVERSION_ID=\"\"\nPRETTY_NAME=\"\"\n"] {
            #expect(OSVersion.osRelease(source) == nil)
        }
    }

    @Test func probeSharesOneImmutableInstance() throws {
        #if arch(wasm32) || os(WASI)
        #expect(osVersion() == nil)
        #elseif os(Windows) || os(Android) || canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let first: OsVersion = try #require(osVersion())
        #expect(!first.name.isEmpty && !first.description.isEmpty)
        #if os(macOS)
        #expect(first.name == "macOS" && (first.major ?? 0) >= 10)
        #elseif os(iOS)
        #expect(first.name == "iOS" && (first.major ?? 0) >= 12)
        #elseif os(Windows)
        #expect(first.name == "Windows" && (first.major ?? 0) >= 6)
        #expect((first.build ?? 0) > 0 && first.patch == nil)
        #elseif os(Android)
        #expect(first.name == "Android")
        #endif
        #expect(first === osVersion())
        #expect(first === RunePerf.osVersion())
        #expect(first === Procwatch.osVersion())
        #endif
    }
}
