import Accelerate
import AVFAudio
import Foundation
import SoundAnalysis

struct ChunkResult: Codable, Sendable { let windows: [Window] }

/// Runs Apple's sound classifier over saved audio, one chunk at a time.
enum Analyzer {
    private final class Observer: NSObject, SNResultsObserving {
        var results: [(start: Double, labels: [Window.Label])] = []
        var error: Error?

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            results.append((result.timeRange.start.seconds, result.classifications.map {
                Window.Label(name: $0.identifier, confidence: $0.confidence)
            }))
        }
        func request(_ request: SNRequest, didFailWithError error: Error) { self.error = error }
    }

    /// Finished chunks are saved as they complete, so an interrupted run carries on where it stopped.
    static func analyze(_ night: Night, progress: @Sendable (Double) -> Void) throws {
        let chunks = night.chunks()
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            progress(Double(index) / Double(chunks.count))
            let url = night.resultsURL(of: chunk)
            if FileManager.default.fileExists(atPath: url.path) { continue }
            // Borrow the start of the next chunk, so windows across the boundary aren't lost.
            let next = chunks.dropFirst(index + 1).first.flatMap {
                abs($0.start.timeIntervalSince(chunk.end)) < Coverage.smallestGap ? night.url(of: $0) : nil
            }
            let result = ChunkResult(windows: try windows(in: night.url(of: chunk), continuingInto: next))
            try JSONEncoder().encode(result).write(to: url, options: .atomic)
        }
        progress(1)
    }

    static func windows(in url: URL, continuingInto next: URL? = nil) throws -> [Window] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let rate = format.sampleRate
        let analyzer = SNAudioStreamAnalyzer(format: format)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        let observer = Observer()
        try analyzer.add(request, withObserver: observer)

        // Energy in quarter-window bins, for each window's level.
        let bin = Int(rate * Window.step / 2)
        var energy: [Double] = [], position = 0

        func feed(_ file: AVAudioFile, upTo limit: AVAudioFramePosition) throws {
            while file.framePosition < limit {
                let count = AVAudioFrameCount(min(limit - file.framePosition, 48_000))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return }
                try file.read(into: buffer, frameCount: count)
                guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { return }
                var done = 0
                while done < Int(buffer.frameLength) {
                    let index = (position + done) / bin
                    let count = min((index + 1) * bin - position - done, Int(buffer.frameLength) - done)
                    var sum: Float = 0
                    vDSP_svesq(samples + done, 1, &sum, vDSP_Length(count))
                    if index == energy.count { energy.append(0) }
                    energy[index] += Double(sum)
                    done += count
                }
                analyzer.analyze(buffer, atAudioFramePosition: AVAudioFramePosition(position))
                position += Int(buffer.frameLength)
            }
        }
        try feed(file, upTo: file.length)
        let seconds = Double(position) / rate
        if let next, let following = try? AVAudioFile(forReading: next), following.processingFormat == format {
            try feed(following, upTo: min(following.length, AVAudioFramePosition(rate * Window.length)))
        }
        analyzer.completeAnalysis()
        if let error = observer.error { throw error }

        return observer.results.compactMap { result in
            // Windows starting right at the end belong to the next chunk.
            guard next == nil || result.start < seconds - Window.step / 2 else { return nil }
            let first = Int((result.start / (Window.step / 2)).rounded()) + 1
            let bins = energy.indices.contains(first + 1) ? energy[first] + energy[first + 1] : 0
            let power = bins / Double(2 * bin)
            let ranked = result.labels.sorted { $0.confidence > $1.confidence }
            return Window(offset: result.start,
                          snoring: ranked.first { $0.name == "snoring" }?.confidence ?? 0,
                          others: Array(ranked.filter { $0.name != "snoring" }.prefix(3)),
                          level: power > 0 ? max(-120, 10 * log10(power)) : -120)
        }
    }
}
