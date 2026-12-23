import Foundation

/// A home/browse card representing a playable song, playlist, album, or artist.
public struct BrowseCard: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case song(Track)
        case playlist(browseId: String)
        case album(browseId: String)
        case artist(browseId: String)
    }

    public let id: String
    public let title: String
    public let subtitle: String
    public let artworkURL: URL?
    public let kind: Kind

    public init(id: String, title: String, subtitle: String, artworkURL: URL? = nil, kind: Kind) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.kind = kind
    }

    public var isRoundArtwork: Bool {
        if case .artist = kind { return true }
        return false
    }
}

/// A mood/activity filter chip shown at the top of Home (`chipCloudRenderer`).
public struct BrowseChip: Identifiable, Hashable, Sendable {
    public var id: String { "\(title):\(params ?? "default")" }
    public let title: String
    public let params: String?
    public let isSelected: Bool

    public init(title: String, params: String? = nil, isSelected: Bool = false) {
        self.title = title
        self.params = params
        self.isSelected = isSelected
    }
}

/// A page of the YouTube Music Home feed with mood chips, shelves, and continuation token.
public struct HomePage: Equatable, Sendable {
    public let chips: [BrowseChip]
    public let shelves: [HomeShelf]
    public let continuation: String?

    public init(chips: [BrowseChip] = [], shelves: [HomeShelf] = [], continuation: String? = nil) {
        self.chips = chips
        self.shelves = shelves
        self.continuation = continuation
    }
}

/// Parsed YouTube Music Charts (`FEmusic_charts`) result for a country or global (`ZZ`).
public struct ChartsResult: Equatable, Sendable {
    public let topSongs: [Track]
    public let playlists: [BrowseCard]

    public init(topSongs: [Track] = [], playlists: [BrowseCard] = []) {
        self.topSongs = topSongs
        self.playlists = playlists
    }

    public var isEmpty: Bool {
        topSongs.isEmpty && playlists.isEmpty
    }
}

/// A horizontal or vertical shelf on the YouTube Music Home feed (e.g. Quick Picks, Listen Again, Mixed for You).
public struct HomeShelf: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let items: [BrowseCard]

    public init(id: String, title: String, items: [BrowseCard]) {
        self.id = id
        self.title = title
        self.items = items
    }
}

/// A playlist entry in the user's YouTube Music Library (`FEmusic_liked_playlists`).
public struct LibraryPlaylist: Identifiable, Hashable, Sendable {
    public let id: String // browseId (e.g. "VLLM" or "VLPL...")
    public let title: String
    public let subtitle: String
    public let artworkURL: URL?

    public init(id: String, title: String, subtitle: String = "", artworkURL: URL? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
    }
}

/// Song rating state returned by YouTube Music.
public enum LikeStatus: String, Sendable, Equatable {
    case liked = "LIKE"
    case disliked = "DISLIKE"
    case indifferent = "INDIFFERENT"
}

/// Parses YouTube Music `WEB_REMIX` `/browse` JSON payloads for Home, Library, Playlists, and History.
public enum BrowseParser {

    // MARK: - Home Feed (FEmusic_home)

    public static func parseHomeShelves(from json: [String: Any]) -> [HomeShelf] {
        parseHomePage(from: json).shelves
    }

    /// Parses the initial `FEmusic_home` response into mood chips, shelves, and continuation token.
    public static func parseHomePage(from json: [String: Any]) -> HomePage {
        guard let sectionList = extractSectionList(from: json) else {
            return HomePage()
        }

        let rawChips = ((sectionList["header"] as? [String: Any])?["chipCloudRenderer"] as? [String: Any])?["chips"] as? [[String: Any]] ?? []
        let chips: [BrowseChip] = rawChips.compactMap { entry in
            guard let chip = entry["chipCloudChipRenderer"] as? [String: Any] else { return nil }
            let title = extractText(chip["text"])
            guard !title.isEmpty else { return nil }
            let isSelected = chip["isSelected"] as? Bool ?? false
            // Match ytm-rs: tapping a selected chip uses `onDeselectedCommand` to return to default Home
            let endpoint = (isSelected ? chip["onDeselectedCommand"] : chip["navigationEndpoint"]) as? [String: Any]
            let params = (endpoint?["browseEndpoint"] as? [String: Any])?["params"] as? String
            return BrowseChip(title: title, params: params, isSelected: isSelected)
        }

        let sections = sectionList["contents"] as? [[String: Any]] ?? []
        let shelves = parseShelves(from: sections, idPrefix: "p0")
        let token = extractContinuation(from: sectionList)
        return HomePage(chips: chips, shelves: shelves, continuation: token)
    }

    /// Parses a `FEmusic_home` continuation response (`sectionListContinuation`).
    public static func parseHomeContinuation(from json: [String: Any], pageIndex: Int = 1) -> HomePage {
        guard let cont = json["continuationContents"] as? [String: Any],
              let sectionList = cont["sectionListContinuation"] as? [String: Any]
        else {
            return HomePage()
        }
        let sections = sectionList["contents"] as? [[String: Any]] ?? []
        let shelves = parseShelves(from: sections, idPrefix: "p\(pageIndex)")
        let token = extractContinuation(from: sectionList)
        return HomePage(chips: [], shelves: shelves, continuation: token)
    }

    /// Parses `FEmusic_charts` into top songs (up to 100) and chart playlists (Top 100, Trending).
    public static func parseCharts(from json: [String: Any]) -> ChartsResult {
        guard let sectionList = extractSectionList(from: json) else {
            return ChartsResult()
        }
        let sections = sectionList["contents"] as? [[String: Any]] ?? []
        var topSongs: [Track] = []
        var playlists: [BrowseCard] = []
        var seenSongs = Set<String>()
        var seenPlaylists = Set<String>()

        for section in sections {
            let items: [[String: Any]]
            if let carousel = section["musicCarouselShelfRenderer"] as? [String: Any] {
                items = carousel["contents"] as? [[String: Any]] ?? []
            } else if let shelf = section["musicShelfRenderer"] as? [String: Any] {
                items = shelf["contents"] as? [[String: Any]] ?? []
            } else {
                continue
            }

            for item in items {
                if let twoRow = item["musicTwoRowItemRenderer"] as? [String: Any],
                   let card = parseTwoRowCard(twoRow),
                   case .playlist = card.kind,
                   seenPlaylists.insert(card.id).inserted {
                    playlists.append(card)
                } else if topSongs.count < 100,
                          let row = item["musicResponsiveListItemRenderer"] as? [String: Any],
                          let track = SearchParser.parseSongRow(row),
                          seenSongs.insert(track.id).inserted {
                    topSongs.append(track)
                }
            }
        }

        return ChartsResult(topSongs: topSongs, playlists: playlists)
    }

    private static func parseShelves(from sections: [[String: Any]], idPrefix: String) -> [HomeShelf] {
        var shelves: [HomeShelf] = []

        for (index, section) in sections.enumerated() {
            if let carousel = section["musicCarouselShelfRenderer"] as? [String: Any] {
                let header = (carousel["header"] as? [String: Any])?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any]
                let title = extractText(header?["title"])
                let rawItems = carousel["contents"] as? [[String: Any]] ?? []
                let cards = rawItems.compactMap(parseShelfItem)
                if !cards.isEmpty {
                    let shelfTitle = title.isEmpty ? "Recommended" : title
                    shelves.append(HomeShelf(id: "\(idPrefix)-\(index)-\(shelfTitle)", title: shelfTitle, items: cards))
                }
            } else if let shelf = section["musicShelfRenderer"] as? [String: Any] {
                let title = extractText(shelf["title"])
                let rawItems = shelf["contents"] as? [[String: Any]] ?? []
                let cards = rawItems.compactMap(parseShelfItem)
                if !cards.isEmpty {
                    let shelfTitle = title.isEmpty ? "Quick Picks" : title
                    shelves.append(HomeShelf(id: "\(idPrefix)-\(index)-\(shelfTitle)", title: shelfTitle, items: cards))
                }
            } else if let grid = section["gridRenderer"] as? [String: Any] {
                let header = (grid["header"] as? [String: Any])?["gridHeaderRenderer"] as? [String: Any]
                let title = extractText(header?["title"])
                let rawItems = grid["items"] as? [[String: Any]] ?? []
                let cards = rawItems.compactMap(parseShelfItem)
                if !cards.isEmpty {
                    let shelfTitle = title.isEmpty ? "Explore" : title
                    shelves.append(HomeShelf(id: "\(idPrefix)-\(index)-\(shelfTitle)", title: shelfTitle, items: cards))
                }
            }
        }

        return shelves
    }

    // MARK: - Library Playlists (FEmusic_liked_playlists)

    public static func parseLibraryPlaylists(from json: [String: Any]) -> [LibraryPlaylist] {
        let sections = extractSections(from: json)
        var playlists: [LibraryPlaylist] = []
        var seen = Set<String>()

        for section in sections {
            if let grid = section["gridRenderer"] as? [String: Any],
               let items = grid["items"] as? [[String: Any]] {
                for item in items {
                    if let twoRow = item["musicTwoRowItemRenderer"] as? [String: Any],
                       let playlist = parseTwoRowPlaylist(twoRow),
                       seen.insert(playlist.id).inserted {
                        playlists.append(playlist)
                    }
                }
            } else if let shelf = section["musicShelfRenderer"] as? [String: Any],
                      let items = shelf["contents"] as? [[String: Any]] {
                for item in items {
                    if let row = item["musicResponsiveListItemRenderer"] as? [String: Any],
                       let playlist = parseResponsivePlaylist(row),
                       seen.insert(playlist.id).inserted {
                        playlists.append(playlist)
                    }
                }
            }
        }

        return playlists
    }

    // MARK: - Track Lists (Liked Songs, History, Playlist / Album Detail)

    public static func parseTrackList(from json: [String: Any]) -> [Track] {
        var tracks: [Track] = []
        var seen = Set<String>()

        // Two-column browse layout (newer playlist/album detail pages)
        if let contents = json["contents"] as? [String: Any],
           let twoCol = contents["twoColumnBrowseResultsRenderer"] as? [String: Any],
           let secondary = twoCol["secondaryContents"] as? [String: Any],
           let sectionList = secondary["sectionListRenderer"] as? [String: Any],
           let sections = sectionList["contents"] as? [[String: Any]] {
            collectTracks(from: sections, into: &tracks, seen: &seen)
            tracks = filledFromAlbumHeader(tracks, twoColumn: twoCol)
        }

        // Standard single-column browse layout (Liked Songs, History, older playlists)
        let sections = extractSections(from: json)
        collectTracks(from: sections, into: &tracks, seen: &seen)

        // Fallback: Mix / radio responses formatted as playlistPanelRenderer
        if tracks.isEmpty {
            for track in SearchParser.parseRadioTracks(from: json) {
                if seen.insert(track.id).inserted {
                    tracks.append(track)
                }
            }
        }

        return tracks
    }

    /// Token for the rows after the first page of a playlist or song list.
    public static func trackListContinuation(from json: [String: Any]) -> String? {
        let twoColumn = (json["contents"] as? [String: Any])?["twoColumnBrowseResultsRenderer"] as? [String: Any]
        let secondary = (twoColumn?["secondaryContents"] as? [String: Any])?["sectionListRenderer"] as? [String: Any]
        let sections = (secondary?["contents"] as? [[String: Any]] ?? []) + extractSections(from: json)
        for section in sections {
            guard let shelf = (section["musicPlaylistShelfRenderer"] ?? section["musicShelfRenderer"]) as? [String: Any]
            else { continue }
            if let token = continuationToken(in: shelf["contents"] as? [[String: Any]] ?? [], shelf: shelf) {
                return token
            }
        }
        return nil
    }

    /// Parses a follow-up page of `trackListContinuation`.
    public static func parseTrackListContinuation(from json: [String: Any]) -> (tracks: [Track], continuation: String?) {
        let actions = json["onResponseReceivedActions"] as? [[String: Any]] ?? []
        var items = actions.flatMap {
            ($0["appendContinuationItemsAction"] as? [String: Any])?["continuationItems"] as? [[String: Any]] ?? []
        }
        let contents = json["continuationContents"] as? [String: Any]
        let shelf = (contents?["musicPlaylistShelfContinuation"] ?? contents?["musicShelfContinuation"]) as? [String: Any]
        items += shelf?["contents"] as? [[String: Any]] ?? []

        let tracks = items.compactMap { item in
            (item["musicResponsiveListItemRenderer"] as? [String: Any]).flatMap(SearchParser.parseSongRow)
        }
        return (tracks, continuationToken(in: items, shelf: shelf ?? [:]))
    }

    // MARK: - Internal Helpers

    private static func continuationToken(in items: [[String: Any]], shelf: [String: Any]) -> String? {
        for item in items {
            let endpoint = (item["continuationItemRenderer"] as? [String: Any])?["continuationEndpoint"] as? [String: Any]
            let direct = endpoint?["continuationCommand"] as? [String: Any]
            let commands = (endpoint?["commandExecutorCommand"] as? [String: Any])?["commands"] as? [[String: Any]]
            let nested = commands?.lazy.compactMap { $0["continuationCommand"] as? [String: Any] }.first
            if let token = (direct ?? nested)?["token"] as? String, !token.isEmpty {
                return token
            }
        }
        return extractContinuation(from: shelf)
    }

    /// Album pages name the artist and cover once, in the header, not on every row.
    private static func filledFromAlbumHeader(_ tracks: [Track], twoColumn: [String: Any]) -> [Track] {
        let tab = (twoColumn["tabs"] as? [[String: Any]])?.first?["tabRenderer"] as? [String: Any]
        let list = (tab?["content"] as? [String: Any])?["sectionListRenderer"] as? [String: Any]
        let sections = list?["contents"] as? [[String: Any]] ?? []
        guard let header = sections.lazy
            .compactMap({ $0["musicResponsiveHeaderRenderer"] as? [String: Any] })
            .first
        else { return tracks }

        // Playlists have this header too, but their owner is not the artist of the songs.
        let kind = extractText(header["subtitle"])
        guard ["Album", "Single", "EP"].contains(where: { kind.hasPrefix($0) }) else { return tracks }

        let artist = extractText(header["straplineTextOne"])
        let title = extractText(header["title"])
        let cover = extractBestThumbnail(from: header)

        return tracks.map { track in
            Track(
                id: track.id,
                title: track.title,
                artist: track.artist == "Unknown Artist" && !artist.isEmpty ? artist : track.artist,
                album: track.album ?? (title.isEmpty ? nil : title),
                durationSeconds: track.durationSeconds,
                artworkURL: track.artworkURL ?? cover,
                isExplicit: track.isExplicit
            )
        }
    }

    private static func collectTracks(from sections: [[String: Any]], into tracks: inout [Track], seen: inout Set<String>) {
        for section in sections {
            let rawItems: [[String: Any]]
            if let playlistShelf = section["musicPlaylistShelfRenderer"] as? [String: Any] {
                rawItems = playlistShelf["contents"] as? [[String: Any]] ?? []
            } else if let shelf = section["musicShelfRenderer"] as? [String: Any] {
                rawItems = shelf["contents"] as? [[String: Any]] ?? []
            } else {
                continue
            }

            for item in rawItems {
                guard let renderer = item["musicResponsiveListItemRenderer"] as? [String: Any],
                      let track = SearchParser.parseSongRow(renderer)
                else { continue }
                if seen.insert(track.id).inserted {
                    tracks.append(track)
                }
            }
        }
    }

    private static func extractSectionList(from json: [String: Any]) -> [String: Any]? {
        guard let contents = json["contents"] as? [String: Any],
              let singleCol = contents["singleColumnBrowseResultsRenderer"] as? [String: Any],
              let tabs = singleCol["tabs"] as? [[String: Any]]
        else {
            return nil
        }

        let selectedTab = tabs.first { ($0["tabRenderer"] as? [String: Any])?["selected"] as? Bool == true }
            ?? tabs.first
        guard let tabRenderer = selectedTab?["tabRenderer"] as? [String: Any],
              let tabContent = tabRenderer["content"] as? [String: Any],
              let sectionList = tabContent["sectionListRenderer"] as? [String: Any]
        else {
            return nil
        }
        return sectionList
    }

    private static func extractSections(from json: [String: Any]) -> [[String: Any]] {
        extractSectionList(from: json)?["contents"] as? [[String: Any]] ?? []
    }

    private static func extractContinuation(from sectionList: [String: Any]) -> String? {
        guard let continuations = sectionList["continuations"] as? [[String: Any]],
              let first = continuations.first
        else { return nil }
        if let next = first["nextContinuationData"] as? [String: Any],
           let token = next["continuation"] as? String, !token.isEmpty {
            return token
        }
        if let reload = first["reloadContinuationData"] as? [String: Any],
           let token = reload["continuation"] as? String, !token.isEmpty {
            return token
        }
        return nil
    }

    private static func parseShelfItem(_ item: [String: Any]) -> BrowseCard? {
        if let row = item["musicResponsiveListItemRenderer"] as? [String: Any],
           let track = SearchParser.parseSongRow(row) {
            return BrowseCard(
                id: track.id,
                title: track.title,
                subtitle: track.album.map { "\(track.artist) • \($0)" } ?? track.artist,
                artworkURL: track.artworkURL,
                kind: .song(track)
            )
        }

        if let twoRow = item["musicTwoRowItemRenderer"] as? [String: Any] {
            return parseTwoRowCard(twoRow)
        }

        return nil
    }

    private static func parseTwoRowCard(_ renderer: [String: Any]) -> BrowseCard? {
        let title = extractText(renderer["title"])
        guard !title.isEmpty else { return nil }
        let subtitle = extractText(renderer["subtitle"])
        let artworkURL = extractBestThumbnail(from: renderer)

        if let nav = renderer["navigationEndpoint"] as? [String: Any] {
            if let watch = nav["watchEndpoint"] as? [String: Any],
               let videoId = watch["videoId"] as? String,
               !videoId.isEmpty {
                let cleanArtist = cleanArtistSubtitle(subtitle)
                let track = Track(
                    id: videoId,
                    title: title,
                    artist: cleanArtist.isEmpty ? "Unknown Artist" : cleanArtist,
                    artworkURL: artworkURL
                )
                return BrowseCard(
                    id: videoId,
                    title: title,
                    subtitle: cleanArtist,
                    artworkURL: artworkURL,
                    kind: .song(track)
                )
            }

            if let browse = nav["browseEndpoint"] as? [String: Any],
               let browseId = browse["browseId"] as? String,
               !browseId.isEmpty {
                let pageType = ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any])?["pageType"] as? String
                if pageType == "MUSIC_PAGE_TYPE_ALBUM" || browseId.hasPrefix("MPREb_") {
                    return BrowseCard(
                        id: browseId,
                        title: title,
                        subtitle: subtitle,
                        artworkURL: artworkURL,
                        kind: .album(browseId: browseId)
                    )
                }
                if pageType == "MUSIC_PAGE_TYPE_ARTIST" || browseId.hasPrefix("UC") {
                    return BrowseCard(
                        id: browseId,
                        title: title,
                        subtitle: cleanArtistSubtitle(subtitle).isEmpty ? "Artist" : cleanArtistSubtitle(subtitle),
                        artworkURL: artworkURL,
                        kind: .artist(browseId: browseId)
                    )
                }
                if pageType == "MUSIC_PAGE_TYPE_PLAYLIST" || browseId.hasPrefix("VL") || browseId.hasPrefix("RDCLAK") {
                    return BrowseCard(
                        id: browseId,
                        title: title,
                        subtitle: subtitle,
                        artworkURL: artworkURL,
                        kind: .playlist(browseId: browseId)
                    )
                }
            }
        }

        return nil
    }

    private static func parseTwoRowPlaylist(_ renderer: [String: Any]) -> LibraryPlaylist? {
        let title = extractText(renderer["title"])
        guard !title.isEmpty else { return nil }
        guard let nav = renderer["navigationEndpoint"] as? [String: Any],
              let browse = nav["browseEndpoint"] as? [String: Any],
              let browseId = browse["browseId"] as? String,
              !browseId.isEmpty
        else { return nil }

        // Skip the "New playlist" creation tile if present
        if browseId == "FEmusic_new_playlist" { return nil }

        return LibraryPlaylist(
            id: browseId,
            title: title,
            subtitle: extractText(renderer["subtitle"]),
            artworkURL: extractBestThumbnail(from: renderer)
        )
    }

    private static func parseResponsivePlaylist(_ renderer: [String: Any]) -> LibraryPlaylist? {
        guard let nav = renderer["navigationEndpoint"] as? [String: Any],
              let browse = nav["browseEndpoint"] as? [String: Any],
              let browseId = browse["browseId"] as? String,
              !browseId.isEmpty
        else { return nil }

        let columns = renderer["flexColumns"] as? [[String: Any]] ?? []
        let title = extractFlexColumnText(columns, at: 0)
        guard !title.isEmpty else { return nil }
        let subtitle = extractFlexColumnText(columns, at: 1)

        return LibraryPlaylist(
            id: browseId,
            title: title,
            subtitle: subtitle,
            artworkURL: extractBestThumbnail(from: renderer)
        )
    }

    private static func extractFlexColumnText(_ columns: [[String: Any]], at index: Int) -> String {
        guard index < columns.count,
              let col = columns[index]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any]
        else { return "" }
        return extractText(col["text"])
    }

    private static func extractText(_ node: Any?) -> String {
        guard let dict = node as? [String: Any] else { return "" }
        if let runs = dict["runs"] as? [[String: Any]] {
            return runs.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (dict["simpleText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Removes YouTube Music noise tokens like `"Song"`, `"Video"`, `"5.8M views"`, `"1.2K plays"` from subtitles.
    public static func cleanArtistSubtitle(_ raw: String) -> String {
        let ignoredLabels: Set<String> = ["song", "video", "single", "album", "ep", "podcast", "episode"]
        let parts = raw
            .replacingOccurrences(of: "·", with: "•")
            .split(separator: "•")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { part in
                let lower = part.lowercased()
                if lower.isEmpty || ignoredLabels.contains(lower) { return false }
                if lower.hasSuffix(" views") || lower.hasSuffix(" plays") || lower.hasSuffix(" listeners") {
                    return false
                }
                return true
            }
        return parts.joined(separator: " • ")
    }

    private static func extractBestThumbnail(from renderer: [String: Any]) -> URL? {
        let container = (renderer["thumbnailRenderer"] as? [String: Any])
            ?? (renderer["thumbnail"] as? [String: Any])
        let musicThumb = container?["musicThumbnailRenderer"] as? [String: Any]
        let thumbDict = (musicThumb?["thumbnail"] as? [String: Any]) ?? container
        let thumbnails = thumbDict?["thumbnails"] as? [[String: Any]] ?? []
        let best = thumbnails.max { (($0["width"] as? Int) ?? 0) < (($1["width"] as? Int) ?? 0) }
        return (best?["url"] as? String).flatMap(URL.init(string:))
    }
}
