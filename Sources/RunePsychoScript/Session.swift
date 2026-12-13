// rune-psychoscript/src/bridge/mod.rs and ctx.rs
import Foundation
import CQuickJS

public struct ScriptLimits: Sendable, Equatable {
    public var timeLimit: Double
    public var memoryLimit: Int
    public init(timeLimit: Double = 0.25, memoryLimit: Int = 64 * 1024 * 1024) {
        self.timeLimit = timeLimit
        self.memoryLimit = memoryLimit
    }
}

public struct AllocatedBytes: Sendable, Equatable {
    public let heap: Int
    public let shared: Int
    public let host: Int
    public init(heap: Int = 0, shared: Int = 0, host: Int = 0) {
        self.heap = heap
        self.shared = shared
        self.host = host
    }
    public var total: Int { heap + shared + host }
}

public final class Session {
    public let context: HostCtx
    public var vmId: UInt64 { context.vmId }
    public var isFatal: Bool { context.isFatal }

    public init(limits: ScriptLimits = .init()) throws {
        context = try HostCtx(limits: limits)
    }
    public static func start(_ limits: ScriptLimits = .init()) throws -> Session { try Session(limits: limits) }

    public func withCtx<R>(_ body: (HostCtx) throws -> R) rethrows -> R { try body(context) }
    public func unpinRoots(_ roots: [UInt64]) { for root in roots { context.roots[root] = nil } }
    public func unpinVal(_ value: ValHandle) { context.unpinVal(value) }
    public func unpinFn(_ function: FnHandle) { context.unpinFn(function) }
    public func setUserData<T>(_ data: T) { context.setUserData(data) }
    public func getUserData<T>(_ type: T.Type = T.self) -> T? { context.getUserData(type) }
    public func takeUnhandledRejections() -> [String] { context.takeUnhandledRejections() }
    public func gcStep() { collectGarbage() }
    public func collectGarbage() {
        JS_RunGC(context.engine.rt)
        context.cleanReleasedFunctions()
    }
    public func measureMemory() -> Int { context.engine.bytes }
    public var memoryBytes: Int { context.engine.bytes }
    // Standalone sessions have no Rune boot image. ScriptVM installs it once
    // the shared prelude has been loaded into the session's own JS context.
    var usesPrelude = false
    public var allocatedBytes: AllocatedBytes {
        var seen = Set<ObjectIdentifier>()
        return allocatedBytesDedup(&seen)
    }
    public func allocatedBytesDedup(_ seen: inout Set<ObjectIdentifier>) -> AllocatedBytes {
        guard seen.insert(ObjectIdentifier(self)).inserted else { return .init() }
        let shared = usesPrelude ? bootImageRetainedBytesDedup(&seen) : 0
        return AllocatedBytes(heap: memoryBytes, shared: shared, host: context.hostBytes)
    }
    @discardableResult public func runPendingJobs() throws -> Int { try context.engine.runJobs() }
}

private final class SessionIDs: @unchecked Sendable {
    static let shared = SessionIDs()
    private let lock = NSLock()
    private var next: UInt64 = 0
    func take() -> UInt64 { lock.withLock { next &+= 1; return next } }
}

public final class HostCtx {
    public typealias LocalFunction = (HostCtx, DirectArgs) throws -> Val

    let engine: Engine
    var roots: [UInt64: Val] = [:]
    var nextRoot: UInt64 = 1
    var userData: [ObjectIdentifier: Any] = [:]
    var rejections: [UInt: (promise: Val, reason: Val)] = [:]
    var functions: [UInt64: LocalFunction] = [:]
    var nextFunction: UInt64 = 1
    var releasedFunctions: [UInt64] = []
    public let vmId = SessionIDs.shared.take()
    public var isFatal: Bool { engine.checkLimit() != nil }
    var js: OpaquePointer { engine.ctx }
    var hostBytes: Int {
        roots.capacity * MemoryLayout<(UInt64, Val)>.stride +
        functions.capacity * MemoryLayout<(UInt64, LocalFunction)>.stride +
        userData.capacity * MemoryLayout<(ObjectIdentifier, Any)>.stride
    }

    let freeze: Val
    let isFrozen: Val
    init(limits: ScriptLimits) throws {
        let vm = try Engine(memoryLimit: limits.memoryLimit, timeLimit: limits.timeLimit)
        engine = vm
        // QuickJS supplies ECMAScript, no libc modules or implicit host
        // services. Remove dynamic source constructors, including the ones
        // accessible through generator and async function prototypes.
        _ = try vm.eval(#"""
        (() => {
          const original = Function;
          function Disabled() { throw new TypeError("The Function constructor is not supported"); }
          Disabled.prototype = original.prototype;
          for (const fn of [function(){}, async function(){}, function*(){}, async function*(){}]) {
            Object.defineProperty(Object.getPrototypeOf(fn), "constructor", {
              value: Disabled, writable: true, configurable: true
            });
          }
          globalThis.Function = Disabled;
          delete globalThis.eval;
          delete globalThis.Atomics;
          delete globalThis.SharedArrayBuffer;
          globalThis.console = Object.create(null);
          // The Rune prelude forwards Error.stack directly to task errors.
          // Keep its summary and source coordinates, without exposing live
          // CallSite objects (which can contain private host functions).
          const stringify = String;
          Error.prepareStackTrace = function(error, frames) {
            let trace = stringify(error);
            for (let i = 0; i < frames.length; ++i) {
              const frame = frames[i];
              if (frame.isNative()) continue;
              const fn = frame.getFunctionName() || "<anonymous>";
              const file = frame.getFileName() || "<script>";
              trace += "\n    at " + fn + " (" + file + ":" +
                frame.getLineNumber() + ":" + frame.getColumnNumber() + ")";
            }
            return trace;
          };
          Object.defineProperty(Error, "prepareStackTrace", {
            value: Error.prepareStackTrace, writable: false, configurable: false
          });
        })()
        """#, "<sandbox>")
        freeze = try vm.eval("Object.freeze", "<freeze>")
        isFrozen = try vm.eval("Object.isFrozen", "<isFrozen>")
        JS_SetHostPromiseRejectionTracker(vm.rt, { _, promise, reason, handled, opaque in
            guard let opaque else { return }
            let ctx = Unmanaged<HostCtx>.fromOpaque(opaque).takeUnretainedValue()
            let id = rjs_identity(promise)
            if handled { ctx.rejections[id] = nil }
            else if ctx.rejections.count < 1024 {
                ctx.rejections[id] = (ctx.engine.borrow(promise), ctx.engine.borrow(reason))
            }
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        JS_SetHostPromiseRejectionTracker(engine.rt, nil, nil)
    }

    func takeUnhandledRejections() -> [String] {
        let errors = rejections.values
        rejections.removeAll(keepingCapacity: true)
        return errors.map { formatVal($0.reason) }
    }

    public func setUserData<T>(_ data: T) { userData[ObjectIdentifier(T.self)] = data }
    public func getUserData<T>(_ type: T.Type = T.self) -> T? { userData[ObjectIdentifier(type)] as? T }
    public func withUserData<T, R>(_ type: T.Type, _ body: (T) throws -> R) rethrows -> R? {
        try getUserData(type).map(body)
    }
    public func withUserDataMut<T, R>(_ type: T.Type, _ body: (inout T) throws -> R) rethrows -> R? {
        guard var value = getUserData(type) else { return nil }
        defer { setUserData(value) }
        return try body(&value)
    }
    public func withUserDataOrDefault<T, R>(_ make: @autoclosure () -> T,
                                            _ body: (inout T) throws -> R) rethrows -> R {
        var value = getUserData(T.self) ?? make()
        defer { setUserData(value) }
        return try body(&value)
    }

    public func typeName(_ v: Val) -> String {
        switch v.storage {
        case .undefined: return "undefined"
        case .null: return "null"
        case .num: return "number"
        case .bool: return "boolean"
        case .token: return "object"
        case .ref(let ref):
            if ref.engine !== engine { return "undefined" }
            if JS_IsString(ref.value) { return "string" }
            if JS_IsBigInt(ref.value) { return "bigint" }
            if JS_IsSymbol(ref.value) { return "symbol" }
            if JS_IsFunction(js, ref.value) { return "function" }
            return "object"
        }
    }

    func ref(_ v: Val) -> JSReference? { v.belongs(to: engine) ? v.reference : nil }
    public func isObject(_ v: Val) -> Bool { v.isObjRef && v.belongs(to: engine) && !isFn(v) }
    public func isPlainObject(_ v: Val) -> Bool { ref(v).map { rjs_plain_object(engine.state, $0.value) } ?? false }
    public func isArray(_ v: Val) -> Bool { ref(v).map { JS_IsArray($0.value) } ?? false }
    public func isFn(_ v: Val) -> Bool { ref(v).map { JS_IsFunction(js, $0.value) } ?? false }
    public func isBytes(_ v: Val) -> Bool { ref(v).map { rjs_is_bytes($0.value) } ?? false }

    public func asStr(_ v: Val) -> String? {
        guard let ref = ref(v), JS_IsString(ref.value) else { return nil }
        return engine.text(ref.value)
    }
    public func withStr<R>(_ v: Val, _ body: (String) throws -> R) rethrows -> R? { try asStr(v).map(body) }
    public func toStringLossy(_ v: Val) -> String? {
        try? engine.scoped {
            let value = v.copyJS(engine)
            defer { JS_FreeValue(js, value) }
            return engine.text(value)
        }
    }
    public func asBytes(_ v: Val) -> [UInt8]? {
        guard let ref = ref(v), rjs_is_bytes(ref.value) else { return nil }
        var length = 0
        let buffer = JS_IsArrayBuffer(ref.value) ? JS_GetArrayBuffer(js, &length, ref.value)
            : JS_GetUint8Array(js, &length, ref.value)
        if let buffer { return Array(UnsafeBufferPointer(start: buffer, count: length)) }
        if JS_HasException(js) { engine.clearException(); return nil }
        return []
    }
    public func formatVal(_ v: Val) -> String {
        if let ref = ref(v), JS_IsError(ref.value) {
            return (try? engine.scoped { engine.describe(ref.value).message }) ?? "Error"
        }
        return toStringLossy(v) ?? typeName(v)
    }
    public func objIsFrozen(_ v: Val) -> Bool {
        guard v.isObjRef, v.belongs(to: engine) else { return false }
        return (try? engine.call(isFrozen, args: [v]))?.asBool ?? false
    }
    @discardableResult public func objFreeze(_ v: Val) -> Bool {
        guard v.isObjRef, v.belongs(to: engine) else { return false }
        return (try? engine.call(freeze, args: [v])) != nil
    }
    public func objId(_ v: Val) -> UInt64? {
        guard let ref = ref(v), v.isObjRef else { return nil }
        return UInt64(rjs_identity(ref.value))
    }

    func safe(_ raw: JSValue) -> Val {
        if JS_IsException(raw) { engine.clearException(); return .undefined }
        return engine.own(raw)
    }
    public func newStr(_ value: String) -> Val {
        value.withCString { safe(JS_NewStringLen(js, $0, value.utf8.count)) }
    }
    public func newObject(_ capacity: Int = 0) -> Val { safe(JS_NewObject(js)) }
    public func newObjectWith(_ fields: [(Key, Val)]) -> Val {
        let result = newObject(fields.count)
        for (key, value) in fields { objSet(result, key, value) }
        return result
    }
    public func newArray(_ capacity: Int = 0) -> Val { safe(JS_NewArray(js)) }
    public func newArrayFrom(_ items: [Val]) -> Val {
        let array = newArray(items.count)
        for (i, item) in items.enumerated() { arraySet(array, i, item) }
        return array
    }
    public func newBytes(_ bytes: [UInt8]) -> Val {
        bytes.withUnsafeBufferPointer { safe(JS_NewUint8ArrayCopy(js, $0.baseAddress, $0.count)) }
    }
    public func error(_ message: String) -> Val { safe(rjs_new_error(js, message, false)) }
    public func typeError(_ message: String) -> Val { safe(rjs_new_error(js, message, true)) }
    public func key(_ name: String) -> Key { .intern(name) }
    public func tryKey(_ name: String) -> Key? { .tryIntern(name) }
}
