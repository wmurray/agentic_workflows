import Foundation

/// A temp todo folder driven by the repo's own todo.py, with the day pinned.
struct Fixture {
    static let todoDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("../../../../lib/todo").standardized
    static let script = todoDir.appendingPathComponent("todo.py").path

    let folder: URL
    var environment: [String: String] {
        ProcessInfo.processInfo.environment.merging(
            ["TODO_DIR": folder.path, "TODO_TODAY": "2026-12-07"]) { $1 }
    }

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("todo-panel-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    /// Runs todo.py directly, outside the code under test, and returns its stdout.
    @discardableResult
    func todo(_ arguments: String..., input: String = "", env: [String: String] = [:]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", Fixture.script] + arguments
        process.environment = environment.merging(env) { $1 }
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        try process.run()
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try stdin.fileHandleForWriting.close()
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "fixture", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "todo.py \(arguments) failed"])
        }
        return String(decoding: out, as: UTF8.self)
    }

    func writeDay() throws {
        let draft = try String(contentsOf: Fixture.todoDir.appendingPathComponent("test/fixtures/draft-day.md"), encoding: .utf8)
        try todo("write", input: draft)
    }
}
