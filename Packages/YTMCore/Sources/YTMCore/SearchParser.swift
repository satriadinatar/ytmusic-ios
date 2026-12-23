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

/// A radio tuner filter chip returned inside `/next` (`subHeaderChipCloud`), such as
/// *All*, *Familiar*, *Popular*, *Discover*, *Deep cuts*, *Chill*, or *Upbeat*.
public struct RadioChip: Identifiable, Hashable, Sendable {
    public var id: String { "\(title):\(params ?? playlistId ?? "default")" }
    public let title: String
    public let params: String?
    public let playlistId: String?
    public let isSelected: Bool

    public init(
        title: String,
        params: String? = nil,
        playlistId: String? = nil,
        isSelected: Bool = false
    ) {
        self.title = title
        self.params = params
        self.playlistId = playlistId
        self.isSelected = isSelected
    }
}

/// A single page of YouTube Music `/next` radio (`playlistPanelRenderer`) results.
public struct RadioPage: Equatable, Sendable {
    public let tracks: [Track]
    public let continuation: String?
    public let chips: [RadioChip]

    public init(tracks: [Track], continuation: String? = nil, chips: [RadioChip] = []) {
        self.tracks = tracks
        self.continuation = continuation
        self.chips = chips
    }
}

/// Parses YouTube Music `WEB_REMIX` `/search` JSON payloads into `[Track]`.
public enum SearchParser {
    public static func parseSearchPage(from json: [String: Any]) -> SearchPage {
        let (rows, continuationToken) = extractSearchRowsAndContinuation(from: json)
        let tracks = rows.compactMap { row -> Track? in
            guard let renderer = row["musicResponsiveListItemRenderer"] as? [String: Any] else {
                return nil
            }
            return parseSongRow(renderer)
        }
        return SearchPage(tracks: tracks, continuation: continuationToken)
    }

    /// Parses YouTube Music `/next` radio (`playlistPanelRenderer`) responses into `[Track]`.
    /// Unwraps `playlistPanelVideoWrapperRenderer` (used for signed-in / Premium official songs)
    /// and prefers official songs (`ATV`) over music videos/UGC (`OMV`/`UGC`) like `ytm-rs`.
    public static func parseRadioTracks(from json: [String: Any]) -> [Track] {
        parseRadioPage(from: json).tracks
    }

    /// Parses a `/next` radio initial or continuation payload into `(tracks, nextContinuation, chips)`.
    public static func parseRadioPage(from json: [String: Any]) -> RadioPage {
        let panel: [String: Any]?
        var chips: [RadioChip] = []
        if let contents = json["contents"] as? [String: Any],
           let watchNext = contents["singleColumnMusicWatchNextResultsRenderer"] as? [String: Any],
           let tabbed = watchNext["tabbedRenderer"] as? [String: Any],
           let results = tabbed["watchNextTabbedResultsRenderer"] as? [String: Any],
           let tabs = results["tabs"] as? [[String: Any]],
           let firstTab = tabs.first?["tabRenderer"] as? [String: Any],
           let tabContent = firstTab["content"] as? [String: Any],
           let queueRenderer = tabContent["musicQueueRenderer"] as? [String: Any] {
            chips = parseRadioChips(from: queueRenderer)
            let queueContent = queueRenderer["content"] as? [String: Any]
            panel = queueContent?["playlistPanelRenderer"] as? [String: Any]
        } else if let contContents = json["continuationContents"] as? [String: Any] {
            panel = contContents["playlistPanelContinuation"] as? [String: Any]
        } else {
            panel = nil
        }

        guard let panel else {
            return RadioPage(tracks: [], continuation: nil, chips: chips)
        }

        let items = panel["contents"] as? [[String: Any]] ?? []
        let parsed: [(track: Track, isUpload: Bool)] = items.compactMap { item in
            let wrapped = ((item["playlistPanelVideoWrapperRenderer"] as? [String: Any])?["primaryRenderer"] as? [String: Any])?["playlistPanelVideoRenderer"] as? [String: Any]
            guard let renderer = wrapped ?? (item["playlistPanelVideoRenderer"] as? [String: Any]),
                  let track = parsePanelVideoRenderer(renderer)
            else {
                return nil
            }
            return (track, isUserUpload(renderer))
        }

        // Drop user uploads (UGC) unless the radio has nothing else. Official music videos
        // (OMV) stay: they are often most of a chip's radio, and only their audio plays.
        let hasOfficial = parsed.contains { !$0.isUpload }
        let filtered = hasOfficial ? parsed.filter { !$0.isUpload } : parsed

        let continuations = panel["continuations"] as? [[String: Any]] ?? []
        let nextToken = continuations.compactMap { cont -> String? in
            if let radio = cont["nextRadioContinuationData"] as? [String: Any],
               let token = radio["continuation"] as? String, !token.isEmpty {
                return token
            }
            if let next = cont["nextContinuationData"] as? [String: Any],
               let token = next["continuation"] as? String, !token.isEmpty {
                return token
            }
            return nil
        }.first

        return RadioPage(tracks: filtered.map(\.track), continuation: nextToken, chips: chips)
    }

    private static func parseRadioChips(from queueRenderer: [String: Any]) -> [RadioChip] {
        guard let subHeader = queueRenderer["subHeaderChipCloud"] as? [String: Any],
              let cloud = subHeader["chipCloudRenderer"] as? [String: Any],
              let rawChips = cloud["chips"] as? [[String: Any]]
        else {
            return []
        }

        return rawChips.compactMap { entry in
            guard let chip = entry["chipCloudChipRenderer"] as? [String: Any] else { return nil }
            let runs = (chip["text"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
            let title = joinText(runs)
            guard !title.isEmpty else { return nil }
            let isSelected = chip["isSelected"] as? Bool ?? false

            let nav = chip["navigationEndpoint"] as? [String: Any]
            let queueCmd = nav?["queueUpdateCommand"] as? [String: Any]
            let fetchCmd = queueCmd?["fetchContentsCommand"] as? [String: Any]
            let watch = (nav?["watchEndpoint"] as? [String: Any])
                ?? (fetchCmd?["watchEndpoint"] as? [String: Any])
                ?? (nav?["watchPlaylistEndpoint"] as? [String: Any])
                ?? (fetchCmd?["watchPlaylistEndpoint"] as? [String: Any])
            let browse = nav?["browseEndpoint"] as? [String: Any]

            let params = (watch?["params"] as? String)
                ?? (browse?["params"] as? String)
                ?? (queueCmd?["params"] as? String)
            let playlistId = watch?["playlistId"] as? String

            return RadioChip(
                title: title,
                params: params,
                playlistId: playlistId,
                isSelected: isSelected
            )
        }
    }

    private static func parsePanelVideoRenderer(_ renderer: [String: Any]) -> Track? {
        guard let videoId = renderer["videoId"] as? String, !videoId.isEmpty else {
            return nil
        }

        let titleRuns = (renderer["title"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
        let title = joinText(titleRuns)
        guard !title.isEmpty else { return nil }

        let bylineRuns = (renderer["longBylineText"] as? [String: Any])?["runs"] as? [[String: Any]]
            ?? (renderer["shortBylineText"] as? [String: Any])?["runs"] as? [[String: Any]]
            ?? []
        let (rawArtist, album, _) = parseSubtitleRuns(bylineRuns)
        let artist = BrowseParser.cleanArtistSubtitle(rawArtist)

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

    private static func isUserUpload(_ renderer: [String: Any]) -> Bool {
        let nav = renderer["navigationEndpoint"] as? [String: Any]
        let watch = nav?["watchEndpoint"] as? [String: Any]
        let configs = watch?["watchEndpointMusicSupportedConfigs"] as? [String: Any]
        let musicConfig = configs?["watchEndpointMusicConfig"] as? [String: Any]
        let videoType = musicConfig?["musicVideoType"] as? String
        return videoType == "MUSIC_VIDEO_TYPE_UGC"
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
        let (artist, album, subtitleDuration) = parseSubtitleRuns(subtitleRuns)
        // Album, artist and playlist rows carry the duration in a fixed column instead.
        let duration = subtitleDuration > 0 ? subtitleDuration : fixedColumnDuration(renderer)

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

    private static func fixedColumnDuration(_ renderer: [String: Any]) -> Double {
        let columns = renderer["fixedColumns"] as? [[String: Any]] ?? []
        for column in columns {
            let cell = column["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any]
            let runs = (cell?["text"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
            if let duration = parseDuration(joinText(runs)) {
                return duration
            }
        }
        return 0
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
                // Uploads without a channel name lead with their view count instead.
                if !isAudienceCount(segText) {
                    artists.append(segText)
                }
            } else if album == nil && !isAudienceCount(segText) {
                // Fallback: second non-count segment is typically the album
                album = segText
            }
        }

        return (artists.joined(separator: ", "), album, duration)
    }

    /// "1.2M views", "35K likes" and the like, which sit in bylines next to real names.
    private static func isAudienceCount(_ text: String) -> Bool {
        text.range(
            of: #"^[\d.,]+\s*[KMB]?\s+(views?|plays?|likes?)$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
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
}
