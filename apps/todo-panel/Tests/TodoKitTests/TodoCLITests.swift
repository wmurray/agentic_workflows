import XCTest
@testable import TodoKit

final class TodoCLITests: XCTestCase {
    var fixture: Fixture!

    override func setUpWithError() throws { fixture = try Fixture() }
    override func tearDown() { fixture.remove() }

    var cli: TodoCLI { TodoCLI(script: Fixture.script, environment: fixture.environment) }

    func testShowReadsTheList() async throws {
        try fixture.writeDay()
        let view = try await cli.show()
        XCTAssertEqual(view.date, "2026-12-07")
        XCTAssertEqual("\(view.done) of \(view.total)", "0 of 5")
        XCTAssertEqual(view.sections.map(\.name).first, "Priorities")
    }

    func testMeetingsArriveWithNoTicksInTimeOrder() async throws {
        try fixture.todo("write", input: "## Meetings\n- 2:00 PM Planning (~1h)\n- 9:30 AM Standup (~15m)\n")
        let view = try await cli.show()
        let meetings = try XCTUnwrap(view.sections.first { $0.name == "Meetings" })
        XCTAssertFalse(meetings.ticks)
        XCTAssertEqual(meetings.items.map { "\($0.time ?? "-")-\($0.ends ?? "-")" }, ["09:30-09:45", "14:00-15:00"])
        XCTAssertEqual(view.total, 0)
    }

    func testAMeetingIsAttendedUntilMarkedMissed() async throws {
        try fixture.todo("write", input: "## Priorities\n- Ship it (~1h)\n## Meetings\n- 9:30 AM Standup (~15m)\n")
        let status = { try await self.cli.show().sections.first { $0.name == "Meetings" }?.items.first?.status }
        let before = try await status()
        XCTAssertEqual(before, "attended")
        try await cli.meeting("9-30-am-standup", missed: true)
        let missed = try await status()
        XCTAssertEqual(missed, "missed")
        try await cli.meeting("9-30-am-standup", missed: false)
        let cleared = try await status()
        XCTAssertEqual(cleared, "attended")
        do {
            try await cli.meeting("ship-it", missed: true)
            XCTFail("a mark on an item that isn't a meeting went through")
        } catch let error as TodoError {
            XCTAssertEqual(error.message, #"no meeting "ship-it" on the list"#)
        }
    }

    func testTickWritesThroughTodoPy() async throws {
        try fixture.writeDay()
        try await cli.tick("pr-12")
        let after1 = try await cli.show()
        XCTAssertEqual(after1.done, 1)
        try await cli.tick("pr-12", undo: true)
        let after0 = try await cli.show()
        XCTAssertEqual(after0.done, 0)
    }

    func testARefusalIsTodoPysLine() async throws {
        try fixture.writeDay()
        do {
            try await cli.tick("nope")
            XCTFail("tick on an unknown id went through")
        } catch let error as TodoError {
            XCTAssertEqual(error.message, #"no item "nope" on the list"#)
        }
    }

    func testChooseRecordsAClickWithItsDateOrReason() async throws {
        try fixture.writeDay()
        try fixture.todo("propose", input: #"""
            [{"id":"pr-12","move":"tomorrow"},{"id":"notes","move":"week"},
             {"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]
            """#)
        try await cli.choose("pr-12", move: "warm", next: "2026-12-16")
        try await cli.choose("notes", move: "ice", reason: "blocked on the vendor")
        try await cli.choose("thread", move: "tomorrow")
        let chosen = try await cli.show().proposals.map { $0.choice?.label }
        XCTAssertEqual(chosen, ["Warm (next Wed 12-16)", "Ice: blocked on the vendor", "Tomorrow (Tue 12-08)", nil])
    }

    func testAMoveApplyCouldNotFileSaysWhy() async throws {
        try fixture.writeDay()
        let state = fixture.folder.appendingPathComponent("today.state.json")
        try #"""
            {"date": "2026-12-07", "ticks": {}, "proposals": [{"id": "x", "text": "Check `<b>` here",
             "move": "tomorrow", "date": "2026-12-08", "by": null, "reason": null, "proposed_on": "2026-12-07",
             "choice": null, "skipped": "its line has text Obsidian would read as HTML"}]}
            """#.write(to: state, atomically: true, encoding: .utf8)
        let skipped = try await cli.show().proposals.map(\.skipped)
        XCTAssertEqual(skipped, ["its line has text Obsidian would read as HTML"])
    }

    func testAHungTodoPyIsStoppedAfterTheTimeout() async throws {
        let slow = fixture.folder.appendingPathComponent("slow.py")
        try "import time; time.sleep(30)\n".write(to: slow, atomically: true, encoding: .utf8)
        let start = Date()
        do {
            _ = try await TodoCLI(script: slow.path, environment: fixture.environment, timeout: 0.5).show()
            XCTFail("a hung todo.py answered")
        } catch let error as TodoError {
            XCTAssertEqual(error.message, "todo.py did not answer within 0.5s")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}
