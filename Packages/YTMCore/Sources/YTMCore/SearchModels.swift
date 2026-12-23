import Foundation

/// Filter chip matching YouTube Music's search result filters (same `params` as `ytm-rs`).
public enum SearchFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case songs
    case artists
    case albums
    case playlists
    case videos

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .songs: return "Songs"
        case .artists: return "Artists"
        case .albums: return "Albums"
        case .playlists: return "Playlists"
        case .videos: return "Videos"
        }
    }

    public var innerTubeParams: String? {
        switch self {
        case .all: return nil
        case .songs: return "EgWKAQIIAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D"
        case .albums: return "EgWKAQIYAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D"
        case .artists: return "EgWKAQIgAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D"
        case .playlists: return "EgeKAQQoADgBahIQAxAEEAkQDhAKEAUQERAQEBU%3D"
        case .videos: return "EgWKAQIQAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D"
        }
    }
}

/// An autocomplete query suggestion (or past search item) from `music/get_search_suggestions`.
public struct SearchSuggestion: Identifiable, Hashable, Sendable {
    public let id: String
    public let text: String
    public let isHistory: Bool
    public let forgetToken: String?

    public init(id: String? = nil, text: String, isHistory: Bool = false, forgetToken: String? = nil) {
        self.id = id ?? "\(isHistory ? "h" : "q"):\(text)"
        self.text = text
        self.isHistory = isHistory
        self.forgetToken = forgetToken
    }
}

/// A search item representing a song/video, artist, album, or playlist.
public struct SearchHit: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case song(Track)
        case artist(browseId: String)
        case album(browseId: String)
        case playlist(browseId: String)
    }

    public let id: String
    public let title: String
    public let subtitle: String
    public let artworkURL: URL?
    public let isExplicit: Bool
    public let kind: Kind

    public init(
        id: String,
        title: String,
        subtitle: String,
        artworkURL: URL? = nil,
        isExplicit: Bool = false,
        kind: Kind
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.isExplicit = isExplicit
        self.kind = kind
    }

    public var isRoundArtwork: Bool {
        if case .artist = kind { return true }
        return false
    }
}

/// Combined autocomplete response from `music/get_search_suggestions`.
public struct SearchSuggestionsResult: Equatable, Sendable {
    public let queries: [SearchSuggestion]
    public let hits: [SearchHit]

    public init(queries: [SearchSuggestion] = [], hits: [SearchHit] = []) {
        self.queries = queries
        self.hits = hits
    }

    public var isEmpty: Bool {
        queries.isEmpty && hits.isEmpty
    }
}

/// Unfiltered "All" search overview (Top result, spelling hint, songs, artists, albums, playlists).
public struct SearchLeadResult: Equatable, Sendable {
    public let topResult: SearchHit?
    public let showingFor: String?
    public let didYouMean: String?
    public let songs: [Track]
    public let artists: [SearchHit]
    public let albums: [SearchHit]
    public let playlists: [SearchHit]

    public init(
        topResult: SearchHit? = nil,
        showingFor: String? = nil,
        didYouMean: String? = nil,
        songs: [Track] = [],
        artists: [SearchHit] = [],
        albums: [SearchHit] = [],
        playlists: [SearchHit] = []
    ) {
        self.topResult = topResult
        self.showingFor = showingFor
        self.didYouMean = didYouMean
        self.songs = songs
        self.artists = artists
        self.albums = albums
        self.playlists = playlists
    }

    public var isEmpty: Bool {
        topResult == nil && songs.isEmpty && artists.isEmpty && albums.isEmpty && playlists.isEmpty
    }
}

public extension SearchLeadResult {
    /// YouTube's "All" response ranks loosely: its Top Result card can be an unrelated
    /// song or a random re-upload, and its song rows are often covers. This swaps in the
    /// official songs (Songs filter) and replaces a weak Top Result with an official song
    /// that contains every word of the query. With no such song, YouTube's card is kept
    /// (a lyrics search matches no title).
    func refined(query: String, officialSongs: [Track]) -> SearchLeadResult {
        guard !officialSongs.isEmpty else { return self }
        let words = Self.words(in: showingFor ?? query)

        var top = topResult
        if !Self.keeps(topResult, words: words, officialSongs: officialSongs),
           let match = officialSongs.first(where: { Self.matchesAll(words, "\($0.title) \($0.artist)") }) {
            top = SearchHit(
                id: match.id,
                title: match.title,
                subtitle: match.artist,
                artworkURL: match.artworkURL,
                isExplicit: match.isExplicit,
                kind: .song(match)
            )
        }

        return SearchLeadResult(
            topResult: top,
            showingFor: showingFor,
            didYouMean: didYouMean,
            songs: Self.ranked(officialSongs.filter { $0.id != top?.id }, words: words),
            artists: artists,
            albums: albums,
            playlists: playlists
        )
    }

    /// Suggestion hits containing every query word, then the search songs ordered by how
    /// many words they match. Duplicates are dropped.
    static func ordered(_ songs: [Track], suggested: [Track], query: String) -> [Track] {
        let words = Self.words(in: query)
        let leading = suggested.filter {
            $0.artist != "Unknown Artist" && matchesAll(words, "\($0.title) \($0.artist)")
        }
        var seen = Set<String>()
        return (leading + ranked(songs, words: words)).filter { seen.insert($0.id).inserted }
    }

    /// Merges YouTube's featured and community playlists: titles matching more query words
    /// come first, and equally good ones alternate between the two lists.
    static func mergedPlaylists(_ featured: [SearchHit], _ community: [SearchHit], query: String) -> [SearchHit] {
        let words = Self.words(in: query)
        let entries = [featured, community].enumerated().flatMap { source, hits in
            hits.enumerated().map { position, hit in
                let title = Self.words(in: hit.title).joined(separator: " ")
                return (score: words.filter { title.contains($0) }.count, position: position, source: source, hit: hit)
            }
        }
        var seen = Set<String>()
        return entries
            .sorted { ($1.score, $0.position, $0.source) < ($0.score, $1.position, $1.source) }
            .map(\.hit)
            .filter { seen.insert($0.id).inserted }
    }

    /// Songs matching more query words come first; ties keep YouTube's order.
    private static func ranked(_ songs: [Track], words: [String]) -> [Track] {
        let scored = songs.enumerated().map { index, song in
            let normalized = Self.words(in: "\(song.title) \(song.artist)").joined(separator: " ")
            return (score: words.filter { normalized.contains($0) }.count, index: index, song: song)
        }
        return scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .map(\.song)
    }

    private static func keeps(_ hit: SearchHit?, words: [String], officialSongs: [Track]) -> Bool {
        guard let hit else { return false }
        let text = "\(hit.title) \(hit.subtitle)"
        if case .song = hit.kind {
            return officialSongs.contains { $0.id == hit.id } && matchesAll(words, text)
        }
        let normalized = Self.words(in: text).joined(separator: " ")
        return words.contains { normalized.contains($0) }
    }

    private static func matchesAll(_ words: [String], _ text: String) -> Bool {
        let normalized = Self.words(in: text).joined(separator: " ")
        return !words.isEmpty && words.allSatisfy { normalized.contains($0) }
    }

    private static func words(in text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}

/// A single page of card-based search results (Artists, Albums, Playlists).
public struct SearchCardsPage: Equatable, Sendable {
    public let items: [SearchHit]
    public let continuation: String?

    public init(items: [SearchHit], continuation: String? = nil) {
        self.items = items
        self.continuation = continuation
    }
}

/// Extensions on `SearchParser` for YouTube Music autocomplete, Top Result, and multi-type filters.
public extension SearchParser {
    /// Parses `/youtubei/v1/music/get_search_suggestions` into query strings + suggested top hits.
    static func parseSuggestions(from json: [String: Any]) -> SearchSuggestionsResult {
        guard let sections = json["contents"] as? [[String: Any]], !sections.isEmpty else {
            return SearchSuggestionsResult()
        }

        var queries: [SearchSuggestion] = []
        var hits: [SearchHit] = []

        for section in sections {
            guard let renderer = section["searchSuggestionsSectionRenderer"] as? [String: Any],
                  let items = renderer["contents"] as? [[String: Any]]
            else { continue }

            for item in items {
                if let past = item["historySuggestionRenderer"] as? [String: Any] {
                    let text = extractText(past["suggestion"])
                    if !text.isEmpty {
                        let token = ((past["serviceEndpoint"] as? [String: Any])?["feedbackEndpoint"] as? [String: Any])?["feedbackToken"] as? String
                        queries.append(SearchSuggestion(text: text, isHistory: true, forgetToken: token))
                    }
                } else if let sug = item["searchSuggestionRenderer"] as? [String: Any] {
                    let text = extractText(sug["suggestion"])
                    if !text.isEmpty {
                        queries.append(SearchSuggestion(text: text, isHistory: false))
                    }
                } else if let row = item["musicResponsiveListItemRenderer"] as? [String: Any],
                          let hit = parseSearchHit(from: row) {
                    hits.append(hit)
                }
            }
        }

        return SearchSuggestionsResult(queries: queries, hits: hits)
    }

    /// Parses unfiltered `/youtubei/v1/search` response into Top Result, spelling hints, and categorized shelves.
    static func parseSearchLead(from json: [String: Any]) -> SearchLeadResult {
        guard let contents = json["contents"] as? [String: Any],
              let tabbed = contents["tabbedSearchResultsRenderer"] as? [String: Any],
              let tabs = tabbed["tabs"] as? [[String: Any]]
        else {
            return SearchLeadResult()
        }

        let selectedTab = tabs.first { ($0["tabRenderer"] as? [String: Any])?["selected"] as? Bool == true }
            ?? tabs.first
        guard let tabRenderer = selectedTab?["tabRenderer"] as? [String: Any],
              let tabContent = tabRenderer["content"] as? [String: Any],
              let sectionList = tabContent["sectionListRenderer"] as? [String: Any],
              let sections = sectionList["contents"] as? [[String: Any]]
        else {
            return SearchLeadResult()
        }

        var topResult: SearchHit? = nil
        var showingFor: String? = nil
        var didYouMean: String? = nil
        var songs: [Track] = []
        var artists: [SearchHit] = []
        var albums: [SearchHit] = []
        var playlists: [SearchHit] = []

        var seenSongs = Set<String>()
        var seenCards = Set<String>()

        func ingestRow(_ row: [String: Any]) {
            guard let hit = parseSearchHit(from: row) else { return }
            switch hit.kind {
            case .song(let track):
                if seenSongs.insert(track.id).inserted {
                    songs.append(track)
                }
            case .artist:
                if seenCards.insert(hit.id).inserted {
                    artists.append(hit)
                }
            case .album:
                if seenCards.insert(hit.id).inserted {
                    albums.append(hit)
                }
            case .playlist:
                if seenCards.insert(hit.id).inserted {
                    playlists.append(hit)
                }
            }
        }

        for section in sections {
            if topResult == nil, let cardShelf = section["musicCardShelfRenderer"] as? [String: Any] {
                topResult = parseTopResultCard(cardShelf)
                if let subContents = cardShelf["contents"] as? [[String: Any]] {
                    for sub in subContents {
                        if let row = sub["musicResponsiveListItemRenderer"] as? [String: Any] {
                            ingestRow(row)
                        }
                    }
                }
            }

            if let itemSection = section["itemSectionRenderer"] as? [String: Any],
               let items = itemSection["contents"] as? [[String: Any]] {
                for item in items {
                    if let showing = item["showingResultsForRenderer"] as? [String: Any] {
                        let q = extractText(showing["correctedQuery"])
                        if !q.isEmpty { showingFor = q }
                    } else if let dym = item["didYouMeanRenderer"] as? [String: Any] {
                        let q = extractText(dym["correctedQuery"])
                        if !q.isEmpty { didYouMean = q }
                    } else if let row = item["musicResponsiveListItemRenderer"] as? [String: Any] {
                        ingestRow(row)
                    }
                }
            }

            if let musicShelf = section["musicShelfRenderer"] as? [String: Any],
               let items = musicShelf["contents"] as? [[String: Any]] {
                for item in items {
                    if let row = item["musicResponsiveListItemRenderer"] as? [String: Any] {
                        ingestRow(row)
                    }
                }
            }
        }

        return SearchLeadResult(
            topResult: topResult,
            showingFor: showingFor,
            didYouMean: didYouMean,
            songs: songs,
            artists: artists,
            albums: albums,
            playlists: playlists
        )
    }

    /// Parses filtered card search responses (Artists, Albums, Playlists) with pagination token.
    static func parseSearchCardsPage(from json: [String: Any]) -> SearchCardsPage {
        let (rows, token) = extractSearchRowsAndContinuation(from: json)
        var items: [SearchHit] = []
        var seen = Set<String>()
        for row in rows {
            guard let renderer = row["musicResponsiveListItemRenderer"] as? [String: Any],
                  let hit = parseSearchHit(from: renderer)
            else { continue }
            if seen.insert(hit.id).inserted {
                items.append(hit)
            }
        }
        return SearchCardsPage(items: items, continuation: token)
    }

    /// Parses a single `musicResponsiveListItemRenderer` as either an Artist/Album/Playlist card or a Song.
    static func parseSearchHit(from renderer: [String: Any]) -> SearchHit? {
        let columns = renderer["flexColumns"] as? [[String: Any]] ?? []
        let title = extractFlexColumnText(columns, at: 0)
        let rawSubtitle = extractFlexColumnText(columns, at: 1)
        let cleanSubtitle = BrowseParser.cleanArtistSubtitle(rawSubtitle)
        let artworkURL = extractBestThumbnail(from: renderer)

        // Check navigationEndpoint for Artist / Album / Playlist browse items first
        if let nav = renderer["navigationEndpoint"] as? [String: Any],
           let browse = nav["browseEndpoint"] as? [String: Any],
           let browseId = browse["browseId"] as? String,
           !browseId.isEmpty,
           !title.isEmpty {
            let pageType = ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any])?["pageType"] as? String
            switch pageType {
            case "MUSIC_PAGE_TYPE_ARTIST":
                return SearchHit(
                    id: browseId,
                    title: title,
                    subtitle: cleanSubtitle.isEmpty ? "Artist" : cleanSubtitle,
                    artworkURL: artworkURL,
                    kind: .artist(browseId: browseId)
                )
            case "MUSIC_PAGE_TYPE_ALBUM", "MUSIC_PAGE_TYPE_AUDIOBOOK":
                return SearchHit(
                    id: browseId,
                    title: title,
                    subtitle: cleanSubtitle.isEmpty ? "Album" : cleanSubtitle,
                    artworkURL: artworkURL,
                    kind: .album(browseId: browseId)
                )
            case "MUSIC_PAGE_TYPE_PLAYLIST":
                return SearchHit(
                    id: browseId,
                    title: title,
                    subtitle: cleanSubtitle.isEmpty ? "Playlist" : cleanSubtitle,
                    artworkURL: artworkURL,
                    kind: .playlist(browseId: browseId)
                )
            default:
                if browseId.hasPrefix("MPREb_") {
                    return SearchHit(id: browseId, title: title, subtitle: cleanSubtitle, artworkURL: artworkURL, kind: .album(browseId: browseId))
                }
                if browseId.hasPrefix("VL") || browseId.hasPrefix("RDCLAK") {
                    return SearchHit(id: browseId, title: title, subtitle: cleanSubtitle, artworkURL: artworkURL, kind: .playlist(browseId: browseId))
                }
                if browseId.hasPrefix("UC") {
                    return SearchHit(id: browseId, title: title, subtitle: cleanSubtitle.isEmpty ? "Artist" : cleanSubtitle, artworkURL: artworkURL, kind: .artist(browseId: browseId))
                }
            }
        }

        // Otherwise try parsing as a playable Song / Video
        if let track = parseSongRow(renderer) {
            let subtitle = track.album.map { "\(track.artist) • \($0)" } ?? track.artist
            return SearchHit(
                id: track.id,
                title: track.title,
                subtitle: subtitle,
                artworkURL: track.artworkURL,
                isExplicit: track.isExplicit,
                kind: .song(track)
            )
        }

        return nil
    }

    private static func parseTopResultCard(_ card: [String: Any]) -> SearchHit? {
        let title = extractText(card["title"])
        guard !title.isEmpty else { return nil }
        let rawSubtitle = extractText(card["subtitle"])
        let cleanSubtitle = BrowseParser.cleanArtistSubtitle(rawSubtitle)
        let artworkURL = extractBestThumbnail(from: card)

        let titleRuns = (card["title"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
        let nav = (titleRuns.first?["navigationEndpoint"] as? [String: Any])
            ?? (card["onTap"] as? [String: Any])

        if let watch = nav?["watchEndpoint"] as? [String: Any],
           let videoId = watch["videoId"] as? String,
           !videoId.isEmpty {
            let parts = cleanSubtitle.split(separator: "•").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var duration: Double = 0
            var artistParts = parts
            if let last = parts.last, let parsed = parseDuration(last) {
                duration = parsed
                artistParts.removeLast()
            }
            let artist = artistParts.joined(separator: " • ")
            let track = Track(
                id: videoId,
                title: title,
                artist: artist.isEmpty ? "Unknown Artist" : artist,
                durationSeconds: duration,
                artworkURL: artworkURL,
                isExplicit: hasExplicitBadgeInList(card["subtitleBadges"])
            )
            return SearchHit(
                id: videoId,
                title: title,
                subtitle: artist.isEmpty ? cleanSubtitle : artist,
                artworkURL: artworkURL,
                isExplicit: track.isExplicit,
                kind: .song(track)
            )
        }

        if let browse = nav?["browseEndpoint"] as? [String: Any],
           let browseId = browse["browseId"] as? String,
           !browseId.isEmpty {
            let pageType = ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any])?["pageType"] as? String
            if pageType == "MUSIC_PAGE_TYPE_ARTIST" || browseId.hasPrefix("UC") {
                return SearchHit(id: browseId, title: title, subtitle: cleanSubtitle.isEmpty ? "Artist" : cleanSubtitle, artworkURL: artworkURL, kind: .artist(browseId: browseId))
            }
            if pageType == "MUSIC_PAGE_TYPE_ALBUM" || browseId.hasPrefix("MPREb_") {
                return SearchHit(id: browseId, title: title, subtitle: cleanSubtitle.isEmpty ? "Album" : cleanSubtitle, artworkURL: artworkURL, kind: .album(browseId: browseId))
            }
            return SearchHit(id: browseId, title: title, subtitle: cleanSubtitle.isEmpty ? "Playlist" : cleanSubtitle, artworkURL: artworkURL, kind: .playlist(browseId: browseId))
        }

        return nil
    }

    static func extractSearchRowsAndContinuation(from json: [String: Any]) -> ([[String: Any]], String?) {
        var rows: [[String: Any]] = []
        var token: String? = nil

        if let contents = json["contents"] as? [String: Any],
           let tabbed = contents["tabbedSearchResultsRenderer"] as? [String: Any],
           let tabs = tabbed["tabs"] as? [[String: Any]],
           let firstTab = tabs.first?["tabRenderer"] as? [String: Any],
           let tabContent = firstTab["content"] as? [String: Any],
           let sectionList = tabContent["sectionListRenderer"] as? [String: Any],
           let sections = sectionList["contents"] as? [[String: Any]] {
            for section in sections {
                guard let shelf = section["musicShelfRenderer"] as? [String: Any] else { continue }
                let items = shelf["contents"] as? [[String: Any]] ?? []
                rows.append(contentsOf: items)
                if token == nil {
                    token = extractShelfOrItemContinuation(shelf: shelf, items: items)
                }
            }
            return (rows, token)
        }

        if let actions = json["onResponseReceivedActions"] as? [[String: Any]],
           let firstAction = actions.first?["appendContinuationItemsAction"] as? [String: Any],
           let appended = firstAction["continuationItems"] as? [[String: Any]] {
            return (appended, extractItemContinuation(from: appended))
        }

        if let contContents = json["continuationContents"] as? [String: Any] {
            if let shelf = contContents["musicShelfContinuation"] as? [String: Any] {
                let items = shelf["contents"] as? [[String: Any]] ?? []
                return (items, extractShelfOrItemContinuation(shelf: shelf, items: items))
            }
            if let sec = contContents["sectionListContinuation"] as? [String: Any] {
                for section in (sec["contents"] as? [[String: Any]] ?? []) {
                    if let shelf = section["musicShelfRenderer"] as? [String: Any] {
                        let items = shelf["contents"] as? [[String: Any]] ?? []
                        rows.append(contentsOf: items)
                        if token == nil {
                            token = extractShelfOrItemContinuation(shelf: shelf, items: items)
                        }
                    }
                }
                if token == nil {
                    token = extractShelfOrItemContinuation(shelf: sec, items: [])
                }
                return (rows, token)
            }
        }

        return (rows, token)
    }

    private static func extractShelfOrItemContinuation(shelf: [String: Any], items: [[String: Any]]) -> String? {
        if let continuations = shelf["continuations"] as? [[String: Any]],
           let first = continuations.first,
           let nextData = first["nextContinuationData"] as? [String: Any],
           let token = nextData["continuation"] as? String,
           !token.isEmpty {
            return token
        }
        return extractItemContinuation(from: items)
    }

    private static func extractItemContinuation(from items: [[String: Any]]) -> String? {
        guard let last = items.last,
              let contRenderer = last["continuationItemRenderer"] as? [String: Any],
              let endpoint = contRenderer["continuationEndpoint"] as? [String: Any],
              let command = endpoint["continuationCommand"] as? [String: Any],
              let token = command["token"] as? String,
              !token.isEmpty
        else {
            return nil
        }
        return token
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

    private static func extractBestThumbnail(from renderer: [String: Any]) -> URL? {
        guard let thumb = renderer["thumbnail"] as? [String: Any],
              let musicThumb = thumb["musicThumbnailRenderer"] as? [String: Any],
              let inner = musicThumb["thumbnail"] as? [String: Any],
              let thumbnails = inner["thumbnails"] as? [[String: Any]]
        else {
            return nil
        }
        let best = thumbnails.max { (($0["width"] as? Int) ?? 0) < (($1["width"] as? Int) ?? 0) }
        return (best?["url"] as? String).flatMap(URL.init(string:))
    }

    private static func hasExplicitBadgeInList(_ raw: Any?) -> Bool {
        guard let badges = raw as? [[String: Any]] else { return false }
        return badges.contains { badge in
            guard let inline = badge["musicInlineBadgeRenderer"] as? [String: Any],
                  let icon = inline["icon"] as? [String: Any],
                  let iconType = icon["iconType"] as? String
            else { return false }
            return iconType == "MUSIC_EXPLICIT_BADGE"
        }
    }
}
