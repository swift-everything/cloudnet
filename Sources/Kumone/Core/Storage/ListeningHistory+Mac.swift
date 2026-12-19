#if os(macOS)
import Foundation
import SQLite3

/// Count only advancing audio. Seeking, stalls, pauses and restored positions
/// must never charge the skipped interval to the listener.
struct ListeningClock {
    private var sample: (position: Double, uptime: Double)?
    private(set) var seconds: Double = 0

    mutating func step(_ position: Double, uptime: Double) {
        defer { sample = (position, uptime) }
        guard let sample else { return }
        let delta = position - sample.position
        let elapsed = uptime - sample.uptime
        guard elapsed > 0, elapsed < 3, delta > 0, delta <= elapsed + 0.25 else { return }
        seconds += delta
    }

    mutating func interrupt() { sample = nil }
}

struct ListeningEvent: Codable, Sendable {
    let id: UUID
    let scope: String
    let date: Date
    let trackID: Int
    let title: String
    let artist: String
    let artists: [Int]
    let album: String
    let source: String
    let device: String
    var seconds: Double = 0
    var finished = false
    var skipped = false
}

struct ListeningReport: Sendable {
    var seconds: Double = 0
    var plays = 0
    var finished = 0
    var skipped = 0
    var songs: [Int: Int] = [:]
    var names: [Int: String] = [:]
    var artists: [String: Double] = [:]
    var albums: [String: Double] = [:]
    var hours = Array(repeating: 0.0, count: 24)
    var days: [Int: Double] = [:]
    var dailySeconds: [Date: Double] = [:]

    mutating func include(_ event: ListeningEvent, calendar: Calendar, unit: Calendar.Component) {
        seconds += event.seconds
        plays += 1
        finished += event.finished ? 1 : 0
        skipped += event.skipped ? 1 : 0
        hours[calendar.component(.hour, from: event.date)] += event.seconds
        days[calendar.component(unit, from: event.date), default: 0] += event.seconds
        dailySeconds[calendar.startOfDay(for: event.date), default: 0] += event.seconds
        names[event.trackID] = event.title + " · " + event.artist
        songs[event.trackID, default: 0] += 1
        if !event.artist.isEmpty { artists[event.artist, default: 0] += event.seconds }
        if !event.album.isEmpty { albums[event.album, default: 0] += event.seconds }
    }
}

/// The serial queue also orders clear after any in-flight save and permits a
/// synchronous drain at termination. No timer or persistent database connection.
final class ListeningDatabase: @unchecked Sendable {
    static let shared = ListeningDatabase(url: KumonePaths.applicationSupport.appendingPathComponent("Listening.sqlite"))
    private let queue = DispatchQueue(label: "sb.moe.kumone.listening", qos: .utility)
    private let url: URL
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    init(url: URL) { self.url = url }
    private func execute(_ sql: String, body: (OpaquePointer) throws -> Void) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let schema = """
            CREATE TABLE IF NOT EXISTS plays(id TEXT PRIMARY KEY, account TEXT NOT NULL, time REAL NOT NULL, payload BLOB NOT NULL);
            CREATE INDEX IF NOT EXISTS plays_date ON plays(account,time);
            """
        guard sqlite3_open(url.path, &db) == SQLITE_OK,
              sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { throw Failure.storage }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw Failure.storage }
        try body(stmt)
    }
    enum Failure: Error { case storage }
    func save(_ event: ListeningEvent) {
        queue.async { [self] in
            do {
                try execute("INSERT OR REPLACE INTO plays VALUES(?,?,?,?)") { stmt in
                    let data = try JSONEncoder().encode(event)
                    sqlite3_bind_text(stmt, 1, event.id.uuidString, -1, transient)
                    sqlite3_bind_text(stmt, 2, event.scope, -1, transient)
                    sqlite3_bind_double(stmt, 3, event.date.timeIntervalSince1970)
                    let result = data.withUnsafeBytes { sqlite3_bind_blob(stmt, 4, $0.baseAddress, Int32(data.count), transient) }
                    guard result == SQLITE_OK, sqlite3_step(stmt) == SQLITE_DONE else { throw Failure.storage }
                }
            } catch { NSLog("Kumone: unable to save local listening record") }
        }
    }
    func flush() { queue.sync {} }

    func clear(_ scope: String) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    try execute("DELETE FROM plays WHERE account=?") { stmt in
                        sqlite3_bind_text(stmt, 1, scope, -1, transient)
                        guard sqlite3_step(stmt) == SQLITE_DONE else { throw Failure.storage }
                    }
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
    }

    func report(_ scope: String, interval: DateInterval, unit: Calendar.Component) async throws -> ListeningReport {
        try await withCheckedThrowingContinuation { done in
            queue.async { [self] in
                var report = ListeningReport()
                let calendar = Calendar.current
                let decoder = JSONDecoder()
                do {
                    try execute("SELECT payload FROM plays WHERE account=? AND time>=? AND time<?") { stmt in
                        sqlite3_bind_text(stmt, 1, scope, -1, transient)
                        sqlite3_bind_double(stmt, 2, interval.start.timeIntervalSince1970)
                        sqlite3_bind_double(stmt, 3, interval.end.timeIntervalSince1970)
                        while true {
                            let status = sqlite3_step(stmt)
                            if status == SQLITE_DONE { break }
                            guard status == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw Failure.storage }
                            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
                            report.include(try decoder.decode(ListeningEvent.self, from: data), calendar: calendar, unit: unit)
                        }
                    }
                    done.resume(returning: report)
                } catch { done.resume(throwing: error) }
            }
        }
    }
}

@MainActor
final class ListeningHistory {
    static let shared = ListeningHistory()
    static var scope: String { AccountStore.shared.offlineScope ?? "local-guest" }
    private var event: ListeningEvent?
    private var clock = ListeningClock()

    func sample(_ seconds: Double, player: PlayerService) {
        guard SettingsManager.shared.listeningLog, let track = player.currentTrack else { return }
        if event == nil {
            event = ListeningEvent(id: UUID(), scope: Self.scope, date: Date(), trackID: track.id,
                                   title: track.name, artist: track.artistNames, artists: track.artists.map(\.id),
                                   album: track.album.name, source: player.isFMMode ? "fm" : String(describing: player.source),
                                   device: "Mac")
        }
        clock.step(seconds, uptime: ProcessInfo.processInfo.systemUptime)
    }

    func checkpoint() {
        guard var entry = event, clock.seconds >= 1 else { return }
        entry.seconds = clock.seconds
        ListeningDatabase.shared.save(entry)
    }

    func pause() { clock.interrupt(); checkpoint() }

    func markSkip() { event?.skipped = true }

    func finish(completed: Bool = false) {
        let skipped = event?.skipped == true
        event?.finished = completed && !skipped
        checkpoint()
        reset()
    }

    func reset() {
        event = nil
        clock = ListeningClock()
    }
}
#endif
