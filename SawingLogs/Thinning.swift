import Foundation

struct PlotPoint: Hashable, Identifiable, Sendable {
    let date: Date
    let value: Double
    /// Points in different segments aren't joined by a line, so a gap looks like a gap.
    let segment: Int
    var id: Date { date }
}

/// Fits a night on a small chart by leaving points out. It keeps real points, never averages.
enum Thinning {
    static func thin(_ readings: [Reading], in range: ClosedRange<Date>, buckets: Int, breakAfter: TimeInterval) -> (points: [PlotPoint], thinned: Bool) {
        let visible = readings.filter { range.contains($0.date) }
        let width = range.upperBound.timeIntervalSince(range.lowerBound) / Double(buckets)
        var output: [PlotPoint] = [], segment = 0, low: Reading?, high: Reading?, bucket = -1, previous: Date?

        func flush() {
            guard let l = low, let h = high else { return }
            for reading in l == h ? [l] : [l, h].sorted(by: { $0.date < $1.date }) {
                output.append(PlotPoint(date: reading.date, value: reading.value, segment: segment))
            }
            low = nil
            high = nil
        }
        for reading in visible {
            let index = width > 0 ? Int(reading.date.timeIntervalSince(range.lowerBound) / width) : 0
            let isBreak = previous.map { reading.date.timeIntervalSince($0) > breakAfter } ?? false
            if index != bucket || isBreak { flush() }
            if isBreak { segment += 1 }
            bucket = index
            previous = reading.date
            if low == nil || reading.value < low!.value { low = reading }
            if high == nil || reading.value > high!.value { high = reading }
        }
        flush()
        return (output, output.count < visible.count)
    }
}
