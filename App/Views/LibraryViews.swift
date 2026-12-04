import SwiftUI

/// What's on the phone: everything here plays without a connection.
struct LibraryView: View {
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
                        if let songs = try? await Engine.shared.call("lib_songs", as: [Song].self) {
                            Player.shared.play(songs, shuffled: true)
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
            storage = try? await Engine.shared.call("storage", as: Storage.self)
        }
    }
}

/// Synced playlists or smart lists.
struct LibraryItemsView: View {
    let kind: String
    let title: String
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await Engine.shared.call("lib_items", ["kind": kind], as: [SyncItem].self) },
               reloadKey: sync.revision) { items in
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

struct LibraryItemSongsView: View {
    let item: SyncItem
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await Engine.shared.call("lib_item_songs", ["id": item.id], as: [Song].self) },
               reloadKey: sync.revision) { songs in
            List {
                PlayButtons(songs: songs)
                ForEach(Array(songs.enumerated()), id: \.offset) { i, song in
                    SongRow(song: song).onTapGesture { Player.shared.play(songs, startAt: i) }
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle(item.name)
    }
}

struct LibraryArtistsView: View {
    @ObservedObject private var sync = SyncMonitor.shared
    @State private var filter = ""

    var body: some View {
        Loader(load: { try await Engine.shared.call("lib_artists", as: [Artist].self) }, reloadKey: sync.revision) { artists in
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
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: {
            async let albums = Engine.shared.call("lib_albums", ["artistId": artist.id], as: [Album].self)
            async let songs = Engine.shared.call("lib_artist_songs", ["id": artist.id], as: [Song].self)
            return try await (albums, songs)
        }, reloadKey: sync.revision) { albums, songs in
            List {
                PlayButtons(songs: songs)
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
    @ObservedObject private var sync = SyncMonitor.shared
    @State private var filter = ""

    var body: some View {
        Loader(load: { try await Engine.shared.call("lib_albums", as: [Album].self) }, reloadKey: sync.revision) { albums in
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
    @ObservedObject private var sync = SyncMonitor.shared

    var body: some View {
        Loader(load: { try await Engine.shared.call("lib_album_songs", ["id": album.id], as: [Song].self) },
               reloadKey: sync.revision) { songs in
            List {
                AlbumHeader(name: album.name, artist: album.artist, year: album.year,
                            coverPath: album.coverPath, coverUrl: album.coverUrl)
                PlayButtons(songs: songs)
                ForEach(Array(songs.enumerated()), id: \.offset) { i, song in
                    SongRow(song: song, showTrack: true).onTapGesture { Player.shared.play(songs, startAt: i) }
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle(album.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LibrarySongsView: View {
    @ObservedObject private var sync = SyncMonitor.shared
    @State private var filter = ""

    var body: some View {
        Loader(load: { try await Engine.shared.call("lib_songs", as: [Song].self) }, reloadKey: sync.revision) { songs in
            let shown = filter.isEmpty ? songs : songs.filter {
                $0.title.localizedCaseInsensitiveContains(filter) || $0.subtitle.localizedCaseInsensitiveContains(filter)
            }
            List {
                PlayButtons(songs: shown)
                ForEach(Array(shown.enumerated()), id: \.offset) { i, song in
                    SongRow(song: song).onTapGesture { Player.shared.play(shown, startAt: i) }
                }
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
