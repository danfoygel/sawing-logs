import AVFAudio
import Foundation

/// Cuts a short piece out of a night, across chunk boundaries if needed.
enum Clip {
    struct Missing: LocalizedError { var errorDescription: String? { "Nothing was recorded at that time." } }

    /// The result covers only audio unbroken around `anchor`, so a gap is never hidden inside a clip.
    static func make(from night: Night, chunks: [Chunk], around anchor: Date, before: TimeInterval, after: TimeInterval) throws -> URL {
        guard let middle = chunks.lastIndex(where: { $0.start <= anchor && anchor < $0.end }) else { throw Missing() }
        var range = middle...middle
        while range.lowerBound > 0, joined(chunks[range.lowerBound - 1], chunks[range.lowerBound]) { range = (range.lowerBound - 1)...range.upperBound }
        while range.upperBound < chunks.count - 1, joined(chunks[range.upperBound], chunks[range.upperBound + 1]) { range = range.lowerBound...(range.upperBound + 1) }

        let from = anchor.addingTimeInterval(-before), to = anchor.addingTimeInterval(after)
        let url = Night.clipURL
        try? FileManager.default.removeItem(at: url)
        var output: AVAudioFile?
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
            if output == nil {
                output = try AVAudioFile(forWriting: url, settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                    AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                ], commonFormat: .pcmFormatFloat32, interleaved: false)
            }
            if output?.processingFormat.sampleRate == format.sampleRate { try output?.write(from: buffer) }
        }
        guard let output else { throw Missing() }
        output.close()
        return url
    }

    private static func joined(_ a: Chunk, _ b: Chunk) -> Bool {
        abs(b.start.timeIntervalSince(a.end)) < Coverage.smallestGap
    }
}
