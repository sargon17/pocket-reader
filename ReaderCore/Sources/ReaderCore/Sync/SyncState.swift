import Foundation

/// One text of the phone's library as sync sees it: what `LibraryItem` holds.
public struct LocalBook: Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var author: String?
    /// `LibraryItem.length`, in UTF-16 units.
    public var length: Int
    public var position: Int
    public var opened: Date
    /// `LibraryItem.reading`: all that this phone read of it.
    public var read: Spent
    public var urls: [URL]

    public init(id: UUID, title: String, author: String? = nil, length: Int, position: Int = 0, opened: Date,
                read: Spent = Spent(), urls: [URL] = []) {
        self.id = id
        self.title = title
        self.author = author
        self.length = length
        self.position = position
        self.opened = opened
        self.read = read
        self.urls = urls
    }
}

/// A book on the server that is not on this phone. `content` is nil until some phone has uploaded its zip.
public struct RemoteBook: Equatable, Sendable {
    public var id: String
    public var title: String
    public var author: String?
    public var length: Int
    public var urls: [URL]
    public var content: ContentData?
}

/// What the app must do to its library. Each one is given again until the library shows it, so doing it twice or not
/// at all does no harm.
public enum SyncAction: Equatable, Sendable {
    /// Download the zip, unpack it, and add it under the id that `willAdd` gives.
    case fetch(RemoteBook)
    /// Pack the book and send it to `PUT /books/<bookID>/content`.
    case upload(UUID, bookID: String)
    /// Set the position. The resolved offset is in the text the app gave; `opened` is when the other phone had it open.
    case place(UUID, offset: Int, opened: Date)
    case rename(UUID, title: String, author: String?)
    /// Deleted on another device, or here and not finished: remove the book and its files.
    case delete(UUID)
}

/// What the other devices read, to add to what this phone shows. Nothing of it is saved in `days.json`.
public struct OtherDevices: Equatable, Sendable {
    /// Keyed by local UUID strings where the book is on this phone. `before` is included.
    public var log: ReadingLog
    /// By book on this phone: what to add to `LibraryItem.reading`'s units and seconds.
    public var totals: [UUID: Spent]
}

/// All that sync knows, saved as one sidecar file. A value with no side effects: the app gives it what the library
/// holds and what the server answered, saves it, and does what `actions` says.
///
/// Save it after every `mutating` call, before using what the call returned.
public struct SyncState: Codable, Equatable, Sendable {
    public internal(set) var user: String?
    public internal(set) var signedIn = false
    var device: String?
    var rev = 0
    /// The server has more pages.
    var more = false
    /// Since the sign-in not all of the server's records have come. Nothing is sent and nothing done until they have.
    var joining = false
    /// The books on this phone, by UUID string.
    var links: [String: Link] = [:]
    /// The book id of every UUID that was ever a book here, so that a deleted one stays the same book in the log.
    var ids: [String: String] = [:]
    /// Ids that are the same book as another (they share an article address), to the one that stands for them.
    var alias: [String: String] = [:]
    /// The key each book got first.
    var keys: [String: String] = [:]
    var books: [String: Known] = [:]
    var places: [String: Stamped] = [:]
    var marks: [String: Mark] = [:]
    /// What waits to be sent, by record.
    var outbox: [String: SyncRecord] = [:]
    var sentDays: [String: [String: Spent]] = [:]
    var sentDevice: DeviceData?
    /// What this phone read of books it no longer has, by their old UUID.
    var retired: [String: Spent] = [:]
    /// The other devices' days, by record id, and all they have read, by device.
    var days: [String: [String: Spent]] = [:]
    var devices: [String: DeviceData] = [:]
    var inherited: [Inherited] = []
    /// Records of kinds this app does not know, kept for a later one.
    var unknown: [String: SyncRecord] = [:]

    public init() {}

    struct Link: Codable, Equatable, Sendable {
        var id: String
        var title: String
        var author: String?
        var urls: [String]
        var length: Int
        /// The position that sync has taken in.
        var position = 0
        /// Told to the server, or found there, since the sign-in.
        var announced = false
        /// `willAdd` gave this UUID and the library has not shown it yet.
        var reserved = false
        /// Waiting to be removed from the library.
        var doomed: Doom?
        /// The `at` of the place that `position` reflects.
        var placeAt: Int?
        /// A place the app was told to set, and its `at`.
        var target: Int?
        var targetAt: Int?
        var rename: Name?
        var read = Spent()
    }

    enum Doom: String, Codable, Sendable { case here, there }
    struct Name: Codable, Equatable, Sendable { var title: String; var author: String? }
    struct Known: Codable, Equatable, Sendable { var data: BookData?; var deleted = false; var content: ContentData? }
    struct Stamped: Codable, Equatable, Sendable { var at: Int; var place: Place }
    /// The newest `at` and server `rev` seen for a record.
    struct Mark: Codable, Equatable, Sendable { var at: Int; var rev: Int }
    /// The numbers of the phone whose backup this one was restored from, as the backup had them. Log and totals are
    /// keyed by local UUID.
    struct Inherited: Codable, Equatable, Sendable {
        var device: String
        var log: ReadingLog
        var totals: [String: Spent]
    }

    // MARK: Account

    /// After `/auth/...` answered. Signing in never deletes: the books on the phone are sent as new, unless the server
    /// has them already. Another account than before starts from the books on the phone.
    public mutating func signIn(user: String) {
        if let old = self.user, old != user {
            rev = 0
            books = [:]; places = [:]; marks = [:]; outbox = [:]; days = [:]; devices = [:]; unknown = [:]; alias = [:]
            sentDays = [:]; sentDevice = nil
            for uuid in links.keys {
                links[uuid]?.position = 0
                links[uuid]?.placeAt = nil
            }
        }
        self.user = user
        signedIn = true
        joining = true
        more = false
        for uuid in links.keys {
            links[uuid]?.announced = false
            links[uuid]?.target = nil
            links[uuid]?.rename = nil
            if links[uuid]?.doomed == .there { links[uuid]?.doomed = nil }
        }
    }

    /// Keeps everything, to go on from here at the next sign-in.
    public mutating func signOut() { signedIn = false }

    // MARK: The round

    /// Whether another `update`, `request`, `receive` is worth making now.
    public var hasMore: Bool {
        signedIn && (joining || more || !outbox.isEmpty
            || links.values.contains { !$0.announced && !$0.reserved && $0.doomed == nil })
    }

    /// The next `POST /sync`, or nil when signed out or before the first `update`.
    public func request() -> SyncRequest? {
        guard signedIn, let device else { return nil }
        var changes: [SyncRecord] = []
        if !joining {
            let order = ["book": 0, "place": 1, "day": 2, "device": 3]
            var bytes = 0
            let waiting = outbox.values.sorted { (order[$0.kind] ?? 4, $0.key) < (order[$1.kind] ?? 4, $1.key) }
            for record in waiting {
                bytes += (try? JSONEncoder().encode(record).count) ?? 0
                // The server takes 500 changes and 1 MB.
                if changes.count == 500 || (bytes > 900_000 && !changes.isEmpty) { break }
                changes.append(record)
            }
        }
        return SyncRequest(since: rev, changes: changes, user: user, device: device)
    }

    /// The answer to `request`. A lost answer needs nothing: the same changes are sent again.
    public mutating func receive(_ response: SyncResponse, for request: SyncRequest) {
        guard signedIn, request.user == user, request.device == device else { return }
        for sent in request.changes where outbox[sent.key]?.at == sent.at { outbox[sent.key] = nil }
        for record in response.changes { apply(record) }
        if response.rev >= rev {
            rev = response.rev
            more = response.more
            if !more { joining = false }
        }
    }

    /// Books on the server that are not on this phone.
    public var remoteBooks: [RemoteBook] {
        books.keys.sorted().compactMap { id in
            guard canonical(id) == id, let known = books[id], !known.deleted, let data = known.data,
                  !links.values.contains(where: { canonical($0.id) == id }) else { return nil }
            return RemoteBook(id: id, title: data.title, author: data.author, length: data.length,
                              urls: (data.urls ?? []).compactMap(URL.init(string:)), content: known.content)
        }
    }

    // MARK: Ids

    func canonical(_ id: String) -> String { alias[id] ?? id }

    /// The canonical id first, then the ids that are the same book.
    func group(_ id: String) -> [String] {
        let main = canonical(id)
        return [main] + alias.filter { $0.value == main }.keys.sorted()
    }

    /// Of two books with one id, the one whose title and place are synced.
    func primary(_ id: String) -> String? {
        let main = canonical(id)
        return links.filter { canonical($0.value.id) == main && $0.value.doomed == nil }.keys.min()
    }

    /// Makes two ids one book. Every device picks the same one: the one the server has, else the lower.
    mutating func merge(_ a: String, _ b: String) {
        let a = canonical(a), b = canonical(b)
        guard a != b else { return }
        let sentA = (marks["book/\(a)"]?.rev ?? 0) > 0, sentB = (marks["book/\(b)"]?.rev ?? 0) > 0
        let winner = sentA == sentB ? min(a, b) : sentA ? a : b
        let loser = winner == a ? b : a
        alias[loser] = winner
        for (other, main) in alias where main == loser { alias[other] = winner }
        let neverSent = (marks["book/\(loser)"]?.rev ?? 0) == 0
        for uuid in links.keys where links[uuid]?.id == loser {
            links[uuid]?.id = winner
            if neverSent {
                links[uuid]?.position = 0
                links[uuid]?.placeAt = nil
            }
        }
        for uuid in ids.keys where ids[uuid] == loser { ids[uuid] = winner }
        if neverSent {
            for key in ["book/\(loser)", "place/\(loser)"] { outbox[key] = nil; marks[key] = nil }
            books[loser] = nil
            places[loser] = nil
        }
    }

    /// Puts a change in the queue, later than anything seen for its record.
    mutating func queue(_ kind: String, _ id: String, deleted: Bool = false, data: JSONValue, floor: Int) -> Int {
        var record = SyncRecord(kind: kind, id: id, at: floor, deleted: deleted, data: data)
        if let mark = marks[record.key] { record.at = max(floor, mark.at + 1) }
        outbox[record.key] = record
        marks[record.key] = Mark(at: record.at, rev: marks[record.key]?.rev ?? 0)
        return record.at
    }

    static func milliseconds(_ date: Date) -> Int { Int((date.timeIntervalSince1970 * 1000).rounded(.down)) }
}
