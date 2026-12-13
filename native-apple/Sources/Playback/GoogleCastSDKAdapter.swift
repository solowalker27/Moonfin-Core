#if os(iOS) && canImport(GoogleCast)
import Foundation
import GoogleCast

@MainActor final class GoogleCastSDKAdapter: GoogleCastSessionAdapter {
    private var context: GCKCastContext?
    private var loadedURL: URL?

    private var session: GCKCastSession? { context?.sessionManager.currentCastSession }

    var receivers: [GoogleCastReceiver] {
        devices.map { device in
            GoogleCastReceiver(id: device.deviceID, name: device.friendlyName ?? "Chromecast", model: device.modelName)
        }
    }

    private var devices: [GCKDevice] {
        guard let discovery = context?.discoveryManager else { return [] }
        return (0..<discovery.deviceCount).map { discovery.device(at: $0) }
    }

    var connectedReceiverID: String? {
        guard let session, let loadedURL, matches(session.remoteMediaClient?.mediaStatus, url: loadedURL) else { return nil }
        return session.device.deviceID
    }

    var progress: GoogleCastProgress? {
        guard connectedReceiverID != nil, let client = session?.remoteMediaClient,
              let status = client.mediaStatus else { return nil }
        return GoogleCastProgress(playing: status.playerState == .playing || status.playerState == .buffering,
                                  position: max(0, client.approximateStreamPosition()))
    }

    func beginDiscovery() {
        if context == nil {
            let criteria = GCKDiscoveryCriteria(applicationID: kGCKDefaultMediaReceiverApplicationID)
            let options = GCKCastOptions(discoveryCriteria: criteria)
            options.disableDiscoveryAutostart = true
            options.startDiscoveryAfterFirstTapOnCastButton = false
            GCKCastContext.setSharedInstanceWith(options)
            context = GCKCastContext.sharedInstance()
        }
        context?.discoveryManager.startDiscovery()
    }

    func endDiscovery() {
        if session == nil { context?.discoveryManager.stopDiscovery() }
    }

    func load(_ media: GoogleCastMedia, receiver: GoogleCastReceiver, isCurrent: @escaping @MainActor () -> Bool) async throws {
        guard isCurrent(), !Task.isCancelled, let manager = context?.sessionManager,
              let device = devices.first(where: { $0.deviceID == receiver.id }) else { throw CancellationError() }
        guard let host = media.url.host?.lowercased(), !["localhost", "::1", "[::1]"].contains(host), !host.hasPrefix("127.") else {
            throw PlaybackFailure("Chromecast needs a media server address reachable from the receiver.")
        }
        guard try MediaServer.clientCertificateTransport(for: URLRequest(url: media.url)) == nil else {
            throw PlaybackFailure("This server requires a client certificate that Chromecast can’t use.")
        }
        if let session, session.device.deviceID != receiver.id {
            throw PlaybackFailure("Another Chromecast receiver is connected.")
        }
        let startsSession = session == nil
        if startsSession, !manager.startSession(with: device) {
            throw PlaybackFailure("Chromecast couldn’t connect to the selected receiver.")
        }
        do {
            try await waitUntil("Chromecast couldn’t connect to the selected receiver.", isCurrent: isCurrent) {
                self.session?.device.deviceID == receiver.id && self.session?.remoteMediaClient != nil
            }
            guard isCurrent(), !Task.isCancelled, let client = session?.remoteMediaClient,
                  session?.device.deviceID == receiver.id else { throw CancellationError() }
            let metadata = GCKMediaMetadata(metadataType: .movie)
            metadata.setString(media.title, forKey: kGCKMetadataKeyTitle)
            let information = GCKMediaInformationBuilder(contentURL: media.url)
            information.streamType = .buffered
            information.contentType = media.contentType
            information.metadata = metadata
            let request = GCKMediaLoadRequestDataBuilder()
            request.mediaInformation = information.build()
            request.startTime = media.position
            request.autoplay = NSNumber(value: true)
            try await finish(client.loadMedia(with: request.build()))
            try await waitUntil("Chromecast couldn’t start the selected video.", isCurrent: isCurrent) {
                let status = client.mediaStatus
                return self.matches(status, url: media.url) && status?.playerState != .idle
            }
            loadedURL = media.url
        } catch {
            if startsSession, session?.device.deviceID == receiver.id { _ = manager.endSessionAndStopCasting(false) }
            throw error
        }
    }

    private func matches(_ status: GCKMediaStatus?, url: URL) -> Bool {
        guard let media = status?.mediaInformation else { return false }
        return media.contentURL == url || media.contentID == url.absoluteString
    }

    func command(_ action: GoogleCastCommand, receiver: GoogleCastReceiver) async throws {
        guard connectedReceiverID == receiver.id, let client = session?.remoteMediaClient else {
            throw PlaybackFailure("The selected Chromecast session is no longer active.")
        }
        switch action {
        case .pause:
            try await finish(client.pause())
        case .play:
            try await finish(client.play())
        case .seek(let position):
            let options = GCKMediaSeekOptions()
            options.interval = position
            try await finish(client.seek(with: options))
        case .stop:
            try await finish(client.stop())
            loadedURL = nil
            if session?.device.deviceID == receiver.id { _ = context?.sessionManager.endSessionAndStopCasting(false) }
        }
    }

    private func finish(_ request: GCKRequest) async throws {
        let message = "Chromecast couldn’t complete the request."
        guard request.requestID != kGCKInvalidRequestID else { throw PlaybackFailure(message) }
        defer { if request.inProgress { request.cancel() } }
        try await waitUntil(message) { !request.inProgress }
        guard request.error == nil else { throw PlaybackFailure(message) }
    }

    private func waitUntil(_ message: String, isCurrent: @escaping @MainActor () -> Bool = { true },
                           _ condition: () -> Bool) async throws {
        for _ in 0..<60 {
            guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
            if condition() { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw PlaybackFailure(message)
    }
}
#endif
