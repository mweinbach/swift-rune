import Foundation
import XCTest
@testable import Rune

/// Upstream edb36c63f (`rune_core::time::page_age`) and 31882495b (`rune::set_dxc_path`).
final class Sync3355GraphicsMediaCoreTests: XCTestCase {
    /// `page_age` reads `performance.now()` raw: `None` for non-finite or negative readings.
    func testPageAgeFromPerformanceNow() {
        XCTAssertEqual(RunePageClock.pageAge(milliseconds: 1500.0), 1.5)
        XCTAssertEqual(RunePageClock.pageAge(milliseconds: 0.0), 0.0)
        XCTAssertNil(RunePageClock.pageAge(milliseconds: -1.0))
        XCTAssertNil(RunePageClock.pageAge(milliseconds: .nan))
        XCTAssertNil(RunePageClock.pageAge(milliseconds: .infinity))
        #if !os(WASI)
        XCTAssertNil(RunePageClock.pageAge(), "page_age exists only in a browser")
        #endif
    }

    private func tempDir(_ tag: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-dx12-\(tag)-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `from_dll`: DXC only for an absolute path to a regular file.
    func testFromDllRequiresAbsoluteRegularFile() throws {
        let dir = try tempDir("from-dll")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dll = dir.appendingPathComponent("cache").appendingPathComponent(Dx12CompilerPicker.dxcDll)
        XCTAssertEqual(Dx12CompilerPicker.fromDll(dll.path), .fxc, "missing file falls back to FXC")
        try FileManager.default.createDirectory(at: dll, withIntermediateDirectories: true)
        XCTAssertEqual(Dx12CompilerPicker.fromDll(dll.path), .fxc, "a directory is not a DLL")
        try FileManager.default.removeItem(at: dll)
        try Data("dxc".utf8).write(to: dll)
        XCTAssertEqual(Dx12CompilerPicker.fromDll(dll.path), .dynamicDxc(dxcPath: dll.path))
        XCTAssertEqual(Dx12CompilerPicker.fromDll(Dx12CompilerPicker.dxcDll), .fxc, "never a bare DLL name")
        XCTAssertEqual(Dx12CompilerPicker.fromDll("cache/dxcompiler.dll"), .fxc)
    }

    /// `set_dxc_path` and `pick` agree on who was first: an accepted app path is the one used, a
    /// second call or a call after `pick` changes nothing.
    func testSetDxcPathFirstWinsAndPickIsOnce() throws {
        let dir = try tempDir("set-dxc")
        defer { try? FileManager.default.removeItem(at: dir) }
        let appDll = dir.appendingPathComponent("unpacked").appendingPathComponent(Dx12CompilerPicker.dxcDll)
        try FileManager.default.createDirectory(at: appDll.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("dxc".utf8).write(to: appDll)
        let exeDir = dir.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: exeDir, withIntermediateDirectories: true)
        try Data("beside".utf8).write(to: exeDir.appendingPathComponent(Dx12CompilerPicker.dxcDll))
        let exe = exeDir.appendingPathComponent("app.exe").path

        let slot = Dx12DxcPathSlot()
        XCTAssertTrue(slot.setDxcPath(appDll.path))
        XCTAssertFalse(slot.setDxcPath("/elsewhere/dxcompiler.dll"), "a second call changes nothing")
        XCTAssertEqual(slot.pick(exe: exe), .dynamicDxc(dxcPath: appDll.path), "the app path wins over the exe dir")
        XCTAssertEqual(slot.pick(exe: nil), .dynamicDxc(dxcPath: appDll.path), "picked once")

        let late = Dx12DxcPathSlot()
        XCTAssertEqual(late.pick(exe: exe), .dynamicDxc(dxcPath: exeDir.appendingPathComponent(Dx12CompilerPicker.dxcDll).path))
        XCTAssertFalse(late.setDxcPath(appDll.path), "after pick it changes nothing")
        XCTAssertEqual(late.pick(exe: exe), .dynamicDxc(dxcPath: exeDir.appendingPathComponent(Dx12CompilerPicker.dxcDll).path))

        let bad = Dx12DxcPathSlot()
        XCTAssertTrue(bad.setDxcPath("relative/dxcompiler.dll"))
        XCTAssertEqual(bad.pick(exe: exe), .fxc, "an accepted but invalid app path falls back to FXC, not the exe dir")

        #if !os(Windows)
        XCTAssertEqual(Dx12CompilerPicker.pick(), .fxc, "outside Windows pick is always FXC")
        #endif
    }
}
