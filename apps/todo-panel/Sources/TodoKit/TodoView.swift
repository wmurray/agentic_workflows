import Foundation

/// What `todo.py show` prints: the list, its ticks, and the proposed moves with their buttons.
public struct TodoView: Decodable, Equatable, Sendable {
    public var date: String?
    public var done: Int
    /// Ticked by you, the ones a display counts as done.
    public var confirmed: Int
    public var total: Int
    public var sections: [Section]
    public var proposals: [Proposal]
    public var offers: [Offer]

    public struct Section: Decodable, Equatable, Sendable {
        public var name: String
        /// False for Meetings, whose items have no tick box.
        public var ticks: Bool
        public var items: [Item]

        private enum CodingKeys: String, CodingKey { case name, ticks, items }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            // A todo.py from before Meetings sends no flag, and all its sections take ticks.
            ticks = try c.decodeIfPresent(Bool.self, forKey: .ticks) ?? true
            items = try c.decode([Item].self, forKey: .items)
        }
    }

    public struct Item: Decodable, Equatable, Sendable {
        public var id: String
        public var text: String
        public var attrs: [String: String]
        public var done: Bool
        /// Who ticked it: "hand" for a click, "run" for an unattended run.
        public var ticked: String?
        public var due: String?
        public var by: String?
        public var when: String?
        /// A meeting's start and end, as 24-hour HH:MM on the list's day.
        public var time: String?
        public var ends: String?
        /// A meeting's "attended" or "missed". Every meeting is attended unless you mark it missed.
        public var status: String?
    }

    public struct Proposal: Decodable, Equatable, Sendable {
        public var id: String
        public var text: String
        public var move: String
        public var label: String
        public var choice: Choice?
        /// Why `apply` could not file the last click, until the next one.
        public var skipped: String?
        /// The other days the same work was proposed, oldest first.
        public var alsoProposed: [String]

        private enum CodingKeys: String, CodingKey {
            case id, text, move, label, choice, skipped, alsoProposed = "also_proposed"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            text = try c.decode(String.self, forKey: .text)
            move = try c.decode(String.self, forKey: .move)
            label = try c.decode(String.self, forKey: .label)
            choice = try c.decodeIfPresent(Choice.self, forKey: .choice)
            skipped = try c.decodeIfPresent(String.self, forKey: .skipped)
            // A todo.py from before cards sends no list.
            alsoProposed = try c.decodeIfPresent([String].self, forKey: .alsoProposed) ?? []
        }
    }

    public struct Choice: Decodable, Equatable, Sendable {
        public var move: String
        public var label: String
    }

    public struct Offer: Decodable, Equatable, Sendable {
        public var move: String
        public var label: String
        public var date: String?
        public var by: String?
    }
}

extension TodoView.Item {
    /// Ticked by an unattended run and not yet by you: it shows apart, and a click confirms it.
    public var byRun: Bool { ticked == "run" }
    public var confirmed: Bool { done && !byRun }
    public var missed: Bool { status == "missed" }
}

/// How the panel draws a meeting. Every meeting is attended unless you mark it missed, so an
/// attended one carries only a Missed control that waits for the pointer, and a missed one
/// reads struck through, with a Missed chip and an Undo.
public struct MeetingLook: Equatable, Sendable {
    public var struck: Bool
    public var chip: String?
    public var control: String
    /// The mark a click on the control sends.
    public var marksMissed: Bool
    /// The control shows only while the pointer is over the row.
    public var quiet: Bool
    /// What VoiceOver says after the meeting's words.
    public var value: String
}

extension MeetingLook {
    public init(_ meeting: TodoView.Item, passed: Bool) {
        let missed = meeting.missed
        self.init(struck: missed, chip: missed ? "Missed" : nil, control: missed ? "Undo" : "Missed",
                  marksMissed: !missed, quiet: !missed,
                  value: passed ? (missed ? "Over, missed" : "Over") : (missed ? "Missed" : ""))
    }
}

extension TodoView {
    public var badge: String {
        guard total > 0 else { return "" }
        return confirmed < total ? "\(total - confirmed) left" : "all done"
    }

    /// A meeting that ended before `now`, which shows quieter so the day keeps its shape.
    /// Every meeting on an earlier day's list has ended. todo.py's days are Gregorian, so the
    /// clock is read on that calendar in `calendar`'s time zone, whatever calendar the Mac uses.
    public func passed(_ item: Item, now: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Bool {
        guard let ends = item.ends, let date else { return false }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let at = gregorian.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        let today = String(format: "%04d-%02d-%02d", at.year!, at.month!, at.day!)
        return date < today || (date == today && String(format: "%02d:%02d", at.hour!, at.minute!) >= ends)
    }

    /// The list's day as the page heads it ("Mon 12-07"), in any locale or time zone.
    public var heading: String {
        guard let date else { return "To-do" }
        guard let day = ISODay.date(date) else { return date }
        let weekday = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][ISODay.calendar.component(.weekday, from: day) - 1]
        return "\(weekday) \(date.dropFirst(5))"
    }
}

/// todo.py's YYYY-MM-DD days, as midnight UTC on the Gregorian calendar.
public enum ISODay {
    public static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    public static func date(_ iso: String) -> Date? {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    public static func string(_ date: Date) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year!, day.month!, day.day!)
    }
}
