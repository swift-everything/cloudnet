#if os(macOS)
import Foundation

extension MCPInvocation {
    func resolve(_ ids: [Int]) async throws -> [Track] {
        let found = try await MusicAPI.songDetails(ids: Array(Set(ids))).songs
        try check()
        return try MCPLibrary.ordered(ids, from: found)
    }

    private func playlist(_ list: PlaylistSummary) -> MCPObject {
        ["id": list.id, "name": list.name, "count": list.trackCount]
    }

    func search(using client: MusicClient = .shared) async throws -> MCPObject {
        guard let query = arguments["query"] as? String else { throw MCPError("Missing query.") }
        let type: MusicAPI.SearchType
        switch tool.name {
        case "search_artists": type = .artists
        case "search_albums": type = .albums
        case "search_playlists": type = .playlists
        default: type = .songs
        }
        let result = try await MusicAPI.search(query, type: type, limit: limit, offset: offset, using: client)
        switch type {
        case .songs:
            return ["tracks": (result.songs ?? []).map(Self.song), "offset": offset]
        case .albums:
            let items: [MCPObject] = (result.albums ?? []).map {
                ["id": $0.id, "name": $0.name, "artist": $0.artistName]
            }
            return ["albums": items, "offset": offset]
        case .artists:
            let items: [MCPObject] = (result.artists ?? []).map { ["id": $0.id, "name": $0.name] }
            return ["artists": items, "offset": offset]
        case .playlists: return ["playlists": (result.playlists ?? []).map(playlist), "offset": offset]
        default: throw MCPError("Unsupported search.")
        }
    }

    func library() async throws -> MCPObject {
        switch tool.name {
        case "get_playlists":
            let uid = try signedIn()
            let lists = try await MusicAPI.userPlaylists(uid: uid, limit: limit, offset: offset)
            let rows = lists.map { list -> MCPObject in
                var row = playlist(list)
                row["liked"] = list.isLikedSongsList
                row["owned"] = list.creator?.userId == uid
                return row
            }
            return ["playlists": rows, "offset": offset]
        case "get_liked_tracks":
            let all = try await MusicAPI.likedTrackIDs(uid: signedIn())
            try check()
            return try await page(all, known: [])
        case "recommend_tracks": return try await recommend()
        default:
            guard let id = arguments["playlist_id"] as? Int else { throw MCPError("Missing playlist_id.") }
            let detail = try await MusicAPI.playlistDetail(id: id).playlist
            try check()
            let all = try MCPLibrary.members(detail)
            if tool.name == "get_playlist_tracks" { return try await page(all, known: detail.tracks) }
            let tracks = try await hydrate(all, known: detail.tracks)
            let groups = await Task.detached(priority: .utility) { MCPLibrary.groups(tracks) }.value
            let rows: [MCPObject] = groups.dropFirst(offset).prefix(limit).map { group in
                let unique = Set(group.map(\.id))
                return [
                    "tracks": group.prefix(50).map(Self.song), "count": group.count,
                    "repeated_id": unique.count != group.count,
                    "different_artists": Set(group.map(\.artistNames)).count > 1,
                ]
            }
            return [
                "groups": rows, "offset": offset, "group_count": groups.count,
                "unavailable": all.count - tracks.count, "scanned": tracks.count,
            ]
        }
    }

    private func page(_ all: [Int], known: [Track]) async throws -> MCPObject {
        let slice = Array(all.dropFirst(offset).prefix(limit))
        let songs = try await hydrate(slice, known: known)
        let loaded = Set(songs.map(\.id))
        return [
            "tracks": songs.map(Self.song), "offset": offset, "total": all.count,
            "unavailable_ids": slice.filter { !loaded.contains($0) },
        ]
    }

    private func hydrate(_ all: [Int], known: [Track]) async throws -> [Track] {
        var indexed = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let missing = all.filter { indexed[$0] == nil }
        for start in stride(from: 0, to: missing.count, by: 200) {
            try check()
            let result = try await MusicAPI.songDetails(ids: Array(missing.dropFirst(start).prefix(200)))
            for track in result.songs { indexed[track.id] = track }
        }
        return all.compactMap { indexed[$0] }
    }

    private func recommend() async throws -> MCPObject {
        var seed = arguments["seed_id"] as? Int
        if arguments["use_history"] as? Bool == true {
            guard seed == nil else { throw MCPError("Choose a seed or listening history, not both.") }
            let (report, _) = try await history(days: 30)
            guard let favorite = MCPReport.topIDs(report).first(where: { $0 > 0 }) else {
                throw MCPError("No listening data for the last 30 days.")
            }
            seed = favorite
        }
        let candidates: [Track]
        if let seed {
            candidates = try await MusicAPI.similarSongs(id: seed, limit: 50)
        } else {
            _ = try signedIn()
            candidates = try await MusicAPI.dailyRecommendSongs()
        }
        try check()
        var seen = Set<Int>()
        if let seed { seen.insert(seed) }
        if arguments["exclude_liked"] as? Bool != false, let uid = account.authenticatedAccountID {
            seen.formUnion(try await MusicAPI.likedTrackIDs(uid: uid))
            try check()
        }
        let items = candidates.filter {
            seen.insert($0.id).inserted
                && $0.playability(privilege: nil, isLoggedIn: account.isLoggedIn, vipType: account.vipType)
                    == .playable
        }
        var result: MCPObject = [
            "tracks": items.prefix(limit).map(Self.song), "source": seed == nil ? "daily" : "similar",
        ]
        result["seed_id"] = seed
        return result
    }
}

enum MCPLibrary {
    static func ordered(_ ids: [Int], from songs: [Track]) throws -> [Track] {
        let index = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return try ids.map {
            guard let song = index[$0] else {
                throw MCPError("Track \($0) could not be verified. No change made.")
            }
            return song
        }
    }

    static func members(_ detail: PlaylistDetail) throws -> [Int] {
        let ids = detail.trackIds.isEmpty ? detail.tracks.map(\.id) : detail.trackIds.map(\.id)
        guard ids.count >= detail.trackCount else {
            throw MCPError("Incomplete playlist membership. Please retry.")
        }
        return ids
    }

    /// These are candidates, never automatic deletions. Keep title qualifiers
    /// other than known version/recording markers (e.g. part numbers).
    static func groups(_ songs: [Track]) -> [[Track]] {
        let pattern =
            #"(?i)\s*(?:[\(（\[【]\s*(?:live|remix|remaster|acoustic|cover|demo|instrumental|现场|翻唱|伴奏|重制|纯音乐|不插电)[^\)）\]】]*[\)）\]】]|[-–—]\s*(?:live|remix|cover|acoustic|demo|现场版))\s*$"#
        let suffix = try? NSRegularExpression(pattern: pattern)
        var result: [[Track]] = []
        var indexes: [String: Int] = [:]
        for track in songs {
            let title = track.name.folding(
                options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            let base =
                suffix?.stringByReplacingMatches(
                    in: title, range: NSRange(title.startIndex..., in: title), withTemplate: "") ?? title
            let key = base.filter { !$0.isWhitespace }
            guard !key.isEmpty else { continue }
            if let index = indexes[key] {
                result[index].append(track)
            } else {
                indexes[key] = result.count
                result.append([track])
            }
        }
        return result.filter { $0.count > 1 }
    }
}
#endif
