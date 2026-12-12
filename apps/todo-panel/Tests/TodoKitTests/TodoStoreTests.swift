import XCTest
@testable import TodoKit

@MainActor
final class TodoStoreTests: XCTestCase {
    var fixture: Fixture!
    var store: TodoStore!

    override func setUp() async throws {
        fixture = try Fixture()
        store = TodoStore(cli: TodoCLI(script: Fixture.script, environment: fixture.environment))
    }
    override func tearDown() async throws { fixture.remove() }

    func testARefreshLoadsTheList() async throws {
        try fixture.writeDay()
        await store.refresh()
        XCTAssertEqual(store.view?.badge, "5 left")
        XCTAssertNil(store.refreshError)
    }

    func testAnUnreadableListKeepsTheLastOneAndClearsOnTheNextGoodRefresh() async throws {
        try fixture.writeDay()
        await store.refresh()
        let today = fixture.folder.appendingPathComponent("today.md")
        let good = try String(contentsOf: today, encoding: .utf8)
        try "<!-- todo v1 date:2026-12-07 -->\n## Someday\n- Read the docs (~5m)\n".write(to: today, atomically: true, encoding: .utf8)
        await store.refresh()
        XCTAssertEqual(store.refreshError, #"unknown section "Someday""#)
        XCTAssertEqual(store.view?.badge, "5 left")
        try good.write(to: today, atomically: true, encoding: .utf8)
        await store.refresh()
        XCTAssertNil(store.refreshError)
    }

    func testATickTogglesThroughTodoPy() async throws {
        try fixture.writeDay()
        await store.refresh()
        let item = try XCTUnwrap(store.view?.sections.flatMap(\.items).first { $0.id == "pr-12" })
        await store.toggle(item)
        XCTAssertEqual(store.view?.done, 1)
        await store.toggle(try XCTUnwrap(store.view?.sections.flatMap(\.items).first { $0.id == "pr-12" }))
        XCTAssertEqual(store.view?.done, 0)
    }

    func testAClickOnATickTheRunMadeConfirmsItAsYours() async throws {
        try fixture.writeDay()
        try fixture.todo("tick", "pr-12", env: ["TODO_RUN": "eod"])
        await store.refresh()
        let item = try XCTUnwrap(store.view?.sections.flatMap(\.items).first { $0.id == "pr-12" })
        XCTAssertTrue(item.byRun)
        XCTAssertEqual(store.view.map { "\($0.done) \($0.confirmed) \($0.badge)" }, "1 0 5 left")
        await store.toggle(item)
        let after = try XCTUnwrap(store.view?.sections.flatMap(\.items).first { $0.id == "pr-12" })
        XCTAssertEqual(after.ticked, "hand")
        XCTAssertFalse(after.byRun)
        XCTAssertEqual(store.view.map { "\($0.done) \($0.confirmed) \($0.badge)" }, "1 1 4 left")
    }

    func testMarkingAMeetingMissedChangesNoCount() async throws {
        try fixture.todo("write", input: "## Priorities\n- Ship it (~1h)\n## Meetings\n- 9:30 AM Standup (~15m)\n")
        await store.refresh()
        let standup = { self.store.view?.sections.first { $0.name == "Meetings" }?.items.first }
        let counts = { self.store.view.map { "\($0.done) of \($0.total), \($0.badge)" } }
        XCTAssertEqual(standup()?.missed, false)
        XCTAssertEqual(counts(), "0 of 1, 1 left")
        await store.mark(try XCTUnwrap(standup()), missed: true)
        XCTAssertEqual(standup()?.missed, true)
        XCTAssertEqual(counts(), "0 of 1, 1 left")
        XCTAssertEqual(store.view?.proposals.map(\.id) ?? [], [])
        await store.mark(try XCTUnwrap(standup()), missed: false)
        XCTAssertEqual(standup()?.missed, false)
        XCTAssertNil(store.actionError)
    }

    func testARefusalStaysUntilDismissedOrALaterActionWorks() async throws {
        try fixture.writeDay()
        await store.refresh()
        await store.choose("nope", move: "drop")
        XCTAssertEqual(store.actionError, #"no proposed move for "nope""#)
        await store.refresh()
        XCTAssertEqual(store.actionError, #"no proposed move for "nope""#)
        store.dismissError()
        XCTAssertNil(store.actionError)
        await store.choose("nope", move: "drop")
        let item = try XCTUnwrap(store.view?.sections.flatMap(\.items).first { $0.id == "pr-12" })
        await store.toggle(item)
        XCTAssertNil(store.actionError)
    }

    func testControlsAreBusyWhileAClickRuns() async throws {
        let slow = fixture.folder.appendingPathComponent("slow.py")
        try "import time; time.sleep(0.3)\n".write(to: slow, atomically: true, encoding: .utf8)
        let store = TodoStore(cli: TodoCLI(script: slow.path, environment: fixture.environment))
        let click = Task { await store.choose("pr-12", move: "drop") }
        let deadline = Date().addingTimeInterval(2)
        while !store.busy && Date() < deadline { await Task.yield() }
        XCTAssertTrue(store.busy)
        await click.value
        XCTAssertFalse(store.busy)
    }
}
