import Foundation
import Testing
@testable import ReaderCore

let minute = 60_000

/// The server of docs/Sync.md, in memory, for one account at a time.
final class Server {
    struct Account {
        var rev = 0
        var records: [String: SyncRecord] = [:]
        var files: [String: ContentData] = [:]
    }
    var accounts: [String: Account] = [:]
    var time = 1_800_000_000_000
    var page = 500

    var now: Date { Date(timeIntervalSince1970: Double(time) / 1000) }

    func sync(_ request: SyncRequest, user: String) -> SyncResponse {
        struct Body: Decodable { var since: Int; var changes: [SyncRecord] }
        let bytes = try! JSONEncoder().encode(request)
        let body = try! JSONDecoder().decode(Body.self, from: bytes)
        #expect(body.changes.count <= 500)
        #expect(bytes.count <= 1_000_000)
        var account = accounts[user] ?? Account()
        var kept: [String] = []
        for var change in body.changes {
            let key = "\(change.kind)/\(change.id)"
            var clamped = false
            if change.at > time + 5 * minute { change.at = time; clamped = true }
            if let old = account.records[key], old.at >= change.at || (clamped && old.data == change.data && old.deleted == change.deleted) {
                kept.append(key)
                continue
            }
            account.rev += 1
            change.rev = account.rev
            account.records[key] = change
            if change.kind == "book", change.deleted {
                account.files[change.id] = nil
                if var content = account.records["content/\(change.id)"], !content.deleted {
                    account.rev += 1
                    content.rev = account.rev
                    content.at = max(time, content.at + 1)
                    content.deleted = true
                    account.records["content/\(change.id)"] = content
                }
            }
        }
        accounts[user] = account
        let newer = account.records.values.filter { $0.rev! > body.since }.sorted { $0.rev! < $1.rev! }
        let sent = Array(newer.prefix(page))
        let more = sent.count < newer.count
        var all = Dictionary(uniqueKeysWithValues: sent.map { ("\($0.kind)/\($0.id)", $0) })
        for key in kept { all[key] = account.records[key] }
        let response = SyncResponse(rev: more ? sent.last!.rev! : max(account.rev, body.since), more: more,
                                    changes: all.values.sorted { $0.rev! < $1.rev! })
        return try! JSONDecoder().decode(SyncResponse.self, from: JSONEncoder().encode(response))
    }

    func upload(_ id: String, user: String, content: ContentData) {
        guard var account = accounts[user], let book = account.records["book/\(id)"], !book.deleted, account.files[id] == nil else { return }
        account.files[id] = content
        account.rev += 1
        let at = max(time, (account.records["content/\(id)"]?.at ?? 0) + 1)
        account.records["content/\(id)"] = SyncRecord(kind: "content", id: id, at: at, rev: account.rev, data: JSONValue(content))
        accounts[user] = account
    }

    func live(_ user: String) -> [String] {
        (accounts[user]?.records.values.filter { $0.kind == "book" && !$0.deleted }.map(\.id) ?? []).sorted()
    }
}

/// A book outside any phone: what two phones import from the same file.
struct Work {
    var title: String
    var text: String
    var urls: [URL] = []
    var key: String { urls.last.map(BookKey.url) ?? BookKey.text(text) }

    static func numbered(_ n: Int, urls: [URL] = []) -> Work {
        Work(title: "Work \(n)", text: (0..<40).map { "Line \($0) of work \(n) says word\($0 * n) and then stops." }.joined(separator: "\n"),
             urls: urls)
    }
}

/// An app as the sync state expects it to behave. `library.json` and `days.json` are `books` and `log`; the sidecar is
/// `saved`, written after every change of the state.
final class Phone {
    let server: Server
    var device: String
    var user = "anna"
    var books: [LocalBook] = []
    var texts: [UUID: String] = [:]
    var log = ReadingLog()
    var state = SyncState()
    private(set) var saved = Data()
    /// How far the clock is wrong.
    var skew = 0

    var now: Date { Date(timeIntervalSince1970: Double(server.time + skew) / 1000) }

    init(_ server: Server, _ device: String) {
        self.server = server
        self.device = device
        save()
    }

    func save() { saved = try! JSONEncoder().encode(state) }
    /// The app is killed and starts again from what is on disk.
    func restart() { state = try! JSONDecoder().decode(SyncState.self, from: saved) }

    func signIn(_ user: String = "anna") {
        self.user = user
        state.signIn(user: user)
        save()
    }

    func signOut() {
        state.signOut()
        save()
    }

    @discardableResult
    func add(_ work: Work) -> UUID {
        if let old = books.first(where: { texts[$0.id] == work.text }) { return old.id }
        let id = UUID()
        texts[id] = work.text
        books.insert(LocalBook(id: id, title: work.title, length: work.text.utf16.count, opened: now, urls: work.urls), at: 0)
        return id
    }

    subscript(_ id: UUID) -> LocalBook? { books.first { $0.id == id } }
    func book(_ work: Work) -> LocalBook? { books.first { texts[$0.id] == work.text } }

    private func change(_ id: UUID, _ body: (inout LocalBook) -> Void) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        body(&books[i])
    }

    /// Reads on by the voice: the place moves and the units count.
    func read(_ id: UUID, units: Int, seconds: Double = 30) {
        change(id) { book in
            let step = min(units, book.length - book.position)
            guard step > 0 else { return }
            book.position += step
            book.opened = now
            book.read += Spent(units: step, seconds: seconds)
            log.add(Spent(units: step, seconds: seconds), book: id.uuidString, on: Day(server.now))
        }
    }

    func jump(_ id: UUID, to offset: Int) {
        change(id) { $0.position = offset; $0.opened = now }
    }

    func delete(_ id: UUID) {
        guard let book = self[id] else { return }
        state.deleting(book, now: now)
        save()
        remove(id)
    }

    func remove(_ id: UUID) {
        books.removeAll { $0.id == id }
        texts[id] = nil
    }

    /// The engine must ask only for what `textsNeeded` said.
    private func text(_ id: UUID, _ needed: Set<UUID>) -> BookText? {
        #expect(needed.contains(id))
        return texts[id].map(BookText.init)
    }

    // MARK: A round

    func update() {
        for book in state.unlinked(books) {
            let key = book.urls.last.map(BookKey.url) ?? BookKey.text(texts[book.id]!)
            state.link(book, key: key)
        }
        let needed = state.textsNeeded(books, log: log, device: device, now: now)
        state.update(books, log: log, device: device, now: now) { text($0, needed) }
        save()
    }

    /// One request to the server. `drop` loses the request or the answer; `between` is what the user does meanwhile.
    enum Loss { case none, request, answer }

    @discardableResult
    func exchange(_ loss: Loss = .none, between: () -> Void = {}) -> (SyncRequest, SyncResponse)? {
        update()
        guard let request = state.request() else { return nil }
        if loss == .request { return nil }
        let response = server.sync(request, user: user)
        between()
        if loss == .answer { return nil }
        state.receive(response, for: request)
        save()
        return (request, response)
    }

    /// The book UUIDs are random, so the order is fixed by what the action is about, to run the same every time.
    func actions() -> [SyncAction] {
        update()
        let needed = state.textsNeeded(books, log: log, device: device, now: now)
        let actions = state.actions(books) { text($0, needed) }
        save()
        return actions.sorted { order($0) < order($1) }
    }

    private func order(_ action: SyncAction) -> String {
        switch action {
        case .fetch(let remote): "fetch \(remote.id)"
        case .upload(_, let id): "upload \(id)"
        case .place(let uuid, _, _): "place \(texts[uuid] ?? "")"
        case .rename(let uuid, _, _): "rename \(texts[uuid] ?? "")"
        case .delete(let uuid): "delete \(texts[uuid] ?? "")"
        }
    }

    /// Does one action. `killed` stops the app after the state was saved and before the library was.
    func perform(_ action: SyncAction, library: [String: Work], killed: Bool = false) {
        switch action {
        case .fetch(let remote):
            guard let uuid = state.willAdd(remote.id) else { return }
            save()
            if killed { return restart() }
            let work = library[remote.content!.sha256]!
            texts[uuid] = work.text
            books.insert(LocalBook(id: uuid, title: remote.title, author: remote.author, length: work.text.utf16.count,
                                   opened: now, urls: remote.urls), at: 0)
        case .upload(let uuid, let id):
            guard let text = texts[uuid] else { return }
            server.upload(id, user: user, content: ContentData(sha256: Checksum.sha256(text), bytes: text.utf8.count))
        case .place(let uuid, let offset, _):
            if killed { return restart() }
            change(uuid) { $0.position = offset }
        case .rename(let uuid, let title, let author):
            if killed { return restart() }
            change(uuid) { $0.title = title; $0.author = author }
        case .delete(let uuid):
            if killed { return restart() }
            remove(uuid)
        }
    }

    /// Rounds until there is nothing left to do.
    func sync(_ library: [String: Work] = [:], sourceLocation: SourceLocation = #_sourceLocation) {
        guard state.signedIn else { return }
        for _ in 0..<50 {
            repeat { server.time += 7; exchange() } while state.hasMore
            let actions = actions()
            for action in actions { perform(action, library: library) }
            update()
            // An upload shows in the next pull.
            if actions.isEmpty, !state.hasMore { return }
        }
        Issue.record("\(device) does not come to rest: \(actions())", sourceLocation: sourceLocation)
    }

    /// The numbers the Stats page shows.
    var shown: ReadingLog {
        var shown = log
        shown.add(state.others().log)
        return shown
    }

    func total(_ work: Work) -> Spent {
        guard let book = book(work) else { return Spent() }
        return book.read + (state.others().totals[book.id] ?? Spent())
    }
}

/// The zips by their sum, as the server's files would be.
func files(_ works: [Work]) -> [String: Work] {
    Dictionary(uniqueKeysWithValues: works.map { (Checksum.sha256($0.text), $0) })
}

/// Two logs hold the same reading, but for the crumbs of floating point.
func same(_ a: Spent, _ b: Spent) -> Bool { a.units == b.units && abs(a.seconds - b.seconds) < 0.01 }
