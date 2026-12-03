import Foundation
#if os(Windows) && canImport(WinSDK)
import WinSDK
#endif

// MARK: - Windows printing (`crates/rune/src/print/windows.rs`)
//
// Win32 `PrintDlgW` (dynamically loaded from `comdlg32.dll`) + GDI `StartDocW` / `StartPage` /
// `StretchDIBits` / `EndPage` / `EndDoc` for raster pages, and `ShellExecuteW` with the `"print"`
// verb for raw PDF and HTML documents. Ported from upstream 26e7915b1 / 044b6dc5a.
//
// Every Win32 entry point is resolved with `LoadLibraryExW(..., LOAD_LIBRARY_SEARCH_SYSTEM32)` +
// `GetProcAddress` (upstream does this for comdlg32 and the GDI document calls), so the Swift
// backend needs no extra import libraries and no Package.swift linker settings.
//
// Pure DPI scaling, margin math, top-down BGRX conversion, UTF-16 encoding, filename helpers, and
// the `PRINTDLGW` / `DOCINFOW` ABI mirrors live outside `#if os(Windows)` so they run in unit tests
// on every platform.

extension RunePrint {
    enum Windows {
        /// Device capabilities queried from a Win32 printer `HDC` via `GetDeviceCaps`.
        struct GdiPageCaps: Equatable, Sendable {
            /// Total physical page width in device pixels (`PHYSICALWIDTH`).
            var physicalW: Int32
            /// Total physical page height in device pixels (`PHYSICALHEIGHT`).
            var physicalH: Int32
            /// Left unprintable hardware offset in device pixels (`PHYSICALOFFSETX`).
            var offsetX: Int32
            /// Top unprintable hardware offset in device pixels (`PHYSICALOFFSETY`).
            var offsetY: Int32
            /// Printable width in device pixels (`HORZRES`).
            var printableW: Int32
            /// Printable height in device pixels (`VERTRES`).
            var printableH: Int32
            /// Horizontal printer resolution in DPI (`LOGPIXELSX`).
            var dpiX: Int32
            /// Vertical printer resolution in DPI (`LOGPIXELSY`).
            var dpiY: Int32
        }

        /// Destination rectangle in Win32 GDI printable-area coordinates (pixels).
        struct GdiDestRect: Equatable, Sendable {
            var x: Int32
            var y: Int32
            var width: Int32
            var height: Int32
        }

        /// Rust `f64 as i32` (saturating, NaN -> 0).
        static func saturatingInt32(_ v: Double) -> Int32 {
            if v.isNaN { return 0 }
            if v >= Double(Int32.max) { return Int32.max }
            if v <= Double(Int32.min) { return Int32.min }
            return Int32(v)
        }

        private static func clampInt(_ v: Int, _ lo: Int, _ hi: Int) -> Int {
            Swift.min(Swift.max(v, lo), hi)
        }

        /// Computes the centered, aspect-ratio-preserving destination rectangle in printer device
        /// pixels for a raster page of `(srcW, srcH)` on a GDI printer with `caps` and requested
        /// `margins`.
        ///
        /// Accounts for hardware unprintable margins (`PHYSICALOFFSETX/Y`) and asymmetric horizontal
        /// vs vertical printer DPI (`LOGPIXELSX` vs `LOGPIXELSY`).
        static func computeGdiDestRect(
            _ caps: GdiPageCaps,
            srcW: UInt32,
            srcH: UInt32,
            margins: PrintMargins
        ) -> GdiDestRect {
            let printableW = Swift.max(Int(caps.printableW), 1)
            let printableH = Swift.max(Int(caps.printableH), 1)
            let dpiX = Double(Swift.max(caps.dpiX, 1))
            let dpiY = Double(Swift.max(caps.dpiY, 1))
            let physW = Swift.max(Int(caps.physicalW), printableW + Swift.max(Int(caps.offsetX), 0))
            let physH = Swift.max(Int(caps.physicalH), printableH + Swift.max(Int(caps.offsetY), 0))
            let offX = Swift.max(Int(caps.offsetX), 0)
            let offY = Swift.max(Int(caps.offsetY), 0)

            let mLeft = Int(saturatingInt32((Double(margins.leftPt) * dpiX / 72.0).rounded()))
            let mRight = Int(saturatingInt32((Double(margins.rightPt) * dpiX / 72.0).rounded()))
            let mTop = Int(saturatingInt32((Double(margins.topPt) * dpiY / 72.0).rounded()))
            let mBottom = Int(saturatingInt32((Double(margins.bottomPt) * dpiY / 72.0).rounded()))

            var x0 = clampInt(mLeft - offX, 0, printableW)
            var y0 = clampInt(mTop - offY, 0, printableH)
            var x1 = clampInt(physW - mRight - offX, 0, printableW)
            var y1 = clampInt(physH - mBottom - offY, 0, printableH)

            if x1 <= x0 {
                x0 = 0
                x1 = printableW
            }
            if y1 <= y0 {
                y0 = 0
                y1 = printableH
            }

            let availW = Double(Swift.max(x1 - x0, 1))
            let availH = Double(Swift.max(y1 - y0, 1))
            let sw = Double(Swift.max(srcW, 1))
            let sh = Double(Swift.max(srcH, 1))

            // Fit in physical inches so asymmetric X/Y printer DPI preserves visual aspect ratio.
            let availInW = availW / dpiX
            let availInH = availH / dpiY
            let scaleInPerPx = Swift.min(availInW / sw, availInH / sh)

            let destW = clampInt(Int(saturatingInt32((sw * scaleInPerPx * dpiX).rounded())), 1, x1 - x0)
            let destH = clampInt(Int(saturatingInt32((sh * scaleInPerPx * dpiY).rounded())), 1, y1 - y0)
            let destX = x0 + ((x1 - x0) - destW) / 2
            let destY = y0 + ((y1 - y0) - destH) / 2

            return GdiDestRect(x: Int32(destX), y: Int32(destY), width: Int32(destW), height: Int32(destH))
        }

        /// Composites straight-alpha RGBA8 pixels onto opaque white paper and converts to top-down
        /// 32-bit BGRX (`[B, G, R, 0xFF]`) for Win32 `StretchDIBits`.
        static func rgbaToTopDownBGRXOnWhite(_ rgba: [UInt8]) -> [UInt8] {
            let pixelCount = rgba.count / 4
            var out: [UInt8] = []
            out.reserveCapacity(rgba.count)
            for p in 0..<pixelCount {
                let base = p * 4
                let a = rgba[base + 3]
                let r: UInt8
                let g: UInt8
                let b: UInt8
                if a == 255 {
                    (r, g, b) = (rgba[base], rgba[base + 1], rgba[base + 2])
                } else if a == 0 {
                    (r, g, b) = (255, 255, 255)
                } else {
                    r = RunePrint.PDF.compositeOnWhite(rgba[base], alpha: a)
                    g = RunePrint.PDF.compositeOnWhite(rgba[base + 1], alpha: a)
                    b = RunePrint.PDF.compositeOnWhite(rgba[base + 2], alpha: a)
                }
                out.append(b)
                out.append(g)
                out.append(r)
                out.append(0xFF)
            }
            return out
        }

        /// Encodes `text` as a NUL-terminated UTF-16 buffer, stripping interior NULs.
        static func encodeWide(_ text: String) -> [UInt16] {
            var view = String.UnicodeScalarView()
            for scalar in text.unicodeScalars where scalar.value != 0 {
                view.append(scalar)
            }
            var wide = Array(String(view).utf16)
            wide.append(0)
            return wide
        }

        /// Sanitizes a job name into a safe ASCII filename stem for temporary spool files.
        static func sanitizeTempStem(_ jobName: String) -> String {
            var stem: [Character] = []
            for scalar in jobName.unicodeScalars.prefix(40) {
                let v = scalar.value
                let isAlnum = (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
                if isAlnum || scalar == "-" || scalar == "_" {
                    stem.append(Character(scalar))
                } else {
                    stem.append("_")
                }
            }
            var start = 0
            var end = stem.count
            while start < end && stem[start] == "_" { start += 1 }
            while end > start && stem[end - 1] == "_" { end -= 1 }
            if start == end {
                return "document"
            }
            return String(stem[start..<end])
        }

        // MARK: Win32 ABI mirrors

        /// Win32 `PRINTDLGW` structure (`commdlg.h`; natural alignment on 64-bit, which is the only
        /// pointer width Swift targets on Windows). Field order matches C so Swift's struct layout
        /// is ABI-identical (`MemoryLayout<PrintDlgWStruct>.stride == 120`).
        struct PrintDlgWStruct {
            var lStructSize: UInt32 = UInt32(MemoryLayout<PrintDlgWStruct>.stride)
            var hwndOwner: UnsafeMutableRawPointer? = nil
            var hDevMode: UnsafeMutableRawPointer? = nil
            var hDevNames: UnsafeMutableRawPointer? = nil
            var hDC: UnsafeMutableRawPointer? = nil
            var flags: UInt32 = 0
            var nFromPage: UInt16 = 1
            var nToPage: UInt16 = 1
            var nMinPage: UInt16 = 1
            var nMaxPage: UInt16 = 1
            var nCopies: UInt16 = 1
            var hInstance: UnsafeMutableRawPointer? = nil
            var lCustData: Int = 0
            var lpfnPrintHook: UnsafeMutableRawPointer? = nil
            var lpfnSetupHook: UnsafeMutableRawPointer? = nil
            var lpPrintTemplateName: UnsafePointer<UInt16>? = nil
            var lpSetupTemplateName: UnsafePointer<UInt16>? = nil
            var hPrintTemplate: UnsafeMutableRawPointer? = nil
            var hSetupTemplate: UnsafeMutableRawPointer? = nil
        }

        /// Win32 `DOCINFOW` structure (`wingdi.h`; `MemoryLayout<DocInfoW>.stride == 40` on 64-bit).
        struct DocInfoW {
            var cbSize: Int32 = Int32(MemoryLayout<DocInfoW>.stride)
            var lpszDocName: UnsafePointer<UInt16>? = nil
            var lpszOutput: UnsafePointer<UInt16>? = nil
            var lpszDatatype: UnsafePointer<UInt16>? = nil
            var fwType: UInt32 = 0
        }

        static let pdNoSelection: UInt32 = 0x0000_0004
        static let pdNoPageNums: UInt32 = 0x0000_0008
        static let pdReturnDC: UInt32 = 0x0000_0100
        static let pdReturnDefault: UInt32 = 0x0000_0400
        static let pdUseDevModeCopiesAndCollate: UInt32 = 0x0004_0000

        /// `DEVMODEW` byte offsets (`wingdi.h`): `dmFields` follows the 32-WCHAR device name and four
        /// WORDs; the printer union starts with `dmOrientation` and `dmCopies` sits 10 bytes later.
        static let devModeFieldsOffset = 72
        static let devModeOrientationOffset = 76
        static let devModeCopiesOffset = 86
        static let dmOrientation: UInt32 = 0x0000_0001
        static let dmCopies: UInt32 = 0x0000_0100
        static let dmOrientPortrait: Int16 = 1
        static let dmOrientLandscape: Int16 = 2

        /// Little-endian `BITMAPINFO` (40-byte `BITMAPINFOHEADER` + one zero `RGBQUAD`) describing a
        /// top-down 32-bit `BI_RGB` DIB of `width × height` pixels.
        static func bitmapInfoBytes(width: Int32, height: Int32, sizeImage: UInt32) -> [UInt8] {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(44)
            func u32(_ v: UInt32) { bytes.append(contentsOf: withUnsafeBytes(of: v.littleEndian, Array.init)) }
            func i32(_ v: Int32) { bytes.append(contentsOf: withUnsafeBytes(of: v.littleEndian, Array.init)) }
            func u16(_ v: UInt16) { bytes.append(contentsOf: withUnsafeBytes(of: v.littleEndian, Array.init)) }
            u32(40)          // biSize
            i32(width)       // biWidth
            i32(-height)     // biHeight (negative = top-down DIB)
            u16(1)           // biPlanes
            u16(32)          // biBitCount
            u32(0)           // biCompression = BI_RGB
            u32(sizeImage)   // biSizeImage
            i32(0)           // biXPelsPerMeter
            i32(0)           // biYPelsPerMeter
            u32(0)           // biClrUsed
            u32(0)           // biClrImportant
            u32(0)           // bmiColors[0]
            return bytes
        }
    }
}

#if os(Windows) && canImport(WinSDK)
extension RunePrint.Windows {
    enum Native {
        typealias Handle = UnsafeMutableRawPointer
        /// `BOOL PrintDlgW(LPPRINTDLGW)`; the struct pointer is passed raw because Swift structs are
        /// not representable in `@convention(c)` signatures.
        typealias PrintDlgWFn = @convention(c) (UnsafeMutableRawPointer?) -> Int32
        typealias CommDlgExtendedErrorFn = @convention(c) () -> UInt32
        typealias StartDocWFn = @convention(c) (Handle?, UnsafeRawPointer?) -> Int32
        typealias PageOpFn = @convention(c) (Handle?) -> Int32
        typealias GetDeviceCapsFn = @convention(c) (Handle?, Int32) -> Int32
        typealias SetStretchBltModeFn = @convention(c) (Handle?, Int32) -> Int32
        typealias StretchDIBitsFn = @convention(c) (
            Handle?, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32,
            UnsafeRawPointer?, UnsafeRawPointer?, UInt32, UInt32
        ) -> Int32
        typealias GlobalLockFn = @convention(c) (Handle?) -> Handle?
        typealias GlobalUnlockFn = @convention(c) (Handle?) -> Int32
        typealias GlobalFreeFn = @convention(c) (Handle?) -> Handle?
        typealias GetActiveWindowFn = @convention(c) () -> Handle?
        typealias ShellExecuteWFn = @convention(c) (
            Handle?, UnsafePointer<UInt16>?, UnsafePointer<UInt16>?, UnsafePointer<UInt16>?,
            UnsafePointer<UInt16>?, Int32
        ) -> Handle?

        static let loadLibrarySearchSystem32: DWORD = 0x0000_0800
        static let horzRes: Int32 = 8
        static let vertRes: Int32 = 10
        static let logPixelsX: Int32 = 88
        static let logPixelsY: Int32 = 90
        static let physicalWidth: Int32 = 110
        static let physicalHeight: Int32 = 111
        static let physicalOffsetX: Int32 = 112
        static let physicalOffsetY: Int32 = 113
        static let halftone: Int32 = 4
        static let dibRGBColors: UInt32 = 0
        static let srcCopy: UInt32 = 0x00CC_0020
        static let swHide: Int32 = 0

        struct Api: @unchecked Sendable {
            var printDlgW: PrintDlgWFn
            var commDlgExtendedError: CommDlgExtendedErrorFn
            var startDocW: StartDocWFn
            var startPage: PageOpFn
            var endPage: PageOpFn
            var endDoc: PageOpFn
            var abortDoc: PageOpFn
            var getDeviceCaps: GetDeviceCapsFn
            var setStretchBltMode: SetStretchBltModeFn
            var stretchDIBits: StretchDIBitsFn
            var deleteDC: PageOpFn
            var globalLock: GlobalLockFn
            var globalUnlock: GlobalUnlockFn
            var globalFree: GlobalFreeFn
            var getActiveWindow: GetActiveWindowFn
            var shellExecuteW: ShellExecuteWFn
        }

        /// Loads a System32 DLL (never freed: resolved pointers stay valid for the process lifetime).
        private static func loadSystemModule(_ name: String) -> HMODULE? {
            let wide = encodeWide(name)
            return wide.withUnsafeBufferPointer { buf in
                LoadLibraryExW(buf.baseAddress, nil, loadLibrarySearchSystem32)
            }
        }

        private static func symbol<T>(_ module: HMODULE?, _ name: String, as type: T.Type) -> T? {
            guard let module, let proc = GetProcAddress(module, name) else { return nil }
            return unsafeBitCast(proc, to: type)
        }

        /// `resolve_comdlg` + `resolve_gdi_print` (plus the GDI/kernel32/user32/shell32 calls the
        /// upstream crate links statically).
        static let api: Api? = {
            let comdlg = loadSystemModule("comdlg32.dll")
            let gdi = loadSystemModule("gdi32.dll")
            let kernel = loadSystemModule("kernel32.dll")
            let user = loadSystemModule("user32.dll")
            let shell = loadSystemModule("shell32.dll")
            guard
                let printDlgW = symbol(comdlg, "PrintDlgW", as: PrintDlgWFn.self),
                let commDlgExtendedError = symbol(comdlg, "CommDlgExtendedError", as: CommDlgExtendedErrorFn.self),
                let startDocW = symbol(gdi, "StartDocW", as: StartDocWFn.self),
                let startPage = symbol(gdi, "StartPage", as: PageOpFn.self),
                let endPage = symbol(gdi, "EndPage", as: PageOpFn.self),
                let endDoc = symbol(gdi, "EndDoc", as: PageOpFn.self),
                let abortDoc = symbol(gdi, "AbortDoc", as: PageOpFn.self),
                let getDeviceCaps = symbol(gdi, "GetDeviceCaps", as: GetDeviceCapsFn.self),
                let setStretchBltMode = symbol(gdi, "SetStretchBltMode", as: SetStretchBltModeFn.self),
                let stretchDIBits = symbol(gdi, "StretchDIBits", as: StretchDIBitsFn.self),
                let deleteDC = symbol(gdi, "DeleteDC", as: PageOpFn.self),
                let globalLock = symbol(kernel, "GlobalLock", as: GlobalLockFn.self),
                let globalUnlock = symbol(kernel, "GlobalUnlock", as: GlobalUnlockFn.self),
                let globalFree = symbol(kernel, "GlobalFree", as: GlobalFreeFn.self),
                let getActiveWindow = symbol(user, "GetActiveWindow", as: GetActiveWindowFn.self),
                let shellExecuteW = symbol(shell, "ShellExecuteW", as: ShellExecuteWFn.self)
            else { return nil }
            return Api(
                printDlgW: printDlgW,
                commDlgExtendedError: commDlgExtendedError,
                startDocW: startDocW,
                startPage: startPage,
                endPage: endPage,
                endDoc: endDoc,
                abortDoc: abortDoc,
                getDeviceCaps: getDeviceCaps,
                setStretchBltMode: setStretchBltMode,
                stretchDIBits: stretchDIBits,
                deleteDC: deleteDC,
                globalLock: globalLock,
                globalUnlock: globalUnlock,
                globalFree: globalFree,
                getActiveWindow: getActiveWindow,
                shellExecuteW: shellExecuteW
            )
        }()

        private static func applyDevModeOptions(_ api: Api, _ hDevMode: Handle?, _ options: PrintOptions) {
            guard let hDevMode, let ptr = api.globalLock(hDevMode) else { return }
            var fields = ptr.load(fromByteOffset: devModeFieldsOffset, as: UInt32.self)
            fields |= dmOrientation | dmCopies
            ptr.storeBytes(of: fields, toByteOffset: devModeFieldsOffset, as: UInt32.self)
            let orientation: Int16 = options.pageOrientation == .landscape ? dmOrientLandscape : dmOrientPortrait
            ptr.storeBytes(of: orientation, toByteOffset: devModeOrientationOffset, as: Int16.self)
            let copies = Int16(Swift.min(options.copyCount, UInt32(Int16.max)))
            ptr.storeBytes(of: copies, toByteOffset: devModeCopiesOffset, as: Int16.self)
            _ = api.globalUnlock(hDevMode)
        }

        private static func printRasterPages(_ pages: [PrintPage], options: PrintOptions) -> PrintResult {
            guard let api else {
                return .failure(.failed("comdlg32.dll PrintDlgW is unavailable"))
            }

            let hwnd = api.getActiveWindow()
            let pageCount = UInt16(Swift.min(Swift.max(pages.count, 1), Int(UInt16.max)))
            let copies = UInt16(Swift.min(options.copyCount, UInt32(UInt16.max)))

            var pd = PrintDlgWStruct()
            pd.hwndOwner = hwnd
            pd.nFromPage = 1
            pd.nToPage = pageCount
            pd.nMinPage = 1
            pd.nMaxPage = pageCount
            pd.nCopies = copies

            // Prime default printer DEVMODE so orientation & copies pre-populate the print dialog.
            pd.flags = pdReturnDefault
            if withUnsafeMutablePointer(to: &pd, { api.printDlgW(UnsafeMutableRawPointer($0)) }) != 0 {
                applyDevModeOptions(api, pd.hDevMode, options)
            }

            if options.showsDialog {
                pd.flags = pdReturnDC | pdUseDevModeCopiesAndCollate | pdNoSelection | pdNoPageNums
            } else {
                pd.flags = pdReturnDefault | pdReturnDC | pdUseDevModeCopiesAndCollate
            }

            let ok = withUnsafeMutablePointer(to: &pd, { api.printDlgW(UnsafeMutableRawPointer($0)) }) != 0
            let hDevMode = pd.hDevMode
            let hDevNames = pd.hDevNames
            let hdc = pd.hDC
            defer {
                if let hdc { _ = api.deleteDC(hdc) }
                if let hDevMode { _ = api.globalFree(hDevMode) }
                if let hDevNames { _ = api.globalFree(hDevNames) }
            }

            if !ok {
                let err = api.commDlgExtendedError()
                if err == 0 {
                    return .success(.cancelled)
                }
                let hex = String(err, radix: 16, uppercase: true)
                let padded = String(repeating: "0", count: Swift.max(0, 4 - hex.count)) + hex
                return .failure(.failed("PrintDlgW failed with error 0x\(padded)"))
            }

            guard let hdc else {
                return .failure(.failed("PrintDlgW returned a null printer DC"))
            }

            let caps = GdiPageCaps(
                physicalW: api.getDeviceCaps(hdc, physicalWidth),
                physicalH: api.getDeviceCaps(hdc, physicalHeight),
                offsetX: api.getDeviceCaps(hdc, physicalOffsetX),
                offsetY: api.getDeviceCaps(hdc, physicalOffsetY),
                printableW: api.getDeviceCaps(hdc, horzRes),
                printableH: api.getDeviceCaps(hdc, vertRes),
                dpiX: api.getDeviceCaps(hdc, logPixelsX),
                dpiY: api.getDeviceCaps(hdc, logPixelsY)
            )

            let docName = encodeWide(options.jobNameStr)
            let jobID: Int32 = docName.withUnsafeBufferPointer { nameBuf in
                var docInfo = DocInfoW()
                docInfo.lpszDocName = nameBuf.baseAddress
                return withUnsafePointer(to: &docInfo) { api.startDocW(hdc, UnsafeRawPointer($0)) }
            }
            if jobID <= 0 {
                return .failure(.failed("StartDocW failed (code \(jobID))"))
            }

            _ = api.setStretchBltMode(hdc, halftone)

            for (index, page) in pages.enumerated() {
                if api.startPage(hdc) <= 0 {
                    _ = api.abortDoc(hdc)
                    return .failure(.failed("StartPage failed on page \(index + 1)"))
                }

                let dest = computeGdiDestRect(caps, srcW: page.width, srcH: page.height, margins: options.pageMargins)
                let bgrx = rgbaToTopDownBGRXOnWhite(page.rgba)
                let bmi = bitmapInfoBytes(
                    width: Int32(page.width),
                    height: Int32(page.height),
                    sizeImage: UInt32(bgrx.count)
                )
                let lines: Int32 = bgrx.withUnsafeBytes { bits in
                    bmi.withUnsafeBytes { info in
                        api.stretchDIBits(
                            hdc,
                            dest.x, dest.y, dest.width, dest.height,
                            0, 0, Int32(page.width), Int32(page.height),
                            bits.baseAddress, info.baseAddress,
                            dibRGBColors, srcCopy
                        )
                    }
                }
                if lines == 0 {
                    _ = api.abortDoc(hdc)
                    return .failure(.failed("StretchDIBits failed on page \(index + 1)"))
                }

                if api.endPage(hdc) <= 0 {
                    _ = api.abortDoc(hdc)
                    return .failure(.failed("EndPage failed on page \(index + 1)"))
                }
            }

            if api.endDoc(hdc) <= 0 {
                return .failure(.failed("EndDoc failed"))
            }
            return .success(.submitted)
        }

        private final class TempSequence: @unchecked Sendable {
            private let lock = NSLock()
            private var next: UInt64 = 1
            func take() -> UInt64 {
                lock.lock()
                defer { lock.unlock() }
                let value = next
                next &+= 1
                return value
            }
        }
        private static let sequence = TempSequence()

        private static func printViaShellVerb(_ bytes: [UInt8], ext: String, options: PrintOptions) -> PrintResult {
            let pid = ProcessInfo.processInfo.processIdentifier
            let seq = sequence.take()
            let stem = sanitizeTempStem(options.jobNameStr)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("rune-print-\(pid)-\(seq)-\(stem).\(ext)")
            do {
                try Data(bytes).write(to: url)
            } catch {
                return .failure(.failed("failed to write temporary \(ext) file: \(error)"))
            }
            guard let api else {
                try? FileManager.default.removeItem(at: url)
                return .failure(.failed("shell32.dll ShellExecuteW is unavailable"))
            }

            let verb = encodeWide("print")
            let file = encodeWide(url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path)
            let hwnd = api.getActiveWindow()
            let result = verb.withUnsafeBufferPointer { verbBuf in
                file.withUnsafeBufferPointer { fileBuf in
                    api.shellExecuteW(hwnd, verbBuf.baseAddress, fileBuf.baseAddress, nil, nil, swHide)
                }
            }
            let code = UInt(bitPattern: result)
            if code > 32 {
                return .success(.submitted)
            }
            try? FileManager.default.removeItem(at: url)
            return .failure(.failed("ShellExecuteW(\"print\") failed for .\(ext) document (code \(code))"))
        }

        static func showNative(_ source: PreparedPrintSource, options: PrintOptions) -> PrintResult {
            switch source {
            case let .pages(pages): return printRasterPages(pages, options: options)
            case let .pdf(bytes): return printViaShellVerb(bytes, ext: "pdf", options: options)
            case let .html(html): return printViaShellVerb(Array(html.utf8), ext: "html", options: options)
            }
        }
    }

    enum Live {
        static func isSupported() -> Bool { true }

        static func print(_ source: PreparedPrintSource, options: PrintOptions) -> PrintResult {
            Native.showNative(source, options: options)
        }
    }
}
#elseif os(Windows)
extension RunePrint.Windows {
    enum Live {
        static func isSupported() -> Bool { false }
        static func print(_ source: PreparedPrintSource, options: PrintOptions) -> PrintResult {
            .success(.unsupported)
        }
    }
}
#endif
