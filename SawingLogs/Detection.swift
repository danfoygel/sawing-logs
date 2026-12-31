import Foundation

/// The classifier's raw answer for one 3-second window. Never changed after it is saved.
struct Window: Codable, Hashable, Sendable {
    struct Label: Codable, Hashable, Sendable {
        let name: String
        let confidence: Double
    }
    /// Seconds from the start of the chunk to the start of the window.
    let offset: Double
    let snoring: Double
    let others: [Label]
    /// RMS level of the middle half of the window, in dB relative to full scale. Uncalibrated.
    let level: Double

    static let length = 3.0
    static let step = 1.5
}

/// A window placed on the night's timeline. Windows overlap by half, so each speaks for its middle half.
struct Slot: Hashable, Sendable {
    let start: Date
    let snoring: Double
    let level: Double
    var end: Date { start.addingTimeInterval(Window.step) }
}

struct Episode: Hashable, Identifiable, Sendable {
    var start: Date
    var end: Date
    /// Time actually detected as snoring, without the short pauses that were merged.
    var snoringSeconds: TimeInterval
    var peakConfidence: Double
    var loudest: Double
    var id: Date { start }
}

/// Turns raw windows into snoring episodes. Pure, so thresholds can change without recording again.
struct Detector: Equatable, Sendable {
    var startThreshold = 0.5
    /// Lower than the start threshold, so an episode doesn't flicker on and off.
    var stopThreshold: Double { startThreshold * 0.6 }
    /// Pauses up to this long, such as breathing in, stay inside one episode.
    var mergeGap: TimeInterval = 10

    /// Every slot in time order, with whether it counts as snoring and whether audio is missing just before it.
    private func marked(_ slots: [Slot]) -> [(slot: Slot, isSnoring: Bool, followsGap: Bool)] {
        var active = false
        var previousEnd: Date?
        return slots.sorted { $0.start < $1.start }.map { slot in
            let followsGap = previousEnd.map { slot.start.timeIntervalSince($0) > Coverage.smallestGap } ?? false
            if followsGap { active = false }
            previousEnd = slot.end
            active = slot.snoring >= (active ? stopThreshold : startThreshold)
            return (slot, active, followsGap)
        }
    }

    /// The slots that count as snoring. Their total length is the episodes' total `snoringSeconds`.
    func snoring(in slots: [Slot]) -> [Slot] { marked(slots).filter(\.isSnoring).map(\.slot) }

    func episodes(in slots: [Slot]) -> [Episode] {
        var output: [Episode] = []
        var active = false
        // Never join episodes across missing audio.
        var mayMerge = false

        for (slot, isSnoring, followsGap) in marked(slots) {
            if followsGap {
                active = false
                mayMerge = false
            }
            guard isSnoring else {
                active = false
                continue
            }
            if let last = output.last, active || (mayMerge && slot.start.timeIntervalSince(last.end) <= mergeGap) {
                output[output.count - 1].end = slot.end
                output[output.count - 1].snoringSeconds += Window.step
                output[output.count - 1].peakConfidence = max(last.peakConfidence, slot.snoring)
                output[output.count - 1].loudest = max(last.loudest, slot.level)
            } else {
                output.append(Episode(start: slot.start, end: slot.end, snoringSeconds: Window.step,
                                      peakConfidence: slot.snoring, loudest: slot.level))
            }
            active = true
            mayMerge = true
        }
        return output
    }
}

/// The order of the Episodes list.
struct EpisodeSort: Equatable, Sendable {
    enum Key: String, CaseIterable, Sendable {
        case time, duration, confidence, loudness

        var title: String {
            switch self {
            case .time: "Time"
            case .duration: "Duration"
            case .confidence: "Confidence"
            case .loudness: "Loudness"
            }
        }
    }

    var key = Key.time
    /// Every key starts descending: the latest, longest, most confident or loudest first.
    var ascending = false

    func picking(_ new: Key) -> EpisodeSort { EpisodeSort(key: new, ascending: new == key && !ascending) }

    /// Episodes that are equal by the key go latest first.
    func sorted(_ episodes: [Episode]) -> [Episode] {
        func value(_ episode: Episode) -> Double {
            switch key {
            case .time: episode.start.timeIntervalSinceReferenceDate
            case .duration: episode.end.timeIntervalSince(episode.start)
            case .confidence: episode.peakConfidence
            case .loudness: episode.loudest
            }
        }
        return episodes.sorted {
            let a = value($0), b = value($1)
            if a != b { return ascending ? a < b : a > b }
            return $0.start > $1.start
        }
    }
}

/// Episodes taken off the Episodes list. Kept as times, because a new threshold moves where episodes start and end.
struct HiddenEpisodes: Codable, Equatable, Sendable {
    private(set) var ranges: [DateInterval] = []

    mutating func add(_ episodes: [Episode]) { ranges += episodes.map { DateInterval(start: $0.start, end: $0.end) } }

    /// Whether at least half of the episode was hidden, so one that has grown a lot comes back.
    func contains(_ episode: Episode) -> Bool {
        let whole = DateInterval(start: episode.start, end: episode.end)
        return ranges.contains { ($0.intersection(with: whole)?.duration ?? 0) >= whole.duration / 2 }
    }

    static func load(_ night: Night) -> HiddenEpisodes {
        (try? JSONDecoder().decode(HiddenEpisodes.self, from: Data(contentsOf: night.hiddenURL))) ?? HiddenEpisodes()
    }

    func save(_ night: Night) throws { try JSONEncoder().encode(self).write(to: night.hiddenURL, options: .atomic) }
}
