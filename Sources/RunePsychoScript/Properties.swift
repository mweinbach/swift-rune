// rune-psychoscript/src/bridge/ctx.rs
import CQuickJS

extension HostCtx {
    public func objGet(_ object: Val, _ key: Key) -> Val? { objGetStr(object, key.name) }
    public func objGetStr(_ object: Val, _ name: String) -> Val? {
        guard object.isObjRef, let ref = ref(object) else { return nil }
        return try? engine.scoped {
            let value = try name.withCString { try engine.check(rjs_get(js, ref.value, $0, name.utf8.count)) }
            return value.isUndefined ? nil : value
        }
    }
    public func objGetF64(_ object: Val, _ key: Key) -> Double? { objGet(object, key)?.asF64 }
    public func objSet(_ object: Val, _ key: Key, _ value: Val) { objSetStr(object, key.name, value) }
    public func objSetStr(_ object: Val, _ name: String, _ value: Val) {
        guard object.isObjRef, let ref = ref(object) else { return }
        // Define own data properties. A user-controlled "__proto__" key must
        // never use a prototype setter during host-to-JS conversion.
        try? engine.scoped {
            let item = value.copyJS(engine)
            defer { JS_FreeValue(js, item) }
            guard !JS_IsException(item) else { throw engine.exception() }
            let result = name.withCString { rjs_define(js, ref.value, $0, name.utf8.count, item) }
            if result < 0 { throw engine.exception() }
        }
    }

    /// Snapshot keys before invoking a host callback that may mutate the object.
    public func objForEach(_ object: Val, _ visit: (String, Val) throws -> Void) rethrows {
        guard object.isObjRef, let ref = ref(object) else { return }
        let fields: [(String, Val)]? = try? engine.scoped {
            var names: UnsafeMutablePointer<JSPropertyEnum>?
            var count: UInt32 = 0
            guard rjs_keys(js, ref.value, &names, &count) >= 0 else { throw engine.exception() }
            defer { JS_FreePropertyEnum(js, names, count) }
            var result: [(String, Val)] = []
            guard let names else { return result }
            for i in 0..<min(Int(clamping: count), 65_536) {
                let atom = names[i].atom
                var length = 0
                guard let bytes = JS_AtomToCStringLen(js, &length, atom) else { engine.clearException(); continue }
                let name = Engine.decodeString(UnsafeRawBufferPointer(start: bytes, count: length))
                JS_FreeCString(js, bytes)
                let value = JS_GetProperty(js, ref.value, atom)
                if JS_IsException(value) { engine.clearException(); continue }
                result.append((name, engine.own(value)))
            }
            return result
        }
        for (key, value) in fields ?? [] { try visit(key, value) }
    }

    public func arrayLen(_ array: Val) -> Int? {
        guard isArray(array), let len = objGetStr(array, "length")?.asU32 else { return nil }
        return Int(clamping: len)
    }
    public func arrayGet(_ array: Val, _ index: Int) -> Val? {
        try? tryArrayGet(array, index)
    }
    func tryArrayGet(_ array: Val, _ index: Int) throws -> Val {
        guard isArray(array), let ref = ref(array), let i = UInt32(exactly: index) else { return .undefined }
        return try engine.scoped { try engine.check(JS_GetPropertyUint32(js, ref.value, i)) }
    }
    public func arrayPush(_ array: Val, _ value: Val) {
        if let index = arrayLen(array) { arraySet(array, index, value) }
    }
    func arraySet(_ array: Val, _ index: Int, _ value: Val) {
        guard isArray(array), let ref = ref(array), let i = UInt32(exactly: index) else { return }
        try? engine.scoped {
            let item = value.copyJS(engine)
            guard !JS_IsException(item) else { throw engine.exception() }
            if JS_DefinePropertyValueUint32(js, ref.value, i, item, Int32(JS_PROP_CONFIGURABLE | JS_PROP_ENUMERABLE | JS_PROP_WRITABLE)) < 0 {
                throw engine.exception()
            }
        }
    }

    public func parseJson(_ source: String, name: String = "<json>") throws -> Val {
        try engine.scoped {
            try source.withCString { try engine.check(JS_ParseJSON(js, $0, source.utf8.count, name)) }
        }
    }

    public var global: Val { safe(JS_GetGlobalObject(js)) }
    public func setGlobal(_ name: String, _ value: Val) { objSetStr(global, name, value) }
    public func getGlobal(_ name: String) -> Val? { objGetStr(global, name) }
}
