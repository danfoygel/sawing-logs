import SwiftUI

struct NightView: View {
    @Bindable var model: AppModel
    let night: Night
    @State private var report: NightReport?
    @State private var ring = RingData()
    @State private var ringMessage: String?
    @State private var review: Review?
    @State private var reviewing = false
    @State private var confirmingDelete = false
    @State private var export: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if let report {
                if let fraction = model.analyzing[night.id] {
                    Section { ProgressView(value: fraction) { Text("Finding snores. Keep the app open.") } }
                } else if !report.isAnalyzed {
                    Section { Button("Find snores") { model.analyze(night) } }
                }
                let episodes = model.detector.episodes(in: report.slots)
                summary(report, episodes)
                Section("Timeline") {
                    TimelineView(model: model, report: report, episodes: episodes, ring: ring)
                    if let ringMessage { Text(ringMessage).font(.footnote).foregroundStyle(.secondary) }
                }
                if report.isAnalyzed, !report.slots.isEmpty {
                    detection(report, episodes)
                    accuracy(report)
                }
                gaps(report)
                Section {
                    NavigationLink("Log") { LogView(events: report.events) }
                    if let export { ShareLink("Share night (audio and logs)", item: export) }
                    else { Button("Prepare to share") { prepareExport() } }
                    Button("Delete this night", role: .destructive) { confirmingDelete = true }
                        .confirmationDialog("Delete this night's audio, logs and results?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                            Button("Delete", role: .destructive) { model.delete(night); dismiss() }
                        }
                } footer: { Text("Not a medical device. This shows what was recorded and doesn't diagnose anything.") }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(report?.range.lowerBound.formatted(date: .abbreviated, time: .shortened) ?? "Night")
        .navigationBarTitleDisplayMode(.inline)
        .reportsBugs()
        .task(id: model.revision) {
            let loaded = await Task.detached { NightReport.load(night) }.value
            report = loaded
            if review == nil, let data = try? Data(contentsOf: night.reviewURL) { review = try? JSONDecoder().decode(Review.self, from: data) }
            await loadRing(loaded)
        }
        .sheet(isPresented: $reviewing) {
            if let report { ReviewView(model: model, report: report, review: $review) }
        }
        // A zip is a snapshot of the night, so new results make it stale.
        .onChange(of: model.revision) { export = nil }
        .onDisappear { model.stopPlayback() }
    }

    private func summary(_ report: NightReport, _ episodes: [Episode]) -> some View {
        Section("Summary") {
            if let coverage = report.coverage {
                LabeledContent("Recorded", value: "\(coverage.recorded.clock) (\(coverage.fraction.percent))")
                LabeledContent("Longest gap", value: coverage.longestGap > 0 ? coverage.longestGap.clock : "None")
                LabeledContent("Recording check", value: coverage.passes ? "Pass" : "Not passed")
                if !coverage.stoppedNormally {
                    Text("The app closed before Stop was tapped. Anything after \(coverage.end.formatted(date: .omitted, time: .shortened)) wasn't recorded.")
                        .font(.footnote).foregroundStyle(.red)
                }
                if report.isAnalyzed {
                    LabeledContent("Snoring", value: snoringTotal(episodes, in: coverage))
                    if let loudest = episodes.map(\.loudest).max() {
                        LabeledContent("Loudest snoring", value: loudest.formatted(.number.precision(.fractionLength(0))) + " dBFS")
                    }
                }
            } else {
                Text("No audio was kept.")
            }
            if let low = ring.spo2.map(\.value).min(), let high = ring.spo2.map(\.value).max() {
                LabeledContent("SpO2 range", value: "\(low.formatted(.number.precision(.fractionLength(0))))–\(high.formatted(.number.precision(.fractionLength(0))))%")
            }
            if let low = ring.heartRate.map(\.value).min(), let high = ring.heartRate.map(\.value).max() {
                LabeledContent("Heart rate range", value: "\(low.formatted(.number.precision(.fractionLength(0))))–\(high.formatted(.number.precision(.fractionLength(0)))) bpm")
            }
            if ring.skipped > 0 { Text("\(ring.skipped) empty ring readings left out.").font(.footnote).foregroundStyle(.secondary) }
        }
    }

    /// Total snoring and its share of the recording. Unlike the number of episodes, it never falls as the threshold is lowered.
    private func snoringTotal(_ episodes: [Episode], in coverage: Coverage) -> String {
        let snoring = episodes.map(\.snoringSeconds).reduce(0, +)
        return "\(snoring.clock) (\((coverage.recorded > 0 ? snoring / coverage.recorded : 0).percent))"
    }

    private func detection(_ report: NightReport, _ episodes: [Episode]) -> some View {
        Section {
            VStack(alignment: .leading) {
                Text("Confidence needed: \(model.detector.startThreshold.percent)")
                Slider(value: $model.detector.startThreshold, in: 0.05...0.95, step: 0.05) { Text("Confidence needed") }
            }
            NavigationLink {
                EpisodesView(model: model, report: report, episodes: episodes)
            } label: {
                VStack(alignment: .leading) {
                    Text("Episodes")
                    if let coverage = report.coverage {
                        Text("Snoring \(snoringTotal(episodes, in: coverage)) of recording")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        } header: { Text("Detection") } footer: {
            Text("Lower finds more snoring but makes more mistakes. This applies to every night and never changes the recordings.")
        }
    }

    private func accuracy(_ report: NightReport) -> some View {
        Section {
            if let review {
                let score = review.score(threshold: model.detector.startThreshold)
                LabeledContent("Snores caught", value: score.caught?.percent ?? "No snores marked yet")
                LabeledContent("Detections correct", value: score.correct?.percent ?? "No detections checked yet")
                LabeledContent("Clips checked", value: "\(review.items.count { $0.answer != nil }) of \(review.items.count)")
                if review.next != nil { Button("Continue") { reviewing = true } }
            } else {
                Button("Check by ear") {
                    review = Review(windows: report.slots.map { ($0.start.addingTimeInterval(-Window.step / 2), $0.snoring) }, threshold: model.detector.startThreshold)
                    reviewing = true
                }
            }
        } header: { Text("Accuracy") } footer: {
            Text("Plays up to 150 three-second clips without saying what the app decided. The results are estimates. Aim for 80% on both.")
        }
    }

    @ViewBuilder private func gaps(_ report: NightReport) -> some View {
        if let gaps = report.coverage?.gaps, !gaps.isEmpty {
            Section("Gaps") {
                ForEach(gaps, id: \.self) { gap in
                    VStack(alignment: .leading) {
                        Text("\(gap.start.formatted(date: .omitted, time: .standard)), \(gap.seconds.clock)")
                        Text(gap.reason ?? "Unexplained").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func loadRing(_ report: NightReport) async {
        do {
            ring = try await HealthReader().read(DateInterval(start: report.range.lowerBound, end: report.range.upperBound))
            // Health never reveals whether reading was refused.
            ringMessage = ring.isEmpty ? "No ring readings found. Sync the ring in ViHealth, then open this night again. If it's synced, check that Sawing Logs may read oxygen and heart rate in the Health app." : nil
        } catch {
            ringMessage = "Couldn't read Health: \(error.localizedDescription)"
        }
    }

    private func prepareExport() {
        let revision = model.revision
        Task {
            do {
                let zip = try await Task.detached {
                    var output: Result<URL, Error> = .failure(CocoaError(.fileWriteUnknown))
                    var coordination: NSError?
                    // Reading a folder "for uploading" hands back a temporary zip of it.
                    NSFileCoordinator().coordinate(readingItemAt: night.folder, options: .forUploading, error: &coordination) { zip in
                        output = Result {
                            let target = night.exportURL
                            try? FileManager.default.removeItem(at: target)
                            try FileManager.default.copyItem(at: zip, to: target)
                            return target
                        }
                    }
                    if let coordination { throw coordination }
                    return try output.get()
                }.value
                // The night may have been closed, or have changed, while the zip was being made.
                if model.path.contains(night), revision == model.revision { export = zip }
                else { try? FileManager.default.removeItem(at: zip) }
            } catch { model.message = error.localizedDescription }
        }
    }
}

struct LogView: View {
    let events: [NightEvent]
    var body: some View {
        List(Array(events.enumerated()), id: \.offset) { _, event in
            Text("\(event.date.formatted(date: .omitted, time: .standard))  \(event.text)")
                .font(.footnote.monospaced())
                .foregroundStyle(event.kind == .problem ? .red : .primary)
        }
        .navigationTitle("Log")
        .reportsBugs()
    }
}

struct EpisodesView: View {
    let model: AppModel
    let report: NightReport
    let episodes: [Episode]
    var body: some View {
        List(episodes) { episode in
            Button {
                model.play(report, around: episode.start, before: 3, after: min(60, episode.end.timeIntervalSince(episode.start)) + 3)
            } label: {
                VStack(alignment: .leading) {
                    Text("\(episode.start.formatted(date: .omitted, time: .standard)), \(episode.end.timeIntervalSince(episode.start).clock)")
                    Text("Up to \(episode.peakConfidence.percent) confident, \(episode.loudest.formatted(.number.precision(.fractionLength(0)))) dBFS")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Episodes")
        .reportsBugs()
        .toolbar { if model.isPlaying { Button("Stop", systemImage: "stop.fill") { model.stopPlayback() } } }
        .onDisappear { model.stopPlayback() }
    }
}

struct ReviewView: View {
    let model: AppModel
    let report: NightReport
    @Binding var review: Review?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                if let review, let index = review.next {
                    Text("Clip \(index + 1) of \(review.items.count)").font(.headline)
                    Text("Is there snoring in this clip?")
                    Button("Play again", systemImage: "play.fill") { play() }
                    HStack {
                        Button("Snore") { answer(.snore) }.buttonStyle(.borderedProminent)
                        Button("Not a snore") { answer(.notSnore) }.buttonStyle(.borderedProminent)
                    }
                    Button("Can't tell") { answer(.unsure) }
                } else {
                    Text("All clips checked")
                }
            }
            .controlSize(.large)
            .padding()
            .toolbar { Button("Done") { dismiss() } }
            .reportsBugs()
            .onAppear(perform: play)
            .onDisappear { model.stopPlayback() }
        }
    }

    private func play() {
        guard let review, let index = review.next else { return }
        model.play(report, around: review.items[index].start.addingTimeInterval(Window.length / 2), before: Window.length / 2, after: Window.length / 2)
    }

    private func answer(_ answer: Review.Answer) {
        guard let index = review?.next else { return }
        review?.items[index].answer = answer
        do { try JSONEncoder().encode(review).write(to: report.night.reviewURL, options: .atomic) }
        catch { model.message = error.localizedDescription }
        play()
    }
}
