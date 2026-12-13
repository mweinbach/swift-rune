import Foundation

public func canonicalSecurityPolicy(hasInteractive: Bool) -> SecurityPolicy {
    let frame = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'"
    let page = hasInteractive
        ? "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' blob: data:; font-src 'self'; frame-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'"
        : "default-src 'none'; style-src 'self'; img-src 'self'; font-src 'self'; frame-src 'self'; base-uri 'none'; form-action 'none'"
    return SecurityPolicy(
        metaCSP: page, frameCSP: frame, iframeSandbox: "", referrerPolicy: "no-referrer",
        recommendedHeaders: [
            Header(name: "Content-Security-Policy (index.html)", value: page + "; frame-ancestors 'none'"),
            Header(name: "Content-Security-Policy (assets/*-frame-*.html)", value: frame + "; frame-ancestors 'self'"),
            Header(name: "Referrer-Policy", value: "no-referrer"),
            Header(name: "X-Content-Type-Options", value: "nosniff"),
            Header(name: "Cross-Origin-Opener-Policy", value: "same-origin"),
            Header(name: "Cross-Origin-Resource-Policy", value: "same-origin"),
            Header(name: "Permissions-Policy", value: "camera=(), microphone=(), geolocation=()"),
            Header(name: "Cache-Control (assets/*)", value: "public, max-age=31536000, immutable"),
            Header(name: "Cache-Control (index.html, manifest.json)", value: "no-cache"),
        ],
        originIsolationNote: "Host shared PR preview bundles on a dedicated sandbox origin separate from application cookies, storage, and API credentials. Static snapshots render exclusively inside opaque sandboxed iframes (sandbox=\"\") with scripts and external network requests blocked. Apply the scoped Content-Security-Policy headers separately: index.html uses frame-ancestors 'none' (and style-src 'self' when static-only), while assets/*-frame-*.html uses style-src 'unsafe-inline' and frame-ancestors 'self' so embedded snapshot frames render their inlined stylesheet."
    )
}

private typealias Limits = PreviewLimits

@inline(__always)
func requirePreview(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    if !condition { throw PreviewError.diagnostic(message()) }
}

private func bounded(_ value: String?, _ field: String, required: Bool = false) throws {
    guard let value else { return }
    try requirePreview(value.utf8.count <= Limits.maxTextFieldBytes, "\(field) exceeds \(Limits.maxTextFieldBytes) bytes")
    try requirePreview(!value.utf8.contains(0), "\(field) must not contain NUL bytes")
    if required {
        try requirePreview(!value.allSatisfy(\.isWhitespace), "\(field) must not be empty")
    }
}

private func requireAsset(_ path: String?, _ field: String, in known: Set<String>) throws {
    guard let path else { return }
    try requirePreview(isSafeRelativeAssetPath(path), "\(field) has unsafe relative asset path \(path)")
    try requirePreview(known.contains(path), "\(field) references missing asset \(path)")
}

extension PreviewManifest {
    /// Validate wire-format limits and cross-references before touching disk
    /// or displaying a preview provided by another build.
    public func validate() throws {
        try requirePreview(format == Limits.formatID, "unsupported preview manifest format \(format)")
        try requirePreview(schemaVersion == Limits.schemaVersion, "unsupported preview manifest schema_version \(schemaVersion)")
        try bounded(scenario.story, "scenario.story", required: true)
        try bounded(scenario.title, "scenario.title", required: true)
        try bounded(scenario.variant, "scenario.variant")
        try bounded(scenario.fixtureID, "scenario.fixture_id", required: true)
        try bounded(scenario.fontPackID, "scenario.font_pack_id", required: true)
        try bounded(scenario.virtualClock, "scenario.virtual_clock", required: true)
        try bounded(scenario.git.baselineRev, "scenario.git.baseline_rev")
        try bounded(scenario.git.headRev, "scenario.git.head_rev")
        try bounded(scenario.git.baselineRef, "scenario.git.baseline_ref")
        try bounded(scenario.git.headRef, "scenario.git.head_ref")
        try requirePreview(scenario.scale > 0 && scenario.scale <= 16, "scenario.scale must be finite and in (0, 16]")
        try requirePreview(scenario.heightPx > 0, "scenario.height_px must be greater than 0")
        try requirePreview((1...Limits.maxViewports).contains(viewports.count), "viewports length must be in 1...\(Limits.maxViewports)")
        try requirePreview(viewportWidths.count == viewports.count, "viewport_widths length must match viewports length")
        try requirePreview(actions.count <= Limits.maxActions, "actions length exceeds maximum \(Limits.maxActions)")
        for action in actions {
            try requirePreview(action.index >= 0, "action index must not be negative")
            try requirePreview((0...86_400).contains(action.tSecs), "action \(action.index) has out-of-range timestamp")
            try bounded(action.kind, "action.kind", required: true)
            try bounded(action.target, "action.target")
            try bounded(action.detail, "action.detail")
        }

        let paths = try validateAssets()
        try requireAsset(chromeCSS, "chrome_css", in: paths)
        var previous: UInt32 = 0
        var baselineCount = 0
        for (index, vp) in viewports.enumerated() {
            try requirePreview(vp.widthPx > 0 && vp.heightPx > 0, "viewport \(index) must have non-zero width and height")
            try requirePreview(vp.widthPx > previous, "viewports must be strictly ascending and unique")
            try requirePreview(vp.widthPx == viewportWidths[index], "viewport_widths[\(index)] does not match viewports[\(index)].width_px")
            previous = vp.widthPx
            try requirePreview(vp.headNodes >= 0 && (vp.baselineNodes ?? 0) >= 0 && vp.omittedInputNodes >= 0 &&
                               vp.omittedSecureNodes >= 0, "viewport node counts must not be negative")
            try requireAsset(vp.headHTML, "viewport.head_html", in: paths)
            try requireAsset(vp.headCSS, "viewport.head_css", in: paths)
            try requireAsset(vp.headStill, "viewport.head_still", in: paths)
            try requirePreview((vp.baselineHTML == nil) == (vp.baselineCSS == nil),
                               "viewport \(vp.widthPx) must set both baseline_html and baseline_css together")
            if vp.baselineHTML != nil { baselineCount += 1 }
            try requireAsset(vp.baselineHTML, "viewport.baseline_html", in: paths)
            try requireAsset(vp.baselineCSS, "viewport.baseline_css", in: paths)
            try requireAsset(vp.baselineStill, "viewport.baseline_still", in: paths)
        }
        try validateDiff(baselineCount: baselineCount)
        try validateHandoff()
        try validateInteractive(paths)
        try validateSecurity()
    }

    private func validateAssets() throws -> Set<String> {
        try requirePreview(assets.count <= Limits.maxAssets, "assets length exceeds maximum \(Limits.maxAssets)")
        var paths: Set<String> = []
        var lower: Set<String> = []
        var total: UInt64 = 0
        for asset in assets {
            try requirePreview(isSafeRelativeAssetPath(asset.path), "unsafe relative asset path \(asset.path)")
            try requirePreview(paths.insert(asset.path).inserted, "duplicate asset path \(asset.path)")
            try requirePreview(lower.insert(asset.path.lowercased()).inserted, "case-colliding asset path \(asset.path)")
            try requirePreview(isValidBlake3Hex(asset.blake3), "asset \(asset.path) has invalid blake3 digest")
            try requirePreview(asset.bytes <= Limits.maxSingleAssetBytes, "asset \(asset.path) exceeds single-asset limit")
            total += asset.bytes
            try requirePreview(total <= Limits.maxTotalBundleBytes, "total bundle asset size \(total) exceeds limit")
            try bounded(asset.mediaType, "asset.media_type", required: true)
        }
        return paths
    }

    private func validateDiff(baselineCount: Int) throws {
        try requirePreview(diff.hasBaseline == (baselineCount > 0), "diff.has_baseline must match presence of viewport baselines")
        try requirePreview(diff.identicalViewports >= 0 && diff.identicalViewports <= baselineCount &&
                           diff.changedViewports == baselineCount - diff.identicalViewports,
                           "diff identical+changed must match baseline viewport count")
        try requirePreview(diff.reusedAssetCount >= 0, "diff.reused_asset_count must not be negative")
        try requirePreview(diff.viewports.count == viewports.count, "diff.viewports length must match viewports length")
        for (i, d) in diff.viewports.enumerated() {
            try requirePreview(d.widthPx == viewports[i].widthPx, "diff.viewports[\(i)].width_px does not match viewports[\(i)].width_px")
            try requirePreview([d.headNodes, d.baselineNodes, d.addedLines, d.removedLines, d.textAdded, d.textRemoved]
                .allSatisfy { $0 >= 0 }, "diff counts must not be negative")
            try requirePreview(d.sampleChanges.count <= Limits.maxSampleChanges, "diff.viewports[\(i)].sample_changes length exceeds limit")
            for sample in d.sampleChanges { try bounded(sample, "diff.sample_changes[]") }
        }
    }

    private func validateHandoff() throws {
        try requirePreview(handoff.count <= Limits.maxViewports, "handoff length exceeds maximum \(Limits.maxViewports)")
        for m in handoff {
            try requirePreview(m.viewportWidthPx > 0, "handoff measurement viewport_width_px must be > 0")
            try bounded(m.fontPackID, "handoff.font_pack_id", required: true)
            try bounded(m.note, "handoff.note")
            for (key, value) in [("visual_displacement_px", m.visualDisplacementPx), ("browser_cls", m.browserCLS),
                                 ("first_present_ms", m.firstPresentMs)] {
                if let value { try requirePreview(value.isFinite && value >= 0, "handoff.\(key) must be finite and >= 0") }
            }
        }
        try requirePreview(notes.count <= Limits.maxNotes, "notes length exceeds maximum \(Limits.maxNotes)")
        for note in notes { try bounded(note, "notes[]") }
    }

    private func validateInteractive(_ paths: Set<String>) throws {
        let c = capabilities
        try requirePreview(!c.requiresNetwork, "preview bundles must not require network access")
        try requirePreview(!c.requiresCredentials, "preview bundles must not require live credentials")
        try bounded(c.jspiMinBrowsers, "capabilities.jspi_min_browsers")
        try requirePreview(c.baselineComparison == diff.hasBaseline, "capabilities.baseline_comparison must match diff.has_baseline")
        try requirePreview(c.interactiveAvailable == (interactive != nil), "capabilities.interactive_available must match presence of interactive spec")
        guard let live = interactive else {
            try requirePreview(!c.requiresJSPI && !c.requiresWebGPU && !c.supportsWebGL2,
                               "static-only bundle cannot declare requires_jspi, requires_webgpu, or supports_webgl2")
            return
        }
        try requireAsset(live.entryJS, "interactive.entry_js", in: paths)
        try requireAsset(live.wasmAsset, "interactive.wasm_asset", in: paths)
        try requireAsset(live.loaderJS, "interactive.loader_js", in: paths)
        try requirePreview(live.totalBytes <= Limits.maxTotalBundleBytes, "interactive.total_bytes exceeds limit")
        try requirePreview(c.requiresJSPI == live.requiresJSPI, "capabilities.requires_jspi must match interactive.requires_jspi")
        try requirePreview(c.requiresWebGPU == live.requiresWebGPU, "capabilities.requires_webgpu must match interactive.requires_webgpu")
        try requirePreview(c.supportsWebGL2 == live.supportsWebGL2, "capabilities.supports_webgl2 must match interactive.supports_webgl2")
        try bounded(live.mountID, "interactive.mount_id", required: true)
        try requirePreview(live.mountID.utf8.allSatisfy { $0.asciiAlphanumeric || $0 == 45 || $0 == 95 },
                           "unsafe interactive.mount_id \(live.mountID)")
    }

    private func validateSecurity() throws {
        let expected = canonicalSecurityPolicy(hasInteractive: interactive != nil)
        let s = security
        try requirePreview(s.metaCSP == expected.metaCSP, "security.meta_csp does not match canonical preview CSP policy")
        try requirePreview(s.frameCSP == expected.frameCSP, "security.frame_csp does not match canonical snapshot frame CSP policy")
        try requirePreview(s.iframeSandbox.isEmpty, "security.iframe_sandbox must be empty for full isolation")
        try requirePreview(s.referrerPolicy == expected.referrerPolicy, "security.referrer_policy must be no-referrer")
        try requirePreview(s.recommendedHeaders.count <= Limits.maxRecommendedHeaders, "security.recommended_headers length exceeds limit")
        for header in s.recommendedHeaders {
            try bounded(header.name, "security.recommended_headers[].name", required: true)
            try bounded(header.value, "security.recommended_headers[].value", required: true)
            try requirePreview(!header.name.utf8.contains { $0 == 10 || $0 == 13 } &&
                               !header.value.utf8.contains { $0 == 10 || $0 == 13 },
                               "security.recommended_headers entries must not contain CR or LF")
        }
        try bounded(s.originIsolationNote, "security.origin_isolation_note")
    }
}
