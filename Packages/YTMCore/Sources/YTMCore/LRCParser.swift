import Foundation

/// Parses standard LRC synced lyrics (`[mm:ss.xx]` or `[mm:ss.xxx]`),
/// including repeated multi-timestamp lines (`[00:10.00][01:10.00]Chorus`).
public enum LRCParser {
    public static func parse(_ raw: String, source: String = "LRCLib") -> LyricsDocument {
        var parsed: [(Double, String)] = []

        for rawLine in raw.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            var timestamps: [Double] = []
            var cursor = trimmed.startIndex

            while cursor < trimmed.endIndex, trimmed[cursor] == "[" {
                guard let closing = trimmed[cursor...].firstIndex(of: "]") else {
                    break
                }
                let inside = trimmed[trimmed.index(after: cursor)..<closing]
                if let seconds = parseTimestamp(String(inside)) {
                    timestamps.append(seconds)
                    cursor = trimmed.index(after: closing)
                } else {
                    // Metadata tag like [ar:Artist] or [ti:Title]
                    timestamps.removeAll()
                    cursor = trimmed.endIndex
                    break
                }
            }

            guard !timestamps.isEmpty else { continue }
            let rawText = String(trimmed[cursor...]).trimmingCharacters(in: .whitespaces)
            let lyricText = stripEnhancedWordTags(rawText)
            for ts in timestamps {
                parsed.append((ts, lyricText))
            }
        }

        if parsed.isEmpty {
            let plainLines = raw
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .enumerated()
                .map { LyricLine(id: $0.offset, startTime: 0, text: $0.element) }
            return LyricsDocument(lines: plainLines, isSynced: false, source: source)
        }

        parsed.sort { $0.0 < $1.0 }
        let lines = parsed.enumerated().map { idx, pair in
            LyricLine(id: idx, startTime: pair.0, text: pair.1)
        }
        return LyricsDocument(lines: lines, isSynced: true, source: source)
    }

    private static func parseTimestamp(_ text: String) -> Double? {
        let parts = text.split(separator: ":", maxSplits: 1)
        guard parts.count == 2,
              let minutes = Double(parts[0]),
              let seconds = Double(parts[1]),
              minutes >= 0,
              seconds >= 0
        else {
            return nil
        }
        return minutes * 60.0 + seconds
    }

    /// Removes inline enhanced-LRC word timestamps like `<00:12.34>` while preserving lyric text.
    private static func stripEnhancedWordTags(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var output = ""
        output.reserveCapacity(text.count)
        var cursor = text.startIndex
        while cursor < text.endIndex {
            if text[cursor] == "<",
               let close = text[cursor...].firstIndex(of: ">") {
                let inside = String(text[text.index(after: cursor)..<close])
                if parseTimestamp(inside) != nil {
                    cursor = text.index(after: close)
                    continue
                }
            }
            output.append(text[cursor])
            cursor = text.index(after: cursor)
        }
        return output
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}
