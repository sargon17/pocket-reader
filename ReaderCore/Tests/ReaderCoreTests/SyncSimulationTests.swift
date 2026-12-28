import Foundation
import Testing
@testable import ReaderCore

/// The same numbers on every run (SplitMix64).
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}

private struct World {
    var random: Seeded
    let server = Server()
    var phones: [Phone] = []
    let works = (1...4).map { Work.numbered($0) }
        + [Work.numbered(5, urls: [URL(string: "https://a.example/five")!])]
    var library: [String: Work] { files(works) }
    /// All that was really read, by day and book key.
    var truth: [String: [String: Spent]] = [:]
    var restored = 0
    var done: [String: Int] = [:]

    init(seed: UInt64, phones count: Int) {
        random = Seeded(state: seed)
        server.page = chance(50) ? 3 : 500
        for n in 0..<count {
            let phone = Phone(server, "phone-\(n)")
            if chance(30) { phone.skew = Int.random(in: -20...20, using: &random) * minute }
            phones.append(phone)
            phone.signIn()
        }
    }

    mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }
    mutating func any(_ phone: Phone) -> LocalBook? { phone.books.randomElement(using: &random) }

    mutating func read(_ phone: Phone) {
        guard let book = any(phone), book.position < book.length else { return }
        let units = min(Int.random(in: 1...200, using: &random), book.length - book.position)
        let seconds = Double(Int.random(in: 1...600, using: &random)) / 10
        let work = works.first { $0.text == phone.texts[book.id] }!
        phone.read(book.id, units: units, seconds: seconds)
        truth[Day(server.now).key, default: [:]][BookKey.id(work.key), default: Spent()] += Spent(units: units, seconds: seconds)
        done["read", default: 0] += 1
    }

    mutating func jump(_ phone: Phone) {
        guard let book = any(phone) else { return }
        let places = [0, book.length, Int.random(in: 0...book.length, using: &random)]
        phone.jump(book.id, to: places.randomElement(using: &random)!)
        done["jump", default: 0] += 1
    }

    mutating func round(_ phone: Phone) {
        let loss: Phone.Loss = chance(10) ? .request : chance(15) ? .answer : .none
        let meanwhile = chance(15) ? Int.random(in: 0..<3, using: &random) : -1
        let exchange = phone.exchange(loss) {
            if meanwhile == 0 { read(phone) }
            if meanwhile == 1 { jump(phone) }
            if meanwhile == 2, let book = any(phone) { phone.delete(book.id) }
        }
        // The same answer delivered again.
        if let exchange, chance(10) { phone.state.receive(exchange.1, for: exchange.0); phone.save() }
        if chance(70) {
            for action in phone.actions() where chance(80) {
                let killed = chance(10)
                if killed { done["killed", default: 0] += 1 }
                phone.perform(action, library: library, killed: killed)
                if chance(10) { phone.update() }
            }
        }
    }

    /// A new phone takes over from another's backup; the old one is either lost or goes on.
    mutating func restore() {
        let n = Int.random(in: 0..<phones.count, using: &random)
        let old = phones[n]
        guard old.state.device != nil, old.state.signedIn else { return }
        old.update()
        restored += 1
        let new = Phone(server, "restored-\(restored)")
        new.books = old.books
        new.texts = old.texts
        new.log = old.log
        new.skew = old.skew
        new.state = try! JSONDecoder().decode(SyncState.self, from: old.saved)
        new.save()
        // The app calls `update` at launch, before anything is read.
        new.update()
        new.signIn()
        if chance(50), phones.count < 4 { phones.append(new) } else { phones[n] = new }
        done["restore", default: 0] += 1
    }

    mutating func step() {
        server.time += Int.random(in: 1...(chance(3) ? 30 * 60 * minute : 5 * minute), using: &random)
        let phone = phones.randomElement(using: &random)!
        switch Int.random(in: 0..<100, using: &random) {
        case 0..<10:
            phone.add(works.randomElement(using: &random)!)
            done["add", default: 0] += 1
        case 10..<28: read(phone)
        case 28..<36: jump(phone)
        case 36..<41:
            if let book = any(phone) { phone.delete(book.id); done["delete", default: 0] += 1 }
        case 41..<85:
            if phone.state.signedIn { round(phone) }
        case 85..<91:
            phone.restart()
            done["restart", default: 0] += 1
        case 91..<93: phone.signOut()
        case 93..<99:
            if !phone.state.signedIn { phone.signIn() }
        default: restore()
        }
    }

    /// Everyone comes online, until nothing changes.
    mutating func settle() {
        for phone in phones where !phone.state.signedIn { phone.signIn() }
        for _ in 0..<6 {
            for phone in phones {
                server.time += minute
                phone.sync(library)
            }
        }
    }

    func check(_ seed: UInt64) {
        let live = server.live("anna")
        let onServer = Set(server.accounts["anna"]?.files.keys ?? [:].keys)
        let held = Set(phones.flatMap { phone in phone.books.map { BookKey.id(work(phone, $0).key) } })
        // A live book that no phone holds was never uploaded.
        #expect(Set(live).subtracting(held).isDisjoint(with: onServer) && held.isSubset(of: live), "seed \(seed)")
        let expected = live.filter { held.contains($0) && onServer.contains($0) }

        var positions: [String: Set<Int>] = [:]
        for phone in phones {
            let mine = phone.books.map { BookKey.id(work(phone, $0).key) }.sorted()
            #expect(mine == expected, "books of \(phone.device), seed \(seed)")
            for book in phone.books { positions[work(phone, book).key, default: []].insert(book.position) }
            #expect(phone.state.outbox.isEmpty, "seed \(seed)")

            let shown = phone.shown
            #expect(Set(shown.byDay.keys) == Set(truth.keys), "days of \(phone.device), seed \(seed)")
            for (day, books) in truth {
                var seen: [String: Spent] = [:]
                for (uuid, spent) in shown.byDay[day] ?? [:] { seen[phone.state.ids[uuid] ?? uuid, default: Spent()] += spent }
                matches(seen, books, "\(phone.device) on \(day), seed \(seed)")
            }
        }
        for (key, places) in positions { #expect(places.count == 1, "places of \(key): \(places), seed \(seed)") }

        // All devices' records add up to what was read, by book.
        var totals: [String: Spent] = [:]
        for record in (server.accounts["anna"]?.records.values).map(Array.init) ?? [] where record.kind == "device" {
            for (book, spent) in record.data.decoded(DeviceData.self)!.totals { totals[book, default: Spent()] += spent }
        }
        var read: [String: Spent] = [:]
        for books in truth.values { for (book, spent) in books { read[book, default: Spent()] += spent } }
        matches(totals, read, "totals, seed \(seed)")
    }

    /// Every unit and second is there once. A book that was read and deleted before sync ever saw it has no key, so
    /// its reading may stand under an id of its own.
    private func matches(_ seen: [String: Spent], _ read: [String: Spent], _ what: String) {
        #expect(same(seen.values.reduce(Spent(), +), read.values.reduce(Spent(), +)), "\(what): \(seen) for \(read)")
        let ids = Set(works.map { BookKey.id($0.key) })
        for (id, spent) in seen where ids.contains(id) {
            let real = read.first { $0.key == id }?.value ?? Spent()
            #expect(spent.units <= real.units && spent.seconds <= real.seconds + 0.01, "\(what): \(spent) over \(real)")
        }
    }

    private func work(_ phone: Phone, _ book: LocalBook) -> Work { works.first { $0.text == phone.texts[book.id] }! }
}

private let seeds: [UInt64] = Array(1...60)

@Test(arguments: seeds) func phonesComeToTheSameLibrary(seed: UInt64) {
    var world = World(seed: seed, phones: seed % 2 == 0 ? 2 : 3)
    for _ in 0..<400 { world.step() }
    world.settle()
    world.check(seed)
    #expect(["read", "jump", "delete", "restart"].allSatisfy { world.done[$0, default: 0] > 0 }, "seed \(seed): \(world.done)")
}
