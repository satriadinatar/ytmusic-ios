import XCTest
@testable import YTMCore

private struct FixedSeedGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

final class YTMCoreTests: XCTestCase {
    func testDitheredShuffleSpreadsArtists() {
        let tracks = [
            Track(id: "1", title: "A1", artist: "Artist A", album: "Alb 1"),
            Track(id: "2", title: "A2", artist: "Artist A", album: "Alb 1"),
            Track(id: "3", title: "A3", artist: "Artist A", album: "Alb 2"),
            Track(id: "4", title: "B1", artist: "Artist B", album: "Alb B"),
            Track(id: "5", title: "B2", artist: "Artist B", album: "Alb B"),
            Track(id: "6", title: "C1", artist: "Artist C", album: "Alb C"),
            Track(id: "7", title: "C2", artist: "Artist C", album: "Alb C"),
            Track(id: "8", title: "D1", artist: "Artist D", album: "Alb D"),
        ]

        var rng = FixedSeedGenerator(seed: 42)
        let shuffled = DitheredShuffle.shuffle(tracks, previousArtist: "Artist A", using: &rng)

        XCTAssertEqual(shuffled.count, tracks.count)
        XCTAssertEqual(Set(shuffled.map(\.id)), Set(tracks.map(\.id)))
        XCTAssertNotEqual(shuffled.first?.artist, "Artist A")

        for i in 1..<shuffled.count {
            XCTAssertNotEqual(
                shuffled[i - 1].artist,
                shuffled[i].artist,
                "Adjacent tracks should not share an artist when avoidable"
            )
        }
    }

    func testLRCParserAndBinarySearch() {
        let sample = """
        [ar:Test Artist]
        [ti:Sample Song]
        [00:05.50]First line
        [00:12.00][00:30.25]Repeated chorus
        [00:20.00]Second verse
        """

        let doc = LRCParser.parse(sample)
        XCTAssertTrue(doc.isSynced)
        XCTAssertEqual(doc.lines.count, 4)
        XCTAssertEqual(doc.lines[0].text, "First line")
        XCTAssertEqual(doc.lines[1].text, "Repeated chorus")
        XCTAssertEqual(doc.lines[2].text, "Second verse")
        XCTAssertEqual(doc.lines[3].startTime, 30.25, accuracy: 0.001)

        XCTAssertNil(doc.activeLineIndex(at: 2.0))
        XCTAssertEqual(doc.activeLineIndex(at: 5.5), 0)
        XCTAssertEqual(doc.activeLineIndex(at: 15.0), 1)
        XCTAssertEqual(doc.activeLineIndex(at: 25.0), 2)
        XCTAssertEqual(doc.activeLineIndex(at: 40.0), 3)
    }
}
