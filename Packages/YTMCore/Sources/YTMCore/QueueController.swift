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

/// Playback shuffle modes.
/// - `off`: Original queue order.
/// - `smartSpread`: Spotify-style dithered shuffle spreading artists evenly across the queue.
/// - `roulette`: Picks a random unplayed track on *every* Next press or track end.
public enum ShuffleMode: String, Codable, CaseIterable, Sendable {
    case off
    case smartSpread
    case roulette

    public var next: ShuffleMode {
        switch self {
        case .off: return .smartSpread
        case .smartSpread: return .roulette
        case .roulette: return .off
        }
    }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .smartSpread: return "Smart Spread"
        case .roulette: return "Roulette (Random Every Next)"
        }
    }
}

/// Pure-Swift queue manager supporting unique row IDs, unshuffle restoration, play-next,
/// append, multi-row reorder/delete, repeat modes, Smart Spread shuffle, Roulette shuffle,
/// and Smart Shuffle radio interleaving.
public struct QueueController: Equatable, Sendable {
    public private(set) var items: [QueueItem] = []
    public private(set) var originalItems: [QueueItem] = []
    public private(set) var currentIndex: Int? = nil
    public private(set) var shuffleMode: ShuffleMode = .off
    public private(set) var isSmartShuffle: Bool = false
    public private(set) var repeatMode: RepeatMode = .off
    private var recentRouletteItemIDs: [UUID] = []

    public var isShuffled: Bool {
        shuffleMode != .off
    }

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

    /// Songs still to come before the queue runs out, or before Roulette starts repeating.
    public var unplayedCount: Int {
        guard let idx = currentIndex else { return 0 }
        if shuffleMode == .roulette {
            let visited = Set(recentRouletteItemIDs)
            let activeId = currentItem?.id
            return items.filter { !visited.contains($0.id) && $0.id != activeId }.count
        }
        return items.count - idx - 1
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
        shuffleMode = .off
        isSmartShuffle = false
        recentRouletteItemIDs = []
        items = newItems

        if let targetId = trackId, let idx = items.firstIndex(where: { $0.track.id == targetId }) {
            currentIndex = idx
        } else {
            currentIndex = items.isEmpty ? nil : 0
        }
        if let activeId = currentItem?.id {
            recentRouletteItemIDs = [activeId]
        }
    }

    public mutating func select(index: Int) -> Track? {
        guard items.indices.contains(index) else { return nil }
        currentIndex = index
        if let id = currentItem?.id {
            recordRouletteVisit(id)
        }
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

    /// Replaces all upcoming tracks (after the currently playing item) with a new radio batch.
    public mutating func replaceUpcoming(with newTracks: [Track], isRecommended: Bool = true) {
        let activeItem = currentItem
        let activeVideoId = activeItem?.track.id
        let fresh = newTracks.filter { $0.id != activeVideoId }
            .map { QueueItem(track: $0, isRecommended: isRecommended) }

        if let activeItem {
            items = [activeItem] + fresh
            currentIndex = 0
        } else {
            items = fresh
            currentIndex = items.isEmpty ? nil : 0
        }
        recentRouletteItemIDs = currentItem.map { [$0.id] } ?? []
        // A new radio is not an interleave that "Turn Off Smart" should strip.
        isSmartShuffle = false
    }

    public mutating func setShuffleMode(_ mode: ShuffleMode) {
        var rng = SystemRandomNumberGenerator()
        setShuffleMode(mode, using: &rng)
    }

    public mutating func setShuffleMode<R: RandomNumberGenerator>(_ mode: ShuffleMode, using rng: inout R) {
        guard mode != shuffleMode else { return }
        let activeItem = currentItem

        switch mode {
        case .off:
            shuffleMode = .off
            // Restore the original order. Radio and recommended songs were never part of
            // it, so keep them after it instead of dropping them.
            let present = Set(items.map(\.id))
            let original = originalItems.filter { present.contains($0.id) }
            let originalIds = Set(original.map(\.id))
            items = original + items.filter { !originalIds.contains($0.id) }
            if let activeItem {
                currentIndex = items.firstIndex(where: { $0.id == activeItem.id }) ?? (items.isEmpty ? nil : 0)
            }
            recentRouletteItemIDs = currentItem.map { [$0.id] } ?? []

        case .smartSpread:
            shuffleMode = .smartSpread
            guard items.count > 1 else { return }
            let pool = items.filter { $0.id != activeItem?.id }
            let shuffledPool = Self.shuffleItems(pool, previousArtist: activeItem?.track.artist, using: &rng)
            if let activeItem {
                items = [activeItem] + shuffledPool
                currentIndex = 0
            } else {
                items = shuffledPool
                currentIndex = items.isEmpty ? nil : 0
            }

        case .roulette:
            shuffleMode = .roulette
            recentRouletteItemIDs = activeItem.map { [$0.id] } ?? []
        }
    }

    public mutating func cycleShuffleMode() {
        setShuffleMode(shuffleMode.next)
    }

    public mutating func toggleShuffle() {
        var rng = SystemRandomNumberGenerator()
        toggleShuffle(using: &rng)
    }

    public mutating func toggleShuffle<R: RandomNumberGenerator>(using rng: inout R) {
        if shuffleMode == .off {
            setShuffleMode(.smartSpread, using: &rng)
        } else {
            setShuffleMode(.off, using: &rng)
        }
    }

    /// Picks a random unplayed queue index (resetting the visited window once all items are played).
    public mutating func pickRandomNextIndex() -> Int? {
        var rng = SystemRandomNumberGenerator()
        return pickRandomNextIndex(using: &rng)
    }

    public mutating func pickRandomNextIndex<R: RandomNumberGenerator>(using rng: inout R) -> Int? {
        guard !items.isEmpty else { return nil }
        guard items.count > 1 else { return 0 }

        let activeId = currentItem?.id
        let visited = Set(recentRouletteItemIDs)
        var candidates = items.indices.filter { !visited.contains(items[$0].id) && items[$0].id != activeId }

        if candidates.isEmpty {
            // Reset visited window after a full pass so songs can play again in fresh random order
            recentRouletteItemIDs = activeId.map { [$0] } ?? []
            candidates = items.indices.filter { items[$0].id != activeId }
        }

        guard let chosen = candidates.randomElement(using: &rng) else { return nil }
        recordRouletteVisit(items[chosen].id)
        return chosen
    }

    private mutating func recordRouletteVisit(_ id: UUID) {
        recentRouletteItemIDs.removeAll { $0 == id }
        recentRouletteItemIDs.append(id)
        let cap = max(items.count, 1)
        if recentRouletteItemIDs.count > cap {
            recentRouletteItemIDs.removeFirst(recentRouletteItemIDs.count - cap)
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
        if shuffleMode == .roulette && items.count > 1 {
            return (idx + 1) % items.count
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
