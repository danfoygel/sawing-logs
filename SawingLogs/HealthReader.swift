import Foundation
import HealthKit

struct Reading: Codable, Hashable, Sendable {
    let date: Date
    let value: Double
}

struct RingData: Codable, Sendable {
    /// Percent, as recorded.
    var spo2: [Reading] = []
    var heartRate: [Reading] = []
    /// Zeroes and other values that can't be readings, such as when the ring lost contact.
    var skipped = 0
    var isEmpty: Bool { spo2.isEmpty && heartRate.isEmpty }
}

/// Reads ViHealth's overnight series and Apple Watch's sleep data. Writes nothing to Health.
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

    /// Apple Watch's samples. Data typed into the Health app is `com.apple.Health`, and other sleep apps have their own IDs.
    private static func isWatch(_ source: HKSource) -> Bool {
        #if targetEnvironment(simulator)
        if source.name == "Apple Watch" { return true }
        #endif
        return source.bundleIdentifier.hasPrefix("com.apple.health.")
    }

    private static let perMinute = HKUnit.count().unitDivided(by: .minute())

    private static let types: Set<HKObjectType> = [
        HKQuantityType(.oxygenSaturation), HKQuantityType(.heartRate), HKQuantityType(.respiratoryRate),
        HKQuantityType(.appleSleepingBreathingDisturbances), HKCategoryType(.sleepAnalysis),
        HKQuantityType(.heartRateVariabilitySDNN), HKQuantityType(.appleSleepingWristTemperature),
    ]

    /// Asks for everything at once, so there's only one permission sheet.
    private func askToRead() async throws { try await store.requestAuthorization(toShare: [], read: Self.types) }

    /// Whether the permission sheet has been answered, so that reading won't bring it up.
    func hasAsked() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        return (try? await store.statusForAuthorizationRequest(toShare: [], read: Self.types)) == .unnecessary
    }

    func readRing(_ range: DateInterval) async throws -> RingData {
        #if DEBUG
        if SampleNight.screen != nil { return SampleNight.ring(in: range) }
        #endif
        guard HKHealthStore.isHealthDataAvailable() else { return RingData() }
        let spo2 = HKQuantityType(.oxygenSaturation), heartRate = HKQuantityType(.heartRate)
        try await askToRead()

        var data = RingData()
        for value in try await entries(of: spo2, unit: .percent(), in: range) {
            // A low reading is always kept. Only impossible ones are left out.
            if value.value > 0, value.value <= 1 { data.spo2.append(Reading(date: value.date, value: value.value * 100)) }
            else { data.skipped += 1 }
        }
        for value in try await entries(of: heartRate, unit: Self.perMinute, in: range) {
            if value.value > 0, value.value.isFinite { data.heartRate.append(value) } else { data.skipped += 1 }
        }
        return data
    }

    func readWatch(_ range: DateInterval) async throws -> WatchData {
        #if DEBUG
        if SampleNight.screen != nil { return SampleNight.watch(in: range) }
        #endif
        guard HKHealthStore.isHealthDataAvailable() else { return WatchData() }
        try await askToRead()

        var data = WatchData()
        let sleep = try await HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: HKQuery.predicateForSamples(withStart: range.start, end: range.end))],
            sortDescriptors: [SortDescriptor(\.startDate)]
        ).result(for: store).filter { Self.isWatch($0.sourceRevision.source) }
        data.sleep = WatchData.tidy(sleep.compactMap { sample in
            SleepStage(health: sample.value).map { SleepSpan(start: sample.startDate, end: sample.endDate, stage: $0) }
        }, in: range)

        func readings(_ type: HKQuantityTypeIdentifier, _ unit: HKUnit) async throws -> [Reading] {
            try await watchSamples(of: type, in: range)
                .map { Reading(date: $0.startDate, value: $0.quantity.doubleValue(for: unit)) }
                .filter { range.contains($0.date) && $0.value > 0 && $0.value.isFinite }
        }
        data.respiratoryRate = try await readings(.respiratoryRate, Self.perMinute)
        data.heartRate = try await readings(.heartRate, Self.perMinute)
        data.spo2 = try await readings(.oxygenSaturation, .percent()).map { Reading(date: $0.date, value: $0.value * 100) }

        data.variability = try await readings(.heartRateVariabilitySDNN, .secondUnit(with: .milli))

        // These have one sample for a whole sleep. A nap next to the night could have its own, so take the one that fits best.
        func overlap(_ sample: HKSample) -> TimeInterval {
            min(sample.endDate, range.end).timeIntervalSince(max(sample.startDate, range.start))
        }
        let disturbances = try await watchSamples(of: .appleSleepingBreathingDisturbances, in: range).max { overlap($0) < overlap($1) }
        data.hasElevatedDisturbances = disturbances
            .flatMap { HKAppleSleepingBreathingDisturbancesClassification(classifying: $0.quantity) }.map { $0 == .elevated }

        let days = DateInterval(start: range.start.addingTimeInterval(-Double(WristTemperature.baselineDays) * 86_400), end: range.end)
        let temperatures = try await watchSamples(of: .appleSleepingWristTemperature, in: days)
        if let tonight = temperatures.filter({ overlap($0) > 0 }).max(by: { overlap($0) < overlap($1) }) {
            let earlier = temperatures.filter { $0.endDate <= tonight.startDate }
            data.wristTemperature = WristTemperature(value: tonight.quantity.doubleValue(for: .degreeCelsius()),
                                                     earlier: earlier.map { $0.quantity.doubleValue(for: .degreeCelsius()) })
        }
        return data
    }

    private func watchSamples(of type: HKQuantityTypeIdentifier, in range: DateInterval) async throws -> [HKQuantitySample] {
        try await HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(type), predicate: HKQuery.predicateForSamples(withStart: range.start, end: range.end))],
            sortDescriptors: [SortDescriptor(\.startDate)]
        ).result(for: store).filter { Self.isWatch($0.sourceRevision.source) }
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

extension SleepStage {
    /// Nil for time in bed, which overlaps the stages.
    init?(health value: Int) {
        switch HKCategoryValueSleepAnalysis(rawValue: value) {
        case .awake: self = .awake
        case .asleepREM: self = .rem
        case .asleepCore: self = .core
        case .asleepDeep: self = .deep
        case .asleepUnspecified: self = .unspecified
        default: return nil
        }
    }
}
