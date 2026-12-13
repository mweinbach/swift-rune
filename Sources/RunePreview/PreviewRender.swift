import Foundation

public func escapeHTML(_ raw: String) -> String {
    var out = ""
    out.reserveCapacity(raw.utf8.count)
    for c in raw.unicodeScalars {
        switch c {
        case "&": out += "&amp;"
        case "<": out += "&lt;"
        case ">": out += "&gt;"
        case "\"": out += "&quot;"
        case "'": out += "&#39;"
        case "\0": continue
        default: out.unicodeScalars.append(c)
        }
    }
    return out
}

public func formatBytes(_ bytes: UInt64) -> String {
    if bytes < 1024 { return "\(bytes) B" }
    if bytes < 1024 * 1024 { return String(format: "%.1f KiB", Double(bytes) / 1024) }
    return String(format: "%.2f MiB", Double(bytes) / (1024 * 1024))
}

public func formatSigned(_ delta: Int64) -> String { delta > 0 ? "+\(delta)" : String(delta) }

/// A frame is independently sandboxed and contains its own inline stylesheet.
/// Only the owning index references it, never as a top-level navigation link.
public func renderSnapshotFrameHTML(
    story: String, widthPx: UInt32, cssText: String, bodyHTML: String, frameCSP: String
) -> String {
    """
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=\(widthPx),initial-scale=1">
    <meta name="referrer" content="no-referrer">
    <meta http-equiv="Content-Security-Policy" content="\(escapeHTML(frameCSP))">
    <title>\(escapeHTML(story)) (\(widthPx)px)</title>
    <style data-rune-static>\(escapeStyleText(cssText))</style>
    </head>
    <body>
    \(sanitizeHTMLFragment(bodyHTML))
    </body>
    </html>

    """
}

public func renderIndexHTML(_ manifest: PreviewManifest) -> String {
    let policy = canonicalSecurityPolicy(hasInteractive: manifest.interactive != nil)
    var page = PreviewPage()
    page.out.reserveCapacity(8192)
    page.out += """
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <meta name="referrer" content="\(escapeHTML(policy.referrerPolicy))">
    <meta http-equiv="Content-Security-Policy" content="\(escapeHTML(policy.metaCSP))">
    <title>\(escapeHTML(manifest.scenario.title)) — Rune Story Preview</title>
    <link rel="stylesheet" href="\(escapeHTML(manifest.chromeCSS))">
    </head>
    <body>
    <main class="page">

    """
    page.header(manifest.scenario)
    page.out += "<noscript><div class=\"notice notice-ok\"><strong>JavaScript disabled:</strong> showing the full static comparison, viewport selector, diff statistics, and declared action sequence without JavaScript. On-demand interactive activation requires JavaScript and browser capability checks.</div></noscript>\n"
    page.summary(manifest)
    page.activation(manifest)
    page.compare(manifest)
    page.actions(manifest.actions)
    page.handoff(manifest)
    page.assets(manifest.assets)
    page.security(policy)
    page.out += """
    <footer class="ftr"><span>Rune preview bundle · schema v\(manifest.schemaVersion) · single-window static-first review · no server or live credentials required</span><a href="manifest.json" download="manifest.json" rel="noopener noreferrer">manifest.json</a></footer>
    </main>

    """
    if let spec = manifest.interactive { page.out += "<script defer src=\"\(escapeHTML(spec.loaderJS))\"></script>\n" }
    page.out += """
    </body>
    </html>

    """
    return page.out
}

private struct PreviewPage {
    var out = ""

    mutating func chip(_ label: String, _ value: String) {
        out += "<span class=\"chip\"><strong>\(escapeHTML(label)):</strong> \(escapeHTML(value))</span>\n"
    }

    mutating func header(_ sc: ScenarioMetadata) {
        out += "<header class=\"hdr\">\n"
        out += """
        <p class="eyebrow">Rune Story Preview · \(escapeHTML(sc.story))</p>
        <h1>\(escapeHTML(sc.title))</h1>
        <div class="chips">

        """
        if let variant = sc.variant { chip("variant", variant) }
        chip("fixture (declared)", sc.fixtureID)
        chip("font pack (declared)", sc.fontPackID)
        chip("seed (declared)", String(sc.seed))
        chip("clock (declared)", sc.virtualClock)
        chip("theme", sc.theme.rawValue)
        chip("scale", String(format: "%.2fx", Double(sc.scale)))
        for (key, ref, revision) in [("baseline", sc.git.baselineRef, sc.git.baselineRev),
                                     ("head", sc.git.headRef, sc.git.headRev)] {
            if let revision {
                chip(ref ?? key, revision.utf8.allSatisfy { $0 < 128 } ? String(revision.prefix(12)) : revision)
            } else if let ref {
                chip(key, ref)
            }
        }
        out += "<span class=\"chip chip-ok\">offline · no credentials</span>\n"
        out += """
        </div>
        </header>

        """
    }

    mutating func kpi(_ label: String, _ value: String, _ sub: String) {
        out += "<div class=\"kpi\"><div class=\"kpi-lbl\">\(escapeHTML(label))</div><div class=\"kpi-val\">\(escapeHTML(value))</div><div class=\"kpi-sub\">\(escapeHTML(sub))</div></div>\n"
    }

    mutating func summary(_ manifest: PreviewManifest) {
        let diff = manifest.diff
        let headline = diff.hasBaseline
            ? "\(diff.changedViewports) changed / \(diff.identicalViewports) identical" : "Head only"
        out += "<section class=\"kpis\" aria-label=\"Bundle summary\">\n"
        kpi("Viewports", String(manifest.viewports.count), manifest.viewportWidths.map { "\($0)px" }.joined(separator: ", "))
        kpi("Comparison", headline, diff.hasBaseline ? "baseline vs head viewports" : "no baseline attached")
        kpi("Static assets", formatBytes(diff.staticTransferBytes), "hashed & cacheable across PRs")
        kpi("Deduplicated", formatBytes(diff.reusedAssetBytes), "\(diff.reusedAssetCount) shared asset ref(s)")
        if let spec = manifest.interactive {
            kpi("Interactive WASM", formatBytes(spec.totalBytes),
                spec.requiresJSPI ? "on-demand · requires JSPI" : "on-demand · click to load")
        } else {
            kpi("Interactive WASM", "Static only", "no WASM attached")
        }
        out += "</section>\n"
    }

    mutating func activation(_ manifest: PreviewManifest) {
        guard let spec = manifest.interactive else {
            out += """
            <section class="interactive-card" id="rune-interactive" data-state="static-only">
            <div class="interactive-row">
            <div><strong>Static-first comparison bundle</strong><p class="interactive-status">No standalone interactive story WASM artifact is attached. Pass <code>--interactive &lt;wasm-dir&gt;</code> to enable opt-in reviewer activation while keeping the initial download static.</p></div>
            <span class="chip">no JS required</span>
            </div>
            </section>

            """
            return
        }
        let sc = manifest.scenario
        out += "<section class=\"interactive-card\" id=\"rune-interactive\" data-state=\"awaiting-probe\" data-entry=\"\(escapeHTML(spec.entryJS))\" data-wasm=\"\(escapeHTML(spec.wasmAsset))\" data-bytes=\"\(spec.totalBytes)\" data-requires-jspi=\"\(spec.requiresJSPI)\" data-requires-webgpu=\"\(spec.requiresWebGPU)\" data-supports-webgl2=\"\(spec.supportsWebGL2)\" data-story=\"\(escapeHTML(sc.story))\" data-seed=\"\(sc.seed)\" data-clock=\"\(escapeHTML(sc.virtualClock))\" data-mount-id=\"\(escapeHTML(spec.mountID))\">\n"
        out += """
        <div class="interactive-row">
        <div class="chips">

        """
        out += "<span class=\"chip\"><strong>mode:</strong> on-demand only</span>\n"
        chip("payload", formatBytes(spec.totalBytes))
        out += spec.requiresJSPI ? "<span class=\"chip chip-wn\">requires JSPI</span>\n" : "<span class=\"chip chip-ok\">non-JSPI entry</span>\n"
        out += spec.requiresWebGPU && !spec.supportsWebGL2 ? "<span class=\"chip\">WebGPU</span>\n" : "<span class=\"chip\">WebGPU / WebGL2</span>\n"
        if spec.oversizedWarning { out += "<span class=\"chip chip-wn\">oversized (&gt; 2 MiB)</span>\n" }
        out += """
        </div>
        <div>

        """
        out += "<button type=\"button\" class=\"btn\" id=\"rune-try-interactive\" disabled>Try interactive (\(formatBytes(spec.totalBytes)))</button>\n"
        out += "<button type=\"button\" class=\"btn btn-sec\" id=\"rune-back-static\" hidden>Back to static</button>\n"
        out += """
        </div>
        </div>

        """
        let status = spec.requiresJSPI
            ? "Nothing downloads until you click Try interactive. Requires JavaScript, HTTP(S) origin, WebAssembly.Suspending / WebAssembly.promising (\(PreviewLimits.jspiMinBrowsers)), and GPU support. Older or non-JSPI browsers retain the static before/after comparison and recorded action trace below."
            : "Nothing downloads until you click Try interactive. Requires JavaScript, HTTP(S) origin, and WebAssembly + WebGPU/WebGL2. Unsupported browsers retain the static before/after comparison and recorded action trace below."
        out += "<p class=\"interactive-status\" id=\"rune-interactive-status\" role=\"status\">\(escapeHTML(status))</p>\n"
        if spec.oversizedWarning { out += "<p class=\"notice notice-wn\"><strong>Size notice:</strong> This interactive payload exceeds 2 MiB. Consider building a standalone single-story entry instead of bundling a full application module.</p>\n" }
        out += """
        <div class="interactive-stage" id="\(escapeHTML(spec.mountID))" hidden></div>
        </section>

        """
    }

    mutating func compare(_ manifest: PreviewManifest) {
        let baseline = manifest.diff.hasBaseline
        out += "<section class=\"compare-shell\" aria-label=\"Static story comparison\">\n"
        if baseline {
            out += """
            <input class="view-radio" type="radio" name="rune-view" id="view-side" checked>
            <input class="view-radio" type="radio" name="rune-view" id="view-head">
            <input class="view-radio" type="radio" name="rune-view" id="view-base">
            <input class="view-radio" type="radio" name="rune-view" id="view-diff">

            """
        } else {
            out += """
            <input class="view-radio" type="radio" name="rune-view" id="view-head" checked>
            <input class="view-radio" type="radio" name="rune-view" id="view-diff">

            """
        }
        out += "<input class=\"vp-radio\" type=\"radio\" name=\"rune-vp\" id=\"vp-all\" checked>\n"
        for index in manifest.viewports.indices {
            out += "<input class=\"vp-radio\" type=\"radio\" name=\"rune-vp\" id=\"vp-\(index)\">\n"
        }
        out += """
        <div class="tab-bars">
        <div class="tab-group" role="group" aria-label="Comparison view">

        """
        if baseline {
            out += "<label class=\"tab-btn\" for=\"view-side\">Side by side</label>\n"
            out += "<label class=\"tab-btn\" for=\"view-head\">Head only</label>\n"
            out += "<label class=\"tab-btn\" for=\"view-base\">Baseline only</label>\n"
        } else {
            out += "<label class=\"tab-btn\" for=\"view-head\">Head preview</label>\n"
        }
        out += """
        <label class="tab-btn" for="view-diff">Diff summary</label>
        </div>

        """
        out += "<div class=\"tab-group\" role=\"group\" aria-label=\"Viewport width\">\n"
        out += "<label class=\"tab-btn\" for=\"vp-all\">All widths</label>\n"
        for (index, vp) in manifest.viewports.enumerated() {
            out += "<label class=\"tab-btn\" for=\"vp-\(index)\">\(vp.widthPx)px</label>\n"
        }
        out += """
        </div>
        </div>

        """
        out += "<div class=\"viewports-wrap\">\n"
        for (index, vp) in manifest.viewports.enumerated() {
            let stats = manifest.diff.viewports.first { $0.widthPx == vp.widthPx }
            viewport(vp, index, stats, manifest.scenario.story)
        }
        out += "</div>\n"
        diff(manifest)
        out += "</section>\n"
    }

    mutating func viewport(_ vp: ViewportAssets, _ index: Int, _ stats: ViewportDiffStats?, _ story: String) {
        out += """
        <article class="vp-panel vp-panel-\(index)">
        <div class="vp-head">
        <h2>Viewport \(vp.widthPx) &times; \(vp.heightPx) px</h2>
        <div class="chips">

        """
        if let stats {
            if vp.baselineHTML != nil {
                out += stats.htmlIdentical && stats.cssIdentical ? "<span class=\"chip chip-ok\">identical</span>\n" : "<span class=\"chip chip-wn\">changed</span>\n"
                chip("nodes", "\(stats.headNodes) (\(formatSigned(stats.nodeDelta)))")
                chip("html Δ", "\(formatSigned(stats.htmlByteDelta)) B")
                chip("css Δ", "\(formatSigned(stats.cssByteDelta)) B")
            } else {
                chip("nodes", String(vp.headNodes))
                chip("html", formatBytes(stats.headHTMLBytes))
                chip("css", formatBytes(stats.headCSSBytes))
            }
        }
        if vp.omittedInputNodes > 0 || vp.omittedSecureNodes > 0 {
            out += "<span class=\"chip chip-wn\">omitted inputs: \(vp.omittedInputNodes), secure: \(vp.omittedSecureNodes)</span>\n"
        }
        out += """
        </div>
        </div>
        <div class="frames-grid">

        """
        if let base = vp.baselineHTML {
            frame("frame-baseline", "Baseline", story, vp, base, vp.baselineStill)
        }
        frame("frame-head", "Head", story, vp, vp.headHTML, vp.headStill)
        out += """
        </div>
        </article>

        """
    }

    mutating func frame(
        _ className: String, _ label: String, _ story: String, _ vp: ViewportAssets, _ path: String, _ still: String?
    ) {
        let title = escapeHTML("\(label) static preview for \(story) at \(vp.widthPx)px")
        out += """
        <figure class="frame-card \(className)">
        <figcaption><span>\(label) · \(vp.widthPx)px</span><span>isolated · sandbox=&quot;&quot; · data: URLs stripped</span></figcaption>
        <div class="frame-scroll">
        <iframe sandbox="" referrerpolicy="no-referrer" loading="lazy" width="\(vp.widthPx)" height="\(vp.heightPx)" src="\(escapeHTML(path))" title="\(title)"></iframe>

        """
        if let still {
            let alt = escapeHTML("\(label) rendered still for \(story) at \(vp.widthPx)px")
            out += "<img class=\"still-img\" src=\"\(escapeHTML(still))\" alt=\"\(alt)\" loading=\"lazy\" decoding=\"async\">\n"
        }
        out += """
        </div>
        </figure>

        """
    }

    mutating func diff(_ manifest: PreviewManifest) {
        out += "<details class=\"panel\" open>\n<summary><span>Static diff statistics</span><span class=\"mono\">"
        if manifest.diff.hasBaseline {
            out += "\(manifest.diff.changedViewports) changed · \(manifest.diff.identicalViewports) identical"
        } else {
            out += "head only (no baseline)"
        }
        out += """
        </span></summary>
        <div class="panel-body">

        """
        out += """
        <table>
        <thead><tr><th>Width</th><th>Status</th><th class="num">Base nodes</th><th class="num">Head nodes</th><th class="num">Node Δ</th><th class="num">HTML Δ</th><th class="num">CSS Δ</th><th class="num">Markup +/−</th><th class="num">Text +/−</th></tr></thead>
        <tbody>

        """
        for d in manifest.diff.viewports {
            let base = manifest.viewports.first { $0.widthPx == d.widthPx }?.baselineHTML
            let status: String
            if base == nil { status = "head-only" }
            else if d.htmlIdentical && d.cssIdentical { status = "identical" }
            else if d.htmlIdentical { status = "css-changed" }
            else if d.cssIdentical { status = "html-changed" }
            else { status = "html+css-changed" }
            out += "<tr><td class=\"mono\">\(d.widthPx)px</td><td class=\"mono\">\(status)</td><td class=\"num\">\(d.baselineNodes)</td><td class=\"num\">\(d.headNodes)</td><td class=\"num\">\(formatSigned(d.nodeDelta))</td><td class=\"num\">\(formatSigned(d.htmlByteDelta)) B</td><td class=\"num\">\(formatSigned(d.cssByteDelta)) B</td><td class=\"num\">+\(d.addedLines) / -\(d.removedLines)</td><td class=\"num\">+\(d.textAdded) / -\(d.textRemoved)</td></tr>\n"
        }
        out += """
        </tbody>
        </table>

        """
        for d in manifest.diff.viewports where !d.sampleChanges.isEmpty {
            out += """
            <p class="note-text">Sample text differences at <code>\(d.widthPx)px</code>:</p>
            <ul class="samples">

            """
            for sample in d.sampleChanges {
                let cls = sample.hasPrefix("+ ") ? "sample-add" : "sample-rem"
                out += "<li class=\"\(cls)\">\(escapeHTML(sample))</li>\n"
            }
            out += "</ul>\n"
        }
        out += """
        </div>
        </details>

        """
    }

    mutating func actions(_ actions: [ActionStep]) {
        out += """
        <details class="panel" open>
        <summary><span>Declared action sequence (metadata)</span><span class="mono">\(actions.count) step(s)</span></summary>
        <div class="panel-body">

        """
        if actions.isEmpty {
            out += "<p class=\"note-text\">No scripted action metadata attached to this preview bundle (settled initial state only). Pass <code>--script &lt;file.json&gt;</code> to attach a declared action sequence.</p>\n"
        } else {
            out += "<p class=\"note-text\">Declared action sequence metadata attached via <code>--script</code>. Live <code>--html</code> captures export the settled initial scene without executing script steps automatically unless pre-captured via a scripted run.</p>\n"
            out += """
            <table>
            <thead><tr><th class="num">#</th><th class="num">t (s)</th><th>Action</th><th>Target</th><th>Detail</th></tr></thead>
            <tbody>

            """
            for step in actions {
                let time = String(format: "%.3f", step.tSecs)
                let target = escapeHTML(step.target ?? "—")
                let detail = escapeHTML(step.detail ?? "—")
                out += "<tr><td class=\"num\">\(UInt64(max(0, step.index)) + 1)</td><td class=\"num\">\(time)</td><td class=\"mono\">\(escapeHTML(step.kind))</td><td class=\"mono\">\(target)</td><td>\(detail)</td></tr>\n"
            }
            out += """
            </tbody>
            </table>

            """
        }
        out += """
        </div>
        </details>

        """
    }

    mutating func handoff(_ manifest: PreviewManifest) {
        func metric(_ value: Double?, _ suffix: String) -> String {
            value.map { String(format: "%.2f", $0) + suffix } ?? "unmeasured"
        }
        out += """
        <details class="panel">
        <summary><span>Handoff &amp; layout measurement contract</span><span class="mono">\(manifest.handoff.count) slot(s)</span></summary>
        <div class="panel-body">

        """
        out += "<p class=\"note-text\">Static HTML export performs a visual handoff when an interactive canvas mounts; it is not universal zero-CLS hydration. Measurements below apply strictly to the declared story, viewport width, and font pack. Fixture ID, font pack ID, seed, and virtual clock values in the header are recorded metadata unless enforced by the capture harness. Omitted input/secure node counts are measured only during direct capture_app exports and are unavailable (unknown, recorded as 0) for pre-captured or CLI --app-bin/--html imports. Visual handoff displacement is tracked separately from browser CLS because canvas contents can shift inside a stationary rectangle without reporting layout shift.</p>\n"
        out += """
        <table>
        <thead><tr><th>Viewport</th><th>Font pack</th><th class="num">Visual displacement</th><th class="num">Browser CLS</th><th class="num">First present</th><th>Note</th></tr></thead>
        <tbody>

        """
        for h in manifest.handoff {
            let displacement = metric(h.visualDisplacementPx, " px")
            let cls = metric(h.browserCLS, "")
            let present = metric(h.firstPresentMs, " ms")
            out += "<tr><td class=\"mono\">\(h.viewportWidthPx)px</td><td class=\"mono\">\(escapeHTML(h.fontPackID))</td><td class=\"num\">\(displacement)</td><td class=\"num\">\(cls)</td><td class=\"num\">\(present)</td><td>\(escapeHTML(h.note))</td></tr>\n"
        }
        out += """
        </tbody>
        </table>

        """
        if !manifest.notes.isEmpty {
            out += "<ul class=\"samples\">\n"
            for note in manifest.notes { out += "<li>\(escapeHTML(note))</li>\n" }
            out += "</ul>\n"
        }
        out += """
        </div>
        </details>

        """
    }

    mutating func assets(_ assets: [HashedAsset]) {
        out += """
        <details class="panel">
        <summary><span>Content-addressed assets</span><span class="mono">\(assets.count) file(s)</span></summary>
        <div class="panel-body">

        """
        out += "<p class=\"note-text\">Assets are keyed by their <code>blake3</code> content digest under <code>assets/</code> rather than base64-inlined into <code>index.html</code>, allowing immutable caching and reuse across PRs. Active documents (HTML frames, SVG stills, scripts, WASM) are listed as plain paths rather than top-level navigable same-origin links.</p>\n"
        out += """
        <table>
        <thead><tr><th>Path</th><th>Role</th><th>Delivery</th><th>Media type</th><th class="num">Size</th><th>BLAKE3</th></tr></thead>
        <tbody>

        """
        for asset in assets {
            let delivery = asset.role.isOnDemandInteractive ? "on-demand"
                : asset.role == .interactiveLoader ? "deferred loader" : "static"
            let short = asset.blake3.utf8.allSatisfy { $0 < 128 } ? String(asset.blake3.prefix(16)) : asset.blake3
            out += "<tr><td class=\"mono\"><code>\(escapeHTML(asset.path))</code></td><td class=\"mono\">\(asset.role.rawValue)</td><td class=\"mono\">\(delivery)</td><td class=\"mono\">\(escapeHTML(asset.mediaType))</td><td class=\"num\">\(formatBytes(asset.bytes))</td><td class=\"mono\" title=\"\(escapeHTML(asset.blake3))\">\(escapeHTML(short))…</td></tr>\n"
        }
        out += """
        </tbody>
        </table>
        </div>
        </details>

        """
    }

    mutating func security(_ policy: SecurityPolicy) {
        out += """
        <details class="panel">
        <summary><span>Security &amp; origin isolation</span><span class="mono">sandbox=&quot;&quot; · no-referrer</span></summary>
        <div class="panel-body">

        """
        out += "<p class=\"note-text\">\(escapeHTML(policy.originIsolationNote))</p>\n"
        out += """
        <table>
        <thead><tr><th>Control / Header</th><th>Value</th></tr></thead>
        <tbody>

        """
        out += "<tr><td class=\"mono\">meta CSP</td><td class=\"mono\">\(escapeHTML(policy.metaCSP))</td></tr>\n"
        out += "<tr><td class=\"mono\">snapshot frame CSP</td><td class=\"mono\">\(escapeHTML(policy.frameCSP))</td></tr>\n"
        for h in policy.recommendedHeaders {
            out += "<tr><td class=\"mono\">\(escapeHTML(h.name))</td><td class=\"mono\">\(escapeHTML(h.value))</td></tr>\n"
        }
        out += """
        </tbody>
        </table>
        </div>
        </details>

        """
    }
}
