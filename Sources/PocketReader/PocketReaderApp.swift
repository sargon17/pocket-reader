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
    }

    private var menuIcon: String {
        switch state.speaker.state {
        case .idle: state.server.status == .ready ? "waveform" : "waveform.slash"
        case .loading: "ellipsis.circle"
        case .speaking: "speaker.wave.2.fill"
        case .paused: "pause.circle"
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { AppState.shared.start() }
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
        dnc.addObserver(forName: .init("dev.pocketreader.launch-at-login"), object: nil, queue: .main) { note in
            let on = (note.object as? String) == "on"
            MainActor.assumeIsolated { AppState.shared.setLaunchAtLogin(on) }
        }
        dnc.addObserver(forName: .init("dev.pocketreader.set-speed"), object: nil, queue: .main) { note in
            guard let v = (note.object as? String).flatMap(Float.init) else { return }
            MainActor.assumeIsolated { AppState.shared.speaker.speed = min(max(v, Settings.minSpeed), Settings.maxSpeed) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppState.shared.shutdown() }
    }
}

struct MenuView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Pocket Reader").font(.headline)
                Spacer()
                Text(state.speakerLabel).font(.caption).foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    if state.speaker.isActive { state.speaker.stop() } else { state.readSelection() }
                } label: {
                    Label(state.speaker.isActive ? "Stop" : "Read selection",
                          systemImage: state.speaker.isActive ? "stop.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                Button {
                    state.speaker.togglePause()
                } label: {
                    Label(state.speaker.state == .paused ? "Resume" : "Pause",
                          systemImage: state.speaker.state == .paused ? "play.circle" : "pause.circle")
                        .frame(maxWidth: .infinity)
                }
                .disabled(!state.speaker.isActive)
            }
            .controlSize(.large)
            Text("Shortcut: \(AppState.shortcutLabel) to read, again to stop")
                .font(.caption).foregroundStyle(.secondary)

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Speed")
                    Spacer()
                    Text(String(format: "%.2f×", state.speaker.speed)).monospacedDigit()
                }
                Slider(value: Binding(get: { state.speaker.speed }, set: { state.speaker.speed = $0 }), in: Settings.minSpeed...Settings.maxSpeed, step: 0.05)
                HStack {
                    ForEach([1.0, 1.25, 1.5, 1.75, 2.0] as [Float], id: \.self) { v in
                        Button(String(format: v == 1 ? "1×" : "%g×", v)) { state.speaker.speed = v }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }

            Picker("Voice", selection: $state.voice) {
                ForEach(Settings.voices, id: \.self) { Text($0.replacingOccurrences(of: "_", with: " ").capitalized).tag($0) }
            }

            Divider()

            HStack {
                Circle().fill(statusColor).frame(width: 8, height: 8)
                Text("Server: \(state.server.status.label)").font(.callout)
                Spacer()
                Button("Restart") { state.server.restart() }.controlSize(.small)
            }
            HStack {
                Circle().fill(state.trusted ? .green : .orange).frame(width: 8, height: 8)
                Text(state.trusted ? "Accessibility: granted" : "Accessibility: not granted").font(.callout)
                Spacer()
                if !state.trusted {
                    Button("Grant…") {
                        TextGrabber.requestTrust()
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }.controlSize(.small)
                }
            }
            if !state.lastMessage.isEmpty {
                Text(state.lastMessage).font(.caption).foregroundStyle(.orange)
            }

            Toggle("Launch at login", isOn: Binding(get: { state.launchAtLogin }, set: { state.setLaunchAtLogin($0) }))

            HStack {
                Button("Open logs") { NSWorkspace.shared.open(Log.directory) }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 300)
    }

    private var statusColor: Color {
        switch state.server.status {
        case .ready: .green
        case .starting, .installing: .yellow
        case .stopped: .gray
        case .failed: .red
        }
    }
}

extension AppState {
    var speakerLabel: String {
        switch speaker.state {
        case .idle: "Idle"
        case .loading: "Generating…"
        case .speaking: "Reading"
        case .paused: "Paused"
        }
    }
}
