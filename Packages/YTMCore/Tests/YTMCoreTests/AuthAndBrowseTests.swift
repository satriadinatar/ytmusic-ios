import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YTMCore

private final class CapturingTransport: HTTPTransport, @unchecked Sendable {
    let lock = NSLock()
    var lastRequest: URLRequest?
    var responseBody: Data = Data("{}".utf8)
    var statusCode: Int = 200

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        lock.withLock {
            if request.url?.path.contains("/youtubei/v1/") == true {
                lastRequest = request
            }
        }
        if request.url?.path == "/" {
            return (Data(#"{"INNERTUBE_CLIENT_VERSION":"1.20261006.10.00","VISITOR_DATA":"CgtTestVisitor"}"#.utf8), 200)
        }
        return (responseBody, statusCode)
    }
}

@Test func sha1MatchesStandardTestVectors() {
    #expect(SHA1.hexDigest("") == "da39a3ee5e6b4b0d3255bfef95601890afd80709")
    #expect(SHA1.hexDigest("abc") == "a9993e364706816aba3e25717850c26c9cd0d89d")
    #expect(
        SHA1.hexDigest("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
            == "84983e441c3bd26ebaae4aa1f95129e5e54670f1"
    )
}

@Test func sapisidHashMatchesYouTubeMusicSpec() {
    let session = YTMAuthSession(
        cookieHeader: "SID=abc; SAPISID=test_sapisid; __Secure-1PAPISID=test_1p; __Secure-3PAPISID=test_3p",
        sessionIndex: 0
    )
    #expect(session.hasAuthCookie == true)
    #expect(session.cookieValue(named: "SAPISID") == "test_sapisid")

    let ts: Int64 = 1_700_000_000
    let origin = "https://music.youtube.com"
    let header = session.authorizationHeader(origin: origin, timestamp: ts)
    let expected0 = SHA1.hexDigest("\(ts) test_sapisid \(origin)")
    let expected1 = SHA1.hexDigest("\(ts) test_1p \(origin)")
    let expected3 = SHA1.hexDigest("\(ts) test_3p \(origin)")
    #expect(header == "SAPISIDHASH \(ts)_\(expected0) SAPISID1PHASH \(ts)_\(expected1) SAPISID3PHASH \(ts)_\(expected3)")
}

@Test func signedInRequestsAttachSAPISIDHASHAndCookies() async throws {
    let transport = CapturingTransport()
    let session = YTMAuthSession(
        cookieHeader: "SAPISID=my_secret_sid; __Secure-1PAPISID=my_1p_sid",
        sessionIndex: 1,
        pageId: "1234567890"
    )
    let client = InnerTubeClient(transport: transport, authSession: session)

    try await client.setLikeStatus(videoId: "dQw4w9WgXcQ", liked: true)

    let req = try #require(transport.lastRequest)
    #expect(req.url?.absoluteString.contains("/youtubei/v1/like/like") == true)
    #expect(req.value(forHTTPHeaderField: "Cookie") == session.cookieHeader)
    #expect(req.value(forHTTPHeaderField: "Authorization")?.hasPrefix("SAPISIDHASH ") == true)
    #expect(req.value(forHTTPHeaderField: "X-Goog-AuthUser") == "1")
    #expect(req.value(forHTTPHeaderField: "X-Goog-PageId") == "1234567890")
}

@Test func authGuardedEndpointsThrowWhenSignedOut() async {
    let transport = CapturingTransport()
    let client = InnerTubeClient(transport: transport)

    await #expect(throws: InnerTubeError.authenticationRequired) {
        _ = try await client.fetchLibraryPlaylists()
    }
    await #expect(throws: InnerTubeError.authenticationRequired) {
        try await client.setLikeStatus(videoId: "abc", liked: true)
    }
}

@Test func browseParserExtractsHomeShelvesAndLibraryPlaylists() throws {
    let homeJSON: [String: Any] = [
        "contents": [
            "singleColumnBrowseResultsRenderer": [
                "tabs": [[
                    "tabRenderer": [
                        "selected": true,
                        "content": [
                            "sectionListRenderer": [
                                "contents": [
                                    [
                                        "musicCarouselShelfRenderer": [
                                            "header": [
                                                "musicCarouselShelfBasicHeaderRenderer": [
                                                    "title": ["runs": [["text": "Quick picks"]]]
                                                ]
                                            ],
                                            "contents": [
                                                [
                                                    "musicResponsiveListItemRenderer": [
                                                        "playlistItemData": ["videoId": "vid001"],
                                                        "flexColumns": [
                                                            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Get Lucky"]]]]],
                                                            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Daft Punk"]]]]],
                                                        ]
                                                    ]
                                                ],
                                                [
                                                    "musicTwoRowItemRenderer": [
                                                        "title": ["runs": [["text": "My Supermix"]]],
                                                        "subtitle": ["runs": [["text": "Daft Punk, M83 and more"]]],
                                                        "navigationEndpoint": [
                                                            "browseEndpoint": [
                                                                "browseId": "VLRDCLAK5uy_supermix",
                                                                "browseEndpointContextSupportedConfigs": [
                                                                    "browseEndpointContextMusicConfig": [
                                                                        "pageType": "MUSIC_PAGE_TYPE_PLAYLIST"
                                                                    ]
                                                                ]
                                                            ]
                                                        ]
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]]
            ]
        ]
    ]

    let shelves = BrowseParser.parseHomeShelves(from: homeJSON)
    #expect(shelves.count == 1)
    #expect(shelves[0].title == "Quick picks")
    #expect(shelves[0].items.count == 2)
    if case .song(let track) = shelves[0].items[0].kind {
        #expect(track.id == "vid001")
        #expect(track.title == "Get Lucky")
    } else {
        Issue.record("Expected first item to be a song")
    }
    if case .playlist(let browseId) = shelves[0].items[1].kind {
        #expect(browseId == "VLRDCLAK5uy_supermix")
    } else {
        Issue.record("Expected second item to be a playlist")
    }

    let libraryJSON: [String: Any] = [
        "contents": [
            "singleColumnBrowseResultsRenderer": [
                "tabs": [[
                    "tabRenderer": [
                        "selected": true,
                        "content": [
                            "sectionListRenderer": [
                                "contents": [[
                                    "gridRenderer": [
                                        "items": [
                                            [
                                                "musicTwoRowItemRenderer": [
                                                    "title": ["runs": [["text": "Liked Music"]]],
                                                    "subtitle": ["runs": [["text": "Auto playlist"]]],
                                                    "navigationEndpoint": [
                                                        "browseEndpoint": ["browseId": "VLLM"]
                                                    ]
                                                ]
                                            ],
                                            [
                                                "musicTwoRowItemRenderer": [
                                                    "title": ["runs": [["text": "Commute Chill"]]],
                                                    "subtitle": ["runs": [["text": "42 songs"]]],
                                                    "navigationEndpoint": [
                                                        "browseEndpoint": ["browseId": "VLPL_commute"]
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ]
                                ]]
                            ]
                        ]
                    ]
                ]]
            ]
        ]
    ]

    let playlists = BrowseParser.parseLibraryPlaylists(from: libraryJSON)
    #expect(playlists.count == 2)
    #expect(playlists[0].id == "VLLM")
    #expect(playlists[1].title == "Commute Chill")
}

@Test func cleanArtistSubtitleStripsYouTubeMusicNoise() {
    #expect(BrowseParser.cleanArtistSubtitle("Song • Rex Orange County") == "Rex Orange County")
    #expect(BrowseParser.cleanArtistSubtitle("Symphony Worship • 5.8M views") == "Symphony Worship")
    #expect(BrowseParser.cleanArtistSubtitle("Laleilmanino, Diskoria & Eva Celia • 83M views") == "Laleilmanino, Diskoria & Eva Celia")
    #expect(BrowseParser.cleanArtistSubtitle("Video • Tulus • 12M plays") == "Tulus")
}

@Test func liveHomeFeedSmokeTest() async throws {
    guard ProcessInfo.processInfo.environment["YTM_LIVE_TESTS"] == "1" else {
        return
    }
    let client = InnerTubeClient()
    let shelves = try await client.fetchHomeFeed()
    #expect(!shelves.isEmpty)
}
