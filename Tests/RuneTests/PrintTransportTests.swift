import Foundation
import Testing
@testable import Rune

@Suite("Print transports")
struct PrintTransportTests {
    @Test func pdfAndWindowsPaperColorsAgreeForEveryAlpha() {
        var rgba: [UInt8] = []
        var rgb: [UInt8] = []
        var bgrx: [UInt8] = []
        for a in 0...255 {
            func white(_ c: Int) -> UInt8 { UInt8((c * a + 255 * (255 - a) + 127) / 255) }
            rgba += [0, 59, 255, UInt8(a)]
            rgb += [white(0), white(59), 255]
            bgrx += [255, white(59), white(0), 255]
        }
        rgba += [23, 91, 8]
        #expect(RunePrint.PDF.rgbaToRGBOnWhite(rgba) == rgb)
        #expect(RunePrint.Windows.rgbaToTopDownBGRXOnWhite(rgba) == bgrx)
    }

    #if os(Linux) || os(macOS)
    @Test func onlyOwnedPDFsAreRemovedAndTheDescriptorStartsAtTheHeader() throws {
        let data = Array("%PDF-1.4\n%🐉\n".utf8)
        let url: URL
        do {
            let spool = try RunePrint.Linux.CLI.createTempPDF(data).get()
            url = spool.url
            let file = spool.file
            let owner = try FileManager.default.attributesOfItem(atPath: url.path)
            let mode = try #require((owner[.posixPermissions] as? NSNumber)?.intValue)
            #expect(mode & 0o077 == 0)
            #expect(try file.offset() == 0)
            #expect(try file.readToEnd() == Data(data))
            #expect(throws: PrintError.self) {
                _ = try RunePrint.Linux.CLI.SpoolFile([255], at: url)
            }
            #expect(try Data(contentsOf: url) == Data(data))
            withExtendedLifetime(spool) {}
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func spoolerResolutionChecksRegularFilesAndRechecksPermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nested = dir.appendingPathComponent("lpr")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let executable = dir.appendingPathComponent("lp")
        try Data().write(to: executable)
        func lookup(_ name: String) -> String? {
            RunePrint.Linux.CLI.programInPath(name, environment: ["PATH": dir.path])
        }
        #expect(lookup("lpr") == nil)
        #expect(lookup("lp") == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        #expect(lookup("lp") == executable.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: executable.path)
        #expect(lookup("lp") == nil)
    }
    #endif
}
