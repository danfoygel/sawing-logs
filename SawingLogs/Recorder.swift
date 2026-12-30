import Accelerate
import AVFAudio
import Foundation
import UIKit

/// Runs the mic alongside other audio. All mutable state is confined to `queue`.
final class Recorder: @unchecked Sendable {
    struct Status: Sendable {
        var keeping = false
        var otherAudioPlaying = false
        var elapsed: TimeInterval = 0
        var kept: TimeInterval = 0
        var lines: [String] = []
    }

    enum Mode: String, CaseIterable, Sendable {
        case standard = "Default"
        case measurement = "Measurement"
        var session: AVAudioSession.Mode { self == .standard ? .default : .measurement }
    }

    private struct Event: Sendable {
        let deactivation: AVAudioSession.DeactivationContext?
        let routeReason: UInt?
    }

    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private let queue = DispatchQueue(label: "SawingLogs.recorder")
    private let onStatus: @Sendable (Status) -> Void
    private var session: AVAudioSession { .sharedInstance() }

    private var engine: AVAudioEngine?
    private var timer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    private var night: Night?
    private var gate = AudioGate(playingAtStart: false)
    private var file: AVAudioFile?
    private var fileFrames = 0
    private var nextSampleTime: AVAudioFramePosition?
    private var part = 0
    private let chunkSeconds: Double
    private var mode = Mode.standard
    private var status = Status()

    private let clock = ContinuousClock()
    private var startedAt = ContinuousClock.now
    private var lastPoll = ContinuousClock.now
    private var lastBuffer = ContinuousClock.now
    private var lastRestart = ContinuousClock.now
    private var lastSummary = ContinuousClock.now
    private var interrupted = false
    private var lastWriteError = ContinuousClock.now - .seconds(3600)
    private var lastPower = ContinuousClock.now
    private var secondsHeard = 0.0
    private var peak: Float = 0

    init(chunkSeconds: Double = 600, onStatus: @escaping @Sendable (Status) -> Void) {
        self.chunkSeconds = chunkSeconds
        self.onStatus = onStatus
    }

    func start(mode: Mode) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { done.resume(with: Result { try self.begin(mode: mode) }) }
        }
    }

    func stop() async {
        await withCheckedContinuation { done in
            queue.async {
                if self.night != nil { self.log("Stopped by user", .stop) }
                self.end()
                done.resume()
            }
        }
    }

    // MARK: - Start and stop (on queue)

    private func begin(mode: Mode) throws {
        guard night == nil else { return }
        // Read this first: activating our session might itself silence the other app.
        let playing = session.isOtherAudioPlaying
        night = try Night.create()
        self.mode = mode
        status = Status(otherAudioPlaying: playing)
        gate = AudioGate(playingAtStart: playing)
        part = 0
        interrupted = false
        startedAt = clock.now
        lastPoll = startedAt
        lastSummary = startedAt
        lastPower = startedAt
        secondsHeard = 0
        peak = 0
        log("Started, mic mode \(mode.rawValue). Other audio before we began: \(playing ? "playing" : "none")", .start)
        logPower()
        do {
            try startEngine()
        } catch {
            log("Could not start: \(error.localizedDescription)", .problem)
            end()
            throw error
        }
        log("Other audio just after we began: \(session.isOtherAudioPlaying ? "playing" : "none")")
        if let reason = gate.keeping { log("Keeping audio: \(reason.rawValue)", .keep) }
        else { log("Discarding audio until other audio has been quiet for \(Int(gate.quietNeeded)) s") }
        observe()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.resume()
        self.timer = timer
        publish()
    }

    private func end() {
        timer?.cancel()
        timer = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        stopEngine()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        night = nil
    }

    private func startEngine() throws {
        // mixWithOthers keeps a podcast or radio app playing. The A2DP option keeps AirPods as the output
        // without using their microphone.
        try session.setCategory(.playAndRecord, mode: mode.session,
                                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
        try session.setActive(true)
        if let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try session.setPreferredInput(mic)
        }

        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Problem("No microphone input is available") }
        try engine.inputNode.installAudioTap(onBus: 0, bufferSize: 4800, format: format) { [weak self] buffer, when in
            let arrived = Date(), sampleTime = when.isSampleTimeValid ? when.sampleTime : nil
            guard let self else { return }
            self.queue.async {
                guard let mono = Self.monoCopy(of: AVAudioPCMBuffer(copying: buffer)) else { return }
                self.consume(mono, arrived: arrived, sampleTime: sampleTime)
            }
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
        interrupted = false
        lastBuffer = clock.now
        lastRestart = clock.now
        log("Mic on. \(route)")
    }

    private func stopEngine() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        closeFile()
    }

    private func restart(because reason: String) {
        guard night != nil else { return }
        stopEngine()
        lastRestart = clock.now
        do {
            try startEngine()
            log("Restarted after \(reason).", .problem)
        } catch {
            log("Restart failed after \(reason): \(error.localizedDescription).", .problem)
        }
    }

    // MARK: - Audio (on queue)

    private func consume(_ buffer: AVAudioPCMBuffer, arrived: Date, sampleTime: AVAudioFramePosition?) {
        guard night != nil, let samples = buffer.floatChannelData?[0] else { return }
        let rate = buffer.format.sampleRate, frames = Int(buffer.frameLength)
        lastBuffer = clock.now
        secondsHeard += Double(frames) / rate
        var loudest: Float = 0
        vDSP_maxmgv(samples, 1, &loudest, vDSP_Length(frames))
        peak = max(peak, loudest)

        // A jump in the mic's own clock means sound was lost. Start a new file so the gap is visible.
        if let sampleTime {
            if let expected = nextSampleTime, abs(Double(sampleTime - expected)) > rate / 4 {
                if gate.keeping != nil {
                    log(String(format: "The mic skipped %.1f s.", Double(sampleTime - expected) / rate), .problem)
                }
                closeFile()
            }
            nextSampleTime = sampleTime + AVAudioFramePosition(frames)
        }

        guard gate.keeping != nil else { return }
        do {
            if let file, file.processingFormat.sampleRate != rate || Double(fileFrames) >= chunkSeconds * rate { closeFile() }
            if file == nil { try openFile(sampleRate: rate, start: arrived.addingTimeInterval(-Double(frames) / rate)) }
            try file?.write(from: buffer)
            fileFrames += frames
            status.kept += Double(frames) / rate
        } catch {
            closeFile()
            if seconds(from: lastWriteError, to: clock.now) > 60 {
                lastWriteError = clock.now
                log("Saving audio failed: \(error.localizedDescription).", .problem)
            }
        }
    }

    /// AAC in a plain ADTS stream: unlike .m4a or .caf, it stays readable if the app is killed.
    private func openFile(sampleRate: Double, start: Date) throws {
        guard let night else { return }
        part += 1
        let name = String(format: "part-%03d.aac", part)
        file = try AVAudioFile(
            forWriting: night.folder.appending(path: name),
            settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000],
            commonFormat: .pcmFormatFloat32, interleaved: false)
        fileFrames = 0
        try JSONLines.append(Chunk(file: name, start: start), to: night.chunksURL)
    }

    private func closeFile() {
        file?.close()
        file = nil
        nextSampleTime = nil
    }

    private static func monoCopy(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let source = buffer.floatChannelData, buffer.frameLength > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1),
              let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
              let target = copy.floatChannelData else { return nil }
        copy.frameLength = buffer.frameLength
        var one: Float = 1
        vDSP_vsmul(source[0], buffer.stride, &one, target[0], 1, vDSP_Length(buffer.frameLength))
        return copy
    }

    // MARK: - Watching (on queue)

    private func poll() {
        let now = clock.now
        let sinceLast = seconds(from: lastPoll, to: now)
        if sinceLast > 5 { log("The app was paused for \(Int(sinceLast)) s.", .problem) }
        lastPoll = now

        let playing = session.isOtherAudioPlaying
        if playing != status.otherAudioPlaying {
            log("Other audio \(playing ? "started" : "stopped")")
            status.otherAudioPlaying = playing
        }
        status.elapsed = seconds(from: startedAt, to: now)
        if gate.update(at: status.elapsed, otherAudioPlaying: playing), let reason = gate.keeping {
            log("Keeping audio: \(reason.rawValue)", .keep)
        }

        let silence = seconds(from: lastBuffer, to: now)
        if silence > 5, seconds(from: lastRestart, to: now) > 30 {
            log("No sound from the mic for \(Int(silence)) s\(interrupted ? " (interrupted)" : "").", .problem)
            restart(because: "missing sound data")
        }

        let sinceSummary = seconds(from: lastSummary, to: now)
        if sinceSummary >= 300 {
            let level = peak > 0 ? String(format: "%.0f dBFS", 20 * log10(peak)) : "none"
            log(String(format: "Mic delivered %.0f of the last %.0f s, peak ", secondsHeard, sinceSummary) + level)
            secondsHeard = 0
            peak = 0
            lastSummary = now
        }
        if seconds(from: lastPower, to: now) >= 300 {
            lastPower = now
            logPower()
        }
        publish()
    }

    private func logPower() {
        Task { @MainActor in
            UIDevice.current.isBatteryMonitoringEnabled = true
            let level = Int((UIDevice.current.batteryLevel * 100).rounded())
            let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
            let heat = switch ProcessInfo.processInfo.thermalState {
            case .nominal: "normal"
            case .fair: "slightly warm"
            case .serious: "hot"
            case .critical: "very hot"
            @unknown default: "unknown"
            }
            self.queue.async {
                guard self.night != nil else { return }
                self.log("Battery \(level)%, \(charging ? "charging" : "not charging"), temperature \(heat)")
            }
        }
    }

    private func observe() {
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ handle: @escaping @Sendable (Recorder, Event) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                let event = Event(
                    deactivation: note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext,
                    routeReason: note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                guard let self else { return }
                self.queue.async { if self.night != nil { handle(self, event) } }
            })
        }
        on(AVAudioSession.didBecomeInactiveNotification) { me, event in
            guard event.deactivation?.source != .app else { return }
            me.interrupted = true
            let reason = event.deactivation?.interruptionContext.map { "reason \($0.reason.rawValue)" } ?? "no reason given"
            me.log("Interrupted by the system (\(reason)).", .problem)
        }
        on(AVAudioSession.resumptionRecommendationNotification) { me, _ in
            me.log("Interruption ended")
            me.restart(because: "interruption")
        }
        on(AVAudioSession.routeChangeNotification) { me, event in
            me.log("Route changed (reason \(event.routeReason.map(String.init) ?? "unknown")). \(me.route)")
        }
        on(AVAudioSession.mediaServicesWereResetNotification) { me, _ in
            me.restart(because: "media services reset")
        }
        on(.AVAudioEngineConfigurationChange) { me, _ in
            // Our own restart can post this too, so act only if the engine really stopped.
            if me.engine?.isRunning != true, !me.interrupted { me.restart(because: "audio configuration change") }
        }
    }

    private var route: String {
        let input = session.currentRoute.inputs.map(\.portName).joined(separator: ", ")
        let output = session.currentRoute.outputs.map(\.portName).joined(separator: ", ")
        return "In: \(input.isEmpty ? "none" : input). Out: \(output.isEmpty ? "none" : output)."
    }

    private func log(_ text: String, _ kind: NightEvent.Kind = .info) {
        let event = NightEvent(date: Date(), kind: kind, text: text)
        status.lines.append("\(event.date.formatted(date: .omitted, time: .standard))  \(text)")
        if let night { try? JSONLines.append(event, to: night.eventsURL) }
    }

    private func publish() {
        status.keeping = gate.keeping != nil
        onStatus(status)
    }

    private func seconds(from a: ContinuousClock.Instant, to b: ContinuousClock.Instant) -> TimeInterval {
        a.duration(to: b) / .seconds(1)
    }
}
