import Foundation

// MARK: - Linux printing (`crates/rune/src/print/linux.rs`)
//
// Ported from upstream 26e7915b1. Upstream prints through the XDG Desktop Portal
// (`org.freedesktop.portal.Print`: `PreparePrint` + `Print` passing a PDF file descriptor over
// `zbus`) only when its optional `dbus` cargo feature is enabled, with a clean `lp` / `lpr` CLI
// fallback. Swift has no D-Bus transport, so the live backend mirrors upstream's non-`dbus` build
// (`lp`, then `lpr`); the portal settings/page-setup builders and response classifier are still
// ported as pure helpers so a future transport can reuse them.
//
// Pure display checks, portal builders, response classifiers, and `lp` / `lpr` argument builders
// live outside `#if os(Linux)` so they compile and run in unit tests on every platform.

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
        /// Resolves `name` against `PATH` to an executable regular file.
        static func programInPath(
            _ name: String,
            environment: [String: String] = ProcessInfo.processInfo.environment
        ) -> String? {
            guard let path = environment["PATH"] else { return nil }
            let fm = FileManager.default
            for dir in path.split(separator: ":", omittingEmptySubsequences: false) {
                let base = dir.isEmpty ? "." : String(dir)
                let candidate = (base as NSString).appendingPathComponent(name)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue,
                   fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
            return nil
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

        /// Writes `bytes` to a fresh `rune-print-<pid>-<seq>.pdf` in the temp dir (exclusive create).
        static func createTempPDF(_ bytes: [UInt8]) -> Result<URL, PrintError> {
            let pid = ProcessInfo.processInfo.processIdentifier
            let seq = sequence.take()
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("rune-print-\(pid)-\(seq).pdf")
            do {
                try Data(bytes).write(to: url, options: [.withoutOverwriting])
            } catch {
                try? FileManager.default.removeItem(at: url)
                return .failure(.failed("failed to create temporary print PDF: \(error)"))
            }
            return .success(url)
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
        static func hasDisplay() -> Bool {
            let env = ProcessInfo.processInfo.environment
            return RunePrint.Linux.hasDisplayEnv(env["DISPLAY"], env["WAYLAND_DISPLAY"])
        }

        static func isSupported() -> Bool {
            CLI.programInPath("lp") != nil || CLI.programInPath("lpr") != nil
        }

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

            let url: URL
            switch CLI.createTempPDF(pdfBytes) {
            case let .success(value): url = value
            case let .failure(error): return .failure(error)
            }
            defer { try? FileManager.default.removeItem(at: url) }
            return CLI.printWithCLI(pdfPath: url.path, options: options)
        }
    }
}
#endif
