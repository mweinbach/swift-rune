import Foundation
import Testing
@testable import Rune

@Suite("Sync 2921 Web & Android Shaders and Web JS Resources")
struct Sync2921WebAndroidShaderTests {

    private static let allWebWGSLFiles = [
        "rune-clip.wgsl",
        "rune-frame.wgsl",
        "rune-webgpu-backdrop.wgsl",
        "rune-webgpu-blur-atlas.wgsl",
        "rune-webgpu-blur-atlas-composite.wgsl",
        "rune-webgpu-composite.wgsl",
        "rune-webgpu-gaussian.wgsl",
        "rune-webgpu-surface.wgsl",
    ]

    private static let allWebMJSFiles = [
        "rune-blur-atlas.mjs",
        "rune-blur-kernel.mjs",
        "rune-clipboard.mjs",
        "rune-compact-glyphs.mjs",
        "rune-gpu-layer-cache.mjs",
        "rune-instance-occlusion.mjs",
        "rune-instance-uploads.mjs",
        "rune-page-clock.mjs",
        "rune-spellbook.mjs",
        "rune-web-accessibility.mjs",
        "rune-web-badge.mjs",
        "rune-web-cpu-start.mjs",
        "rune-web-cursor.mjs",
        "rune-web-cycles.mjs",
        "rune-web-document-nodes.mjs",
        "rune-web-fixed-pitch.mjs",
        "rune-web-image-animation.mjs",
        "rune-web-image-pixels.mjs",
        "rune-web-images.mjs",
        "rune-web-math.mjs",
        "rune-web-math-worker.mjs",
        "rune-web-packet.mjs",
        "rune-web-page.mjs",
        "rune-web-popup.mjs",
        "rune-web-spell.mjs",
        "rune-web-text.mjs",
        "rune-web-wake.mjs",
        "rune-web.mjs",
        "rune-webgl-blur.mjs",
        "rune-webgl-frame.mjs",
        "rune-webgl-layers.mjs",
        "rune-webgl.mjs",
        "rune-webgpu-filters.mjs",
        "rune-webgpu-health.mjs",
        "rune-webgpu-layers.mjs",
        "rune-webgpu-owned.mjs",
        "rune-webgpu.mjs",
    ]

    private func webResourceURL(_ filename: String) throws -> URL {
        let name = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        let bundle = DefaultFonts.resourceBundle
        if let url = bundle.url(forResource: name, withExtension: ext, subdirectory: "Web") {
            return url
        }
        if let base = bundle.resourceURL {
            let candidate = base.appendingPathComponent("Web").appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        throw NSError(domain: "Sync2921WebAndroidShaderTests", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Missing bundled Web resource: \(filename)"])
    }

    private func loadWebResource(_ filename: String) throws -> String {
        let url = try webResourceURL(filename)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func stripLineComments(_ source: String) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            if let range = line.range(of: "//") {
                return String(line[..<range.lowerBound])
            }
            return String(line)
        }.joined(separator: "\n")
    }

    private func assertBalancedDelimiters(_ source: String, name: String) {
        let clean = stripLineComments(source)
        var braces = 0
        var parens = 0
        for ch in clean {
            if ch == "{" { braces += 1 }
            else if ch == "}" { braces -= 1 }
            else if ch == "(" { parens += 1 }
            else if ch == ")" { parens -= 1 }
            #expect(braces >= 0, "\(name) has unmatched closing brace")
            #expect(parens >= 0, "\(name) has unmatched closing paren")
        }
        #expect(braces == 0, "\(name) has unbalanced braces: \(braces)")
        #expect(parens == 0, "\(name) has unbalanced parens: \(parens)")
    }

    private func topLevelWGSLDeclarations(_ source: String) -> [String] {
        let clean = stripLineComments(source)
        var names: [String] = []
        for rawLine in clean.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            for prefix in ["fn ", "const ", "struct "] where line.hasPrefix(prefix) {
                let rest = line.dropFirst(prefix.count)
                let ident = rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                if !ident.isEmpty { names.append(String(ident)) }
            }
        }
        return names
    }

    // MARK: - Part 1: Web WGSL & WebGL Shaders

    @Test("Bundle.module exposes all Web WGSL and MJS resources")
    func bundleExposesAllWebResources() throws {
        for file in Self.allWebWGSLFiles + Self.allWebMJSFiles {
            let url = try webResourceURL(file)
            #expect(FileManager.default.fileExists(atPath: url.path), "Expected \(file) in Bundle.module")
        }
    }

    @Test("rune-clip.wgsl syncs ramp_stops, pure-u32 unpack_f16/unpack_f16x2, and clip_alpha_stops")
    func clipWGSLParity() throws {
        let clip = try loadWebResource("rune-clip.wgsl")
        assertBalancedDelimiters(clip, name: "rune-clip.wgsl")
        #expect(clip.contains("fn ramp_stops(d: f32, fade: f32, ts: vec4<f32>, ys: vec4<f32>) -> f32"))
        #expect(clip.contains("fn unpack_f16(h: u32) -> f32"))
        #expect(clip.contains("fn unpack_f16x2(packed: u32) -> vec2<f32>"))
        #expect(clip.contains("fn clip_alpha_stops(p: vec2<f32>, c: vec4<f32>, packed: vec4<u32>, stops: vec2<f32>) -> f32"))
        #expect(clip.contains("fn clip_alpha(p: vec2<f32>, c: vec4<f32>, packed: vec4<u32>) -> f32"))
        #expect(clip.contains("clip_alpha_stops(p, c, packed, vec2<f32>(0.0))"))
        #expect(clip.contains("(packed.z & 0x80808080u) == 0u"))
        #expect(clip.contains("1.0 / 200.0"))
        #expect(clip.contains("1.0 / 127.0"))
        #expect(!clip.contains("unpack2x16float"), "Must avoid unpack2x16float / SHADER_FLOAT16_IN_FLOAT32")
        #expect(!clip.contains("unpack4x8unorm"), "Must unpack 7-bit fade offsets + bit-7 stop tag manually")
    }

    @Test("rune-frame.wgsl syncs per-corner shadows, wrap_texel, kind-7 flags/wrap, layer hi clamp, and clip_alpha_stops")
    func frameWGSLParity() throws {
        let clip = try loadWebResource("rune-clip.wgsl")
        let frame = try loadWebResource("rune-frame.wgsl")
        assertBalancedDelimiters(frame, name: "rune-frame.wgsl")

        // No symbol collisions when rune-clip.wgsl is prepended.
        let combinedDecls = topLevelWGSLDeclarations(clip + "\n" + frame)
        #expect(Set(combinedDecls).count == combinedDecls.count, "Duplicate WGSL symbols in clip + frame")

        // Per-corner shadow_x & shadow.
        #expect(frame.contains("fn shadow_x(x: f32, y: f32, sigma: f32, radii: vec4<f32>, half: vec2<f32>) -> f32"))
        #expect(frame.contains("fn shadow(p: vec2<f32>, half: vec2<f32>, sigma: f32, radii: vec4<f32>) -> f32"))
        #expect(frame.contains("select(i.radii, i.radii.xxxx, i.uv.z > 0.0)"))
        #expect(frame.contains("let radii = max(min(abs(i.radii) - vec4<f32>(spread), vec4<f32>(min(ih.x, ih.y))), vec4<f32>(0.0));"))

        // wrap_texel and Image (kind 7) bitmask & wrap modes.
        #expect(clip.contains("fn wrap_texel(k: i32, n: i32, mode: u32) -> i32"))
        #expect(frame.contains("let premultiplied = (flags & 1u) != 0u;"))
        #expect(frame.contains("let tinted = (flags & 2u) != 0u;"))
        #expect(frame.contains("let nearest = (flags & 4u) != 0u;"))
        #expect(frame.contains("let opaque = (flags & 128u) != 0u;"))
        #expect(frame.contains("textureSampleLevel(images_plain, image_sampler, uv, 0.0)"))
        #expect(frame.contains("tapped = opaque || c.a >= 1.0;"))
        #expect(clip.contains("fn hole_alpha("))
        #expect(frame.contains("let wrap = u32(max(i.params.w, 0.0) + 0.5);"))
        #expect(frame.contains("else if (i.border.z > 0.0 && i.border.w > 0.0)"))

        // Layer blit hi clamp and clip_alpha_stops in both layer composite and epilogue.
        #expect(frame.contains("let hi = max(vec2<i32>(i.uv.zw) - vec2<i32>(1), vec2<i32>(0));"))
        let stopCalls = frame.components(separatedBy: "clip_alpha_stops(screen, i.clip, i.fade, g.flags.zw)").count - 1
        #expect(stopCalls == 2, "Expected clip_alpha_stops in both kind-8 layer composite and main fragment epilogue")
    }

    @Test("rune-webgpu-composite.wgsl and WebGPU driver wire clip_alpha_stops, adapter limits, and software rejection")
    func webGPUCompositeAndDriverParity() throws {
        let clip = try loadWebResource("rune-clip.wgsl")
        let composite = try loadWebResource("rune-webgpu-composite.wgsl")
        let layers = try loadWebResource("rune-webgpu-layers.mjs")
        let page = try loadWebResource("rune-webgpu-page.mjs")
        let webgpu = try loadWebResource("rune-webgpu.mjs")
        let health = try loadWebResource("rune-webgpu-health.mjs")

        assertBalancedDelimiters(composite, name: "rune-webgpu-composite.wgsl")
        let combinedDecls = topLevelWGSLDeclarations(clip + "\n" + composite)
        #expect(Set(combinedDecls).count == combinedDecls.count, "Duplicate WGSL symbols in clip + composite")

        #expect(composite.contains("stops: vec4f"))
        #expect(composite.contains("clip_alpha_stops(p, u.clip, u.fade, u.stops.xy)"))
        // Stops retain their two slots after the transform and filter payload was added.
        #expect(layers.contains("new Float32Array(96)"))
        #expect(layers.contains("values[40] = stops[0] ?? 0"))
        #expect(layers.contains("values[41] = stops[1] ?? 0"))
        #expect(layers.contains("values.set(inverseRows(matrix), 44)"))
        #expect(layers.contains("values.set(filter.values, 56)"))
        #expect(layers.contains("this.fadeStops = scene.fadeStops"))

        // Upstream #1742, #2907, #1457, #2564.
        #expect(webgpu.contains("acquirePageGPU(api, page, {powerPreference, deviceLimits"))
        #expect(!page.contains("powerPreference: 'low-power'"), "Avoid forcing integrated graphics by default")
        #expect(page.contains("api.requestAdapter({powerPreference}) : api.requestAdapter()"))
        // Resource checks complement the device-generation tests in webgpu-page.test.mjs.
        #expect(page.contains("const baseline = 256 * 1024 * 1024"))
        #expect(page.contains("requiredLimits.maxBufferSize = Math.min(maxBufferSize, baseline)"))
        #expect(page.contains("Math.min(maxStorageBufferBindingSize, requiredLimits.maxBufferSize ?? baseline)"))
        #expect(page.contains("const requested = this.deviceLimits(limits)"))
        #expect(page.contains("Math.max(value, limits[key]) : Math.min(value, limits[key])"))
        #expect(page.contains("adapter.requestDevice({label: 'Rune', requiredLimits})"))
        #expect(webgpu.contains("GPUTextureUsage.COPY_SRC"))
        #expect(webgpu.contains("rejectSoftware"))
        #expect(webgpu.contains("scene?.fadeStops"))

        #expect(health.contains("export function isSoftwareAdapter"))
        #expect(health.contains("export function isSoftwareDevice"))
        #expect(health.contains("export function dispatchGpuFallback"))
        #expect(health.contains("export function compilesAsync"))
    }

    @Test("rune-webgpu-surface.wgsl syncs BT.709->sRGB path without symbol collisions with rune-clip.wgsl")
    func webGPUSurfaceWGSLParity() throws {
        let clip = try loadWebResource("rune-clip.wgsl")
        let surface = try loadWebResource("rune-webgpu-surface.wgsl")
        assertBalancedDelimiters(surface, name: "rune-webgpu-surface.wgsl")

        let combinedDecls = topLevelWGSLDeclarations(clip + "\n" + surface)
        #expect(Set(combinedDecls).count == combinedDecls.count, "Duplicate WGSL symbols in clip + surface")

        #expect(surface.contains("fn bt709_decode(x: vec3<f32>) -> vec3<f32>"))
        #expect(clip.contains("fn srgb_encode(x: vec3<f32>) -> vec3<f32>"))
        // Transfer 3 decodes BT.709, applies a linear-space gamut conversion
        // and finally encodes sRGB. HDR transfers take their own tone-map path.
        let decoded = try #require(surface.range(of: "lin = bt709_decode(x);"))
        let gamut = try #require(surface.range(of: "lin = apply_gamut(lin, color_flags);"))
        let target = try #require(surface.range(of: "mode == 2u || mode == 3u || mode == 5u"))
        let encoded = try #require(surface.range(of: "return srgb_encode(lin);"))
        #expect(decoded.upperBound < gamut.lowerBound)
        #expect(gamut.upperBound < target.lowerBound)
        #expect(target.upperBound < encoded.lowerBound)
        #expect(surface.contains("lin = tone_map_bt2390(pq_eotf_edr(x));"))
        #expect(surface.contains("lin = tone_map_bt2390(hlg_eotf_edr(x, color_flags));"))
    }

    @Test("rune-webgl-frame.mjs unpacks 7-bit fade offsets and rune-webgl.mjs supports KHR_parallel_shader_compile")
    func webGLShaderAndFrameParity() throws {
        let glFrame = try loadWebResource("rune-webgl-frame.mjs")
        let glDriver = try loadWebResource("rune-webgl.mjs")

        #expect(glFrame.contains("const raw = (packed[2] >>> (8 * i)) & 255;"))
        #expect(glFrame.contains("const isStops = (raw & 128) !== 0;"))
        #expect(glFrame.contains("const off = raw & 127;"))
        #expect(glFrame.contains("offsets.push(off / 127 + (isStops && u.uFadeStops ? 2 : 0));"))
        #expect(glFrame.contains("if (!u.uFadeStops) width = -Math.abs(width)"))
        #expect(glFrame.contains("gl.uniform4fv(u.uClipOffsets, offsets)"))
        #expect(glFrame.contains("uFadeStops"))

        #expect(glDriver.contains("KHR_parallel_shader_compile"))
        #expect(glDriver.contains("COMPLETION_STATUS_KHR"))
        #expect(glDriver.contains("export function startProgram"))
        #expect(glDriver.contains("export function finishProgram"))
        #expect(glDriver.contains("export function makeProgram"))
        #expect(glDriver.contains("static async create("))
    }

    // MARK: - Part 2: Web JS Host Parity & Syntax Verification

    @Test("Web JS host modules include Wave 1B browser parity features")
    func webJSHostParityMarkers() throws {
        let web = try loadWebResource("rune-web.mjs")
        let page = try loadWebResource("rune-web-page.mjs")
        let a11y = try loadWebResource("rune-web-accessibility.mjs")
        let docNodes = try loadWebResource("rune-web-document-nodes.mjs")
        let popup = try loadWebResource("rune-web-popup.mjs")
        let clipboard = try loadWebResource("rune-clipboard.mjs")
        let cpuStart = try loadWebResource("rune-web-cpu-start.mjs")
        let cursor = try loadWebResource("rune-web-cursor.mjs")

        // Canvas attribute, visualViewport, input/focus, pointerlock, gestures, visibility, web images, file dialog.
        #expect(page.contains("data-rune-canvas"))
        #expect(page.contains("visualViewport"))
        #expect(web.contains("addEventListener('mousedown'"))
        #expect(web.contains(".inert = true"))
        #expect(web.contains("applyInputSemantics"))
        #expect(web.contains("RECONCILE_BACKOFF_MS"))
        #expect(web.contains("requestPointerLock"))
        #expect(web.contains("unadjustedMovement"))
        #expect(web.contains("pointerlockchange"))
        #expect(web.contains("pointerlockerror"))
        #expect(web.contains("gesturestart"))
        #expect(web.contains("prefers-contrast: more"))
        #expect(web.contains("prefers-reduced-transparency: reduce"))
        #expect(web.contains("systemTextScale"))
        #expect(web.contains("preferredLanguages"))
        #expect(web.contains("rune_web_web_images"))
        #expect(web.contains("rune_web_file_dialog"))
        #expect(web.contains("scheduleTouchHoldConfirm"))
        #expect(web.contains("visibilitychange"))

        // Accessibility & document nodes.
        for attr in ["aria-roledescription", "aria-current", "aria-disabled", "aria-haspopup",
                     "aria-orientation", "aria-autocomplete", "aria-multiselectable",
                     "aria-required", "aria-controls", "aria-pressed", "aria-description"] {
            #expect(a11y.contains(attr), "rune-web-accessibility.mjs must mirror \(attr)")
        }
        #expect(a11y.contains("isSecureNode"))
        #expect(docNodes.contains("export function safeHref"))
        #expect(docNodes.contains("export function sanitizeFontFamily"))
        #expect(docNodes.contains("export function cssEscape"))
        #expect(docNodes.contains("return 'ol'"))

        // Popup menu styling & visualViewport clamping.
        #expect(popup.contains("visualViewportBox"))
        #expect(popup.contains("itemCornerRadius"))
        #expect(popup.contains("cornerRadius"))
        #expect(popup.contains("isOpen()"))

        // Clipboard fallback, Promise<Blob>, non-PNG transcode, WebFile, copy ack.
        #expect(clipboard.contains("execCommand('copy')"))
        #expect(clipboard.contains("transcodeImageToPng"))
        #expect(clipboard.contains("offerWebFiles"))
        #expect(clipboard.contains("clipboardCopyAck"))

        // CPU canvas dirty-rect batching & quiet wait & cursor fallbacks.
        #expect(cpuStart.contains("data-rune-cpu"))
        #expect(cpuStart.contains("export function putCpuRect"))
        #expect(cpuStart.contains("export function scrollCpuCanvas"))
        #expect(cpuStart.contains("export function waitForQuiet"))
        #expect(cursor.contains("export function setCursor"))
        #expect(cursor.contains("-webkit-"))
        #expect(cursor.contains("image-set("))
    }

    #if os(macOS) || os(Linux)
    @Test("Every bundled Web .mjs resource passes node --check syntax validation when node is available")
    func nodeSyntaxCheckAllWebMJS() throws {
        // Resolve node binary if present on PATH.
        let which = Process()
        which.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        which.arguments = ["which", "node"]
        let whichOut = Pipe()
        which.standardOutput = whichOut
        which.standardError = Pipe()
        try which.run()
        which.waitUntilExit()
        guard which.terminationStatus == 0 else { return }
        let nodePath = String(data: whichOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !nodePath.isEmpty else { return }

        for file in Self.allWebMJSFiles {
            let url = try webResourceURL(file)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: nodePath)
            proc.arguments = ["--check", url.path]
            let errPipe = Pipe()
            proc.standardError = errPipe
            try proc.run()
            proc.waitUntilExit()
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            #expect(proc.terminationStatus == 0, "node --check failed for \(file): \(errText)")
        }
    }
    #endif
}
