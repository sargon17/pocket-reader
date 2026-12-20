import ReaderCore
import SwiftUI

struct ReaderView: View {
    let reader: Reader
    let library: Library
    @ObservedObject private var state = AppState.shared
    @State private var settings = ReadingSettings.shared
    @State private var scrubbing: Double?
    @State private var showsContents = false
    @State private var showsCredits = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            text
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) { notice }
            controls
        }
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle(reader.item.title)
        .navigationSubtitle(reader.chapter.map { reader.chapters[$0].title } ?? reader.item.author ?? "")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Contents", systemImage: "list.bullet") { showsContents.toggle() }
                    .help("Contents and pages (⌘T)")
                    .keyboardShortcut("t")
                    .popover(isPresented: $showsContents, arrowEdge: .bottom) { ContentsView(reader: reader, library: library) { showsContents = false } }
                options
            }
        }
        .background { shortcuts }
        .task(id: reader.item.id) { await reader.open() }
        .onDisappear { reader.close() }
        .onChange(of: settings.voiceOn) { reader.restart() }
        .onChange(of: settings.look) { reader.keepAwake() }
        .onChange(of: state.speaker.speed) { reader.rateChanged() }
        .sheet(isPresented: $showsCredits) { CreditsView() }
    }

    // MARK: The text

    private var text: some View {
        ZStack {
            if reader.book.paragraphs.isEmpty {
                Color.clear
            } else {
                switch settings.look {
                case .cover:
                    PlayingCover(reader: reader, file: library.cover(reader.item.id)).transition(.opacity)
                case .word:
                    WordView(word: reader.word.text)
                        .contentShape(Rectangle())
                        .onTapGesture { reader.toggle() }
                        .accessibilityLabel(reader.word.text)
                        .accessibilityAddTraits(.updatesFrequently)
                        .transition(.opacity)
                case .page:
                    PageView(reader: reader, word: reader.word, textSize: settings.textSize, follows: reader.followsWord)
                        .transition(.opacity)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: settings.look)
    }

    @ViewBuilder private var notice: some View {
        if let message = reader.message {
            Text(message).font(.callout).multilineTextAlignment(.center)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: .rect(cornerRadius: 10))
                .padding()
                .onTapGesture { reader.message = nil }
                .transition(.opacity)
        } else if settings.look == .page, !reader.followsWord {
            Button("Back to the Word", systemImage: "arrow.up.and.down.text.horizontal") { reader.followsWord = true }
                .controlSize(.large)
                .padding()
                .transition(.opacity)
        }
    }

    // MARK: Controls

    /// Left of Play is what you hear, right of it what you see.
    private var controls: some View {
        VStack(spacing: 6) {
            Slider(value: .init(get: { scrubbing ?? reader.progress }, set: { scrubbing = $0 })) { editing in
                if !editing, let to = scrubbing { reader.jump(to: Int(to * Double(reader.book.length))); scrubbing = nil }
            }
            .controlSize(.small)
            .accessibilityLabel("Place in the text")
            HStack(spacing: 0) {
                Button("Page \(page) of \(reader.pages.count)") { showsContents = true }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Contents and pages")
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 14) {
                    voice
                    button("Back One Sentence", "backward.end.fill", key: "←") { reader.back() }
                        .contextMenu { chapterButton("Previous Chapter", reader.previousChapter) }
                    playButton
                    button("Forward One Sentence", "forward.end.fill", key: "→") { reader.forward() }
                        .contextMenu { chapterButton("Next Chapter", reader.nextChapter) }
                    look
                }
                HStack(spacing: 10) {
                    speed
                    Text(reader.atEnd ? "Finished" : "\(left.readingTime) left").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.callout.monospacedDigit())
            .lineLimit(1)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var page: Int {
        reader.pages.number(at: scrubbing.map { Int($0 * Double(reader.book.length)) } ?? (reader.atEnd ? reader.book.length : reader.word.offset))
    }

    @ViewBuilder private func chapterButton(_ label: String, _ chapter: Chapter?) -> some View {
        if let chapter { Button("\(label): \(chapter.title)") { reader.jump(to: chapter.start) } }
    }

    private var left: Double {
        scrubbing.map { settings.seconds(for: Int((1 - $0) * Double(reader.book.length))) } ?? reader.timeLeft
    }

    private var playButton: some View {
        Button { reader.toggle() } label: {
            ZStack {
                Circle().fill(.primary)
                if reader.isLoading { ProgressView().controlSize(.small).colorInvert() } else {
                    Image(systemName: reader.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 17, weight: .semibold)).foregroundStyle(Color(nsColor: .textBackgroundColor))
                        .contentTransition(.symbolEffect(.replace))
                        .offset(x: reader.isPlaying ? 0 : 1.5)
                }
            }
            .frame(width: 40, height: 40)
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle())
        .help(reader.isPlaying ? "Pause (Space)" : "Play (Space)")
        .accessibilityLabel(reader.isPlaying ? "Pause" : "Play")
    }

    private func button(_ label: String, _ symbol: String, key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 15)).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.borderless)
            .help("\(label) (\(key))")
            .accessibilityLabel(label)
    }

    /// Next to the time left, because it changes it. The voice has a speed, words without the voice have a pace.
    private var speed: some View {
        Menu {
            if settings.voiceOn {
                Picker("Speed", selection: $settings.rate) {
                    ForEach(ReadingSettings.rates, id: \.self) { Text(Self.times($0)).tag($0) }
                }
                .pickerStyle(.inline)
            } else {
                Picker("Words a Minute", selection: $settings.pace) {
                    ForEach(ReadingSettings.paces, id: \.self) { Text("\(Int($0)) words a minute").tag($0) }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Text(settings.voiceOn ? Self.times(settings.rate) : "\(Int(settings.pace)) wpm")
        }
        .menuStyle(.button)
        .controlSize(.small)
        .fixedSize()
        .help(settings.voiceOn ? "Speed of the voice" : "Words a minute without the voice")
        .accessibilityLabel(settings.voiceOn ? "Speed \(Self.times(settings.rate))" : "\(Int(settings.pace)) words a minute")
    }

    private static func times(_ rate: Float) -> String { Double(rate).formatted(.number.precision(.fractionLength(0...2))) + "×" }

    private var voice: some View {
        Button { settings.voiceOn.toggle() } label: {
            Image(systemName: settings.voiceOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .contentTransition(.symbolEffect(.replace))
                .font(.system(size: 15)).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(settings.voiceOn ? "Turn the Voice Off (M)" : "Turn the Voice On (M)")
        .accessibilityLabel("Voice")
        .accessibilityValue(settings.voiceOn ? "On" : "Off")
    }

    private var look: some View {
        Menu {
            Picker("Show", selection: $settings.look) {
                ForEach(Look.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: settings.look.symbol).font(.system(size: 15))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 28, height: 28)
        .help("Show: \(settings.look.label) (⌘1, ⌘2, ⌘3)")
        .accessibilityLabel("Show")
        .accessibilityValue(settings.look.label)
    }

    private var options: some View {
        Menu {
            Picker("Voice", selection: .init(get: { settings.systemVoice ? VoicePick.system : state.voice }, set: pick)) {
                ForEach(state.voices.voices) { voice in
                    Text("\(voice.name) · \(state.voices.availability(of: voice).label)").tag(voice.id)
                }
                Divider()
                Text("Mac Voice").tag(VoicePick.system)
            }
            Picker("Text Size", selection: $settings.textSize) {
                ForEach(ReadingSettings.sizes, id: \.self) { Text("\(Int($0)) pt").tag($0) }
            }
            Divider()
            Button("Credits…") { showsCredits = true }
        } label: {
            Label("Options", systemImage: "ellipsis.circle")
        }
        .help("Voice, text size and credits")
    }

    private enum VoicePick { static let system = "system" }

    /// A Pocket TTS voice that is not on this Mac downloads; Michael reads until it is here.
    private func pick(_ id: String) {
        if id == VoicePick.system {
            settings.systemVoice = true
        } else {
            settings.systemVoice = false
            state.selectVoice(id)
        }
        reader.restart()
    }

    private func size(_ step: Int) {
        let sizes = ReadingSettings.sizes, i = sizes.lastIndex(notAfter: settings.textSize) { $0 }
        settings.textSize = sizes[min(max(i + step, 0), sizes.count - 1)]
    }

    /// Keys, as in other players and readers.
    private var shortcuts: some View {
        Group {
            Button("Play or Pause") { reader.toggle() }.keyboardShortcut(.space, modifiers: [])
            Button("Back") { reader.back() }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("Forward") { reader.forward() }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("Previous Chapter") { if let c = reader.previousChapter { reader.jump(to: c.start) } }.keyboardShortcut("[")
            Button("Next Chapter") { if let c = reader.nextChapter { reader.jump(to: c.start) } }.keyboardShortcut("]")
            Button("Voice") { settings.voiceOn.toggle() }.keyboardShortcut("m", modifiers: [])
            Button("Bigger") { size(1) }.keyboardShortcut("+")
            Button("Bigger") { size(1) }.keyboardShortcut("=")
            Button("Smaller") { size(-1) }.keyboardShortcut("-")
            ForEach(Look.allCases) { look in Button(look.label) { settings.look = look }.keyboardShortcut(look.key) }
        }
        .hidden()
        .accessibilityHidden(true)
    }
}

/// One word with its focus letter at a fixed place, 40 % across, as in the Word Reader panel. Long words shrink to fit.
struct WordView: View {
    let word: String

    var body: some View {
        GeometryReader { box in
            let focus = Words.focusIndex(word)
            let before = String(word.prefix(focus)), letter = String(word.dropFirst(focus).prefix(1)), after = String(word.dropFirst(focus + 1))
            // A monospaced letter is about 0.62 of the font size wide.
            let width = box.size.width, x = width * 0.4, margin: CGFloat = 24, ratio: CGFloat = 0.62
            let size = min(64, (x - margin) / (ratio * (CGFloat(before.count) + 0.5)), (width - x - margin) / (ratio * (CGFloat(after.count) + 0.5)))
            let cell = size * ratio
            HStack(spacing: 0) {
                Text(before).fixedSize().frame(width: x - cell / 2, alignment: .trailing)
                Text(letter).fixedSize().foregroundStyle(Color.primary).frame(width: cell)
                Text(after).fixedSize().frame(width: width - x - cell / 2, alignment: .leading)
            }
            .foregroundStyle(Color.primary.opacity(0.6))
            .font(.system(size: size, weight: .medium, design: .monospaced))
            .frame(maxHeight: .infinity)
        }
    }
}

/// The cover, for listening. It steps back while paused.
private struct PlayingCover: View {
    let reader: Reader
    let file: URL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { box in
            let side = min(box.size.height - 64, (box.size.width - 96) * 1.5)
            CoverView(item: reader.item, file: file, side: max(side, 1))
                .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
                .frame(maxWidth: box.size.width - 64, maxHeight: max(side, 1))
                .scaleEffect(reader.isPlaying || reduceMotion ? 1 : 0.92)
                .animation(.spring(response: 0.4, dampingFraction: 1), value: reader.isPlaying)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { reader.toggle() }
        }
    }
}

/// The makers of the voices and the software. The licence of the voices asks for this.
struct CreditsView: View {
    @Environment(\.dismiss) private var dismiss
    private let text = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md", subdirectory: "Licenses")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map { Markdown.text($0).replacingOccurrences(of: "\n", with: "\n\n") }
        ?? "The credits are in THIRD_PARTY_NOTICES.md, next to the app's source."

    var body: some View {
        VStack(spacing: 0) {
            ScrollView { Text(text).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(20) }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 560, height: 520)
    }
}
