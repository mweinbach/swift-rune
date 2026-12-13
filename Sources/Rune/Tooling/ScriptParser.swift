// crates/rune/src/tooling/{script,eased_input,key_names}.rs
import Foundation
#if !os(WASI) && canImport(CoreFoundation)
import CoreFoundation
#endif
import RuneMotion
import RuneRef

extension HeadlessRunner {
    /// Distinguishes a JSON boolean (`true`/`false`) from an `NSNumber` (`0`/`1`), which Swift on
    /// Apple platforms otherwise bridges to `Bool` via `is Bool`.
    static func isJSONBool(_ value: Any) -> Bool {
        #if !os(WASI) && canImport(CoreFoundation)
        if let num = value as? NSNumber {
            return CFGetTypeID(num) == CFBooleanGetTypeID()
        }
        return false
        #else
        if let num = value as? NSNumber {
            return type(of: num) == type(of: NSNumber(value: true))
        }
        return false
        #endif
    }

    /// Extracts a JSON number as `Double`, ignoring `NSNull` and booleans.
    static func scriptDouble(_ raw: Any?) -> Double? {
        guard let raw, !(raw is NSNull), !isJSONBool(raw), let num = raw as? NSNumber else {
            return nil
        }
        return num.doubleValue
    }

    /// Validates a script field holding seconds: finite, non-negative, and `<= maxScriptSeconds`
    /// (`tooling/script.rs::script_secs`).
    private static func parseScriptSeconds(from dict: [String: Any], key: String, default fallback: Double) throws -> Double {
        let secs = scriptDouble(dict[key]) ?? fallback
        guard secs.isFinite && secs >= 0.0 && secs <= maxScriptSeconds else {
            throw ToolingError.invalidArgument(
                "a script's \"\(key)\" must be between 0 and \(Int(maxScriptSeconds)) seconds: \(secs)"
            )
        }
        return secs
    }

    /// Validates a gesture's `"dur"` (`drag`, `scroll`, `resize`) against `0...maxGestureSeconds`
    /// and returns `(clampedDur, steps)` with steps clamped to `1...maxGestureSteps`
    /// (`tooling/eased_input.rs::gesture_steps`).
    public static func gestureSteps(dur: Double, gesture: String) throws -> (dur: Double, steps: Int) {
        guard dur.isFinite && dur >= 0.0 && dur <= maxGestureSeconds else {
            throw ToolingError.invalidArgument(
                "\(gesture) \"dur\" must be between 0 and \(Int(maxGestureSeconds)) seconds: \(dur)"
            )
        }
        let clampedDur = max(0.01, dur)
        let steps = min(max(1, Int(ceil(clampedDur * 120.0))), maxGestureSteps)
        return (clampedDur, steps)
    }

    private static func parseWaitSeconds(from value: Any?) throws -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        guard let num = value as? NSNumber, !isJSONBool(value) else {
            throw ToolingError.invalidArgument("wait_s must be between 0 and \(Int(maxScriptSeconds)) seconds")
        }
        let w = num.doubleValue
        guard w.isFinite && w >= 0.0 && w <= maxScriptSeconds else {
            throw ToolingError.invalidArgument("wait_s must be between 0 and \(Int(maxScriptSeconds)) seconds")
        }
        return w > 0.0 ? w : nil
    }

    private static func resolveScriptPosition(from e: [String: Any]) -> ScriptStep.Position {
        if let k = e["key"] as? String {
            return .key(k)
        }
        if let at = e["at"] as? [Any], at.count == 2,
           let x = scriptDouble(at[0]), let y = scriptDouble(at[1]) {
            return .xy(Float(x), Float(y))
        }
        if let x = scriptDouble(e["x"]), let y = scriptDouble(e["y"]) {
            return .xy(Float(x), Float(y))
        }
        return .relative(0, 0)
    }

    static func scriptBool(_ raw: Any?) -> Bool? {
        guard let raw, isJSONBool(raw) else { return nil }
        return raw as? Bool
    }

    /// For a portable shortcut, cmd sets the primary modifier plus Command
    /// on Apple hosts or Control elsewhere. ctrl always means the physical
    /// Control key and leaves the portable cmd flag untouched.
    /// cmd also supplies logo on macOS/iOS and ctrl elsewhere. A physical
    /// ctrl flag never sets cmd, even on hosts that match it to mod chords.
    private static func parseScriptMods(from e: [String: Any]) -> Mods {
        let cmd = scriptBool(e["cmd"]) ?? false
        #if os(macOS) || os(iOS)
        let apple = true
        #else
        let apple = false
        #endif
        return Mods(
            shift: scriptBool(e["shift"]) ?? false,
            ctrl: scriptBool(e["ctrl"]) == true || (cmd && !apple),
            alt: scriptBool(e["alt"]) ?? false,
            cmd: cmd,
            logo: scriptBool(e["logo"]) == true || (cmd && apple)
        )
    }

    /// IME selections, carets and clauses all use UTF-8 byte offsets. Validate
    /// ranges before constructing them since reversed Swift ranges trap.
    private static func scriptIme(_ event: [String: Any]) throws -> Ime {
        func byteRange(_ raw: Any?) -> Range<Int>? {
            guard let pair = raw as? [Any], pair.count >= 2,
                  let start = scriptDouble(pair[0]).flatMap(Int.init(exactly:)),
                  let end = scriptDouble(pair[1]).flatMap(Int.init(exactly:)),
                  start >= 0, end >= start else { return nil }
            return start..<end
        }
        if let selection = event["select"] as? [Any] {
            guard let range = byteRange(selection) else {
                throw ToolingError.invalidArgument("ime \"select\" needs two ordered byte offsets")
            }
            return .select(range)
        }
        if let text = event["commit"] as? String { return .commit(text) }
        if let text = event["preedit"] as? String {
            let clauses = (event["clauses"] as? [Any] ?? []).compactMap { raw -> ImeClause? in
                guard let parts = raw as? [Any], let range = byteRange(parts) else { return nil }
                return ImeClause(utf8Range: range, isTarget: parts.count > 2 && scriptBool(parts[2]) == true)
            }
            return .preedit(ImePreedit(text: text, cursorUTF8: byteRange(event["cursor"]), clauses: clauses))
        }
        if scriptBool(event["cancel"]) == true { return .cancel }
        throw ToolingError.invalidArgument("an ime event needs a \"commit\", a \"preedit\" or a \"select\"")
    }

    /// An external drop always crosses the target before release, including
    /// at zero hover duration. Also accept Swift's compact array syntax.
    private static func fileScriptSteps(_ event: [String: Any], at time: Double) throws -> [ScriptStep]? {
        let drop = event["drag_files"] == nil
        let name = drop ? "drop_files" : "drag_files"
        guard let raw = event[name] else { return nil }
        if !drop, raw as? String == "leave" {
            return [.init(t: time, position: .relative(0, 0), action: .dragFilesLeave)]
        }
        let object = raw as? [String: Any]
        let spec = object ?? event
        let payload: Any? = object == nil ? raw : spec["paths"]
        guard let paths = payload as? [Any] else {
            throw ToolingError.invalidArgument("\(name) needs \"paths\" as an array of file names")
        }
        let urls = try paths.map { value -> URL in
            guard let path = value as? String else {
                throw ToolingError.invalidArgument("\(name) paths are strings")
            }
            return URL(fileURLWithPath: path)
        }
        let position: ScriptStep.Position
        if let point = spec["at"] as? [Any], point.count == 2,
           let x = scriptDouble(point[0]), let y = scriptDouble(point[1]) {
            position = .xy(Float(x), Float(y))
        } else if let key = spec["key"] as? String {
            position = .key(key)
        } else if object != nil {
            let inherited = resolveScriptPosition(from: event)
            if case .relative = inherited {
                throw ToolingError.invalidArgument("\(name) needs \"at\" coordinates or an element \"key\"")
            }
            position = inherited
        } else {
            position = resolveScriptPosition(from: event)
        }
        var result: [ScriptStep] = []
        if let wait = try parseWaitSeconds(from: event["wait_s"] ?? spec["wait_s"]),
           case .key(let key) = position {
            result.append(.init(t: time, position: .relative(0, 0), action: .awaitKey(key: key, waitS: wait)))
        }
        result.append(.init(t: time, position: position, action: .dragFiles(urls)))
        if drop {
            let hover = try parseScriptSeconds(from: spec, key: "hover", default: 0)
            result.append(.init(t: time + hover, position: position, action: .dropFiles(urls)))
        }
        return result
    }

    private static func parseScriptPaste(from dict: [String: Any], allowFileIO: Bool) throws -> ClipboardContent {
        let txt = (dict["text"] as? String) ?? ""
        let rawHTML = dict["html"] as? String
        let html = rawHTML.map { RichClipboardPayload.sanitizeHTML($0) }
        let rtf = dict["rtf"] as? String
        var image: ClipboardImage? = nil
        if let value = dict["png"], !(value is NSNull) {
            guard allowFileIO else {
                throw ToolingError.invalidArgument("paste \"png\" file paths are not allowed during --inspect-socket input parsing")
            }
            guard let path = value as? String else {
                throw ToolingError.invalidArgument("paste \"png\" must be a file path string")
            }
            let url = URL(fileURLWithPath: path)
            let limit = ClipboardImage.maxImageBytes
            #if os(WASI)
            let raw = try Data(contentsOf: url)
            #else
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var raw = Data()
            while raw.count <= limit, let data = try file.read(upToCount: min(limit + 1 - raw.count, 65536)),
                  !data.isEmpty {
                raw.append(data)
            }
            #endif
            guard raw.count <= limit, let decoded = ClipboardImage.fromPNG(raw) else {
                throw ToolingError.invalidArgument("paste png \(path): invalid PNG or over \(limit) bytes")
            }
            image = decoded
        }
        return ClipboardContent(txt, html: html, rtf: rtf, image: image)
    }

    private static func physicalKeyCode(forName raw: String) -> PhysicalKeyCode? {
        if let position = physicalKeyFromDom(raw) { return position }
        if let key = try? ParsedShortcut.parseOn(raw).physicalKey { return key }
        if raw == " " { return .space }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return Key.named(name).flatMap(PhysicalKeyCode.from)
    }

    private static func parsePhysicalChord(_ raw: String) -> (code: PhysicalKeyCode, mods: Mods)? {
        if let parsed = try? ParsedShortcut.parseOn(raw), let code = parsed.physicalKey {
            var mods = parsed.modifiers()
            // Swift's physical shortcut syntax also treats a script's Super
            // chord as a primary accelerator on a non-Apple keyboard.
            #if !os(macOS) && !os(iOS)
            if mods.logo { mods.cmd = true; mods.ctrl = true }
            #endif
            return (code, mods)
        }
        if let code = physicalKeyCode(forName: raw) { return (code, .none) }
        return nil
    }

    private static func scriptKeyBase(from e: [String: Any], name: String, mods: Mods) -> Character? {
        if let base = e["base"] as? String {
            return DomKeyNames.singleCharacter(base)
        }
        guard !mods.shift, !mods.alt, let single = DomKeyNames.singleCharacter(name) else { return nil }
        return name.utf8.count == 1 ? name.lowercased().first : single
    }

    private static func parseGesturePhase(_ raw: String?) throws -> GesturePhase {
        switch raw?.lowercased() {
        case "began": return .began
        case "changed", "moved", nil: return .changed
        case "ended": return .ended
        case "cancelled": return .cancelled
        default: throw ToolingError.invalidArgument("unknown gesture phase \(raw ?? ""). Use began, moved or ended")
        }
    }

    /// Parses a `--script` JSON array (or `{"events": [...]}` object) into sorted `ScriptStep`s.
    public static func parseScript(jsonData: Data) throws -> [ScriptStep] {
        let raw = try JSONSerialization.jsonObject(with: jsonData, options: [])
        let items: [[String: Any]]
        if let arr = raw as? [[String: Any]] {
            items = arr
        } else if let dict = raw as? [String: Any], let arr = dict["events"] as? [[String: Any]] {
            items = arr
        } else {
            throw ToolingError.invalidArgument("script must be an array of events or {\"events\": [...]}")
        }

        return try parseScript(items: items, maxEvents: nil, allowFileIO: true)
    }

    /// Charge large expansions before constructing steps. The live inspector
    /// uses the same grammar with a per-request budget and no local file reads.
    static func parseScript(items: [[String: Any]], maxEvents: Int?, allowFileIO: Bool) throws -> [ScriptStep] {
        var out: [ScriptStep] = []
        func checkBudget(_ extra: Int = 0) throws {
            if let maxEvents, extra > maxEvents - out.count {
                throw ToolingError.invalidArgument(
                    "input expanded to \(out.count + extra) events, exceeding the \(maxEvents)-event limit"
                )
            }
        }
        try checkBudget(items.count)
        for e in items {
            try checkBudget()
            let t: Double
            if let rawT = e["t"], !(rawT is NSNull), !isJSONBool(rawT), let numT = rawT as? NSNumber {
                t = numT.doubleValue
            } else {
                t = 0.0
            }
            guard t.isFinite && t >= 0.0 && t <= maxScriptSeconds else {
                throw ToolingError.invalidArgument(
                    "a script event's \"t\" must be between 0 and \(Int(maxScriptSeconds)) seconds: \(t)"
                )
            }

            // `script.rs`: a per-event `"window"` switches the active window first (`d4cf8549d`).
            if let rawWindow = e["window"], !(rawWindow is NSNull) {
                guard let key = rawWindow as? String, !key.isEmpty else {
                    throw ToolingError.invalidArgument("a script event's \"window\" must be a non-empty window key string")
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .selectWindow(key)))
                let switchOnly = e.keys.allSatisfy { k in
                    k == "t" || k == "window" || (k == "type" && (e[k] as? String) == "window")
                }
                if switchOnly { continue }
            }
            if (e["type"] as? String) == "window" {
                guard let key = (e["window"] as? String) ?? (e["key"] as? String), !key.isEmpty else {
                    throw ToolingError.invalidArgument("a \"window\" event needs a non-empty \"window\" or \"key\"")
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .selectWindow(key)))
                continue
            }
            if let focused = scriptBool(e["focus"]) {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .windowFocus(focused)))
                continue
            }
            // `script.rs` (`da870c76f`): keyed focus without Tab-press counts.
            if let rawKey = e["focus_key"], !(rawKey is NSNull) {
                guard let key = rawKey as? String, !key.isEmpty else {
                    throw ToolingError.invalidArgument("a script event's \"focus_key\" must be a non-empty element key string")
                }
                let ring: Bool
                if let rawRing = e["ring"], !(rawRing is NSNull) {
                    guard isJSONBool(rawRing), let value = rawRing as? Bool else {
                        throw ToolingError.invalidArgument("a script event's \"ring\" must be a boolean")
                    }
                    ring = value
                } else {
                    ring = true
                }
                if let waitS = try parseWaitSeconds(from: e["wait_s"]) {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .awaitKey(key: key, waitS: waitS)))
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .focusKey(key: key, ring: ring)))
                continue
            }
            if let hostSteps = try hostScriptSteps(e, at: t) {
                try checkBudget(hostSteps.count)
                out.append(contentsOf: hostSteps)
                continue
            }
            if let shortcutStr = e["shortcut"] as? String {
                guard let chord = Chord(parsing: shortcutStr) else {
                    throw ToolingError.invalidArgument("invalid shortcut \(shortcutStr.debugDescription)")
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .shortcut(chord)))
                continue
            }
            if let physStr = e["physical"] as? String {
                guard let (code, physMods) = parsePhysicalChord(physStr) else {
                    throw ToolingError.invalidArgument("unknown physical chord \(physStr.debugDescription)")
                }
                let rep = scriptBool(e["repeat"]) ?? false
                try checkBudget(physMods == .none ? 2 : 3)
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .physical(.key(key: code, mods: physMods, pressed: true, repeat: rep))))
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .physical(.key(key: code, mods: physMods, pressed: false, repeat: false))))
                if physMods != .none {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .physical(.modifiers(.none))))
                }
                continue
            }
            if let pasteStr = e["paste"] as? String {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .paste(ClipboardContent(pasteStr))))
                continue
            } else if let pasteObj = e["paste"] as? [String: Any] {
                try checkBudget(1)
                let paste = try parseScriptPaste(from: pasteObj, allowFileIO: allowFileIO)
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .paste(paste)))
                continue
            }
            if let reopen = scriptBool(e["reopen"]), reopen {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .reopen))
                continue
            }
            if scriptBool(e["clipboard_change"]) == true {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .clipboardChange))
                continue
            }
            if let powerStr = e["power"] as? String {
                let event: PowerEvent
                switch powerStr {
                case "sleep", "will-sleep", "will_sleep":
                    event = .willSleep
                case "wake", "did-wake", "did_wake":
                    event = .didWake(user: (scriptBool(e["user"])) ?? true)
                case "dark-wake", "dark_wake":
                    event = .didWake(user: false)
                case "lock", "screen-locked", "screen_locked":
                    event = .screenLocked
                case "unlock", "screen-unlocked", "screen_unlocked":
                    event = .screenUnlocked
                case "session-active", "session_active":
                    event = .sessionActive
                case "session-inactive", "session_inactive":
                    event = .sessionInactive
                default:
                    throw ToolingError.invalidArgument("unknown power event \"\(powerStr)\"; expected sleep, wake, dark-wake, lock, unlock, session-active, or session-inactive")
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .power(event)))
                continue
            }
            if let closeReq = scriptBool(e["close_request"]), closeReq {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .closeRequest))
                continue
            }
            if let quitRaw = e["quit_request"] {
                func parseQuitReason(_ s: String) throws -> QuitReason {
                    switch s {
                    case "user": return .user
                    case "session_end", "session-end": return .sessionEnd
                    case "unknown": return .unknown
                    default:
                        throw ToolingError.invalidArgument(
                            "unknown quit_request reason \"\(s)\"; expected user, session_end, or unknown"
                        )
                    }
                }
                if let quitReq = scriptBool(quitRaw), quitReq {
                    if let reasonStr = e["reason"] as? String {
                        out.append(ScriptStep(
                            t: t,
                            position: .relative(0, 0),
                            action: .quitRequestWithReason(try parseQuitReason(reasonStr))
                        ))
                    } else {
                        out.append(ScriptStep(t: t, position: .relative(0, 0), action: .quitRequest))
                    }
                    continue
                }
                if let reasonStr = quitRaw as? String {
                    out.append(ScriptStep(
                        t: t,
                        position: .relative(0, 0),
                        action: .quitRequestWithReason(try parseQuitReason(reasonStr))
                    ))
                    continue
                }
            }
            if let openUrl = e["open_url"] as? String {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .openUrl(openUrl)))
                continue
            }
            if let openFilesRaw = e["open_files"] {
                guard let arr = openFilesRaw as? [Any] else {
                    throw ToolingError.invalidArgument("open_files needs an array of path strings, like [\"a.txt\"]")
                }
                let urls = try arr.map { item -> URL in
                    guard let s = item as? String else {
                        throw ToolingError.invalidArgument("open_files entries must be strings")
                    }
                    return URL(fileURLWithPath: s)
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .openFiles(urls)))
                continue
            }
            if let batch = try fileScriptSteps(e, at: t) {
                try checkBudget(batch.count)
                out.append(contentsOf: batch)
                continue
            }
            let pos = resolveScriptPosition(from: e)
            if let waitS = try parseWaitSeconds(from: e["wait_s"]), case .key(let key) = pos {
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .awaitKey(key: key, waitS: waitS)))
            }
            let mods = parseScriptMods(from: e)
            let name = e["button"] as? String ?? "primary"
            guard let button = PointerButton(rawValue: name) else {
                throw ToolingError.invalidArgument("unknown button \(name)")
            }
            let ty = (e["type"] as? String) ?? "tap"

            switch ty {
            case "pointer-leave":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .pointerLeave))

            case "move":
                out.append(ScriptStep(t: t, position: pos, action: .move))

            case "down":
                out.append(ScriptStep(t: t, position: pos, action: .move))
                out.append(ScriptStep(t: t, position: pos, action: .down(button, mods)))

            case "up":
                out.append(ScriptStep(t: t, position: pos, action: .up(button, mods)))

            case "secondary-down":
                out.append(ScriptStep(t: t, position: pos, action: .down(.secondary, mods)))

            case "secondary-up":
                out.append(ScriptStep(t: t, position: pos, action: .up(.secondary, mods)))

            case "secondary-click":
                let hold = try parseScriptSeconds(from: e, key: "hold", default: 0.08)
                out.append(ScriptStep(t: t, position: pos, action: .down(.secondary, mods)))
                out.append(ScriptStep(t: t + hold, position: pos, action: .up(.secondary, mods)))

            case "tap", "click":
                let hold = try parseScriptSeconds(from: e, key: "hold", default: 0.08)
                out.append(ScriptStep(t: t, position: pos, action: .move))
                out.append(ScriptStep(t: t, position: pos, action: .down(button, mods)))
                out.append(ScriptStep(t: t + hold, position: .relative(0, 0), action: .up(button, mods)))

            case "double-click", "double-tap", "triple-click":
                let hold = try parseScriptSeconds(from: e, key: "hold", default: 0.06)
                let gap = max(hold + 0.01, try parseScriptSeconds(from: e, key: "gap", default: 0.15))
                let count = (ty == "triple-click") ? 3 : 2
                try checkBudget(count * 3)
                for k in 0..<count {
                    let start = t + gap * Double(k)
                    out.append(ScriptStep(t: start, position: pos, action: .move))
                    out.append(ScriptStep(t: start, position: pos, action: .down(.primary, mods)))
                    out.append(ScriptStep(t: start + hold, position: .relative(0, 0), action: .up(.primary, mods)))
                }

            case "drag":
                let rawDur = scriptDouble(e["dur"]) ?? 0.3
                let (dur, steps) = try gestureSteps(dur: rawDur, gesture: "drag")
                try checkBudget(steps + 3)
                let toKey: String?
                if let rawTo = e["to"], !(rawTo is NSNull) {
                    let hasDx = e["dx"].map { !($0 is NSNull) } ?? false
                    let hasDy = e["dy"].map { !($0 is NSNull) } ?? false
                    if hasDx || hasDy {
                        throw ToolingError.invalidArgument("drag takes either \"to\" or \"dx\"/\"dy\", not both")
                    }
                    guard let key = rawTo as? String, !key.isEmpty else {
                        throw ToolingError.invalidArgument("drag \"to\" must be a non-empty element key")
                    }
                    toKey = key
                } else {
                    toKey = nil
                }
                let dx = scriptDouble(e["dx"]).map(Float.init) ?? 0
                let dy = scriptDouble(e["dy"]).map(Float.init) ?? 0
                out.append(ScriptStep(t: t, position: pos, action: .move))
                out.append(ScriptStep(t: t, position: pos, action: .down(button, mods)))
                for s in 1...steps {
                    let f = Float(s) / Float(steps)
                    let eased = f * f * (3.0 - 2.0 * f)
                    let stepPos: ScriptStep.Position = toKey.map { .toward($0, eased) } ?? .relative(dx * eased, dy * eased)
                    out.append(ScriptStep(
                        t: t + dur * Double(s) / Double(steps),
                        position: stepPos,
                        action: .move
                    ))
                }
                let endPos: ScriptStep.Position = toKey.map { .toward($0, 1.0) } ?? .relative(dx, dy)
                out.append(ScriptStep(t: t + dur + 0.02, position: endPos, action: .up(button, mods)))

            case "type":
                // Text follows the existing focus. A key supplied on this
                // event is not a focus request. Use tap or focus_key first.
                let text = (e["text"] as? String) ?? ""
                let every = try parseScriptSeconds(from: e, key: "every", default: 0.035)
                // Rust's char is a Unicode scalar. A cluster may contain several
                // independently timed keystrokes and must be budgeted that way.
                if maxEvents != nil { try checkBudget(text.unicodeScalars.count) }
                for (k, ch) in text.unicodeScalars.enumerated() {
                    let ev = KeyEvent(key: .text(String(ch)), mods: .none)
                    out.append(ScriptStep(t: t + every * Double(k), position: .relative(0, 0), action: .keyDown(ev)))
                }

            case "key", "key-up":
                let name = (e["name"] as? String) ?? ""
                let key: Key
                if mods.cmd, name.utf8.count == 1, let c = name.lowercased().first {
                    key = .command(c)
                } else if let named = keyFromDom(name) ?? Key.named(name) {
                    key = named
                } else {
                    throw ToolingError.invalidArgument("unknown key \(name)")
                }
                let kev = KeyEvent(key: key, mods: mods)
                let rep = scriptBool(e["repeat"]) ?? false
                if let codeStr = e["code"] as? String {
                    guard let phys = physicalKeyCode(forName: codeStr) else {
                        throw ToolingError.invalidArgument("unknown physical code \(codeStr)")
                    }
                    let base = scriptKeyBase(from: e, name: name, mods: mods)
                    if ty == "key-up" {
                        out.append(ScriptStep(t: t, position: .relative(0, 0), action: .physicalKey(.key(key: phys, mods: mods, pressed: false, repeat: false), kev, base)))
                    } else {
                        out.append(ScriptStep(t: t, position: .relative(0, 0), action: .physicalKey(.key(key: phys, mods: mods, pressed: true, repeat: rep), kev, base)))
                        out.append(ScriptStep(t: t, position: .relative(0, 0), action: .physical(.key(key: phys, mods: mods, pressed: false, repeat: false))))
                    }
                } else if ty == "key-up" {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .keyUp(kev)))
                } else {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: rep ? .keyRepeat(kev) : .keyDown(kev)))
                }

            case "shortcut":
                guard let raw = e["chord"] as? String, let chord = Chord(parsing: raw) else {
                    throw ToolingError.invalidArgument("a \"shortcut\" event needs a \"chord\", like \"cmd+space\"")
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .shortcut(chord)))

            case "paste":
                try checkBudget(1)
                let paste = try parseScriptPaste(from: e, allowFileIO: allowFileIO)
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .paste(paste)))

            case "ime":
                let ime = try scriptIme(e)
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .ime(ime)))

            case "reopen":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .reopen))

            case "clipboard_change", "clipboard-change":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .clipboardChange))

            case "open_url", "open-url":
                if let u = e["url"] as? String {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .openUrl(u)))
                }

            case "drag_files", "drag-files":
                if let paths = e["paths"] as? [String] {
                    out.append(ScriptStep(t: t, position: pos, action: .dragFiles(paths.map { URL(fileURLWithPath: $0) })))
                } else {
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .dragFilesLeave))
                }

            case "drop_files", "drop-files":
                if let paths = e["paths"] as? [String] {
                    let urls = paths.map { URL(fileURLWithPath: $0) }
                    let hover = try parseScriptSeconds(from: e, key: "hover", default: 0.0)
                    if hover > 0 {
                        out.append(ScriptStep(t: t, position: pos, action: .dragFiles(urls)))
                        out.append(ScriptStep(t: t + hover, position: pos, action: .dropFiles(urls)))
                    } else {
                        out.append(ScriptStep(t: t, position: pos, action: .dropFiles(urls)))
                    }
                }

            case "menu-pick", "popup-pick":
                guard let id = e["id"] as? String else {
                    throw ToolingError.invalidArgument("menu-pick needs an \"id\"")
                }
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .popupPick(id)))

            case "menu-cancel", "popup-cancel":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .popupPick(nil)))

            case "pointer-motion":
                let dx = scriptDouble(e["dx"]).map(Float.init) ?? 0
                let dy = scriptDouble(e["dy"]).map(Float.init) ?? 0
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .pointerMotion(dx: dx, dy: dy)))

            case "file-dialog":
                let hasPath = e["path"].map { !($0 is NSNull) } ?? false
                let hasPaths = e["paths"].map { !($0 is NSNull) } ?? false
                if hasPath && hasPaths {
                    throw ToolingError.invalidArgument("file-dialog takes either \"path\" or \"paths\", not both")
                } else if hasPath {
                    guard let p = e["path"] as? String else {
                        throw ToolingError.invalidArgument("file-dialog \"path\" must be a string")
                    }
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .fileDialogAnswer(URL(fileURLWithPath: p))))
                } else if hasPaths {
                    guard let arr = e["paths"] as? [Any] else {
                        throw ToolingError.invalidArgument("file-dialog \"paths\" must be an array of strings")
                    }
                    let urls = try arr.map { item -> URL in
                        guard let p = item as? String else {
                            throw ToolingError.invalidArgument("file-dialog \"paths\" entries must be strings")
                        }
                        return URL(fileURLWithPath: p)
                    }
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .fileDialogFiles(urls)))
                } else {
                    throw ToolingError.invalidArgument("file-dialog needs a \"path\" or \"paths\" (file-dialog-cancel cancels)")
                }

            case "file-dialog-cancel":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .fileDialogAnswer(nil)))

            case "user-presence":
                let event = try UserPresenceEvent.parse(e)
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .userPresence(event)))

            case "user-presence-cancel":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .userPresence(.failure(.cancelled))))

            case "wheel":
                let dx = Float(scriptDouble(e["dx"]) ?? 0)
                let dy = Float(scriptDouble(e["dy"]) ?? 0)
                var momentum = false
                if let raw = e["momentum"], !(raw is NSNull) {
                    guard isJSONBool(raw), let value = raw as? Bool else {
                        throw ToolingError.invalidArgument("wheel \"momentum\" must be a boolean")
                    }
                    momentum = value
                }
                var time: Double?
                if let raw = e["time"], !(raw is NSNull) {
                    guard let seconds = scriptDouble(raw), seconds.isFinite, seconds >= 0 else {
                        throw ToolingError.invalidArgument("wheel \"time\" must be a finite non-negative number of seconds")
                    }
                    time = seconds
                }
                let phase = try parseGesturePhase(e["phase"] as? String)
                if case .relative = pos {} else {
                    out.append(ScriptStep(t: t, position: pos, action: .move))
                }
                let event = WheelEvent(dx: dx, dy: dy, precise: scriptBool(e["precise"]) ?? true,
                                       notch: scriptBool(e["notch"]) ?? false, phase: phase, mods: mods,
                                       momentum: momentum, time: time)
                out.append(ScriptStep(t: t, position: pos, action: .wheel(event)))

            case "magnify", "rotate", "smart-magnify":
                if case .relative = pos {} else {
                    out.append(ScriptStep(t: t, position: pos, action: .move))
                }
                let phase = try parseGesturePhase(e["phase"] as? String)
                let action: ScriptStep.Action
                switch ty {
                case "magnify":
                    let delta = scriptDouble(e["delta"]).map(Float.init) ?? 0
                    action = .magnify(MagnifyEvent(delta: delta, phase: phase))
                case "rotate":
                    let degrees = scriptDouble(e["degrees"]).map(Float.init) ?? 0
                    action = .rotate(RotateEvent(degrees: degrees, phase: phase))
                default:
                    action = .smartMagnify
                }
                out.append(ScriptStep(t: t, position: pos, action: action))

            case "scroll":
                let dx = scriptDouble(e["dx"]).map(Float.init) ?? 0
                let dy = scriptDouble(e["dy"]).map(Float.init) ?? 0
                let rawDur = scriptDouble(e["dur"]) ?? 0.2
                let (duration, steps) = try gestureSteps(dur: rawDur, gesture: "scroll")
                try checkBudget(steps + (scriptBool(e["fling"]) == true ? 2 : 1))
                out.append(ScriptStep(t: t, position: pos, action: .move))
                var previous = Vec2.zero
                for index in 1...steps {
                    let fraction = Float(index) / Float(steps)
                    let distance = fraction * (2 - fraction)
                    let current = Vec2(dx * distance, dy * distance)
                    out.append(ScriptStep(
                        t: t + duration * Double(index) / Double(steps),
                        position: pos,
                        action: .scroll(dx: current.x - previous.x, dy: current.y - previous.y)
                    ))
                    previous = current
                }
                if scriptBool(e["fling"]) == true {
                    let vx = 2 * dx / Float(duration) * 0.25
                    let vy = 2 * dy / Float(duration) * 0.25
                    out.append(ScriptStep(t: t + duration + 0.0001, position: pos, action: .fling(vx: vx, vy: vy)))
                }

            case "fling":
                let vx = scriptDouble(e["vx"]).map(Float.init) ?? 0
                let vy = scriptDouble(e["v"]).map(Float.init) ?? scriptDouble(e["vy"]).map(Float.init) ?? 0
                out.append(ScriptStep(t: t, position: pos, action: .fling(vx: vx, vy: vy)))

            case "resize", "resize_delta":
                if ty == "resize_delta" || e["dw"] != nil || e["dh"] != nil || (e["w"] == nil && e["h"] == nil) {
                    let dw = scriptDouble(e["dw"]).map(Float.init) ?? 0
                    let dh = scriptDouble(e["dh"]).map(Float.init) ?? 0
                    let defaultDur: Double = (ty == "resize_delta") ? 0.01 : 0.3
                    let rawDur = scriptDouble(e["dur"]) ?? defaultDur
                    let (dur, steps) = try gestureSteps(dur: rawDur, gesture: "resize")
                    try checkBudget(steps + 1)
                    for s in 0...steps {
                        let f = Float(s) / Float(steps)
                        let eased = f * f * (3.0 - 2.0 * f)
                        out.append(ScriptStep(
                            t: t + dur * Double(s) / Double(steps),
                            position: .relative(0, 0),
                            // An overflowing script delta can convert to infinity.
                            // The first step must still be the exact gesture marker.
                            action: .resizeDelta(dw: s == 0 ? 0 : dw * eased, dh: s == 0 ? 0 : dh * eased)
                        ))
                    }
                } else {
                    let w = scriptDouble(e["w"]).map(Float.init) ?? 800
                    let h = scriptDouble(e["h"]).map(Float.init) ?? 600
                    out.append(ScriptStep(t: t, position: .relative(0, 0), action: .resize(Vec2(w, h))))
                }

            case "wait":
                out.append(ScriptStep(t: t, position: .relative(0, 0), action: .move))

            case "mark":
                guard let name = e["name"] as? String, !name.isEmpty else {
                    throw ToolingError.invalidArgument("a mark needs a \"name\"")
                }
                out.append(ScriptStep(t: t, position: pos, action: .mark(name)))

            default:
                throw ToolingError.invalidArgument("unknown event type \(ty)")
            }
        }

        try checkBudget()
        out.sort { $0.t < $1.t }
        return out
    }
}
