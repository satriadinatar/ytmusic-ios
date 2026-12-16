import Foundation

public enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case one

    public var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// Pure-Swift queue manager supporting unshuffle restoration, play-next,
/// append, reorder, repeat modes, and Smart Shuffle radio interleaving.
public struct QueueController: Equatable, Sendable {
    public private(set) var tracks: [Track] = []
    public private(set) var originalTracks: [Track] = []
    public private(set) var currentIndex: Int? = nil
    public private(set) var isShuffled: Bool = false
    public private(set) var isSmartShuffle: Bool = false
    public private(set) var repeatMode: RepeatMode = .off

    public init() {}

    public var currentTrack: Track? {
        guard let idx = currentIndex, tracks.indices.contains(idx) else { return nil }
        return tracks[idx]
    }

    public var upcomingTrack: Track? {
        guard let nextIdx = nextIndex(manual: false), tracks.indices.contains(nextIdx) else {
            return nil
        }
        return tracks[nextIdx]
    }

    public mutating func setQueue(_ newTracks: [Track], startingAt trackId: String? = nil) {
        originalTracks = newTracks
        isShuffled = false
        isSmartShuffle = false
        tracks = newTracks

        if let targetId = trackId, let idx = tracks.firstIndex(where: { $0.id == targetId }) {
            currentIndex = idx
        } else {
            currentIndex = tracks.isEmpty ? nil : 0
        }
    }

    public mutating func select(index: Int) -> Track? {
        guard tracks.indices.contains(index) else { return nil }
        currentIndex = index
        return tracks[index]
    }

    public mutating func playNext(_ track: Track) {
        if let idx = currentIndex {
            let insertAt = min(idx + 1, tracks.count)
            tracks.insert(track, at: insertAt)
            if !originalTracks.contains(where: { $0.id == track.id }) {
                originalTracks.append(track)
            }
        } else {
            setQueue([track], startingAt: track.id)
        }
    }

    public mutating func append(_ track: Track) {
        if tracks.isEmpty {
            setQueue([track], startingAt: track.id)
        } else {
            tracks.append(track)
            if !originalTracks.contains(where: { $0.id == track.id }) {
                originalTracks.append(track)
            }
        }
    }

    public mutating func remove(at index: Int) {
        guard tracks.indices.contains(index) else { return }
        let removed = tracks.remove(at: index)
        originalTracks.removeAll { $0.id == removed.id }

        guard let cur = currentIndex else { return }
        if tracks.isEmpty {
            currentIndex = nil
        } else if index < cur {
            currentIndex = cur - 1
        } else if index == cur {
            currentIndex = min(cur, tracks.count - 1)
        }
    }

    public mutating func move(from source: Int, to destination: Int) {
        guard tracks.indices.contains(source),
              destination >= 0,
              destination <= tracks.count,
              source != destination
        else { return }

        let currentId = currentTrack?.id
        let item = tracks.remove(at: source)
        let target = destination > source ? destination - 1 : destination
        tracks.insert(item, at: max(0, min(target, tracks.count)))

        if let currentId {
            currentIndex = tracks.firstIndex(where: { $0.id == currentId })
        }
    }

    public mutating func toggleShuffle() {
        var rng = SystemRandomNumberGenerator()
        toggleShuffle(using: &rng)
    }

    public mutating func toggleShuffle<R: RandomNumberGenerator>(using rng: inout R) {
        guard tracks.count > 1 else {
            isShuffled.toggle()
            return
        }

        let activeId = currentTrack?.id
        if isShuffled {
            // Restore original order while keeping the active track selected
            isShuffled = false
            isSmartShuffle = false
            tracks = originalTracks
            if let activeId {
                currentIndex = tracks.firstIndex(where: { $0.id == activeId }) ?? (tracks.isEmpty ? nil : 0)
            }
        } else {
            isShuffled = true
            if let current = currentTrack {
                let others = tracks.filter { $0.id != current.id }
                let shuffled = DitheredShuffle.shuffle(others, previousArtist: current.artist, using: &rng)
                tracks = [current] + shuffled
                currentIndex = 0
            } else {
                tracks = DitheredShuffle.shuffle(tracks, using: &rng)
                currentIndex = tracks.isEmpty ? nil : 0
            }
        }
    }

    /// Interleaves recommended radio tracks into the upcoming queue every `interval` songs.
    public mutating func applySmartShuffle(recommendations: [Track], interval: Int = 3) {
        guard interval > 0, !recommendations.isEmpty else { return }

        let existingIds = Set(tracks.map(\.id))
        let freshRecs = recommendations.filter { !existingIds.contains($0.id) }
        guard !freshRecs.isEmpty else { return }

        let startIdx = (currentIndex ?? -1) + 1
        let prefix = Array(tracks.prefix(startIdx))
        let upcoming = Array(tracks.dropFirst(startIdx))

        var merged: [Track] = prefix
        var recCursor = 0

        for (offset, track) in upcoming.enumerated() {
            merged.append(track)
            if (offset + 1) % interval == 0, recCursor < freshRecs.count {
                merged.append(freshRecs[recCursor])
                recCursor += 1
            }
        }
        // If upcoming queue was shorter than interval, append remaining recommendations up to 5
        while recCursor < min(freshRecs.count, 5) && upcoming.count < interval {
            merged.append(freshRecs[recCursor])
            recCursor += 1
        }

        tracks = merged
        isSmartShuffle = true
    }

    public mutating func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    public func nextIndex(manual: Bool) -> Int? {
        guard let idx = currentIndex, !tracks.isEmpty else { return nil }
        if !manual && repeatMode == .one {
            return idx
        }
        if idx + 1 < tracks.count {
            return idx + 1
        }
        if repeatMode == .all {
            return 0
        }
        return nil
    }

    public func previousIndex() -> Int? {
        guard let idx = currentIndex, !tracks.isEmpty else { return nil }
        if idx > 0 {
            return idx - 1
        }
        if repeatMode == .all {
            return tracks.count - 1
        }
        return nil
    }
}
