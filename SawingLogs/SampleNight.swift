#if DEBUG
import AVFAudio
import SwiftUI

/// Made-up nights for screenshots, in Debug builds only. Launch with `-sampleScreen` and a `Screen`:
///
///     xcrun simctl launch <simulator> <bundle ID> -sampleScreen night
///
/// They live in a temporary folder of their own, so real nights are never shown or changed. Once the screen is up,
/// `tmp/sample-ready` appears in the app's data container. `landscape` and `landscapePicked` turn the app sideways by
/// themselves, and `-hiddenSeries sleep,loudness` turns series off there.
enum SampleNight {
    enum Screen: String {
        case home, homeNoRing, recording, night, sleep, timeline, timelineEnd, timelineNoRing, timelineCycles, timelinePicked, timelinePlaying, landscape, landscapePicked, nightEnd, nightShared, episodes, episodesEnd, log, review
    }

    static let screen = UserDefaults.standard.string(forKey: "sampleScreen").flatMap(Screen.init)
    static let storage = FileManager.default.temporaryDirectory.appending(path: "Sample", directoryHint: .isDirectory)
    static let readyURL = FileManager.default.temporaryDirectory.appending(path: "sample-ready")

    /// 13 October 2026, 05:40 UTC. Fixed, so before and after screenshots match.
    private static let start = Date(timeIntervalSince1970: 1_791_870_000)
    private static let chunkSeconds = 600.0

    /// Call before the first `Night.all()`.
    static func prepare() {
        try? FileManager.default.removeItem(at: readyURL)
        guard screen != nil else { return }
        do {
            try? FileManager.default.removeItem(at: storage)
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            let audio = storage.appending(path: "audio.aac")
            try writeAudio(to: audio)
            // The main one: a podcast at first, a 4-minute gap in the middle, 7 hours in all.
            try writeNight(start, parts: 38, gapAfter: 17, isSearched: true, stopsNormally: true, audio: audio)
            try writeNight(start - 86_400, parts: 40, gapAfter: nil, isSearched: false, stopsNormally: true, audio: audio)
            try writeNight(start - 2 * 86_400, parts: 21, gapAfter: nil, isSearched: true, stopsNormally: false, audio: audio)
        } catch { fatalError("Couldn't write the sample nights: \(error)") }
    }

    /// Readings every 4 seconds, with a minute of lost contact.
    static func ring(in range: DateInterval) -> RingData {
        if screen == .timelineNoRing { return RingData() }
        var random = Random(seed: 7), data = RingData(), spo2 = 96.0, heartRate = 57.0
        for (n, time) in stride(from: 0, to: range.duration, by: 4).enumerated() {
            if (3000..<3015).contains(n) { data.skipped += 1; continue }
            spo2 = min(99, max(92, spo2 + (96 - spo2) * 0.05 + random.next(in: -0.5...0.5)))
            heartRate = min(75, max(48, heartRate + (57 - heartRate) * 0.02 + random.next(in: -1...1)))
            let date = range.start.addingTimeInterval(time)
            // Two stretches of a slow cycle, falling 8 points every 28 seconds.
            let isCycling = screen == .timelineCycles && ((1500..<2100).contains(n) || (4000..<4300).contains(n))
            if isCycling { spo2 = 94 - 4 * (1 - cos(2 * .pi * Double(n % 7) / 7)) }
            // Then drops at uneven times, 12 to 40 seconds apart, which aren't a cycle.
            if screen == .timelineCycles, (5000..<5400).contains(n) { spo2 = [0, 3, 12, 17, 27, 31, 39, 42].contains(n % 48) ? 88 : 95 }
            data.spo2.append(Reading(date: date, value: spo2.rounded()))
            data.heartRate.append(Reading(date: date, value: heartRate.rounded()))
        }
        return data
    }

    /// Sleep from 40 minutes in, in 90-minute cycles that get less deep and more REM.
    static func watch(in range: DateInterval) -> WatchData {
        var random = Random(seed: 11), data = WatchData(), date = range.start + 2400
        for cycle in 0..<4 {
            let n = Double(cycle)
            for (stage, minutes) in [(SleepStage.core, 20.0), (.deep, 35 - n * 10), (.core, 20), (.rem, 10 + n * 8), (.awake, 3)] {
                data.sleep.append(SleepSpan(start: date, end: date + minutes * 60, stage: stage))
                date += minutes * 60
            }
        }
        data.sleep = WatchData.tidy(data.sleep, in: range)
        for time in stride(from: 2700, to: range.duration, by: 900) {
            data.respiratoryRate.append(Reading(date: range.start + time, value: random.next(in: 13...17).rounded()))
        }
        for time in stride(from: 0, to: range.duration, by: 300) {
            data.heartRate.append(Reading(date: range.start + time, value: random.next(in: 50...64).rounded()))
        }
        for time in stride(from: 1800, to: range.duration, by: 1800) {
            data.spo2.append(Reading(date: range.start + time, value: random.next(in: 93...98).rounded()))
        }
        for time in stride(from: 3600, to: range.duration, by: 7200) {
            data.variability.append(Reading(date: range.start + time, value: random.next(in: 35...60).rounded()))
        }
        data.wristTemperature = WristTemperature(value: 35.4, earlier: [35.0, 35.1, 35.2, 35.0, 35.2])
        data.hasElevatedDisturbances = false
        return data
    }

    // MARK: Writing

    private static func writeNight(_ start: Date, parts: Int, gapAfter: Int?, isSearched: Bool, stopsNormally: Bool, audio: URL) throws {
        let stamp = start.formatted(Date.ISO8601FormatStyle(dateSeparator: .dash, dateTimeSeparator: .standard, timeSeparator: .omitted))
        let night = Night(folder: Night.root.appending(path: stamp, directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: night.folder, withIntermediateDirectories: true)
        func log(_ date: Date, _ kind: NightEvent.Kind, _ text: String) throws {
            try JSONLines.append(NightEvent(date: date, kind: kind, text: text), to: night.eventsURL)
        }
        try log(start, .start, "Started, mic mode Default. Other audio before we began: playing")
        try log(start, .info, "Discarding audio until other audio has been quiet for 120 s")
        try log(start + 1680, .info, "Other audio stopped")
        try log(start + 1800, .keep, "Keeping audio: other audio stopped")

        var random = Random(seed: 1), date = start + 1800
        for part in 1...parts {
            let chunk = Chunk(file: String(format: "part-%03d.aac", part), start: date)
            try FileManager.default.copyItem(at: audio, to: night.url(of: chunk))
            try JSONLines.append(chunk, to: night.chunksURL)
            if isSearched {
                let result = ChunkResult(windows: windows(part: part, endsInGap: part == gapAfter, random: &random))
                try JSONEncoder().encode(result).write(to: night.resultsURL(of: chunk))
            }
            date += chunkSeconds
            if part == gapAfter {
                try log(date, .problem, "Interrupted by the system (reason 0).")
                date += 240
                try log(date, .problem, "Restarted after interruption.")
            }
        }
        if stopsNormally { try log(date, .stop, "Stopped by user") }
    }

    /// Two stretches of snoring in every third part, breathing in and out every 4 windows. One more is cut off by the gap.
    private static func windows(part: Int, endsInGap: Bool, random: inout Random) -> [Window] {
        stride(from: 0, to: chunkSeconds - Window.length, by: Window.step).enumerated().map { n, offset in
            let isSnoring = (part % 3 == 1 && ((40..<140).contains(n) || (220..<330).contains(n)) || endsInGap && n >= 372) && n % 4 != 3
            return Window(offset: offset,
                          snoring: random.next(in: isSnoring ? 0.62...0.96 : 0.01...0.12),
                          others: [Window.Label(name: "breathing", confidence: 0.2)],
                          level: random.next(in: isSnoring ? -36 ... -27 : -58 ... -52))
        }
    }

    /// Ten minutes of quiet noise with a low rumble every 6 seconds.
    private static func writeAudio(to url: URL) throws {
        let rate = 16_000.0
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        defer { file.close() }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate * 6)),
              let samples = buffer.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
        buffer.frameLength = buffer.frameCapacity
        var random = Random(seed: 3)
        for i in 0..<Int(buffer.frameLength) {
            let time = Double(i) / rate
            let rumble = time < 1.5 ? 0.15 * sin(2 * .pi * 90 * time) * sin(.pi * time / 1.5) : 0
            samples[i] = Float(rumble + random.next(in: -0.002...0.002))
        }
        for _ in 0..<Int(chunkSeconds / 6) { try file.write(from: buffer) }
    }

    /// The same numbers on every launch.
    private struct Random {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next(in range: ClosedRange<Double>) -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Double(state >> 33) / Double(1 << 31) * (range.upperBound - range.lowerBound)
        }
    }
}

/// Opens the screen that `-sampleScreen` names.
struct SampleView: View {
    let model: AppModel
    let screen: SampleNight.Screen
    @State private var report: NightReport?
    @State private var review: Review?
    @State private var position = TimelinePosition()

    var body: some View {
        Group {
            if let report {
                switch screen {
                case .home, .homeNoRing, .recording: ContentView(model: model)
                case .night, .sleep, .landscape, .landscapePicked, .nightEnd, .nightShared: NavigationStack { NightView(model: model, night: report.night) }
                case .timeline, .timelineEnd, .timelineNoRing, .timelineCycles, .timelinePicked, .timelinePlaying:
                    List {
                        let range = DateInterval(start: report.range.lowerBound, end: report.range.upperBound)
                        TimelineView(model: model, report: report, episodes: model.detector.episodes(in: report.slots),
                                     ring: SampleNight.ring(in: range), watch: SampleNight.watch(in: range),
                                     position: $position)
                    }
                case .episodes, .episodesEnd: NavigationStack { EpisodesView(model: model, report: report, episodes: model.detector.episodes(in: report.slots), showOnTimeline: { _ in }, hiddenChanged: {}) }
                case .log: NavigationStack { LogView(events: report.events) }
                case .review: NavigationStack { ReviewView(model: model, report: report, review: $review) }
                }
            } else {
                ProgressView()
            }
        }
        .task {
            guard let night = model.nights.first else { return }
            let loaded = await Task.detached { NightReport.load(night) }.value
            if screen == .recording { model.showSampleRecording() }
            // These show the night outside ContentView, and it has to count as open to be shared.
            if [.night, .sleep, .landscape, .landscapePicked, .nightEnd, .nightShared].contains(screen) { model.path = [loaded.night] }
            if screen == .review {
                var sample = Review(loaded, threshold: 0.5)
                // One of each answer, after a clip that's still to check, so the list opens at the top.
                for (index, answer) in [Review.Answer.snore, .notSnore, .unsure].enumerated() { sample.items[index + 1].answer = answer }
                review = sample
            }
            if screen == .timelinePicked || screen == .timelinePlaying {
                // A minute of the timeline with an episode starting in it.
                position.show(from: loaded.range.lowerBound + 3650, span: 60, in: loaded.range)
                position.selection = loaded.range.lowerBound + 3655
            }
            if screen == .landscape || screen == .landscapePicked {
                let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                scene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { print("Couldn't rotate: \($0)") }
            }
            report = loaded
            // The screens load their own copy of the night and draw the charts after they appear.
            try? await Task.sleep(for: .seconds(3))
            if screen == .nightShared {
                // NightView makes the zip by itself on this screen. Give up after 30 seconds, so a failure shows as it is.
                for _ in 0..<60 where !FileManager.default.fileExists(atPath: loaded.night.exportURL.path) { try? await Task.sleep(for: .seconds(0.5)) }
                try? await Task.sleep(for: .seconds(0.5))
            }
            if [.sleep, .timelineEnd, .timelinePicked, .timelinePlaying, .nightEnd, .nightShared, .episodesEnd].contains(screen) {
                // Rows get their real heights only as they appear, so the first scroll can fall short.
                for _ in 0..<3 {
                    // Sleep is the section after the summary.
                    if screen == .sleep { scroll(toSection: 1) } else { scrollToEnd() }
                    try? await Task.sleep(for: .seconds(0.5))
                }
            }
            if screen == .timelinePlaying, let start = position.selection, let end = position.zoom?.upperBound {
                // Silently, and for longer than a clip lasts.
                model.play(loaded, from: start, to: end, volume: 0)
                while let date = model.playbackDate, date < start + 30 { try? await Task.sleep(for: .seconds(0.05)) }
            }
            try? Data().write(to: SampleNight.readyURL)
        }
    }

    /// A `List` ignores `defaultScrollAnchor`, so these scroll the view behind it.
    private func findScrollView() -> UIScrollView? {
        func find(in view: UIView) -> UIScrollView? {
            view as? UIScrollView ?? view.subviews.lazy.compactMap(find).first
        }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.lazy.compactMap(find).first
    }

    private func scroll(toSection section: Int) {
        guard let list = findScrollView() as? UICollectionView, section < list.numberOfSections else { return }
        list.scrollToItem(at: IndexPath(item: 0, section: section), at: .top, animated: false)
    }

    private func scrollToEnd() {
        guard let found = findScrollView() else { return }
        guard let list = found as? UICollectionView else {
            found.contentOffset.y = max(0, found.contentSize.height + found.adjustedContentInset.bottom - found.bounds.height)
            return
        }
        guard list.numberOfSections > 0 else { return }
        let section = list.numberOfSections - 1
        list.scrollToItem(at: IndexPath(item: list.numberOfItems(inSection: section) - 1, section: section), at: .bottom, animated: false)
    }
}
#endif
