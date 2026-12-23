import Foundation
import Testing
@testable import YTMCore

@Test func searchSuggestionsParsesQueriesHistoryAndHits() {
    let payload: [String: Any] = [
        "contents": [
            [
                "searchSuggestionsSectionRenderer": [
                    "contents": [
                        [
                            "historySuggestionRenderer": [
                                "suggestion": ["runs": [["text": "reality club"]]],
                                "serviceEndpoint": [
                                    "feedbackEndpoint": ["feedbackToken": "fb_token_1"]
                                ]
                            ]
                        ],
                        [
                            "searchSuggestionRenderer": [
                                "suggestion": ["runs": [["text": "reality club love epiphany"]]]
                            ]
                        ]
                    ]
                ]
            ],
            [
                "searchSuggestionsSectionRenderer": [
                    "contents": [
                        [
                            "musicResponsiveListItemRenderer": [
                                "playlistItemData": ["videoId": "vid_love"],
                                "flexColumns": [
                                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Love Epiphany"]]]]],
                                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Song"], ["text": " • "], ["text": "Reality Club"]]]]],
                                ]
                            ]
                        ],
                        [
                            "musicResponsiveListItemRenderer": [
                                "navigationEndpoint": [
                                    "browseEndpoint": [
                                        "browseId": "UC_reality",
                                        "browseEndpointContextSupportedConfigs": [
                                            "browseEndpointContextMusicConfig": [
                                                "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                            ]
                                        ]
                                    ]
                                ],
                                "flexColumns": [
                                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Reality Club"]]]]],
                                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Artist"]]]]],
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]
    ]

    let result = SearchParser.parseSuggestions(from: payload)
    #expect(result.queries.count == 2)
    #expect(result.queries[0].isHistory == true)
    #expect(result.queries[0].forgetToken == "fb_token_1")
    #expect(result.queries[1].text == "reality club love epiphany")
    #expect(result.hits.count == 2)
    if case .song(let track) = result.hits[0].kind {
        #expect(track.id == "vid_love")
    } else {
        Issue.record("Expected first hit to be a song")
    }
    if case .artist(let browseId) = result.hits[1].kind {
        #expect(browseId == "UC_reality")
        #expect(result.hits[1].isRoundArtwork == true)
    } else {
        Issue.record("Expected second hit to be an artist")
    }
}

@Test func searchLeadParsesTopResultSpellingAndMixedCategories() {
    let payload: [String: Any] = [
        "contents": [
            "tabbedSearchResultsRenderer": [
                "tabs": [[
                    "tabRenderer": [
                        "selected": true,
                        "content": [
                            "sectionListRenderer": [
                                "contents": [
                                    [
                                        "itemSectionRenderer": [
                                            "contents": [
                                                [
                                                    "didYouMeanRenderer": [
                                                        "correctedQuery": ["runs": [["text": "daft punk"]]]
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ],
                                    [
                                        "musicCardShelfRenderer": [
                                            "title": [
                                                "runs": [[
                                                    "text": "Get Lucky",
                                                    "navigationEndpoint": [
                                                        "watchEndpoint": ["videoId": "top_vid"]
                                                    ]
                                                ]]
                                            ],
                                            "subtitle": ["runs": [["text": "Song • Daft Punk • 4:08"]]]
                                        ]
                                    ],
                                    [
                                        "musicShelfRenderer": [
                                            "contents": [
                                                [
                                                    "musicResponsiveListItemRenderer": [
                                                        "navigationEndpoint": [
                                                            "browseEndpoint": [
                                                                "browseId": "MPREb_ram",
                                                                "browseEndpointContextSupportedConfigs": [
                                                                    "browseEndpointContextMusicConfig": [
                                                                        "pageType": "MUSIC_PAGE_TYPE_ALBUM"
                                                                    ]
                                                                ]
                                                            ]
                                                        ],
                                                        "flexColumns": [
                                                            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Random Access Memories"]]]]],
                                                            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Album • Daft Punk • 2013"]]]]],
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

    let lead = SearchParser.parseSearchLead(from: payload)
    #expect(lead.didYouMean == "daft punk")
    #expect(lead.topResult?.title == "Get Lucky")
    if case .song(let track) = lead.topResult?.kind {
        #expect(track.id == "top_vid")
        #expect(track.durationSeconds == 248)
    } else {
        Issue.record("Expected top result to be a song")
    }
    #expect(lead.albums.count == 1)
    #expect(lead.albums[0].id == "MPREb_ram")
}

@Test func searchPageParsesAppendContinuationItemsAction() {
    let payload: [String: Any] = [
        "onResponseReceivedActions": [[
            "appendContinuationItemsAction": [
                "continuationItems": [
                    [
                        "musicResponsiveListItemRenderer": [
                            "playlistItemData": ["videoId": "page2_vid"],
                            "flexColumns": [
                                ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Page 2 Song"]]]]],
                                ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Artist"]]]]],
                            ]
                        ]
                    ],
                    [
                        "continuationItemRenderer": [
                            "continuationEndpoint": [
                                "continuationCommand": ["token": "NEXT_SEARCH_PAGE_TOKEN"]
                            ]
                        ]
                    ]
                ]
            ]
        ]]
    ]

    let page = SearchParser.parseSearchPage(from: payload)
    #expect(page.tracks.count == 1)
    #expect(page.tracks[0].id == "page2_vid")
    #expect(page.continuation == "NEXT_SEARCH_PAGE_TOKEN")
}
