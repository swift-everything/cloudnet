#if os(macOS)
import Foundation
import CryptoKit

enum MCPQueue {
    static func revision(current: Int?, index: Int, mode: String, tracks: [Track]) -> String {
        let value = "\(current ?? -1):\(index):\(mode):" + tracks.map { String($0.id) }.joined(separator: ",")
        return SHA256.hash(data: Data(value.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Require the full permutation of the selected range. editUpcoming also
    /// supports deletion, so never hand it unchecked positions from a client.
    static func order(_ positions: [Int], count: Int) throws -> [Int] {
        guard let first = positions.min(), first >= 0, first < count, positions.count <= count - first,
            Set(positions) == Set(first..<(first + positions.count))
        else {
            throw MCPError("Supply each position in one consecutive range exactly once.")
        }
        var result = Array(0..<count)
        result.replaceSubrange(first..<(first + positions.count), with: positions)
        return result
    }
}

@MainActor
struct MCPInvocation {
    let server: MCPServer
    let tool: MCPTool
    let arguments: MCPObject
    private let accountScope = AccountStore.shared.offlineScope
    private let login = MusicClient.shared.authenticationFingerprint
    var account: AccountStore { .shared }
    var limit: Int { arguments["limit"] as? Int ?? 20 }
    var offset: Int { arguments["offset"] as? Int ?? 0 }
    var ids: [Int] { arguments["track_ids"] as? [Int] ?? [] }

    init(server: MCPServer, tool: MCPTool, arguments: MCPObject) {
        self.server = server
        self.tool = tool
        self.arguments = arguments
    }

    func check() throws {
        try Task.checkCancellation()
        guard server.enabled, accountScope == account.offlineScope,
            login == MusicClient.shared.authenticationFingerprint
        else {
            throw MCPError("Connection or account changed.")
        }
        var required = tool.grants
        if arguments["use_history"] as? Bool == true { required.insert(.history) }
        if tool.name == "play", ids.count > 1 { required.insert(.queue) }
        for grant in required where !server.allows(grant) {
            throw MCPError("Not authorized. Enable “\(grant.title)” in cloudnet settings.")
        }
    }

    func signedIn() throws -> Int {
        try check()
        guard let uid = account.authenticatedAccountID else { throw MCPError("Sign in to cloudnet first.") }
        return uid
    }

    func execute() async throws -> MCPObject {
        switch tool.name {
        case "get_now_playing", "get_playback_state", "play", "pause", "next", "previous", "set_volume",
            "seek",
            "get_queue", "add_to_queue", "reorder_queue", "undo_queue_edit":
            return try await playback()
        case "get_listening_report", "get_top_artists", "get_top_tracks":
            let (report, interval) = try await history(days: arguments["days"] as? Int ?? 30)
            return MCPReport.render(report, interval: interval, tool: tool.name, limit: limit)
        case "search_tracks", "search_playlists", "search_artists", "search_albums":
            return try await search()
        case "get_playlists", "get_liked_tracks", "get_playlist_tracks", "inspect_playlist",
            "recommend_tracks":
            return try await library()
        case "create_playlist", "add_tracks_to_playlist", "remove_tracks_from_playlist":
            return try await changePlaylist()
        default: throw MCPError("Unsupported tool.")
        }
    }

    static func song(_ track: Track) -> MCPObject {
        [
            "id": track.id, "title": track.name, "artist": track.artistNames, "album": track.album.name,
            "album_id": track.album.id, "duration_seconds": track.duration,
        ]
    }

    private func playback() async throws -> MCPObject {
        let player = PlayerService.shared
        let current = player.currentTrack
        func revision() -> String {
            MCPQueue.revision(
                current: player.currentTrack?.id, index: player.currentIndex,
                mode: player.queueOrder.rawValue, tracks: player.upcomingTracks)
        }
        switch tool.name {
        case "get_now_playing", "get_playback_state":
            var state: MCPObject = ["playing": player.isPlaying]
            state["track"] = current.map(Self.song) as Any? ?? NSNull()
            if tool.name == "get_playback_state" {
                state["position_seconds"] = player.progress.isFinite ? player.progress : 0
                state["duration_seconds"] = player.duration.isFinite ? player.duration : 0
                state["volume"] = player.volume
                state["mode"] = player.isFMMode ? "fm" : player.queueOrder.rawValue
                state["upcoming_count"] =
                    player.isFMMode ? player.fmUpcoming.count : player.upcomingTracks.count
            }
            return state
        case "get_queue":
            let list = player.isFMMode ? player.fmUpcoming : player.upcomingTracks
            let rows: [MCPObject] = list.dropFirst(offset).prefix(limit).enumerated().map { index, track in
                var row = Self.song(track)
                row["position"] = offset + index
                return row
            }
            return [
                "tracks": rows, "count": list.count, "revision": revision(),
                "can_undo": player.canUndoQueueEdit,
                "editable": !player.isFMMode && player.queueOrder != .autoMix,
            ]
        case "reorder_queue", "undo_queue_edit":
            guard !player.isFMMode, player.queueOrder != .autoMix else {
                throw MCPError("Switch out of FM or automatic ordering before editing.")
            }
            guard arguments["revision"] as? String == revision() else {
                throw MCPError("Queue changed. Read get_queue again.")
            }
            if tool.name == "reorder_queue" {
                guard let positions = arguments["positions"] as? [Int] else {
                    throw MCPError("Missing positions.")
                }
                let upcoming = player.upcomingTracks
                let order = try MCPQueue.order(positions, count: upcoming.count)
                player.editUpcoming(order, expected: upcoming)
            } else {
                guard player.canUndoQueueEdit else { throw MCPError("No matching undo available.") }
                player.undoQueueEdit()
            }
            return ["revision": revision(), "can_undo": player.canUndoQueueEdit]
        case "add_to_queue":
            guard current != nil, !player.isFMMode, !player.activeQueue.isEmpty else {
                throw MCPError("An active, non-FM queue is required.")
            }
            let before = revision()
            let tracks = try await resolve(ids)
            try check()
            guard before == revision() else {
                throw MCPError("Queue changed during lookup. Retry after reading it.")
            }
            player.appendUpcoming(tracks)
            return ["appended": tracks.count]
        case "play" where !ids.isEmpty:
            let before = revision()
            let tracks = try await resolve(ids)
            try check()
            guard before == revision() else {
                throw MCPError("Queue changed during lookup. Playback not replaced.")
            }
            player.play(tracks: tracks, source: .none)
            return [
                "requested_track_id": tracks[0].id, "count": tracks.count, "order": player.queueOrder.rawValue,
            ]
        case "set_volume":
            guard let n = arguments["volume"] as? NSNumber else { throw MCPError("Missing volume.") }
            player.volume = n.floatValue
        default:
            guard current != nil else { throw MCPError("No current track. Use play with track_ids.") }
            switch tool.name {
            case "play": if !player.isPlaying { player.togglePlayPause() }
            case "pause": if player.isPlaying { player.pause() }
            case "next": player.next()
            case "previous":
                guard !player.isFMMode else { throw MCPError("Previous unavailable in FM.") }
                player.previous()
            case "seek":
                guard let seconds = (arguments["seconds"] as? NSNumber)?.doubleValue,
                    player.duration > 0, seconds <= player.duration
                else { throw MCPError("Position is outside this track.") }
                player.seek(to: seconds)
            default: throw MCPError("Unknown playback command.")
            }
        }
        return ["accepted": true]
    }

    func history(days: Int) async throws -> (ListeningReport, DateInterval) {
        guard server.allows(.history), let scope = account.offlineScope else {
            throw MCPError("Listening history access unavailable.")
        }
        let interval = MCPReport.range(days: days, offset: arguments["offset_days"] as? Int ?? 0)
        ListeningHistory.shared.checkpoint()
        let data = try await ListeningDatabase.shared.report(scope, interval: interval, unit: .day)
        try check()
        return (data, interval)
    }
}

enum MCPReport {
    static func range(days: Int, offset: Int, now: Date = Date(), calendar: Calendar = .current)
        -> DateInterval
    {
        let today = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1 - offset, to: today)!
        return DateInterval(start: calendar.date(byAdding: .day, value: -days, to: end)!, end: end)
    }

    static func topIDs(_ report: ListeningReport) -> [Int] {
        report.songs.keys.sorted {
            let a = report.songs[$0, default: 0]
            let b = report.songs[$1, default: 0]
            return a == b ? $0 < $1 : a > b
        }
    }

    static func render(_ data: ListeningReport, interval: DateInterval, tool: String, limit: Int) -> MCPObject {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let titles: [MCPObject] = topIDs(data).prefix(limit).map {
            ["track_id": $0, "name": data.names[$0, default: ""], "plays": data.songs[$0, default: 0]]
        }
        func ranking(_ values: [String: Double]) -> [MCPObject] {
            values.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .prefix(limit).map { ["name": $0.key, "seconds": Int($0.value)] }
        }
        var result: MCPObject = [
            "source": "cloudnet on this Mac", "start": formatter.string(from: interval.start),
            "end_exclusive": formatter.string(from: interval.end), "time_zone": TimeZone.current.identifier,
        ]
        if tool != "get_top_artists" { result["top_tracks"] = titles }
        if tool != "get_top_tracks" { result["top_artists"] = ranking(data.artists) }
        if tool == "get_listening_report" {
            result["seconds"] = Int(data.seconds)
            result["plays"] = data.plays
            result["completed"] = data.finished
            result["skipped"] = data.skipped
            result["unique_tracks"] = data.songs.count
            result["top_albums"] = ranking(data.albums)
            result["seconds_by_hour"] = data.hours.map(Int.init)
            result["seconds_by_date"] = Dictionary(
                uniqueKeysWithValues: data.dailySeconds.map { (formatter.string(from: $0.key), Int($0.value)) }
            )
        }
        return result
    }
}
#endif
