import AppKit
import Combine
import SwiftUI

/// The word reader: a floating panel that shows the word being spoken, one at a time, with one
/// letter always in the same place so the eyes can rest. It never takes the keyboard focus from
/// the app the user is in.
@MainActor
final class WordPanelController {
    private let state: AppState
    private var panel: NSPanel?
    private var bag = Set<AnyCancellable>()

    init(state: AppState) {
        self.state = state
        state.objectWillChange
            .receive(on: DispatchQueue.main) // after the change, and once a stop-and-restart has settled
            .sink { [weak self] _ in self?.update() }
            .store(in: &bag)
    }

    private func update() {
        let show = state.wordReader && state.speaker.isActive
        guard show != state.speaker.words.isRunning else { return }
        state.speaker.words.isRunning = show
        if show {
            let panel = panel ?? makePanel()
            self.panel = panel
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: WordReaderView.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.title = "Word Reader"
        panel.contentView = ClickThroughHost(rootView: WordReaderView(speaker: state.speaker, clock: state.speaker.words))
        // Upper third of the screen the first time; afterwards where the user left it.
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.midX - panel.frame.width / 2,
                                         y: screen.minY + screen.height * 0.62))
        }
        panel.setFrameAutosaveName("WordReader")
        return panel
    }

    /// The panel is never the key window, so its buttons must take the first click.
    private final class ClickThroughHost: NSHostingView<WordReaderView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

struct WordReaderView: View {
    static let size = CGSize(width: 600, height: 190)
    @ObservedObject var speaker: Speaker
    @ObservedObject var clock: WordClock
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: panelRadius, style: .continuous)
        ZStack(alignment: .bottom) {
            FocusWord(word: clock.word, width: Self.size.width)
                .opacity(speaker.state == .paused ? 0.6 : 1)
                .frame(maxHeight: .infinity)
                .padding(.bottom, 22)
                .accessibilityHidden(true) // the same words are being spoken
            HStack(spacing: 18) {
                button("backward.end.fill", "Back one sentence") { speaker.backOneSentence() }
                button(speaker.state == .paused ? "play.fill" : "pause.fill",
                       speaker.state == .paused ? "Resume" : "Pause") { speaker.togglePause() }
                button("stop.fill", "Stop (\(AppState.shortcutLabel))") { speaker.stop() }
            }
            .padding(.bottom, 12)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        // Solid, not glass: the text must stay readable over any window.
        .background(Color(white: scheme == .dark ? 0.11 : 0.98), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.12), lineWidth: 1))
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .focusable(false)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// One word with its focus letter at a fixed place. Long words shrink to fit.
private struct FocusWord: View {
    let word: String
    let width: CGFloat

    var body: some View {
        let focus = WordTimeline.focusIndex(word)
        let before = String(word.prefix(focus))
        let letter = String(word.dropFirst(focus).prefix(1))
        let after = String(word.dropFirst(focus + 1))
        // A monospaced letter is about 0.62 of the font size wide.
        let x = width * 0.4, margin: CGFloat = 28, ratio: CGFloat = 0.62
        let size = min(52, (x - margin) / (ratio * (CGFloat(before.count) + 0.5)),
                       (width - x - margin) / (ratio * (CGFloat(after.count) + 0.5)))
        let cell = size * ratio
        HStack(spacing: 0) {
            Text(before).fixedSize().frame(width: x - cell / 2, alignment: .trailing)
            Text(letter).fixedSize().foregroundStyle(brandTint).frame(width: cell)
            Text(after).fixedSize().frame(width: width - x - cell / 2, alignment: .leading)
        }
        .foregroundStyle(brandTint.opacity(0.6))
        .font(.system(size: size, weight: .medium, design: .monospaced))
    }
}
