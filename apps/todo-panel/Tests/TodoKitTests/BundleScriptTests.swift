import XCTest

/// bundle.sh replaces build/To-do.app, so it must never be pointed anywhere else.
final class BundleScriptTests: XCTestCase {
    static let script = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("../../bundle.sh").standardized

    var root: URL!
    var panel: URL { root.appendingPathComponent("panel") }
    var elsewhere: URL { root.appendingPathComponent("elsewhere") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("bundle-tests-\(UUID().uuidString)")
        for folder in [panel, elsewhere.appendingPathComponent("To-do.app")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try "keep me".write(to: elsewhere.appendingPathComponent("To-do.app/mine.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.copyItem(at: Self.script, to: panel.appendingPathComponent("bundle.sh"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testABuildFolderThatIsALinkIsRefusedBeforeAnythingIsWritten() throws {
        try FileManager.default.createSymbolicLink(at: panel.appendingPathComponent("build"), withDestinationURL: elsewhere)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [panel.appendingPathComponent("bundle.sh").path]
        let stderr = Pipe()
        process.standardError = stderr
        process.standardOutput = Pipe()
        try process.run()
        let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 1)
        XCTAssertEqual(err, "bundle.sh: build is a link, so the app would land outside this folder; remove the link first\n")
        let left = try FileManager.default.contentsOfDirectory(atPath: elsewhere.appendingPathComponent("To-do.app").path)
        XCTAssertEqual(left, ["mine.txt"])
    }
}
