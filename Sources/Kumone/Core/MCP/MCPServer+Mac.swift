#if os(macOS)
import Foundation
import Darwin
import Combine

@MainActor
final class MCPServer {
    static let shared = MCPServer()
    private let defaults: UserDefaults
    private var listener: DispatchSourceRead?
    private var sessions: [UUID: MCPChannel] = [:]
    private var path: String?
    private var key: String { defaults.string(forKey: "mcp.key") ?? "" }
    private(set) var error: String?
    var enabled: Bool { listener != nil }
    var clientNames: [String] { sessions.values.compactMap { $0.session?.name }.sorted() }
    private(set) var log: [String] = []
    let changed = PassthroughSubject<Void, Never>()
    var writing = false

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func restore() {
        if defaults.bool(forKey: "mcp.enabled") { setEnabled(true) }
    }

    func allows(_ permission: MCPGrant) -> Bool {
        let id = "mcp.access." + permission.rawValue
        return defaults.object(forKey: id) == nil ? permission.initiallyAllowed : defaults.bool(forKey: id)
    }

    func set(_ grant: MCPGrant, allowed: Bool) {
        defaults.set(allowed, forKey: "mcp.access." + grant.rawValue)
        for client in Array(sessions.values) { client.session?.permissionsChanged() }
        changed.send()
    }

    func setEnabled(_ turnOn: Bool) {
        stop()
        error = nil
        if turnOn {
            if UUID(uuidString: key) == nil { replaceKey() }
            do {
                let location = try MCPUnix.endpoint(key)
                let fd = try MCPUnix.open(path: location, listen: true)
                let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
                source.setCancelHandler { close(fd) }
                source.setEventHandler { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.listener?.handle == UInt(fd) else { return }
                        let client = accept(fd, nil, nil)
                        guard client >= 0 else { return }
                        guard self.sessions.count < 8, MCPUnix.sameUser(client),
                            let channel = MCPChannel(fd: client, server: self)
                        else {
                            close(client)
                            return
                        }
                        self.sessions[channel.id] = channel
                    }
                }
                listener = source
                path = location
                source.resume()
            } catch { self.error = error.localizedDescription }
        }
        defaults.set(enabled, forKey: "mcp.enabled")
        changed.send()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        if let path { unlink(path) }
        path = nil
        disconnectAll()
    }

    func disconnectAll() {
        for channel in Array(sessions.values) { channel.finish() }
    }

    private func replaceKey() {
        defaults.removeObject(forKey: MCPProfile.identifierKey)
        defaults.set(UUID().uuidString, forKey: "mcp.key")
    }

    func rotate() {
        replaceKey()
        setEnabled(enabled)
    }

    func setupPrompt() throws -> String {
        guard enabled, let folder = Bundle.main.executableURL?.deletingLastPathComponent() else {
            throw MCPError("MCP disabled")
        }
        let id: String
        if let existing = defaults.string(forKey: MCPProfile.identifierKey), UUID(uuidString: existing) != nil {
            id = existing
        } else {
            id = UUID().uuidString
            defaults.set(id, forKey: MCPProfile.identifierKey)
        }
        return try Self.setupPrompt(command: folder.appendingPathComponent("cloudnet-mcp").path, profile: id)
    }

    static func setupPrompt(command: String, profile: String) throws -> String {
        // Supply connection parameters as data, independent of the client's config syntax.
        let parameters: MCPObject = [
            "name": "cloudnet", "transport": "stdio", "command": command, "args": ["--profile", profile],
        ]
        let data = try JSONSerialization.data(withJSONObject: parameters, options: [.sortedKeys, .withoutEscapingSlashes])
        return [
            String(localized: "请在这台 Mac 上为当前 AI 客户端配置 cloudnet 的本地 MCP 服务。以下是连接参数，请按客户端支持的格式使用。"),
            String(decoding: data, as: UTF8.self),
            String(localized: "仅新增或更新用户级 cloudnet 条目，保留其他配置。按原样传入 command 和 args，无需读取或填写密钥。"),
            String(localized: "重新连接后用 tools/list 检查可用工具。若有 get_playback_state，调用它验证连接。保持播放、队列、歌单和权限不变。"),
            String(localized: "如果无法直接配置，请给出适用于当前客户端的手动步骤。若不支持本地 stdio，请说明限制。"),
        ].joined(separator: "\n")
    }

    fileprivate func authenticate(_ input: Data) -> Bool { enabled && input == Data(key.utf8) }
    fileprivate func remove(_ id: UUID) {
        sessions[id] = nil
        changed.send()
    }

    func record(_ tool: String, success: Bool) {
        // No arguments, search strings, music metadata or account IDs.
        let time = Date().formatted(date: .omitted, time: .standard)
        log.insert("\(time)   \(success ? "✓" : "×")   \(tool)", at: 0)
        if log.count > 50 { log.removeLast() }
        changed.send()
    }
}

/// Nonblocking, bounded socket I/O. When idle only the read source is armed.
@MainActor
private final class MCPChannel {
    let id = UUID()
    private weak var server: MCPServer?
    private let fd: Int32
    private let reader: DispatchSourceRead
    private var writer: DispatchSourceWrite?
    private var input = Data()
    private var output = Data()
    private(set) var session: MCPSession?
    private var closed = false

    init?(fd: Int32, server: MCPServer) {
        var yes: Int32 = 1
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1, fcntl(fd, F_SETFD, FD_CLOEXEC) != -1,
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0
        else { return nil }
        self.fd = fd
        self.server = server
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        reader.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.receive() } }
        reader.setCancelHandler { close(fd) }
        reader.resume()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.session == nil { self?.finish() }
        }
    }

    private func receive() {
        guard !closed, let server else { return }
        var bytes = [UInt8](repeating: 0, count: 16384)
        let count = recv(fd, &bytes, bytes.count, 0)
        if count < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard count > 0 else {
            finish()
            return
        }
        input.append(contentsOf: bytes.prefix(count))
        var frames = 0
        while !closed, let index = input.firstIndex(of: 10) {
            frames += 1
            guard frames <= 128 else {
                finish()
                return
            }
            var line = Data(input[..<index])
            input.removeSubrange(...index)
            if line.last == 13 { line.removeLast() }
            if let session {
                if !line.isEmpty { session.receive(line) }
            } else {
                guard server.authenticate(line) else {
                    finish()
                    return
                }
                session = MCPSession(server: server) { [weak self] in self?.send($0) }
            }
        }
        if input.count > (session == nil ? 64 : 262144) { finish() }
    }

    private func send(_ data: Data) {
        guard !closed, output.count + data.count < 2_097_152 else {
            finish()
            return
        }
        output.append(data)
        output.append(10)
        if writer == nil { drain() }
    }

    private func drain() {
        guard !closed, !output.isEmpty else { return }
        let count = output.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
        if count > 0 {
            output.removeFirst(count)
        } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
            finish()
            return
        }
        if output.isEmpty {
            writer?.cancel()
            writer = nil
        } else if writer == nil {
            let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.drain() } }
            writer = source
            source.resume()
        }
    }

    func finish() {
        guard !closed else { return }
        closed = true
        session?.cancelAll()
        session = nil
        writer?.cancel()
        reader.cancel()
        server?.remove(id)
    }
}
#endif
