/// A software renderer has no device upload stream. Renderer backends that
/// maintain a persistent upload shadow expose its cumulative counters.
protocol FrameUploadStatistics {
    func uploadFastPathSnapshot() -> UploadFastPathSnapshot?
}

#if canImport(CRuneGL)
extension PortableGLRenderer: FrameUploadStatistics {}
#endif
#if canImport(Metal) && canImport(QuartzCore)
extension MetalRenderer: FrameUploadStatistics {}
#endif

extension Runtime {
    public func fastPathRemountSnapshot() -> RemountFastPathSnapshot {
        RemountFastPathSnapshot(producerID: runtimeId, bounded: virtualRemountDiagnostics.bounded,
                                blockers: virtualRemountDiagnostics.blockers)
    }
}

extension OffscreenGPURenderer: FrameUploadStatistics {
    func uploadFastPathSnapshot() -> UploadFastPathSnapshot? {
        #if canImport(Metal)
        return metal.uploadFastPathSnapshot()
        #elseif canImport(CRuneOffscreenGL)
        return gl.uploadFastPathSnapshot()
        #else
        return nil
        #endif
    }
}

extension FrameReports {
    func captureFastPaths(runtime: Runtime<State>, renderer: (any FrameUploadStatistics)? = nil) {
        guard let target = obsFastPathTarget else { return }
        deliverFastPaths(FrameFastPaths(gateEpoch: target.epoch, seq: target.seq,
                                        remount: runtime.fastPathRemountSnapshot(),
                                        upload: renderer?.uploadFastPathSnapshot(),
                                        damage: (renderer as? any FrameGpuRenderer)?.frameGpuTelemetry?.damage))
    }
}
