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

@Test func rouletteShuffleCyclesWithoutRepeatingUntilAllPlayed() {
    var queue = QueueController()
    let tracks = (1...5).map { Track(id: "t\($0)", title: "Track \($0)", artist: "Artist \($0)") }
    queue.setQueue(tracks, startingAt: "t1")

    #expect(queue.shuffleMode == .off)
    queue.cycleShuffleMode()
    #expect(queue.shuffleMode == .smartSpread)
    queue.cycleShuffleMode()
    #expect(queue.shuffleMode == .roulette)
    #expect(queue.isShuffled == true)

    var rng = TestRNG(seed: 123)
    var seen: Set<String> = [queue.currentTrack!.id]
    for _ in 0..<4 {
        let idx = queue.pickRandomNextIndex(using: &rng)
        #expect(idx != nil)
        let picked = queue.select(index: idx!)!
        #expect(!seen.contains(picked.id))
        seen.insert(picked.id)
    }
    #expect(seen.count == 5)

    // After a full cycle, roulette resets and continues picking a different track
    let nextIdx = queue.pickRandomNextIndex(using: &rng)
    #expect(nextIdx != nil)
    #expect(queue.items[nextIdx!].id != queue.currentItem?.id)

    queue.cycleShuffleMode()
    #expect(queue.shuffleMode == .off)
    #expect(queue.isShuffled == false)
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
