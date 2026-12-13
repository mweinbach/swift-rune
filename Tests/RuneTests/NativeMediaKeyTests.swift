import Foundation
import Testing
@testable import Rune

@Suite("Hardware media key adapters")
struct NativeMediaKeyTests {
    @Test func linuxXf86AndSdlMappingsKeepVolumeAndLaunchKeysSeparate() {
        let xf86: [(UInt32, MediaKey)] = [
            (0x1008ff14, .play), (0x1008ff15, .stop), (0x1008ff16, .previous),
            (0x1008ff17, .next), (0x1008ff31, .pause), (0x1008ff3e, .rewind), (0x1008ff97, .fastForward)
        ]
        for (symbol, key) in xf86 {
            #expect(LinuxKeyMap.namedKeysym(symbol) == .media(key))
        }
        for symbol: UInt32 in [0x1008ff11, 0x1008ff12, 0x1008ff13, 0x1008ff32] {
            #expect(LinuxKeyMap.namedKeysym(symbol) == nil)
        }
        let sdl: [(Int32, MediaKey)] = [
            (258, .next), (259, .previous), (260, .stop), (261, .playPause),
            (285, .rewind), (286, .fastForward)
        ]
        for (scan, key) in sdl {
            #expect(LinuxDesktopKey.logical(scan | 0x4000_0000, mods: .none) == .media(key))
        }
    }

    @Test func windowsVirtualTransportKeysAreDistinctFromPauseBreak() {
        let keys: [MediaKey] = [.next, .previous, .stop, .playPause]
        for (index, key) in keys.enumerated() {
            #expect(Win32KeyMap.translate(virtualKey: UInt32(index) + 0xb0) == .media(key))
        }
        #expect(Win32KeyMap.translate(virtualKey: 0x13) == .pause)
        #expect(Win32KeyMap.translate(virtualKey: 0xaf) == nil)
    }

    @Test func appKitSystemDefinedPressRepeatAndRelease() throws {
        let keys: [MediaKey] = [.playPause, .next, .previous, .fastForward, .rewind]
        for (index, key) in keys.enumerated() {
            let word = (index + 16) << 16
            let down = try #require(MediaKey.decodeMacOSSystemDefined(subtype: 8, data1: word | 0x0a01))
            let up = try #require(MediaKey.decodeMacOSSystemDefined(subtype: 8, data1: word | 0x0b01))
            #expect(down == DecodedMediaKey(key: key, pressed: true, isRepeat: true))
            #expect(up == DecodedMediaKey(key: key, pressed: false))
        }
        #expect(MediaKey.decodeMacOSSystemDefined(subtype: 8, data1: 0x0a00) == nil)
        #expect(MediaKey.decodeMacOSSystemDefined(subtype: 6, data1: 0x00100a00) == nil)
        let runtime = Runtime(state: [KeyEvent](), viewport: Vec2(100, 100), onKey: { state, key, _ in
            state.append(key)
            return true
        }) { _, _ in el().size(100, 100) }
        _ = runtime.frame(at: 0)
        let press = DecodedMediaKey(key: .next, pressed: true)
        let mods = MediaKey.modsFromMacOSFlags((1 << 17) | (1 << 20))
        #expect(!runtime.dispatchMediaKey(press, mods: mods, at: 0.01))
        #expect(runtime.state.isEmpty)
        runtime.setMediaKeys(true)
        #expect(runtime.dispatchMediaKey(press, mods: mods, at: 0.02))
        #expect(runtime.state.last?.key == .media(.next))
        #expect(runtime.state.last?.mods == Mods(shift: true, cmd: true, logo: true))
    }

    @MainActor
    @Test func androidEmbeddedHostGatesPressRepeatAndRelease() {
        let app = App(title: "Transport", size: Vec2(100, 100), state: [Key]()) { _, _ in el().size(100, 100) }
            .onKeyCapture { state, event, _ in state.append(event.key); return true }
            .onKeyUpCapture { state, event, _ in state.append(event.key); return true }
        let disabled = AndroidSurfaceHost(app: app)
        #expect(!disabled.dispatchKey(.init(action: .down, keyCode: 85)))
        #expect(!disabled.dispatchKey(.init(action: .up, keyCode: 85)))
        #expect(disabled.runtime.state.isEmpty)
        let host = AndroidSurfaceHost(app: app.mediaKeys())
        let keys: [(Int32, MediaKey)] = [
            (85, .playPause), (86, .stop), (87, .next), (88, .previous),
            (89, .rewind), (90, .fastForward), (126, .play), (127, .pause)
        ]
        for (code, key) in keys {
            #expect(host.dispatchKey(.init(action: .down, keyCode: code)))
            #expect(host.dispatchKey(.init(action: .down, keyCode: code, repeatCount: 1)))
            #expect(host.dispatchKey(.init(action: .up, keyCode: code)))
            #expect(Array(host.runtime.state.suffix(3)) == [.media(key), .media(key), .media(key)])
        }
    }
}
