import Accelerate
import AVFAudio
import Foundation

/// The shape of the sound at the start of an episode. Every waveform covers the same length of time, so they compare.
struct Waveform: Equatable, Sendable {
    struct Column: Equatable, Sendable {
        let peak: Float
        let rms: Float
    }

    /// Nil where nothing was recorded, which must never look like quiet.
    let columns: [Column?]
    /// The classifier's snoring confidence at each column. Nil where it has no answer.
    var confidences: [Double?] = Array(repeating: nil, count: columnCount)

    /// Sound shown and played before the episode.
    static let before: TimeInterval = 3
    static let length: TimeInterval = 66
    static let columnCount = 330
    static let empty = Waveform(columns: Array(repeating: nil, count: columnCount))

    /// The quietest level drawn, in dBFS. A fixed scale, so quiet episodes look quiet.
    static let floor: Float = -66

    /// From 0 at `floor` to 1 at full scale.
    static func height(_ amplitude: Float) -> Double {
        guard amplitude > 0 else { return 0 }
        return Double(min(1, max(0, 1 - 20 * log10(amplitude) / floor)))
    }

    /// Each window's raw confidence, over the part of the night it speaks for.
    static func confidences(in slots: [Slot], episodeStart: Date) -> [Double?] {
        var output = [Double?](repeating: nil, count: columnCount)
        let start = episodeStart.addingTimeInterval(-before), perColumn = length / Double(columnCount)
        for slot in slots where slot.end > start && slot.start < start.addingTimeInterval(length) {
            let first = Int((slot.start.timeIntervalSince(start) / perColumn).rounded())
            let last = Int((slot.end.timeIntervalSince(start) / perColumn).rounded())
            for column in max(0, first)..<max(0, first, min(columnCount, last)) { output[column] = slot.snoring }
        }
        return output
    }

    static func load(from night: Night, chunks: [Chunk], episodeStart: Date) throws -> Waveform {
        let piece = try Clip.read(from: night, chunks: chunks, around: episodeStart, before: before, after: length - before)
        var peaks = [Float](repeating: 0, count: columnCount), sums = peaks, counts = [Int](repeating: 0, count: columnCount)
        var time = piece.start.timeIntervalSince(episodeStart) + before
        for buffer in piece.buffers {
            guard let samples = buffer.floatChannelData?[0] else { continue }
            let rate = buffer.format.sampleRate, frames = Int(buffer.frameLength)
            let perColumn = length / Double(columnCount) * rate
            let offset = Int((time * rate).rounded())
            var done = 0
            while done < frames {
                let column = Int(Double(offset + done) / perColumn)
                guard column < columnCount else { break }
                let count = max(1, min(Int((Double(column + 1) * perColumn).rounded(.up)) - offset - done, frames - done))
                var peak: Float = 0, sum: Float = 0
                vDSP_maxmgv(samples + done, 1, &peak, vDSP_Length(count))
                vDSP_svesq(samples + done, 1, &sum, vDSP_Length(count))
                peaks[column] = max(peaks[column], peak)
                sums[column] += sum
                counts[column] += count
                done += count
            }
            time += Double(frames) / rate
        }
        return Waveform(columns: (0..<columnCount).map {
            counts[$0] > 0 ? Column(peak: peaks[$0], rms: (sums[$0] / Float(counts[$0])).squareRoot()) : nil
        })
    }
}

/// Reads one waveform at a time, off the main thread, and skips rows that have already scrolled away.
actor WaveformLoader {
    private var loaded: [Date: Waveform] = [:]

    func waveform(at start: Date, in report: NightReport) -> Waveform? {
        if let waveform = loaded[start] { return waveform }
        guard !Task.isCancelled else { return nil }
        var waveform = (try? Waveform.load(from: report.night, chunks: report.chunks, episodeStart: start)) ?? .empty
        waveform.confidences = Waveform.confidences(in: report.slots, episodeStart: start)
        loaded[start] = waveform
        return waveform
    }
}
