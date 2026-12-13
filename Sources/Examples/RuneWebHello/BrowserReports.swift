import Foundation
import Rune

#if os(WASI) && RUNE_BROWSER_TEXT
@_extern(wasm, module: "rune_text", name: "hello_proof_report")
private func publishHelloProof(_ kind: UInt32, _ bytes: UnsafePointer<UInt8>, _ length: Int)
#endif

extension WebHelloProofs {
    /// Match the URL switches and their precedence in examples/web-hello/src/lib.rs.
    /// CLI proof arguments take priority when launching from a test harness.
    @MainActor
    static func runFromURL() throws -> Bool {
        #if os(WASI) && RUNE_BROWSER_TEXT
        guard let url = WebApp.currentURL(), let query = URLComponents(string: url)?.queryItems else { return false }
        func has(_ key: String) -> Bool { query.contains { $0.name == key } }
        func value(_ key: String) -> String? { query.first { $0.name == key }?.value }
        for name in ["a11y-proof", "aria-proof", "auto-complete-proof", "caret-browsing-proof",
                     "pointer-lock-proof", "popup-modal-proof", "pose-proof", "rtl-proof",
                     "textbox-mirror-proof", "input-proof", "image-proof", "image-scaled-proof"] where has(name) {
            switch name {
            case "pose-proof":
                guard let mode = value(name), mode == "retained" || mode == "plain" else { continue }
                try makePoseProofApp(retained: mode == "retained", gpuFirst: value("gpu-first") == "1").run()
            case "input-proof" where has("audit"):
                let zoom = Float(value("zoom") ?? "") ?? 1
                try makeInputAuditApp(mediaKeys: has("media-keys"), zoom: zoom.isFinite && zoom > 0 ? zoom : 1).run()
            case "input-proof" where has("keyboard-resize"):
                try makeKeyboardResizeApp().run()
            default:
                try run(named: name, arguments: [])
            }
            return true
        }
        #endif
        return false
    }
}

/// The demo owns the bridge to the browser regression fixtures. Only explicitly
/// selected proofs report field contents. Secure edits report a scalar count.
enum WebHelloReports {
    private enum Kind: UInt32 {
        case frame, input, keyboard, mirror, image, scaled, audit, scroll
    }

    private static func publish(_ kind: Kind, _ fields: @autoclosure () -> [String: Any]) {
        #if os(WASI) && RUNE_BROWSER_TEXT
        guard let data = try? JSONSerialization.data(withJSONObject: fields()) else { return }
        data.withUnsafeBytes { buffer in
            if let base = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                publishHelloProof(kind.rawValue, base, buffer.count)
            }
        }
        #endif
    }

    static func frame(messages: Int, elements: Int) {
        publish(.frame, ["messages": messages, "elements": elements])
    }

    static func input(_ s: WebHelloProofs.InputProofState, visible: Bool) {
        publish(.input, ["plain": s.plain.text, "display": s.plain.display().text, "single": s.single.text,
                         "secretLength": s.secret.text.unicodeScalars.count, "submits": s.submits,
                         "shortcuts": s.shortcuts, "visible": visible, "windowVisible": s.lastWindowVisible])
    }

    static func keyboard(_ s: WebHelloProofs.KeyboardResizeState) {
        publish(.keyboard, ["secretLength": s.secret.text.unicodeScalars.count, "bottom": s.bottom.text,
                            "dismisses": s.dismisses, "shiftedClicks": s.shiftedClicks,
                            "secretFocused": s.secret.focused, "bottomFocused": s.bottom.focused,
                            "secretBlurs": s.secretBlurs, "bottomBlurs": s.bottomBlurs])
    }

    static func mirror(_ s: WebHelloProofs.TextboxMirrorProofState) {
        let fields = [("name", s.name.focused), ("reason", s.reason.focused), ("secret", s.secret.focused),
                      ("query", s.query.focused), ("readonly", s.readonly.focused), ("invalid", s.invalid.focused)]
        publish(.mirror, ["name": s.name.text, "reason": s.reason.text, "secretLen": s.secret.text.unicodeScalars.count,
                          "activeKey": fields.first { $0.1 }?.0 ?? ""])
    }

    static func image(_ name: String, _ image: CachedImage, scaled: Bool) {
        let kind: Kind = scaled ? .scaled : .image
        if let size = image.size, !scaled || image.intrinsicSize != nil {
            if scaled, let intrinsic = image.intrinsicSize {
                publish(kind, ["name": name, "width": size.width, "height": size.height,
                               "intrinsicWidth": intrinsic.width, "intrinsicHeight": intrinsic.height])
            } else {
                publish(kind, ["name": name, "width": size.width, "height": size.height])
            }
        } else if let error = image.error {
            publish(kind, ["name": name, "error": error.message])
        }
    }

    // Drag phases and the key names are read by the same browser scripts as the Rust example.
    static func logical(_ key: Key) -> String {
        switch key {
        case let .text(s): return "Text(\(s.debugDescription))"
        case let .command(c): return "Command('\(c)')"
        case .space: return "Text(\" \")"
        case .arrowLeft: return "Left"
        case .arrowRight: return "Right"
        case .arrowUp: return "Up"
        case .arrowDown: return "Down"
        case let .f(n): return "Function(\(n))"
        case let .media(media): return "Media(\(capitalizedFirst(media.rawValue)))"
        case let .modifier(mod, pressed):
            return "Modifier { modifier: \(capitalizedFirst(String(describing: mod))), pressed: \(pressed) }"
        default: return capitalizedFirst(String(describing: key))
        }
    }

    private static func capitalizedFirst(_ s: String) -> String {
        s.prefix(1).uppercased() + s.dropFirst()
    }

    private static func modifiers(_ mods: Mods) -> [String: Bool] {
        ["shift": mods.shift, "ctrl": mods.ctrl, "alt": mods.alt, "meta": mods.logo]
    }

    struct KeyDown: Sendable {
        let event: KeyEvent
        let physical: PhysicalKeyCode?
        let base: Character?
        let repeating: Bool

        init(_ event: KeyEvent, _ tx: Tx) {
            self.event = event
            physical = tx.physicalKey()
            base = tx.keyBase()
            repeating = tx.keyRepeat()
        }

        var json: [String: Any] {
            ["key": logical(event.key), "mods": modifiers(event.mods), "repeat": repeating,
             "physical": physical.map { capitalizedFirst($0.rawValue) } as Any,
             "base": base.map(String.init) as Any]
        }
    }

    final class Scroll: @unchecked Sendable {
        private let lock = NSLock()
        private var position = Vec2.zero
        var offset: Vec2 { lock.withLock { position } }

        func record(_ pos: ScrollPos) {
            lock.withLock { position = pos.offset }
            publish(.scroll, ["x": pos.offset.x, "y": pos.offset.y])
        }
    }

    static func audit(_ s: WebHelloProofs.InputAuditState, visible: Bool) {
        let offset = s.scroll.offset
        publish(.audit, [
            "zoom": s.zoom,
            "clicks": s.clicks.map { ["target": $0.0, "mods": modifiers($0.1)] as [String: Any] },
            "secondary": s.secondary, "middle": s.middle,
            "wheels": s.wheels.map { ["dx": $0.dx, "dy": $0.dy, "precise": $0.precise,
                                      "mods": modifiers($0.mods)] as [String: Any] },
            "pinches": s.pinches, "scrollX": offset.x, "scrollY": offset.y,
            "keys": s.keys.map(\.json), "keyUps": s.keyUps.map(logical),
            "physicalMods": s.physicalMods.map(modifiers), "focusLost": s.focusLost,
            "drags": s.drags.map { ["phase": $0.0.rawValue, "cancelled": $0.1] as [String: Any] },
            "hovered": s.hovered, "plain": s.edit.text, "preedit": s.edit.preedit?.text ?? "", "visible": visible,
        ])
    }
}
