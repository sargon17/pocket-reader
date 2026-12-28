import Foundation

/// A calendar date with no time zone: "2026-12-21". It is fixed when the reading is written, so travel never moves a day.
public struct Day: Hashable, Comparable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The date on the wall clock of the calendar's time zone.
    public init(_ date: Date, calendar: Calendar = .current) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    public init?(key: String) {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    /// "2026-12-21": sorts the same way as the days do.
    public var key: String { String(format: "%04d-%02d-%02d", year, month, day) }

    public static func < (a: Day, b: Day) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }

    /// Day arithmetic runs in UTC, where every day has 24 hours.
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()
    private var start: Date { Self.utc.date(from: DateComponents(year: year, month: month, day: day)) ?? .distantPast }

    public func adding(days n: Int) -> Day {
        Day(Self.utc.date(byAdding: .day, value: n, to: start) ?? start, calendar: Self.utc)
    }
    /// The first day of the month, `n` months later.
    public func adding(months n: Int) -> Day {
        let total = year * 12 + month - 1 + n
        return Day(year: total / 12, month: total % 12 + 1, day: 1)
    }
    public func days(to other: Day) -> Int { Self.utc.dateComponents([.day], from: start, to: other.start).day ?? 0 }

    public var monthStart: Day { Day(year: year, month: month, day: 1) }
    public var monthEnd: Day { adding(months: 1).adding(days: -1) }
    public var yearEnd: Day { Day(year: year, month: 12, day: 31) }

    /// 1 is Sunday, as in `Calendar`.
    public var weekday: Int { Self.utc.component(.weekday, from: start) }
    public func weekStart(firstWeekday: Int) -> Day { adding(days: -((weekday - firstWeekday + 7) % 7)) }

    /// Noon on this day in the time zone, to draw it and to write its date.
    public func date(in zone: TimeZone = .current) -> Date {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = zone
        return gregorian.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? start
    }
}

/// What was read: characters (UTF-16 units) and seconds.
public struct Spent: Codable, Equatable, Sendable {
    public var units = 0
    public var seconds = 0.0

    public init(units: Int = 0, seconds: Double = 0) {
        self.units = units
        self.seconds = seconds
    }

    /// Even a few seconds count as a day read.
    public var isCounted: Bool { seconds > 0 || units > 0 }
    public var minutes: Double { seconds / 60 }
    public var pages: Double { Double(units) / Double(Pages.units) }
    /// Nothing in the first minute, when it would jump around.
    public var pagesAnHour: Double? { seconds >= 60 ? pages / (seconds / 3600) : nil }

    /// How dark a day is on the heatmap: 0 nothing, then any, 10, 20 and 40 minutes.
    public var heat: Int {
        guard isCounted else { return 0 }
        return minutes >= 40 ? 4 : minutes >= 20 ? 3 : minutes >= 10 ? 2 : 1
    }

    public static func + (a: Spent, b: Spent) -> Spent { Spent(units: a.units + b.units, seconds: a.seconds + b.seconds) }
    public static func += (a: inout Spent, b: Spent) { a = a + b }
}

/// Reading by day and book. Texts that are deleted keep their time here.
public struct ReadingLog: Codable, Equatable, Sendable {
    /// The day's key, then the book's id.
    private var days: [String: [String: Spent]] = [:]
    /// Reading from before the days were kept: it counts in the totals, never on a day.
    public var before = Spent()

    public init(before: Spent = Spent()) { self.before = before }

    public var isEmpty: Bool { days.isEmpty && !before.isCounted }

    /// The day's key, then the book's id.
    public var byDay: [String: [String: Spent]] { days }

    /// Adds all that another log holds.
    public mutating func add(_ other: ReadingLog) {
        before += other.before
        for (day, books) in other.days {
            for (book, spent) in books where spent.isCounted { days[day, default: [:]][book, default: Spent()] += spent }
        }
    }

    /// Only reading that counts is kept, so every day in the log is a day read.
    public mutating func add(_ spent: Spent, book: String, on day: Day) {
        guard spent.isCounted else { return }
        days[day.key, default: [:]][book, default: Spent()] += spent
    }

    public func spent(on day: Day) -> Spent { (days[day.key] ?? [:]).values.reduce(Spent(), +) }

    /// The days from `first` to `last`, both included. The keys sort the same way as the dates.
    private func slice(_ first: Day, _ last: Day) -> [String: [String: Spent]] {
        days.filter { $0.key >= first.key && $0.key <= last.key }
    }

    public func spent(from first: Day, through last: Day) -> Spent {
        slice(first, last).values.flatMap(\.values).reduce(Spent(), +)
    }

    public var allTime: Spent { days.values.flatMap(\.values).reduce(before, +) }

    /// The books read in the range, the longest read first.
    public func books(from first: Day, through last: Day) -> [(book: String, spent: Spent)] {
        var sums: [String: Spent] = [:]
        for books in slice(first, last).values {
            for (book, spent) in books { sums[book, default: Spent()] += spent }
        }
        return sums.map { (book: $0.key, spent: $0.value) }.sorted { ($0.spent.seconds, $1.book) > ($1.spent.seconds, $0.book) }
    }

    public func daysRead(from first: Day, through last: Day) -> Int {
        slice(first, last).count
    }

    public var firstDay: Day? { days.keys.min().flatMap(Day.init(key:)) }

    /// Days in a row ending today, or yesterday when today has nothing yet.
    public func run(endingAt today: Day) -> Int {
        var day = spent(on: today).isCounted ? today : today.adding(days: -1)
        var count = 0
        while spent(on: day).isCounted { count += 1; day = day.adding(days: -1) }
        return count
    }

    public var longestRun: Int {
        var longest = 0, current = 0
        var previous: Day?
        for day in days.keys.sorted().compactMap(Day.init(key:)) {
            current = previous?.adding(days: 1) == day ? current + 1 : 1
            longest = max(longest, current)
            previous = day
        }
        return longest
    }
}
