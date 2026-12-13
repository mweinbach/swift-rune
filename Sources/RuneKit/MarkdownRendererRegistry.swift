import Foundation
import Rune

/// A window can wake when renderers become available and then use changed()
/// to decide whether to rebuild. Register one client per independent window.
public final class RendererClient: @unchecked Sendable {
    private let lock = NSLock()
    private var wake: (@Sendable () -> Void)?
    private var seen: UInt64 = 0
    private let registry: MarkdownRegistry

    public init() {
        registry = MarkdownRegistry.shared
        registry.register(self)
    }

    public func setWaker(_ waker: Waker) {
        setWaker { waker.wake() }
    }

    public func setWaker(_ callback: @escaping @Sendable () -> Void) {
        lock.lock()
        let old = wake
        wake = callback
        lock.unlock()
        withExtendedLifetime(old) {}
    }

    public func changed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let generation = registry.snapshot().generation
        defer { seen = generation }
        return generation != seen
    }

    fileprivate func acknowledge(_ generation: UInt64) { seen = generation }

    fileprivate func notify() {
        lock.lock()
        let callback = wake
        lock.unlock()
        callback?()
    }
}

/// One snapshot supplies both lookup and cache keys for a complete render.
struct MarkdownRegistrySnapshot: Sendable {
    var hooks = MarkdownRenderers()
    var generation: UInt64 = 0
    var diagramGeneration: UInt64 = 0
    var languageGenerations: [String: UInt64] = [:]

    func generation(for language: String?) -> UInt64 {
        guard !languageGenerations.isEmpty, let language else { return 0 }
        return languageGenerations[markdownFenceKey(language)] ?? 0
    }
}

final class MarkdownRegistry: @unchecked Sendable {
    private struct WeakClient {
        weak var client: RendererClient?
    }

    @TaskLocal static var shared = MarkdownRegistry()
    private let lock = NSLock()
    private var clients: [WeakClient] = []
    private var state = MarkdownRegistrySnapshot()
    private var lastID: UInt64 = 0

    func nextID() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        lastID &+= 1
        return lastID
    }

    func register(_ client: RendererClient) {
        lock.lock()
        defer { lock.unlock() }
        client.acknowledge(state.generation)
        clients.removeAll { $0.client == nil }
        clients.append(WeakClient(client: client))
    }

    func snapshot() -> MarkdownRegistrySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    /// Release replaced captures and wake windows outside the registry lock.
    /// Both may inspect or update the registry again.
    @discardableResult
    func change(_ languages: [String], _ edit: (inout MarkdownRenderers) -> Bool) -> Bool {
        lock.lock()
        let previous = state.hooks
        let changed = edit(&state.hooks)
        var clientsToWake: [RendererClient] = []
        if changed {
            state.generation &+= 1
            for language in languages {
                state.languageGenerations[language] = state.generation
                if language == "mermaid" { state.diagramGeneration = state.generation }
            }
            clientsToWake = clients.compactMap(\.client)
        }
        lock.unlock()
        withExtendedLifetime(previous) {}
        for client in clientsToWake { client.notify() }
        return changed
    }
}

/// The registry changes only after a successful install, replacement or removal.
public func rendererGeneration() -> UInt64 { MarkdownRegistry.shared.snapshot().generation }

public func installFence(_ language: String, _ renderer: @escaping SharedFenceRenderer) {
    let key = markdownFenceKey(language)
    MarkdownRegistry.shared.change([key]) { $0.fences[key] = renderer; return true }
}

@discardableResult
public func uninstallFence(_ language: String) -> Bool {
    let key = markdownFenceKey(language)
    return MarkdownRegistry.shared.change([key]) { $0.fences.removeValue(forKey: key) != nil }
}

public func installFencePlaceholder(_ language: String, _ renderer: @escaping SharedFenceRenderer) {
    let key = markdownFenceKey(language)
    MarkdownRegistry.shared.change([key]) { $0.placeholders[key] = renderer; return true }
}

@discardableResult
public func uninstallFencePlaceholder(_ language: String) -> Bool {
    let key = markdownFenceKey(language)
    return MarkdownRegistry.shared.change([key]) { $0.placeholders.removeValue(forKey: key) != nil }
}

public func installDiagramRenderer(_ renderer: @escaping SharedFenceRenderer) {
    MarkdownRegistry.shared.change(["mermaid"]) { $0.diagram = renderer; return true }
}

@discardableResult
public func uninstallDiagramRenderer() -> Bool {
    MarkdownRegistry.shared.change(["mermaid"]) {
        guard $0.diagram != nil else { return false }
        $0.diagram = nil
        return true
    }
}

public func installMathRenderer(_ renderer: @escaping SharedFenceRenderer) {
    MarkdownRegistry.shared.change(["math", "latex"]) { $0.math = renderer; return true }
}

@discardableResult
public func uninstallMathRenderer() -> Bool {
    MarkdownRegistry.shared.change(["math", "latex"]) {
        guard $0.math != nil else { return false }
        $0.math = nil
        return true
    }
}

public func installInlineMathRenderer(_ renderer: @escaping SharedInlineMathRenderer) {
    MarkdownRegistry.shared.change([]) { $0.inlineMath = renderer; return true }
}

@discardableResult
public func uninstallInlineMathRenderer() -> Bool {
    MarkdownRegistry.shared.change([]) {
        guard $0.inlineMath != nil else { return false }
        $0.inlineMath = nil
        return true
    }
}

public func hasFenceRenderer(_ language: String) -> Bool {
    MarkdownRegistry.shared.snapshot().hooks.fences[markdownFenceKey(language)] != nil
}

public func hasDiagramRenderer() -> Bool {
    MarkdownRegistry.shared.snapshot().hooks.diagramRenderer != nil
}

public func hasMathRenderer() -> Bool {
    let hooks = MarkdownRegistry.shared.snapshot().hooks
    return hooks.math != nil || hooks.fences["math"] != nil || hooks.fences["latex"] != nil
}

public func hasInlineMathRenderer() -> Bool {
    MarkdownRegistry.shared.snapshot().hooks.inlineMath != nil
}
