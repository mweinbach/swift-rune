import Foundation

/// Accessibility preferences set by --prefer and by live script patches.
/// A nil field inherits the current host value. False explicitly clears it.
public struct HeadlessPreferences: Equatable, Sendable {
    public var reduceMotion: Bool?
    public var reduceTransparency: Bool?
    public var increaseContrast: Bool?

    public init(reduceMotion: Bool? = nil, reduceTransparency: Bool? = nil, increaseContrast: Bool? = nil) {
        self.reduceMotion = reduceMotion
        self.reduceTransparency = reduceTransparency
        self.increaseContrast = increaseContrast
    }

    static func parse(_ raw: String) throws -> Self {
        var result = Self()
        for item in raw.split(separator: ",", omittingEmptySubsequences: false) {
            switch item.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "reduce-motion": result.reduceMotion = true
            case "reduce-transparency": result.reduceTransparency = true
            case "increase-contrast": result.increaseContrast = true
            case "": throw ToolingError.invalidArgument("--prefer needs a comma-separated list of preferences")
            default: throw ToolingError.invalidArgument("unknown --prefer value \(item.debugDescription)")
            }
        }
        return result
    }

    static func parse(_ raw: Any) throws -> Self {
        guard let pairs = raw as? [String: Any] else {
            throw ToolingError.invalidArgument("prefer must be a JSON object with boolean preference keys")
        }
        var result = Self()
        for (key, raw) in pairs {
            guard HeadlessRunner.isJSONBool(raw), let value = raw as? Bool else {
                throw ToolingError.invalidArgument("prefer.\(key) must be a boolean")
            }
            switch key {
            case "reduce_motion": result.reduceMotion = value
            case "reduce_transparency": result.reduceTransparency = value
            case "increase_contrast": result.increaseContrast = value
            default: throw ToolingError.invalidArgument("unknown prefer key \(key.debugDescription)")
            }
        }
        return result
    }

    static func scale(_ value: Float?) throws -> Float {
        guard let value, value.isFinite, value > 0 else {
            throw ToolingError.invalidArgument("text_scale must be a finite number above 0")
        }
        return min(5, max(0.25, value))
    }

    func apply<State>(to runtime: Runtime<State>) {
        if let reduceMotion { runtime.setSystemReducedMotion(reduceMotion) }
        if let reduceTransparency { runtime.setSystemReducedTransparency(reduceTransparency) }
        if let increaseContrast { runtime.setSystemIncreasedContrast(increaseContrast) }
    }
}

struct HeadlessLivePreferences {
    var prefer = HeadlessPreferences()
    var textScale: Float?

    mutating func merge(_ patch: Self) {
        prefer.reduceMotion = patch.prefer.reduceMotion ?? prefer.reduceMotion
        prefer.reduceTransparency = patch.prefer.reduceTransparency ?? prefer.reduceTransparency
        prefer.increaseContrast = patch.prefer.increaseContrast ?? prefer.increaseContrast
        textScale = patch.textScale ?? textScale
    }

    func apply<State>(to runtime: Runtime<State>) {
        prefer.apply(to: runtime)
        if let textScale { runtime.setSystemTextScale(textScale) }
    }
}

extension ToolingArgs {
    var initialPreferences: HeadlessLivePreferences { .init(prefer: prefer, textScale: textScale) }

    /// Window arguments replace the inherited command line, but each unset
    /// accessibility preference still inherits the app's launch value.
    func initialPreferences(inheriting app: ToolingArgs) -> HeadlessLivePreferences {
        var merged = app.initialPreferences
        merged.merge(initialPreferences)
        return merged
    }
}

extension HeadlessRunner {
    static func serviceRequest(_ raw: Any) throws -> ServiceRequest {
        guard let fields = raw as? [String: Any], let message = fields["message"] as? String, !message.isEmpty else {
            throw ToolingError.invalidArgument("service needs a non-empty \"message\" string")
        }
        func field<T>(_ key: String, as: T.Type) throws -> T? {
            guard let value = fields[key], !(value is NSNull) else { return nil }
            guard let value = value as? T else { throw ToolingError.invalidArgument("invalid service.\(key)") }
            return value
        }
        let image = try field("image", as: [Any].self)?.map { value in
            guard !isJSONBool(value), let number = value as? NSNumber, let byte = UInt8(number.stringValue) else {
                throw ToolingError.invalidArgument("service.image entries must be byte integers in 0...255")
            }
            return byte
        }
        return try .init(message: message, input: ServiceInput(
            text: field("text", as: String.self),
            urls: field("urls", as: [String].self) ?? [],
            files: (field("files", as: [String].self) ?? []).map { URL(fileURLWithPath: $0) },
            image: image,
            userData: field("user_data", as: String.self)))
    }

    private static func scriptModifiers(_ raw: String, held: Bool) throws -> Mods {
        var mods = Mods.none
        for part in raw.split(separator: "+") {
            switch part {
            case "shift": mods.shift = true
            case "ctrl", "control":
                mods.ctrl = true
                #if !os(macOS)
                if !held { mods.cmd = true }
                #endif
            case "alt": mods.alt = true
            case "option" where held: mods.alt = true
            case "cmd" where held: mods.cmd = true
            case "super" where held, "logo" where held, "win" where held: mods.logo = true
            default: throw ToolingError.invalidArgument("unknown modifier \(part.debugDescription) in \(held ? "hold" : "mods")")
            }
        }
        return mods
    }

    static func hostScriptSteps(_ item: [String: Any], at time: Double) throws -> [ScriptStep]? {
        func step(_ action: ScriptStep.Action) -> ScriptStep {
            .init(t: time, position: .relative(0, 0), action: action)
        }
        if let selector = item["menu"] as? String { return [step(.menu(selector))] }
        if let raw = item["service"] {
            let request = try serviceRequest(raw)
            return [step(.service(message: request.message, input: request.input))]
        }
        if let raw = item["share"] { return [step(.share(try parseShare(raw)))] }
        if item["prefer"] != nil || item["text_scale"] != nil {
            if let unknown = item.keys.first(where: { !["t", "window", "prefer", "text_scale"].contains($0) }) {
                throw ToolingError.invalidArgument("unknown key \(unknown.debugDescription) in preference script event")
            }
            var result: [ScriptStep] = []
            if let prefer = item["prefer"] { result.append(step(.prefer(try HeadlessPreferences.parse(prefer)))) }
            if let raw = item["text_scale"] {
                let value = isJSONBool(raw) ? nil : (raw as? NSNumber)?.floatValue
                result.append(step(.textScale(try HeadlessPreferences.scale(value))))
            }
            return result
        }
        if let raw = item["modifier"] as? String {
            let key: PhysicalKeyCode
            switch raw {
            case "ShiftLeft": key = .shiftLeft
            case "ShiftRight": key = .shiftRight
            case "ControlLeft": key = .controlLeft
            case "ControlRight": key = .controlRight
            case "AltLeft": key = .altLeft
            case "AltRight": key = .altRight
            default: throw ToolingError.invalidArgument("unknown modifier key \(raw.debugDescription)")
            }
            let mods = try scriptModifiers(item["mods"] as? String ?? "", held: false)
            let pressed = item["down"].flatMap { isJSONBool($0) ? $0 as? Bool : nil } ?? true
            return [step(.physical(.key(key: key, mods: mods, pressed: pressed, repeat: false))), step(.physical(.modifiers(mods)))]
        }
        if let held = item["hold"] as? String {
            return [step(.physical(.modifiers(try scriptModifiers(held, held: true))))]
        }
        return nil
    }
}
