import Foundation

/// What changed on this phone.
extension SyncState {
    /// Books that sync does not know yet. Make a key for each (`BookKey.make`, off the main actor) and `link` it.
    public func unlinked(_ books: [LocalBook]) -> [LocalBook] {
        signedIn ? books.filter { links[$0.id.uuidString] == nil } : []
    }

    public mutating func link(_ book: LocalBook, key: String) {
        let uuid = book.id.uuidString
        guard signedIn, links[uuid] == nil else { return }
        var id = BookKey.id(key)
        keys[id] = keys[id] ?? key
        let urls = book.urls.map(\.absoluteString)
        // A book that shares an article address with another is that one.
        if let other = sharing(urls, besides: canonical(id)) { merge(id, other) }
        id = canonical(id)
        ids[uuid] = id
        links[uuid] = Link(id: id, title: book.title, author: book.author, urls: urls, length: book.length, read: book.read)
    }

    /// A book here or on the server, alive, with one of these addresses.
    func sharing(_ urls: [String], besides id: String) -> String? {
        guard !urls.isEmpty else { return nil }
        let wanted = Set(urls)
        var found: [String] = links.values.filter { $0.doomed == nil && !wanted.isDisjoint(with: $0.urls) }.map(\.id)
        found += books.filter { !$0.value.deleted && !wanted.isDisjoint(with: $0.value.data?.urls ?? []) }.map(\.key)
        return found.map(canonical).filter { $0 != id }.min()
    }

    /// The user deletes a book. Call it and save before removing the book from the library. It does nothing when
    /// signed out: a book removed then comes back from the server.
    public mutating func deleting(_ book: LocalBook, now: Date) {
        let uuid = book.id.uuidString
        guard signedIn, let link = links[uuid] else { return }
        links[uuid]?.doomed = .here
        links[uuid]?.read = book.read
        // The same book under another UUID keeps it alive.
        guard primary(link.id) == nil else { return }
        let main = canonical(link.id)
        for id in group(link.id) where id == main || marks["book/\(id)"] != nil {
            _ = queue("book", id, deleted: true, data: .object([:]), floor: Self.milliseconds(now))
            books[id, default: Known()].deleted = true
        }
    }

    /// The UUID to add a fetched book under, or nil when it is no longer wanted. Call it when the zip is unpacked, save,
    /// and put the book in the library at once, with no `await` in between.
    public mutating func willAdd(_ bookID: String) -> UUID? {
        let id = canonical(bookID)
        guard signedIn, !joining, let known = books[id], !known.deleted, let data = known.data,
              !links.values.contains(where: { canonical($0.id) == id }) else { return nil }
        let uuid = UUID()
        ids[uuid.uuidString] = id
        links[uuid.uuidString] = Link(id: id, title: data.title, author: data.author, urls: data.urls ?? [], length: data.length,
                                      announced: true, reserved: true)
        return uuid
    }

    /// Takes in what the library holds now. Call it before `request` and `actions`, and at launch whenever the sidecar
    /// exists. `books` and `log` must be what was read from `library.json` and `days.json`, never an empty stand-in for
    /// a file that could not be read. `device` is the random id the Keychain keeps for this device only
    /// (`[A-Za-z0-9-]`, at most 64). `text` is asked only for books whose place is to be sent.
    public mutating func update(_ books: [LocalBook], log: ReadingLog, device: String, now: Date, text: (UUID) -> BookText?) {
        let present = Dictionary(books.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        adopt(device, present, log: log)
        guard signedIn else { return }
        for uuid in links.keys.sorted() {
            guard let item = present[uuid] else { drop(uuid); continue }
            links[uuid]?.read = item.read
            if links[uuid]?.reserved == true {
                links[uuid]?.reserved = false
                links[uuid]?.title = item.title
                links[uuid]?.author = item.author
                links[uuid]?.length = item.length
            }
        }
        guard !joining else { return }
        for uuid in links.keys.sorted() {
            guard let item = present[uuid], let link = links[uuid], link.doomed == nil, primary(link.id) == uuid else { continue }
            let first = !link.announced
            announce(uuid, item, now: now)
            sendPlace(uuid, item, first: first, now: now, text: text)
        }
        // A second copy of a book has nothing of its own to tell.
        for uuid in links.keys where present[uuid] != nil && links[uuid]?.doomed == nil { links[uuid]?.announced = true }
        sendStats(log, present: present, now: now)
        sendInherited(present)
    }

    /// The book is gone from the library. Its reading stays in the totals.
    private mutating func drop(_ uuid: String) {
        guard let link = links.removeValue(forKey: uuid) else { return }
        if link.reserved {
            ids[uuid] = nil
        } else {
            let own = link.read.beyond(inheritedTotal(uuid))
            if own.isCounted { retired[uuid] = own }
        }
    }

    private mutating func announce(_ uuid: String, _ item: LocalBook, now: Date) {
        guard var link = links[uuid] else { return }
        let known = books[canonical(link.id)]
        let urls = item.urls.map(\.absoluteString)
        var send = false
        if !link.announced {
            if let known, !known.deleted, let data = known.data {
                if data.title != item.title || data.author != item.author { link.rename = Name(title: data.title, author: data.author) }
                send = !Set(urls).isSubset(of: data.urls ?? [])
            } else {
                send = true
            }
            link.title = item.title
            link.author = item.author
        } else if let name = link.rename, name.title == item.title, name.author == item.author {
            link.title = item.title
            link.author = item.author
            link.rename = nil
        } else if item.title != link.title || item.author != link.author {
            link.title = item.title
            link.author = item.author
            link.rename = nil
            send = true
        } else if urls != link.urls {
            send = !Set(urls).isSubset(of: known?.data?.urls ?? [])
        }
        link.urls = urls
        link.announced = true
        links[uuid] = link
        if send { sendBook(link, length: item.length, now: now) }
    }

    private mutating func sendBook(_ link: Link, length: Int, now: Date) {
        let id = canonical(link.id)
        let old = books[id]?.data
        var urls = old?.urls ?? []
        for url in link.urls where !urls.contains(url) { urls.append(url) }
        urls = Array(urls.filter { $0.utf16.count <= 4096 }.prefix(32))
        // A title adopted from the server is not overwritten by the old local one.
        let name = link.rename ?? Name(title: link.title, author: link.author)
        let data = BookData(key: (keys[id] ?? old?.key ?? "").cut(to: 4096), title: name.title.cut(to: 2048), author: name.author?.cut(to: 1024),
                            length: length, urls: urls.isEmpty ? nil : urls, added: old?.added ?? Self.milliseconds(now))
        _ = queue("book", id, data: JSONValue(data), floor: Self.milliseconds(now))
        books[id, default: Known()].data = data
        books[id]?.deleted = false
    }

    /// The newest place of a book under any of its ids.
    func newestPlace(_ id: String) -> Stamped? {
        group(id).compactMap { places[$0] }.max { $0.at < $1.at }
    }

    private mutating func sendPlace(_ uuid: String, _ item: LocalBook, first: Bool, now: Date, text: (UUID) -> BookText?) {
        guard var link = links[uuid] else { return }
        defer { links[uuid] = link }
        if link.length != item.length {
            // A newer parser moved the place; the reader did not.
            link.length = item.length
            link.position = item.position
            link.target = nil
            return
        }
        if let target = link.target, item.position == target {
            link.position = target
            link.placeAt = link.targetAt
            link.target = nil
            return
        }
        guard item.position != link.position else { return }
        let best = newestPlace(link.id)
        var floor = max(Self.milliseconds(now), (best?.at ?? -1) + 1)
        if first {
            // The reader moved at some time before now; when the book was last open is the best guess.
            floor = min(Self.milliseconds(item.opened), Self.milliseconds(now))
            if let best, best.at >= floor {
                link.position = item.position
                link.placeAt = nil
                link.target = nil
                return
            }
        }
        guard let body = text(item.id) else { return }
        let place = Place(offset: item.position, in: body, opened: Self.milliseconds(item.opened))
        let id = canonical(link.id)
        let at = queue("place", id, data: JSONValue(place), floor: floor)
        places[id] = Stamped(at: at, place: place)
        link.position = item.position
        link.placeAt = at
        link.target = nil
    }

    /// The books whose text the next `update` and `actions` will ask for, so that the app can read them off the main
    /// actor first. Changes nothing.
    public func textsNeeded(_ books: [LocalBook], log: ReadingLog, device: String, now: Date) -> Set<UUID> {
        var needed: Set<UUID> = []
        var trial = self
        trial.update(books, log: log, device: device, now: now) { needed.insert($0); return nil }
        _ = trial.actions(books) { needed.insert($0); return nil }
        return needed
    }

    // MARK: Actions

    /// What the app must do now. Nothing until all of the server's pages have come.
    public mutating func actions(_ books: [LocalBook], text: (UUID) -> BookText?) -> [SyncAction] {
        guard signedIn, !joining, !more else { return [] }
        let present = Dictionary(books.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        var out: [SyncAction] = []
        for uuid in links.keys.sorted() {
            guard var link = links[uuid], let item = present[uuid] else { continue }
            if link.doomed != nil { out.append(.delete(item.id)); continue }
            guard link.announced, !link.reserved else { continue }
            if let name = link.rename {
                if name.title == item.title, name.author == item.author {
                    link.title = name.title
                    link.author = name.author
                    link.rename = nil
                } else if item.title == link.title, item.author == link.author {
                    out.append(.rename(item.id, title: name.title, author: name.author))
                }
            }
            let isPrimary = primary(link.id) == uuid
            // A position that `update` has not seen wins: it is sent next.
            if isPrimary, item.length == link.length, item.position == link.position || item.position == link.target,
               let best = newestPlace(link.id), best.at != link.placeAt, let body = text(item.id) {
                let offset = best.place.offset(in: body)
                if offset == item.position {
                    link.position = offset
                    link.placeAt = best.at
                    link.target = nil
                } else {
                    link.target = offset
                    link.targetAt = best.at
                    out.append(.place(item.id, offset: offset, opened: Date(timeIntervalSince1970: Double(best.place.opened) / 1000)))
                }
            }
            links[uuid] = link
            let id = canonical(link.id)
            if isPrimary, let known = self.books[id], !known.deleted, known.content == nil, outbox["book/\(id)"] == nil {
                out.append(.upload(item.id, bookID: id))
            }
        }
        // A book that has no key yet may be one of those to fetch.
        if unlinked(books).isEmpty {
            out += remoteBooks.filter { $0.content != nil }.map(SyncAction.fetch)
        }
        return out
    }
}

extension String {
    /// At most `units` UTF-16 units, never half a character.
    func cut(to units: Int) -> String {
        guard utf16.count > units else { return self }
        var out = ""
        var count = 0
        for character in self {
            count += character.utf16.count
            if count > units { break }
            out.append(character)
        }
        return out
    }
}
