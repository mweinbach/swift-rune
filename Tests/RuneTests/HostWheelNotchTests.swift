import Testing
@testable import Rune

@Suite("Host mouse wheel classification")
struct HostWheelNotchTests {
    @Test func distinguishAcceleratedNotchesFromPrecisionWheels() {
        for platform: KeyPlatform? in [.linux, .windows, .mac, nil] {
            #expect(!MouseScrollDelta.pixel(x: 0, y: 1).isNotch(on: platform))
            #expect(MouseScrollDelta.line(x: -1, y: 3).isNotch(on: platform) == (platform != nil))
            for fraction in [MouseScrollDelta.line(x: 0.05, y: -1), .line(x: 1, y: -0.10)] {
                #expect(fraction.isNotch(on: platform) == (platform == .mac))
            }
        }
        #expect(!MouseScrollDelta.line(x: .infinity, y: 1).isNotch(on: .linux))
        #expect(!MouseScrollDelta.line(x: 0, y: .nan).isNotch(on: .windows))
    }
}
