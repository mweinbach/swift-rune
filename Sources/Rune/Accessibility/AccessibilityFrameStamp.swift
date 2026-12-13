import RuneMotion

/// Native adapters can have different publication cadences. Each keeps its
/// own stamp while sharing an index of the mounted layout's dynamic inputs.
internal struct AccessibilityFrameStamp: Equatable {
    let source: AccessibilityFrameIndex
    let content: Int
    let presentation: UInt64
    let focus: TextUTF8Key?
    let link: Int?

    func sameContent(as other: Self) -> Bool {
        source === other.source && content == other.content && focus == other.focus && link == other.link
    }
}

internal final class AccessibilityFrameIndex: Equatable {
    static func == (lhs: AccessibilityFrameIndex, rhs: AccessibilityFrameIndex) -> Bool { lhs === rhs }

    private struct Key: Equatable {
        let commit: UInt64
        let layout: UInt64
        let generation: UInt64
        let live: UInt64
        let storage: UInt
        let count: Int
    }
    private var key: Key?
    var trackingPresentation: Bool { key != nil && !hasCustomEditor }
    private var watched: [Int] = []
    private var scrollers: [Int] = []
    private var live: [Int] = []
    private var hasCustomEditor = false
    private(set) var clips: [Range<Int>] = []
    private(set) var scanned = 0
    private(set) var scannedClips = 0
    var presentation: UInt64 = 0

    var estimatedBytes: Int {
        PaintKeep.bytes(watched) + PaintKeep.bytes(scrollers)
            + PaintKeep.bytes(live) + PaintKeep.bytes(clips)
    }

    func rest() {
        AccessibilityBufferTrim.array(&watched, floor: 16)
        AccessibilityBufferTrim.array(&scrollers, floor: 16)
        AccessibilityBufferTrim.array(&live, floor: 16)
        AccessibilityBufferTrim.array(&clips, floor: 16)
    }

    /// The flat layout is in preorder. A nested clip is covered by its outer
    /// viewport, including children promoted through presentation-only nodes.
    private func index<State>(_ runtime: Runtime<State>, key: Key) {
        self.key = key
        watched.removeAll(keepingCapacity: true)
        scrollers.removeAll(keepingCapacity: true)
        live.removeAll(keepingCapacity: true)
        clips.removeAll(keepingCapacity: true)
        hasCustomEditor = false
        var outer: Int?
        var hiddenRoot: Int?
        for i in runtime.flatNodes.indices {
            let node = runtime.flatNodes[i]
            if let start = outer, (node.parentIndex ?? -1) < start {
                clips.append(start..<i)
                outer = nil
            }
            if let parent = hiddenRoot {
                if (node.parentIndex ?? -1) >= parent { continue }
                hiddenRoot = nil
            }
            if node.isHidden || node.el.isA11yHidden || node.el.opacity <= 0.01 {
                hiddenRoot = i
                continue
            }
            if outer == nil, node.el._cold?.a11yProxy?.clip == true { outer = i }
            let editor = node.el.hasEditLens
            // A custom or computed accessor may re-enter the runtime. Only
            // watch fields backed directly by stored value properties.
            if editor && (!node.el.handlers.editReadsStoredValue || node.el.handlers.editIsAvailable != nil) {
                hasCustomEditor = true
            }
            if editor || node.el.isHelpWhenTruncated || runtime.hasActiveTextLinks(node.el) ||
                !node.el.pillChips.isEmpty || (!node.el.isSecure &&
                (node.el.isSelectable || node.el._cold?.positionedTextPayload != nil ||
                 runtime.nodeTextLayouts[node.nodeId]?.box.paragraphs != nil)) {
                watched.append(i)
            }
            if !node.el.layout.scrollAxes.isEmpty { scrollers.append(i) }
            if node.el.liveText != nil || node.el._cold?.liveRangeValueBinding != nil { live.append(i) }
        }
        if let start = outer { clips.append(start..<key.count) }
        if AccessibilityBufferTrim.oversized(watched.capacity, watched.count)
            || AccessibilityBufferTrim.oversized(scrollers.capacity, scrollers.count)
            || AccessibilityBufferTrim.oversized(live.capacity, live.count)
            || AccessibilityBufferTrim.oversized(clips.capacity, clips.count) {
            rest()
        }
    }

    func sample<State>(_ runtime: Runtime<State>, title: String?,
                       announcement: AccessibilityAnnouncement) -> AccessibilityFrameStamp? {
        let next = Key(commit: runtime.commitCount, layout: runtime.layoutCommitGen,
                       generation: runtime.liveLayoutGeneration, live: runtime.accessibilityLiveRevision,
                       storage: runtime.flatNodes.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) },
                       count: runtime.flatNodes.count)
        if key != next {
            index(runtime, key: next)
            runtime.accessibilityProjectionCache?.syncGauge()
            scanned = next.count
        } else {
            scanned = watched.count
        }
        scannedClips = 0
        guard !hasCustomEditor, next.count > 0 else { return nil }
        var content = Hasher()
        content.combine(next.commit)
        content.combine(next.layout)
        content.combine(next.generation)
        content.combine(next.live)
        content.combine(Spell.revision())
        content.combine(runtime.spellPauseSignature)
        content.combine(next.storage)
        content.combine(next.count)
        content.combine(runtime.accessibilityActivity.desktop.textOrCaret)
        content.combine(runtime.viewport)
        content.combine(runtime.pixelScale)
        content.combine(runtime.windowFocused)
        content.combine(runtime.cxSettings.viewDefaults.webFocus)
        // Motion itself is not semantic. A paint-only transition settling
        // without a new presented rect or scale must not force a walk.
        content.combine(runtime.scene.exiting)
        content.combine(title.map(TextUTF8Key.init))
        content.combine(runtime.activeModalPath.map(TextUTF8Key.init))
        for layer in runtime.modalScopeState.layers {
            content.combine(TextUTF8Key(layer.hostPath))
            content.combine(TextUTF8Key(layer.modalPath))
        }
        content.combine(announcement.count)
        content.combine(announcement.politeness.rawValue)
        content.combine(TextUTF8Key(announcement.text))
        for i in scrollers {
            let path = runtime.flatNodes[i].path
            let offset = runtime.scrollOffsets[path] ?? .zero
            content.combine(runtime.scrollCommands.offset(offset, path: path))
            content.combine(runtime.scrollMaxExtents[path])
            content.combine(runtime.wideScrollLayouts[path]?.maximum)
            content.combine(runtime.presentedScales[path])
            content.combine(runtime.hitGeometryByPath[path]?.turn?.homography)
        }
        for i in live {
            let el = runtime.flatNodes[i].el
            content.combine(el.liveText?.accessibilityRevision)
            content.combine(el.effectiveA11yRange?.value.bitPattern)
        }
        for i in watched {
            let node = runtime.flatNodes[i]
            if node.el.hasEditLens, let lens = node.el.handlers.editLens {
                let edit = node.el.withEditDisplayOverrides(lens.get(runtime.state))
                let secure = node.el.isSecure || node.el.inheritsSecureText || edit.isSecure
                content.combine(secure)
                content.combine(edit.multiline)
                content.combine(edit.focused)
                content.combine(runtime.inputScroll[node.path])
                if !secure {
                    // Swift's model can be edited directly between commits.
                    // Equal-length substitutions and preedit changes also count.
                    content.combine(TextUTF8Key(edit.a11yExposedText))
                    content.combine(edit.a11yExposedSelection)
                    // Formatting alone can add, remove or split heading wrappers.
                    if edit.blockStorage.hasOverride(where: { $0.isHeading }) {
                        for run in edit.blockStorage.runs where run.block.isHeading {
                            content.combine(run.start)
                            content.combine(run.end)
                            content.combine(run.block.headingLevel)
                        }
                        content.combine(edit.softBreaks)
                    }
                    content.combine(edit.caretAffinity)
                    content.combine(edit.preedit?.text.utf8.count)
                    content.combine(edit.preedit?.cursor)
                    content.combine(node.el.spellcheck || edit.spellcheckEnabled)
                    content.combine(node.el._cold?.spellcheckSkippedRanges)
                }
            }
            if let boxes = runtime.linkBoxesByPath[node.path] {
                content.combine(boxes.count)
                for box in boxes {
                    content.combine(box.linkIndex)
                    content.combine(box.windowUnion)
                }
            }
            if node.el.isHelpWhenTruncated {
                content.combine(runtime.nodeHelpText(i, geometry: runtime.hitGeometryByPath).map(TextUTF8Key.init))
            }
            if let box = runtime.nodeTextLayouts[node.nodeId]?.box {
                content.combine(ObjectIdentifier(box))
                // Every in-place reshape advances this revision, including changes to the
                // elided byte range or marker length. Never sample a protected marker.
                content.combine(box.shapeRevision)
                content.combine(box.paragraphs?.waiting)
            }
            content.combine(runtime.presentedScales[node.path])
            content.combine(runtime.presentedRectByPath[node.path] ?? node.targetRect)
        }
        for range in clips {
            scannedClips += range.count
            for i in range {
                let node = runtime.flatNodes[i]
                content.combine(runtime.presentedRectByPath[node.path] ?? node.targetRect)
            }
        }
        return AccessibilityFrameStamp(source: self, content: content.finalize(), presentation: presentation,
                                       focus: runtime.focusedPath.map(TextUTF8Key.init), link: runtime.focusedLinkIndex)
    }
}

extension Runtime {
    /// Update the geometry revision only for a changed presentation. A focus
    /// ring repaint often leaves all frames untouched. Keep the cheap write
    /// for apps without a reader and for individual retained-scroll patches.
    internal func publishPresentedRects(_ next: FrameGeometry<MotionRect>) {
        if accessibilityProjectionCache?.frameIndex.trackingPresentation == true,
           next.samePresentation(as: presentedRectByPath) { return }
        presentedRectByPath = next
    }

    internal func accessibilityFrameStamp(title: String?, announcement: AccessibilityAnnouncement)
        -> AccessibilityFrameStamp? {
        let cache = accessibilityProjectionCache ?? AccessibilityProjectionCache()
        accessibilityProjectionCache = cache
        return cache.frameIndex.sample(self, title: title, announcement: announcement)
    }
}
