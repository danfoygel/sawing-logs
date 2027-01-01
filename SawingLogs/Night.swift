import AVFAudio
import Foundation

/// Something worth knowing about a night, with the time it happened.
struct NightEvent: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case start, keep, info, problem, stop }
    let date: Date
    let kind: Kind
    let text: String
}

/// One audio file. `seconds` is measured from the file itself, so a killed app can't leave it wrong.
struct Chunk: Codable, Hashable, Sendable {
    let file: String
    let start: Date
    var seconds: Double = 0
    var end: Date { start.addingTimeInterval(seconds) }

    enum CodingKeys: String, CodingKey { case file, start }
}

/// One Start-to-Stop session: a folder holding audio, its event log and its results.
struct Night: Identifiable, Hashable, Sendable {
    let folder: URL
    var id: String { folder.lastPathComponent }
    var eventsURL: URL { folder.appending(path: "events.jsonl") }
    var chunksURL: URL { folder.appending(path: "chunks.jsonl") }
    var reviewURL: URL { folder.appending(path: "review.json") }
    var hiddenURL: URL { folder.appending(path: "hidden.json") }

    private static var storage: URL {
        #if DEBUG
        if SampleNight.screen != nil { return SampleNight.storage }
        #endif
        return .documentsDirectory
    }
    static let root = storage.appending(path: "Nights", directoryHint: .isDirectory)
    /// Where the first test build kept its recordings.
    static let oldTests = storage.appending(path: "Runs", directoryHint: .isDirectory)

    static func all() -> [Night] {
        ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter(\.hasDirectoryPath).map(Night.init).sorted { $0.id > $1.id }
    }

    static func create() throws -> Night {
        // UTC, so nights sort correctly and can't collide when the clocks change.
        let stamp = Date().formatted(Date.ISO8601FormatStyle(dateSeparator: .dash, dateTimeSeparator: .standard, timeSeparator: .omitted))
        let night = Night(folder: root.appending(path: stamp, directoryHint: .isDirectory))
        // Files must stay writable while the phone is locked.
        try FileManager.default.createDirectory(
            at: night.folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        try excludeFromBackup(root)
        return night
    }

    /// Marks every folder of recordings, including the first test build's. A failure with one doesn't stop the rest.
    static func excludeRecordingsFromBackup(in folders: [URL] = [root, oldTests]) {
        for folder in folders { try? excludeFromBackup(folder) }
    }

    /// Does nothing for a folder that isn't there.
    private static func excludeFromBackup(_ folder: URL) throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    /// Where a zip for sharing is made. Clips and zips are copies of bedroom audio, so they go too.
    var exportURL: URL { FileManager.default.temporaryDirectory.appending(path: "\(id).zip") }
    static let clipURL = FileManager.default.temporaryDirectory.appending(path: "clip.wav")

    /// Removes zips and clips left by an earlier launch. Only the top of `tmp`: the sample nights are in a folder.
    static func removeTemporaryCopies() {
        try? FileManager.default.removeItem(at: stagingURL)
        let files = (try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "zip" || file.lastPathComponent == clipURL.lastPathComponent {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func delete() throws {
        try? FileManager.default.removeItem(at: exportURL)
        try? FileManager.default.removeItem(at: healthURL)
        try? FileManager.default.removeItem(at: Self.clipURL)
        try FileManager.default.removeItem(at: folder)
    }

    func events() -> [NightEvent] { JSONLines.read(eventsURL) }

    /// Opens every file to measure it, so call this off the main thread.
    func chunks() -> [Chunk] {
        JSONLines.read(chunksURL).compactMap { (chunk: Chunk) in
            guard let file = try? AVAudioFile(forReading: url(of: chunk)), file.length > 0 else { return nil }
            var chunk = chunk
            chunk.seconds = Double(file.length) / file.processingFormat.sampleRate
            return chunk
        }.sorted { $0.start < $1.start }
    }

    func url(of chunk: Chunk) -> URL { folder.appending(path: chunk.file) }
    func resultsURL(of chunk: Chunk) -> URL {
        folder.appending(path: chunk.file).deletingPathExtension().appendingPathExtension("windows.json")
    }
}

/// One JSON object per line, appended as it happens, so a crash can lose at most the last line.
enum JSONLines {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(value) + Data("\n".utf8)
    }

    static func read<T: Decodable>(_ url: URL) -> [T] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(T.self, from: $0) }
    }

    static func append(_ value: some Encodable, to url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: encode(value))
    }
}
