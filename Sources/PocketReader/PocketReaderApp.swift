import AppKit
import SwiftUI

@main
struct PocketReaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @ObservedObject private var state = AppState.shared

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(state)
        } label: {
            Image(systemName: menuIcon)
        }
        .menuBarExtraStyle(.window)
        .commands { SidebarCommand() }
    }

    private var menuIcon: String {
        switch state.speaker.state {
        case .idle: state.engine.status == .ready ? "waveform" : "waveform.slash"
        case .loading: "ellipsis.circle"
        case .speaking: "speaker.wave.2.fill"
        case .paused: "pause.circle"
        }
    }
}

/// View > Show Sidebar / Hide Sidebar (⌃⌘S) for the library window, where macOS apps have it.
struct SidebarCommand: Commands {
    var body: some Commands {
        CommandGroup(replacing: .sidebar) {
            Button(ReadingSettings.shared.sidebarShown ? "Hide Sidebar" : "Show Sidebar") {
                ReadingSettings.shared.sidebarShown.toggle()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { AppState.shared.start() }
        syncWhenInFront()
        // Scripting hooks (used by scripts/pr.sh and for tests): the same action as the shortcut,
        // and "read this text" without a selection.
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("dev.pocketreader.toggle"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppState.shared.hotKeyPressed() }
        }
        dnc.addObserver(forName: .init("dev.pocketreader.read-text"), object: nil, queue: .main) { note in
            let text = note.object as? String ?? ""
            MainActor.assumeIsolated { AppState.shared.read(text) }
        }
        dnc.addObserver(forName: .init("dev.pocketreader.pause"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppState.shared.speaker.togglePause() }
        }
        dnc.addObserver(forName: .init("dev.pocketreader.stop"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppState.shared.speaker.stop() }
        }
        dnc.addObserver(forName: .init("dev.pocketreader.back"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppState.shared.speaker.backOneSentence() }
        }
        dnc.addObserver(forName: .init("dev.pocketreader.word-reader"), object: nil, queue: .main) { note in
            let on = (note.object as? String) == "on"
            MainActor.assumeIsolated { AppState.shared.setWordReader(on) }
        }
        dnc.addObserver(forName: .init("dev.pocketreader.launch-at-login"), object: nil, queue: .main) { note in
            let on = (note.object as? String) == "on"
            MainActor.assumeIsolated { AppState.shared.setLaunchAtLogin(on) }
        }
        dnc.addObserver(forName: .init("dev.pocketreader.library"), object: nil, queue: .main) { note in
            let path = note.object as? String ?? ""
            MainActor.assumeIsolated {
                LibraryWindow.shared.show()
                if !path.isEmpty { Books.shared.open([URL(fileURLWithPath: path)]) }
            }
        }
        dnc.addObserver(forName: .init("dev.pocketreader.set-speed"), object: nil, queue: .main) { note in
            guard let v = (note.object as? String).flatMap(Float.init) else { return }
            MainActor.assumeIsolated { AppState.shared.speaker.speed = min(max(v, Settings.minSpeed), Settings.maxSpeed) }
        }
    }

    /// At launch, when the app comes to the front, and when the Mac wakes: a place read elsewhere is then here
    /// before anyone goes on from the old one.
    private func syncWhenInFront() {
        @Sendable func sync() { MainActor.assumeIsolated { if Books.hasSynced { Books.shared.sync?.foreground() } } }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in sync() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in sync() }
        sync()
        #if DEBUG
        if UserDefaults.standard.string(forKey: "debugSyncName") != nil { Task { @MainActor in await Books.shared.sync?.debugSignIn() } }
        #endif
    }

    /// The last place goes out before the app does.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard Books.hasSynced, let sync = Books.shared.sync, sync.signedIn else { return .terminateNow }
            Books.shared.close()
            Task { @MainActor in
                await sync.finish(within: 3)
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }

    /// Open With, and files dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            LibraryWindow.shared.show()
            Books.shared.open(urls)
        }
    }

    /// Opening the app again (Finder, Spotlight, the Dock) shows the library.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { LibraryWindow.shared.show() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Books.shared.close() }
        MainActor.assumeIsolated { AppState.shared.shutdown() }
    }
}
