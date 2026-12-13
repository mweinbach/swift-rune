import Foundation
import Rune
import RuneEmbed

/// The desktop transport reads newline-delimited HostCommand JSON from stdin.
/// The browser loads the same executable as a per-canvas WASI reactor.
@main
enum EmbedHost {
    @MainActor static func main() throws {
        #if os(WASI)
        if let canvas = Bridge.canvasID {
            Bridge.host = try mountCanvas(canvas, options: Bridge.options)
        } else {
            let (app, handle) = buildApp()
            Bridge.host = handle
            try app.run()
        }
        #elseif os(macOS) || os(Linux) || os(Windows)
        if CommandLine.arguments.contains("--headless") {
            let host = HeadlessEmbed()
            host.setOnEvent(writeEvent)
            while let line = readLine() {
                if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                do {
                    guard try host.dispatch(parseCommandJSON(line)) else { return }
                    host.frame()
                    host.frame()
                } catch { writeEvent(.error(message: String(describing: error))) }
            }
            host.unmount()
        } else {
            let (app, handle) = buildApp()
            handle.setOnEvent(writeEvent)
            Thread.detachNewThread {
                while let line = readLine() {
                    do {
                        guard try dispatchNDJSONLine(line, to: handle) else { return }
                    } catch { writeEvent(.error(message: String(describing: error))) }
                }
                handle.unmount()
            }
            try app.run()
        }
        #else
        let (app, _) = buildApp()
        try app.run()
        #endif
    }

    #if os(macOS) || os(Linux) || os(Windows)
    static func writeEvent(_ event: EmbedEvent) {
        guard let output = try? encodeEventJSON(event) else { return }
        FileHandle.standardOutput.write(Data((output + "\n").utf8))
    }
    #endif
}
