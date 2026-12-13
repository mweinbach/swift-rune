import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Rune

/// Error payload for `RuneFetch` JSON reads and formatting.
public struct FetchError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// Status of the active JSON fetch (`examples/fetch/src/lib.rs::Status`).
public enum FetchStatus: Sendable, Equatable {
    case idle
    case loading
    case ready(String)
    case error(String)

    public static func fromResult(_ result: Result<String, FetchError>) -> FetchStatus {
        switch result {
        case .success(let body): return .ready(body)
        case .failure(let err): return .error(err.message)
        }
    }
}

/// Completed background fetch payload passed through `Latest` (`(bool, Result<String, String>)`).
public struct FetchOutcome: Sendable, Equatable {
    public let initial: Bool
    public let result: Result<String, FetchError>

    public init(initial: Bool, result: Result<String, FetchError>) {
        self.initial = initial
        self.result = result
    }
}

/// State for the cross-target JSON fetch example (`examples/fetch/src/lib.rs::State`).
public struct FetchState: Sendable {
    public var target: TextEdit
    public var status: FetchStatus
    public var latest: Latest<FetchOutcome>

    public init(
        target: String = "data.json",
        status: FetchStatus = .idle,
        latest: Latest<FetchOutcome> = Latest()
    ) {
        self.target = TextEdit(target)
        self.status = status
        self.latest = latest
    }
}

/// Validates and pretty-prints a JSON document (`examples/fetch/src/lib.rs::format_json`).
public func formatJSON(_ raw: String) -> Result<String, FetchError> {
    let data = Data(raw.utf8)
    let parsed: Any
    do {
        parsed = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    } catch {
        return .failure(FetchError("Invalid JSON: \(error.localizedDescription)"))
    }
    if JSONSerialization.isValidJSONObject(parsed) {
        do {
            let pretty = try JSONSerialization.data(
                withJSONObject: parsed,
                options: [.prettyPrinted, .sortedKeys]
            )
            return .success(String(decoding: pretty, as: UTF8.self))
        } catch {
            return .failure(FetchError("Format error: \(error.localizedDescription)"))
        }
    }
    // Top-level JSON scalar (string, number, bool, null) validated by `.fragmentsAllowed`.
    if parsed is NSNull {
        return .success("null")
    }
    if let number = parsed as? NSNumber {
        // Distinguish JSON booleans from numeric values when wrapped in NSNumber.
        #if canImport(CoreFoundation)
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            return .success(number.boolValue ? "true" : "false")
        }
        #else
        if type(of: number) == type(of: NSNumber(value: true)) {
            return .success(number.boolValue ? "true" : "false")
        }
        #endif
        return .success(number.stringValue)
    }
    if let string = parsed as? String {
        if let encoded = try? JSONEncoder().encode(string) {
            return .success(String(decoding: encoded, as: UTF8.self))
        }
        return .success("\"\(string)\"")
    }
    return .success(String(describing: parsed))
}

/// Dispatches a background file read and JSON format onto `state.latest` (`fetch_target`).
public func fetchTarget(_ state: inout FetchState, initial: Bool) {
    let path = state.target.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !path.isEmpty else { return }
    state.status = .loading
    state.latest.request(path) { target in
        // Drop in any blocking HTTP client here: `Latest` runs this closure on its worker pool.
        let res: Result<String, FetchError>
        do {
            let raw = try String(contentsOfFile: target, encoding: .utf8)
            res = formatJSON(raw)
        } catch {
            res = .failure(FetchError("Read \(target): \(error.localizedDescription)"))
        }
        return FetchOutcome(initial: initial, result: res)
    }
}

/// Polls `state.latest` for a completed fetch and applies it to `state` (`spec.poll`).
@discardableResult
public func pollFetch(_ state: inout FetchState, _ dt: Double, _ tx: inout Tx) -> Bool {
    _ = dt
    guard let outcome = state.latest.take() else { return false }
    state.status = .fromResult(outcome.result)
    if outcome.initial {
        tx.instant()
    }
    return true
}

/// View for the JSON fetch example (`examples/fetch/src/lib.rs::view`).
public func fetchView(_ state: FetchState, _ cx: inout Cx<FetchState>) -> El<FetchState> {
    let t = Tok.theme(dark: cx.systemDark)
    let insets = cx.safeArea()
    let top = insets.count > 0 ? insets[0] : 0
    let right = insets.count > 1 ? insets[1] : 0
    let bottom = insets.count > 2 ? insets[2] : 0
    let left = insets.count > 3 ? insets[3] : 0

    let field: El<FetchState> = textInput(
        key: "target",
        \.target,
        spec: InputSpec(placeholder: "JSON URL or path", placeholderColor: t.textSecondary)
    )
    .font(Tok.Typography.body)
    .label("JSON URL or path")
    .color(t.text)
    .grow(1.0)
    .h(44.0)
    .p(12.0)
    .rounded(10.0)
    .bg(t.card)
    .onSubmit { s, _, _ in
        fetchTarget(&s, initial: false)
    }

    let button: El<FetchState> = el()
        .key("fetch")
        .h(44.0)
        .px(16.0)
        .center()
        .rounded(10.0)
        .bg(t.controlOff)
        .child(text("Fetch").font(Tok.Typography.label).color(t.text))
        .onClick { s in
            fetchTarget(&s, initial: false)
        }

    let (statusLabel, body): (String, String) = switch state.status {
    case .idle: ("Idle", "")
    case .loading: ("Loading…", "")
    case .ready(let json): ("Response", json)
    case .error(let err): ("Error", err)
    }

    let output: El<FetchState> = col()
        .key("output")
        .wFull()
        .grow(1.0)
        .shrink()
        .p(12.0)
        .rounded(10.0)
        .bg(t.card)
        .scroll(ScrollSpec(stickBottom: false))
        .child(text(body).font(Tok.Typography.body.mono()).color(t.text).wFull())

    return col()
        .wFull()
        .hFull()
        .pt(16.0 + top)
        .pr(16.0 + right)
        .pb(16.0 + bottom)
        .pl(16.0 + left)
        .gap(12.0)
        .bg(t.bg)
        .child(text("Fetch JSON").font(Tok.Typography.title).color(t.text))
        .child(row().wFull().gap(8.0).child(field).child(button))
        .child(text(statusLabel).font(Tok.Typography.label).color(t.textSecondary))
        .child(output)
}

@main
public enum RuneFetchApp {
    public static func makeSpec(
        target: String = "data.json",
        latest: Latest<FetchOutcome> = Latest()
    ) -> AppSpec<FetchState> {
        AppSpec<FetchState>(
            title: "Fetch",
            size: Vec2(480.0, 560.0),
            state: FetchState(target: target, status: .idle, latest: latest),
            setup: { waker in
                latest.setWaker { waker.wake() }
            },
            poll: pollFetch,
            view: fetchView
        )
    }

    public static func makeApp(target: String = "data.json") -> App<FetchState> {
        let latest = Latest<FetchOutcome>()
        let app = App<FetchState>(
            title: "Fetch",
            size: Vec2(480.0, 560.0),
            state: FetchState(target: target, status: .idle, latest: latest),
            view: fetchView
        )
        .setup { waker in
            latest.setWaker { waker.wake() }
        }
        .poll(pollFetch)
        let handle = app.handle()
        return app.onReady { _ in
            handle.update { s, tx in
                tx.instant()
                fetchTarget(&s, initial: true)
            }
        }
    }

    public static func main() throws {
        try makeApp().run()
    }
}
