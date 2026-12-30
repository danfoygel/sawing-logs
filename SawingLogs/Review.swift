import Foundation

/// A blind listening check. Detected and undetected windows are sampled separately, because snoring
/// may be rare, and then weighted by how common each group was that night.
struct Review: Codable, Sendable {
    enum Answer: String, Codable, Sendable { case snore, notSnore, unsure }

    struct Item: Codable, Sendable {
        let start: Date
        let confidence: Double
        let wasDetected: Bool
        var answer: Answer?
    }

    /// Fractions from 0 to 1. Nil when there was nothing to measure.
    struct Score: Sendable {
        let caught: Double?
        let correct: Double?
        let answered: Int
    }

    var items: [Item]
    let detectedTotal: Int
    let otherTotal: Int

    var next: Int? { items.firstIndex { $0.answer == nil } }

    init(windows: [(start: Date, confidence: Double)], threshold: Double, detected: Int = 50, others: Int = 100) {
        let all = windows.map { Item(start: $0.start, confidence: $0.confidence, wasDetected: $0.confidence >= threshold) }
        let yes = all.filter(\.wasDetected), no = all.filter { !$0.wasDetected }
        detectedTotal = yes.count
        otherTotal = no.count
        items = (yes.shuffled().prefix(detected) + no.shuffled().prefix(others)).shuffled()
    }

    /// Works for any threshold, because every answer keeps the window's raw confidence.
    func score(threshold: Double) -> Score {
        let answered = items.filter { $0.answer == .snore || $0.answer == .notSnore }
        let yes = answered.count(where: \.wasDetected), no = answered.count - yes
        func weight(_ item: Item) -> Double {
            item.wasDetected ? Double(detectedTotal) / Double(yes) : Double(otherTotal) / Double(no)
        }
        func total(_ keep: (Item) -> Bool) -> Double { answered.filter(keep).map(weight).reduce(0, +) }
        let hits = total { $0.answer == .snore && $0.confidence >= threshold }
        let snores = total { $0.answer == .snore }
        let detections = total { $0.confidence >= threshold }
        return Score(caught: snores > 0 ? hits / snores : nil,
                     correct: detections > 0 ? hits / detections : nil,
                     answered: answered.count)
    }
}
