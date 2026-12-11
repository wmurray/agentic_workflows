import Foundation

/// An item's words the way the page shows them: http(s) links, `code` spans, and the time
/// estimate pulled out as a chip. Nothing else in the text is markup.
public struct ItemText: Equatable, Sendable {
    public enum Run: Equatable, Sendable {
        case text(String)
        case link(String, URL)
        case code(String)
    }

    public var runs: [Run]
    public var estimate: String?

    /// Where the links go, each host once: a label can name one site and link to another.
    public var linkHosts: [String] {
        var hosts: [String] = []
        for case .link(_, let url) in runs {
            if let host = url.host(), !hosts.contains(host) { hosts.append(host) }
        }
        return hosts
    }

    public init(_ text: String) {
        var body = Substring(text)
        var estimate: String?
        if let found = text.firstMatch(of: #/\s*\(~(\d+(?:\.\d+)?[mh])\)\s*$/#) {
            estimate = String(found.1)
            body = text[..<found.range.lowerBound]
        }
        var runs: [Run] = []
        func add(_ run: Run) {
            if case .text(let more) = run, case .text(let before)? = runs.last {
                runs[runs.count - 1] = .text(before + more)
            } else {
                runs.append(run)
            }
        }
        var last = body.startIndex
        for found in body.matches(of: #/\[([^\]]*)\]\(([^)\s]*)\)|`([^`]+)`/#) {
            add(.text(String(body[last..<found.range.lowerBound])))
            if let code = found.3 {
                add(.code(String(code)))
            } else if let label = found.1, let href = found.2 {
                if href.hasPrefix("http://") || href.hasPrefix("https://"), let url = URL(string: String(href)) {
                    add(.link(String(label), url))
                } else {
                    add(.text(String(label)))
                }
            }
            last = found.range.upperBound
        }
        add(.text(String(body[last...])))
        self.runs = runs.filter { $0 != .text("") }
        self.estimate = estimate
    }
}
