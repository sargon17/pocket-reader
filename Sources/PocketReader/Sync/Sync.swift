import Foundation
import Network
import Observation
import ReaderCore

/// Optional sync (docs/Sync.md). The engine (`SyncState`) decides; this asks the server, saves the sidecar and does to
/// the library what the engine says. Until someone signs in it does nothing at all.
@Observable @MainActor
final class Sync {
    private(set) var state = SyncState()
    var signedIn: Bool { state.signedIn }
    private(set) var isSyncing = false
    private(set) var syncedAt = UserDefaults.standard.object(forKey: "syncedAt") as? Date
    /// Why the last round did not work.
    private(set) var failure: SyncFailure?
    /// The server ended the session.
    private(set) var wasSignedOut = UserDefaults.standard.bool(forKey: "syncEnded")
    /// Why sync does not run at all on this library.
    private(set) var blocked: String?
    /// Books that are on the server and not here.
    private(set) var waiting: [RemoteBook] = []
    /// Book files still to go or to come.
    private(set) var uploads: [(book: UUID, id: String)] = []
    private(set) var downloading: String?
    private(set) var failedDownloads: Set<String> = []
    private(set) var full = false
    private(set) var tooLarge: Set<String> = []
    private(set) var online = true
    /// A personal hotspot or Low Data Mode.
    private(set) var costly = false
    var usesMobileData = UserDefaults.standard.bool(forKey: "syncMobileData") {
        didSet {
            UserDefaults.standard.set(usesMobileData, forKey: "syncMobileData")
            if usesMobileData { startTransfers() }
        }
    }

    let client: SyncClient
    @ObservationIgnored private let keychain: SyncKeychain
    @ObservationIgnored private let library: Library
    @ObservationIgnored private var round: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var firstChange: Date?
    @ObservationIgnored private var transfers: Task<Void, Never>?
    @ObservationIgnored private var wake: Task<Void, Never>?
    /// Book files that wait, by book id: not before this time, and how often it failed.
    @ObservationIgnored private var retry: [String: (at: Date, tries: Int)] = [:]
    /// Books tapped for download: any network.
    @ObservationIgnored private var tapped: Set<String> = []
    @ObservationIgnored private var fetches: [RemoteBook] = []
    @ObservationIgnored private var failures = 0
    /// Books whose files cannot be read, so that sync leaves them out.
    @ObservationIgnored private var broken: Set<UUID> = []
    /// Texts that places are made from, with the date of the file. Only those the last look needed.
    @ObservationIgnored private var texts: [UUID: (date: Date, text: BookText?)] = [:]
    /// Counts sign-ins and sign-outs: an answer from before the last one is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var monitor: NWPathMonitor?

    private var sidecar: URL { library.folder.appendingPathComponent("sync.json") }
    private var damagedSidecar: URL { library.folder.appendingPathComponent("sync.damaged.json") }

    /// Nil when the app has no sync server: then there is no button and no code of sync runs.
    init?(library: Library, server: URL? = Sync.serverAddress, keychain: SyncKeychain = SyncKeychain()) {
        guard let server else { return nil }
        client = SyncClient(base: server)
        self.keychain = keychain
        self.library = library
        load()
        library.onChange = { [weak self] in self?.changed() }
    }

    /// `SyncServer` in Info.plist, HTTPS only.
    nonisolated static var serverAddress: URL? {
        #if DEBUG
        if let address = debugServerAddress { return address }
        #endif
        guard let text = Bundle.main.object(forInfoDictionaryKey: "SyncServer") as? String, let url = URL(string: text),
              url.scheme == "https", url.host() != nil else { return nil }
        return url
    }

    /// At launch, before any reading is recorded. Without a sidecar nothing happens: no Keychain item, no file.
    private func load() {
        if library.unreadable {
            blocked = "Sync is off because the library on this Mac couldn’t be read."
        }
        guard blocked == nil, FileManager.default.fileExists(atPath: sidecar.path) else { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: library.folder.path)) ?? [] where name.hasPrefix(".sync-") {
            try? FileManager.default.removeItem(at: library.folder.appendingPathComponent(name))
        }
        do {
            let data = try Data(contentsOf: sidecar)
            do { state = try JSONDecoder().decode(SyncState.self, from: data) } catch {
                // Everything in it is on the server or is made again at the next sign-in: stats are totals, books are keyed.
                Log.info("sync.json not readable: \(error)")
                try? FileManager.default.removeItem(at: damagedSidecar)
                try FileManager.default.moveItem(at: sidecar, to: damagedSidecar)
                keychain.delete(.token)
                return
            }
            // A library that was moved to another Mac gets a new id, and `update` sees that.
            let device = try keychain.deviceID()
            if try state.signedIn && keychain.read(.token) == nil { state.signOut() }
            update(device: device)
        } catch {
            Log.info("sync not started: \(error)")
            blocked = "Sync couldn’t start. Close the app and open it again."
        }
    }

    // MARK: When

    /// At launch, when the app comes to the front, and when the Mac wakes.
    func foreground() {
        guard signedIn, blocked == nil else { return }
        watch()
        sync()
    }

    /// Before the app quits: the last place should get out. Not longer than `seconds`; what is left goes at the next launch.
    func finish(within seconds: Double) async {
        guard signedIn, blocked == nil else { return }
        let last = sync()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var waiting = true
            func end() {
                if waiting { done.resume() }
                waiting = false
            }
            Task { await last.value; end() }
            Task { try? await Task.sleep(for: .seconds(seconds)); end() }
        }
    }

    /// The library was saved. One round a few seconds after the last change, and at least one a minute while reading.
    func changed() {
        guard signedIn, blocked == nil else { return }
        let first = firstChange ?? Date()
        firstChange = first
        let at = min(Date().addingTimeInterval(4), first.addingTimeInterval(60))
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(at.timeIntervalSinceNow, 0)))
            if !Task.isCancelled { self?.sync() }
        }
    }

    /// "Sync now" and pull to refresh: also what waits after a failure.
    func refresh() async {
        guard signedIn else { return }
        retry = [:]
        full = false
        tooLarge = []
        failedDownloads = []
        await sync().value
    }

    /// Starts a round, or asks the running one for another. One at a time.
    @discardableResult
    func sync() -> Task<Void, Never> {
        if let round {
            again = true
            return round
        }
        let gen = generation
        let task = Task { [weak self] in
            repeat {
                self?.again = false
                await self?.run()
            } while self?.again == true && self?.generation == gen
            if self?.generation == gen { self?.round = nil }
        }
        round = task
        return task
    }

    private func run() async {
        guard signedIn, blocked == nil else { return }
        let gen = generation
        firstChange = nil
        timer?.cancel()
        isSyncing = true
        defer { if gen == generation { isSyncing = false } }
        do {
            guard let token = try keychain.read(.token) else { return signedOutElsewhere() }
            try await records(token: token, gen: gen)
            try await act(gen)
            failure = nil
            failures = 0
            syncedAt = Date()
            UserDefaults.standard.set(syncedAt, forKey: "syncedAt")
            startTransfers()
        } catch is CancellationError {
        } catch {
            guard gen == generation else { return }
            let failed = error as? SyncFailure ?? .server
            Log.info("sync round failed: \(error)")
            if failed == .unauthorized { return signedOutElsewhere() }
            failure = failed
            let wait = [5, 20, 60, 300, 900][min(failures, 4)]
            failures += 1
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                if !Task.isCancelled { self?.sync() }
            }
        }
    }

    // MARK: Records

    /// Sends what changed here and takes in all that changed there.
    private func records(token: String, gen: Int) async throws {
        var pages = 0
        repeat {
            try await link(gen)
            try await readTexts(gen)
            try takeIn()
            guard let request = state.request() else { return }
            let response = try await client.sync(request, token: token)
            guard gen == generation else { throw CancellationError() }
            state.receive(response, for: request)
            try save()
            pages += 1
        } while state.hasMore && pages < 500
    }

    /// Books sync does not know yet get their key. Reading whole files is off the main actor.
    private func link(_ gen: Int) async throws {
        var linked = false
        for book in state.unlinked(localBooks()) {
            let files = library.files, id = book.id, urls = book.urls
            let key = await Task.detached(priority: .utility) {
                try? BookKey.make(urls: urls, source: files.source(id), text: files.file(id))
            }.value
            guard gen == generation else { throw CancellationError() }
            guard let current = localBooks().first(where: { $0.id == id }) else { continue }
            if let key {
                state.link(current, key: key)
                linked = true
            } else {
                broken.insert(id)
            }
        }
        if linked { try save() }
    }

    private func localBooks() -> [LocalBook] {
        library.items.filter { !broken.contains($0.id) }.map(Self.local)
    }

    private static func local(_ item: LibraryItem) -> LocalBook {
        LocalBook(id: item.id, title: item.title, author: item.author, length: item.length, position: item.position, opened: item.opened,
                  read: Spent(units: item.reading?.units ?? 0, seconds: item.reading?.seconds ?? 0), urls: item.articleURLs ?? [])
    }

    /// Reads the texts the next `takeIn` and `actions` need, off the main actor. A book changes while others are read, so
    /// it looks again until nothing is missing.
    private func readTexts(_ gen: Int) async throws {
        while true {
            let device = try keychain.deviceID()
            let needed = state.textsNeeded(localBooks(), log: library.readingLog, device: device, now: Date())
            texts = texts.filter { needed.contains($0.key) }
            guard let id = needed.first(where: { texts[$0] == nil || texts[$0]?.date != written($0) }) else { return }
            let file = library.files.file(id), date = written(id)
            let text = await Task.detached(priority: .utility) { (try? String(contentsOf: file, encoding: .utf8)).map(BookText.init) }.value
            guard gen == generation else { throw CancellationError() }
            texts[id] = (date, text)
        }
    }

    private func written(_ id: UUID) -> Date { library.files.written(id) }

    /// Normally read before by `readTexts`; else (a change in the very last moment, the launch) read now.
    private func text(_ id: UUID) -> BookText? {
        if let known = texts[id], known.date == written(id) { return known.text }
        return (try? String(contentsOf: library.files.file(id), encoding: .utf8)).map(BookText.init)
    }

    private func update(device: String) {
        state.update(localBooks(), log: library.readingLog, device: device, now: Date(), text: text)
        do { try save() } catch { Log.info("sync.json not saved: \(error)") }
    }

    /// Takes in what the library holds now.
    private func takeIn() throws {
        state.update(localBooks(), log: library.readingLog, device: try keychain.deviceID(), now: Date(), text: text)
        try save()
    }

    /// After every change of the state, before using what it returned.
    private func save() throws {
        try JSONEncoder().encode(state).write(to: sidecar, options: .atomic)
        publish()
    }

    private func publish() {
        let others = state.others()
        if library.others != others.log { library.others = others.log }
        if library.otherReading != others.totals { library.otherReading = others.totals }
        let remote = state.remoteBooks
        let titles = Dictionary(remote.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        if library.otherTitles != titles { library.otherTitles = titles }
        let shown = signedIn ? remote : []
        if waiting != shown { waiting = shown }
    }

    // MARK: Actions

    /// Does what the engine says now. Book files are left to `startTransfers`.
    private func act(_ gen: Int) async throws {
        try await readTexts(gen)
        // No `await` from here on.
        try takeIn()
        let actions = state.actions(localBooks(), text: text)
        try save()
        var send: [(book: UUID, id: String)] = [], fetch: [RemoteBook] = []
        for action in actions {
            switch action {
            case .place(let id, let offset, let opened):
                if let reader = library.openReader, reader.item.id == id, !reader.follow(to: offset) { continue }
                library.follow(id, to: offset, opened: opened)
            case .rename(let id, let title, let author):
                library.rename(id, title: title, author: author)
            case .delete(let id):
                // Not while it is being read: it goes when the reader closes.
                if library.openReader?.item.id == id { continue }
                library.delete(id)
            case .upload(let id, let book):
                send.append((id, book))
            case .fetch(let remote):
                fetch.append(remote)
            }
        }
        uploads = send
        fetches = fetch
        try takeIn()
    }

    /// The person deletes a book. Call it before the library does.
    func deleting(_ item: LibraryItem) {
        guard signedIn, blocked == nil else { return }
        state.deleting(Self.local(item), now: Date())
        full = false // there may be room again
        do { try save() } catch { Log.info("deletion not noted for sync: \(error)") }
    }

    // MARK: Book files

    /// A tap on a book that is not here: now, on any network.
    func download(_ book: RemoteBook) {
        guard signedIn, book.content != nil else { return }
        tapped.insert(book.id)
        retry[book.id] = nil
        failedDownloads.remove(book.id)
        if !fetches.contains(where: { $0.id == book.id }) { fetches.append(book) }
        startTransfers()
        sync()
    }

    private func mayTransfer(_ id: String) -> Bool {
        online && (usesMobileData || tapped.contains(id) || !costly) && (retry[id]?.at ?? .distantPast) <= Date()
    }

    private enum Transfer {
        case fetch(RemoteBook), upload(UUID, String)
        var id: String { switch self { case .fetch(let book): book.id; case .upload(_, let id): id } }
    }

    private func nextTransfer() -> Transfer? {
        let downloads = fetches.filter { book in waiting.contains { $0.id == book.id } && mayTransfer(book.id) }
        // A tapped book first, then the places of the others can get out, then the rest.
        if let book = downloads.first(where: { tapped.contains($0.id) }) { return .fetch(book) }
        if let book = downloads.first { return .fetch(book) }
        if !full, let next = uploads.first(where: { mayTransfer($0.id) && !tooLarge.contains($0.id) }) { return .upload(next.book, next.id) }
        return nil
    }

    /// One book file at a time, beside the rounds, so a large book does not hold back a place.
    private func startTransfers() {
        guard transfers == nil, signedIn, blocked == nil else { return }
        wake?.cancel()
        let gen = generation
        transfers = Task { [weak self] in
            while !Task.isCancelled, self?.generation == gen, let next = self?.nextTransfer() { await self?.perform(next, gen: gen) }
            guard let self, self.generation == gen else { return }
            self.transfers = nil
            self.wakeForRetry()
        }
    }

    private func wakeForRetry() {
        let wanted = Set(fetches.map(\.id) + uploads.map(\.id))
        guard let at = retry.filter({ wanted.contains($0.key) && $0.value.at > Date() && $0.value.at != .distantFuture }).map(\.value.at).min()
        else { return }
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(at.timeIntervalSinceNow, 1)))
            if !Task.isCancelled { self?.sync() }
        }
    }

    private func later(_ id: String, _ seconds: [Double]) {
        let tries = retry[id]?.tries ?? 0
        retry[id] = (Date().addingTimeInterval(seconds[min(tries, seconds.count - 1)]), tries + 1)
    }

    private func perform(_ transfer: Transfer, gen: Int) async {
        let id = transfer.id
        do {
            guard let token = try keychain.read(.token) else { return signedOutElsewhere() }
            switch transfer {
            case .fetch(let book):
                downloading = id
                defer { downloading = nil }
                try await fetch(book, token: token, gen: gen)
                fetches.removeAll { $0.id == id }
            case .upload(let book, _):
                try await upload(book, id: id, token: token, gen: gen)
                uploads.removeAll { $0.id == id }
                // Not again until a round has had time to show it on the server.
                retry[id] = (Date().addingTimeInterval(30), 0)
            }
            tapped.remove(id)
            sync()
        } catch is CancellationError {
        } catch {
            guard gen == generation else { return }
            Log.info("book file not moved: \(error)")
            if case .fetch = transfer { failedDownloads.insert(id) }
            switch error as? SyncFailure {
            case .unauthorized: signedOutElsewhere()
            case .full: full = true
            case .tooLarge:
                tooLarge.insert(id)
                later(id, [86400])
            case .noBook:
                later(id, [30, 600])
                sync()
            case .notFound: later(id, [3600])
            case .waitingForWiFi:
                costly = true
                tapped.remove(id)
                failedDownloads.remove(id)
                later(id, [30, 600])
            default: later(id, [5, 30, 120, 600, 1800])
            }
        }
    }

    private func upload(_ book: UUID, id: String, token: String, gen: Int) async throws {
        guard library.item(book) != nil else { return }
        let files = library.files
        let zip = FileManager.default.temporaryDirectory.appendingPathComponent("sync-up-\(book).zip")
        defer { try? FileManager.default.removeItem(at: zip) }
        let written = written(book)
        let content = try await Task.detached(priority: .utility) {
            // A book from the first version has no details.
            var details = files.file(book, "json")
            var made: URL?
            if !FileManager.default.fileExists(atPath: details.path) {
                details = zip.appendingPathExtension("json")
                try JSONEncoder().encode(Details()).write(to: details)
                made = details
            }
            defer { if let made { try? FileManager.default.removeItem(at: made) } }
            return try BookZip.pack(BookZip.Files(text: files.file(book), details: details, cover: files.file(book, "jpg"),
                                                  source: files.source(book), assets: files.assets(book)), to: zip)
        }.value
        guard gen == generation else { throw CancellationError() }
        // A newer reading took the place of the files meanwhile: the zip may be half of each. Tried again soon.
        guard self.written(book) == written else { throw CocoaError(.fileReadUnknown) }
        if content.bytes > 95 << 20 { throw SyncFailure.tooLarge }
        try await client.upload(zip, sha256: content.sha256, book: id, token: token, anyNetwork: usesMobileData || tapped.contains(id))
    }

    private func fetch(_ book: RemoteBook, token: String, gen: Int) async throws {
        guard let content = book.content else { return }
        let fm = FileManager.default
        // In the library's folder, so that the files move into place in one step each.
        let staging = library.folder.appendingPathComponent(".sync-\(UUID())", isDirectory: true)
        let zip = staging.appendingPathExtension("zip")
        defer {
            try? fm.removeItem(at: zip)
            try? fm.removeItem(at: staging)
        }
        try await client.download(book: book.id, to: zip, token: token, anyNetwork: usesMobileData || tapped.contains(book.id))
        guard gen == generation else { throw CancellationError() }
        let (files, length) = try await Task.detached(priority: .utility) {
            let files = try BookZip.unpack(zip, sha256: content.sha256, into: staging)
            return (files, try String(contentsOf: files.text, encoding: .utf8).utf16.count)
        }.value
        guard gen == generation else { throw CancellationError() }
        try await link(gen) // an import meanwhile may be this very book
        try await readTexts(gen)
        // No `await` from here on.
        guard let uuid = state.willAdd(book.id) else { return }
        try save()
        let item = LibraryItem(id: uuid, title: book.title, author: book.author, length: length,
                               articleURLs: book.urls.isEmpty ? nil : book.urls)
        let target = library.files
        var moves = [(from: files.text, to: target.file(uuid)), (from: files.details, to: target.file(uuid, "json"))]
        if let cover = files.cover { moves.append((cover, target.file(uuid, "jpg"))) }
        if let source = files.source { moves.append((source, target.file(uuid, "source.\(source.pathExtension)"))) }
        if let assets = files.assets { moves.append((assets, target.assets(uuid))) }
        try library.insert(item, moving: moves)
        try takeIn()
    }

    // MARK: Account

    /// After the server answered a sign-in.
    func signedIn(_ session: SyncSession) throws {
        guard blocked == nil else { return }
        // The Keychain outlives the app. After a new install the log starts at zero, and under the old id it would
        // replace on the server what this Mac read before.
        if !FileManager.default.fileExists(atPath: sidecar.path), !FileManager.default.fileExists(atPath: damagedSidecar.path) {
            keychain.delete(.device)
        }
        _ = try keychain.deviceID()
        try keychain.write(session.token, .token)
        stop()
        state.signIn(user: session.user)
        try save()
        setEnded(false)
        failure = nil
        watch()
        sync()
    }

    /// Ends the session here and on the server. Everything stays on the Mac.
    func signOut() {
        let token = try? keychain.read(.token)
        end()
        setEnded(false)
        if let token { Task { [client] in try? await client.signOut(token: token) } }
    }

    /// Deletes what the server has. The library and its stats stay.
    func deleteAccount() async throws {
        guard let token = try keychain.read(.token) else { return signedOutElsewhere() }
        stop()
        do { try await client.deleteAccount(token: token) } catch SyncFailure.unauthorized {
            return signedOutElsewhere()
        }
        end()
        keychain.delete(.device)
        try? FileManager.default.removeItem(at: sidecar)
        state = SyncState()
        publish()
        setEnded(false)
        syncedAt = nil
        UserDefaults.standard.removeObject(forKey: "syncedAt")
    }

    private func signedOutElsewhere() {
        guard signedIn else { return }
        end()
        setEnded(true)
    }

    private func setEnded(_ ended: Bool) {
        wasSignedOut = ended
        if ended { UserDefaults.standard.set(true, forKey: "syncEnded") } else { UserDefaults.standard.removeObject(forKey: "syncEnded") }
    }

    private func end() {
        stop()
        keychain.delete(.token)
        state.signOut()
        do { try save() } catch { Log.info("sync.json not saved: \(error)") }
        monitor?.cancel()
        monitor = nil
    }

    /// Drops the running round and transfer.
    private func stop() {
        generation += 1
        round?.cancel()
        transfers?.cancel()
        timer?.cancel()
        wake?.cancel()
        round = nil
        transfers = nil
        again = false
        firstChange = nil
        isSyncing = false
        uploads = []
        fetches = []
        retry = [:]
        tapped = []
        failedDownloads = []
        downloading = nil
        full = false
        tooLarge = []
    }

    private func watch() {
        guard monitor == nil else { return }
        #if DEBUG
        if Self.debugCostly { costly = true }
        #endif
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            var costly = path.isExpensive || path.isConstrained
            #if DEBUG
            if Sync.debugCostly { costly = true }
            #endif
            let found = costly
            Task { @MainActor [weak self] in
                guard let self else { return }
                let better = (online && !self.online) || (self.costly && !found)
                self.online = online
                self.costly = found
                if better {
                    self.retry = [:]
                    self.sync()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "sync.path"))
        self.monitor = monitor
    }

}
