import Foundation

/// Artist- and album-spread shuffle inspired by Spotify's 2014 dithered shuffle
/// and ytm-rs's queue shuffler.
///
/// Each artist's tracks are evenly spaced across [0, 1] with slight random jitter
/// so songs from the same artist (and same album) avoid playing back-to-back.
public enum DitheredShuffle {
    public static func shuffle(
        _ tracks: [Track],
        previousArtist: String? = nil
    ) -> [Track] {
        var rng = SystemRandomNumberGenerator()
        return shuffle(tracks, previousArtist: previousArtist, using: &rng)
    }

    public static func shuffle<R: RandomNumberGenerator>(
        _ tracks: [Track],
        previousArtist: String? = nil,
        using rng: inout R
    ) -> [Track] {
        guard tracks.count > 1 else { return tracks }

        // Group indices by normalized artist key.
        var artistGroups: [String: [Int]] = [:]
        var artistOrder: [String] = []
        for (index, track) in tracks.enumerated() {
            let key = normalize(track.artist)
            if artistGroups[key] == nil {
                artistOrder.append(key)
            }
            artistGroups[key, default: []].append(index)
        }

        // Within each artist, spread albums evenly and shuffle inside each album.
        var preparedGroups: [[Int]] = []
        preparedGroups.reserveCapacity(artistOrder.count)
        for artistKey in artistOrder {
            let indices = artistGroups[artistKey] ?? []
            let spreadArtistTracks = spreadByAlbum(indices: indices, tracks: tracks, using: &rng)
            preparedGroups.append(spreadArtistTracks)
        }

        // Assign dithered [0, 1) slots per group and merge greedily while avoiding repeats.
        let prevKey = previousArtist.map(normalize)
        let prevGroupIndex = prevKey.flatMap { key in artistOrder.firstIndex(of: key) }

        let mergedIndices = mergeGroups(preparedGroups, avoidFirstGroup: prevGroupIndex, using: &rng)
        return mergedIndices.map { tracks[$0] }
    }

    private static func spreadByAlbum<R: RandomNumberGenerator>(
        indices: [Int],
        tracks: [Track],
        using rng: inout R
    ) -> [Int] {
        guard indices.count > 1 else { return indices }

        var albumGroups: [String: [Int]] = [:]
        var albumOrder: [String] = []
        for idx in indices {
            let key = normalize(tracks[idx].album ?? "__single_\(idx)")
            if albumGroups[key] == nil {
                albumOrder.append(key)
            }
            albumGroups[key, default: []].append(idx)
        }

        var groups: [[Int]] = []
        groups.reserveCapacity(albumOrder.count)
        for key in albumOrder {
            var list = albumGroups[key] ?? []
            list.shuffle(using: &rng)
            groups.append(list)
        }

        return mergeGroups(groups, avoidFirstGroup: nil, using: &rng)
    }

    private struct PlacedItem {
        let position: Double
        let trackIndex: Int
    }

    private static func mergeGroups<R: RandomNumberGenerator>(
        _ groups: [[Int]],
        avoidFirstGroup: Int?,
        using rng: inout R
    ) -> [Int] {
        let placed: [[PlacedItem]] = groups.map { group in
            let count = Double(group.count)
            let startOffset = randomUnit(using: &rng)
            return group.enumerated().map { offset, trackIdx in
                let jitter = (randomUnit(using: &rng) - 0.5) * 0.2
                let pos = (Double(offset) + startOffset + jitter) / count
                return PlacedItem(position: pos, trackIndex: trackIdx)
            }
        }

        let totalCount = groups.reduce(0) { $0 + $1.count }
        var cursor = Array(repeating: 0, count: groups.count)
        var result: [Int] = []
        result.reserveCapacity(totalCount)

        var lastGroup = avoidFirstGroup

        for remaining in stride(from: totalCount, through: 1, by: -1) {
            // If one group holds more than half of remaining items, force it to prevent end-clustering.
            var forcedGroup: Int? = nil
            var maxLeft = 0
            for g in 0..<groups.count {
                let left = groups[g].count - cursor[g]
                if left > maxLeft {
                    maxLeft = left
                    if left * 2 > remaining {
                        forcedGroup = g
                    }
                }
            }

            let chosenGroup: Int
            if let forced = forcedGroup, forced != lastGroup || remaining == maxLeft {
                chosenGroup = forced
            } else {
                chosenGroup = pickEarliestGroup(
                    placed: placed,
                    cursor: cursor,
                    skipGroup: lastGroup
                ) ?? pickEarliestGroup(
                    placed: placed,
                    cursor: cursor,
                    skipGroup: nil
                )!
            }

            result.append(placed[chosenGroup][cursor[chosenGroup]].trackIndex)
            cursor[chosenGroup] += 1
            lastGroup = chosenGroup
        }

        return result
    }

    private static func pickEarliestGroup(
        placed: [[PlacedItem]],
        cursor: [Int],
        skipGroup: Int?
    ) -> Int? {
        var bestGroup: Int? = nil
        var bestPos = Double.infinity

        for g in 0..<placed.count {
            if g == skipGroup { continue }
            let c = cursor[g]
            guard c < placed[g].count else { continue }
            let pos = placed[g][c].position
            if pos < bestPos {
                bestPos = pos
                bestGroup = g
            }
        }
        return bestGroup
    }

    private static func randomUnit<R: RandomNumberGenerator>(using rng: inout R) -> Double {
        Double(rng.next() & 0x1F_FFFF_FFFF_FFFF) / Double(0x20_0000_0000_0000)
    }

    private static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
