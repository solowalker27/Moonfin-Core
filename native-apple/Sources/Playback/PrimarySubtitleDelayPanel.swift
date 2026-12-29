import SwiftUI

struct SubtitleDelayPanel: View {
    enum Track {
        case primary, secondary

        var accessibilityPrefix: String {
            self == .primary ? "playback.primarySubtitleDelay" : "playback.secondarySubtitleDelay"
        }
    }

    @Binding var milliseconds: Int
    var track: Track = .primary
    let preview: () -> PrimarySubtitleCuePreview?
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Group {
                    if track == .primary { Text("Subtitle Delay") }
                    else { Text("Secondary Delay Adjustment") }
                }
                .font(.headline)
                Spacer()
                Text(delayLabel).monospacedDigit()
                    .accessibilityIdentifier("\(track.accessibilityPrefix).value")
                Button(action: dismiss) {
                    Label("Done", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: touchTargetSize, minHeight: touchTargetSize)
                }
                .accessibilityIdentifier("\(track.accessibilityPrefix).done")
            }
            HStack {
                #if os(tvOS)
                adjustment("Show 500 Milliseconds Earlier", symbol: "backward.end", delta: -500, id: "earlierLarge")
                #endif
                adjustment("Show Earlier", symbol: "minus.circle", delta: -100, id: "earlier")
                Spacer()
                Button {
                    milliseconds = 0
                } label: {
                    Text("Reset").frame(minWidth: touchTargetSize, minHeight: touchTargetSize)
                }
                .accessibilityIdentifier("\(track.accessibilityPrefix).reset")
                Spacer()
                adjustment("Show Later", symbol: "plus.circle", delta: 100, id: "later")
                #if os(tvOS)
                adjustment("Show 500 Milliseconds Later", symbol: "forward.end", delta: 500, id: "laterLarge")
                #endif
            }
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                if let preview = preview() {
                    SubtitleCueRuler(preview: preview, accessibilityID: "\(track.accessibilityPrefix).timeline")
                }
            }
        }
        .buttonStyle(.bordered)
        .padding()
        #if os(tvOS)
        .frame(maxWidth: 780)
        #else
        .frame(maxWidth: 520)
        #endif
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private var touchTargetSize: CGFloat? {
        #if os(iOS)
        track == .secondary ? 44 : nil
        #else
        nil
        #endif
    }

    private var delayLabel: String {
        (milliseconds > 0 ? "+" : "") + "\(milliseconds) ms"
    }

    private func adjustment(_ title: LocalizedStringKey, symbol: String, delta: Int, id: String) -> some View {
        Button {
            let (offset, overflow) = milliseconds.addingReportingOverflow(delta)
            if !overflow { milliseconds = offset }
        } label: {
            Label((delta > 0 ? "+" : "") + "\(delta) ms", systemImage: symbol)
                .frame(minWidth: touchTargetSize, minHeight: touchTargetSize)
        }
        .disabled(track == .secondary && (delta < 0 ? milliseconds <= -SecondarySubtitleRules.maximumDelayMilliseconds
                                                    : milliseconds >= SecondarySubtitleRules.maximumDelayMilliseconds))
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("\(track.accessibilityPrefix).\(id)")
    }
}

private struct SubtitleCueRuler: View {
    let preview: PrimarySubtitleCuePreview
    let accessibilityID: String

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(timestamp(preview.start))
                Spacer()
                Text(timestamp(preview.start + PrimarySubtitleCuePreview.duration))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.2))
                    ForEach(Array(preview.bars.enumerated()), id: \.offset) { _, bar in
                        Text(bar.text)
                            .font(.caption)
                            .lineLimit(1)
                            .padding(.horizontal, 4)
                            .frame(width: bar.width * width, height: 24, alignment: .leading)
                            .background(bar.active ? Color.accentColor.opacity(0.8) : .white.opacity(0.13),
                                        in: RoundedRectangle(cornerRadius: 4))
                            .clipped()
                            .offset(x: bar.left * width)
                    }
                    Rectangle()
                        .fill(.white)
                        .frame(width: 2)
                        .offset(x: max(0, min(width - 2, preview.playhead * width - 1)))
                }
                .clipped()
            }
            .frame(height: 30)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Subtitle Cue Timeline")
        .accessibilityValue(preview.bars.first(where: \.active)?.text ?? "")
        .accessibilityIdentifier(accessibilityID)
    }

    private func timestamp(_ value: Double) -> String {
        Duration.seconds(value).formatted(.time(pattern: .minuteSecond))
    }
}


#if os(iOS)
struct IPhonePrimarySubtitleAppearancePanel: View {
    let appearance: CaptionAppearance
    let edit: (JellyfinIPhoneCaptionProfiles.LiveEdit) -> Void
    let dismiss: () -> Void

    private let identifier = "playback.primarySubtitleAppearance"

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Subtitle Appearance").font(.headline)
                Spacer()
                Button(action: dismiss) {
                    Label("Done", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityIdentifier("\(identifier).done")
            }

            let size = appearance.renderedTextSize
            row("Subtitle Size", value: Text(size, format: .number.precision(.fractionLength(0...1))),
                id: "size", current: size, range: CaptionAppearance.minimumTextSize...CaptionAppearance.maximumTextSize,
                step: 2) { edit(.size($0)) }

            let offset = appearance.renderedOffset
            row("Vertical Offset", value: Text(offset, format: .percent.precision(.fractionLength(0))),
                id: "offset", current: offset, range: 0...CaptionAppearance.maximumVerticalOffset,
                step: 0.02) { edit(.verticalOffset(($0 * 100).rounded() / 100)) }
        }
        .buttonStyle(.bordered)
        .padding()
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private func row(_ title: LocalizedStringKey, value: Text, id: String, current: Double,
                     range: ClosedRange<Double>, step: Double, adjust: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                value.monospacedDigit()
                    .accessibilityIdentifier("\(identifier).\(id).value")
            }
            Spacer()
            Button { adjust(max(range.lowerBound, current - step)) } label: {
                Label("Decrease", systemImage: "minus")
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(current <= range.lowerBound)
            .accessibilityIdentifier("\(identifier).\(id).decrease")
            Button { adjust(min(range.upperBound, current + step)) } label: {
                Label("Increase", systemImage: "plus")
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(current >= range.upperBound)
            .accessibilityIdentifier("\(identifier).\(id).increase")
        }
        .accessibilityElement(children: .contain)
    }
}
#endif
