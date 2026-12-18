import LinkPresentation
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var model: UpdaterModel
    @State private var importing = false
    @State private var sharedConfig: ShareItem?
    @State private var code = ""
    @State private var configError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("Installed")
                        Spacer()
                        Text(model.installedVersion ?? "unknown").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("On GitHub")
                        Spacer()
                        Text(model.release?.version ?? "not checked").foregroundStyle(.secondary)
                    }
                    Button("Check for update") { Task { await model.check() } }
                        .disabled(model.busy)
                }

                Section("1 · Pairing file") {
                    Label(model.hasPairing ? "Saved" : "Missing",
                          systemImage: model.hasPairing ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(model.hasPairing ? .green : .orange)
                    Button(model.hasPairing ? "Replace pairing.plist" : "Choose pairing.plist") { importing = true }
                    Text("The same pairing.plist Ghosted uses (Ghosted Setup on Windows makes it).")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section("2 · WireGuard tunnel") {
                    Label(model.tunnelUp ? "Connected" : "Not connected",
                          systemImage: model.tunnelUp ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(model.tunnelUp ? .green : .orange)
                    Text(model.tunnelText).font(.footnote).foregroundStyle(.secondary)
                    Button("Share this app's WireGuard config") {
                        do { sharedConfig = ShareItem(url: try model.wireGuardConfigURL()) }
                        catch { configError = error.localizedDescription }
                    }
                    if let configError { Text(configError).font(.footnote).foregroundStyle(.red) }
                    Text("Import it into the WireGuard app as its own tunnel, turn that tunnel on, then come back here. Ghosted's tunnel and this one can't be on together, and Wi-Fi must be on.")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section("3 · Apple ID") {
                    TextField("Apple ID", text: $model.appleID)
                        .textContentType(.username).keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $model.password).textContentType(.password)
                    Text("Used only to sign Ghosted with your free developer certificate. Not stored.")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section {
                    Button {
                        Task { await model.install() }
                    } label: {
                        HStack {
                            Text(model.upToDate ? "Reinstall \(model.release?.version ?? "")" : "Install latest Ghosted")
                                .bold()
                            Spacer()
                            if model.busy { ProgressView() }
                        }
                    }
                    .disabled(model.busy)
                    if let progress = model.progress { ProgressView(value: progress) }
                    Text(model.message)
                        .font(.footnote)
                        .foregroundStyle(model.phase == .failed ? .red : .secondary)
                }

                if !model.log.isEmpty {
                    Section("Log") {
                        ForEach(Array(model.log.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.caption.monospaced())
                        }
                    }
                }
            }
            .navigationTitle("Ghosted Updater")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { model.importPairing(from: url) }
        }
        .sheet(item: $sharedConfig) { item in ActivitySheet(url: item.url) }
        .alert("Apple verification code", isPresented: Binding(get: { model.codePrompt != nil }, set: { _ in })) {
            TextField("6-digit code", text: $code).keyboardType(.numberPad)
            Button("Submit") { model.submitCode(code); code = "" }
            Button("Cancel", role: .cancel) { model.submitCode(nil); code = "" }
        } message: {
            Text(model.codePrompt?.lastError.map { "That code didn't work (\($0)). Try again." }
                 ?? "Apple sent a code to your other devices.")
        }
        .task { await model.check() }
    }
}

struct ShareItem: Identifiable { let id = UUID(); let url: URL }

/// The system share sheet, with an item that names its own type so it opens at once for a ".conf"
/// file (a bare URL made Ghosted's own sheet hang on a spinner).
struct ActivitySheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [ConfigItem(url: url)], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private final class ConfigItem: NSObject, UIActivityItemSource {
    private let url: URL
    init(url: URL) { self.url = url }

    func activityViewControllerPlaceholderItem(_ c: UIActivityViewController) -> Any { url }
    func activityViewController(_ c: UIActivityViewController, itemForActivityType t: UIActivity.ActivityType?) -> Any? { url }
    func activityViewController(_ c: UIActivityViewController, dataTypeIdentifierForActivityType t: UIActivity.ActivityType?) -> String { "public.data" }
    func activityViewControllerLinkMetadata(_ c: UIActivityViewController) -> LPLinkMetadata? {
        let m = LPLinkMetadata()
        m.title = "Ghosted Updater WireGuard config"
        m.originalURL = url
        m.url = url
        return m
    }
}
