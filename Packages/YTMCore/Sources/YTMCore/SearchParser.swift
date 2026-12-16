import Foundation

/// A single page of YouTube Music search results.
public struct SearchPage: Equatable, Sendable {
    public let tracks: [Track]
    public let continuation: String?

    public init(tracks: [Track], continuation: String? = nil) {
        self.tracks = tracks
        self.continuation = continuation
    }
}

/// Parses YouTube Music `WEB_REMIX` `/search` JSON payloads into `[Track]`.
public enum SearchParser {
    public static func parseSearchPage(from json: [String: Any]) -> SearchPage {
        var rows: [[String: Any]] = []
        var continuationToken: String? = nil

        // Primary tabbed search response
        if let contents = json["contents"] as? [String: Any],
           let tabbed = contents["tabbedSearchResultsRenderer"] as? [String: Any],
           let tabs = tabbed["tabs"] as? [[String: Any]],
           let firstTab = tabs.first?["tabRenderer"] as? [String: Any],
           let tabContent = firstTab["content"] as? [String: Any],
           let sectionList = tabContent["sectionListRenderer"] as? [String: Any],
           let sections = sectionList["contents"] as? [[String: Any]] {
            for section in sections {
                guard let shelf = section["musicShelfRenderer"] as? [String: Any] else { continue }
                if let items = shelf["contents"] as? [[String: Any]] {
                    rows.append(contentsOf: items)
                }
                if continuationToken == nil {
                    continuationToken = extractContinuation(from: shelf)
                }
            }
        } else if let contContents = json["continuationContents"] as? [String: Any],
                  let shelf = contContents["musicShelfContinuation"] as? [String: Any] {
            if let items = shelf["contents"] as? [[String: Any]] {
                rows.append(contentsOf: items)
            }
            continuationToken = extractContinuation(from: shelf)
        }

        let tracks = rows.compactMap { row -> Track? in
            guard let renderer = row["musicResponsiveListItemRenderer"] as? [String: Any] else {
                return nil
            }
            return parseSongRow(renderer)
        }

        return SearchPage(tracks: tracks, continuation: continuationToken)
    }

    /// Parses YouTube Music `/next` radio (`playlistPanelRenderer`) responses into `[Track]`.
    public static func parseRadioTracks(from json: [String: Any]) -> [Track] {
        guard let contents = json["contents"] as? [String: Any],
              let watchNext = contents["singleColumnMusicWatchNextResultsRenderer"] as? [String: Any],
              let tabbed = watchNext["tabbedRenderer"] as? [String: Any],
              let results = tabbed["watchNextTabbedResultsRenderer"] as? [String: Any],
              let tabs = results["tabs"] as? [[String: Any]],
              let firstTab = tabs.first?["tabRenderer"] as? [String: Any],
              let tabContent = firstTab["content"] as? [String: Any],
              let queueRenderer = tabContent["musicQueueRenderer"] as? [String: Any],
              let queueContent = queueRenderer["content"] as? [String: Any],
              let panel = queueContent["playlistPanelRenderer"] as? [String: Any],
              let items = panel["contents"] as? [[String: Any]]
        else {
            return []
        }

        return items.compactMap { item -> Track? in
            guard let renderer = item["playlistPanelVideoRenderer"] as? [String: Any],
                  let videoId = renderer["videoId"] as? String,
                  !videoId.isEmpty
            else {
                return nil
            }

            let titleRuns = (renderer["title"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
            let title = joinText(titleRuns)
            guard !title.isEmpty else { return nil }

            let bylineRuns = (renderer["longBylineText"] as? [String: Any])?["runs"] as? [[String: Any]]
                ?? (renderer["shortBylineText"] as? [String: Any])?["runs"] as? [[String: Any]]
                ?? []
            let (artist, album, _) = parseSubtitleRuns(bylineRuns)

            let lengthRuns = (renderer["lengthText"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
            let duration = parseDuration(joinText(lengthRuns)) ?? 0

            let thumbnails = ((renderer["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]) ?? []
            let bestThumb = thumbnails.max { (($0["width"] as? Int) ?? 0) < (($1["width"] as? Int) ?? 0) }
            let artworkURL = (bestThumb?["url"] as? String).flatMap(URL.init(string:))

            let isExplicit = hasExplicitBadge(in: renderer)

            return Track(
                id: videoId,
                title: title,
                artist: artist.isEmpty ? "Unknown Artist" : artist,
                album: album,
                durationSeconds: duration,
                artworkURL: artworkURL,
                isExplicit: isExplicit
            )
        }
    }

    /// Parses a `musicResponsiveListItemRenderer` representing a song into a `Track`.
    public static func parseSongRow(_ renderer: [String: Any]) -> Track? {
        guard let videoId = extractVideoId(from: renderer), !videoId.isEmpty else {
            return nil
        }

        let columns = renderer["flexColumns"] as? [[String: Any]] ?? []
        let titleRuns = flexColumnRuns(columns, at: 0)
        let title = titleRuns.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        let subtitleRuns = flexColumnRuns(columns, at: 1)
        let (artist, album, duration) = parseSubtitleRuns(subtitleRuns)

        let artworkURL = extractBestThumbnailURL(from: renderer)
        let isExplicit = hasExplicitBadge(in: renderer)

        return Track(
            id: videoId,
            title: title,
            artist: artist.isEmpty ? "Unknown Artist" : artist,
            album: album,
            durationSeconds: duration,
            artworkURL: artworkURL,
            isExplicit: isExplicit
        )
    }

    /// Parses `"m:ss"` or `"h:mm:ss"` into seconds.
    public static func parseDuration(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var total = 0.0
        for part in parts {
            guard let value = Double(part), value >= 0 else { return nil }
            total = total * 60.0 + value
        }
        return total
    }

    // MARK: - Private JSON Navigation

    private static func extractVideoId(from renderer: [String: Any]) -> String? {
        if let playlistItemData = renderer["playlistItemData"] as? [String: Any],
           let videoId = playlistItemData["videoId"] as? String,
           !videoId.isEmpty {
            return videoId
        }

        if let overlay = renderer["overlay"] as? [String: Any],
           let thumbOverlay = overlay["musicItemThumbnailOverlayRenderer"] as? [String: Any],
           let content = thumbOverlay["content"] as? [String: Any],
           let playButton = content["musicPlayButtonRenderer"] as? [String: Any],
           let endpoint = playButton["playNavigationEndpoint"] as? [String: Any],
           let watch = endpoint["watchEndpoint"] as? [String: Any],
           let videoId = watch["videoId"] as? String,
           !videoId.isEmpty {
            return videoId
        }

        let columns = renderer["flexColumns"] as? [[String: Any]] ?? []
        for run in flexColumnRuns(columns, at: 0) {
            if let nav = run["navigationEndpoint"] as? [String: Any],
               let watch = nav["watchEndpoint"] as? [String: Any],
               let videoId = watch["videoId"] as? String,
               !videoId.isEmpty {
                return videoId
            }
        }
        return nil
    }

    private static func flexColumnRuns(_ columns: [[String: Any]], at index: Int) -> [[String: Any]] {
        guard index < columns.count,
              let col = columns[index]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
              let text = col["text"] as? [String: Any],
              let runs = text["runs"] as? [[String: Any]]
        else {
            return []
        }
        return runs
    }

    private static func parseSubtitleRuns(_ runs: [[String: Any]]) -> (artist: String, album: String?, duration: Double) {
        // Split runs by the bullet separator " • "
        var segments: [[[String: Any]]] = [[]]
        for run in runs {
            let text = (run["text"] as? String) ?? ""
            if text.trimmingCharacters(in: .whitespacesAndNewlines) == "•" {
                segments.append([])
            } else {
                segments[segments.count - 1].append(run)
            }
        }
        segments = segments.filter { !$0.isEmpty }

        // Drop leading type label like "Song" / "Video" when present
        if let first = segments.first {
            let firstText = joinText(first).lowercased()
            if ["song", "video", "episode", "single"].contains(firstText) {
                segments.removeFirst()
            }
        }

        var duration: Double = 0
        if let last = segments.last, let parsedDuration = parseDuration(joinText(last)) {
            duration = parsedDuration
            segments.removeLast()
        }

        var artists: [String] = []
        var album: String? = nil

        for (idx, seg) in segments.enumerated() {
            let segText = joinText(seg)
            guard !segText.isEmpty else { continue }

            // Check if this segment links to an album
            let isAlbum = seg.contains { run in
                let nav = run["navigationEndpoint"] as? [String: Any]
                let browse = nav?["browseEndpoint"] as? [String: Any]
                let configs = browse?["browseEndpointContextSupportedConfigs"] as? [String: Any]
                let musicConfig = configs?["browseEndpointContextMusicConfig"] as? [String: Any]
                let pageType = musicConfig?["pageType"] as? String
                return pageType == "MUSIC_PAGE_TYPE_ALBUM"
            }

            if isAlbum {
                album = segText
            } else if idx == 0 {
                artists.append(segText)
            } else if album == nil && !segText.lowercased().contains("play") && !segText.lowercased().contains("view") {
                // Fallback: second non-play-count segment is typically the album
                album = segText
            }
        }

        return (artists.joined(separator: ", "), album, duration)
    }

    private static func joinText(_ runs: [[String: Any]]) -> String {
        runs.compactMap { $0["text"] as? String }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractBestThumbnailURL(from renderer: [String: Any]) -> URL? {
        guard let thumb = renderer["thumbnail"] as? [String: Any],
              let musicThumb = thumb["musicThumbnailRenderer"] as? [String: Any],
              let inner = musicThumb["thumbnail"] as? [String: Any],
              let thumbnails = inner["thumbnails"] as? [[String: Any]]
        else {
            return nil
        }

        let best = thumbnails.max { lhs, rhs in
            let lw = (lhs["width"] as? Int) ?? 0
            let rw = (rhs["width"] as? Int) ?? 0
            return lw < rw
        }
        guard let urlStr = best?["url"] as? String else { return nil }
        return URL(string: urlStr)
    }

    private static func hasExplicitBadge(in renderer: [String: Any]) -> Bool {
        guard let badges = renderer["badges"] as? [[String: Any]] else { return false }
        return badges.contains { badge in
            guard let inline = badge["musicInlineBadgeRenderer"] as? [String: Any],
                  let icon = inline["icon"] as? [String: Any],
                  let iconType = icon["iconType"] as? String
            else {
                return false
            }
            return iconType == "MUSIC_EXPLICIT_BADGE"
        }
    }

    private static func extractContinuation(from shelf: [String: Any]) -> String? {
        guard let continuations = shelf["continuations"] as? [[String: Any]],
              let first = continuations.first,
              let nextData = first["nextContinuationData"] as? [String: Any],
              let token = nextData["continuation"] as? String
        else {
            return nil
        }
        return token
    }
}
