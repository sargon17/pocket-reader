import Foundation

public enum Period: CaseIterable, Sendable {
    case week, month, year
}

/// The week, month or year that is `offset` steps from today's (0 now, -1 the one before), as days.
public struct DayRange: Equatable, Sendable {
    public let first: Day
    public let last: Day
    public let today: Day

    public init(_ period: Period, offset: Int, today: Day, firstWeekday: Int) {
        self.today = today
        switch period {
        case .week:
            first = today.weekStart(firstWeekday: firstWeekday).adding(days: 7 * offset)
            last = first.adding(days: 6)
        case .month:
            first = today.adding(months: offset)
            last = first.monthEnd
        case .year:
            first = Day(year: today.year + offset, month: 1, day: 1)
            last = first.yearEnd
        }
    }

    /// The last day of the range that has come.
    public var through: Day { min(last, today) }

    /// The days that have come, at least 1, so it can divide.
    public var dayCount: Int { max(first.days(to: through) + 1, 1) }
}
