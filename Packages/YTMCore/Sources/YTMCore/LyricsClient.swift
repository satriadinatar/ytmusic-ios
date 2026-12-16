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
        let primaryArtist = Self.primaryArtistName(BrowseParser.cleanArtistSubtitle(track.artist))

        // 1. Unison (keyed by videoId — matches ytm-rs, supports rich/word/line synced & plain)
        if let unison = await fetchFromUnison(
            videoId: track.id,
            title: cleanTitle,
            artist: primaryArtist,
            duration: track.durationSeconds
        ) {
            cache?.save(unison, videoId: track.id)
            return unison
        }

        // 2. LRCLib (/api/get + /api/search)
        if let lrcLib = await fetchFromLRCLib(
            title: cleanTitle,
            artist: primaryArtist,
            duration: track.durationSeconds
        ) {
            cache?.save(lrcLib, videoId: track.id)
            return lrcLib
        }

        return nil
    }

    /// Saves a fallback `LyricsDocument` (e.g. from YouTube Music's own Lyrics tab) to disk cache.
    public func cacheDocument(_ doc: LyricsDocument, videoId: String) {
        cache?.save(doc, videoId: videoId)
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

    private func fetchFromUnison(videoId: String, title: String, artist: String, duration: Double) async -> LyricsDocument? {
        var components = URLComponents(string: "https://unison.betterlyrics.org/lyrics")
        let items = [
            URLQueryItem(name: "v", value: videoId),
            URLQueryItem(name: "song", value: title),
            URLQueryItem(name: "artist", value: artist),
            URLQueryItem(name: "duration", value: String(Int(duration.rounded()))),
        ]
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

        // ytm-rs Unison format: { "data": { "format": "lrc"|"ttml"|"plain", "lyrics": "..." } }
        if let payload = json["data"] as? [String: Any],
           let format = payload["format"] as? String,
           let text = payload["lyrics"] as? String,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            switch format.lowercased() {
            case "lrc":
                return LRCParser.parse(text, source: "Unison")
            case "ttml":
                if let ttmlDoc = Self.parseTTML(text, source: "Unison") {
                    return ttmlDoc
                }
            case "plain":
                return LRCParser.parse(text, source: "Unison")
            default:
                break
            }
        }

        if let lrc = json["lrc"] as? String, !lrc.isEmpty {
            return LRCParser.parse(lrc, source: "Unison")
        }
        if let synced = json["syncedLyrics"] as? String, !synced.isEmpty {
            return LRCParser.parse(synced, source: "Unison")
        }
        return nil
    }

    /// Lightweight TTML `<p begin="...">...</p>` parser for Unison synced lyrics.
    public static func parseTTML(_ xml: String, source: String = "Unison") -> LyricsDocument? {
        guard let regex = try? NSRegularExpression(
            pattern: #"<p\b[^>]*\bbegin="([^"]+)"[^>]*>([\s\S]*?)</p>"#,
            options: [.caseInsensitive]
        ) else { return nil }

        let ns = xml as NSString
        let matches = regex.matches(in: xml, range: NSRange(location: 0, length: ns.length))
        var lines: [LyricLine] = []

        for match in matches {
            let beginStr = ns.substring(with: match.range(at: 1))
            let rawInner = ns.substring(with: match.range(at: 2))
            // Strip nested <span> tags and decode basic XML entities
            let stripped = rawInner
                .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&apos;", with: "'")
                .replacingOccurrences(of: "&#39;", with: "'")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !stripped.isEmpty, let start = parseTTMLTimestamp(beginStr) else { continue }
            lines.append(LyricLine(id: lines.count, startTime: start, text: stripped))
        }

        guard !lines.isEmpty else { return nil }
        return LyricsDocument(lines: lines, isSynced: true, source: source)
    }

    private static func parseTTMLTimestamp(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("s"), let secs = Double(trimmed.dropLast()) {
            return secs
        }
        let parts = trimmed.split(separator: ":")
        if parts.count == 3,
           let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) {
            return h * 3600 + m * 60 + s
        }
        if parts.count == 2,
           let m = Double(parts[0]), let s = Double(parts[1]) {
            return m * 60 + s
        }
        return Double(trimmed)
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
