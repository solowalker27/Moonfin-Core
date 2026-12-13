import Foundation

enum SiloClientError: LocalizedError {
    case invalidResponse, notSilo, unsupportedAPI(Int), signedOut, http(Int)
    case profileRequired, pinRequired, invalidPIN, pinLocked, searchUnavailable
    case playbackUnavailable, incompatibleStream, invalidItem, invalidRating, invalidCatalogCursor
    case deviceSignInUnavailable, deviceSignInEnded, deviceSignInDenied, invalidDeviceCode
    case qualityChangeUnavailable, homeDismissalUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "Moonfin couldn’t read the Silo response."
        case .notSilo: "This address didn't respond as a Silo server."
        case .unsupportedAPI(let major): "This Silo server uses API version \(major). Moonfin supports version 2."
        case .signedOut: "Your Silo session expired. Sign in again."
        case .http(401): "Silo rejected the credentials. Check your username and password."
        case .http(403): "This Silo account doesn’t have permission for that action."
        case .http(422): "Silo couldn’t accept the values entered. Check the form and try again."
        case .http(let status): "Silo returned HTTP \(status)."
        case .profileRequired: "Choose a Silo profile first."
        case .pinRequired: "Enter the PIN for this Silo profile."
        case .invalidPIN: "That PIN didn’t match."
        case .pinLocked: "Silo temporarily locked this profile after too many attempts."
        case .searchUnavailable: "Search is unavailable for this Silo profile."
        case .playbackUnavailable: "Silo couldn’t prepare this title for playback."
        case .incompatibleStream: "Silo couldn’t provide a stream this player can open."
        case .invalidItem: "This Silo item does not support that action."
        case .invalidRating: "Choose a rating from one to five stars."
        case .invalidCatalogCursor: "The Silo catalog position expired. Reload this library to continue."
        case .deviceSignInUnavailable: "This server has disabled sign-in with a code."
        case .deviceSignInEnded: "This sign-in code has expired or was already used."
        case .deviceSignInDenied: "The other device declined this sign-in."
        case .invalidDeviceCode: "Enter the eight-digit Silo sign-in code."
        case .qualityChangeUnavailable: "This Silo playback session can’t change video quality."
        case .homeDismissalUnavailable: "Silo doesn’t have a matching Home entry to hide."
        }
    }
}

actor SiloClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String
        let expiresIn: TimeInterval
        let user: SiloAccount?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
            case user
        }
    }

    private struct ProfileScope: Equatable, Sendable {
        let id: String
        let proof: String?
        let expires: Date?
    }

    enum Scope {
        case anonymous, account, profile
    }

    let baseURL: URL
    private struct SeriesTrackPreferenceScope: Hashable {
        let profileID: String
        let seriesID: String
    }

    private struct RequestKey: Hashable {
        let titleID: SiloRequestTitle.ID
        let selection: SiloRequestSelection
    }

    private enum RequestAttempt {
        case submitting
        case received(ProfileIdentity, SiloRequestReceipt)
        case uncertain(any Error)
    }

    private enum CancellationAttempt {
        case checking
        case settled
        case uncertain(any Error)
    }

    private struct WatchlistChangeKey: Hashable {
        let profileID: String
        let titleID: SiloRequestTitle.ID
    }

    private enum WatchlistChangeAttempt {
        case inProgress
        case uncertain(included: Bool, error: any Error)
    }

    private var pendingSeriesSubtitleWrites: [SeriesTrackPreferenceScope: (id: UUID, work: Task<Void, Never>)] = [:]
    private var pendingSeriesAudioWrites: [SeriesTrackPreferenceScope: (id: UUID, work: Task<Void, Never>)] = [:]
    private let deviceID: String
    private let transport: Transport
    private var tokens: SiloCredentials?
    private var persistence: (SiloSavedAccount, SiloCredentialStore)?
    private var loginGeneration = UUID()
    private var profile: ProfileScope?
    private var profileSelection = UUID()
    private var playbackAutomation: (profile: ProfileIdentity, scope: String)?
    private var refreshTask: Task<SiloCredentials, Error>?
    private var searchCapabilities: (SearchCapabilities, Date)?
    private var requests: [RequestKey: RequestAttempt] = [:]
    private var requestCancellations: [String: CancellationAttempt] = [:]
    private var watchlistChanges: [WatchlistChangeKey: WatchlistChangeAttempt] = [:]
    private var deviceChallenge: SiloDeviceChallenge?
    private var pollingChallengeID: UUID?

    init(baseURL: URL, deviceID: String, transport: @escaping Transport = { request in
        let (data, response) = try await MediaServer.response(for: request)
        return (data, response.statusCode)
    }) {
        self.baseURL = baseURL
        self.deviceID = String(decoding: deviceID.utf8.filter {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 58, 95].contains($0)
        }.prefix(128), as: UTF8.self)
        self.transport = transport
    }

    func checkServer() async throws {
        struct SystemInfo: Decodable {
            let major: Int
            let version: String
            enum CodingKeys: String, CodingKey {
                case major = "api_major"
                case version = "server_version"
            }
        }
        let result: SystemInfo
        do {
            result = try await decoded(["system", "info"], scope: .anonymous)
        } catch SiloClientError.http(404), SiloClientError.invalidResponse {
            throw SiloClientError.notSilo
        }
        guard result.major == 2 else { throw SiloClientError.unsupportedAPI(result.major) }
    }

    func signIn(username: String, password: String) async throws -> SiloAccount {
        resetSession()
        let generation = loginGeneration
        let response: TokenResponse = try await decoded(["auth", "login"], method: "POST",
            body: JSONEncoder().encode(["username": username, "password": password]), scope: .anonymous)
        guard generation == loginGeneration else { throw CancellationError() }
        guard let account = response.user else { throw SiloClientError.invalidResponse }
        tokens = try Self.credentials(response)
        return account
    }

    func beginDeviceSignIn() async throws -> SiloDeviceChallenge {
        struct Capability: Decodable {
            let state: String
            let allowed: Bool?
            let cancel: Bool?
        }
        struct Start: Decodable {
            let code: String
            let userCode: String
            let verification: String?
            let verificationComplete: String?
            let expiresAt: String?
            let expiresIn: TimeInterval?
            let interval: TimeInterval?

            enum CodingKeys: String, CodingKey {
                case code = "device_code"
                case userCode = "user_code"
                case verification = "verification_uri"
                case verificationComplete = "verification_uri_complete"
                case expiresAt = "expires_at"
                case expiresIn = "expires_in"
                case interval
            }
        }
        resetSession()
        let generation = loginGeneration
        let capability: Capability
        do {
            capability = try await decoded(["auth", "device", "capability"], scope: .anonymous)
        } catch SiloClientError.http(404) {
            throw SiloClientError.deviceSignInUnavailable
        }
        guard capability.state == "available", capability.allowed != false else {
            throw SiloClientError.deviceSignInUnavailable
        }
        guard generation == loginGeneration else { throw CancellationError() }
        let payload = try JSONEncoder().encode(["device_name": Self.deviceName, "device_platform": Self.platform])
        let start: Start = try await decoded(["auth", "device", "start"], method: "POST", body: payload, scope: .anonymous)
        guard generation == loginGeneration else { throw CancellationError() }
        guard !start.code.isEmpty, let digits = SiloDeviceChallenge.digits(start.userCode) else {
            throw SiloClientError.invalidResponse
        }
        let result = SiloDeviceChallenge(
            id: UUID(), secret: start.code, displayCode: String(digits.prefix(4)) + "-" + String(digits.suffix(4)),
            verificationURL: artworkURL(start.verificationComplete) ?? artworkURL(start.verification),
            expiresAt: Self.parseDate(start.expiresAt) ?? Date().addingTimeInterval(max(0, start.expiresIn ?? 900)),
            interval: SiloDeviceChallenge.pollInterval(start.interval), supportsCancel: capability.cancel == true)
        deviceChallenge = result
        return result
    }

    func pollDeviceSignIn(_ challenge: SiloDeviceChallenge) async throws -> SiloDeviceCodePoll {
        struct Poll: Decodable {
            let status: String
            let interval: TimeInterval?
            let opened: Bool?
            let expiresAt: String?
            let tokens: TokenResponse?

            enum CodingKeys: String, CodingKey {
                case status, opened, tokens
                case interval = "poll_after"
                case expiresAt = "expires_at"
            }
        }
        guard var current = deviceChallenge, current.id == challenge.id else {
            throw SiloClientError.deviceSignInEnded
        }
        guard Date() < current.expiresAt else {
            deviceChallenge = nil
            throw SiloClientError.deviceSignInEnded
        }
        guard pollingChallengeID == nil else { throw CancellationError() }
        pollingChallengeID = current.id
        defer { if pollingChallengeID == challenge.id { pollingChallengeID = nil } }
        let payload = try JSONEncoder().encode(["device_code": current.secret])
        let poll: Poll
        do {
            poll = try await decoded(["auth", "device", "poll"], method: "POST", body: payload, scope: .anonymous)
        } catch SiloClientError.http(404), SiloClientError.http(410) {
            if deviceChallenge?.id == challenge.id { deviceChallenge = nil }
            throw SiloClientError.deviceSignInEnded
        }
        guard deviceChallenge?.id == challenge.id else { throw CancellationError() }
        switch poll.status {
        case "pending":
            current.interval = SiloDeviceChallenge.pollInterval(poll.interval ?? current.interval)
            current.expiresAt = Self.parseDate(poll.expiresAt) ?? current.expiresAt
            deviceChallenge = current
            return .pending(current, opened: poll.opened == true)
        case "approved":
            deviceChallenge = nil
            guard let response = poll.tokens, let account = response.user else { throw SiloClientError.invalidResponse }
            tokens = try Self.credentials(response)
            return .approved(account)
        case "denied":
            deviceChallenge = nil
            throw SiloClientError.deviceSignInDenied
        default:
            deviceChallenge = nil
            throw SiloClientError.deviceSignInEnded
        }
    }

    func cancelDeviceSignIn(_ challenge: SiloDeviceChallenge) async throws {
        guard deviceChallenge?.id == challenge.id else { return }
        deviceChallenge = nil
        guard challenge.supportsCancel else { return }
        let payload = try JSONEncoder().encode(["device_code": challenge.secret])
        do {
            try await send(["auth", "device", "cancel"], method: "POST", body: payload, scope: .anonymous)
        } catch SiloClientError.http(404), SiloClientError.http(409), SiloClientError.http(410) {
            // The other device can finish or cancel at the same time.
        }
    }

    func approveDeviceSignIn(_ rawCode: String) async throws -> Bool {
        struct Approval: Decodable { let status: String }
        guard let code = SiloDeviceChallenge.digits(rawCode) else { throw SiloClientError.invalidDeviceCode }
        let payload = try JSONEncoder().encode(["code": code])
        do {
            let approval: Approval = try await decoded(["auth", "device", "approve"], method: "POST", body: payload, scope: .account)
            return approval.status == "approved"
        } catch SiloClientError.http(404), SiloClientError.http(409), SiloClientError.http(410) {
            return false
        }
    }

    func saveAccount(_ account: SiloAccount, to store: SiloCredentialStore) throws -> SiloSavedAccount {
        guard let tokens, !account.passwordChangeRequired else { throw SiloClientError.signedOut }
        let saved = SiloSavedAccount(baseURL: baseURL, accountID: account.id, username: account.username)
        try store.save(saved, credentials: tokens)
        persistence = (saved, store)
        return saved
    }

    func restoreAccount(_ saved: SiloSavedAccount, from store: SiloCredentialStore) throws -> SiloAccount {
        guard saved.baseURL == baseURL, let restored = try store.load(saved) else {
            throw SiloClientError.signedOut
        }
        resetSession()
        tokens = restored
        persistence = (saved, store)
        return SiloAccount(id: saved.accountID, username: saved.username, passwordChangeRequired: false)
    }

    func changePassword(current: String, new: String) async throws {
        _ = try await send(["account", "password"], method: "POST",
            body: JSONEncoder().encode(["current_password": current, "new_password": new]), scope: .account)
        if let tokens {
            _ = try await refreshed(after: tokens, generation: loginGeneration, force: true)
        }
    }

    func signOut() async throws {
        let generation = loginGeneration
        let saved = persistence
        defer { if generation == loginGeneration { resetSession() } }
        if let (account, store) = saved { try store.remove(account) }
        persistence = nil
        guard tokens != nil else { return }
        _ = try await send(["auth", "logout"], method: "POST", scope: .account)
    }

    func profiles() async throws -> [SiloProfile] {
        let result: SiloItems<SiloProfile> = try await decoded(["profiles"], scope: .account)
        return result.items
    }

    func selectProfile(_ choice: SiloProfile, pin: String? = nil) async throws {
        struct Verification: Decodable {
            let valid: Bool
            let token: String?
            let expiresAt: String?
            enum CodingKeys: String, CodingKey {
                case valid
                case token = "profile_token"
                case expiresAt = "expires_at"
            }
        }
        let generation = loginGeneration
        let selection = UUID()
        profileSelection = selection
        profile = nil
        searchCapabilities = nil
        guard tokens != nil else { throw SiloClientError.signedOut }
        guard choice.hasPIN else {
            profile = ProfileScope(id: choice.id, proof: nil, expires: nil)
            return
        }
        guard let pin, !pin.isEmpty else { throw SiloClientError.pinRequired }
        let response: Verification
        do {
            response = try await decoded(["profiles", choice.id, "verify-pin"], method: "POST",
                body: JSONEncoder().encode(["pin": pin]), scope: .account)
        } catch SiloClientError.http(429) {
            throw SiloClientError.pinLocked
        }
        guard generation == loginGeneration, selection == profileSelection else { throw CancellationError() }
        guard response.valid, let proof = response.token, !proof.isEmpty else { throw SiloClientError.invalidPIN }
        profile = ProfileScope(id: choice.id, proof: proof, expires: Self.parseDate(response.expiresAt))
    }

    func clearProfile() {
        profileSelection = UUID()
        profile = nil
        playbackAutomation = nil
        searchCapabilities = nil
    }

    func libraries(includeHidden: Bool = false, forProfile expected: ProfileIdentity? = nil) async throws -> [SiloLibrary] {
        let query = includeHidden ? [URLQueryItem(name: "include_hidden", value: "true")] : []
        let result: SiloItems<SiloLibrary> = try await decoded(["user", "libraries"], query: query, forProfile: expected)
        return result.items.enumerated()
            .filter { $0.element.catalogType != nil }
            .sorted {
                let lhs = $0.element.sortOrder ?? Int.max
                let rhs = $1.element.sortOrder ?? Int.max
                return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
            }
            .map(\.element)
    }

    static let catalogPageSize = 100

    func libraryFacets(library: SiloLibrary, forProfile profile: ProfileIdentity) async throws -> SiloLibraryFacets {
        guard let type = library.catalogType else { throw SiloClientError.invalidItem }
        let query = [URLQueryItem(name: "library_id", value: library.id), URLQueryItem(name: "type", value: type)]
        return try await decoded(["catalog", "filters"], query: query, forProfile: profile)
    }

    func libraryLetters(library: SiloLibrary, browseOptions: SiloLibraryBrowseOptions = .init(),
                        forProfile profile: ProfileIdentity) async throws -> SiloLibraryLetterIndex {
        guard browseOptions.sort == .title, let type = library.catalogType else { throw SiloClientError.invalidItem }
        let body = try browseOptions.letterIndexBody(libraryID: library.id, type: type)
        return try await decoded(["catalog", "letters"], method: "POST", body: body, forProfile: profile)
    }

    func catalog(library: SiloLibrary? = nil, search: String? = nil, cursor: String? = nil, seek: Int? = nil,
                 browseOptions: SiloLibraryBrowseOptions = .init(), forProfile profile: ProfileIdentity? = nil) async throws -> SiloCatalogPage {
        if let seek {
            guard seek >= 0, cursor?.isEmpty == false, library != nil, search == nil, profile != nil else {
                throw SiloClientError.invalidItem
            }
        }
        var query = [URLQueryItem(name: "image_size", value: "medium"),
                     URLQueryItem(name: "limit", value: String(Self.catalogPageSize))]
        if let library {
            guard let type = library.catalogType else { return SiloCatalogPage(items: []) }
            query += [URLQueryItem(name: "library_id", value: library.id),
                      URLQueryItem(name: "type", value: type),
                      URLQueryItem(name: "sort", value: browseOptions.catalogSort)]
            if let groups = try browseOptions.catalogGroups() { query.append(URLQueryItem(name: "groups", value: groups)) }
        }
        if let search {
            let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { return SiloCatalogPage(items: []) }
            let capabilities = try await catalogSearchCapabilities(forProfile: profile)
            guard capabilities.allowed != false else { throw SiloClientError.searchUnavailable }
            query += [URLQueryItem(name: "q", value: term),
                      URLQueryItem(name: "type", value: capabilities.includesEpisodes == true ? "video_with_episodes" : "video")]
        }
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        // A Silo window cursor is signed over the original query, including its fixed limit.
        if let seek { query.append(URLQueryItem(name: "seek", value: String(seek))) }
        return try await decoded(["catalog"], query: query, forProfile: profile)
    }

    func searchPeople(_ search: String, limit: Int? = nil, forProfile profile: ProfileIdentity) async throws -> [SiloPerson] {
        let capabilities = try await catalogSearchCapabilities(forProfile: profile)
        guard capabilities.allowsPeopleSearch else { throw SiloClientError.searchUnavailable }
        var query: [URLQueryItem] = []
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty { query.append(URLQueryItem(name: "q", value: term)) }
        if let limit, limit > 0 { query.append(URLQueryItem(name: "limit", value: String(min(limit, 100)))) }
        if capabilities.peopleMediaScope == true {
            query.append(URLQueryItem(name: "media_scope", value: capabilities.includesEpisodes == true ? "video_with_episodes" : "video"))
        }
        do {
            let results: SiloPeopleSearchResults = try await decoded(["catalog", "people"], query: query, forProfile: profile)
            return results.people
        } catch SiloClientError.http(403), SiloClientError.http(404) {
            throw SiloClientError.searchUnavailable
        }
    }

    func detail(_ item: SiloTitle, forProfile profile: ProfileIdentity? = nil) async throws -> SiloTitle {
        try await detail(id: item.id, forProfile: profile)
    }

    func detail(id: String, fresh: Bool = false, forProfile profile: ProfileIdentity? = nil) async throws -> SiloTitle {
        try await decoded(["catalog", "items", id], query: [URLQueryItem(name: "image_size", value: "large")],
                          fresh: fresh, forProfile: profile)
    }

    func children(of item: SiloTitle, forProfile profile: ProfileIdentity? = nil) async throws -> [SiloTitle] {
        switch item.kind {
        case .series:
            return try await seriesSeasons(id: item.id, forProfile: profile)
        case .season:
            return try await seasonEpisodes(id: item.id, forProfile: profile)
        default: return []
        }
    }

    func seriesSeasons(id: String, fresh: Bool = false, forProfile profile: ProfileIdentity?) async throws -> [SiloTitle] {
        let result: SiloItems<SiloTitle> = try await decoded(["catalog", "series", id, "seasons"],
            query: [URLQueryItem(name: "image_size", value: "medium"), URLQueryItem(name: "include_artwork", value: "true")],
            fresh: fresh, forProfile: profile)
        return result.items
    }

    func seasonEpisodes(id: String, fresh: Bool = false, forProfile profile: ProfileIdentity?) async throws -> [SiloTitle] {
        let result: SiloItems<SiloTitle> = try await decoded(["catalog", "items", id, "episodes"],
            query: [URLQueryItem(name: "image_size", value: "medium")], fresh: fresh, forProfile: profile)
        return result.items
    }

    nonisolated func artworkURL(_ value: String?) -> URL? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              let parsed = URLComponents(string: value), parsed.user == nil, parsed.password == nil else { return nil }
        if let scheme = parsed.scheme {
            guard ["https", "http"].contains(scheme.lowercased()), parsed.host?.isEmpty == false else { return nil }
            return parsed.url
        }
        if value.hasPrefix("//") {
            return URL(string: (baseURL.scheme ?? "https") + ":" + value)
        }
        let base = baseURL.absoluteString
        let relative = value.hasPrefix("/") ? String(value.dropFirst()) : value
        return URL(string: (base.hasSuffix("/") ? base : base + "/") + relative)
    }

    struct ProfileIdentity: Equatable, Sendable {
        let id: String
        let selection: UUID
    }

    var activeProfile: ProfileIdentity? {
        profile.map { ProfileIdentity(id: $0.id, selection: profileSelection) }
    }

    func requireItemAdministration(forProfile expected: ProfileIdentity) async throws {
        struct AdministratorAccount: Decodable {
            let id: String
            let role: String
            let passwordChangeRequired: Bool

            enum CodingKeys: String, CodingKey {
                case id, role
                case passwordChangeRequired = "password_change_required"
            }

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                id = try values.identifier(forKey: .id)
                role = try values.decode(String.self, forKey: .role)
                passwordChangeRequired = try values.decode(Bool.self, forKey: .passwordChangeRequired)
            }
        }

        let account: AdministratorAccount = try await decoded(["account", "me"], scope: .account, fresh: true, forProfile: expected)
        guard activeProfile == expected else { throw CancellationError() }
        guard account.role == "admin", !account.passwordChangeRequired,
              persistence.map({ $0.0.accountID == account.id }) ?? true else { throw SiloClientError.http(403) }
        let profiles: SiloItems<SiloProfile> = try await decoded(["profiles"], fresh: true, forProfile: expected)
        let primary = profiles.items.filter(\.isPrimary)
        guard primary.count == 1, let selected = primary.first, selected.id == expected.id, !selected.isChild,
              !selected.hasPIN || profile?.proof?.isEmpty == false else { throw SiloClientError.http(403) }
    }

    enum MetadataRefreshMode: String, Sendable {
        case quick, complete
    }

    func queueMetadataRefresh(_ title: SiloTitle, mode: MetadataRefreshMode, forProfile expected: ProfileIdentity,
                              isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws {
        guard await isCurrent(), activeProfile == expected, !Task.isCancelled else { throw CancellationError() }
        guard [.movie, .series, .episode].contains(title.kind) else { throw SiloClientError.invalidItem }
        try await requireItemAdministration(forProfile: expected)
        let canonical = try await detail(id: title.id, fresh: true, forProfile: expected)
        guard canonical.id.utf8.elementsEqual(title.id.utf8), canonical.kind == title.kind else {
            throw SiloClientError.invalidItem
        }
        guard await isCurrent(), activeProfile == expected, !Task.isCancelled else { throw CancellationError() }

        let body = try JSONEncoder().encode(["mode": mode.rawValue])
        let response = try await send(["admin", "items", title.id, "refresh-metadata"], method: "POST", body: body,
                                      retryUnauthorized: false, expectingStatus: 202, forProfile: expected)
        struct QueuedJob: Decodable { let id: String }
        guard let job = try? JSONDecoder().decode(QueuedJob.self, from: response),
              !job.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SiloClientError.invalidResponse
        }
    }

    func publicArtworkPreviewURL(_ raw: String, forProfile expected: ProfileIdentity) -> URL? {
        guard activeProfile == expected, let tokens, (1...8_192).contains(raw.utf8.count),
              raw == raw.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw, encodingInvalidCharacters: false),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil, url.fragment == nil else { return nil }
        // A provider URL can contain its own signature. Exclude any URL carrying an active Silo credential.
        let decoded = raw.removingPercentEncoding ?? raw
        let credentials = [tokens.access, tokens.refresh, profile?.proof].compactMap { $0 }.filter { !$0.isEmpty }
        guard credentials.allSatisfy({ !raw.contains($0) && !decoded.contains($0) }) else { return nil }
        return url
    }

    func bindPlaybackAutomationScope(_ scope: String, toProfileID id: String) throws {
        guard let profile = activeProfile, profile.id == id else { throw CancellationError() }
        playbackAutomation = (profile, scope)
    }

    func playbackAutomationScope(for profile: ProfileIdentity) -> String? {
        guard activeProfile == profile, playbackAutomation?.profile == profile else { return nil }
        return playbackAutomation?.scope
    }

    func streamURL(_ value: String, forProfile profile: ProfileIdentity) throws -> URL {
        guard activeProfile == profile, let tokens else { throw CancellationError() }
        let prefixes = ["/stream/", "/playback/transcode/"]
        var path = value.hasPrefix("/api/v1/") ? String(value.dropFirst(7)) : value
        if prefixes.contains(where: path.hasPrefix) { path = "/api/v2" + path }
        guard let url = artworkURL(path), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.fragment == nil else { throw SiloClientError.incompatibleStream }
        let port: (URL) -> Int = { $0.port ?? ($0.scheme?.lowercased() == "https" ? 443 : 80) }
        guard url.scheme?.lowercased() == baseURL.scheme?.lowercased(),
              url.host?.lowercased() == baseURL.host?.lowercased(), port(url) == port(baseURL) else {
            return url
        }
        let basePath = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let route = (basePath.isEmpty ? "" : "/" + basePath) + "/api/v2/"
        let segments = parts.path.split(separator: "/")
        guard !segments.contains("."), !segments.contains(".."),
              ["stream/", "playback/transcode/"].contains(where: { parts.path.hasPrefix(route + $0) }) else {
            throw SiloClientError.incompatibleStream
        }
        if parts.queryItems?.contains(where: { $0.name == "token" }) != true {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            guard let token = tokens.access.addingPercentEncoding(withAllowedCharacters: allowed) else {
                throw SiloClientError.invalidResponse
            }
            let query = parts.percentEncodedQuery
            parts.percentEncodedQuery = (query?.isEmpty == false ? (query ?? "") + "&" : "") + "token=" + token
        }
        guard let stream = parts.url else { throw SiloClientError.incompatibleStream }
        return stream
    }

    func decoded<Value: Decodable>(_ path: [String], query: [URLQueryItem] = [], method: String = "GET",
                                   body: Data? = nil, scope: Scope = .profile, fresh: Bool = false,
                                   forProfile expectedProfile: ProfileIdentity? = nil) async throws -> Value {
        let data = try await send(path, query: query, method: method, body: body, scope: scope, fresh: fresh,
                                  forProfile: expectedProfile)
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            throw SiloClientError.invalidResponse
        }
    }

    @discardableResult
    func send(_ path: [String], query: [URLQueryItem] = [], method: String = "GET",
              body: Data? = nil, scope: Scope = .profile, retryUnauthorized: Bool = true,
              timeout: TimeInterval? = nil, fresh: Bool = false, expectingStatus: Int? = nil,
              forProfile expectedProfile: ProfileIdentity? = nil) async throws -> Data {
        try await send(scope: scope, retryUnauthorized: retryUnauthorized, expectingStatus: expectingStatus,
                       forProfile: expectedProfile) { access, profile in
            var request = try request(path, query: query, method: method, body: body, access: access, profile: profile)
            if let timeout { request.timeoutInterval = timeout }
            if fresh {
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            }
            return request
        }
    }

    struct RoomPlaybackAuthority: Sendable {
        let open: @Sendable () async throws -> Data
        let release: @Sendable (String, Data) async throws -> Void
    }

    /// Holds only the request authority needed to open and later release this exact old-profile lease.
    func roomPlaybackAuthority(body: Data, forProfile expected: ProfileIdentity) async throws -> RoomPlaybackAuthority {
        guard activeProfile == expected, let selected = profile, let tokens else { throw CancellationError() }
        let generation = loginGeneration
        if let expires = selected.expires, expires <= Date() { throw SiloClientError.pinRequired }
        let credentials = try await refreshed(after: tokens, generation: generation, force: false)
        guard generation == loginGeneration, activeProfile == expected, !Task.isCancelled else { throw CancellationError() }
        let open = try request(["playback", "start"], query: [], method: "POST", body: body,
                               access: credentials.access, profile: selected)
        let transport = self.transport
        return RoomPlaybackAuthority(open: {
            // Let a dispatched start return its receipt even after the presenting task is cancelled.
            let dispatched = Task { try await transport(open) }
            let (data, status) = try await dispatched.value
            guard (200..<300).contains(status) else { throw SiloClientError.http(status) }
            return data
        }, release: { [self] id, body in
            let stop = try await request(["playback", id], query: [], method: "DELETE", body: body,
                                         access: credentials.access, profile: selected)
            let (_, status) = try await transport(stop)
            guard (200..<300).contains(status) else { throw SiloClientError.http(status) }
        })
    }

    enum WatchTogetherRoomOperation: Sendable {
        case room
        case socketTicket
        case suggestions(cursor: String?)
        case createSuggestion(Data)
        case suggestionVote(id: UUID, voted: Bool)
        case deleteSuggestion(id: UUID)
        case memberState(Data)
    }

    func watchTogetherRoomRequest(_ room: UUID, proof: String, operation: WatchTogetherRoomOperation,
                                  forProfile expected: ProfileIdentity) async throws -> Data {
        guard (1...8_192).contains(proof.utf8.count), proof.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw SiloClientError.invalidResponse
        }
        let root = ["watch-together", "rooms", room.uuidString.lowercased()]
        let path: [String]
        let method: String
        let query: [URLQueryItem]
        let body: Data?
        let status: Int
        switch operation {
        case .room:
            (path, method, query, body, status) = (root, "GET", [], nil, 200)
        case .socketTicket:
            (path, method, query, body, status) = (root + ["ws-ticket"], "POST", [], nil, 200)
        case .suggestions(let cursor):
            var parameters = [URLQueryItem(name: "limit", value: "100")]
            if let cursor { parameters.append(URLQueryItem(name: "cursor", value: cursor)) }
            (path, method, query, body, status) = (root + ["suggestions"], "GET", parameters, nil, 200)
        case .createSuggestion(let draft):
            (path, method, query, body, status) = (root + ["suggestions"], "POST", [], draft, 201)
        case .suggestionVote(let id, let voted):
            (path, method, query, body, status) = (root + ["suggestions", id.uuidString.lowercased(), "vote"],
                                                   voted ? "POST" : "DELETE", [], nil, 204)
        case .deleteSuggestion(let id):
            (path, method, query, body, status) = (root + ["suggestions", id.uuidString.lowercased()], "DELETE", [], nil, 204)
        case .memberState(let selection):
            (path, method, query, body, status) = (root + ["member-state"], "POST", [], selection, 200)
        }
        return try await send(scope: .profile, retryUnauthorized: method == "GET", expectingStatus: status,
                              forProfile: expected) { access, profile in
            var request = try request(path, query: query, method: method, body: body, access: access, profile: profile)
            request.setValue(proof, forHTTPHeaderField: "X-Room-Token")
            switch operation {
            case .room, .socketTicket, .memberState: request.timeoutInterval = 5
            default: break
            }
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            return request
        }
    }

    func searchWatchTogetherMovies(_ search: String, forProfile expected: ProfileIdentity) async throws -> [SiloTitle] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let capabilities = try await catalogSearchCapabilities(forProfile: expected)
        guard capabilities.allowed != false else { throw SiloClientError.searchUnavailable }
        let page: SiloCatalogPage = try await decoded(["catalog"], query: [
            URLQueryItem(name: "q", value: query), URLQueryItem(name: "type", value: "movie"),
            URLQueryItem(name: "limit", value: "20"), URLQueryItem(name: "image_size", value: "medium"),
        ], forProfile: expected)
        return page.items.filter { $0.kind == .movie }
    }

    func persistSeriesAudioPreference(_ preference: SiloSeriesAudioPreference, seriesID: String,
                                      forProfile profile: ProfileIdentity,
                                      validate: @escaping @Sendable () async -> Bool) async {
        guard activeProfile == profile, !Task.isCancelled, let body = try? JSONEncoder().encode(preference) else { return }
        let scope = SeriesTrackPreferenceScope(profileID: profile.id, seriesID: seriesID)
        let previous = pendingSeriesAudioWrites[scope]?.work
        let id = UUID()

        let work = Task {
            await previous?.value
            guard !Task.isCancelled, await validate(), activeProfile == profile else { return }
            let path = ["audio-prefs", seriesID]
            guard await shouldWriteSeriesAudioPreference(preference, at: path, seriesID: seriesID, forProfile: profile),
                  !Task.isCancelled, await validate(), activeProfile == profile else { return }
            _ = try? await send(path, method: "PUT", body: body, retryUnauthorized: false, timeout: 5, forProfile: profile)
        }
        pendingSeriesAudioWrites[scope] = (id, work)
        await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if pendingSeriesAudioWrites[scope]?.id == id {
            pendingSeriesAudioWrites.removeValue(forKey: scope)
        }
    }

    private func shouldWriteSeriesAudioPreference(_ preference: SiloSeriesAudioPreference, at path: [String],
                                                  seriesID: String, forProfile profile: ProfileIdentity) async -> Bool {
        struct Row: Decodable {
            let profileID: String
            let seriesID: String
            let preference: SiloSeriesAudioPreference?

            private enum CodingKeys: String, CodingKey { case profileID = "profile_id", seriesID = "series_id" }

            init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                profileID = try fields.identifier(forKey: .profileID)
                seriesID = try fields.decode(String.self, forKey: .seriesID)
                preference = try? SiloSeriesAudioPreference(from: decoder)
            }
        }

        do {
            let data = try await send(path, timeout: 5, fresh: true, forProfile: profile)
            let row = try JSONDecoder().decode(Row.self, from: data)
            return row.profileID == profile.id && row.seriesID == seriesID && row.preference != preference
        } catch SiloClientError.http(404) {
            return true
        } catch {
            return false
        }
    }

    func persistSeriesSubtitlePreference(_ preference: SiloSeriesSubtitlePreference, seriesID: String,
                                         forProfile profile: ProfileIdentity,
                                         validate: @escaping @Sendable () async -> Bool) async {
        guard activeProfile == profile, !Task.isCancelled,
              let row = try? JSONEncoder().encode(preference) else { return }
        let scope = SeriesTrackPreferenceScope(profileID: profile.id, seriesID: seriesID)
        let previous = pendingSeriesSubtitleWrites[scope]?.work
        let id = UUID()
        // Keep a series' subtitle row and settings ordered even when the player switches episodes.
        let work = Task {
            await previous?.value
            guard await validate(), activeProfile == profile else { return }
            async let subtitle = try? send(["subtitle-prefs", seriesID], method: "PUT", body: row,
                                           timeout: 5, forProfile: profile)
            async let language: Void = putSeriesSubtitleSetting("playback.subtitle_language",
                value: preference.language.isEmpty ? nil : preference.language, seriesID: seriesID, forProfile: profile)
            async let mode: Void = putSeriesSubtitleSetting("playback.subtitle_mode", value: preference.mode,
                                                            seriesID: seriesID, forProfile: profile)
            _ = await (subtitle, language, mode)
        }
        pendingSeriesSubtitleWrites[scope] = (id, work)
        await work.value
        if pendingSeriesSubtitleWrites[scope]?.id == id {
            pendingSeriesSubtitleWrites.removeValue(forKey: scope)
        }
    }

    private func putSeriesSubtitleSetting(_ key: String, value: String?, seriesID: String, forProfile profile: ProfileIdentity) async {
        let fields: [String: Any] = ["value": value.map { $0 as Any } ?? NSNull()]
        guard let body = try? JSONSerialization.data(withJSONObject: fields) else { return }
        _ = try? await send(["settings", "values", key],
                           query: [URLQueryItem(name: "scope", value: "profile_series"), URLQueryItem(name: "series_id", value: seriesID)],
                           method: "PUT", body: body, timeout: 5, forProfile: profile)
    }

    func subtitleData(_ track: SiloSubtitleTrack, forProfile profile: ProfileIdentity,
                      timeout: TimeInterval? = nil) async throws -> Data {
        try await send(scope: .profile, forProfile: profile) { access, selected in
            var request = request(url: track.url, method: "GET", body: nil, access: access, profile: selected)
            if let timeout { request.timeoutInterval = timeout }
            request.setValue("text/vtt, text/plain, application/x-subrip, */*", forHTTPHeaderField: "Accept")
            return request
        }
    }

    private func send(scope: Scope, retryUnauthorized: Bool = true, expectingStatus: Int? = nil,
                      forProfile expectedProfile: ProfileIdentity?,
                      makeRequest: (String?, ProfileScope?) throws -> URLRequest) async throws -> Data {
        if let expectedProfile, activeProfile != expectedProfile { throw CancellationError() }
        let generation = loginGeneration
        let selection = profileSelection
        let selected = scope == .profile ? profile : nil
        if scope == .profile {
            guard let selected else { throw SiloClientError.profileRequired }
            if let expiry = selected.expires, expiry <= Date() { throw SiloClientError.pinRequired }
        }
        let auth: SiloCredentials?
        if scope == .anonymous {
            auth = nil
        } else {
            guard let tokens else { throw SiloClientError.signedOut }
            auth = try await refreshed(after: tokens, generation: generation, force: false)
        }
        func checkContext() throws {
            try Task.checkCancellation()
            guard generation == loginGeneration, scope != .profile || selection == profileSelection else {
                throw CancellationError()
            }
        }
        try checkContext()
        var needsRefresh = retryUnauthorized
        var token = auth?.access
        while true {
            let request = try makeRequest(token, selected)
            let (data, status) = try await transport(request)
            try checkContext()
            if status == 401, needsRefresh, let current = auth {
                needsRefresh = false
                token = try await refreshed(after: current, generation: generation, force: true).access
                try checkContext()
                continue
            }
            guard (200..<300).contains(status) else {
                if status == 403, scope == .profile {
                    struct Problem: Decodable { let code: String?; let type: String? }
                    let problem = try? JSONDecoder().decode(Problem.self, from: data)
                    if problem?.code == "profile_verification_required" ||
                        problem?.type?.hasSuffix("/profile_verification_required") == true {
                        clearProfile()
                        throw SiloClientError.pinRequired
                    }
                }
                if (status == 400 || status == 422), request.url?.path.hasSuffix("/api/v2/catalog") == true,
                   Self.isCatalogCursorProblem(data) {
                    throw SiloClientError.invalidCatalogCursor
                }
                throw SiloClientError.http(status)
            }
            if let expectingStatus, status != expectingStatus { throw SiloClientError.invalidResponse }
            return data
        }
    }

    private static func isCatalogCursorProblem(_ data: Data) -> Bool {
        struct Problem: Decodable {
            struct Field: Decodable { let location: String? }
            let code: String?
            let errors: [Field]?
        }
        guard let problem = try? JSONDecoder().decode(Problem.self, from: data) else { return false }
        if problem.code?.lowercased().contains("cursor") == true { return true }
        return problem.errors?.contains { field in
            guard let location = field.location?.lowercased() else { return false }
            return location.hasSuffix(".cursor") || location.hasSuffix(".seek")
        } == true
    }

    private func request(_ path: [String], query: [URLQueryItem], method: String, body: Data?,
                         access: String?, profile: ProfileScope?) throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw ConnectionError.invalidAddress
        }
        let characters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let segments = try (["api", "v2"] + path).map { part in
            guard !part.isEmpty, part != ".", part != "..", let encoded = part.addingPercentEncoding(withAllowedCharacters: characters) else {
                throw ConnectionError.invalidAddress
            }
            return encoded
        }
        if components.percentEncodedPath.hasSuffix("/") { components.percentEncodedPath.removeLast() }
        components.percentEncodedPath += "/" + segments.joined(separator: "/")
        if !query.isEmpty {
            components.queryItems = query
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw ConnectionError.invalidAddress }
        return request(url: url, method: method, body: body, access: access, profile: profile)
    }

    private func request(url: URL, method: String, body: Data?, access: String?, profile: ProfileScope?) -> URLRequest {
        var result = URLRequest(url: url)
        result.httpMethod = method
        result.httpBody = body
        result.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { result.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let access { result.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization") }
        if let profile {
            result.setValue(profile.id, forHTTPHeaderField: "X-Profile-Id")
            if let proof = profile.proof { result.setValue(proof, forHTTPHeaderField: "X-Profile-Token") }
        }
        if !deviceID.isEmpty { result.setValue(deviceID, forHTTPHeaderField: "X-Silo-Device-Id") }
        result.setValue(Self.deviceName, forHTTPHeaderField: "X-Silo-Device-Name")
        result.setValue(Self.platform, forHTTPHeaderField: "X-Silo-Device-Platform")
        result.setValue("Moonfin", forHTTPHeaderField: "X-Silo-Client")
        result.setValue(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1",
                        forHTTPHeaderField: "X-Silo-Client-Version")
        return result
    }

    private func resetSession() {
        loginGeneration = UUID()
        requests.removeAll()
        requestCancellations.removeAll()
        watchlistChanges.removeAll()
        tokens = nil
        persistence = nil
        deviceChallenge = nil
        pollingChallengeID = nil
        refreshTask?.cancel()
        refreshTask = nil
        clearProfile()
    }

    private func refreshed(after previous: SiloCredentials, generation: UUID, force: Bool) async throws -> SiloCredentials {
        guard generation == loginGeneration, let current = tokens else { throw SiloClientError.signedOut }
        if current != previous { return current }
        if !force, current.refreshAfter > Date() { return current }
        let task: Task<SiloCredentials, Error>
        if let refreshTask {
            task = refreshTask
        } else {
            let body = try JSONEncoder().encode(["refresh_token": current.refresh])
            let request = try request(["auth", "refresh"], query: [], method: "POST", body: body, access: nil, profile: nil)
            let transport = transport
            task = Task {
                let (data, status) = try await transport(request)
                if status == 401 { throw SiloClientError.signedOut }
                guard (200..<300).contains(status) else { throw SiloClientError.http(status) }
                return try Self.credentials(JSONDecoder().decode(TokenResponse.self, from: data))
            }
            refreshTask = task
        }

        do {
            let replacement = try await task.value
            guard generation == loginGeneration else { throw CancellationError() }
            // Only the first waiter replaces the pair and clears this refresh slot.
            if tokens == current {
                tokens = replacement
                refreshTask = nil
                if let (account, store) = persistence {
                    try store.save(account, credentials: replacement)
                }
            }
            return replacement
        } catch {
            if generation == loginGeneration, tokens == current {
                refreshTask = nil
                if case SiloClientError.signedOut = error {
                    if let (account, store) = persistence {
                        // Another window can have already refreshed the same account.
                        if let saved = try? store.load(account), saved != current {
                            tokens = saved
                            return saved
                        }
                        try? store.remove(account)
                    }
                    resetSession()
                }
            }
            throw error
        }
    }

    private static func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    #if os(tvOS)
    private static let platform = "tvos"
    private static let deviceName = "Apple TV"
    #else
    private static let platform = "ios"
    private static let deviceName = "iPhone or iPad"
    #endif

    private static func credentials(_ response: TokenResponse) throws -> SiloCredentials {
        guard !response.accessToken.isEmpty, !response.refreshToken.isEmpty else {
            throw SiloClientError.invalidResponse
        }
        let refreshAfter = Date().addingTimeInterval(max(0, response.expiresIn - max(60, response.expiresIn / 5)))
        return SiloCredentials(access: response.accessToken, refresh: response.refreshToken, refreshAfter: refreshAfter)
    }

    private struct SearchCapabilities: Decodable {
        let allowed: Bool?
        let state: String?
        let includesEpisodes: Bool?
        let peopleMediaScope: Bool?

        var allowsPeopleSearch: Bool {
            if let state { return state == "available" && allowed == true }
            return allowed != false
        }

        enum CodingKeys: String, CodingKey {
            case allowed, state
            case includesEpisodes = "video_with_episodes_scope"
            case peopleMediaScope = "people_media_scope"
        }
    }

    private func catalogSearchCapabilities(forProfile profile: ProfileIdentity?) async throws -> SearchCapabilities {
        try Task.checkCancellation()
        if let profile, activeProfile != profile { throw CancellationError() }
        if let (capabilities, expires) = searchCapabilities, expires > Date() { return capabilities }
        do {
            let capabilities: SearchCapabilities = try await decoded(["catalog", "search", "capabilities"], forProfile: profile)
            searchCapabilities = (capabilities, Date().addingTimeInterval(600))
            return capabilities
        } catch SiloClientError.http(404), SiloClientError.invalidResponse {
            return SearchCapabilities(allowed: nil, state: nil, includesEpisodes: nil, peopleMediaScope: nil)
        }
    }
}

extension SiloClient {
    func pendingRequestStatus(_ id: SiloRequestTitle.ID, forProfile profile: ProfileIdentity) -> SiloRequestSelection? {
        guard activeProfile == profile else { return nil }
        return requests.first { key, attempt in
            guard key.titleID == id, case .uncertain = attempt else { return false }
            return true
        }?.key.selection
    }

    func checkRequestStatus(_ id: SiloRequestTitle.ID, forProfile profile: ProfileIdentity) async throws -> SiloRequestReceipt? {
        guard activeProfile == profile else { throw CancellationError() }
        guard let selection = pendingRequestStatus(id, forProfile: profile) else { return nil }
        let key = RequestKey(titleID: id, selection: selection)
        let detail = try await requestTitle(id, forProfile: profile)
        guard let receipt = detail.viewerRequest(matching: selection) else { return nil }
        if case .uncertain = requests[key] { requests[key] = .received(profile, receipt) }
        return receipt
    }

    func submitMovieRequest(_ id: SiloRequestTitle.ID, forProfile profile: ProfileIdentity) async throws -> SiloRequestReceipt {
        try await submitRequest(id, selection: .movie, forProfile: profile)
    }

    func submitSeriesRequest(_ id: SiloRequestTitle.ID, seasons: Set<Int>, forProfile profile: ProfileIdentity) async throws -> SiloRequestReceipt {
        guard !seasons.isEmpty, seasons.allSatisfy({ $0 > 0 }) else { throw SiloClientError.invalidItem }
        return try await submitRequest(id, selection: .series(seasons), forProfile: profile)
    }

    private func submitRequest(_ id: SiloRequestTitle.ID, selection: SiloRequestSelection,
                               forProfile profile: ProfileIdentity) async throws -> SiloRequestReceipt {
        guard id.kind == selection.kind, id.tmdbID > 0 else { throw SiloClientError.invalidItem }
        guard activeProfile == profile else { throw CancellationError() }
        try Task.checkCancellation()
        let generation = loginGeneration
        let key = RequestKey(titleID: id, selection: selection)
        let attempts = requests.filter { $0.key.titleID == id }
        for attempt in attempts.values {
            if case .submitting = attempt { throw SiloRequestSubmissionError.inProgress }
        }
        let previous = attempts[key]
        requests[key] = .submitting
        var outcome = previous
        defer { if generation == loginGeneration { requests[key] = outcome } }

        let detail = try await requestTitle(id, forProfile: profile)
        if let receipt = detail.viewerRequest(matching: selection) {
            outcome = .received(profile, receipt)
            return receipt
        }
        switch previous {
        case .received(let owner, let receipt) where owner == profile:
            return receipt
        case .received:
            throw SiloRequestSubmissionError.unconfirmed("")
        case .uncertain(let error):
            throw error
        case .submitting, nil:
            break
        }
        try checkOtherRequests(attempts, proposed: key, detail: detail, forProfile: profile)

        let body = try detail.requestBody(for: selection)
        outcome = .uncertain(SiloRequestSubmissionError.unconfirmed(""))
        do {
            let data = try await send(["requests"], method: "POST", body: body, retryUnauthorized: false,
                                      expectingStatus: 201, forProfile: profile)
            let receipt = try JSONDecoder().decode(SiloRequestReceipt.self, from: data)
            guard receipt.titleID == id, receipt.seasons == selection.seasonNumbers else { throw SiloClientError.invalidResponse }
            outcome = .received(profile, receipt)
            return receipt
        } catch is CancellationError {
            throw CancellationError()
        } catch SiloClientError.pinRequired {
            outcome = nil
            throw SiloClientError.pinRequired
        } catch SiloClientError.http(let status) where (400..<500).contains(status) && status != 408 && status != 409 {
            outcome = nil
            throw SiloClientError.http(status)
        } catch {
            let failure: any Error
            if let serverError = error as? SiloClientError, case .http(409) = serverError {
                failure = serverError
            } else {
                failure = SiloRequestSubmissionError.unconfirmed(error.localizedDescription)
            }
            outcome = .uncertain(failure)
            if let receipt = try await reconcileRequest(key, forProfile: profile) {
                outcome = .received(profile, receipt)
                return receipt
            }
            throw failure
        }
    }

    private func checkOtherRequests(_ attempts: [RequestKey: RequestAttempt], proposed: RequestKey,
                                    detail: SiloRequestTitle, forProfile profile: ProfileIdentity) throws {
        for (key, attempt) in attempts where key != proposed {
            switch attempt {
            case .uncertain(let error):
                guard let receipt = detail.viewerRequest(matching: key.selection) else { throw error }
                requests[key] = .received(profile, receipt)
            case .received, .submitting:
                break
            }
            guard key.selection.seasonNumbers.isDisjoint(with: proposed.selection.seasonNumbers) else {
                throw SiloRequestSubmissionError.unavailable(proposed.selection.kind)
            }
        }
    }

    private func reconcileRequest(_ key: RequestKey, forProfile profile: ProfileIdentity) async throws -> SiloRequestReceipt? {
        do {
            return try await requestTitle(key.titleID, forProfile: profile).viewerRequest(matching: key.selection)
        } catch is CancellationError {
            throw CancellationError()
        } catch SiloClientError.pinRequired {
            throw SiloClientError.pinRequired
        } catch SiloClientError.signedOut {
            throw SiloClientError.signedOut
        } catch {
            return nil
        }
    }
}


extension SiloClient {
    func pendingCancellationIDs(forProfile profile: ProfileIdentity) -> Set<String> {
        guard activeProfile == profile else { return [] }
        return Set(requestCancellations.compactMap { id, attempt in
            if case .uncertain = attempt { return id }
            return nil
        })
    }

    func checkRequestCancellation(_ entry: SiloRequestHistoryEntry, forProfile profile: ProfileIdentity) async throws -> SiloRequestHistoryEntry? {
        guard activeProfile == profile else { throw CancellationError() }
        guard case .uncertain = requestCancellations[entry.id] else { return nil }
        let record = try await verifiedCancellationRecord(entry, forProfile: profile)
        guard record.status == .cancelled else { return nil }
        if case .uncertain = requestCancellations[entry.id] { requestCancellations[entry.id] = .settled }
        return record
    }

    func cancelOwnedRequest(_ entry: SiloRequestHistoryEntry, forProfile profile: ProfileIdentity) async throws -> SiloRequestHistoryEntry {
        guard entry.canCancel else { throw SiloClientError.invalidItem }
        guard activeProfile == profile else { throw CancellationError() }
        try Task.checkCancellation()

        let generation = loginGeneration
        let previous = requestCancellations[entry.id]
        if case .checking = previous { throw SiloRequestCancellationError.inProgress }
        requestCancellations[entry.id] = .checking
        var outcome = previous
        defer { if generation == loginGeneration { requestCancellations[entry.id] = outcome } }

        let record = try await verifiedCancellationRecord(entry, forProfile: profile)
        if record.status == .cancelled {
            outcome = .settled
            return record
        }
        guard record.status == .pending else { throw SiloRequestCancellationError.noLongerPending }
        guard record.seasons == entry.seasons else { throw SiloClientError.invalidResponse }
        switch previous {
        case .settled: throw SiloRequestCancellationError.unconfirmed("")
        case .uncertain(let error): throw error
        case .checking, nil: break
        }

        // Once the POST may have been delivered, future attempts can only read this request.
        var readbackError: any Error = SiloRequestCancellationError.unconfirmed("")
        outcome = .uncertain(readbackError)
        do {
            try await send(["requests", entry.id, "cancel"], method: "POST", body: Data("{}".utf8),
                           retryUnauthorized: false, forProfile: profile)
        } catch is CancellationError {
            throw CancellationError()
        } catch SiloClientError.pinRequired {
            outcome = nil
            throw SiloClientError.pinRequired
        } catch SiloClientError.http(let status) where (400..<500).contains(status) && status != 408 && status != 409 {
            outcome = nil
            throw SiloClientError.http(status)
        } catch SiloClientError.http(409) {
            readbackError = SiloClientError.http(409)
        } catch {
            readbackError = SiloRequestCancellationError.unconfirmed(error.localizedDescription)
        }

        outcome = .uncertain(readbackError)
        if let confirmed = try await reconciledCancellation(entry, forProfile: profile) {
            outcome = .settled
            return confirmed
        }
        throw readbackError
    }

    private func reconciledCancellation(_ entry: SiloRequestHistoryEntry, forProfile profile: ProfileIdentity) async throws -> SiloRequestHistoryEntry? {
        do {
            let record = try await verifiedCancellationRecord(entry, forProfile: profile)
            return record.status == .cancelled ? record : nil
        } catch is CancellationError {
            throw CancellationError()
        } catch SiloClientError.pinRequired {
            throw SiloClientError.pinRequired
        } catch SiloClientError.signedOut {
            throw SiloClientError.signedOut
        } catch SiloClientError.http(403) {
            throw SiloClientError.http(403)
        } catch {
            return nil
        }
    }
}


extension SiloClient {
    func pendingWatchlistChange(_ id: SiloRequestTitle.ID, forProfile profile: ProfileIdentity) -> Bool? {
        guard activeProfile == profile else { return nil }
        let key = WatchlistChangeKey(profileID: profile.id, titleID: id)
        guard case .uncertain(let included, _) = watchlistChanges[key] else { return nil }
        return included
    }

    func checkWatchlistChange(_ id: SiloRequestTitle.ID, forProfile profile: ProfileIdentity) async throws -> Bool? {
        guard activeProfile == profile else { throw CancellationError() }
        let key = WatchlistChangeKey(profileID: profile.id, titleID: id)
        let previous = watchlistChanges[key]
        if case .inProgress = previous { throw SiloWatchlistChangeError.inProgress }
        guard case .uncertain(let included, _) = previous else { return nil }

        let generation = loginGeneration
        watchlistChanges[key] = .inProgress
        var outcome = previous
        defer { if generation == loginGeneration { watchlistChanges[key] = outcome } }
        guard try await requestTitle(id, forProfile: profile).isOnWatchlist == included else { return nil }
        outcome = nil
        return included
    }

    func setRequestWatchlist(_ id: SiloRequestTitle.ID, included: Bool, forProfile profile: ProfileIdentity) async throws -> Bool {
        guard id.tmdbID > 0 else { throw SiloClientError.invalidItem }
        guard activeProfile == profile else { throw CancellationError() }
        try Task.checkCancellation()

        let generation = loginGeneration
        let key = WatchlistChangeKey(profileID: profile.id, titleID: id)
        let previous = watchlistChanges[key]
        if case .inProgress = previous { throw SiloWatchlistChangeError.inProgress }
        watchlistChanges[key] = .inProgress
        var outcome = previous
        defer { if generation == loginGeneration { watchlistChanges[key] = outcome } }

        guard let current = try await requestTitle(id, forProfile: profile).isOnWatchlist else {
            throw SiloWatchlistChangeError.unavailable
        }
        if case .uncertain(let expected, let failure) = previous {
            guard current == expected else { throw failure }
            outcome = nil
        }
        guard current != included else { return included }

        // Keep either edit blocked while the provider's response is uncertain.
        var failure: any Error = SiloWatchlistChangeError.unconfirmed("")
        outcome = .uncertain(included: included, error: failure)
        do {
            try await send(["watchlist", "titles", id.kind.rawValue, String(id.tmdbID)],
                           method: included ? "PUT" : "DELETE", retryUnauthorized: false, forProfile: profile)
        } catch is CancellationError {
            throw CancellationError()
        } catch SiloClientError.pinRequired {
            outcome = nil
            throw SiloClientError.pinRequired
        } catch SiloClientError.http(let status) where (400..<500).contains(status) && status != 408 && status != 409 {
            outcome = nil
            throw SiloClientError.http(status)
        } catch SiloClientError.http(409) {
            failure = SiloClientError.http(409)
        } catch {
            failure = SiloWatchlistChangeError.unconfirmed(error.localizedDescription)
        }
        outcome = .uncertain(included: included, error: failure)

        if try await readBackWatchlist(id, matching: included, forProfile: profile) {
            outcome = nil
            return included
        }
        throw failure
    }

    private func readBackWatchlist(_ id: SiloRequestTitle.ID, matching included: Bool, forProfile profile: ProfileIdentity) async throws -> Bool {
        do {
            return try await requestTitle(id, forProfile: profile).isOnWatchlist == included
        } catch is CancellationError {
            throw CancellationError()
        } catch SiloClientError.pinRequired {
            throw SiloClientError.pinRequired
        } catch SiloClientError.signedOut {
            throw SiloClientError.signedOut
        } catch SiloClientError.http(403) {
            throw SiloClientError.http(403)
        } catch {
            return false
        }
    }
}
