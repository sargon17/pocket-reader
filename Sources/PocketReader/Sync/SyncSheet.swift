import AppKit
import AuthenticationServices
import ReaderCore
import SwiftUI

/// Sign-in and account, as a sheet on the library window.
struct SyncSheet: View {
    let sync: Sync
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var asksDeletion = false
    @State private var working = false
    @State private var error: String?
    @State private var signIn: SyncSignIn?

    /// The sheet's window, sized to what it shows. The size is set here and never by SwiftUI's constraints: those
    /// resized the window inside its own layout, again and again while the sheet opened, until AppKit ended the app.
    static func window(_ sync: Sync, close: @escaping () -> Void) -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.title = "Sync"
        let content = SyncSheet(sync: sync, close: close).onGeometryChange(for: CGFloat.self, of: \.size.height) { [weak window] height in
            // Never from inside a layout.
            DispatchQueue.main.async { if let window { fit(window, height) } }
        }
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        window.contentView = host
        fit(window, host.fittingSize.height)
        return window
    }

    private static let width: CGFloat = 420

    /// The top edge stays: the sheet hangs from it.
    private static func fit(_ window: NSWindow, _ height: CGFloat) {
        let size = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: height.rounded(.up))).size
        guard height > 0, size != window.frame.size else { return }
        window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sync").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let blocked = sync.blocked { Text(blocked) } else if sync.signedIn { account } else { signedOut }
            if let error { Text(error).foregroundStyle(.secondary) }
            HStack {
                if sync.signedIn, sync.blocked == nil {
                    Button("Sync Now") { Task { await sync.refresh() } }.disabled(sync.isSyncing || working)
                }
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .onExitCommand(perform: close)
    }

    // MARK: Signed out

    @ViewBuilder private var signedOut: some View {
        if sync.wasSignedOut {
            Text("You’re signed out on this Mac. Nothing was removed. Sign in again to go on syncing.").fontWeight(.semibold)
        }
        Text("Sign in to find the same books, places and stats on your other devices.")
        Text("Your books are uploaded to Pocket Reader’s server. They are not end‑to‑end encrypted, so the server can read them.")
            .foregroundStyle(.secondary)
        AppleButton(dark: scheme == .dark) { start() }
            .id(scheme) // the style is fixed when the button is made
            .frame(height: 36)
            .disabled(working)
            .opacity(working ? 0.5 : 1)
            .overlay { if working { ProgressView().controlSize(.small) } }
    }

    private func start() {
        guard !working, let window = NSApp.keyWindow else { return }
        let page = SyncSignIn(window: window)
        signIn = page
        working = true
        error = nil
        Task {
            defer { working = false; signIn = nil }
            do { try sync.signedIn(try await page.run(sync.client)) } catch SyncSignIn.Failure.cancelled {
                // Closing Apple's page is not an error.
            } catch {
                Log.info("sync: sign-in failed: \(error)")
                self.error = switch error {
                case SyncFailure.offline: "Can’t reach the sync server. Try again later."
                case SyncSignIn.Failure.busy, SyncFailure.busy: "The sync server is busy. Try again in a minute."
                case SyncSignIn.Failure.unavailable: "Sign in with Apple is not available on this server yet."
                default: "Sign in with Apple didn’t work. Try again."
                }
            }
        }
    }

    // MARK: Signed in

    @ViewBuilder private var account: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            Text(status).font(.headline).accessibilityAddTraits(.updatesFrequently)
        }
        if !sync.waiting.isEmpty { WaitingBooks(sync: sync) }
        Divider()
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Sync books on a personal hotspot", isOn: Binding(get: { sync.usesMobileData }, set: { sync.usesMobileData = $0 }))
            Text("Places and stats sync on any connection. \(sync.usesMobileData ? "Books do too." : "Books wait for Wi‑Fi.")")
                .foregroundStyle(.secondary)
        }
        Divider()
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Sign Out") { sync.signOut() }
                Button("Delete Account…", role: .destructive) { asksDeletion = true }
                    .confirmationDialog("Delete your sync account?", isPresented: $asksDeletion) {
                        Button("Delete Account", role: .destructive) { delete() }
                    } message: {
                        Text("Your books, places and stats are deleted from the server, also books you have not downloaded here. What is on this Mac stays.")
                    }
            }
            .disabled(working)
            Text("Signing out keeps everything on this Mac.").foregroundStyle(.secondary)
        }
    }

    /// The one line: an error first, then what is going on, then what waits and why.
    private var status: String {
        if let failure = sync.failure { return failure.message }
        if sync.full { return SyncFailure.full.message }
        if !sync.tooLarge.isEmpty { return SyncFailure.tooLarge.message }
        if sync.isSyncing { return "Syncing…" }
        let books = sync.uploads.count + sync.waiting.filter { $0.content != nil }.count
        if books > 0 {
            let what = books == 1 ? "1 book" : "\(books) books"
            if !sync.online { return "\(what) waiting for a connection." }
            if sync.costly && !sync.usesMobileData { return "\(what) waiting for Wi‑Fi." }
            return "\(what) still to sync."
        }
        guard let at = sync.syncedAt else { return "Not synced yet." }
        let ago = -at.timeIntervalSinceNow < 60 ? "just now" : at.formatted(.relative(presentation: .named))
        return "Up to date, synced \(ago)."
    }

    private func delete() {
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await sync.deleteAccount() } catch {
                self.error = "The account was not deleted. Check the connection and try again."
            }
        }
    }
}

/// The books that are on the person's other devices and not here yet.
private struct WaitingBooks: View {
    let sync: Sync

    var body: some View {
        let books = sync.waiting.sorted { $0.title < $1.title }
        VStack(alignment: .leading, spacing: 6) {
            Text("On your other devices").foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(books, id: \.id) { book in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(book.title).lineLimit(1)
                                Text(state(book)).font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if book.content != nil, sync.downloading != book.id {
                                Button("Download") { sync.download(book) }.accessibilityLabel("Download \(book.title)")
                            }
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(CGFloat(books.count) * 44, 176))
        }
    }

    private func state(_ book: RemoteBook) -> String {
        if book.content == nil { return "Not uploaded yet by your other device" }
        if sync.downloading == book.id { return "Downloading…" }
        if !sync.online { return "Downloads when online" }
        if sync.failedDownloads.contains(book.id) { return "Didn’t download" }
        if sync.costly && !sync.usesMobileData { return "Waits for Wi‑Fi" }
        return "Waiting to download"
    }
}

/// Apple's own button, drawn by the system, with our action in place of its native sign-in.
private struct AppleButton: NSViewRepresentable {
    let dark: Bool
    let action: () -> Void

    func makeCoordinator() -> Target { Target(action) }

    func makeNSView(context: Context) -> ASAuthorizationAppleIDButton {
        let button = ASAuthorizationAppleIDButton(type: .signIn, style: dark ? .white : .black)
        button.target = context.coordinator
        button.action = #selector(Target.press)
        return button
    }

    func updateNSView(_ button: ASAuthorizationAppleIDButton, context: Context) {
        context.coordinator.action = action
        button.isEnabled = context.environment.isEnabled
    }

    @MainActor final class Target: NSObject {
        var action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func press() { action() }
    }
}
