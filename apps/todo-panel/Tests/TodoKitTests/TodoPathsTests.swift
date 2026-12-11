import XCTest
@testable import TodoKit

final class TodoPathsTests: XCTestCase {
    func testWithNothingSetTheListIsUnderHomesLocalState() {
        let paths = TodoPaths(environment: ["HOME": "/Users/someone"])
        XCTAssertEqual(paths.folder.path, "/Users/someone/.local/state/todo")
        XCTAssertEqual(paths.script, "/Users/someone/.claude/lib/todo/todo.py")
    }

    func testTodoDirAndTodoPyWin_andATildeMeansHome() {
        let paths = TodoPaths(environment: ["HOME": "/Users/someone", "TODO_DIR": "~/lists", "TODO_PY": "/opt/todo.py"])
        XCTAssertEqual(paths.folder.path, "/Users/someone/lists")
        XCTAssertEqual(paths.script, "/opt/todo.py")
    }

    func testWithNoHomeItFallsBackToTheAccountsHome() {
        let paths = TodoPaths(environment: [:], fallbackHome: "/Users/account")
        XCTAssertEqual(paths.folder.path, "/Users/account/.local/state/todo")
    }

    func testAnEmptyValueCountsAsUnset() {
        let paths = TodoPaths(environment: ["HOME": "", "TODO_DIR": "", "TODO_PY": ""], fallbackHome: "/Users/account")
        XCTAssertEqual(paths.folder.path, "/Users/account/.local/state/todo")
        XCTAssertEqual(paths.script, "/Users/account/.claude/lib/todo/todo.py")
    }
}
