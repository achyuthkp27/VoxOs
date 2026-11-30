import Foundation
import VoxOSCore

/// The notch's settings: how every notch surface looks, and Notch Home's own.
enum NotchSettings {

    // MARK: Every notch surface

    /// Dashboard master switch: everything VoxOS draws in the notch between dictations. A restore
    /// applies it through `MasterSwitches`, so what it switches follows.
    static let masterEnabled = Setting("NotchMasterEnabled", default: true)
    /// The material of the recorder, Notch Home and Claude Code's cards.
    static let material = Setting("NotchMaterial", default: NotchDesign.Material.liquidGlass)
    /// The notch's panels are left out of screenshots, recordings and screen sharing. Off: a
    /// screenshot of a notch bug should show the notch.
    static let hiddenFromCapture = Setting("NotchHiddenFromCapture", default: false)
    /// Notch Home and Claude Code's cards move to the display holding the front app's window. Off:
    /// the notch stays on the display with one (or, with none, the menu bar's).
    static let followsActiveDisplay = Setting("NotchFollowsActiveDisplay", default: false)
    /// Keep a slim, clickable tab under the notch between dictations.
    static let idleTabEnabled = Setting("NotchIdleTabEnabled", default: false)

    // MARK: Notch Home

    /// The notch opens on hover into its pages.
    static let homeEnabled = Setting("NotchHomeEnabled", default: true)
    /// Notch Home stays up over a full-screen app (a video, a game); off, it steps aside.
    static let homeInFullScreen = Setting("NotchHomeInFullScreen", default: false)
    /// The order the pages are walked in, as `NotchHomePage.rawValue`s.
    static let pageOrder = Setting("NotchPageOrder", default: [String]())
    /// The pages switched off in Settings, as `NotchHomePage.rawValue`s.
    static let disabledPages = Setting("NotchDisabledPages", default: [String]())
    /// Until when (seconds since 1970) notices and the meeting band stay out of the notch. A pause
    /// for now, not a preference.
    static let quietUntil = Setting("NotchQuietUntil", default: 0.0, backup: .never)

    // MARK: Bands and notices

    /// A short notice when a Bluetooth device or Wi-Fi connects or drops, the sound moves to
    /// another output, or the adapter goes in or out or the battery runs low.
    static let deviceAlertsEnabled = Setting("NotchDeviceAlertsEnabled", default: true)
    /// Volume and brightness keys show their level in the notch instead of macOS's pop-up.
    static let hudEnabled = Setting("NotchHUDEnabled", default: true)
    /// How that level is drawn.
    static let hudStyle = Setting("NotchHUDStyle", default: NotchHUD.Style.bar)
    /// macOS's notification banners are said again in the notch as they arrive. Off: it reads
    /// every banner through Accessibility.
    static let notificationsEnabled = Setting("NotchNotificationsEnabled", default: false)
    /// A notice when a Focus turns on or off.
    static let focusEnabled = Setting("NotchFocusEnabled", default: true)
    /// A notice when rain is about to start.
    static let rainEnabled = Setting("NotchRainEnabled", default: true)
    /// A band with a mute switch while another app uses the microphone or a camera.
    static let privacyEnabled = Setting("NotchPrivacyEnabled", default: true)
    /// A countdown band for the next meeting, with Join when it has a call link. Needs Calendar
    /// access, which only the Calendar page asks for.
    static let meetingsEnabled = Setting("NotchMeetingsEnabled", default: true)
    /// The collapsed notch says how long until the next meeting when nothing else shows.
    static let freeTimeEnabled = Setting("NotchFreeTimeEnabled", default: false)

    // MARK: Music

    /// The notch shows the playing track and opens into a player on hover.
    static let musicEnabled = Setting("NotchMusicEnabled", default: true)
    /// The bars follow the real sound (needs System Audio Recording). Off: listening to the sound
    /// output turns on macOS's purple recording dot.
    static let musicBarsEnabled = Setting("NotchMusicBarsEnabled", default: false)
    static let musicBarsOnBattery = Setting("NotchMusicBarsOnBattery", default: true)
    /// The sung line on the Music page. Off: a lookup tells lrclib.net what is playing.
    static let lyricsEnabled = Setting("NotchLyricsEnabled", default: false)

    // MARK: Sound page

    /// Each playing app with its own volume.
    static let mixerEnabled = Setting("NotchMixerEnabled", default: true)
    static let soundOutputEnabled = Setting("NotchSoundOutputEnabled", default: true)
    static let soundInputEnabled = Setting("NotchSoundInputEnabled", default: true)
    /// The tab last shown, as `NotchSoundPage.Section.rawValue`.
    static let soundSection = Setting("NotchSoundSection", default: "apps", backup: .never)
    /// Saved sets of app volumes and outputs, as JSON.
    static let volumePresets = Setting("NotchVolumePresets", default: Data?.none)
    /// The preset applied while another app uses the microphone or a camera, by id; empty for none.
    static let callPreset = Setting("NotchCallPreset", default: "")

    // MARK: Notes and Pomodoro

    /// The note whose first line the collapsed notch shows, by id. This and the two below name
    /// notes kept on this Mac, which another Mac has not got.
    static let pinnedNote = Setting("NotchPinnedNote", default: String?.none, backup: .never)
    /// Today's note: its day ("2026-11-21") and id.
    static let dailyNote = Setting("NotchDailyNote", default: [String: String](), backup: .never)
    /// Notes written for calendar meetings, by occurrence, as JSON.
    static let meetingNotes = Setting("NotchMeetingNotes", default: Data?.none, backup: .never)
    /// Meeting notes are also saved as a note on the Notes page.
    static let savesMeetingNotes = Setting("MeetingNotesToNotes", default: true)
    /// Apps hidden while a Pomodoro focus session runs, by bundle id.
    static let focusHiddenApps = Setting("NotchFocusHiddenApps", default: [String]())

    /// Every setting above, for registering defaults and for backups. `NotchSettingsTests` fails
    /// when one is missing.
    static let all: [any AnySetting] = [
        masterEnabled, material, hiddenFromCapture, followsActiveDisplay, idleTabEnabled,
        homeEnabled, homeInFullScreen, pageOrder, disabledPages, quietUntil,
        deviceAlertsEnabled, hudEnabled, hudStyle, notificationsEnabled, focusEnabled, rainEnabled, privacyEnabled,
        meetingsEnabled, freeTimeEnabled,
        musicEnabled, musicBarsEnabled, musicBarsOnBattery, lyricsEnabled,
        mixerEnabled, soundOutputEnabled, soundInputEnabled, soundSection, volumePresets, callPreset,
        pinnedNote, dailyNote, meetingNotes, savesMeetingNotes, focusHiddenApps,
    ]
}
