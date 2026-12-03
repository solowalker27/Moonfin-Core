import SwiftUI

struct SeerrDownloadProgressView: View {
    let progress: SeerrDownloadProgress
    let quality: SeerrRequestQuality

    var body: some View {
        let percent = "\(progress.percent)%"
        let accessibilityTitle = "\(quality.title) Download Progress"
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent("\(quality.title) · \(progress.state.title)", value: percent)
                .font(.subheadline)
            ProgressView(value: progress.fraction)
                .tint(progress.state == .stalled || progress.state == .failed ? .orange : .accentColor)
            if progress.totalBytes > 0 || progress.timeLeft != nil {
                HStack {
                    if progress.totalBytes > 0 {
                        let downloaded = ByteCountFormatter.string(fromByteCount: progress.downloadedBytes, countStyle: .file)
                        let total = ByteCountFormatter.string(fromByteCount: progress.totalBytes, countStyle: .file)
                        Text("\(downloaded) of \(total)")
                    }
                    Spacer()
                    if let seconds = progress.timeLeft {
                        Text(Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes, .seconds],
                                                                       width: .abbreviated, maximumUnitCount: 2)))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(percent)
        .accessibilityHint(progress.state.title)
        .accessibilityIdentifier("seerr.download.\(quality.rawValue)")
    }
}
