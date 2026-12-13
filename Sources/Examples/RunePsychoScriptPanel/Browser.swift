#if os(WASI)
import RunePsychoScriptDemo

// The caller reads a UTF-8 JSON snapshot before the next benchmark call.
@MainActor private var result: UnsafeMutablePointer<UInt8>?

@MainActor @_cdecl("psychoscript_bench")
public func psychoScriptBench() -> Int {
    let report = PanelBench.run(scale: .web).json()
    result?.deallocate()
    let bytes = Array(report.utf8)
    let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: bytes.count)
    pointer.initialize(from: bytes, count: bytes.count)
    result = pointer
    return bytes.count
}

@MainActor @_cdecl("psychoscript_bench_data")
public func psychoScriptBenchData() -> UnsafePointer<UInt8>? {
    guard let result else { return nil }
    return UnsafePointer(result)
}
#endif
