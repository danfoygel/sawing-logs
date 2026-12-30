import Foundation

/// Decides when to start keeping audio. Pure: times are seconds since Start.
struct AudioGate: Sendable {
    enum KeepReason: String, Sendable {
        case nothingPlaying = "nothing was playing at Start"
        case otherAudioStopped = "other audio stopped"
        case fallback = "time limit reached while other audio still seemed to be playing"
    }

    let quietNeeded: TimeInterval
    let fallbackAfter: TimeInterval
    private(set) var keeping: KeepReason?
    private var quietSince: TimeInterval?

    /// `playingAtStart` must be read before our own audio session is activated,
    /// so that silencing the other app can't be mistaken for nothing playing.
    init(playingAtStart: Bool, quietNeeded: TimeInterval = 120, fallbackAfter: TimeInterval = 45 * 60) {
        self.quietNeeded = quietNeeded
        self.fallbackAfter = fallbackAfter
        keeping = playingAtStart ? nil : .nothingPlaying
    }

    /// Returns true only on the update that starts keeping audio.
    mutating func update(at time: TimeInterval, otherAudioPlaying: Bool) -> Bool {
        guard keeping == nil else { return false }
        if otherAudioPlaying {
            quietSince = nil
        } else {
            let since = quietSince ?? time
            quietSince = since
            if time - since >= quietNeeded { keeping = .otherAudioStopped }
        }
        if keeping == nil, time >= fallbackAfter { keeping = .fallback }
        return keeping != nil
    }
}
