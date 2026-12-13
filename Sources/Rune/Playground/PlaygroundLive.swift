import Foundation
import RuneMotion

// Builder attachments and Tx links are best effort. A typo should leave
// the app usable and surface the lookup failure to the developer.
private func playgroundWarning(_ message: String) {
    #if os(WASI)
    print("rune: \(message)")
    #else
    try? FileHandle.standardError.write(contentsOf: Data("rune: \(message)\n".utf8))
    #endif
}

// MARK: - Playground Chrome Controls & Widths (`playground.rs`, `widths.rs`)

public final class PlaygroundControls {
    public var filter: TextEdit = TextEdit()
    public var sidebarW: Float = PlaygroundConst.sidebar
    public var sideW: Float = PlaygroundConst.side
    internal var saveWidthsHook: ((Float, Float) -> Void)?

    public init(
        sidebarW: Float = PlaygroundConst.sidebar,
        sideW: Float = PlaygroundConst.side,
        saveWidthsHook: ((Float, Float) -> Void)? = nil
    ) {
        self.sidebarW = sidebarW
        self.sideW = sideW
        self.saveWidthsHook = saveWidthsHook
    }

    public func setWidths(sidebar: Float, side: Float) {
        if sidebar.isFinite && sidebar > 0.0 {
            sidebarW = min(max(sidebar, PlaygroundConst.sidebarMin), PlaygroundConst.sidebarMax).rounded()
        }
        if side.isFinite && side > 0.0 {
            sideW = min(max(side, PlaygroundConst.sideMin), PlaygroundConst.sideMax).rounded()
        }
    }

    public func saveWidths() {
        saveWidthsHook?(sidebarW, sideW)
    }

    public static func clampPair(sidebar: Float, side: Float, viewportW: Float) -> (Float, Float) {
        let minBar = PlaygroundConst.sidebarMin
        let minSide = PlaygroundConst.sideMin
        let stageMin = PlaygroundConst.stageMin
        let sep: Float = 2.0
        let sideMaxAvail = min(PlaygroundConst.sideMax, max(minSide, viewportW - minBar - stageMin - sep))
        let sW = min(max(side, minSide), sideMaxAvail)
        let barMaxAvail = min(PlaygroundConst.sidebarMax, max(minBar, viewportW - sW - stageMin - sep))
        let barW = min(max(sidebar, minBar), barMaxAvail)
        return (barW, sW)
    }
}

// MARK: - Tree Row (`playground/tree.rs`)

internal enum PlaygroundTreeRow: Equatable {
    case header(group: String, first: Int, depth: Int)
    case story(index: Int, depth: Int)

    static func headerKey(first: Int, depth: Int) -> String {
        depth == 0 ? "playground-group-\(first)" : "playground-group-\(first)-\(depth)"
    }

    static func countKey(first: Int, depth: Int) -> String {
        depth == 0 ? "playground-count-\(first)" : "playground-count-\(first)-\(depth)"
    }
}

// MARK: - Page & Scene Descriptors (`playground/live.rs`)

internal struct PlaygroundSceneItem<State> {
    let name: String
    let apply: (inout State, inout Tx) -> Void
}

internal enum PlaygroundPageKind<State> {
    case live((State, inout Cx<State>) -> El<State>)
    case own(any AnyPlaygroundOwnStory<State>)
    case legacy(PlaygroundStory<State>)
}

internal struct PlaygroundPageItem<State> {
    let path: String
    let kind: PlaygroundPageKind<State>
    var stageLayout: PlaygroundStageLayout?
    var stageFrame: Vec2?
    var isOverlay: Bool
}

/// Immutable registration data shared by the sidebar, side panel and tooling.
/// Build it once per attachment so filtering and drawing never inspect story state.
private struct PlaygroundStoryMetadata {
    let path: String
    let group: String
    let name: String
    let groups: [String]
    var layout: PlaygroundStageLayout = .center
    var frame: Vec2?
    var hasTriggers = false
    var triggers: [(key: Character, label: String)] = []
    var variants: [String] = []
    var sideKeys = false
    var isLivePage = false

    init(path: String, defaultGroup: String) {
        self.path = path
        let group: String
        if let slash = path.lastIndex(of: "/") {
            group = slash == path.startIndex ? defaultGroup : String(path[..<slash])
            name = String(path[path.index(after: slash)...])
        } else {
            group = defaultGroup
            name = path
        }
        self.group = group
        var prefixes: [String] = []
        for slash in group.indices where group[slash] == "/" {
            prefixes.append(String(group[..<slash]))
        }
        prefixes.append(group)
        groups = prefixes
    }

    mutating func orderTriggers() {
        guard !isLivePage else { return }
        hasTriggers = hasTriggers || !triggers.isEmpty
        if let replay = triggers.firstIndex(where: { playgroundLetter($0.key) == "r" }) {
            if replay != 0 {
                let command = triggers.remove(at: replay)
                triggers.insert(command, at: 0)
            }
        } else {
            triggers.insert(("r", "Replay"), at: 0)
        }
    }
}

internal struct PlaygroundSceneStage<State> {
    var state: State
    var staged: PlaygroundStaged<State> = PlaygroundStaged<State>()
}

internal enum PlaygroundShowing<State> {
    case closed
    case open
    case scene(PlaygroundSceneStage<State>)

    var isOpen: Bool {
        if case .closed = self { return false }
        return true
    }
}

internal enum PlaygroundListNavResult {
    case pass
    case stay
    case filter
    case intoSide
    case intoStage
    case outOfSide
    case sideStep(Int)
    case request(PlaygroundRequest)
}

// MARK: - Live Playground Runtime State (`crates/rune/src/playground/live.rs`)

public final class PlaygroundLive<State> {
    /// `sceneHover`/`sceneFocus` the shown story recorded, for the runtime to apply
    /// (`LiveCore::pending_scene_setup`, `da870c76f`).
    internal var pendingSceneSetup: SceneSetup? = nil
    internal var scenes: [PlaygroundSceneItem<State>] = []
    internal var pages: [PlaygroundPageItem<State>] = []
    internal var triggersByStory: [(storyIndex: Int, key: Character, label: String, action: (inout State, inout Play<State>) -> Void)] = []
    internal var sidesByStory: [(storyIndex: Int, side: PlaygroundSideKind<State>)] = []
    internal var stagesByStory: [(storyIndex: Int, layout: PlaygroundStageLayout, frame: Vec2?)] = []
    internal var variantsByStory: [(storyIndex: Int, name: String, apply: (inout State, inout Tx) -> Void)] = []
    internal var variantIndices: [Int] = []
    internal var sizes: [(name: String, size: Vec2)] = []
    internal var shortcut: Chord? = nil
    internal var shortcutMenu: Bool = true
    internal var showBar: Bool = true
    internal var makeState: () -> State
    internal var freshTransform: ((State) -> State)? = nil
    internal var keepTransform: ((State, inout State) -> Void)? = nil
    internal var appFreshPoll: ((inout State, Double, inout Play<State>) -> Bool)? = nil
    internal var keepSceneWhenClosed: Bool = false
    internal var appDarkReader: ((State) -> Bool)? = nil
    internal var typingPredicate: ((State) -> Bool)? = nil
    internal var groupOrder: [String] = []

    internal var order: [Int] = []
    public internal(set) var selected: Int = 0
    internal var header: String? = nil
    internal var folded: [String] = []
    internal var startFolded: Bool = false
    internal var loadFoldsHook: (() -> [String])? = nil
    internal var saveFoldsHook: (([String]) -> Void)? = nil
    internal var didLoadFolds: Bool = false

    internal var loadWidthsHook: (() -> (Float, Float)?)? = nil
    internal var didLoadWidths: Bool = false

    internal var keyboard = PlaygroundKeyboard()
    internal var showing: PlaygroundShowing<State> = .closed
    internal var ownedBoxes: [AnyObject?] = []
    internal var ownedStaged: [AnyObject?] = []

    public var controls: PlaygroundControls
    internal weak var boundHost: PlaygroundHost<State>? = nil
    internal var hostKnobs: [PlaygroundKnob] = []
    internal var hostControlValues: PlaygroundControlValues = PlaygroundControlValues()
    internal var hostKnobTextEdits: [String: TextEdit] = [:]
    public var visualDiff = PlaygroundVisualDiffState()
    public var elementInspector = PlaygroundElementInspectorState()
    public var qaReport: PlaygroundQAReport? = nil
    public var showMatrixView: Bool = false
    public var matrixTiles: [PlaygroundMatrixTile] = []
    public var rewindRecorder = RewindRecorder(windowSeconds: 15.0)
    public var rewindScrubber = RewindScrubber()
    public internal(set) var dark: Bool? = nil
    public internal(set) var sizeIndex: Int = 0
    public internal(set) var reduceMotion: Bool = false

    internal var pending: [PlaygroundRequest] = []
    internal var pressedKeys: [KeyEvent] = []
    /// Clock at which a resting window timer already polled the open story for the upcoming frame (`#1537`).
    internal var restingPolledAt: Double? = nil
    /// Choreographed `Play.press` keys emitted during a resting timer wake, waiting to route on the next frame.
    internal var pendingRestingKeys: [KeyEvent] = []
    internal var pressing: Bool = false
    internal var parkingFocus: Bool = false
    public internal(set) var played: Int = 0
    internal var now: Double = 0.0
    public internal(set) var generation: UInt64 = 1
    internal var appRootIndex: Int = 0
    internal var appTimeScale: Float = 1.0
    internal var time = PlaygroundStageTime()

    // Interactive resize drag state
    internal var dragStartSidebarW: Float = PlaygroundConst.sidebar
    internal var dragStartSideW: Float = PlaygroundConst.side
    internal var dragActiveSidebar: Bool = false
    internal var dragActiveSide: Bool = false
    private var metadata: [PlaygroundStoryMetadata] = []

    internal init(
        makeState: @escaping () -> State,
        scenes: [PlaygroundSceneItem<State>],
        pages: [PlaygroundPageItem<State>],
        host: PlaygroundHost<State>?,
        appPoll: ((inout State, Double, inout Tx) -> Bool)? = nil
    ) {
        self.makeState = makeState
        self.scenes = scenes
        self.pages = pages
        metadata.reserveCapacity(scenes.count + pages.count)
        for scene in scenes {
            metadata.append(PlaygroundStoryMetadata(path: scene.name, defaultGroup: "Scenes"))
        }
        for page in pages {
            metadata.append(PlaygroundStoryMetadata(path: page.path, defaultGroup: "Pages"))
        }

        let controls = PlaygroundControls()
        self.controls = controls

        if let host {
            self.boundHost = host
            self.hostKnobs = host.knobs
            self.hostControlValues = host.controls
            self.sizes = host.presets.map { ($0.name, $0.size) }
            self.shortcut = host.shortcutChord
            self.shortcutMenu = host.liveSpec.shortcutMenuEnabled
            self.showBar = host.showBar
            self.freshTransform = host.freshTransform
            self.keepTransform = host.keepTransform
            self.keepSceneWhenClosed = host.liveSpec.keepsScene || host.keepTransform != nil
            self.appDarkReader = host.darkPredicate
            self.typingPredicate = host.typingPredicate
            self.appFreshPoll = host.liveSpec.pollStageHook ?? appPoll.map { hook in
                { state, t, play in hook(&state, t, &play.tx) }
            }
            self.groupOrder = host.groupOrder
            self.startFolded = host.startFolded
            self.loadFoldsHook = host.liveSpec.loadFoldsHook
            self.saveFoldsHook = host.liveSpec.saveFoldsHook
            self.loadWidthsHook = host.liveSpec.loadWidthsHook
            self.controls.saveWidthsHook = host.liveSpec.saveWidthsHook

            // Resolve pending story-path attachments onto scenes + pages
            self.resolveAttachments(host: host)
        } else {
            self.appFreshPoll = appPoll.map { hook in
                { state, t, play in hook(&state, t, &play.tx) }
            }
            self.sizes = [
                ("Mobile", Vec2(390, 844)),
                ("Tablet", Vec2(768, 1024)),
                ("Desktop", Vec2(1280, 800))
            ]
        }
        indexStories()
        let total = metadata.count
        self.variantIndices = Array(repeating: 0, count: total)
        self.ownedBoxes = Array(repeating: nil, count: self.pages.count)
        self.ownedStaged = Array(repeating: nil, count: self.pages.count)

        let listed: [Int] = (0..<total).filter { idx in
            if idx < self.scenes.count, let filter = host?.scenesFilter {
                return filter(self.scenes[idx].name)
            }
            return true
        }
        self.order = Self.computeTreeOrder(listed: listed, groupOrder: self.groupOrder) { idx in
            self.groupsOf(idx)
        }
        self.selected = self.order.first ?? 0
    }

    private func indexStories() {
        for trigger in triggersByStory {
            metadata[trigger.storyIndex].triggers.append((trigger.key, trigger.label))
        }
        for variant in variantsByStory {
            metadata[variant.storyIndex].variants.append(variant.name)
        }
        for item in sidesByStory {
            if case .keys = item.side { metadata[item.storyIndex].sideKeys = true }
        }
        for (i, page) in pages.enumerated() {
            let index = scenes.count + i
            metadata[index].layout = page.stageLayout ?? .center
            metadata[index].frame = page.stageFrame
            switch page.kind {
            case .own(let story):
                metadata[index].triggers = story.triggerDescriptors
                metadata[index].variants = story.variantNames
                metadata[index].sideKeys = story.hasSideKeys
            case .legacy(let story):
                metadata[index].hasTriggers = !story.triggers.isEmpty
            case .live:
                metadata[index].isLivePage = true
                metadata[index].triggers = []
                metadata[index].variants = []
                metadata[index].sideKeys = false
            }
        }
        // A later stage override wins, including a legacy explicit frame reset.
        for stage in stagesByStory {
            metadata[stage.storyIndex].layout = stage.layout
            metadata[stage.storyIndex].frame = stage.frame
        }
        for i in metadata.indices { metadata[i].orderTriggers() }
    }

    private func resolveAttachments(host: PlaygroundHost<State>) {
        let total = scenes.count + pages.count
        func findStoryIndex(_ query: String) -> Int? {
            let index = playgroundMatch(query, among: 0..<total, path: path(of:), title: name(of:))
            if index == nil {
                playgroundWarning("the playground has a trigger, variant, side column or stage for \(query.debugDescription), which isn't a registered scene or story")
            }
            return index
        }

        func pendingScene(_ query: String) -> Int? {
            guard let index = findStoryIndex(query) else { return nil }
            // Legacy pages have already consumed the builder's pending attachments.
            if index >= scenes.count, case .legacy = pages[index - scenes.count].kind { return nil }
            return index
        }

        for att in host.liveSpec.sceneTriggers {
            guard let idx = findStoryIndex(att.story) else { continue }
            triggersByStory.append((idx, playgroundLetter(att.key), att.label, att.action))
        }
        for att in host.liveSpec.sceneSides {
            guard let idx = findStoryIndex(att.story) else { continue }
            sidesByStory.append((idx, att.side))
        }
        for att in host.liveSpec.sceneStages {
            guard let idx = findStoryIndex(att.story) else { continue }
            stagesByStory.append((idx, att.layout, att.frame))
        }
        for att in host.liveSpec.sceneVariants {
            guard let idx = findStoryIndex(att.story) else { continue }
            variantsByStory.append((idx, att.name, att.apply))
        }
        for att in host.pendingTriggersSnapshot {
            guard let idx = pendingScene(att.story) else { continue }
            let action = att.trigger.action
            triggersByStory.append((idx, playgroundLetter((att.trigger.key ?? "r")), att.trigger.label, { st, play in
                action(&st, &play.tx)
            }))
        }
        for att in host.pendingVariantsSnapshot {
            guard let idx = pendingScene(att.story) else { continue }
            let apply = att.variant.apply
            variantsByStory.append((idx, att.variant.name, { st, _ in apply(&st) }))
        }
        for att in host.pendingSidesSnapshot {
            guard let idx = pendingScene(att.story) else { continue }
            sidesByStory.append((idx, .stage(att.view)))
        }
        for att in host.pendingStagesSnapshot {
            guard let idx = pendingScene(att.story) else { continue }
            let layout: PlaygroundStageLayout = att.config.centered ? .center : .fill
            stagesByStory.append((idx, layout, att.config.size))
        }

        // Also seed legacy PlaygroundStory attachments directly at their page index
        for (offset, p) in pages.enumerated() {
            let storyIdx = scenes.count + offset
            if case .legacy(let legacy) = p.kind {
                for trig in legacy.triggers {
                    if let k = trig.key {
                        let action = trig.action
                        triggersByStory.append((storyIdx, playgroundLetter(k), trig.label, { state, play in
                            action(&state, &play.tx)
                        }))
                    }
                }
                for v in legacy.variants {
                    let apply = v.apply
                    variantsByStory.append((storyIdx, v.name, { state, _ in apply(&state) }))
                }
                if let sideView = legacy.sideView {
                    sidesByStory.append((storyIdx, .stage(sideView)))
                }
                if legacy.stageConfig.size != nil || !legacy.stageConfig.centered {
                    let layout: PlaygroundStageLayout = legacy.stageConfig.centered ? .center : .fill
                    stagesByStory.append((storyIdx, layout, legacy.stageConfig.size))
                }
            }
        }
    }

    // MARK: - Story Metadata & Tree Order (`live.rs`, `tree.rs`)

    public var count: Int { metadata.count }
    public var isOpen: Bool { showing.isOpen }
    public var region: PlaygroundRegion { keyboard.region }
    public var hasPending: Bool { !pending.isEmpty }

    public var pendingSwapsStage: Bool {
        pending.contains { $0.swapsStage }
    }

    public var pendingReplaysOnly: Bool {
        pending.allSatisfy { request in
            switch request {
            case .replay, .variant: true
            default: !request.swapsStage
            }
        }
    }

    private func story(at index: Int) -> PlaygroundStoryMetadata? {
        metadata.indices.contains(index) ? metadata[index] : nil
    }

    public func path(of index: Int) -> String { story(at: index)?.path ?? "" }
    public func group(of index: Int) -> String { story(at: index)?.group ?? "" }
    public func name(of index: Int) -> String { story(at: index)?.name ?? "" }
    public func groupsOf(_ index: Int) -> [String] { story(at: index)?.groups ?? [] }

    internal static func parentGroup(of group: String) -> String? {
        guard let slash = group.lastIndex(of: "/") else { return nil }
        return String(group[..<slash])
    }

    private static func computeTreeOrder(
        listed: [Int],
        groupOrder: [String],
        groupsOf: (Int) -> [String]
    ) -> [Int] {
        var out: [Int] = []
        out.reserveCapacity(listed.count)

        func gather(_ items: [Int], depth: Int) {
            var runs: [(group: String?, inside: [Int])] = []
            for i in items {
                let gs = groupsOf(i)
                let key: String? = depth < gs.count ? gs[depth] : nil
                // Gather matching subgroups only. A story at this level keeps its
                // position relative to subgroups declared before or after it.
                if let key, let runIdx = runs.firstIndex(where: { $0.group == key }) {
                    runs[runIdx].inside.append(i)
                } else {
                    runs.append((key, [i]))
                }
            }
            if depth == 0 && !groupOrder.isEmpty {
                #if DEBUG
                for name in groupOrder where !runs.contains(where: { $0.group == name }) {
                    playgroundWarning("Playground.groupOrder names \(name.debugDescription), which isn't a group in the list")
                }
                #endif
                runs.sort { a, b in
                    let pa = a.group.flatMap { groupOrder.firstIndex(of: $0) } ?? Int.max
                    let pb = b.group.flatMap { groupOrder.firstIndex(of: $0) } ?? Int.max
                    return pa < pb
                }
            }
            for (grp, inside) in runs {
                if grp != nil {
                    gather(inside, depth: depth + 1)
                } else {
                    out.append(contentsOf: inside)
                }
            }
        }

        gather(listed, depth: 0)
        return out
    }

    // MARK: - Filter, Folds & Rows (`tree.rs`, `folds.rs`)

    public var query: String {
        controls.filter.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    public func clearFilter() -> Bool {
        guard !controls.filter.text.isEmpty else { return false }
        controls.filter.clear()
        return true
    }

    private struct QueryMatcher {
        let words: [Substring]
        let ascii: Bool
        var isEmpty: Bool { words.isEmpty }

        init(_ query: String) {
            words = query.lowercased().split(whereSeparator: \.isWhitespace)
            ascii = query.utf8.allSatisfy { $0 < 128 }
        }

        func matches(_ path: String) -> Bool {
            if words.isEmpty { return true }
            // For ASCII paths, compare the folded query directly against the
            // original bytes. Unicode case mapping still needs the full string.
            if ascii {
                var candidate = path
                let matched = candidate.withUTF8 { bytes -> Bool? in
                    var i = 0
                    while i < bytes.count {
                        if bytes[i] >= 128 { return nil }
                        i += 1
                    }
                    return words.allSatisfy { word in
                        var word = word
                        return word.withUTF8 { Self.containsASCII(bytes, $0) }
                    }
                }
                if let matched { return matched }
            }
            let lower = path.lowercased()
            return words.allSatisfy { lower.contains($0) }
        }

        private static func containsASCII(_ text: UnsafeBufferPointer<UInt8>, _ word: UnsafeBufferPointer<UInt8>) -> Bool {
            let last = text.count - word.count
            var start = 0
            while start <= last {
                var i = 0
                while i < word.count {
                    let c = text[start + i]
                    if c != word[i] && !(c >= 65 && c <= 90 && c + 32 == word[i]) { break }
                    i += 1
                }
                if i == word.count { return true }
                start += 1
            }
            return false
        }
    }

    public func matches(_ index: Int) -> Bool {
        QueryMatcher(query).matches(path(of: index))
    }

    public func firstMatch() -> Int? {
        let matcher = QueryMatcher(query)
        if header == nil && selected < count && matcher.matches(path(of: selected)) { return nil }
        return order.first { matcher.matches(path(of: $0)) }
    }

    internal func firstShown() -> Int? {
        for row in rows() {
            if case .story(let i, _) = row { return i }
        }
        return nil
    }

    public func isFolded(_ group: String) -> Bool {
        query.isEmpty && folded.contains(group)
    }

    public func isIn(_ index: Int, group: String) -> Bool {
        let own = self.group(of: index)
        return own == group || own.hasPrefix(group + "/")
    }

    public func countIn(_ group: String) -> Int {
        let matcher = QueryMatcher(query)
        return order.reduce(into: 0) { count, index in
            if isIn(index, group: group) && matcher.matches(path(of: index)) { count += 1 }
        }
    }

    internal func rows() -> [PlaygroundTreeRow] {
        rowsWithCounts().rows
    }

    /// Collect counts as the tree is traversed so a frame never re-filters the whole list
    /// for each visible header. A header keeps its original key when filtering hides its first row.
    internal func rowsWithCounts() -> (rows: [PlaygroundTreeRow], counts: [String: Int]) {
        let matcher = QueryMatcher(query)
        let hidden = matcher.isEmpty ? Set(folded) : []
        var rows: [PlaygroundTreeRow] = []
        var counts: [String: Int] = [:]
        var first: [String: Int] = [:]
        rows.reserveCapacity(order.count)
        for index in order {
            let groups = groupsOf(index)
            for group in groups where first[group] == nil { first[group] = index }
            guard matcher.matches(path(of: index)) else { continue }
            var foldedParent = false
            for (depth, group) in groups.enumerated() {
                if !foldedParent && counts[group] == nil {
                    rows.append(.header(group: group, first: first[group] ?? index, depth: depth))
                }
                counts[group, default: 0] += 1
                foldedParent = foldedParent || hidden.contains(group)
            }
            if !foldedParent {
                rows.append(.story(index: index, depth: groups.count))
            }
        }
        return (rows, counts)
    }

    private func hiddenBy(_ groups: [String]) -> String? {
        groups.first { isFolded($0) }
    }

    internal func settle() {
        guard isOpen else { return }
        let hider: String?
        if let h = header {
            var around: [String] = []
            var cur = Self.parentGroup(of: h)
            while let up = cur {
                around.append(up)
                cur = Self.parentGroup(of: up)
            }
            around.reverse()
            hider = hiddenBy(around)
        } else if selected < count {
            hider = hiddenBy(groupsOf(selected))
        } else {
            hider = nil
        }
        if let g = hider {
            header = g
        }
    }

    public func allGroups() -> [String] {
        var out: [String] = []
        for i in order {
            for g in groupsOf(i) where !out.contains(g) {
                out.append(g)
            }
        }
        return out
    }

    private func loadFoldsIfNeeded() {
        guard !didLoadFolds else { return }
        didLoadFolds = true
        if let load = loadFoldsHook {
            let names = load()
            folded = allGroups().filter { g in
                names.contains(g) != startFolded
            }
        } else if startFolded {
            folded = allGroups()
        }
    }

    private func refold(_ mutate: (inout [String]) -> Void) {
        let before = folded
        mutate(&folded)
        guard folded != before, let save = saveFoldsHook else { return }
        let names: [String]
        if startFolded {
            names = allGroups().filter { !folded.contains($0) }
        } else {
            names = folded
        }
        save(names)
    }

    private func reveal(_ index: Int) {
        guard index < count else { return }
        let gs = groupsOf(index)
        refold { f in
            f.removeAll { gs.contains($0) }
        }
    }

    // MARK: - Widths (`widths.rs`)

    private func loadWidthsIfNeeded() {
        guard !didLoadWidths else { return }
        didLoadWidths = true
        if let loaded = loadWidthsHook?() {
            controls.setWidths(sidebar: loaded.0, side: loaded.1)
        }
    }

    public func widths(viewportW: Float) -> (sidebar: Float, side: Float) {
        PlaygroundControls.clampPair(sidebar: controls.sidebarW, side: controls.sideW, viewportW: viewportW)
    }

    /// Inverts the chrome layout, where narrow stages force both sidebars down to their minima.
    public func windowSizeForStage(_ stage: Vec2) -> Vec2 {
        loadWidthsIfNeeded()
        let wide = stage.x >= PlaygroundConst.stageMin
        let sidebar = wide
            ? min(PlaygroundConst.sidebarMax, max(PlaygroundConst.sidebarMin, controls.sidebarW))
            : PlaygroundConst.sidebarMin
        let side = wide
            ? min(PlaygroundConst.sideMax, max(PlaygroundConst.sideMin, controls.sideW))
            : PlaygroundConst.sideMin
        return Vec2(sidebar + side + 2 + stage.x, stage.y)
    }

    // MARK: - Current Page / Scene / Variants / Triggers / Layout

    internal var currentPage: PlaygroundPageItem<State>? {
        let idx = selected - scenes.count
        guard idx >= 0, pages.indices.contains(idx) else { return nil }
        return pages[idx]
    }

    internal var currentOwn: (any AnyPlaygroundOwnStory<State>, AnyObject, AnyObject?)? {
        let idx = selected - scenes.count
        guard idx >= 0, pages.indices.contains(idx),
              case .own(let story) = pages[idx].kind,
              let box = ownedBoxes[idx] else {
            return nil
        }
        return (story, box, ownedStaged[idx])
    }

    internal var currentScene: PlaygroundSceneStage<State>? {
        get {
            if case .scene(let s) = showing { return s }
            return nil
        }
        set {
            if let s = newValue {
                showing = .scene(s)
            }
        }
    }

    public func hasTriggers(_ index: Int) -> Bool {
        story(at: index)?.hasTriggers ?? false
    }

    public func variants() -> [String] {
        story(at: selected)?.variants ?? []
    }

    public func variantIndex() -> Int {
        guard variantIndices.indices.contains(selected) else { return 0 }
        return variantIndices[selected]
    }

    public func triggers() -> [(key: Character, label: String)] {
        story(at: selected)?.triggers ?? []
    }

    public func layoutOfSelected() -> PlaygroundStageLayout {
        story(at: selected)?.layout ?? .center
    }

    public func frameOfSelected() -> Vec2? {
        story(at: selected)?.frame
    }

    public func variantKey(_ letter: Character) -> PlaygroundRequest? {
        guard let value = letter.asciiValue, (49...57).contains(value) else { return nil }
        let n = Int(value - 49)
        return n < variants().count ? .variant(n) : nil
    }

    public func triggerRequest(for letter: Character) -> PlaygroundRequest? {
        let lower = playgroundLetter(letter)
        guard triggers().contains(where: { playgroundLetter($0.key) == lower }) else { return nil }
        return lower == "r" ? .replay : .trigger(lower)
    }

    internal func findStory(_ query: String) -> Int? {
        playgroundMatch(query, among: order, path: path(of:), title: name(of:))
    }

    public func pickVariant(_ nameOrIndex: String, for storyIdx: Int) throws -> Int {
        let list = story(at: storyIdx)?.variants ?? []
        return try playgroundVariantIndex(nameOrIndex, story: path(of: storyIdx), names: list)
    }

    func checkStory(_ story: String, variant: String?) throws -> (Int, Int) {
        guard let index = findStory(story) else {
            throw PlaygroundLookupError.unknownStory(name: story, available: order.map { path(of: $0) })
        }
        return (index, try variant.map { try pickVariant($0, for: index) } ?? 0)
    }

    /// A plan shot starts with fresh staged state. Keep the app and the user's chrome preferences alive.
    func resetForPlanShot(_ story: String, variant: String?) throws {
        let (index, variantIndex) = try checkStory(story, variant: variant)
        if isOpen { stopCurrentStaged() }
        showing = .closed
        ownedBoxes = Array(repeating: nil, count: pages.count)
        ownedStaged = Array(repeating: nil, count: pages.count)
        header = nil
        dark = nil
        sizeIndex = 0
        reduceMotion = false
        time.reset()
        pressedKeys.removeAll()
        restingPolledAt = nil
        pendingRestingKeys.removeAll()
        pendingSceneSetup = nil
        controls.filter = TextEdit()
        variantIndices = Array(repeating: 0, count: count)
        variantIndices[index] = variantIndex
        pending = [.openAt(story, variant: variant)]
    }

    /// Discovery reads registration data without staging a story or moving selection.
    func storyManifest() -> [[String: Any]] {
        order.map { index in
            let item = metadata[index]
            let layout: String
            switch item.layout {
            case .fill: layout = "fill"
            case .scroll: layout = "scroll"
            case .center: layout = "center"
            }
            return [
                "path": item.path, "group": item.group, "name": item.name,
                "layout": layout, "frame": item.frame.map { [$0.x, $0.y] as Any } ?? NSNull(),
                "hasTriggers": item.hasTriggers, "triggers": item.triggers.map { [String($0.key), $0.label] },
                "variants": item.variants, "sideKeys": item.sideKeys, "isLivePage": item.isLivePage,
            ]
        }
    }

    // MARK: - Request Queue & Application (`live.rs`, `open.rs`)

    public func enqueue(_ requests: [PlaygroundRequest]) {
        pending.append(contentsOf: requests)
    }

    public func enqueue(_ request: PlaygroundRequest) {
        pending.append(request)
    }

    public func isShortcut(_ event: KeyEvent) -> Bool {
        guard !shortcutMenu else { return false }
        return shortcut?.matches(event) ?? false
    }

    @discardableResult
    public func applyPending(at now: Double, appState: inout State) -> (applied: Bool, tx: Tx) {
        var tx = Tx()
        tx.clock = now
        return applyPending(at: now, appState: &appState, transaction: tx)
    }

    internal func applyPending(at now: Double, appState: inout State, transaction: Tx) -> (applied: Bool, tx: Tx) {
        self.now = now
        var tx = transaction
        guard !pending.isEmpty else { return (false, tx) }

        loadWidthsIfNeeded()
        loadFoldsIfNeeded()

        let batch = pending
        pending.removeAll()
        var changed = false
        var wantsInstant = false

        for req in batch {
            switch req {
            case .open:
                if !isOpen {
                    openOrSelect(selected, rebuild: true, shouldReveal: startFolded, appState: &appState, tx: &tx)
                    changed = true
                    wantsInstant = true
                }
            case .openAt(let query, let variant):
                if let idx = findStory(query) {
                    var picked: Int?
                    if let variant {
                        do {
                            picked = try pickVariant(variant, for: idx)
                        } catch {
                            playgroundWarning("Tx.openPlaygroundAt: \(error.localizedDescription)")
                        }
                    }
                    if let picked { variantIndices[idx] = picked }
                    header = nil
                    // A standalone story keeps its own state across selections. Supplying
                    // a valid variant explicitly remakes it, even for the current variant.
                    openOrSelect(idx, rebuild: picked != nil, appState: &appState, tx: &tx)
                    changed = true
                    wantsInstant = true
                } else {
                    let error = PlaygroundLookupError.unknownStory(name: query, available: order.map { path(of: $0) })
                    playgroundWarning("Tx.openPlaygroundAt: \(error.localizedDescription)")
                    if !isOpen {
                        openOrSelect(selected, rebuild: true, shouldReveal: startFolded, appState: &appState, tx: &tx)
                        changed = true
                        wantsInstant = true
                    }
                }
            case .close:
                if isOpen {
                    keep(&appState)
                    close(&appState)
                    changed = true
                    wantsInstant = true
                }
            case .toggle:
                if isOpen {
                    keep(&appState)
                    close(&appState)
                } else {
                    openOrSelect(selected, rebuild: true, shouldReveal: startFolded, appState: &appState, tx: &tx)
                }
                changed = true
                wantsInstant = true
            case .select(let idx):
                guard idx >= 0 && idx < count else { continue }
                if isOpen {
                    openOrSelect(idx, rebuild: false, appState: &appState, tx: &tx)
                } else {
                    selected = idx
                    header = nil
                    reveal(idx)
                }
                changed = true
                wantsInstant = true
            case .replay:
                if isOpen {
                    if case .live = currentPage?.kind {
                        changed = true
                    } else {
                        openOrSelect(selected, rebuild: true, shouldReveal: false, appState: &appState, tx: &tx)
                        changed = true
                        wantsInstant = true
                    }
                }
            case .keep:
                if isOpen {
                    keep(&appState)
                    changed = true
                }
            case .variant(let vIdx):
                if variantIndices.indices.contains(selected) {
                    let countV = variants().count
                    if vIdx >= 0 && vIdx < countV {
                        variantIndices[selected] = vIdx
                        if isOpen {
                            if case .live = currentPage?.kind {
                                // Live pages do not stage or replay.
                            } else {
                                openOrSelect(selected, rebuild: true, shouldReveal: false, appState: &appState, tx: &tx)
                            }
                        }
                        changed = true
                        wantsInstant = true
                    }
                }
            case .trigger(let ch):
                if isOpen {
                    queueTrigger(ch, appState: &appState, tx: &tx)
                    changed = true
                }
            case .dark(let on):
                dark = on
                changed = true
                wantsInstant = true
            case .size(let idx):
                sizeIndex = (sizes.isEmpty ? 0 : idx % (sizes.count + 1))
                changed = true
                wantsInstant = true
            case .reduceMotion(let on):
                reduceMotion = on
                changed = true
                wantsInstant = true
            case .timeScale(let index):
                time.setScale(index)
                changed = true
            case .paused(let on):
                time.setPaused(on)
                changed = true
            case .stepFrame:
                if time.paused {
                    time.step()
                    changed = true
                }
            case .resetTime:
                time.reset()
                changed = true
            case .header(let grp):
                header = grp
                changed = true
                wantsInstant = true
            case .fold(let grp, let explicit):
                foldGroup(grp, folded: explicit)
                settle()
                changed = true
                wantsInstant = true
            }
        }
        settle()
        if wantsInstant {
            tx.instant()
        }
        return (changed, tx)
    }

    private func foldGroup(_ group: String, folded explicit: Bool?) {
        let currentlyFolded = self.folded.contains(group)
        let target = explicit ?? !currentlyFolded
        if target == currentlyFolded { return }
        refold { list in
            if target {
                if !list.contains(group) { list.append(group) }
            } else {
                list.removeAll { $0 == group }
            }
        }
    }

    private func stopCurrentStaged() {
        if case .scene(let s) = showing {
            s.staged.reset(at: now)
        }
        let idx = selected - scenes.count
        if idx >= 0, pages.indices.contains(idx),
           case .own(let own) = pages[idx].kind {
            own.stopStaged(ownedStaged[idx])
        }
    }

    private func openOrSelect(_ index: Int, rebuild: Bool, shouldReveal: Bool = true, appState: inout State, tx: inout Tx) {
        if isOpen {
            keep(&appState)
        }
        stopCurrentStaged()
        selected = min(max(0, index), max(0, count - 1))
        if shouldReveal {
            header = nil
            reveal(selected)
        }
        generation &+= 1
        pendingSceneSetup = nil

        if selected < scenes.count {
            let (sceneState, sceneSetup) = withSceneSetup {
                withSceneClock(SceneClock(now: now, dt: PlaygroundStageTime.frame)) { () -> State in
                    var s = freshTransform?(appState) ?? makeState()
                    var initTx = Tx()
                    scenes[selected].apply(&s, &initTx)
                    let vs = variantsByStory.filter { $0.storyIndex == selected }
                    let vIdx = variantIndices.indices.contains(selected) ? variantIndices[selected] : 0
                    if vs.indices.contains(vIdx) {
                        vs[vIdx].apply(&s, &initTx)
                    }
                    return s
                }
            }
            if !sceneSetup.isEmpty { pendingSceneSetup = sceneSetup }
            let staged = PlaygroundStaged<State>()
            staged.now = now
            staged.needsImmediatePoll = (appFreshPoll != nil)
            if appFreshPoll != nil {
                tx.wakeAfter(0.0)
            }
            showing = .scene(PlaygroundSceneStage(state: sceneState, staged: staged))
            queueTrigger("r", appState: &appState, tx: &tx)
            return
        }

        let pIdx = selected - scenes.count
        guard pages.indices.contains(pIdx) else {
            showing = .open
            return
        }

        switch pages[pIdx].kind {
        case .live:
            showing = .open
        case .own(let own):
            let needFresh = rebuild || ownedBoxes[pIdx] == nil
            if needFresh {
                let (made, ownSetup) = withSceneSetup {
                    withSceneClock(SceneClock(now: now, dt: PlaygroundStageTime.frame)) { () -> AnyObject in
                        let b = own.makeInitialBox(fromReal: appState)
                        var initTx = Tx()
                        let vIdx = variantIndices.indices.contains(selected) ? variantIndices[selected] : 0
                        _ = own.applyVariant(index: vIdx, box: b, tx: &initTx)
                        return b
                    }
                }
                if !ownSetup.isEmpty { pendingSceneSetup = ownSetup }
                let staged = own.makeStaged()
                if let sched = staged as? AnyPlaygroundStaged, sched.nextDue(after: now) != nil {
                    tx.wakeAfter(0.0)
                }
                ownedBoxes[pIdx] = made
                ownedStaged[pIdx] = staged
                own.queueTrigger(key: "r", staged: staged, at: now)
            }
            showing = .open
        case .legacy(let legacy):
            let (legacyState, legacySetup) = withSceneSetup {
                withSceneClock(SceneClock(now: now, dt: PlaygroundStageTime.frame)) { () -> State in
                    var s = legacy.makeState?() ?? freshTransform?(appState) ?? makeState()
                    var initTx = Tx()
                    let vs = variantsByStory.filter { $0.storyIndex == selected }
                    let vIdx = variantIndices.indices.contains(selected) ? variantIndices[selected] : 0
                    if vs.indices.contains(vIdx) {
                        vs[vIdx].apply(&s, &initTx)
                    }
                    return s
                }
            }
            if !legacySetup.isEmpty { pendingSceneSetup = legacySetup }
            let staged = PlaygroundStaged<State>()
            staged.now = now
            staged.needsImmediatePoll = (appFreshPoll != nil)
            if appFreshPoll != nil {
                tx.wakeAfter(0.0)
            }
            showing = .scene(PlaygroundSceneStage(state: legacyState, staged: staged))
            queueTrigger("r", appState: &appState, tx: &tx)
        }
    }

    private func keep(_ appState: inout State) {
        guard keepSceneWhenClosed, case .scene(let scene) = showing else { return }
        if let keepFn = keepTransform {
            keepFn(scene.state, &appState)
        } else {
            appState = scene.state
        }
    }

    private func close(_ appState: inout State) {
        stopCurrentStaged()
        time.resetStory(appTimeScale)
        pendingSceneSetup = nil
        showing = .closed
        header = nil
        controls.filter = TextEdit()
        variantIndices = Array(repeating: 0, count: count)
        ownedBoxes = Array(repeating: nil, count: pages.count)
        ownedStaged = Array(repeating: nil, count: pages.count)
        generation &+= 1
        _ = moved(.closed)
    }

    private func queueTrigger(_ key: Character, appState: inout State, tx: inout Tx) {
        let lower = playgroundLetter(key)
        if case .scene(let scene) = showing {
            if let trigger = triggersByStory.first(where: { $0.storyIndex == selected && $0.key == lower }) {
                scene.staged.queueTrigger(at: now, trigger.action)
            }
            return
        }
        if let (own, _, staged) = currentOwn {
            own.queueTrigger(key: lower, staged: staged, at: now)
            return
        }
        // Legacy Swift live-page callbacks have no stage or script of their own.
        if let trig = triggersByStory.first(where: { $0.storyIndex == selected && playgroundLetter($0.key) == lower }) {
            tx.askedMotion = true
            var play = Play<State>(tx: tx, now: now)
            trig.action(&appState, &play)
            tx = play.tx
            pressedKeys.append(contentsOf: play.pressed)
        }
    }

    // MARK: - Stage Polling & Timed Steps (`stage.rs`)

    public var polls: Bool {
        guard isOpen else { return false }
        if !pressedKeys.isEmpty { return true }
        if case .scene(let s) = showing {
            return appFreshPoll != nil || !s.staged.isEmpty
        }
        if let (own, _, staged) = currentOwn {
            let schedNonEmpty = (staged as? AnyPlaygroundStaged).map { !$0.isEmpty } ?? false
            return own.hasPollHook || schedNonEmpty
        }
        return false
    }

    @discardableResult
    internal func pollStage(at now: Double, appState: inout State, tx: inout Tx) -> (changed: Bool, wakeAfter: Double?) {
        self.now = now
        guard isOpen else { return (false, nil) }

        if case .scene(var scene) = showing {
            let result = scene.staged.poll(
                at: now, state: &scene.state, hook: appFreshPoll, tx: &tx, pressed: &pressedKeys
            )
            showing = .scene(scene)
            return result
        }

        if let (own, box, staged) = currentOwn {
            let res = own.runPollAndDueSteps(box: box, staged: staged, now: now, tx: &tx)
            if !res.pressedKeys.isEmpty {
                pressedKeys.append(contentsOf: res.pressedKeys)
            }
            return (res.changed, res.wakeAfter)
        }

        return (false, nil)
    }

    internal func takePressed() -> [KeyEvent] {
        guard !pressedKeys.isEmpty else { return [] }
        let out = pressedKeys
        pressedKeys.removeAll()
        return out
    }

    // MARK: - Keyboard Navigation & Region Tracking (`nav.rs`, `region.rs`)

    internal var sideActive: Bool {
        keyboard.slotFocused
    }

    internal func sawFocus(_ focus: String?) -> Bool {
        keyboard.saw(focus)
    }

    @discardableResult
    internal func moved(_ event: PlaygroundMoved) -> Bool {
        keyboard.step(event)
    }

    internal func regionAt(focusedKey: String?, focusedUnderSide: Bool, focusedUnderStage: Bool) -> PlaygroundRegion? {
        if focusedKey == PlaygroundConst.filterKey {
            return .list
        }
        if focusedUnderSide {
            return .side
        }
        if focusedUnderStage {
            return .stage
        }
        return nil
    }

    internal func nav(_ event: KeyEvent, region: PlaygroundRegion) -> PlaygroundListNavResult {
        let modifiers = ChordBits.held(event.mods, platform: .current) & ~ChordBits.shift
        let primary = modifiers == ChordBits.primary
        guard isOpen, modifiers == 0 || primary, region != .stage else { return .pass }

        let letter: Character? = {
            if case .text(let s) = event.key, !primary {
                // A trigger is one Unicode scalar. Avoid walking the whole
                // payload of a paste or accepting a multi-scalar grapheme.
                var scalars = s.unicodeScalars.makeIterator()
                if let c = scalars.next(), scalars.next() == nil { return playgroundLetter(Character(c)) }
            }
            if case .space = event.key, !primary {
                return " "
            }
            return nil
        }()

        let inSide = (region == .side)
        if inSide {
            switch event.key {
            case .tab, .escape, .arrowLeft:
                return .outOfSide
            case .arrowUp where !primary:
                return .sideStep(-1)
            case .arrowDown where !primary:
                return .sideStep(1)
            default:
                break
            }
            if let c = letter, let req = variantKey(c) {
                return .request(req)
            }
        }

        if let c = letter, !(inSide && c == " "), let req = triggerRequest(for: c) {
            return .request(req)
        }
        if letter == "." && time.paused { return .request(.stepFrame) }
        if inSide { return .pass }
        if letter == "/" { return .filter }

        let listRes = listNav(event, letter: letter, primary: primary)
        if case .pass = listRes, !primary {
            switch event.key {
            case .arrowUp, .arrowDown, .arrowLeft, .arrowRight, .enter:
                return .stay
            default:
                break
            }
        }
        return listRes
    }

    private func listNav(_ event: KeyEvent, letter: Character?, primary: Bool) -> PlaygroundListNavResult {
        let m = event.mods
        if event.key == .tab {
            return m.shift ? .intoStage : .intoSide
        }

        let currentRows = rows()
        func isStoryRow(_ r: PlaygroundTreeRow) -> Bool {
            if case .story = r { return true }
            return false
        }
        guard let lastStory = currentRows.last(where: isStoryRow) else {
            return .pass
        }
        let at = currentRows.firstIndex { row in
            switch (row, header) {
            case (.header(let g, _, _), .some(let h)): return g == h
            case (.story(let i, _), .none): return i == selected
            default: return false
            }
        }
        let n = currentRows.count
        let firstStoryIdx = currentRows.firstIndex(where: isStoryRow) ?? 0

        let to: PlaygroundTreeRow
        switch (event.key, letter, header) {
        case (.arrowUp, _, _) where !primary && !query.isEmpty && (at == nil || at! <= firstStoryIdx):
            return .filter
        case (.arrowUp, _, _) where primary:
            to = currentRows.first(where: isStoryRow) ?? lastStory
        case (.arrowDown, _, _) where primary:
            to = lastStory
        case _ where primary:
            return .pass
        case (.arrowUp, _, _):
            let idx = at.map { ($0 + n - 1) % n } ?? 0
            to = currentRows[idx]
        case (.arrowDown, _, _):
            let idx = at.map { ($0 + 1) % n } ?? 0
            to = currentRows[idx]
        case (_, .some("j"), _):
            let from = at ?? 0
            var found: PlaygroundTreeRow?
            for k in 1...n {
                let candidate = currentRows[(from + k) % n]
                if isStoryRow(candidate) { found = candidate; break }
            }
            to = found ?? lastStory
        case (_, .some("k"), _):
            let from = at ?? 0
            var found: PlaygroundTreeRow?
            for k in 1...n {
                let candidate = currentRows[(from + k * (n - 1)) % n]
                if isStoryRow(candidate) { found = candidate; break }
            }
            to = found ?? lastStory
        case (.arrowLeft, _, .some(let g)) where !isFolded(g) && query.isEmpty:
            return .request(.fold(g, true))
        case (.arrowLeft, _, .some(let g)):
            if let up = Self.parentGroup(of: g) {
                return .request(.header(up))
            }
            return .pass
        case (.arrowLeft, _, .none) where selected < count:
            return .request(.header(group(of: selected)))
        case (.arrowRight, _, .some(let g)) where !m.shift && isFolded(g):
            return .request(.fold(g, false))
        case (.arrowRight, _, .some):
            guard !m.shift else { return .pass }
            if let a = at, a + 1 < currentRows.count {
                let next = currentRows[a + 1]
                if case .header(_, _, let d) = next, d == 0 {
                    return .pass
                }
                to = next
            } else {
                return .pass
            }
        case (.enter, _, .some(let g)):
            return .request(.fold(g, nil))
        case (.arrowRight, _, .none) where !m.shift:
            return .intoSide
        default:
            return .pass
        }

        switch to {
        case .header(let g, _, _): return .request(.header(g))
        case .story(let i, _): return .request(.select(i))
        }
    }

    internal var hasSideKeysForSelected: Bool {
        isOpen && story(at: selected)?.sideKeys == true
    }

    internal func dispatchSideKey(_ event: KeyEvent, tx: inout Tx) -> Bool {
        guard isOpen else { return false }
        var took = false
        if case .scene(var scene) = showing {
            for item in sidesByStory where item.storyIndex == selected {
                guard case .keys(let onKey, _) = item.side else { continue }
                took = onKey(&scene.state, event, &tx)
                showing = .scene(scene)
                break
            }
        } else if let (own, box, _) = currentOwn {
            took = own.dispatchSideKey(event, box: box, tx: &tx)
        }
        return took || event.key == .arrowLeft
    }

    /// The app's IME callback follows keyboard ownership. While the list or side
    /// controls have the keyboard, only an explicit typing predicate opts in.
    internal func stageHears(_ appState: State) -> Bool {
        !isOpen || region == .stage || typing(appState: appState)
    }

    internal func typing(appState: State) -> Bool {
        guard isOpen, let pred = typingPredicate else { return false }
        switch showing {
        case .scene(let s): return pred(s.state)
        case .open:
            if case .live = currentPage?.kind { return pred(appState) }
            return false
        case .closed:
            return false
        }
    }

    internal func isDark(appState: State, systemDark: Bool) -> Bool {
        if let reader = appDarkReader {
            return reader(appState)
        }
        return systemDark
    }

    // MARK: - Scene / Story State Access (`testing.rs` / `runtime/playground.rs`)

    internal func currentStageState<T>(as type: T.Type = T.self) -> T? {
        if case .scene(let s) = showing {
            return s.state as? T
        }
        if let (_, box, _) = currentOwn, let typed = box as? PlaygroundStateBox<T> {
            return typed.value
        }
        return nil
    }

    internal func withKeyState(appState: inout State, _ body: (inout State) -> Bool) -> Bool? {
        if !isOpen {
            return body(&appState)
        }
        if case .scene(var scene) = showing {
            let handled = body(&scene.state)
            showing = .scene(scene)
            return handled
        }
        if case .live = currentPage?.kind {
            return body(&appState)
        }
        return nil
    }

    internal func withErasedStageState(
        tx: inout Tx,
        _ body: (inout Any, inout Tx) -> Void
    ) -> Bool {
        if case .scene(var scene) = showing {
            var boxed: Any = scene.state
            body(&boxed, &tx)
            if let updated = boxed as? State {
                scene.state = updated
            }
            showing = .scene(scene)
            return true
        }
        if let (own, box, _) = currentOwn {
            return own.withErasedState(box: box, tx: &tx, body)
        }
        return false
    }

    // MARK: - Live Workbench Helpers (Visual Diff, Matrix, Inspector, QA Gates, Rewind)

    /// Opens `rewindScrubber` on `rewindRecorder` (if not already open) and jumps directly
    /// to `frameIndex` (e.g., when clicking a `MotionGate` QA finding).
    public func jumpToViolationFrame(_ frameIndex: Int) {
        if !rewindScrubber.isOpen {
            rewindScrubber.open(rewindRecorder)
        }
        rewindScrubber.seek(toFrame: frameIndex)
    }

    /// Evaluates the multi-axis live verification matrix for the currently selected story (or all stories)
    /// and switches the stage into Matrix view.
    @discardableResult
    public func evaluateMatrix(
        axes: PlaygroundMatrixAxes = PlaygroundMatrixAxes(),
        selectedStoryOnly: Bool = true
    ) -> [PlaygroundMatrixTile] {
        guard let host = boundHost else { return [] }
        let paths: [String]? = selectedStoryOnly && selected < count ? [path(of: selected)] : nil
        let tiles = host.evaluateVisualMatrix(initialState: makeState, axes: axes, storyPaths: paths)
        matrixTiles = tiles
        showMatrixView = true
        return tiles
    }
}
