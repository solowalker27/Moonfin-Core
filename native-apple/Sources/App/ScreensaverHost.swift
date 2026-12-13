import SwiftUI

struct ScreensaverHost<Content: View>: View {
    let catalog: CatalogModel
    let available: Bool
    let previewRequest: UUID?
    var remoteActivity: UUID? = nil
    var onVisibilityChanged: (Bool) -> Void = { _ in }
    @ViewBuilder let content: () -> Content
    @Environment(\.scenePhase) private var scenePhase
    @State private var idle = ScreensaverIdleState()
    #if os(tvOS)
    @Environment(TVIdleTimerController.self) private var tvIdleTimer: TVIdleTimerController?
    @State private var tvHandoff = TVIdleHandoff()
    @State private var tvClaim = UUID()
    #endif
    private var preferences = ScreensaverPreferences()

    private struct Schedule: Equatable {
        let enabled: Bool
        let eligible: Bool
        let delay: TimeInterval
    }

    private var schedule: Schedule {
        Schedule(enabled: preferences.enabled, eligible: available && scenePhase == .active, delay: preferences.delay.seconds)
    }

    #if os(tvOS)
    private struct TVSchedule: Equatable {
        let ownsScreen: Bool
        let isPlaying: Bool
        let delay: TVSleepDelay
    }

    private var tvSchedule: TVSchedule {
        TVSchedule(ownsScreen: schedule.eligible && (schedule.enabled || idle.isShowing),
                   isPlaying: tvIdleTimer?.isPlaying ?? false,
                   delay: preferences.tvSleepDelay(for: catalog.server?.session.accountID ?? "demo"))
    }
    #endif

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var body: some View {
        ZStack {
            content()
                .allowsHitTesting(!idle.isShowing)
                .accessibilityHidden(idle.isShowing)
            if idle.isShowing {
                ScreensaverCanvas(catalog: catalog, configuration: preferences.configuration, dismiss: dismiss)
                .zIndex(1)
            }
        }
        .background {
            if schedule.enabled && schedule.eligible {
                ScreensaverInteraction(activity: recordActivity)
                    .frame(width: 0, height: 0)
            }
        }
        .onChange(of: schedule, initial: true) { _, value in
            idle.configure(enabled: value.enabled, eligible: value.eligible, delay: value.delay, at: now)
        }
        .onChange(of: previewRequest) { _, request in
            if request != nil { idle.preview() }
        }
        .onChange(of: remoteActivity) { _, activity in
            guard activity != nil else { return }
            if idle.isShowing { dismiss() }
            else { recordActivity() }
        }
        .onChange(of: idle.isShowing, initial: true) { _, showing in onVisibilityChanged(showing) }
        .task(id: idle.deadline) {
            guard let deadline = idle.deadline else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, deadline - now)))
                guard !Task.isCancelled, idle.deadline == deadline else { return }
                idle.advance(to: now)
            } catch {}
        }
        #if os(tvOS)
        .onChange(of: tvSchedule, initial: true) { _, value in
            tvHandoff.configure(ownsScreen: value.ownsScreen, isPlaying: value.isPlaying, delay: value.delay, at: now)
        }
        .onChange(of: tvHandoff.holdsScreen, initial: true) { _, claim in
            tvIdleTimer?.setScreenClaim(claim, for: tvClaim)
        }
        .task(id: tvHandoff.deadline) {
            guard let deadline = tvHandoff.deadline else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, deadline - now)))
                guard !Task.isCancelled, tvHandoff.deadline == deadline else { return }
                tvHandoff.advance(to: now)
            } catch {}
        }
        .onDisappear {
            tvHandoff.configure(ownsScreen: false, isPlaying: false, delay: .off, at: now)
            tvIdleTimer?.setScreenClaim(false, for: tvClaim)
        }
        #endif
    }

    private func dismiss() {
        let timestamp = now
        guard idle.dismiss(at: timestamp) else { return }
        #if os(tvOS)
        tvHandoff.activity(at: timestamp)
        #endif
    }

    private func recordActivity() {
        let timestamp = now
        guard !idle.isShowing else { return }
        idle.activity(at: timestamp)
        #if os(tvOS)
        tvHandoff.activity(at: timestamp)
        #endif
    }
}

private struct ScreensaverCanvas: View {
    let catalog: CatalogModel
    let configuration: ScreensaverConfiguration
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ScreensaverArtworkRules.storageKey) private var storedRules = Data()
    @State private var started = Date()
    @State private var bounceStart = (x: Double.random(in: 0..<2), y: Double.random(in: 0..<2))
    @State private var fetchedArtwork: (load: ArtworkLoad, items: [MediaItem])?
    #if os(tvOS)
    @FocusState private var focused: Bool
    #endif

    private struct ArtworkLoad: Equatable {
        let account: String
        let backdrop: ScreensaverBackdrop
        let scope: ScreensaverArtwork
        let rules: ScreensaverArtworkRules
    }

    private var artworkLoad: ArtworkLoad {
        let account = catalog.server?.session.accountID ?? "demo"
        let rules = ScreensaverArtworkRules.read(for: account, in: storedRules)
        return ArtworkLoad(account: account, backdrop: configuration.backdrop, scope: configuration.artwork, rules: rules)
    }

    var body: some View {
        ZStack {
            GeometryReader { geometry in
                ZStack {
                    let items = configuration.backdrop == .library ? libraryArtwork : []
                    if items.isEmpty {
                        backdrop
                        dimmingLayer
                    } else {
                        slideshow(items, in: geometry.size)
                    }
                    component(in: geometry.size)
                }
                .clipped()
            }
            .allowsHitTesting(false)

            Button(action: dismiss) {
                Color.clear.contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss Screensaver")
            .accessibilityIdentifier("screensaver.dismiss")
            #if os(tvOS)
            .focused($focused)
            #endif
        }
        .ignoresSafeArea()
        .task(id: artworkLoad) {
            let current = artworkLoad
            fetchedArtwork = nil
            guard current.backdrop == .library, let server = catalog.server else { return }
            let items = await ScreensaverArtworkClient(server: server).slides(scope: current.scope, rules: current.rules)
            if !Task.isCancelled, current == artworkLoad { fetchedArtwork = (current, items) }
        }
        #if os(tvOS)
        .task { focused = true }
        .onMoveCommand { _ in dismiss() }
        .onExitCommand(perform: dismiss)
        .onPlayPauseCommand(perform: dismiss)
        #else
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { _ in dismiss() })
        .statusBarHidden(true)
        #endif
    }

    private var dimmingLayer: some View {
        Color.black.opacity(min(0.9, max(0, Double(configuration.dimming) / 100)))
            .accessibilityHidden(true)
    }

    private func slideshow(_ items: [MediaItem], in size: CGSize) -> some View {
        TimelineView(.periodic(from: started, by: 30)) { timeline in
            let interval = max(0, timeline.date.timeIntervalSince(started))
            let item = items[Int(interval / 30) % items.count]
            ZStack {
                slide(item, in: size)
                    .id(item.id)
                    .transition(.opacity)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: item.id)
        }
    }

    private func slide(_ item: MediaItem, in size: CGSize) -> some View {
        let inset = max(24, min(56, size.width * 0.055))
        return MediaArtwork(catalog: catalog, item: item, wide: true, prominent: true)
            .overlay { dimmingLayer }
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.55), .init(color: .black.opacity(0.65), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .bottomLeading) {
                CatalogTitleArtwork(name: item.name, url: catalog.server?.titleLogoArtwork(for: item),
                                    logoHeight: min(108, min(size.width, size.height) * 0.16), logoAlignment: .bottomLeading,
                                    logoIdentifier: "screensaver.slide.logo", nameIdentifier: "screensaver.slide.title")
                    .foregroundStyle(.white)
                    .padding(inset)
            }
    }

    @ViewBuilder private var backdrop: some View {
        switch configuration.backdrop {
        case .library:
            gradient(for: .moonfin)
        case .black:
            Color.black
        case .neonPulse where !reduceMotion:
            TimelineView(.periodic(from: started, by: 0.2)) { timeline in
                let pulse = 0.8 + 0.2 * sin(timeline.date.timeIntervalSince(started) / 2.3)
                gradient(for: .neonPulse).opacity(pulse)
                    .background(.black)
            }
        default:
            gradient(for: configuration.backdrop)
        }
    }

    private var libraryArtwork: [MediaItem] {
        let candidates = [catalog.featured].compactMap { $0 } + catalog.shelves.flatMap(\.items)
        let load = artworkLoad
        if let fetchedArtwork, fetchedArtwork.load == load, !fetchedArtwork.items.isEmpty {
            return fetchedArtwork.items
        }
        if catalog.server != nil {
            return Array(load.rules.cachedSlides(from: candidates, scope: load.scope).prefix(40))
        }
        var seen: Set<String> = []
        return Array(candidates.filter { configuration.artwork.includes($0) && seen.insert($0.id).inserted }.prefix(40))
    }

    private func gradient(for backdrop: ScreensaverBackdrop) -> some View {
        let colors: [Color] = switch backdrop {
        case .calm: [Color(red: 0.06, green: 0.27, blue: 0.28), Color(red: 0.07, green: 0.17, blue: 0.33)]
        case .neonPulse: [Color(red: 0.40, green: 0.05, blue: 0.50), Color(red: 0.03, green: 0.27, blue: 0.52)]
        case .aurora: [Color(red: 0.12, green: 0.37, blue: 0.34), Color(red: 0.05, green: 0.14, blue: 0.28), .purple.opacity(0.5)]
        default: [Color(red: 0.20, green: 0.09, blue: 0.28), Color(red: 0.05, green: 0.19, blue: 0.37)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func component(in size: CGSize) -> some View {
        if configuration.component != .none {
            let minimum = Double(min(size.width, size.height))
            let side = configuration.size.proportion * minimum
            let height = configuration.component == .clock ? side * 0.42 : side
            let inset = min(24, minimum * 0.03)
            let availableX = max(0, Double(size.width) - side - inset * 2)
            let availableY = max(0, Double(size.height) - height - inset * 2)
            let anchorX = availableX * configuration.position.horizontal
            let anchorY = availableY * configuration.position.vertical
            let speed = reduceMotion ? 0 : configuration.movement.speed
            let animatesRunner = configuration.component == .runner && !reduceMotion
            if speed > 0 || animatesRunner {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(started))
                    let horizontal = speed > 0
                        ? ScreensaverMotion.reflectedTravel(bounceStart.x * availableX + speed * 42 * elapsed, extent: availableX)
                        : (position: anchorX, towardStart: false)
                    let y = speed > 0
                        ? ScreensaverMotion.reflectedPosition(bounceStart.y * availableY + speed * 31 * elapsed, extent: availableY)
                        : anchorY
                    let stride = animatesRunner ? configuration.movement.runnerStride(at: elapsed, reduceMotion: reduceMotion) : 0
                    componentContent(side: side, height: height, stride: stride, facesLeft: horizontal.towardStart)
                        .position(x: horizontal.position + inset + side / 2, y: y + inset + height / 2)
                }
            } else {
                componentContent(side: side, height: height)
                    .position(x: anchorX + inset + side / 2, y: anchorY + inset + height / 2)
            }
        }
    }

    @ViewBuilder private func componentContent(side: CGFloat, height: CGFloat, stride: Double = 0, facesLeft: Bool = false) -> some View {
        switch configuration.component {
        case .logo:
            Image("ScreensaverLogo").resizable().scaledToFit().frame(width: side, height: height)
        case .clock:
            Text(Date.now, style: .time)
                .font(.system(size: height * 0.84, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(width: side, height: height)
        case .runner:
            ScreensaverRunner(stride: stride, facesLeft: facesLeft)
                .frame(width: side, height: height)
        case .none:
            EmptyView()
        }
    }
}

private struct ScreensaverRunner: View {
    let stride: Double
    let facesLeft: Bool

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let angle = stride * 2 * .pi
            let swing = cos(angle)
            let lift = sin(angle * 2) * 0.025
            let lead = Color(red: 0.0, green: 0.65, blue: 0.86)
            let trail = Color(red: 0.67, green: 0.36, blue: 0.76)
            let style = StrokeStyle(lineWidth: side * 0.065, lineCap: .round, lineJoin: .round)

            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: (facesLeft ? 1 - x : x) * side, y: (y + lift) * side)
            }

            func stroke(_ points: [CGPoint], color: Color) {
                var path = Path()
                path.addLines(points)
                context.stroke(path, with: .color(color), style: style)
            }

            let shoulder = point(0.57, 0.31)
            let hip = point(0.43, 0.53)
            func limbs(_ step: Double, color: Color) {
                let knee = point(0.45 + 0.19 * step, 0.70 - 0.11 * max(0, step))
                let foot = point(0.35 + 0.29 * step, 0.86 - 0.14 * max(0, -step))
                let elbow = point(0.56 - 0.16 * step, 0.44 + 0.04 * abs(step))
                let hand = point(0.68 - 0.20 * step, 0.35 + 0.04 * step)
                stroke([hip, knee, foot], color: color)
                stroke([shoulder, elbow, hand], color: color)
            }

            limbs(-swing, color: trail)
            stroke([hip, shoulder], color: lead)
            limbs(swing, color: lead)
            let head = point(0.63, 0.18)
            let radius = side * 0.075
            context.fill(Path(ellipseIn: CGRect(x: head.x - radius, y: head.y - radius,
                                                 width: radius * 2, height: radius * 2)), with: .color(.white))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel("Runner")
        .accessibilityIdentifier("screensaver.runner")
    }
}
