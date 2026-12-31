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

/// Snoring, loudness, SpO2 and heart rate on one shared time axis.
struct TimelineView: View {
    let model: AppModel
    let report: NightReport
    let episodes: [Episode]
    let ring: RingData
    /// Kept by the screen around it, so other screens can point at a time.
    @Binding var position: TimelinePosition
    @State private var plots = Plots()

    private struct Plots {
        var snoring: [PlotPoint] = []
        var level: [PlotPoint] = []
        var spo2: [PlotPoint] = []
        var heartRate: [PlotPoint] = []
        var thinned = false
    }

    private struct Key: Equatable {
        let range: ClosedRange<Date>
        let slots: Int, spo2: Int, heartRate: Int
    }

    private var zoom: ClosedRange<Date>? { position.zoom }
    private var selection: Date? { position.selection }
    private var domain: ClosedRange<Date> { zoom ?? report.range }
    private var span: TimeInterval { domain.upperBound.timeIntervalSince(domain.lowerBound) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            chart("Snoring confidence", plots.snoring, color: .orange, scale: 0...1, showsEpisodes: true)
            chart("Loudness (dBFS, uncalibrated)", plots.level, color: .gray, scale: nil)
            if !plots.spo2.isEmpty { chart("SpO2 (%)", plots.spo2, color: .blue, scale: nil) }
            if !plots.heartRate.isEmpty { chart("Heart rate (bpm)", plots.heartRate, color: .red, scale: nil) }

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
                    Text(selection.formatted(date: .omitted, time: .standard)).monospacedDigit()
                    Spacer()
                    if model.isPlaying { Button("Stop") { model.stopPlayback() } }
                    else { Button("Play 20 s from here") { model.play(report, around: selection, before: 0, after: 20) } }
                }
                .buttonStyle(.bordered)
            } else {
                Text("Drag across a chart to pick a time, then play it or zoom in on it.").font(.footnote).foregroundStyle(.secondary)
            }
            Text("Gray areas weren't recorded." + (plots.thinned ? " Some points are left out to fit; the highest and lowest are kept." : ""))
                .font(.footnote).foregroundStyle(.secondary)
        }
        .task(id: Key(range: domain, slots: report.slots.count, spo2: ring.spo2.count, heartRate: ring.heartRate.count)) {
            let slots = report.slots, ring = ring, domain = domain
            plots = await Task.detached {
                func thin(_ readings: [Reading], _ gap: TimeInterval) -> ([PlotPoint], Bool) {
                    Thinning.thin(readings, in: domain, buckets: 200, breakAfter: gap)
                }
                let snoring = thin(slots.map { Reading(date: $0.start, value: $0.snoring) }, 3)
                let level = thin(slots.map { Reading(date: $0.start, value: $0.level) }, 3)
                let spo2 = thin(ring.spo2, 30), heartRate = thin(ring.heartRate, 30)
                return Plots(snoring: snoring.0, level: level.0, spo2: spo2.0, heartRate: heartRate.0,
                             thinned: snoring.1 || level.1 || spo2.1 || heartRate.1)
            }.value
        }
    }

    /// Stretches with no audio, including while other audio was playing.
    private var unrecorded: [ClosedRange<Date>] {
        guard let coverage = report.coverage else { return [report.range] }
        var output = coverage.gaps.map { $0.start...$0.end }
        if report.range.lowerBound < coverage.start { output.append(report.range.lowerBound...coverage.start) }
        return output.filter { $0.overlaps(domain) }.map { $0.clamped(to: domain) }
    }

    private func chart(_ title: String, _ points: [PlotPoint], color: Color, scale: ClosedRange<Double>?, showsEpisodes: Bool = false) -> some View {
        let values = points.map(\.value)
        let low = values.min() ?? 0, high = values.max() ?? 1
        let y = scale ?? (low - 1)...(high + 1)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(unrecorded, id: \.lowerBound) {
                    RectangleMark(xStart: .value("Start", $0.lowerBound), xEnd: .value("End", $0.upperBound))
                        .foregroundStyle(.gray.opacity(0.25))
                }
                if showsEpisodes {
                    ForEach(episodes.filter { $0.end > domain.lowerBound && $0.start < domain.upperBound }) {
                        RectangleMark(xStart: .value("Start", max($0.start, domain.lowerBound)), xEnd: .value("End", min($0.end, domain.upperBound)))
                            .foregroundStyle(color.opacity(0.3))
                    }
                }
                ForEach(points) {
                    LineMark(x: .value("Time", $0.date), y: .value(title, $0.value), series: .value("Segment", $0.segment))
                        .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 1))
                }
                if let selection, domain.contains(selection) {
                    RuleMark(x: .value("Selected", selection)).foregroundStyle(.primary)
                }
            }
            .chartXScale(domain: domain)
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
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { AxisGridLine(); AxisValueLabel(format: span < 300 ? .dateTime.hour().minute().second() : .dateTime.hour().minute()) } }
            .chartXSelection(value: Binding(get: { selection }, set: { if let new = $0 { position.selection = min(max(new, domain.lowerBound), domain.upperBound) } }))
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
