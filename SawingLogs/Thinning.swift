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
    /// What to thin, and into how many parts.
    struct Area: Equatable {
        let range: ClosedRange<Date>
        let buckets: Int

        init(range: ClosedRange<Date>, buckets: Int) {
            self.range = range
            self.buckets = buckets
        }

        /// Only a view that isn't moving is sure to show its own lowest and highest readings right up to its edges, because
        /// its buckets end where it does.
        init(view: ClosedRange<Date>, isMoving: Bool, in night: ClosedRange<Date>, buckets: Int) {
            self = isMoving ? Self(around: view, from: night.lowerBound, buckets: buckets) : Self(range: view, buckets: buckets)
        }

        /// More than is in view, in steps from `origin`, so it changes only now and then while the view moves or zooms,
        /// and the points in it stay the same. The view itself gets at least `buckets`, and at most about 1.4 times that.
        init(around view: ClosedRange<Date>, from origin: Date, buckets: Int) {
            let span = max(view.upperBound.timeIntervalSince(view.lowerBound), 1)
            let step = pow(2, (log2(span) * 2).rounded(.down) / 2) / 2
            let first = (view.lowerBound.timeIntervalSince(origin) / step).rounded(.down) - 1
            // The view covers less than 4 steps, so there's at least one more on each side.
            let steps = 6.0
            range = origin.addingTimeInterval(first * step)...origin.addingTimeInterval((first + steps) * step)
            self.buckets = Int(steps) * buckets / 2
        }
    }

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
