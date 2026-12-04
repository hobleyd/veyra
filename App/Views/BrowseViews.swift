import SwiftUI

/// The AirSonic server: browse, play (streamed) and pick what to sync.
struct BrowseView: View {
    @State private var query = ""
    @State private var results: SearchResults?
    @State private var searchError: String?

    var body: some View {
        List {
            if !query.isEmpty {
                searchSection
            } else {
                Section {
                    NavigationLink { ServerArtistsView() } label: { Label("Artists", systemImage: "music.mic") }
                    NavigationLink { ServerAlbumListView(type: .alphabeticalByName) } label: {
                        Label("Albums", systemImage: "square.stack")
                    }
                    NavigationLink { ServerPlaylistsView() } label: { Label("Playlists", systemImage: "music.note.list") }
                    NavigationLink { SmartListsView() } label: { Label("Smart Lists", systemImage: "wand.and.stars") }
                    NavigationLink { GenresView() } label: { Label("Genres", systemImage: "guitars") }
                }
                Section("Albums") {
                    ForEach([AlbumListType.newest, .recent, .frequent, .starred, .random]) { type in
                        NavigationLink(type.title) { ServerAlbumListView(type: type) }
                    }
                }
            }
        }
        .navigationTitle("Server")
        .searchable(text: $query, prompt: "Artists, albums, songs")
        .task(id: query) {
            guard !query.isEmpty else { results = nil; return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            do {
                results = try await Engine.shared.call("search", ["query": query], as: SearchResults.self)
                searchError = nil
            } catch {
                searchError = error.localizedDescription
            }
        }
    }

    @ViewBuilder private var searchSection: some View {
        if let searchError {
            Text(searchError).foregroundStyle(.secondary)
        } else if let r = results {
            if !r.artists.isEmpty {
                Section("Artists") {
                    ForEach(r.artists) { a in
                        NavigationLink { ServerArtistView(artist: a) } label: {
                            CollectionRow(title: a.name, coverPath: a.coverPath, coverUrl: a.coverUrl,
                                          symbol: "music.mic", synced: a.synced != nil)
                        }
                    }
                }
            }
            if !r.albums.isEmpty {
                Section("Albums") {
                    ForEach(r.albums) { a in
                        NavigationLink { ServerAlbumView(album: a) } label: {
                            CollectionRow(title: a.name, subtitle: a.artist, coverPath: a.coverPath,
                                          coverUrl: a.coverUrl, synced: a.synced != nil)
                        }
                    }
                }
            }
            if !r.songs.isEmpty {
                Section("Songs") {
                    ForEach(Array(r.songs.enumerated()), id: \.offset) { i, s in
                        SongRow(song: s).onTapGesture { Player.shared.play(r.songs, startAt: i) }
                    }
                }
            }
            if r.artists.isEmpty && r.albums.isEmpty && r.songs.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }
}

struct ServerArtistsView: View {
    @State private var filter = ""
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await Engine.shared.call("artists", as: [Artist].self) }, reloadKey: sync.revision) { artists in
            let shown = filter.isEmpty ? artists : artists.filter { $0.name.localizedCaseInsensitiveContains(filter) }
            List(shown) { a in
                NavigationLink { ServerArtistView(artist: a) } label: {
                    CollectionRow(title: a.name, subtitle: a.albumCount.map { "\($0) albums" },
                                  coverPath: a.coverPath, coverUrl: a.coverUrl, symbol: "music.mic", synced: a.synced != nil)
                }
            }
            .listStyle(.plain)
            .searchable(text: $filter, prompt: "Filter artists")
        }
        .navigationTitle("Artists")
    }
}

struct ServerArtistView: View {
    let artist: Artist
    @State private var syncedId: Int?
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await Engine.shared.call("artist", ["id": artist.id], as: ArtistDetail.self) },
               reloadKey: sync.revision) { detail in
            List(detail.albums) { a in
                NavigationLink { ServerAlbumView(album: a) } label: {
                    CollectionRow(title: a.name, subtitle: [a.year.map(String.init), a.songCount.map { "\($0) songs" }]
                                    .compactMap { $0 }.joined(separator: " · "),
                                  coverPath: a.coverPath, coverUrl: a.coverUrl, synced: a.synced != nil || syncedId != nil)
                }
            }
            .listStyle(.plain)
            .onAppear { syncedId = detail.artist.synced }
        }
        .navigationTitle(artist.name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SyncToggle(kind: "artist", ref: artist.id, name: artist.name, coverArt: artist.coverArt,
                           syncedId: $syncedId)
            }
        }
        .onAppear { syncedId = syncedId ?? artist.synced }
    }
}

struct ServerAlbumView: View {
    let album: Album
    @State private var syncedId: Int?
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await Engine.shared.call("album", ["id": album.id], as: AlbumDetail.self) },
               reloadKey: sync.revision) { detail in
            List {
                AlbumHeader(name: detail.album.name, artist: detail.album.artist, year: detail.album.year,
                            coverPath: detail.album.coverPath, coverUrl: detail.album.coverUrl)
                PlayButtons(songs: detail.songs)
                ForEach(Array(detail.songs.enumerated()), id: \.offset) { i, s in
                    SongRow(song: s, showTrack: true).onTapGesture { Player.shared.play(detail.songs, startAt: i) }
                }
            }
            .listStyle(.plain)
            .onAppear { syncedId = detail.album.synced }
        }
        .navigationTitle(album.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SyncToggle(kind: "album", ref: album.id, name: album.name, subtitle: album.artist,
                           coverArt: album.coverArt, syncedId: $syncedId)
            }
        }
        .onAppear { syncedId = syncedId ?? album.synced }
    }
}

struct ServerAlbumListView: View {
    let type: AlbumListType
    var genre: String?
    @State private var albums: [Album] = []
    @State private var done = false
    @State private var error: String?
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        List {
            ForEach(albums) { a in
                NavigationLink { ServerAlbumView(album: a) } label: {
                    CollectionRow(title: a.name, subtitle: a.artist, coverPath: a.coverPath,
                                  coverUrl: a.coverUrl, synced: a.synced != nil)
                }
            }
            if let error {
                Text(error).foregroundStyle(.secondary)
            } else if !done {
                ProgressView().frame(maxWidth: .infinity).task { await more() }
            }
        }
        .listStyle(.plain)
        .navigationTitle(genre ?? type.title)
        .refreshable { await reload() }
        // Only the badges change when something is synced; reloading would
        // throw away the pages already scrolled through.
        .onChange(of: sync.revision) { Task { await refreshSynced() } }
    }

    private func refreshSynced() async {
        guard let items = try? await Engine.shared.call("sync_items", ["kind": "album"], as: [SyncItem].self) else { return }
        let byRef = Dictionary(items.map { ($0.ref, $0.id) }, uniquingKeysWith: { a, _ in a })
        for i in albums.indices {
            albums[i].synced = byRef[albums[i].id]
        }
    }

    private func reload() async {
        albums = []
        done = false
        await more()
    }

    private func more() async {
        var args: [String: Any] = ["type": genre != nil ? "byGenre" : type.rawValue, "size": 60, "offset": albums.count]
        if let genre { args["genre"] = genre }
        do {
            let page = try await Engine.shared.call("album_list", args, as: [Album].self)
            let seen = Set(albums.map(\.id))
            albums += page.filter { !seen.contains($0.id) }
            done = page.count < 60 || type == .random && albums.count >= 120
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ServerPlaylistsView: View {
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await Engine.shared.call("playlists", as: [Playlist].self) }, reloadKey: sync.revision) { lists in
            if lists.isEmpty {
                ContentUnavailableView("No Playlists", systemImage: "music.note.list",
                                       description: Text("Playlists made in AirSonic show up here."))
            } else {
                List(lists) { p in
                    NavigationLink { ServerPlaylistView(playlist: p) } label: {
                        CollectionRow(title: p.name,
                                      subtitle: [p.songCount.map { "\($0) songs" }, p.duration.map { Format.duration($0) }]
                                        .compactMap { $0 }.joined(separator: " · "),
                                      coverPath: p.coverPath, coverUrl: p.coverUrl, symbol: "music.note.list",
                                      synced: p.synced != nil)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Playlists")
    }
}

struct ServerPlaylistView: View {
    let playlist: Playlist
    @State private var syncedId: Int?
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await Engine.shared.call("playlist", ["id": playlist.id], as: PlaylistDetail.self) },
               reloadKey: sync.revision) { detail in
            List {
                PlayButtons(songs: detail.songs)
                ForEach(Array(detail.songs.enumerated()), id: \.offset) { i, s in
                    SongRow(song: s).onTapGesture { Player.shared.play(detail.songs, startAt: i) }
                }
            }
            .listStyle(.plain)
            .onAppear { syncedId = detail.playlist.synced }
        }
        .navigationTitle(playlist.name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SyncToggle(kind: "playlist", ref: playlist.id, name: playlist.name,
                           coverArt: playlist.coverArt, syncedId: $syncedId)
            }
        }
        .onAppear { syncedId = syncedId ?? playlist.synced }
    }
}

struct GenresView: View {
    @State private var filter = ""
    @State private var editing: SmartListDraft?

    var body: some View {
        Loader(load: { try await Engine.shared.call("genres", as: [Genre].self) }) { genres in
            let shown = filter.isEmpty ? genres : genres.filter { $0.value.localizedCaseInsensitiveContains(filter) }
            List(shown) { g in
                NavigationLink { ServerAlbumListView(type: .alphabeticalByName, genre: g.value) } label: {
                    VStack(alignment: .leading) {
                        Text(g.value)
                        Text("\(g.albumCount ?? 0) albums · \(g.songCount ?? 0) songs")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button("Smart List", systemImage: "wand.and.stars") {
                        editing = SmartListDraft(name: g.value, rule: SmartRule(genres: [g.value]))
                    }
                    .tint(.accentColor)
                }
            }
            .listStyle(.plain)
            .searchable(text: $filter, prompt: "Filter genres")
        }
        .navigationTitle("Genres")
        .sheet(item: $editing) { draft in
            NavigationStack { SmartListEditor(draft: draft) }
        }
    }
}
