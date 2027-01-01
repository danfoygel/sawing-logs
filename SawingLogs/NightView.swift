import SwiftUI

struct NightView: View {
    let model: AppModel
    let night: Night
    @State private var report: NightReport?
    @State private var ring = RingData()
    @State private var ringMessage: String?
    @State private var watch = WatchData()
    @State private var watchMessage: String?
    @State private var review: Review?
    @State private var confirmingDelete = false
    @State private var export: URL?
    @State private var exportSummary = ""
    @State private var isExporting = false
    /// Goes up when hiding episodes changes the night's folder.
    @State private var hiddenRevision = 0
    @State private var position = TimelinePosition()
    /// The stacked charts' height, to keep their place in the list while they're covered.
    @State private var chartsHeight: CGFloat = 0
    /// Compact on an iPhone in landscape only.
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollViewReader { scroll in list(scroll) }
    }

    private var isLandscape: Bool { verticalSizeClass == .compact }

    private func list(_ scroll: ScrollViewProxy) -> some View {
        let episodes = report.map { model.detector.episodes(in: $0.slots) } ?? []
        return List {
            if let report {
                if let fraction = model.analyzing[night.id] {
                    Section { ProgressView(value: fraction) { Text("Finding snores. Keep the app open.") } }
                } else if !report.isAnalyzed {
                    Section { Button("Find snores") { model.analyze(night) } }
                }
                summary(report, episodes)
                SleepSection(report: report, detector: model.detector, watch: watch, message: watchMessage)
                Section("Timeline") {
                    Group {
                        if isLandscape {
                            // Not drawn while the combined chart covers it.
                            Color.clear.frame(height: chartsHeight)
                        } else {
                            TimelineView(model: model, report: report, episodes: episodes, ring: ring, watch: watch, position: $position)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chartsHeight = $0 }
                        }
                    }
                    .id("timeline")
                    if let ringMessage { Text(ringMessage).font(.footnote).foregroundStyle(.secondary) }
                }
                if report.isAnalyzed, !report.slots.isEmpty {
                    detection(report, episodes, scroll)
                    accuracy(report)
                }
                gaps(report)
                Section {
                    NavigationLink("Log") { LogView(events: report.events) }
                    if let export {
                        ShareLink("Share night (audio, logs and Health readings)", item: export)
                        Text(exportSummary).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Button(isExporting ? "Preparing…" : "Prepare to share") { prepareExport(report) }.disabled(isExporting)
                    }
                    Button("Delete this night", role: .destructive) { confirmingDelete = true }
                        .confirmationDialog("Delete this night's audio, logs and results?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                            Button("Delete", role: .destructive) { model.delete(night); dismiss() }
                        }
                } footer: { Text("Not a medical device. This shows what was recorded and doesn't diagnose anything.") }
            } else {
                ProgressView()
            }
        }
        // Over the list rather than in place of it, so the list keeps its place and the screens opened from it stay open.
        .accessibilityHidden(isLandscape)
        .overlay {
            if isLandscape, let report {
                TimelineView(model: model, report: report, episodes: episodes, ring: ring, watch: watch, position: $position, isCombined: true)
                    .padding(.horizontal).padding(.top, 6)
                    .background(Color(.systemBackground))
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
            await loadWatch(loaded)
            #if DEBUG
            if SampleNight.screen == .nightShared { prepareExport(loaded) }
            if SampleNight.screen == .landscapePicked {
                // An hour in the middle of the night, with a moment picked in an episode.
                position.show(from: loaded.range.lowerBound + 7200, span: 3600, in: loaded.range)
                position.selection = loaded.range.lowerBound + 9153
            }
            #endif
        }
        // A zip is a snapshot of the night, so new results or hidden episodes make it stale.
        .onChange(of: [model.revision, hiddenRevision]) { export = nil }
        .onChange(of: model.detector) { export = nil }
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
                    HeatmapView(report: report, detector: model.detector)
                }
            } else {
                Text("No audio was kept.")
            }
            // The Watch measures far less often, so it only stands in when there's nothing from the ring.
            if let range = ring.spo2.valueRange { LabeledContent("SpO2 range", value: "\(range)%") }
            else if let range = watch.spo2.valueRange { LabeledContent("SpO2 range (Watch)", value: "\(range)%") }
            if let range = ring.heartRate.valueRange { LabeledContent("Heart rate range", value: "\(range) bpm") }
            else if let range = watch.heartRate.valueRange { LabeledContent("Heart rate range (Watch)", value: "\(range) bpm") }
            if ring.skipped > 0 { Text("\(ring.skipped) empty ring readings left out.").font(.footnote).foregroundStyle(.secondary) }
        }
    }

    /// Total snoring and its share of the recording. Unlike the number of episodes, it never falls as the threshold is lowered.
    private func snoringTotal(_ episodes: [Episode], in coverage: Coverage) -> String {
        let snoring = episodes.map(\.snoringSeconds).reduce(0, +)
        return "\(snoring.clock) (\((coverage.recorded > 0 ? snoring / coverage.recorded : 0).percent))"
    }

    private func detection(_ report: NightReport, _ episodes: [Episode], _ scroll: ScrollViewProxy) -> some View {
        Section {
            NavigationLink {
                EpisodesView(model: model, report: report, episodes: episodes, showOnTimeline: { episode in
                    position.show(episode, in: report.range)
                    scroll.scrollTo("timeline", anchor: .top)
                }, hiddenChanged: { hiddenRevision += 1 })
            } label: {
                VStack(alignment: .leading) {
                    Text("Episodes")
                    if let coverage = report.coverage {
                        Text("Snoring \(snoringTotal(episodes, in: coverage)) of recording")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        } header: { Text("Detection") }
    }

    private func accuracy(_ report: NightReport) -> some View {
        Section {
            if let review {
                let score = review.score(threshold: model.detector.startThreshold)
                LabeledContent("Snores caught", value: score.caught?.percent ?? "No snores marked yet")
                LabeledContent("Detections correct", value: score.correct?.percent ?? "No detections checked yet")
            }
            NavigationLink {
                ReviewView(model: model, report: report, review: $review)
            } label: {
                LabeledContent("Check by ear", value: review.map { "\($0.checked) of \($0.items.count)" } ?? "")
            }
        } header: { Text("Accuracy") } footer: {
            Text("Lists up to 150 three-second clips to mark, and sets the confidence needed to count as snoring. Lower finds more snoring but makes more mistakes. It applies to every night and never changes the recordings. The results are estimates. Aim for 80% on both.")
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
            ring = try await HealthReader().readRing(DateInterval(start: report.range.lowerBound, end: report.range.upperBound))
            // Health never reveals whether reading was refused.
            ringMessage = ring.isEmpty ? "No ring readings found. Sync the ring in ViHealth, then open this night again. If it's synced, check that Sawing Logs may read oxygen and heart rate in the Health app." : nil
        } catch {
            ringMessage = "Couldn't read Health: \(error.localizedDescription)"
        }
    }

    private func loadWatch(_ report: NightReport) async {
        do {
            watch = try await HealthReader().readWatch(DateInterval(start: report.range.lowerBound, end: report.range.upperBound))
            watchMessage = if watch.isEmpty {
                "No Apple Watch data found. If you wore it, give it time to reach the iPhone, then open this night again. Also check that Sawing Logs may read sleep in the Health app."
            } else if watch.sleep.isEmpty {
                "No sleep stages found. The Watch needs Track Sleep with Apple Watch turned on, and can add the stages some time after you wake up."
            } else { nil }
        } catch {
            watchMessage = "Couldn't read Health: \(error.localizedDescription)"
        }
    }

    private func prepareExport(_ report: NightReport) {
        let revision = [model.revision, hiddenRevision], threshold = model.detector.startThreshold
        isExporting = true
        Task {
            defer { isExporting = false }
            // Read again, because the ring or the Watch may have synced since the night was opened.
            let range = DateInterval(start: report.range.lowerBound, end: report.range.upperBound)
            let health = HealthExport(start: range.start, end: range.end, timeZone: TimeZone.current.identifier, startThreshold: threshold,
                                      ring: try? await HealthReader().readRing(range), watch: try? await HealthReader().readWatch(range))
            do {
                let zip = try await Task.detached { try night.makeExport(health) }.value
                // The night may have been closed, or have changed, while the zip was being made.
                if model.path.contains(night), revision == [model.revision, hiddenRevision], threshold == model.detector.startThreshold {
                    export = zip
                    exportSummary = health.summary
                } else { try? FileManager.default.removeItem(at: zip) }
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
