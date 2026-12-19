#if os(macOS)
import AppKit

struct MCPPlaylistChange {
    enum Action { case create, add, remove }
    let action: Action
    let name: String
    let playlistID: Int?
    let tracks: [Track]

    static func selected(_ ids: [Int], action: Action, members: Set<Int>) throws -> [Int] {
        var seen = Set<Int>()
        let result = ids.filter { id in
            seen.insert(id).inserted && (action == .remove ? members.contains(id) : !members.contains(id))
        }
        guard !result.isEmpty else { throw MCPError("No matching changes. Check playlist membership.") }
        return result
    }

    @MainActor
    func confirm() async -> Bool {
        guard !Task.isCancelled, let window = NSApp.keyWindow ?? AppDelegate.shared?.mainWindow,
            window.isVisible, window.attachedSheet == nil, window.sheetParent == nil
        else { return false }
        let alert = NSAlert()
        switch action {
        case .create: alert.messageText = String(localized: "允许 AI 新建私人歌单？")
        case .add: alert.messageText = String(localized: "允许 AI 添加歌曲？")
        case .remove: alert.messageText = String(localized: "允许 AI 从歌单移除歌曲？")
        }
        alert.informativeText = "「\(name)」 · \(tracks.count)"
        alert.addButton(withTitle: String(localized: "取消"))
        let acceptButton = alert.addButton(withTitle: String(localized: "确认"))
        if action == .remove { acceptButton.hasDestructiveAction = true }
        alert.accessoryView = MCPTextView.make(
            tracks.enumerated().map { i, song in
                "\(i + 1).  \(song.name) – \(song.artistNames) · \(song.album.name)  (#\(song.id))"
            })
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        let sheet = alert.window
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: window) {
                    continuation.resume(returning: $0 == .alertSecondButtonReturn)
                }
                if Task.isCancelled { window.endSheet(sheet) }
            }
        } onCancel: {
            Task { @MainActor in
                if sheet.sheetParent === window { window.endSheet(sheet) }
            }
        }
    }

    /// Once a playlist has been created, return its ID even on partial failure.
    /// A retry must target that ID and may not silently create another copy.
    @MainActor
    func commit(
        check: () throws -> Void,
        create: (String) async throws -> Int?,
        update: (String, Int, [Int]) async throws -> Void,
        readIDs: (Int) async throws -> Set<Int>
    ) async throws -> MCPObject {
        try check()
        let destination: Int
        if let playlistID {
            destination = playlistID
        } else {
            guard let id = try? await create(name), id > 0 else {
                throw MCPError("Creation not verified. Refresh playlists before retrying.")
            }
            destination = id
        }
        let ids = tracks.map(\.id)
        do {
            try check()
            try await update(action == .remove ? "del" : "add", destination, ids)
            try check()
            let present = try await readIDs(destination)
            let unresolved = ids.filter { present.contains($0) == (action == .remove) }
            return ["playlist_id": destination, "verified": unresolved.isEmpty, "unverified_ids": unresolved]
        } catch {
            throw MCPError(
                "Playlist \(destination) exists. Changes unverified. Read its tracks before retrying. Do not recreate it."
            )
        }
    }
}

extension MCPInvocation {
    func changePlaylist() async throws -> MCPObject {
        let uid = try signedIn()
        guard !server.writing else { throw MCPError("Another playlist request is pending.") }
        server.writing = true
        defer { server.writing = false }

        let action: MCPPlaylistChange.Action
        let title: String
        let destination = arguments["playlist_id"] as? Int
        var members = Set<Int>()
        if let destination {
            action = tool.name == "remove_tracks_from_playlist" ? .remove : .add
            let list = try await MusicAPI.playlistDetail(id: destination).playlist
            guard list.id == destination, list.creator?.userId == uid, list.specialType == 0 else {
                throw MCPError("Only your own ordinary playlists can be edited.")
            }
            title = list.name
            members = Set(try MCPLibrary.members(list))
        } else {
            action = .create
            guard let name = arguments["name"] as? String else { throw MCPError("Missing name.") }
            title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !account.createdPlaylists.contains(where: { $0.name == title }) else {
                throw MCPError("A playlist with this name already exists. Choose a new name.")
            }
        }
        try check()
        let selected = try MCPPlaylistChange.selected(ids, action: action, members: members)
        let tracks = try await resolve(selected)
        let change = MCPPlaylistChange(action: action, name: title, playlistID: destination, tracks: tracks)
        guard arguments["preview"] as? Bool == false else {
            return [
                "preview": true, "name": title, "tracks": tracks.map(Self.song),
                "unchanged_count": ids.count - selected.count,
            ]
        }
        guard await change.confirm() else { throw MCPError("No confirmation in cloudnet. No change made.") }
        // A confirmation sheet may stay open while the same playlist changes elsewhere.
        guard try signedIn() == uid else { throw MCPError("Account changed.") }
        if let destination {
            let fresh = try await MusicAPI.playlistDetail(id: destination).playlist
            guard fresh.id == destination, fresh.creator?.userId == uid, fresh.specialType == 0,
                fresh.name == title, Set(try MCPLibrary.members(fresh)) == members
            else { throw MCPError("Playlist changed. Request a new preview.") }
        }
        let result: MCPObject
        do {
            result = try await change.commit(
                check: {
                    guard try signedIn() == uid else { throw MCPError("Account changed.") }
                }, create: { try await MusicAPI.createPlaylist(name: $0, isPrivate: true) },
                update: { try await MusicAPI.playlistTracks(op: $0, playlistID: $1, trackIDs: $2) },
                readIDs: { Set(try MCPLibrary.members(try await MusicAPI.playlistDetail(id: $0).playlist)) })
        } catch {
            if account.authenticatedAccountID == uid { await account.refreshLibrary() }
            throw error
        }
        if account.authenticatedAccountID == uid { await account.refreshLibrary() }
        return result
    }
}

@MainActor
enum MCPTextView {
    static func make(_ lines: [String]) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 190))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: scroll.contentView.bounds)
        text.isEditable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 4, height: 6)
        text.font = NSFont.systemFont(ofSize: 12)
        text.string = lines.map { $0.components(separatedBy: .controlCharacters).joined(separator: " ") }
            .joined(separator: "\n")
        scroll.documentView = text
        return scroll
    }
}
#endif
