import Foundation
import Testing
@testable import YTMCore

@Test func offlineStoreSavesMovesQueriesAndRemovesTracks() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("jstmusic-offline-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = OfflineStore(directoryURL: tempDir)
    #expect(store.allTracks().isEmpty)
    #expect(store.totalBytes() == 0)

    let track1 = Track(id: "vid_abc123", title: "Get Lucky", artist: "Daft Punk", durationSeconds: 248)
    let fakeM4A = Data(repeating: 0xAA, count: 4096)
    let saved = try store.saveDownloadedAudio(data: fakeM4A, for: track1)

    #expect(saved.audioFileName == "vid_abc123.m4a")
    #expect(saved.fileSizeBytes == 4096)
    #expect(store.isDownloaded("vid_abc123") == true)
    #expect(store.localAudioURL(for: "vid_abc123") != nil)
    #expect(store.totalBytes() == 4096)

    // Test streaming move path (used by URLSession.download on iOS)
    let tempDownload = tempDir.appendingPathComponent("tmp.download")
    try Data(repeating: 0xBB, count: 2048).write(to: tempDownload)
    let track2 = Track(id: "vid_xyz789", title: "Instant Crush", artist: "Daft Punk", durationSeconds: 337)
    _ = try store.moveDownloadedAudio(from: tempDownload, for: track2)

    #expect(store.allTracks().count == 2)
    #expect(store.totalBytes() == 6144)

    try store.remove(videoId: "vid_abc123")
    #expect(store.isDownloaded("vid_abc123") == false)
    #expect(store.allTracks().count == 1)

    try store.removeAll()
    #expect(store.allTracks().isEmpty)
    #expect(store.totalBytes() == 0)
}

@Test func offlineStoreFormatsByteCounts() {
    #expect(OfflineStore.formatByteCount(512 * 1024) == "512 KB")
    #expect(OfflineStore.formatByteCount(15 * 1024 * 1024) == "15.0 MB")
    #expect(OfflineStore.formatByteCount(2 * 1024 * 1024 * 1024) == "2.00 GB")
}
