import Foundation

/// What the server says.
extension SyncState {
    mutating func apply(_ record: SyncRecord) {
        let key = record.key, rev = record.rev ?? 0
        // A record delivered again, or an older state of it.
        if let mark = marks[key], rev < mark.rev { return }
        if let waiting = outbox[key] {
            if waiting.at > record.at {
                marks[key]?.rev = rev
                return
            }
            outbox[key] = nil
        }
        marks[key] = Mark(at: record.at, rev: rev)
        let id = record.id
        switch record.kind {
        case "book":
            applyBook(record)
        case "content":
            books[id, default: Known()].content = record.deleted ? nil : record.data.decoded(ContentData.self)
        case "place":
            if let place = record.data.decoded(Place.self) { places[id] = Stamped(at: record.at, place: place) } else { unknown[key] = record }
        case "day":
            guard id.split(separator: "/").first.map(String.init) != device else { return }
            if let day = record.data.decoded(DayData.self) { days[id] = day.books } else { unknown[key] = record }
        case "device":
            guard id != device else { return }
            if let data = record.data.decoded(DeviceData.self) { devices[id] = data } else { unknown[key] = record }
        default:
            unknown[key] = record
        }
    }

    private mutating func applyBook(_ record: SyncRecord) {
        let id = record.id
        let data = record.data.decoded(BookData.self)
        guard record.deleted || data != nil else { unknown[record.key] = record; return }
        books[id, default: Known()].deleted = record.deleted
        if let data {
            books[id]?.data = data
            keys[id] = data.key
        }
        let here = links.keys.filter { group(links[$0]?.id ?? "").contains(id) }
        if record.deleted {
            // Signing in never deletes, and a book added here since is added again, not deleted.
            guard !joining else { return }
            for uuid in here where links[uuid]?.announced == true && links[uuid]?.doomed == nil { links[uuid]?.doomed = .there }
            return
        }
        for uuid in here {
            guard var link = links[uuid] else { continue }
            if link.doomed == .there { link.doomed = nil }
            if link.announced, let data, link.id == id {
                link.rename = data.title == link.title && data.author == link.author ? nil : Name(title: data.title, author: data.author)
            }
            links[uuid] = link
        }
        if let urls = data?.urls, let other = sharing(urls, besides: canonical(id)) { merge(id, other) }
    }
}
