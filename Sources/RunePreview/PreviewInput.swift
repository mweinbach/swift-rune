/// Support files may have nested, relative names. A single tree hash keeps
/// the layout required by the generated ES module imports intact.
public struct NamedBytes: Sendable, Equatable {
    public var name: String
    public var mediaType: String
    public var bytes: [UInt8]

    public init(
        name: String,
        mediaType: String,
        bytes: [UInt8]
    ) {
        self.name = name
        self.mediaType = mediaType
        self.bytes = bytes
    }
}

public struct ViewportInput: Sendable, Equatable {
    public var widthPx: UInt32
    public var heightPx: UInt32
    public var headHTML: String
    public var headCSS: String
    public var headNodes: Int?
    public var headStill: NamedBytes?
    public var baselineHTML: String?
    public var baselineCSS: String?
    public var baselineNodes: Int?
    public var baselineStill: NamedBytes?
    public var omittedInputNodes: Int
    public var omittedSecureNodes: Int

    public init(
        widthPx: UInt32,
        heightPx: UInt32,
        headHTML: String,
        headCSS: String,
        headNodes: Int? = nil,
        headStill: NamedBytes? = nil,
        baselineHTML: String? = nil,
        baselineCSS: String? = nil,
        baselineNodes: Int? = nil,
        baselineStill: NamedBytes? = nil,
        omittedInputNodes: Int = 0,
        omittedSecureNodes: Int = 0
    ) {
        self.widthPx = widthPx
        self.heightPx = heightPx
        self.headHTML = headHTML
        self.headCSS = headCSS
        self.headNodes = headNodes
        self.headStill = headStill
        self.baselineHTML = baselineHTML
        self.baselineCSS = baselineCSS
        self.baselineNodes = baselineNodes
        self.baselineStill = baselineStill
        self.omittedInputNodes = omittedInputNodes
        self.omittedSecureNodes = omittedSecureNodes
    }
}

public struct InteractiveInput: Sendable, Equatable {
    public var entryJS: NamedBytes
    public var wasm: NamedBytes
    public var supportFiles: [NamedBytes]
    public var requiresJSPI: Bool
    public var requiresWebGPU: Bool
    public var supportsWebGL2: Bool

    public init(
        entryJS: NamedBytes,
        wasm: NamedBytes,
        supportFiles: [NamedBytes] = [],
        requiresJSPI: Bool,
        requiresWebGPU: Bool,
        supportsWebGL2: Bool
    ) {
        self.entryJS = entryJS
        self.wasm = wasm
        self.supportFiles = supportFiles
        self.requiresJSPI = requiresJSPI
        self.requiresWebGPU = requiresWebGPU
        self.supportsWebGL2 = supportsWebGL2
    }
}

public struct PreviewBuildInput: Sendable {
    public var scenario: ScenarioMetadata
    public var viewports: [ViewportInput]
    public var actions: [ActionStep]
    public var handoff: [HandoffMeasurement]
    public var extraAssets: [(AssetRole, NamedBytes)]
    public var interactive: InteractiveInput?
    public var notes: [String]

    public init(
        scenario: ScenarioMetadata,
        viewports: [ViewportInput],
        actions: [ActionStep] = [],
        handoff: [HandoffMeasurement] = [],
        extraAssets: [(AssetRole, NamedBytes)] = [],
        interactive: InteractiveInput? = nil,
        notes: [String] = []
    ) {
        self.scenario = scenario
        self.viewports = viewports
        self.actions = actions
        self.handoff = handoff
        self.extraAssets = extraAssets
        self.interactive = interactive
        self.notes = notes
    }
}

public struct RenderedBundle: Sendable, Equatable {
    public var manifest: PreviewManifest
    public var manifestJSON: String
    public var indexHTML: String
    public var files: [String: [UInt8]]

    public init(
        manifest: PreviewManifest,
        manifestJSON: String,
        indexHTML: String,
        files: [String: [UInt8]]
    ) {
        self.manifest = manifest
        self.manifestJSON = manifestJSON
        self.indexHTML = indexHTML
        self.files = files
    }
}

public struct ViewportDiffInput: Sendable, Equatable {
    public var widthPx: UInt32
    public var headHTML: String
    public var headCSS: String
    public var headNodes: Int
    public var baselineHTML: String?
    public var baselineCSS: String?
    public var baselineNodes: Int?

    public init(
        widthPx: UInt32,
        headHTML: String,
        headCSS: String,
        headNodes: Int,
        baselineHTML: String? = nil,
        baselineCSS: String? = nil,
        baselineNodes: Int? = nil
    ) {
        self.widthPx = widthPx
        self.headHTML = headHTML
        self.headCSS = headCSS
        self.headNodes = headNodes
        self.baselineHTML = baselineHTML
        self.baselineCSS = baselineCSS
        self.baselineNodes = baselineNodes
    }
}

public struct BrowserCapabilities: Sendable, Equatable {
    public var javascriptEnabled: Bool
    public var isFileOrigin: Bool
    public var webassembly: Bool
    public var jspi: Bool
    public var webgpu: Bool
    public var webgl2: Bool

    public init(
        javascriptEnabled: Bool,
        isFileOrigin: Bool,
        webassembly: Bool,
        jspi: Bool,
        webgpu: Bool,
        webgl2: Bool
    ) {
        self.javascriptEnabled = javascriptEnabled
        self.isFileOrigin = isFileOrigin
        self.webassembly = webassembly
        self.jspi = jspi
        self.webgpu = webgpu
        self.webgl2 = webgl2
    }
}
