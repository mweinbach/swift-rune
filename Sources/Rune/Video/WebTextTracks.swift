import Foundation

public extension WebVideo {
    enum ElementAccess: Sendable, Equatable { case unavailable, ready, create }

    static func classifyElementAccess(playbackEnabled: Bool, failed: Bool, hasElement: Bool) -> ElementAccess {
        guard playbackEnabled, !failed else { return .unavailable }
        return hasElement ? .ready : .create
    }

    static func classifyPiPAccess(kind: MediaKind, playbackEnabled: Bool, failed: Bool,
                                  hasElement: Bool) -> ElementAccess {
        guard kind == .video else { return .unavailable }
        return classifyElementAccess(playbackEnabled: playbackEnabled, failed: failed, hasElement: hasElement)
    }

    static func canEnterPiP(kind: MediaKind, playbackEnabled: Bool, failed: Bool,
                            documentEnabled: Bool, videoDisabled: Bool, hasRequestMethod: Bool) -> Bool {
        kind == .video && playbackEnabled && !failed && documentEnabled && !videoDisabled && hasRequestMethod
    }

    @discardableResult
    static func applyPiPState(_ current: inout Bool, active: Bool) -> Bool {
        guard current != active else { return false }
        current = active
        return true
    }

    static func validateTrackURL(_ url: String) -> Result<String, PhaseErrorMessage> {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(PhaseErrorMessage("text track URL is empty")) }
        if trimmed.prefix(5).lowercased() == "file:" {
            return .failure(PhaseErrorMessage("local file:// text track URLs aren't supported on web"))
        }
        let bytes = trimmed.utf8
        if trimmed.contains("\\") || (bytes.dropFirst().first == 58 && bytes.first.map {
            (65...90).contains($0) || (97...122).contains($0)
        } == true) {
            return .failure(PhaseErrorMessage("local filesystem text track paths aren't supported on web"))
        }
        return .success(trimmed)
    }

    enum TrackMode: String, Sendable, Equatable, Codable { case disabled, hidden, showing }

    /// Hidden tracks keep firing cuechange for a Rune overlay. Native
    /// rendering is enabled only for an opted-in picture-in-picture window.
    static func desiredTrackMode(active: Bool, inPiP: Bool, pipNativeCaptions: Bool) -> TrackMode {
        guard active else { return .disabled }
        return inPiP && pipNativeCaptions ? .showing : .hidden
    }

    struct TextTrackSpec: Sendable, Equatable, Codable {
        public let id, revision: UInt64
        public let url, language: String
        public let label: String?

        fileprivate init(id: UInt64, revision: UInt64, url: String, language: String, label: String?) {
            self.id = id
            self.revision = revision
            self.url = url
            self.language = language.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.label = trimmed?.isEmpty == true ? nil : trimmed
        }
    }

    struct TrackReplaceOutcome: Sendable, Equatable {
        public let domDirty, viewDirty: Bool
    }

    static func normalizeCueTexts(_ cues: [String]) -> [String] { cues.filter { !$0.isEmpty } }
    static func joinActiveCues(_ cues: [String]) -> String? { cues.isEmpty ? nil : cues.joined(separator: "\n") }

    /// IDs persist across replacement. A revision lets queued DOM events
    /// identify and discard late cue updates from a detached track.
    struct TextTrackRegistry: Sendable, Equatable {
        public private(set) var tracks: [TextTrackSpec] = []
        public private(set) var active: UInt64?
        public private(set) var activeCues: [String] = []
        private var nextID: UInt64 = 0
        private var nextRevision: UInt64 = 0

        public init() {}

        public var isEmpty: Bool { tracks.isEmpty }
        public var activeCue: String? { WebVideo.joinActiveCues(activeCues) }

        public func hasRevision(_ id: UInt64, revision: UInt64) -> Bool {
            tracks.contains { $0.id == id && $0.revision == revision }
        }

        public func mode(for id: UInt64, inPiP: Bool, pipNativeCaptions: Bool) -> TrackMode {
            WebVideo.desiredTrackMode(active: active == id, inPiP: inPiP, pipNativeCaptions: pipNativeCaptions)
        }

        public mutating func add(_ url: String, language: String, label: String? = nil) -> (id: UInt64, viewDirty: Bool)? {
            guard case .success(let url) = WebVideo.validateTrackURL(url), nextID < .max else { return nil }
            nextID += 1
            nextRevision &+= 1
            let first = isEmpty
            tracks.append(TextTrackSpec(id: nextID, revision: nextRevision, url: url, language: language, label: label))
            if first { active = nextID; activeCues.removeAll() }
            return (nextID, first)
        }

        public mutating func replace(_ id: UInt64, url: String, language: String,
                                     label: String? = nil) -> TrackReplaceOutcome? {
            guard case .success(let url) = WebVideo.validateTrackURL(url),
                  let index = tracks.firstIndex(where: { $0.id == id }) else { return nil }
            let old = tracks[index]
            let spec = TextTrackSpec(id: id, revision: nextRevision &+ 1, url: url, language: language, label: label)
            guard spec.url != old.url || spec.language != old.language || spec.label != old.label else {
                return TrackReplaceOutcome(domDirty: false, viewDirty: false)
            }
            nextRevision = spec.revision
            tracks[index] = spec
            let dirty = active == id && clearActiveCues()
            return TrackReplaceOutcome(domDirty: true, viewDirty: dirty)
        }

        public mutating func remove(_ id: UInt64) -> Bool? {
            guard let index = tracks.firstIndex(where: { $0.id == id }) else { return nil }
            tracks.remove(at: index)
            guard active == id else { return false }
            active = nil
            activeCues.removeAll()
            return true
        }

        public mutating func clear() -> (domDirty: Bool, viewDirty: Bool) {
            let changes = (!tracks.isEmpty, active != nil || !activeCues.isEmpty)
            tracks.removeAll()
            active = nil
            activeCues.removeAll()
            return changes
        }

        public mutating func select(_ id: UInt64?) -> Bool? {
            if let id, !tracks.contains(where: { $0.id == id }) { return nil }
            guard active != id else { return false }
            active = id
            activeCues.removeAll()
            return true
        }

        @discardableResult
        public mutating func setActiveCues(_ cues: [String]) -> Bool {
            let next = WebVideo.normalizeCueTexts(cues)
            guard next != activeCues else { return false }
            activeCues = next
            return true
        }

        @discardableResult
        public mutating func clearActiveCues() -> Bool {
            guard !activeCues.isEmpty else { return false }
            activeCues.removeAll()
            return true
        }
    }
}
