import Foundation
#if DEBUG
import notify
#endif

/// The readings that go into a shared night as `health.json`, next to its audio and logs. Dates are in milliseconds
/// since 1970, as in the night's other files.
struct HealthExport: Codable, Sendable {
    static let file = "health.json"

    let start: Date
    let end: Date
    /// Where the night was exported, to turn its dates into clock times.
    let timeZone: String
    /// The confidence needed to count as snoring when this was made.
    let startThreshold: Double
    /// Nil when Health couldn't be read, which isn't the same as no readings.
    let ring: RingData?
    let watch: WatchData?

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self)
    }

    /// What the zip holds, so a night isn't sent without its readings unnoticed.
    var summary: String {
        guard let ring, let watch else { return "Some Health readings couldn't be read, so they aren't included. Open this night again to retry." }
        let oxygen = "\(ring.spo2.count.formatted()) SpO2 and \(ring.heartRate.count.formatted()) heart rate readings from the ring"
        return "Includes \(ring.isEmpty ? "no ring readings" : oxygen), and \(watch.isEmpty ? "no Apple Watch data" : "Apple Watch data")."
    }
}

extension Night {
    /// Where a night is put together before it's zipped. The readings are never written to the night itself.
    static let stagingURL = FileManager.default.temporaryDirectory.appending(path: "Export", directoryHint: .isDirectory)

    /// Zips the night's folder with the readings added. Slow, so call it off the main thread.
    func makeExport(_ health: HealthExport) throws -> URL {
        let files = FileManager.default
        // A folder of its own, so two exports can't get in each other's way.
        let staging = Self.stagingURL.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? files.removeItem(at: staging) }
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        let copy = staging.appending(path: id, directoryHint: .isDirectory)
        // On the same disk, so this takes no time and no extra space.
        try files.copyItem(at: folder, to: copy)
        try health.encoded().write(to: copy.appending(path: HealthExport.file))

        var output: Result<URL, Error> = .failure(CocoaError(.fileWriteUnknown))
        var coordination: NSError?
        // Reading a folder "for uploading" hands back a temporary zip of it.
        NSFileCoordinator().coordinate(readingItemAt: copy, options: .forUploading, error: &coordination) { zip in
            output = Result {
                try? files.removeItem(at: exportURL)
                try files.copyItem(at: zip, to: exportURL)
                return exportURL
            }
        }
        if let coordination { throw coordination }
        return try output.get()
    }
}

extension Night {
    /// Readings for `scripts/pull-nights.py`, one file a night. In Caches: not in backups, and not in the Files app.
    static let healthFolder = URL.cachesDirectory.appending(path: "Health", directoryHint: .isDirectory)
    var healthURL: URL { Self.healthFolder.appending(path: "\(id).json") }
}

#if DEBUG

/// Saves each night's Health readings as a file, so the Mac that installed the app can fetch them: Health itself can't
/// be read from a Mac. Debug builds only, because no other build lets a Mac do that.
enum HealthFiles {
    /// Recent nights are read again each time, because the ring and the Watch can sync long after waking up.
    private static let settles: TimeInterval = 3 * 86_400
    /// Changes when a save finishes.
    private static var doneURL: URL { Night.healthFolder.appending(path: "done") }
    private static let request = "com.danfoygel.sawinglogs.save-health"

    /// Saves now, and again whenever the Mac asks, until cancelled.
    static func keepSaved(threshold: Double) async {
        let requests = AsyncStream<Void> { stream in
            var token: Int32 = 0
            notify_register_dispatch(request, &token, .global()) { _ in stream.yield() }
            let registered = token
            stream.onTermination = { _ in notify_cancel(registered) }
            stream.yield()
        }
        for await _ in requests { await save(threshold: threshold) }
    }

    /// Removes readings whose night is gone, in case one was deleted just as its readings were being written.
    static func removeLeftovers(in folder: URL = Night.healthFolder, keeping nights: [Night]) {
        let names = Set(nights.map(\.healthURL.lastPathComponent))
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" && !names.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    @concurrent private static func save(threshold: Double) async {
        guard SampleNight.screen == nil else { return }
        removeLeftovers(keeping: Night.all())
        defer { removeLeftovers(keeping: Night.all()) }
        // Never brings up the permission sheet by itself.
        guard await HealthReader().hasAsked() else { return }
        try? FileManager.default.createDirectory(at: Night.healthFolder, withIntermediateDirectories: true)
        for night in Night.all() {
            let report = NightReport.load(night), range = DateInterval(start: report.range.lowerBound, end: report.range.upperBound)
            if FileManager.default.fileExists(atPath: night.healthURL.path), range.end.timeIntervalSinceNow < -settles { continue }
            guard !Task.isCancelled, let ring = try? await HealthReader().readRing(range), let watch = try? await HealthReader().readWatch(range) else { return }
            let health = HealthExport(start: range.start, end: range.end, timeZone: TimeZone.current.identifier,
                                      startThreshold: threshold, ring: ring, watch: watch)
            // The night may have been deleted while it was being read.
            guard FileManager.default.fileExists(atPath: night.folder.path) else { continue }
            try? health.encoded().write(to: night.healthURL, options: .atomic)
        }
        try? Data(UUID().uuidString.utf8).write(to: doneURL, options: .atomic)
    }
}
#endif
