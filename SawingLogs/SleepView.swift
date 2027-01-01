import SwiftUI

/// What Apple Watch measured, and how much of each sleep stage was snoring.
struct SleepSection: View {
    let report: NightReport
    let detector: Detector
    let watch: WatchData
    let message: String?
    @State private var stages: [StageSnoring] = []

    private struct Key: Equatable {
        let revision: [SleepSpan]
        let slots: Int
        let detector: Detector
    }

    var body: some View {
        Section {
            if !watch.sleep.isEmpty {
                LabeledContent("Asleep", value: watch.asleep.clock)
                ForEach(stages, id: \.stage) { stage in
                    LabeledContent {
                        VStack(alignment: .trailing) {
                            Text(stage.seconds.clock)
                            if report.isAnalyzed {
                                Text(stage.share.map { "\($0.percent) snoring" } ?? "No audio").font(.footnote)
                            }
                        }
                    } label: { Text(stage.stage == .unspecified ? "Stage unknown" : stage.stage.title) }
                }
            }
            if let isElevated = watch.hasElevatedDisturbances {
                LabeledContent("Breathing disturbances", value: isElevated ? "Elevated" : "Not elevated")
            }
            if let range = watch.respiratoryRate.valueRange {
                LabeledContent("Respiratory rate", value: "\(range) breaths/min")
            }
            if let range = watch.variability.valueRange {
                LabeledContent("Heart rate variability", value: "\(range) ms")
            }
            if let temperature = watch.wristTemperature {
                LabeledContent("Wrist temperature", value: temperature.text(unit: UnitTemperature(forLocale: .current, usage: .person)))
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Sleep (Apple Watch)") } footer: {
            if !watch.sleep.isEmpty {
                Text("Sleep stages are the Watch's estimates, counted from Start to Stop. Each percentage is the share of that stage's recorded time that was snoring. Snoring while you're awake may be someone else, or a mistake.")
            }
        }
        .task(id: Key(revision: watch.sleep, slots: report.slots.count, detector: detector)) {
            let sleep = watch.sleep, slots = report.slots, detector = detector
            stages = await Task.detached { StageSnoring.all(sleep: sleep, slots: slots, detector: detector) }.value
        }
    }
}

extension [Reading] {
    /// The lowest and highest values, such as "91–98".
    var valueRange: String? {
        guard let low = map(\.value).min(), let high = map(\.value).max() else { return nil }
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0))
        return "\(low.formatted(style))–\(high.formatted(style))"
    }
}
