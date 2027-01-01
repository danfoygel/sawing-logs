import AVFAudio
import Foundation

/// Cuts a short piece out of a night, across chunk boundaries if needed.
enum Clip {
    struct Missing: LocalizedError { var errorDescription: String? { "Nothing was recorded at that time." } }

    /// Unbroken audio, and when it starts: later than asked for if there's a gap before it.
    struct Piece {
        let start: Date
        let buffers: [AVAudioPCMBuffer]
    }

    static func make(from night: Night, chunks: [Chunk], around anchor: Date, before: TimeInterval, after: TimeInterval) throws -> URL {
        try write(read(from: night, chunks: chunks, around: anchor, before: before, after: after))
    }

    /// Part of one file, in seconds from the file's start.
    struct Part: Equatable, Sendable {
        let chunk: Chunk
        var from: TimeInterval
        let to: TimeInterval
        var start: Date { chunk.start.addingTimeInterval(from) }
        var end: Date { chunk.start.addingTimeInterval(to) }
        var seconds: TimeInterval { to - from }

        /// Nil if it's shorter than one frame.
        func frames(in file: AVAudioFile) -> Range<AVAudioFramePosition>? {
            let rate = file.processingFormat.sampleRate
            let first = AVAudioFramePosition(from * rate), last = min(file.length, AVAudioFramePosition(to * rate))
            return last > first ? first..<last : nil
        }
    }

    /// Where the audio from `from` to `to` is. It covers only audio unbroken around `anchor`, so a gap is never hidden
    /// inside a clip. Doesn't open the files.
    static func parts(of chunks: [Chunk], around anchor: Date, from: Date, to: Date) throws -> [Part] {
        guard let middle = chunks.lastIndex(where: { $0.start <= anchor && anchor < $0.end }) else { throw Missing() }
        var range = middle...middle
        while range.lowerBound > 0, joined(chunks[range.lowerBound - 1], chunks[range.lowerBound]) { range = (range.lowerBound - 1)...range.upperBound }
        while range.upperBound < chunks.count - 1, joined(chunks[range.upperBound], chunks[range.upperBound + 1]) { range = range.lowerBound...(range.upperBound + 1) }

        let parts = range.compactMap { index -> Part? in
            let chunk = chunks[index]
            // Files are padded by a few hundredths of a second; stop where the next one starts.
            let end = index < range.upperBound ? min(chunk.end, chunks[index + 1].start) : chunk.end
            let part = Part(chunk: chunk, from: max(0, from.timeIntervalSince(chunk.start)), to: min(to, end).timeIntervalSince(chunk.start))
            return part.seconds > 0 ? part : nil
        }
        guard !parts.isEmpty else { throw Missing() }
        return parts
    }

    /// What's left of `parts` from `date` on.
    static func parts(_ parts: [Part], from date: Date) -> [Part] {
        parts.filter { $0.end > date }.map { part in
            var part = part
            part.from = max(part.from, date.timeIntervalSince(part.chunk.start))
            return part
        }
    }

    /// The moment heard after playing `parts` for some seconds. Files can be a little apart, which adds up over a night.
    static func date(after seconds: TimeInterval, in parts: [Part]) -> Date {
        var left = max(0, seconds)
        for part in parts {
            if left < part.seconds { return part.start.addingTimeInterval(left) }
            left -= part.seconds
        }
        return parts.last?.end ?? .distantPast
    }

    static func read(from night: Night, chunks: [Chunk], around anchor: Date, before: TimeInterval, after: TimeInterval) throws -> Piece {
        var start: Date?, buffers: [AVAudioPCMBuffer] = []
        for part in try parts(of: chunks, around: anchor, from: anchor.addingTimeInterval(-before), to: anchor.addingTimeInterval(after)) {
            let file = try AVAudioFile(forReading: night.url(of: part.chunk))
            let format = file.processingFormat
            guard let frames = part.frames(in: file), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames.count)) else { continue }
            file.framePosition = frames.lowerBound
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
            if start == nil { start = part.chunk.start.addingTimeInterval(Double(frames.lowerBound) / format.sampleRate) }
            if buffers.first.map({ $0.format.sampleRate == format.sampleRate }) ?? true { buffers.append(buffer) }
        }
        guard let start else { throw Missing() }
        return Piece(start: start, buffers: buffers)
    }

    static func write(_ piece: Piece) throws -> URL {
        guard let format = piece.buffers.first?.format else { throw Missing() }
        let url = Night.clipURL
        try? FileManager.default.removeItem(at: url)
        let output = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        for buffer in piece.buffers { try output.write(from: buffer) }
        output.close()
        return url
    }

    private static func joined(_ a: Chunk, _ b: Chunk) -> Bool {
        abs(b.start.timeIntervalSince(a.end)) < Coverage.smallestGap
    }
}
