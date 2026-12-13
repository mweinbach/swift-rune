// rune-psychoscript/src/handle.rs
public struct ValHandle: Sendable {
    let vm: UInt64
    public let root: UInt64?
}

public struct FnHandle {
    let vm: UInt64
    public let root: UInt64
}

extension HostCtx {
    public func pinVal(_ value: Val) -> ValHandle {
        guard value.belongs(to: engine), !isFatal else {
            return ValHandle(vm: vmId, root: nil)
        }
        let id = nextRoot
        nextRoot &+= 1
        roots[id] = value
        return ValHandle(vm: vmId, root: id)
    }
    public func pinFn(_ value: Val) -> FnHandle? {
        guard isFn(value), let id = pinVal(value).root else { return nil }
        return FnHandle(vm: vmId, root: id)
    }
    public func getVal(_ handle: ValHandle) -> Val {
        guard handle.vm == vmId else { return .undefined }
        return handle.root.flatMap { roots[$0] } ?? .undefined
    }
    public func getFn(_ handle: FnHandle) -> Val {
        handle.vm == vmId ? roots[handle.root] ?? .undefined : .undefined
    }
    public func unpinVal(_ handle: ValHandle) {
        if handle.vm == vmId, let key = handle.root { roots[key] = nil }
    }
    public func unpinFn(_ handle: FnHandle) {
        if handle.vm == vmId { roots[handle.root] = nil }
    }
}

/// Pinned handles are scoped to the VM that produced them. A hot reload
/// invalidates them even when the new script reuses the same slot numbers.
public final class JsVal {
    private weak let owner: HostCtx?
    public let handle: ValHandle
    public var vmId: UInt64 { handle.vm }
    private init(_ ctx: HostCtx, _ pinned: ValHandle) {
        owner = ctx
        handle = pinned
    }
    deinit { owner?.unpinVal(handle) }
    public static func pin(_ ctx: HostCtx, _ value: Val) -> JsVal? {
        let handle = ctx.pinVal(value)
        return handle.root == nil ? nil : JsVal(ctx, handle)
    }
    public func val(_ ctx: HostCtx) -> Val { ctx.getVal(handle) }
}

public final class JsFn {
    private weak let owner: HostCtx?
    public let handle: FnHandle
    public var vmId: UInt64 { handle.vm }
    private init(_ ctx: HostCtx, _ handle: FnHandle) {
        owner = ctx
        self.handle = handle
    }
    deinit { owner?.unpinFn(handle) }
    public static func pin(_ ctx: HostCtx, _ value: Val) -> JsFn? {
        ctx.pinFn(value).map { JsFn(ctx, $0) }
    }
    public func val(_ ctx: HostCtx) -> Val { ctx.getFn(handle) }
}

public final class JsObj {
    private let value: JsVal
    public var vmId: UInt64 { value.vmId }
    public var handle: ValHandle { value.handle }
    private init(_ value: JsVal) { self.value = value }
    public static func pin(_ ctx: HostCtx, _ value: Val) -> JsObj? {
        guard value.isObjRef, let pinned = JsVal.pin(ctx, value) else { return nil }
        return JsObj(pinned)
    }
    public func val(_ ctx: HostCtx) -> Val { value.val(ctx) }
    public func get(_ ctx: HostCtx, _ name: String) -> Val? { ctx.objGetStr(val(ctx), name) }
    public func set(_ ctx: HostCtx, _ name: String, _ value: Val) { ctx.objSetStr(val(ctx), name, value) }
    public func getFn(_ ctx: HostCtx, _ name: String) -> JsFn? { get(ctx, name).flatMap { JsFn.pin(ctx, $0) } }
    public func getStr(_ ctx: HostCtx, _ name: String) -> String? { get(ctx, name).flatMap(ctx.asStr) }
    public func getF64(_ ctx: HostCtx, _ name: String) -> Double? { get(ctx, name)?.asF64 }
    public func getBool(_ ctx: HostCtx, _ name: String) -> Bool? { get(ctx, name)?.asBool }
}
