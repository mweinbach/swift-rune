// MARK: - Pure-Swift PDF 1.4 encoder (`crates/rune/src/print/pdf.rs`)
//
// Byte-faithful port of upstream 26e7915b1 / 044b6dc5a: each page is composited onto opaque white
// paper, encoded as 8-bit `/DeviceRGB` (using PDF 1.4 `/RunLengthDecode` when it shrinks the
// stream, or raw RGB otherwise), and placed aspect-ratio preserved and centered inside the
// printable area defined by `PrintOptions`. All geometry uses `Float` (Rust `f32`) arithmetic so
// coordinates format identically.

extension RunePrint {
    enum PDF {
        /// Minimum valid PDF header prefix.
        static let header: [UInt8] = Array("%PDF-".utf8)

        /// Validates that `bytes` looks like a PDF document (`%PDF-` prefix and non-trivial length).
        static func validatePDF(_ bytes: [UInt8]) -> Result<Void, PrintError> {
            if bytes.isEmpty {
                return .failure(.invalid("PDF document is empty"))
            }
            if bytes.count < 8 || !bytes.starts(with: header) {
                return .failure(.invalid("PDF document must start with %PDF-"))
            }
            return .success(())
        }

        /// Encodes `pages` into a valid multi-page PDF 1.4 byte vector.
        static func encodePages(_ pages: [PrintPage], options: PrintOptions) -> Result<[UInt8], PrintError> {
            if pages.isEmpty {
                return .failure(.invalid("cannot encode PDF with zero pages"))
            }

            let (pageW, pageH) = options.effectivePagePoints()
            let (boundsX, boundsY, boundsW, boundsH) = options.printableRectPoints()
            let pageCount = pages.count

            // Object numbering (1-based):
            //   1: Catalog
            //   2: Pages
            //   3: Info
            //   For page i in 0..<pageCount:
            //     4 + i * 3: Page
            //     5 + i * 3: Contents stream
            //     6 + i * 3: Image XObject stream
            let totalObjects = 3 + pageCount * 3
            var offsets = [Int](repeating: 0, count: totalObjects + 1)

            var out: [UInt8] = []
            out.reserveCapacity(4096)
            // Binary comment right after header per PDF 1.4 §3.4.1.
            out.append(contentsOf: Array("%PDF-1.4\n%".utf8))
            out.append(contentsOf: [0xE2, 0xE3, 0xCF, 0xD3, 0x0A])

            // 1: Catalog
            offsets[1] = out.count
            out.append(contentsOf: "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n".utf8)

            // 2: Pages
            offsets[2] = out.count
            var kids = ""
            for i in 0..<pageCount {
                let pageObj = 4 + i * 3
                if i > 0 { kids += " " }
                kids += "\(pageObj) 0 R"
            }
            out.append(contentsOf: "2 0 obj\n<< /Type /Pages /Kids [\(kids)] /Count \(pageCount) >>\nendobj\n".utf8)

            // 3: Info dictionary
            offsets[3] = out.count
            let encodedTitle = encodePDFTextString(options.jobNameStr)
            out.append(contentsOf: "3 0 obj\n<< /Title \(encodedTitle) /Producer (Rune) >>\nendobj\n".utf8)

            // Per-page objects
            let wStr = fmtPt(pageW)
            let hStr = fmtPt(pageH)

            for (i, page) in pages.enumerated() {
                let pageID = 4 + i * 3
                let contentID = 5 + i * 3
                let imageID = 6 + i * 3

                // Page dictionary
                offsets[pageID] = out.count
                let pageDict = "\(pageID) 0 obj\n"
                    + "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(wStr) \(hStr)] "
                    + "/Resources << /XObject << /Im0 \(imageID) 0 R >> >> "
                    + "/Contents \(contentID) 0 R >>\n"
                    + "endobj\n"
                out.append(contentsOf: pageDict.utf8)

                // Content stream: aspect-preserving centered fit inside printable rect.
                let (drawX, drawY, drawW, drawH) = fitRectInBounds(
                    srcW: Float(page.width),
                    srcH: Float(page.height),
                    boundsX: boundsX,
                    boundsY: boundsY,
                    boundsW: boundsW,
                    boundsH: boundsH
                )
                let content = "q\n\(fmtPt(drawW)) 0 0 \(fmtPt(drawH)) \(fmtPt(drawX)) \(fmtPt(drawY)) cm\n/Im0 Do\nQ\n"
                offsets[contentID] = out.count
                let contentObj = "\(contentID) 0 obj\n<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream\nendobj\n"
                out.append(contentsOf: contentObj.utf8)

                // Image XObject stream
                let rgb = rgbaToRGBOnWhite(page.rgba)
                let rle = rleEncode(rgb)
                let useRLE = rle.count < rgb.count
                let streamBytes = useRLE ? rle : rgb
                let filter = useRLE ? " /Filter /RunLengthDecode" : ""

                offsets[imageID] = out.count
                let imgHeader = "\(imageID) 0 obj\n"
                    + "<< /Type /XObject /Subtype /Image /Width \(page.width) /Height \(page.height) "
                    + "/ColorSpace /DeviceRGB /BitsPerComponent 8\(filter) /Length \(streamBytes.count) >>\n"
                    + "stream\n"
                out.append(contentsOf: imgHeader.utf8)
                out.append(contentsOf: streamBytes)
                out.append(contentsOf: "\nendstream\nendobj\n".utf8)
            }

            // Cross-reference table (PDF 1.4 §3.4.3: each entry is exactly 20 bytes).
            let xrefOffset = out.count
            out.append(contentsOf: "xref\n0 \(totalObjects + 1)\n0000000000 65535 f\r\n".utf8)
            for offset in offsets.dropFirst() {
                out.append(contentsOf: "\(zeroPad10(offset)) 00000 n\r\n".utf8)
            }

            // Trailer
            out.append(contentsOf:
                "trailer\n<< /Size \(totalObjects + 1) /Root 1 0 R /Info 3 0 R >>\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8
            )

            return .success(out)
        }

        /// Rust `format!("{offset:010}")`.
        static func zeroPad10(_ value: Int) -> String {
            let digits = String(value)
            if digits.count >= 10 { return digits }
            return String(repeating: "0", count: 10 - digits.count) + digits
        }

        /// Computes an aspect-preserving centered placement `(x, y, w, h)` for a source rectangle
        /// `(srcW, srcH)` inside `(boundsX, boundsY, boundsW, boundsH)`.
        static func fitRectInBounds(
            srcW: Float,
            srcH: Float,
            boundsX: Float,
            boundsY: Float,
            boundsW: Float,
            boundsH: Float
        ) -> (Float, Float, Float, Float) {
            let sw = Swift.max(srcW, 1.0)
            let sh = Swift.max(srcH, 1.0)
            let bw = Swift.max(boundsW, 1.0)
            let bh = Swift.max(boundsH, 1.0)
            let scale = Swift.min(bw / sw, bh / sh)
            let drawW = sw * scale
            let drawH = sh * scale
            let drawX = boundsX + (bw - drawW) * 0.5
            let drawY = boundsY + (bh - drawH) * 0.5
            return (drawX, drawY, drawW, drawH)
        }

        /// Composites straight-alpha RGBA8 pixels onto opaque white `(255, 255, 255)` paper and
        /// emits tightly packed RGB24 bytes.
        static func rgbaToRGBOnWhite(_ rgba: [UInt8]) -> [UInt8] {
            let pixelCount = rgba.count / 4
            var rgb: [UInt8] = []
            rgb.reserveCapacity(pixelCount * 3)
            rgba.withUnsafeBufferPointer { src in
                for p in 0..<pixelCount {
                    let base = p * 4
                    let a = src[base + 3]
                    if a == 255 {
                        rgb.append(src[base])
                        rgb.append(src[base + 1])
                        rgb.append(src[base + 2])
                    } else if a == 0 {
                        rgb.append(255)
                        rgb.append(255)
                        rgb.append(255)
                    } else {
                        rgb.append(compositeOnWhite(src[base], alpha: a))
                        rgb.append(compositeOnWhite(src[base + 1], alpha: a))
                        rgb.append(compositeOnWhite(src[base + 2], alpha: a))
                    }
                }
            }
            return rgb
        }

        /// `(c * a + 255 * (255 - a) + 127) / 255` in integer arithmetic.
        @inline(__always)
        static func compositeOnWhite(_ channel: UInt8, alpha: UInt8) -> UInt8 {
            let a = Int(alpha)
            let inv = 255 - a
            return UInt8((Int(channel) * a + 255 * inv + 127) / 255)
        }

        /// Encodes `input` using the PDF 1.4 `/RunLengthDecode` (PackBits) filter (PDF 1.4 §3.3.4),
        /// terminated by the `128` EOD byte.
        ///
        /// - Length byte `0...127`: copy the following `length + 1` literal bytes.
        /// - Length byte `129...255`: repeat the single following byte `257 - length` times (2...128).
        /// - Length byte `128`: end of data.
        static func rleEncode(_ input: [UInt8]) -> [UInt8] {
            var out: [UInt8] = []
            out.reserveCapacity(input.count / 2 + 16)
            let len = input.count
            var i = 0

            while i < len {
                // Count consecutive identical bytes starting at i (capped at 128).
                let byte = input[i]
                var run = 1
                while i + run < len && run < 128 && input[i + run] == byte {
                    run += 1
                }

                if run >= 3 {
                    out.append(UInt8(257 - run))
                    out.append(byte)
                    i += run
                    continue
                }

                // Accumulate a literal run (up to 128 bytes), stopping before a >= 3 repeat run.
                let litStart = i
                i += run
                while i < len && (i - litStart) < 128 {
                    if i + 2 < len && input[i] == input[i + 1] && input[i] == input[i + 2] {
                        break
                    }
                    i += 1
                }
                let litLen = i - litStart
                out.append(UInt8(litLen - 1))
                out.append(contentsOf: input[litStart..<i])
            }

            out.append(128) // EOD marker
            return out
        }

        /// Decodes a PDF 1.4 `/RunLengthDecode` stream back to raw bytes (used by tests to verify
        /// lossless round-tripping).
        static func rleDecode(_ input: [UInt8]) -> Result<[UInt8], RLEDecodeError> {
            var out: [UInt8] = []
            var i = 0
            while i < input.count {
                let control = input[i]
                i += 1
                if control == 128 {
                    return .success(out)
                }
                if control < 128 {
                    let count = Int(control) + 1
                    if i + count > input.count {
                        return .failure(RLEDecodeError(message: "truncated literal run"))
                    }
                    out.append(contentsOf: input[i..<(i + count)])
                    i += count
                } else {
                    let count = 257 - Int(control)
                    if i >= input.count {
                        return .failure(RLEDecodeError(message: "truncated repeat run"))
                    }
                    let byte = input[i]
                    i += 1
                    out.append(contentsOf: repeatElement(byte, count: count))
                }
            }
            return .failure(RLEDecodeError(message: "missing EOD marker (128)"))
        }

        struct RLEDecodeError: Error, Equatable, Sendable {
            let message: String
        }

        /// Encodes a PDF text string for `/Title`: printable ASCII uses an escaped literal `(...)`;
        /// strings with non-ASCII characters use a UTF-16BE hex string with BOM `<FEFF...>` per
        /// PDF 1.4 §3.8.1.
        static func encodePDFTextString(_ text: String) -> String {
            if text.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) {
                var s = "("
                for ch in text.unicodeScalars {
                    switch ch {
                    case "\\": s += "\\\\"
                    case "(": s += "\\("
                    case ")": s += "\\)"
                    default: s.unicodeScalars.append(ch)
                    }
                }
                s += ")"
                return s
            }
            var s = "<FEFF"
            for unit in text.utf16 {
                s += hex4(unit)
            }
            s += ">"
            return s
        }

        /// Rust `format!("{unit:04X}")`.
        static func hex4(_ unit: UInt16) -> String {
            let digits: [Character] = Array("0123456789ABCDEF")
            return String([
                digits[Int((unit >> 12) & 0xF)],
                digits[Int((unit >> 8) & 0xF)],
                digits[Int((unit >> 4) & 0xF)],
                digits[Int(unit & 0xF)],
            ])
        }

        /// Formats a PostScript point coordinate cleanly (stripping redundant trailing zeros).
        ///
        /// Mirrors Rust `fmt_pt` exactly: `f32` rounding to hundredths, integer short-circuit, then
        /// `format!("{rounded:.2}")` (exact decimal value, ties-to-even) with trailing `0` / `.`
        /// trimmed.
        static func fmtPt(_ v: Float) -> String {
            let rounded = (v * 100.0).rounded() / 100.0
            if abs(rounded - rounded.rounded()) < Float(1e-4) {
                return String(saturatingInt64(rounded.rounded()))
            }
            if rounded.isNaN { return "NaN" }
            if rounded.isInfinite { return rounded < 0 ? "-inf" : "inf" }
            // `Double(rounded) * 100` is exact: 24-bit significand × 100 (7 bits) fits in 53 bits.
            let scaled = (Double(rounded) * 100.0).rounded(.toNearestOrEven)
            let negative = rounded < 0
            let magnitude = scaled.magnitude
            let whole = (magnitude / 100.0).rounded(.down)
            let frac = Int(magnitude - whole * 100.0)
            var s = negative ? "-" : ""
            s += String(format2Whole(whole))
            s += "."
            s += frac < 10 ? "0\(frac)" : "\(frac)"
            while s.hasSuffix("0") { s.removeLast() }
            while s.hasSuffix(".") { s.removeLast() }
            return s
        }

        /// Exact integer digits of a non-negative integral `Double`.
        private static func format2Whole(_ whole: Double) -> String {
            if whole < 9.0e18 {
                return String(UInt64(whole))
            }
            // Beyond 64-bit range: emit exact decimal digits by repeated division.
            var digits: [Character] = []
            var x = whole
            while x >= 1 {
                let q = (x / 10).rounded(.down)
                let r = Int(x - q * 10)
                digits.append(Character(String(r)))
                x = q
            }
            return digits.isEmpty ? "0" : String(digits.reversed())
        }

        /// Rust `f32 as i64` (saturating, NaN -> 0).
        private static func saturatingInt64(_ v: Float) -> Int64 {
            if v.isNaN { return 0 }
            if v >= 9.223372e18 { return Int64.max }
            if v <= -9.223372e18 { return Int64.min }
            return Int64(v)
        }
    }
}
