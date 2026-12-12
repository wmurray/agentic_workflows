import XCTest
@testable import TodoKit

final class TodoViewTests: XCTestCase {
    func view(date: String? = "2026-12-07", done: Int, total: Int) -> TodoView {
        TodoView(date: date, done: done, confirmed: done, total: total, sections: [], proposals: [], offers: [])
    }

    func testTheBadgeCountsWhatIsLeft() {
        XCTAssertEqual(view(done: 2, total: 9).badge, "7 left")
        XCTAssertEqual(view(done: 9, total: 9).badge, "all done")
        XCTAssertEqual(view(date: nil, done: 0, total: 0).badge, "")
    }

    func testTheHeadingIsTheListsShortDay() {
        XCTAssertEqual(view(date: "2026-12-07", done: 0, total: 1).heading, "Mon 12-07")
        XCTAssertEqual(view(date: "2027-01-01", done: 0, total: 1).heading, "Fri 01-01")
        XCTAssertEqual(view(date: nil, done: 0, total: 0).heading, "To-do")
    }

    func testASectionSaysWhetherItsItemsTakeTicks() throws {
        let decode = { (json: String) in try JSONDecoder().decode(TodoView.Section.self, from: Data(json.utf8)) }
        XCTAssertFalse(try decode(#"{"name": "Meetings", "ticks": false, "items": []}"#).ticks)
        XCTAssertTrue(try decode(#"{"name": "Priorities", "ticks": true, "items": []}"#).ticks)
        XCTAssertTrue(try decode(#"{"name": "Priorities", "items": []}"#).ticks)
    }

    func testAProposalSaysWhichOtherDaysTheWorkWasProposed() throws {
        let decode = { (json: String) in try JSONDecoder().decode(TodoView.Proposal.self, from: Data(json.utf8)) }
        let card = #"{"id": "fix-ci", "text": "Fix CI", "move": "drop", "label": "Drop", "also_proposed": ["2026-12-10"]}"#
        XCTAssertEqual(try decode(card).alsoProposed, ["2026-12-10"])
        XCTAssertEqual(try decode(#"{"id": "fix-ci", "text": "Fix CI", "move": "drop", "label": "Drop"}"#).alsoProposed, [])
    }

    func testAMeetingHasPassedOnceItEnds() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let at = { (day: Int, hour: Int, minute: Int) in
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        let meeting = TodoView.Item(id: "sync", text: "12:30 PM Sync (~30m)", attrs: [:], done: false, time: "12:30", ends: "13:00")
        let task = TodoView.Item(id: "task", text: "Ship it (~30m)", attrs: [:], done: false)
        let list = view(date: "2026-12-07", done: 0, total: 1)
        XCTAssertFalse(list.passed(meeting, now: at(7, 12, 59), calendar: calendar))
        XCTAssertTrue(list.passed(meeting, now: at(7, 13, 0), calendar: calendar))
        XCTAssertTrue(list.passed(meeting, now: at(8, 9, 0), calendar: calendar), "a list from an earlier day")
        XCTAssertFalse(list.passed(meeting, now: at(6, 23, 0), calendar: calendar), "a list for a later day")
        XCTAssertFalse(list.passed(task, now: at(8, 9, 0), calendar: calendar))
    }

    func testAMeetingHasPassedOnceItEnds_onACalendarThatIsntGregorian() {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(identifier: "America/New_York")!
        let at = { (day: Int, hour: Int, minute: Int) in
            gregorian.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        let meeting = TodoView.Item(id: "sync", text: "12:30 PM Sync (~30m)", attrs: [:], done: false, time: "12:30", ends: "13:00")
        let list = view(date: "2026-12-07", done: 0, total: 1)
        for identifier in [Calendar.Identifier.buddhist, .japanese] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = gregorian.timeZone
            XCTAssertFalse(list.passed(meeting, now: at(7, 12, 59), calendar: calendar), "\(identifier)")
            XCTAssertTrue(list.passed(meeting, now: at(7, 13, 0), calendar: calendar), "\(identifier)")
            XCTAssertTrue(list.passed(meeting, now: at(8, 9, 0), calendar: calendar), "\(identifier): a list from an earlier day")
            XCTAssertFalse(list.passed(meeting, now: at(6, 23, 0), calendar: calendar), "\(identifier): a list for a later day")
        }
    }

    func testAMeetingRowOffersMissedQuietlyAndUndoOnceMissed() throws {
        let decode = { (json: String) in try JSONDecoder().decode(TodoView.Item.self, from: Data(json.utf8)) }
        let attended = try decode(#"{"id": "sync", "text": "Sync", "attrs": {}, "done": false, "status": "attended"}"#)
        let missed = try decode(#"{"id": "sync", "text": "Sync", "attrs": {}, "done": false, "status": "missed"}"#)
        let task = try decode(#"{"id": "task", "text": "Ship it", "attrs": {}, "done": false}"#)
        XCTAssertNil(task.status)
        XCTAssertFalse(task.missed)

        let normal = MeetingLook(attended, passed: false)
        XCTAssertEqual(normal, MeetingLook(struck: false, chip: nil, control: "Missed", marksMissed: true, quiet: true, value: ""))
        XCTAssertEqual(MeetingLook(attended, passed: true).value, "Over")

        let marked = MeetingLook(missed, passed: false)
        XCTAssertEqual(marked, MeetingLook(struck: true, chip: "Missed", control: "Undo", marksMissed: false, quiet: false, value: "Missed"))
        XCTAssertEqual(MeetingLook(missed, passed: true).value, "Over, missed")
    }

    func testAPickedDayGoesBackToTodoPyAsYYYYMMDD() {
        XCTAssertEqual(ISODay.string(ISODay.date("2026-12-16")!), "2026-12-16")
        XCTAssertEqual(ISODay.string(ISODay.date("2027-03-01")!.addingTimeInterval(23 * 3600)), "2027-03-01")
    }
}
