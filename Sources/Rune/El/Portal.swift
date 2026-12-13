import Foundation
import RuneMotion

/// Identifies an overlay host in the current window, independent of element keys.
public struct OverlayTarget: ExpressibleByStringLiteral, Hashable, Sendable, CustomStringConvertible {
    public let name: String
    public init(_ name: String) { self.name = name }
    public init(stringLiteral value: String) { self.init(value) }
    public static func owned(_ name: String) -> Self { Self(name) }
    public var description: String { name }
}

/// Dismissal priority for Escape. Higher ranks dismiss first. Painting,
/// pointer hits and the modal stack retain their normal order.
public struct EscapeBand: Hashable, Sendable, CustomStringConvertible {
    public let name: String
    public let rank: Int32
    public init(_ name: String, rank: Int32) { self.name = name; self.rank = rank }

    public static let `default` = Self("default", rank: 0)
    public static let modal = Self("modal", rank: 100)
    public static let popover = Self("popover", rank: 200)
    public static let tooltip = Self("tooltip", rank: 300)
    public var description: String { "\(name)(\(rank))" }
}

internal enum PortalSlot {
    case keyed(duplicate: Int)
    case unkeyed(ordinal: Int)
}

internal struct PortalMeta {
    let target: OverlayTarget
    let ownerPath: String
    let slot: PortalSlot
    var fallback = false
    var ownerHidden = false
    var ownerInert = false
    var ownerSelectionOff = false
    var ownerFreezeWhileSelected = false
    var ownerInSecure = false
    var ownerDirected = false
    var ownerInstantChanges = false
    var ownerInstantEntrances = false
    var ownerFlow: Flow = .ltr
    var ownerTraceNamespace: (className: String, host: String)?
    var ownerMotion: Spring?
    var targetEscapeBand: EscapeBand?

    var prefix: String {
        switch slot {
        case .keyed(duplicate: 0): ownerPath + "/#p"
        case .keyed(let index), .unkeyed(let index): ownerPath + "/#p\(index)"
        }
    }

    func path(_ key: String?) -> String {
        guard let key else { return prefix + "/0" }
        if key.utf8.contains(47) || key.utf8.starts(with: "#!".utf8) {
            return "\(prefix)/@\(pathSegment(key))"
        }
        return "\(prefix)/@\(key)"
    }
}

internal struct ElementPortal<State> {
    var overlayTarget: OverlayTarget?
    var entries: [(target: OverlayTarget, content: El<State>)] = []
    var meta: PortalMeta?
    var escapeBand: EscapeBand?
    var ownsPortal = false
}

extension El {
    internal var portalData: ElementPortal<State> {
        get { _cold?.portalData ?? ElementPortal() }
        set { ensureCold().portalData = newValue }
    }

    internal var portalMeta: PortalMeta? { _cold?.portalData?.meta }
    internal var ownsPortal: Bool { _cold?.portalData?.ownsPortal == true }

    /// Declare a named host in the window. An empty name clears the target.
    public func overlayTarget(_ target: OverlayTarget) -> Self {
        var result = self
        if target.name.isEmpty {
            if result._cold?.portalData?.overlayTarget != nil { result.portalData.overlayTarget = nil }
        } else {
            result.portalData.overlayTarget = target
        }
        return result
    }

    /// Place content in the target host while keeping this element as its
    /// logical owner for visibility, interaction, and accessible relationships.
    public func portal(_ target: OverlayTarget, _ content: El<State>) -> Self {
        var result = self
        MemoScope.current?.sawPortal = true
        result.portalData.entries.append((target, content))
        return result
    }

    public func escapeBand(_ band: EscapeBand) -> Self {
        var result = self
        result.portalData.escapeBand = band
        return result
    }
}

extension Runtime {
    internal var portalRoots: [Int] { layoutObservers.portalRoots }

    internal func portalOwnerIndex(_ index: Int) -> Int? {
        guard flatNodes.indices.contains(index),
              let meta = flatNodes[index].el.portalMeta,
              let owner = nodeByPath[meta.ownerPath], owner != index else { return nil }
        return owner
    }

    internal func enclosingPortalOwnerIndex(_ index: Int) -> Int? {
        guard flatNodes.indices.contains(index) else { return nil }
        var candidate: Int? = index
        while let current = candidate {
            if let owner = portalOwnerIndex(current) {
                var cur = owner
                while cur > index, let parent = flatNodes[cur].parentIndex, parent < cur { cur = parent }
                if cur != index { return owner }
            }
            candidate = flatNodes[current].parentIndex
        }
        return nil
    }
}
