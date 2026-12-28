import Foundation

/// The reading panel, as on the iPhone (its App/ReadingPanel.swift): a short menu of big words over the foot of
/// the page, and the options of the entry that was picked. Every label is ready to show (ui/CONTRACT.md).
struct ReadingPanel: Encodable, Equatable {
    /// The menu, or one of its entries, in their order there.
    enum Section: Int, Encodable, CaseIterable { case menu, show, voice, speed, text }

    struct Choice: Encodable, Equatable {
        /// What stands after a voice that is not here: it downloads when chosen, or it is on its way.
        enum Mark: String, Encodable { case download, busy }

        var label: String
        var chosen: Bool
        var mark: Mark?
        /// The typeface the label is written in (PageFont).
        var font: String?
        /// What picking it does. It stays in Swift: Blood answers with the option's place.
        var command: WindowCommand

        enum CodingKeys: CodingKey { case label, chosen, mark, font }
    }

    struct Group: Encodable, Equatable {
        var title = ""
        var options: [Choice]
    }

    var section: Section
    var title = ""
    var entries: [WindowState.Number] = []
    var tabs: [String] = []
    var tab = 0
    var line = ""
    var groups: [Group] = []
    /// How far the chosen voice's download is, or what gets it (`action`).
    var status = ""
    var action = false
    var themes = PageTheme.allCases.map(\.label)
    var theme = 0
    var statusCommand: WindowCommand?

    enum CodingKeys: CodingKey { case section, title, entries, tabs, tab, line, groups, status, action, themes, theme }

    static let tabs = ["Blue", "Pocket"]
}

@MainActor
extension ReadingPanel {
    /// `blue`: the tab of the Blue voices shows. The text has options only while it shows as a page.
    static func make(_ section: Section, blue: Bool, settings: ReadingSettings, app: AppState) -> ReadingPanel {
        var panel = ReadingPanel(section: section == .text && settings.look != .page ? .menu : section)
        panel.theme = PageTheme.allCases.firstIndex(of: settings.theme) ?? 0
        let current = settings.systemVoice ? WindowCommand.macVoice : app.voice
        func name(_ id: String) -> String { id == WindowCommand.macVoice ? "Mac Voice" : app.voices.name(of: id) }
        switch panel.section {
        case .menu:
            panel.entries = [.init(value: settings.look.label, label: "Show"),
                             .init(value: settings.voiceOn ? name(current) : "Off", label: "Voice"),
                             .init(value: WindowState.speed(voiceOn: settings.voiceOn, rate: settings.rate, pace: settings.pace), label: settings.voiceOn ? "Speed" : "Pace")]
            if settings.look == .page { panel.entries.append(.init(value: "\(settings.font.label), \(Int(settings.textSize))", label: "Text")) }
        case .show:
            panel.title = "Show"
            panel.groups = [Group(options: Look.allCases.map { Choice(label: $0.label, chosen: settings.look == $0, command: .look($0)) })]
        case .voice:
            panel.title = "Voice"
            panel.tabs = tabs
            panel.tab = blue ? 0 : 1
            panel.line = "AI voices that work offline."
            func chosen(_ id: String) -> Bool { settings.voiceOn && current == id }
            let off = Choice(label: "Off", chosen: !settings.voiceOn, command: .voiceOff)
            if blue {
                panel.groups = [Group(options: [off] + Blue.voices.map { id in
                    // They share one download, so only the chosen one shows it.
                    Choice(label: Blue.shortName(id), chosen: chosen(id), mark: chosen(id) ? app.blue.mark : nil, command: .pickVoice(id))
                })]
                panel.blueStatus(app.blue.status, chosen: Blue.isBlue(current) && settings.voiceOn ? current : nil)
            } else {
                panel.groups = [Group(options: [off] + app.voices.voices.map { voice in
                    Choice(label: voice.name, chosen: chosen(voice.id), mark: app.voices.availability(of: voice).mark, command: .pickVoice(voice.id))
                } + [Choice(label: name(WindowCommand.macVoice), chosen: chosen(WindowCommand.macVoice), command: .pickVoice(WindowCommand.macVoice))])]
                if let voice = app.voices.voices.first(where: { chosen($0.id) }) { panel.pocketStatus(app.voices.availability(of: voice), voice) }
            }
        case .speed where settings.voiceOn:
            panel.title = "Speed"
            panel.groups = [Group(options: ReadingSettings.rates.map { Choice(label: WindowState.times($0), chosen: settings.rate == $0, command: .setRate($0)) })]
        case .speed:
            panel.title = "Words a minute"
            panel.groups = [Group(options: ReadingSettings.paces.map { Choice(label: "\(Int($0))", chosen: settings.pace == $0, command: .setPace($0)) })]
        case .text:
            panel.title = "Text"
            panel.groups = [
                Group(title: "Font", options: PageFont.allCases.map { Choice(label: $0.label, chosen: settings.font == $0, font: $0.rawValue, command: .font($0)) }),
                Group(title: "Size", options: ReadingSettings.sizes.map { Choice(label: "\(Int($0))", chosen: settings.textSize == $0, command: .setTextSize($0)) }),
                Group(title: "Line spacing", options: PageSpacing.allCases.map { Choice(label: $0.label, chosen: settings.spacing == $0, command: .spacing($0)) }),
                Group(title: "Margins", options: PageMargins.allCases.map { Choice(label: $0.label, chosen: settings.margins == $0, command: .margins($0)) }),
            ]
        }
        return panel
    }

    mutating func blueStatus(_ now: BluePack.Status, chosen: String?) {
        switch now {
        case .ready: break
        case .downloading(let fraction): status = "Downloading \(Int(fraction * 100))% of \(Blue.size)"
        case .absent, .failed:
            guard let chosen else { status = "The first Blue voice downloads \(Blue.size)."; return }
            let failed = now != .absent
            offer(failed ? "The download did not work. Try again · \(Blue.size)" : "Download \(Blue.shortName(chosen)) · \(Blue.size)", .pickVoice(chosen))
        }
    }

    mutating func pocketStatus(_ now: VoiceStore.Availability, _ voice: VoiceInfo) {
        let size = ByteCountFormatter.string(fromByteCount: Int64(voice.bytes), countStyle: .file)
        switch now {
        case .bundled, .downloaded: break
        case .downloading: status = "Downloading \(voice.name) · \(size)"
        case .remote: offer("Download \(voice.name) · \(size)", .pickVoice(voice.id))
        case .failed: offer("The download did not work. Try again · \(size)", .pickVoice(voice.id))
        }
    }

    private mutating func offer(_ text: String, _ command: WindowCommand) {
        (status, action, statusCommand) = (text, true, command)
    }
}

private extension BluePack {
    var mark: ReadingPanel.Choice.Mark? {
        switch status { case .ready: nil; case .downloading: .busy; case .absent, .failed: .download }
    }
}

private extension VoiceStore.Availability {
    var mark: ReadingPanel.Choice.Mark? {
        switch self { case .bundled, .downloaded: nil; case .downloading: .busy; case .remote, .failed: .download }
    }
}
