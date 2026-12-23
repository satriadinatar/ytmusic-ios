import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import YTMCore

private actor LyricsMockTransport: HTTPTransport {
    private let handler: @Sendable (URLRequest) throws -> (Data, Int)
    private(set) var callCount = 0

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, Int)) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        callCount += 1
        return try handler(request)
    }

    func totalCalls() -> Int { callCount }
}

final class QueueAndLyricsTests: XCTestCase {
    func testQueueShuffleUnshuffleAndRepeatModes() {
        var queue = QueueController()
        let tracks = [
            Track(id: "1", title: "One", artist: "Artist A"),
            Track(id: "2", title: "Two", artist: "Artist A"),
            Track(id: "3", title: "Three", artist: "Artist B"),
            Track(id: "4", title: "Four", artist: "Artist C"),
        ]

        queue.setQueue(tracks, startingAt: "2")
        XCTAssertEqual(queue.currentTrack?.id, "2")

        // Shuffle keeps current track at index 0
        queue.toggleShuffle()
        XCTAssertTrue(queue.isShuffled)
        XCTAssertEqual(queue.currentIndex, 0)
        XCTAssertEqual(queue.currentTrack?.id, "2")

        // Unshuffle restores original order and keeps track "2" selected
        queue.toggleShuffle()
        XCTAssertFalse(queue.isShuffled)
        XCTAssertEqual(queue.tracks.map(\.id), ["1", "2", "3", "4"])
        XCTAssertEqual(queue.currentIndex, 1)

        // Play next inserts right after current index
        let extra = Track(id: "99", title: "Play Next", artist: "Artist Z")
        queue.playNext(extra)
        XCTAssertEqual(queue.tracks[2].id, "99")

        // Repeat modes
        _ = queue.select(index: queue.tracks.count - 1)
        XCTAssertNil(queue.nextIndex(manual: false))
        queue.cycleRepeatMode() // .all
        XCTAssertEqual(queue.nextIndex(manual: false), 0)
        queue.cycleRepeatMode() // .one
        XCTAssertEqual(queue.nextIndex(manual: false), queue.currentIndex)
        XCTAssertEqual(queue.nextIndex(manual: true), nil)
    }

    func testSmartShuffleInterleavesRecommendationsWithoutDuplicates() {
        var queue = QueueController()
        let base = (1...6).map { Track(id: "t\($0)", title: "Track \($0)", artist: "Artist \($0)") }
        let recs = [
            Track(id: "t2", title: "Dup", artist: "Artist 2"),
            Track(id: "r1", title: "Rec 1", artist: "Rec Artist 1"),
            Track(id: "r2", title: "Rec 2", artist: "Rec Artist 2"),
        ]

        queue.setQueue(base, startingAt: "t1")
        queue.applySmartShuffle(recommendations: recs, interval: 2)

        XCTAssertTrue(queue.isSmartShuffle)
        // t1 (active), t2, t3, r1, t4, t5, r2, t6
        XCTAssertEqual(queue.tracks.map(\.id), ["t1", "t2", "t3", "r1", "t4", "t5", "r2", "t6"])
    }

    func testRadioParserExtractsPlaylistPanelTracks() {
        let payload: [String: Any] = [
            "contents": [
                "singleColumnMusicWatchNextResultsRenderer": [
                    "tabbedRenderer": [
                        "watchNextTabbedResultsRenderer": [
                            "tabs": [[
                                "tabRenderer": [
                                    "content": [
                                        "musicQueueRenderer": [
                                            "content": [
                                                "playlistPanelRenderer": [
                                                    "contents": [[
                                                        "playlistPanelVideoRenderer": [
                                                            "videoId": "vid123",
                                                            "title": ["runs": [["text": "Instant Crush"]]],
                                                            "longBylineText": [
                                                                "runs": [
                                                                    ["text": "Daft Punk"],
                                                                    ["text": " • "],
                                                                    ["text": "Random Access Memories"],
                                                                ]
                                                            ],
                                                            "lengthText": ["runs": [["text": "5:37"]]],
                                                            "thumbnail": [
                                                                "thumbnails": [
                                                                    ["url": "https://img.example/544.jpg", "width": 544, "height": 544]
                                                                ]
                                                            ],
                                                        ]
                                                    ]]
                                                ]
                                            ]
                                        ]
                                    ]
                                ]
                            ]]
                        ]
                    ]
                ]
            ]
        ]

        let tracks = SearchParser.parseRadioTracks(from: payload)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].id, "vid123")
        XCTAssertEqual(tracks[0].title, "Instant Crush")
        XCTAssertEqual(tracks[0].artist, "Daft Punk")
        XCTAssertEqual(tracks[0].durationSeconds, 337, accuracy: 0.01)
    }

    func testQueueDuplicateVideoIDsHaveUniqueItemIDsAndPreserveCurrentIndexOnMoveAndRemove() {
        var queue = QueueController()
        let dup = Track(id: "same_vid", title: "Same Song", artist: "Artist A")
        let other = Track(id: "other_vid", title: "Other Song", artist: "Artist B")
        queue.setQueue([dup, other, dup], startingAt: "same_vid")
        _ = queue.select(index: 2)

        XCTAssertEqual(Set(queue.items.map(\.id)).count, 3)
        let activeItemId = queue.currentItem?.id

        // Move index 2 ("same_vid" second copy) before index 1
        queue.move(fromOffsets: IndexSet(integer: 2), toOffset: 1)
        XCTAssertEqual(queue.currentItem?.id, activeItemId)
        XCTAssertEqual(queue.currentIndex, 1)

        // Removing the first copy must keep the active second copy selected and not nuke originalItems
        let removedCurrent = queue.remove(at: 0)
        XCTAssertFalse(removedCurrent)
        XCTAssertEqual(queue.currentItem?.id, activeItemId)
        XCTAssertEqual(queue.items.count, 2)
        XCTAssertEqual(queue.originalItems.count, 2)

        // Removing the active item returns true
        let removedActive = queue.remove(at: 0)
        XCTAssertTrue(removedActive)
        XCTAssertEqual(queue.currentTrack?.id, "other_vid")
    }

    func testRadioParserUnwrapsWrapperRendererPrefersOfficialSongsAndReadsContinuation() {
        let payload: [String: Any] = [
            "contents": [
                "singleColumnMusicWatchNextResultsRenderer": [
                    "tabbedRenderer": [
                        "watchNextTabbedResultsRenderer": [
                            "tabs": [[
                                "tabRenderer": [
                                    "content": [
                                        "musicQueueRenderer": [
                                            "content": [
                                                "playlistPanelRenderer": [
                                                    "contents": [
                                                        [
                                                            "playlistPanelVideoWrapperRenderer": [
                                                                "primaryRenderer": [
                                                                    "playlistPanelVideoRenderer": [
                                                                        "videoId": "official_1",
                                                                        "title": ["runs": [["text": "Love Epiphany"]]],
                                                                        "shortBylineText": ["runs": [["text": "Song"], ["text": " • "], ["text": "Reality Club"]]],
                                                                        "lengthText": ["runs": [["text": "5:38"]]],
                                                                        "navigationEndpoint": [
                                                                            "watchEndpoint": [
                                                                                "videoId": "official_1",
                                                                                "watchEndpointMusicSupportedConfigs": [
                                                                                    "watchEndpointMusicConfig": [
                                                                                        "musicVideoType": "MUSIC_VIDEO_TYPE_ATV"
                                                                                    ]
                                                                                ]
                                                                            ]
                                                                        ]
                                                                    ]
                                                                ]
                                                            ]
                                                        ],
                                                        [
                                                            "playlistPanelVideoRenderer": [
                                                                "videoId": "ugc_cover_2",
                                                                "title": ["runs": [["text": "Random Cover UGC"]]],
                                                                "shortBylineText": ["runs": [["text": "Random Uploader"]]],
                                                                "lengthText": ["runs": [["text": "4:01"]]],
                                                                "navigationEndpoint": [
                                                                    "watchEndpoint": [
                                                                        "videoId": "ugc_cover_2",
                                                                        "watchEndpointMusicSupportedConfigs": [
                                                                            "watchEndpointMusicConfig": [
                                                                                "musicVideoType": "MUSIC_VIDEO_TYPE_UGC"
                                                                            ]
                                                                        ]
                                                                    ]
                                                                ]
                                                            ]
                                                        ],
                                                    ],
                                                    "continuations": [[
                                                        "nextRadioContinuationData": [
                                                            "continuation": "RADIO_CONT_TOKEN_1"
                                                        ]
                                                    ]]
                                                ]
                                            ]
                                        ]
                                    ]
                                ]
                            ]]
                        ]
                    ]
                ]
            ]
        ]

        let page = SearchParser.parseRadioPage(from: payload)
        XCTAssertEqual(page.tracks.count, 1)
        XCTAssertEqual(page.tracks[0].id, "official_1")
        XCTAssertEqual(page.tracks[0].artist, "Reality Club")
        XCTAssertEqual(page.continuation, "RADIO_CONT_TOKEN_1")
    }

    func testEnhancedLRCStripsInlineWordTimestampsAndSupportsOffset() {
        let enhanced = """
        [00:10.00]<00:10.00>Hello <00:10.50>world
        [00:15.00]Second line
        """
        let doc = LRCParser.parse(enhanced, source: "LRCLib")
        XCTAssertTrue(doc.isSynced)
        XCTAssertEqual(doc.lines[0].text, "Hello world")
        XCTAssertEqual(doc.activeLineIndex(at: 9.6, offset: 0.5), 0)
        XCTAssertNil(doc.activeLineIndex(at: 9.6, offset: 0.0))
    }

    func testLyricsClientFetchesLRCLibAndUsesDiskCache() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytmios-lyrics-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let transport = LyricsMockTransport { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("lrclib.net/api/get") {
                let json: [String: Any] = [
                    "syncedLyrics": "[00:05.00]We're up all night to get lucky\n[00:10.00]We're up all night to get lucky",
                ]
                return (try JSONSerialization.data(withJSONObject: json), 200)
            }
            return (Data(), 404)
        }

        let client = LyricsClient(transport: transport, cacheDirectory: tempDir)
        let track = Track(id: "getlucky123", title: "Get Lucky (Official Audio)", artist: "Daft Punk, Pharrell Williams", durationSeconds: 248)

        let first = await client.fetchLyrics(for: track)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.source, "LRCLib")
        XCTAssertEqual(first?.lines.count, 2)
        let callsAfterFirst = await transport.totalCalls()
        XCTAssertEqual(callsAfterFirst, 2) // Unison (404) -> LRCLib (/api/get)

        // Second fetch must hit disk cache with zero network requests
        let second = await client.fetchLyrics(for: track)
        XCTAssertEqual(second, first)
        let callsAfterSecond = await transport.totalCalls()
        XCTAssertEqual(callsAfterSecond, callsAfterFirst)
    }

    func testLiveRadioAndLRCLibWhenEnabled() async throws {
        guard ProcessInfo.processInfo.environment["YTM_LIVE_TESTS"] == "1" else {
            return
        }

        let api = InnerTubeClient()
        let page = try await api.searchSongs(query: "Daft Punk Get Lucky")
        let track = try XCTUnwrap(page.tracks.first)

        let radio = try await api.fetchRadioTracks(videoId: track.id, limit: 10)
        XCTAssertFalse(radio.isEmpty, "Expected live radio recommendations")

        let lyricsClient = LyricsClient()
        let lyrics = await lyricsClient.fetchLyrics(for: track)
        XCTAssertNotNil(lyrics, "Expected live lyrics from LRCLib or Unison")
    }
}
