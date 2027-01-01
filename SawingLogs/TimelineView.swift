import Charts
import SwiftUI

/// The part of the night the timeline shows, and the moment picked on it.
struct TimelinePosition {
    var zoom: ClosedRange<Date>?
    var selection: Date?

    mutating func show(from start: Date, span: TimeInterval, in range: ClosedRange<Date>) {
        let span = min(span, range.upperBound.timeIntervalSince(range.lowerBound))
        let start = max(range.lowerBound, min(start, range.upperBound.addingTimeInterval(-span)))
        zoom = start...start.addingTimeInterval(span)
    }

    /// Picks the start of an episode, with the time around it: 10 minutes, or more for a long one.
    mutating func show(_ episode: Episode, in range: ClosedRange<Date>) {
        let length = episode.end.timeIntervalSince(episode.start), span = max(600, length * 1.5)
        selection = episode.start
        show(from: episode.start.addingTimeInterval((length - span) / 2), span: span, in: range)
    }
}

/// Snoring, sleep stages, loudness, SpO2, heart rate, respiratory rate and heart rate variability on one shared time axis:
/// a chart each, or all on one.
struct TimelineView: View {
    let model: AppModel
    let report: NightReport
    let episodes: [Episode]
    let ring: RingData
    let watch: WatchData
    /// Kept by the screen around it, so other screens can point at a time.
    @Binding var position: TimelinePosition
    /// Everything on one chart that fills the space there is, for landscape.
    var isCombined = false
    @AppStorage("hiddenSeries") private var hidden = HiddenSeries()
    @State private var plots = Plots()

    private struct Plots {
        var snoring: [PlotPoint] = []
        var level: [PlotPoint] = []
        var spo2: [PlotPoint] = []
        var heartRate: [PlotPoint] = []
        var respiratoryRate: [PlotPoint] = []
        var variability: [PlotPoint] = []
        /// Shaded on every chart. From the ring only, because the Watch measures too rarely to show it.
        var slowCycles: [ClosedRange<Date>] = []
        var thinned = false
    }

    private struct Key: Equatable {
        let range: ClosedRange<Date>
        let slots: Int, spo2: Int, heartRate: Int, respiratoryRate: Int, variability: Int
    }

    private var zoom: ClosedRange<Date>? { position.zoom }
    private var selection: Date? { position.selection }
    private var domain: ClosedRange<Date> { zoom ?? report.range }
    private var span: TimeInterval { domain.upperBound.timeIntervalSince(domain.lowerBound) }

    var body: some View {
        Group {
            if isCombined { combined } else { stacked }
        }
        .task(id: Key(range: domain, slots: report.slots.count, spo2: spo2.count, heartRate: heartRate.count, respiratoryRate: watch.respiratoryRate.count,
                      variability: watch.variability.count)) {
            let slots = report.slots, domain = domain, breaths = watch.respiratoryRate, variabilityReadings = watch.variability
            let spo2Readings = spo2, heartRateReadings = heartRate, ringReadings = ring.spo2
            // The combined chart is about twice as wide.
            let buckets = isCombined ? 300 : 200
            plots = await Task.detached {
                func thin(_ readings: [Reading], _ gap: TimeInterval) -> ([PlotPoint], Bool) {
                    Thinning.thin(readings, in: domain, buckets: buckets, breakAfter: gap)
                }
                let snoring = thin(slots.map { Reading(date: $0.start, value: $0.snoring) }, 3)
                let level = thin(slots.map { Reading(date: $0.start, value: $0.level) }, 3)
                let spo2 = thin(spo2Readings, 30), heartRate = thin(heartRateReadings, 30)
                let respiratoryRate = thin(breaths, 30), variability = thin(variabilityReadings, 30)
                return Plots(snoring: snoring.0, level: level.0, spo2: spo2.0, heartRate: heartRate.0, respiratoryRate: respiratoryRate.0, variability: variability.0,
                             slowCycles: SlowCycle.stretches(in: ringReadings),
                             thinned: snoring.1 || level.1 || spo2.1 || heartRate.1 || respiratoryRate.1 || variability.1)
            }.value
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 12) {
            chart("Snoring confidence", plots.snoring, color: PlotSeries.snoring.color, scale: 0...1, showsEpisodes: true)
            if !watch.sleep.isEmpty { stages }
            chart("Loudness (dBFS, uncalibrated)", plots.level, color: PlotSeries.loudness.color, scale: nil)
            if !plots.spo2.isEmpty {
                chart(ring.spo2.isEmpty ? "SpO2 (%, Apple Watch)" : "SpO2 (%)", plots.spo2, color: PlotSeries.spo2.color, scale: nil, isSparse: ring.spo2.isEmpty)
            }
            if !plots.heartRate.isEmpty {
                chart(ring.heartRate.isEmpty ? "Heart rate (bpm, Apple Watch)" : "Heart rate (bpm)", plots.heartRate, color: PlotSeries.heartRate.color, scale: nil, isSparse: ring.heartRate.isEmpty)
            }
            if !plots.respiratoryRate.isEmpty {
                chart("Respiratory rate (breaths/min, Apple Watch)", plots.respiratoryRate, color: PlotSeries.respiratoryRate.color, scale: nil, isSparse: true)
            }
            if !plots.variability.isEmpty {
                chart("Heart rate variability (SDNN, ms, Apple Watch)", plots.variability, color: PlotSeries.variability.color, scale: nil, isSparse: true)
            }

            HStack {
                shiftButtons
                Spacer()
                zoomButtons
            }
            .labelStyle(.iconOnly).buttonStyle(.bordered)

            if let selection {
                HStack {
                    pickedTime(selection)
                    Spacer()
                    playButton(selection)
                }
                .buttonStyle(.bordered)
            } else {
                Text("Drag across a chart to pick a time, then play it or zoom in on it.").font(.footnote).foregroundStyle(.secondary)
            }
            if !plots.slowCycles.isEmpty {
                Text("Red areas are where SpO2 from the ring fell \(SlowCycle.depth.formatted()) or more points at least \(SlowCycle.fewest) times in a row, \(SlowCycle.spacing.lowerBound.formatted()) to \(SlowCycle.spacing.upperBound.formatted()) seconds apart.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text("Gray areas weren't recorded." + (plots.thinned ? " Some points are left out to fit; the highest and lowest are kept." : ""))
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var shiftButtons: some View {
        Button("Earlier", systemImage: "chevron.left") { shift(-0.5) }.disabled(zoom == nil)
        Button("Later", systemImage: "chevron.right") { shift(0.5) }.disabled(zoom == nil)
    }

    @ViewBuilder private var zoomButtons: some View {
        Button("Zoom in", systemImage: "plus.magnifyingglass") { zoomIn() }.disabled(span < 60)
        Button("Whole night", systemImage: "arrow.left.and.right") { position.zoom = nil }.disabled(zoom == nil)
    }

    /// The picked time, or the time being heard.
    @ViewBuilder private func pickedTime(_ selection: Date) -> some View {
        if model.isPlaying {
            SwiftUI.TimelineView(.animation(minimumInterval: 0.1)) { _ in time(model.playbackDate ?? selection) }
                .accessibilityAddTraits(.updatesFrequently)
        } else { time(selection) }
    }

    @ViewBuilder private func playButton(_ selection: Date) -> some View {
        if model.isPlaying { Button("Stop") { model.stopPlayback() } }
        else {
            // Stops at the edge as it is now, even if the charts are moved meanwhile.
            Button("Play") { model.play(report, from: selection, to: domain.upperBound) }
                .disabled(selection >= domain.upperBound)
        }
    }

    /// From the ring, or from the Watch when there's nothing from the ring.
    private var spo2: [Reading] { ring.spo2.isEmpty ? watch.spo2 : ring.spo2 }
    private var heartRate: [Reading] { ring.heartRate.isEmpty ? watch.heartRate : ring.heartRate }

    /// Stretches with no audio, including while other audio was playing.
    private var unrecorded: [ClosedRange<Date>] {
        guard let coverage = report.coverage else { return [report.range] }
        var output = coverage.gaps.map { $0.start...$0.end }
        if report.range.lowerBound < coverage.start { output.append(report.range.lowerBound...coverage.start) }
        return output.filter { $0.overlaps(domain) }.map { $0.clamped(to: domain) }
    }

    private func chart(_ title: String, _ points: [PlotPoint], color: Color, scale: ClosedRange<Double>?, showsEpisodes: Bool = false, isSparse: Bool = false) -> some View {
        timed(title) {
            Chart {
                backgroundMarks
                if showsEpisodes { episodeMarks }
                ForEach(points) {
                    if isSparse {
                        // The Watch can go minutes or hours between readings. A line would look like it measured all along.
                        PointMark(x: .value("Time", $0.date), y: .value(title, $0.value)).foregroundStyle(color).symbolSize(14)
                    } else {
                        LineMark(x: .value("Time", $0.date), y: .value(title, $0.value), series: .value("Segment", $0.segment))
                            .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 1))
                    }
                }
                selectionMark
            }
            .chartYScale(domain: PlotScale(points.map(\.value), fixed: scale).domain)
            .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { mark in
                AxisGridLine()
                // One fixed width, so every chart's time axis lines up with the others.
                AxisValueLabel {
                    if let value = mark.as(Double.self) {
                        Text(value.formatted(.number.precision(.fractionLength(0...1)))).font(.caption2.monospacedDigit()).frame(width: 30, alignment: .leading)
                    }
                }
            } }
        }
    }

    private var stages: some View {
        timed("Sleep stage (Apple Watch)") {
            Chart {
                backgroundMarks
                stageMarks
                selectionMark
            }
            .chartYScale(domain: 0...1)
            .chartYAxis { stageAxis }
        }
    }

    /// Bottom to top, as in the Health app.
    private var stageRows: [SleepStage] {
        SleepStage.allCases.filter { stage in stage != .unspecified || watch.sleep.contains { $0.stage == stage } }.reversed()
    }

    /// On a scale of 0 to 1. Numbers rather than names, so the time axis lines up with the other charts.
    @ChartContentBuilder private var stageMarks: some ChartContent {
        let rows = stageRows, height = 1 / Double(rows.count)
        ForEach(watch.sleep.filter { $0.end > domain.lowerBound && $0.start < domain.upperBound }, id: \.start) { span in
            let row = Double(rows.firstIndex(of: span.stage) ?? 0)
            RectangleMark(xStart: .value("Start", max(span.start, domain.lowerBound)), xEnd: .value("End", min(span.end, domain.upperBound)),
                          yStart: .value("Stage", (row + 0.1) * height), yEnd: .value("Stage", (row + 0.9) * height))
                .foregroundStyle((span.stage == .awake ? .pink : PlotSeries.sleep.color).opacity(isCombined ? 0.3 : 1))
                .accessibilityLabel(span.stage.title)
                .accessibilityValue(span.seconds.clock)
        }
    }

    @AxisContentBuilder private var stageAxis: some AxisContent {
        let rows = stageRows
        AxisMarks(position: .trailing, values: rows.indices.map { (Double($0) + 0.5) / Double(rows.count) }) { mark in
            AxisValueLabel {
                if rows.indices.contains(mark.index) {
                    Text(rows[mark.index].title).font(.caption2).lineLimit(1).minimumScaleFactor(0.5).frame(width: 30, alignment: .leading)
                }
            }
        }
    }

    @ChartContentBuilder private var episodeMarks: some ChartContent {
        ForEach(episodes.filter { $0.end > domain.lowerBound && $0.start < domain.upperBound }) {
            RectangleMark(xStart: .value("Start", max($0.start, domain.lowerBound)), xEnd: .value("End", min($0.end, domain.upperBound)))
                .foregroundStyle(PlotSeries.snoring.color.opacity(0.3))
        }
    }

    /// Behind everything else on a chart.
    @ChartContentBuilder private var backgroundMarks: some ChartContent {
        ForEach(plots.slowCycles.filter { $0.overlaps(domain) }.map { $0.clamped(to: domain) }, id: \.lowerBound) {
            RectangleMark(xStart: .value("Start", $0.lowerBound), xEnd: .value("End", $0.upperBound))
                .foregroundStyle(.red.opacity(0.25))
                .accessibilityLabel("Repeated SpO2 drops")
        }
        ForEach(unrecorded, id: \.lowerBound) {
            RectangleMark(xStart: .value("Start", $0.lowerBound), xEnd: .value("End", $0.upperBound))
                .foregroundStyle(.gray.opacity(0.25))
        }
    }

    @ChartContentBuilder private var selectionMark: some ChartContent {
        if let selection, domain.contains(selection) {
            // Faint while the playhead moves on from it.
            RuleMark(x: .value("Selected", selection)).foregroundStyle(.primary.opacity(model.isPlaying ? 0.3 : 1))
        }
    }

    private func time(_ date: Date) -> some View {
        Text(date.formatted(date: .omitted, time: .standard)).monospacedDigit()
    }

    /// Drawn over a chart rather than in it, so the chart isn't drawn again for every step.
    private func playhead(_ chart: ChartProxy) -> some View {
        GeometryReader { area in
            if model.isPlaying, let plot = chart.plotFrame.map({ area[$0] }) {
                // Steps too small to see, without redrawing more than that takes when hours are in view.
                SwiftUI.TimelineView(.animation(minimumInterval: min(1, span / 2000))) { _ in
                    if let date = model.playbackDate, domain.contains(date), let x = chart.position(forX: date) {
                        Rectangle().fill(.tint).frame(width: 2, height: plot.height)
                            .offset(x: plot.minX + x - 1, y: plot.minY)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The title, time axis, selection, playhead and size that every chart shares.
    private func timed(_ title: String, @ViewBuilder chart: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            onTimeAxis(labels: 4, chart: chart).frame(height: 90)
        }
    }

    private func onTimeAxis(labels: Int, @ViewBuilder chart: () -> some View) -> some View {
        chart()
            .chartXScale(domain: domain)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: labels)) { AxisGridLine(); AxisValueLabel(format: span < 300 ? .dateTime.hour().minute().second() : .dateTime.hour().minute()) } }
            .chartXSelection(value: Binding(get: { selection }, set: { if let new = $0 { position.selection = min(max(new, domain.lowerBound), domain.upperBound) } }))
            .chartOverlay { playhead($0) }
    }

    // MARK: All on one chart

    /// One series on the combined chart.
    private struct Line: Identifiable {
        let series: PlotSeries
        let points: [PlotPoint]
        var isSparse = false
        var id: PlotSeries { series }
        /// Snoring keeps its 0 to 1, so the noise of a quiet stretch never fills the chart as if it were snoring.
        var scale: PlotScale { PlotScale(points.map(\.value), fixed: series == .snoring ? 0...1 : nil) }
    }

    private var lines: [Line] {
        [Line(series: .loudness, points: plots.level), Line(series: .snoring, points: plots.snoring),
         Line(series: .spo2, points: plots.spo2, isSparse: ring.spo2.isEmpty),
         Line(series: .heartRate, points: plots.heartRate, isSparse: ring.heartRate.isEmpty),
         Line(series: .respiratoryRate, points: plots.respiratoryRate, isSparse: true),
         Line(series: .variability, points: plots.variability, isSparse: true)]
    }

    /// Whether the night has any of it, in view or not, so the buttons stay put when zooming.
    private func has(_ series: PlotSeries) -> Bool {
        switch series {
        case .snoring, .loudness: !report.slots.isEmpty
        case .sleep: !watch.sleep.isEmpty
        case .spo2: !spo2.isEmpty
        case .heartRate: !heartRate.isEmpty
        case .respiratoryRate: !watch.respiratoryRate.isEmpty
        case .variability: !watch.variability.isEmpty
        }
    }

    private var combined: some View {
        VStack(alignment: .leading, spacing: 6) {
            toggles
            onTimeAxis(labels: 8) { combinedChart }
            HStack {
                shiftButtons
                Spacer()
                if let selection {
                    pickedTime(selection)
                    playButton(selection)
                } else {
                    Text("Drag across the chart to pick a time.").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                zoomButtons
            }
            .labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.small)
            Text(combinedNote).font(.caption2).foregroundStyle(.secondary)
        }
        // Bigger text would leave no room for the chart.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var combinedNote: String {
        var notes = ["Each line has its own scale, from its lowest to its highest in view. Snoring is always 0 to 100%.", "Gray areas weren't recorded."]
        if report.slots.isEmpty { notes.append("No snoring or loudness results yet.") }
        if !plots.slowCycles.isEmpty { notes.append("Red areas are repeated SpO2 drops.") }
        if plots.thinned { notes.append("Some points are left out to fit; the highest and lowest are kept.") }
        return notes.joined(separator: " ")
    }

    private var combinedChart: some View {
        Chart {
            backgroundMarks
            if hidden[shows: .sleep] { stageMarks }
            if hidden[shows: .snoring] { episodeMarks }
            ForEach(lines.filter { hidden[shows: $0.series] }) { line in
                let scale = line.scale, name = line.series.rawValue
                ForEach(line.points) {
                    if line.isSparse {
                        PointMark(x: .value("Time", $0.date), y: .value("Height", scale.fraction($0.value))).foregroundStyle(line.series.color).symbolSize(20)
                    } else {
                        LineMark(x: .value("Time", $0.date), y: .value("Height", scale.fraction($0.value)), series: .value("Segment", "\(name) \($0.segment)"))
                            .foregroundStyle(line.series.color).lineStyle(StrokeStyle(lineWidth: 1))
                    }
                }
            }
            selectionMark
        }
        .chartYScale(domain: 0...1)
        .chartYAxis { if hidden[shows: .sleep], has(.sleep) { stageAxis } }
        // Heights on this chart mean nothing by themselves. The buttons have the values.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline")
    }

    /// Each in its line's color, with its value at the picked time, or at the time being heard.
    private var toggles: some View {
        ScrollView(.horizontal) {
            SwiftUI.TimelineView(.animation(minimumInterval: 0.25, paused: !model.isPlaying)) { _ in
                let date = model.isPlaying ? model.playbackDate ?? selection : selection
                HStack {
                    ForEach(PlotSeries.allCases.filter(has)) { series in
                        Toggle(isOn: $hidden[shows: series]) {
                            let isOn = hidden[shows: series]
                            HStack(spacing: 4) {
                                // Loudness is gray either way, so color alone wouldn't tell.
                                Image(systemName: isOn ? "circle.fill" : "circle").imageScale(.small)
                                Text(name(of: series)).foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                if isOn, let date { Text(value(of: series, at: date) ?? "–").fontWeight(.semibold).monospacedDigit() }
                            }
                            .font(.caption)
                        }
                        .toggleStyle(.button).buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                        .tint(series.color)
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func name(of series: PlotSeries) -> String {
        let isFromWatch = series == .spo2 && ring.spo2.isEmpty || series == .heartRate && ring.heartRate.isEmpty
        return series.title + (isFromWatch ? " (Watch)" : "")
    }

    /// The reading itself, never one worked out from those around it. Nil where there's none.
    private func value(of series: PlotSeries, at date: Date) -> String? {
        func reading(_ readings: [Reading], isSparse: Bool) -> String? {
            // Half the longest break a line is drawn across. The Watch's are too far apart to hit exactly, so the closest
            // dot counts, with its own time.
            let close: TimeInterval = 15
            return readings.nearest(to: date, within: isSparse ? max(close, span / 100) : close, date: \.date).map {
                let isElsewhere = abs($0.date.timeIntervalSince(date)) > close
                return series.text($0.value) + (isElsewhere ? " at \($0.date.formatted(date: .omitted, time: .shortened))" : "")
            }
        }
        func slot() -> Slot? { report.slots.nearest(to: date, within: Window.step, date: \.start) }
        return switch series {
        case .snoring: slot().map { series.text($0.snoring) }
        case .loudness: slot().map { series.text($0.level) }
        case .sleep: watch.sleep.first { $0.start <= date && date < $0.end }?.stage.title
        case .spo2: reading(spo2, isSparse: ring.spo2.isEmpty)
        case .heartRate: reading(heartRate, isSparse: ring.heartRate.isEmpty)
        case .respiratoryRate: reading(watch.respiratoryRate, isSparse: true)
        case .variability: reading(watch.variability, isSparse: true)
        }
    }

    private func zoomIn() {
        let middle = selection ?? domain.lowerBound.addingTimeInterval(span / 2)
        show(from: middle.addingTimeInterval(-span / 8), span: span / 4)
    }

    private func shift(_ fraction: Double) { show(from: domain.lowerBound.addingTimeInterval(span * fraction), span: span) }

    private func show(from start: Date, span: TimeInterval) { position.show(from: start, span: span, in: report.range) }
}
