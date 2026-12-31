import SwiftUI

/// Every episode with its waveform, latest first unless sorted another way.
struct EpisodesView: View {
    let model: AppModel
    let report: NightReport
    let episodes: [Episode]
    /// Points the timeline at an episode. This screen then closes, to show it.
    let showOnTimeline: (Episode) -> Void
    /// Called when a change to the hidden episodes has been saved in the night's folder.
    let hiddenChanged: () -> Void
    @State private var hidden = HiddenEpisodes()
    @State private var selecting = false
    @State private var selection: Set<Episode.ID> = []
    @State private var loader = WaveformLoader(span: .episode, showsConfidence: true)
    @AppStorage("episodeSortKey") private var sortKey = EpisodeSort.Key.time
    @AppStorage("episodeSortAscending") private var sortAscending = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let shown = episodes.filter { !hidden.contains($0) }
        let sort = EpisodeSort(key: sortKey, ascending: sortAscending)
        ScrollView {
            LazyVStack(spacing: 0) {
                if !shown.isEmpty { ConfidenceLegend() }
                ForEach(sort.sorted(shown)) { episode in
                    EpisodeRow(model: model, report: report, episode: episode, loader: loader,
                               isSelected: selecting ? selection.contains(episode.id) : nil,
                               toggle: { selection.formSymmetricDifference([episode.id]) },
                               showOnTimeline: { showOnTimeline(episode); dismiss() },
                               hide: { hide([episode]) })
                }
                footer(hiddenCount: episodes.count - shown.count)
            }
            .padding(.horizontal)
        }
        .overlay {
            if episodes.isEmpty { ContentUnavailableView("No episodes", systemImage: "waveform", description: Text("No snoring was found at this confidence.")) }
        }
        .navigationTitle("Episodes")
        .navigationBarTitleDisplayMode(.inline)
        .reportsBugs()
        .toolbar {
            if !shown.isEmpty {
                ToolbarItem(placement: .primaryAction) { sortMenu(sort) }
            }
            if !shown.isEmpty || selecting {
                ToolbarItem(placement: .primaryAction) {
                    Button(selecting ? "Done" : "Select") {
                        selecting.toggle()
                        selection = []
                    }
                }
            }
            if selecting {
                ToolbarItem(placement: .bottomBar) {
                    Button(selection.isEmpty ? "Hide" : "Hide (\(selection.count))") {
                        hide(shown.filter { selection.contains($0.id) })
                        selecting = false
                        selection = []
                    }
                    .disabled(selection.isEmpty)
                }
            }
        }
        .onAppear { hidden = HiddenEpisodes.load(report.night) }
        .onDisappear { model.stopPlayback() }
    }

    /// The current key shows its direction, and picking it again flips that.
    private func sortMenu(_ sort: EpisodeSort) -> some View {
        Menu("Sort", systemImage: "arrow.up.arrow.down") {
            ForEach(EpisodeSort.Key.allCases, id: \.self) { key in
                Button {
                    let next = sort.picking(key)
                    sortKey = next.key
                    sortAscending = next.ascending
                } label: {
                    if key == sort.key {
                        Label(key.title, systemImage: sort.ascending ? "chevron.up" : "chevron.down")
                    } else {
                        Text(key.title)
                    }
                }
                .accessibilityValue(key == sort.key ? (sort.ascending ? "Ascending" : "Descending") : "")
            }
        }
    }

    @ViewBuilder private func footer(hiddenCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if hiddenCount > 0 {
                Button("Show \(hiddenCount) hidden") { save(HiddenEpisodes()) }
            }
            if !episodes.isEmpty {
                Text("Each waveform shows 66 seconds from just before an episode starts, on a decibel scale. Its color is how confident the app was, moment by moment, that it heard snoring, or plain gray where it didn't check. Sound outside the episode is faded, and shaded parts weren't recorded. Play stops after the first minute. The bar on the left shows the episode's highest confidence. A metronome marks a steady rhythm in the part shown, and the seconds between snores. It doesn't change what counts as snoring, and quiet breathing can have the same rhythm. Hiding an episode only takes it off this list: the recording and the totals stay the same.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical)
    }

    private func hide(_ episodes: [Episode]) {
        if episodes.contains(where: { $0.start == model.playing?.anchor }) { model.stopPlayback() }
        var new = hidden
        new.add(episodes)
        save(new)
    }

    private func save(_ new: HiddenEpisodes) {
        do {
            try new.save(report.night)
            hiddenChanged()
            withAnimation { hidden = new }
        } catch { model.message = error.localizedDescription }
    }
}

private struct EpisodeRow: View {
    let model: AppModel
    let report: NightReport
    let episode: Episode
    let loader: WaveformLoader
    /// Nil when not selecting.
    let isSelected: Bool?
    let toggle: () -> Void
    let showOnTimeline: () -> Void
    let hide: () -> Void
    @State private var waveform: Waveform?
    /// Seconds between snores, when the part of the episode that's drawn has a steady rhythm.
    @State private var rhythm: TimeInterval?

    private static let span = Waveform.Span.episode
    private var length: TimeInterval { episode.end.timeIntervalSince(episode.start) }
    private var isPlaying: Bool { model.playing?.anchor == episode.start }
    private var time: String { episode.start.formatted(date: .omitted, time: .shortened) }
    private var level: String { "\(episode.loudest.formatted(.number.precision(.fractionLength(0)))) dBFS" }

    var body: some View {
        VStack(spacing: 0) {
            header
            WaveformView(waveform: waveform, unfaded: Self.span.before / Self.span.length...(Self.span.before + length) / Self.span.length)
                .overlay { if isPlaying { Playhead(model: model, anchor: episode.start, span: Self.span) } }
                .frame(height: 96)
                .accessibilityHidden(true)
        }
        .contentShape(.rect)
        .gesture(TapGesture().onEnded(toggle), isEnabled: isSelected != nil)
        .task {
            if waveform == nil { waveform = await loader.waveform(at: episode.start, in: report) }
            rhythm = waveform?.rhythm(from: Self.span.before, to: Self.span.before + length, span: Self.span)
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Color.confidence(episode.peakConfidence).frame(width: 5)
            Text(time).font(.body.weight(.medium)).monospacedDigit().fixedSize().padding(.leading, 10)
            Button(isPlaying ? "Stop" : "Play", systemImage: isPlaying ? "stop.fill" : "play.fill") {
                if isPlaying { model.stopPlayback() }
                else { model.play(report, around: episode.start, before: Self.span.before, after: min(60, length) + 3) }
            }
            .buttonStyle(IconButtonStyle())
            .accessibilityLabel("\(isPlaying ? "Stop" : "Play") episode at \(time)")
            .disabled(isSelected != nil && !isPlaying)
            VStack(alignment: .leading) {
                HStack(spacing: 6) {
                    Text(length.clock).monospacedDigit()
                    if let rhythm {
                        let seconds = rhythm.formatted(.number.precision(.fractionLength(1)))
                        Label("\(seconds) s", systemImage: "metronome").labelStyle(.titleAndIcon).imageScale(.small)
                            .accessibilityLabel("Steady rhythm, every \(seconds) seconds")
                    }
                }
                Text("\(level), \(episode.peakConfidence.percent)")
                    .accessibilityLabel("Loudest \(level), up to \(episode.peakConfidence.percent) confident")
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            if let isSelected {
                Button(isSelected ? "Selected" : "Not selected", systemImage: isSelected ? "checkmark.circle.fill" : "circle", action: toggle)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .buttonStyle(IconButtonStyle())
                    .accessibilityLabel("Episode at \(time)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            } else {
                Button(action: showOnTimeline) {
                    MapPin().fill(style: FillStyle(eoFill: true)).frame(width: 16, height: 21)
                }
                .buttonStyle(IconButtonStyle())
                .foregroundStyle(.primary.opacity(0.7))
                .accessibilityLabel("Show episode at \(time) on the timeline")
                Button("Hide episode at \(time)", systemImage: "xmark.circle.fill", action: hide)
                    .buttonStyle(IconButtonStyle())
                    .foregroundStyle(.primary.opacity(0.7))
            }
        }
        .labelStyle(.iconOnly).imageScale(.large)
        .frame(height: 48)
        .background(Color(.secondarySystemBackground))
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// A line that moves across a waveform as it plays.
struct Playhead: View {
    let model: AppModel
    let anchor: Date
    let span: Waveform.Span

    var body: some View {
        // The app has a TimelineView of its own.
        SwiftUI.TimelineView(.animation) { tick in
            PlayheadLine(model: model, anchor: anchor, span: span, tick: tick.date)
        }
    }
}

private struct PlayheadLine: View {
    let model: AppModel
    let anchor: Date
    let span: Waveform.Span
    /// Not read, but it changes on every tick, so `playbackTime`, which isn't observed, is read again.
    let tick: Date

    var body: some View {
        GeometryReader { area in
            if let playing = model.playing {
                let time = playing.start.timeIntervalSince(anchor) + span.before + model.playbackTime
                Rectangle().fill(.primary).frame(width: 2)
                    .offset(x: area.size.width * min(1, time / span.length) - 1)
            }
        }
    }
}

/// The whole square can be tapped, not just the icon.
struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 44, height: 48).contentShape(.rect)
            .opacity(configuration.isPressed ? 0.4 : 1)
    }
}

/// A teardrop with a hole, which SF Symbols doesn't have. Fill it with the even-odd rule.
private struct MapPin: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = rect.width / 2, center = CGPoint(x: rect.midX, y: rect.minY + radius)
        var path = Path()
        path.addArc(center: center, radius: radius, startAngle: .degrees(150), endAngle: .degrees(30), clockwise: false)
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        path.addEllipse(in: CGRect(x: center.x - radius * 0.4, y: center.y - radius * 0.4, width: radius * 0.8, height: radius * 0.8))
        return path
    }
}

/// Peaks behind, average level in front, mirrored around the middle.
struct WaveformView: View {
    let waveform: Waveform?
    /// The part drawn at full strength, as fractions of the width. It may run past the end.
    var unfaded: ClosedRange<Double> = 0...1
    /// For sound with no confidence of its own.
    var unrated = Color.gray

    var body: some View {
        Canvas { context, size in
            for line in 1...5 {
                let y = size.height * Double(line) / 6
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.5)), with: .color(.gray.opacity(0.25)))
            }
            guard let columns = waveform?.columns else { return }
            let width = size.width / Double(columns.count), middle = size.height / 2
            let strong = CGRect(x: size.width * unfaded.lowerBound, y: 0, width: size.width * (unfaded.upperBound - unfaded.lowerBound), height: size.height)

            var missing = Path()
            // Neighbors of one color are drawn together, so there are no seams between them.
            var index = 0
            while index < columns.count {
                let confidence = waveform?.confidences[index]
                var peaks = Path(), levels = Path()
                while index < columns.count, waveform?.confidences[index] == confidence {
                    let x = Double(index) * width
                    func bar(_ height: Double) -> CGRect { CGRect(x: x, y: middle - height, width: width, height: 2 * height) }
                    if let column = columns[index] {
                        peaks.addRect(bar(max(0.5, Waveform.height(column.peak) * middle)))
                        levels.addRect(bar(max(0.5, Waveform.height(column.rms) * middle)))
                    } else {
                        missing.addRect(bar(middle))
                    }
                    index += 1
                }
                // Sound the classifier hasn't answered for must not look like "no snoring".
                let color = confidence.map(Color.confidence) ?? unrated
                var inside = context, outside = context
                inside.clip(to: Path(strong))
                outside.clip(to: Path(strong), options: .inverse)
                outside.opacity = 0.45
                for part in [inside, outside] {
                    part.fill(peaks, with: .color(color.opacity(0.35)))
                    part.fill(levels, with: .color(color))
                }
            }
            context.fill(missing, with: .color(.gray.opacity(0.25)))
        }
    }
}

extension Color {
    /// Slate at 0%, then violet, pink and orange. Going from blue straight to orange would pass through gray in the middle.
    static func confidence(_ value: Double) -> Color {
        let stops = [Color(red: 0.36, green: 0.47, blue: 0.62), Color(red: 0.5, green: 0.36, blue: 0.8),
                     Color(red: 0.88, green: 0.3, blue: 0.52), Color(red: 1, green: 0.58, blue: 0.1)]
        let place = min(max(value, 0), 1) * Double(stops.count - 1), index = min(Int(place), stops.count - 2)
        return stops[index].mix(with: stops[index + 1], by: place - Double(index))
    }
}

private struct ConfidenceLegend: View {
    var body: some View {
        HStack {
            Text("Snoring confidence")
            Spacer()
            Text(0.0.percent)
            LinearGradient(colors: stride(from: 0, through: 1, by: 0.1).map { .confidence($0) }, startPoint: .leading, endPoint: .trailing)
                .frame(width: 100, height: 8).clipShape(.capsule)
            Text(1.0.percent)
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Colors show snoring confidence, from slate blue at 0% through violet and pink to orange at 100%")
    }
}
