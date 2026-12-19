#if os(macOS)
import Foundation
import CryptoKit
import Darwin

/// The prompt points to a local profile. Only the relay needs the socket key.
enum MCPProfile {
    static let identifierKey = "mcp.promptProfile"

    static func connectionKey(arguments: [String], environment: [String: String],
                              defaults: () -> UserDefaults?) -> String? {
        let key: String?
        if arguments.isEmpty {
            // Existing clients configured before Copy Prompt.
            key = environment["KUMONE_MCP_KEY"]
        } else {
            guard arguments.count == 2, arguments[0] == "--profile",
                  UUID(uuidString: arguments[1]) != nil, let store = defaults(),
                  store.bool(forKey: "mcp.enabled"),
                  store.string(forKey: identifierKey) == arguments[1] else { return nil }
            key = store.string(forKey: "mcp.key")
        }
        guard let key, UUID(uuidString: key) != nil else { return nil }
        return key
    }
}

/// Shared by the app and the lightweight stdio helper. No TCP listener or daemon.
enum MCPUnix {
    static func endpoint(_ key: String) throws -> String {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sb.moe.kumone.mcp", isDirectory: true).path
        if mkdir(dir, 0o700) != 0 && errno != EEXIST { throw failure() }
        var info = stat()
        guard lstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR,
            info.st_mode & 0o077 == 0
        else { throw POSIXError(.EACCES) }
        let suffix = SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return dir + "/" + suffix
    }

    static func open(path: String, listen: Bool) throws -> Int32 {
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [UInt8(0)]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw POSIXError(.ENAMETOOLONG)
        }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw failure() }
        do {
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) != -1 else { throw failure() }
            try withUnsafePointer(to: &address) { pointer in
                try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
                    let size = socklen_t(MemoryLayout<sockaddr_un>.size)
                    if listen {
                        // Only reclaim a dead socket, never displace another running copy.
                        var info = stat()
                        if lstat(path, &info) == 0 {
                            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid(),
                                let code = probe(path), code == .ECONNREFUSED
                            else { throw POSIXError(.EADDRINUSE) }
                            guard unlink(path) == 0 else { throw failure() }
                        }
                        guard bind(fd, ptr, size) == 0, Darwin.listen(fd, 8) == 0,
                            fcntl(fd, F_SETFL, O_NONBLOCK) != -1
                        else { throw failure() }
                    } else {
                        guard connect(fd, ptr, size) == 0, sameUser(fd) else { throw failure() }
                    }
                }
            }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private static func probe(_ path: String) -> POSIXErrorCode? {
        do {
            close(try open(path: path, listen: false))
            return nil
        } catch let error as POSIXError { return error.code } catch { return nil }
    }

    static func sameUser(_ fd: Int32) -> Bool {
        var user: uid_t = 0
        var group: gid_t = 0
        return getpeereid(fd, &user, &group) == 0 && user == geteuid()
    }

    static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
#endif
