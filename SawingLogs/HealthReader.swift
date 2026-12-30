import Foundation
import HealthKit

struct Reading: Hashable, Sendable {
    let date: Date
    let value: Double
}

struct RingData: Sendable {
    /// Percent, as recorded.
    var spo2: [Reading] = []
    var heartRate: [Reading] = []
    /// Zeroes and other values that can't be readings, such as when the ring lost contact.
    var skipped = 0
    var isEmpty: Bool { spo2.isEmpty && heartRate.isEmpty }
}

/// Reads ViHealth's overnight series. Writes nothing to Health.
struct HealthReader: Sendable {
    let store = HKHealthStore()

    // Only ViHealth: another app's copies would count every reading twice.
    private static func isRing(_ source: HKSource) -> Bool {
        #if targetEnvironment(simulator)
        // Lets a stand-in app with the same name supply test data.
        if source.name == "ViHealth" { return true }
        #endif
        return source.bundleIdentifier == "cn.com.viatom.ViHealth"
    }

    func read(_ range: DateInterval) async throws -> RingData {
        #if DEBUG
        if SampleNight.screen != nil { return SampleNight.ring(in: range) }
        #endif
        guard HKHealthStore.isHealthDataAvailable() else { return RingData() }
        let spo2 = HKQuantityType(.oxygenSaturation), heartRate = HKQuantityType(.heartRate)
        try await store.requestAuthorization(toShare: [], read: [spo2, heartRate])

        var data = RingData()
        for value in try await entries(of: spo2, unit: .percent(), in: range) {
            // A low reading is always kept. Only impossible ones are left out.
            if value.value > 0, value.value <= 1 { data.spo2.append(Reading(date: value.date, value: value.value * 100)) }
            else { data.skipped += 1 }
        }
        for value in try await entries(of: heartRate, unit: .count().unitDivided(by: .minute()), in: range) {
            if value.value > 0, value.value.isFinite { data.heartRate.append(value) } else { data.skipped += 1 }
        }
        return data
    }

    private func entries(of type: HKQuantityType, unit: HKUnit, in range: DateInterval) async throws -> [Reading] {
        let sources = try await HKSourceQueryDescriptor(predicate: .quantitySample(type: type)).result(for: store)
            .filter(Self.isRing)
        guard !sources.isEmpty else { return [] }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: Set(sources)),
            HKQuery.predicateForSamples(withStart: range.start, end: range.end),
            NSPredicate(format: "%K > 1", HKPredicateKeyPathCount),
        ])
        let parents = try await HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: predicate)], sortDescriptors: [SortDescriptor(\.startDate)]
        ).result(for: store)

        var output: [Reading] = []
        for parent in parents {
            let series = HKQuantitySeriesSampleQueryDescriptor(
                predicate: .quantitySample(type: type, predicate: HKQuery.predicateForObject(with: parent.uuid)),
                options: .orderByQuantitySampleStartDate)
            for try await entry in series.results(for: store) where range.contains(entry.dateInterval.start) {
                output.append(Reading(date: entry.dateInterval.start, value: entry.quantity.doubleValue(for: unit)))
            }
        }
        return output.sorted { $0.date < $1.date }
    }
}
