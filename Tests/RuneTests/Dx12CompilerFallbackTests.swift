import Foundation
import Testing
@testable import Rune

@Suite struct Dx12CompilerFallbackTests {
    private let path = "/Users/Rune App/Frameworks/dxcompiler.dll"

    @Test func initializedInstancesAndExplicitFxcNeverRetry() {
        for compiler in [Dx12CompilerChoice.dynamicDxc(dxcPath: path), .fxc] {
            var attempts: [Dx12CompilerChoice] = []
            let choice = Dx12CompilerPicker.createWithFxcFallback(compiler, build: { value in
                attempts.append(value)
                return value
            }, isReady: { $0 != .fxc }, onFallback: { _ in Issue.record("Unexpected compiler switch") })
            #expect(choice == compiler)
            #expect(attempts == [compiler])
        }
    }

    @Test func unsuccessfulRetryDoesNotOverwriteTheFirstChoice() {
        var attempts: [Dx12CompilerChoice] = []
        let slot = Dx12DxcPathSlot()
        let dynamic = Dx12CompilerChoice.dynamicDxc(dxcPath: path)
        let result = Dx12CompilerPicker.createWithFxcFallback(dynamic, build: { value in
            attempts.append(value)
            return value
        }, isReady: { _ in false }, onFallback: { slot.latchFxcFallback(dxcPath: $0) })
        #expect(result == .fxc)
        #expect(attempts == [dynamic, .fxc])
        #expect(!slot.flushFallbackNotice { _ in Issue.record("Unverified diagnostic") })
    }

    @Test func corruptApplicationDllRetriesAndLatchesOnlyTheWorkingCompiler() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dll = directory.appendingPathComponent(Dx12CompilerPicker.dxcDll)
        try Data("bad library".utf8).write(to: dll)
        let slot = Dx12DxcPathSlot()
        #expect(slot.setDxcPath(dll.path))
        let dynamic = Dx12CompilerChoice.dynamicDxc(dxcPath: dll.path)
        #expect(slot.pick(exe: nil) == dynamic)
        var attempts: [Dx12CompilerChoice] = []
        let created = slot.create(exe: nil, build: { attempts.append($0); return $0 }, isReady: { $0 == .fxc })
        #expect(created == .fxc)
        #expect(attempts == [dynamic, .fxc])
        #expect(!slot.latchFxcFallback(dxcPath: path))
        var notices = [String]()
        let reported = slot.flushFallbackNotice { message in
            notices.append(message)
            #expect(slot.pick(exe: nil) == .fxc)
            #expect(!slot.flushFallbackNotice { _ in Issue.record("Recursive delivery") })
        }
        #expect(reported)
        #expect(notices.count == 1)
        #expect(notices.first?.contains(Dx12CompilerPicker.dxcDll) == true)
        #expect(notices.first?.contains("d3dcompiler_47.dll") == true)
        attempts.removeAll()
        let next = slot.create(exe: nil, build: { attempts.append($0); return $0 }, isReady: { _ in false })
        #expect(next == .fxc)
        #expect(attempts == [.fxc])
    }
}
