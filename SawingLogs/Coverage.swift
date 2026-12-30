import Foundation

struct Gap: Hashable, Sendable {
    let start: Date
    let end: Date
    /// Nil when nothing in the log explains it.
    let reason: String?
    var seconds: TimeInterval { end.timeIntervalSince(start) }
}

/// How much of the night was recorded, counted from when audio started being kept.
struct Coverage: Sendable {
    let start: Date
    let end: Date
    let recorded: TimeInterval
    let gaps: [Gap]
    /// False if the app died before Stop, in which case what came after is unknown.
    let stoppedNormally: Bool

    var expected: TimeInterval { end.timeIntervalSince(start) }
    var fraction: Double { expected > 0 ? min(1, recorded / expected) : 0 }
    var longestGap: TimeInterval { gaps.map(\.seconds).max() ?? 0 }
    var passes: Bool {
        stoppedNormally && fraction >= 0.95 && longestGap <= 600 && gaps.allSatisfy { $0.reason != nil }
    }

    /// Shorter breaks come from file padding and changing files, not from lost audio.
    static let smallestGap: TimeInterval = 1

    init?(events: [NightEvent], chunks: [Chunk]) {
        guard let start = events.first(where: { $0.kind == .keep })?.date ?? chunks.first?.start else { return nil }
        let stop = events.last { $0.kind == .stop }?.date
        guard let end = stop ?? chunks.map(\.end).max() else { return nil }
        self.start = start
        self.end = max(start, end)
        stoppedNormally = stop != nil

        var recorded = 0.0, gaps: [Gap] = [], reached = start
        func addGap(to next: Date) {
            guard next.timeIntervalSince(reached) > Self.smallestGap else { return }
            let near = DateInterval(start: reached.addingTimeInterval(-15), end: next.addingTimeInterval(15))
            let reasons = events.filter { $0.kind == .problem && near.contains($0.date) }.map(\.text)
            gaps.append(Gap(start: reached, end: next, reason: reasons.isEmpty ? nil : reasons.prefix(3).joined(separator: " ")))
        }
        for chunk in chunks.sorted(by: { $0.start < $1.start }) {
            addGap(to: min(chunk.start, self.end))
            recorded += max(0, min(chunk.end, self.end).timeIntervalSince(max(chunk.start, reached)))
            reached = max(reached, chunk.end)
        }
        addGap(to: self.end)
        self.recorded = recorded
        self.gaps = gaps
    }
}
