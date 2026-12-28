import Foundation
import ReaderCore

/// How much was read, day by day (`home.stats` in the window's state): every number and label, ready to show.
struct StatsState: Encodable, Equatable {
    typealias Number = WindowState.Number

    struct Bar: Encodable, Equatable {
        var letter: String
        var minutes: Double
        var current: Bool
        var picked: Bool
        /// For VoiceOver; Blood does not read it.
        var title = ""
        var spoken = ""
        private enum CodingKeys: String, CodingKey { case letter, minutes, current, picked }
    }

    var minutes: String
    var minutesLabel = "Min today"
    var facts: [Number]
    var empty: String?
    var heat: [Int] = []
    var today = -1
    var picked = -1
    var dayLine = ""
    var periods: [String] = []
    var period = 0
    var canBack = false
    var canForward = false
    var range = ""
    var line = ""
    var dots = false
    var bars: [Bar] = []
    var totals: [Number] = []
    var texts: [Number] = []
    var textsEmpty = "Nothing read in this range."
    var all: [Number] = []

    /// Half a year of days.
    static let weeks = 26

    /// The first day of the heatmap.
    static func firstDay(today: Day) -> Day {
        today.weekStart(firstWeekday: Calendar.current.firstWeekday).adding(days: -7 * (weeks - 1))
    }

    /// The first day of each bar of a period: days, or the months of a year.
    static func barDays(_ period: Period, offset: Int, today: Day) -> [Day] {
        let range = DayRange(period, offset: offset, today: today, firstWeekday: Calendar.current.firstWeekday)
        if period == .year { return (0..<12).map { range.first.adding(months: $0) }.filter { $0 <= today } }
        return (0..<range.dayCount).map { range.first.adding(days: $0) }
    }

    @MainActor static func make(library: Library, view: WindowViewState, today: Day) -> StatsState {
        let log = library.shownLog, now = log.spent(on: today)
        func number(_ label: String, _ value: String) -> Number { Number(value: value, label: label) }
        var state = StatsState(minutes: "\(Int((now.seconds / 60).rounded()))", facts: [
            number("Pages today", StatsFormat.pages(now.pages)),
            number("Days in a row", "\(log.run(endingAt: today))"),
            number("Longest", "\(log.longestRun)"),
        ])
        guard !log.isEmpty else {
            state.empty = "Reading with or without the voice shows up here, day by day."
            return state
        }

        let first = firstDay(today: today)
        state.heat = (0..<weeks * 7).map { first.adding(days: $0) }.map { $0 > today ? 5 : log.spent(on: $0).heat }
        state.today = first.days(to: today)
        state.dayLine = "Click a day"
        if let day = view.statsDay {
            state.picked = first.days(to: day)
            let date = day.date().formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            state.dayLine = "\(date) · \(summary(log.spent(on: day)))"
        }

        let period = view.statsPeriod
        let range = DayRange(period, offset: view.statsOffset, today: today, firstWeekday: Calendar.current.firstWeekday)
        let total = log.spent(from: range.first, through: range.through)
        state.periods = ["Week", "Month", "Year"]
        state.period = Period.allCases.firstIndex(of: period) ?? 0
        state.canBack = log.firstDay.map { $0 < range.first } ?? false
        state.canForward = view.statsOffset < 0
        state.range = switch period {
        case .week: (range.first.date()..<range.last.date()).formatted(.interval.month(.abbreviated).day().year())
        case .month: range.first.date().formatted(.dateTime.month(.wide).year())
        case .year: range.first.date().formatted(.dateTime.year())
        }
        state.dots = period == .week
        state.line = "Daily average · \(StatsFormat.time(total.seconds / Double(range.dayCount)))"
        for (i, day) in barDays(period, offset: view.statsOffset, today: today).enumerated() {
            let spent = period == .year ? log.spent(from: day, through: day.monthEnd) : log.spent(on: day)
            let title = period == .year ? day.date().formatted(.dateTime.month(.wide).year()) : StatsFormat.date(day)
            let letter = switch period {
            case .week: day.date().formatted(.dateTime.weekday(.narrow))
            case .month: day.day % 7 == 1 ? "\(day.day)" : ""
            case .year: day.date().formatted(.dateTime.month(.narrow))
            }
            let current = period == .year ? day.year == today.year && day.month == today.month : day == today
            state.bars.append(Bar(letter: letter, minutes: spent.minutes, current: current, picked: i == view.statsBar, title: title, spoken: StatsFormat.spoken(spent)))
            if i == view.statsBar { state.line = "\(title) · \(StatsFormat.time(spent.seconds)) · \(StatsFormat.pagesLabel(spent.pages))" }
        }
        state.totals = [
            number("Time read", StatsFormat.time(total.seconds)),
            number("Pages", StatsFormat.pages(total.pages)),
            number("Days read", "\(log.daysRead(from: range.first, through: range.through)) / \(range.dayCount)"),
        ]

        let entries = log.books(from: range.first, through: range.through).map { (item: UUID(uuidString: $0.book).flatMap(library.item), spent: $0.spent) }
        state.texts = entries.compactMap { entry in entry.item.map { number($0.title, summary(entry.spent)) } }
        let missing = log.books(from: range.first, through: range.through).filter { UUID(uuidString: $0.book).flatMap(library.item) == nil }
        state.texts += missing.compactMap { entry in library.otherTitles[entry.book].map { number($0, summary(entry.spent)) } }
        let deleted = missing.filter { library.otherTitles[$0.book] == nil }.reduce(Spent()) { $0 + $1.spent }
        if deleted.isCounted { state.texts.append(number("Deleted texts", summary(deleted))) }

        let all = log.allTime
        state.all = [
            number("Time read", StatsFormat.time(all.seconds)),
            number("Pages", StatsFormat.pages(all.pages)),
            number("Books finished", "\(library.books.filter { $0.status == .finished }.count)"),
            number("Pages an hour", all.pagesAnHour.map(StatsFormat.pages) ?? "–"),
        ]
        return state
    }

    /// "12 min · 4 pages".
    private static func summary(_ spent: Spent) -> String {
        spent.isCounted ? "\(StatsFormat.time(spent.seconds)) · \(StatsFormat.pagesLabel(spent.pages))" : "nothing read"
    }
}
