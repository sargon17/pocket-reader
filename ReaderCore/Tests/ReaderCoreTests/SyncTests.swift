import Foundation
import Testing
@testable import ReaderCore

private let one = Work.numbered(1), two = Work.numbered(2)
private let zips = files([one, two])
private func id(_ work: Work) -> String { BookKey.id(work.key) }

private func pair() -> (Server, Phone, Phone) {
    let server = Server()
    let a = Phone(server, "phone-a"), b = Phone(server, "phone-b")
    a.signIn()
    b.signIn()
    return (server, a, b)
}

private func later(_ server: Server) { server.time += minute }

@Test func aPhoneThatNeverSignsInIsNotTouched() {
    let server = Server(), phone = Phone(server, "phone-a")
    let book = phone.add(one)
    phone.read(book, units: 100)
    phone.update()
    #expect(phone.state.request() == nil)
    #expect(phone.actions().isEmpty)
    #expect(phone.state.unlinked(phone.books).isEmpty)
    phone.delete(book)
    var empty = SyncState()
    empty.update([], log: ReadingLog(), device: "phone-a", now: Date()) { _ in nil }
    #expect(!empty.hasMore && empty.request() == nil)
    // Only the device id is noted; the app writes no file before a sign-in.
    empty.device = nil
    #expect(empty == SyncState())
}

@Test func booksPlacesAndStatsReachTheOtherPhone() {
    let (server, a, b) = pair()
    let book = a.add(one)
    a.read(book, units: 700, seconds: 60)
    a.sync(zips)
    later(server)
    b.sync(zips)
    #expect(b.book(one)?.title == "Work 1")
    #expect(b.book(one)?.position == 700)
    #expect(b.shown.allTime == Spent(units: 700, seconds: 60))
    #expect(b.total(one) == Spent(units: 700, seconds: 60))
    // Keyed by the book on this phone.
    #expect(b.shown.byDay.values.first?.keys.first == b.book(one)?.id.uuidString)

    b.read(b.book(one)!.id, units: 100, seconds: 10)
    b.sync(zips)
    a.sync(zips)
    #expect(a[book]?.position == 800)
    #expect(a.shown.allTime == Spent(units: 800, seconds: 70))
    #expect(a.total(one) == Spent(units: 800, seconds: 70))
    // Backwards too.
    later(server)
    a.jump(book, to: 0)
    a.sync(zips)
    b.sync(zips)
    #expect(b.book(one)?.position == 0)
}

@Test func sendingTwiceAndLostAnswersChangeNothing() {
    let (server, a, b) = pair()
    a.sync(zips)
    let book = a.add(one)
    a.read(book, units: 300)
    a.exchange(.answer)
    let stored = server.accounts["anna"]!
    a.exchange(.answer)
    a.exchange(.request)
    #expect(server.accounts["anna"]!.records == stored.records)
    a.sync(zips)
    #expect(a.state.outbox.isEmpty)
    let again = a.exchange()!
    a.state.receive(again.1, for: again.0)
    a.state.receive(again.1, for: again.0)
    b.sync(zips)
    b.sync(zips)
    #expect(b.books.count == 1 && b.book(one)?.position == 300)
    #expect(b.shown.allTime.units == 300)
}

@Test func anOldAnswerDoesNotBringBackAnOldPlace() {
    let (server, a, b) = pair()
    let book = a.add(one)
    a.read(book, units: 100)
    a.sync(zips)
    b.sync(zips)
    later(server)
    b.read(b.book(one)!.id, units: 100)
    b.sync(zips)
    let old = a.exchange()!
    later(server)
    a.jump(book, to: 50)
    a.sync(zips)
    a.state.receive(old.1, for: old.0)
    a.sync(zips)
    #expect(a[book]?.position == 50)
}

@Test func aMoveWhileARequestIsInFlightIsNotLost() {
    let (server, a, b) = pair()
    let book = a.add(one)
    a.sync(zips)
    b.sync(zips)
    later(server)
    b.jump(b.book(one)!.id, to: 500)
    b.sync(zips)
    later(server)
    a.exchange(between: { a.jump(book, to: 900) })
    a.sync(zips)
    b.sync(zips)
    #expect(a[book]?.position == 900)
    #expect(b.book(one)?.position == 900)
}

@Test func deletingGoesEverywhereAndKeepsTheStats() {
    let (server, a, b) = pair()
    let book = a.add(one)
    a.read(book, units: 400)
    a.sync(zips)
    b.sync(zips)
    later(server)
    b.read(b.book(one)!.id, units: 50)
    b.delete(b.book(one)!.id)
    b.sync(zips)
    a.sync(zips)
    #expect(a.books.isEmpty && b.books.isEmpty)
    #expect(a.state.remoteBooks.isEmpty)
    #expect(server.accounts["anna"]!.files.isEmpty)
    #expect(a.shown.allTime.units == 450 && b.shown.allTime.units == 450)
    // The book stays one book in the log, under the UUID it had here.
    #expect(a.shown.byDay.values.first?.keys.sorted() == [book.uuidString])

    later(server)
    let again = a.add(one)
    a.sync(zips)
    b.sync(zips)
    #expect(b.book(one) != nil)
    #expect(server.accounts["anna"]!.files.count == 1)
    // The place is still there, as far as it was sent, and so is what the other phone read.
    #expect(a[again]?.position == 400)
    a.sync(zips)
    #expect(a.total(one).units == 50)
    #expect(server.accounts["anna"]!.records["device/phone-a"]?.data.decoded(DeviceData.self)?.totals[id(one)]?.units == 400)
    #expect(a.shown.allTime.units == 450 && b.shown.allTime.units == 450)
}

@Test func signingInNeverDeletes() {
    let (server, a, b) = pair()
    a.add(one)
    a.sync(zips)
    b.sync(zips)
    a.signOut()
    later(server)
    b.delete(b.book(one)!.id)
    b.sync(zips)
    a.sync(zips)
    #expect(a.books.count == 1)
    a.signIn()
    a.sync(zips)
    b.sync(zips)
    #expect(a.books.count == 1 && b.books.count == 1)
    #expect(server.live("anna") == [id(one)])
}

@Test func theSameBookOnTwoPhonesAtSignInIsOneAndTheNewerPlaceWins() {
    let server = Server()
    let a = Phone(server, "phone-a"), b = Phone(server, "phone-b")
    let early = b.add(one)
    b.read(early, units: 100)
    later(server)
    let late = a.add(one)
    a.read(late, units: 900)
    a.signIn()
    a.sync(zips)
    b.signIn()
    b.sync(zips)
    a.sync(zips)
    #expect(a.books.count == 1 && b.books.count == 1)
    #expect(a[late]?.position == 900 && b[early]?.position == 900)
    #expect(a.total(one).units == 1000 && b.total(one).units == 1000)
}

@Test func killedBetweenTheTwoSavesTheAppAsksAgain() {
    let (server, a, b) = pair()
    let book = a.add(one)
    a.read(book, units: 200)
    a.sync(zips)

    repeat { b.exchange() } while b.state.hasMore
    guard case .fetch = b.actions().first else { Issue.record("nothing to fetch"); return }
    b.perform(b.actions()[0], library: zips, killed: true)
    #expect(b.books.isEmpty)
    b.sync(zips)
    #expect(b.books.count == 1 && b.book(one)?.position == 200)

    later(server)
    a.read(book, units: 10)
    a.sync(zips)
    b.exchange()
    b.perform(b.actions()[0], library: zips, killed: true)
    #expect(b.book(one)?.position == 200)
    b.sync(zips)
    a.sync(zips)
    #expect(b.book(one)?.position == 210 && a[book]?.position == 210)

    later(server)
    a.delete(book)
    a.sync(zips)
    b.exchange()
    b.perform(b.actions()[0], library: zips, killed: true)
    #expect(b.books.count == 1)
    b.sync(zips)
    #expect(b.books.isEmpty && server.live("anna").isEmpty)
}

@Test func killedAfterDeletingWasSavedTheBookIsStillDeleted() {
    let (server, a, _) = pair()
    let book = a.add(one)
    a.sync(zips)
    a.state.deleting(a[book]!, now: a.now)
    a.save()
    a.restart()
    #expect(a.books.count == 1)
    a.sync(zips)
    #expect(a.books.isEmpty && server.live("anna").isEmpty)
}

@Test func recordsInAnyOrder() {
    let (server, a, b) = pair()
    let book = a.add(one)
    a.read(book, units: 120)
    a.sync(zips)
    // The place, the day and the file before the book.
    var records = server.accounts["anna"]!.records.values.sorted { $0.rev! > $1.rev! }
    records.removeAll { $0.kind == "book" }
    let request = b.exchange()!.0
    var fresh = SyncState()
    fresh.signIn(user: "anna")
    fresh.update([], log: ReadingLog(), device: "phone-b", now: b.now) { _ in nil }
    let ask = fresh.request()!
    fresh.receive(SyncResponse(rev: 2, more: true, changes: records), for: ask)
    #expect(fresh.actions([]) { _ in nil }.isEmpty)
    #expect(fresh.others().log.allTime.units == 120)
    let rest = fresh.request()!
    fresh.receive(SyncResponse(rev: server.accounts["anna"]!.rev, more: false,
                               changes: [server.accounts["anna"]!.records["book/\(id(one))"]!]), for: rest)
    guard case .fetch(let remote) = fresh.actions([], text: { _ in nil }).first else { Issue.record("no book"); return }
    #expect(remote.content != nil && request.changes.isEmpty)
    let uuid = fresh.willAdd(remote.id)!
    let added = LocalBook(id: uuid, title: remote.title, length: one.text.utf16.count, opened: b.now)
    fresh.update([added], log: ReadingLog(), device: "phone-b", now: b.now) { _ in BookText(one.text) }
    #expect(fresh.actions([added]) { _ in BookText(one.text) }.contains { if case .place(uuid, 120, _) = $0 { true } else { false } })
    #expect(fresh.others().log.byDay.values.first?.keys.first == uuid.uuidString)
}

@Test func kindsFromTheFutureAreKeptOutOfTheWay() {
    let (server, a, _) = pair()
    server.accounts["anna"] = Server.Account(rev: 2, records: [
        "shelf/x": SyncRecord(kind: "shelf", id: "x", at: 1, rev: 1, data: .object(["n": .int(1)])),
        "place/y": SyncRecord(kind: "place", id: "y", at: 1, rev: 2, data: .string("another form"))
    ])
    a.sync(zips)
    #expect(a.state.unknown.count == 2)
    a.restart()
    #expect(a.state.unknown.count == 2 && a.actions().isEmpty)
}

@Test func aSlowClockDoesNotLose() {
    let (server, a, b) = pair()
    b.skew = -60 * minute
    let book = a.add(one)
    a.read(book, units: 100)
    a.sync(zips)
    b.sync(zips)
    b.jump(b.book(one)!.id, to: 40)
    b.sync(zips)
    a.sync(zips)
    #expect(a[book]?.position == 40)
    // A fast one is set to the server's time and does not stay ahead.
    b.skew = 60 * minute
    b.jump(b.book(one)!.id, to: 60)
    b.sync(zips)
    a.sync(zips)
    later(server)
    a.jump(book, to: 80)
    a.sync(zips)
    b.sync(zips)
    #expect(b.book(one)?.position == 80 && a[book]?.position == 80)
}

@Test func aNewerParserMovesThePlaceWithoutSayingSo() {
    let (server, a, b) = pair()
    let book = a.add(one)
    a.read(book, units: 300)
    a.sync(zips)
    b.sync(zips)
    let stored = server.accounts["anna"]!.records["place/\(id(one))"]!
    let upgraded = "A new first line.\n" + one.text
    let mine = b.book(one)!.id
    b.texts[mine] = upgraded
    b.books[0].length = upgraded.utf16.count
    b.books[0].position = 318
    b.sync(zips)
    #expect(server.accounts["anna"]!.records["place/\(id(one))"] == stored)
    later(server)
    a.jump(book, to: one.text.utf16.count)
    a.sync(zips)
    b.sync(zips)
    #expect(b[mine]?.position == upgraded.utf16.count)
    #expect(b.books.count == 1)
}

@Test func titlesFollowTheLastChange() {
    let (server, a, b) = pair()
    let book = a.add(one)
    a.sync(zips)
    b.sync(zips)
    later(server)
    a.books[0].title = "Renamed"
    a.sync(zips)
    b.sync(zips)
    #expect(b.book(one)?.title == "Renamed")
    later(server)
    b.books[0].title = "Again"
    b.sync(zips)
    a.sync(zips)
    #expect(a[book]?.title == "Again")
}

@Test func articlesThatShareAnAddressAreOneBook() {
    let x = URL(string: "https://a.example/x")!, y = URL(string: "https://a.example/y")!
    let first = Work(title: "Article", text: one.text, urls: [x])
    var second = first
    second.urls = [x, y]
    let both = files([first])
    // One after the other.
    var (server, a, b) = pair()
    a.add(first)
    a.sync(both)
    b.add(second)
    b.sync(both)
    a.sync(both)
    #expect(a.books.count == 1 && b.books.count == 1 && server.live("anna").count == 1)
    // Both sent before either heard of the other.
    (server, a, b) = pair()
    a.sync(both)
    b.sync(both)
    let mine = a.add(first)
    let theirs = b.add(second)
    a.exchange(.answer)
    b.exchange(.answer)
    a.sync(both)
    b.sync(both)
    later(server)
    a.read(mine, units: 100)
    a.sync(both)
    b.sync(both)
    #expect(a.books.count == 1 && b.books.count == 1)
    #expect(b[theirs]?.position == 100)
    #expect(b.total(first).units == 100)
    // Deleting it deletes both ids.
    later(server)
    a.delete(mine)
    a.sync(both)
    b.sync(both)
    #expect(b.books.isEmpty && server.live("anna").isEmpty)
}

@Test func anotherAccountStartsFromTheBooksOnThePhone() {
    let (server, a, b) = pair()
    let book = a.add(one)
    a.read(book, units: 100)
    a.sync(zips)
    b.sync(zips)
    b.read(b.book(one)!.id, units: 20)
    b.sync(zips)
    a.sync(zips)
    #expect(a.shown.allTime.units == 120)
    a.signOut()
    #expect(a.shown.allTime.units == 120)
    later(server)
    a.signIn("bruno")
    #expect(a.shown.allTime.units == 100)
    a.sync(zips)
    #expect(server.live("bruno") == [id(one)])
    #expect(server.accounts["bruno"]!.records["device/phone-a"]?.data.decoded(DeviceData.self)?.totals[id(one)]?.units == 100)
    #expect(a.shown.allTime.units == 100 && a[book]?.position == 120)
    // And back again, counting nothing twice.
    a.signIn()
    a.sync(zips)
    b.sync(zips)
    #expect(a.shown.allTime.units == 120 && b.shown.allTime.units == 120)
}

@Test(arguments: [true, false]) func aPhoneRestoredFromABackupCountsNothingTwice(oldPhoneLivesOn: Bool) {
    let (server, a, b) = pair()
    let book = a.add(one)
    a.read(book, units: 100)
    a.sync(zips)
    // Read and not yet sent when the backup is made.
    a.read(book, units: 30)
    a.update()
    let c = Phone(server, "phone-c")
    c.books = a.books
    c.texts = a.texts
    c.log = a.log
    c.state = try! JSONDecoder().decode(SyncState.self, from: a.saved)
    c.save()
    if oldPhoneLivesOn { a.sync(zips) }
    c.signIn()
    c.sync(zips)
    b.sync(zips)
    #expect(c.shown.allTime.units == 130 && b.shown.allTime.units == 130)
    #expect(c.total(one).units == 130 && b.total(one).units == 130)
    later(server)
    c.read(book, units: 5)
    c.sync(zips)
    b.sync(zips)
    #expect(c.shown.allTime.units == 135 && b.shown.allTime.units == 135)
    #expect(c.total(one).units == 135 && b.total(one).units == 135)
    #expect(server.accounts["anna"]!.records["device/phone-c"]?.data.decoded(DeviceData.self)?.totals[id(one)]?.units == 5)
    if oldPhoneLivesOn {
        a.read(book, units: 7)
        a.sync(zips)
        c.sync(zips)
        b.sync(zips)
        #expect(c.shown.allTime.units == 142 && b.shown.allTime.units == 142 && a.shown.allTime.units == 142)
        #expect(c.total(one).units == 142 && a.total(one).units == 142)
    }
}

@Test func onlyChangedDaysAreSent() {
    let (server, a, _) = pair()
    let book = a.add(one)
    a.log.add(Spent(units: 5, seconds: 5), book: book.uuidString, on: Day(key: "2026-01-01")!)
    a.sync(zips)
    a.read(book, units: 10)
    let sent = a.exchange()!.0.changes
    #expect(sent.filter { $0.kind == "day" }.map(\.id) == ["phone-a/\(Day(server.now).key)"])
    #expect(a.exchange()!.0.changes.isEmpty)
}

@Test func manyChangesAndPagesGoInPieces() {
    let (server, a, b) = pair()
    server.page = 100
    a.sync()
    for n in 0..<1200 {
        let day = Day(key: "2020-01-01")!.adding(days: n)
        a.log.add(Spent(units: 1, seconds: 1), book: UUID().uuidString, on: day)
    }
    let first = a.exchange()!.0
    #expect(first.changes.count == 500)
    a.sync()
    b.sync()
    #expect(b.shown.allTime.units == 1200)
}

@Test func aDeletionWithoutDataAndShortPagesAreTaken() throws {
    let (server, a, b) = pair()
    a.add(one)
    a.add(two)
    a.sync(zips)
    b.sync(zips)
    later(server)
    // The server keeps no data for a deletion that sends none, and may cut a page anywhere.
    var account = server.accounts["anna"]!
    account.rev += 1
    account.records["book/\(id(one))"] = SyncRecord(kind: "book", id: id(one), at: server.time, rev: account.rev,
                                                    deleted: true, data: .object([:]))
    server.accounts["anna"] = account
    server.page = 1
    b.sync(zips)
    #expect(b.books.count == 1 && b.book(two) != nil)
    #expect(b.state.remoteBooks.isEmpty && b.state.unknown.isEmpty)
}

/// The app takes a new device id when it signs in without a sidecar (`Sync.signedIn`): this is why.
@Test func aPhoneInstalledAgainKeepsWhatItReadBefore() {
    let (server, a, b) = pair()
    a.read(a.add(one), units: 100)
    a.sync(zips)
    let again = Phone(server, "phone-a-again")
    again.signIn()
    again.sync(zips)
    #expect(again.shown.allTime.units == 100 && again.total(one).units == 100)
    again.read(again.book(one)!.id, units: 20)
    again.sync(zips)
    b.sync(zips)
    #expect(again.shown.allTime.units == 120 && b.shown.allTime.units == 120 && b.total(one).units == 120)
}

/// `sync.json` as the first version writes it. A field added later must be optional, or phones lose their sidecar.
@Test func theFirstSidecarStaysReadable() throws {
    let old = #"""
    {"user":"anna","signedIn":true,"device":"phone-a","rev":7,"more":false,"joining":false,
     "links":{"U1":{"id":"b1","title":"T","author":"A","urls":[],"length":100,"position":5,"announced":true,"reserved":false,
       "doomed":"here","placeAt":3,"target":6,"targetAt":4,"rename":{"title":"N"},"read":{"units":5,"seconds":2}}},
     "ids":{"U1":"b1"},"alias":{"b2":"b1"},"keys":{"b1":"text:x"},
     "books":{"b1":{"data":{"key":"text:x","title":"T","length":100,"added":1},"deleted":false,"content":{"sha256":"aa","bytes":9}}},
     "places":{"b1":{"at":3,"place":{"offset":5,"length":100,"text":"cc","before":"a","after":"b","opened":2}}},
     "marks":{"book/b1":{"at":1,"rev":2}},
     "outbox":{"book/b1":{"kind":"book","id":"b1","at":1,"deleted":true,"data":{}}},
     "sentDays":{"2026-01-02":{"b1":{"units":5,"seconds":2}}},"sentDevice":{"before":{"units":0,"seconds":0},"totals":{}},
     "retired":{},"days":{"d/2026-01-02":{"b1":{"units":1,"seconds":1}}},"devices":{"d":{"before":{"units":0,"seconds":0},"totals":{}}},
     "inherited":[{"device":"o","log":{"days":{},"before":{"units":0,"seconds":0}},"totals":{}}],"unknown":{}}
    """#
    let state = try JSONDecoder().decode(SyncState.self, from: Data(old.utf8))
    #expect(state.links["U1"]?.target == 6 && state.books["b1"]?.content?.bytes == 9 && state.inherited.count == 1)
}
