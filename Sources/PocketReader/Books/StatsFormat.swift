import ReaderCore
import Foundation

/// How the Stats screen writes times, pages and dates.
enum StatsFormat {
    /// "12 min", "2 h 35 min".
    static func time(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if seconds <= 0 { return "0 min" }
        if minutes < 1 { return "<1 min" }
        return minutes < 60 ? "\(minutes) min" : minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// A tenth of a page only while the number is small.
    static func pages(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(value < 10 ? 0...1 : 0...0)))
    }

    static func pagesLabel(_ value: Double) -> String {
        let number = pages(value)
        return "\(number) \(number == "1" ? "page" : "pages")"
    }

    /// "1 day", "12 days".
    static func days(_ count: Int) -> String { count == 1 ? "1 day" : "\(count) days" }

    /// "December 21, 2026".
    static func date(_ day: Day) -> String { day.date().formatted(.dateTime.year().month(.wide).day()) }

    /// For the day line and VoiceOver: "12 minutes, 4 pages".
    static func spoken(_ spent: Spent) -> String {
        guard spent.isCounted else { return "nothing read" }
        let time = spent.seconds < 60 ? "less than a minute" : Duration.seconds((spent.seconds / 60).rounded() * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
        return "\(time), \(pagesLabel(spent.pages))"
    }
}
