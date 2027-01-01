import SwiftUI

/// Signing in to Jellyfin, or the album to show (Settings → Photo Slideshow).
struct JellyfinSection: View {
    @ObservedObject private var account = JellyfinAccount.shared
    @ObservedObject private var settings = VisualizerSettings.shared
    @State private var albums: [JellyfinAlbum] = []
    @State private var problem: String?

    var body: some View {
        Section {
            if let login = account.login {
                LabeledContent("Signed in as", value: login.user)
                Picker("Album", selection: $settings.jellyfinAlbum) {
                    Text("All Photos").tag(String?.none)
                    // (Until they've loaded, or if it has gone.)
                    if let id = settings.jellyfinAlbum, !albums.contains(where: { $0.id == id }) {
                        Text("Chosen Album").tag(String?.some(id))
                    }
                    ForEach(albums) { Text($0.name).tag(String?.some($0.id)) }
                }
                Button("Sign Out", role: .destructive) {
                    settings.jellyfinAlbum = nil
                    Task { await account.signOut() }
                }
            } else if let code = account.code {
                LabeledContent("Code") { Text(code).font(.title2.monospaced()).textSelection(.enabled) }
                Button("Copy Code") { UIPasteboard.general.string = code }
                Button("Cancel", role: .cancel) { account.cancel() }
            } else {
                TextField("https://jellyfin.example.com", text: $settings.jellyfinAddress)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    settings.jellyfinAlbum = nil
                    Task { await account.signIn(to: settings.jellyfinAddress) }
                } label: {
                    HStack {
                        Text("Sign In")
                        Spacer()
                        if account.connecting { ProgressView() }
                    }
                }
                .disabled(settings.jellyfinAddress.isEmpty || account.connecting)
            }
            if let note = account.note ?? problem { Text(note).font(.callout).foregroundStyle(.red) }
        } header: {
            Text("Jellyfin")
        } footer: {
            if account.code != nil {
                Text("Where you're already signed in to Jellyfin, open Settings → Quick Connect and enter this code.")
            } else {
                Text("Veyra signs in with a code you approve in Jellyfin, so it never sees your password, and only connects over https. The login is kept in the iPhone's Keychain. It's safest to approve it from a user that can only see your photos.")
            }
        }
        .task(id: account.login) { await load() }
    }

    private func load() async {
        albums = []
        problem = nil
        guard let login = account.login else { return }
        do {
            albums = try await account.service.jellyfinAlbums(login)
        } catch {
            account.failed(error, with: login)
            if account.login != nil { problem = error.localizedDescription }
        }
    }
}
