import Foundation

/// Calls back when today.md or today.state.json changes in the todo folder.
///
/// todo.py writes by replacing a file, which shows up as a change to the folder, so a folder
/// event wakes the watcher at once. The poll covers what a folder event can miss: a folder made
/// or replaced after start, and an editor that rewrites a file in place.
public final class FileWatcher: @unchecked Sendable {
    public static let names = ["today.md", "today.state.json"]

    private let folder: URL
    private let poll: TimeInterval
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "todo-panel.watcher")
    private var source: DispatchSourceFileSystemObject?
    private var watchedFolder: ino_t = 0
    private var timer: DispatchSourceTimer?
    private var signature: [String] = []

    public init(folder: URL, poll: TimeInterval = 5, onChange: @escaping @Sendable () -> Void) {
        self.folder = folder
        self.poll = poll
        self.onChange = onChange
    }

    public func start() {
        queue.sync {
            signature = currentSignature()
            arm()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + poll, repeating: poll)
            timer.setEventHandler { [weak self] in
                self?.arm()
                self?.check()
            }
            timer.resume()
            self.timer = timer
        }
    }

    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            source?.cancel()
            source = nil
        }
    }

    private func arm() {
        var info = stat()
        let inode: ino_t = stat(folder.path, &info) == 0 ? info.st_ino : 0
        guard inode != watchedFolder || source == nil else { return }
        source?.cancel()
        source = nil
        watchedFolder = 0
        guard inode != 0 else { return }
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: queue)
        source.setEventHandler { [weak self] in
            self?.arm()
            self?.check()
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
        watchedFolder = inode
    }

    private func check() {
        let now = currentSignature()
        guard now != signature else { return }
        signature = now
        onChange()
    }

    private func currentSignature() -> [String] {
        FileWatcher.names.map { name in
            var info = stat()
            guard stat(folder.appendingPathComponent(name).path, &info) == 0 else { return "-" }
            return "\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        }
    }
}
