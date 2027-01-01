import SwiftUI

/// The Immich server, its API key, and the album to show (Settings → Photo Slideshow).
struct ImmichSection: View {
    @ObservedObject private var settings = VisualizerSettings.shared
    @State private var key = ImmichKey.savedKey()
    @State private var albums: [PhotoAlbum] = []
    @State private var note: String?
    @State private var connecting = false

    private var immich: ImmichKey? {
        settings.immichAddress.isEmpty || key.isEmpty ? nil : ImmichKey(url: settings.immichAddress, key: key)
    }

    var body: some View {
        Section {
            TextField("https://immich.example.com", text: $settings.immichAddress)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("API key", text: $key)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Picker("Album", selection: $settings.immichAlbum) {
                Text("All Photos").tag(String?.none)
                // (Until they've loaded, or if it has gone.)
                if let id = settings.immichAlbum, !albums.contains(where: { $0.id == id }) {
                    Text("Chosen Album").tag(String?.some(id))
                }
                ForEach(albums) { Text($0.name).tag(String?.some($0.id)) }
            }
            if connecting {
                HStack { Text("Connecting…"); Spacer(); ProgressView() }
            } else if let note {
                Text(note).font(.callout).foregroundStyle(.red)
            }
        } header: {
            Text("Immich")
        } footer: {
            Text("Make a key in Immich under Account Settings → API Keys, with only asset.read, asset.view and album.read, so it can't change anything. It's kept in the iPhone's Keychain, and Veyra only connects over https.")
        }
        .onChange(of: key) { _, new in ImmichKey.save(key: new) }
        .onChange(of: settings.immichAddress) { settings.immichAlbum = nil }
        // Looked up again a moment after the typing stops.
        .task(id: immich) {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await load()
        }
    }

    private func load() async {
        albums = []
        note = nil
        guard let immich else { return }
        connecting = true
        defer { connecting = false }
        do {
            albums = try await EngineMusicService.shared.immichAlbums(immich)
        } catch {
            note = error.localizedDescription
        }
    }
}
