import Rune
import RuneI18n

#if os(WASI)
/// The app reactor and its callback queue run on one browser thread.
private final class Observations: @unchecked Sendable {
    var workers = [WasmWorker]()
    var flags: Int32 = 0

    func record(_ bit: Int32, _ matches: Bool) {
        if flags & bit != 0 || !matches { flags = -1 }
        else { flags |= bit }
    }

    func begin(_ module: [UInt8], _ url: String) throws {
        let config = WasmWorkerConfig(maxInputBytes: 64, maxOutputBytes: 64, requestDeadlineMS: 3_000)
        let local = try WasmWorker.fromBytes(module, config: config)
        let remote = try WasmWorker.fromURL(url, config: config)
        workers = [local, remote]
        try local.request(Array("aBc".utf8)) { [self] in record(1, $0 == .success(Array("AbC".utf8))) }
        try local.request([0xfe]) { [self] in record(2, $0 == .failure(.guestFailed)) }
        try local.request([0xff]) { [self] in record(4, $0 == .failure(.guestFailed)) }
        try local.request(Array("Go".utf8)) { [self] in record(8, $0 == .success(Array("gO".utf8))) }
        try remote.request(Array("Web".utf8)) { [self] in record(16, $0 == .success(Array("wEB".utf8))) }
        try remote.request([]) { [self] in record(32, $0 == .success([])) }
        let cancelled = try WasmWorker(bytes: module)
        try cancelled.request([1]) { [self] in record(64, $0 == .failure(.disposed)) }
        cancelled.terminate()
    }
}

private let observations = Observations()

@MainActor @_cdecl("rune_worker_probe_start")
func start(_ address: UnsafeRawPointer, _ moduleLength: Int, _ urlLength: Int) {
    let buffer = UnsafeRawBufferPointer(start: address, count: moduleLength + urlLength)
    do {
        let de = LocaleFormats("de_DE")
        let en = LocaleFormats("en-US")
        let localized = try FixedDecimal.tryFromStr("+001.50")
        let big = String(repeating: "à\0漢字", count: 96)
        guard de.tag == "de-DE", de.integer(12345) == "12.345", de.decimal(1.005) == "1,01",
              de.formatDecimal(localized) == "+001,50", en.plural(1) == .one,
              en.pluralDecimal(try FixedDecimal.tryFromStr("1.0")) == .other,
              en.integer(Int64.max) == "9,223,372,036,854,775,807",
              en.listOr(["one", big]) == "one or " + big,
              LocaleFormats.root.list(["a", "b"]) == "a, b",
              RuneI18n.negotiate(["zh-HK"], supported: ["zh-CN", "zh-TW"]) == 1
        else {
            observations.flags = -4
            return
        }
        try observations.begin(
            Array(buffer.prefix(moduleLength)),
            String(decoding: buffer.dropFirst(moduleLength), as: UTF8.self)
        )
    } catch {
        observations.flags = -2
    }
}

@MainActor @_cdecl("rune_worker_probe_status")
func status() -> Int32 {
    if observations.workers.allSatisfy({ $0.status == .disposed }) && !observations.workers.isEmpty { return 128 }
    if observations.flags == 127 && !observations.workers.allSatisfy({ $0.status == .ready && $0.pendingCount == 0 }) {
        return -3
    }
    return observations.flags
}
#endif

try RuneApp.run(App(title: "Workers", size: Vec2(80, 40), state: ()) { _, _ in
    row().sizeFull().bg(.rgba8(12, 25, 49))
})
