import Rune

let allocWarnBytes: Double = 100 * 1024

func compositionBar(_ size: Vec2, shape source: Shape, heapFraction: Float?, trimmed: Bool, theme: PerfTheme) -> Shape {
    let w = size.x, h = size.y
    guard w.isFinite, h.isFinite, w >= 2, h >= 1 else { return source }
    let f = heapFraction.flatMap { $0.isFinite ? $0 : nil } ?? (trimmed ? 1 : 0)
    let gap: Float = 1.5
    let radius = min(h * 0.5, 3)
    if f >= 0.99 {
        return source.roundedRect([0, 0, w, h], radius: radius, color: theme.stagePeak)
    }
    let available = max(0, w - gap)
    let minimum = min(3, available * 0.5)
    let heap = min(w, min(max(minimum, available - minimum), max(minimum, available * f)))
    let nativeX = f <= 0.01 ? 0 : min(w, heap + gap)
    var shape = nativeX == 0 ? source : source.roundedRect([0, 0, heap, h], radius: radius, color: theme.stagePeak)
    if w - nativeX > 0.5 {
        pushHatchRect(&shape, x: nativeX, y: 0, w: w - nativeX, h: h, radius: radius,
                      bg: theme.surface2, stroke: theme.hatchStroke, step: 4.2)
    }
    return shape
}

extension PanelView {
    private func memoryHeader(_ prefix: String, width: Float, reserve: Float, primary: PrimaryMemory?) -> Element {
        let process = snapshot.process
        var readout = row().gap(5).itemsBaseline().shrink(0)
            .child(ltr(formatBytesMb(primary?.bytes), PanelType.headerValue, theme.textChrome))
        if let slope = process.slopeMbPerSec, slope >= 0.25 {
            readout = readout.child(ltr("+\(format1(slope))/s", PanelType.headerNoteMed, theme.amber))
        }
        let title = reserve <= 0 || width - reserve >= 170
        var left = headerLeft("\(prefix)-mhdr-l", title: title ? "Memory" : nil, readout: readout)
        if let primary {
            let tip = formatMemoryTooltip(primary, slopeMb: process.slopeMbPerSec, restDropMb: process.restDropMb)
            left = left.help(tip).helpDelay(0).helpSide(.top)
        }
        return sectionHeader("\(prefix)-mhdr", left: left, controls: nil, reserve: reserve)
    }

    private func memoryFooter(_ prefix: String, primary: PrimaryMemory?) -> Element {
        let process = snapshot.process
        let footer = row().key("\(prefix)-mfoot").wFull().h(24).px(12).itemsCenter()
            .justifyBetween().gap(6).shrink(0)
        guard let primary else { return footer.child(ltr("—", PanelType.meta, theme.textFaint)) }
        let labels = buildMemoryFooter(primary, restDropMb: process.restDropMb)
        let help = formatMemoryTooltip(primary, slopeMb: process.slopeMbPerSec, restDropMb: process.restDropMb)
        func entry(_ key: String, _ label: String, _ value: String) -> Element {
            metricPair("\(prefix)-mf-\(key)", label, value, theme.textMuted).help(help).helpDelay(0).helpSide(.top)
        }
        return footer.child(entry("l", labels.leftLabel, labels.leftValue))
            .child(entry("r", labels.rightLabel, labels.rightValue))
    }

    private func memoryCell(_ key: String, label: String, value: String,
                            color: Color, help: String, swatch: Element? = nil) -> Element {
        let title = ltr(label, PanelType.rowLabelNarrow, theme.textMuted)
        let left = swatch.map { row().gap(4).itemsCenter().shrink(0).child($0).child(title) } ?? title
        return row().key(key).grow().shrink().minW(0).itemsCenter().justifyBetween().gap(4)
            .help(help).helpDelay(0).helpSide(.top)
            .child(left).child(ltr(value, PanelType.rowValueNarrow, color))
    }

    var allocationWarns: Bool {
        guard let bytes = window.meanAllocBytes else { return false }
        return bytes.isFinite && bytes > allocWarnBytes
    }

    private func graphicsAndAlloc(_ prefix: String, _ gfx: GfxGaugeReadout) -> Element {
        let graphics = memoryCell("\(prefix)-v-gfx", label: gfx.label,
                                  value: gfx.value, color: gfx.hasValue ? theme.textChrome : theme.textFaint,
                                  help: gfx.tooltip)
        let alloc = memoryCell("\(prefix)-v-alloc", label: "Alloc",
                               value: formatAllocMean(window.meanAllocBytes),
                               color: allocationWarns ? theme.amber : theme.textChrome,
                               help: allocationTooltip)
        return row().key("\(prefix)-v-r2").wFull().h(14).gap(12).itemsCenter().shrink(0)
            .child(graphics).child(alloc)
    }

    private func memoryVitals(_ prefix: String, _ primary: PrimaryMemory) -> Element {
        let breakdown = memoryBreakdown(primary)
        let heap = primary.heapBytes.flatMap { UInt64(exactly: $0) }
        let trimmed = isHeapExceedingPrimary(primary)
        let gfx = resolveGfxGauge(renderer, gauges: attribution.gauges)
        let nativeBytes = breakdown?.nonHeapBytes
        let heapValue = formatBytesMb(heap) + (trimmed ? "*" : "")
        let nativeValue = formatBytesMb(nativeBytes)
        var composition = "\(primary.label) breakdown"
        if let details = breakdown {
            composition += "\nHeap \(heapValue) (\(details.heapPct)%) · Native \(nativeValue) (\(details.overheadPct)%)"
        }
        composition += "\n\(gfx.label) (\(gfx.value)) tracked separately"
        if trimmed {
            composition = "Process memory breakdown\nLive heap exceeds resident WS\n(pages trimmed or paged out)"
        }
        let split: Element = observer.memoryShapes(layout).split("\(prefix)-msplit", background: theme.bgBase,
                                                                 help: composition)
        let square = el().size(4.5, 4.5).rounded(1).bg(theme.stagePeak).shrink(0)
        let swatch = buildHatchSwatchShape(Vec2(4.5, 4.5), bg: theme.surface2, stroke: theme.hatchStroke)
        let hatch = el().size(4.5, 4.5).rounded(1).shrink(0).shape(swatch)
        let left = memoryCell("\(prefix)-v-heap", label: "Heap",
                              value: heapValue, color: theme.textChrome, help: formatHeapTooltip(primary), swatch: square)
        let right = memoryCell("\(prefix)-v-native", label: "Native",
                               value: nativeValue, color: theme.textMuted, help: formatNativeTooltip(primary), swatch: hatch)
        let components = row().key("\(prefix)-v-r1").wFull().h(14).gap(12).itemsCenter().shrink(0)
            .child(left).child(right)
        return col().key("\(prefix)-mvitals").wFull().gap(5).shrink(0).child(split)
            .child(col().wFull().gap(3).shrink(0).child(components).child(graphicsAndAlloc(prefix, gfx)))
    }

    private func memoryBody(_ prefix: String, height: Float, primary: PrimaryMemory?,
                            spark: UInt64, vitals: UInt64) -> Element {
        let process = snapshot.process
        if process.status != .available {
            let waitKey = "\(prefix)-mbody-wait"
            let version = panelVersion(process.status, vitals, height)
            return memoWithHash(waitKey, version) {
                let placeholder = process.status == .unsupported ? "Process memory unavailable on web" : "Waiting for memory sample"
                let hint = col().wFull().hFull().center().child(ltr(placeholder, PanelType.micro, theme.textFaint))
                let tray = chartTray("\(prefix)-mplaceholder", radius: 5, pad: 6, child: hint).wFull().h(height)
                let gfx = resolveGfxGauge(renderer, gauges: attribution.gauges)
                return col().key(waitKey).wFull().grow().minH(0).px(12).pt(3).pb(4).gap(6)
                    .child(tray).child(graphicsAndAlloc(prefix, gfx))
            }
        }
        let key = "\(prefix)-mbody"
        guard let primary else { return col().key(key).wFull().grow().minH(0) }
        return memoWithHash(key, panelVersion(spark, vitals)) {
            let trayKey = "\(prefix)-mspark-tray"
            let tray: Element = memoWithHash(trayKey, spark) {
                let lines = switch primary.kind {
                case .privateWs: "Solid: Private WS · Dashed: live heap"
                case .footprint: "Solid: footprint · Dashed: peak & live heap"
                case .rss: "Solid: RSS · Dashed: peak & live heap"
                }
                let chart: Element = observer.memoryShapes(layout).sparkline("\(prefix)-mspark")
                return chartTray(trayKey, radius: 5, pad: 3, child: chart)
                    .wFull().h(height).help("Process memory history\n" + lines).helpDelay(0).helpSide(.top)
            }
            let values = memoWithHash("\(prefix)-mvitals", vitals) { memoryVitals(prefix, primary) }
            return col().key(key).wFull().grow().minH(0).px(12).pt(3).pb(4).gap(5).child(tray).child(values)
        }
    }

    func memorySection(_ prefix: String, width: Float, height: Float, reserve: Float) -> Element {
        let key = "\(prefix)-memory"
        let process = snapshot.process
        let pm = primary
        let slope = process.slopeMbPerSec
        let quantized = max(36, height.rounded())
        let width = quantizedWidth(width), reserve = quantizedWidth(reserve)
        let shapes = observer.memoryShapes(layout)
        if process.status == .available, let pm {
            shapes.syncSpark(process, width: width - 30, height: quantized - 6, theme: theme)
            shapes.syncComposition(heap: memoryBreakdown(pm)?.heapFrac, trimmed: isHeapExceedingPrimary(pm),
                                   width: width - 24, theme: theme)
        }
        // Only formatted values enter the memo. Graph geometry follows the
        // observer independently, even when every visible label stays put.
        let display = pm.map(QuantizedPrimaryMemory.init)
        let observerID = ObjectIdentifier(observer)
        let vitals = panelVersion(observerID, display?.vitals, renderer, hashDisplayedGauges(attribution.gauges),
                                  formatAllocMeanKey(window.meanAllocBytes), allocationWarns, theme)
        let spark = panelVersion(observerID, pm?.kind, quantized, theme)
        let foot = panelVersion(display, process.restDropMb, slope != nil, format1Key(slope), theme)
        let version = panelVersion(layout, width, reserve, spark, foot, vitals, process.status,
                                   (slope ?? 0) >= 0.25, exportBusy, window.capture == .frozen, closeHint)
        return memoWithHash(key, version) {
            #if DEBUG
            shapes.didBuild()
            #endif
            let footer = memoWithHash("\(prefix)-mfoot", foot) { memoryFooter(prefix, primary: pm) }
            return col().key(key).wFull().hFull().pt(3)
                .child(memoryHeader(prefix, width: width, reserve: reserve, primary: pm))
                .child(memoryBody(prefix, height: quantized, primary: pm, spark: spark, vitals: vitals))
                .child(hRule("\(prefix)-mrule")).child(footer)
        }
    }
}
