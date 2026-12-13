import Foundation
import Testing
@testable import Rune

@Suite("Bounded PDF page previews")
struct PdfPreviewTests {
    @Test func validatesHeaderBeforeOpeningOnEveryPlatform() throws {
        let header = Data("%PDF-1.4\n".utf8)
        for data in [Data(), Data("not a document".utf8), Data(repeating: 0, count: 1_020) + header] {
            #expect(throws: PdfPreviewError.invalidPdf) { try PdfPreview.open(data) }
        }
        try PdfPreview.validateInput(Data(repeating: 0, count: 1_019) + header)
        #expect(throws: PdfPreviewError.tooLarge) { try PdfPreview.validateInput(header, limit: 2) }
        #expect(PdfPreview.maxInputBytes == 64 << 20)
        #expect(PdfPreview.maxPixels == 16_777_216)
        #expect(ImageLoadError(PdfPreviewError.pageOutOfRange).message == "PDF page index out of range")
        if !PdfPreview.isSupported {
            #expect(throws: PdfPreviewError.unsupported) { try PdfPreview.open(header) }
        }
    }

    @Test func fitsOddDimensionsAndHandlesExtremeRatios() throws {
        let landscape = PdfPreview.Crop(x: 0, y: 0, width: 100, height: 50)
        let normal = try landscape.fit(rotation: 0, edge: 65)
        #expect(normal.width == 65 && normal.height == 33 && normal.count == 65 * 33 * 4)
        let rotated = try landscape.fit(rotation: -90, edge: 64)
        #expect(rotated.width == 32 && rotated.height == 64)
        let tall = PdfPreview.Crop(x: 0, y: 0, width: 1, height: 1e308)
        #expect(try tall.fit(rotation: 0, edge: 4096).width == 1)
        #expect(try tall.fit(rotation: 90, edge: 4096).height == 1)
        #expect(throws: PdfPreviewError.invalidDimensions) { try landscape.fit(rotation: 0, edge: 0) }
        #expect(throws: PdfPreviewError.tooLarge) { try landscape.fit(rotation: 0, edge: 4097) }
        for bad in [Double.nan, .infinity, -.infinity, 0, -1, Double.greatestFiniteMagnitude] {
            let crop = PdfPreview.Crop(x: .greatestFiniteMagnitude, y: 0, width: bad, height: 20)
            #expect(throws: PdfPreviewError.invalidDimensions) { try crop.fit(rotation: 0, edge: 1) }
        }
    }

    @Test func cropCornersRotateAroundThePageBounds() throws {
        let crop = PdfPreview.Crop(x: 50, y: 10, width: 100, height: 80)
        let expected: [(Int32, SIMD2<Double>, SIMD2<Double>)] = [
            (0, [0, 0], [100, 80]), (90, [0, 100], [80, 0]),
            (180, [100, 80], [0, 0]), (270, [80, 0], [0, 100]),
        ]
        for (angle, start, end) in expected {
            let (w, h, _) = try crop.fit(rotation: angle, edge: 100)
            let transform = try crop.transform(rotation: angle, width: w, height: h)
            #expect(transform.apply(50, 10) == start)
            #expect(transform.apply(150, 90) == end)
            #expect(PdfPreview.rotation(angle - 360) == Int(angle))
        }
        for extreme in [Int32.min, .max] { #expect([0, 90, 180, 270].contains(PdfPreview.rotation(extreme))) }
        let tiny = PdfPreview.Crop(x: 0, y: 0, width: .leastNonzeroMagnitude, height: 2)
        #expect(throws: PdfPreviewError.invalidDimensions) { try tiny.transform(rotation: 0, width: 1, height: 1) }
    }

    @Test func straightRGBAHandlesTransparentPixels() {
        var rgba: [UInt8] = [12, 34, 56, 255, 64, 0, 32, 128, 99, 88, 77, 0]
        PdfPreview.unpremultiply(&rgba)
        #expect(rgba == [12, 34, 56, 255, 128, 0, 64, 128, 0, 0, 0, 0])
    }

    #if os(macOS) && canImport(CoreGraphics)
    private func pdf(page: String, stream: String) -> Data {
        var document = "%PDF-1.4\n"
        var offsets: [Int] = []
        for body in [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /Resources << >> /Contents 4 0 R \(page) >>",
            "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream",
        ] {
            offsets.append(document.utf8.count)
            document += "\(offsets.count) 0 obj\n\(body)\nendobj\n"
        }
        let xref = document.utf8.count
        document += "xref\n0 5\n0000000000 65535 f \n"
        for offset in offsets { document += String(format: "%010d 00000 n \n", offset) }
        document += "trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(document.utf8)
    }

    @Test func nativeOpaquePreviewHandlesPageAndEdgeBounds() throws {
        let bytes = pdf(page: "/MediaBox [0 0 100 50]", stream: "1 0 0 rg 10 10 80 30 re f")
        let preview = try PdfPreview.open(bytes)
        #expect(preview.pageCount == 1)
        let page = try preview.rasterize(0, maxEdgePx: 64)
        #expect(page.width == 64 && page.height == 32)
        #expect(page.rgba.prefix(4).elementsEqual([255, 255, 255, 255]))
        let center = (16 * 64 + 32) * 4
        #expect(page.rgba[center] > 200 && page.rgba[center + 1] < 40 && page.rgba[center + 3] == 255)
        let image = ImageCache().rgba(width: page.width, height: page.height, data: page.rgba)
        #expect(try image.wait().get().0 == page.width)
        #expect(throws: PdfPreviewError.pageOutOfRange) { try preview.rasterize(1, maxEdgePx: 64) }
        #expect(throws: PdfPreviewError.invalidDimensions) { try preview.rasterize(0, maxEdgePx: 0) }
        #expect(throws: PdfPreviewError.tooLarge) { try preview.rasterize(0, maxEdgePx: .max) }
        #expect(throws: PdfPreviewError.invalidPdf) { try PdfPreview.open(Data("%PDF-1.4\nbad".utf8)) }
    }

    @Test func nativeCroppedRotationIsConsistentAcrossWorkers() async throws {
        let bytes = pdf(page: "/MediaBox [0 0 200 100] /CropBox [50 10 150 90] /Rotate 90",
                        stream: "1 0 0 rg 50 10 100 40 re f\n0 0 1 rg 50 50 100 40 re f")
        let preview = try PdfPreview.open(bytes)
        let a = Task.detached { try preview.rasterize(0, maxEdgePx: 100) }
        let b = Task.detached { try preview.rasterize(0, maxEdgePx: 100) }
        let first = try await a.value
        let second = try await b.value
        #expect(first == second)
        #expect(first.width == 80 && first.height == 100)
        let left = (50 * 80 + 20) * 4, right = (50 * 80 + 60) * 4
        #expect(first.rgba[left] > 200 && first.rgba[left + 2] < 40)
        #expect(first.rgba[right] < 40 && first.rgba[right + 2] > 200)
    }
    #endif
}
