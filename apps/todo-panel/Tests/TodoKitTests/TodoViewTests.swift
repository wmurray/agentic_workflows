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

    func testAPickedDayGoesBackToTodoPyAsYYYYMMDD() {
        XCTAssertEqual(ISODay.string(ISODay.date("2026-12-16")!), "2026-12-16")
        XCTAssertEqual(ISODay.string(ISODay.date("2027-03-01")!.addingTimeInterval(23 * 3600)), "2027-03-01")
    }
}
