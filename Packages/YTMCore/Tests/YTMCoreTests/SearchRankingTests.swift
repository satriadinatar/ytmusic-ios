import XCTest
@testable import YTMCore

final class SearchRankingTests: XCTestCase {
    private func track(_ id: String, _ title: String, _ artist: String) -> Track {
        Track(id: id, title: title, artist: artist)
    }

    private func songHit(_ t: Track) -> SearchHit {
        SearchHit(id: t.id, title: t.title, subtitle: t.artist, kind: .song(t))
    }

    private var official: [Track] {
        [track("o1", "Pelangi (Live)", "Hivi!"), track("o2", "Teh Hijau", "Tulus")]
    }

    func testUnrelatedTopResultIsReplacedByMatchingOfficialSong() {
        let lead = SearchLeadResult(topResult: songHit(official[1]))
        let result = lead.refined(query: "pelangi hivi", officialSongs: official)
        XCTAssertEqual(result.topResult?.id, "o1")
        XCTAssertEqual(result.songs.map(\.id), ["o2"])
    }

    func testReuploadTopResultIsReplacedByOfficialSong() {
        let reupload = track("v1", "Pelangi - Hivi! (slowed+reverb)", "boo")
        let lead = SearchLeadResult(topResult: songHit(reupload), songs: [reupload])
        let result = lead.refined(query: "pelangi hivi", officialSongs: official)
        XCTAssertEqual(result.topResult?.id, "o1")
        XCTAssertFalse(result.songs.contains { $0.id == "v1" })
    }

    func testMatchingArtistCardIsKept() {
        let artist = SearchHit(id: "UC1", title: "HIVI!", subtitle: "Artist", kind: .artist(browseId: "UC1"))
        let result = SearchLeadResult(topResult: artist).refined(query: "hivi", officialSongs: official)
        XCTAssertEqual(result.topResult?.id, "UC1")
    }

    func testTopResultIsKeptWhenNoOfficialSongMatches() {
        let lead = SearchLeadResult(topResult: songHit(official[1]))
        let result = lead.refined(query: "some lyric line", officialSongs: official)
        XCTAssertEqual(result.topResult?.id, "o2")
    }

    func testSongsMatchingMoreWordsComeFirst() {
        let songs = [
            track("a", "Jatuh Suka", "Tulus"),
            track("b", "Main", "HIVI!"),
            track("c", "Pelangi (Live)", "Hivi!"),
            track("d", "Pelangi", "Khareez")
        ]
        let result = SearchLeadResult().refined(query: "pelangi hivi", officialSongs: songs)
        XCTAssertEqual(result.topResult?.id, "c")
        XCTAssertEqual(result.songs.map(\.id), ["b", "d", "a"])
    }

    func testMatchingSuggestionHitsLeadTheSongList() {
        let search = [track("a", "Jatuh Suka", "Tulus"), track("s1", "Pelangi (Live)", "Hivi!")]
        let suggested = [
            track("s1", "Pelangi (Live)", "Hivi!"),
            track("s2", "Pelangi", "Hivi!"),
            track("s3", "Mata Ke Hati", "Hivi!")
        ]
        let result = SearchLeadResult.ordered(search, suggested: suggested, query: "pelangi hivi")
        XCTAssertEqual(result.map(\.id), ["s1", "s2", "a"])
    }

    func testRadioKeepsOfficialMusicVideosAndDropsUploads() {
        func item(_ id: String, _ type: String) -> [String: Any] {
            ["playlistPanelVideoRenderer": [
                "videoId": id,
                "title": ["runs": [["text": id]]],
                "navigationEndpoint": ["watchEndpoint": ["watchEndpointMusicSupportedConfigs": [
                    "watchEndpointMusicConfig": ["musicVideoType": "MUSIC_VIDEO_TYPE_\(type)"]
                ]]]
            ]]
        }
        let json: [String: Any] = ["continuationContents": ["playlistPanelContinuation": [
            "contents": [item("song", "ATV"), item("video", "OMV"), item("upload", "UGC")]
        ]]]
        XCTAssertEqual(SearchParser.parseRadioPage(from: json).tracks.map(\.id), ["song", "video"])
    }

    func testLikeCountIsNotReadAsAlbum() {
        let json: [String: Any] = ["continuationContents": ["playlistPanelContinuation": ["contents": [
            ["playlistPanelVideoRenderer": [
                "videoId": "v",
                "title": ["runs": [["text": "Song"]]],
                "longBylineText": ["runs": [
                    ["text": "Artist"], ["text": " • "], ["text": "1.2M views"], ["text": " • "], ["text": "35K likes"]
                ]]
            ]]
        ]]]]
        let track = SearchParser.parseRadioPage(from: json).tracks.first
        XCTAssertEqual(track?.artist, "Artist")
        XCTAssertNil(track?.album)
    }

    func testPlaylistContinuationIsFollowed() {
        func row(_ id: String) -> [String: Any] {
            ["musicResponsiveListItemRenderer": [
                "playlistItemData": ["videoId": id],
                "flexColumns": [["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": id]]]]]]
            ]]
        }
        let more: [String: Any] = ["continuationItemRenderer": [
            "continuationEndpoint": ["continuationCommand": ["token": "next"]]
        ]]
        let first: [String: Any] = ["contents": ["twoColumnBrowseResultsRenderer": ["secondaryContents": [
            "sectionListRenderer": ["contents": [["musicPlaylistShelfRenderer": ["contents": [row("a"), more]]]]]
        ]]]]
        XCTAssertEqual(BrowseParser.trackListContinuation(from: first), "next")

        let second: [String: Any] = ["onResponseReceivedActions": [
            ["appendContinuationItemsAction": ["continuationItems": [row("b")]]]
        ]]
        let page = BrowseParser.parseTrackListContinuation(from: second)
        XCTAssertEqual(page.tracks.map(\.id), ["b"])
        XCTAssertNil(page.continuation)
    }

    func testPlaylistSearchPutsMatchingTitlesFirst() {
        func playlist(_ id: String, _ title: String) -> SearchHit {
            SearchHit(id: id, title: title, subtitle: "", kind: .playlist(browseId: id))
        }
        let merged = SearchLeadResult.mergedPlaylists(
            [playlist("f1", "Beast Mode Phonk"), playlist("f2", "Santai Sore")],
            [playlist("c1", "Lagu Santai 2026"), playlist("f2", "Santai Sore")],
            query: "lagu santai"
        )
        XCTAssertEqual(merged.map(\.id), ["c1", "f2", "f1"])
    }

    func testTurningShuffleOffKeepsRadioSongs() {
        var queue = QueueController()
        queue.setQueue([track("seed", "Seed", "A")], startingAt: "seed")
        for id in ["r1", "r2", "r3"] {
            queue.append(track(id, id, id), isRecommended: true)
        }
        queue.setShuffleMode(.smartSpread)
        queue.setShuffleMode(.smartSpread)
        queue.setShuffleMode(.off)
        XCTAssertEqual(queue.tracks.first?.id, "seed")
        XCTAssertEqual(Set(queue.tracks.map(\.id)), ["seed", "r1", "r2", "r3"])
    }

    func testUnplayedCountRunsDown() {
        var queue = QueueController()
        queue.setQueue([track("a", "a", "a"), track("b", "b", "b"), track("c", "c", "c")], startingAt: "a")
        queue.setShuffleMode(.smartSpread)
        XCTAssertEqual(queue.unplayedCount, 2)
        _ = queue.select(index: 1)
        XCTAssertEqual(queue.unplayedCount, 1)
        _ = queue.select(index: 2)
        XCTAssertEqual(queue.unplayedCount, 0)
    }

    func testAlbumRowsTakeDurationFromFixedColumnAndArtistFromHeader() {
        let row: [String: Any] = ["musicResponsiveListItemRenderer": [
            "playlistItemData": ["videoId": "v1"],
            "flexColumns": [["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Teh Hijau"]]]]]],
            "fixedColumns": [["musicResponsiveListItemFixedColumnRenderer": ["text": ["runs": [["text": "3:33"]]]]]]
        ]]
        let header: [String: Any] = ["musicResponsiveHeaderRenderer": [
            "title": ["runs": [["text": "Teh Hijau"]]],
            "subtitle": ["runs": [["text": "Single"]]],
            "straplineTextOne": ["runs": [["text": "Tulus"]]]
        ]]
        let json: [String: Any] = ["contents": ["twoColumnBrowseResultsRenderer": [
            "tabs": [["tabRenderer": ["content": ["sectionListRenderer": ["contents": [header]]]]]],
            "secondaryContents": ["sectionListRenderer": ["contents": [["musicShelfRenderer": ["contents": [row]]]]]]
        ]]]
        let tracks = BrowseParser.parseTrackList(from: json)
        XCTAssertEqual(tracks.first?.artist, "Tulus")
        XCTAssertEqual(tracks.first?.durationSeconds, 213)
    }

    func testResultIsUnchangedWithoutOfficialSongs() {
        let lead = SearchLeadResult(topResult: songHit(official[1]))
        XCTAssertEqual(lead.refined(query: "pelangi", officialSongs: []), lead)
    }
}
