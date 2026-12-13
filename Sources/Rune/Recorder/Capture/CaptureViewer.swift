/// A deterministic offline viewer. Hosts feed input to dispatch and arrange
/// the returned wakes. The only time source is the timestamp on each event.
public struct CaptureViewer: Sendable {
    public enum PlaybackCadence: String, Sendable, CaseIterable {
        case hz240 = "240 Hz", hz120 = "120 Hz", hz60 = "60 Hz", hz30 = "30 Hz"
        case captured = "1x cap", slowMo4x = "0.25x"

        public var label: String { rawValue }
        public var next: Self {
            switch self {
            case .hz240: .hz120
            case .hz120: .hz60
            case .hz60: .hz30
            case .hz30: .captured
            case .captured: .slowMo4x
            case .slowMo4x: .hz240
            }
        }

        public func stepSeconds(observedIntervalMS value: Float?) -> Double {
            let ms = value.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 16.67
            switch self {
            case .hz240: return 1 / 240
            case .hz120: return 1 / 120
            case .hz60: return 1 / 60
            case .hz30: return 1 / 30
            case .captured: return Double(min(250, max(1, ms))) / 1_000
            case .slowMo4x: return Double(min(250, max(4, ms))) * 4 / 1_000
            }
        }
    }

    public enum Playback: Sendable, Equatable {
        case paused
        case playing(attempt: AttemptToken, nextDue: Double, cadence: PlaybackCadence)

        public var isPlaying: Bool { self != .paused }
    }

    public enum InspectorTab: String, Sendable, CaseIterable {
        case deltas = "Deltas", semantics = "Semantics", diagnostics = "Diagnostics"
    }

    public enum State: Sendable {
        case empty
        case error(sourceLabel: String?, message: String)
        case loaded(Loaded)
    }

    public enum Event: Sendable {
        case loadBytes([UInt8], sourceLabel: String? = nil)
        case loadRunecap(Runecap, sourceLabel: String? = nil)
        case loadError(String, sourceLabel: String? = nil)
        case seekFrame(Int)
        case stepFrame(Int)
        case jumpFirstSuspicious
        case jumpNextSuspicious(Int)
        case togglePlay(now: Double)
        case pause
        case setCadence(PlaybackCadence, now: Double)
        case cycleCadence(now: Double)
        case timerDue(AttemptToken, now: Double)
        case selectElement(UInt32?)
        case stageClick(point: SIMD2<Float>, stageSize: SIMD2<Float>)
        case cycleOverlap
        case setTab(InspectorTab)
        case selectSemanticDelta(Int)
        case toggleTrails
        case toggleUnchanged
        case clearSelection
    }

    public enum Effect: Sendable, Equatable {
        case redraw
        case wakeAt(Double)
    }

    public static let stagePadPt: Float = 20
    public private(set) var state: State = .empty
    private var sequence = Seq()

    public var loaded: Loaded? {
        if case .loaded(let loaded) = state { return loaded }
        return nil
    }

    public init() {}

    public init(bytes: [UInt8], sourceLabel: String? = nil) {
        dispatch(.loadBytes(bytes, sourceLabel: sourceLabel))
    }

    public init(runecap: Runecap, sourceLabel: String? = nil) {
        dispatch(.loadRunecap(runecap, sourceLabel: sourceLabel))
    }

    @discardableResult
    public mutating func dispatch(_ event: Event) -> Effects<Effect> {
        switch event {
        case .loadBytes(let bytes, let label):
            do {
                let analysis = try CaptureAnalysis(bytes: bytes)
                state = .loaded(Loaded(analysis: analysis, sourceLabel: label))
            } catch {
                state = .error(sourceLabel: label, message: String(describing: error))
            }
        case .loadRunecap(let cap, let label):
            state = .loaded(Loaded(analysis: .init(cap), sourceLabel: label))
        case .loadError(let message, let label):
            state = .error(sourceLabel: label, message: message)
        default:
            guard case .loaded(var loaded) = state else { return .none }
            let effects = loaded.step(event, sequence: &sequence)
            state = .loaded(loaded)
            return effects
        }
        return .one(.redraw)
    }

    public struct Loaded: Sendable {
        public let analysis: CaptureAnalysis
        public let sourceLabel: String?
        public private(set) var frame: Int
        public private(set) var playback: Playback = .paused
        public private(set) var cadence: PlaybackCadence = .hz240
        public private(set) var selectedElement: UInt32?
        public private(set) var overlapCandidates: [UInt32] = []
        public private(set) var overlapIndex = 0
        public private(set) var tab: InspectorTab
        public private(set) var selectedSemanticDelta = 0
        public private(set) var showTrails = true
        public private(set) var showUnchanged = true
        public private(set) var cachedElements: [CaptureAnalysis.ElementState] = []
        public private(set) var cachedDeltas: [CaptureAnalysis.ElementDelta] = []
        public var currentRetainedFrame: Int? { analysis.isRewindDisabled ? nil : frame }

        fileprivate init(analysis: CaptureAnalysis, sourceLabel: String?) {
            self.analysis = analysis
            self.sourceLabel = sourceLabel
            frame = analysis.initialFocus.landingFrame ?? 0
            selectedElement = analysis.initialFocus.target?.reason.jumpElement
            tab = analysis.isRewindDisabled ? .semantics : .deltas
            refreshCache()
        }

        private mutating func refreshCache() {
            if analysis.isRewindDisabled {
                cachedElements = analysis.freezeTimeBoxes()
                cachedDeltas = []
            } else {
                (cachedElements, cachedDeltas) = analysis.frameSnapshot(frame)
            }
        }

        private mutating func clearOverlap() {
            overlapCandidates = []
            overlapIndex = 0
        }

        private mutating func cycleOverlap() {
            overlapIndex = (overlapIndex + 1) % overlapCandidates.count
            selectedElement = overlapCandidates[overlapIndex]
        }

        private mutating func setFrame(_ next: Int) {
            if next != frame {
                frame = next
                refreshCache()
            }
            clearOverlap()
        }

        private func stepSeconds() -> Double {
            cadence.stepSeconds(observedIntervalMS: analysis.frameIntervalMS(frame))
        }

        private mutating func start(_ time: Double, sequence: inout Seq) -> Effects<Effect> {
            guard time.isFinite, analysis.retainedFrameCount > 1 else { return .none }
            let due = time + stepSeconds()
            playback = .playing(attempt: sequence.nextAttempt(), nextDue: due, cadence: cadence)
            return .two(.redraw, .wakeAt(due))
        }

        fileprivate mutating func step(_ event: Event, sequence: inout Seq) -> Effects<Effect> {
            let count = analysis.retainedFrameCount
            switch event {
            case .seekFrame(let target):
                guard count > 0 else { return .none }
                let next = min(count - 1, max(0, target))
                guard next != frame || playback.isPlaying else { return .none }
                playback = .paused
                setFrame(next)
            case .stepFrame(let delta):
                guard count > 0 else { return .none }
                let next = frame + min(count - 1 - frame, max(-frame, delta))
                guard next != frame || playback.isPlaying else { return .none }
                playback = .paused
                if next != frame { setFrame(next) }
            case .jumpFirstSuspicious:
                playback = .paused
                if let landing = analysis.initialFocus.landingFrame { setFrame(landing) }
                else { clearOverlap() }
                if let id = analysis.initialFocus.target?.reason.jumpElement { selectedElement = id }
            case .jumpNextSuspicious(let direction):
                guard count > 0 else { return .none }
                playback = .paused
                guard let next = analysis.nextSuspiciousRetained(from: frame, direction: direction) else {
                    return .none
                }
                setFrame(next)
                if let id = analysis.suspicious(at: next).lazy.compactMap(\.reason.jumpElement).first {
                    selectedElement = id
                }
            case .togglePlay(let now):
                guard count > 1 else { return .none }
                if !playback.isPlaying { return start(now, sequence: &sequence) }
                playback = .paused
            case .pause:
                guard playback.isPlaying else { return .none }
                playback = .paused
            case .setCadence(let next, let now):
                cadence = next
                if playback.isPlaying { return start(now, sequence: &sequence) }
            case .cycleCadence(let now):
                cadence = cadence.next
                if playback.isPlaying { return start(now, sequence: &sequence) }
            case .timerDue(let attempt, let now):
                guard case .playing(let active, let due, _) = playback,
                      active == attempt, now.isFinite, now >= due, count > 1 else { return .none }
                setFrame((frame + 1) % count)
                let next = max(due + stepSeconds(), now + 1 / 480)
                playback = .playing(attempt: active, nextDue: next, cadence: cadence)
                return .two(.redraw, .wakeAt(next))
            case .selectElement(let id):
                guard selectedElement != id else { return .none }
                selectedElement = id
                if let id, let index = overlapCandidates.firstIndex(of: id) { overlapIndex = index }
                else { clearOverlap() }
            case .stageClick(let point, let size):
                let projection = CaptureAnalysis.StageTransform.fit(
                    viewport: analysis.viewportPt, stage: size, pad: CaptureViewer.stagePadPt
                )
                let hits = CaptureAnalysis.hitTestBoxes(cachedElements, point: point, transform: projection)
                if hits.isEmpty {
                    selectedElement = nil
                    clearOverlap()
                } else if hits == overlapCandidates {
                    cycleOverlap()
                } else {
                    overlapCandidates = hits
                    selectedElement = hits[0]
                    overlapIndex = 0
                }
            case .cycleOverlap:
                guard overlapCandidates.count > 1 else { return .none }
                cycleOverlap()
            case .setTab(let next):
                guard next != tab else { return .none }
                tab = next
            case .selectSemanticDelta(let index):
                let n = analysis.runecap.semanticDeltas.count
                let clamped = min(n - 1, max(0, index))
                guard n > 0, selectedSemanticDelta != clamped else { return .none }
                selectedSemanticDelta = clamped
            case .toggleTrails:
                showTrails.toggle()
            case .toggleUnchanged:
                showUnchanged.toggle()
            case .clearSelection:
                guard selectedElement != nil || !overlapCandidates.isEmpty else { return .none }
                selectedElement = nil
                clearOverlap()
            case .loadBytes, .loadRunecap, .loadError:
                return .none
            }
            return .one(.redraw)
        }
    }
}
