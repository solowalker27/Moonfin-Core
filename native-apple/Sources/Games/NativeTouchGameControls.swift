#if os(iOS)
import SwiftUI

struct NativeTouchGameControls<Picture: View>: View {
    let runner: NativeGameRunner
    let preset: NativeTouchGamePreset
    let controlsDisabled: Bool
    @ViewBuilder let picture: () -> Picture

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
                        systemControls(sizing)
                    }
                case .besidePicture:
                    HStack(spacing: sizing.spacing) {
                        directionalControls(sizing)
                        VStack(spacing: 8) {
                            picture()
                            systemControls(sizing)
                        }
                        faceControls(sizing)
                    }
                }
            }
            .padding(.bottom, sizing.spacing)
            .onChange(of: sizing.placement) {
                Task { await runner.clearTouchInputs() }
            }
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
        .contentShape(Capsule())
        .onLongPressGesture(minimumDuration: 0, maximumDistance: 18, perform: {}) { pressed in
            Task { try? await runner.setInput(key.input, pressed: pressed) }
        }
        .accessibilityLabel(Text(LocalizedStringKey(key.title)))
        .accessibilityIdentifier("games.touch.\(key.input)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { Task { await runner.pulseTouchInput(key.input) } }
        .disabled(controlsDisabled)
    }
}
#endif
