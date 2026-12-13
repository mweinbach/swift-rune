import Rune

private func binVersion(_ bin: BinMetrics?) -> UInt64? {
    guard let bin, bin.lowerMs.isFinite else { return nil }
    return panelVersion(bin.lowerMs, bin.upperExclusiveMs == nil)
}

extension PanelView {
    func rightCell(_ width: Float, _ child: Element) -> Element {
        row().w(width).justifyEnd().itemsCenter().shrink(0).child(child)
    }

    private func histogramTray(_ prefix: String, ceil: Float, height: Float) -> Element {
        let key = "\(prefix)-hist-tray"
        let work = window.latency.budgetMs
        let distinct = work.isFinite && work > 0 && abs(work - pace.vsyncMs) >= 0.05
        let version = panelVersion(plotVersion, ceil, budgetMs, pace.targetHz, format1Key(pace.vsyncMs),
                                   format1Key(work), distinct, height)
        return memoWithHash(key, version) {
            let opts = ChartOpts(ceilMs: liveBars ? nil : ceil)
            let inner = max(16, height - 6)
            let top = min(3, inner * 0.25)
            let plot = inner >= 14 ? inner - 4 : max(1, inner - top - 1)
            let y = min(max(0, inner - 1), max(0, top + plot * (1 - min(1, max(0, budgetMs / ceil)))))
            let labelY = min(y >= 15 ? y - 14 : y + 2, max(0, inner - 14))
            let label = row().key("\(prefix)-vsync-cap").pin(top: labelY, right: 4).h(13)
                .px(3.5).rounded(3).bg(theme.surface1).itemsCenter()
                .child(ltr("\(format1(pace.vsyncMs)) ms", PanelType.axis, theme.textFaint))
            let plotBox = el().wFull().hFull().child(chart("\(prefix)-hist", .histogram, opts: opts)).child(label)
            let vsync = "\(format1(pace.vsyncMs)) ms (\(pace.targetHz) Hz)"
            let help = distinct
                ? "Frame work histogram\nVsync: \(vsync) · Work budget: \(format1(work)) ms\nBars above vsync highlighted"
                : "Frame work histogram\nVsync budget: \(vsync)\nBars above budget highlighted"
            return chartTray(key, radius: 5, pad: 3, child: plotBox).wFull().h(height)
                .help(help).helpDelay(0).helpSide(.top)
        }
    }

    private func quantileRow(_ prefix: String, version: UInt64, tier: Int, input: Double?, showInput: Bool) -> Element {
        let key = "\(prefix)-qfoot"
        return memoWithHash(key, version) {
            let l = window.latency
            let p50 = formatBinShort(l.p50, budgetMs: pace.vsyncMs)
            let p95 = formatBinShort(l.p95, budgetMs: pace.vsyncMs)
            let p99 = formatBinShort(l.p99, budgetMs: pace.vsyncMs)
            let p995 = formatBinShort(l.p995, budgetMs: pace.vsyncMs)
            let help = quantilesTooltip(p50, p95, p99, p995, maxMs: l.maxMs, input: input)
            var result = row().key(key).gap(5).itemsCenter().shrink().minW(0).clipSoft(0)
                .help(help).helpDelay(0).helpSide(.top)
            if tier >= 2 {
                result = result.child(metricPair("\(prefix)-p50", "p50", p50, theme.textChrome))
                    .child(separator("\(prefix)-qs1"))
            }
            if tier >= 1 {
                result = result.child(metricPair("\(prefix)-p95", "p95", p95, theme.textChrome))
            }
            if tier >= 3 {
                result = result.child(separator("\(prefix)-qs2"))
                    .child(metricPair("\(prefix)-p995", "p99.5", p995, theme.textChrome))
            }
            if showInput, let input {
                result = result.child(separator("\(prefix)-qs3"))
                    .child(metricPair("\(prefix)-qin", "In", format1(input), theme.textMuted))
            }
            return result
        }
    }

    func frameSection(_ prefix: String, width: Float, plot: Float, reserve: Float) -> Element {
        let l = window.latency
        let ceil = max(window.resolvedCeilMs, baseCeilForBudget(budgetMs))
        let height = max(48, plot.rounded())
        let inner = max(120, width - 24)
        let input = [window.inputToFrameP95Ms, window.latestInputMs].compactMap { $0 }.first(where: \.isFinite)
        let stacked = layout.isRight
        let room = inner - 70
        let tier = room >= 178 ? 3 : (room >= 112 ? 2 : (room >= 52 ? 1 : 0))
        let showInput = !stacked && tier == 3 && inner >= 310 && input != nil
        let key = "\(prefix)-frame"
        let quantiles = panelVersion(binVersion(l.p50), binVersion(l.p95), binVersion(l.p99), binVersion(l.p995),
                                     format1Key(l.maxMs), input != nil, format1Key(input), showInput, tier, pace.vsyncMs, theme)
        let paceKey = panelVersion(pace.targetHz, pace.paceHz, pace.tier, pace.p95Ms != nil, format1Key(pace.p95Ms),
                                   formatActivity(window.activity), l.breaches, window.capture == .frozen, window.capture == .armedTrigger)
        let version = panelVersion(layout, width, height, reserve, actionSinkID, plotVersion, paceKey,
                                   renderer, ceil, budgetMs, l.budgetMs.bitPattern, quantiles)
        return memoWithHash(key, version) {
            let room = max(0, inner - reserve - 40)
            let cluster = paceCluster(prefix, compact: false, showNotes: room >= 150)
            let left = headerLeft("\(prefix)-fhdr-l", title: !stacked || room >= 96 ? "Frame" : nil, readout: cluster)
            let header = sectionHeader("\(prefix)-hdr", left: left, controls: rendererChip("\(prefix)-renderer"),
                                       reserve: reserve)
            let body = col().key("\(prefix)-fbody").wFull().grow().minH(0).px(12).pt(3).pb(4).justifyCenter()
                .child(histogramTray(prefix, ceil: ceil, height: height))
            let footer = row().key("\(prefix)-ffoot").wFull().h(24).px(12).itemsCenter()
                .justifyBetween().gap(6).shrink(0)
                .child(quantileRow(prefix, version: quantiles, tier: tier, input: input, showInput: showInput))
                .child(captureControls())
            return col().key(key).wFull().hFull().pt(3).child(header).child(body)
                .child(hRule("\(prefix)-frule")).child(footer)
        }
    }
}
