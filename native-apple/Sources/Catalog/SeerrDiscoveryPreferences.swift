import Foundation

struct SeerrDiscoveryPreferences {
    static let storageKey = "seerrDiscoveryByAccount"

    private var adultContentChoices: [String: Bool]

    init(data: Data = Data()) {
        adultContentChoices = (try? JSONDecoder().decode([String: Bool].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(adultContentChoices)) ?? Data() }

    func hidesAdultContent(accountID: String) -> Bool {
        adultContentChoices[accountID] ?? true
    }

    mutating func setHidesAdultContent(_ hidesAdultContent: Bool, accountID: String) {
        adultContentChoices[accountID] = hidesAdultContent ? nil : false
    }

    func contentPolicy(accountID: String) -> SeerrDiscoverContentPolicy {
        SeerrDiscoverContentPolicy(hidesAdultContent: hidesAdultContent(accountID: accountID))
    }
}

struct SeerrDiscoverContentPolicy {
    let hidesAdultContent: Bool

    private static let adultKeywords = [
        #"\bsex\b"#, "sexual", #"\bporn\b"#, "erotic", #"\bnude\b"#, "nudity",
        #"\bxxx\b"#, "adult film", "prostitute", "stripper", #"\bescort\b"#,
        "seduction", #"\baffair\b"#, "threesome", #"\borgy\b"#, "kinky",
        "fetish", #"\bbdsm\b"#, "dominatrix",
    ]
    private static let matcher = try? NSRegularExpression(pattern: adultKeywords.joined(separator: "|"),
                                                           options: .caseInsensitive)

    func visible(_ titles: [SeerrTitle]) -> [SeerrTitle] {
        titles.filter { title in
            title.isVisibleInSeerrDiscovery && permits(name: title.name, overview: title.overview,
                                                       adult: title.adult, status: title.mediaInfo?.status)
        }
    }

    static func isAdult(_ title: SeerrTitle) -> Bool {
        isAdult(name: title.name, overview: title.overview, adult: title.adult)
    }

    func permits(name: String, overview: String?, adult: Bool, status: Int?) -> Bool {
        status != 6 && (!hidesAdultContent || !Self.isAdult(name: name, overview: overview, adult: adult))
    }

    private static func isAdult(name: String, overview: String?, adult: Bool) -> Bool {
        if adult { return true }
        let text = name + " " + (overview ?? "")
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return matcher?.firstMatch(in: text, range: range) != nil
    }
}
