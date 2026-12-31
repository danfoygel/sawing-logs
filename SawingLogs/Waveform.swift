import Accelerate
import AVFAudio
import Foundation

/// The shape of a stretch of sound. Every waveform on a screen covers the same length of time, so they compare.
struct Waveform: Equatable, Sendable {
    struct Column: Equatable, Sendable {
        let peak: Float
        let rms: Float
    }

    /// How much sound a waveform covers around its anchor, and in how many columns.
    struct Span: Equatable, Sendable {
        let before: TimeInterval
        let length: TimeInterval
        let columnCount: Int

        /// The start of an episode, with a little sound before it.
        static let episode = Span(before: 3, length: 66, columnCount: 330)
        /// One classifier window, around its middle.
        static let clip = Span(before: Window.length / 2, length: Window.length, columnCount: 150)
    }

    /// Nil where nothing was recorded, which must never look like quiet.
    let columns: [Column?]
    /// The classifier's snoring confidence at each column. Nil where it has no answer.
    var confidences: [Double?]

    init(columns: [Column?], confidences: [Double?]? = nil) {
        self.columns = columns
        self.confidences = confidences ?? Array(repeating: nil, count: columns.count)
    }

    static func empty(_ span: Span) -> Waveform { Waveform(columns: Array(repeating: nil, count: span.columnCount)) }

    /// The quietest level drawn, in dBFS. A fixed scale, so quiet episodes look quiet.
    static let floor: Float = -66

    /// From 0 at `floor` to 1 at full scale.
    static func height(_ amplitude: Float) -> Double {
        guard amplitude > 0 else { return 0 }
        return Double(min(1, max(0, 1 - 20 * log10(amplitude) / floor)))
    }

    /// Each window's raw confidence, over the part of the night it speaks for.
    static func confidences(in slots: [Slot], around anchor: Date, span: Span = .episode) -> [Double?] {
        let length = span.length, columnCount = span.columnCount
        var output = [Double?](repeating: nil, count: columnCount)
        let start = anchor.addingTimeInterval(-span.before), perColumn = length / Double(columnCount)
        for slot in slots where slot.end > start && slot.start < start.addingTimeInterval(length) {
            let first = Int((slot.start.timeIntervalSince(start) / perColumn).rounded())
            let last = Int((slot.end.timeIntervalSince(start) / perColumn).rounded())
            for column in max(0, first)..<max(0, first, min(columnCount, last)) { output[column] = slot.snoring }
        }
        return output
    }

    static func load(from night: Night, chunks: [Chunk], around anchor: Date, span: Span = .episode) throws -> Waveform {
        let before = span.before, length = span.length, columnCount = span.columnCount
        let piece = try Clip.read(from: night, chunks: chunks, around: anchor, before: before, after: length - before)
        var peaks = [Float](repeating: 0, count: columnCount), sums = peaks, counts = [Int](repeating: 0, count: columnCount)
        var time = piece.start.timeIntervalSince(anchor) + before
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
    private let span: Waveform.Span
    /// Whether waveforms carry the confidence at each moment.
    private let showsConfidence: Bool
    private var loaded: [Date: Waveform] = [:]

    init(span: Waveform.Span, showsConfidence: Bool) {
        self.span = span
        self.showsConfidence = showsConfidence
    }

    func waveform(at anchor: Date, in report: NightReport) -> Waveform? {
        if let waveform = loaded[anchor] { return waveform }
        guard !Task.isCancelled else { return nil }
        var waveform = (try? Waveform.load(from: report.night, chunks: report.chunks, around: anchor, span: span)) ?? .empty(span)
        if showsConfidence { waveform.confidences = Waveform.confidences(in: report.slots, around: anchor, span: span) }
        loaded[anchor] = waveform
        return waveform
    }
}
