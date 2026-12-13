import Foundation

/// Type erasure for the main and hosted macOS windows. No pending global
/// shortcut state is needed because each view routes its own key events.
protocol WindowWordLookup: AnyObject {
    func lookupInWindow(at point: Vec2) -> LookupWord?
}

extension Runtime: WindowWordLookup {
    func lookupInWindow(at point: Vec2) -> LookupWord? {
        guard let hit = wordAtPoint(inputPoint(fromWindow: point)) else { return nil }
        let k = zoom()
        return LookupWord(word: hit.word,
            baselineOrigin: Vec2(hit.baselineOrigin.x * k, hit.baselineOrigin.y * k),
            fontSize: hit.fontSize * k)
    }
}

enum MacLookup {
    static func isLookupChord(_ event: KeyEvent, isRepeat: Bool) -> Bool {
        let m = event.mods
        guard !isRepeat, m.ctrl, m.cmd, !m.alt, !m.shift else { return false }
        switch event.key {
        case .command(let c): return c == "d" || c == "D"
        case .text(let s): return s == "d" || s == "D"
        default: return false
        }
    }

    static func viewPoint(_ pt: Vec2, height: Float, flipped: Bool) -> Vec2 {
        let x = pt.x.isFinite ? pt.x : 0
        let y = pt.y.isFinite ? pt.y : 0
        let h = height.isFinite && height > 0 ? height : 0
        return Vec2(x, flipped ? y : h - y)
    }

    static func effectiveFontSize(_ value: Float) -> CGFloat {
        value.isFinite && value > 0 ? CGFloat(value) : 0
    }
}

#if os(macOS)
import AppKit

extension MacLookup {
    @MainActor @discardableResult
    static func present(in view: NSView, runtime: AnyObject, event: NSEvent? = nil) -> Bool {
        guard let runtime = runtime as? WindowWordLookup, let window = view.window else { return false }
        let pt = view.convert(event?.locationInWindow ?? window.mouseLocationOutsideOfEventStream, from: nil)
        guard pt.x.isFinite, pt.y.isFinite, view.bounds.contains(pt) else { return false }
        let height = Float(view.bounds.height)
        let location = viewPoint(Vec2(Float(pt.x), Float(pt.y)), height: height, flipped: view.isFlipped)
        guard let lookup = runtime.lookupInWindow(at: location) else { return false }
        let baseline = viewPoint(lookup.baselineOrigin, height: height, flipped: view.isFlipped)
        let font = NSFont.systemFont(ofSize: effectiveFontSize(lookup.fontSize))
        let word = NSAttributedString(string: lookup.word, attributes: [.font: font])
        view.showDefinition(for: word, at: NSPoint(x: CGFloat(baseline.x), y: CGFloat(baseline.y)))
        return true
    }
}
#endif
