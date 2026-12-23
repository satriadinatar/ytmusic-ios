import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Minimal HTTP transport abstraction so `InnerTubeClient` is testable offline on Linux & iOS.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

/// Default `URLSession`-backed transport.
public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        #if canImport(FoundationNetworking)
        return try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                continuation.resume(returning: (data ?? Data(), status))
            }
            task.resume()
        }
        #else
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, status)
        #endif
    }
}

/// Native Swift YouTube Music InnerTube API client.
///
/// - Search uses `WEB_REMIX` (anonymous with `SOCS` consent cookie + live `visitorData`).
/// - Audio stream resolution uses `VISIONOS` `/player` (with `IOS_PRODUCER` fallback for Made for Kids),
///   returning hardware-decodable AAC (`itag 140`/`139`) and an audio-only HLS (`itag 234`) fallback URL.
public actor InnerTubeClient {
    public static let webOrigin = "https://music.youtube.com"
    public static let webUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private static let fallbackWebVersion = "1.20261006.10.00"
    private static let consentCookie = "SOCS=CAISAiAD"
    private static let songsSearchParams = "EgWKAQIIAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D"

    private struct PlayerClientProfile: Sendable {
        let name: String
        let id: String
        let version: String
        let userAgent: String
        let model: String
        let osName: String
        let osVersion: String
    }

    private static let visionOS = PlayerClientProfile(
        name: "VISIONOS",
        id: "101",
        version: "1.02",
        userAgent: webUserAgent,
        model: "RealityDevice17,1",
        osName: "visionOS",
        osVersion: "26.5.23O471"
    )

    private static let iosProducer = PlayerClientProfile(
        name: "IOS_PRODUCER",
        id: "92",
        version: "0.147.945",
        userAgent: "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
        model: "iPhone16,2",
        osName: "iPhone",
        osVersion: "18.3.2.22D82"
    )

    private let transport: HTTPTransport
    private var webClientVersion: String = InnerTubeClient.fallbackWebVersion
    private var visitorData: String = ""
    private var lastBootstrapDate: Date? = nil
    private let bootstrapTTL: TimeInterval = 24 * 3600
    private var authSession: YTMAuthSession? = nil
    private var regionCode: String

    public init(
        transport: HTTPTransport = URLSessionTransport(),
        authSession: YTMAuthSession? = nil,
        regionCode: String = InnerTubeClient.defaultRegionCode()
    ) {
        self.transport = transport
        self.authSession = authSession
        self.regionCode = regionCode.uppercased()
    }

    public static func defaultRegionCode() -> String {
        if let code = Locale.current.region?.identifier, code.count == 2 {
            return code.uppercased()
        }
        return "ID"
    }

    /// Updates the YouTube Music region (`gl`) used for Home, Charts, Search, and Radio requests.
    public func setRegionCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.count == 2 {
            self.regionCode = trimmed
        }
    }

    public func currentRegionCode() -> String {
        regionCode
    }

    /// Updates or clears the signed-in Google session used for `SAPISIDHASH` authenticated requests.
    public func setAuthSession(_ session: YTMAuthSession?) {
        self.authSession = session
    }

    public func isSignedIn() -> Bool {
        authSession?.hasAuthCookie == true
    }

    // MARK: - Home, Library & Like APIs (WEB_REMIX)

    /// Fetches Home feed shelves (`FEmusic_home`). Personalized when signed in; public charts/mixes otherwise.
    /// When `forceRefresh` is true, bypasses HTTP caches and rotates shelf recommendations.
    public func fetchHomeFeed(forceRefresh: Bool = false) async throws -> [HomeShelf] {
        var shelves = try await fetchHomePage(forceRefresh: forceRefresh).shelves
        if forceRefresh && shelves.count > 1 {
            shelves = shelves.map { shelf in
                HomeShelf(id: shelf.id, title: shelf.title, items: shelf.items.shuffled())
            }
        }
        return shelves
    }

    /// Fetches the initial Home feed page including mood/activity chips and continuation token.
    public func fetchHomePage(params: String? = nil, forceRefresh: Bool = false) async throws -> HomePage {
        if forceRefresh && authSession == nil {
            visitorData = ""
            lastBootstrapDate = nil
        }
        var extra: [String: Any] = ["browseId": "FEmusic_home"]
        if let params, !params.isEmpty {
            extra["params"] = params
        }
        let json = try await postWebRemix(
            path: "browse",
            extraBody: extra,
            requiresAuth: false
        )
        return BrowseParser.parseHomePage(from: json)
    }

    /// Fetches the next page of Home shelves using a `continuation` token from `fetchHomePage`.
    public func fetchHomeMore(continuation: String, pageIndex: Int = 1) async throws -> HomePage {
        let json = try await postWebRemix(
            path: "browse",
            extraBody: ["continuation": continuation],
            requiresAuth: false
        )
        return BrowseParser.parseHomeContinuation(from: json, pageIndex: pageIndex)
    }

    /// Fetches YouTube Music Charts (Top 100 songs + chart playlists) for `countryCode` (e.g. `"ID"`, `"ZZ"` for Global).
    public func fetchCharts(countryCode: String? = nil) async throws -> ChartsResult {
        let code = (countryCode ?? regionCode).uppercased()
        let json = try await postWebRemix(
            path: "browse",
            extraBody: [
                "browseId": "FEmusic_charts",
                "params": "sgYPRkVtdXNpY19leHBsb3Jl",
                "formData": ["selectedValues": [code]],
            ],
            requiresAuth: false
        )
        let charts = BrowseParser.parseCharts(from: json)
        guard charts.topSongs.isEmpty else { return charts }

        // The charts page now lists only playlists; take the songs from the Top 100 one.
        let chart = charts.playlists.first { $0.title.contains("Top 100") } ?? charts.playlists.first
        guard let chart, case .playlist(let browseId) = chart.kind else { return charts }
        // Without the songs, the playlist cards are still usable.
        let songs = (try? await fetchPlaylistTracks(browseId: browseId)) ?? []
        return ChartsResult(topSongs: songs, playlists: charts.playlists)
    }

    /// Fetches YouTube Music's own Lyrics tab (`/next` -> `MPLYt_...` -> `/browse`) as a reliable fallback.
    public func fetchYouTubeLyrics(videoId: String) async -> LyricsDocument? {
        guard let nextJSON = try? await postWebRemix(
            path: "next",
            extraBody: [
                "videoId": videoId,
                "isAudioOnly": true,
            ],
            requiresAuth: false
        ) else {
            return nil
        }

        guard let contents = nextJSON["contents"] as? [String: Any],
              let watchNext = contents["singleColumnMusicWatchNextResultsRenderer"] as? [String: Any],
              let tabbed = watchNext["tabbedRenderer"] as? [String: Any],
              let results = tabbed["watchNextTabbedResultsRenderer"] as? [String: Any],
              let tabs = results["tabs"] as? [[String: Any]]
        else {
            return nil
        }

        let lyricsBrowseId: String? = tabs.compactMap { tab -> String? in
            guard let renderer = tab["tabRenderer"] as? [String: Any],
                  let endpoint = renderer["endpoint"] as? [String: Any],
                  let browse = endpoint["browseEndpoint"] as? [String: Any],
                  let browseId = browse["browseId"] as? String,
                  browseId.hasPrefix("MPLYt_")
            else { return nil }
            return browseId
        }.first

        guard let browseId = lyricsBrowseId,
              let browseJSON = try? await postWebRemix(
                  path: "browse",
                  extraBody: ["browseId": browseId],
                  requiresAuth: false
              ),
              let bContents = browseJSON["contents"] as? [String: Any],
              let sectionList = bContents["sectionListRenderer"] as? [String: Any],
              let sections = sectionList["contents"] as? [[String: Any]]
        else {
            return nil
        }

        for section in sections {
            if let descShelf = section["musicDescriptionShelfRenderer"] as? [String: Any],
               let desc = descShelf["description"] as? [String: Any],
               let runs = desc["runs"] as? [[String: Any]] {
                let text = runs.compactMap { $0["text"] as? String }.joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    return LRCParser.parse(text, source: "YouTube Music")
                }
            }
        }
        return nil
    }

    /// Fetches the signed-in user's library playlists (`FEmusic_liked_playlists`).
    public func fetchLibraryPlaylists() async throws -> [LibraryPlaylist] {
        let json = try await postWebRemix(
            path: "browse",
            extraBody: ["browseId": "FEmusic_liked_playlists"],
            requiresAuth: true
        )
        return BrowseParser.parseLibraryPlaylists(from: json)
    }

    /// Fetches the signed-in user's Liked Songs (`FEmusic_liked_videos`).
    public func fetchLikedSongs() async throws -> [Track] {
        let json = try await postWebRemix(
            path: "browse",
            extraBody: ["browseId": "FEmusic_liked_videos"],
            requiresAuth: true
        )
        return try await allTracks(startingWith: json)
    }

    /// Fetches the signed-in user's listening history (`FEmusic_history`).
    public func fetchHistory() async throws -> [Track] {
        let json = try await postWebRemix(
            path: "browse",
            extraBody: [
                "browseId": "FEmusic_history",
                "params": "oggECgIIAQ%3D%3D",
            ],
            requiresAuth: true
        )
        return try await allTracks(startingWith: json)
    }

    /// Fetches tracks for a playlist (`VL...`) or album (`MPREb_...`) browseId.
    public func fetchPlaylistTracks(browseId: String) async throws -> [Track] {
        let json = try await postWebRemix(
            path: "browse",
            extraBody: ["browseId": browseId],
            requiresAuth: false
        )
        return try await allTracks(startingWith: json)
    }

    /// Long lists arrive in pages of about 100; follows them until the list ends.
    private func allTracks(startingWith json: [String: Any]) async throws -> [Track] {
        var tracks = BrowseParser.parseTrackList(from: json)
        var seen = Set(tracks.map(\.id))
        var token = BrowseParser.trackListContinuation(from: json)
        var pages = 0
        while let current = token, pages < 30 {
            let encoded = current.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? current
            let next = try await postWebRemix(
                path: "browse",
                querySuffix: "&ctoken=\(encoded)&continuation=\(encoded)",
                extraBody: ["continuation": current],
                requiresAuth: false
            )
            let page = BrowseParser.parseTrackListContinuation(from: next)
            let fresh = page.tracks.filter { seen.insert($0.id).inserted }
            guard !fresh.isEmpty else { break }
            tracks += fresh
            token = page.continuation
            pages += 1
        }
        return tracks
    }

    /// Likes or removes like on a song for the signed-in account (`like/like` / `like/removelike`).
    public func setLikeStatus(videoId: String, liked: Bool) async throws {
        let path = liked ? "like/like" : "like/removelike"
        _ = try await postWebRemix(
            path: path,
            extraBody: ["target": ["videoId": videoId]],
            requiresAuth: true
        )
    }

    private func postWebRemix(
        path: String,
        querySuffix: String = "",
        extraBody: [String: Any],
        requiresAuth: Bool
    ) async throws -> [String: Any] {
        if requiresAuth, authSession?.hasAuthCookie != true {
            throw InnerTubeError.authenticationRequired
        }

        await ensureWebBootstrap()

        let endpoint = "\(Self.webOrigin)/youtubei/v1/\(path)?prettyPrint=false\(querySuffix)"
        guard let url = URL(string: endpoint) else { throw InnerTubeError.invalidURL }

        var body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": webClientVersion,
                    "platform": "DESKTOP",
                    "originalUrl": Self.webOrigin,
                    "visitorData": visitorData,
                    "hl": "en",
                    "gl": regionCode,
                ],
                "request": ["useSsl": true],
                "user": ["lockedSafetyMode": false],
            ]
        ]
        for (k, v) in extraBody {
            body[k] = v
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.webOrigin, forHTTPHeaderField: "Origin")
        request.setValue(Self.webOrigin, forHTTPHeaderField: "X-Origin")
        request.setValue(Self.webOrigin, forHTTPHeaderField: "Referer")
        request.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(webClientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if !visitorData.isEmpty {
            request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }

        if let session = authSession, session.hasAuthCookie,
           let authHeader = session.authorizationHeader(origin: Self.webOrigin) {
            request.setValue(session.cookieHeader, forHTTPHeaderField: "Cookie")
            request.setValue(authHeader, forHTTPHeaderField: "Authorization")
            request.setValue(String(session.sessionIndex), forHTTPHeaderField: "X-Goog-AuthUser")
            if let pageId = session.pageId, !pageId.isEmpty {
                request.setValue(pageId, forHTTPHeaderField: "X-Goog-PageId")
            }
        } else {
            request.setValue(Self.consentCookie, forHTTPHeaderField: "Cookie")
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, status) = try await transport.send(request)
        guard (200..<300).contains(status) else {
            let msg = extractAPIErrorMessage(from: data)
            throw InnerTubeError.httpStatus(status, msg)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InnerTubeError.invalidResponse
        }
        if visitorData.isEmpty,
           let respCtx = json["responseContext"] as? [String: Any],
           let v = respCtx["visitorData"] as? String,
           !v.isEmpty {
            visitorData = v
        }
        return json
    }

    // MARK: - Search (WEB_REMIX)

    /// Fetches live search query autocomplete suggestions and top hits from `music/get_search_suggestions`.
    public func fetchSearchSuggestions(input: String) async throws -> SearchSuggestionsResult {
        let json = try await postWebRemix(
            path: "music/get_search_suggestions",
            extraBody: ["input": input],
            requiresAuth: false
        )
        return SearchParser.parseSuggestions(from: json)
    }

    /// Runs an unfiltered search returning Top Result, spelling hints, songs, artists, albums, and playlists.
    public func searchLead(query: String) async throws -> SearchLeadResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return SearchLeadResult() }
        async let officialPage = searchSongs(query: trimmed)
        let json = try await postWebRemix(
            path: "search",
            extraBody: ["query": trimmed],
            requiresAuth: false
        )
        // If the Songs request fails, the unrefined overview is still usable.
        let officialSongs = (try? await officialPage)?.tracks ?? []
        return SearchParser.parseSearchLead(from: json).refined(query: trimmed, officialSongs: officialSongs)
    }

    /// Searches YouTube Music songs using the `WEB_REMIX` client (authenticated when signed in).
    public func searchSongs(query: String, continuation: String? = nil) async throws -> SearchPage {
        let params = SearchFilter.songs.innerTubeParams ?? Self.songsSearchParams
        guard continuation == nil else {
            return try await searchTrackFilter(query: query, params: params, continuation: continuation)
        }
        // The first page of the Songs search often lacks the obvious song that the
        // suggestion endpoint returns for the same words, so lead with those hits.
        async let suggestions = fetchSearchSuggestions(input: query)
        let page = try await searchTrackFilter(query: query, params: params, continuation: nil)
        let suggested = (try? await suggestions)?.hits.compactMap { hit -> Track? in
            if case .song(let track) = hit.kind { return track }
            return nil
        } ?? []
        return SearchPage(
            tracks: SearchLeadResult.ordered(page.tracks, suggested: suggested, query: query),
            continuation: page.continuation
        )
    }

    /// Searches YouTube Music videos using the `WEB_REMIX` client.
    public func searchVideos(query: String, continuation: String? = nil) async throws -> SearchPage {
        try await searchTrackFilter(query: query, params: SearchFilter.videos.innerTubeParams ?? "", continuation: continuation)
    }

    /// Searches Artists, Albums, or Playlists with continuation pagination.
    public func searchCards(query: String, filter: SearchFilter, continuation: String? = nil) async throws -> SearchCardsPage {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || continuation != nil else {
            return SearchCardsPage(items: [], continuation: nil)
        }
        var extra: [String: Any] = [:]
        var querySuffix = ""
        if let token = continuation {
            extra["continuation"] = token
            if let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                querySuffix = "&ctoken=\(encoded)&continuation=\(encoded)"
            }
        } else {
            extra["query"] = trimmed
            if let params = filter.innerTubeParams {
                extra["params"] = params
            }
        }
        let json = try await postWebRemix(
            path: "search",
            querySuffix: querySuffix,
            extraBody: extra,
            requiresAuth: false
        )
        let page = SearchParser.parseSearchCardsPage(from: json)
        guard filter == .playlists, continuation == nil else { return page }

        // The playlist filter only returns YouTube's featured lists, which often miss
        // non-English queries, so add the community ones. Keep the featured page if that fails.
        guard let other = try? await postWebRemix(
            path: "search",
            extraBody: ["query": trimmed, "params": Self.communityPlaylistParams],
            requiresAuth: false
        ) else { return page }
        let community = SearchParser.parseSearchCardsPage(from: other)
        return SearchCardsPage(
            items: SearchLeadResult.mergedPlaylists(page.items, community.items, query: trimmed),
            continuation: community.continuation ?? page.continuation
        )
    }

    private static let communityPlaylistParams = "EgeKAQQoAEABagwQDhAKEAMQBBAJEAU%3D"

    private func searchTrackFilter(query: String, params: String, continuation: String?) async throws -> SearchPage {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || continuation != nil else {
            return SearchPage(tracks: [], continuation: nil)
        }

        var querySuffix = ""
        var extra: [String: Any] = [:]
        if let token = continuation {
            extra["continuation"] = token
            if let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                querySuffix = "&ctoken=\(encoded)&continuation=\(encoded)"
            }
        } else {
            extra["query"] = trimmed
            if !params.isEmpty {
                extra["params"] = params
            }
        }

        let json = try await postWebRemix(
            path: "search",
            querySuffix: querySuffix,
            extraBody: extra,
            requiresAuth: false
        )
        return SearchParser.parseSearchPage(from: json)
    }

    // MARK: - Radio / Smart Shuffle Recommendations (/next)

    /// Fetches recommended radio tracks for `videoId` using YouTube Music's `RDAMVM` automix,
    /// following `nextRadioContinuationData` tokens until `limit` official songs are gathered.
    public func fetchRadioTracks(videoId: String, limit: Int = 25) async throws -> [Track] {
        try await fetchRadioPage(videoId: videoId, limit: limit).tracks
    }

    /// Fetches a full radio page including YouTube Music's `subHeaderChipCloud` tuner chips
    /// (*All*, *Familiar*, *Popular*, *Discover*, *Deep cuts*, etc.) and continuation tracks.
    public func fetchRadioPage(
        videoId: String,
        playlistId: String? = nil,
        params: String? = nil,
        limit: Int = 25
    ) async throws -> RadioPage {
        let targetPlaylist = (playlistId?.isEmpty == false ? playlistId! : "RDAMVM\(videoId)")
        let targetParams = (params?.isEmpty == false ? params! : "wAEB8gECeAE%3D")

        let firstJSON = try await postWebRemix(
            path: "next",
            extraBody: [
                "playlistId": targetPlaylist,
                "params": targetParams,
                "enablePersistentPlaylistPanel": true,
                "isAudioOnly": true,
                "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
            ],
            requiresAuth: false
        )
        var page = SearchParser.parseRadioPage(from: firstJSON)
        let chips = page.chips
        var collected: [Track] = []
        var seen = Set<String>([videoId])

        func appendFresh(_ batch: [Track]) {
            for track in batch where seen.insert(track.id).inserted {
                collected.append(track)
            }
        }
        appendFresh(page.tracks)

        var pagesFetched = 1
        while collected.count < limit, let token = page.continuation, pagesFetched < 4 {
            pagesFetched += 1
            let moreJSON = try await postWebRemix(
                path: "next",
                extraBody: [
                    "continuation": token,
                    "enablePersistentPlaylistPanel": true,
                    "isAudioOnly": true,
                ],
                requiresAuth: false
            )
            page = SearchParser.parseRadioPage(from: moreJSON)
            if page.tracks.isEmpty { break }
            appendFresh(page.tracks)
        }

        return RadioPage(
            tracks: Array(collected.prefix(limit)),
            continuation: page.continuation,
            chips: chips
        )
    }

    // MARK: - Audio Stream Resolution (visionOS + iOS Producer fallback)

    /// Resolves a playable AAC + HLS fallback audio stream for `videoId`.
    public func resolveAudioStream(videoId: String) async throws -> ResolvedAudioStream {
        await ensureWebBootstrap()

        do {
            let resp = try await fetchPlayer(videoId: videoId, client: Self.visionOS)
            return try await buildResolvedStream(videoId: videoId, response: resp, client: Self.visionOS)
        } catch let error as InnerTubeError {
            // Fallback to IOS_PRODUCER (e.g. Made for Kids tracks rejected by visionOS)
            if case .unplayable = error {
                let resp = try await fetchPlayer(videoId: videoId, client: Self.iosProducer)
                return try await buildResolvedStream(videoId: videoId, response: resp, client: Self.iosProducer)
            }
            throw error
        }
    }

    private func fetchPlayer(videoId: String, client: PlayerClientProfile) async throws -> [String: Any] {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            throw InnerTubeError.invalidURL
        }

        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": client.name,
                    "clientVersion": client.version,
                    "deviceMake": "Apple",
                    "deviceModel": client.model,
                    "userAgent": client.userAgent,
                    "osName": client.osName,
                    "osVersion": client.osVersion,
                    "hl": "en",
                    "gl": regionCode,
                    "visitorData": visitorData,
                ]
            ],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(client.id, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        if !visitorData.isEmpty {
            request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, status) = try await transport.send(request)
        guard (200..<300).contains(status) else {
            throw InnerTubeError.httpStatus(status, extractAPIErrorMessage(from: data))
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InnerTubeError.invalidResponse
        }

        if let playability = json["playabilityStatus"] as? [String: Any],
           let playStatus = playability["status"] as? String,
           playStatus != "OK" {
            let reason = (playability["reason"] as? String) ?? ""
            throw InnerTubeError.unplayable(status: playStatus, reason: reason)
        }

        return json
    }

    private func buildResolvedStream(
        videoId: String,
        response: [String: Any],
        client: PlayerClientProfile
    ) async throws -> ResolvedAudioStream {
        let streamingData = response["streamingData"] as? [String: Any] ?? [:]
        let adaptiveFormats = streamingData["adaptiveFormats"] as? [[String: Any]] ?? []

        let aacFormat = StreamFormatSelector.pickBestAACFormat(in: adaptiveFormats)
        let audioTrackId = (aacFormat?["audioTrack"] as? [String: Any])?["id"] as? String
        let loudnessDb = StreamFormatSelector.extractLoudnessDb(response: response, format: aacFormat)

        let durationMs = StreamFormatSelector.doubleValue(aacFormat?["approxDurationMs"]) ?? 0
        let videoLength = StreamFormatSelector.doubleValue((response["videoDetails"] as? [String: Any])?["lengthSeconds"]) ?? 0
        let durationSeconds = durationMs > 0 ? (durationMs / 1000.0) : videoLength
        let bitrate = StreamFormatSelector.intValue(aacFormat?["averageBitrate"])
            ?? StreamFormatSelector.intValue(aacFormat?["bitrate"])

        // Resolve audio-only HLS playlist (itag 234) if hlsManifestUrl is present
        var hlsAudioURL: URL? = nil
        if let masterStr = streamingData["hlsManifestUrl"] as? String,
           let masterURL = URL(string: masterStr) {
            hlsAudioURL = await resolveAudioOnlyHLSURL(
                masterURL: masterURL,
                audioTrackId: audioTrackId,
                userAgent: client.userAgent
            ) ?? masterURL
        }

        if let urlStr = aacFormat?["url"] as? String,
           let primaryURL = URL(string: urlStr) {
            return ResolvedAudioStream(
                videoId: videoId,
                primaryURL: primaryURL,
                hlsFallbackURL: hlsAudioURL,
                durationSeconds: durationSeconds,
                loudnessDb: loudnessDb,
                bitrate: bitrate,
                isHLS: false,
                userAgent: client.userAgent
            )
        }

        if let hlsURL = hlsAudioURL {
            return ResolvedAudioStream(
                videoId: videoId,
                primaryURL: hlsURL,
                hlsFallbackURL: nil,
                durationSeconds: durationSeconds,
                loudnessDb: loudnessDb,
                bitrate: bitrate,
                isHLS: true,
                userAgent: client.userAgent
            )
        }

        throw InnerTubeError.noPlayableStream
    }

    private func resolveAudioOnlyHLSURL(
        masterURL: URL,
        audioTrackId: String?,
        userAgent: String
    ) async -> URL? {
        var request = URLRequest(url: masterURL)
        request.timeoutInterval = 8
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, status) = try? await transport.send(request),
              (200..<300).contains(status),
              let text = String(data: data, encoding: .utf8),
              let playlistStr = StreamFormatSelector.extractHLSAudioPlaylist(
                masterM3U8: text,
                groupId: "234",
                audioTrackId: audioTrackId
              )
        else {
            return nil
        }
        return URL(string: playlistStr)
    }

    // MARK: - Bootstrap live clientVersion & visitorData

    private func ensureWebBootstrap() async {
        if let last = lastBootstrapDate, Date().timeIntervalSince(last) < bootstrapTTL {
            return
        }
        lastBootstrapDate = Date()

        guard let url = URL(string: Self.webOrigin) else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.consentCookie, forHTTPHeaderField: "Cookie")

        guard let (data, status) = try? await transport.send(request),
              (200..<300).contains(status),
              let html = String(data: data, encoding: .utf8)
        else {
            return
        }

        if let version = extractQuotedValue(in: html, key: "INNERTUBE_CLIENT_VERSION")
            ?? extractQuotedValue(in: html, key: "INNERTUBE_CONTEXT_CLIENT_VERSION"),
           !version.isEmpty {
            webClientVersion = version
        }
        if let visitor = extractQuotedValue(in: html, key: "VISITOR_DATA")
            ?? extractQuotedValue(in: html, key: "visitorData"),
           !visitor.isEmpty {
            visitorData = visitor
        }
    }

    private func extractQuotedValue(in html: String, key: String) -> String? {
        let marker = "\"\(key)\":\""
        guard let start = html.range(of: marker)?.upperBound,
              let end = html[start...].firstIndex(of: "\"")
        else {
            return nil
        }
        return String(html[start..<end])
    }

    private func extractAPIErrorMessage(from data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any],
              let message = error["message"] as? String
        else {
            return ""
        }
        return message
    }
}
