import Foundation

enum ReleaseCalendarColorMode: String, Codable, Identifiable {
    case type, status

    var id: Self { self }

    func tone(release: ReleaseCalendarEntry.Release, availability: ReleaseCalendarEntry.Availability) -> ReleaseCalendarTone {
        if self == .type { return release == .airing ? .accent : .movie }
        switch availability {
        case .available: return .ready
        case .upcoming: return .accent
        case .missing: return .missing
        }
    }
}

enum ReleaseCalendarTone: Equatable {
    case accent, movie, ready, missing
}

enum ReleaseCalendarArtworkStyle: String, Codable, Identifiable {
    case poster, thumb

    var id: Self { self }
    var aspectRatio: CGFloat { self == .poster ? 2 / 3 : 16 / 9 }
}

enum ReleaseCalendarArtworkSlot {
    case featured, upcoming, ready
}

struct ReleaseCalendarArtworkSelection: Equatable {
    let style: ReleaseCalendarArtworkStyle
    let url: URL?
}

extension ReleaseCalendarEntry {
    func countdownArtwork(_ preferredStyle: ReleaseCalendarArtworkStyle, slot: ReleaseCalendarArtworkSlot,
                          hidingSpoilers: Bool) -> ReleaseCalendarArtworkSelection {
        let still = hidingSpoilers ? nil : stillURL
        switch slot {
        case .featured: return .init(style: .thumb, url: backdropURL ?? still)
        case .upcoming where preferredStyle == .poster: return .init(style: .poster, url: posterURL)
        case .upcoming, .ready: return .init(style: .thumb, url: still ?? backdropURL ?? posterURL)
        }
    }
}
