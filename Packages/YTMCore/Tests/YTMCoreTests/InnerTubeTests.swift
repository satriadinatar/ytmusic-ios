import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import YTMCore

private actor MockTransport: HTTPTransport {
    private let handler: @Sendable (URLRequest) throws -> (Data, Int)
    private(set) var recordedRequests: [URLRequest] = []

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, Int)) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        recordedRequests.append(request)
        return try handler(request)
    }
}

final class InnerTubeTests: XCTestCase {
    func testOriginalAudioXtagsDetectionAndFormatSelection() {
        let dubbedXtags = "Cg8KBWFjb250EgZkdWJiZWQKCgoEbGFuZxICYXI"
        let originalXtags = "ChEKBWFjb250EghvcmlnaW5hbAoNCgRsYW5nEgVlbi1VUw"

        XCTAssertTrue(StreamFormatSelector.isOriginalAudio(xtags: originalXtags))
        XCTAssertFalse(StreamFormatSelector.isOriginalAudio(xtags: dubbedXtags))
        XCTAssertFalse(StreamFormatSelector.isOriginalAudio(xtags: "not-valid-base64!!!"))

        let formats: [[String: Any]] = [
            [
                "itag": 140,
                "url": "https://cdn.example/140-ar",
                "xtags": dubbedXtags,
                "audioTrack": ["id": "ar.3", "audioIsDefault": true],
            ],
            [
                "itag": 140,
                "url": "https://cdn.example/140-en",
                "xtags": originalXtags,
                "audioTrack": ["id": "en-US.4", "audioIsDefault": false],
            ],
            [
                "itag": 139,
                "url": "https://cdn.example/139-en",
                "xtags": originalXtags,
            ],
        ]

        let chosen = StreamFormatSelector.pickBestAACFormat(in: formats)
        XCTAssertEqual(chosen?["url"] as? String, "https://cdn.example/140-en")
    }

    func testHLSAudioPlaylistExtractionPrefersOriginalTrack() {
        let master = """
        #EXTM3U
        #EXT-X-MEDIA:URI="https://m/234/ar.m3u8",TYPE=AUDIO,GROUP-ID="234",LANGUAGE="ar",NAME="Arabic - dubbed",YT-EXT-AUDIO-CONTENT-ID="ar.3",DEFAULT=NO
        #EXT-X-MEDIA:URI="https://m/234/en.m3u8",TYPE=AUDIO,GROUP-ID="234",LANGUAGE="en-US",NAME="English - original",YT-EXT-AUDIO-CONTENT-ID="en-US.4",DEFAULT=NO
        #EXT-X-STREAM-INF:BANDWIDTH=149344,CODECS="avc1.4D400C,mp4a.40.2",AUDIO="234"
        https://m/video.m3u8
        """

        XCTAssertEqual(
            StreamFormatSelector.extractHLSAudioPlaylist(masterM3U8: master, groupId: "234", audioTrackId: "en-US.4"),
            "https://m/234/en.m3u8"
        )
        XCTAssertEqual(
            StreamFormatSelector.extractHLSAudioPlaylist(masterM3U8: master, groupId: "234", audioTrackId: nil),
            "https://m/234/ar.m3u8"
        )
    }

    func testSearchParserExtractsSongMetadata() {
        let payload: [String: Any] = [
            "contents": [
                "tabbedSearchResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "musicShelfRenderer": [
                                            "contents": [[
                                                "musicResponsiveListItemRenderer": [
                                                    "playlistItemData": ["videoId": "dQw4w9WgXcQ"],
                                                    "flexColumns": [
                                                        [
                                                            "musicResponsiveListItemFlexColumnRenderer": [
                                                                "text": ["runs": [["text": "Never Gonna Give You Up"]]]
                                                            ]
                                                        ],
                                                        [
                                                            "musicResponsiveListItemFlexColumnRenderer": [
                                                                "text": [
                                                                    "runs": [
                                                                        ["text": "Song"],
                                                                        ["text": " • "],
                                                                        ["text": "Rick Astley"],
                                                                        ["text": " • "],
                                                                        [
                                                                            "text": "Whenever You Need Somebody",
                                                                            "navigationEndpoint": [
                                                                                "browseEndpoint": [
                                                                                    "browseEndpointContextSupportedConfigs": [
                                                                                        "browseEndpointContextMusicConfig": [
                                                                                            "pageType": "MUSIC_PAGE_TYPE_ALBUM"
                                                                                        ]
                                                                                    ]
                                                                                ]
                                                                            ],
                                                                        ],
                                                                        ["text": " • "],
                                                                        ["text": "3:33"],
                                                                    ]
                                                                ]
                                                            ]
                                                        ],
                                                    ],
                                                    "thumbnail": [
                                                        "musicThumbnailRenderer": [
                                                            "thumbnail": [
                                                                "thumbnails": [
                                                                    ["url": "https://img.example/60.jpg", "width": 60, "height": 60],
                                                                    ["url": "https://img.example/544.jpg", "width": 544, "height": 544],
                                                                ]
                                                            ]
                                                        ]
                                                    ],
                                                    "badges": [[
                                                        "musicInlineBadgeRenderer": [
                                                            "icon": ["iconType": "MUSIC_EXPLICIT_BADGE"]
                                                        ]
                                                    ]],
                                                ]
                                            ]],
                                            "continuations": [[
                                                "nextContinuationData": ["continuation": "NEXT_TOKEN_123"]
                                            ]],
                                        ]
                                    ]]
                                ]
                            ]
                        ]
                    ]]
                ]
            ]
        ]

        let page = SearchParser.parseSearchPage(from: payload)
        XCTAssertEqual(page.continuation, "NEXT_TOKEN_123")
        XCTAssertEqual(page.tracks.count, 1)

        let track = page.tracks[0]
        XCTAssertEqual(track.id, "dQw4w9WgXcQ")
        XCTAssertEqual(track.title, "Never Gonna Give You Up")
        XCTAssertEqual(track.artist, "Rick Astley")
        XCTAssertEqual(track.album, "Whenever You Need Somebody")
        XCTAssertEqual(track.durationSeconds, 213, accuracy: 0.01)
        XCTAssertEqual(track.artworkURL?.absoluteString, "https://img.example/544.jpg")
        XCTAssertTrue(track.isExplicit)
    }

    func testResolveAudioStreamFallsBackToIOSProducerWhenVisionOSUnplayable() async throws {
        let transport = MockTransport { request in
            let urlStr = request.url?.absoluteString ?? ""

            if urlStr == "https://music.youtube.com" {
                let html = #"{"INNERTUBE_CLIENT_VERSION":"1.20261216.01.00","VISITOR_DATA":"CgtTESTVISITOR"}"#
                return (Data(html.utf8), 200)
            }

            if urlStr.contains("/youtubei/v1/player") {
                let clientName = request.value(forHTTPHeaderField: "X-YouTube-Client-Name")
                if clientName == "101" {
                    let refused: [String: Any] = [
                        "playabilityStatus": [
                            "status": "UNPLAYABLE",
                            "reason": "Video unavailable on visionOS",
                        ]
                    ]
                    return (try JSONSerialization.data(withJSONObject: refused), 200)
                } else if clientName == "92" {
                    let ok: [String: Any] = [
                        "playabilityStatus": ["status": "OK"],
                        "streamingData": [
                            "adaptiveFormats": [[
                                "itag": 140,
                                "url": "https://googlevideo.example/audio.m4a",
                                "approxDurationMs": "185000",
                                "averageBitrate": 129000,
                                "loudnessDb": -1.5,
                            ]],
                            "hlsManifestUrl": "https://manifest.example/master.m3u8",
                        ],
                    ]
                    return (try JSONSerialization.data(withJSONObject: ok), 200)
                }
            }

            if urlStr == "https://manifest.example/master.m3u8" {
                let master = "#EXTM3U\n#EXT-X-MEDIA:URI=\"https://manifest.example/234.m3u8\",TYPE=AUDIO,GROUP-ID=\"234\",DEFAULT=YES\n"
                return (Data(master.utf8), 200)
            }

            return (Data(), 404)
        }

        let client = InnerTubeClient(transport: transport)
        let stream = try await client.resolveAudioStream(videoId: "abc123XYZ00")

        XCTAssertEqual(stream.videoId, "abc123XYZ00")
        XCTAssertEqual(stream.primaryURL.absoluteString, "https://googlevideo.example/audio.m4a")
        XCTAssertEqual(stream.hlsFallbackURL?.absoluteString, "https://manifest.example/234.m3u8")
        XCTAssertEqual(stream.durationSeconds, 185.0, accuracy: 0.01)
        XCTAssertEqual(stream.loudnessDb, -1.5)
        XCTAssertFalse(stream.isHLS)
    }

    func testLiveSearchAndStreamResolutionWhenEnabled() async throws {
        guard ProcessInfo.processInfo.environment["YTM_LIVE_TESTS"] == "1" else {
            return
        }

        let client = InnerTubeClient()
        let page = try await client.searchSongs(query: "Daft Punk Get Lucky")
        XCTAssertFalse(page.tracks.isEmpty, "Expected live YouTube Music search results")

        let first = page.tracks[0]
        let stream = try await client.resolveAudioStream(videoId: first.id)
        XCTAssertEqual(stream.videoId, first.id)
        XCTAssertTrue(stream.primaryURL.absoluteString.hasPrefix("https://"))
    }
}
