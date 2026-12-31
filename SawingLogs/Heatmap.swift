import SwiftUI

/// The night in 5-minute squares, one row for each hour on the clock.
struct Heatmap: Equatable, Sendable {
    enum State: Equatable, Sendable {
        /// Before the night started or after it ended.
        case outside
        case unrecorded
        case recorded(seconds: TimeInterval, snoring: TimeInterval)
    }

    struct Square: Equatable, Sendable {
        let start: Date
        let state: State
        /// Time inside the night with no audio. The classifier's windows leave out a few seconds where files join, which isn't missing.
        let missing: TimeInterval
        var hasGap: Bool { missing > 10 }
        var end: Date { start.addingTimeInterval(Heatmap.step) }

        var snoringSeconds: TimeInterval {
            if case .recorded(_, let snoring) = state { snoring } else { 0 }
        }

        /// How much of the recorded time was snoring. Counts as if at least a minute was recorded,
        /// so a few seconds next to a gap can't look like the worst part of the night.
        var share: Double? {
            if case .recorded(let seconds, let snoring) = state { snoring / max(seconds, 60) } else { nil }
        }
    }

    struct Hour: Equatable, Identifiable, Sendable {
        let start: Date
        let squares: [Square]
        var id: Date { start }
    }

    static let step: TimeInterval = 300
    static let squaresPerHour = 12

    let hours: [Hour]

    init(slots: [Slot], detector: Detector, range: ClosedRange<Date>, calendar: Calendar = .current) {
        let first = calendar.dateInterval(of: .hour, for: range.lowerBound)?.start ?? range.lowerBound
        func index(_ slot: Slot) -> Int { Int((slot.start.timeIntervalSince(first) / Self.step).rounded(.down)) }
        var recorded: [Int: TimeInterval] = [:], snoring: [Int: TimeInterval] = [:]
        for slot in slots { recorded[index(slot), default: 0] += Window.step }
        for slot in detector.snoring(in: slots) { snoring[index(slot), default: 0] += Window.step }

        let rows = max(1, Int((range.upperBound.timeIntervalSince(first) / 3600).rounded(.up)))
        hours = (0..<rows).map { row in
            Hour(start: first.addingTimeInterval(Double(row) * 3600), squares: (0..<Self.squaresPerHour).map { column in
                let index = row * Self.squaresPerHour + column
                let start = first.addingTimeInterval(Double(index) * Self.step)
                let state: State = if let seconds = recorded[index] {
                    .recorded(seconds: seconds, snoring: snoring[index] ?? 0)
                } else if start < range.upperBound, start.addingTimeInterval(Self.step) > range.lowerBound {
                    .unrecorded
                } else {
                    .outside
                }
                let inside = min(start.addingTimeInterval(Self.step), range.upperBound).timeIntervalSince(max(start, range.lowerBound))
                return Square(start: start, state: state, missing: max(0, inside - (recorded[index] ?? 0)))
            })
        }
    }

    /// 0 for no snoring, then 1 to 4: under 10%, 25%, 50%, and from there up.
    static func level(_ share: Double) -> Int {
        if share <= 0 { return 0 }
        return 1 + [0.1, 0.25, 0.5].count { share >= $0 }
    }
}

/// Shows which parts of the night had the most snoring. Tap a square for its numbers.
struct HeatmapView: View {
    let report: NightReport
    let detector: Detector
    @State private var heatmap: Heatmap?
    @State private var selection: Date?
    @ScaledMetric(relativeTo: .caption2) private var scaledLabelWidth = 34.0
    /// Stops growing where the grid's text does, to leave room for the squares.
    private var labelWidth: Double { min(scaledLabelWidth, 48) }

    private struct Key: Equatable {
        let range: ClosedRange<Date>
        let slots: Int
        let detector: Detector
    }

    private var selected: Heatmap.Square? {
        heatmap?.hours.lazy.flatMap(\.squares).first { $0.start == selection }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Snoring by 5 minutes")
            if let heatmap { grid(heatmap) }
            Text(selected.map(describe) ?? "Tap a square for details.")
                .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            legend
        }
        .padding(.vertical, 4)
        .task(id: Key(range: report.range, slots: report.slots.count, detector: detector)) {
            let slots = report.slots, range = report.range, detector = detector
            heatmap = await Task.detached { Heatmap(slots: slots, detector: detector, range: range) }.value
        }
    }

    private func grid(_ heatmap: Heatmap) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Color.clear.frame(width: labelWidth, height: 0)
                ForEach([0, 15, 30, 45], id: \.self) { minute in
                    Text(":" + minute.formatted(.number.precision(.integerLength(2))))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .accessibilityHidden(true)
            ForEach(heatmap.hours) { hour in
                HStack(spacing: 3) {
                    Text(hour.start.formatted(.dateTime.hour()))
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .frame(width: labelWidth, alignment: .trailing)
                        .accessibilityLabel(describe(hour))
                    ForEach(hour.squares, id: \.start) { square in
                        SquareView(share: square.share, hasGap: square.state != .outside && square.hasGap, isSelected: square.start == selection)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard square.state != .outside else { return }
                                selection = selection == square.start ? nil : square.start
                            }
                            // The hour's label sums up its squares.
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var legend: some View {
        HStack(spacing: 3) {
            SquareView(hasGap: true).frame(width: 12)
            Text("Missing audio")
            Spacer()
            Text("Less")
            ForEach([0, 0.05, 0.2, 0.4, 1], id: \.self) { share in
                SquareView(share: share).frame(width: 12)
            }
            Text("More")
        }
        .font(.caption2).foregroundStyle(.secondary)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityHidden(true)
    }

    private func describe(_ square: Heatmap.Square) -> String {
        let times = "\(square.start.formatted(date: .omitted, time: .shortened))–\(square.end.formatted(date: .omitted, time: .shortened))"
        guard case .recorded(let seconds, let snoring) = square.state else { return "\(times): not recorded" }
        return "\(times): \(snoring.clock) of snoring in \(seconds.clock) recorded"
    }

    private func describe(_ hour: Heatmap.Hour) -> String {
        let name = hour.start.formatted(.dateTime.hour())
        var seconds = 0.0, snoring = 0.0
        for case .recorded(let recorded, let snored) in hour.squares.map(\.state) { seconds += recorded; snoring += snored }
        return seconds > 0 ? "\(name): \(snoring.clock) of snoring in \(seconds.clock) recorded" : "\(name): not recorded"
    }
}

private struct SquareView: View {
    /// Nil when nothing was recorded.
    var share: Double?
    var hasGap = false
    var isSelected = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3)
        shape.fill(fill)
            .overlay {
                if isSelected { shape.strokeBorder(.primary, lineWidth: 2) }
                else if hasGap { shape.strokeBorder(.gray, lineWidth: 1) }
            }
            .aspectRatio(1, contentMode: .fit)
    }

    private var fill: Color {
        guard let share else { return .clear }
        let level = Heatmap.level(share)
        guard level > 0 else { return .gray.opacity(0.2) }
        // More snoring stands out more from the background, so the order flips in dark mode.
        let steps: [UInt32] = colorScheme == .dark ? [0x7A4312, 0xA8601A, 0xD98324, 0xFFB45C] : [0xF0A04C, 0xE07F1F, 0xAF5608, 0x6E3000]
        let hex = steps[level - 1]
        return Color(red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}
