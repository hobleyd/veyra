import SwiftUI

struct SettingsView: View {
    @StateObject private var model = SettingsModel()
    @ObservedObject private var player = Player.shared

    var body: some View {
        Form {
            Section {
                TextField("Server address", text: $model.server.url)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Username", text: $model.server.username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $model.server.password)
                    .textContentType(.password)
            } header: {
                Text("AirSonic server")
            } footer: {
                Text("The password is kept in the iPhone's Keychain and never sent: Veyra signs in with a token made from it.")
            }

            Section {
                Button {
                    Task {
                        await model.saveAndTest()
                        SyncMonitor.shared.changed()
                    }
                } label: {
                    HStack {
                        Text(model.hasChanges ? "Save and Test" : "Test Connection")
                        Spacer()
                        if model.testing { ProgressView() }
                    }
                }
                .disabled(!model.canTest)
                if let result = model.result {
                    Label(result.message, systemImage: result.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(result.ok ? .green : .red)
                        .font(.callout)
                }
            }

            Section {
                Toggle("Same Loudness for Every Song", isOn: Binding(
                    get: { player.levelling },
                    set: { player.setLevelling($0) }
                ))
            } header: {
                Text("Playback")
            } footer: {
                Text("Veyra measures each downloaded song once and plays them all at the same loudness, so a quiet 1970s recording sits level with a loud modern one. A limiter catches the peaks of quiet songs that are turned up. Songs streamed without being synced play at their own level.")
            }

            Section {
                NavigationLink("Photo Slideshow") { VisualizerSettingsView() }
            } footer: {
                Text("Your photos, full screen, with effects that move to the music.")
            }

            Section {
                Picker("Download quality", selection: Binding(
                    get: { model.maxBitrate },
                    set: { rate in Task { await model.setMaxBitrate(rate) } }
                )) {
                    ForEach(SettingsModel.bitrates, id: \.self) { rate in
                        Text(rate == 0 ? "Original" : "\(rate) kbps").tag(rate)
                    }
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
        .task { await model.load() }
    }
}
