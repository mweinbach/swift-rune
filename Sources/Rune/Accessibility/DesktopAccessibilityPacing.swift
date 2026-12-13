/// Desktop tree publication during continuous motion (`a11y/throttle.rs`).
/// A cooldown alone never asks for another host turn. Only a skipped
/// publication needs a wake, always anchored to the last sync.
internal enum DesktopAccessibilityPacer: Equatable {
    static let interval = 0.080
    static let maximumInterval = 0.250

    static func adaptiveInterval(lastSyncDuration: Double) -> Double {
        min(maximumInterval, max(interval, lastSyncDuration * 2))
    }

    /// Slow platform callbacks must not consume their own cooldown.
    mutating func recordSyncFinished(at now: Double) {
        switch self {
        case .cooldown: self = .cooldown(lastSync: now)
        case .commitCooldown: self = .commitCooldown(lastSync: now)
        case .rest, .holding, .holdingCommit: break
        }
    }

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
                       pollCommit: Bool = false, interval: Double = Self.interval) -> Bool {
        let due: Double?
        switch self {
        case .rest: due = nil
        case .cooldown(let last), .commitCooldown(let last):
            due = last + interval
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
        enum FocusedEdit: Equatable { case stored(Int), custom }
        let inputEdit: FocusedEdit?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.textOrCaret == rhs.textOrCaret && lhs.announced == rhs.announced
                && lhs.urgentProperties == rhs.urgentProperties && lhs.inputEdit == rhs.inputEdit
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
    private(set) var lastSyncDuration: Double = 0

    mutating func recordDispatch(duration: Double, finishedAt: Double) {
        lastSyncDuration = max(0, duration)
        pacer.recordSyncFinished(at: finishedAt)
    }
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

    func isUrgent(motion: Bool, streaming: Bool, commits: UInt64, stamp: Stamp) -> Bool {
        stamp != sent || (!motion && self.commits != commits && !Self.isStreamingCommit(why, streaming: streaming))
    }

    mutating func turn(at now: Double, motion: Bool, streaming: Bool, urgent: Bool,
                       commits: UInt64, stamp next: Stamp) -> Bool {
        let background = !motion && !streaming && !pacer.settlingMotion && Self.isBackgroundPoll(why)
        let flush = urgent || next != sent
            || (!background && isUrgent(motion: motion, streaming: streaming, commits: commits, stamp: next))
        let interval = DesktopAccessibilityPacer.adaptiveInterval(lastSyncDuration: lastSyncDuration)
        guard pacer.turn(at: now, motion: motion, streaming: streaming, urgent: flush,
                         pollCommit: background, interval: interval) else { return false }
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

    /// This check does not read arbitrary user getters as part of the
    /// pacing decision. An active computed editor is conservatively urgent.
    private func focusedAccessibilityEdit() -> DesktopAccessibilitySync.Stamp.FocusedEdit? {
        guard let path = focusedPath, let index = nodeByPath[path],
              flatNodes.indices.contains(index) else { return nil }
        let node = flatNodes[index]
        guard let lens = node.el.handlers.editLens else { return nil }
        guard node.el.handlers.editReadsStoredValue, node.el.handlers.editIsAvailable == nil else {
            return .custom
        }
        let edit = lens.get(state)
        var h = Hasher()
        h.combine(node.nodeId)
        h.combine(edit.anchor)
        h.combine(edit.cursor)
        h.combine(edit.caretAffinity)
        h.combine(edit.textByteCount)
        if !edit.isSecure && !node.el.isSecure && !node.el.inheritsSecureText {
            if edit.textByteCount <= 4096 { h.combine(TextUTF8Key(edit.text)) }
            if let composition = edit.preedit {
                h.combine(TextUTF8Key(composition.text))
                h.combine(composition.cursor)
            }
        }
        if let box = nodeTextLayouts[node.nodeId]?.box {
            h.combine(ObjectIdentifier(box))
            h.combine(box.shapeRevision)
        }
        return .stored(h.finalize())
    }

    var accessibilityMotionActive: Bool {
        isAnimating || hasLiveSizeSprings || accessibilityActivity.windowMotionMoving || windowEffects.moving
            || animSources & AnimSource.scroll != 0 || isTouchScrollActive
            || scrollStore.isAnimating || scrollRequestsState.activeGlide != nil || hasActiveWheelGlides
            || pointerCaptured || activeDragOut != nil || isAppDragging()
    }

    private var accessibilityStreaming: Bool { animSources & (AnimSource.growth | AnimSource.reveal) != 0 }

    private func desktopAccessibilityStamp() -> DesktopAccessibilitySync.Stamp {
        let activity = accessibilityActivity
        let properties = activity.desktop.propertyStamp(commits: commitCount) { desktopUrgentProperties() }
        return .init(textOrCaret: activity.desktop.textOrCaret, announced: a11yAnnouncement.count,
                     focus: focusedPath.map(TextUTF8Key.init), link: focusedLinkIndex,
                     windowFocused: windowFocused, modal: activeModalPath.map(TextUTF8Key.init),
                     scoped: modalScopeState.layers, urgentProperties: properties,
                     inputEdit: focusedAccessibilityEdit())
    }

    var accessibilityUrgent: Bool {
        let activity = accessibilityActivity
        guard activity.active else { return false }
        if activity.activationPending || activity.viewChanged || a11yAnnouncement.hasQueued { return true }
        let stamp = desktopAccessibilityStamp()
        return stamp.inputEdit == .custom || activity.desktop.isUrgent(
            motion: accessibilityMotionActive, streaming: accessibilityStreaming, commits: commitCount, stamp: stamp)
    }

    /// Run before pulling the tree or advancing the live announcement queue.
    /// Native geometry-only changes remain eligible for pacing. Live words
    /// and caret-browse changes have their own generation and bypass it.
    internal func shouldSyncDesktopAccessibility(heldWords: Bool = false, at now: Double? = nil) -> Bool {
        let activity = accessibilityActivity
        guard activity.active else { return true }
        guard !activity.viewChanged else { return false }
        let stamp = desktopAccessibilityStamp()
        let motion = accessibilityMotionActive
        let streaming = accessibilityStreaming
        return activity.desktop.turn(
            at: now ?? currentTime / activity.hostTimeScale, motion: motion, streaming: streaming,
            urgent: heldWords || a11yAnnouncement.hasQueued || stamp.inputEdit == .custom, commits: commitCount,
            stamp: stamp)
    }

    /// Record only the native dispatch cost. The desktop clock advances
    /// independently from an app's slowed animation time.
    func finishAccessibilityDispatch(projectingSince projection: UInt64, started: UInt64) {
        let activity = accessibilityActivity
        guard activity.active else { return }
        let finish = RuneExecutionContext.uptimeNanoseconds
        let duration = Double(finish &- started) * 1e-9
        // The runtime clock was sampled before tree projection. Account for
        // that elapsed time in the deadline but adapt to dispatch cost alone.
        let elapsed = Double(finish &- projection) * 1e-9
        activity.desktop.recordDispatch(duration: duration, finishedAt: currentTime / activity.hostTimeScale + elapsed)
    }
}
