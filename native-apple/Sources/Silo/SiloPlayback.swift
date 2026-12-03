import Foundation

extension SiloClient {
    func startPlayback(_ item: SiloTitle, startSeconds: Double, formFactor: String = "phone") async throws -> SiloPlaybackSession {
        guard let profile = activeProfile else { throw SiloClientError.profileRequired }
        let versions: [SiloFileVersion]
        if let listed = item.versions, !listed.isEmpty {
            versions = listed
        } else {
            let result: SiloItems<SiloFileVersion> = try await decoded(["catalog", "items", item.id, "versions"],
                query: [URLQueryItem(name: "image_size", value: "large")], forProfile: profile)
            versions = result.items
        }
        guard let version = versions.first else { throw SiloClientError.playbackUnavailable }
        let capabilities: SiloPlaybackCapabilities = try await decoded(["playback", "capabilities"], forProfile: profile)
        guard capabilities.allowed, capabilities.protocols.contains(3), !capabilities.installationID.isEmpty else {
            throw SiloClientError.playbackUnavailable
        }
        let body = try SiloPlaybackRequest.body(installationID: capabilities.installationID, fileID: version.id,
                                                profileID: profile.id, start: startSeconds, formFactor: formFactor)
        let response: SiloPlaybackDecision = try await decoded(["playback", "start"], method: "POST", body: body, forProfile: profile)
        guard response.outcome == "playable", let plan = response.plan, let id = response.id ?? plan.id, !id.isEmpty else {
            throw SiloClientError.playbackUnavailable
        }

        do {
            guard plan.stream.headers?.isEmpty != false, plan.isCompatible else {
                throw SiloClientError.incompatibleStream
            }
            let url = try streamURL(plan.stream.url, forProfile: profile)
            let media = SiloPlaybackPlan(url: url, startSeconds: plan.timeline?.start ?? 0,
                                         timelineOffset: plan.timeline?.offset ?? 0)
            return SiloPlaybackSession(client: self, plan: media, sessionID: id,
                                       installationID: capabilities.installationID, profile: profile)
        } catch {
            let body = try? JSONSerialization.data(withJSONObject: ["installation_id": capabilities.installationID,
                                                                  "stop_id": UUID().uuidString.lowercased()])
            if let body {
                _ = try? await send(["playback", id], method: "DELETE", body: body, forProfile: profile)
            }
            throw error
        }
    }
}

struct SiloPlaybackPlan: Sendable {
    let url: URL
    let startSeconds: Double
    let timelineOffset: Double

    func sourcePosition(_ playerSeconds: Double) -> Double {
        max(0, ((playerSeconds + timelineOffset) * 1_000).rounded() / 1_000)
    }
}

actor SiloPlaybackSession {
    nonisolated let plan: SiloPlaybackPlan
    private let client: SiloClient
    private let sessionID: String
    private let installationID: String
    private let profile: SiloClient.ProfileIdentity
    private var sequence = 0
    private var stopping: Task<Void, Error>?

    init(client: SiloClient, plan: SiloPlaybackPlan, sessionID: String, installationID: String, profile: SiloClient.ProfileIdentity) {
        self.client = client
        self.plan = plan
        self.sessionID = sessionID
        self.installationID = installationID
        self.profile = profile
    }

    func progress(playerSeconds: Double, paused: Bool) async throws {
        guard stopping == nil, playerSeconds.isFinite else { return }
        let body = try sample(playerSeconds: playerSeconds, paused: paused)
        do {
            try await client.send(["playback", sessionID, "progress"], method: "POST", body: body, forProfile: profile)
        } catch SiloClientError.http(409) {
            guard stopping == nil else { return }
            try await client.send(["playback", sessionID, "progress"], method: "POST",
                body: sample(playerSeconds: playerSeconds, paused: paused), forProfile: profile)
        }
    }

    func stop(playerSeconds: Double?) async throws {
        if let stopping { return try await stopping.value }
        var fields: [String: Any] = ["installation_id": installationID, "stop_id": UUID().uuidString.lowercased()]
        if let playerSeconds, playerSeconds.isFinite, playerSeconds > 0 || sequence > 0 {
            fields.merge(sampleFields(playerSeconds: playerSeconds, paused: false)) { _, new in new }
        }
        let body = try JSONSerialization.data(withJSONObject: fields)
        let client = client
        let sessionID = sessionID
        let profile = profile
        let task = Task {
            for attempt in 0...2 {
                do {
                    try await client.send(["playback", sessionID], method: "DELETE", body: body, forProfile: profile)
                    return
                } catch SiloClientError.http(404), SiloClientError.http(410) {
                    return
                } catch {
                    let retryable: Bool
                    switch error {
                    case SiloClientError.http(let status): retryable = [408, 429].contains(status) || (500...599).contains(status)
                    case let network as URLError: retryable = network.code != .cancelled
                    default: retryable = false
                    }
                    guard retryable, attempt < 2 else { throw error }
                    try await Task.sleep(for: .seconds(attempt + 1))
                }
            }
        }
        stopping = task
        try await task.value
    }

    private func sample(playerSeconds: Double, paused: Bool) throws -> Data {
        try JSONSerialization.data(withJSONObject: sampleFields(playerSeconds: playerSeconds, paused: paused))
    }

    private func sampleFields(playerSeconds: Double, paused: Bool) -> [String: Any] {
        sequence += 1
        return ["installation_id": installationID, "sequence": sequence,
                "position": plan.sourcePosition(playerSeconds), "is_paused": paused]
    }
}

private struct SiloPlaybackCapabilities: Decodable {
    let installationID: String
    let protocols: [Int]
    let allowed: Bool
    enum CodingKeys: String, CodingKey {
        case installationID = "installation_id"
        case protocols = "protocol_versions"
        case allowed
    }
}

private struct SiloPlaybackDecision: Decodable {
    struct Plan: Decodable {
        struct Stream: Decodable {
            let url: String
            let container: String?
            let streamProtocol: String?
            let headers: [String: String]?

            enum CodingKeys: String, CodingKey {
                case url, container, headers
                case streamProtocol = "protocol"
            }
        }

        struct Timeline: Decodable {
            let start: Double?
            let offset: Double?
            enum CodingKeys: String, CodingKey {
                case start = "player_start_seconds"
                case offset = "timeline_offset_seconds"
            }
        }

        let id: String?
        let delivery: String
        let stream: Stream
        let timeline: Timeline?

        enum CodingKeys: String, CodingKey {
            case id = "session_id"
            case delivery, stream, timeline
        }

        var isCompatible: Bool {
            let container = stream.container?.lowercased()
            switch delivery {
            case "original_http": return ["mp4", "mov", "m4v"].contains(container ?? "")
            case "server_remux_hls", "server_transcode_hls":
                return stream.streamProtocol == "hls" || ["hls", "mp4", "ts", "fmp4", "mpegts"].contains(container ?? "")
            default: return false
            }
        }
    }

    let id: String?
    let outcome: String
    let plan: Plan?
    enum CodingKeys: String, CodingKey {
        case id = "session_id"
        case outcome
        case plan = "playback_plan"
    }
}

private enum SiloPlaybackRequest {
    static func body(installationID: String, fileID: String, profileID: String, start: Double,
                     formFactor: String) throws -> Data {
        // Declare only AVPlayer's baseline support. A server can remux or transcode other sources to HLS.
        let video = ["h264", "hevc"]
        let audio = ["aac", "ac3", "eac3", "alac", "mp3"]
        let direct = ["mp4", "mov", "m4v"]
        let subtitles: [String: Bool] = ["embedded_text": false, "sidecar_text": false, "ass_styling": false,
                                         "embedded_bitmap": false, "sidecar_bitmap": false, "font_attachments": false]
        func delivery(containers: [String], supported: Bool) -> [String: Any] {
            ["enabled": supported, "supported_on_device": supported, "containers": containers,
             "video_codecs": video, "audio_decode_codecs": audio, "audio_passthrough_codecs": [String](),
             "subtitles": subtitles, "features": [String](), "auth_header_refresh": false,
             "validated_claims": [String](), "transformations": [String]()]
        }
        let codecCapabilities: [String: Any] = [
            "video_evidence": "declared", "audio_evidence": "declared", "codecs_video": video,
            "codecs_video_hardware": video, "codecs_audio": audio, "containers": direct, "hdr": false
        ]
        #if os(tvOS)
        let platform = "tvos"
        #else
        let platform = "ios"
        #endif
        let context: [String: Any] = [
            "protocol_version": 3, "form_factor": formFactor,
            "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            "device": ["platform": platform, "manufacturer": "Apple"],
            "output": ["display": ["hdr_evidence": "unknown"]],
            "deliveries": ["original_http": delivery(containers: direct, supported: true),
                           "progressive": delivery(containers: [], supported: false),
                           "hls": delivery(containers: ["hls"], supported: true)]
        ]
        let fields: [String: Any] = [
            "protocol_version": 3, "client_features": ["playback_plan_v3"], "installation_id": installationID,
            "file_id": fileID, "profile_id": profileID, "playback_attempt_id": UUID().uuidString.lowercased(),
            "quality_preference": "auto", "subtitle_fidelity_preference": "compatible", "metered": false,
            "client_capabilities": codecCapabilities, "client_playback_context": context,
            "start_position": start.isFinite ? max(0, start) : 0
        ]
        return try JSONSerialization.data(withJSONObject: fields)
    }
}
