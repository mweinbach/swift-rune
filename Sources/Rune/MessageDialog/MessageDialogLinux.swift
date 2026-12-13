import Foundation

// MARK: - Linux message dialogs (`crates/rune/src/message_dialog/linux.rs`)
//
// `zenity` with `kdialog` fallback. Display checks, command-line builders, and output parsers
// compile everywhere for unit tests; the live backend is `#if os(Linux)`.

internal enum MessageDialogLinux {
    /// Whether a graphical Linux session (`DISPLAY` or `WAYLAND_DISPLAY`) is present.
    static func hasDisplayEnv(display: String?, waylandDisplay: String?) -> Bool {
        (display.map { !$0.isEmpty } ?? false) || (waylandDisplay.map { !$0.isEmpty } ?? false)
    }

    /// Argument list and response mapping for a `zenity` invocation.
    struct ZenityPlan: Sendable, Equatable {
        var args: [String]
        var okIndex: Int
        @DialogButtonIndex var cancelIndex: Int?
        var extraButtons: [(label: String, index: Int)]

        static func == (lhs: ZenityPlan, rhs: ZenityPlan) -> Bool {
            lhs.args == rhs.args && lhs.okIndex == rhs.okIndex && lhs.cancelIndex == rhs.cancelIndex
                && lhs.extraButtons.map(\.label) == rhs.extraButtons.map(\.label)
                && lhs.extraButtons.map(\.index) == rhs.extraButtons.map(\.index)
        }
    }

    /// Builds a `zenity` plan. Uses `--no-markup` so error text containing `<` or `&` is shown
    /// literally rather than rejected as invalid Pango markup.
    static func buildZenityPlan(_ dialog: MessageDialog) -> ZenityPlan {
        let buttons = dialog.effectiveButtons
        let defaultIndex = MessageDialog.resolveDefaultButtonIndex(buttons) ?? 0
        let cancelIndex = MessageDialog.resolveCancelButtonIndex(buttons)
        let body = MessageDialog.combinedBody(dialog.messageText, dialog.detailText)

        var args: [String] = []
        let okIndex: Int
        let mappedCancel: Int?
        var extras: [(label: String, index: Int)] = []
        if buttons.count == 1 {
            switch dialog.messageKind {
            case .info: args.append("--info")
            case .warning: args.append("--warning")
            case .error: args.append("--error")
            }
            args.append("--ok-label=\(buttons[0].label)")
            okIndex = 0
            mappedCancel = cancelIndex
        } else {
            args.append("--question")
            let okI: Int
            if cancelIndex == defaultIndex {
                okI = (0..<buttons.count).first { $0 != cancelIndex } ?? 0
            } else {
                okI = defaultIndex
            }
            let cancelI: Int
            if let c = cancelIndex, c != okI {
                cancelI = c
            } else {
                cancelI = (0..<buttons.count).first { $0 != okI } ?? 1
            }
            args.append("--ok-label=\(buttons[okI].label)")
            args.append("--cancel-label=\(buttons[cancelI].label)")
            for (i, button) in buttons.enumerated() where i != okI && i != cancelI {
                args.append("--extra-button=\(button.label)")
                extras.append((button.label, i))
            }
            okIndex = okI
            mappedCancel = cancelI
        }

        if !dialog.titleText.isEmpty {
            args.append("--title=\(dialog.titleText)")
        }
        args.append("--text=\(body)")
        args.append("--no-markup")

        return ZenityPlan(args: args, okIndex: okIndex, cancelIndex: mappedCancel, extraButtons: extras)
    }

    /// Maps a `zenity` exit code and stdout to a `MessageResult`.
    static func parseZenityOutput(exitCode: Int32?, stdout: String, plan: ZenityPlan) -> MessageResult {
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let extra = plan.extraButtons.first(where: { $0.label == trimmed }) {
            return .clicked(extra.index)
        }
        switch exitCode {
        case 0: return .clicked(plan.okIndex)
        case 1: return plan.cancelIndex.map { .clicked($0) } ?? .dismissed
        default: return .dismissed
        }
    }

    /// Argument list and response mapping for a `kdialog` fallback invocation.
    struct KdialogPlan: Sendable, Equatable {
        var args: [String]
        var yesIndex: Int
        @DialogButtonIndex var noIndex: Int?
        @DialogButtonIndex var cancelIndex: Int?
    }

    /// Builds a `kdialog` plan.
    static func buildKdialogPlan(_ dialog: MessageDialog) -> KdialogPlan {
        let buttons = dialog.effectiveButtons
        let cancelIndex = MessageDialog.resolveCancelButtonIndex(buttons)
        let body = MessageDialog.combinedBody(dialog.messageText, dialog.detailText)
        var args: [String] = []

        if !dialog.titleText.isEmpty {
            args.append("--title")
            args.append(dialog.titleText)
        }

        switch buttons.count {
        case 0, 1:
            switch dialog.messageKind {
            case .info: args.append("--msgbox")
            case .warning: args.append("--sorry")
            case .error: args.append("--error")
            }
            args += [body, "--ok-label", buttons[0].label]
            return KdialogPlan(args: args, yesIndex: 0, noIndex: nil, cancelIndex: cancelIndex)
        case 2:
            args.append(dialog.messageKind == .info ? "--yesno" : "--warningyesno")
            args += [body, "--yes-label", buttons[0].label, "--no-label", buttons[1].label]
            return KdialogPlan(args: args, yesIndex: 0, noIndex: 1, cancelIndex: nil)
        default:
            let c = cancelIndex ?? 2
            let nonCancel = (0..<buttons.count).filter { $0 != c }
            let yesI = nonCancel.first ?? 0
            let noI = nonCancel.count > 1 ? nonCancel[1] : 1
            args.append(dialog.messageKind == .info ? "--yesnocancel" : "--warningyesnocancel")
            args += [
                body,
                "--yes-label", buttons[yesI].label,
                "--no-label", buttons[noI].label,
                "--cancel-label", buttons[c].label,
            ]
            return KdialogPlan(args: args, yesIndex: yesI, noIndex: noI, cancelIndex: c)
        }
    }

    /// Maps a `kdialog` exit code to a `MessageResult`.
    static func parseKdialogOutput(exitCode: Int32?, plan: KdialogPlan) -> MessageResult {
        switch exitCode {
        case 0: return .clicked(plan.yesIndex)
        case 1: return plan.noIndex.map { .clicked($0) } ?? .dismissed
        case 2: return plan.cancelIndex.map { .clicked($0) } ?? .dismissed
        default: return .dismissed
        }
    }

    #if os(Linux)
    enum Live {
        private static let hasDisplay: Bool = {
            let env = ProcessInfo.processInfo.environment
            return hasDisplayEnv(display: env["DISPLAY"], waylandDisplay: env["WAYLAND_DISPLAY"])
        }()

        private static let pathDirectories = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map { URL(fileURLWithPath: String($0), isDirectory: true) }

        /// The directory list is stable. The executables themselves may be installed,
        /// removed or replaced while this process is running.
        static func programPath(_ name: String, in directories: [URL] = pathDirectories) -> String? {
            for dir in directories {
                let file = dir.appendingPathComponent(name)
                guard (try? file.resolvingSymlinksInPath()
                    .resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                    FileManager.default.isExecutableFile(atPath: file.path) else { continue }
                return file.path
            }
            return nil
        }

        static func isSupported() -> Bool {
            hasDisplay && (programPath("zenity") != nil || programPath("kdialog") != nil)
        }

        enum Output {
            case missing
            case failed
            case exited(Int32?, String)
        }

        private static func run(_ program: String, _ args: [String]) -> Output {
            guard let path = programPath(program) else { return .missing }
            guard !args.contains(where: { $0.utf8.contains(0) }) else { return .failed }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                return .missing
            } catch {
                return .failed
            }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let code: Int32? = process.terminationReason == .exit ? process.terminationStatus : nil
            return .exited(code, String(decoding: data, as: UTF8.self))
        }

        static func show(_ dialog: MessageDialog) -> MessageResult {
            guard hasDisplay else { return .unsupported }
            return show(dialog, using: run)
        }

        static func show(_ dialog: MessageDialog, using run: (String, [String]) -> Output) -> MessageResult {
            let zenity = buildZenityPlan(dialog)
            switch run("zenity", zenity.args) {
            case let .exited(code, stdout):
                return parseZenityOutput(exitCode: code, stdout: stdout, plan: zenity)
            case .failed:
                return .unsupported
            case .missing:
                break
            }
            let kdialog = buildKdialogPlan(dialog)
            if case let .exited(code, _) = run("kdialog", kdialog.args) {
                return parseKdialogOutput(exitCode: code, plan: kdialog)
            }
            return .unsupported
        }
    }
    #endif
}
