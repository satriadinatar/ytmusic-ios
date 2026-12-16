import Foundation

public struct Track: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String?
    public let durationSeconds: Double
    public let artworkURL: URL?
    public let isExplicit: Bool

    public init(
        id: String,
        title: String,
        artist: String,
        album: String? = nil,
        durationSeconds: Double = 0,
        artworkURL: URL? = nil,
        isExplicit: Bool = false
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.artworkURL = artworkURL
        self.isExplicit = isExplicit
    }
}

public struct LyricLine: Identifiable, Equatable, Codable, Sendable {
    public let id: Int
    public let startTime: Double
    public let text: String

    public init(id: Int, startTime: Double, text: String) {
        self.id = id
        self.startTime = startTime
        self.text = text
    }
}

public struct LyricsDocument: Equatable, Codable, Sendable {
    public let lines: [LyricLine]
    public let isSynced: Bool
    public let source: String

    public init(lines: [LyricLine], isSynced: Bool, source: String) {
        self.lines = lines
        self.isSynced = isSynced
        self.source = source
    }

    /// Returns the index of the active lyric line for `playbackTime` (plus optional timing `offset`) in O(log n).
    public func activeLineIndex(at playbackTime: Double, offset: Double = 0) -> Int? {
        guard isSynced, !lines.isEmpty else { return nil }
        let adjusted = playbackTime + offset
        var low = 0
        var high = lines.count - 1
        var result: Int? = nil

        while low <= high {
            let mid = low + (high - low) / 2
            if lines[mid].startTime <= adjusted {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }
}
