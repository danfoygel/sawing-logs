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

    /// The result covers only audio unbroken around `anchor`, so a gap is never hidden inside a clip.
    static func read(from night: Night, chunks: [Chunk], around anchor: Date, before: TimeInterval, after: TimeInterval) throws -> Piece {
        guard let middle = chunks.lastIndex(where: { $0.start <= anchor && anchor < $0.end }) else { throw Missing() }
        var range = middle...middle
        while range.lowerBound > 0, joined(chunks[range.lowerBound - 1], chunks[range.lowerBound]) { range = (range.lowerBound - 1)...range.upperBound }
        while range.upperBound < chunks.count - 1, joined(chunks[range.upperBound], chunks[range.upperBound + 1]) { range = range.lowerBound...(range.upperBound + 1) }

        let from = anchor.addingTimeInterval(-before), to = anchor.addingTimeInterval(after)
        var start: Date?, buffers: [AVAudioPCMBuffer] = []
        for (index, chunk) in chunks.enumerated() where range.contains(index) && chunk.end > from && chunk.start < to {
            let file = try AVAudioFile(forReading: night.url(of: chunk))
            let format = file.processingFormat
            // Files are padded by a few hundredths of a second; stop where the next one starts.
            let end = index < range.upperBound ? min(chunk.end, chunks[index + 1].start) : chunk.end
            let first = AVAudioFramePosition(max(0, from.timeIntervalSince(chunk.start)) * format.sampleRate)
            let last = min(file.length, AVAudioFramePosition(min(to, end).timeIntervalSince(chunk.start) * format.sampleRate))
            guard last > first, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(last - first)) else { continue }
            file.framePosition = first
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
            if start == nil { start = chunk.start.addingTimeInterval(Double(first) / format.sampleRate) }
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
