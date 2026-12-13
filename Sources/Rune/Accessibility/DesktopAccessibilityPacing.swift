/// Desktop tree publication during continuous motion (`a11y/throttle.rs`).
/// A cooldown alone never asks for another host turn. Only a skipped
/// publication needs a wake, always anchored to the last sync.
internal enum DesktopAccessibilityPacer: Equatable {
    static let interval = 0.080

    case rest
    case cooldown(lastSync: Double)
    case holding(due: Double)
    case commitCooldown(lastSync: Double)
    case holdingCommit(due: Double)

    var deadline: Double? {
        switch self {
        case .holding(let due), .holdingCommit(let due): return due
        default: return nil
        }
    }

    var settlingMotion: Bool {
        switch self {
        case .cooldown, .holding: return true
        default: return false
        }
    }

    /// The input clock is in seconds, independent of the app's animation rate.
    mutating func turn(at now: Double, motion: Bool, streaming: Bool, urgent: Bool,
                       pollCommit: Bool = false) -> Bool {
        let due: Double?
        switch self {
        case .rest: due = nil
        case .cooldown(let last), .commitCooldown(let last):
            due = now >= last ? last + Self.interval : nil
        case .holding(let date), .holdingCommit(let date): due = date
        }
        if !motion && !streaming && !pollCommit {
            // Finishing motion must publish its final position immediately.
            // A non-commit turn between background updates instead keeps
            // the original deadline without arming a fresh wake.
            if !settlingMotion && !urgent, let due, now < due { return false }
            self = .rest
            return true
        }
        if !urgent, let due, now < due {
            self = pollCommit ? .holdingCommit(due: due) : .holding(due: due)
            return false
        }
        self = pollCommit ? .commitCooldown(lastSync: now) : .cooldown(lastSync: now)
        return true
    }
}

internal struct DesktopAccessibilitySync {
    struct Stamp: Equatable {
        let textOrCaret: UInt64
        let announced: UInt32
        let focus: TextUTF8Key?
        let link: Int?
        let windowFocused: Bool
        let modal: TextUTF8Key?
        let scoped: [ModalScopeLayer]
        let urgentProperties: Int

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.textOrCaret == rhs.textOrCaret && lhs.announced == rhs.announced
                && lhs.urgentProperties == rhs.urgentProperties
                && lhs.focus == rhs.focus && lhs.link == rhs.link
                && lhs.windowFocused == rhs.windowFocused && lhs.modal == rhs.modal
                && lhs.scoped.elementsEqual(rhs.scoped, by: {
                    TextUTF8Key.equalBytes($0.modalPath, $1.modalPath)
                        && TextUTF8Key.equalBytes($0.hostPath, $1.hostPath)
                })
        }
    }

    private(set) var pacer = DesktopAccessibilityPacer.rest
    private var sent: Stamp?
    private var commits: UInt64 = 0
    /// Causes accumulate across all commits until the desktop adapter pulls the tree.
    var why: UInt16 = 0
    var textOrCaret: UInt64 = 0

    static func isStreamingCommit(_ why: UInt16, streaming: Bool) -> Bool {
        let allowed = CommitWhy.poll | CommitWhy.retained | CommitWhy.virtual | CommitWhy.dirty
        return streaming && why != 0 && why & ~allowed == 0
    }

    static func isBackgroundPoll(_ why: UInt16) -> Bool {
        let background = CommitWhy.poll | CommitWhy.retained
        return why & background != 0 && isStreamingCommit(why, streaming: true)
    }

    private var propertyCommit: UInt64?
    private var properties = 0

    mutating func propertyStamp(commits: UInt64, hash: () -> Int) -> Int {
        if propertyCommit != commits {
            properties = hash()
            propertyCommit = commits
        }
        return properties
    }

    mutating func turn(at now: Double, motion: Bool, streaming: Bool, urgent: Bool,
                       commits: UInt64, stamp: @autoclosure () -> Stamp) -> Bool {
        let next = stamp()
        let background = !motion && !streaming && !pacer.settlingMotion && Self.isBackgroundPoll(why)
        let flush = urgent || next != sent
            || (!background && self.commits != commits && !Self.isStreamingCommit(why, streaming: streaming))
        guard pacer.turn(at: now, motion: motion, streaming: streaming, urgent: flush,
                         pollCommit: background) else { return false }
        self.commits = commits
        sent = next
        why = 0
        return true
    }
}

extension Runtime {
    /// Only inspect caller-authored live regions and proxy flags. No
    /// accessibility tree projection or editor reads are needed when pacing.
    private func desktopUrgentProperties() -> Int {
        var hash = Hasher()
        for (index, node) in flatNodes.enumerated() {
            let proxy = node.el._cold?.a11yProxy
            let focused = proxy?.focused == true
            let modal = proxy?.modal == true
            let live = node.el.effectiveA11yLiveRegion?.politeness
            guard focused || modal || live != nil else { continue }
            hash.combine(node.nodeId)
            hash.combine(focused)
            hash.combine(modal)
            hash.combine(live)
            guard live != nil else { continue }
            var child = index
            while child < flatNodes.count {
                let part = flatNodes[child]
                if child != index && (part.parentIndex ?? -1) < index { break }
                child += 1
                let el = part.el
                guard !part.isHidden, !el.isA11yHidden, el.opacity > 0.01, !el.isSecure,
                      !el.inheritsSecureText, el.a11yRawRole != "list-marker" else { continue }
                if let text = el.a11yLabel ?? (el.hasEditLens ? nil : A11ySpokenText.spokenText(for: el)) {
                    hash.combine(TextUTF8Key(text))
                }
            }
        }
        return hash.finalize()
    }

    /// Run before pulling the tree or advancing the live announcement queue.
    /// Native geometry-only changes remain eligible for pacing. Live words
    /// and caret-browse changes have their own generation and bypass it.
    internal func shouldSyncDesktopAccessibility(heldWords: Bool = false, at now: Double? = nil) -> Bool {
        let activity = accessibilityActivity
        guard activity.active else { return true }
        guard !activity.viewChanged else { return false }
        let motion = animSources & AnimSource.scroll != 0 || isTouchScrollActive
            || scrollStore.isAnimating || scrollRequestsState.activeGlide != nil || hasActiveWheelGlides
            || pointerCaptured || activeDragOut != nil || isAppDragging()
        let streaming = animSources & (AnimSource.growth | AnimSource.reveal) != 0
        let revision = activity.desktop.textOrCaret
        let properties = activity.desktop.propertyStamp(commits: commitCount) { desktopUrgentProperties() }
        return activity.desktop.turn(
            at: now ?? currentTime / activity.hostTimeScale, motion: motion, streaming: streaming,
            urgent: heldWords || a11yAnnouncement.hasQueued, commits: commitCount,
            stamp: .init(textOrCaret: revision, announced: a11yAnnouncement.count,
                         focus: focusedPath.map(TextUTF8Key.init), link: focusedLinkIndex,
                         windowFocused: windowFocused, modal: activeModalPath.map(TextUTF8Key.init),
                         scoped: modalScopeState.layers, urgentProperties: properties))
    }
}
