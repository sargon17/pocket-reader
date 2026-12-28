import Foundation

/// Reading by day and book. Each device sends its own numbers as totals; every device adds them all up.
extension SyncState {
    /// A sidecar with another device id than the Keychain's came with a backup of another phone: what `days.json` and the
    /// books hold stays that phone's, and this one starts from zero.
    mutating func adopt(_ device: String, _ present: [String: LocalBook], log: ReadingLog) {
        guard let old = self.device else { self.device = device; return }
        guard old != device else { return }
        for (uuid, item) in present { links[uuid]?.read = item.read }
        let own = ownLog(log)
        inherited.append(Inherited(device: old, log: own, totals: ownByBook(own, present: present)))
        self.device = device
        retired = [:]
        sentDays = [:]
        sentDevice = nil
        // All of the server again: the old phone's records are another device's now.
        rev = 0
        more = false
        joining = signedIn
        for uuid in links.keys {
            links[uuid]?.announced = false
            links[uuid]?.target = nil
        }
    }

    mutating func sendStats(_ log: ReadingLog, present: [String: LocalBook], now: Date) {
        guard let device else { return }
        let own = ownLog(log)
        for (day, byUUID) in own.byDay.sorted(by: { $0.key < $1.key }) {
            guard let books = byBook(byUUID, present: present), !books.isEmpty, books != sentDays[day] else { continue }
            _ = queue("day", "\(device)/\(day)", data: JSONValue(DayData(books: books)), floor: Self.milliseconds(now))
            sentDays[day] = books
        }
        var totals: [String: Spent] = [:]
        for (uuid, spent) in ownByBook(own, present: present).sorted(by: { $0.key < $1.key }) {
            if let id = ids[uuid] { totals[canonical(id), default: Spent()] += spent }
        }
        let data = DeviceData(before: own.before, totals: totals)
        if data != sentDevice, sentDevice != nil || data.before.isCounted || !data.totals.isEmpty {
            _ = queue("device", device, data: JSONValue(data), floor: Self.milliseconds(now))
            sentDevice = data
        }
    }

    /// All this phone read of each book, by UUID. For a book that is gone, the days may know more than the last look
    /// at it did.
    private func ownByBook(_ own: ReadingLog, present: [String: LocalBook]) -> [String: Spent] {
        var logged: [String: Spent] = [:]
        for (_, books) in own.byDay.sorted(by: { $0.key < $1.key }) {
            for (uuid, spent) in books where links[uuid] == nil && present[uuid] == nil { logged[uuid, default: Spent()] += spent }
        }
        var out = logged.merging(retired) { $0.atLeast($1) }
        for (uuid, item) in present where links[uuid] == nil { out[uuid] = item.read.beyond(inheritedTotal(uuid)) }
        for (uuid, link) in links where !link.reserved { out[uuid] = link.read.beyond(inheritedTotal(uuid)) }
        return out.filter { $0.value.isCounted }
    }

    /// Numbers by local UUID, as numbers by book id. Nil while one of the books has no key yet.
    private mutating func byBook(_ byUUID: [String: Spent], present: [String: LocalBook]) -> [String: Spent]? {
        var out: [String: Spent] = [:]
        for (uuid, spent) in byUUID.sorted(by: { $0.key < $1.key }) {
            let id: String
            if let known = ids[uuid] {
                id = canonical(known)
            } else if present[uuid] != nil {
                return nil
            } else {
                // Deleted before sync ever saw it: a book of its own that nobody has.
                id = BookKey.id("gone:\(uuid)")
                ids[uuid] = id
            }
            out[id, default: Spent()] += spent
        }
        return out
    }

    /// What the old phone had and the server does not, sent as the old phone's. Only upwards, and no later than what is
    /// there, so the old phone's own newer numbers still win if it lives on.
    mutating func sendInherited(_ present: [String: LocalBook]) {
        for old in inherited {
            for (day, byUUID) in old.log.byDay.sorted(by: { $0.key < $1.key }) {
                guard let books = byBook(byUUID, present: present) else { continue }
                let record = "\(old.device)/\(day)"
                let there = canonicalised(days[record] ?? [:])
                let merged = there.merging(books) { $0.atLeast($1) }
                guard merged != there else { continue }
                _ = queue("day", record, data: JSONValue(DayData(books: merged)), floor: 1)
                days[record] = merged
            }
            var totals: [String: Spent] = [:]
            for (uuid, spent) in old.totals.sorted(by: { $0.key < $1.key }) {
                if let id = ids[uuid] { totals[canonical(id), default: Spent()] += spent }
            }
            let there = devices[old.device] ?? DeviceData(before: Spent(), totals: [:])
            let merged = DeviceData(before: there.before.atLeast(old.log.before),
                                    totals: canonicalised(there.totals).merging(totals) { $0.atLeast($1) })
            if merged.before != there.before || merged.totals != canonicalised(there.totals) {
                _ = queue("device", old.device, data: JSONValue(merged), floor: 1)
                devices[old.device] = merged
            }
        }
    }

    private func canonicalised(_ books: [String: Spent]) -> [String: Spent] {
        var out: [String: Spent] = [:]
        for (id, spent) in books.sorted(by: { $0.key < $1.key }) { out[canonical(id), default: Spent()] += spent }
        return out
    }

    /// `days.json` without what came with a backup.
    func ownLog(_ log: ReadingLog) -> ReadingLog {
        guard !inherited.isEmpty else { return log }
        var taken = ReadingLog()
        for old in inherited { taken.add(old.log) }
        var own = ReadingLog(before: log.before.beyond(taken.before))
        for (day, books) in log.byDay {
            guard let date = Day(key: day) else { continue }
            for (book, spent) in books { own.add(spent.beyond(taken.byDay[day]?[book] ?? Spent()), book: book, on: date) }
        }
        return own
    }

    func inheritedTotal(_ uuid: String) -> Spent {
        inherited.reduce(Spent()) { $0 + ($1.totals[uuid] ?? Spent()) }
    }

    /// What the other devices read. Kept while signed out; left out for another account.
    public func others() -> OtherDevices {
        // The book on this phone, else the one it was, so that it stays one book in the log.
        var here: [String: String] = [:]
        for (uuid, id) in ids.sorted(by: { $0.key < $1.key }) where links[uuid] == nil {
            if here[canonical(id)] == nil { here[canonical(id)] = uuid }
        }
        for link in links.values { here[canonical(link.id)] = primary(link.id) ?? here[canonical(link.id)] }

        var log = ReadingLog()
        for (record, books) in days {
            let parts = record.split(separator: "/").map(String.init)
            guard parts.count == 2, parts[0] != device, let day = Day(key: parts[1]) else { continue }
            var already: [String: Spent] = [:]
            for old in inherited where old.device == parts[0] {
                for (uuid, spent) in old.log.byDay[parts[1]] ?? [:] {
                    if let id = ids[uuid] { already[canonical(id), default: Spent()] += spent }
                }
            }
            for (id, spent) in canonicalised(books) { log.add(spent.beyond(already[id] ?? Spent()), book: here[id] ?? id, on: day) }
        }

        var totals: [String: Spent] = [:]
        for (name, data) in devices where name != device {
            var before = data.before
            var books = canonicalised(data.totals)
            for old in inherited where old.device == name {
                before = before.beyond(old.log.before)
                for (uuid, spent) in old.totals {
                    if let id = ids[uuid] { books[canonical(id)] = books[canonical(id)]?.beyond(spent) }
                }
            }
            log.before += before
            for (id, spent) in books { totals[id, default: Spent()] += spent }
        }

        var byBook: [UUID: Spent] = [:]
        for (uuid, link) in links {
            if let key = UUID(uuidString: uuid), let spent = totals[canonical(link.id)], spent.isCounted { byBook[key] = spent }
        }
        return OtherDevices(log: log, totals: byBook)
    }
}

extension Spent {
    /// What is left of this after `other`, never below zero. Crumbs of floating point are nothing.
    func beyond(_ other: Spent) -> Spent {
        let rest = seconds - other.seconds
        return Spent(units: max(units - other.units, 0), seconds: rest > 0.001 ? rest : 0)
    }

    func atLeast(_ other: Spent) -> Spent { Spent(units: max(units, other.units), seconds: max(seconds, other.seconds)) }
}
