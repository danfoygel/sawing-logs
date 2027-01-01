import AVFAudio
import MediaPlayer

/// Plays a stretch of a night straight from its files. Only two are queued at a time and they're read as they play, so
/// hours take no more memory than seconds.
@MainActor
final class StretchPlayer {
    private let night: Night
    /// What's left to play, counted from when the engine last started.
    private var parts: [Clip.Part]
    private let volume: Float
    /// Called when the end is reached or playing can't go on, but not after `stop()`.
    private let onEnd: (Error?) -> Void

    private var engine = AVAudioEngine()
    private var node = AVAudioPlayerNode()
    private var observers: [NSObjectProtocol] = []
    private var configurationObserver: NSObjectProtocol?
    private var output: AVAudioSession.Port?
    /// Tells this engine's callbacks from those of one that was replaced.
    private var run = 0
    private var next = 0
    private var queued = 0
    private var lastKnown: (date: Date, at: ContinuousClock.Instant)

    /// Starts playing at once. The audio session has to be active already.
    init(_ parts: [Clip.Part], from night: Night, volume: Float = 1, onEnd: @escaping (Error?) -> Void) throws {
        guard let first = parts.first else { throw Clip.Missing() }
        self.night = night
        self.parts = parts
        self.volume = volume
        self.onEnd = onEnd
        lastKnown = (first.start, .now)
        do { try begin() } catch { stop(); throw error }
        observeSession()
        addControls()
    }

    /// The moment of the night being heard.
    var date: Date {
        // Both are nil while the engine isn't running.
        if let rendered = node.lastRenderTime, let time = node.playerTime(forNodeTime: rendered) {
            lastKnown = (Clip.date(after: Double(time.sampleTime) / time.sampleRate, in: parts), .now)
        }
        return lastKnown.date
    }

    func stop() {
        run += 1
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        removeControls()
        endEngine()
    }

    private func begin() throws {
        run += 1
        next = 0
        queued = 0
        engine = AVAudioEngine()
        node = AVAudioPlayerNode()
        engine.attach(node)
        let format = try AVAudioFile(forReading: night.url(of: parts[0].chunk)).processingFormat
        // A file with another sample rate is converted to this one.
        try engine.connectNode(node, to: engine.mainMixerNode, format: format)
        node.volume = volume
        try queueNext()
        try queueNext()
        guard queued > 0 else { throw Clip.Missing() }

        let run = run
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.outputChanged(run) }
        }
        try engine.start()
        try node.playAudio()
        output = Self.currentOutput
        lastKnown = (parts[0].start, .now)
    }

    private func endEngine() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        node.stop()
        engine.stop()
    }

    /// Queues the next part that has any sound in it.
    private func queueNext() throws {
        while next < parts.count {
            let part = parts[next]
            next += 1
            let file = try AVAudioFile(forReading: night.url(of: part.chunk))
            guard let frames = part.frames(in: file) else { continue }
            let run = run
            queued += 1
            node.scheduleSegment(file, startingFrame: frames.lowerBound, frameCount: AVAudioFrameCount(frames.count), at: nil,
                                 completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
                Task { @MainActor in self?.partEnded(run) }
            }
            return
        }
    }

    private func partEnded(_ run: Int) {
        guard run == self.run else { return }
        queued -= 1
        do { try queueNext() } catch { return finish(error) }
        if queued == 0 { finish(nil) }
    }

    private func finish(_ error: Error?) {
        stop()
        onEnd(error)
    }

    /// The engine stops itself when the output changes, for example to AirPods. Goes on from the same moment.
    private func outputChanged(_ run: Int) {
        // It can also be posted for a change that didn't stop the engine.
        guard run == self.run, !engine.isRunning else { return }
        // Headphones were unplugged, and this came before the news of that.
        if Self.currentOutput == .builtInSpeaker, output != .builtInSpeaker { return finish(nil) }
        // Nothing asks for `date` while the screen is off, so it can be old.
        let (date, at) = lastKnown, passed = (ContinuousClock.now - at) / .seconds(1)
        endEngine()
        parts = Clip.parts(parts, from: Clip.date(after: passed, in: Clip.parts(parts, from: date)))
        guard !parts.isEmpty else { return finish(nil) }
        do { try begin() } catch { finish(error) }
    }

    private func observeSession() {
        func on(_ name: Notification.Name, isEnd: @escaping @Sendable (Notification) -> Bool = { _ in true }) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                guard isEnd(note) else { return }
                Task { @MainActor in self?.stoppedFromOutside() }
            })
        }
        on(AVAudioSession.didBecomeInactiveNotification) {
            ($0.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext)?.source != .app
        }
        // Unplugged headphones must not send a bedroom recording to the speaker.
        on(AVAudioSession.routeChangeNotification) {
            $0.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        }
        on(AVAudioSession.mediaServicesWereResetNotification)
    }

    private static var currentOutput: AVAudioSession.Port? { AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType }

    /// It can play for hours and goes on when the phone is locked, so the lock screen and headphones can stop it too.
    private func addControls() {
        for command in Self.stopCommands {
            command.addTarget { @Sendable [weak self] _ in
                Task { @MainActor in self?.stoppedFromOutside() }
                return .success
            }
        }
        // The controls are shown only for something with a title.
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: "Sawing Logs", MPNowPlayingInfoPropertyPlaybackRate: 1.0]
    }

    private func removeControls() {
        for command in Self.stopCommands { command.removeTarget(nil) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private static var stopCommands: [MPRemoteCommand] {
        let center = MPRemoteCommandCenter.shared()
        return [center.pauseCommand, center.stopCommand, center.togglePlayPauseCommand]
    }

    /// Someone or something outside the app stopped it.
    private func stoppedFromOutside() {
        // Stopped already, with this still on its way.
        guard !observers.isEmpty else { return }
        finish(nil)
    }
}
