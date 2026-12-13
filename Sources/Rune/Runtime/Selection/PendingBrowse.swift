/// A virtual document may mount a non-selectable separator, change row
/// order, or disappear while a key is being handled. Keep its target by
/// identity and bound both remounts and scans through empty rows.
struct PendingBrowse {
    static let maximumHops = 8

    enum Landing: Equatable {
        case start, end, wordForward, wordBackward
        case top(Float), bottom(Float)
        case page(x: Float, y: Double, down: Bool)
        case exact(Int)
    }

    struct Target: Equatable {
        var focused: Bool
        var host: String
        var list: String
        var row: Int
        var key: String
        var relative: String?
        var landing: Landing
        var extend: Bool
        var x: Float?
        var direction: Int
    }

    enum Event {
        case request(Target)
        case check(host: Bool, index: Int?, mounted: Bool, selectable: Bool, next: (Int, String)?)
        case cancel
    }

    enum Effect: Equatable {
        case mount(Target)
        case land(Target)
    }

    /// Keep the idle state, which every Runtime carries, at one word.
    private final class Seeking {
        let target: Target
        let hops: Int

        init(_ target: Target, hops: Int) {
            self.target = target
            self.hops = hops
        }
    }

    private var seeking: Seeking?
    var target: Target? { seeking?.target }
    var isSeeking: Bool { seeking != nil }

    @discardableResult
    mutating func step(_ event: Event) -> Effect? {
        switch event {
        case .cancel:
            seeking = nil
            return nil
        case .request(let request):
            seeking = Seeking(request, hops: 0)
            return .mount(request)
        case .check(let valid, let index, let mounted, let selectable, let next):
            guard let request = seeking, valid, let index else {
                seeking = nil
                return nil
            }
            var current = request.target
            current.row = index
            if mounted && selectable {
                seeking = nil
                return .land(current)
            }
            guard request.hops < Self.maximumHops else {
                seeking = nil
                return nil
            }
            if mounted {
                guard let (row, key) = next else {
                    seeking = nil
                    return nil
                }
                current.row = row
                current.key = key
            }
            seeking = Seeking(current, hops: request.hops + 1)
            return .mount(current)
        }
    }
}
