import Foundation

/// Stretches where SpO2 falls and recovers again and again at a slow, regular pace. It describes the readings and
/// says nothing about the cause.
enum SlowCycle {
    /// Points SpO2 must fall from its last high.
    static let depth = 4.0
    /// Points it must then recover, so a wobble on the way down isn't counted as two drops.
    static let recovery = 3.0
    /// Seconds from one low to the next. Narrow, because drops that come at uneven times aren't a cycle.
    static let spacing = 16.0...30.0
    /// Fewer in a row often happens by chance: the same drops in a shuffled order would be marked too.
    static let fewest = 10
    /// Seconds a fall can take to start after the last high.
    static let slowestFall: TimeInterval = 60
    /// A longer break between readings ends a stretch.
    static let longestBreak: TimeInterval = 30

    struct Drop: Hashable, Sendable {
        /// The last high before the fall, the lowest reading, and when it had recovered.
        let start: Date, low: Date, end: Date
        /// Whether readings are missing since the drop before.
        let followsBreak: Bool
    }

    /// `readings` must be in time order.
    static func drops(in readings: [Reading]) -> [Drop] {
        var output: [Drop] = [], high: Reading?, low: Reading?, previous: Date?, followsBreak = false
        for reading in readings {
            if let last = previous, reading.date.timeIntervalSince(last) > longestBreak {
                high = nil
                low = nil
                followsBreak = true
            }
            previous = reading.date
            guard let top = high else { high = reading; continue }
            if let bottom = low {
                if reading.value <= bottom.value { low = reading }
                else if reading.value >= bottom.value + recovery {
                    output.append(Drop(start: top.date, low: bottom.date, end: reading.date, followsBreak: followsBreak))
                    followsBreak = false
                    high = reading
                    low = nil
                }
            } else if reading.value >= top.value || reading.date.timeIntervalSince(top.date) > slowestFall {
                // A slow drift down isn't a drop.
                high = reading
            } else if top.value - reading.value >= depth { low = reading }
        }
        return output
    }

    static func stretches(in readings: [Reading]) -> [ClosedRange<Date>] {
        var output: [ClosedRange<Date>] = [], run: [Drop] = []
        func finish() {
            if run.count >= fewest, let first = run.first, let last = run.last { output.append(first.start...last.end) }
            run = []
        }
        for drop in drops(in: readings) {
            if let last = run.last {
                if drop.followsBreak || !spacing.contains(drop.low.timeIntervalSince(last.low)) { finish() }
            }
            run.append(drop)
        }
        finish()
        return output
    }
}
