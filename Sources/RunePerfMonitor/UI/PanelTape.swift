import Rune

// Hash canonical numeric labels and the data a graphic actually reads. Live
// frame plots are keyed by observer identity, so painting a new bar can reuse
// the memoized tree without scheduling another poll.
func panelVersion<each Part: Hashable>(_ parts: repeat each Part) -> UInt64 {
    var hash = Hasher()
    repeat hash.combine(each parts)
    return UInt64(truncatingIfNeeded: hash.finalize())
}

extension PanelView {
    var primary: PrimaryMemory? { snapshot.process.latest.map { primaryMemory($0, isWindows: panelIsWindows) } }

    var plotVersion: UInt64 {
        panelVersion(ObjectIdentifier(observer), liveBars, liveBars ? 0 : pubRev,
                     liveBars ? 0 : window.revision, window.resolvedCeilMs, theme)
    }

    var sparkVersion: UInt64 {
        let process = snapshot.process, last = process.latest
        var series = Hasher()
        if !liveBars {
            for sample in process.samples {
                series.combine(sample.atMs.isFinite ? sample.atMs : .infinity)
                series.combine(sample.footprintBytes)
                series.combine(sample.footprintPeakBytes)
                series.combine(sample.residentBytes)
                series.combine(sample.residentPeakBytes)
                series.combine(sample.anonymousResidentBytes)
                series.combine(sample.heapLiveBytes)
            }
        }
        let values = panelVersion(last?.atMs, last?.footprintBytes, last?.footprintPeakBytes, last?.residentBytes,
                                  last?.residentPeakBytes, last?.anonymousResidentBytes, last?.heapLiveBytes)
        return panelVersion(values, process.revision, process.status, process.samples.count, series.finalize(),
                            process.lastRestReclaimAtMs, (process.slopeMbPerSec ?? 0) >= 0.25, theme)
    }

    func card(_ key: String) -> Element {
        el().key(key).role(.region).label(title).bg(theme.bgBase).border(0.5, theme.borderBase)
            .rounded(cardCornerRadius).clipRounded(cardCornerRadius).shrink(0)
    }

    private func tapeQuantiles(showInput: Bool) -> Element {
        let l = window.latency
        let p50 = formatBinShort(l.p50, budgetMs: pace.vsyncMs)
        let p95 = formatBinShort(l.p95, budgetMs: pace.vsyncMs)
        let p99 = formatBinShort(l.p99, budgetMs: pace.vsyncMs)
        let p995 = formatBinShort(l.p995, budgetMs: pace.vsyncMs)
        let input = [window.inputToFrameP95Ms, window.latestInputMs].compactMap { $0 }.first(where: \.isFinite)
        let help = quantilesTooltip(p50, p95, p99, p995, maxMs: l.maxMs, input: input)
        var items = row().key("bt-quantiles").gap(8).itemsCenter().shrink(0).help(help).helpDelay(0).helpSide(.top)
            .child(metricPair("bt-p50", "p50", p50, theme.textChrome))
            .child(metricPair("bt-p95", "p95", p95, theme.textChrome))
            .child(metricPair("bt-p995", "p99.5", p995, theme.textChrome))
        if showInput, let input { items = items.child(metricPair("bt-in", "In", "\(format1(input)) ms", theme.textMuted)) }
        return items
    }

    private func tapeStages(_ width: Float) -> Element {
        let wf = resolveWaterfall(window, mode: stageMode, budgetMs: pace.vsyncMs)
        var summary = wf.hasData ? "\(format1(wf.totalMs)) ms" : "—"
        var ink = wf.hasData ? theme.textChrome : theme.textFaint
        if let name = wf.tapeCulpritTag(compact: width < 780) {
            summary += " · \(name)"
            ink = theme.vermilion
        }
        let stage = row().key("bt-stg").itemsCenter().shrink(0)
            .help(formatWaterfallTooltip(wf)).helpDelay(0).helpSide(.top)
            .child(ltr(summary, PanelType.metaMed, ink))
        var items = row().key("bt-stages").gap(8).itemsCenter().shrink(0).child(stage)
        if width >= 900, let span = rankedSpans(attribution.spans, limit: 1).first {
            let hot = wf.isSpanHot(stage: span.stage, durationMs: span.durationMs)
            let name = formatTopSpanLabel(span.name, index: 0, topSystem: hostSpansTopSystem)
            let help = formatHostSpansTooltip(attribution.spans, topSystem: hostSpansTopSystem)
            let item = row().key("bt-span").gap(4).itemsBaseline().maxW(160).shrink()
                .help(help).helpDelay(0).helpSide(.top)
                .child(ltr("↳", PanelType.meta, hot ? theme.vermilion : theme.textFaint))
                .child(truncateLTR(name, hot ? PanelType.metaMed : PanelType.meta, hot ? theme.textChrome : theme.textMuted))
                .child(ltr(format2(span.durationMs), PanelType.metaMed, hot ? theme.vermilion : theme.textMuted))
            items = items.child(item)
        }
        if width >= 1240 {
            let cache = window.caches
            let memo = formatCacheWhole(cache.memo), paint = formatCacheWhole(cache.paint)
            func line(_ label: String, _ counts: CacheCounts) -> String {
                guard let rate = counts.hitRate, rate.isFinite else { return "\(label): no samples yet" }
                return "\(label): \(counts.hits)/\(counts.total) hits (\(format1(min(100, max(0, rate * 100))))%)"
            }
            let help = ["Cache hit rates", line("View memo", cache.memo), line("PaintKeep", cache.paint),
                        line("App", cache.app)].joined(separator: "\n")
            let item = row().key("bt-cache").gap(5).itemsCenter().shrink(0).help(help).helpDelay(0).helpSide(.top)
                .child(metricPair("bt-cm", "Memo", memo.0, memo.1 ? theme.amber : theme.textMuted))
                .child(separator("bt-csep"))
                .child(metricPair("bt-cp", "Paint", paint.0, paint.1 ? theme.amber : theme.textMuted))
            items = items.child(item)
        }
        return items
    }

    private func tapeMemory(_ width: Float) -> Element {
        let process = snapshot.process
        let m = primary
        var ram = row().key("bt-mem").gap(4).itemsBaseline().shrink(0)
            .child(ltr(formatBytesMb(m?.bytes), PanelType.metaMed, theme.textChrome))
        if let slope = process.slopeMbPerSec, slope >= 0.25 {
            ram = ram.child(ltr("+\(format1(slope))/s", PanelType.metaMed, theme.amber))
        }
        if let m {
            ram = ram.help(formatMemoryTooltip(m, slopeMb: process.slopeMbPerSec, restDropMb: process.restDropMb))
                .helpDelay(0).helpSide(.top)
        }
        var group = row().key("bt-mem-group").gap(8).itemsCenter().shrink(0).child(ram)
        if width >= 780, let m, let bytes = m.heapBytes, let heap = UInt64(exactly: bytes) {
            let item = metricPair("bt-heap", "Heap", formatBytesMb(heap), theme.textMuted)
                .help(formatHeapTooltip(m)).helpDelay(0).helpSide(.top)
            group = group.child(item)
        }
        if width >= 980 {
            let gfx = resolveGfxGauge(renderer, gauges: attribution.gauges)
            if gfx.hasValue {
                let item = metricPair("bt-gfx", gfx.label, gfx.value, theme.textMuted)
                    .help(gfx.tooltip).helpDelay(0).helpSide(.top)
                group = group.child(item)
            }
        }
        if width >= 1080, let mean = window.meanAllocBytes, mean.isFinite {
            let item = row().key("bt-alloc").itemsCenter().shrink(0)
                .help(allocationTooltip).helpDelay(0).helpSide(.top)
                .child(ltr(formatAllocMean(mean), PanelType.metaMed, allocationWarns ? theme.amber : theme.textMuted))
            group = group.child(item)
        }
        return group
    }

    func bottomTape() -> Element {
        let width = max(240, viewport.x - 16)
        func rule(_ key: String) -> Element { el().key(key).size(0.5, 16).bg(theme.borderWeak).shrink(0) }
        var frame = row().key("bt-frame").gap(10).itemsCenter().shrink(0)
            .child(paceCluster("bt", compact: true, showNotes: width >= 320))
        if width >= 700 { frame = frame.child(tapeQuantiles(showInput: width >= 1160)) }
        var telemetry = row().key("bt-telemetry").grow().minW(0).gap(10).itemsCenter().clipSoft(0).child(frame)
        if width >= 450 { telemetry = telemetry.child(rule("bt-div-1")).child(tapeStages(width)) }
        if width >= 520 && snapshot.process.status != .unsupported {
            telemetry = telemetry.child(rule("bt-div-2")).child(tapeMemory(width))
        }
        var chrome = row().key("bt-chrome").gap(6).itemsCenter().shrink(0)
        if width >= 360 { chrome = chrome.child(rule("bt-div-3")).child(rendererChip("bt-renderer")) }
        chrome = chrome.child(el().size(bottomDockWidth, 1).shrink(0))
        let body = row().key("perf-bottom-tape").wFull().hFull().pl(12).pr(10)
            .gap(8).itemsCenter().child(telemetry).child(chrome)
        return card("perf-bottom-card").wFull().h(bottomTapeHeight).child(body)
            .child(bottomControls(top: (bottomTapeHeight - 20) * 0.5))
    }

    private func rightStage() -> Element {
        let data = resolveWaterfall(window, mode: stageMode, budgetMs: pace.vsyncMs)
        let name: String, color: Color
        let first = data.culpritNames.first
        if let first { name = first == "Unattributed" ? "Unattr" : first; color = theme.vermilion }
        else if data.hasData {
            let index = data.stages.lastIndex(of: data.stages.max() ?? 0) ?? 0
            name = waterfallStageLabels[index]
            color = theme.textMuted
        } else { name = "—"; color = theme.textFaint }
        let font = first == nil ? PanelType.tiny : PanelType.tinyMed
        var stage = col().key("rt-stg").itemsCenter().gap(1).shrink(0)
            .child(truncateLTR(name, font, color).maxW(rightTapeWidth - 10))
        if data.hasData {
            stage = stage.child(ltr("\(data.budgetPct)%", PanelType.axis,
                                    data.budgetPct > 100 ? theme.vermilion : theme.textFaint))
        }
        return stage
    }

    func rightTape() -> Element {
        let height = max(200, viewport.y - 8)
        let width = min(36, max(24, rightTapeWidth - 14))
        let ink: Color = switch pace.tier {
        case .calm: theme.textChrome
        case .slipping: theme.amber
        case .lagging: theme.vermilion
        }
        let head = col().key("rt-head").itemsCenter().gap(1.5).shrink(0)
            .child(ltr(String(pace.paceHz), PanelType.kpiTapeV, ink))
            .child(ltr("Hz", PanelType.tiny, theme.textFaint))
            .child(el().pt(1).center().child(ltr(formatActivity(window.activity, compact: true), PanelType.axis, theme.textMuted)))
        let ceil = max(window.resolvedCeilMs, baseCeilForBudget(budgetMs))
        let tray = memoWithHash("rt-tray", panelVersion(plotVersion, ceil, budgetMs, width)) {
            let opts = ChartOpts(ceilMs: liveBars ? nil : ceil)
            return chartTray("rt-tray", radius: 4, pad: 2, child: chart("rt-tape-chart", .tapeV, opts: opts))
                .w(width + 4).grow().minH(48)
        }
        var foot = col().key("rt-foot").wFull().itemsCenter().gap(5).shrink(0)
            .child(rightStage()).child(hRule("rt-fr-1"))
        let process = snapshot.process
        if process.status != .unsupported {
            let trend = (process.slopeMbPerSec ?? 0) >= 0.25
            let title = formatBytesMb(primary?.bytes, compact: true)
            var memory = col().key("rt-mem").itemsCenter().gap(4).shrink(0)
                .child(ltr(title, PanelType.memTapeV, trend ? theme.amber : theme.textChrome))
            if let primary {
                memory = memory.help(formatMemoryTooltip(primary, slopeMb: process.slopeMbPerSec, restDropMb: process.restDropMb))
                    .helpDelay(0).helpSide(.left)
            }
            if process.status == .available && height >= 360 {
                let spark = memoWithHash("rt-mem-tray", sparkVersion) {
                    chartTray("rt-mem-tray", radius: 4, pad: 2, child: chart("rt-mem-chart", .memorySparkMini).size(width, 20))
                        .size(width + 4, 24)
                }
                memory = memory.child(spark)
            }
            foot = foot.child(memory)
        }
        foot = foot.child(rendererChip("rt-renderer"))
        if height >= 320 { foot = foot.child(freezeIcon("rt-freeze", size: 22, iconSize: 11)) }
        if exportEnabled && height >= 280 { foot = foot.child(exportIcon("rt-export", size: 22, iconSize: 12.5)) }
        let body = col().key("perf-right-tape").wFull().hFull().px(5).pt(30).pb(8).gap(6)
            .itemsCenter().child(head).child(tray).child(foot)
        return card("perf-right-card").w(rightTapeWidth).hFull().child(body).child(rightControls())
    }
}

func formatWaterfallTooltip(_ wf: WaterfallData) -> String {
    guard wf.hasData else { return "Stages\nWaiting for stage samples" }
    var value = "Stages · \(format1(wf.totalMs)) ms (\(wf.budgetPct)% of \(format1(wf.budgetMs)) ms vsync)"
    let names = wf.culpritNames
    if !names.isEmpty { value += "\nCulprits: " + names.joined(separator: " + ") }
    for i in wf.stages.indices where wf.stages[i] > 0 {
        value += "\n\(waterfallStageLabels[i]): \(format2(wf.stages[i])) ms"
    }
    if wf.unattrMs > 0 { value += "\nUnattributed: \(format2(wf.unattrMs)) ms" }
    return value
}
