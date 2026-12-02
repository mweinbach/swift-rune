import Foundation
import RuneMotion

// MARK: - Live Background Verification & QA Gates (`MotionGate`, A11y, Contrast, LiveOnly, Chrome)

/// Severity level for an automated QA finding surfaced in the live Playground / CLI runner.
public enum PlaygroundQASeverity: String, Sendable, Equatable, Codable {
    case info
    case warning
    case error
}

/// One actionable finding produced by `PlaygroundQAGates.audit(...)`.
public struct PlaygroundQAFinding: Sendable, Equatable, Codable, CustomStringConvertible {
    /// Gate identifier (e.g., `"motion"`, `"duplicate-key"`, `"a11y"`, `"contrast"`, `"chrome-overlap"`, `"live-only"`).
    public var gate: String
    public var severity: PlaygroundQASeverity
    public var element: String
    /// Optional 0-based frame index for jump-to-frame in `RewindScrubber`.
    public var frame: Int?
    public var detail: String

    public init(
        gate: String,
        severity: PlaygroundQASeverity,
        element: String,
        frame: Int? = nil,
        detail: String
    ) {
        self.gate = gate
        self.severity = severity
        self.element = element
        self.frame = frame
        self.detail = detail
    }

    public var description: String {
        let framePart = frame.map { " @f\($0)" } ?? ""
        return "[\(severity.rawValue.uppercased())/\(gate)] \(element)\(framePart): \(detail)"
    }
}

/// Aggregated report returned by `PlaygroundQAGates.audit(...)` after hot reload or manual QA check.
public struct PlaygroundQAReport: Sendable, Equatable, Codable {
    public var findings: [PlaygroundQAFinding]
    public var motionFindingCount: Int
    public var duplicateKeyCount: Int
    public var a11yIssueCount: Int
    public var contrastIssueCount: Int
    public var chromeOverlapCount: Int
    public var liveOnlyCheckCount: UInt64
    public var frameCount: Int
    public var meanFrameMs: Float
    public var maxFrameMs: Float
    public var passed: Bool

    public init(
        findings: [PlaygroundQAFinding],
        motionFindingCount: Int,
        duplicateKeyCount: Int,
        a11yIssueCount: Int,
        contrastIssueCount: Int,
        chromeOverlapCount: Int,
        liveOnlyCheckCount: UInt64,
        frameCount: Int,
        meanFrameMs: Float,
        maxFrameMs: Float,
        passed: Bool
    ) {
        self.findings = findings
        self.motionFindingCount = motionFindingCount
        self.duplicateKeyCount = duplicateKeyCount
        self.a11yIssueCount = a11yIssueCount
        self.contrastIssueCount = contrastIssueCount
        self.chromeOverlapCount = chromeOverlapCount
        self.liveOnlyCheckCount = liveOnlyCheckCount
        self.frameCount = frameCount
        self.meanFrameMs = meanFrameMs
        self.maxFrameMs = maxFrameMs
        self.passed = passed
    }

    public var badgeText: String {
        if passed {
            return String(format: "QA OK · %.1fms", meanFrameMs)
        }
        let errors = findings.filter { $0.severity == .error }.count
        let warns = findings.filter { $0.severity == .warning }.count
        if errors > 0 {
            return "QA \(errors) err · \(warns) warn"
        }
        return "QA \(warns) warn"
    }
}

/// Automated background UI regression gates combining Rune's 34 `MotionGate` rules, duplicate-key
/// detection, accessibility tree auditing, WCAG 2.1 contrast checking, macOS `--chrome` traffic-light
/// overlap checks, `Tx.liveOnly` freshness tracking, and frame-time budgets.
public enum PlaygroundQAGates {

    /// WCAG 2.1 relative luminance for a Rune linear-RGB `Color` (`Color.r/g/b` are linear).
    @inline(__always)
    public static func relativeLuminance(_ color: Color) -> Float {
        let r = min(max(color.r, 0), 1)
        let g = min(max(color.g, 0), 1)
        let b = min(max(color.b, 0), 1)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// WCAG 2.1 contrast ratio `(L1 + 0.05) / (L2 + 0.05)` in `[1.0, 21.0]`.
    @inline(__always)
    public static func contrastRatio(_ fg: Color, _ bg: Color) -> Float {
        let l1 = relativeLuminance(fg)
        let l2 = relativeLuminance(bg)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// Runs all configured QA gates against `runtime` and optionally populates a `RewindRecorder`
    /// so any `MotionGate` finding's `frame` index can be scrubbed directly in `RewindScrubber`.
    public static func audit<State>(
        runtime rt: Runtime<State>,
        playDuration: Double = 0.25,
        hz: Double = 60.0,
        runMotionGate: Bool = true,
        checkChromeOverlap: Bool = true,
        minContrastRatio: Float = 3.0,
        recorder: RewindRecorder? = nil
    ) -> PlaygroundQAReport {
        rt.checkLiveOnly(true)

        var findings: [PlaygroundQAFinding] = []
        var motionCount = 0
        var frameTimesMs: [Float] = []

        if runMotionGate && playDuration > 0 {
            let runner = MotionGateRun(rt, hz: hz)
            let steps = max(1, Int((playDuration * hz).rounded()))
            for _ in 0..<steps {
                runner.step()
                if let rec = recorder {
                    let snaps = rt.elements().map { info in
                        let r = info.rect.count >= 4
                            ? MotionRect.fromXYWH(info.rect[0], info.rect[1], info.rect[2], info.rect[3])
                            : MotionRect.zero
                        return RewindElementSnapshot(key: info.key ?? info.path, rect: r, opacity: info.opacity)
                    }
                    rec.recordFrame(at: rt.currentTime, elements: snaps)
                }
            }
            frameTimesMs = runner.rec.frameCpuMs
            let motionFindings = runner.finish()
            motionCount = motionFindings.count
            for mf in motionFindings {
                findings.append(PlaygroundQAFinding(
                    gate: "motion",
                    severity: .error,
                    element: mf.element,
                    frame: mf.frame,
                    detail: "[\(mf.kind)] \(mf.detail)"
                ))
            }
        } else {
            let t0 = RuneExecutionContext.hostUptime
            _ = rt.frame(at: rt.currentTime)
            let ms = Float(max(0.0, RuneExecutionContext.hostUptime - t0) * 1000.0)
            frameTimesMs = [ms]
        }

        let elements = rt.elements()

        // 1. Duplicate sibling keys (`#dup` disambiguation emitted by Runtime).
        var duplicateKeyCount = 0
        for el in elements where (el.key?.contains("#dup") ?? false) || el.path.contains("#dup") {
            duplicateKeyCount += 1
            findings.append(PlaygroundQAFinding(
                gate: "duplicate-key",
                severity: .error,
                element: el.path,
                detail: "Duplicate sibling key detected (\(el.key ?? el.path))"
            ))
        }

        // 2. Accessibility audit (missing labels & zero-area interactive targets).
        var a11yIssueCount = 0
        let a11yRoot = rt.accessibilitySnapshot()
        auditA11yNode(a11yRoot, findings: &findings, issueCount: &a11yIssueCount)

        // 3. WCAG contrast check for text elements rendered directly on an explicit opaque fill.
        var contrastIssueCount = 0
        if minContrastRatio > 1.0 {
            let elementByIndex = elements
            for el in elements {
                guard let textColor = el.textColor,
                      let content = el.text, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      textColor.a > 0.85,
                      el.opacity > 0.5 else {
                    continue
                }
                // Find closest ancestor (or self) with an opaque background fill.
                var bg: Color? = (el.fill.a > 0.85) ? el.fill : nil
                var cursor = el.parentIndex
                var depth = 0
                while bg == nil, let idx = cursor, elementByIndex.indices.contains(idx), depth < 16 {
                    let parent = elementByIndex[idx]
                    if parent.fill.a > 0.85 {
                        bg = parent.fill
                        break
                    }
                    cursor = parent.parentIndex
                    depth += 1
                }
                if let bg {
                    let ratio = contrastRatio(textColor, bg)
                    if ratio < minContrastRatio {
                        contrastIssueCount += 1
                        findings.append(PlaygroundQAFinding(
                            gate: "contrast",
                            severity: .warning,
                            element: el.key ?? el.path,
                            detail: String(
                                format: "Contrast ratio %.2f:1 below %.1f:1 (fg %@ on bg %@)",
                                ratio, minContrastRatio, textColor.hex(), bg.hex()
                            )
                        ))
                    }
                }
            }
        }

        // 4. macOS `--chrome` traffic-light safe-zone overlap check.
        var chromeOverlapCount = 0
        let inset = rt.cxSettings.titlebarInset
        if checkChromeOverlap && inset > 0 {
            let trafficW: Float = 78.0
            for el in elements where !el.inert && el.opacity > 0.05 && el.rect.count >= 4 {
                let isInteractive = isInteractiveRole(el.role) || el.focusable
                guard isInteractive else { continue }
                let rx = el.rect[0], ry = el.rect[1], rw = el.rect[2], rh = el.rect[3]
                if rw > 0 && rh > 0 && rx < trafficW && ry < inset && (rx + rw) > 0 && (ry + rh) > 0 {
                    chromeOverlapCount += 1
                    findings.append(PlaygroundQAFinding(
                        gate: "chrome-overlap",
                        severity: .warning,
                        element: el.key ?? el.path,
                        detail: String(
                            format: "Interactive control overlaps window traffic-light region (%.0f, %.0f, %.0f×%.0f) inside titlebar inset %.0fpt",
                            rx, ry, rw, rh, inset
                        )
                    ))
                }
            }
        }

        let meanMs: Float = frameTimesMs.isEmpty ? 0 : (frameTimesMs.reduce(0, +) / Float(frameTimesMs.count))
        let maxMs: Float = frameTimesMs.max() ?? 0
        let hasError = findings.contains { $0.severity == .error }

        return PlaygroundQAReport(
            findings: findings,
            motionFindingCount: motionCount,
            duplicateKeyCount: duplicateKeyCount,
            a11yIssueCount: a11yIssueCount,
            contrastIssueCount: contrastIssueCount,
            chromeOverlapCount: chromeOverlapCount,
            liveOnlyCheckCount: rt.liveChecks,
            frameCount: frameTimesMs.count,
            meanFrameMs: meanMs,
            maxFrameMs: maxMs,
            passed: !hasError
        )
    }

    private static func isInteractiveRole(_ role: ElementRole) -> Bool {
        switch role {
        case .button, .textInput, .checkbox, .slider, .switchControl, .tab, .link, .combobox, .menuItem, .radio:
            return true
        default:
            return false
        }
    }

    private static func auditA11yNode(
        _ node: AccessibilityNode,
        findings: inout [PlaygroundQAFinding],
        issueCount: inout Int
    ) {
        if isInteractiveRole(node.role) && !node.isDisabled {
            let trimmedLabel = node.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let trimmedValue = node.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmedLabel.isEmpty && trimmedValue.isEmpty {
                issueCount += 1
                findings.append(PlaygroundQAFinding(
                    gate: "a11y",
                    severity: .warning,
                    element: node.id,
                    detail: "Interactive \(node.role) is missing an accessibility label"
                ))
            }
            if node.frame.width <= 0 || node.frame.height <= 0 {
                issueCount += 1
                findings.append(PlaygroundQAFinding(
                    gate: "a11y",
                    severity: .warning,
                    element: node.id,
                    detail: "Interactive \(node.role) has zero hit-test area (\(node.frame.width)×\(node.frame.height))"
                ))
            }
        }
        for child in node.children {
            auditA11yNode(child, findings: &findings, issueCount: &issueCount)
        }
    }
}
