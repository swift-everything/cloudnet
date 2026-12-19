#if os(macOS)
import Foundation

typealias MCPObject = [String: Any]

struct MCPError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

enum MCPGrant: String, CaseIterable {
    case status, transport, search, library, queue, history, create, edit

    var title: String {
        switch self {
        case .status: return String(localized: "读取播放状态和队列")
        case .transport: return String(localized: "控制播放和音量")
        case .search: return String(localized: "搜索音乐")
        case .library: return String(localized: "读取音乐库和推荐")
        case .queue: return String(localized: "调整播放队列")
        case .history: return String(localized: "读取听歌统计")
        case .create: return String(localized: "新建私人歌单")
        case .edit: return String(localized: "修改自己的歌单")
        }
    }

    var initiallyAllowed: Bool { [.status, .transport, .search, .library, .queue].contains(self) }
}

/// One definition drives both JSON Schema and runtime validation. NSNumber
/// bridges JSON true to 1, so check the Core Foundation type before casting.
enum MCPField {
    case integer(Int, Int)
    case number(Double, Double)
    case text(Int)
    case flag
    case list(Int, Int)

    var schema: MCPObject {
        switch self {
        case .integer(let min, let max): return ["type": "integer", "minimum": min, "maximum": max]
        case .number(let min, let max): return ["type": "number", "minimum": min, "maximum": max]
        case .text(let max): return ["type": "string", "minLength": 1, "maxLength": max]
        case .flag: return ["type": "boolean"]
        case .list(let min, let max):
            return [
                "type": "array", "minItems": 1, "maxItems": max,
                "items": MCPField.integer(min, Self.maxID).schema,
            ]
        }
    }
    static let maxID = 9_007_199_254_740_991
    static let id = MCPField.integer(1, maxID)
    func accepts(_ value: Any) -> Bool {
        let number = value as? NSNumber
        let boolean = number.map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
        switch self {
        case .flag: return boolean
        case .integer(let low, let high):
            guard !boolean, let n = value as? Int else { return false }
            return (low...high).contains(n)
        case .number(let low, let high):
            guard !boolean, let n = number?.doubleValue, n.isFinite else { return false }
            return (low...high).contains(n)
        case .text(let max):
            guard let s = value as? String else { return false }
            return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && s.unicodeScalars.count <= max
                && s.rangeOfCharacter(from: .controlCharacters) == nil
        case .list(let min, let max):
            guard let values = value as? [Any], (1...max).contains(values.count) else { return false }
            return values.allSatisfy(MCPField.integer(min, Self.maxID).accepts)
        }
    }
}

struct MCPTool {
    let name: String
    let summary: String
    let grants: Set<MCPGrant>
    let fields: [String: MCPField]
    let required: [String]
    let writes: Bool

    init(
        _ name: String, _ summary: String, _ grants: Set<MCPGrant>, _ fields: [String: MCPField] = [:],
        _ required: [String] = [], writes: Bool = false
    ) {
        self.name = name
        self.summary = summary
        self.grants = grants
        self.fields = fields
        self.required = required
        self.writes = writes
    }

    var descriptor: MCPObject {
        let input: MCPObject = [
            "type": "object", "properties": fields.mapValues(\.schema),
            "required": required, "additionalProperties": false,
        ]
        let annotations: MCPObject = [
            "readOnlyHint": !writes,
            "destructiveHint": name == "remove_tracks_from_playlist" || name == "play",
        ]
        return ["name": name, "description": summary, "inputSchema": input, "annotations": annotations]
    }

    func validate(_ args: MCPObject) throws {
        for key in required where args[key] == nil { throw MCPError("Missing argument: " + key) }
        for (key, value) in args {
            guard let field = fields[key], field.accepts(value) else {
                throw MCPError("Invalid argument. Check the input schema for " + name)
            }
        }
    }

    static let all: [MCPTool] = {
        let page: [String: MCPField] = ["limit": .integer(1, 100), "offset": .integer(0, 100000)]
        let search = page.merging(["query": .text(160)]) { $1 }
        let ids: [String: MCPField] = ["track_ids": .list(1, 100)]
        let report: [String: MCPField] = [
            "days": .integer(1, 366), "offset_days": .integer(0, 3650),
            "limit": .integer(1, 50),
        ]
        let playlist = page.merging(["playlist_id": .id]) { $1 }
        let change: [String: MCPField] = ["playlist_id": .id, "track_ids": .list(1, 100), "preview": .flag]
        let cloud =
            " Defaults to preview. Set preview=false to request an in-app confirmation for these exact tracks."
        return [
            MCPTool("get_now_playing", "Current song and artist, if any.", [.status]),
            MCPTool(
                "get_playback_state",
                "Current track, position and duration in seconds, volume (0–1), mode and queue size.",
                [.status]),
            MCPTool(
                "play",
                "Resume, or start playback of track_ids in the current playback mode. Multiple tracks require queue access. Resolve titles with search_tracks first.",
                [.transport], ids, writes: true),
            MCPTool("pause", "Pause without toggling.", [.transport], writes: true),
            MCPTool("next", "Skip to the next song.", [.transport], writes: true),
            MCPTool(
                "previous", "Previous song or restart according to playback mode.", [.transport], writes: true),
            MCPTool(
                "seek", "Seek to absolute seconds in the current track.", [.transport],
                ["seconds": .number(0, 86400)], ["seconds"], writes: true),
            MCPTool(
                "set_volume", "Set cloudnet volume only, 0–1.", [.transport], ["volume": .number(0, 1)],
                ["volume"], writes: true),
            MCPTool("search_tracks", "Search songs by title or artist.", [.search], search, ["query"]),
            MCPTool("search_albums", "Search albums.", [.search], search, ["query"]),
            MCPTool("search_artists", "Search artists.", [.search], search, ["query"]),
            MCPTool("search_playlists", "Search playlists.", [.search], search, ["query"]),
            MCPTool(
                "get_queue", "Upcoming songs with zero-based positions and a revision for editing.", [.status],
                page),
            MCPTool(
                "add_to_queue", "Append track_ids to the upcoming queue. Does not replace playback.", [.queue],
                ids, ["track_ids"], writes: true),
            MCPTool(
                "reorder_queue",
                "Provide the revision from get_queue and a permutation of consecutive zero-based positions, e.g. [2,0,1]. Other rows are untouched. Never edits a saved playlist.",
                [.queue, .status],
                ["revision": .text(64), "positions": .list(0, 2000)], ["revision", "positions"], writes: true),
            MCPTool(
                "undo_queue_edit", "Undo the latest reversible queue edit at this revision.",
                [.queue, .status], ["revision": .text(64)], ["revision"], writes: true),
            MCPTool("get_liked_tracks", "List liked tracks.", [.library], page),
            MCPTool("get_playlists", "List your playlists and subscriptions.", [.library], page),
            MCPTool(
                "get_playlist_tracks", "Read one playlist in saved order.", [.library], playlist,
                ["playlist_id"]),
            MCPTool(
                "inspect_playlist",
                "Find possible duplicates, alternate versions and covers by title. Read only. Review before changing a playlist.",
                [.library], playlist, ["playlist_id"]),
            MCPTool(
                "recommend_tracks",
                "Personalized daily picks or similar songs for seed_id. Set use_history=true to use local listening as the seed (requires history permission); exclude_liked defaults to true.",
                [.library],
                ["seed_id": .id, "limit": .integer(1, 50), "use_history": .flag, "exclude_liked": .flag]),
            MCPTool(
                "get_listening_report",
                "Local listening totals, daily and hourly patterns, albums and favorites. Last days calendar days including today (default 30), shifted back by offset_days for comparisons.",
                [.history], report),
            MCPTool(
                "get_top_tracks",
                "Most played tracks by count. Same days/offset_days as get_listening_report.", [.history],
                report),
            MCPTool(
                "get_top_artists",
                "Most listened artists by seconds. Same days/offset_days as get_listening_report.", [.history],
                report),
            MCPTool(
                "create_playlist", "Create a new private playlist from verified track IDs." + cloud, [.create],
                ["name": .text(40), "track_ids": .list(1, 100), "preview": .flag], ["name", "track_ids"],
                writes: true),
            MCPTool(
                "add_tracks_to_playlist", "Add songs to an owned, non-liked playlist." + cloud,
                [.library, .edit], change, ["playlist_id", "track_ids"], writes: true),
            MCPTool(
                "remove_tracks_from_playlist",
                "Remove only the specified IDs from an owned, non-liked playlist." + cloud, [.library, .edit],
                change, ["playlist_id", "track_ids"], writes: true),
        ]
    }()
}
#endif
