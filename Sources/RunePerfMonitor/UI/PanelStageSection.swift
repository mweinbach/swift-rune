import Foundation
import Rune

private struct PanelTopSystem: Hashable {
    let name: String
    let hundredths: UInt32
    let active: Bool

    init(_ system: (name: String, us: UInt32)) {
        name = system.name
        hundredths = quantizeHundredthMs(Double(system.us) / 1_000)
        active = system.us > 0
    }

    var span: (name: String, us: UInt32) { (name, UInt32(clamping: UInt64(hundredths) * 10)) }
}

extension PanelView {
    private func stageHeader(_ prefix: String, _ data: WaterfallData, inner: Float, reserve: Float) -> Element {
        let room = inner - reserve - (reserve > 0 ? 80 : 76)
        var readout: Element?
        if data.hasData && room >= 96 {
            var row = row().gap(5).itemsBaseline().shrink(0)
                .child(ltr("\(format1(data.totalMs)) ms", PanelType.headerValue, theme.textChrome))
            if room >= 138 {
                let over = data.budgetPct > 100
                row = row.child(ltr("· \(data.budgetPct)%", over ? PanelType.headerNoteMed : PanelType.headerNote,
                                    over ? theme.vermilion : theme.textFaint))
            }
            readout = row
        }
        let left = headerLeft("\(prefix)-shdr-l", title: room >= 44 ? "Stages" : nil, readout: readout)
            .grow().help(formatWaterfallTooltip(data)).helpDelay(0).helpSide(.top)
        let right = row().gap(2).itemsCenter().shrink(0)
            .child(ghost("\(prefix)-avg", "Avg", accessibility: "Average stage durations",
                         help: "Average stage breakdown\nRolling mean over recent frames",
                         active: stageMode == .avg, action: .setStageMode(.avg)))
            .child(ghost("\(prefix)-spike", "Spike", accessibility: "Spike stage durations",
                         help: "Spike stage breakdown\nWorst captured frame in window",
                         active: stageMode == .spike, action: .setStageMode(.spike)))
        return sectionHeader("\(prefix)-shdr", left: left, controls: right, reserve: reserve)
    }

    private func stageCaches(_ prefix: String) -> Element {
        let caches = window.caches
        func entry(_ key: String, _ name: String, _ counts: CacheCounts, _ help: String) -> Element {
            let (value, cold) = formatCacheWhole(counts)
            return metricPair("\(prefix)-\(key)", name, value, cold ? theme.amber : theme.textChrome)
                .help(formatCacheTooltip(help, counts: counts)).helpDelay(0).helpSide(.top)
        }
        return row().key("\(prefix)-caches").wFull().h(24).px(12).itemsCenter().justifyBetween()
            .gap(6).shrink(0).clipSoft(0)
            .child(entry("cm", "Memo", caches.memo, "View memo cache"))
            .child(entry("cp", "Paint", caches.paint, "PaintKeep cache"))
            .child(entry("ca", "App", caches.app, "App cache"))
    }

    func stageSection(_ prefix: String, width: Float, bodyHeight: Float, reserve: Float, maxSpans: Int) -> Element {
        let raw = resolveWaterfall(window, mode: stageMode, budgetMs: pace.vsyncMs)
        let q = QuantizedWaterfall(raw)
        let data = WaterfallData(display: q)
        let width = quantizedWidth(width), reserve = quantizedWidth(reserve)
        let inner = max(140, width - 24), track = max(40, inner - 98)
        let shapes = observer.stageShapes(layout)
        if raw.hasData {
            shapes.sync(raw: raw, quantized: q, display: data, trackWidth: track, theme: theme)
        }
        let spans = quantizeTopSpans(attribution.spans)
        let top = hostSpansTopSystem.map(PanelTopSystem.init)
        let c = window.caches
        let caches = panelVersion(PanelCacheKey(c.memo), PanelCacheKey(c.paint), PanelCacheKey(c.app), theme)
        let bodyVersion = panelVersion(q, stageMode, ObjectIdentifier(observer), track, maxSpans, spans, top, theme)
        let version = panelVersion(layout, width, reserve, quantizeHalfPx(bodyHeight), actionSinkID, bodyVersion, caches)
        return memoWithHash("\(prefix)-stages", version) {
            #if DEBUG
            shapes.didBuild()
            #endif
            let body: Element = memoWithHash("\(prefix)-sbody", bodyVersion) {
                let waterfall = waterfallBody(prefix, data: data, quantized: q, track: track, spans: spans,
                                              top: top, maxSpans: maxSpans)
                return col().key("\(prefix)-sbody").wFull().grow().minH(0).px(12).pt(1.5).pb(1).child(waterfall)
            }
            let footer = memoWithHash("\(prefix)-caches", caches) { stageCaches(prefix) }
            return col().key("\(prefix)-stages").wFull().hFull().pt(3)
                .child(stageHeader(prefix, data, inner: inner, reserve: reserve)).child(body)
                .child(hRule("\(prefix)-cr")).child(footer)
        }
    }

    private func waterfallAxis(_ prefix: String, data: WaterfallData, width: Float) -> Element {
        let left = min(max(10, width - 40), max(10, data.budgetLabelFrac * width - 20))
        let label = row().key("\(prefix)-wf-budget-lbl").pin(top: 0, left: left).w(40).h(10.5).center()
            .child(ltr("\(format1(data.budgetMs)) ms", PanelType.axis, theme.textMuted))
        let track = el().grow().minW(0).h(10.5)
            .child(el().pin(top: 0, left: 0).child(ltr("0", PanelType.axis, theme.textFaint))).child(label)
        return row().key("\(prefix)-wf-axis").wFull().h(10.5).gap(6).itemsCenter().shrink(0)
            .child(el().size(48, 1).shrink(0)).child(track).child(el().size(38, 1).shrink(0))
    }

    private func waterfallBody(_ prefix: String, data: WaterfallData, quantized q: QuantizedWaterfall, track: Float,
                               spans: [PerfSpanEntry], top: PanelTopSystem?, maxSpans: Int) -> Element {
        // Always reserve seven rows, including unattributed time. A blank
        // sample or a new host span must never re-center the numeric rows.
        let upper: Element
        if data.hasData {
            let axis = waterfallAxis(prefix, data: data, width: track)
            var rows = col().key("\(prefix)-wf-rows").wFull().h(76).gap(1).shrink(0)
            for i in 0..<(q.hasUnattributed ? 7 : 6) {
                rows = rows.child(waterfallRow(prefix, data: data, index: i, active: q.isActive(i)))
            }
            let line: Element = observer.stageShapes(layout).hairline(prefix, bottom: q.hasUnattributed ? -1 : 10)
            upper = col().wFull().h(87.5).gap(1).shrink(0).child(axis).child(rows.child(line))
        } else {
            let hint = stageMode == .spike ? "No spike breakdown yet" : "Waiting for stage samples"
            upper = col().key("\(prefix)-wf-empty").wFull().h(87.5).shrink(0).center()
                .child(ltr(hint, PanelType.micro, theme.textFaint))
        }
        let wrap = col().key("\(prefix)-wf-wrap").wFull().gap(1).shrink(0).child(upper)
        guard maxSpans > 0 else { return wrap }
        var column = col().key("\(prefix)-hspans").wFull().h(reservedBlameHeight(maxSpans))
            .pt(0.5).gap(1).shrink(0).clipSoft(0).instantChanges()
        if data.hasData && !spans.isEmpty {
            let help = formatHostSpansTooltip(spans, topSystem: top?.span)
            for (index, entry) in spans.prefix(maxSpans).enumerated() {
                let hot = data.isSpanHot(stage: entry.stage, durationMs: entry.durationMs)
                let name = formatTopSpanLabel(entry.name, index: index, topSystem: top?.span)
                column = column.child(hostSpanRow("\(prefix)-hsp-\(index)", name: name, ms: entry.durationMs,
                                                  hot: hot, bold: hot, help: help))
            }
        } else if data.hasData, let top, top.active,
                  let line = topSystemLine(top.name, ms: Double(top.hundredths) / 100) {
            let ms = Double(top.hundredths) / 100
            let hot = data.isSpanHot(stage: "runtime", durationMs: ms)
            let name = top.name.trimmingCharacters(in: .whitespacesAndNewlines)
            column = column.child(hostSpanRow("\(prefix)-hsp-0", name: name, ms: ms, hot: hot, bold: false,
                                              help: "Top host system\n" + line))
        } else {
            column = column.child(hostSpanRow("\(prefix)-hsp-empty", name: "—", ms: nil, hot: false, bold: false,
                                              help: "Host span blame\nNo host spans recorded for this frame"))
        }
        return wrap.child(column)
    }
}
