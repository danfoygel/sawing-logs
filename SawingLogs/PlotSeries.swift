import SwiftUI

/// What the timeline can show. In landscape they share one chart, and each can be turned off.
enum PlotSeries: String, CaseIterable, Identifiable, Sendable {
    case snoring, sleep, loudness, spo2, heartRate, respiratoryRate, variability

    var id: Self { self }

    var title: String {
        switch self {
        case .snoring: "Snoring"
        case .sleep: "Sleep"
        case .loudness: "Loudness"
        case .spo2: "SpO2"
        case .heartRate: "Heart rate"
        case .respiratoryRate: "Breathing"
        case .variability: "HRV"
        }
    }

    var color: Color {
        switch self {
        case .snoring: .orange
        case .sleep: .indigo
        case .loudness: .gray
        case .spo2: .blue
        case .heartRate: .red
        case .respiratoryRate: .teal
        case .variability: .purple
        }
    }

    /// A reading with its unit. Sleep has stages instead.
    func text(_ value: Double) -> String {
        let number = value.formatted(.number.precision(.fractionLength(0...(self == .spo2 || self == .respiratoryRate ? 1 : 0))))
        return switch self {
        case .snoring: value.percent
        case .sleep: number
        case .loudness: "\(number) dBFS"
        case .spo2: "\(number)%"
        case .heartRate: "\(number) bpm"
        case .respiratoryRate: "\(number)/min"
        case .variability: "\(number) ms"
        }
    }
}

/// The series turned off in landscape, as text that can be kept in the app's settings. Anything not in it is showing,
/// so a series added later starts out visible.
struct HiddenSeries: RawRepresentable, Equatable {
    private var hidden: Set<PlotSeries> = []

    init() {}
    init?(rawValue: String) { hidden = Set(rawValue.split(separator: ",").compactMap { PlotSeries(rawValue: String($0)) }) }
    var rawValue: String { PlotSeries.allCases.filter(hidden.contains).map(\.rawValue).joined(separator: ",") }

    /// Whether a series is showing.
    subscript(shows series: PlotSeries) -> Bool {
        get { !hidden.contains(series) }
        set { if newValue { hidden.remove(series) } else { hidden.insert(series) } }
    }
}

/// From the lowest to the highest value in view, with a margin of 1, so steady readings don't look like wild swings.
struct PlotScale: Equatable {
    let domain: ClosedRange<Double>

    init(_ values: [Double], fixed: ClosedRange<Double>? = nil) {
        domain = fixed ?? ((values.min() ?? 0) - 1)...((values.max() ?? 1) + 1)
    }

    /// Where a value goes on a chart that runs from 0 to 1. It moves and stretches the line, and keeps its shape.
    func fraction(_ value: Double) -> Double { (value - domain.lowerBound) / (domain.upperBound - domain.lowerBound) }
}

extension Array {
    /// The element closest to a moment. They must be in time order. Nil when none is close enough, so a gap has no value.
    func nearest(to moment: Date, within seconds: TimeInterval, date: (Element) -> Date) -> Element? {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if date(self[middle]) < moment { low = middle + 1 } else { high = middle }
        }
        func distance(_ element: Element) -> TimeInterval { abs(date(element).timeIntervalSince(moment)) }
        return self[Swift.max(0, low - 1)..<Swift.min(count, low + 1)].min { distance($0) < distance($1) }
            .flatMap { distance($0) <= seconds ? $0 : nil }
    }
}
