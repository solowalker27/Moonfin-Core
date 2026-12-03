#if os(iOS)
import SwiftUI

struct NativeTouchGameControls<Picture: View>: View {
    let runner: NativeGameRunner
    let preset: NativeTouchGamePreset
    let controlsDisabled: Bool
    let showsSticks: Bool
    let analogEnabled: Bool
    @ViewBuilder let picture: () -> Picture
    @GestureState private var tracksTouch = false
    @State private var hitTargets = NativeTouchGameHitTargets(frames: [:])
    @State private var touchInput = NativeTouchGameInput<SpatialEventCollection.Event.ID>()
    @State private var touchMask: UInt16 = 0
    @State private var sentSticks = GameAnalogSticks.zero
    @State private var pendingInput: Task<Void, Never>?
    private let touchSpace = "games.touch.surface"

    var body: some View {
        GeometryReader { geometry in
            let sizing = NativeTouchGameSizing(size: geometry.size)
            Group {
                switch sizing.placement {
                case .belowPicture:
                    VStack(spacing: 8) {
                        picture()
                        HStack(spacing: sizing.spacing) {
                            directionalControls(sizing)
                            Spacer(minLength: 0)
                            faceControls(sizing)
                        }
                        .frame(maxWidth: 720)
                        lowerControls(sizing)
                    }
                case .besidePicture:
                    HStack(spacing: sizing.spacing) {
                        directionalControls(sizing)
                        VStack(spacing: 8) {
                            picture()
                            lowerControls(sizing)
                        }
                        faceControls(sizing)
                    }
                }
            }
            .padding(.bottom, sizing.spacing)
            .contentShape(Rectangle())
            .coordinateSpace(name: touchSpace)
            .gesture(touchGesture)
            .onPreferenceChange(NativeTouchGameFrames.self) { targets in
                if targets != hitTargets {
                    releaseTouches()
                    hitTargets = targets
                }
            }
            .onChange(of: analogEnabled, releaseTouches)
            .onChange(of: tracksTouch) {
                if !tracksTouch { releaseTouches() }
            }
            .onChange(of: controlsDisabled) {
                if controlsDisabled { releaseTouches() }
            }
            .onDisappear(perform: releaseTouches)
        }
    }

    private var touchGesture: some Gesture {
        SpatialEventGesture(coordinateSpace: .named(touchSpace))
            .updating($tracksTouch) { _, tracksTouch, _ in tracksTouch = true }
            .onChanged { events in
                guard !controlsDisabled else { return }
                for event in events where event.kind == .touch || event.kind == .pencil {
                    switch event.phase {
                    case .active: touchInput.move(event.id, to: event.location, targets: hitTargets, analogEnabled: analogEnabled)
                    case .ended, .cancelled: touchInput.end(event.id)
                    @unknown default: touchInput.end(event.id)
                    }
                }
                sendTouchState(mask: touchInput.mask, sticks: touchInput.sticks)
            }
            .onEnded { _ in releaseTouches() }
    }

    private func releaseTouches() {
        touchInput.reset()
        sendTouchState(mask: 0, sticks: .zero)
    }

    private func sendTouchState(mask: UInt16, sticks: GameAnalogSticks) {
        guard touchMask != mask || sentSticks != sticks else { return }
        touchMask = mask
        sentSticks = sticks
        let previous = pendingInput
        // Preserve press/release order even when both events arrive before the runner polls.
        pendingInput = Task {
            await previous?.value
            await runner.setTouchInputs(mask, sticks: sticks)
        }
    }

    private func directionalControls(_ sizing: NativeTouchGameSizing) -> some View {
        VStack(spacing: sizing.spacing) {
            keyRow(preset.leftShoulders, sizing: sizing)
            control(NativeTouchGameKey("Up", .up, symbol: "chevron.up"), size: sizing.buttonSize)
            HStack(spacing: sizing.buttonSize + sizing.spacing * 2) {
                control(NativeTouchGameKey("Left", .left, symbol: "chevron.left"), size: sizing.buttonSize)
                control(NativeTouchGameKey("Right", .right, symbol: "chevron.right"), size: sizing.buttonSize)
            }
            control(NativeTouchGameKey("Down", .down, symbol: "chevron.down"), size: sizing.buttonSize)
        }
        .frame(width: sizing.padColumnWidth)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Directional Controls")
    }

    private func faceControls(_ sizing: NativeTouchGameSizing) -> some View {
        VStack(spacing: sizing.spacing) {
            keyRow(preset.rightShoulders, sizing: sizing)
            ForEach(preset.faceRows.indices, id: \.self) { index in
                let row = preset.faceRows[index]
                if preset.faceRows.count == 2, row.count == 1, let key = row.first {
                    control(key, size: sizing.buttonSize)
                        .frame(width: 2 * sizing.buttonSize + sizing.spacing, alignment: index == 0 ? .trailing : .leading)
                } else {
                    let diamond = preset.faceRows.count == 3 && row.count == 2
                    keyRow(row, sizing: sizing, spaced: diamond)
                }
            }
        }
        .frame(width: sizing.padColumnWidth)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Face Buttons")
    }

    private func lowerControls(_ sizing: NativeTouchGameSizing) -> some View {
        VStack(spacing: sizing.spacing) {
            if showsSticks {
                HStack(spacing: sizing.spacing) {
                    stick(.left, size: sizing.buttonSize)
                    Spacer(minLength: 0)
                    stick(.right, size: sizing.buttonSize)
                }
                .frame(maxWidth: 232)
            }
            systemControls(sizing)
        }
    }

    private func stick(_ side: GameAnalogSide, size: CGFloat) -> some View {
        let axes = touchInput.displayedSticks[side]
        return Circle()
            .fill(.thinMaterial)
            .overlay {
                Circle()
                    .fill(axes == .zero ? Color.secondary : Color.accentColor)
                    .frame(width: size * 0.44, height: size * 0.44)
                    .offset(x: size * 0.23 * CGFloat(axes.x) / 32767,
                            y: size * 0.23 * CGFloat(axes.y) / 32767)
            }
            .frame(width: size, height: size)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: NativeTouchGameFrames.self, value:
                        NativeTouchGameHitTargets(frames: [:], stickFrames: [side: geometry.frame(in: .named(touchSpace))]))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(side == .left ? Text("Left Stick") : Text("Right Stick"))
            .accessibilityIdentifier(side == .left ? "games.touch.stick.left" : "games.touch.stick.right")
            .accessibilityAction(named: Text("Move Up")) { pulseStick(side, direction: .up, x: 0, y: -32767) }
            .accessibilityAction(named: Text("Move Down")) { pulseStick(side, direction: .down, x: 0, y: 32767) }
            .accessibilityAction(named: Text("Move Left")) { pulseStick(side, direction: .left, x: -32767, y: 0) }
            .accessibilityAction(named: Text("Move Right")) { pulseStick(side, direction: .right, x: 32767, y: 0) }
            .disabled(controlsDisabled)
    }

    private func pulseStick(_ side: GameAnalogSide, direction: NativeGameButton, x: Int16, y: Int16) {
        Task {
            if analogEnabled {
                await runner.pulseTouchStick(side, axes: GameAnalogAxes(x: x, y: y))
            } else {
                await runner.pulseTouchInput(direction)
            }
        }
    }

    private func systemControls(_ sizing: NativeTouchGameSizing) -> some View {
        HStack(spacing: sizing.spacing) {
            ForEach(preset.systemButtons, id: \.input) { key in
                control(key, size: sizing.buttonSize, pill: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Game Controls")
    }

    @ViewBuilder
    private func keyRow(_ keys: [NativeTouchGameKey], sizing: NativeTouchGameSizing, spaced: Bool = false) -> some View {
        if !keys.isEmpty {
            HStack(spacing: spaced ? sizing.buttonSize + sizing.spacing * 2 : sizing.spacing) {
                ForEach(keys, id: \.input) { key in
                    control(key, size: sizing.buttonSize)
                }
            }
        }
    }

    private func control(_ key: NativeTouchGameKey, size: CGFloat, pill: Bool = false) -> some View {
        Group {
            if let symbol = key.symbol { Image(systemName: symbol) } else { Text(LocalizedStringKey(key.title)) }
        }
        .font(.callout.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .frame(width: pill ? max(66, size) : size, height: size)
        .background(.thinMaterial, in: Capsule())
        .foregroundStyle(touchMask & key.input.mask == 0 ? Color.primary : Color.accentColor)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: NativeTouchGameFrames.self, value:
                    NativeTouchGameHitTargets(frames: [key.input: geometry.frame(in: .named(touchSpace))]))
            }
        }
        .contentShape(Capsule())
        .accessibilityLabel(Text(LocalizedStringKey(key.title)))
        .accessibilityIdentifier("games.touch.\(key.input)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { Task { await runner.pulseTouchInput(key.input) } }
        .disabled(controlsDisabled)
    }
}

private struct NativeTouchGameFrames: PreferenceKey {
    static let defaultValue = NativeTouchGameHitTargets(frames: [:])

    static func reduce(value: inout NativeTouchGameHitTargets, nextValue: () -> NativeTouchGameHitTargets) {
        let targets = nextValue()
        value.frames.merge(targets.frames, uniquingKeysWith: { _, latest in latest })
        value.stickFrames.merge(targets.stickFrames, uniquingKeysWith: { _, latest in latest })
    }
}
#endif
