import SwiftUI

/// The clips of the listening check, each with its waveform, to mark as snoring or not in any order. Nothing here may
/// hint at what the app decided: no confidence colors, and no times to look up in the Episodes list.
struct ReviewView: View {
    let model: AppModel
    let report: NightReport
    @Binding var review: Review?
    @State private var loader = WaveformLoader(span: .clip, showsConfidence: false)

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let review {
                        ForEach(review.items.indices, id: \.self) { index in
                            ClipRow(model: model, report: report, item: review.items[index], number: index + 1, loader: loader) {
                                pick($0, at: index)
                            }
                        }
                        Text("Each waveform shows the clip's 3 seconds on a decibel scale. Shaded parts weren't recorded. Tap a thumb again to clear it, and leave a clip blank if you can't tell.")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical)
                    }
                }
                .padding(.horizontal)
            }
            .onAppear {
                if review == nil { review = Review(report, threshold: model.detector.startThreshold) }
                // Carry on from where the last visit stopped.
                if let next = review?.next, next > 0 { scroll.scrollTo(next, anchor: .top) }
            }
        }
        .navigationTitle(review.map { "\($0.checked) of \($0.items.count) checked" } ?? "Check by ear")
        .navigationBarTitleDisplayMode(.inline)
        .reportsBugs()
        .onDisappear { model.stopPlayback() }
    }

    private func pick(_ answer: Review.Answer, at index: Int) {
        guard let new = review?.picking(answer, at: index) else { return }
        do {
            try JSONEncoder().encode(new).write(to: report.night.reviewURL, options: .atomic)
            review = new
        } catch { model.message = error.localizedDescription }
    }
}

private struct ClipRow: View {
    let model: AppModel
    let report: NightReport
    let item: Review.Item
    let number: Int
    let loader: WaveformLoader
    let pick: (Review.Answer) -> Void
    @State private var waveform: Waveform?

    private static let span = Waveform.Span.clip
    private var isPlaying: Bool { model.playing?.anchor == item.middle }

    var body: some View {
        VStack(spacing: 0) {
            header
            WaveformView(waveform: waveform)
                .overlay { if isPlaying { Playhead(model: model, anchor: item.middle, span: Self.span) } }
                .frame(height: 96)
                .accessibilityHidden(true)
        }
        .task { if waveform == nil { waveform = await loader.waveform(at: item.middle, in: report) } }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("Clip \(number)").font(.body.weight(.medium)).monospacedDigit().fixedSize().padding(.leading, 10)
            Button(isPlaying ? "Stop" : "Play", systemImage: isPlaying ? "stop.fill" : "play.fill") {
                if isPlaying { model.stopPlayback() }
                else { model.play(report, around: item.middle, before: Self.span.before, after: Self.span.length - Self.span.before) }
            }
            .buttonStyle(IconButtonStyle())
            .accessibilityLabel("\(isPlaying ? "Stop" : "Play") clip \(number)")
            Spacer(minLength: 4)
            if item.answer == .unsure { Text("Can't tell").font(.caption).foregroundStyle(.secondary) }
            thumb(.snore, "Snoring", "hand.thumbsup", .green)
            thumb(.notSnore, "Not snoring", "hand.thumbsdown", .red)
        }
        .labelStyle(.iconOnly).imageScale(.large)
        .frame(height: 48)
        .background(Color(.secondarySystemBackground))
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func thumb(_ answer: Review.Answer, _ title: String, _ symbol: String, _ color: Color) -> some View {
        let isPicked = item.answer == answer
        return Button(title, systemImage: isPicked ? symbol + ".fill" : symbol) { pick(answer) }
            .buttonStyle(IconButtonStyle())
            .foregroundStyle(isPicked ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
            .accessibilityLabel("Clip \(number): \(title)")
            .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}
