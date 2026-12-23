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

/// A unique entry inside the playback queue.
///
/// Using a unique `UUID` per queue row prevents SwiftUI `List` diff glitches and wrong
/// `currentIndex` jumps when the same YouTube `videoId` appears more than once (e.g. Mixes,
/// radio refills, or manual *Play Next* / *Add to Queue*).
public struct QueueItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let track: Track
    public let isRecommended: Bool

    public init(id: UUID = UUID(), track: Track, isRecommended: Bool = false) {
        self.id = id
        self.track = track
        self.isRecommended = isRecommended
    }
}

/// Pure-Swift queue manager supporting unique row IDs, unshuffle restoration, play-next,
/// append, multi-row reorder/delete, repeat modes, and Smart Shuffle radio interleaving.
public struct QueueController: Equatable, Sendable {
    public private(set) var items: [QueueItem] = []
    public private(set) var originalItems: [QueueItem] = []
    public private(set) var currentIndex: Int? = nil
    public private(set) var isShuffled: Bool = false
    public private(set) var isSmartShuffle: Bool = false
    public private(set) var repeatMode: RepeatMode = .off

    public init() {}

    public var tracks: [Track] {
        items.map(\.track)
    }

    public var currentItem: QueueItem? {
        guard let idx = currentIndex, items.indices.contains(idx) else { return nil }
        return items[idx]
    }

    public var currentTrack: Track? {
        currentItem?.track
    }

    public var upcomingTrack: Track? {
        guard let nextIdx = nextIndex(manual: false), items.indices.contains(nextIdx) else {
            return nil
        }
        return items[nextIdx].track
    }

    public mutating func setQueue(_ newTracks: [Track], startingAt trackId: String? = nil) {
        let newItems = newTracks.map { QueueItem(track: $0) }
        originalItems = newItems
        isShuffled = false
        isSmartShuffle = false
        items = newItems

        if let targetId = trackId, let idx = items.firstIndex(where: { $0.track.id == targetId }) {
            currentIndex = idx
        } else {
            currentIndex = items.isEmpty ? nil : 0
        }
    }

    public mutating func select(index: Int) -> Track? {
        guard items.indices.contains(index) else { return nil }
        currentIndex = index
        return items[index].track
    }

    public mutating func playNext(_ track: Track) {
        let newItem = QueueItem(track: track)
        if let idx = currentIndex {
            let insertAt = min(idx + 1, items.count)
            items.insert(newItem, at: insertAt)
            if !isShuffled {
                let origInsertAt = min(insertAt, originalItems.count)
                originalItems.insert(newItem, at: origInsertAt)
            } else {
                originalItems.append(newItem)
            }
        } else {
            setQueue([track], startingAt: track.id)
        }
    }

    public mutating func append(_ track: Track, isRecommended: Bool = false) {
        if items.isEmpty {
            let newItem = QueueItem(track: track, isRecommended: isRecommended)
            items = [newItem]
            originalItems = isRecommended ? [] : [newItem]
            currentIndex = 0
        } else {
            let newItem = QueueItem(track: track, isRecommended: isRecommended)
            items.append(newItem)
            if !isRecommended {
                originalItems.append(newItem)
            }
        }
    }

    /// Removes the queue entry at `index`. Returns `true` if the currently playing item was removed.
    @discardableResult
    public mutating func remove(at index: Int) -> Bool {
        guard items.indices.contains(index) else { return false }
        let removed = items.remove(at: index)
        originalItems.removeAll { $0.id == removed.id }

        guard let cur = currentIndex else { return false }
        if items.isEmpty {
            currentIndex = nil
            return index == cur
        }
        if index < cur {
            currentIndex = cur - 1
            return false
        }
        if index == cur {
            currentIndex = min(cur, items.count - 1)
            return true
        }
        return false
    }

    /// Removes multiple offsets safely (descending order). Returns `true` if the active item was removed.
    @discardableResult
    public mutating func remove(atOffsets offsets: IndexSet) -> Bool {
        var removedCurrent = false
        for index in offsets.sorted(by: >) {
            if remove(at: index) {
                removedCurrent = true
            }
        }
        return removedCurrent
    }

    public mutating func move(from source: Int, to destination: Int) {
        guard items.indices.contains(source),
              destination >= 0,
              destination <= items.count,
              source != destination
        else { return }
        move(fromOffsets: IndexSet(integer: source), toOffset: destination)
    }

    /// Moves one or more queue rows using SwiftUI `List.onMove` semantics while keeping
    /// the exact currently playing `QueueItem` selected (even with duplicate `videoId`s).
    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let validSource = source.filter { items.indices.contains($0) }.sorted()
        guard !validSource.isEmpty else { return }

        let activeItemId = currentItem?.id
        let clampedDest = max(0, min(destination, items.count))

        let movingItems = validSource.map { items[$0] }
        let removedBeforeDest = validSource.filter { $0 < clampedDest }.count
        for idx in validSource.reversed() {
            items.remove(at: idx)
        }
        let insertIndex = max(0, min(clampedDest - removedBeforeDest, items.count))
        items.insert(contentsOf: movingItems, at: insertIndex)

        if !isShuffled && !isSmartShuffle {
            originalItems = items.filter { !$0.isRecommended }
        }

        if let activeItemId {
            currentIndex = items.firstIndex(where: { $0.id == activeItemId })
        }
    }

    public mutating func toggleShuffle() {
        var rng = SystemRandomNumberGenerator()
        toggleShuffle(using: &rng)
    }

    public mutating func toggleShuffle<R: RandomNumberGenerator>(using rng: inout R) {
        guard items.count > 1 else {
            isShuffled.toggle()
            return
        }

        let activeItem = currentItem
        if isShuffled {
            // Restore original non-recommended order while keeping the active item selected
            isShuffled = false
            isSmartShuffle = false
            var restored = originalItems
            if let activeItem, !restored.contains(where: { $0.id == activeItem.id }) {
                restored.insert(activeItem, at: 0)
            }
            items = restored
            if let activeItem {
                currentIndex = items.firstIndex(where: { $0.id == activeItem.id }) ?? (items.isEmpty ? nil : 0)
            }
        } else {
            isShuffled = true
            let pool = items.filter { $0.id != activeItem?.id }
            let shuffledPool = Self.shuffleItems(pool, previousArtist: activeItem?.track.artist, using: &rng)
            if let activeItem {
                items = [activeItem] + shuffledPool
                currentIndex = 0
            } else {
                items = shuffledPool
                currentIndex = items.isEmpty ? nil : 0
            }
        }
    }

    /// Removes injected Smart Shuffle recommendations while keeping the user's queue intact.
    public mutating func removeSmartShuffleTracks() {
        let activeItem = currentItem
        items.removeAll { $0.isRecommended && $0.id != activeItem?.id }
        isSmartShuffle = false
        if let activeItem {
            currentIndex = items.firstIndex(where: { $0.id == activeItem.id })
        } else {
            currentIndex = items.isEmpty ? nil : 0
        }
    }

    /// Interleaves recommended radio tracks into the upcoming queue every `interval` songs.
    public mutating func applySmartShuffle(recommendations: [Track], interval: Int = 3) {
        guard interval > 0, !recommendations.isEmpty else { return }

        // Strip older recommendations first so re-running Smart Shuffle stays crisp
        if isSmartShuffle {
            removeSmartShuffleTracks()
        }

        let existingVideoIds = Set(items.map(\.track.id))
        let freshRecs = recommendations.filter { !existingVideoIds.contains($0.id) }
        guard !freshRecs.isEmpty else { return }

        let startIdx = (currentIndex ?? -1) + 1
        let prefix = Array(items.prefix(startIdx))
        let upcoming = Array(items.dropFirst(startIdx))

        var merged: [QueueItem] = prefix
        var recCursor = 0

        for (offset, item) in upcoming.enumerated() {
            merged.append(item)
            if (offset + 1) % interval == 0, recCursor < freshRecs.count {
                merged.append(QueueItem(track: freshRecs[recCursor], isRecommended: true))
                recCursor += 1
            }
        }
        // If upcoming queue was shorter than interval, append remaining recommendations up to 10
        while recCursor < min(freshRecs.count, 10) && upcoming.count < interval {
            merged.append(QueueItem(track: freshRecs[recCursor], isRecommended: true))
            recCursor += 1
        }

        items = merged
        isSmartShuffle = true
    }

    public mutating func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    public func nextIndex(manual: Bool) -> Int? {
        guard let idx = currentIndex, !items.isEmpty else { return nil }
        if !manual && repeatMode == .one {
            return idx
        }
        if idx + 1 < items.count {
            return idx + 1
        }
        if repeatMode == .all {
            return 0
        }
        return nil
    }

    public func previousIndex() -> Int? {
        guard let idx = currentIndex, !items.isEmpty else { return nil }
        if idx > 0 {
            return idx - 1
        }
        if repeatMode == .all {
            return items.count - 1
        }
        return nil
    }

    /// Runs `DitheredShuffle` on `QueueItem`s while preserving each item's unique `UUID` and metadata.
    private static func shuffleItems<R: RandomNumberGenerator>(
        _ source: [QueueItem],
        previousArtist: String?,
        using rng: inout R
    ) -> [QueueItem] {
        guard source.count > 1 else { return source }
        var buckets: [String: [QueueItem]] = [:]
        for item in source {
            buckets[item.track.id, default: []].append(item)
        }
        let shuffledTracks = DitheredShuffle.shuffle(source.map(\.track), previousArtist: previousArtist, using: &rng)
        var usedCounts: [String: Int] = [:]
        return shuffledTracks.compactMap { track in
            let idx = usedCounts[track.id, default: 0]
            guard let list = buckets[track.id], idx < list.count else { return nil }
            usedCounts[track.id] = idx + 1
            return list[idx]
        }
    }
}
