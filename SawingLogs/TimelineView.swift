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

/// Snoring, sleep stages, loudness, SpO2, heart rate, respiratory rate and heart rate variability on one shared time axis.
struct TimelineView: View {
    let model: AppModel
    let report: NightReport
    let episodes: [Episode]
    let ring: RingData
    let watch: WatchData
    /// Kept by the screen around it, so other screens can point at a time.
    @Binding var position: TimelinePosition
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
        VStack(alignment: .leading, spacing: 12) {
            chart("Snoring confidence", plots.snoring, color: .orange, scale: 0...1, showsEpisodes: true)
            if !watch.sleep.isEmpty { stages }
            chart("Loudness (dBFS, uncalibrated)", plots.level, color: .gray, scale: nil)
            if !plots.spo2.isEmpty {
                chart(ring.spo2.isEmpty ? "SpO2 (%, Apple Watch)" : "SpO2 (%)", plots.spo2, color: .blue, scale: nil, isSparse: ring.spo2.isEmpty)
            }
            if !plots.heartRate.isEmpty {
                chart(ring.heartRate.isEmpty ? "Heart rate (bpm, Apple Watch)" : "Heart rate (bpm)", plots.heartRate, color: .red, scale: nil, isSparse: ring.heartRate.isEmpty)
            }
            if !plots.respiratoryRate.isEmpty {
                chart("Respiratory rate (breaths/min, Apple Watch)", plots.respiratoryRate, color: .teal, scale: nil, isSparse: true)
            }
            if !plots.variability.isEmpty {
                chart("Heart rate variability (SDNN, ms, Apple Watch)", plots.variability, color: .purple, scale: nil, isSparse: true)
            }

            HStack {
                Button("Earlier", systemImage: "chevron.left") { shift(-0.5) }.disabled(zoom == nil)
                Button("Later", systemImage: "chevron.right") { shift(0.5) }.disabled(zoom == nil)
                Spacer()
                Button("Zoom in", systemImage: "plus.magnifyingglass") { zoomIn() }.disabled(span < 60)
                Button("Whole night", systemImage: "arrow.left.and.right") { position.zoom = nil }.disabled(zoom == nil)
            }
            .labelStyle(.iconOnly).buttonStyle(.bordered)

            if let selection {
                HStack {
                    if model.isPlaying {
                        SwiftUI.TimelineView(.animation(minimumInterval: 0.1)) { _ in time(model.playbackDate ?? selection) }
                            .accessibilityAddTraits(.updatesFrequently)
                    } else { time(selection) }
                    Spacer()
                    if model.isPlaying { Button("Stop") { model.stopPlayback() } }
                    else {
                        // Stops at the edge as it is now, even if the charts are moved meanwhile.
                        Button("Play") { model.play(report, from: selection, to: domain.upperBound) }
                            .disabled(selection >= domain.upperBound)
                    }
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
        .task(id: Key(range: domain, slots: report.slots.count, spo2: spo2.count, heartRate: heartRate.count, respiratoryRate: watch.respiratoryRate.count,
                      variability: watch.variability.count)) {
            let slots = report.slots, domain = domain, breaths = watch.respiratoryRate, variabilityReadings = watch.variability
            let spo2Readings = spo2, heartRateReadings = heartRate, ringReadings = ring.spo2
            plots = await Task.detached {
                func thin(_ readings: [Reading], _ gap: TimeInterval) -> ([PlotPoint], Bool) {
                    Thinning.thin(readings, in: domain, buckets: 200, breakAfter: gap)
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
        let values = points.map(\.value)
        let low = values.min() ?? 0, high = values.max() ?? 1
        let y = scale ?? (low - 1)...(high + 1)
        return timed(title) {
            Chart {
                backgroundMarks
                if showsEpisodes {
                    ForEach(episodes.filter { $0.end > domain.lowerBound && $0.start < domain.upperBound }) {
                        RectangleMark(xStart: .value("Start", max($0.start, domain.lowerBound)), xEnd: .value("End", min($0.end, domain.upperBound)))
                            .foregroundStyle(color.opacity(0.3))
                    }
                }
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
            .chartYScale(domain: y)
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
        // Bottom to top, as in the Health app. Numbers rather than names, so its time axis lines up with the other charts.
        let rows = Array(SleepStage.allCases.filter { stage in stage != .unspecified || watch.sleep.contains { $0.stage == stage } }.reversed())
        return timed("Sleep stage (Apple Watch)") {
            Chart {
                backgroundMarks
                ForEach(watch.sleep.filter { $0.end > domain.lowerBound && $0.start < domain.upperBound }, id: \.start) { span in
                    let row = Double(rows.firstIndex(of: span.stage) ?? 0)
                    RectangleMark(xStart: .value("Start", max(span.start, domain.lowerBound)), xEnd: .value("End", min(span.end, domain.upperBound)),
                                  yStart: .value("Stage", row + 0.1), yEnd: .value("Stage", row + 0.9))
                        .foregroundStyle(span.stage == .awake ? .pink : .indigo)
                        .accessibilityLabel(span.stage.title)
                        .accessibilityValue(span.seconds.clock)
                }
                selectionMark
            }
            .chartYScale(domain: 0...Double(rows.count))
            .chartYAxis { AxisMarks(position: .trailing, values: rows.indices.map { Double($0) + 0.5 }) { mark in
                AxisValueLabel {
                    if rows.indices.contains(mark.index) {
                        Text(rows[mark.index].title).font(.caption2).lineLimit(1).minimumScaleFactor(0.5).frame(width: 30, alignment: .leading)
                    }
                }
            } }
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
            chart()
            .chartXScale(domain: domain)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { AxisGridLine(); AxisValueLabel(format: span < 300 ? .dateTime.hour().minute().second() : .dateTime.hour().minute()) } }
            .chartXSelection(value: Binding(get: { selection }, set: { if let new = $0 { position.selection = min(max(new, domain.lowerBound), domain.upperBound) } }))
            .chartOverlay { playhead($0) }
            .frame(height: 90)
        }
    }

    private func zoomIn() {
        let middle = selection ?? domain.lowerBound.addingTimeInterval(span / 2)
        show(from: middle.addingTimeInterval(-span / 8), span: span / 4)
    }

    private func shift(_ fraction: Double) { show(from: domain.lowerBound.addingTimeInterval(span * fraction), span: span) }

    private func show(from start: Date, span: TimeInterval) { position.show(from: start, span: span, in: report.range) }
}
