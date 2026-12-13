import Foundation
import Rune

#if os(WASI)
private func probeLog(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

precondition(Recorder.supported())
let config = RecorderConfig(.opusWebM).sampleRate(48_000).deviceId(" fixture\0 ")
let recorder = try Recorder.withConfig("/browser-probe.webm", config)
recorder.setWaker {
    probeLog("recorder-state \(recorder.state())")
    if let take = recorder.recording() { probeLog("saved \(take.path) \(take.duration)") }
}
var spec = AppSpec<Recorder>(title: "Browser recorder", size: Vec2(40, 40), state: recorder) { _, _ in
    el().sizeFull().bg(.black)
}
spec.onKey = { recorder, event, _ in
    switch event.key {
    case .text("s"):
        recorder.start()
        precondition(recorder.recording() == nil)
    case .text("p"): recorder.pause()
    case .text("r"): recorder.resume()
    case .text("x"): recorder.cancel()
    case .text("a"):
        let rec = recorder
        rec.stopAsync { result in
            switch result {
            case .success(let saved):
                precondition(rec.state() == .stopped && rec.recording() == saved)
                probeLog("callback \(saved.path)")
            case .failure(let error): probeLog("callback failed \(error)")
            }
        }
    case .text("q"):
        if case .failure(let message) = recorder.stop() { probeLog("synchronous \(message)") }
    default: return false
    }
    return true
}
try RuneApp.run(spec)
#else
print("Build rune-recorder-probe for WASI and open the recorder-wasi browser fixture.")
#endif
