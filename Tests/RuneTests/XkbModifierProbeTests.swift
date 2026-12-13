import Testing
@testable import Rune

@Suite("XKB real and virtual modifiers")
struct XkbModifierProbeTests {
    typealias Keys = WaylandKeymapKeys
    private let m1: UInt32 = 1 << 3
    private let m3: UInt32 = 1 << 5
    private let m4: UInt32 = 1 << 6
    private let m5: UInt32 = 1 << 7

    @Test func everyRealBitAndVirtualIndexUsesTheForwardMapping() {
        for bit in UInt32(0)..<32 {
            for mask in UInt32(0)...255 {
                let result = XkbModMasks.probeVirtualModifier(index: bit) { depressed in
                    guard depressed == (1 << bit) else { return 0 }
                    return mask | 0xffffff00
                }
                #expect(result == mask)
            }
        }
        var called = false
        for bit in [32, 33, UInt32.max] {
            let result = XkbModMasks.probeVirtualModifier(index: bit) { _ in called = true; return 255 }
            #expect(result == 0)
        }
        #expect(!called)
    }

    @Test func resolutionsMatchOnOlderAndCurrentXkbcommon() {
        let indices: [String: UInt32] = [
            "Mod1": 3, "Mod4": 6, "Mod5": 7, "Alt": 8, "Super": 9,
            "Hyper": 10, "Meta": 11, "LevelThree": 12, "ScrollLock": 13
        ]
        let real = [m1, m4, m3, m1, m5, m3 | m4]
        for virtualBit in [false, true] {
            var queries = [UInt32]()
            let masks = XkbModMasks.resolve(modIndex: { indices[$0] }) { bit in
                queries.append(bit)
                let index = bit.trailingZeroBitCount - 8
                return real[index] | (virtualBit ? bit : 0)
            }
            #expect(queries == (8...13).map { UInt32(1) << $0 })
            #expect(masks == XkbResolvedModMasks(alt: m1, superMod: m4, hyper: m3,
                                                 altGraph: m5, scrollLock: m3 | m4))
            #expect(!masks.scrollLockActive(m3))
            #expect(masks.scrollLockActive(m3 | m4))
            let locked = Keys.keyModifierState(.init(effective: m3 | m4), masks: masks)
            #expect(locked.scrollLock && locked.hyper && !locked.altGraph && !locked.xkbMeta)
            let level3 = Keys.keyModifierState(.init(effective: m5), masks: masks)
            #expect(level3.altGraph && !level3.scrollLock && !level3.hyper)
            #expect(Keys.keyModifierState(.init(scrollLedActive: true, effective: m1), masks: masks).scrollLock)
        }
    }

    @Test func absentAndExplicitlyUnboundModifiersDiffer() {
        let real: [String: UInt32] = ["Mod1": 3, "Mod4": 6, "Mod5": 7]
        let minimal = XkbModMasks.resolve(modIndex: { real[$0] }, effectiveFor: { _ in 0 })
        #expect(minimal == .fallback)
        #expect(minimal.altGraphActive(m5))
        let unmapped = XkbModMasks.resolve(.init(alt: 0, superMod: 0, levelThree: 0, scrollLock: 0,
                                                   mod1: m1, mod4: m4, mod5: m5))
        #expect(unmapped == XkbResolvedModMasks())
        #expect(!unmapped.altGraphActive(0xff))
        #expect(!unmapped.scrollLockActive(0xff))
        let missingMod5 = XkbModMasks.resolve(.init(mod1: m1, mod4: m4))
        #expect(!missingMod5.altGraphActive(m5))
        for meta in [false, true] {
            let masks = XkbModMasks.resolve(.init(hyper: meta ? nil : m5, meta: meta ? m5 : nil,
                                                  mod1: m1, mod4: m4, mod5: m5))
            let state = Keys.keyModifierState(.init(isoLevel3Active: true, effective: m5), masks: masks)
            #expect(!state.altGraph)
            #expect(state.hyper == !meta && state.xkbMeta == meta)
        }
    }

    @Test func linuxEventBitsCarryDistinctExtendedFlags() {
        typealias Bits = HostKeyModifierState.LinuxBits
        let flags = HostKeyModifierState.linux(Bits.hyper | Bits.xkbMeta | Bits.scrollLock)
        #expect(flags.hyper && flags.xkbMeta && flags.scrollLock && !flags.altGraph)
        #expect(Bits.hyper == 256 && Bits.xkbMeta == 512)
    }
}
