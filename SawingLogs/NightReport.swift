import Foundation

/// Everything known about a night, loaded off the main thread.
struct NightReport: Sendable {
    let night: Night
    let events: [NightEvent]
    let chunks: [Chunk]
    let coverage: Coverage?
    let slots: [Slot]
    let isAnalyzed: Bool

    /// Start to Stop, including the stretch thrown away while other audio played.
    let range: ClosedRange<Date>

    static func load(_ night: Night) -> NightReport {
        let events = night.events(), chunks = night.chunks()
        var slots: [Slot] = [], analyzed = 0
        for chunk in chunks {
            guard let data = try? Data(contentsOf: night.resultsURL(of: chunk)),
                  let result = try? JSONDecoder().decode(ChunkResult.self, from: data) else { continue }
            analyzed += 1
            slots += result.windows.map {
                Slot(start: chunk.start.addingTimeInterval($0.offset + Window.step / 2), snoring: $0.snoring, level: $0.level)
            }
        }
        let start = events.first?.date ?? chunks.first?.start ?? .now
        let end = events.last { $0.kind == .stop }?.date ?? chunks.map(\.end).max() ?? events.last?.date ?? start
        return NightReport(night: night, events: events, chunks: chunks,
                           coverage: Coverage(events: events, chunks: chunks), slots: slots,
                           isAnalyzed: analyzed == chunks.count, range: start...max(end, start.addingTimeInterval(1)))
    }
}
