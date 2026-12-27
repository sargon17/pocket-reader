#if TINYASR_PROTOTYPE
import SwiftUI

@main
struct TimingPrototype: App {
    @NSApplicationDelegateAdaptor(TimingDelegate.self) private var delegate

    var body: some Scene {
        Window("Word Reader · Timing prototype", id: "timing") {
            TimingView()
        }
        .windowResizability(.contentSize)
    }
}

// SwiftUI can terminate after the last window closes without calling onDisappear.
// Release the MMS Metal session before audio.cpp runs its exit handlers.
private final class TimingDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppState.shared.shutdown() }
    }
}

private struct TimingView: View {
    @ObservedObject var state = AppState.shared
    @State private var tiny = TinyASR()
    @State private var useTiny = true
    @State private var ready = false
    @State private var message = "Preparing TinyASR…"
    @State private var text = """
    The train leaves at 7:45 and arrives in Rome at 10:30. The ticket costs $49.95, including tax. Wait. Did you hear that? I think someone is at the door. Open the GitHub repository and check the README before running Swift tests.
    """

    private var speaker: Speaker { state.speaker }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("Timing", selection: $useTiny) {
                    Text("TinyASR").tag(true)
                    Text("MMS").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
                .disabled(speaker.isActive)
                Spacer()
                Slider(value: Binding(get: { speaker.speed }, set: { speaker.speed = $0 }), in: 1...2, step: 0.1)
                    .accessibilityLabel("Reading speed")
                    .frame(width: 130)
                Text(String(format: "%.1f×", speaker.speed)).monospacedDigit()
            }
            TextEditor(text: $text)
                .font(.body)
                .padding(8)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .frame(height: 100)
                .disabled(speaker.isActive)
            WordReaderView(speaker: speaker, clock: speaker.words)
                .disabled(!speaker.isActive)
            HStack {
                Text(status).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("Read passage") { state.read(text) }
                    .buttonStyle(.borderedProminent)
                    .disabled(speaker.isActive || state.engine.status != .ready ||
                              (useTiny ? !ready : state.aligner.status != .ready) ||
                              text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(width: WordReaderView.size.width)
        .padding(20)
        .task {
            state.engine.start()
            speaker.words.isRunning = true
            do {
                try await tiny.load()
                ready = true
                message = "TinyASR ready"
            } catch { message = error.localizedDescription }
        }
        .task(id: useTiny) {
            if useTiny {
                state.aligner.stop()
                speaker.align = { tokens, samples in
                    do {
                        let spans = try await tiny.align(tokens, samples: samples)
                        message = spans == nil ? "Estimated timing · too few matches" : "TinyASR · matched to source text"
                        return spans
                    } catch {
                        message = "Estimated timing · " + error.localizedDescription
                        return nil
                    }
                }
            } else if state.aligner.isDownloaded {
                state.setWordReader(true)
            }
        }
        .onDisappear { speaker.stop() }
    }

    private var status: String {
        if state.engine.status != .ready { return state.engine.status.label }
        if !state.lastMessage.isEmpty { return state.lastMessage }
        if useTiny { return message }
        if !state.aligner.isDownloaded { return "MMS requires the existing Word Reader model." }
        switch state.aligner.status {
        case .ready: return "MMS ready"
        case .failed(let reason): return reason
        default: return "Preparing MMS…"
        }
    }
}
#endif
