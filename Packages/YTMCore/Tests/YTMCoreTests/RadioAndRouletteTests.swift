import Foundation
import Testing
@testable import YTMCore

private struct TestRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

private func song(_ id: String) -> Track {
    Track(id: id, title: id, artist: "artist-\(id)")
}

@Test func shufflePushesRecentlyPlayedSongsBack() {
    let ids = (1...12).map { "t\($0)" }
    for _ in 0..<20 {
        var queue = QueueController(recentlyPlayed: ["t2"])
        queue.setQueue(ids.map(song), startingAt: "t1")
        queue.setShuffleMode(.smartSpread)
        #expect(queue.tracks.first?.id == "t1")
        #expect(Set(queue.tracks.map(\.id)) == Set(ids))
        #expect(queue.tracks[1].id != "t2")
    }
}

@Test func reshuffleKeepsPlayedSongsAndCurrent() {
    var queue = QueueController()
    queue.setQueue((1...8).map { song("t\($0)") }, startingAt: "t3")
    queue.reshuffleUpcoming()
    #expect(queue.tracks.prefix(3).map(\.id) == ["t1", "t2", "t3"])
    #expect(queue.currentTrack?.id == "t3")
    #expect(queue.tracks.count == 8)
    #expect(queue.upcomingTracks(2).map(\.id) == Array(queue.tracks[3...4]).map(\.id))
}

@Test func turningSmartShuffleOffKeepsRadioSongs() {
    var queue = QueueController()
    queue.setQueue((1...4).map { song("t\($0)") }, startingAt: "t1")
    queue.append(song("radio"), isRecommended: true)
    queue.applySmartShuffle(recommendations: [song("smart")], interval: 3)
    queue.removeSmartShuffleTracks()
    #expect(queue.tracks.map(\.id) == ["t1", "t2", "t3", "t4", "radio"])
}

@Test func radioParserExtractsSubHeaderChipCloudTunerChips() {
    let payload: [String: Any] = [
        "contents": [
            "singleColumnMusicWatchNextResultsRenderer": [
                "tabbedRenderer": [
                    "watchNextTabbedResultsRenderer": [
                        "tabs": [[
                            "tabRenderer": [
                                "content": [
                                    "musicQueueRenderer": [
                                        "subHeaderChipCloud": [
                                            "chipCloudRenderer": [
                                                "chips": [
                                                    [
                                                        "chipCloudChipRenderer": [
                                                            "text": ["runs": [["text": "All"]]],
                                                            "isSelected": true
                                                        ]
                                                    ],
                                                    [
                                                        "chipCloudChipRenderer": [
                                                            "text": ["runs": [["text": "Familiar"]]],
                                                            "isSelected": false,
                                                            "navigationEndpoint": [
                                                                "queueUpdateCommand": [
                                                                    "fetchContentsCommand": [
                                                                        "watchEndpoint": [
                                                                            "playlistId": "RDAMVMabc",
                                                                            "params": "FAMILIAR_PARAMS"
                                                                        ]
                                                                    ]
                                                                ]
                                                            ]
                                                        ]
                                                    ],
                                                    [
                                                        "chipCloudChipRenderer": [
                                                            "text": ["runs": [["text": "Discover"]]],
                                                            "isSelected": false,
                                                            "navigationEndpoint": [
                                                                "watchEndpoint": [
                                                                    "playlistId": "RDAMVMabc",
                                                                    "params": "DISCOVER_PARAMS"
                                                                ]
                                                            ]
                                                        ]
                                                    ]
                                                ]
                                            ]
                                        ],
                                        "content": [
                                            "playlistPanelRenderer": [
                                                "contents": []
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
    #expect(page.chips.count == 3)
    #expect(page.chips[0].title == "All")
    #expect(page.chips[0].isSelected == true)
    #expect(page.chips[1].title == "Familiar")
    #expect(page.chips[1].params == "FAMILIAR_PARAMS")
    #expect(page.chips[2].title == "Discover")
    #expect(page.chips[2].params == "DISCOVER_PARAMS")
}
