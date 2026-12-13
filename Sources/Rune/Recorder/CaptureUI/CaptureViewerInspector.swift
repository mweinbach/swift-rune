import Foundation

extension CaptureViewerUI {
    func inspector() -> El<Host> {
        let tabs: El<Host> = row().key("runecap-inspector-tabs").h(40).px(12).gap(6).itemsCenter()
            .child(button("tab-deltas", "Deltas", active: loaded.tab == .deltas, .setTab(.deltas)))
            .child(button("tab-semantics", "Semantics", active: loaded.tab == .semantics, .setTab(.semantics)))
            .child(button("tab-diag", "Diagnostics", active: loaded.tab == .diagnostics, .setTab(.diagnostics)))
        let content: El<Host>
        switch loaded.tab {
        case .deltas: content = deltas()
        case .semantics: content = semantics()
        case .diagnostics: content = diagnostics()
        }
        return col().key("runecap-inspector").w(340).shrink(0).minH(0).bg(ui.card).border(0.5, ui.separator)
            .child(tabs).child(content.grow().minH(0).wFull().scrollY().p(12).gap(7))
    }

    private func card(_ key: String, _ children: [El<Host>]) -> El<Host> {
        col().key("runecap-" + key).wFull().gap(5).p(10).rounded(7).border(0.5, ui.separator).bg(ui.bg)
            .children(children)
    }

    private func heading(_ title: String) -> El<Host> {
        label(title, ui.textSecondary, size: 11).bold().py(3)
    }

    private func item(_ name: String, _ value: String) -> El<Host> {
        row().wFull().itemsCenter().gap(8).child(label(name, ui.textSecondary, size: 11))
            .child(caption(value, ui.text).minW(0).shrink(1))
    }

    private func geometry(_ shot: Runecap.Quantized) -> String {
        let r = shot.rectPt
        return String(format: "(%.1f, %.1f) %.1f × %.1f  α %.2f", r.x, r.y, r.z, r.w, shot.alpha)
    }

    private func flags(_ flags: Runecap.SemanticFlags) -> String {
        typealias Bits = Runecap.SemanticFlags.Bits
        let fields: [(Bits, String)] = [
            (.focusable, "focusable"), (.focused, "focused"), (.focusVisible, "focus visible"),
            (.inert, "inert"), (.exiting, "exiting"), (.moving, "moving"), (.clips, "clips"),
            (.scrolling, "scrolling"), (.itemSelected, "selected"), (.busy, "busy"), (.secure, "secure"),
            (.scrollX, "scroll X"), (.scrollY, "scroll Y"), (.materialFallback, "fallback"),
            (.hasBlur, "blur"), (.hasBackdropBlur, "backdrop blur")
        ]
        var names = fields.compactMap { flags.bits.contains($0.0) ? $0.1 : nil }
        if let expanded = flags.expanded { names.append(expanded ? "expanded" : "collapsed") }
        if let level = flags.level { names.append("level \(level)") }
        return names.isEmpty ? "—" : names.joined(separator: ", ")
    }

    private func selectedCard(_ id: UInt32) -> El<Host> {
        let name = analysis.elementName(id) ?? "<anonymous>"
        var rows: [El<Host>] = [caption("#\(id)  \(name)", T.selected).bold()]
        if let delta = loaded.cachedDeltas.first(where: { $0.id == id }) {
            if let before = delta.before { rows.append(item("Before", geometry(before))) }
            if let after = delta.after { rows.append(item("Now", geometry(after))) }
            rows.append(caption(delta.deltaSummary, T.color(delta)))
        } else if let current = loaded.cachedElements.first(where: { $0.id == id }) {
            rows.append(item("Now", geometry(current.shot)))
        } else {
            rows.append(label("Absent from this frame", ui.textSecondary))
        }
        if let node = analysis.semanticNode(id) {
            let parent = node.parent.map { "#\($0)" } ?? "root"
            rows.append(item("Freeze-time role", "\(node.role)  ·  \(parent)"))
            rows.append(item("Flags", flags(node.flags)))
        }
        return card("selected-card", rows)
    }

    private func deltas() -> El<Host> {
        var rows: [El<Host>] = []
        if let id = loaded.selectedElement { rows.append(selectedCard(id)) }
        let changes = loaded.cachedDeltas
        rows.append(heading("Geometry changes  ·  \(changes.count)"))
        if changes.isEmpty {
            rows.append(card("no-deltas-card", [label(analysis.isRewindDisabled
                ? "No timeline was retained." : "No changes in this frame.", ui.textSecondary)]))
        }
        for delta in changes.prefix(160) {
            let active = delta.id == loaded.selectedElement
            let accent = T.color(delta)
            let kind = delta.jump ? "jump" : delta.kind.rawValue
            let first: El<Host> = row().wFull().itemsCenter().gap(5)
                .child(caption(delta.displayName, active ? T.selected : ui.text).minW(0).grow())
                .child(pill(kind, accent))
            let content: El<Host> = col().key("runecap-delta-row-\(delta.id)").wFull().p(7).gap(3).rounded(5)
                .bg(active ? T.selected.alpha(0.12) : ui.bg).child(first)
                .child(caption(delta.deltaSummary, accent))
            rows.append(click(content, event: .selectElement(delta.id)))
        }
        if changes.count > 160 { rows.append(caption("\(changes.count - 160) more deltas")) }
        return col().key("runecap-deltas-scroll").children(rows)
    }

    private func semantics() -> El<Host> {
        let snapshot = cap.semantic
        var rows: [El<Host>] = [
            heading("Freeze-time semantics  ·  revision \(snapshot.revision)"),
            label("These nodes describe the saved revision. Earlier frames contain geometry only.", ui.textSecondary)
                .key("runecap-sem-note").wrapText()
        ]
        if let id = loaded.selectedElement { rows.append(selectedCard(id)) }
        if !cap.semanticDeltas.isEmpty {
            rows.append(heading("Revision changes  ·  \(cap.semanticDeltas.count)"))
            var selector: El<Host> = row().gap(4).wFull().clip()
            let start = max(0, min(loaded.selectedSemanticDelta - 2, cap.semanticDeltas.count - 6))
            for index in start..<min(start + 6, cap.semanticDeltas.count) {
                selector = selector.child(button("semdelta-btn-\(index)", "\(index + 1)",
                    active: index == loaded.selectedSemanticDelta, .selectSemanticDelta(index)))
            }
            rows.append(selector)
            rows.append(semanticDelta(cap.semanticDeltas[loaded.selectedSemanticDelta]))
        }
        rows.append(heading("Nodes  ·  \(snapshot.nodes.count)"))
        for node in snapshot.nodes.prefix(160) {
            let selected = loaded.selectedElement == node.id
            let name = node.staticName ?? "<anonymous>"
            let content: El<Host> = col().key("runecap-sem-node-\(node.id)").p(7).gap(3).wFull().rounded(5)
                .bg(selected ? T.selected.alpha(0.12) : ui.bg)
                .child(caption("#\(node.id)  \(name)  ·  \(node.role)", selected ? T.selected : ui.text))
                .child(caption(geometry(node.geometry)))
                .child(caption(flags(node.flags)))
            rows.append(click(content, event: .selectElement(node.id)))
        }
        if snapshot.nodes.count > 160 { rows.append(caption("\(snapshot.nodes.count - 160) more nodes")) }
        return col().key("runecap-sem-scroll").children(rows)
    }

    private func semanticDelta(_ delta: Runecap.SemanticDelta) -> El<Host> {
        let counts = "+\(delta.added.count)   ~\(delta.updated.count)   −\(delta.removed.count)"
        var rows: [El<Host>] = [item("Revision \(delta.baseRevision) → \(delta.revision)", counts)]
        for node in delta.added.prefix(16) {
            let row = caption("+ #\(node.id)  \(node.staticName ?? node.role)", T.appeared)
                .key("runecap-sd-add-\(node.id)")
            rows.append(click(row, event: .selectElement(node.id)))
        }
        for change in delta.updated.prefix(24) {
            let id = change.node.id
            let fields = change.changedFields.joined(separator: ", ")
            let row = caption("~ #\(id)  \(fields)", T.moved).key("runecap-sd-upd-\(id)")
            rows.append(click(row, event: .selectElement(id)))
        }
        for id in delta.removed.prefix(16) { rows.append(caption("− #\(id)", T.disappeared)) }
        return card("semdelta-card", rows)
    }

    private func diagnostics() -> El<Host> {
        let summary = analysis.summary
        let omissions = cap.privacy.omitted
        func ms(_ n: Float?) -> String { n.map { String(format: "%.2f ms", $0) } ?? "—" }
        var timing: [El<Host>] = [
            item("Active dt median / max", "\(ms(summary.medianIntervalMS)) / \(ms(summary.maxIntervalMS))"),
            item("Idle gaps", "\(summary.idleGapCount)"),
            item("Jump frames", "\(summary.jumpFrameCount)"),
            item("Retained / dropped", "\(summary.retainedFrames) / \(summary.droppedFrames)"),
            item("Revision", "\(summary.semanticRevision)"),
            item("Checkpoints", "\(analysis.checkpointCount)  ·  \(analysis.checkpointBytes) bytes")
        ]
        if let surface = cap.surfaceCounts {
            timing.append(item("Redraw / present / skip", "\(surface.redraws) / \(surface.presents) / \(surface.skipped)"))
        }
        var privacy: [El<Host>] = [
            item("Privacy mode", cap.privacy.mode),
            item("Excluded keys / IME", "\(omissions.keyEvents) / \(omissions.imeTextEvents)"),
            item("Secure nodes / events", "\(omissions.secureNodes) / \(omissions.secureEvents)"),
            item("Unmarked keys", "\(omissions.unmarkedKeys)"),
            item("External payloads", "\(omissions.externalPayloads)"),
            item("Bytes used / limit", "\(cap.truncation.encodedBytes) / \(cap.truncation.byteBudget)")
        ]
        if cap.truncation.truncated {
            privacy.append(caption(cap.truncation.reasons.map(\.rawValue).joined(separator: ", "), T.moved).wrapText())
        }
        if !cap.unsupportedFeatures.isEmpty {
            let names = cap.unsupportedFeatures.map { "\($0.feature) ×\($0.count)" }.joined(separator: ", ")
            privacy.append(caption(names, T.moved).wrapText())
        }
        var rows: [El<Host>] = [
            heading("Performance"), card("diag-perf", timing),
            heading("Coverage and omissions"), card("diag-omissions", privacy),
            heading("Suspicious frames  ·  \(analysis.suspiciousFrames.count)")
        ]
        for (index, issue) in analysis.suspiciousFrames.prefix(32).enumerated() {
            let title = "#\(issue.observedFrame)  ·  \(issue.reason.shortLabel)"
            var row: El<Host> = col().key("runecap-susp-row-\(index)").p(7).rounded(5).wFull().bg(ui.bg)
                .child(caption(title, issue.retainedFrame == nil ? ui.textSecondary : T.jump))
            if let frame = issue.retainedFrame { row = click(row, event: .seekFrame(frame)) }
            else { row = row.child(caption("Outside retained geometry")) }
            rows.append(row)
        }
        return col().key("runecap-diag-scroll").children(rows)
    }
}
