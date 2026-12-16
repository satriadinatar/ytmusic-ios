import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Lightweight disk cache storing fetched `LyricsDocument` JSON files keyed by `videoId`.
public struct LyricsDiskCache: Sendable {
    public let directoryURL: URL

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    public func load(videoId: String) -> LyricsDocument? {
        let url = fileURL(for: videoId)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LyricsDocument.self, from: data)
    }

    public func save(_ document: LyricsDocument, videoId: String) {
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(document)
            try data.write(to: fileURL(for: videoId), options: .atomic)
        } catch {
            // Non-fatal cache write failure
        }
    }

    private func fileURL(for videoId: String) -> URL {
        let safe = videoId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return directoryURL.appendingPathComponent("\(safe.isEmpty ? "unknown" : safe).json")
    }
}

/// Fetches time-synced lyrics from LRCLib (primary) and Unison / Better Lyrics (fallback),
/// with optional on-disk caching keyed by `videoId`.
public actor LyricsClient {
    private let transport: HTTPTransport
    private let cache: LyricsDiskCache?
    private static let userAgent = "ytmusic-ios/0.1.0 (https://github.com/satriadinatar/ytmusic-ios)"

    public init(
        transport: HTTPTransport = URLSessionTransport(),
        cacheDirectory: URL? = nil
    ) {
        self.transport = transport
        self.cache = cacheDirectory.map(LyricsDiskCache.init(directoryURL:))
    }

    /// Fetches synced (or plain fallback) lyrics for `track`, checking disk cache first.
    public func fetchLyrics(for track: Track) async -> LyricsDocument? {
        if let cached = cache?.load(videoId: track.id) {
            return cached
        }

        let cleanTitle = Self.cleanTrackTitle(track.title)
        let primaryArtist = Self.primaryArtistName(track.artist)

        if let lrcLib = await fetchFromLRCLib(
            title: cleanTitle,
            artist: primaryArtist,
            duration: track.durationSeconds
        ) {
            cache?.save(lrcLib, videoId: track.id)
            return lrcLib
        }

        if let unison = await fetchFromUnison(
            title: cleanTitle,
            artist: primaryArtist,
            duration: track.durationSeconds
        ) {
            cache?.save(unison, videoId: track.id)
            return unison
        }

        return nil
    }

    // MARK: - Providers

    private func fetchFromLRCLib(title: String, artist: String, duration: Double) async -> LyricsDocument? {
        // 1. Exact lookup via /api/get
        var getComponents = URLComponents(string: "https://lrclib.net/api/get")
        var queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
        ]
        if duration > 0 {
            queryItems.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        getComponents?.queryItems = queryItems

        if let url = getComponents?.url,
           let doc = await requestLRCLibSingle(url: url) {
            return doc
        }

        // 2. Fallback search via /api/search
        var searchComponents = URLComponents(string: "https://lrclib.net/api/search")
        searchComponents?.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
        ]

        guard let searchURL = searchComponents?.url else { return nil }
        var request = URLRequest(url: searchURL)
        request.timeoutInterval = 10
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, status) = try? await transport.send(request),
              (200..<300).contains(status),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !items.isEmpty
        else {
            return nil
        }

        // Prefer synced lyrics closest in duration
        let best = items.min { lhs, rhs in
            let lSynced = ((lhs["syncedLyrics"] as? String)?.isEmpty == false)
            let rSynced = ((rhs["syncedLyrics"] as? String)?.isEmpty == false)
            if lSynced != rSynced { return lSynced }

            let lDur = (lhs["duration"] as? Double) ?? 0
            let rDur = (rhs["duration"] as? Double) ?? 0
            return abs(lDur - duration) < abs(rDur - duration)
        }

        guard let chosen = best else { return nil }
        return Self.documentFromLRCLibObject(chosen)
    }

    private func requestLRCLibSingle(url: URL) async -> LyricsDocument? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, status) = try? await transport.send(request),
              (200..<300).contains(status),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return Self.documentFromLRCLibObject(obj)
    }

    private static func documentFromLRCLibObject(_ obj: [String: Any]) -> LyricsDocument? {
        if let synced = obj["syncedLyrics"] as? String, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return LRCParser.parse(synced, source: "LRCLib")
        }
        if let plain = obj["plainLyrics"] as? String, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return LRCParser.parse(plain, source: "LRCLib")
        }
        return nil
    }

    private func fetchFromUnison(title: String, artist: String, duration: Double) async -> LyricsDocument? {
        var components = URLComponents(string: "https://unison.betterlyrics.org/lyrics")
        var items = [
            URLQueryItem(name: "song", value: title),
            URLQueryItem(name: "artist", value: artist),
        ]
        if duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        components?.queryItems = items

        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, status) = try? await transport.send(request),
              (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }

        if let lrc = json["lrc"] as? String, !lrc.isEmpty {
            return LRCParser.parse(lrc, source: "Unison")
        }
        if let synced = json["syncedLyrics"] as? String, !synced.isEmpty {
            return LRCParser.parse(synced, source: "Unison")
        }
        if let rawLines = json["lines"] as? [[String: Any]] {
            let parsedLines: [LyricLine] = rawLines.enumerated().compactMap { idx, item in
                guard let text = item["words"] as? String ?? item["text"] as? String else { return nil }
                let startMs = StreamFormatSelector.doubleValue(item["startTimeMs"]) ?? 0
                return LyricLine(id: idx, startTime: startMs / 1000.0, text: text)
            }
            if !parsedLines.isEmpty {
                let hasTimestamps = parsedLines.contains { $0.startTime > 0 }
                return LyricsDocument(lines: parsedLines, isSynced: hasTimestamps, source: "Unison")
            }
        }
        return nil
    }

    // MARK: - Title / Artist Normalization

    public static func cleanTrackTitle(_ title: String) -> String {
        var cleaned = title
        let suffixes = [
            "(Official Video)", "(Official Audio)", "(Official Music Video)",
            "(Lyric Video)", "(Audio)", "[Official Video]", "[Official Audio]",
        ]
        for suffix in suffixes {
            cleaned = cleaned.replacingOccurrences(of: suffix, with: "", options: .caseInsensitive)
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func primaryArtistName(_ artist: String) -> String {
        let first = artist
            .components(separatedBy: CharacterSet(charactersIn: ",&"))
            .first ?? artist
        return first.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
