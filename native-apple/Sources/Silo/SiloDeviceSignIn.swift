import CoreImage.CIFilterBuiltins
import Foundation
import SwiftUI

struct SiloDeviceChallenge: Sendable {
    let id: UUID
    let secret: String
    let displayCode: String
    let verificationURL: URL?
    var expiresAt: Date
    var interval: TimeInterval
    let supportsCancel: Bool

    static func digits(_ input: String) -> String? {
        let cleaned = input.filter { $0 != "-" && !$0.isWhitespace }
        guard cleaned.utf8.count == 8, cleaned.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return cleaned
    }

    static func pollInterval(_ interval: TimeInterval?) -> TimeInterval {
        max(1, interval ?? 3)
    }
}

enum SiloDeviceCodePoll: Sendable {
    case pending(SiloDeviceChallenge, opened: Bool)
    case approved(SiloAccount)
}

struct SiloDeviceCodeSection: View {
    let challenge: SiloDeviceChallenge
    let opened: Bool
    let cancel: () -> Void
    @State private var qrCode: CGImage?

    var body: some View {
        Section("Sign In with a Code") {
            Text(challenge.displayCode)
                .font(.largeTitle.monospacedDigit().bold())
                .accessibilityIdentifier("silo.deviceCode")
            Text(opened ? "Approve the sign-in on your other device." : "Open the Silo approval page on another device and enter this code.")
                .foregroundStyle(.secondary)
            if let link = challenge.verificationURL {
                if let qrCode {
                    Image(decorative: qrCode, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 140, height: 140)
                        .padding(10)
                        .background(.white)
                        .accessibilityHidden(true)
                }
                Link("Open Approval Page", destination: link)
                    .accessibilityIdentifier("silo.deviceCode.link")
            }
            LabeledContent("Expires") {
                Text(challenge.expiresAt, style: .timer).monospacedDigit()
            }
            ProgressView("Waiting for Approval…")
            Button("Cancel Code", role: .cancel, action: cancel)
        }
        .task(id: challenge.verificationURL) {
            guard let url = challenge.verificationURL else { return }
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(url.absoluteString.utf8)
            if let output = filter.outputImage {
                qrCode = CIContext().createCGImage(output, from: output.extent)
            }
        }
    }
}

struct SiloApproveDeviceView: View {
    let client: SiloClient

    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var approvalTask: Task<Void, Never>?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Eight-Digit Code", text: $code)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("silo.device.approveCode")
                    Button("Approve Device", systemImage: "checkmark.circle", action: approve)
                        .disabled(SiloDeviceChallenge.digits(code) == nil || approvalTask != nil)
                } footer: {
                    Text("Enter the code shown on the device you’re signing in to.")
                }
                if let message { Text(message) }
            }
            .navigationTitle("Approve a Silo Device")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onDisappear { approvalTask?.cancel() }
    }

    private func approve() {
        message = nil
        approvalTask = Task {
            defer { approvalTask = nil }
            do {
                if try await client.approveDeviceSignIn(code) {
                    code = ""
                    message = "Device approved."
                } else {
                    message = "Silo couldn’t find a pending sign-in for this code."
                }
            } catch is CancellationError {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
