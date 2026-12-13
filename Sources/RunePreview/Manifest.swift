/// Version 1 of the shared Rune story preview bundle schema.
public enum PreviewTheme: String, Sendable, Codable {
    case dark, light
}

public enum AssetRole: String, Sendable, Codable, CaseIterable {
    case chromeCSS = "chrome_css"
    case headHTML = "head_html"
    case headCSS = "head_css"
    case baselineHTML = "baseline_html"
    case baselineCSS = "baseline_css"
    case stillImage = "still_image"
    case font
    case interactiveLoader = "interactive_loader"
    case interactiveGlue = "interactive_glue"
    case interactiveWasm = "interactive_wasm"
    case interactiveSupport = "interactive_support"

    public var isOnDemandInteractive: Bool {
        self == .interactiveGlue || self == .interactiveWasm || self == .interactiveSupport
    }
}

public struct Header: Sendable, Equatable, Decodable {
    public var name: String
    public var value: String

    public init(
        name: String,
        value: String
    ) {
        self.name = name
        self.value = value
    }
}

public struct HashedAsset: Sendable, Equatable, Decodable {
    public var path: String
    public var blake3: String
    public var bytes: UInt64
    public var mediaType: String
    public var role: AssetRole

    public init(
        path: String,
        blake3: String,
        bytes: UInt64,
        mediaType: String,
        role: AssetRole
    ) {
        self.path = path
        self.blake3 = blake3
        self.bytes = bytes
        self.mediaType = mediaType
        self.role = role
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case blake3
        case bytes
        case mediaType = "media_type"
        case role
    }
}

public struct GitMetadata: Sendable, Equatable, Decodable {
    public var baselineRev: String?
    public var headRev: String?
    public var baselineRef: String?
    public var headRef: String?

    public init(
        baselineRev: String? = nil,
        headRev: String? = nil,
        baselineRef: String? = nil,
        headRef: String? = nil
    ) {
        self.baselineRev = baselineRev
        self.headRev = headRev
        self.baselineRef = baselineRef
        self.headRef = headRef
    }

    private enum CodingKeys: String, CodingKey {
        case baselineRev = "baseline_rev"
        case headRev = "head_rev"
        case baselineRef = "baseline_ref"
        case headRef = "head_ref"
    }
}

public struct ScenarioMetadata: Sendable, Equatable, Decodable {
    public var story: String
    public var title: String
    public var variant: String?
    public var fixtureID: String
    public var fontPackID: String
    public var seed: UInt64
    public var virtualClock: String
    public var theme: PreviewTheme
    public var scale: Float
    public var heightPx: UInt32
    public var git: GitMetadata

    public init(
        story: String,
        title: String,
        variant: String? = nil,
        fixtureID: String,
        fontPackID: String,
        seed: UInt64,
        virtualClock: String,
        theme: PreviewTheme = .dark,
        scale: Float = 1,
        heightPx: UInt32,
        git: GitMetadata = GitMetadata()
    ) {
        self.story = story
        self.title = title
        self.variant = variant
        self.fixtureID = fixtureID
        self.fontPackID = fontPackID
        self.seed = seed
        self.virtualClock = virtualClock
        self.theme = theme
        self.scale = scale
        self.heightPx = heightPx
        self.git = git
    }

    private enum CodingKeys: String, CodingKey {
        case story
        case title
        case variant
        case fixtureID = "fixture_id"
        case fontPackID = "font_pack_id"
        case seed
        case virtualClock = "virtual_clock"
        case theme
        case scale
        case heightPx = "height_px"
        case git
    }
}

public struct ActionStep: Sendable, Equatable, Decodable {
    public var index: Int
    public var tSecs: Double
    public var kind: String
    public var target: String?
    public var detail: String?

    public init(
        index: Int,
        tSecs: Double,
        kind: String,
        target: String? = nil,
        detail: String? = nil
    ) {
        self.index = index
        self.tSecs = tSecs
        self.kind = kind
        self.target = target
        self.detail = detail
    }

    private enum CodingKeys: String, CodingKey {
        case index
        case tSecs = "t_secs"
        case kind
        case target
        case detail
    }
}

public struct ViewportAssets: Sendable, Equatable, Decodable {
    public var widthPx: UInt32
    public var heightPx: UInt32
    public var headHTML: String
    public var headCSS: String
    public var headStill: String?
    public var baselineHTML: String?
    public var baselineCSS: String?
    public var baselineStill: String?
    public var headNodes: Int
    public var baselineNodes: Int?
    public var omittedInputNodes: Int
    public var omittedSecureNodes: Int

    public init(
        widthPx: UInt32,
        heightPx: UInt32,
        headHTML: String,
        headCSS: String,
        headStill: String? = nil,
        baselineHTML: String? = nil,
        baselineCSS: String? = nil,
        baselineStill: String? = nil,
        headNodes: Int,
        baselineNodes: Int? = nil,
        omittedInputNodes: Int = 0,
        omittedSecureNodes: Int = 0
    ) {
        self.widthPx = widthPx
        self.heightPx = heightPx
        self.headHTML = headHTML
        self.headCSS = headCSS
        self.headStill = headStill
        self.baselineHTML = baselineHTML
        self.baselineCSS = baselineCSS
        self.baselineStill = baselineStill
        self.headNodes = headNodes
        self.baselineNodes = baselineNodes
        self.omittedInputNodes = omittedInputNodes
        self.omittedSecureNodes = omittedSecureNodes
    }

    private enum CodingKeys: String, CodingKey {
        case widthPx = "width_px"
        case heightPx = "height_px"
        case headHTML = "head_html"
        case headCSS = "head_css"
        case headStill = "head_still"
        case baselineHTML = "baseline_html"
        case baselineCSS = "baseline_css"
        case baselineStill = "baseline_still"
        case headNodes = "head_nodes"
        case baselineNodes = "baseline_nodes"
        case omittedInputNodes = "omitted_input_nodes"
        case omittedSecureNodes = "omitted_secure_nodes"
    }
}

public struct ViewportDiffStats: Sendable, Equatable, Decodable {
    public var widthPx: UInt32
    public var headNodes: Int
    public var baselineNodes: Int
    public var nodeDelta: Int64
    public var headHTMLBytes: UInt64
    public var baselineHTMLBytes: UInt64
    public var htmlByteDelta: Int64
    public var headCSSBytes: UInt64
    public var baselineCSSBytes: UInt64
    public var cssByteDelta: Int64
    public var htmlIdentical: Bool
    public var cssIdentical: Bool
    public var addedLines: Int
    public var removedLines: Int
    public var textAdded: Int
    public var textRemoved: Int
    public var sampleChanges: [String]

    public init(
        widthPx: UInt32,
        headNodes: Int,
        baselineNodes: Int,
        nodeDelta: Int64,
        headHTMLBytes: UInt64,
        baselineHTMLBytes: UInt64,
        htmlByteDelta: Int64,
        headCSSBytes: UInt64,
        baselineCSSBytes: UInt64,
        cssByteDelta: Int64,
        htmlIdentical: Bool,
        cssIdentical: Bool,
        addedLines: Int,
        removedLines: Int,
        textAdded: Int,
        textRemoved: Int,
        sampleChanges: [String]
    ) {
        self.widthPx = widthPx
        self.headNodes = headNodes
        self.baselineNodes = baselineNodes
        self.nodeDelta = nodeDelta
        self.headHTMLBytes = headHTMLBytes
        self.baselineHTMLBytes = baselineHTMLBytes
        self.htmlByteDelta = htmlByteDelta
        self.headCSSBytes = headCSSBytes
        self.baselineCSSBytes = baselineCSSBytes
        self.cssByteDelta = cssByteDelta
        self.htmlIdentical = htmlIdentical
        self.cssIdentical = cssIdentical
        self.addedLines = addedLines
        self.removedLines = removedLines
        self.textAdded = textAdded
        self.textRemoved = textRemoved
        self.sampleChanges = sampleChanges
    }

    private enum CodingKeys: String, CodingKey {
        case widthPx = "width_px"
        case headNodes = "head_nodes"
        case baselineNodes = "baseline_nodes"
        case nodeDelta = "node_delta"
        case headHTMLBytes = "head_html_bytes"
        case baselineHTMLBytes = "baseline_html_bytes"
        case htmlByteDelta = "html_byte_delta"
        case headCSSBytes = "head_css_bytes"
        case baselineCSSBytes = "baseline_css_bytes"
        case cssByteDelta = "css_byte_delta"
        case htmlIdentical = "html_identical"
        case cssIdentical = "css_identical"
        case addedLines = "added_lines"
        case removedLines = "removed_lines"
        case textAdded = "text_added"
        case textRemoved = "text_removed"
        case sampleChanges = "sample_changes"
    }
}

public struct BundleDiffSummary: Sendable, Equatable, Decodable {
    public var hasBaseline: Bool
    public var identicalViewports: Int
    public var changedViewports: Int
    public var reusedAssetCount: Int
    public var reusedAssetBytes: UInt64
    public var staticTransferBytes: UInt64
    public var interactiveTransferBytes: UInt64
    public var viewports: [ViewportDiffStats]

    public init(
        hasBaseline: Bool,
        identicalViewports: Int,
        changedViewports: Int,
        reusedAssetCount: Int,
        reusedAssetBytes: UInt64,
        staticTransferBytes: UInt64,
        interactiveTransferBytes: UInt64,
        viewports: [ViewportDiffStats]
    ) {
        self.hasBaseline = hasBaseline
        self.identicalViewports = identicalViewports
        self.changedViewports = changedViewports
        self.reusedAssetCount = reusedAssetCount
        self.reusedAssetBytes = reusedAssetBytes
        self.staticTransferBytes = staticTransferBytes
        self.interactiveTransferBytes = interactiveTransferBytes
        self.viewports = viewports
    }

    private enum CodingKeys: String, CodingKey {
        case hasBaseline = "has_baseline"
        case identicalViewports = "identical_viewports"
        case changedViewports = "changed_viewports"
        case reusedAssetCount = "reused_asset_count"
        case reusedAssetBytes = "reused_asset_bytes"
        case staticTransferBytes = "static_transfer_bytes"
        case interactiveTransferBytes = "interactive_transfer_bytes"
        case viewports
    }
}

public struct HandoffMeasurement: Sendable, Equatable, Decodable {
    public var viewportWidthPx: UInt32
    public var fontPackID: String
    public var visualDisplacementPx: Double?
    public var browserCLS: Double?
    public var firstPresentMs: Double?
    public var note: String

    public init(
        viewportWidthPx: UInt32,
        fontPackID: String,
        visualDisplacementPx: Double? = nil,
        browserCLS: Double? = nil,
        firstPresentMs: Double? = nil,
        note: String
    ) {
        self.viewportWidthPx = viewportWidthPx
        self.fontPackID = fontPackID
        self.visualDisplacementPx = visualDisplacementPx
        self.browserCLS = browserCLS
        self.firstPresentMs = firstPresentMs
        self.note = note
    }

    private enum CodingKeys: String, CodingKey {
        case viewportWidthPx = "viewport_width_px"
        case fontPackID = "font_pack_id"
        case visualDisplacementPx = "visual_displacement_px"
        case browserCLS = "browser_cls"
        case firstPresentMs = "first_present_ms"
        case note
    }
}

public struct CapabilitiesSpec: Sendable, Equatable, Decodable {
    public var staticNoJS: Bool
    public var baselineComparison: Bool
    public var interactiveAvailable: Bool
    public var requiresNetwork: Bool
    public var requiresCredentials: Bool
    public var requiresJSPI: Bool
    public var requiresWebGPU: Bool
    public var supportsWebGL2: Bool
    public var multiWindow: Bool
    public var jspiMinBrowsers: String

    public init(
        staticNoJS: Bool,
        baselineComparison: Bool,
        interactiveAvailable: Bool,
        requiresNetwork: Bool,
        requiresCredentials: Bool,
        requiresJSPI: Bool,
        requiresWebGPU: Bool,
        supportsWebGL2: Bool,
        multiWindow: Bool,
        jspiMinBrowsers: String
    ) {
        self.staticNoJS = staticNoJS
        self.baselineComparison = baselineComparison
        self.interactiveAvailable = interactiveAvailable
        self.requiresNetwork = requiresNetwork
        self.requiresCredentials = requiresCredentials
        self.requiresJSPI = requiresJSPI
        self.requiresWebGPU = requiresWebGPU
        self.supportsWebGL2 = supportsWebGL2
        self.multiWindow = multiWindow
        self.jspiMinBrowsers = jspiMinBrowsers
    }

    private enum CodingKeys: String, CodingKey {
        case staticNoJS = "static_no_js"
        case baselineComparison = "baseline_comparison"
        case interactiveAvailable = "interactive_available"
        case requiresNetwork = "requires_network"
        case requiresCredentials = "requires_credentials"
        case requiresJSPI = "requires_jspi"
        case requiresWebGPU = "requires_webgpu"
        case supportsWebGL2 = "supports_webgl2"
        case multiWindow = "multi_window"
        case jspiMinBrowsers = "jspi_min_browsers"
    }
}

public struct InteractiveSpec: Sendable, Equatable, Decodable {
    public var entryJS: String
    public var wasmAsset: String
    public var loaderJS: String
    public var totalBytes: UInt64
    public var requiresJSPI: Bool
    public var requiresWebGPU: Bool
    public var supportsWebGL2: Bool
    public var oversizedWarning: Bool
    public var mountID: String

    public init(
        entryJS: String,
        wasmAsset: String,
        loaderJS: String,
        totalBytes: UInt64,
        requiresJSPI: Bool,
        requiresWebGPU: Bool,
        supportsWebGL2: Bool,
        oversizedWarning: Bool,
        mountID: String
    ) {
        self.entryJS = entryJS
        self.wasmAsset = wasmAsset
        self.loaderJS = loaderJS
        self.totalBytes = totalBytes
        self.requiresJSPI = requiresJSPI
        self.requiresWebGPU = requiresWebGPU
        self.supportsWebGL2 = supportsWebGL2
        self.oversizedWarning = oversizedWarning
        self.mountID = mountID
    }

    private enum CodingKeys: String, CodingKey {
        case entryJS = "entry_js"
        case wasmAsset = "wasm_asset"
        case loaderJS = "loader_js"
        case totalBytes = "total_bytes"
        case requiresJSPI = "requires_jspi"
        case requiresWebGPU = "requires_webgpu"
        case supportsWebGL2 = "supports_webgl2"
        case oversizedWarning = "oversized_warning"
        case mountID = "mount_id"
    }
}

public struct SecurityPolicy: Sendable, Equatable, Decodable {
    public var metaCSP: String
    public var frameCSP: String
    public var iframeSandbox: String
    public var referrerPolicy: String
    public var recommendedHeaders: [Header]
    public var originIsolationNote: String

    public init(
        metaCSP: String,
        frameCSP: String,
        iframeSandbox: String,
        referrerPolicy: String,
        recommendedHeaders: [Header],
        originIsolationNote: String
    ) {
        self.metaCSP = metaCSP
        self.frameCSP = frameCSP
        self.iframeSandbox = iframeSandbox
        self.referrerPolicy = referrerPolicy
        self.recommendedHeaders = recommendedHeaders
        self.originIsolationNote = originIsolationNote
    }

    private enum CodingKeys: String, CodingKey {
        case metaCSP = "meta_csp"
        case frameCSP = "frame_csp"
        case iframeSandbox = "iframe_sandbox"
        case referrerPolicy = "referrer_policy"
        case recommendedHeaders = "recommended_headers"
        case originIsolationNote = "origin_isolation_note"
    }
}

public struct PreviewManifest: Sendable, Equatable, Decodable {
    public var format: String
    public var schemaVersion: UInt32
    public var scenario: ScenarioMetadata
    public var viewportWidths: [UInt32]
    public var viewports: [ViewportAssets]
    public var actions: [ActionStep]
    public var diff: BundleDiffSummary
    public var handoff: [HandoffMeasurement]
    public var capabilities: CapabilitiesSpec
    public var interactive: InteractiveSpec?
    public var security: SecurityPolicy
    public var chromeCSS: String
    public var assets: [HashedAsset]
    public var notes: [String]

    public init(
        format: String,
        schemaVersion: UInt32,
        scenario: ScenarioMetadata,
        viewportWidths: [UInt32],
        viewports: [ViewportAssets],
        actions: [ActionStep],
        diff: BundleDiffSummary,
        handoff: [HandoffMeasurement],
        capabilities: CapabilitiesSpec,
        interactive: InteractiveSpec? = nil,
        security: SecurityPolicy,
        chromeCSS: String,
        assets: [HashedAsset],
        notes: [String]
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.scenario = scenario
        self.viewportWidths = viewportWidths
        self.viewports = viewports
        self.actions = actions
        self.diff = diff
        self.handoff = handoff
        self.capabilities = capabilities
        self.interactive = interactive
        self.security = security
        self.chromeCSS = chromeCSS
        self.assets = assets
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case format
        case schemaVersion = "schema_version"
        case scenario
        case viewportWidths = "viewport_widths"
        case viewports
        case actions
        case diff
        case handoff
        case capabilities
        case interactive
        case security
        case chromeCSS = "chrome_css"
        case assets
        case notes
    }
}
