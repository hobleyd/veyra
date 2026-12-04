import SwiftUI

struct SmartListDraft: Identifiable {
    var id = UUID()
    var listId: Int?
    var name: String
    var rule: SmartRule
}

/// Smart lists: decades, genres, recently added and your own. Each one is
/// looked up on the server again at every sync, so new music that fits
/// arrives by itself.
struct SmartListsView: View {
    @ObservedObject private var sync = SyncMonitor.shared
    @State private var editing: SmartListDraft?

    var body: some View {
        Loader(load: { try await Engine.shared.call("smart_lists", as: [SmartList].self) }, reloadKey: sync.revision) { lists in
            List {
                Section {
                    ForEach(lists) { list in
                        NavigationLink { SmartListView(list: list) } label: {
                            CollectionRow(title: list.name, subtitle: list.description, symbol: "wand.and.stars",
                                          synced: list.synced != nil)
                        }
                        .swipeActions {
                            Button("Edit", systemImage: "slider.horizontal.3") {
                                editing = SmartListDraft(listId: list.id, name: list.name, rule: list.rule)
                            }
                        }
                    }
                } footer: {
                    Text("Swipe a list to change it. Make one for any genre from Genres, or with +.")
                }
            }
        }
        .navigationTitle("Smart Lists")
        .toolbar {
            Button("New Smart List", systemImage: "plus") {
                editing = SmartListDraft(name: "", rule: SmartRule())
            }
        }
        .sheet(item: $editing) { draft in
            NavigationStack { SmartListEditor(draft: draft) }
        }
    }
}

/// A smart list's songs, fresh from the server, with a Sync toggle.
struct SmartListView: View {
    let list: SmartList
    @State private var syncedId: Int?

    var body: some View {
        Loader(load: { try await Engine.shared.call("smart_preview", ["rule": ruleJSON(list.rule)], as: SmartPreview.self) }) { preview in
            List {
                Section {
                    PlayButtons(songs: preview.songs)
                } footer: {
                    Text("\(preview.count) songs · about \(Format.bytes(preview.bytes)) to download")
                }
                ForEach(Array(preview.songs.enumerated()), id: \.offset) { i, s in
                    SongRow(song: s).onTapGesture { Player.shared.play(preview.songs, startAt: i) }
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle(list.name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SyncToggle(kind: "smart", ref: String(list.id), name: list.name, subtitle: list.description,
                           syncedId: $syncedId)
            }
        }
        .onAppear { syncedId = syncedId ?? list.synced }
    }
}

func ruleJSON(_ rule: SmartRule) -> [String: Any] {
    let data = (try? JSONEncoder().encode(rule)) ?? Data("{}".utf8)
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

struct SmartListEditor: View {
    @State var draft: SmartListDraft
    @Environment(\.dismiss) private var dismiss
    @State private var genres: [Genre] = []
    @State private var useYears = false
    @State private var fromYear = 1980
    @State private var toYear = 1989
    @State private var preview: SmartPreview?
    @State private var previewing = false
    @State private var error: String?
    @State private var syncNow = true

    private var selectedGenres: Set<String> { Set(draft.rule.genres ?? []) }

    var body: some View {
        Form {
            Section("Name") {
                TextField("e.g. 80s Rock", text: $draft.name)
            }
            Section {
                Picker("Draw from", selection: $draft.rule.list) {
                    Text("Whole library").tag(AlbumListType?.none)
                    ForEach([AlbumListType.newest, .frequent, .recent, .starred, .highest]) { t in
                        Text(t.title).tag(Optional(t))
                    }
                }
                Toggle("Only certain years", isOn: $useYears.animation())
                if useYears {
                    Stepper("From \(String(fromYear))", value: $fromYear, in: 1900...2100)
                    Stepper("To \(String(toYear))", value: $toYear, in: 1900...2100)
                    HStack {
                        ForEach([1960, 1970, 1980, 1990, 2000, 2010], id: \.self) { decade in
                            Button("\(String(decade).suffix(2))s") {
                                fromYear = decade
                                toYear = decade + 9
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
                Stepper("Up to \(draft.rule.limit) songs", value: $draft.rule.limit, in: 25...5000, step: 25)
            } footer: {
                Text("If more songs match than the limit, Veyra picks a sample and keeps the same songs from one sync to the next.")
            }
            Section {
                if genres.isEmpty {
                    ProgressView()
                } else {
                    ForEach(genres) { g in
                        Button {
                            var set = selectedGenres
                            if set.contains(g.value) { set.remove(g.value) } else { set.insert(g.value) }
                            draft.rule.genres = set.isEmpty ? nil : genres.map(\.value).filter(set.contains)
                        } label: {
                            HStack {
                                Text(g.value).foregroundStyle(.primary)
                                Spacer()
                                Text("\(g.songCount ?? 0)").foregroundStyle(.secondary).font(.caption)
                                if selectedGenres.contains(g.value) {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Genres")
            } footer: {
                Text("Pick none for any genre. Tags vary, so “Rock” may also need “Classic Rock” or “Hard Rock”.")
            }
            Section {
                Button(previewing ? "Checking…" : "Check What Matches") { Task { await runPreview() } }
                    .disabled(previewing || !isValid)
                if let preview {
                    Text("\(preview.count) songs · about \(Format.bytes(preview.bytes))")
                        .foregroundStyle(.secondary)
                }
                if draft.listId == nil {
                    Toggle("Sync to this phone", isOn: $syncNow)
                }
            }
        }
        .navigationTitle(draft.listId == nil ? "New Smart List" : "Edit Smart List")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }.disabled(!isValid || draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let id = draft.listId {
                ToolbarItem(placement: .bottomBar) {
                    Button("Delete Smart List", role: .destructive) {
                        Task {
                            try? await Engine.shared.run("smart_delete", ["id": id])
                            SyncMonitor.shared.changed()
                            dismiss()
                        }
                    }
                }
            }
        }
        .alert("Couldn't save", isPresented: .constant(error != nil)) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .task {
            if let y = draft.rule.fromYear { fromYear = y; useYears = true }
            if let y = draft.rule.toYear { toYear = y; useYears = true }
            genres = (try? await Engine.shared.call("genres", as: [Genre].self)) ?? []
        }
    }

    private var finalRule: SmartRule {
        var r = draft.rule
        r.fromYear = useYears ? min(fromYear, toYear) : nil
        r.toYear = useYears ? max(fromYear, toYear) : nil
        if r.genres?.isEmpty == true { r.genres = nil }
        return r
    }

    private var isValid: Bool {
        let r = finalRule
        return r.list != nil || r.fromYear != nil || !(r.genres ?? []).isEmpty
    }

    private func runPreview() async {
        previewing = true
        defer { previewing = false }
        do {
            preview = try await Engine.shared.call("smart_preview", ["rule": ruleJSON(finalRule)], as: SmartPreview.self)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        do {
            var args: [String: Any] = ["name": draft.name, "rule": ruleJSON(finalRule)]
            if let id = draft.listId { args["id"] = id }
            let id = try await Engine.shared.call("smart_save", args, as: Int.self)
            if draft.listId == nil, syncNow {
                _ = try await SyncMonitor.shared.add(kind: "smart", ref: String(id), name: draft.name)
            } else {
                SyncMonitor.shared.changed()
                if draft.listId != nil { SyncMonitor.shared.start() }
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
