import SwiftUI

struct PrimarySubtitleDelayPanel: View {
    let session: NativePlayerSession
    let dismiss: () -> Void

    private var milliseconds: Int { session.primarySubtitleDelayMilliseconds }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Subtitle Delay").font(.headline)
                Spacer()
                Text(delayLabel).monospacedDigit()
                    .accessibilityIdentifier("playback.primarySubtitleDelay.value")
                Button("Done", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("playback.primarySubtitleDelay.done")
            }
            HStack {
                #if os(tvOS)
                adjustment("Show 500 Milliseconds Earlier", symbol: "backward.end", delta: -500, id: "earlierLarge")
                #endif
                adjustment("Show Earlier", symbol: "minus.circle", delta: -100, id: "earlier")
                Spacer()
                Button("Reset") { session.setPrimarySubtitleDelay(0) }
                    .accessibilityIdentifier("playback.primarySubtitleDelay.reset")
                Spacer()
                adjustment("Show Later", symbol: "plus.circle", delta: 100, id: "later")
                #if os(tvOS)
                adjustment("Show 500 Milliseconds Later", symbol: "forward.end", delta: 500, id: "laterLarge")
                #endif
            }
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                if let preview = session.primarySubtitlePreview {
                    PrimarySubtitleCueRuler(preview: preview)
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

    private var delayLabel: String {
        (milliseconds > 0 ? "+" : "") + "\(milliseconds) ms"
    }

    private func adjustment(_ title: LocalizedStringKey, symbol: String, delta: Int, id: String) -> some View {
        Button {
            let (offset, overflow) = milliseconds.addingReportingOverflow(delta)
            if !overflow { session.setPrimarySubtitleDelay(offset) }
        } label: {
            Label((delta > 0 ? "+" : "") + "\(delta) ms", systemImage: symbol)
        }
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("playback.primarySubtitleDelay.\(id)")
    }
}

private struct PrimarySubtitleCueRuler: View {
    let preview: PrimarySubtitleCuePreview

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
        .accessibilityIdentifier("playback.primarySubtitleDelay.timeline")
    }

    private func timestamp(_ value: Double) -> String {
        Duration.seconds(value).formatted(.time(pattern: .minuteSecond))
    }
}
