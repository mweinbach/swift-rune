import Foundation
#if os(Linux)
import Glibc
#if canImport(CRuneDesktopServices)
import CRuneDesktopServices
#endif
#elseif os(macOS)
import Darwin
#endif

// MARK: - Linux printing (`crates/rune/src/print/linux.rs`)

// Interactive jobs use the XDG Print portal and pass the prepared PDF by
// descriptor. Silent jobs and unavailable portals use the system spooler.

extension RunePrint {
    enum Linux {
        /// Points-to-millimeters conversion factor (`25.4 mm / 72 pt`).
        static let ptToMM: Double = 25.4 / 72.0

        /// Returns `true` when a graphical Linux session (`DISPLAY` or `WAYLAND_DISPLAY`) is set.
        static func hasDisplayEnv(_ display: String?, _ waylandDisplay: String?) -> Bool {
            (display.map { !$0.isEmpty } ?? false) || (waylandDisplay.map { !$0.isEmpty } ?? false)
        }

        /// Maps `PaperSize` to a CUPS / PPD media name.
        static func paperPPDName(_ paper: PaperSize) -> String {
            switch paper {
            case .letter: return "Letter"
            case .a4: return "A4"
            case .legal: return "Legal"
            case .custom:
                let (w, h) = paper.portraitPoints()
                return "Custom.\(saturatingUInt32(w.rounded()))x\(saturatingUInt32(h.rounded()))pt"
            }
        }

        /// Rust `f32 as u32` (saturating, NaN -> 0).
        private static func saturatingUInt32(_ v: Float) -> UInt32 {
            if v.isNaN || v <= 0 { return 0 }
            if v >= 4_294_967_296.0 { return UInt32.max }
            return UInt32(v)
        }

        /// Orientation string expected by `org.freedesktop.portal.Print` (GTK PrintSettings /
        /// PageSetup).
        static func orientationStr(_ orientation: PageOrientation) -> String {
            switch orientation {
            case .portrait: return "portrait"
            case .landscape: return "landscape"
            }
        }

        /// Key-value string entries for `org.freedesktop.portal.Print.PreparePrint`'s `settings`
        /// dict.
        static func portalPrintSettings(_ options: PrintOptions) -> [PortalSetting] {
            [
                PortalSetting(key: "orientation", value: orientationStr(options.pageOrientation)),
                PortalSetting(key: "n-copies", value: String(options.copyCount)),
            ]
        }

        struct PortalSetting: Equatable, Sendable {
            var key: String
            var value: String
        }

        /// Page setup values (millimeters + PPD name + orientation) for
        /// `org.freedesktop.portal.Print.PreparePrint`'s `page_setup` dict.
        struct PortalPageSetup: Equatable, Sendable {
            var ppdName: String
            var orientation: String
            var widthMM: Double
            var heightMM: Double
            var marginTopMM: Double
            var marginBottomMM: Double
            var marginLeftMM: Double
            var marginRightMM: Double

            static func fromOptions(_ options: PrintOptions) -> PortalPageSetup {
                let (short, long) = options.pagePaperSize.portraitPoints()
                let (effW, effH) = options.effectivePagePoints()
                let m = options.pageMargins.clamped(pageW: effW, pageH: effH)
                return PortalPageSetup(
                    ppdName: paperPPDName(options.pagePaperSize),
                    orientation: orientationStr(options.pageOrientation),
                    widthMM: Double(short) * ptToMM,
                    heightMM: Double(long) * ptToMM,
                    marginTopMM: Double(m.topPt) * ptToMM,
                    marginBottomMM: Double(m.bottomPt) * ptToMM,
                    marginLeftMM: Double(m.leftPt) * ptToMM,
                    marginRightMM: Double(m.rightPt) * ptToMM
                )
            }
        }

        /// Classifies an XDG portal `Request::Response` numeric status code.
        static func classifyPortalResponse(_ code: UInt32) -> Result<PrintOutcome, PrintError> {
            switch code {
            case 0: return .success(.submitted)
            case 1: return .success(.cancelled)
            default: return .failure(.failed("XDG Print portal failed with status \(code)"))
            }
        }

        /// Builds command-line arguments for CUPS `lp`.
        static func buildLpArgs(_ options: PrintOptions, pdfPath: String) -> [String] {
            var args = [
                "-t",
                options.jobNameStr,
                "-n",
                String(options.copyCount),
                "-o",
                "media=\(paperPPDName(options.pagePaperSize))",
            ]
            if options.pageOrientation == .landscape {
                args.append("-o")
                args.append("landscape")
            }
            args.append("--")
            args.append(pdfPath)
            return args
        }

        /// Builds command-line arguments for BSD/CUPS `lpr`.
        static func buildLprArgs(_ options: PrintOptions, pdfPath: String) -> [String] {
            var args = [
                "-T",
                options.jobNameStr,
                "-#",
                String(options.copyCount),
            ]
            if options.pageOrientation == .landscape {
                args.append("-o")
                args.append("landscape")
            }
            args.append("--")
            args.append(pdfPath)
            return args
        }
    }
}

// The CLI spooler helpers need `Foundation.Process`; they compile on macOS too so the shared logic is
// type-checked on the primary dev platform, but only the Linux backend calls them.
#if os(macOS) || os(Linux)
extension RunePrint.Linux {
    enum CLI {
        private static let pathDirectories = directories(in: ProcessInfo.processInfo.environment)

        private static func directories(in environment: [String: String]) -> [String] {
            guard let path = environment["PATH"] else { return [] }
            return path.split(separator: ":", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? "." : String($0) }
        }

        /// Keep the path search list but check availability on each request.
        static func programInPath(_ name: String, environment: [String: String]? = nil) -> String? {
            let paths = environment.map(directories(in:)) ?? pathDirectories
            for directory in paths {
                let candidate = (directory as NSString).appendingPathComponent(name)
                var info = stat()
                if stat(candidate, &info) == 0,
                   (info.st_mode & S_IFMT) == S_IFREG, info.st_mode & 0o111 != 0 {
                    return candidate
                }
            }
            return nil
        }

        /// A single owned descriptor is kept open through both portal calls.
        /// Only unlink a file this process successfully created.
        final class SpoolFile {
            let url: URL
            let file: FileHandle

            init(_ bytes: [UInt8], at url: URL) throws {
                let fd = open(url.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, mode_t(0o600))
                guard fd >= 0 else {
                    throw PrintError.failed("failed to create temporary print PDF: \(String(cString: strerror(errno)))")
                }
                self.url = url
                file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                do {
                    try file.write(contentsOf: Data(bytes))
                    try file.seek(toOffset: 0)
                } catch {
                    throw PrintError.failed("failed to write temporary print PDF: \(error)")
                }
            }

            deinit { try? FileManager.default.removeItem(at: url) }
        }

        static func createTempPDF(_ bytes: [UInt8]) -> Result<SpoolFile, PrintError> {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("rune-print-\(UUID().uuidString).pdf")
            do { return .success(try SpoolFile(bytes, at: url)) }
            catch let error as PrintError { return .failure(error) }
            catch { return .failure(.failed(String(describing: error))) }
        }

        enum RunOutcome {
            case notFound
            case exited(success: Bool, status: String, stderr: String)
            case launchFailed(String)
        }

        static func run(_ program: String, _ args: [String]) -> RunOutcome {
            guard let executable = programInPath(program) else { return .notFound }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            let stderrPipe = Pipe()
            process.standardError = stderrPipe
            process.standardOutput = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return .launchFailed("\(error)")
            }
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let stderr = String(decoding: errData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let status: String
            switch process.terminationReason {
            case .exit: status = "exit status: \(process.terminationStatus)"
            case .uncaughtSignal: status = "signal: \(process.terminationStatus)"
            @unknown default: status = "status: \(process.terminationStatus)"
            }
            return .exited(success: process.terminationReason == .exit && process.terminationStatus == 0,
                           status: status, stderr: stderr)
        }

        /// `print_with_cli`: `lp`, falling back to `lpr` only when `lp` is not installed.
        static func printWithCLI(pdfPath: String, options: PrintOptions) -> PrintResult {
            switch run("lp", RunePrint.Linux.buildLpArgs(options, pdfPath: pdfPath)) {
            case let .exited(success, status, stderr):
                if success { return .success(.submitted) }
                return .failure(.failed(stderr.isEmpty ? "lp exited with status \(status)" : "lp failed: \(stderr)"))
            case let .launchFailed(why):
                return .failure(.failed("failed to invoke lp: \(why)"))
            case .notFound:
                break
            }

            switch run("lpr", RunePrint.Linux.buildLprArgs(options, pdfPath: pdfPath)) {
            case let .exited(success, status, stderr):
                if success { return .success(.submitted) }
                return .failure(.failed(stderr.isEmpty ? "lpr exited with status \(status)" : "lpr failed: \(stderr)"))
            case let .launchFailed(why):
                return .failure(.failed("failed to invoke lpr: \(why)"))
            case .notFound:
                return .success(.unsupported)
            }
        }
    }
}
#endif

#if os(Linux)
extension RunePrint.Linux {
    enum Live {
        private static let displayAvailable: Bool = {
            let env = ProcessInfo.processInfo.environment
            return RunePrint.Linux.hasDisplayEnv(env["DISPLAY"], env["WAYLAND_DISPLAY"])
        }()

        static func hasDisplay() -> Bool { displayAvailable }

        static func isSupported() -> Bool {
            #if canImport(CRuneDesktopServices)
            if hasDisplay() { return true }
            #endif
            return CLI.programInPath("lp") != nil || CLI.programInPath("lpr") != nil
        }

        #if canImport(CRuneDesktopServices)
        /// Only an unavailable portal permits a silent fallback to the CLI.
        static func portalPrint(file: FileHandle, options: PrintOptions) -> PrintResult? {
            let page = PortalPageSetup.fromOptions(options)
            let size = RunePortalPageSize(width_mm: page.widthMM, height_mm: page.heightMM,
                margin_top_mm: page.marginTopMM, margin_bottom_mm: page.marginBottomMM,
                margin_left_mm: page.marginLeftMM, margin_right_mm: page.marginRightMM)
            var status: UInt32 = 0
            var diagnostic: UnsafeMutablePointer<CChar>?
            defer { rune_print_free(diagnostic) }
            switch rune_linux_print_pdf(RuneAppIdentity.appId, file.fileDescriptor, options.jobNameStr,
                                        page.ppdName, page.orientation, options.copyCount, size,
                                        &status, &diagnostic) {
            case 1: return classifyPortalResponse(status)
            case 0: return nil
            default:
                return .failure(.failed(diagnostic.map { String(cString: $0) } ?? "XDG Print portal failed"))
            }
        }
        #endif

        static func print(_ source: PreparedPrintSource, options: PrintOptions) -> PrintResult {
            let pdfBytes: [UInt8]
            switch source {
            case let .pdf(bytes):
                pdfBytes = bytes
            case let .pages(pages):
                switch RunePrint.PDF.encodePages(pages, options: options) {
                case let .success(bytes): pdfBytes = bytes
                case let .failure(error): return .failure(error)
                }
            case .html:
                return .success(.unsupported)
            }

            let spool: CLI.SpoolFile
            switch CLI.createTempPDF(pdfBytes) {
            case let .success(value): spool = value
            case let .failure(error): return .failure(error)
            }
            return withExtendedLifetime(spool) {
                #if canImport(CRuneDesktopServices)
                if options.showsDialog, hasDisplay(),
                   let result = portalPrint(file: spool.file, options: options) {
                    return result
                }
                #endif
                return CLI.printWithCLI(pdfPath: spool.url.path, options: options)
            }
        }
    }
}
#endif
