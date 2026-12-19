import Darwin
// This target deliberately links neither KumoneCore nor the audio/ML runtimes.
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

// read(upToCount:) may wait for the full buffer on a pipe. Relay every
// short read immediately so a client waiting for initialize cannot deadlock.
func forward(from input: Int32, to output: FileHandle) throws {
    var buffer = [UInt8](repeating: 0, count: 16384)
    while true {
        let count = Darwin.read(input, &buffer, buffer.count)
        if count == 0 { return }
        if count < 0 {
            if errno == EINTR { continue }
            throw MCPUnix.failure()
        }
        try output.write(contentsOf: Data(buffer.prefix(count)))
    }
}

guard let key = MCPProfile.connectionKey(
    arguments: Array(CommandLine.arguments.dropFirst()), environment: ProcessInfo.processInfo.environment,
    defaults: { UserDefaults(suiteName: "sb.moe.kumone") }
) else {
    fail("Enable MCP and copy a new prompt from cloudnet → Settings → AI & MCP.")
}
signal(SIGPIPE, SIG_IGN)
do {
    let path = try MCPUnix.endpoint(key)
    let socket = try MCPUnix.open(path: path, listen: false)
    let connection = FileHandle(fileDescriptor: socket, closeOnDealloc: true)
    try connection.write(contentsOf: Data((key + "\n").utf8))
    // Forward both directions independently. stdin EOF cancels pending operations.
    DispatchQueue.global().async {
        try? forward(from: STDIN_FILENO, to: connection)
        shutdown(socket, SHUT_WR)
    }
    try forward(from: socket, to: .standardOutput)
} catch {
    fail("Cannot connect to cloudnet. Open the app, enable MCP and check the client setup.")
}
