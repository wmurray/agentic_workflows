import Foundation
import Observation

/// The list as the panel and the badge show it, read and written only through todo.py.
@MainActor
@Observable
public final class TodoStore {
    public private(set) var view: TodoView?
    public private(set) var refreshError: String?
    public private(set) var actionError: String?
    public private(set) var busy = false

    private let cli: TodoCLI
    private var refreshing = false
    private var again = false

    public init(cli: TodoCLI) {
        self.cli = cli
    }

    /// One `show` at a time: a write can fire the watcher more than once, and an older answer
    /// landing after a newer one would put a stale list back on screen.
    public func refresh() async {
        if refreshing {
            again = true
            return
        }
        refreshing = true
        defer { refreshing = false }
        repeat {
            again = false
            do {
                view = try await cli.show()
                refreshError = nil
            } catch {
                refreshError = Self.message(error)
            }
        } while again
    }

    public func toggle(_ item: TodoView.Item) async {
        await act { try await $0.tick(item.id, undo: item.confirmed) }
    }

    public func mark(_ meeting: TodoView.Item, missed: Bool) async {
        await act { try await $0.meeting(meeting.id, missed: missed) }
    }

    public func choose(_ id: String, move: String, next: String? = nil, reason: String? = nil) async {
        await act { try await $0.choose(id, move: move, next: next, reason: reason) }
    }

    public func dismissError() {
        actionError = nil
    }

    private func act(_ action: (TodoCLI) async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await action(cli)
            actionError = nil
        } catch {
            actionError = Self.message(error)
        }
        await refresh()
    }

    private static func message(_ error: Error) -> String {
        (error as? TodoError)?.message ?? error.localizedDescription
    }
}
