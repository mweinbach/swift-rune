import Foundation
import Testing
@testable import Rune
#if canImport(Metal)
@preconcurrency import Metal
#endif

@Suite("GPU device errors and retirement callbacks")
struct GpuDeviceErrorTests {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String] = []
        func append(_ value: String) { lock.withLock { entries.append(value) } }
        var values: [String] { lock.withLock { entries } }
    }

    @Test func scopedErrorsNeverReachTheUncapturedHandler() throws {
        let scopes = GpuErrorScopeStack(), heard = Log()
        scopes.setUncapturedErrorHandler { [weak scopes] error in
            heard.append(error.description)
            scopes?.setUncapturedErrorHandler(nil)
        }
        let seen = try scopes.withErrorScopes {
            let skipped: UInt64? = try scopes.checked("create_query_set") {
                try GpuQueryCheck.validateCount(0)
            }
            #expect(skipped == nil)
            let resource: Int? = try scopes.checked("create_buffer") {
                throw GpuCapturedError.outOfMemory("no storage")
            }
            #expect(resource == nil)
            let state: Int? = try scopes.checked("make_pipeline") {
                throw MetalShaderError("driver failure", kind: .compiler)
            }
            #expect(state == nil)
        }
        #expect(seen.errors.validation?.filter == .validation)
        #expect(seen.errors.memory == .outOfMemory("create_buffer: no storage"))
        #expect(seen.errors.internal == .internal("make_pipeline: driver failure"))
        #expect(heard.values.isEmpty)
        let unsupported: UInt64? = try scopes.checked("draw") {
            throw GpuValidationError("indirect draw count unavailable")
        }
        #expect(unsupported == nil)
        #expect(heard.values.count == 1)
        #expect(heard.values.first?.contains("draw: indirect draw count unavailable") == true)
        #expect(throws: GpuValidationError("no scope")) {
            try scopes.checked("unobserved") { () -> Int in throw GpuValidationError("no scope") }
        }
    }

    @Test func invalidShaderAndItsDependentPipelineReachTheHandler() throws {
        let scopes = GpuErrorScopeStack(), log = Log()
        scopes.setUncapturedErrorHandler { log.append($0.description) }
        let module = MetalShaderIR(label: "input", wgsl: "@compute @workgroup_size(1) fn bad() { let a = missing; }",
                                   constants: nil, scopes: scopes)
        let handle = try MetalPipelineFactory().createComputePipeline(
            label: "compute", module: module, scopes: scopes).get()
        #expect(!handle.isValid)
        #expect(log.values.count == 2)
        #expect(log.values.allSatisfy { $0.contains("missing") })
        let captured = scopes.withErrorScopes {
            MetalPipelineFactory().createRenderPipeline(vertex: module, scopes: scopes)
        }
        #expect(captured.errors.validation != nil && captured.errors.internal == nil)
        #expect(log.values.count == 2)
    }

    @Test func commandFailurePrecedesMappingsAndCompletionEvenOnReentry() {
        let queue = MetalCommandRetirementQueue(), log = Log()
        queue.setDeviceLostCallback { [weak queue] reason, message in
            log.append("\(reason.rawValue) \(message)")
            queue?.poll()
            log.append("loss returned")
        }
        let serial = queue.submit(surfaceID: 5)
        queue.mapAfterWork { log.append($0 ? "before succeeded" : "before failed") }
        queue.onSubmittedWorkDone { log.append("done") }
        queue.markCompleted(serial, error: "GPU reset")
        queue.reap()
        #expect(queue.lostReason == "GPU reset")
        #expect(log.values.isEmpty)
        queue.poll()
        queue.destroy()
        queue.mapAfterWork { log.append($0 ? "late succeeded" : "late failed") }
        #expect(log.values == ["unknown GPU reset", "loss returned", "before failed", "done", "late failed"])
        queue.setDeviceLostCallback { reason, message in log.append("\(reason.rawValue) \(message)") }
        #expect(log.values.last == "unknown GPU reset")
        #expect(queue.isEmpty)
    }

    @Test func destructionPreservesInFlightStorageAndFailsWaitersOnce() throws {
        let queue = MetalCommandRetirementQueue(), log = Log()
        let storage = MetalResourceUseCounter()
        let serial = queue.submit(keep: [storage], surfaceID: 4)
        queue.setDeviceLostCallback { reason, message in log.append("\(reason.rawValue) \(message)") }
        queue.mapAfterWork { log.append($0 ? "mapped" : "failed") }
        queue.destroy()
        queue.destroy()
        #expect(log.values == ["destroyed Device was destroyed.", "failed"])
        #expect(storage.activeCount == 1)
        #expect(queue.oldestInFlight(surfaceID: 4) == nil)
        #if !os(WASI)
        #expect(try queue.wait(for: serial, timeout: 0) == .waitSucceeded)
        #endif
        queue.markCompleted(serial, error: "late reset")
        queue.poll()
        #expect(queue.lostReason == "Device was destroyed.")
        #expect(storage.activeCount == 0)
        #expect(queue.isEmpty)
    }

    #if canImport(Metal)
    @Test func observedNativeAllocationAndUseAfterDestroy() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        let uploads = MetalUploadQueue(queue)
        let checked = try uploads.errorScopes.withErrorScopes {
            let resource = try uploads.checked("oversize") { producer in
                try MetalBufferStore(device: producer.device, size: Int.max, usage: .copyDst)
            }
            #expect(resource == nil)
            uploads.destroy()
            #expect(try uploads.checked("record") { try $0.makeRecording() } == nil)
        }
        #expect(checked.errors.memory?.filter == .outOfMemory)
        #expect(checked.errors.validation == nil)
        #expect(checked.errors.internal != nil)
    }
    #endif
}
