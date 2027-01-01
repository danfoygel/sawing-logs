import Foundation

enum SleepStage: String, CaseIterable, Codable, Sendable {
    case awake, rem, core, deep
    /// Asleep, with no stage given.
    case unspecified

    var title: String {
        switch self {
        case .awake: "Awake"
        case .rem: "REM"
        case .core: "Core"
        case .deep: "Deep"
        case .unspecified: "Asleep"
        }
    }
}

struct SleepSpan: Codable, Hashable, Sendable {
    let start: Date
    let end: Date
    let stage: SleepStage
    var seconds: TimeInterval { end.timeIntervalSince(start) }
}

/// What Apple Watch saved to Health for a night.
struct WatchData: Codable, Sendable {
    /// In time order, without overlaps, and inside the night.
    var sleep: [SleepSpan] = []
    /// Breaths a minute. Measured only during sleep.
    var respiratoryRate: [Reading] = []
    /// Every few minutes, so far sparser than the ring's.
    var heartRate: [Reading] = []
    /// Percent.
    var spo2: [Reading] = []
    /// SDNN in milliseconds. Only a few a night.
    var variability: [Reading] = []
    var wristTemperature: WristTemperature?
    /// Apple's own verdict on the whole sleep. Nil when there isn't one, as with older watches.
    var hasElevatedDisturbances: Bool?

    var isEmpty: Bool {
        sleep.isEmpty && respiratoryRate.isEmpty && heartRate.isEmpty && spo2.isEmpty && variability.isEmpty
            && wristTemperature == nil && hasElevatedDisturbances == nil
    }
    var asleep: TimeInterval { sleep.filter { $0.stage != .awake }.map(\.seconds).reduce(0, +) }

    /// Cuts spans to the night. Where two overlap, as with two watches, the earlier one wins, so no time counts twice.
    static func tidy(_ spans: [SleepSpan], in range: DateInterval) -> [SleepSpan] {
        var output: [SleepSpan] = [], reached = range.start
        for span in spans.sorted(by: { $0.start < $1.start }) {
            let start = max(span.start, reached), end = min(span.end, range.end)
            guard end > start else { continue }
            output.append(SleepSpan(start: start, end: end, stage: span.stage))
            reached = end
        }
        return output
    }
}

/// One value for a whole sleep, in degrees Celsius. Skin temperature differs between people, so the change from usual says more.
struct WristTemperature: Codable, Equatable, Sendable {
    let value: Double
    /// The average of the nights before. Nil until there are enough, as in the Health app.
    let usual: Double?

    static let baselineDays = 30
    static let fewestNights = 5

    init(value: Double, earlier: [Double]) {
        self.value = value
        usual = earlier.count >= Self.fewestNights ? earlier.reduce(0, +) / Double(earlier.count) : nil
    }

    /// Such as "35.2°C (+0.3 from usual)".
    func text(unit: UnitTemperature, locale: Locale = .current) -> String {
        func converted(_ celsius: Double) -> Double { Measurement(value: celsius, unit: UnitTemperature.celsius).converted(to: unit).value }
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1)).locale(locale)
        let now = converted(value).formatted(style) + unit.symbol
        guard let usual else { return now }
        let change = ((converted(value) - converted(usual)) * 10).rounded() / 10
        if change == 0 { return "\(now) (same as usual)" }
        return "\(now) (\(change.formatted(style.sign(strategy: .always()))) from usual)"
    }
}

/// How much of one sleep stage was snoring.
struct StageSnoring: Equatable, Sendable {
    let stage: SleepStage
    /// Time in the stage, with or without audio.
    var seconds: TimeInterval = 0
    var recorded: TimeInterval = 0
    var snoring: TimeInterval = 0
    /// Nil when under a minute was recorded, which is too little to go by.
    var share: Double? { recorded >= 60 ? snoring / recorded : nil }

    /// Only stages that happened. `sleep` must be in time order, without overlaps.
    static func all(sleep: [SleepSpan], slots: [Slot], detector: Detector) -> [StageSnoring] {
        var found: [SleepStage: StageSnoring] = [:]
        for span in sleep { found[span.stage, default: StageSnoring(stage: span.stage)].seconds += span.seconds }

        func add(_ slots: [Slot], to total: WritableKeyPath<StageSnoring, TimeInterval>) {
            var index = 0
            for slot in slots {
                while index < sleep.count, sleep[index].end <= slot.start { index += 1 }
                guard index < sleep.count else { return }
                if sleep[index].start <= slot.start { found[sleep[index].stage]?[keyPath: total] += Window.step }
            }
        }
        add(slots.sorted { $0.start < $1.start }, to: \.recorded)
        add(detector.snoring(in: slots), to: \.snoring)
        return SleepStage.allCases.compactMap { found[$0] }
    }
}
