import Foundation

struct SiloRemoteSubtitleChoice: RemoteSubtitleListItem, Sendable {
    struct ID: Hashable {
        let provider: String
        let subtitleID: String
    }

    let result: SiloRemoteSubtitleResult
    let planRevision: UUID

    var id: ID { ID(provider: result.provider, subtitleID: result.id) }
    var label: String { result.releaseName.isEmpty ? String(localized: "Subtitle") : result.releaseName }
    var details: String {
        let language = Locale.current.localizedString(forLanguageCode: result.language) ?? result.language
        return [result.provider, language, result.format.uppercased()].joined(separator: " · ")
    }
}

struct SiloRemoteSubtitleResult: Decodable, Sendable {
    let id: String
    let provider: String
    let language: String
    let releaseName: String
    let score: Double
    let hearingImpaired: Bool
    let format: String

    enum CodingKeys: String, CodingKey {
        case id, provider, language, score, format
        case releaseName = "release_name"
        case hearingImpaired = "hearing_impaired"
    }
}

struct SiloRemoteSubtitleReceipt: Sendable {
    let id: String
    let planRevision: UUID
}

struct SiloRemoteSubtitleActivation: Sendable {
    let plan: SiloPlaybackPlan
    let track: SiloSubtitleTrack?
}

extension SiloClient {
    fileprivate struct StoredSubtitle: Decodable, Equatable, Sendable {
        let id: String
        let fileID: String
        let provider: String

        enum CodingKeys: String, CodingKey {
            case id, provider
            case fileID = "media_file_id"
        }
    }

    func searchRemoteSubtitles(language: String, fileID: String,
                               forProfile profile: ProfileIdentity) async throws -> [SiloRemoteSubtitleResult] {
        let language = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (2...3).contains(language.utf8.count), language.utf8.allSatisfy({ (97...122).contains($0) }) else {
            throw SiloClientError.invalidResponse
        }
        struct SearchBody: Encodable {
            let media_file_id: String
            let languages: [String]
        }
        struct Results: Decodable { let results: [SiloRemoteSubtitleResult] }
        let code = RemoteSubtitleDownloadClient.twoLetterLanguage(language) ?? language
        let body = try JSONEncoder().encode(SearchBody(media_file_id: fileID, languages: [code]))
        let response: Results = try await decoded(["subtitles", "search"], method: "POST", body: body, forProfile: profile)
        return response.results.filter { !$0.id.isEmpty && !$0.provider.isEmpty && !$0.language.isEmpty }
    }

    fileprivate func saveRemoteSubtitle(_ result: SiloRemoteSubtitleResult, fileID: String,
                                        forProfile profile: ProfileIdentity) async throws -> StoredSubtitle {
        struct DownloadBody: Encodable {
            let media_file_id: String
            let subtitle_id: String
            let provider: String
            let language: String
            let release_name: String
            let score: Double
            let hearing_impaired: Bool
        }
        struct SaveReply: Decodable { let subtitle: StoredSubtitle }
        let body = try JSONEncoder().encode(DownloadBody(
            media_file_id: fileID, subtitle_id: result.id, provider: result.provider, language: result.language,
            release_name: result.releaseName, score: result.score, hearing_impaired: result.hearingImpaired
        ))
        let data = try await send(["subtitles", "download"], method: "POST", body: body, retryUnauthorized: false,
                                  forProfile: profile)
        let saved = try JSONDecoder().decode(SaveReply.self, from: data).subtitle
        guard !saved.id.isEmpty, saved.fileID == fileID, saved.provider == result.provider else {
            throw SiloClientError.invalidResponse
        }
        return saved
    }

    fileprivate func hasStoredSubtitle(_ saved: StoredSubtitle, timeout: TimeInterval,
                                       forProfile profile: ProfileIdentity) async throws -> Bool {
        struct StoredReply: Decodable { let subtitles: [StoredSubtitle] }
        let data = try await send(["subtitles", saved.fileID], timeout: timeout, forProfile: profile)
        let listed = try JSONDecoder().decode(StoredReply.self, from: data).subtitles
        return listed.filter { $0 == saved }.count == 1
    }

    func downloadRemoteSubtitle(_ result: SiloRemoteSubtitleResult, fileID: String, delays: [Duration],
                                 forProfile profile: ProfileIdentity,
                                 checkCurrent: @Sendable () async throws -> Void) async throws -> String? {
        try await checkCurrent()
        let saved = try await saveRemoteSubtitle(result, fileID: fileID, forProfile: profile)
        let deadline = ContinuousClock.now + .seconds(20)
        for attempt in 0...delays.count {
            try await checkCurrent()
            let remaining = ContinuousClock.now.duration(to: deadline).components
            let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
            guard seconds > 0 else { return nil }
            do {
                let listed = try await hasStoredSubtitle(saved, timeout: min(4, seconds), forProfile: profile)
                try await checkCurrent()
                if listed { return saved.id }
            } catch is CancellationError {
                throw CancellationError()
            } catch SiloClientError.pinRequired {
                throw SiloClientError.pinRequired
            } catch SiloClientError.signedOut {
                throw SiloClientError.signedOut
            } catch SiloClientError.http(let status) where status == 401 || status == 403 {
                throw SiloClientError.http(status)
            } catch {
                try await checkCurrent()
            }
            if attempt == delays.count { return nil }
            try await Task.sleep(until: min(deadline, ContinuousClock.now + delays[attempt]), clock: .continuous)
        }
        return nil
    }
}
