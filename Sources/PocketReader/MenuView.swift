import AppKit
import SwiftUI

/// The menu-bar panel, laid out like a Now Playing module:
/// what is being read, progress, one primary transport button, and speed.
/// Secondary settings live in the "⋯" menu; health shows only when something is wrong.
struct MenuView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var speaker: Speaker { state.speaker }

    /// Critically damped spring for state changes; a short fade when Reduce Motion is on.
    private var stateAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            banners
            NowPlayingHeader(reduceMotion: reduceMotion)
            if speaker.isActive {
                ProgressTrack(value: speaker.state == .loading ? 0 : speaker.progress)
                    .transition(fade)
            }
            controls
            if !state.lastMessage.isEmpty, state.engine.status == .ready, state.trusted {
                Label(state.lastMessage, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .transition(fade)
            }
        }
        .padding(16)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .focusEffectDisabled()
        .modifier(PanelSurface())
        .modifier(FitWindowToContent())
        .animation(stateAnimation, value: speaker.state)
        .animation(stateAnimation, value: state.engine.status)
        .animation(stateAnimation, value: state.trusted)
        .animation(stateAnimation, value: state.voices.isDownloading)
        .animation(stateAnimation, value: state.blue.status)
        .animation(stateAnimation, value: state.aligner.status)
        .animation(stateAnimation, value: state.lastMessage)
        .background {
            // ⌘Q keeps working while the panel is key, as before.
            Button("") { NSApp.terminate(nil) }.keyboardShortcut("q").hidden()
        }
    }

    private var fade: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
    }

    // MARK: Health banners (only when something needs the user)

    @ViewBuilder private var banners: some View {
        switch state.engine.status {
        case .ready:
            EmptyView()
        case .loading:
            Banner(icon: nil, tint: .secondary, title: "Loading engine…",
                   message: "Reading starts in a moment.")
                .transition(fade)
        case .failed(let reason):
            Banner(icon: "exclamationmark.triangle.fill", tint: .orange, title: "Speech engine problem",
                   message: reason.prefix(1).uppercased() + reason.dropFirst(),
                   action: ("Retry", { state.engine.start() }))
                .transition(fade)
        }
        ForEach(state.voices.downloading) { voice in
            Banner(icon: nil, tint: .secondary, title: "Downloading \(voice.name)…",
                   action: ("Cancel", { state.voices.cancelDownload(voice.id) }))
                .transition(fade)
        }
        switch state.blue.status {
        case .downloading(let fraction):
            Banner(icon: nil, tint: .secondary, title: "Downloading Blue voices… \(Int(fraction * 100))%",
                   action: ("Cancel", { state.blue.cancel() }))
                .transition(fade)
        case .failed(let reason):
            Banner(icon: "exclamationmark.triangle.fill", tint: .orange, title: "Blue voices did not download",
                   message: reason, action: ("Retry", { state.blue.download() }))
                .transition(fade)
        case .absent, .ready:
            EmptyView()
        }
        switch state.aligner.status {
        case .downloading(let fraction):
            Banner(icon: nil, tint: .secondary, title: "Downloading word timing… \(Int(fraction * 100))%",
                   message: "Until then, word timing is estimated.",
                   action: ("Cancel", { state.setWordReader(false) }))
                .transition(fade)
        case .failed(let reason):
            Banner(icon: "exclamationmark.triangle.fill", tint: .orange, title: "Word timing problem",
                   message: reason, action: ("Retry", { state.aligner.start() }))
                .transition(fade)
        case .off, .loading, .ready:
            EmptyView()
        }
        if !state.trusted {
            Banner(icon: "hand.raised.fill", tint: .orange, title: "Allow Accessibility access",
                   message: "Pocket Reader needs it to read the selected text.",
                   action: ("Open Settings", {
                       TextGrabber.requestTrust()
                       NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                   }))
                .transition(fade)
        }
    }

    // MARK: Transport

    private var controls: some View {
        HStack(spacing: 10) {
            SpeedControl(speed: Binding(get: { speaker.speed }, set: { speaker.speed = $0 }))
            Spacer(minLength: 0)
            if speaker.isActive {
                Button { speaker.stop() } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 30)
                }
                .transportStyle(prominent: false)
                .help("Stop (\(AppState.shortcutLabel))")
                .accessibilityLabel("Stop")
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
            }
            Button(action: primaryAction) {
                Image(systemName: primarySymbol)
                    .font(.system(size: 18, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 40, height: 40)
            }
            .transportStyle(prominent: true)
            .disabled(!speaker.isActive && state.engine.status != .ready)
            .help(primaryLabel)
            .accessibilityLabel(primaryLabel)
        }
        .modifier(GlassGroup())
    }

    private var primarySymbol: String {
        switch speaker.state {
        case .idle, .paused: "play.fill"
        case .loading, .speaking: "pause.fill"
        }
    }

    private var primaryLabel: String {
        switch speaker.state {
        case .idle: "Read selection (\(AppState.shortcutLabel))"
        case .paused: "Resume"
        case .loading, .speaking: "Pause"
        }
    }

    private func primaryAction() {
        if speaker.isActive { speaker.togglePause() } else { state.readSelection() }
    }
}

// MARK: - Header

private struct NowPlayingHeader: View {
    @EnvironmentObject var state: AppState
    let reduceMotion: Bool

    private var speaker: Speaker { state.speaker }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            artwork
            VStack(alignment: .leading, spacing: 3) {
                if speaker.isActive {
                    Text(eyebrow)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(speaker.currentText.isEmpty ? " " : speaker.currentText)
                        .font(.callout.weight(.medium))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                        .animation(.easeOut(duration: 0.2), value: speaker.currentText)
                } else {
                    Text("Pocket Reader")
                        .font(.headline)
                    HStack(spacing: 5) {
                        Text("Select text, then press")
                        KeyCaps(keys: ["⌥", "esc"])
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            MoreMenu()
        }
    }

    private var eyebrow: String {
        let voice = state.voiceName(speaker.voice)
        switch speaker.state {
        case .loading: return "Preparing · \(voice)"
        case .paused: return "Paused · \(voice)"
        default: return "Reading · \(voice)"
        }
    }

    private var artwork: some View {
        let active = speaker.isActive
        let symbol = state.engine.status == .ready ? "waveform" : "waveform.slash"
        return RoundedRectangle(cornerRadius: panelRadius - 16, style: .continuous)
            .fill(active ? AnyShapeStyle(brandTint) : AnyShapeStyle(.quaternary))
            .frame(width: 44, height: 44)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(active ? AnyShapeStyle(onBrandTint) : AnyShapeStyle(.secondary))
                    .symbolEffect(.variableColor.iterative.dimInactiveLayers,
                                  options: .repeating,
                                  isActive: speaker.state == .speaking && !reduceMotion)
                    .opacity(speaker.state == .paused ? 0.6 : 1)
            }
            .accessibilityHidden(true)
    }
}

// MARK: - More menu (secondary settings)

private struct MoreMenu: View {
    @EnvironmentObject var state: AppState

    private var wordReaderLabel: String {
        if state.wordReader || state.aligner.isDownloaded { return "Word Reader" }
        let size = ByteCountFormatter.string(fromByteCount: Int64(WordAligner.modelBytes), countStyle: .file)
        return "Word Reader · \(size) download"
    }

    var body: some View {
        Menu {
            Button("Open Library…") { LibraryWindow.shared.show() }
            Divider()
            Picker("Voice", selection: Binding(get: { state.voice }, set: { state.selectVoice($0) })) {
                ForEach(state.voices.voices) { voice in
                    Text("\(voice.name) · \(state.voices.availability(of: voice).label)").tag(voice.id)
                }
                Section(state.blue.menuTitle) {
                    ForEach(Blue.voices, id: \.self) { Text(Blue.name($0)).tag($0) }
                }
            }
            if !state.voices.downloaded.isEmpty || state.blue.status == .ready {
                Menu("Remove Downloaded Voice") {
                    ForEach(state.voices.downloaded) { voice in
                        Button(voice.name) { state.deleteVoice(voice.id) }
                    }
                    if state.blue.status == .ready {
                        Button("All Blue Voices · \(Blue.size)") { state.deleteBlue() }
                    }
                }
            }
            Toggle(wordReaderLabel, isOn: Binding(get: { state.wordReader }, set: { state.setWordReader($0) }))
            if state.aligner.isDownloaded {
                Button("Remove Word Timing Model") { state.deleteWordModel() }
            }
            Toggle("Launch at Login", isOn: Binding(get: { state.launchAtLogin }, set: { state.setLaunchAtLogin($0) }))
            Divider()
            Button("Show Logs in Finder") { NSWorkspace.shared.open(Log.directory) }
            Divider()
            Button("Quit Pocket Reader") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .focusable(false)
        .help("More")
        .accessibilityLabel("More options")
    }
}

// MARK: - Pieces

/// One compact speed control: − value + , with the presets in a menu on the value.
private struct SpeedControl: View {
    @Binding var speed: Float
    static let presets: [Float] = [1.0, 1.25, 1.5, 1.75, 2.0]

    var body: some View {
        HStack(spacing: 0) {
            stepButton("minus", label: "Slower", enabled: lower != nil) { if let v = lower { speed = v } }
            Menu {
                ForEach(Self.presets, id: \.self) { v in
                    Toggle(Self.format(v), isOn: Binding(get: { abs(speed - v) < 0.001 }, set: { _ in speed = v }))
                }
            } label: {
                Text(Self.format(speed))
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .frame(width: 48, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .focusable(false)
            .help("Reading speed")
            stepButton("plus", label: "Faster", enabled: higher != nil) { if let v = higher { speed = v } }
        }
        .padding(.horizontal, 2)
        .modifier(CapsuleSurface())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Speed \(Self.format(speed))")
    }

    private var lower: Float? { Self.presets.last { $0 < speed - 0.001 } }
    private var higher: Float? { Self.presets.first { $0 > speed + 0.001 } }

    static func format(_ v: Float) -> String { String(format: "%.2f×", v) }

    private func stepButton(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .focusable(false)
        .foregroundStyle(enabled ? .primary : .tertiary)
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The shortcut drawn as keyboard keys.
private struct KeyCaps: View {
    let keys: [String]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(keys, id: \.self) { key in
                Text(key)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 20, minHeight: 18)
                    .background {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(.background.opacity(0.7))
                            .shadow(color: .black.opacity(0.18), radius: 0, y: 1)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 0.5)
                    }
            }
        }
        .accessibilityLabel("Option Escape")
    }
}

/// Thin, non-interactive progress capsule.
private struct ProgressTrack: View {
    let value: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(brandTint)
                    .frame(width: max(4, geo.size.width * value))
                    .animation(.linear(duration: 0.25), value: value)
            }
        }
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(value * 100)) percent")
    }
}

/// Inline banner with an optional fix button.
private struct Banner: View {
    let icon: String?
    let tint: Color
    let title: String
    var message: String? = nil
    var action: (String, () -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Group {
                if let icon { Image(systemName: icon).foregroundStyle(tint) } else { ProgressView().controlSize(.small) }
            }
            .font(.system(size: 14, weight: .semibold))
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.semibold))
                if let message {
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let action {
                Button(action.0, action: action.1).controlSize(.small)
            }
        }
        .padding(10)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: panelRadius - 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Panel surface

/// The app's main colour is monochrome, to match the black-glass app icon and Control Center's
/// Now Playing: white in Dark Mode, black in Light Mode. Change it here to rebrand the panel.
/// Plain dynamic colours, not `.primary`: semantic label colours get vibrancy on glass and turn grey.
let brandTint = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : .black
})
/// Glyphs drawn on `brandTint` (the inverse of it).
private let onBrandTint = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .black : .white
})

/// Corner radius of the panel, close to the macOS 26+ Control Center panel.
/// Inner shapes are concentric with it: inner radius = panelRadius − 16 pt padding.
let panelRadius: CGFloat = 32

/// On macOS 26+ the panel is one Liquid Glass surface with a large continuous radius, like
/// Control Center (the host's own opaque background is hidden in `FitWindowToContent`).
/// macOS 14/15 keep the system popover material.
private struct PanelSurface: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: panelRadius, style: .continuous))
        } else {
            content
        }
    }
}

// MARK: - Window sizing

/// The MenuBarExtra window keeps the height it first opened with, so when a banner or the
/// progress bar comes or goes the panel would float with a gap under the menu bar.
/// This keeps the window fitted to the content, with its top edge fixed under the menu bar.
private struct FitWindowToContent: ViewModifier {
    @State private var height: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { height = $0 })
            .background(WindowResizer(height: height))
    }

    /// The MenuBarExtra host paints an opaque, full-size window background view behind the
    /// SwiftUI content (`.containerBackground(.clear, for: .window)` does not remove it), and the
    /// window gets the host's small corner radius. Hide that view and make the window clear,
    /// so only the rounded glass panel shows. SwiftUI can show that view again when the panel
    /// reopens or redraws, so this runs on every window update (it is a few cheap checks).
    @MainActor static func clearHostBackground(_ window: NSWindow) {
        if window.isOpaque { window.isOpaque = false }
        if window.backgroundColor != .clear { window.backgroundColor = .clear }
        // The window-server shadow draws a rectangular rim around the whole window, which shows
        // past the rounded glass corners, so the glass edge stands on its own.
        if window.hasShadow { window.hasShadow = false }
        guard let host = window.contentView else { return }
        for view in host.subviews where !view.isHidden && view.frame.size.width >= host.bounds.width - 1 {
            if let color = view.layer?.backgroundColor, color.alpha > 0 {
                view.isHidden = true
            }
        }
    }

    private struct WindowResizer: NSViewRepresentable {
        let height: CGFloat

        func makeCoordinator() -> Coordinator { Coordinator() }
        func makeNSView(context: Context) -> NSView { NSView() }

        func updateNSView(_ view: NSView, context: Context) {
            let target = height
            let coordinator = context.coordinator
            DispatchQueue.main.async {
                guard let window = view.window else { return }
                if #available(macOS 26, *) { coordinator.watch(window) }
                guard target > 0 else { return }
                var frame = window.frame
                guard abs(frame.height - target) > 0.5 else { return }
                frame.origin.y = frame.maxY - target
                frame.size.height = target
                window.setFrame(frame, display: true, animate: false)
            }
        }

        /// Re-applies `clearHostBackground` whenever the window updates, opens or resizes.
        @MainActor final class Coordinator {
            private weak var window: NSWindow?
            private var observers: [NSObjectProtocol] = []

            func watch(_ window: NSWindow) {
                FitWindowToContent.clearHostBackground(window)
                guard window !== self.window else { return }
                observers.forEach(NotificationCenter.default.removeObserver)
                self.window = window
                let names: [Notification.Name] = [NSWindow.didUpdateNotification, NSWindow.didBecomeKeyNotification,
                                                  NSWindow.didResizeNotification, NSWindow.didChangeOcclusionStateNotification]
                observers = names.map { name in
                    NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                        MainActor.assumeIsolated {
                            if let window { FitWindowToContent.clearHostBackground(window) }
                        }
                    }
                }
            }

            deinit { observers.forEach(NotificationCenter.default.removeObserver) }
        }
    }
}

// MARK: - Styles (Liquid Glass on macOS 26+, materials before)

private extension View {
    func transportStyle(prominent: Bool) -> some View {
        buttonStyle(CircleButtonStyle(prominent: prominent))
    }
}

private struct GlassGroup: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 10) { content }
        } else {
            content
        }
    }
}

private struct CapsuleSurface: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content.background(.quaternary.opacity(0.6), in: Capsule())
        }
    }
}

/// Round transport button: accent-tinted Liquid Glass on macOS 26+, a filled circle before.
/// Scales down on press so the click feels heard.
private struct CircleButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent && isEnabled ? AnyShapeStyle(onBrandTint) : AnyShapeStyle(isEnabled ? .primary : .tertiary))
            .modifier(CircleSurface(prominent: prominent && isEnabled))
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct CircleSurface: ViewModifier {
    let prominent: Bool
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(prominent ? .regular.tint(brandTint).interactive() : .regular.interactive(), in: .circle)
        } else {
            content.background(Circle().fill(prominent ? AnyShapeStyle(brandTint) : AnyShapeStyle(.quaternary)))
        }
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

extension Settings {
    /// "bill_boerst" → "Bill Boerst".
    static func displayName(forVoice voice: String) -> String {
        voice.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

extension VoiceStore.Availability {
    /// Short state for the voice picker.
    var label: String {
        switch self {
        case .bundled: "Built in"
        case .downloaded: "Downloaded"
        case .remote(let bytes): bytes > 0 ? ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) : "Download"
        case .downloading: "Downloading…"
        case .failed: "Download failed"
        }
    }
}
