import Foundation

/// A resolved playable audio stream for a YouTube Music videoId.
public struct ResolvedAudioStream: Equatable, Sendable {
    public let videoId: String
    /// Primary progressive AAC URL (itag 140/139), or HLS URL if progressive is unavailable.
    public let primaryURL: URL
    /// Optional audio-only HLS playlist URL (itag 234) or master manifest URL for fallback.
    public let hlsFallbackURL: URL?
    public let durationSeconds: Double
    /// Loudness relative to YouTube's -14 LUFS target (positive = louder).
    public let loudnessDb: Double?
    public let bitrate: Int?
    public let isHLS: Bool
    /// User-Agent header matching the InnerTube client that resolved this URL.
    public let userAgent: String

    public init(
        videoId: String,
        primaryURL: URL,
        hlsFallbackURL: URL? = nil,
        durationSeconds: Double = 0,
        loudnessDb: Double? = nil,
        bitrate: Int? = nil,
        isHLS: Bool = false,
        userAgent: String
    ) {
        self.videoId = videoId
        self.primaryURL = primaryURL
        self.hlsFallbackURL = hlsFallbackURL
        self.durationSeconds = durationSeconds
        self.loudnessDb = loudnessDb
        self.bitrate = bitrate
        self.isHLS = isHLS
        self.userAgent = userAgent
    }
}

public enum InnerTubeError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL
    case httpStatus(Int, String)
    case unplayable(status: String, reason: String)
    case noPlayableStream
    case invalidResponse
    case authenticationRequired

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid YouTube Music URL."
        case .httpStatus(let code, let message):
            return message.isEmpty ? "HTTP error \(code)." : "HTTP \(code): \(message)"
        case .unplayable(let status, let reason):
            return reason.isEmpty ? "Track unplayable (\(status))." : "\(status): \(reason)"
        case .noPlayableStream:
            return "No compatible AAC/HLS audio stream found."
        case .invalidResponse:
            return "Unexpected response format from YouTube Music."
        case .authenticationRequired:
            return "Sign in with Google to access this feature."
        }
    }
}

/// Pure-Swift stream & HLS selection helpers mirroring `ytm-rs/src/innertube.rs`.
public enum StreamFormatSelector {
    /// Protobuf key/value bytes for `acont=original` inside YouTube's URL-safe base64 `xtags`.
    private static let originalAudioMarker: [UInt8] = [
        0x05, 0x61, 0x63, 0x6F, 0x6E, 0x74, // \x05acont
        0x12, 0x08, 0x6F, 0x72, 0x69, 0x67, 0x69, 0x6E, 0x61, 0x6C, // \x12\x08original
    ]

    /// Returns true if YouTube's `xtags` marks this format as the original (non-dubbed) audio track.
    public static func isOriginalAudio(xtags: String) -> Bool {
        guard let decoded = decodeBase64URL(xtags) else { return false }
        return containsSubsequence(decoded, originalAudioMarker)
    }

    /// Selects the best format matching `itag` in the video's original language.
    /// Priority: `xtags` with `acont=original` -> `audioTrack.audioIsDefault == true` -> first match.
    public static func audioFormat(in formats: [[String: Any]], itag: Int) -> [String: Any]? {
        let matching = formats.filter { intValue($0["itag"]) == itag }
        guard !matching.isEmpty else { return nil }

        if let original = matching.first(where: {
            guard let xtags = $0["xtags"] as? String else { return false }
            return isOriginalAudio(xtags: xtags)
        }) {
            return original
        }

        if let defaultTrack = matching.first(where: {
            let track = $0["audioTrack"] as? [String: Any]
            return (track?["audioIsDefault"] as? Bool) == true
        }) {
            return defaultTrack
        }

        return matching.first
    }

    /// Picks the best iOS-native AAC format (`140` AAC-LC 128kbps, then `139` HE-AAC 48kbps).
    public static func pickBestAACFormat(in formats: [[String: Any]]) -> [String: Any]? {
        for itag in [140, 139] {
            if let format = audioFormat(in: formats, itag: itag),
               let urlStr = format["url"] as? String,
               !urlStr.isEmpty {
                return format
            }
        }
        return nil
    }

    /// Extracts loudness in dB relative to YouTube's -14 LUFS target.
    public static func extractLoudnessDb(response: [String: Any], format: [String: Any]?) -> Double? {
        if let db = doubleValue(format?["loudnessDb"]) {
            return db
        }
        guard let playerConfig = response["playerConfig"] as? [String: Any],
              let audioConfig = playerConfig["audioConfig"] as? [String: Any]
        else {
            return nil
        }
        let target = doubleValue(audioConfig["loudnessTargetLkfs"]) ?? -14.0
        if let trackLkfs = doubleValue(audioConfig["trackAbsoluteLoudnessLkfs"])
            ?? doubleValue(audioConfig["perceptualLoudnessDb"]) {
            return trackLkfs - target
        }
        return nil
    }

    /// Extracts the audio-only media playlist URI from an HLS master manifest for `groupId` (default `"234"`, AAC-LC).
    public static func extractHLSAudioPlaylist(
        masterM3U8: String,
        groupId: String = "234",
        audioTrackId: String? = nil
    ) -> String? {
        let groupMarker = "GROUP-ID=\"\(groupId)\""
        let candidates = masterM3U8
            .components(separatedBy: .newlines)
            .filter { line in
                line.hasPrefix("#EXT-X-MEDIA:")
                    && line.contains("TYPE=AUDIO")
                    && line.contains(groupMarker)
                    && line.contains("URI=\"")
            }

        guard !candidates.isEmpty else { return nil }

        let chosenLine: String
        if let trackId = audioTrackId,
           let matched = candidates.first(where: { $0.contains("YT-EXT-AUDIO-CONTENT-ID=\"\(trackId)\"") }) {
            chosenLine = matched
        } else {
            chosenLine = candidates[0]
        }

        guard let uriStart = chosenLine.range(of: "URI=\"")?.upperBound,
              let uriEnd = chosenLine[uriStart...].firstIndex(of: "\"")
        else {
            return nil
        }
        return String(chosenLine[uriStart..<uriEnd])
    }

    // MARK: - Helpers

    private static func decodeBase64URL(_ input: String) -> [UInt8]? {
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return Array(data)
    }

    private static func containsSubsequence(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        let limit = haystack.count - needle.count
        for i in 0...limit {
            var matched = true
            for j in 0..<needle.count {
                if haystack[i + j] != needle[j] {
                    matched = false
                    break
                }
            }
            if matched { return true }
        }
        return false
    }

    static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    static func doubleValue(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }
}
