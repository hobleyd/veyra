import SwiftUI

/// The AirSonic server: browse, play (streamed) and pick what to sync.
struct BrowseView: View {
    @StateObject private var search = SearchModel()

    var body: some View {
        List {
            if !search.query.isEmpty {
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
        .searchable(text: $search.query, prompt: "Artists, albums, songs")
        .task(id: search.query) { await search.search() }
    }

    @ViewBuilder private var searchSection: some View {
        if let error = search.error {
            Text(error).foregroundStyle(.secondary)
        } else if let r = search.results {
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
                    SongRows(songs: r.songs, source: .once)
                }
            }
            if search.isEmpty {
                ContentUnavailableView.search(text: search.query)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }
}

struct ServerArtistsView: View {
    @Environment(\.music) private var music
    @ObservedObject private var sync = SyncMonitor.shared
    @State private var filter = ""

    var body: some View {
        Loader(load: { try await music.artists() }, reloadKey: sync.revision) { artists in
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
    @Environment(\.music) private var music
    @State private var syncedId: Int?
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await music.artist(id: artist.id) }, reloadKey: sync.revision) { detail in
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
    @Environment(\.music) private var music
    @State private var syncedId: Int?
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await music.album(id: album.id) }, reloadKey: sync.revision) { detail in
            List {
                AlbumHeader(name: detail.album.name, artist: detail.album.artist, year: detail.album.year,
                            coverPath: detail.album.coverPath, coverUrl: detail.album.coverUrl)
                PlayButtons(songs: detail.songs, source: .album)
                SongRows(songs: detail.songs, source: .album, showTrack: true)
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
    @StateObject private var pager: AlbumPagerModel
    @ObservedObject private var sync = SyncMonitor.shared

    init(type: AlbumListType, genre: String? = nil) {
        _pager = StateObject(wrappedValue: AlbumPagerModel(type: type, genre: genre))
    }

    var body: some View {
        List {
            ForEach(pager.albums) { a in
                NavigationLink { ServerAlbumView(album: a) } label: {
                    CollectionRow(title: a.name, subtitle: a.artist, coverPath: a.coverPath,
                                  coverUrl: a.coverUrl, synced: a.synced != nil)
                }
            }
            if let error = pager.error {
                Text(error).foregroundStyle(.secondary)
            } else if !pager.done {
                ProgressView().frame(maxWidth: .infinity).task { await pager.more() }
            }
        }
        .listStyle(.plain)
        .navigationTitle(pager.genre ?? pager.type.title)
        .refreshable { await pager.reload() }
        // Only the badges change when something is synced; reloading would
        // throw away the pages already scrolled through.
        .onChange(of: sync.revision) { Task { await pager.refreshSynced() } }
    }
}

struct ServerPlaylistsView: View {
    @Environment(\.music) private var music
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await music.playlists() }, reloadKey: sync.revision) { lists in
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
    @Environment(\.music) private var music
    @State private var syncedId: Int?
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await music.playlist(id: playlist.id) }, reloadKey: sync.revision) { detail in
            let source = PlaySource.cycle(Collection.playlist(playlist.id))
            List {
                PlayButtons(songs: detail.songs, source: source)
                SongRows(songs: detail.songs, source: source)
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
    @Environment(\.music) private var music
    @State private var filter = ""
    @State private var editing: SmartListDraft?

    var body: some View {
        Loader(load: { try await music.genres() }) { genres in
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
