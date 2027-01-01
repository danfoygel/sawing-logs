import AVFAudio
import Observation
import UIKit

@MainActor @Observable
final class AppModel {
    private(set) var status = Recorder.Status()
    private(set) var isRunning = false
    private(set) var isBusy = false
    private(set) var nights = Night.all()
    private(set) var hasOldTests = FileManager.default.fileExists(atPath: Night.oldTests.path)
    /// Fraction done, for nights being searched for snoring now.
    private(set) var analyzing: [Night.ID: Double] = [:]
    /// Goes up when a night's results change, so open screens reload.
    private(set) var revision = 0
    /// The moment that was asked for, and when the audio playing for it starts.
    private(set) var playing: (anchor: Date, start: Date)?
    var isPlaying: Bool { playing != nil }
    /// Seconds into the clip that's playing. Not observed, so poll it.
    var playbackTime: TimeInterval { player?.currentTime ?? 0 }
    /// The moment being heard, when a stretch of the timeline is playing. Not observed either.
    var playbackDate: Date? { stretch?.date }
    /// The night that's open. Its zip for sharing, a second copy of the audio, goes when it's closed. Screens pushed
    /// on top of the night's, such as the log, aren't in the path, so they leave the zip alone.
    var path: [Night] = [] {
        didSet {
            for night in oldValue where !path.contains(night) { try? FileManager.default.removeItem(at: night.exportURL) }
        }
    }
    let ring = RingCheck()
    var mode = Recorder.Mode.standard
    var message: String?
    /// Used for every night, so nights are compared on the same terms.
    var detector = Detector(startThreshold: UserDefaults.standard.object(forKey: "startThreshold") as? Double ?? 0.5) {
        didSet { UserDefaults.standard.set(detector.startThreshold, forKey: "startThreshold") }
    }

    /// For short clips.
    @ObservationIgnored private var player: AVAudioPlayer?
    /// For stretches of any length.
    @ObservationIgnored private var stretch: StretchPlayer?
    @ObservationIgnored private var playbackEnd: Task<Void, Never>?
    @ObservationIgnored private lazy var recorder = Recorder(chunkSeconds: Self.chunkSeconds) { [weak self] status in
        Task { @MainActor in self?.status = status }
    }

    /// Tests can shorten chunks to check that moving to the next file loses nothing.
    private static var chunkSeconds: Double {
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment["CHUNK_SECONDS"], let value = Double(text) { return value }
        #endif
        return 600
    }

    init() {
        Night.excludeRecordingsFromBackup()
    }

    // MARK: Recording

    func start() async {
        isBusy = true
        defer { isBusy = false }
        stopPlayback()
        guard await AVAudioApplication.requestRecordPermission() else {
            message = "Microphone access is off. Turn it on in Settings > Apps > Sawing Logs."
            return
        }
        let free = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let free, free < 500_000_000 {
            message = "Less than 500 MB is free. A night needs about 150 MB, so make some room first."
            return
        }
        do {
            try await recorder.start(mode: mode)
            isRunning = true
        } catch {
            message = error.localizedDescription
        }
        nights = Night.all()
    }

    func stop() async {
        isBusy = true
        await recorder.stop()
        isRunning = false
        isBusy = false
        nights = Night.all()
        if let night = nights.first { analyze(night) }
    }

    func delete(_ night: Night) {
        stopPlayback()
        do { try night.delete() } catch { message = error.localizedDescription }
        nights = Night.all()
    }

    func deleteOldTests() {
        do { try FileManager.default.removeItem(at: Night.oldTests) } catch { message = error.localizedDescription }
        hasOldTests = FileManager.default.fileExists(atPath: Night.oldTests.path)
    }

    #if DEBUG
    /// Shows the recording screen without using the mic.
    func showSampleRecording() {
        status = Recorder.Status(keeping: true, elapsed: 5400, kept: 3600, lines: nights.first?.events().dropLast().map {
            "\($0.date.formatted(date: .omitted, time: .standard))  \($0.text)"
        } ?? [])
        isRunning = true
    }
    #endif

    // MARK: Finding snores

    func analyze(_ night: Night) {
        guard analyzing[night.id] == nil, !isRunning else { return }
        analyzing[night.id] = 0
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try Analyzer.analyze(night) { fraction in
                        Task { @MainActor in if self.analyzing[night.id] != nil { self.analyzing[night.id] = fraction } }
                    }
                }.value
            } catch {
                if nights.contains(night) { message = "Finding snores stopped: \(error.localizedDescription)" }
            }
            analyzing[night.id] = nil
            revision += 1
            if analyzing.isEmpty { UIApplication.shared.isIdleTimerDisabled = false }
        }
    }

    // MARK: Playback

    func play(_ report: NightReport, around date: Date, before: TimeInterval, after: TimeInterval) {
        guard !isRunning else { return }
        stopPlayback()
        do {
            let piece = try Clip.read(from: report.night, chunks: report.chunks, around: date, before: before, after: after)
            let url = try Clip.write(piece)
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.play()
            self.player = player
            playing = (date, piece.start)
            playbackEnd = Task {
                try? await Task.sleep(for: .seconds(player.duration + 0.1))
                if !Task.isCancelled { stopPlayback() }
            }
        } catch {
            message = error.localizedDescription
        }
    }

    /// Plays until `end`, or the next gap if that's sooner.
    func play(_ report: NightReport, from start: Date, to end: Date, volume: Float = 1) {
        guard !isRunning else { return }
        stopPlayback()
        do {
            let parts = try Clip.parts(of: report.chunks, around: start, from: start, to: end)
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            stretch = try StretchPlayer(parts, from: report.night, volume: volume) { [weak self] error in
                self?.stopPlayback()
                if let error { self?.message = error.localizedDescription }
            }
            playing = (start, parts[0].start)
        } catch {
            message = error.localizedDescription
        }
    }

    func stopPlayback() {
        playbackEnd?.cancel()
        guard player != nil || stretch != nil else { return }
        player?.stop()
        player = nil
        stretch?.stop()
        stretch = nil
        playing = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
