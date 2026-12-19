#if os(macOS)
import AppKit
import Testing
@testable import KumoneCore

@MainActor @Suite(.serialized)
struct MCPTests {
    private func track(_ id: Int, _ name: String, artist: String = "A") -> Track {
        Track(
            id: id, name: name, artists: [.init(id: 2, name: artist)],
            album: .init(id: 3, name: "Album", picUrl: nil), durationMS: 100000)
    }

    @Test func registryHasUniqueNamesNoMixingAndStrictSchemas() throws {
        let tools = MCPTool.all
        #expect(Set(tools.map(\.name)).count == 27)
        for tool in tools {
            #expect(!tool.name.contains("mix"))
            #expect(!tool.grants.isEmpty)
            #expect(tool.required.allSatisfy { tool.fields[$0] != nil })
            #expect(JSONSerialization.isValidJSONObject(tool.descriptor))
            #expect(throws: MCPError.self) { try tool.validate(["arbitrary": "x"]) }
        }
        let volume = try #require(tools.first { $0.name == "set_volume" })
        for bad in [true, -1, 1.2, "0.9", NSNull()] as [Any] {
            #expect(throws: MCPError.self) { try volume.validate(["volume": bad]) }
        }
        try volume.validate(["volume": 1])
        let add = try #require(tools.first { $0.name == "add_to_queue" })
        for bad in [[], [false], [0], [0.5], Array(repeating: 1, count: 101)] as [Any] {
            #expect(throws: MCPError.self) { try add.validate(["track_ids": bad]) }
        }
        try add.validate(["track_ids": [1, 2, 3]])
        #expect(!MCPField.flag.accepts(1))
        #expect(!MCPField.text(16).accepts("  "))
    }

    @Test func defaultGrantsDoNotIncludeHistoryOrWrites() {
        #expect(!MCPGrant.history.initiallyAllowed)
        #expect(!MCPGrant.create.initiallyAllowed)
        #expect(!MCPGrant.edit.initiallyAllowed)
        #expect(MCPGrant.search.initiallyAllowed)
    }

    @Test func protocolNegotiationAndToolFiltering() throws {
        let suite = "mcptest.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = MCPServer(defaults: defaults)
        #expect(!server.enabled)
        var replies: [MCPObject] = []
        let client = MCPSession(server: server) { raw in
            if let object = try? JSONSerialization.jsonObject(with: raw) as? MCPObject { replies.append(object) }
        }
        func request(_ method: String, _ params: MCPObject = [:]) throws -> MCPObject {
            let message: MCPObject = ["jsonrpc": "2.0", "method": method, "params": params, "id": "call"]
            client.receive(try JSONSerialization.data(withJSONObject: message))
            return try #require(replies.last)
        }
        let early = try request("tools/list")
        #expect(early["error"] != nil)
        let initReply = try request(
            "initialize",
            [
                "clientInfo": ["name": "test", "version": "1"], "capabilities": MCPObject(),
                "protocolVersion": "2025-06-18",
            ])
        #expect((initReply["result"] as? MCPObject)?["protocolVersion"] as? String == "2025-06-18")
        let info = try #require((initReply["result"] as? MCPObject)?["serverInfo"] as? MCPObject)
        #expect(info["name"] as? String == "cloudnet")
        client.receive(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
        func names() throws -> [String] {
            let reply = try request("tools/list")
            let tools = try #require((reply["result"] as? MCPObject)?["tools"] as? [MCPObject])
            return tools.compactMap { $0["name"] as? String }
        }
        let initial = try names()
        #expect(initial.count == 21 && !initial.contains("create_playlist") && !initial.contains("get_top_tracks"))
        server.set(.history, allowed: true)
        client.permissionsChanged()
        #expect(replies.last?["method"] as? String == "notifications/tools/list_changed")
        #expect(try names().contains("get_top_tracks"))
        server.set(.status, allowed: false)
        #expect(try !names().contains("reorder_queue"))
        let discovery = try request(
            "server/discover",
            [
                "_meta": [
                    "io.modelcontextprotocol/protocolVersion": "2026-07-28",
                    "io.modelcontextprotocol/clientInfo": ["name": "modern"],
                    "io.modelcontextprotocol/clientCapabilities": MCPObject(),
                ] as MCPObject
            ])
        #expect((discovery["result"] as? MCPObject)?["resultType"] as? String == "complete")
        #expect((discovery["result"] as? MCPObject)?["ttlMs"] as? Int == 0)
        #expect((discovery["result"] as? MCPObject)?["cacheScope"] as? String == "private")
        let unsupported = try request(
            "server/discover", ["_meta": ["io.modelcontextprotocol/protocolVersion": "future"]])
        #expect((unsupported["error"] as? MCPObject)?["code"] as? Int == -32022)
        client.receive(Data("{".utf8))
        #expect((replies.last?["error"] as? MCPObject)?["code"] as? Int == -32700)
    }

    @Test func promptIsClientNeutralAndRotationRevokesItsProfile() throws {
        let suite = "mcptest.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let server = MCPServer(defaults: defaults)
        defer {
            server.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        server.setEnabled(true)
        let key = try #require(defaults.string(forKey: "mcp.key"))
        let path = try MCPUnix.endpoint(key)
        #expect(server.enabled && FileManager.default.fileExists(atPath: path))
        #expect(throws: POSIXError.self) { _ = try MCPUnix.open(path: path, listen: true) }
        let prompt = try server.setupPrompt()
        #expect(try server.setupPrompt() == prompt)
        #expect(!prompt.contains(key) && !prompt.contains("KUMONE_MCP_KEY"))
        #expect(!prompt.contains("Codex") && !prompt.contains("mcpServers") && !prompt.contains("mcp_servers"))
        #expect(prompt.contains("tools/list") && prompt.contains("get_playback_state"))
        let data = try #require(prompt.split(separator: "\n").first(where: { $0.hasPrefix("{") }))
        let params = try #require(try JSONSerialization.jsonObject(with: Data(data.utf8)) as? MCPObject)
        #expect(params["name"] as? String == "cloudnet")
        #expect(params["transport"] as? String == "stdio")
        #expect((params["command"] as? String)?.hasSuffix("/cloudnet-mcp") == true)
        let args = try #require(params["args"] as? [String])
        let profile = try #require(defaults.string(forKey: MCPProfile.identifierKey))
        #expect(args == ["--profile", profile])
        let legacy = ["KUMONE_MCP_KEY": key]
        func resolve(_ args: [String]) -> String? {
            MCPProfile.connectionKey(arguments: args, environment: legacy, defaults: { defaults })
        }
        #expect(resolve([]) == key)
        #expect(MCPProfile.connectionKey(arguments: args, environment: [:], defaults: { defaults }) == key)
        #expect(resolve(["--profile"]) == nil)
        #expect(resolve(["--profile", UUID().uuidString]) == nil)
        #expect(resolve(["--profile", key]) == nil)
        #expect(resolve(args + ["extra"]) == nil)
        server.setEnabled(false)
        #expect(resolve(args) == nil)
        #expect(throws: MCPError.self) { _ = try server.setupPrompt() }
        server.setEnabled(true)
        #expect(resolve(args) == key)
        server.rotate()
        #expect(server.enabled && !FileManager.default.fileExists(atPath: path))
        #expect(resolve(args) == nil)
        #expect(try !server.setupPrompt().contains(profile))
        #expect(resolve(args) == nil)
    }

    @Test func promptPreservesTheCommandAsOneArgument() throws {
        let path = "/Applications/播放器 \"One\"\\ Test.app/Contents/MacOS/cloudnet-mcp"
        let prompt = try MCPServer.setupPrompt(command: path, profile: UUID().uuidString)
        let json = try #require(prompt.split(separator: "\n").first(where: { $0.hasPrefix("{") }))
        let args = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? MCPObject)
        #expect(args["command"] as? String == path)
    }

    @Test func queueRangesKeepOccurrencesAndRejectDestructiveEdits() throws {
        #expect(try MCPQueue.order([3, 1, 2], count: 5) == [0, 3, 1, 2, 4])
        for positions in [[0, 0], [-1, 0], [1, 3], [5], []] {
            #expect(throws: MCPError.self) { _ = try MCPQueue.order(positions, count: 5) }
        }
        let tracks = [track(1, "A"), track(2, "B"), track(1, "A")]
        let old = MCPQueue.revision(current: 3, index: 0, mode: "listed", tracks: tracks)
        #expect(old != MCPQueue.revision(current: 3, index: 1, mode: "listed", tracks: tracks))
        #expect(old != MCPQueue.revision(current: 3, index: 0, mode: "listed", tracks: Array(tracks.dropLast())))
        #expect(old != MCPQueue.revision(current: 3, index: 0, mode: "shuffled", tracks: tracks))
    }

    @Test func crossMonthReportAndComparisonWindows() throws {
        let cal = Calendar.current
        let now = try #require(cal.date(from: DateComponents(year: 2026, month: 4, day: 5, hour: 14)))
        let range = MCPReport.range(days: 60, offset: 0, now: now)
        let previous = MCPReport.range(days: 60, offset: 60, now: now)
        #expect(previous.end == range.start)
        var report = ListeningReport()
        for month in [3, 4] {
            let day = try #require(cal.date(from: DateComponents(year: 2026, month: month, day: 1, hour: 9)))
            let event = ListeningEvent(
                id: UUID(), scope: "private", date: day, trackID: 42, title: "Title", artist: "A", artists: [2],
                album: "B", source: "fm", device: "Mac", seconds: 25)
            report.include(event, calendar: cal, unit: .day)
        }
        let result = MCPReport.render(report, interval: range, tool: "get_listening_report", limit: 5)
        #expect((result["seconds_by_date"] as? [String: Int])?.count == 2)
        #expect((result["seconds_by_hour"] as? [Int])?[9] == 50)
        #expect((result["plays"] as? Int) == 2)
        #expect(!String(describing: result).contains("private"))
    }

    @Test func playlistCandidatesAndReconstruction() throws {
        let songs = [track(1, "你好"), track(2, "你 好（Live）"), track(3, "你好", artist: "B"), track(4, "你好（下）")]
        #expect(MCPLibrary.groups(songs).map { $0.map(\.id) } == [[1, 2, 3]])
        #expect(try MCPLibrary.ordered([2, 1, 2], from: songs).map(\.id) == [2, 1, 2])
        #expect(throws: MCPError.self) { _ = try MCPLibrary.ordered([7], from: songs) }
        #expect(try MCPPlaylistChange.selected([1, 1, 2, 3], action: .add, members: [1]) == [2, 3])
        #expect(try MCPPlaylistChange.selected([1, 3, 1], action: .remove, members: [1, 2]) == [1])
        #expect(throws: MCPError.self) { _ = try MCPPlaylistChange.selected([1], action: .remove, members: [2]) }
    }

    @Test func cloudWriteReadbackAndRevocation() async throws {
        let change = MCPPlaylistChange(
            action: .create, name: "Demo", playlistID: nil, tracks: [track(3, "A"), track(5, "B")])
        var edits = 0
        let result = try await change.commit(
            check: {}, create: { _ in 123 },
            update: { op, id, tracks in
                #expect(op == "add" && id == 123 && tracks == [3, 5])
                edits += 1
            }, readIDs: { _ in [3] })
        #expect(result["verified"] as? Bool == false)
        #expect(result["unverified_ids"] as? [Int] == [5])
        var authorized = true
        do {
            _ = try await change.commit(
                check: {
                    if !authorized { throw CancellationError() }
                },
                create: { _ in
                    authorized = false
                    return 456
                }, update: { _, _, _ in edits += 1 }, readIDs: { _ in [] })
            Issue.record("Revocation should stop before track insertion")
        } catch let error as MCPError { #expect(error.message.contains("456")) }
        #expect(edits == 1)
    }

    @Test func searchCategoriesPreservePaginationAndReturnOnlyMetadata() async throws {
        let stub = APIStub { _ in
            (
                200,
                #"{"code":200,"result":{"songs":[{"id":2,"name":"Song","al":{"id":4,"name":"Album"},"dt":178000}],"artists":[{"id":3,"name":"Artist"}],"albums":[{"id":4,"name":"Album"}],"playlists":[{"id":5,"name":"List","creator":{"userId":777}}]}}"#
            )
        }
        let client = stub.client()
        let server = MCPServer()
        for (category, id) in [("tracks", 2), ("artists", 3), ("albums", 4), ("playlists", 5)] {
            let tool = try #require(MCPTool.all.first { $0.name == "search_" + category })
            let args: MCPObject = ["query": "fixture", "offset": 20, "limit": 10]
            let invocation = MCPInvocation(server: server, tool: tool, arguments: args)
            let response = try await invocation.search(using: client)
            let rows = try #require(response[category] as? [MCPObject])
            #expect(rows.first?["id"] as? Int == id)
            #expect(rows.first?["creator"] == nil)
            #expect(stub.requests.last?.payload["offset"] as? Int == 20)
        }
    }

    @Test func cloudFailureDoesNotCreateTwiceOrHidePartialSuccess() async throws {
        var creations = 0
        let change = MCPPlaylistChange(action: .create, name: "Test", playlistID: nil, tracks: [track(1, "One")])
        do {
            _ = try await change.commit(
                check: {},
                create: { _ in
                    creations += 1
                    return 1234
                },
                update: { _, _, _ in throw URLError(.timedOut) }, readIDs: { _ in [] })
            Issue.record("A failed add must report the newly created playlist")
        } catch let error as MCPError { #expect(error.message.contains("1234")) }
        #expect(creations == 1)
        let removal = MCPPlaylistChange(action: .remove, name: "Test", playlistID: 1234, tracks: [track(1, "One")])
        let result = try await removal.commit(
            check: {},
            create: { _ in
                creations += 1
                return 2345
            },
            update: { op, _, _ in #expect(op == "del") }, readIDs: { _ in [2] })
        #expect(result["verified"] as? Bool == true)
        #expect(creations == 1)
    }

    @Test func settingsExposePermissionsAtMinimumWindowWidth() {
        _ = NSApplication.shared
        let page = SettingsViewController()
        page.category = 5
        let view = page.view
        view.frame = NSRect(x: 0, y: 0, width: 505, height: 410)
        view.layoutSubtreeIfNeeded()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { all($0) } }
        let controls = all(view).compactMap { $0 as? FormSwitch }
        #expect(controls.count == 1 + MCPGrant.allCases.count)
        #expect(controls.allSatisfy { $0.frame.width > 0 && $0.frame.height > 0 })
        let buttons = all(view).compactMap { $0 as? FormButton }
        #expect(buttons.count == 2)
        let prompt = buttons.filter { $0.title == String(localized: "复制 Prompt") }
        #expect(prompt.count == 1)
        #expect(prompt.first?.isEnabled == MCPServer.shared.enabled)
        #expect(!all(view).compactMap { ($0 as? NSTextField)?.stringValue }.contains { $0.contains("TOML") || $0.contains("JSON") })
    }
}
#endif
