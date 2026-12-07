#if os(iOS)
import SwiftUI

struct DownloadStorageRow: View {
    let summary: DownloadLibrary.StorageSummary

    private var label: String {
        switch summary.itemCount {
        case 0: String(localized: "Storage Used")
        case 1: String(localized: "Storage Used, 1 item")
        default: String(localized: "Storage Used, \(summary.itemCount) items")
        }
    }

    var body: some View {
        let size = summary.totalBytes.formatted(.byteCount(style: .file))
        LabeledContent {
            Text(size)
        } label: {
            Label(label, systemImage: "internaldrive")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(size)
        .accessibilityIdentifier("downloads.storage.summary")
    }
}

struct ActiveDownloadsView: View {
    let library: DownloadLibrary
    let accountID: String

    var body: some View {
        let transfers = library.transferIDs(for: accountID)
        List(transfers, id: \.self) { id in
            let title = library.transfers[id, default: "Downloading"]
            HStack {
                if library.isQueued(id, accountID: accountID) {
                    VStack(alignment: .leading) {
                        Text(title)
                        Text("Queued").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                } else if let progress = library.downloadProgress(for: id, accountID: accountID), let fraction = progress.fraction {
                    VStack(alignment: .leading, spacing: 5) {
                        ProgressView(value: fraction) { Text(title) }
                        if let subtitle = statusLine(for: progress) {
                            Text(subtitle)
                                .font(.caption).foregroundStyle(.secondary)
                                .accessibilityIdentifier("downloads.active.transfer-status")
                        }
                    }
                } else {
                    ProgressView()
                    Text(title)
                    Spacer()
                }
                Button("Cancel", systemImage: "xmark.circle", role: .destructive) {
                    library.cancel(id, for: accountID)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Cancel \(title)"))
            }
        }
        .overlay {
            if transfers.isEmpty {
                ContentUnavailableView("Nothing Downloading Right Now", systemImage: "arrow.down.circle")
                    .accessibilityIdentifier("downloads.active.empty")
            }
        }
        .navigationTitle("Active Downloads")
        .toolbar {
            if !transfers.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel All", role: .destructive) {
                        library.cancelAllTransfers(for: accountID)
                    }
                    .accessibilityIdentifier("downloads.active.cancel-all")
                }
            }
        }
    }

    private func statusLine(for progress: DownloadTransferProgress) -> String? {
        guard progress.receivedBytes > 0, let total = progress.totalBytes else { return nil }
        let received = progress.receivedBytes.formatted(.byteCount(style: .file))
        let expected = total.formatted(.byteCount(style: .file))
        var parts = [String(localized: "\(received) of \(expected)")]
        if let bytesPerSecond = progress.bytesPerSecond {
            let speed = bytesPerSecond.formatted(.byteCount(style: .file))
            parts.append(String(localized: "\(speed)/s"))
        }
        if let seconds = progress.etaSeconds {
            let time = Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds],
                                                                  width: .abbreviated, maximumUnitCount: 2))
            parts.append(String(localized: "\(time) remaining"))
        }
        return parts.joined(separator: " · ")
    }
}
#endif
