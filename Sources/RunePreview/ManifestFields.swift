// Field order is part of the cross-language bundle format. Optional
// fields include explicit nulls even when the value was omitted on read.
extension Header: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("name", name)
            $0.field("value", value)
        }
    }
}

extension HashedAsset: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("blake3", blake3)
            $0.field("bytes", bytes)
            $0.field("media_type", mediaType)
            $0.field("path", path)
            $0.field("role", role)
        }
    }
}

extension GitMetadata: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("baseline_ref", baselineRef)
            $0.field("baseline_rev", baselineRev)
            $0.field("head_ref", headRef)
            $0.field("head_rev", headRev)
        }
    }
}

extension ScenarioMetadata: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("fixture_id", fixtureID)
            $0.field("font_pack_id", fontPackID)
            $0.field("git", git)
            $0.field("height_px", heightPx)
            $0.field("scale", scale)
            $0.field("seed", seed)
            $0.field("story", story)
            $0.field("theme", theme)
            $0.field("title", title)
            $0.field("variant", variant)
            $0.field("virtual_clock", virtualClock)
        }
    }
}

extension ActionStep: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("detail", detail)
            $0.field("index", index)
            $0.field("kind", kind)
            $0.field("t_secs", tSecs)
            $0.field("target", target)
        }
    }
}

extension ViewportAssets: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("baseline_css", baselineCSS)
            $0.field("baseline_html", baselineHTML)
            $0.field("baseline_nodes", baselineNodes)
            $0.field("baseline_still", baselineStill)
            $0.field("head_css", headCSS)
            $0.field("head_html", headHTML)
            $0.field("head_nodes", headNodes)
            $0.field("head_still", headStill)
            $0.field("height_px", heightPx)
            $0.field("omitted_input_nodes", omittedInputNodes)
            $0.field("omitted_secure_nodes", omittedSecureNodes)
            $0.field("width_px", widthPx)
        }
    }
}

extension ViewportDiffStats: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("added_lines", addedLines)
            $0.field("baseline_css_bytes", baselineCSSBytes)
            $0.field("baseline_html_bytes", baselineHTMLBytes)
            $0.field("baseline_nodes", baselineNodes)
            $0.field("css_byte_delta", cssByteDelta)
            $0.field("css_identical", cssIdentical)
            $0.field("head_css_bytes", headCSSBytes)
            $0.field("head_html_bytes", headHTMLBytes)
            $0.field("head_nodes", headNodes)
            $0.field("html_byte_delta", htmlByteDelta)
            $0.field("html_identical", htmlIdentical)
            $0.field("node_delta", nodeDelta)
            $0.field("removed_lines", removedLines)
            $0.field("sample_changes", sampleChanges)
            $0.field("text_added", textAdded)
            $0.field("text_removed", textRemoved)
            $0.field("width_px", widthPx)
        }
    }
}

extension BundleDiffSummary: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("changed_viewports", changedViewports)
            $0.field("has_baseline", hasBaseline)
            $0.field("identical_viewports", identicalViewports)
            $0.field("interactive_transfer_bytes", interactiveTransferBytes)
            $0.field("reused_asset_bytes", reusedAssetBytes)
            $0.field("reused_asset_count", reusedAssetCount)
            $0.field("static_transfer_bytes", staticTransferBytes)
            $0.field("viewports", viewports)
        }
    }
}

extension HandoffMeasurement: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("browser_cls", browserCLS)
            $0.field("first_present_ms", firstPresentMs)
            $0.field("font_pack_id", fontPackID)
            $0.field("note", note)
            $0.field("viewport_width_px", viewportWidthPx)
            $0.field("visual_displacement_px", visualDisplacementPx)
        }
    }
}

extension CapabilitiesSpec: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("baseline_comparison", baselineComparison)
            $0.field("interactive_available", interactiveAvailable)
            $0.field("jspi_min_browsers", jspiMinBrowsers)
            $0.field("multi_window", multiWindow)
            $0.field("requires_credentials", requiresCredentials)
            $0.field("requires_jspi", requiresJSPI)
            $0.field("requires_network", requiresNetwork)
            $0.field("requires_webgpu", requiresWebGPU)
            $0.field("static_no_js", staticNoJS)
            $0.field("supports_webgl2", supportsWebGL2)
        }
    }
}

extension InteractiveSpec: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("entry_js", entryJS)
            $0.field("loader_js", loaderJS)
            $0.field("mount_id", mountID)
            $0.field("oversized_warning", oversizedWarning)
            $0.field("requires_jspi", requiresJSPI)
            $0.field("requires_webgpu", requiresWebGPU)
            $0.field("supports_webgl2", supportsWebGL2)
            $0.field("total_bytes", totalBytes)
            $0.field("wasm_asset", wasmAsset)
        }
    }
}

extension SecurityPolicy: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("frame_csp", frameCSP)
            $0.field("iframe_sandbox", iframeSandbox)
            $0.field("meta_csp", metaCSP)
            $0.field("origin_isolation_note", originIsolationNote)
            $0.field("recommended_headers", recommendedHeaders)
            $0.field("referrer_policy", referrerPolicy)
        }
    }
}

extension PreviewManifest: ManifestEncodable {
    func writeJSON(to writer: inout ManifestWriter) {
        writer.object {
            $0.field("actions", actions)
            $0.field("assets", assets)
            $0.field("capabilities", capabilities)
            $0.field("chrome_css", chromeCSS)
            $0.field("diff", diff)
            $0.field("format", format)
            $0.field("handoff", handoff)
            $0.field("interactive", interactive)
            $0.field("notes", notes)
            $0.field("scenario", scenario)
            $0.field("schema_version", schemaVersion)
            $0.field("security", security)
            $0.field("viewport_widths", viewportWidths)
            $0.field("viewports", viewports)
        }
    }
}
