import Foundation

enum SiloSeriesSubtitleIntent: Sendable {
    case off
    case track(String)
}

struct SiloSeriesSubtitlePreference: Encodable, Equatable, Sendable {
    struct TrackSignature: Encodable, Equatable, Sendable {
        let source: String
        let language: String?
        let codec: String?
        let label: String?
        let forced: Bool
        let hearingImpaired: Bool

        enum CodingKeys: String, CodingKey {
            case source, language, codec, label, forced
            case hearingImpaired = "hearing_impaired"
        }
    }

    let index: Int
    let language: String
    let mode: String
    let signature: TrackSignature?

    static let off = Self(index: -1, language: "", mode: "off", signature: nil)

    enum CodingKeys: String, CodingKey {
        case index = "subtitle_track_index"
        case language = "subtitle_language"
        case mode = "subtitle_mode"
        case signature = "track_signature"
    }
}
