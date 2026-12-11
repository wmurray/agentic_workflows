import Foundation

/// Where the panel finds the list and todo.py: TODO_DIR and TODO_PY when set, else the
/// places todo.py and the runner use, under HOME.
public struct TodoPaths: Equatable, Sendable {
    public let folder: URL
    public let script: String

    /// HOME comes from the environment first, as it does for todo.py, so a launch with a
    /// scratch HOME reads that home's list. An empty value counts as unset, as it does for
    /// todo.py and the runner.
    public init(environment: [String: String], fallbackHome: String = NSHomeDirectory()) {
        let value = { (name: String) in environment[name].flatMap { $0.isEmpty ? nil : $0 } }
        let home = value("HOME") ?? fallbackHome
        let expand = { (path: String) in
            path == "~" ? home : path.hasPrefix("~/") ? home + path.dropFirst() : path
        }
        folder = URL(fileURLWithPath: value("TODO_DIR").map(expand) ?? home + "/.local/state/todo")
        script = value("TODO_PY").map(expand) ?? home + "/.claude/lib/todo/todo.py"
    }
}
