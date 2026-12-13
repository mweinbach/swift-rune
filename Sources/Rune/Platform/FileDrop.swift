import Foundation
import RuneMotion

/// Logical host events in unzoomed window points. A path-only source that reports
/// one file at a time can batch adjacent events before the next input dispatch.
internal enum FileStep: Equatable, Sendable {
    case enter([URL], at: Vec2?, meta: FileDragMeta = .copyDefault)
    case enterText(at: Vec2, meta: FileDragMeta = .copyDefault)
    case enterFilesAndText([URL], at: Vec2, meta: FileDragMeta = .copyDefault)
    case move(Vec2, meta: FileDragMeta? = nil)
    case drop([URL], at: Vec2?, meta: FileDragMeta = .copyDefault)
    case dropText(String, at: Vec2, meta: FileDragMeta = .copyDefault)
    case dropFilesAndText([URL], text: String, at: Vec2, meta: FileDragMeta = .copyDefault)
    case leave
}

internal struct FileDrop {
    static let sampleInterval: Double = 0.016
    var steps: [FileStep] = []
    var pointer: DropPointer?
    var point: Vec2?

    mutating func file(_ path: URL, drop: Bool) {
        switch steps.last {
        case .enter(let urls, nil, .copyDefault) where !drop:
            steps[steps.count - 1] = .enter(urls + [path], at: nil)
        case .drop(let urls, nil, .copyDefault) where drop:
            steps[steps.count - 1] = .drop(urls + [path], at: nil)
        default:
            steps.append(drop ? .drop([path], at: nil) : .enter([path], at: nil))
        }
    }

    /// Dispatch a batch under one input scope. Explicit positions use window points,
    /// sampled positions are already converted to view points by DropPointer.
    @discardableResult
    mutating func dispatchSteps<State>(
        _ runtime: Runtime<State>, _ batch: [FileStep], at now: Double,
        enterAt: (inout FileDrop) -> Vec2? = { _ in nil },
        dropAt: (inout FileDrop) -> Vec2? = { _ in nil }
    ) -> Bool {
        guard !batch.isEmpty else { return false }
        return runtime.hostInput(.pointer) {
            var queued = false
            for step in batch {
                switch step {
                case .enter(let urls, let position, let meta):
                    let pt = position.map(runtime.inputPoint(fromWindow:)) ?? enterAt(&self) ?? runtime.pointer()
                    runtime.dragPayload(.paths(urls), at: pt, meta: meta, at: now)
                case .enterText(let position, let meta):
                    runtime.dragPayload(.text, at: runtime.inputPoint(fromWindow: position), meta: meta, at: now)
                case .enterFilesAndText(let urls, let position, let meta):
                    runtime.dragPayload(.pathsAndText(urls), at: runtime.inputPoint(fromWindow: position), meta: meta, at: now)
                case .move(let position, let meta):
                    queued = runtime.dragPayloadTo(runtime.inputPoint(fromWindow: position), meta: meta, at: now) || queued
                    continue
                case .drop(let urls, let position, let meta):
                    InputTime.PersonInput.drop.arrived()
                    let pt = position.map(runtime.inputPoint(fromWindow:)) ?? dropAt(&self) ?? runtime.pointer()
                    runtime.dropPayload(.paths(urls), at: pt, meta: meta, at: now)
                case .dropText(let text, let position, let meta):
                    InputTime.PersonInput.drop.arrived()
                    runtime.dropPayload(.text(text), at: runtime.inputPoint(fromWindow: position), meta: meta, at: now)
                case .dropFilesAndText(let urls, let text, let position, let meta):
                    InputTime.PersonInput.drop.arrived()
                    runtime.dropPayload(.pathsAndText(urls, text), at: runtime.inputPoint(fromWindow: position), meta: meta, at: now)
                case .leave:
                    pointer = nil
                    point = nil
                    runtime.dragFilesLeave(at: now)
                }
                queued = true
            }
            return queued
        }
    }
}
