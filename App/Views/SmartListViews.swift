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
    @Environment(\.music) private var music
    @ObservedObject private var sync = SyncMonitor.shared
    @State private var editing: SmartListDraft?

    var body: some View {
        Loader(load: { try await music.smartLists() }, reloadKey: sync.revision) { lists in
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
    @Environment(\.music) private var music
    @State private var syncedId: Int?

    var body: some View {
        Loader(load: { try await music.smartPreview(list.rule) }) { preview in
            let source = PlaySource.cycle(Collection.smart(list.id))
            List {
                Section {
                    PlayButtons(songs: preview.songs, source: source)
                } footer: {
                    Text("\(preview.count) songs · about \(Format.bytes(preview.bytes)) to download")
                }
                SongRows(songs: preview.songs, source: source)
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

struct SmartListEditor: View {
    @StateObject private var model: SmartListEditorModel
    @Environment(\.dismiss) private var dismiss

    init(draft: SmartListDraft) {
        _model = StateObject(wrappedValue: SmartListEditorModel(listId: draft.listId, name: draft.name, rule: draft.rule))
    }

    var body: some View {
        Form {
            Section("Name") {
                TextField("e.g. 80s Rock", text: $model.name)
            }
            Section {
                Picker("Draw from", selection: $model.rule.list) {
                    Text("Whole library").tag(AlbumListType?.none)
                    ForEach([AlbumListType.newest, .frequent, .recent, .starred, .highest]) { t in
                        Text(t.title).tag(Optional(t))
                    }
                }
                Toggle("Only certain years", isOn: $model.useYears.animation())
                if model.useYears {
                    Stepper("From \(String(model.fromYear))", value: $model.fromYear, in: 1900...2100)
                    Stepper("To \(String(model.toYear))", value: $model.toYear, in: 1900...2100)
                    HStack {
                        ForEach([1960, 1970, 1980, 1990, 2000, 2010], id: \.self) { decade in
                            Button("\(String(decade).suffix(2))s") { model.setDecade(decade) }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                        }
                    }
                }
                Stepper("Up to \(model.rule.limit) songs", value: $model.rule.limit, in: 25...5000, step: 25)
            } footer: {
                Text("If more songs match than the limit, Veyra picks a sample and keeps the same songs from one sync to the next.")
            }
            Section {
                if model.genres.isEmpty {
                    ProgressView()
                } else {
                    ForEach(model.genres) { g in
                        Button {
                            model.toggle(genre: g.value)
                        } label: {
                            HStack {
                                Text(g.value).foregroundStyle(.primary)
                                Spacer()
                                Text("\(g.songCount ?? 0)").foregroundStyle(.secondary).font(.caption)
                                if model.selectedGenres.contains(g.value) {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Genres")
            } footer: {
                Text("Pick none for any genre. Combined tags count: “Rock” also finds songs tagged “Classic Rock; Rock; Pop”.")
            }
            Section {
                Button(model.previewing ? "Checking…" : "Check What Matches") { Task { await model.runPreview() } }
                    .disabled(model.previewing || !model.isValid)
                if let preview = model.preview {
                    Text("\(preview.count) songs · about \(Format.bytes(preview.bytes))")
                        .foregroundStyle(.secondary)
                }
                if model.isNew {
                    Toggle("Sync to this phone", isOn: $model.syncNow)
                }
            }
        }
        .navigationTitle(model.isNew ? "New Smart List" : "Edit Smart List")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }.disabled(!model.canSave)
            }
            if !model.isNew {
                ToolbarItem(placement: .bottomBar) {
                    Button("Delete Smart List", role: .destructive) {
                        Task {
                            if await model.delete() {
                                SyncMonitor.shared.changed()
                                dismiss()
                            }
                        }
                    }
                }
            }
        }
        .alert("Couldn't save", isPresented: .constant(model.error != nil)) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .task { await model.loadGenres() }
    }

    private func save() async {
        guard let id = await model.save() else { return }
        if model.isNew, model.syncNow {
            _ = try? await SyncMonitor.shared.add(kind: "smart", ref: String(id), name: model.name)
        } else {
            SyncMonitor.shared.changed()
            if !model.isNew { SyncMonitor.shared.start() }
        }
        dismiss()
    }
}
