import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel
    @State private var confirmingOldTests = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack(path: $model.path) {
            List {
                if model.isRunning { recording } else { ready }
            }
            .navigationTitle("Sawing Logs")
            // Looks for the ring only while the start screen is showing.
            .onChange(of: scenePhase == .active && !model.isRunning && model.path.isEmpty, initial: true) { _, isShowing in
                if isShowing { model.ring.start() } else { model.ring.stop() }
            }
            #if DEBUG
            .task(id: scenePhase == .active && !model.isRunning) {
                if scenePhase == .active, !model.isRunning { await HealthFiles.keepSaved(threshold: model.detector.startThreshold) }
            }
            #endif
            .reportsBugs()
            .navigationDestination(for: Night.self) { NightView(model: model, night: $0) }
            .alert("Problem", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
                Button("OK") {}
            } message: { Text(model.message ?? "") }
        }
    }

    @ViewBuilder private var recording: some View {
        Section {
            LabeledContent("Audio", value: model.status.keeping ? "Recording" : "Waiting for other audio to stop")
            LabeledContent("Recorded", value: model.status.kept.clock)
            LabeledContent("Since Start", value: model.status.elapsed.clock)
            Button("Stop", role: .destructive) { Task { await model.stop() } }.disabled(model.isBusy)
        } footer: {
            Text("Lock the phone and leave it charging. Don't swipe the app away: that ends the recording.")
        }
        Section("Log") {
            ForEach(Array(model.status.lines.enumerated().reversed()), id: \.offset) {
                Text($0.element).font(.footnote.monospaced())
            }
        }
    }

    @ViewBuilder private var ready: some View {
        Section {
            Picker("Mic mode", selection: $model.mode) {
                ForEach(Recorder.Mode.allCases, id: \.self) { Text($0.rawValue) }
            }
            Button("Start") { Task { await model.start() } }.disabled(model.isBusy)
        } footer: {
            Text("If you fall asleep to audio, play it first, then tap Start. Nothing is kept until other audio has been quiet for 2 minutes, or 32 minutes have passed since Start.")
        }
        RingSection(ring: model.ring)
        Section("Nights") {
            if model.nights.isEmpty { Text("None yet").foregroundStyle(.secondary) }
            ForEach(model.nights) { night in
                NavigationLink(value: night) { NightRow(model: model, night: night) }
            }
        }
        if model.hasOldTests {
            Section {
                Button("Delete old test recordings", role: .destructive) { confirmingOldTests = true }
                    .confirmationDialog("Delete the recordings and logs from the first test app?", isPresented: $confirmingOldTests, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) { model.deleteOldTests() }
                    }
            }
        }
    }
}

private struct RingSection: View {
    let ring: RingCheck

    var body: some View {
        Section {
            if ring.state == .notAsked {
                Button("Check for O2Ring") { ring.ask() }
            } else {
                LabeledContent("O2Ring", value: value)
            }
        } footer: {
            if let note { Text(note) }
        }
    }

    private var value: String {
        switch ring.state {
        case .notAsked, .searching: "Looking"
        case .refused: "No Bluetooth access"
        case .bluetoothOff: "Bluetooth is off"
        case .unavailable: "Bluetooth unavailable"
        case .notFound: "Not found"
        case .nearby: "Nearby"
        case .connected: "Connected"
        }
    }

    private var note: String? {
        switch ring.state {
        case .refused: "Turn on Bluetooth in Settings > Apps > Sawing Logs."
        case .notFound: "Put the ring on to wake it, and keep it close to the phone. If its screen shows it's recording, trust that: it may not show up here."
        case .nearby, .connected: "This can't tell whether the ring is on your finger or recording. Check its screen."
        case .notAsked, .bluetoothOff, .unavailable, .searching: nil
        }
    }
}

private struct NightRow: View {
    let model: AppModel
    let night: Night
    @State private var report: NightReport?

    var body: some View {
        VStack(alignment: .leading) {
            Text(report?.range.lowerBound.formatted(date: .abbreviated, time: .shortened) ?? " ")
            if let fraction = model.analyzing[night.id] {
                ProgressView(value: fraction) { Text("Finding snores").font(.footnote) }
            } else {
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .task(id: model.revision) {
            report = await Task.detached { NightReport.load(night) }.value
        }
    }

    private var detail: String {
        guard let report else { return " " }
        guard let coverage = report.coverage else { return "No audio was kept" }
        guard report.isAnalyzed else { return "Recorded \(coverage.recorded.clock), not searched yet" }
        let snoring = model.detector.episodes(in: report.slots).map(\.snoringSeconds).reduce(0, +)
        return "Recorded \(coverage.recorded.clock), snoring \(snoring.clock)"
    }
}

extension TimeInterval {
    var clock: String { Duration.seconds(self).formatted(.time(pattern: .hourMinuteSecond)) }
}

extension Double {
    var percent: String { formatted(.percent.precision(.fractionLength(0))) }
}
