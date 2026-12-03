import Foundation

struct ReleaseCalendarAvailability: Decodable, Sendable {
    let isAvailable: Bool
    let supportsReminders: Bool
    let countdown: ReleaseCalendarCountdownConfiguration

    private enum CodingKeys: String, CodingKey {
        case installed, settingsSyncEnabled, calendarAvailable, calendarReminders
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
        isAvailable = flag(.installed, .capitalizedInstalled) != false
            && flag(.settingsSyncEnabled, .capitalizedSettingsSyncEnabled) != false
            && flag(.calendarAvailable, .capitalizedCalendarAvailable) == true
        supportsReminders = isAvailable && flag(.calendarReminders, .capitalizedCalendarReminders) == true
        countdown = try ReleaseCalendarCountdownConfiguration(from: decoder)
    }
}
