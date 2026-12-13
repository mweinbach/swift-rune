import RuneMotion

/// Scroll metrics in logical points. Runtime and caller-owned ranges retain double precision.
public struct AccessibilityScrollRange: Hashable, Sendable {
    public let offset: Double
    public let min: Double
    public let max: Double
}

public extension AccessibilityAction {
    /// AccessKit calls the platform's primary press action a click.
    static var click: Self { .press }
}

internal struct AccessibilityProxy: Equatable, Sendable {
    var clip = false
    var scrollY: AccessibilityScrollRange?
    var selected: Bool?
    var actions: Actions?
    var omitBounds = false
    var focused = false
    var modal = false

    var viewport: Bool { clip || scrollY != nil }

    struct Actions: OptionSet, Sendable {
        let rawValue: UInt8
        static let press = Self(rawValue: 1)
        static let focus = Self(rawValue: 2)

        func permits(_ action: AccessibilityAction) -> Bool {
            switch action {
            case .press: return contains(.press)
            case .focus: return contains(.focus)
            default: return false
            }
        }

        var advertised: [AccessibilityAction] {
            [.press, .focus].filter(permits)
        }
    }
}

public extension El {
    private consuming func changingProxy(_ update: (inout AccessibilityProxy) -> Void) -> Self {
        let cold = ensureCold()
        var proxy = cold.a11yProxy ?? AccessibilityProxy()
        update(&proxy)
        cold.a11yProxy = proxy == AccessibilityProxy() ? nil : proxy
        return self
    }

    /// Clip descendant accessibility bounds to the presented box. Offscreen nodes
    /// retain their identity and actions. Painting and hit testing are unaffected.
    consuming func a11yClip() -> Self {
        changingProxy { $0.clip = true }
    }

    /// Report a passive vertical range. Native scrollers report their own metrics.
    /// Invalid values clear a previous range without allocating on a fresh element.
    consuming func a11yScrollY(_ offset: Double, min: Double, max: Double) -> Self {
        guard offset.isFinite, min.isFinite, max.isFinite, min <= max else {
            guard _cold?.a11yProxy?.scrollY != nil else { return self }
            return changingProxy { $0.scrollY = nil }
        }
        return changingProxy { $0.scrollY = .init(offset: offset, min: min, max: max) }
    }

    /// Report selection on a selectable item or button independently of the focus group.
    consuming func a11ySelected(_ selected: Bool) -> Self {
        changingProxy { $0.selected = selected }
    }

    /// Replace default accessibility actions. Only click and focus are supported.
    /// These route to an enclosing `onA11yAction`. Named custom actions remain available.
    consuming func a11yActions(_ actions: [AccessibilityAction]) -> Self {
        var bits: AccessibilityProxy.Actions = []
        if actions.contains(.press) { bits.insert(.press) }
        if actions.contains(.focus) { bits.insert(.focus) }
        return changingProxy { $0.actions = bits }
    }

    /// Omit just this node's accessible bounds. Children retain theirs.
    consuming func a11yOmitBounds() -> Self {
        changingProxy { $0.omitBounds = true }
    }

    /// The first reachable marked node receives assistive focus. Keyboard focus stays put.
    consuming func a11yFocused() -> Self {
        changingProxy { $0.focused = true }
    }

    /// Mark a caller-owned modal. Use `modalTrap` to have Rune manage input capture.
    consuming func a11yModal() -> Self {
        changingProxy { $0.modal = true }
    }
}

extension El {
    /// Selection actions compare against the announced state. The active
    /// option for keyboard navigation need not be selected in a multiselect.
    var currentAccessibilitySelection: Bool {
        let active = itemSelected || isFocusSelected
        switch role {
        case .radio: return a11yChecked.map { $0 == .trueState } ?? active
        case .menuItemRadio: return a11yChecked == .trueState
        case .option, .tab, .gridCell, .row, .treeItem, .listItem, .button:
            if let selected = _cold?.a11yProxy?.selected { return selected }
            if let checked = a11yChecked, AccessibilityRoleRules.checkedAsSelected(role) {
                return checked == .trueState
            }
            return active
        default: return active
        }
    }
}

extension AccessibilityNode {
    /// The visible bounds for assistive technologies, including a visible zero-width rule.
    /// `frame` is zero for an omitted box to support adapters that require a rectangle.
    public var bounds: MotionRect? { proxyFlags.contains(.omitted) ? nil : frame }

    /// Exact vertical metrics. `scrollY` and `scrollYMax` are the original Float projections.
    public var verticalScroll: AccessibilityScrollRange? {
        if let proxyScroll { return proxyScroll }
        if let y = viewportScroll?.y, scrollY == Float(y.offset), (scrollYMax ?? 0) == Float(y.max) { return y }
        return scrollY.map { .init(offset: Double($0), min: 0, max: Double(scrollYMax ?? 0)) }
    }

    /// Only a viewport with horizontal travel publishes an X range.
    public var horizontalScroll: AccessibilityScrollRange? {
        guard let x = viewportScroll?.x, let scrollX else { return nil }
        if Float(x.offset) == scrollX { return x }
        return .init(offset: Double(scrollX), min: 0, max: x.max)
    }

    public var scrollYMin: Float? { verticalScroll.map { Float($0.min) } }

    /// Keyboard eligibility remains available separately from the focus action.
    var acceptsAccessibilityFocus: Bool {
        proxyFlags.contains(.explicitActions) ? actions.contains(.focus) : isFocusable
    }

    /// A missing box is not an empty clip rect. The proxy walk has already applied
    /// the viewport to each child, including when this box is intentionally omitted.
    var clipsNativeChildren: Bool { clipsChildren && bounds != nil }

    struct ProxyFlags: OptionSet, Sendable {
        let rawValue: UInt8
        static let clip = Self(rawValue: 1)
        static let omit = Self(rawValue: 2)
        static let focus = Self(rawValue: 4)
        static let geometryInSubtree = Self(rawValue: 8)
        static let focusInSubtree = Self(rawValue: 16)
        static let omitted = Self(rawValue: 32)
        static let explicitActions = Self(rawValue: 64)
        static let rightToLeft = Self(rawValue: 128)
    }

    /// A retained template always contains the original, unclipped frame and keyboard
    /// focus. Propagate two bits so ordinary trees avoid a second geometry walk.
    mutating func refreshProxyChildren() {
        proxyFlags.subtract([.geometryInSubtree, .focusInSubtree])
        if !proxyFlags.isDisjoint(with: [.clip, .omit]) { proxyFlags.insert(.geometryInSubtree) }
        if proxyFlags.contains(.focus) { proxyFlags.insert(.focusInSubtree) }
        for child in children {
            proxyFlags.formUnion(child.proxyFlags.intersection([.geometryInSubtree, .focusInSubtree]))
        }
    }

    mutating func applyProxy(_ proxy: AccessibilityProxy, allowed: Bool, delegated: Bool, scrolls: Bool, checked: A11yChecked? = nil) {
        if proxy.clip {
            clipsChildren = true
            proxyFlags.formUnion([.clip, .geometryInSubtree])
        }
        if proxy.omitBounds { proxyFlags.formUnion([.omit, .geometryInSubtree]) }
        if proxy.focused && allowed { proxyFlags.formUnion([.focus, .focusInSubtree]) }
        if proxy.modal { isModal = true }
        if let range = proxy.scrollY, !scrolls {
            proxyScroll = range
            scrollY = Float(range.offset)
            scrollYMax = Float(range.max)
        }
        if let selected = proxy.selected, checked == nil || !AccessibilityRoleRules.checkedAsSelected(role),
           [.button, .tab, .option, .treeItem, .row, .listItem, .gridCell].contains(role) {
            selectedState = selected
            isSelected = selected
        }
        if let bits = proxy.actions {
            proxyFlags.insert(.explicitActions)
            actions = allowed && !isDisabled && delegated ? bits.advertised : []
            extraActions = customActions.isEmpty ? [] : ["custom-action"]
        }
        if proxy.focused || proxy.actions?.isEmpty == false { keepsControlContent = true }
    }

    /// Resolve ordering after semantic pruning and control-name deduplication.
    func resolvingProxies() -> Self {
        let redirects = proxyFlags.contains(.focusInSubtree)
        guard redirects || proxyFlags.contains(.geometryInSubtree) else { return self }
        var result = self
        var assigned = false
        result.resolveProxy(clip: nil, redirect: redirects, assigned: &assigned)
        return result
    }

    private mutating func resolveProxy(clip: MotionRect?, redirect: Bool, assigned: inout Bool) {
        if redirect {
            isFocused = !assigned && proxyFlags.contains(.focus)
            if isFocused { assigned = true }
        }
        let original = frame
        let intersection = clip.map {
            MotionRect(left: max(original.left, $0.left), top: max(original.top, $0.top),
                       right: min(original.right, $0.right), bottom: min(original.bottom, $0.bottom))
        }
        // Keep inverted edges across nested disjoint viewports, including zero-sized children.
        let childClip = proxyFlags.contains(.clip) ? intersection ?? original : clip
        if proxyFlags.contains(.omit) {
            omitProxyBounds()
        } else if let clipped = intersection, let clip {
            let nonempty = clipped.left < clipped.right && clipped.top < clipped.bottom
            let inside = original.left >= clip.left && original.top >= clip.top
                && original.left < clip.right && original.top < clip.bottom
            if nonempty || (clipped == original && inside) {
                frame = clipped
                let shift = proxyFlags.contains(.rightToLeft)
                    ? clipped.right - original.right : original.left - clipped.left
                if shift != 0, let positions = characterPositions {
                    characterPositions = positions.map { $0 + shift }
                }
            } else {
                omitProxyBounds()
            }
        }
        for index in children.indices {
            if redirect || childClip != nil || children[index].proxyFlags.contains(.geometryInSubtree) {
                children[index].resolveProxy(clip: childClip, redirect: redirect, assigned: &assigned)
            }
        }
    }

    private mutating func omitProxyBounds() {
        proxyFlags.insert(.omitted)
        frame = .zero
    }
}

extension Runtime {
    /// Revalidate visibility at delivery time. Proxy actions on a flattened group,
    /// a hidden descendant or the private contents of a password field must expire.
    func a11yProxyReachable(_ target: Int) -> Bool {
        var walk: Int? = target
        while let i = walk {
            let node = flatNodes[i]
            let el = node.el
            guard !el.isA11yHidden, el.opacity > 0.01, !el.layout.displayNone,
                  node.key != "__v_top_spacer", node.key != "__v_bot_spacer" else { return false }
            if i != target && el.isSecure { return false }
            walk = node.parentIndex
        }
        let el = flatNodes[target].el
        let takesFocus = nodeTakesFocus(el)
        return AccessibilityRoleRules.projectedRole(for: el, takesFocus: takesFocus,
            keyboardTarget: takesFocus && (el.role != .presentation || el.explicitlyFocusable)) != nil
    }
}
