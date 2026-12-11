import XCTest
@testable import TodoKit

final class FileWatcherTests: XCTestCase {
    var fixture: Fixture!
    var watcher: FileWatcher?

    override func setUpWithError() throws { fixture = try Fixture() }
    override func tearDown() {
        watcher?.stop()
        fixture.remove()
    }

    func testATickThroughTodoPyFiresIt() async throws {
        try fixture.writeDay()
        let fired = expectation(description: "fired")
        fired.assertForOverFulfill = false
        watcher = FileWatcher(folder: fixture.folder, poll: 60) { fired.fulfill() }
        watcher?.start()
        try fixture.todo("tick", "pr-12")
        await fulfillment(of: [fired], timeout: 5)
    }

    func testOtherFilesAndAShowDoNotFireIt() async throws {
        try fixture.writeDay()
        let fired = expectation(description: "fired")
        fired.isInverted = true
        watcher = FileWatcher(folder: fixture.folder, poll: 0.2) { fired.fulfill() }
        watcher?.start()
        try "scratch".write(to: fixture.folder.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try fixture.todo("show")
        await fulfillment(of: [fired], timeout: 1)
    }

    func testAFolderMadeAfterStartIsPickedUpByThePoll() async throws {
        let later = fixture.folder.appendingPathComponent("later")
        let fired = expectation(description: "fired")
        fired.assertForOverFulfill = false
        watcher = FileWatcher(folder: later, poll: 0.2) { fired.fulfill() }
        watcher?.start()
        try FileManager.default.createDirectory(at: later, withIntermediateDirectories: true)
        try "# Mon 12-07\n".write(to: later.appendingPathComponent("today.md"), atomically: true, encoding: .utf8)
        await fulfillment(of: [fired], timeout: 5)
    }
}
