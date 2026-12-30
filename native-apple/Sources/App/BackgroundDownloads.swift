#if os(iOS)
import Foundation
import UIKit

enum BackgroundDownloadEvent {
    case recovered(Set<UUID>)
    case progress(UUID, received: Int64, expected: Int64)
    case completed(UUID, URL, suggestedName: String?)
    case failed(UUID, Error)
}

@MainActor
protocol BackgroundDownloadTransport: AnyObject {
    func connect(receive: @escaping (BackgroundDownloadEvent) -> Void)
    func start(_ request: URLRequest, id: UUID)
    func cancel(_ id: UUID)
}

final class BackgroundDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    @MainActor static let shared = BackgroundDownloadSession(
        identifier: "org.moonfin.native.media-downloads"
    )
    let identifier: String
    @MainActor private var receive: ((BackgroundDownloadEvent) -> Void)?
    @MainActor private var tasks: [UUID: URLSessionTask] = [:]
    @MainActor private var backgroundCompletion: (() -> Void)?

    @MainActor private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()

    init(identifier: String) {
        self.identifier = identifier
    }

    @MainActor
    func handleEvents(completion: @escaping () -> Void) {
        backgroundCompletion = completion
        _ = session
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let id = Self.id(of: downloadTask) else { return }
        MainActor.assumeIsolated {
            receive?(.progress(id, received: totalBytesWritten, expected: totalBytesExpectedToWrite))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let id = Self.id(of: downloadTask) else { return }
        let result: BackgroundDownloadEvent
        if let response = downloadTask.response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
           let original = downloadTask.originalRequest?.url, let final = response.url,
           PlaybackHTTP.sameOrigin(original, final) {
            result = .completed(id, location, suggestedName: response.suggestedFilename)
        } else {
            result = .failed(id, URLError(.badServerResponse))
        }
        // Foundation removes location after this delegate method returns.
        MainActor.assumeIsolated { receive?(result) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = Self.id(of: task) else { return }
        MainActor.assumeIsolated {
            tasks[id] = nil
            if let error { receive?(.failed(id, error)) }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            let completion = backgroundCompletion
            backgroundCompletion = nil
            completion?()
        }
    }

    private static func id(of task: URLSessionTask) -> UUID? {
        task.taskDescription.flatMap(UUID.init(uuidString:))
    }
}

extension BackgroundDownloadSession: BackgroundDownloadTransport {
    func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {
        self.receive = receive
        let session = session
        Task {
            let recovered = await session.allTasks.filter { $0.state != .canceling }
            for task in recovered {
                if let id = Self.id(of: task) { tasks[id] = task }
            }
            receive(.recovered(Set(tasks.keys)))
            for task in recovered {
                let received = task.countOfBytesReceived
                guard received > 0, let id = Self.id(of: task) else { continue }
                receive(.progress(id, received: received, expected: task.countOfBytesExpectedToReceive))
            }
        }
    }

    func start(_ request: URLRequest, id: UUID) {
        let task = session.downloadTask(with: request)
        task.taskDescription = id.uuidString
        tasks[id] = task
        task.resume()
    }

    func cancel(_ id: UUID) {
        if let task = tasks[id] { task.cancel() }
        else {
            let session = session
            Task {
                for task in await session.allTasks where Self.id(of: task) == id { task.cancel() }
            }
        }
    }
}

@MainActor
final class MoonfinDownloadAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let idiom = UIDevice.current.userInterfaceIdiom
        guard #available(iOS 27.0, *), session.role == .windowApplication,
              idiom == .phone || idiom == .pad else { return session.configuration }
        // A fresh configuration lets SwiftUI install its scene delegate once on iPad.
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if idiom == .phone {
            configuration.delegateClass = PlaybackOrientationSceneDelegate.self
        }
        return configuration
    }

    @available(iOS, deprecated: 27.0)
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?)
        -> UIInterfaceOrientationMask {
        PlaybackLandscapeLock.supportedOrientations(in: window?.windowScene)
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?)
        -> Bool {
        AutoDownloadBackgroundRefresh.shared.register()
        SeerrSystemNotifications.shared.configure()
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        let session = BackgroundDownloadSession.shared
        guard identifier == session.identifier else {
            completionHandler()
            return
        }
        session.handleEvents(completion: completionHandler)
        _ = DownloadLibrary.production
    }
}
#endif
