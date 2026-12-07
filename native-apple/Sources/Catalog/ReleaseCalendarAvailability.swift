import Foundation

struct ReleaseCalendarAvailability: Decodable, Sendable {
    private let calendarEnabled: Bool
    private let settingsSyncEnabled: Bool
    private let remindersEnabled: Bool
    private var requiresSettingsSync = true

    var isAvailable: Bool { calendarEnabled && (settingsSyncEnabled || !requiresSettingsSync) }
    var supportsReminders: Bool { isAvailable && remindersEnabled }
    let supportsSeerr: Bool
    let allowsTMDbProxy: Bool
    let countdown: ReleaseCalendarCountdownConfiguration

    private enum CodingKeys: String, CodingKey {
        case installed, settingsSyncEnabled, calendarAvailable, calendarReminders, seerrEnabled, tmdbAvailable
        case capitalizedTMDbAvailable = "TmdbAvailable"
        case capitalizedSeerrEnabled = "SeerrEnabled"
        case capitalizedInstalled = "Installed"
        case capitalizedSettingsSyncEnabled = "SettingsSyncEnabled"
        case capitalizedCalendarAvailable = "CalendarAvailable"
        case capitalizedCalendarReminders = "CalendarReminders"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ key: CodingKeys, _ capitalized: CodingKeys) -> Bool? {
            try? values.decode(Bool.self, forKey: values.contains(key) ? key : capitalized)
        }
        let installed = flag(.installed, .capitalizedInstalled) != false
        calendarEnabled = installed && flag(.calendarAvailable, .capitalizedCalendarAvailable) == true
        settingsSyncEnabled = flag(.settingsSyncEnabled, .capitalizedSettingsSyncEnabled) != false
        supportsSeerr = installed && settingsSyncEnabled && flag(.seerrEnabled, .capitalizedSeerrEnabled) == true
        allowsTMDbProxy = installed && flag(.tmdbAvailable, .capitalizedTMDbAvailable) != false
        remindersEnabled = flag(.calendarReminders, .capitalizedCalendarReminders) == true
        countdown = try ReleaseCalendarCountdownConfiguration(from: decoder)
    }

    func forPlexCompanion() -> Self {
        var status = self
        status.requiresSettingsSync = false
        return status
    }
}
