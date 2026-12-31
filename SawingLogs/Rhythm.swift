import Foundation

/// A steady beat in loudness, at about the pace of breathing. It backs up a detection but never counts for or
/// against one: quiet breathing has the same rhythm, and real snoring can be uneven.
enum Rhythm {
    /// Seconds from one snore to the next.
    static let intervals = 3.0...6.0
    /// About three breaths. In less, chance can look like a rhythm.
    static let shortest: TimeInterval = 15
    /// How closely the sound must match itself one beat later, where 1 is exactly.
    static let threshold = 0.5

    /// The seconds between beats, or nil if there's no steady one in that range. `levels` are in decibels.
    static func interval(in levels: [Double], perSecond rate: Double) -> TimeInterval? {
        guard Double(levels.count) >= shortest * rate else { return nil }
        // Smoothed, so the rasp inside one snore matters less than the snores themselves.
        let smooth = levels.indices.map { i in
            let near = levels[max(0, i - 1)...min(levels.count - 1, i + 1)]
            return near.reduce(0, +) / Double(near.count)
        }
        let mean = smooth.reduce(0, +) / Double(smooth.count)
        let values = smooth.map { $0 - mean }

        func match(_ lag: Int) -> Double {
            var both = 0.0, early = 0.0, late = 0.0
            for i in 0..<(values.count - lag) {
                both += values[i] * values[i + lag]
                early += values[i] * values[i]
                late += values[i + lag] * values[i + lag]
            }
            return early > 0 && late > 0 ? both / (early * late).squareRoot() : 0
        }
        let first = Int((intervals.lowerBound * rate).rounded()), last = Int((intervals.upperBound * rate).rounded())
        let matches = (first - 1...last + 1).map(match)
        guard let best = (1..<matches.count - 1).max(by: { matches[$0] < matches[$1] }), matches[best] >= threshold,
              // A slow drift matches best at one end of the range, without a peak.
              matches[best] >= matches[best - 1], matches[best] >= matches[best + 1] else { return nil }
        let lag = first - 1 + best
        // A faster beat also matches at two or three times its interval, which would be the wrong number to show.
        for parts in 2...3 {
            let shorter = Int((Double(lag) / Double(parts)).rounded())
            if (max(1, shorter - 1)...shorter + 1).contains(where: { match($0) >= threshold }) { return nil }
        }
        return Double(lag) / rate
    }
}

extension Waveform {
    /// The rhythm of the sound in part of the waveform, in seconds from its start. Nil if any of that is missing.
    func rhythm(from start: TimeInterval, to end: TimeInterval, span: Span) -> TimeInterval? {
        let rate = Double(span.columnCount) / span.length
        let first = max(0, Int((start * rate).rounded())), last = min(columns.count, Int((end * rate).rounded()))
        guard first < last else { return nil }
        let part = columns[first..<last].compactMap { $0 }
        guard part.count == last - first else { return nil }
        return Rhythm.interval(in: part.map { 20 * log10(Double(max($0.rms, 1e-6))) }, perSecond: rate)
    }
}
