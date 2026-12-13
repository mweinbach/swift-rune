import Foundation
import RunePreview

extension PreviewCommand {
    func assemble(_ head: PreviewSide, baseline: PreviewSide, actions: [ActionStep], interactive: InteractiveInput?) throws -> RenderedBundle {
        let metadata = GitMetadata(
            baselineRev: git.baselineRev ?? baseline.revision,
            headRev: git.headRev ?? (automaticGit ? head.revision ?? CLIProcess.gitRevision() : nil),
            baselineRef: git.baselineRef ?? baseline.ref,
            headRef: git.headRef ?? head.ref
        )
        let scenario = ScenarioMetadata(story: story, title: title, variant: variant, fixtureID: fixtureID,
                                        fontPackID: fontPackID, seed: seed, virtualClock: virtualClock,
                                        theme: theme, scale: scale, heightPx: height, git: metadata)
        var notes: [String] = []
        // These manifest strings are part of the cross-language bundle digest.
        if head.live && !actions.isEmpty {
            notes.append("Action script attached as declared metadata only; live `--html` capture exports the settled initial scene without executing `--script` steps.")
        }
        if head.live {
            notes.append("Fixture ID, font pack ID, seed, and virtual clock are recorded as declared scenario metadata; `--html` does not override app fonts, RNG seed, or clock automatically.")
        }
        if !baseline.missingWidths.isEmpty {
            notes.append("Baseline preview bundle omitted requested viewport width(s) \(baseline.missingWidths); those widths are shown head-only.")
        }
        var viewports: [ViewportInput] = []
        var measurements: [HandoffMeasurement] = []
        for width in head.frames.keys.sorted() {
            guard let current = head.frames[width] else { continue }
            let prior = baseline.frames[width]
            if let handoff {
                measurements.append(HandoffMeasurement(
                    viewportWidthPx: width, fontPackID: fontPackID, visualDisplacementPx: handoff,
                    note: "Caller-supplied visual handoff displacement for this declared story, viewport, and font pack; browser CLS not measured separately."
                ))
            }
            viewports.append(ViewportInput(
                widthPx: width, heightPx: current.height, headHTML: current.html, headCSS: current.css,
                headNodes: current.nodes, headStill: current.still, baselineHTML: prior?.html,
                baselineCSS: prior?.css, baselineNodes: prior?.nodes, baselineStill: prior?.still,
                omittedInputNodes: current.omittedInput, omittedSecureNodes: current.omittedSecure
            ))
        }
        return try buildBundle(PreviewBuildInput(scenario: scenario, viewports: viewports, actions: actions,
                                                 handoff: measurements, interactive: interactive, notes: notes))
    }

    func summary(_ manifest: PreviewManifest, directory: String, verified: Bool) throws -> String {
        let diff = manifest.diff
        if json {
            var summary: [String: Any] = [
                "story": manifest.scenario.story, "viewport_widths": manifest.viewportWidths,
                "has_baseline": diff.hasBaseline, "asset_count": manifest.assets.count,
                "interactive_available": manifest.capabilities.interactiveAvailable,
                "requires_jspi": manifest.capabilities.requiresJSPI,
            ]
            if verified {
                summary["verified"] = true
                summary["bundle_dir"] = directory
                summary["format"] = manifest.format
                summary["schema_version"] = manifest.schemaVersion
            } else {
                summary["out_dir"] = directory
                summary["index"] = (directory as NSString).appendingPathComponent("index.html")
                summary["manifest"] = (directory as NSString).appendingPathComponent("manifest.json")
                summary["changed_viewports"] = diff.changedViewports
                summary["identical_viewports"] = diff.identicalViewports
                summary["static_transfer_bytes"] = diff.staticTransferBytes
                summary["interactive_transfer_bytes"] = diff.interactiveTransferBytes
                summary["reused_asset_count"] = diff.reusedAssetCount
                summary["reused_asset_bytes"] = diff.reusedAssetBytes
                summary["oversized_interactive_warning"] = manifest.interactive?.oversizedWarning ?? false
            }
            return try CLIJSON.encode(summary)
        }
        let title = manifest.scenario.story.debugDescription
        if verified {
            return "rune preview: verified \(directory) (story \(title), \(manifest.viewports.count) viewport(s), \(manifest.assets.count) hashed asset(s))"
        }
        let change = diff.hasBaseline ? "\(diff.changedViewports) changed / \(diff.identicalViewports) identical" : "head-only (no baseline)"
        var activation = "static-only"
        if let assets = manifest.interactive {
            activation = "on-demand \(formatBytes(assets.totalBytes))"
            if assets.requiresJSPI { activation += ", requires JSPI" }
            if assets.oversizedWarning { activation += " [warning: > 2 MiB]" }
        }
        return "rune preview: wrote \(directory) (story \(title), widths \(manifest.viewportWidths), \(change), static \(formatBytes(diff.staticTransferBytes)), deduplicated \(formatBytes(diff.reusedAssetBytes)), interactive: \(activation))"
    }
}
