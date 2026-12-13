import Foundation

/// The CPU host needs an element label only if a frame first requests GPU
/// handover. Keep ranges beside the paint stream so the normal instance ABI
/// and the size of each element are unchanged.
final class CpuFrameOwners {
    private struct Span {
        let node: NodeId
        let slot: Int
        var start: Int
        var end: Int
    }

    private var spans: [Span] = []
    private var firstSurface: Span?
    var logGate = NeedsGpuLogGate()
    var reported: Bool { logGate.fallbackLogged || logGate.unavailableLogged }
    private var markedMasks = false
    private var markedPaint = false
    private(set) var presented = false

    init() {
        LaunchMarks.mark("frame.first.layout")
    }

    func begin() -> CpuFrameOwners? {
        guard !logGate.unavailableLogged else { return nil }
        spans.removeAll(keepingCapacity: true)
        firstSurface = nil
        return self
    }

    func record(_ node: NodeId, slot: Int, from start: Int, to end: Int, surface: Bool) {
        guard slot >= 0 else { return }
        let span = Span(node: node, slot: slot, start: start, end: end)
        if surface && firstSurface == nil { firstSurface = span }
        if end > start { spans.append(span) }
    }

    func truncate(at count: Int) {
        while let last = spans.last, last.start >= count { spans.removeLast() }
        if let index = spans.indices.last, spans[index].end > count { spans[index].end = count }
    }

    func layerFolded(at start: Int, primitives: Int = 1) {
        if primitives > 1 {
            for i in spans.indices.reversed() {
                guard spans[i].end > start else { break }
                if spans[i].start > start { spans[i].start -= 1 }
                spans[i].end -= 1
                if spans[i].start == spans[i].end { spans.remove(at: i) }
            }
            return
        }
        if let last = spans.last, last.end == start + 2, last.start <= start + 1 {
            truncate(at: start)
            record(last.node, slot: last.slot, from: start, to: start + 1, surface: false)
        } else {
            truncate(at: start)
        }
    }

    func source(_ reason: NeedsGpu, instance: Int?) -> (slot: Int, node: NodeId)? {
        let owner: Span?
        if let index = instance {
            owner = spans.last { $0.start <= index && index < $0.end }
        } else {
            owner = reason == .nativeSurfaces ? firstSurface : nil
        }
        return owner.map { ($0.slot, $0.node) }
    }

    func masksReady() {
        if !markedMasks {
            markedMasks = true
            LaunchMarks.mark("frame.first.masks")
        }
    }

    func painted() {
        if !markedPaint {
            markedPaint = true
            LaunchMarks.mark("frame.first.painted")
        }
    }

    func didPresent() {
        if !presented {
            presented = true
            LaunchMarks.mark("frame.first.cpu")
        }
    }

    func finishReport() {
        spans = []
        firstSurface = nil
    }
}

extension Runtime {
    func beginCpuPaint() -> CpuFrameOwners? {
        guard rendererKind() == .cpu else {
            if cpuPaintOwners != nil { cpuPaintOwners = nil }
            return nil
        }
        if cpuPaintOwners == nil { cpuPaintOwners = CpuFrameOwners() }
        return cpuPaintOwners?.begin()
    }

    func needsGpuElementLabel(_ reason: NeedsGpu, instance: Int?) -> String? {
        guard let origin = cpuPaintOwners?.source(reason, instance: instance),
              flatNodes.indices.contains(origin.slot), flatNodes[origin.slot].nodeId == origin.node else { return nil }
        var keys: [String] = []
        var slot: Int? = origin.slot
        while let current = slot, flatNodes.indices.contains(current) {
            if let key = flatNodes[current].key, !key.isEmpty { keys.append(key) }
            guard let parent = flatNodes[current].parentIndex, parent < current else { break }
            slot = parent
        }
        return keys.isEmpty ? nil : keys.reversed().joined(separator: "/")
    }

    /// Report the initial fallback and a later terminal failure independently.
    func reportNeedsGpu(_ reason: NeedsGpu, scene: @autoclosure () -> CpuBootScene,
                        firstFrame: Bool, waitsForGpu: Bool,
                        escalation: NeedsGpuEscalation = .escalateAllowSoftware) {
        if cpuPaintOwners == nil { cpuPaintOwners = CpuFrameOwners() }
        guard let owners = cpuPaintOwners, owners.logGate.take(escalation) else { return }
        let scene = scene()
        var cause = scene.needsGpuCause()
        if cause?.reason != reason { cause = scene.hardNeedsGpuCause() }
        if cause?.reason != reason { cause = scene.degraded().blockingNeedsGpuCause() }
        let index = cause?.reason == reason ? cause?.instance : nil
        let path = needsGpuElementLabel(reason, instance: index)
        owners.finishReport()
        CpuFirst.recordNeedsGpuMarks(reason, element: path)
        let env = ProcessInfo.processInfo.environment
        if CpuFirst.needsGpuLogEnabled(gpuLog: env["RUNE_GPU_LOG"], perfWarn: env["RUNE_PERF_WARN"]) {
            RuneStandardIO.error(CpuFirst.formatNeedsGpuLog(reason, element: path,
                firstFrame: firstFrame, waitsForGpu: waitsForGpu) + "\n")
        }
    }
}

extension CpuFirst {
    static func needsGpuLogEnabled(gpuLog: String?, perfWarn: String?) -> Bool {
        [gpuLog, perfWarn].contains { value in
            guard let value else { return false }
            return !value.isEmpty && value != "0"
        }
    }

    static func formatNeedsGpuLog(_ reason: NeedsGpu, element: String?,
                                  firstFrame: Bool, waitsForGpu: Bool) -> String {
        var detail = reason.name
        if let element, !element.isEmpty { detail += ", element " + String(reflecting: element) }
        let frame = firstFrame ? "the first frame" : "a frame"
        let action: String
        switch (firstFrame, waitsForGpu) {
        case (true, true): action = "it waits for the GPU instead of showing a CPU frame"
        case (false, true): action = "starting GPU handover"
        case (true, false): action = "no GPU handover is available on this CPU-only window"
        case (false, false): action = "holding the previous CPU frame (no GPU handover)"
        }
        return "rune: \(frame) needs the GPU (\(detail)); \(action)"
    }

    static func recordNeedsGpuMarks(_ reason: NeedsGpu, element: String?) {
        let name = "cpu_first.needs_gpu"
        LaunchMarks.mark(name)
        guard !LaunchMarks.noted(name) else { return }
        LaunchMarks.note(name, reason.name)
        guard let element, !element.isEmpty else { return }
        var printable = ""
        for scalar in element.unicodeScalars {
            switch scalar {
            case "\"": printable.append("'")
            case "\\": printable.append("/")
            case "\r", "\n", "\t": printable.append(" ")
            default:
                if scalar.properties.generalCategory != .control { printable.unicodeScalars.append(scalar) }
            }
        }
        if !printable.isEmpty { LaunchMarks.note(name + ".element", printable) }
    }
}
