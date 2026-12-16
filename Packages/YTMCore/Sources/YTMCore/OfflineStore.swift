import Foundation

/// Metadata for a locally cached offline track (`.m4a` audio + cached lyrics).
public struct OfflineTrackMetadata: Codable, Identifiable, Hashable, Sendable {
    public var id: String { track.id }
    public let track: Track
    public let audioFileName: String
    public let fileSizeBytes: Int64
    public let downloadedAt: Date

    public init(
        track: Track,
        audioFileName: String,
        fileSizeBytes: Int64,
        downloadedAt: Date = Date()
    ) {
        self.track = track
        self.audioFileName = audioFileName
        self.fileSizeBytes = fileSizeBytes
        self.downloadedAt = downloadedAt
    }
}

/// Pure-Swift local disk store for offline `.m4a` tracks and their metadata index (`index.json`).
public struct OfflineStore: Sendable {
    public let directoryURL: URL

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    private var indexURL: URL {
        directoryURL.appendingPathComponent("index.json")
    }

    public func allTracks() -> [OfflineTrackMetadata] {
        guard let data = try? Data(contentsOf: indexURL),
              let items = try? JSONDecoder().decode([OfflineTrackMetadata].self, from: data)
        else {
            return []
        }
        // Only surface entries whose audio file still exists on disk
        return items.filter { item in
            let url = directoryURL.appendingPathComponent(item.audioFileName)
            return FileManager.default.fileExists(atPath: url.path)
        }
    }

    public func isDownloaded(_ videoId: String) -> Bool {
        localAudioURL(for: videoId) != nil
    }

    public func localAudioURL(for videoId: String) -> URL? {
        guard let item = allTracks().first(where: { $0.track.id == videoId }) else {
            return nil
        }
        let url = directoryURL.appendingPathComponent(item.audioFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func totalBytes() -> Int64 {
        allTracks().reduce(0) { $0 + $1.fileSizeBytes }
    }

    public func saveDownloadedAudio(data: Data, for track: Track) throws -> OfflineTrackMetadata {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let fileName = Self.audioFileName(for: track.id)
        let destURL = directoryURL.appendingPathComponent(fileName)
        try data.write(to: destURL, options: .atomic)

        let entry = OfflineTrackMetadata(
            track: track,
            audioFileName: fileName,
            fileSizeBytes: Int64(data.count),
            downloadedAt: Date()
        )
        try upsertIndex(entry)
        return entry
    }

    public func moveDownloadedAudio(from tempURL: URL, for track: Track) throws -> OfflineTrackMetadata {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let fileName = Self.audioFileName(for: track.id)
        let destURL = directoryURL.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: destURL)

        let attrs = try FileManager.default.attributesOfItem(atPath: destURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let entry = OfflineTrackMetadata(
            track: track,
            audioFileName: fileName,
            fileSizeBytes: size,
            downloadedAt: Date()
        )
        try upsertIndex(entry)
        return entry
    }

    public func remove(videoId: String) throws {
        var items = allTracks()
        if let existing = items.first(where: { $0.track.id == videoId }) {
            let fileURL = directoryURL.appendingPathComponent(existing.audioFileName)
            try? FileManager.default.removeItem(at: fileURL)
        }
        items.removeAll { $0.track.id == videoId }
        try writeIndex(items)
    }

    public func removeAll() throws {
        for item in allTracks() {
            let fileURL = directoryURL.appendingPathComponent(item.audioFileName)
            try? FileManager.default.removeItem(at: fileURL)
        }
        try? FileManager.default.removeItem(at: indexURL)
    }

    public static func audioFileName(for videoId: String) -> String {
        let safe = videoId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return "\(safe.isEmpty ? "track" : safe).m4a"
    }

    public static func formatByteCount(_ bytes: Int64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        if mb >= 1024.0 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        let kb = Double(bytes) / 1024.0
        return String(format: "%.0f KB", max(kb, 0))
    }

    private func upsertIndex(_ entry: OfflineTrackMetadata) throws {
        var items = allTracks().filter { $0.track.id != entry.track.id }
        items.insert(entry, at: 0)
        try writeIndex(items)
    }

    private func writeIndex(_ items: [OfflineTrackMetadata]) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(items)
        try data.write(to: indexURL, options: .atomic)
    }
}
