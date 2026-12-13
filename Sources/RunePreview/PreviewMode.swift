/// Why a preview retained the recorded static comparison.
public enum FallbackReason: String, Sendable, Equatable, Error, CustomStringConvertible {
    case noInteractiveBundle = "no-interactive-bundle"
    case javaScriptDisabled = "javascript-disabled"
    case fileOriginBlocked = "file-origin-blocked"
    case noWebAssembly = "no-webassembly"
    case missingJSPI = "missing-jspi"
    case missingGraphicsBackend = "missing-graphics-backend"
    case loadFailed = "load-failed"

    public var description: String {
        switch self {
        case .noInteractiveBundle:
            "Static-only preview bundle; no interactive story WASM artifact is attached."
        case .javaScriptDisabled:
            "JavaScript is disabled; showing the static before/after comparison and recorded action trace."
        case .fileOriginBlocked:
            "Browser file:// origins block ES module and WASM fetches; serve this folder over local HTTP to try interactive mode."
        case .noWebAssembly:
            "WebAssembly is unavailable in this browser; retaining the static comparison and recorded action trace."
        case .missingJSPI:
            "This story build declares JSPI (WebAssembly.Suspending / WebAssembly.promising; \(PreviewLimits.jspiMinBrowsers)). Retaining the static before/after comparison and recorded action trace."
        case .missingGraphicsBackend:
            "Neither WebGPU nor a declared WebGL2 fallback is available in this browser; retaining the static comparison."
        case .loadFailed:
            "Interactive story failed to load; restored the static before/after comparison and recorded action trace."
        }
    }
}

public enum PreviewMode: Sendable, Equatable {
    case staticComparison(hasBaseline: Bool)
    case interactiveReady(entryAsset: String, totalBytes: UInt64, requiresJSPI: Bool)
    case staticFallback(reason: FallbackReason)
    case interactiveLoading(entryAsset: String)
    case interactiveActive(entryAsset: String, handoffMs: UInt32?)
}

public enum PreviewEvent: Sendable, Equatable {
    case probeCapabilities(BrowserCapabilities)
    case requestInteractive
    case interactiveLoaded(handoffMs: UInt32?)
    case interactiveFailed
    case returnToStatic
}

public enum PreviewEffect: Sendable, Equatable {
    case renderStatic
    case showFallbackBanner(FallbackReason)
    case fetchInteractiveEntry(String)
    case mountInteractiveCanvas
    case disposeInteractiveCanvas
}

public func checkInteractiveCapabilities(_ spec: InteractiveSpec, _ caps: BrowserCapabilities) -> FallbackReason? {
    if !caps.javascriptEnabled { return .javaScriptDisabled }
    if caps.isFileOrigin { return .fileOriginBlocked }
    if !caps.webassembly { return .noWebAssembly }
    if spec.requiresJSPI && !caps.jspi { return .missingJSPI }
    let graphics = caps.webgpu || (caps.webgl2 && (!spec.requiresWebGPU || spec.supportsWebGL2))
    return graphics ? nil : .missingGraphicsBackend
}

/// Probing an eligible browser never emits a fetch. Only an explicit request
/// while ready starts loading the story and its WASM artifact.
public func stepPreviewMode(
    _ state: inout PreviewMode, spec: InteractiveSpec?, hasBaseline: Bool, event: PreviewEvent
) -> [PreviewEffect] {
    func ready(_ spec: InteractiveSpec) -> PreviewMode {
        .interactiveReady(entryAsset: spec.entryJS, totalBytes: spec.totalBytes, requiresJSPI: spec.requiresJSPI)
    }
    switch event {
    case .probeCapabilities(let caps):
        if !caps.javascriptEnabled {
            state = .staticFallback(reason: .javaScriptDisabled)
            return [.renderStatic, .showFallbackBanner(.javaScriptDisabled)]
        }
        guard let spec else {
            state = .staticComparison(hasBaseline: hasBaseline)
            return [.renderStatic]
        }
        if let reason = checkInteractiveCapabilities(spec, caps) {
            state = .staticFallback(reason: reason)
            return [.renderStatic, .showFallbackBanner(reason)]
        }
        state = ready(spec)
        return [.renderStatic]
    case .requestInteractive:
        switch state {
        case .interactiveReady(let entry, _, _):
            state = .interactiveLoading(entryAsset: entry)
            return [.fetchInteractiveEntry(entry)]
        case .staticComparison where spec == nil:
            state = .staticFallback(reason: .noInteractiveBundle)
            return [.showFallbackBanner(.noInteractiveBundle)]
        case .staticFallback(let reason): return [.showFallbackBanner(reason)]
        default: return []
        }
    case .interactiveLoaded(let handoff):
        guard case .interactiveLoading(let entry) = state else { return [] }
        state = .interactiveActive(entryAsset: entry, handoffMs: handoff)
        return [.mountInteractiveCanvas]
    case .interactiveFailed:
        var effects: [PreviewEffect] = []
        switch state {
        case .interactiveLoading: break
        case .interactiveActive: effects.append(.disposeInteractiveCanvas)
        default: return []
        }
        state = .staticFallback(reason: .loadFailed)
        return effects + [.renderStatic, .showFallbackBanner(.loadFailed)]
    case .returnToStatic:
        switch state {
        case .interactiveLoading, .interactiveActive:
            state = spec.map(ready) ?? .staticComparison(hasBaseline: hasBaseline)
            return [.disposeInteractiveCanvas, .renderStatic]
        default: return []
        }
    }
}
