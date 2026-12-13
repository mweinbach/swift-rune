// crates/rune/src/window/placement/visibility_tests.rs
import Testing
@testable import Rune

@Suite("Saved window visibility")
struct WindowPlacementVisibilityTests {
    typealias Visibility = WindowPlacementVisibility
    typealias Display = Visibility.Display
    typealias Position = RestoredWindowPosition
    typealias Size = RestoredWindowSize

    private func screen(_ x: Int32 = 0, _ y: Int32 = 0, width: UInt32 = 1920, height: UInt32 = 1080,
                        scale: Double = 1, top: Int32 = 0, bottom: UInt32 = 40, macOS: Bool = false) -> Display {
        Display(DisplayInfo(position: (x, y), size: (width, height), scale: scale), macOS: macOS,
                workArea: ((x, y + top), (width, height - bottom - UInt32(top))))
    }

    private func keep(_ pos: Position?, on displays: [Display], size: Size? = .physical(800, 600),
                      full: Bool = false, macOS: Bool = false, scale: Double = 1) -> Bool {
        Visibility.filter(pos, size: size, fullScreen: full, macOS: macOS,
                          displays: displays, fallbackScale: scale) != nil
    }

    @Test func disconnectedMonitorsAndSnappedBorders() {
        let primary = screen()
        for (x, y): (Int32, Int32) in [(1920, 0), (-1920, 0), (20, -1080), (0, 1080), (1912, -8), (100, 1032)] {
            #expect(!keep(.physical(x, y), on: [primary]))
        }
        let screens = [primary, screen(-1920), screen(-500, -1440, width: 2560, height: 1440)]
        for (x, y): (Int32, Int32) in [(-1600, 120), (-400, -1300), (-7, 0), (-8, -8), (-300, 200)] {
            #expect(keep(.physical(x, y), on: screens))
        }
    }

    @Test func minimumGrabAreaScalesWithEachCandidateDisplay() {
        for scale in [1.0, 1.25, 1.5, 2] {
            let display = screen(scale: scale)
            let x = 1920 - Int32(scale * 64)
            let y = -Int32(scale * 16)
            #expect(keep(.physical(x, 100), on: [display]))
            #expect(!keep(.physical(x + 1, 100), on: [display]))
            #expect(keep(.physical(200, y), on: [display]))
            #expect(!keep(.physical(200, y - 1), on: [display]))
        }
    }

    @Test func titlebarAndFullscreenUseDifferentBounds() {
        let screens = [screen(top: 48)]
        for y: Int32 in [-100, 0, 31, 1025] { #expect(!keep(.physical(200, y), on: screens)) }
        for y: Int32 in [32, 1024] { #expect(keep(.physical(200, y), on: screens)) }
        #expect(!keep(.physical(-737, 100), on: screens))
        #expect(keep(.physical(-736, 100), on: screens))
        #expect(keep(.physical(0, 0), on: screens, full: true))
        #expect(!keep(.physical(1920, 0), on: screens, full: true))
    }

    @Test func disconnectedMacDisplayUsesGlobalPointsEvenWhenPixelsOverlap() {
        let builtIn = screen(width: 3024, height: 1964, scale: 2, top: 76, bottom: 140, macOS: true)
        let external = screen(-500, -1440, width: 2560, height: 1440, macOS: true)
        let size = Size.logical(800, 600)
        #expect(!keep(.logical(2000, 500), on: [builtIn], size: size, macOS: true, scale: 2))
        #expect(keep(.logical(1000, 250), on: [builtIn], size: size, macOS: true, scale: 2))
        #expect(keep(.logical(100, 25), on: [builtIn], size: size, macOS: true, scale: 2))
        #expect(keep(.physical(2000, 500), on: [builtIn], macOS: true, scale: 2))
        #expect(!keep(.logical(1000, 250), on: [external], macOS: true))
        #expect(keep(.logical(-400, -1300), on: [external], macOS: true))
    }

    @Test func smallWindowsMissingDisplaysAndInvalidInput() {
        let primary = screen()
        #expect(keep(.physical(100, 100), on: [primary], size: .physical(24, 12)))
        #expect(!keep(.physical(1908, 100), on: [primary], size: .physical(24, 12)))
        #expect(!keep(.physical(1, 1), on: []))
        #expect(!keep(nil, on: [primary]))
        #expect(!keep(.logical(.infinity, 0), on: [primary]))
        #expect(!keep(.logical(0, .nan), on: [primary]))
        let invalid = screen(scale: .nan, bottom: 1080)
        #expect(keep(.logical(100, 100), on: [invalid], size: nil, scale: .nan))
        #expect(keep(.logical(100, 100), on: [invalid], size: .logical(.nan, -1), scale: -1))
    }

    @Test func filteringOriginLeavesRestoredSizeAndFlagsUntouched() {
        let saved = WindowPlacement(position: (2500, 120), contentSize: (1250, 850), scale: 2,
                                    maximized: true, fullScreen: true)
        let bounds = saved.reopenBounds(macos: false, wayland: false)
        #expect(!keep(bounds.position, on: [screen()], size: bounds.size, full: saved.fullScreen))
        #expect(bounds.size == .physical(1250, 850))
        #expect(saved.maximized && saved.fullScreen)
    }
}
