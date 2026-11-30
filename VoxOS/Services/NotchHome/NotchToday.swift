import Combine
import EventKit
import Foundation
import SwiftUI
import VoxOSCore

/// The notch's Today page: the next few events and the weather; and, collapsed, a countdown to
/// the next meeting with a way to join it.
///
/// Calendar access is asked for only when the page is first opened, never at launch, with
/// EventKit's full access (macOS 14+). Weather reuses the Agent's Open-Meteo lookup and is
/// fetched at most every half hour. The meeting is found when the calendar changes and at the
/// moments it can change (a meeting coming into its last five minutes, or running out of the
/// five after its start), never by polling.
@MainActor
final class NotchToday: ObservableObject {
    static let shared = NotchToday()

    struct Event: Identifiable, Equatable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let isAllDay: Bool
        let color: Color
        /// A video call's link, from the event's URL, location or notes.
        var joinURL: URL? = nil
        /// Where it is, when that is a place rather than a link.
        var location: String? = nil
        /// The calendar it is on, said when there is no place.
        var calendarName: String? = nil
        /// Who else is invited, by name (or address), without the user.
        var attendees: [String] = []
        /// Their email addresses, for a note to them.
        var attendeeEmails: [String] = []
        /// The event's own notes: often the agenda.
        var notes: String? = nil
    }

    struct Weather: Equatable {
        let temperature: Int
        let high: Int?
        let low: Int?
        let symbol: String
        let conditions: String
        let place: String?
        /// Daylight where the weather is; nil when the service did not say.
        var isDay: Bool? = nil

        // What the Weather page reads beside the chip's numbers, in the units they were measured
        // in (°C, km/h, percent); `NotchWeatherFormat` converts them for the reader's region.
        var temperatureC: Double? = nil
        var feelsLikeC: Double? = nil
        var humidity: Double? = nil
        var windKPH: Double? = nil
        /// Today's chance of rain, 0…100.
        var rainChance: Double? = nil
        /// Up to five days, today first.
        var days: [Day] = []
        /// When it was fetched, so the page can say "as of" rather than imply it is live.
        var readAt: Date? = nil

        struct Day: Equatable, Identifiable {
            /// The start of the day, on this Mac's calendar.
            let date: Date
            let highC: Double
            let lowC: Double
            /// 0…100; nil when the service did not say.
            let rainChance: Double?
            let conditions: String

            var id: Date { date }
            var symbol: String { NotchToday.symbol(for: conditions) }
        }

        /// What the Weather page draws.
        enum Kind: Equatable {
            case clear
            case partlyCloudy
            case cloudy
            case fog
            case rain
            case snow
            case thunder
        }

        var kind: Kind { NotchToday.kind(for: conditions) }
    }

    enum CalendarAccess: Equatable {
        case notDetermined
        case granted
        case denied
    }

    /// How many events the Calendar page lists; it scrolls past the first few.
    nonisolated static let eventLimit = 100
    static let weatherLifetime: TimeInterval = 30 * 60
    /// The countdown shows from this long before a meeting…
    nonisolated static let meetingLead: TimeInterval = 2 * 60
    /// …until this long after it starts, for joining a little late.
    nonisolated static let meetingGrace: TimeInterval = 2 * 60
    /// The Calendar page offers Join from this long before a call.
    nonisolated static let joinLead: TimeInterval = 10 * 60
    /// Hosts of video calls whose links are a way in.
    nonisolated static let meetingHosts = [
        "zoom.us", "zoomgov.com", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com",
        "whereby.com", "meet.jit.si", "chime.aws", "facetime.apple.com", "gotomeeting.com", "meet.goto.com",
        "bluejeans.com", "around.co", "app.slack.com",
    ]

    /// The day the Calendar page shows, at its start: today, unless another was picked in the strip.
    @Published private(set) var selectedDay: Date = Calendar.current.startOfDay(for: Date())
    /// Everything on the selected day, all-day events first.
    @Published private(set) var dayEvents: [Event] = []
    /// The strip's days that have an event, each at its start.
    @Published private(set) var busyDays: Set<Date> = []
    @Published private(set) var weather: Weather?
    @Published private(set) var calendarAccess: CalendarAccess = NotchToday.currentAccess()
    /// The meeting about to start, or just started.
    @Published private(set) var meeting: Event?
    /// When the free time ends: the next meeting's start, while no meeting is on and one comes
    /// within the next twelve hours.
    @Published private(set) var freeUntil: Date?

    private let store = EKEventStore()
    private var weatherFetched: Date?
    private var weatherTask: Task<Void, Never>?
    private var changeObserver: NSObjectProtocol?
    private var reloadTask: Task<Void, Never>?
    private var watchingMeetings = false
    private var meetingTimer: Timer?
    /// Meetings joined, hidden or swiped away from the band, by occurrence, and until when: for
    /// good, or until the start for one snoozed.
    private var hiddenMeetings: [String: Date] = [:]
    /// Every event in the days around the selected one.
    private var stripEvents: [Event] = []

    private init() {
        // The store posts every change twice, about two seconds apart: coalesced into one reload.
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleReload() }
        }
    }

    /// Called when the Today page opens; it opens on today.
    func refresh(now: Date = Date()) {
        selectedDay = Calendar.current.startOfDay(for: now)
        // The status read can lag a grant made in this run, so a grant seen here is kept.
        if calendarAccess != .granted { calendarAccess = Self.currentAccess() }
        if calendarAccess == .granted { reloadEvents() }
        if weatherFetched.map({ now.timeIntervalSince($0) > Self.weatherLifetime }) ?? true { fetchWeather() }
    }

    func requestCalendarAccess() {
        Task { @MainActor in
            // Without a usage description this returns false at once, without asking; with one, it
            // returns the user's answer.
            let granted = (try? await store.requestFullAccessToEvents()) ?? false
            // The request's own answer, not the status read, which can lag it.
            calendarAccess = granted ? .granted : Self.currentAccess()
            guard calendarAccess == .granted else { return }
            Self.grantedThisRun = true
            store.reset()
            reloadEvents()
        }
    }

    /// Access granted in this run counts before the status read catches up with it.
    private static var grantedThisRun = false
    static var accessGranted: Bool { grantedThisRun || currentAccess() == .granted }

    static func currentAccess() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }

    // MARK: Events

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.reloadEvents()
            self?.checkMeetings()
        }
    }

    /// Shows a day picked in the strip, which centres on it.
    func select(_ day: Date) {
        selectedDay = Calendar.current.startOfDay(for: day)
        if calendarAccess == .granted { reloadEvents() }
    }

    /// The selected day's events, and which of the days around it have any.
    private func reloadEvents() {
        let calendar = Calendar.current
        let days = Self.stripDays(around: selectedDay, calendar: calendar)
        guard let first = days.first, let last = days.last,
            let end = calendar.date(byAdding: .day, value: 1, to: last)
        else { return }
        let predicate = store.predicateForEvents(withStart: first, end: end, calendars: nil)
        stripEvents = store.events(matching: predicate).map(Self.event(from:))
        busyDays = Self.busyDays(stripEvents, in: days, calendar: calendar)
        dayEvents = Self.events(stripEvents, on: selectedDay, calendar: calendar)
    }

    private static func address(of participant: EKParticipant) -> String? {
        let url = participant.url
        guard url.scheme?.lowercased() == "mailto" else { return nil }
        let address = url.absoluteString.dropFirst("mailto:".count).removingPercentEncoding ?? ""
        return address.contains("@") ? address : nil
    }

    private static func event(from event: EKEvent) -> Event {
        let others = (event.attendees ?? []).filter { !$0.isCurrentUser }
        return Event(
            id: event.eventIdentifier ?? UUID().uuidString, title: event.title ?? String(localized: "Untitled"),
            start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
            color: event.calendar.map { Color(cgColor: $0.cgColor) } ?? .white,
            joinURL: joinURL(in: [event.url?.absoluteString, event.location, event.notes]),
            location: place(event.location), calendarName: event.calendar?.title,
            attendees: others.map { $0.name ?? Self.address(of: $0) ?? "" }.filter { !$0.isEmpty },
            attendeeEmails: others.compactMap(Self.address(of:)),
            notes: event.notes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap {
                $0.isEmpty ? nil : $0
            })
    }

    /// The first link to a known video-call host, in the order given.
    nonisolated static func joinURL(in texts: [String?]) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        for text in texts.compactMap({ $0 }) where !text.isEmpty {
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let url = match.url, url.scheme == "https" || url.scheme == "http",
                    let host = url.host?.lowercased()
                else { continue }
                if meetingHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return url }
            }
        }
        return nil
    }

    // MARK: Meeting

    /// Notch Home turns this on while the countdown is wanted and calendar access is granted.
    func watchMeetings(_ on: Bool) {
        guard on != watchingMeetings else { return }
        watchingMeetings = on
        if on {
            checkMeetings()
        } else {
            meetingTimer?.invalidate()
            meetingTimer = nil
            meeting = nil
            freeUntil = nil
        }
    }

    /// Joined, hidden or swiped away: gone until the next meeting (a repeating event's next
    /// occurrence still shows).
    func dismissMeeting() {
        hideMeeting(until: .distantFuture)
    }

    /// Snoozed: away until the meeting starts, then back saying "now".
    func snoozeMeeting() {
        guard let meeting, meeting.start > Date() else { return }
        hideMeeting(until: meeting.start)
    }

    private func hideMeeting(until: Date) {
        guard let meeting else { return }
        ActivityTrail.mark(until == .distantFuture ? "notch meeting hidden" : "notch meeting snoozed")
        hiddenMeetings[Self.occurrence(of: meeting)] = until
        // Kept small: what has run out is forgotten.
        hiddenMeetings = hiddenMeetings.filter { $0.value > Date().addingTimeInterval(-Self.meetingGrace) }
        self.meeting = nil
        checkMeetings()
    }

    /// The note kept for this meeting, made the first time, shown on the Notes page.
    static func openNote(for event: Event) {
        ActivityTrail.mark("notch meeting note opened")
        NotchNotes.shared.openMeetingNote(
            key: occurrence(of: event), title: event.title, start: event.start, attendees: event.attendees,
            agenda: event.notes, link: event.joinURL)
        NotchNotes.showInNotch()
    }

    /// A Mail draft to the others invited, saying the user is running a few minutes late. Only
    /// a draft: Mail opens it, and the user sends it.
    static func draftRunningLate(_ event: Event) {
        guard !event.attendeeEmails.isEmpty else { return }
        ActivityTrail.mark("notch running late drafted")
        let script = runningLateScript(
            to: event.attendeeEmails, subject: String(localized: "Running a few minutes late: \(event.title)"),
            body: String(
                localized: "Hi all,\n\nI'm running a few minutes late for \(event.title). I'll join as soon as I can.\n"
            ))
        Task { _ = await AgentAppleScript.runDetached(script, timeout: 20) }
    }

    /// Mail's script for a visible draft with one recipient per address; it is never sent.
    nonisolated static func runningLateScript(to addresses: [String], subject: String, body: String) -> String {
        let recipients = addresses.map {
            "make new to recipient at end of to recipients with properties {address:\"\(AgentMusic.escape($0))\"}"
        }
        return """
            tell application "Mail"
              set draft to make new outgoing message with properties {subject:"\(AgentMusic.escape(subject))", content:"\(AgentMusic.escape(body))", visible:true}
              tell draft
                \(recipients.joined(separator: "\n    "))
              end tell
              activate
            end tell
            """
    }

    /// One occurrence of an event: a repeating event shares its identifier across them.
    nonisolated static func occurrence(of event: Event) -> String {
        "\(event.id)@\(Int(event.start.timeIntervalSince1970))"
    }

    func join(_ event: Event) {
        guard let url = event.joinURL else { return }
        ActivityTrail.mark("notch meeting joined")
        NSWorkspace.shared.open(url)
        MeetingNotes.shared.joined(title: event.title, end: event.end)
        if meeting?.id == event.id { dismissMeeting() }
    }

    private func checkMeetings(now: Date = Date()) {
        meetingTimer?.invalidate()
        meetingTimer = nil
        guard watchingMeetings, calendarAccess == .granted || Self.currentAccess() == .granted,
            let end = Calendar.current.date(byAdding: .hour, value: 12, to: now)
        else {
            if meeting != nil { meeting = nil }
            if freeUntil != nil { freeUntil = nil }
            return
        }
        let predicate = store.predicateForEvents(
            withStart: now.addingTimeInterval(-Self.meetingGrace), end: end, calendars: nil)
        let candidates = store.events(matching: predicate)
            .filter { event in
                event.status != .canceled
                    && event.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined
            }
            .map(Self.event(from:))
            .filter { event in hiddenMeetings[Self.occurrence(of: event)].map { now < $0 } != true }
        let (current, next) = Self.meeting(in: candidates, now: now)
        if meeting != current { meeting = current }
        let free = Self.freeUntil(in: candidates, now: now)
        if freeUntil != free { freeUntil = free }
        // A snoozed meeting comes back at its start.
        let snoozeEnds = hiddenMeetings.values.filter { $0 > now && $0 != .distantFuture }.min()
        // A meeting under way ending frees the time.
        let busyEnds = candidates.filter { !$0.isAllDay && $0.start <= now && $0.end > now }.map(\.end).min()
        guard
            let wake = [Self.nextCheck(current: current, next: next, now: now), snoozeEnds, busyEnds]
                .compactMap({ $0 }).min()
        else { return }
        let timer = Timer(fire: wake, interval: 0, repeats: false) { _ in
            Task { @MainActor in NotchToday.shared.checkMeetings() }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        meetingTimer = timer
    }

    /// The meeting to count down to (within its lead, or its grace after starting, and not over)
    /// and the next one after that; all-day events are not meetings.
    nonisolated static func meeting(in events: [Event], now: Date) -> (current: Event?, next: Event?) {
        let timed = events.filter { !$0.isAllDay }.sorted { $0.start < $1.start }
        let current = timed.first {
            now >= $0.start.addingTimeInterval(-meetingLead) && now < $0.start.addingTimeInterval(meetingGrace)
                && now < $0.end
        }
        let next = timed.first { $0.start.addingTimeInterval(-meetingLead) > now }
        return (current, next)
    }

    /// The next meeting's start while none is under way; nil during one, or with none ahead.
    nonisolated static func freeUntil(in events: [Event], now: Date) -> Date? {
        let timed = events.filter { !$0.isAllDay }
        guard !timed.contains(where: { $0.start <= now && $0.end > now }) else { return nil }
        return timed.map(\.start).filter { $0 > now }.min()
    }

    /// When the answer can next change: the shown meeting running out, or the next one coming in.
    nonisolated static func nextCheck(current: Event?, next: Event?, now: Date) -> Date? {
        [
            current.map { min($0.start.addingTimeInterval(meetingGrace), $0.end) },
            next.map { $0.start.addingTimeInterval(-meetingLead) },
        ]
        .compactMap { $0 }
        .filter { $0 > now }
        .min()
    }

    /// The Calendar page offers Join from a few minutes before a call until it ends.
    nonisolated static func canJoin(_ event: Event, now: Date) -> Bool {
        event.joinURL != nil && now >= event.start.addingTimeInterval(-joinLead) && now < event.end
    }

    /// "4m" before the start, rounded up so it never says 0; "now" from the start.
    nonisolated static func countdown(to start: Date, now: Date) -> String {
        let seconds = start.timeIntervalSince(now)
        guard seconds > 0 else { return String(localized: "now") }
        return String(localized: "\(Int((seconds / 60).rounded(.up)))m")
    }

    /// How many days either side of the selected one the strip can show.
    nonisolated static let stripReach = 7

    /// The selected day and a week either side, each at its start.
    nonisolated static func stripDays(around day: Date, reach: Int = stripReach, calendar: Calendar = .current)
        -> [Date]
    {
        let start = calendar.startOfDay(for: day)
        return (-reach...reach).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    /// Whether the event covers any of the day; one ending at the day's midnight does not.
    nonisolated static func event(_ event: Event, isOn day: Date, calendar: Calendar = .current) -> Bool {
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return false }
        return event.start < end && (event.end > start || (event.end == event.start && event.start >= start))
    }

    /// The days that have an event, out of those given.
    nonisolated static func busyDays(_ events: [Event], in days: [Date], calendar: Calendar = .current) -> Set<Date> {
        Set(days.filter { day in events.contains { event($0, isOn: day, calendar: calendar) } })
    }

    /// A day's events: all-day ones first, then by when they start.
    nonisolated static func events(_ events: [Event], on day: Date, calendar: Calendar = .current) -> [Event] {
        events
            .filter { event($0, isOn: day, calendar: calendar) }
            .sorted { lhs, rhs in
                if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
                return lhs.start < rhs.start
            }
    }

    /// A location as a place: its first line, and nothing when it is only a link.
    nonisolated static func place(_ location: String?) -> String? {
        guard let line = location?.split(whereSeparator: \.isNewline).first else { return nil }
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !text.contains("://") else { return nil }
        return text
    }

    /// How far through it is, 0…1, while it is on; nil before and after, and for all-day events.
    nonisolated static func progress(_ event: Event, now: Date) -> Double? {
        guard !event.isAllDay, now >= event.start, now < event.end else { return nil }
        let length = event.end.timeIntervalSince(event.start)
        return length > 0 ? now.timeIntervalSince(event.start) / length : nil
    }

    /// The line under a title: where, then how soon — "Toit · in 25 min", "Zoom · ends in 20 min".
    nonisolated static func detail(_ event: Event, now: Date) -> String {
        var parts: [String] = []
        if let place = event.location ?? event.calendarName { parts.append(place) }
        if !event.isAllDay {
            if progress(event, now: now) != nil {
                let minutes = Int((event.end.timeIntervalSince(now) / 60).rounded(.up))
                parts.append(String(localized: "ends in \(minutes) min"))
            } else if event.start > now, event.start.timeIntervalSince(now) < 60 * 60 {
                let minutes = Int((event.start.timeIntervalSince(now) / 60).rounded(.up))
                parts.append(String(localized: "in \(minutes) min"))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// A time short enough for the Calendar page's column: "10:30", or "10:30a" where the clock is
    /// twelve-hour; a time on another day reads as that day's date.
    nonisolated static func shortTime(_ date: Date, on day: Date, calendar: Calendar = .current) -> String {
        guard calendar.isDate(date, inSameDayAs: day) else {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(.dateTime.hour(.defaultDigits(amPM: .narrow)).minute())
    }

    // MARK: Weather

    private func fetchWeather() {
        weatherTask?.cancel()
        weatherTask = Task { @MainActor [weak self] in
            let summary = await AgentWeather.current()
            guard !Task.isCancelled, let self else { return }
            if let weather = Self.weather(from: summary) {
                self.weather = weather
                self.weatherFetched = Date()
            }
        }
    }

    nonisolated static func weather(
        from summary: [String: Any], now: Date = Date(), calendar: Calendar = .current
    ) -> Weather? {
        guard let temperature = summary["temperature_c"] as? Double else { return nil }
        let conditions = summary["conditions"] as? String ?? ""
        let today = (summary["outlook"] as? [[String: Any]])?.first
        let isDay = summary["is_day"] as? Bool
        var weather = Weather(
            temperature: Int(temperature.rounded()), high: (today?["high_c"] as? Double).map { Int($0.rounded()) },
            low: (today?["low_c"] as? Double).map { Int($0.rounded()) },
            symbol: symbol(for: conditions, isDay: isDay ?? true), conditions: conditions,
            place: summary["place"] as? String, isDay: isDay)
        weather.temperatureC = temperature
        weather.feelsLikeC = summary["feels_like_c"] as? Double
        weather.humidity = summary["humidity_pct"] as? Double
        weather.windKPH = summary["wind_kmh"] as? Double
        weather.rainChance = today?["rain_chance_pct"] as? Double
        weather.days = (summary["forecast"] as? [[String: Any]] ?? []).prefix(forecastDays).compactMap {
            day(from: $0, calendar: calendar)
        }
        weather.readAt = now
        return weather
    }

    /// How many days the Weather page lists, today included.
    nonisolated static let forecastDays = 5

    /// One forecast day from the summary; its "2026-10-29" read as that day on this Mac's calendar.
    nonisolated static func day(from entry: [String: Any], calendar: Calendar = .current) -> Weather.Day? {
        guard let text = entry["date"] as? String, let high = entry["high_c"] as? Double,
            let low = entry["low_c"] as? Double
        else { return nil }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
            let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        else { return nil }
        return Weather.Day(
            date: date, highC: high, lowC: low, rainChance: entry["rain_chance_pct"] as? Double,
            conditions: entry["conditions"] as? String ?? "")
    }

    /// From Open-Meteo's weather-code text ("clear sky", "partly cloudy", "slight rain showers",
    /// "thunderstorm with hail"…), the scene to draw; storms first, since they come with rain.
    nonisolated static func kind(for conditions: String) -> Weather.Kind {
        let text = conditions.lowercased()
        if text.contains("thunder") { return .thunder }
        if text.contains("snow") { return .snow }
        if text.contains("rain") || text.contains("drizzle") || text.contains("shower") { return .rain }
        if text.contains("fog") { return .fog }
        if text.contains("overcast") { return .cloudy }
        if text.contains("partly") || text.contains("mainly") || text.contains("cloud") { return .partlyCloudy }
        return .clear
    }

    /// The SF Symbol for the conditions; at night a moon where the day has a sun.
    nonisolated static func symbol(for conditions: String, isDay: Bool = true) -> String {
        let text = conditions.lowercased()
        if text.contains("thunder") { return "cloud.bolt.rain.fill" }
        if text.contains("snow") { return "cloud.snow.fill" }
        if text.contains("rain") || text.contains("drizzle") || text.contains("shower") { return "cloud.rain.fill" }
        if text.contains("fog") { return "cloud.fog.fill" }
        if text.contains("overcast") { return "cloud.fill" }
        if text.contains("partly") || text.contains("mainly") { return isDay ? "cloud.sun.fill" : "cloud.moon.fill" }
        if text.contains("clear") { return isDay ? "sun.max.fill" : "moon.stars.fill" }
        return "cloud.fill"
    }
}
