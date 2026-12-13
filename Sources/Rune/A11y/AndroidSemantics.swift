import Foundation
import RuneMotion

/// Android virtual IDs survive reordering and are retired when the element unmounts.
final class AndroidSemanticTree {
    struct Node: Encodable, Equatable {
        let id: Int32
        let parent: Int32
        let role, name: String
        let value, help: String?
        let rect: [Int32]
        let focused, focusable, disabled, selected, secure, readOnly: Bool
        let checked: String?
        let range: A11yRange?
        let selection: [Int]?
        let liveRegion: LiveRegionPoliteness?
        let actions: [AccessibilityAction]
        let busy: Bool
        let invalid: Bool
        let expanded: Bool?
        var metadata: AndroidNodeSemantics?
        var heading: Bool { ((metadata?.flags ?? 0) & AndroidA11yFlags.heading) != 0 }
        var screenReaderFocusable: Bool { ((metadata?.flags ?? 0) & AndroidA11yFlags.screenReaderFocusable) != 0 }
    }

    private var ids: [AccessibilityIdentity: Int32] = [:]
    private var nextID: Int32 = 1
    private var index = AndroidA11yTreeIndex()
    private(set) var paneEvents: [AndroidPaneEvent] = []

    func customAction(_ virtualViewID: Int32, androidID: Int32) -> Int32? {
        guard targets[virtualViewID] != nil else { return nil }
        return index.resolveCustomAction(virtualViewID, androidID: androidID)?.actionID
    }
    private(set) var targets: [Int32: String] = [:]

    /// Retire virtual view IDs when TalkBack disconnects. Keep the sequence so
    /// callbacks from an earlier attachment cannot address a newly mounted node.
    func deactivate() {
        ids.removeAll(keepingCapacity: true)
        index = AndroidA11yTreeIndex()
        paneEvents.removeAll(keepingCapacity: true)
        targets.removeAll(keepingCapacity: true)
    }

    func project(_ root: AccessibilityNode, viewport: MotionRect, scale: Float) -> [Node] {
        var updated: [AccessibilityIdentity: Int32] = [:]
        var paths: [Int32: String] = [:]
        var result: [Node] = []
        var descriptors: [(UInt64, AndroidA11yNodeData)] = []
        var inputFocus: UInt64?
        func pixel(_ point: Float) -> Int32 {
            let value = (Double(point) * Double(scale)).rounded()
            return value.isFinite ? Int32(min(Double(Int32.max), max(Double(Int32.min), value))) : 0
        }
        func add(_ node: AccessibilityNode, identity: AccessibilityIdentity, parent: Int32, clip: MotionRect) -> UInt64? {
            let id: Int32
            if let existing = ids[identity] { id = existing }
            else {
                guard nextID < Int32.max else { return nil }
                id = nextID
                nextID += 1
            }
            updated[identity] = id
            paths[id] = node.runtimePath ?? node.id
            let rect = MotionRect(left: max(clip.left, node.frame.left), top: max(clip.top, node.frame.top),
                                  right: min(clip.right, node.frame.right), bottom: min(clip.bottom, node.frame.bottom))
            let checked = node.toggled?.rawValue ?? ([ElementRole.checkbox, .switchControl, .radio, .menuItemCheckbox, .menuItemRadio].contains(node.role)
                ? (node.value == "mixed" ? "mixed" : (node.value == "true" || node.isSelected ? "true" : "false")) : nil)
            var selection: [Int]?
            if !node.isSecure, [.textInput, .multilineTextInput, .searchbox].contains(node.role), let value = node.value,
               let range = node.textSelection, range.count == 4 {
                selection = [range[1], range[3]].map { ImeUTF16Bridge.utf16Offset(in: value, fromUTF8Offset: $0) }
            }
            let resolvedName = AccessibilityDump.resolvedName(for: node) ?? ""
            result.append(Node(id: id, parent: parent, role: node.nativeRoleName,
                               name: resolvedName, value: node.isSecure ? nil : node.value,
                               help: node.help ?? node.placeholder,
                               rect: [pixel(rect.left), pixel(rect.top), pixel(rect.right), pixel(rect.bottom)],
                               focused: node.isFocused, focusable: node.acceptsAccessibilityFocus,
                               disabled: node.isDisabled, selected: node.isSelected, secure: node.isSecure,
                               readOnly: node.isReadOnly, checked: checked, range: node.nativeRange,
                               selection: selection, liveRegion: node.liveRegion, actions: node.actions,
                               busy: node.isBusy, invalid: node.isInvalid, expanded: node.isExpanded))

            let nativeID = UInt64(id)
            index.bindVirtualView(id, nodeID: nativeID)
            if node.isFocused { inputFocus = nativeID }
            var children: [UInt64] = []
            children.reserveCapacity(node.children.count)
            var occurrences: [TextUTF8Key: Int] = [:]
            for child in node.children {
                if let childID = add(child, identity: AccessibilityIdentity(child, parent: identity, occurrences: &occurrences),
                                     parent: id, clip: node.clipsNativeChildren ? rect : clip) {
                    children.append(childID)
                }
            }
            let data = AndroidA11yNodeData(node, label: resolvedName, children: children)
            descriptors.append((nativeID, data))
            return nativeID
        }

        var occurrences: [TextUTF8Key: Int] = [:]
        let identity = AccessibilityIdentity(root, parent: nil, occurrences: &occurrences)
        if let rootID = add(root, identity: identity, parent: -1, clip: viewport) {
            paneEvents = index.applyUpdateAndPaneEvents(.init(root: rootID, focus: inputFocus ?? rootID, nodes: descriptors))
            for i in result.indices {
                let metadata = index.semanticsForNode(UInt64(result[i].id))
                if !metadata.isEmpty { result[i].metadata = metadata }
            }
        } else {
            index = AndroidA11yTreeIndex()
            paneEvents = []
        }
        for id in targets.keys where paths[id] == nil { index.forgetVirtualView(id) }
        ids = updated
        targets = paths
        return result
    }
}

extension TextEdit {
    /// Android deletes on either side of the selection and preserves that selection. Keep secure
    /// model bytes in Swift while respecting Android's two distinct definitions of a character.
    mutating func deleteAndroidSurrounding(before: Int, after: Int, codePoints: Bool) {
        guard before >= 0, after >= 0 else { return }
        let original = text
        let selected = selectedUTF8Range
        let left = original.utf8.index(original.utf8.startIndex, offsetBy: selected.lowerBound)
        let right = original.utf8.index(original.utf8.startIndex, offsetBy: selected.upperBound)
        let from: Int, to: Int
        if codePoints {
            let units = original.unicodeScalars
            let lower = units.index(left, offsetBy: -before, limitedBy: units.startIndex) ?? units.startIndex
            let upper = units.index(right, offsetBy: after, limitedBy: units.endIndex) ?? units.endIndex
            from = original.utf8.distance(from: original.startIndex, to: lower)
            to = original.utf8.distance(from: original.startIndex, to: upper)
        } else {
            let units = original.utf16
            let lower = units.distance(from: units.startIndex, to: left)
            let upper = units.distance(from: units.startIndex, to: right)
            from = ImeUTF16Bridge.utf8Offset(in: original, fromUTF16Offset: lower - min(before, lower))
            let end = upper + min(after, units.count - upper)
            var boundary = units.index(units.startIndex, offsetBy: end)
            if boundary.samePosition(in: original.unicodeScalars) == nil { units.formIndex(after: &boundary) }
            to = original.utf8.distance(from: original.startIndex, to: boundary)
        }
        guard from != selected.lowerBound || to != selected.upperBound else { return }
        let reversed = anchor > cursor
        let preserved = String(original[left..<right])
        setSelectionRaw(anchor: from, cursor: to)
        insert(preserved)
        let end = from + preserved.utf8.count
        setSelectionRaw(anchor: reversed ? end : from, cursor: reversed ? from : end)
    }
}

#if os(Android)
import CRuneAndroid

/// Exactly one JNI peer belongs to a View. Keep that peer for the whole
/// Activity while switching the typed runtime underneath it. System pickers
/// may reply after the owning page has been covered or closed.
@MainActor
final class AndroidSemanticChannel {
    let pages: AndroidPageStack?
    private(set) var peer: OpaquePointer?
    private var receiver: ((String, Int32, Data) -> Bool)?
    private var preferences: Data?
    let imeInsets = AndroidImeInsetSession()
    var back: ((BackGestureEvent) -> Bool)?
    var trim: ((AndroidTrimMemoryAction) -> Bool)?
    var inspect: ((String) -> Bool)?
    private var hostOptions: Int32?
    private var embeddedSecure = false

    func setEmbeddedSecure(_ secure: Bool) {
        embeddedSecure = secure
    }

    func syncCapture() {
        guard let flags = hostOptions else { return }
        publishOptions(back: flags & 1 != 0, network: flags & 2 != 0, cursor: flags >> 8)
    }

    func publishOptions(back: Bool, network: Bool, cursor: Int32) {
        let secure = pages?.excludeFromCapture ?? embeddedSecure
        let flags: Int32 = (back ? 1 : 0) | (network ? 2 : 0) | (secure ? 4 : 0) | (cursor << 8)
        guard let peer, hostOptions != flags else { return }
        if rune_android_semantics_options(peer, flags) != 0 { hostOptions = flags }
    }
    var saveState: (() -> [UInt8]?)?
    var restoreState: (([UInt8]) -> Bool)?

    init(activity: UnsafeMutableRawPointer, pages: AndroidPageStack? = nil) {
        self.pages = pages
        peer = rune_android_semantics_open(activity, Unmanaged.passUnretained(self).toOpaque()) { box, name, id, bytes, size in
            guard let box, let name else { return 0 }
            let owner = Unmanaged<AndroidSemanticChannel>.fromOpaque(box).takeUnretainedValue()
            let data = bytes.map { Data(bytes: $0, count: Int(size)) } ?? Data()
            return MainActor.assumeIsolated { owner.perform(String(cString: name), id: id, data: data) ? 1 : 0 }
        }
    }

    func bind(_ handler: @escaping (String, Int32, Data) -> Bool) {
        receiver = handler
        if let preferences { _ = handler("systemSettings", -1, preferences) }
    }

    func unbind() { receiver = nil }

    private func perform(_ op: String, id: Int32, data: Data) -> Bool {
        if op == "inspectSocket" {
            guard MobileInspectionController.toolingEnabled, !data.isEmpty,
                  let endpoint = String(data: data, encoding: .utf8) else { return false }
            return inspect?(endpoint) ?? false
        }
        if op == "systemSettings" { preferences = data }
        if op == "clockChanged", let pages, let kind = AndroidMachine.clockChangeKind(id) {
            pages.notifyClockChange(kind)
            return true
        }
        if op == "trimMemory" {
            guard let action = AndroidTrimMemoryAction.classify(id) else { return false }
            return trim?(action) ?? false
        }
        if op == "saveState" {
            guard let bytes = pages?.saveState() ?? saveState?(), !bytes.isEmpty,
                  bytes.count <= maxSavedStateBytes else { return false }
            return bytes.withUnsafeBufferPointer {
                rune_android_publish_saved_state(peer, $0.baseAddress, Int32($0.count)) != 0
            }
        }
        if op == "restoreState" {
            guard !data.isEmpty && data.count <= maxSavedStateBytes else { return false }
            return pages?.restoreSavedState(Array(data)) ?? restoreState?(Array(data)) ?? false
        }
        if let pages {
            switch op {
            case "incomingShare": return pages.links.receiveShare(data)
            case "incomingUrl": return pages.links.receive(data)
            case "filePick":
                guard let (id, result) = AndroidPicker.answer(data) else { return false }
                return pages.deliverDocumentPick(id, result)
            case "presence":
                guard let reply = AndroidUserPresence.answer(data) else { return false }
                return pages.deliverUserPresence(reply.id, reply.result)
            default: break
            }
        }
        return receiver?(op, id, data) == true
    }

    func close() {
        receiver = nil
        back = nil
        trim = nil
        saveState = nil
        restoreState = nil
        rune_android_semantics_close(peer)
        peer = nil
    }
}

@MainActor
final class AndroidSemanticBridge<State> {
    private struct Snapshot: Encodable, Equatable {
        let nodes: [AndroidSemanticTree.Node]
        var paneEvents: [AndroidPaneEvent]?
        let announcement: String?
        let announcementCount: UInt32
    }
    private let runtime: Runtime<State>
    private let channel: AndroidSemanticChannel
    private let tree = AndroidSemanticTree()
    private var peer: OpaquePointer? { channel.peer }
    private var previousTree: Snapshot?
    private var lastFrame: AccessibilityFrameStamp?
    private var previousField: AndroidNativeField?
    private var wasObserved = false
    private let selection = AndroidSelectionHost()
    private let documents = AndroidDocumentHost()
    let admission = AndroidFrameAdmission()
    private let settings: AndroidHostSettings
    private let links = AndroidLinks()
    private var incomingShares: IncomingShareInbox.Listening?
    private var incomingURLs: IncomingURLInbox.Listening?

    func bindMemoryWarning(_ hook: @escaping (AndroidTrimMemoryAction) -> Bool) {
        channel.trim = hook
    }

    func bindSavedState(save: @escaping () -> [UInt8]?, restore: @escaping ([UInt8]) -> Bool) {
        channel.saveState = save
        channel.restoreState = restore
    }

    var displayHz: Float { rune_android_semantics_display_hz(peer) }

    private var backGestureActive = false

    func suspendWork() {
        admission.reset()
        if backGestureActive {
            backGestureActive = false
            _ = runtime.handleBackGesture(.cancelled)
        }
    }

    private func syncHostOptions() {
        channel.publishOptions(back: channel.pages?.hasBackGestureHandler() ?? runtime.hasBackGestureHandler(),
                               network: runtime.wantsNetworkWatch(), cursor: AndroidTouch.pointerIcon(for: runtime.currentCursor()))
    }

    private var previousSelection: AndroidSelectionPacket?
    private var selectionFocused = true
    private var selectionVisible = true
    private var selectionAttached = true
    private struct SelectionSnapshot: Encodable {
        let selection: AndroidSelectionPacket
    }

    convenience init(activity: UnsafeMutableRawPointer, runtime: Runtime<State>, shared: AppShared<State>,
                     excludeFromCapture: Bool = false) {
        let channel = AndroidSemanticChannel(activity: activity)
        channel.setEmbeddedSecure(excludeFromCapture)
        self.init(channel: channel, runtime: runtime, shared: shared)
    }

    init(channel: AndroidSemanticChannel, runtime: Runtime<State>, shared: AppShared<State>) {
        self.channel = channel
        self.runtime = runtime
        self.settings = AndroidHostSettings(forceReducedMotion: channel.pages == nil && runtime.systemReducedMotion(),
                                            ime: channel.imeInsets)
        if channel.pages == nil {
            links.prepare()
            incomingShares = links.shares.listen(shared: shared, hook: runtime.onShare)
            incomingURLs = links.listen(shared: shared, hook: runtime.onOpenUrl)
            links.settle()
        }
        activate()
    }

    func activate() {
        previousField = nil
        previousSelection = nil
        previousTree = nil
        lastFrame = nil
        wasObserved = false
        runtime.textMenus = peer != nil
        channel.bind { [weak self] in self?.perform($0, id: $1, data: $2) ?? false }
        syncHostOptions()
    }

    var isAttached: Bool { peer != nil }

    func deactivate() {
        suspendWork()
        setSelectionExposure(attached: false)
        selection.reset()
        runtime.textMenus = false
        runtime.setAccessibilityActive(false)
        tree.deactivate()
        channel.unbind()
    }

    func close() {
        incomingShares?.cancel()
        incomingShares = nil
        incomingURLs?.cancel()
        incomingURLs = nil
        deactivate()
        runtime.cancelUserPresence()
        runtime.cancelFileDialogs(at: selectionNow)
        channel.close()
    }

    private func publish<T: Encodable>(_ value: T, tree: Bool) {
        guard let bytes = try? JSONEncoder().encode(value), let count = Int32(exactly: bytes.count) else { return }
        bytes.withUnsafeBytes { raw in rune_android_semantics_publish(peer, tree ? 1 : 0, raw.bindMemory(to: UInt8.self).baseAddress, count) }
    }

    // Use the host clock here. The system selection UI should still time
    // out when the guest animation clock has been paused or slowed down.
    private var selectionNow: Double { ProcessInfo.processInfo.systemUptime }

    func delayWithSelection(_ delay: Double) -> Double {
        guard delay.isFinite, delay != 0,
              let wake = selection.state.wakeAfterSeconds(now: selectionNow) else { return delay }
        return delay < 0 ? wake : min(delay, wake)
    }

    private func publishSelection() {
        guard peer != nil else { return }
        let packet = AndroidSelectionPacket(selection.presentation, scale: runtime.windowScale())
        if previousSelection != packet {
            previousSelection = packet
            publish(SelectionSnapshot(selection: packet), tree: false)
        }
    }

    func setSelectionExposure(focused: Bool? = nil, visible: Bool? = nil, attached: Bool? = nil) {
        if let focused { selectionFocused = focused }
        if let visible { selectionVisible = visible }
        if let attached { selectionAttached = attached }
        let active = selectionFocused && selectionVisible && selectionAttached
        guard isAttached, selection.state.suspended == active else { return }
        selection.handle(active ? .resume : .suspend, target: runtime, now: selectionNow)
        if active {
            previousSelection = nil
            runtime.waker.wake()
        } else {
            publishSelection()
        }
    }

    func playHaptics(_ haptics: [Haptic]) {
        guard !haptics.isEmpty else { return }
        AndroidHaptics.flushWith(haptics, apiLevel: AndroidHaptics.sdkInt(), play: true) { constant in
            if rune_android_semantics_haptic(peer, constant) == 0 {
                AndroidHaptics.performNative(constant: constant)
            }
        }
    }

    func refresh() {
        syncHostOptions()
        let prompt: AndroidPresenceRequest?
        if let pages = channel.pages {
            if case .start(let request) = pages.takeDocumentPick(),
               !AndroidDocumentHost.start(request, peer: peer) {
                pages.deliverDocumentPick(request.id, .error(AndroidPicker.errNoLauncher))
            }
            prompt = pages.takeUserPresence()
        } else {
            documents.launch(from: runtime, peer: peer)
            prompt = runtime.takeUserPresence().map { AndroidPresenceRequest(id: $0.id, options: $0.options) }
        }
        if let request = prompt {
            var options: [String: Any] = ["reason": request.reason, "allowDeviceCredential": request.allowDeviceCredential]
            options["cancel"] = request.cancel
            let data = try? JSONSerialization.data(withJSONObject: options)
            var failure = RuneAndroidPromptError()
            defer { rune_android_prompt_error_clear(&failure) }
            let status: Int32 = data.map { data -> Int32 in
                guard let count = Int32(exactly: data.count) else { return 5 }
                return data.withUnsafeBytes { raw in
                    rune_android_presence_submit(peer, request.id,
                        raw.bindMemory(to: UInt8.self).baseAddress, count, &failure)
                }
            } ?? 5
            if status != 0 {
                let message = failure.message.map {
                    String(decoding: UnsafeBufferPointer(start: $0, count: Int(failure.length)), as: UTF16.self)
                } ?? "Android JNI exception launching user-presence prompt"
                let result = AndroidUserPresence.decode(status: status, message: message)
                if let pages = channel.pages { pages.deliverUserPresence(request.id, result) }
                else { runtime.answerUserPresence(request.id, result) }
            }
        }
        guard peer != nil else { return }
        if !selection.state.suspended {
            if selection.synchronize(runtime, now: selectionNow) { runtime.waker.wake() }
            publishSelection()
        }
        let field = AndroidNativeField.sample(runtime)
        if field.fieldTap || field.restart || field != previousField {
            previousField = field.persistent()
            publish(field, tree: false)
        }
        let observed = rune_android_semantics_reader(peer) != 0
        runtime.setAccessibilityActive(observed)
        defer { wasObserved = observed }
        guard observed else {
            if wasObserved { tree.deactivate() }
            runtime.announcementConsumerActive = false
            previousTree = nil
            lastFrame = nil
            return
        }
        guard !runtime.accessibilityActivity.viewChanged else { return }
        let announcement = runtime.nextNativeAnnouncement()
        let stamp = runtime.accessibilityFrameStamp(title: runtime.windowTitle, announcement: announcement)
        if let stamp, stamp == lastFrame {
            runtime.finishNativeAnnouncement()
            return
        }
        let root = runtime.nativeAccessibilitySnapshot()
        let nodes = tree.project(root, viewport: .fromXYWH(0, 0, runtime.viewport.x, runtime.viewport.y), scale: runtime.pixelScale)
        lastFrame = stamp
        var snapshot = Snapshot(nodes: nodes, announcement: announcement.spokenText, announcementCount: announcement.count)
        if !wasObserved || previousTree != snapshot || !tree.paneEvents.isEmpty {
            previousTree = snapshot
            if !tree.paneEvents.isEmpty { snapshot.paneEvents = tree.paneEvents }
            publish(snapshot, tree: true)
        }
        runtime.finishNativeAnnouncement()
    }

    private func perform(_ operation: String, id: Int32, data: Data) -> Bool {
        if operation == "imeContent" {
            guard let (mime, image, link) = AndroidCommitContent.unpack(id, data) else { return false }
            let consumed = AndroidCommitContent.dispatch(to: runtime, mime: mime, bytes: image, linkURI: link)
            if consumed { runtime.waker.wake() }
            return consumed
        }
        if let raw = AndroidRawBackGesture.fromView(operation, edge: id, data: data) {
            guard let event = AndroidMachine.translateRawBackGesture(raw, scale: runtime.windowScale()) else {
                return false
            }
            backGestureActive = !event.isCommit && event != .cancelled
            let consumed: Bool
            if let dispatch = channel.back {
                consumed = dispatch(event)
            } else {
                let handled = runtime.handleBackGesture(event)
                consumed = handled || (event.isCommit && AndroidMachine.dispatchBackEscape(to: runtime, at: selectionNow))
            }
            if consumed, case .started = event {
                admission.performance.gestureStart(at: ProcessInfo.processInfo.systemUptime)
            }
            if channel.back != nil { return consumed }
            if consumed { runtime.waker.wake() }
            return consumed
        }
        if operation == "clockChanged", let kind = AndroidMachine.clockChangeKind(id) {
            runtime.notifyClockChange(kind)
            runtime.waker.wake()
            return true
        }
        if operation == "network", let status = AndroidNetwork.fromView(kind: id, data: data) {
            let changed = channel.pages?.setNetworkStatus(status) ?? runtime.setNetworkStatus(status)
            if changed { runtime.waker.wake() }
            return changed
        }
        if operation == "incomingShare" { return links.receiveShare(data) }
        if operation == "incomingUrl" { return links.receive(data) }
        if let changed = settings.apply(operation, data: data, to: runtime, pages: channel.pages) {
            if changed { runtime.waker.wake() }
            return changed
        }
        if operation == "filePick" {
            guard let (requestID, answer) = AndroidPicker.answer(data) else { return false }
            return documents.deliver(to: runtime, id: requestID, answer: answer, at: selectionNow)
        }
        if operation == "presence" { return AndroidUserPresence.deliver(to: runtime, data: data) }
        if operation == "refresh" {
            previousField = nil
            previousSelection = nil
            refresh()
            return true
        }
        if let event = AndroidSelectionEvent.fromView(operation, id: id, data: data,
                                                      scale: runtime.windowScale(), now: selectionNow) {
            let wake = selection.handle(event, target: runtime, now: selectionNow)
            publishSelection()
            if wake { runtime.waker.wake() }
            return wake
        }
        guard let edit = data.isEmpty ? AndroidNativeEdit() : try? JSONDecoder().decode(AndroidNativeEdit.self, from: data) else { return false }
        let t = runtime.currentTime
        defer { runtime.waker.wake() }
        if let target = tree.targets[id] {
            guard rune_android_semantics_reader(peer) != 0, !runtime.accessibilityActivity.viewChanged else { return false }
            if operation == "customAction" {
                guard let number = edit.number, let nativeID = Int32(exactly: number),
                      let actionID = tree.customAction(id, androidID: nativeID) else { return false }
                return runtime.accessibilityCustomAction(target, actionID: actionID, at: t)
            }
            if let action = AccessibilityAction(rawValue: operation) {
                let value = edit.number.map(AccessibilityActionValue.number) ?? edit.text.map(AccessibilityActionValue.text)
                return runtime.accessibilityAction(target, action, value: value, at: t)
            }
            if operation == "selectText", let el = runtime.a11yTargetIndex(target).map({ runtime.flatNodes[$0].el }),
               el.hasEditAccess, let value = el.handlers.editLens?.get(runtime.state), !value.isSecure, !el.isSecure,
               let anchor = edit.anchor, let focus = edit.focus, anchor >= 0, focus >= 0 {
                let visible = el.withEditDisplayOverrides(value).a11yExposedText
                guard max(anchor, focus) <= visible.utf16.count else { return false }
                return runtime.accessibilitySelectText(target,
                    anchor: ImeUTF16Bridge.utf8Offset(in: visible, fromUTF16Offset: anchor),
                    focus: ImeUTF16Bridge.utf8Offset(in: visible, fromUTF16Offset: focus), at: t)
            }
            return false
        }
        guard id == -1 else { return false }
        return runtime.hostInput(.keyPress) { runtime.androidNativeEdit(operation, edit: edit, at: t) }
    }
}
#endif


// MARK: - Android TalkBack Focusability & Grouping Policy (a11y/android/focusable.rs)

/// Bitflags returned to `RuneView` for API 28+ `AccessibilityNodeInfo` presentation overrides
/// (`a11y::android::focusable::FLAG_*`).
public enum AndroidA11yFlags {
    /// `AccessibilityNodeInfo.setScreenReaderFocusable(true)`.
    public static let screenReaderFocusable: Int32 = 1 << 0
    /// `AccessibilityNodeInfo.setHeading(true)`.
    public static let heading: Int32 = 1 << 1
}

/// Per-node Android accessibility presentation overrides computed from a tree
/// (`a11y::android::focusable::AndroidNodeProps`).
public struct AndroidA11yNodeProps: Equatable, Sendable {
    /// API 28+ `AccessibilityNodeInfo.setScreenReaderFocusable(true)`.
    public var screenReaderFocusable: Bool
    /// API 28+ `AccessibilityNodeInfo.setHeading(true)`.
    public var heading: Bool

    public init(screenReaderFocusable: Bool = false, heading: Bool = false) {
        self.screenReaderFocusable = screenReaderFocusable
        self.heading = heading
    }

    public func toFlags() -> Int32 {
        var flags: Int32 = 0
        if screenReaderFocusable { flags |= AndroidA11yFlags.screenReaderFocusable }
        if heading { flags |= AndroidA11yFlags.heading }
        return flags
    }
}

/// AccessKit-aligned role enum for Android TalkBack classification (`a11y/android/focusable.rs`).
public enum AndroidA11yRole: Hashable, Sendable {
    case window
    case dialog
    case alertDialog
    case scrollView
    case genericContainer
    case textRun
    case label
    case image
    case canvas
    case svgRoot
    case listItem
    case article
    case heading
    case paragraph
    case button
    case defaultButton
    case checkBox
    case radioButton
    case radioGroup
    case switchControl
    case link
    case tab
    case tabList
    case listBox
    case listBoxOption
    case menuItem
    case menuItemCheckBox
    case menuItemRadio
    case textInput
    case multilineTextInput
    case searchInput
    case emailInput
    case numberInput
    case passwordInput
    case phoneNumberInput
    case urlInput
    case slider
    case meter
    case progressIndicator
    case colorWell
    case comboBox
    case editableComboBox
    case dateInput
    case dateTimeInput
    case weekInput
    case monthInput
    case timeInput
    case grid
    case table
    case treeGrid
    case tree, treeItem, log, feed, pane, menu, menuBar, term
    case row, rowGroup, cell, gridCell, columnHeader, rowHeader
    case descriptionList
    case list
    case rootWebArea
    case pdfActionableHighlight
    case group
    case region
    case other

    public init(elementRole: ElementRole) {
        switch elementRole {
        case .presentation: self = .genericContainer
        case .group: self = .group
        case .scrollView: self = .scrollView
        case .text, .mark, .code, .note, .blockquote: self = .label
        case .button: self = .button
        case .checkbox: self = .checkBox
        case .switchControl: self = .switchControl
        case .radio: self = .radioButton
        case .tab: self = .tab
        case .textInput, .terminal: self = .textInput
        case .multilineTextInput: self = .multilineTextInput
        case .passwordInput: self = .passwordInput
        case .searchbox: self = .searchInput
        case .slider, .spinbutton: self = .slider
        case .progress: self = .progressIndicator
        case .listItem: self = .listItem
        case .heading: self = .heading
        case .dialog: self = .dialog
        case .alertDialog: self = .alertDialog
        case .menuItem: self = .menuItem
        case .menuItemCheckbox: self = .menuItemCheckBox
        case .menuItemRadio: self = .menuItemRadio
        case .image, .figure, .icon: self = .image
        case .combobox: self = .comboBox
        case .listbox: self = .listBox
        case .option: self = .listBoxOption
        case .grid: self = .grid
        case .treeGrid: self = .treeGrid
        case .table: self = .table
        case .radiogroup: self = .radioGroup
        case .tabList: self = .tabList
        case .link: self = .link
        case .list: self = .list
        case .descriptionList: self = .descriptionList
        case .article: self = .article
        case .window: self = .window
        case .canvas: self = .canvas
        case .meter: self = .meter
        case .document, .tabPanel: self = .group
        case .menu: self = .menu
        case .menuBar: self = .menuBar
        case .tree: self = .tree
        case .treeItem: self = .treeItem
        case .term: self = .term
        case .row: self = .row
        case .rowGroup: self = .rowGroup
        case .cell: self = .cell
        case .gridCell: self = .gridCell
        case .columnHeader: self = .columnHeader
        case .rowHeader: self = .rowHeader
        case .region, .main, .navigation, .banner, .complementary, .form, .search, .contentInfo:
            self = .region
        default:
            self = .other
        }
    }
}

/// Supported AccessKit actions relevant to Android focusability classification.
public enum AndroidA11yAction: Hashable, Sendable {
    case customAction
    case focus
    case click
    case increment
    case decrement
    case setValue
    case scrollUp
    case scrollDown
    case scrollLeft
    case scrollRight
}

/// 2D affine matrix `[a, b, c, d, tx, ty]` matching `accesskit::Affine`.
public struct AndroidA11yAffine: Equatable, Sendable {
    public var c0, c1, c2, c3, c4, c5: Double

    public static let identity = AndroidA11yAffine(1, 0, 0, 1, 0, 0)

    public init(_ c0: Double, _ c1: Double, _ c2: Double, _ c3: Double, _ c4: Double, _ c5: Double) {
        self.c0 = c0
        self.c1 = c1
        self.c2 = c2
        self.c3 = c3
        self.c4 = c4
        self.c5 = c5
    }

    public static func translate(dx: Double, dy: Double) -> AndroidA11yAffine {
        AndroidA11yAffine(1, 0, 0, 1, dx, dy)
    }

    public static func scale(_ s: Double) -> AndroidA11yAffine {
        AndroidA11yAffine(s, 0, 0, s, 0, 0)
    }

    public func multiplied(by b: AndroidA11yAffine) -> AndroidA11yAffine {
        AndroidA11yAffine(
            c0 * b.c0 + c2 * b.c1,
            c1 * b.c0 + c3 * b.c1,
            c0 * b.c2 + c2 * b.c3,
            c1 * b.c2 + c3 * b.c3,
            c0 * b.c4 + c2 * b.c5 + c4,
            c1 * b.c4 + c3 * b.c5 + c5
        )
    }

    public func transformRectPx(_ r: AndroidA11yRect) -> [Int32] {
        func xform(_ x: Double, _ y: Double) -> (Double, Double) {
            (c0 * x + c2 * y + c4, c1 * x + c3 * y + c5)
        }
        let p0 = xform(r.x0, r.y0)
        let p1 = xform(r.x1, r.y0)
        let p2 = xform(r.x0, r.y1)
        let p3 = xform(r.x1, r.y1)
        let x0 = min(min(p0.0, p1.0), min(p2.0, p3.0))
        let y0 = min(min(p0.1, p1.1), min(p2.1, p3.1))
        let x1 = max(max(p0.0, p1.0), max(p2.0, p3.0))
        let y1 = max(max(p0.1, p1.1), max(p2.1, p3.1))
        return [Int32(x0), Int32(y0), Int32(x1), Int32(y1)]
    }
}

/// Axis-aligned rectangle matching `accesskit::Rect`.
public struct AndroidA11yRect: Equatable, Sendable {
    public var x0, y0, x1, y1: Double

    public init(x0: Double, y0: Double, x1: Double, y1: Double) {
        self.x0 = x0
        self.y0 = y0
        self.x1 = x1
        self.y1 = y1
    }
}

/// Mirror node payload fed into `AndroidA11yTreeIndex` (`accesskit::Node` subset).
public struct AndroidA11yNodeData: Equatable, Sendable {
    public var role: AndroidA11yRole
    public var label: String?
    public var value: String?
    public var children: [UInt64]
    public var labelledBy: [UInt64]
    public var bounds: AndroidA11yRect?
    public var transform: AndroidA11yAffine?
    public var isHidden: Bool
    public var toggled: Bool?
    public var actions: Set<AndroidA11yAction>
    public var customActions: [AccessibilityCustomAction]
    public var isDisabled: Bool
    public var isSelected: Bool
    public var isMultiselectable: Bool
    public var orientation: Orientation?
    /// Zero based. The runtime bridge converts Rune’s one-based set positions.
    public var positionInSet: Int?
    public var sizeOfSet: Int?
    public var rowCount: Int?
    public var columnCount: Int?
    public var rowIndex: Int?
    public var columnIndex: Int?
    public var rowSpan: Int?
    public var columnSpan: Int?

    public init(
        role: AndroidA11yRole,
        label: String? = nil,
        value: String? = nil,
        children: [UInt64] = [],
        labelledBy: [UInt64] = [],
        bounds: AndroidA11yRect? = nil,
        transform: AndroidA11yAffine? = nil,
        isHidden: Bool = false,
        toggled: Bool? = nil,
        actions: Set<AndroidA11yAction> = [],
        customActions: [AccessibilityCustomAction] = [],
        isDisabled: Bool = false,
        isSelected: Bool = false,
        isMultiselectable: Bool = false,
        orientation: Orientation? = nil,
        positionInSet: Int? = nil,
        sizeOfSet: Int? = nil,
        rowCount: Int? = nil,
        columnCount: Int? = nil,
        rowIndex: Int? = nil,
        columnIndex: Int? = nil,
        rowSpan: Int? = nil,
        columnSpan: Int? = nil
    ) {
        self.role = role
        self.label = label
        self.value = value
        self.children = children
        self.labelledBy = labelledBy
        self.bounds = bounds
        self.transform = transform
        self.isHidden = isHidden
        self.toggled = toggled
        self.actions = actions
        self.customActions = customActions
        self.isDisabled = isDisabled
        self.isSelected = isSelected
        self.isMultiselectable = isMultiselectable
        self.orientation = orientation
        self.positionInSet = positionInSet
        self.sizeOfSet = sizeOfSet
        self.rowCount = rowCount
        self.columnCount = columnCount
        self.rowIndex = rowIndex
        self.columnIndex = columnIndex
        self.rowSpan = rowSpan
        self.columnSpan = columnSpan
    }
}

/// Full or incremental accessibility tree update (`accesskit::TreeUpdate` subset).
public struct AndroidA11yTreeUpdate: Equatable, Sendable {
    public var root: UInt64?
    public var focus: UInt64
    public var nodes: [(UInt64, AndroidA11yNodeData)]

    public init(root: UInt64? = nil, focus: UInt64, nodes: [(UInt64, AndroidA11yNodeData)]) {
        self.root = root
        self.focus = focus
        self.nodes = nodes
    }

    public static func == (lhs: AndroidA11yTreeUpdate, rhs: AndroidA11yTreeUpdate) -> Bool {
        guard lhs.root == rhs.root, lhs.focus == rhs.focus, lhs.nodes.count == rhs.nodes.count else {
            return false
        }
        for (a, b) in zip(lhs.nodes, rhs.nodes) {
            if a.0 != b.0 || a.1 != b.1 { return false }
        }
        return true
    }
}

/// Lookup key extracted from an Android `AccessibilityNodeInfo` (`a11y::android::focusable::NodeQuery`).
public struct AndroidA11yNodeQuery: Equatable, Sendable {
    public var className: String
    public var boundsPx: [Int32]?
    public var contentDescription: String?
    public var text: String?
    public var childCount: Int
    public var focusable: Bool
    public var clickable: Bool

    public init(
        className: String,
        boundsPx: [Int32]? = nil,
        contentDescription: String? = nil,
        text: String? = nil,
        childCount: Int = 0,
        focusable: Bool = false,
        clickable: Bool = false
    ) {
        self.className = className
        self.boundsPx = boundsPx
        self.contentDescription = contentDescription
        self.text = text
        self.childCount = childCount
        self.focusable = focusable
        self.clickable = clickable
    }
}

/// Live mirror of the active accessibility tree used to compute per-role `screenReaderFocusable`
/// and `isHeading` flags (`a11y::android::focusable::AndroidTreeIndex`).
public struct AndroidA11yTreeIndex: Sendable {
    private struct IndexedNode: Sendable {
        let id: UInt64
        let className: String
        let boundsPx: [Int32]?
        let contentDescription: String?
        let text: String?
        let childCount: Int
        let focusable: Bool
        let clickable: Bool
        let props: AndroidA11yNodeProps
    }

    private var root: UInt64? = nil
    private var focus: UInt64? = nil
    private var nodes: [UInt64: AndroidA11yNodeData] = [:]
    private var dirty: Bool = false
    private var propsById: [UInt64: AndroidA11yNodeProps] = [:]
    private var entries: [IndexedNode] = []
    private var semantics: [UInt64: AndroidNodeSemantics] = [:]
    private var customIDs = AndroidCustomActionIDMap()
    private var activePanes: [AndroidPane]?
    private var nextPanes: [AndroidPane] = []
    private var viewToNode: [Int32: UInt64] = [:]
    private var nodeToView: [UInt64: Int32] = [:]
    public var accessibilityFocus: Int32?

    public init() {}

    /// Roles that group plain-text descendants into a single TalkBack swipe stop.
    public static func isGroupingRole(_ role: AndroidA11yRole) -> Bool {
        switch role {
        case .listItem, .article, .heading, .paragraph: return true
        default: return false
        }
    }

    public static func isTextInput(_ role: AndroidA11yRole) -> Bool {
        switch role {
        case .textInput, .multilineTextInput, .searchInput, .emailInput,
             .numberInput, .passwordInput, .phoneNumberInput, .urlInput:
            return true
        default:
            return false
        }
    }

    public static func resetsGroupingScope(_ role: AndroidA11yRole) -> Bool {
        switch role {
        case .window, .dialog, .alertDialog, .scrollView: return true
        default: return false
        }
    }

    /// Controls a screen reader announces as a single leaf (`a11y::roles::leaf_control`).
    public static func isLeafControl(_ role: AndroidA11yRole) -> Bool {
        switch role {
        case .button, .defaultButton, .checkBox, .switchControl, .radioButton,
             .link, .tab, .listBoxOption, .menuItem, .menuItemCheckBox, .menuItemRadio:
            return true
        default:
            return false
        }
    }

    /// Whether `className` can ever carry Android `screenReaderFocusable` or `isHeading` overrides.
    public static func needsFlagLookup(_ className: String) -> Bool {
        className == "android.widget.TextView"
            || className == "android.view.View"
            || className == "android.widget.ImageView"
    }

    /// Android class name matching `accesskit_android::node::NodeWrapper::class_name`.
    public static func androidClassName(for node: AndroidA11yNodeData) -> String {
        switch node.role {
        case .textInput, .multilineTextInput, .searchInput, .emailInput,
             .numberInput, .passwordInput, .phoneNumberInput, .urlInput:
            return "android.widget.EditText"
        case .slider:
            return "android.widget.SeekBar"
        case .colorWell, .comboBox, .editableComboBox, .dateInput, .dateTimeInput,
             .weekInput, .monthInput, .timeInput:
            return "android.widget.Spinner"
        case .button:
            return node.toggled != nil ? "android.widget.ToggleButton" : "android.widget.Button"
        case .pdfActionableHighlight:
            return "android.widget.Button"
        case .checkBox:
            return "android.widget.CheckBox"
        case .radioButton:
            return "android.widget.RadioButton"
        case .radioGroup:
            return "android.widget.RadioGroup"
        case .switchControl:
            return "android.widget.ToggleButton"
        case .canvas, .image, .svgRoot:
            return "android.widget.ImageView"
        case .meter, .progressIndicator:
            return "android.widget.ProgressBar"
        case .tabList:
            return "android.widget.TabWidget"
        case .grid, .table, .treeGrid:
            return "android.widget.GridView"
        case .descriptionList, .list, .listBox, .scrollView:
            return "android.widget.ListView"
        case .dialog:
            return "android.app.Dialog"
        case .rootWebArea:
            return "android.webkit.WebView"
        case .menuItem, .menuItemCheckBox, .menuItemRadio:
            return "android.view.MenuItem"
        case .label:
            return "android.widget.TextView"
        default:
            return "android.view.View"
        }
    }

    /// Applies an incremental or full `AndroidA11yTreeUpdate` to the mirrored tree.
    public mutating func applyUpdate(_ update: AndroidA11yTreeUpdate) {
        if let newRoot = update.root {
            nodes.removeAll(keepingCapacity: true)
            root = newRoot
        }
        focus = update.focus
        for (id, node) in update.nodes {
            nodes[id] = node
        }
        dirty = true
    }

    /// True before the first tree update or while keyboard focus sits on the root `Window` node.
    public var focusIsRoot: Bool {
        guard let root, let focus else { return true }
        return root == focus
    }

    /// Direct per-node classification lookup.
    public mutating func propsForNode(_ id: UInt64) -> AndroidA11yNodeProps {
        ensureIndexed()
        return propsById[id] ?? AndroidA11yNodeProps()
    }

    /// Resolves `FLAG_SCREEN_READER_FOCUSABLE | FLAG_HEADING` for an `AccessibilityNodeInfo` query.
    public mutating func flagsForQuery(_ query: AndroidA11yNodeQuery) -> Int32 {
        guard Self.needsFlagLookup(query.className) else { return 0 }
        ensureIndexed()
        return lookupProps(query).toFlags()
    }

    /// Returns the indexed pixel bounds for `id` (for host tests and diagnostics).
    public mutating func indexedBounds(for id: UInt64) -> [Int32]? {
        ensureIndexed()
        return entries.first(where: { $0.id == id })?.boundsPx
    }

    /// Classifies every node in a full `AndroidA11yTreeUpdate`.
    public static func classifyTree(_ update: AndroidA11yTreeUpdate) -> [UInt64: AndroidA11yNodeProps] {
        var index = AndroidA11yTreeIndex()
        index.applyUpdate(update)
        index.ensureIndexed()
        return index.propsById
    }

    public mutating func applyUpdateAndPaneEvents(_ update: AndroidA11yTreeUpdate) -> [AndroidPaneEvent] {
        applyUpdate(update)
        ensureIndexed()
        defer { activePanes = nextPanes }
        guard let previous = activePanes else { return [] }
        var result = [AndroidPaneEvent]()
        func append(_ pane: AndroidPane, _ change: Int32) {
            let id = pane.isRoot ? -1 : nodeToView[pane.id] ?? -1
            result.append(.init(virtualViewID: id, changeType: change, title: pane.title, className: pane.className))
        }
        for pane in nextPanes {
            if let before = previous.first(where: { $0.id == pane.id }) {
                if !TextUTF8Key.equalBytes(before.title, pane.title) { append(pane, AndroidPaneEvent.titleChanged) }
            } else if !pane.isRoot {
                append(pane, AndroidPaneEvent.appeared)
            }
        }
        for pane in previous where !pane.isRoot && !nextPanes.contains(where: { $0.id == pane.id }) {
            append(pane, AndroidPaneEvent.disappeared)
        }
        return result
    }

    public mutating func semanticsForNode(_ id: UInt64) -> AndroidNodeSemantics {
        ensureIndexed()
        return semantics[id] ?? .init()
    }

    public mutating func bindVirtualView(_ virtualViewID: Int32, nodeID: UInt64) {
        guard virtualViewID >= 0 else { return }
        if let previous = viewToNode.updateValue(nodeID, forKey: virtualViewID), previous != nodeID {
            nodeToView.removeValue(forKey: previous)
        }
        if let previous = nodeToView.updateValue(virtualViewID, forKey: nodeID), previous != virtualViewID {
            viewToNode.removeValue(forKey: previous)
        }
    }

    mutating func forgetVirtualView(_ virtualViewID: Int32) {
        guard let node = viewToNode.removeValue(forKey: virtualViewID) else { return }
        nodeToView.removeValue(forKey: node)
        if accessibilityFocus == virtualViewID { accessibilityFocus = nil }
    }

    public mutating func semanticsForQuery(_ query: AndroidA11yNodeQuery,
                                            virtualViewID: Int32? = nil, focusType: Int32 = 0) -> AndroidNodeSemantics {
        ensureIndexed()
        if focusType == 1 {
            guard let focus, focus != root else { return .init() }
            return semantics[focus] ?? .init()
        }
        let id = focusType == 2 ? accessibilityFocus : virtualViewID
        if let id {
            if id == -1 { return root.flatMap { semantics[$0] } ?? .init() }
            if let bound = viewToNode[id], let value = semantics[bound] { return value }
        }
        func same(_ a: String?, _ b: String?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return TextUTF8Key.equalBytes(a, b)
        }
        // A guessed match can send a custom action to a different row.
        // Require a single exact match, then try without child count.
        for exact in [true, false] {
            var matched: UInt64?
            for entry in entries {
                if let id, let existing = nodeToView[entry.id], existing != id { continue }
                guard (!exact || entry.childCount == query.childCount), entry.className == query.className,
                      entry.focusable == query.focusable, entry.clickable == query.clickable,
                      same(entry.contentDescription, query.contentDescription), same(entry.text, query.text),
                      Self.boundsMatch(entry.boundsPx, query.boundsPx) else { continue }
                if matched != nil { return .init() }
                matched = entry.id
            }
            if let matched {
                if let id { bindVirtualView(id, nodeID: matched) }
                return semantics[matched] ?? .init()
            }
        }
        return .init()
    }

    public mutating func resolveCustomActionForNode(_ nodeID: UInt64, androidID: Int32) -> AndroidCustomActionRequest? {
        ensureIndexed()
        guard let actionID = customIDs.actionID(androidID),
              semantics[nodeID]?.customActions.contains(where: { $0.actionID == actionID }) == true else { return nil }
        return .init(nodeID: nodeID, actionID: actionID)
    }

    public mutating func resolveCustomAction(_ virtualViewID: Int32, androidID: Int32) -> AndroidCustomActionRequest? {
        guard let id = virtualViewID == -1 ? root : viewToNode[virtualViewID] else { return nil }
        return resolveCustomActionForNode(id, androidID: androidID)
    }

    private func lookupProps(_ query: AndroidA11yNodeQuery) -> AndroidA11yNodeProps {
        var exact: AndroidA11yNodeProps? = nil
        for entry in entries {
            guard entry.className == query.className,
                  entry.focusable == query.focusable,
                  entry.clickable == query.clickable,
                  entry.childCount == query.childCount,
                  entry.contentDescription == query.contentDescription,
                  entry.text == query.text,
                  Self.boundsMatch(entry.boundsPx, query.boundsPx) else {
                continue
            }
            if let prev = exact {
                if prev == entry.props { continue }
                return prev
            }
            exact = entry.props
        }
        if let exact { return exact }

        // Fallback when clipped offscreen children inside a scroll container reduced childCount.
        var relaxed: AndroidA11yNodeProps? = nil
        for entry in entries {
            guard entry.className == query.className,
                  entry.focusable == query.focusable,
                  entry.clickable == query.clickable,
                  entry.contentDescription == query.contentDescription,
                  entry.text == query.text,
                  Self.boundsMatch(entry.boundsPx, query.boundsPx) else {
                continue
            }
            if let prev = relaxed {
                if prev != entry.props { return AndroidA11yNodeProps() }
            } else {
                relaxed = entry.props
            }
        }
        return relaxed ?? AndroidA11yNodeProps()
    }

    private mutating func ensureIndexed() {
        guard dirty else { return }
        dirty = false
        propsById.removeAll(keepingCapacity: true)
        entries.removeAll(keepingCapacity: true)
        semantics.removeAll(keepingCapacity: true)
        nextPanes.removeAll(keepingCapacity: true)
        guard let root else { return }
        var visited = Set<UInt64>()
        var ordinal: Int32 = 0
        walk(id: root, parentTransform: .identity, inGroup: false, isRoot: true,
             collection: nil, ordinal: &ordinal, visited: &visited)
    }

    private mutating func walk(
        id: UInt64,
        parentTransform: AndroidA11yAffine,
        inGroup: Bool,
        isRoot: Bool,
        collection: AndroidCollectionContext?,
        ordinal: inout Int32,
        visited: inout Set<UInt64>
    ) {
        guard visited.insert(id).inserted else { return }
        guard let node = nodes[id] else { return }
        let isFocused = focus == id
        if !isRoot && !isFocused && node.isHidden {
            return
        }

        let transform = node.transform.map { parentTransform.multiplied(by: $0) } ?? parentTransform
        let role = node.role
        if !isRoot && (role == .genericContainer || role == .textRun) {
            for child in node.children {
                walk(id: child, parentTransform: transform, inGroup: inGroup, isRoot: false,
                     collection: collection, ordinal: &ordinal, visited: &visited)
            }
            return
        }

        let filteredChildren = filteredChildren(of: node)
        let focusable = (node.actions.contains(.focus) || (isFocused && !isRoot)) && role != .scrollView
        let clickable = node.actions.contains(.click)
        let rangeControl = node.actions.contains(.increment) || node.actions.contains(.decrement)
        let actionable = focusable || clickable || rangeControl || Self.isTextInput(role)

        let contentDescription = androidContentDescription(of: node)
        let text = androidText(of: node)
        let hasOwnSpoken = contentDescription.map(Self.nonBlank) == true
            || text.map(Self.nonBlank) == true

        let props: AndroidA11yNodeProps
        if isRoot || role == .window {
            props = AndroidA11yNodeProps()
        } else if Self.isGroupingRole(role) {
            let srf: Bool
            if actionable {
                srf = false
            } else if filteredChildren.isEmpty {
                srf = hasOwnSpoken
            } else if hasUngroupedSpeakingDescendant(in: filteredChildren) {
                srf = true
            } else if hasOwnSpoken && !hasGroupingDescendant(in: filteredChildren) {
                let ownCandidate = (contentDescription.flatMap { Self.nonBlank($0) ? $0 : nil })
                    ?? (text.flatMap { Self.nonBlank($0) ? $0 : nil })
                    ?? ""
                let own = ownCandidate.trimmingCharacters(in: .whitespacesAndNewlines)
                let childWords = actionableDescendantWords(in: filteredChildren)
                srf = !own.isEmpty && own != childWords
            } else {
                srf = false
            }
            props = AndroidA11yNodeProps(screenReaderFocusable: srf, heading: role == .heading)
        } else if role == .label {
            props = AndroidA11yNodeProps(
                screenReaderFocusable: !inGroup && !actionable && hasOwnSpoken,
                heading: false
            )
        } else if role == .image {
            props = AndroidA11yNodeProps(
                screenReaderFocusable: !inGroup && !actionable && filteredChildren.isEmpty && hasOwnSpoken,
                heading: false
            )
        } else {
            props = AndroidA11yNodeProps()
        }

        propsById[id] = props

        let className = Self.androidClassName(for: node)
        var metadata = AndroidNodeSemantics(flags: props.toFlags(), paneTitle: node.titleForPane(nodes),
                                            customActions: node.customActions(using: &customIDs))
        let projection = AndroidCollectionProjection(nodes: nodes, focus: focus)
        let next = projection.resolve(node, children: filteredChildren, parent: collection, ordinal: &ordinal, into: &metadata)
        semantics[id] = metadata
        if let title = metadata.paneTitle {
            let dialog = role == .dialog || role == .alertDialog
            nextPanes.append(.init(id: id, isRoot: isRoot, title: title,
                                   className: dialog ? "android.app.Dialog" : "android.view.View"))
        }
        if !isRoot {
            let boundsPx = node.bounds.map { transform.transformRectPx($0) }
            let androidClickable = clickable || (focusable && !isFocused && !rangeControl)
            entries.append(IndexedNode(
                id: id,
                className: className,
                boundsPx: boundsPx,
                contentDescription: contentDescription,
                text: text,
                childCount: filteredChildren.count,
                focusable: focusable,
                clickable: androidClickable,
                props: props
            ))
        }

        let childInGroup: Bool
        if isRoot || Self.resetsGroupingScope(role) {
            childInGroup = false
        } else if Self.isGroupingRole(role) || Self.isLeafControl(role) {
            childInGroup = true
        } else {
            childInGroup = inGroup
        }

        var childOrdinal: Int32 = next.restart ? 0 : ordinal
        for child in node.children {
            walk(id: child, parentTransform: transform, inGroup: childInGroup, isRoot: false,
                 collection: next.context, ordinal: &childOrdinal, visited: &visited)
        }
        if !next.restart { ordinal = childOrdinal }
    }

    private func filteredChildren(of node: AndroidA11yNodeData) -> [UInt64] {
        var out: [UInt64] = []
        for child in node.children {
            collectFiltered(id: child, out: &out)
        }
        return out
    }

    private func collectFiltered(id: UInt64, out: inout [UInt64]) {
        guard let node = nodes[id] else { return }
        let isFocused = focus == id
        if !isFocused && node.isHidden { return }
        if node.role == .genericContainer || node.role == .textRun {
            for child in node.children {
                collectFiltered(id: child, out: &out)
            }
            return
        }
        out.append(id)
    }

    private func isNodeActionable(id: UInt64, node: AndroidA11yNodeData) -> Bool {
        let role = node.role
        let isFocused = focus == id
        let isRoot = root == id
        let focusable = (node.actions.contains(.focus) || (isFocused && !isRoot)) && role != .scrollView
        let clickable = node.actions.contains(.click)
        let range = node.actions.contains(.increment) || node.actions.contains(.decrement)
        return focusable || clickable || range || Self.isTextInput(role)
    }

    private func hasUngroupedSpeakingDescendant(in children: [UInt64]) -> Bool {
        for cid in children {
            guard let child = nodes[cid] else { continue }
            let role = child.role
            if Self.isGroupingRole(role)
                || Self.resetsGroupingScope(role)
                || Self.isLeafControl(role)
                || isNodeActionable(id: cid, node: child) {
                continue
            }
            if role == .label {
                if androidContentDescription(of: child).map(Self.nonBlank) == true
                    || androidText(of: child).map(Self.nonBlank) == true {
                    return true
                }
                continue
            }
            if role == .image {
                let grand = filteredChildren(of: child)
                if grand.isEmpty && androidContentDescription(of: child).map(Self.nonBlank) == true {
                    return true
                }
                continue
            }
            let grand = filteredChildren(of: child)
            if hasUngroupedSpeakingDescendant(in: grand) {
                return true
            }
        }
        return false
    }

    private func hasGroupingDescendant(in children: [UInt64]) -> Bool {
        for cid in children {
            guard let child = nodes[cid] else { continue }
            let role = child.role
            if Self.isGroupingRole(role) { return true }
            if Self.resetsGroupingScope(role) || Self.isLeafControl(role) { continue }
            let grand = filteredChildren(of: child)
            if hasGroupingDescendant(in: grand) { return true }
        }
        return false
    }

    private func actionableDescendantWords(in children: [UInt64]) -> String {
        var words: [String] = []
        collectActionableWords(in: children, out: &words)
        return words.joined(separator: " ")
    }

    private func collectActionableWords(in children: [UInt64], out: inout [String]) {
        for cid in children {
            guard let child = nodes[cid] else { continue }
            let role = child.role
            if Self.isGroupingRole(role) || Self.resetsGroupingScope(role) { continue }
            if isNodeActionable(id: cid, node: child) {
                if let raw = androidContentDescription(of: child) ?? androidText(of: child) {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { out.append(trimmed) }
                }
                continue
            }
            let grand = filteredChildren(of: child)
            collectActionableWords(in: grand, out: &out)
        }
    }

    private func nodeLabel(of node: AndroidA11yNodeData) -> String? {
        if let label = node.label { return label }
        var out = ""
        for refId in node.labelledBy {
            guard let other = nodes[refId] else { continue }
            let piece = other.role == .label ? other.value : other.label
            if let p = piece {
                if !out.isEmpty { out.append(" ") }
                out.append(p)
            }
        }
        return out.isEmpty ? nil : out
    }

    private func textRunsText(of node: AndroidA11yNodeData) -> String? {
        var out = ""
        var any = false
        for cid in node.children {
            if let child = nodes[cid], child.role == .textRun {
                any = true
                if let v = child.value { out.append(v) }
            }
        }
        return any ? out : nil
    }

    private func androidContentDescription(of node: AndroidA11yNodeData) -> String? {
        if node.role == .label {
            return node.value ?? textRunsText(of: node)
        }
        return nodeLabel(of: node)
    }

    private func androidText(of node: AndroidA11yNodeData) -> String? {
        if node.role != .label, let value = node.value {
            return value
        }
        return textRunsText(of: node)
    }

    @inline(__always)
    private static func nonBlank(_ s: String) -> Bool {
        !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @inline(__always)
    private static func boundsMatch(_ entry: [Int32]?, _ query: [Int32]?) -> Bool {
        switch (entry, query) {
        case (.some(let a), .some(let b)):
            return a == b
        case (.none, .none):
            return true
        case (.some(let a), .none) where a == [0, 0, 0, 0]:
            return true
        default:
            return false
        }
    }
}

// MARK: - Android Accessibility Scroll-Pacing Throttle (a11y/android/throttle.rs)

/// Scroll-pacing state machine for Android accessibility tree updates (`a11y/android/throttle.rs`).
///
/// At rest every frame's tree changes sync immediately. While a scroll viewport is actively
/// moving, syncs are paced to at most once per `scrollSyncIntervalSeconds` (100 ms), then flushed
/// at once on the first resting frame (or when the scheduled wake fires if frames stop).
public enum AndroidA11yThrottle {
    /// Minimum spacing between Android accessibility tree syncs while a viewport scrolls (100 ms).
    public static let scrollSyncIntervalSeconds: Double = 0.1

    /// Mode of the Android accessibility scroll pacer (`throttle::State`).
    public enum State: Equatable, Sendable {
        /// At rest: every frame's changes sync immediately.
        case rest
        /// Synced while scrolling at `lastSync`; no held update is waiting yet.
        case cooldown(lastSync: Double)
        /// A scroll frame arrived inside the cooldown window; one sync is held until `due`
        /// or until scrolling rests.
        case holding(attempt: AttemptToken, due: Double)
    }

    /// Inputs to `AndroidA11yThrottle.step` (`throttle::Event`).
    public enum Event: Equatable, Sendable {
        /// End of a UI frame. `scrolling` is true while any viewport has active scroll motion.
        case frame(now: Double, scrolling: Bool)
        /// The host's delayed wake fired for `attempt`.
        case wake(attempt: AttemptToken, now: Double, scrolling: Bool)
        /// Host paused, surface detached, or shut down: drop any held sync timer.
        case reset
    }

    /// Actions the Android host carries out after `AndroidA11yThrottle.step` (`throttle::Effect`).
    public enum Effect: Equatable, Sendable {
        /// Pull pending tree changes from the runtime and push them to Android TalkBack.
        case syncNow
        /// Schedule a delayed wake for `attempt` after `delay` seconds so held scroll changes
        /// flush even if Choreographer frames stop.
        case wakeAfter(attempt: AttemptToken, delay: Double)
    }

    /// Pure transition for `AndroidA11yThrottle.State` (`throttle::step`).
    public static func step(
        seq: inout Seq,
        state: inout State,
        event: Event
    ) -> Effects<Effect> {
        switch event {
        case .reset:
            state = .rest
            return .none

        case .frame(_, scrolling: false):
            state = .rest
            return .one(.syncNow)

        case .frame(let now, scrolling: true):
            switch state {
            case .rest:
                state = .cooldown(lastSync: now)
                return .one(.syncNow)
            case .cooldown(let lastSync):
                let due = lastSync + scrollSyncIntervalSeconds
                if now >= due {
                    state = .cooldown(lastSync: now)
                    return .one(.syncNow)
                } else {
                    let attempt = seq.nextAttempt()
                    let delay = max(0.0, due - now)
                    state = .holding(attempt: attempt, due: due)
                    return .one(.wakeAfter(attempt: attempt, delay: delay))
                }
            case .holding(_, let due):
                if now >= due {
                    state = .cooldown(lastSync: now)
                    return .one(.syncNow)
                } else {
                    return .none
                }
            }

        case .wake(let attempt, let now, let scrolling):
            guard case .holding(let expected, let due) = state, attempt == expected else {
                return .none
            }
            if scrolling && now < due {
                let next = seq.nextAttempt()
                let delay = max(0.0, due - now)
                state = .holding(attempt: next, due: due)
                return .one(.wakeAfter(attempt: next, delay: delay))
            } else {
                state = scrolling ? .cooldown(lastSync: now) : .rest
                return .one(.syncNow)
            }
        }
    }
}
