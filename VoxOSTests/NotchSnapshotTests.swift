import AppKit
import SwiftUI
import Testing
import VoxOSNowPlaying

@testable import VoxOS

/// How the notch looks: each band, the cards that can be drawn from made-up content, and Claude
/// Code's cards. Drawn in Solid Black, because Liquid Glass is drawn by the window server, from
/// whatever is behind it.
@MainActor
@Suite(.serialized)
struct NotchSnapshotTests {

    /// Settings and files of their own, removed afterwards.
    private final class Sandbox {
        let suiteName = "NotchSnapshotTests.\(UUID().uuidString)"
        let defaults: UserDefaults
        let folder: URL

        init() throws {
            defaults = try #require(UserDefaults(suiteName: suiteName))
            defaults.set(NotchDesign.Material.solidBlack.rawValue, forKey: DefaultsKeys.notchMaterial)
            folder = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        deinit {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private let sandbox: Sandbox

    init() throws {
        sandbox = try Sandbox()
    }

    private static let notchWidth: CGFloat = 190
    private static let notchHeight: CGFloat = 38
    /// Room round what is drawn, over a plain wallpaper that shows the notch's outline.
    private static let margin: CGFloat = 16
    private static let wallpaper = Color(red: 0.36, green: 0.42, blue: 0.55)

    /// The views that count minutes are drawn as of the start of this one.
    private static var thisMinute: Date {
        Calendar.current.dateInterval(of: .minute, for: Date())?.start ?? Date()
    }

    private func check(
        _ view: some View, size: CGSize, named name: String, renderer: ViewSnapshot.Renderer = .window
    ) throws {
        let canvas = CGSize(width: size.width + Self.margin * 2, height: size.height + Self.margin)
        try ViewSnapshot.check(
            view.frame(width: size.width, height: size.height, alignment: .top)
                .frame(width: canvas.width, height: canvas.height, alignment: .top)
                .background(Self.wallpaper)
                .environment(\.colorScheme, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .defaultAppStorage(sandbox.defaults),
            size: canvas, named: name, renderer: renderer)
    }

    private func checkHome(
        _ content: NotchHome.Content, named name: String, virtualNotch: Bool = false,
        _ configure: (NotchHomeModel) -> Void = { _ in }
    ) throws {
        let model = NotchHomeModel(
            notchWidth: Self.notchWidth, notchHeight: Self.notchHeight, virtualNotch: virtualNotch)
        model.content = content
        configure(model)
        let view = NotchHomeView(
            model: model, onHover: { _ in }, onShuffle: {}, onRepeat: {}, onDropTargeted: { _ in },
            onSelectTrack: { _ in }, onPage: { _ in }, onDragChanged: { _ in }, onDrag: { _, _, _ in },
            onToggleMute: {}, onJoin: { _ in }, onPin: {}, onSelectPage: { _ in })
        let size = NotchHome.windowSize(
            for: content, notchWidth: Self.notchWidth, notchHeight: Self.notchHeight, cardHeight: model.cardHeight)
        // Open, the page bar under the card is Liquid Glass whatever the material.
        try check(view, size: size, named: name, renderer: content == .expanded ? .swiftUI : .window)
    }

    /// A page on its own, at its card's size: the pages in the real card read the user's own data.
    private func checkPage(_ page: some View, height: CGFloat, named name: String) throws {
        let size = CGSize(width: NotchDesign.expandedWidth, height: height)
        try check(
            page.frame(width: size.width, height: size.height, alignment: .top).background(.black), size: size,
            named: name)
    }

    /// Paused, so its position stands still; from a player that is not installed, so no app's icon.
    private static func track(_ id: String = "1", player: String = "example.player") -> NotchTrack {
        NotchTrack(
            id: id, title: "Northern Lights", artist: "The Example Band", isPlaying: false, duration: 240,
            elapsed: 96, stamp: Date(timeIntervalSince1970: 0), rate: 0, artwork: nil,
            tint: Color(red: 0.55, green: 0.7, blue: 1), bundleID: player, album: "Made Up")
    }

    private static func meeting(joinURL: URL?) -> NotchToday.Event {
        NotchToday.Event(
            id: "meeting", title: "Design review", start: thisMinute.addingTimeInterval(5 * 60),
            end: thisMinute.addingTimeInterval(35 * 60), isAllDay: false,
            color: Color(red: 0.4, green: 0.6, blue: 1), joinURL: joinURL)
    }

    // MARK: Bands

    @Test func restingNotch() throws {
        try checkHome(.bare, named: "band-resting")
    }

    @Test func noticeBands() throws {
        try checkHome(
            .notice(NotchHome.Notice(symbol: "headphones", title: "Headphones", detail: "80%")), named: "band-notice")
        try checkHome(
            .notice(NotchHome.Notice(symbol: "wifi", title: "Connected to a network", detail: nil)),
            named: "band-notice-plain")
    }

    @Test func meetingBands() throws {
        try checkHome(
            .meeting(Self.meeting(joinURL: URL(string: "https://meet.example.com/room"))), named: "band-meeting-join")
        try checkHome(.meeting(Self.meeting(joinURL: nil)), named: "band-meeting")
    }

    @Test func privacyBands() throws {
        try checkHome(.privacy(NotchPrivacy.State(microphone: true)), named: "band-microphone")
        try checkHome(
            .privacy(NotchPrivacy.State(microphone: true, camera: true, muted: true)),
            named: "band-camera-and-muted-microphone")
    }

    @Test func noteAndFreeTimeBands() throws {
        try checkHome(.note("Buy oat milk"), named: "band-note")
        try checkHome(.free(Self.thisMinute.addingTimeInterval(25 * 60)), named: "band-free")
    }

    @Test func levelBandsInEveryStyle() throws {
        for style in NotchHUD.Style.allCases {
            sandbox.defaults.set(style.rawValue, forKey: DefaultsKeys.notchHUDStyle)
            try checkHome(.level(.init(kind: .volume, value: 0.5)), named: "band-volume-\(style.rawValue)")
        }
        sandbox.defaults.set(NotchHUD.Style.bar.rawValue, forKey: DefaultsKeys.notchHUDStyle)
        try checkHome(.level(.init(kind: .volume, value: 0.5, muted: true)), named: "band-volume-muted")
        try checkHome(.level(.init(kind: .brightness, value: 0.75)), named: "band-brightness")
    }

    @Test func musicBandWithTwoPlayers() throws {
        try checkHome(.playing, named: "band-music") { model in
            model.track = Self.track()
            model.tracks = [Self.track(), Self.track("2", player: "example.other")]
        }
    }

    // MARK: Cards

    @Test func musicCard() throws {
        try checkHome(.expanded, named: "card-music") { model in
            model.page = .music
            model.track = Self.track()
            model.tracks = [Self.track(), Self.track("2", player: "example.other")]
            model.modes = NotchPlaybackModes.State(shuffle: true, repeatMode: .one)
            model.favorite = true
            model.audioFormat = .lossless
        }
    }

    @Test func musicCardAnswersTheVolumeKeys() throws {
        try checkHome(.expanded, named: "card-music-volume") { model in
            model.page = .music
            model.track = Self.track()
            model.tracks = [Self.track()]
            model.level = .init(kind: .volume, value: 0.5)
        }
    }

    @Test func upNextPage() throws {
        let queue = (1...3).map {
            NowPlayingQueue.Item(
                id: "\($0)", title: "Track \($0)", artist: "The Example Band", album: nil,
                duration: Double($0) * 61, format: nil)
        }
        try checkPage(
            NotchMusicPanel(
                tab: .upNext, queue: queue, rate: 1.5, onTab: { _ in }, onPlay: { _, _ in }, onClose: {}),
            height: NotchMusicPanel.Layout.cardHeight, named: "page-music-up-next")
    }

    @Test func pomodoroPage() throws {
        let now = Date()
        let timers = NotchTimers(defaults: sandbox.defaults, chime: {}, onTaskDone: { _ in })
        try checkPage(
            NotchTimerPage(timers: timers), height: NotchTimerPage.cardHeight, named: "page-pomodoro-ready")
        timers.startPomodoro(.focus, now: now)
        timers.pause(now: now)
        defer { timers.cancel() }
        try checkPage(
            NotchTimerPage(timers: timers), height: NotchTimerPage.cardHeight, named: "page-pomodoro-paused")
    }

    @Test func shelfPage() throws {
        let shelf = NotchShelf(
            storeURL: sandbox.folder.appendingPathComponent("shelf.json"), fileExists: { _ in true })
        try checkPage(
            NotchShelfPage(shelf: shelf, dropping: false, pinned: false, onPin: {}), height: NotchHome.Card.height,
            named: "page-shelf-empty")
        try checkPage(
            NotchShelfPage(shelf: shelf, dropping: true, pinned: true, onPin: {}), height: NotchHome.Card.height,
            named: "page-shelf-dropping")
    }

    @Test func notesPage() throws {
        let notes = NotchNotes(folder: sandbox.folder, defaults: sandbox.defaults)
        try checkPage(NotchNotesPage(notes: notes), height: NotchNotesPage.cardHeight, named: "page-notes-empty")
    }

    // MARK: Claude Code

    private func checkClaudeCode(_ content: ClaudeCodeNotch.Content, named name: String) throws {
        let model = ClaudeCodeNotchModel(notchWidth: Self.notchWidth, notchHeight: Self.notchHeight)
        model.content = content
        let view = ClaudeCodeNotchView(
            model: model, onDecision: { _, _ in }, onOffer: { _ in }, onKeyboard: { _ in }, onReveal: {},
            onSpeak: { _ in }, onDismissReply: {}, onOpenTerminal: { _ in })
        let size = ClaudeCodeNotch.size(
            for: content, notchWidth: Self.notchWidth, notchHeight: Self.notchHeight)
        try check(view, size: size, named: name)
    }

    private static func prompt(
        _ title: String, _ detail: String, questions: [ClaudeCodeQuestion]? = nil, plan: String? = nil
    ) -> ClaudeCodeActivity.PermissionPrompt {
        ClaudeCodeActivity.PermissionPrompt(
            id: UUID(), sessionID: "session", project: "example",
            summary: ClaudeCodeToolSummary(title: title, detail: detail), toolUseID: nil,
            received: Date(timeIntervalSince1970: 0), questions: questions, plan: plan)
    }

    @Test func claudeCodeCards() throws {
        try checkClaudeCode(
            .approval(Self.prompt("Run command", "ls -la"), waiting: 1), named: "claude-code-permission")
        let question = ClaudeCodeQuestion(
            question: "Which colour?", header: "Colour",
            options: [
                .init(label: "Blue", description: "Like the sky"), .init(label: "Green", description: "Like grass"),
            ], multiSelect: false)
        try checkClaudeCode(
            .approval(Self.prompt("Question", "", questions: [question]), waiting: 2), named: "claude-code-question")
        try checkClaudeCode(
            .approval(Self.prompt("Plan", "", plan: "1. Read the file\n2. Change one line"), waiting: 1),
            named: "claude-code-plan")
        try checkClaudeCode(.waiting(2), named: "claude-code-waiting")
        try checkClaudeCode(.offer, named: "claude-code-offer")
    }
}
