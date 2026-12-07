#if os(iOS)
import Foundation
import UIKit

@MainActor
final class DownloadActivity {
    static let preferenceKey = "downloadReportAsActivity"
    static let shared = DownloadActivity(enabled: {
        UserDefaults.standard.object(forKey: preferenceKey) as? Bool ?? true
    })

    typealias Bookmark = (ServerSession, String, DownloadNetworkPolicy) async throws -> Int64?
    typealias Wait = (Duration) async throws -> Void
    typealias Send = (URLRequest) async throws -> Void

    private let enabled: () -> Bool
    private var activeSession: () -> ServerSession?
    private let bookmark: Bookmark
    private let wait: Wait
    private let send: Send
    private var runs: [Int: Run] = [:]

    init(enabled: @escaping () -> Bool,
         activeSession: @escaping () -> ServerSession? = { nil },
         bookmark: @escaping Bookmark = { owner, item, policy in
             let server = MediaServer(session: owner)
             var request = try server.request(path: ["Users", owner.userID, "Items", item],
                                              query: [URLQueryItem(name: "Fields", value: "UserData")])
             request.setValue(owner.authorization(deviceName: "Downloads"), forHTTPHeaderField: "Authorization")
             request.timeoutInterval = 8
             let data = try await server.send(policy.applyingRestriction(to: request))
             return try JSONDecoder().decode(MediaItem.self, from: data).userData?.positionTicks
         },
         wait: @escaping Wait = { try await Task.sleep(for: $0) },
         send: @escaping Send = { _ = try await MediaServer.sendRequest($0) }) {
        self.enabled = enabled
        self.activeSession = activeSession
        self.bookmark = bookmark
        self.wait = wait
        self.send = send
    }

    func bind(to accounts: Accounts) {
        activeSession = { [weak accounts] in
            guard UIApplication.shared.isProtectedDataAvailable, let accounts,
                  !accounts.kidsMode.isEnabled, !accounts.isRestoring else { return nil }
            return accounts.active
        }
    }

    func closeProfile(_ accountID: String) {
        for run in Array(runs.values) where run.accountID == accountID { run.abandon() }
    }

    func begin(request: URLRequest, accountID: String, itemID: String, title: String, type: String,
               runtimeTicks: Int64?, quality: OfflineDownloadQuality, policy: DownloadNetworkPolicy) -> Run? {
        guard enabled(), let owner = activeSession(), owner.accountID == accountID, !owner.token.isEmpty,
              Self.supports(owner.kind), quality.conversion != nil,
              OfflineDownloadQuality.canTranscode(kind: owner.kind, type: type) else { return nil }
        let ownerServer = MediaServer(session: owner)
        guard request.httpMethod == "GET", request.value(forHTTPHeaderField: "Authorization") == owner.authorization,
              let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let expected = try? ownerServer.request(path: ["Videos", itemID, "stream.mp4"]).url,
              matchesRoute(url, expected), let query = components.queryItems,
              let playSession = single("PlaySessionId", in: query), !playSession.isEmpty,
              single("DeviceId", in: query) == owner.deviceID, single("Static", in: query) == "false",
              let slot = (1...DownloadQueuePolicy.options.upperBound).first(where: { runs[$0] == nil }) else { return nil }

        // Sessions are device-scoped. Reuse a bounded set of download devices and keep
        // them separate from the genuine player and from concurrent conversions.
        let device = "\(owner.deviceID)-download-\(slot)"
        let reportingOwner = ServerSession(baseURL: owner.baseURL, serverName: owner.serverName, kind: owner.kind,
                                           userID: owner.userID, userName: owner.userName, token: owner.token, deviceID: device)
        components.queryItems = query.map { field in
            field.name.caseInsensitiveCompare("DeviceId") == .orderedSame
                ? URLQueryItem(name: "DeviceId", value: device) : field
        }
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let mediaURL = components.url else { return nil }
        var media = policy.applyingRestriction(to: request)
        media.url = mediaURL
        media.setValue(reportingOwner.authorization(deviceName: "Downloads"), forHTTPHeaderField: "Authorization")

        let item = DisplayItem(id: itemID, name: title, type: type, runtimeTicks: runtimeTicks)
        let context = Context(server: MediaServer(session: reportingOwner), item: item,
                              sourceID: single("MediaSourceId", in: query), playSessionID: playSession, policy: policy)
        let run = Run(accountID: accountID, request: media, context: context,
                      isAuthorized: { [weak self] in self?.activeSession() == owner },
                      bookmark: bookmark, wait: wait, send: send,
                      release: { [weak self] in self?.runs[slot] = nil })
        runs[slot] = run
        return run
    }

    static func supports(_ kind: ServerKind) -> Bool {
        kind == .jellyfin || kind == .emby
    }

    private func matchesRoute(_ url: URL, _ expected: URL) -> Bool {
        let request = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let route = URLComponents(url: expected, resolvingAgainstBaseURL: false)
        let scheme = url.scheme?.lowercased()
        guard scheme == "http" || scheme == "https", scheme == expected.scheme?.lowercased(),
              let host = url.host?.lowercased(), host == expected.host?.lowercased() else { return false }
        let defaultPort = scheme == "https" ? 443 : 80
        return (url.port ?? defaultPort) == (expected.port ?? defaultPort)
            && request?.percentEncodedPath == route?.percentEncodedPath
            && request?.user == nil && request?.password == nil
    }

    private func single(_ name: String, in query: [URLQueryItem]) -> String? {
        let values = query.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        return values.count == 1 ? values[0].value : nil
    }

    fileprivate struct DisplayItem: Encodable {
        let id: String
        let name: String
        let type: String
        let runtimeTicks: Int64?

        enum CodingKeys: String, CodingKey {
            case id = "Id", name = "Name", type = "Type", runtimeTicks = "RunTimeTicks", mediaType = "MediaType"
        }

        let mediaType = "Video"
    }

    fileprivate struct Context {
        let server: MediaServer
        let item: DisplayItem
        let sourceID: String?
        let playSessionID: String
        let policy: DownloadNetworkPolicy

        func request(for event: PlaybackServer.PlaybackEvent, ticks: Int64?) throws -> URLRequest {
            // A real ItemId makes these check-ins change saved user data, including
            // PlayCount on Start. The display DTO still appears in the dashboard.
            // The item-free Stop clears only this download device's playback.
            struct Report: Encodable {
                let item: DisplayItem?
                let sourceID: String?
                let playSessionID: String
                let positionTicks: Int64?
                let playMethod: String?

                enum CodingKeys: String, CodingKey {
                    case item = "Item", sourceID = "MediaSourceId", playSessionID = "PlaySessionId"
                    case positionTicks = "PositionTicks", playMethod = "PlayMethod"
                }
            }
            let display = event != .stop
            let report = Report(item: display ? item : nil, sourceID: sourceID, playSessionID: playSessionID,
                                positionTicks: ticks, playMethod: display ? "Transcode" : nil)
            var request = try server.request(path: event.rawValue.split(separator: "/").map(String.init),
                                             method: "POST", body: JSONEncoder().encode(report))
            request.setValue(server.session.authorization(deviceName: "Downloads"), forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 8
            return policy.applyingRestriction(to: request)
        }
    }

    @MainActor
    final class Run {
        let accountID: String
        let request: URLRequest
        private let context: Context
        private let isAuthorized: () -> Bool
        private let bookmark: Bookmark
        private let wait: Wait
        private let send: Send
        private let release: () -> Void
        private var work: Task<Void, Never>?
        private var timer: Task<Void, Never>?
        private var began = false
        private var announced = false
        private var finished = false
        private var abandoned = false
        private var ticks: Int64?

        fileprivate init(accountID: String, request: URLRequest, context: Context, isAuthorized: @escaping () -> Bool,
                         bookmark: @escaping Bookmark, wait: @escaping Wait, send: @escaping Send,
                         release: @escaping () -> Void) {
            self.accountID = accountID
            self.request = request
            self.context = context
            self.isAuthorized = isAuthorized
            self.bookmark = bookmark
            self.wait = wait
            self.send = send
            self.release = release
        }

        func receivedMedia() {
            guard !began, !finished, !abandoned, isAuthorized() else { return }
            began = true
            let start = Task {
                guard !Task.isCancelled, isAuthorized() else { return }
                ticks = try? await bookmark(context.server.session, context.item.id, context.policy)
                if let ticks, ticks < 0 { self.ticks = nil }
                guard !Task.isCancelled, !abandoned, isAuthorized() else { return }
                announced = true
                await report(.start)
            }
            work = start
            timer = Task {
                await start.value
                while !Task.isCancelled, !finished, !abandoned, announced, isAuthorized() {
                    do { try await wait(.seconds(10)) }
                    catch { return }
                    guard !Task.isCancelled, !finished, !abandoned, isAuthorized() else { return }
                    let progress = Task { await report(.progress) }
                    work = progress
                    await progress.value
                }
            }
        }

        func finish(hasMedia: Bool = false) {
            guard !finished else { return }
            if hasMedia { receivedMedia() }
            finished = true
            timer?.cancel()
            timer = nil
            guard let last = work else {
                release()
                return
            }
            work = Task {
                await last.value
                if announced { await report(.stop) }
                release()
            }
        }

        fileprivate func abandon() {
            abandoned = true
            if !finished {
                work?.cancel()
                finish()
            }
        }

        private func report(_ event: PlaybackServer.PlaybackEvent) async {
            guard !Task.isCancelled, !abandoned, isAuthorized(),
                  let request = try? context.request(for: event, ticks: ticks) else { return }
            // A failed check-in cannot fail or block the saved file. A subsequent
            // Stop still clears the dashboard if Start arrived before its reply.
            try? await send(request)
        }
    }
}
#endif
