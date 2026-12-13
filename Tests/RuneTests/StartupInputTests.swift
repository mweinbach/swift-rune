import Foundation
import Testing
@testable import Rune

@Suite("Startup input and GPU decisions")
struct StartupInputTests {
    @Test func ordinaryDispatchIsDistinctFromTheFirstUserAction() {
        LaunchMarks.withTestScope {
            let actions = ["edit", "preedit", "selection", "ime", "secure", "secure_replace",
                           "autofill", "paste", "a11y_press", "a11y_link", "a11y_custom", "a11y_value",
                           "leave", "hover", "pointer_motion", "file_drag_over", "file_drag_leave",
                           "pointermove", "pointerup", "pointercancel", "keyup", "mods"]
            let other = ["init", "viewport", "dpr", "motion", "languages", "primary_pointer",
                         "contrast", "focus", "visibility", "sync", "secondary_browser", "a11y_flush",
                         "menu", "scroll", "scroll_x", "touch_hold", "touch_hold_confirm"]
            LaunchMarks.recordSpans()
            InputTime.withArrival(7) {
                for kind in actions {
                    #expect(InputTime.isWebDOMInput(kind))
                    InputTime.withWebDOMInput(kind) {
                        #expect(InputTime.arrival() == InputTime.lastInput())
                        #expect(InputTime.arrival() != 7)
                    }
                    #expect(InputTime.arrival() == 7)
                }
                let stamp = InputTime.lastInput()
                for kind in other {
                    #expect(!InputTime.isWebDOMInput(kind))
                    InputTime.withWebDOMInput(kind) { #expect(InputTime.arrival() == 7) }
                }
                #expect(InputTime.lastInput() == stamp)
            }
            #expect(!LaunchMarks.noted("startup.input.first"))
            InputTime.withWebDOMInput("key") {}
            InputTime.withWebDOMInput("wheel_page") {}
            #expect(LaunchMarks.notes().first?.value == "key")
        }
    }

    @Test(arguments: ["key", "wheel_page", "wheel", "file_drop"])
    func browserActionsRecordOnlyWhenEnabled(_ event: String) {
        LaunchMarks.withTestScope {
            InputTime.withWebDOMInput(event) {}
            #expect(LaunchMarks.marks().isEmpty)
            LaunchMarks.recordSpans()
            InputTime.withWebDOMInput(event) {}
            #expect(LaunchMarks.noted("startup.input.first"))
            let expected = event == "file_drop" ? "drop" : event == "key" ? "key" : "wheel"
            #expect(LaunchMarks.notes().first?.value == expected)
        }
    }

    @MainActor
    @Test func hostGestureCountsButPassivePointerDoesNot() {
        LaunchMarks.withTestScope {
            let runtime = Runtime(state: 0, viewport: Vec2(20, 20)) { _, _ in el().sizeFull() }
            _ = runtime.frame(at: 0)
            LaunchMarks.recordSpans()
            runtime.hostInput(.pointer) { runtime.pointerMove(to: Vec2(1, 4), at: 0.01) }
            runtime.hostInput(.keyRelease) {}
            #expect(!LaunchMarks.noted("startup.input.first"))
            runtime.hostInput(.smartMagnify) {}
            runtime.hostInput(.wheel) {}
            let note = LaunchMarks.notes().first { $0.name == "startup.input.first" }
            #expect(note?.value == "gesture")
        }
    }

    @Test func adapterProbesAreLazyAndTimed() {
        LaunchMarks.withTestScope {
            var probes = 0
            func action(_ mode: CpuFirst, _ policy: GpuFallbackPolicy, due: Bool = true,
                        hardware: Bool? = nil) -> Win32CpuHandover.IdleHandover {
                Win32CpuHandover.idleHandover(mode: mode, policy: policy, readyAndDue: due) {
                    probes += 1
                    return hardware
                }
            }
            LaunchMarks.recordSpans()
            #expect(action(.auto, .automatic, due: false) == .skip)
            #expect(action(.only, .automatic) == .skip)
            #expect(action(.auto, .pinned) == .start(deferSoftware: false))
            #expect(action(.off, .automatic) == .start(deferSoftware: false))
            #expect(probes == 0)
            #expect(LaunchMarks.spans().isEmpty)
            #expect(action(.auto, .automatic, hardware: false) == .deferSoftware)
            #expect(action(.auto, .automatic, hardware: true) == .start(deferSoftware: true))
            #expect(action(.auto, .automatic) == .start(deferSoftware: true))
            #expect(probes == 3)
            #expect(LaunchMarks.spans().map(\.name) == ["startup.dxgi_probe"])
            #expect(LaunchMarks.notes().first?.value == "software_only")
            #expect(Win32CpuHandover.softwareRenderer("Mesa llvmpipe"))
            #expect(Win32CpuHandover.softwareRenderer("GDI Generic"))
            #expect(!Win32CpuHandover.softwareRenderer("Intel Arc"))
        }
    }
}
