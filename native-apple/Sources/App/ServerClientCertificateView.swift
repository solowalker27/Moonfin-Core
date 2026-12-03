#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct ServerClientCertificateView: View {
    let origin: ServerClientCertificateOrigin
    @State private var choosesFile = false
    @State private var confirmsRemoval = false
    @State private var data: Data?
    @State private var filename: String?
    @State private var password = ""
    @State private var installed = false
    @State private var error: String?
    private let certificates = ServerClientCertificateStore.shared

    var body: some View {
        Form {
            Section {
                Text(origin.label)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("clientCertificate.origin")
                if installed {
                    Label("Client Certificate Installed", systemImage: "checkmark.circle")
                    Button("Remove Client Certificate", role: .destructive) { confirmsRemoval = true }
                }
            } header: {
                Text("Server")
            }
            Section {
                Button("Choose Certificate File", systemImage: "doc", action: { choosesFile = true })
                    .accessibilityIdentifier("clientCertificate.chooseFile")
                if let filename { Text(filename).foregroundStyle(.secondary) }
                SecureField("Certificate Password", text: $password)
                    .accessibilityIdentifier("clientCertificate.password")
                Button(installed ? "Replace Certificate" : "Save Certificate", action: save)
                    .disabled(data == nil)
                    .accessibilityIdentifier("clientCertificate.save")
            } footer: {
                Text("Choose a .p12 or .pfx file. Moonfin presents the certificate only to the HTTPS address above.")
            }
            if let error {
                Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            }
        }
        .navigationTitle("Client Certificate")
        .task { refresh() }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: allowedTypes, onCompletion: choose)
        .confirmationDialog("Remove this client certificate?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove", role: .destructive, action: remove)
        }
    }

    private var allowedTypes: [UTType] {
        [.pkcs12] + [UTType(filenameExtension: "pfx")].compactMap { $0 }
    }

    private func choose(_ result: Result<URL, any Error>) {
        error = nil
        data = nil
        filename = nil
        do {
            let url = try result.get()
            guard ["p12", "pfx"].contains(url.pathExtension.lowercased()) else {
                throw ServerClientCertificateError.invalidFile
            }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let limit = ServerClientCertificateStore.maximumFileSize
            let bytes = try handle.read(upToCount: limit + 1) ?? Data()
            guard !bytes.isEmpty else { throw ServerClientCertificateError.invalidFile }
            guard bytes.count <= limit else { throw ServerClientCertificateError.tooLarge }
            data = bytes
            filename = url.lastPathComponent
        } catch {
            show(error as? ServerClientCertificateError ?? .invalidFile)
        }
    }

    private func save() {
        guard let data else { return }
        do {
            try certificates.install(data, password: password, for: origin)
            self.data = nil
            filename = nil
            password = ""
            error = nil
            refresh()
        } catch {
            password = ""
            show(error as? ServerClientCertificateError ?? .secureStorage)
        }
    }

    private func refresh() {
        do { installed = try certificates.contains(origin) } catch { show(.secureStorage) }
    }

    private func remove() {
        do {
            try certificates.remove(for: origin)
            installed = false
            error = nil
        } catch {
            show(.secureStorage)
        }
    }

    private func show(_ error: ServerClientCertificateError) {
        self.error = error.localizedDescription
    }
}
#endif
