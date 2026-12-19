#if os(macOS)
import Foundation
import Testing
@testable import KumoneCore

@Suite(.serialized)
@MainActor
struct ListeningAndQueueEditingTests {
    @Test func countsAudioAndExcludesSeeksAndPauses() {
        var clock = ListeningClock()
        clock.step(20, uptime: 0)
        clock.step(21, uptime: 1)
        clock.step(110, uptime: 1.2)
        clock.step(30, uptime: 2)
        clock.step(30, uptime: 3)
        clock.step(31, uptime: 4)
        clock.interrupt()
        clock.step(32, uptime: 5)
        clock.step(33, uptime: 24)
        #expect(clock.seconds == 2)
    }

    @Test func accountScopedReportsReplaceCheckpointsAndClearSeparately() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = ListeningDatabase(url: root.appendingPathComponent("temp.sqlite"))
        let now = Date()
        let interval = DateInterval(start: now, duration: 60)
        func play(_ scope: String, date: Date) -> ListeningEvent {
            ListeningEvent(id: UUID(), scope: scope, date: date, trackID: 1, title: "Song",
                           artist: "Artist", artists: [2], album: "Album", source: "fm", device: "Mac", seconds: 3)
        }
        var first = play("A", date: now)
        db.save(first)
        first.seconds = 41
        first.finished = true
        db.save(first)
        db.save(play("A", date: interval.end))
        db.save(play("B", date: now))
        let report = try await db.report("A", interval: interval, unit: .day)
        #expect(report.plays == 1 && report.finished == 1 && report.seconds == 41)
        #expect(report.songs == [1: 1] && report.artists == ["Artist": 41] && report.albums == ["Album": 41])
        #expect(report.days[Calendar.current.component(.day, from: now)] == 41)
        #expect(report.hours[Calendar.current.component(.hour, from: now)] == 41)
        try await db.clear("A")
        let cleared = try await db.report("A", interval: interval, unit: .day)
        let other = try await db.report("B", interval: interval, unit: .day)
        #expect(cleared.plays == 0 && other.plays == 1)
    }

    @Test func moveUsesOriginalOffsetsAndKeepsRelativeOrder() {
        let selected = IndexSet([1, 3])
        #expect(QueueEditing.move(count: 5, offsets: selected, to: 5) == [0, 2, 4, 1, 3])
        #expect(QueueEditing.move(count: 5, offsets: selected, to: 0) == [1, 3, 0, 2, 4])
        #expect(QueueEditing.move(count: 3, offsets: selected, to: 0) == [0, 1, 2])
    }

    @Test func hoverExcludesInstrumentalsAndGaps() {
        var lyrics = ParsedLyrics(lines: [LyricLine(id: 0, time: 1, end: 5, text: "  hello ")])
        #expect(SeekPreview.line(at: 0, in: lyrics).isEmpty)
        #expect(SeekPreview.line(at: 3, in: lyrics) == "hello")
        #expect(SeekPreview.line(at: 6, in: lyrics).isEmpty)
        lyrics.isInstrumental = true
        #expect(SeekPreview.line(at: 3, in: lyrics).isEmpty)
    }

    @Test func progressiveSearchAndDeduplication() async throws {
        TestUpstream.configure()
        let stub = APIStub { request in
            if (request.payload["offset"] as? Int) == 2 {
                return (200, #"{"code":200,"result":{"songCount":4,"songs":[{"id":2,"name":"Match"},{"id":3,"name":"Three"}]}}"#)
            }
            return (200, #"{"code":200,"result":{"songCount":4,"songs":[{"id":1,"name":"First"},{"id":2,"name":"Match"}]}}"#)
        }
        let model = SearchViewModel(query: "match", client: stub.client())
        await model.load(tab: .songs)
        #expect(model.bestSong?.id == 2)
        await model.loadNextPage(.songs)
        await model.loadNextPage(.songs)
        #expect(model.songs.map(\.id) == [1, 2, 3])
        #expect(stub.requests.count == 2)
        await model.load(tab: .all)
        #expect(model.songs.map(\.id) == [1, 2, 3])
        let tracks = model.songs + model.songs
        #expect(QueueEditing.unique(tracks, current: 2) == [0, 2])
        model.setQuery("new")
        #expect(model.songs.isEmpty && model.bestSong == nil)
    }
}
#endif
