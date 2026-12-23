import Foundation
import Testing
@testable import YTMCore

@Test func homePageParsesMoodChipsArtistCardsAndContinuation() {
    let payload: [String: Any] = [
        "contents": [
            "singleColumnBrowseResultsRenderer": [
                "tabs": [[
                    "tabRenderer": [
                        "selected": true,
                        "content": [
                            "sectionListRenderer": [
                                "header": [
                                    "chipCloudRenderer": [
                                        "chips": [
                                            [
                                                "chipCloudChipRenderer": [
                                                    "text": ["runs": [["text": "Energize"]]],
                                                    "isSelected": false,
                                                    "navigationEndpoint": [
                                                        "browseEndpoint": ["params": "ENERGIZE_PARAMS"]
                                                    ]
                                                ]
                                            ],
                                            [
                                                "chipCloudChipRenderer": [
                                                    "text": ["runs": [["text": "Relax"]]],
                                                    "isSelected": true,
                                                    "onDeselectedCommand": [
                                                        "browseEndpoint": ["params": "HOME_DEFAULT"]
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ]
                                ],
                                "contents": [[
                                    "musicCarouselShelfRenderer": [
                                        "header": [
                                            "musicCarouselShelfBasicHeaderRenderer": [
                                                "title": ["runs": [["text": "Favorite artists"]]]
                                            ]
                                        ],
                                        "contents": [[
                                            "musicTwoRowItemRenderer": [
                                                "title": ["runs": [["text": "Reality Club"]]],
                                                "subtitle": ["runs": [["text": "Artist"]]],
                                                "navigationEndpoint": [
                                                    "browseEndpoint": [
                                                        "browseId": "UC_reality_club",
                                                        "browseEndpointContextSupportedConfigs": [
                                                            "browseEndpointContextMusicConfig": [
                                                                "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                                            ]
                                                        ]
                                                    ]
                                                ]
                                            ]
                                        ]]
                                    ]
                                ]],
                                "continuations": [[
                                    "nextContinuationData": ["continuation": "HOME_PAGE_2_TOKEN"]
                                ]]
                            ]
                        ]
                    ]
                ]]
            ]
        ]
    ]

    let page = BrowseParser.parseHomePage(from: payload)
    #expect(page.chips.count == 2)
    #expect(page.chips[0].title == "Energize")
    #expect(page.chips[0].params == "ENERGIZE_PARAMS")
    #expect(page.chips[1].isSelected == true)
    #expect(page.chips[1].params == "HOME_DEFAULT")
    #expect(page.continuation == "HOME_PAGE_2_TOKEN")
    #expect(page.shelves.count == 1)
    if case .artist(let id) = page.shelves[0].items[0].kind {
        #expect(id == "UC_reality_club")
        #expect(page.shelves[0].items[0].isRoundArtwork == true)
    } else {
        Issue.record("Expected artist card on Home shelf")
    }
}

@Test func homeContinuationParsesSectionListContinuation() {
    let payload: [String: Any] = [
        "continuationContents": [
            "sectionListContinuation": [
                "contents": [[
                    "musicCarouselShelfRenderer": [
                        "header": [
                            "musicCarouselShelfBasicHeaderRenderer": [
                                "title": ["runs": [["text": "Forgotten favorites"]]]
                            ]
                        ],
                        "contents": [[
                            "musicTwoRowItemRenderer": [
                                "title": ["runs": [["text": "Midnight City"]]],
                                "subtitle": ["runs": [["text": "Song • M83"]]],
                                "navigationEndpoint": [
                                    "watchEndpoint": ["videoId": "vid_m83"]
                                ]
                            ]
                        ]]
                    ]
                ]],
                "continuations": [[
                    "nextContinuationData": ["continuation": "HOME_PAGE_3_TOKEN"]
                ]]
            ]
        ]
    ]

    let page = BrowseParser.parseHomeContinuation(from: payload, pageIndex: 1)
    #expect(page.shelves.count == 1)
    #expect(page.shelves[0].title == "Forgotten favorites")
    #expect(page.continuation == "HOME_PAGE_3_TOKEN")
}

@Test func chartsParserExtractsTopSongsAndPlaylists() {
    let payload: [String: Any] = [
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
                                            "contents": [
                                                [
                                                    "musicResponsiveListItemRenderer": [
                                                        "playlistItemData": ["videoId": "chart_song_1"],
                                                        "flexColumns": [
                                                            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Top Hit"]]]]],
                                                            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Famous Artist"]]]]],
                                                        ]
                                                    ]
                                                ],
                                                [
                                                    "musicTwoRowItemRenderer": [
                                                        "title": ["runs": [["text": "Top 100 Songs Indonesia"]]],
                                                        "subtitle": ["runs": [["text": "Chart • YouTube Music"]]],
                                                        "navigationEndpoint": [
                                                            "browseEndpoint": [
                                                                "browseId": "VLPL_top100_id",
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

    let charts = BrowseParser.parseCharts(from: payload)
    #expect(charts.topSongs.count == 1)
    #expect(charts.topSongs[0].id == "chart_song_1")
    #expect(charts.playlists.count == 1)
    #expect(charts.playlists[0].id == "VLPL_top100_id")
}
