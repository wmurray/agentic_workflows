import Foundation

/// A line to show the person: todo.py's refusal, or why it could not answer.
public struct TodoError: Error, Equatable {
    public let message: String
}

/// Runs todo.py, the list's only writer.
public struct TodoCLI: Sendable {
    public var script: String
    public var environment: [String: String]
    public var timeout: TimeInterval

    public init(script: String, environment: [String: String], timeout: TimeInterval = 10) {
        self.script = script
        self.environment = environment
        self.timeout = timeout
    }

    public func show() async throws -> TodoView {
        let out = try await run(["show"])
        return try JSONDecoder().decode(TodoView.self, from: out)
    }

    public func tick(_ id: String, undo: Bool = false) async throws {
        _ = try await run(["tick", id] + (undo ? ["--undo"] : []))
    }

    public func meeting(_ id: String, missed: Bool) async throws {
        _ = try await run(["meeting", id, missed ? "missed" : "attended"])
    }

    public func choose(_ id: String, move: String, next: String? = nil, reason: String? = nil) async throws {
        let flags = [("--next", next), ("--reason", reason)].flatMap { flag, value in value.map { [flag, $0] } ?? [] }
        _ = try await run(["choose", id, move] + flags)
    }

    func run(_ arguments: [String]) async throws -> Data {
        let (script, environment, timeout) = (script, environment, timeout)
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global().async {
                done.resume(with: Result {
                    try TodoCLI.run(arguments, script: script, environment: environment, timeout: timeout)
                })
            }
        }
    }

    private static func run(_ arguments: [String], script: String, environment: [String: String],
                            timeout: TimeInterval) throws -> Data {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("todo-panel-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let outURL = folder.appendingPathComponent("out"), errURL = folder.appendingPathComponent("err")
        files.createFile(atPath: outURL.path, contents: nil)
        files.createFile(atPath: errURL.path, contents: nil)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script] + arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = try FileHandle(forWritingTo: outURL)
        process.standardError = try FileHandle(forWritingTo: errURL)
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            exited.wait()
            throw TodoError(message: "todo.py did not answer within \(String(format: "%g", timeout))s")
        }
        guard process.terminationStatus == 0 else {
            let err = String(decoding: try Data(contentsOf: errURL), as: UTF8.self)
            let line = err.split(separator: "\n").last.map(String.init) ?? "todo.py exited \(process.terminationStatus)"
            throw TodoError(message: line.hasPrefix("todo: ") ? String(line.dropFirst(6)) : line)
        }
        return try Data(contentsOf: outURL)
    }
}
