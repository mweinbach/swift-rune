import Foundation
import Rune
#if os(macOS)
import Darwin
@preconcurrency import Metal
#endif

/// Compare one cleared HUD and an optional uniform write through Rune's
/// recording API and the underlying Metal queue. Run an optimized build.
@main
struct RuneMetalDispatchApp {
    static func main() throws {
        #if os(macOS)
        guard let device = MTLCreateSystemDefaultDevice(), let nativeQueue = device.makeCommandQueue() else {
            throw GpuValidationError("No default Metal command queue")
        }
        let queue = MetalUploadQueue(nativeQueue)
        let target = try queue.makeTexture(
            .init(format: .bgra8UnormSrgb, size: .init(width: 720, height: 160)), usage: .renderAttachment)
        let context = GpuPassContext(colorFormats: [.bgra8UnormSrgb])
        let uniforms = try MetalBufferStore(device: device, size: 256, usage: [.uniform, .copyDst])
        let data = Array(repeating: Float(0.5), count: 64)
        guard let raw = uniforms.snapshot().metalBuffer else {
            throw GpuValidationError("No shared Metal uniform buffer")
        }
        var submitted: MTLCommandBuffer?
        defer {
            submitted?.waitUntilCompleted()
            _ = queue.poll(wait: true)
            withExtendedLifetime((raw, target)) {}
        }

        func descriptor() -> MTLRenderPassDescriptor {
            let pass = MTLRenderPassDescriptor()
            let color = pass.colorAttachments[0]!
            color.texture = target.texture
            color.loadAction = .clear
            color.clearColor = MTLClearColor(red: 0, green: 0, blue: 0.2, alpha: 0.4)
            color.storeAction = .store
            return pass
        }

        func frame(viaRune: Bool, writes: Int, bytes: UnsafeRawBufferPointer) throws {
            queue.pace(surfaceID: 1)
            if viaRune {
                let commands = try queue.makeRecording()
                try commands.withRenderPass(descriptor(), context: context, label: "HUD", targets: [target]) { _ in }
                for _ in 0..<writes { try queue.writeBuffer(uniforms, data: bytes) }
                _ = try queue.submit([commands], surfaceID: 1)
            } else {
                guard let buffer = nativeQueue.makeCommandBufferWithUnretainedReferences(),
                      let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor()) else {
                    throw GpuValidationError("Metal could not open a direct clear pass")
                }
                encoder.label = "HUD"
                encoder.endEncoding()
                for _ in 0..<writes {
                    raw.contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
                }
                let ticket = queue.retirement.submit(surfaceID: 1)
                buffer.addCompletedHandler { [retirement = queue.retirement] completed in
                    let failure = completed.status == .error
                        ? completed.error?.localizedDescription ?? "Direct Metal pass failed" : nil
                    retirement.markCompleted(ticket, error: failure)
                }
                submitted = buffer
                buffer.commit()
            }
        }

        func measure(viaRune: Bool, writes: Int) throws -> Double {
            let count = 3_000
            return try data.withUnsafeBytes { bytes in
                for _ in 0..<200 { try autoreleasepool { try frame(viaRune: viaRune, writes: writes, bytes: bytes) } }
                let start = try instructions()
                for _ in 0..<count { try autoreleasepool { try frame(viaRune: viaRune, writes: writes, bytes: bytes) } }
                let end = try instructions()
                submitted?.waitUntilCompleted()
                _ = queue.poll(wait: true)
                if let message = queue.retirement.lostReason { throw GpuValidationError(message) }
                return Double(end - start) / Double(count) / 1_000
            }
        }

        var rounds = Array(repeating: [Double](), count: 4)
        for _ in 0..<4 {
            for writes in 0...1 {
                rounds[2 * writes].append(try measure(viaRune: true, writes: writes))
                rounds[2 * writes + 1].append(try measure(viaRune: false, writes: writes))
            }
        }
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return (sorted[1] + sorted[2]) * 0.5
        }
        for writes in 0...1 {
            let runeRounds = rounds[2 * writes], metalRounds = rounds[2 * writes + 1]
            let rune = median(runeRounds), metal = median(metalRounds)
            print(String(format: "writes=%d  kinstr/frame  Rune %.1f  direct %.1f  overhead %.1f",
                         writes, rune, metal, rune - metal))
            print("  Rune rounds \(runeRounds)\n  Metal rounds \(metalRounds)")
        }
        #else
        print("The Metal dispatch benchmark requires macOS and a Metal GPU.")
        #endif
    }

    #if os(macOS)
    private static func instructions() throws -> UInt64 {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        guard result == 0 else { throw GpuValidationError("Could not read process instructions") }
        return usage.ri_instructions
    }
    #endif
}
