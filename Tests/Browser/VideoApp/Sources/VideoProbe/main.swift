import Foundation
import Rune

#if os(WASI)
func logVideo(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

// Recorder startup with a synthetic track is exercised in the recorder-wasi fixture.
// This video probe must never trigger a real microphone permission prompt.
precondition(Recorder.supported())

// A two-second muted WebM with eight solid green VP8 frames, 32 × 24.
// ffmpeg -f lavfi -i color=c=0x20CF53:s=32x24:r=4:d=2 -c:v libvpx -threads 1 -fflags +bitexact -flags:v +bitexact green.webm
let data = Data(base64Encoded: "GkXfo59ChoEBQveBAULygQRC84EIQoKEd2VibUKHgQJChYECGFOAZwEAAAAAAAJoEU2bdLpNu4tTq4QVSalmU6yBoU27i1OrhBZUrmtTrIHGTbuMU6uEElTDZ1OsggETTbuMU6uEHFO7a1OsggJS7AEAAAAAAABZAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVSalmoCrXsYMPQkBNgIRMYXZmV0GETGF2ZkSJiECfQAAAAAAAFlSua8iuAQAAAAAAAD/XgQFzxYgAAAAAAAAAAZyBACK1nIN1bmSIgQCGhVZfVlA4g4EBI+ODhA7msoDgkLCBILqBGJqBAlWwhFW5gQESVMNn0HNzzWPAi2PFiAAAAAAAAAABZ8iYRaOHRU5DT0RFUkSHi0xhdmMgbGlidnB4Z8ihRaOIRFVSQVRJT05Eh5MwMDowMDowMi4wMDAwMDAwMDAAH0O2dUDk54EAo76BAACA0AIAnQEqIAAYAABHCIWFiIWEiAICAnWqA/gCCCEIPQD+7JeP/dPXtPXtPX8wf/8Iy/hGX8Iy/+DrAKOVgQD6ALEBAAUQrAAYABhYL/QACHAAo5WBAfQAsQEABRCsABgAGFgv9AAIcACjlYEC7gCxAQAFEKwAGAAYWC/0AAhwAKOVgQPoALEBAAUQrAAYABhYL/QACHAAo5WBBOIAsQEABRCsABgAGFgv9AAIcACjlYEF3ACxAQAFEKwAGAAYWC/0AAhwAKOVgQbWALEBAAUQEBRgAGFgv9AAIcAAHFO7a5G7j7OBALeK94EB8YIBaPCBAw==")!
let player = Player.stream(.fromBytes(data, mime: "video/webm", ext: "webm"), playing: true, looping: true)
player.addTextTrack("/Tests/Browser/VideoApp/fixture.vtt", language: "en", label: "English")
logVideo("video-element \(player.jsElement ?? 0) track \(player.activeTextTrack ?? 0)")
player.setWaker { [weak player] in
    guard let player else { return }
    if let (w, h) = player.size {
        logVideo("video-ready \(w)x\(h)")
    }
    if let cue = player.activeTextCue { logVideo("video-cue \(cue)") }
    if case let .failed(reason) = player.state { logVideo("video-error \(reason)") }
}

let spec = AppSpec<Player>(title: "Browser video", size: Vec2(32, 24), state: player) { player, _ in
    el().sizeFull().bg(.black).video(player)
}
try RuneApp.run(spec)
#else
print("Build rune-video-probe for WASI and open the video-wasi browser fixture.")
#endif
