import Foundation
import Testing
@testable import ReaderCore

private func day(_ s: String) -> Day { Day(key: s)! }
private let some = Spent(units: 1500, seconds: 600)

private func log(_ days: [String]) -> ReadingLog {
    var log = ReadingLog()
    for d in days { log.add(some, book: "a", on: day(d)) }
    return log
}

@Test func dayKeepsItsDateAndDoesArithmetic() {
    #expect(day("2026-12-21").key == "2026-12-21")
    #expect(day("2026-12-31").adding(days: 1).key == "2027-01-01")
    #expect(day("2028-02-28").adding(days: 1).key == "2028-02-29")
    #expect(day("2026-12-21").days(to: day("2027-01-02")) == 12)
    #expect(day("2026-12-21").weekday == 2)
    #expect(day("2026-12-21").weekStart(firstWeekday: 2).key == "2026-12-21")
    #expect(day("2026-12-21").weekStart(firstWeekday: 1).key == "2026-12-20")
    #expect(day("2026-12-20").weekStart(firstWeekday: 2).key == "2026-12-14")
    #expect(day("2026-02-10").monthEnd.key == "2026-02-28")
    #expect(day("2026-12-10").adding(months: 1).key == "2027-01-01")
    #expect(day("2026-01-10").adding(months: -1).key == "2025-12-01")
}

@Test func dayIsFixedByTheTimeZoneItWasWrittenIn() {
    var rome = Calendar(identifier: .gregorian), tokyo = rome
    rome.timeZone = TimeZone(identifier: "Europe/Rome")!
    tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    // 23:30 in Rome is already the next morning in Tokyo.
    let moment = Date(timeIntervalSince1970: 1_766_356_200)
    #expect(Day(moment, calendar: rome).key == "2025-12-21")
    #expect(Day(moment, calendar: tokyo).key == "2025-12-22")
    #expect(Day(moment, calendar: tokyo).date(in: tokyo.timeZone) != moment)
}

@Test func readingAddsUpByDayAndBook() {
    var log = ReadingLog()
    log.add(Spent(units: 100, seconds: 30), book: "a", on: day("2026-12-20"))
    log.add(Spent(units: 200, seconds: 60), book: "a", on: day("2026-12-20"))
    log.add(Spent(units: 50, seconds: 120), book: "b", on: day("2026-12-21"))
    log.add(Spent(), book: "b", on: day("2026-12-22"))
    #expect(log.spent(on: day("2026-12-20")) == Spent(units: 300, seconds: 90))
    #expect(log.spent(on: day("2026-12-22")) == Spent())
    #expect(log.spent(from: day("2026-12-20"), through: day("2026-12-21")) == Spent(units: 350, seconds: 210))
    #expect(log.spent(from: day("2026-12-21"), through: day("2026-12-31")) == Spent(units: 50, seconds: 120))
    #expect(log.daysRead(from: day("2026-12-01"), through: day("2026-12-31")) == 2)
    #expect(log.books(from: day("2026-12-01"), through: day("2026-12-31")).map(\.book) == ["b", "a"])
    #expect(log.firstDay == day("2026-12-20"))
}

@Test func readingFromBeforeCountsOnlyInTheTotals() {
    var log = ReadingLog(before: Spent(units: 30000, seconds: 7200))
    #expect(!log.isEmpty)
    #expect(log.run(endingAt: day("2026-12-21")) == 0)
    #expect(log.daysRead(from: day("2000-01-01"), through: day("2100-01-01")) == 0)
    #expect(log.spent(from: day("2000-01-01"), through: day("2100-01-01")) == Spent())
    log.add(some, book: "a", on: day("2026-12-21"))
    #expect(log.allTime == Spent(units: 31500, seconds: 7800))
    #expect(log.longestRun == 1)
}

@Test func aDeletedBookKeepsItsTime() {
    var log = ReadingLog()
    log.add(some, book: "gone", on: day("2026-12-21"))
    #expect(log.spent(on: day("2026-12-21")) == some)
    #expect(log.allTime == some)
}

@Test func aSingleSecondCountsAsADay() {
    var log = ReadingLog()
    log.add(Spent(units: 0, seconds: 1), book: "a", on: day("2026-12-21"))
    #expect(log.run(endingAt: day("2026-12-21")) == 1)
    #expect(Spent(units: 5, seconds: 0).isCounted)
}

@Test func runOfDaysSurvivesAnEmptyToday() {
    let days = ["2026-12-17", "2026-12-18", "2026-12-19", "2026-12-20"]
    #expect(log(days).run(endingAt: day("2026-12-21")) == 4)
    #expect(log(days + ["2026-12-21"]).run(endingAt: day("2026-12-21")) == 5)
    #expect(log(days).run(endingAt: day("2026-12-22")) == 0)
    #expect(log([]).run(endingAt: day("2026-12-21")) == 0)
}

@Test func aGapBreaksTheRun() {
    let l = log(["2026-12-10", "2026-12-11", "2026-12-12", "2026-12-14", "2026-12-15"])
    #expect(l.run(endingAt: day("2026-12-15")) == 2)
    #expect(l.longestRun == 3)
}

@Test func runsCrossMonthAndYearEdges() {
    let l = log(["2026-12-30", "2026-12-31", "2027-01-01", "2027-01-02", "2028-02-28", "2028-02-29", "2028-03-01"])
    #expect(l.longestRun == 4)
    #expect(l.run(endingAt: day("2027-01-02")) == 4)
    #expect(l.run(endingAt: day("2028-03-01")) == 3)
    #expect(l.run(endingAt: day("2028-03-02")) == 3)
}

@Test func heatSteps() {
    #expect([0, 1, 599, 600, 1199, 1200, 2399, 2400].map { Spent(seconds: Double($0)).heat } == [0, 1, 1, 2, 2, 3, 3, 4])
    #expect(Spent(units: 10, seconds: 0).heat == 1)
}

@Test func pagesAndPace() {
    #expect(Spent(units: 3000).pages == 2)
    #expect(Spent(units: 3000, seconds: 59).pagesAnHour == nil)
    #expect(Spent(units: 3000, seconds: 1800).pagesAnHour == 4)
}

@Test func logSurvivesTheDisk() throws {
    var l = ReadingLog(before: Spent(units: 10, seconds: 5))
    l.add(some, book: "a", on: day("2026-12-21"))
    let again = try JSONDecoder().decode(ReadingLog.self, from: JSONEncoder().encode(l))
    #expect(again == l)
}

private func range(_ period: Period, _ offset: Int, today: String, firstWeekday: Int = 1) -> DayRange {
    DayRange(period, offset: offset, today: day(today), firstWeekday: firstWeekday)
}

@Test func weekStartsOnTheFirstWeekday() {
    // 2026-12-21 is a Monday.
    let sunday = range(.week, 0, today: "2026-12-21", firstWeekday: 1)
    #expect([sunday.first.key, sunday.last.key] == ["2026-12-20", "2026-12-26"])
    #expect(sunday.dayCount == 2)
    let monday = range(.week, 0, today: "2026-12-21", firstWeekday: 2)
    #expect([monday.first.key, monday.last.key] == ["2026-12-21", "2026-12-27"])
    #expect(monday.dayCount == 1)
    let before = range(.week, -1, today: "2026-12-21", firstWeekday: 2)
    #expect([before.first.key, before.last.key] == ["2026-12-14", "2026-12-20"])
    #expect(before.dayCount == 7)
}

@Test func weekCanCrossTheYearEdge() {
    let r = range(.week, 0, today: "2027-01-02", firstWeekday: 2)
    #expect([r.first.key, r.last.key] == ["2026-12-28", "2027-01-03"])
    #expect(r.through == day("2027-01-02"))
    #expect(r.dayCount == 6)
}

@Test func monthStepsAcrossYears() {
    let back = range(.month, -1, today: "2027-01-15")
    #expect([back.first.key, back.last.key] == ["2026-12-01", "2026-12-31"])
    #expect(back.dayCount == 31)
    let now = range(.month, 0, today: "2027-01-15")
    #expect([now.first.key, now.last.key] == ["2027-01-01", "2027-01-31"])
    #expect(now.dayCount == 15)
    #expect(range(.month, -13, today: "2027-01-15").first.key == "2025-12-01")
}

@Test func leapFebruaryHas29Days() {
    let leap = range(.month, -1, today: "2028-03-10")
    #expect([leap.first.key, leap.last.key] == ["2028-02-01", "2028-02-29"])
    #expect(leap.dayCount == 29)
    #expect(range(.month, -1, today: "2027-03-10").last.key == "2027-02-28")
}

@Test func yearRange() {
    let now = range(.year, 0, today: "2026-12-21")
    #expect([now.first.key, now.last.key] == ["2026-01-01", "2026-12-31"])
    #expect(now.dayCount == 355)
    let back = range(.year, -1, today: "2026-12-21")
    #expect([back.first.key, back.last.key] == ["2025-01-01", "2025-12-31"])
    #expect(back.dayCount == 365)
    #expect(range(.year, -2, today: "2026-12-21").dayCount == 366)
}
