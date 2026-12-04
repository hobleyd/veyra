import SwiftUI

/// What's on the phone: everything here plays without a connection.
struct LibraryView: View {
    @Environment(\.music) private var music
    @ObservedObject private var sync = SyncMonitor.shared
    @State private var storage: Storage?

    var body: some View {
        List {
            Section {
                NavigationLink { LibraryItemsView(kind: "playlist", title: "Playlists") } label: {
                    Label("Playlists", systemImage: "music.note.list")
                }
                NavigationLink { LibraryItemsView(kind: "smart", title: "Smart Lists") } label: {
                    Label("Smart Lists", systemImage: "wand.and.stars")
                }
                NavigationLink { LibraryArtistsView() } label: {
                    Label("Artists", systemImage: "music.mic")
                }
                NavigationLink { LibraryAlbumsView() } label: {
                    Label("Albums", systemImage: "square.stack")
                }
                NavigationLink { LibrarySongsView() } label: {
                    Label("Songs", systemImage: "music.note")
                }
            }
            Section {
                Button {
                    Task {
                        if let songs = try? await music.librarySongs() {
                            Player.shared.play(songs, from: .cycle(Collection.library))
                        }
                    }
                } label: {
                    Label("Shuffle Everything", systemImage: "shuffle")
                }
                .disabled((storage?.songs ?? 0) == 0)
            } footer: {
                if let storage {
                    if storage.songs == 0 {
                        Text("Nothing is on this phone yet. Pick albums, artists, playlists or smart lists on the Server tab and tap Sync.")
                    } else {
                        Text("\(storage.songs) songs · \(Format.bytes(storage.bytes))"
                             + (storage.pending > 0 ? " · \(storage.pending) still to download" : ""))
                    }
                }
            }
        }
        .navigationTitle("Library")
        .task(id: sync.revision) {
            storage = try? await music.storage()
        }
    }
}

/// The keys shuffle cycles are remembered under (see core/src/db/cycles.rs).
enum Collection {
    static let library = "library:all"
    static func of(_ item: SyncItem) -> String { "\(item.kind):\(item.ref)" }
    static func playlist(_ id: String) -> String { "playlist:\(id)" }
    static func smart(_ id: Int) -> String { "smart:\(id)" }
    static func artist(_ id: String) -> String { "artist:\(id)" }
}

/// Synced playlists or smart lists.
struct LibraryItemsView: View {
    let kind: String
    let title: String
    @Environment(\.music) private var music
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await music.libraryItems(kind: kind) }, reloadKey: sync.revision) { items in
            if items.isEmpty {
                ContentUnavailableView("No \(title)", systemImage: kind == "smart" ? "wand.and.stars" : "music.note.list",
                                       description: Text("Sync some from the Server tab."))
            } else {
                List(items) { item in
                    NavigationLink {
                        LibraryItemSongsView(item: item)
                    } label: {
                        CollectionRow(
                            title: item.name,
                            subtitle: item.downloaded < item.songCount
                                ? "\(item.downloaded) of \(item.songCount) songs downloaded"
                                : "\(item.songCount) songs",
                            coverPath: item.coverPath, coverUrl: item.coverUrl,
                            symbol: kind == "smart" ? "wand.and.stars" : "music.note.list")
                    }
                }
            }
        }
        .navigationTitle(title)
    }
}

/// A synced playlist's or smart list's songs. Albums play in order;
/// everything else in shuffle cycles.
struct LibraryItemSongsView: View {
    let item: SyncItem
    @Environment(\.music) private var music
    @ObservedObject private var sync = SyncMonitor.shared

    private var source: PlaySource { item.kind == "album" ? .album : .cycle(Collection.of(item)) }

    var body: some View {
        Loader(load: { try await music.libraryItemSongs(id: item.id) }, reloadKey: sync.revision) { songs in
            List {
                PlayButtons(songs: songs, source: source)
                SongRows(songs: songs, source: source)
            }
            .listStyle(.plain)
        }
        .navigationTitle(item.name)
    }
}

struct LibraryArtistsView: View {
    @Environment(\.music) private var music
    @ObservedObject private var sync = SyncMonitor.shared
    @State private var filter = ""

    var body: some View {
        Loader(load: { try await music.libraryArtists() }, reloadKey: sync.revision) { artists in
            let shown = filter.isEmpty ? artists : artists.filter { $0.name.localizedCaseInsensitiveContains(filter) }
            List(shown) { artist in
                NavigationLink {
                    LibraryArtistView(artist: artist)
                } label: {
                    CollectionRow(title: artist.name,
                                  subtitle: "\(artist.albumCount ?? 0) albums · \(artist.songCount ?? 0) songs",
                                  coverPath: artist.coverPath, coverUrl: artist.coverUrl, symbol: "music.mic")
                }
            }
            .listStyle(.plain)
            .searchable(text: $filter, prompt: "Artists on this phone")
        }
        .navigationTitle("Artists")
    }
}

struct LibraryArtistView: View {
    let artist: Artist
    @Environment(\.music) private var music
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: {
            async let albums = music.libraryAlbums(artistId: artist.id)
            async let songs = music.libraryArtistSongs(id: artist.id)
            return try await (albums, songs)
        }, reloadKey: sync.revision) { albums, songs in
            List {
                PlayButtons(songs: songs, source: .cycle(Collection.artist(artist.id)))
                ForEach(albums) { album in
                    NavigationLink {
                        LibraryAlbumView(album: album)
                    } label: {
                        CollectionRow(title: album.name, subtitle: album.year.map(String.init),
                                      coverPath: album.coverPath, coverUrl: album.coverUrl)
                    }
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle(artist.name)
    }
}

struct LibraryAlbumsView: View {
    @Environment(\.music) private var music
    @ObservedObject private var sync = SyncMonitor.shared
    @State private var filter = ""

    var body: some View {
        Loader(load: { try await music.libraryAlbums(artistId: nil) }, reloadKey: sync.revision) { albums in
            let shown = filter.isEmpty ? albums : albums.filter {
                $0.name.localizedCaseInsensitiveContains(filter) || ($0.artist ?? "").localizedCaseInsensitiveContains(filter)
            }
            List(shown) { album in
                NavigationLink {
                    LibraryAlbumView(album: album)
                } label: {
                    CollectionRow(title: album.name, subtitle: album.artist,
                                  coverPath: album.coverPath, coverUrl: album.coverUrl)
                }
            }
            .listStyle(.plain)
            .searchable(text: $filter, prompt: "Albums on this phone")
        }
        .navigationTitle("Albums")
    }
}

struct LibraryAlbumView: View {
    let album: Album
    @Environment(\.music) private var music
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await music.libraryAlbumSongs(id: album.id) }, reloadKey: sync.revision) { songs in
            List {
                AlbumHeader(name: album.name, artist: album.artist, year: album.year,
                            coverPath: album.coverPath, coverUrl: album.coverUrl)
                PlayButtons(songs: songs, source: .album)
                SongRows(songs: songs, source: .album, showTrack: true)
            }
            .listStyle(.plain)
        }
        .navigationTitle(album.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Every song on the phone. Unfiltered, it's the whole library's shuffle
/// cycle; a search result is shuffled once.
struct LibrarySongsView: View {
    @Environment(\.music) private var music
    @ObservedObject private var sync = SyncMonitor.shared
    @State private var filter = ""

    var body: some View {
        Loader(load: { try await music.librarySongs() }, reloadKey: sync.revision) { songs in
            let shown = filter.isEmpty ? songs : songs.filter {
                $0.title.localizedCaseInsensitiveContains(filter) || $0.subtitle.localizedCaseInsensitiveContains(filter)
            }
            let source: PlaySource = filter.isEmpty ? .cycle(Collection.library) : .once
            List {
                PlayButtons(songs: shown, source: source)
                SongRows(songs: shown, source: source)
            }
            .listStyle(.plain)
            .searchable(text: $filter, prompt: "Songs on this phone")
        }
        .navigationTitle("Songs")
    }
}

struct AlbumHeader: View {
    var name: String
    var artist: String?
    var year: Int?
    var coverPath: String?
    var coverUrl: String?

    var body: some View {
        VStack(spacing: 8) {
            CoverImage(path: coverPath, url: coverUrl, size: 220, corner: 12)
                .shadow(radius: 8, y: 4)
            Text(name).font(.title3.bold()).multilineTextAlignment(.center)
            Text([artist, year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .listRowSeparator(.hidden)
    }
}
