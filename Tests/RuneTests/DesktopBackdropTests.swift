import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Scripted virtual displays and desktop scaling", .serialized)
struct DesktopBackdropTests {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rune-backdrop-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var bands: [UInt8] {
        let row: [UInt8] = (0..<12).flatMap { x in
            x < 4 ? [255, 0, 0, 255] : x < 8 ? [0, 255, 0, 255] : [0, 0, 255, 255]
        }
        return Array(repeating: row, count: 4).flatMap { $0 }
    }

    @Test func resizeClampsToTheCropAndFlattensAfterResampling() {
        let green = DesktopComposite.fitBackdrop(rgba: bands, width: 12, height: 4, targetSize: (17, 17))
        #expect(green == Array(repeating: [0, 255, 0, 255] as [UInt8], count: 17 * 17).flatMap { $0 })
        // Sample straight red (transparent) and blue (opaque) at the center.
        // The interpolated purple at half alpha is then flattened over black.
        let source: [UInt8] = [255, 0, 0, 0, 0, 0, 255, 255]
        let px = DesktopComposite.fitBackdrop(rgba: source, width: 2, height: 1, targetSize: (5, 2))
        #expect(px.count == 40)
        for p in [8, 28] {
            #expect(abs(Int(px[p]) - 93) <= 1 && abs(Int(px[p + 2]) - 93) <= 1)
            #expect(px[p + 1] == 0 && px[p + 3] == 255)
        }
        #expect(DesktopComposite.fitBackdrop(rgba: source, width: Int.max, height: 1, targetSize: (1, 1)).isEmpty)
        #expect(DesktopComposite.pixels(size: (Float(Int.max), 1), scale: 1, maxSide: Int.max) == nil)
    }

    @Test func scriptDisplayFieldsRemainTyped() throws {
        for json in [
            #"{"displays":[{"frame":[0,0,true,100]}]}"#,
            #"{"displays":[{"frame":[0,0,1,1],"scale":true}]}"#,
            #"{"pointer":[0,false]}"#,
        ] {
            #expect(throws: VirtualDesktopError.self) {
                _ = try VirtualDesktop.fromScript(jsonData: Data(json.utf8), scale: 1)
            }
        }
        let desktop = try VirtualDesktop.fromScript(jsonData: Data(#"""
        {"displays":[
          {"id":-1,"frame":[-1e20,1e20,1e20,99],"primary":1},
          {"id":false,"frame":[0,0,80,80]},
          {"id":4294967310,"frame":[10,10,1,1],"primary":true}
        ]}
        """#.utf8), scale: 2)
        #expect(desktop.displays.map(\.id) == [1, 2, 14])
        #expect(desktop.primaryDisplay.id == 14)
        let first = desktop.displayInfos()[0]
        #expect(first.position.0 == Int32.min && first.position.1 == Int32.max)
        #expect(first.size.0 == UInt32.max && first.size.1 == 198)
    }

    @Test func explicitSizeAndScriptPrimaryAreIndependent() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("bands.png")
        try Frame(width: 12, height: 4, rgba: bands).writePNG(to: path)
        let flags = ["--desktop", path.path, "--scale", "2", "--size", "6x6"]
        let sized = try DesktopComposite.loadBackdrop(imagePath: path.path, args: ToolingArgs.parseChecked(flags))
        #expect(sized.pixelWidth == 12 && sized.pixelHeight == 12)
        #expect(sized.desktop.primaryDisplay.frame == [0, 0, 6, 6])
        #expect(sized.rgba == Array(repeating: [0, 255, 0, 255] as [UInt8], count: 12 * 12).flatMap { $0 })
        let script = #"{"displays":[{"frame":[-80,20,40,30]}],"pointer":[-42,35],"events":[]}"#
        let args = try ToolingArgs.parseChecked(flags + ["--script", script])
        let custom = try DesktopComposite.loadBackdrop(imagePath: path.path, args: args)
        #expect(custom.pixelWidth == 12 && custom.pixelHeight == 12)
        #expect(custom.desktop.primaryDisplay.frame == [-80, 20, 40, 30])
        #expect(custom.desktop.pointer?.0 == -42 && custom.desktop.pointer?.1 == 35)
    }

    #if !os(WASI)
    @MainActor
    @Test func factoryAndRendererShareTheScriptedPrimaryAcrossDeletedInputs() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = dir.appendingPathComponent("desktop.png")
        let script = dir.appendingPathComponent("script.json")
        let snap = dir.appendingPathComponent("out.png")
        try Frame(width: 12, height: 4, rgba: bands).writePNG(to: png)
        try Data(#"""
        {"displays":[
           {"id":6,"frame":[0,0,50,40],"scale":1},
           {"id":9,"frame":[-100,40,90,60],"primary":true}
         ],"events":[]}
        """#.utf8).write(to: script)
        let args = ["--desktop", png.path, "--script", script.path, "--scale", "2", "--snap", snap.path, "--cpu"]
        let result = try tryRunWindowsWithArgsReport(arguments: args) { (available: [DisplayInfo]) in
            #expect(available == displays() && available.count == 2)
            #expect(available.last?.primary == true && available.last?.scale == 2)
            #expect(available.last?.position.0 == -200 && available.last?.position.1 == 80)
            #expect(available.last?.size.0 == 180 && available.last?.size.1 == 120)
            try? FileManager.default.removeItem(at: png)
            try? FileManager.default.removeItem(at: script)
            let app = App<Void>(size: Vec2(10, 10), state: ()) { _, _ in el().sizeFull().bg(.white) }
                .windowOptions(WindowOptions(hasShadow: false, borderless: true, position: (-180, 90)))
            return [AppWindowSpec.fromApp("main", app).boxed()]
        }
        let report = try #require(result)
        #expect(report.size == Vec2(90, 60) && report.scale == 2)
        #expect(report.windows.first?.frame.prefix(2) == [10, 5])
        let image = try Frame.fromPNG(data: Data(contentsOf: snap))
        #expect(image.width == 180 && image.height == 120)
        #expect(image.pixel(x: 25, y: 15) == SIMD4<UInt8>(255, 255, 255, 255))
    }
    #endif
}
