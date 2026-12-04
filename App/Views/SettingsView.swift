import SwiftUI

struct SettingsView: View {
    @State private var server = ServerSettings.load()
    @State private var saved = ServerSettings.load()
    @State private var testing = false
    @State private var result: (ok: Bool, message: String)?
    @State private var maxBitrate = 0

    private let bitrates = [0, 320, 256, 192, 128]

    var body: some View {
        Form {
            Section {
                TextField("Server address", text: $server.url)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Username", text: $server.username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $server.password)
                    .textContentType(.password)
            } header: {
                Text("AirSonic server")
            } footer: {
                Text("The password is kept in the iPhone's Keychain and never sent: Veyra signs in with a token made from it.")
            }

            Section {
                Button {
                    Task { await saveAndTest() }
                } label: {
                    HStack {
                        Text(server == saved ? "Test Connection" : "Save and Test")
                        Spacer()
                        if testing { ProgressView() }
                    }
                }
                .disabled(!server.isComplete || testing)
                if let result {
                    Label(result.message, systemImage: result.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(result.ok ? .green : .red)
                        .font(.callout)
                }
            }

            Section {
                Picker("Download quality", selection: $maxBitrate) {
                    ForEach(bitrates, id: \.self) { rate in
                        Text(rate == 0 ? "Original" : "\(rate) kbps").tag(rate)
                    }
                }
                .onChange(of: maxBitrate) { _, rate in
                    Task { try? await Engine.shared.run("set_max_bitrate", ["maxBitrate": rate]) }
                }
            } header: {
                Text("Downloads")
            } footer: {
                Text("Original keeps the files as they are on the server (FLAC stays FLAC). A lower setting asks AirSonic to convert to MP3, which takes much less space; it applies to songs downloaded from now on. Formats the iPhone can't play (Ogg, Opus, WMA…) are always converted.")
            }

            Section("About") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")
                LabeledContent("Build", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?")
            }
        }
        .navigationTitle("Settings")
        .task {
            if let s = try? await Engine.shared.call("settings", as: EngineSettings.self) {
                maxBitrate = s.maxBitrate
            }
        }
    }

    private func saveAndTest() async {
        testing = true
        defer { testing = false }
        server.url = server.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !server.url.contains("://") { server.url = "https://" + server.url }
        server.save()
        saved = server
        Engine.shared.configure(from: server)
        do {
            let ping = try await Engine.shared.call("ping", as: Ping.self)
            result = (true, "Connected (Subsonic API \(ping.version))")
            SyncMonitor.shared.changed()
        } catch {
            result = (false, error.localizedDescription)
        }
    }
}
