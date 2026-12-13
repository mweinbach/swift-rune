import RuneRef

private typealias Limits = PreviewLimits
private let cssType = "text/css; charset=utf-8"
private let htmlType = "text/html; charset=utf-8"
private let jsType = "text/javascript; charset=utf-8"

/// Build a complete, deterministic preview without touching the filesystem.
/// CSS and the loader are content-addressed like every other shared resource.
public func buildBundle(_ input: PreviewBuildInput) throws -> RenderedBundle {
    try requirePreview((1...Limits.maxViewports).contains(input.viewports.count),
                       "preview bundle requires 1...\(Limits.maxViewports) viewports")
    try requirePreview(input.handoff.count <= Limits.maxViewports, "handoff length exceeds maximum \(Limits.maxViewports)")
    try requirePreview(input.notes.count <= Limits.maxNotes, "notes length exceeds maximum \(Limits.maxNotes)")
    try requirePreview(input.actions.count <= Limits.maxActions, "action script length exceeds maximum \(Limits.maxActions)")
    let sorted = input.viewports.sorted { $0.widthPx < $1.widthPx }
    let widths = sorted.map(\.widthPx)
    for (a, b) in zip(widths, widths.dropFirst()) {
        try requirePreview(a != b, "duplicate viewport width \(a)px")
    }
    let security = canonicalSecurityPolicy(hasInteractive: input.interactive != nil)
    var pool = AssetPool()
    let css = renderChromeCSS(viewportCount: sorted.count, theme: input.scenario.theme)
    let chrome = try pool.insert(.chromeCSS, "preview-chrome", "css", cssType, Array(css.utf8))
    var viewports: [ViewportAssets] = []
    var stats: [ViewportDiffStats] = []
    var identical = 0
    var changed = 0
    for vp in sorted {
        let (assets, diff) = try pool.viewport(vp, story: input.scenario.story, frameCSP: security.frameCSP)
        if assets.baselineHTML != nil {
            if diff.htmlIdentical && diff.cssIdentical { identical += 1 } else { changed += 1 }
        }
        viewports.append(assets)
        stats.append(diff)
    }
    for (role, file) in input.extraAssets {
        let (stem, ext) = splitAssetName(file.name, defaultStem: "asset", defaultExt: "bin")
        try checkSVG(file, ext: ext)
        _ = try pool.insert(role, stem, ext, file.mediaType, file.bytes)
    }
    let interactive = try input.interactive.map { try pool.interactiveTree($0) }
    let assets = pool.entries.sorted { $0.path < $1.path }
    let staticBytes = assets.lazy.filter { !$0.role.isOnDemandInteractive }.reduce(UInt64(0)) { $0 + $1.bytes }
    let hasBaseline = identical + changed > 0
    let handoff = input.handoff.isEmpty ? widths.map {
        HandoffMeasurement(viewportWidthPx: $0, fontPackID: input.scenario.fontPackID,
                           note: "Unmeasured in offline static export; measure aligned element displacement alongside browser CLS for this story, viewport, and font pack.")
    } : input.handoff
    let capabilities = CapabilitiesSpec(
        staticNoJS: true, baselineComparison: hasBaseline, interactiveAvailable: interactive != nil,
        requiresNetwork: false, requiresCredentials: false,
        requiresJSPI: interactive?.requiresJSPI ?? false, requiresWebGPU: interactive?.requiresWebGPU ?? false,
        supportsWebGL2: interactive?.supportsWebGL2 ?? false, multiWindow: false,
        jspiMinBrowsers: Limits.jspiMinBrowsers
    )
    let diff = BundleDiffSummary(
        hasBaseline: hasBaseline, identicalViewports: identical, changedViewports: changed,
        reusedAssetCount: pool.reusedCount, reusedAssetBytes: pool.reusedBytes, staticTransferBytes: staticBytes,
        interactiveTransferBytes: interactive?.totalBytes ?? 0, viewports: stats
    )
    let manifest = PreviewManifest(
        format: Limits.formatID, schemaVersion: Limits.schemaVersion, scenario: input.scenario, viewportWidths: widths,
        viewports: viewports, actions: input.actions, diff: diff, handoff: handoff, capabilities: capabilities,
        interactive: interactive, security: security, chromeCSS: chrome, assets: assets, notes: input.notes
    )
    return try RenderedBundle(manifest: manifest, manifestJSON: manifest.jsonPretty(),
                              indexHTML: renderIndexHTML(manifest), files: pool.files)
}

private func splitAssetName(_ name: String, defaultStem: String, defaultExt: String) -> (String, String) {
    let base = name.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? ""
    if let dot = base.lastIndex(of: "."), dot != base.startIndex, base.index(after: dot) != base.endIndex {
        return (String(base[..<dot]), String(base[base.index(after: dot)...]))
    }
    return (base.isEmpty ? defaultStem : String(base), defaultExt)
}

private func checkSVG(_ file: NamedBytes, ext: String) throws {
    if ext.lowercased() == "svg" || file.mediaType.lowercased().contains("svg") {
        try validateSVGStill(file.bytes)
    }
}

private struct AssetPool {
    // A file loaded under 'nosniff' must keep its extension. Identical .js
    // and .css bytes cannot share the same path.
    private var byDigestAndExtension: [String: String] = [:]
    private var lowerPaths: Set<String> = []
    private var totalBytes: UInt64 = 0
    var entries: [HashedAsset] = []
    var files: [String: [UInt8]] = [:]
    var reusedCount = 0
    var reusedBytes: UInt64 = 0

    mutating func insert(
        _ role: AssetRole, _ slug: String, _ ext: String, _ mediaType: String, _ bytes: [UInt8]
    ) throws -> String {
        let length = UInt64(bytes.count)
        try requirePreview(length <= Limits.maxSingleAssetBytes, "asset '\(slug)' size \(length) bytes exceeds limit")
        let digest = contentHash(bytes)
        let suffix = sanitizeExt(ext)
        let key = digest + "." + suffix
        if let existing = byDigestAndExtension[key] {
            reusedCount += 1
            reusedBytes += length
            return existing
        }
        let clean = sanitizeSlug(slug)
        var path = hashedAssetRelativePath(digest: digest, slug: clean, ext: suffix)
        var serial = 1
        while lowerPaths.contains(path.lowercased()) {
            let tail = "-\(serial)"
            let alternate = String(clean.prefix(48 - tail.count)) + tail
            path = hashedAssetRelativePath(digest: digest, slug: alternate, ext: suffix)
            serial += 1
        }
        try record(role, path, digest, mediaType, bytes)
        byDigestAndExtension[key] = path
        return path
    }

    private mutating func record(
        _ role: AssetRole, _ path: String, _ digest: String, _ mediaType: String, _ bytes: [UInt8]
    ) throws {
        try requirePreview(isSafeRelativeAssetPath(path), "unsafe relative asset path \(path)")
        try requirePreview(entries.count < Limits.maxAssets, "bundle asset count exceeds maximum \(Limits.maxAssets)")
        try requirePreview(lowerPaths.insert(path.lowercased()).inserted, "duplicate or case-colliding interactive asset path \(path)")
        let length = UInt64(bytes.count)
        try requirePreview(length <= Limits.maxSingleAssetBytes, "asset \(path) size \(length) bytes exceeds limit")
        try requirePreview(length <= Limits.maxTotalBundleBytes - totalBytes, "bundle total size exceeds limit")
        totalBytes += length
        entries.append(HashedAsset(path: path, blake3: digest, bytes: length, mediaType: mediaType, role: role))
        files[path] = bytes
    }

    private mutating func still(_ file: NamedBytes?, width: UInt32) throws -> String? {
        guard let file else { return nil }
        let (stem, ext) = splitAssetName(file.name, defaultStem: "still", defaultExt: "png")
        try checkSVG(file, ext: ext)
        return try insert(.stillImage, "\(stem)-w\(width)", ext, file.mediaType, file.bytes)
    }

    private mutating func frame(
        _ raw: String, css: String, nodes: Int?, width: UInt32, baseline: Bool, story: String, frameCSP: String
    ) throws -> (body: String, htmlPath: String, cssPath: String, count: Int) {
        try requirePreview(raw.utf8.count <= Limits.maxSingleAssetBytes && css.utf8.count <= Limits.maxSingleAssetBytes,
                           "viewport \(width) exceeds single-asset limit")
        let body = sanitizeHTMLFragment(raw)
        let cssPath = try insert(baseline ? .baselineCSS : .headCSS, "style-w\(width)", "css", cssType, Array(css.utf8))
        let frame = renderSnapshotFrameHTML(story: story, widthPx: width, cssText: css, bodyHTML: body, frameCSP: frameCSP)
        let htmlPath = try insert(baseline ? .baselineHTML : .headHTML, "frame-w\(width)", "html", htmlType, Array(frame.utf8))
        return (body, htmlPath, cssPath, nodes ?? countHTMLElements(body))
    }

    mutating func viewport(
        _ vp: ViewportInput, story: String, frameCSP: String
    ) throws -> (ViewportAssets, ViewportDiffStats) {
        try requirePreview(vp.widthPx > 0 && vp.heightPx > 0, "viewport width and height must be greater than 0")
        let head = try frame(vp.headHTML, css: vp.headCSS, nodes: vp.headNodes, width: vp.widthPx,
                             baseline: false, story: story, frameCSP: frameCSP)
        let headStill = try still(vp.headStill, width: vp.widthPx)
        let base = try vp.baselineHTML.map {
            try frame($0, css: vp.baselineCSS ?? "", nodes: vp.baselineNodes, width: vp.widthPx,
                      baseline: true, story: story, frameCSP: frameCSP)
        }
        let baselineStill = try still(vp.baselineStill, width: vp.widthPx)
        let stats = computeViewportDiff(ViewportDiffInput(
            widthPx: vp.widthPx, headHTML: head.body, headCSS: vp.headCSS, headNodes: head.count,
            baselineHTML: base?.body, baselineCSS: base == nil ? nil : (vp.baselineCSS ?? ""), baselineNodes: base?.count
        ))
        return (ViewportAssets(
            widthPx: vp.widthPx, heightPx: vp.heightPx, headHTML: head.htmlPath, headCSS: head.cssPath,
            headStill: headStill, baselineHTML: base?.htmlPath, baselineCSS: base?.cssPath, baselineStill: baselineStill,
            headNodes: head.count, baselineNodes: base?.count, omittedInputNodes: vp.omittedInputNodes,
            omittedSecureNodes: vp.omittedSecureNodes
        ), stats)
    }

    /// Hash the complete, ordered relative tree. Preserving nested paths
    /// under one digest keeps sibling imports and generated snippets valid.
    mutating func interactiveTree(_ live: InteractiveInput) throws -> InteractiveSpec {
        let loader = try insert(.interactiveLoader, "preview-loader", "js", jsType, Array(renderInteractiveLoaderJS().utf8))
        try requirePreview(live.supportFiles.count + 2 <= Limits.maxAssets - entries.count,
                           "bundle asset count exceeds maximum \(Limits.maxAssets)")
        func normalize(_ name: String) throws -> String {
            let relative = name.hasPrefix("./") ? String(name.dropFirst(2)) : name
            try requirePreview(isSafeRelativeSubpath(relative, maxSegments: Limits.maxAssetDepth - 1),
                               "unsafe interactive asset relative path \(name)")
            return relative
        }
        let entry = try normalize(live.entryJS.name)
        let wasm = try normalize(live.wasm.name)
        var tree: [(String, AssetRole, NamedBytes)] = [
            (entry, .interactiveGlue, live.entryJS), (wasm, .interactiveWasm, live.wasm),
        ]
        for file in live.supportFiles {
            let relative = try normalize(file.name)
            try checkSVG(file, ext: splitAssetName(relative, defaultStem: "asset", defaultExt: "").1)
            tree.append((relative, .interactiveSupport, file))
        }
        tree.sort { $0.0 < $1.0 }
        var payload: UInt64 = 0
        var chunks: [[UInt8]] = []
        for (relative, _, file) in tree {
            let size = UInt64(file.bytes.count)
            try requirePreview(size <= Limits.maxSingleAssetBytes, "asset \(relative) size exceeds limit")
            payload += size
            try requirePreview(payload <= Limits.maxTotalBundleBytes - totalBytes, "interactive payload exceeds bundle limit")
            chunks.append(withUnsafeBytes(of: UInt64(relative.utf8.count).littleEndian) { Array($0) })
            chunks.append(Array(relative.utf8))
            chunks.append(withUnsafeBytes(of: size.littleEndian) { Array($0) })
            chunks.append(file.bytes)
        }
        let root = "assets/\(hexPrefix(Blake3.hashHex(chunks: chunks)))-interactive/"
        for (relative, role, file) in tree {
            try record(role, root + relative, contentHash(file.bytes), file.mediaType, file.bytes)
        }
        return InteractiveSpec(
            entryJS: root + entry, wasmAsset: root + wasm, loaderJS: loader, totalBytes: payload,
            requiresJSPI: live.requiresJSPI, requiresWebGPU: live.requiresWebGPU, supportsWebGL2: live.supportsWebGL2,
            oversizedWarning: payload > Limits.recommendedInteractiveWarnBytes, mountID: "rune-interactive-stage"
        )
    }
}
