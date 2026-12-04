#!/usr/bin/env python3
"""A tiny stand-in for AirSonic, for trying the app in the simulator without a real server.

    python3 tools/mock_airsonic.py [port]      # default 4041; any username/password works

Serves two artists, three albums, a playlist and a few genres. Every song streams the same
short spoken clip, made with `say` the first time it runs.
"""
import json, os, subprocess, sys, tempfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

HERE = os.path.dirname(os.path.abspath(__file__))
CLIP = os.path.join(tempfile.gettempdir(), "veyra-mock-clip.m4a")
COVER = os.path.join(HERE, "..", "App", "Assets.xcassets", "AppIcon.appiconset", "icon-1024.png")

def song(i, title, album, year, genre, artist="Blondie", ar="ar1"):
    return {"id": f"s{i}", "title": title, "album": album["name"], "albumId": album["id"], "artist": artist,
            "artistId": ar, "track": i % 10, "year": year, "genre": genre, "duration": 6, "suffix": "m4a",
            "contentType": "audio/mp4", "size": 60000, "coverArt": album["id"], "bitRate": 128}

ALBUMS = [
    {"id": "al1", "name": "Parallel Lines", "artist": "Blondie", "artistId": "ar1", "year": 1978, "genre": "Rock", "coverArt": "al1"},
    {"id": "al2", "name": "Autoamerican", "artist": "Blondie", "artistId": "ar1", "year": 1980, "genre": "Pop", "coverArt": "al2"},
    {"id": "al3", "name": "Remain in Light", "artist": "Talking Heads", "artistId": "ar2", "year": 1980, "genre": "Rock", "coverArt": "al3"},
]
SONGS = {
    "al1": [song(1, "Hanging on the Telephone", ALBUMS[0], 1978, "Rock"), song(2, "Heart of Glass", ALBUMS[0], 1978, "Rock")],
    "al2": [song(11, "The Tide Is High", ALBUMS[1], 1980, "Pop"), song(12, "Rapture", ALBUMS[1], 1980, "Pop")],
    "al3": [song(21, "Born Under Punches", ALBUMS[2], 1980, "Rock", "Talking Heads", "ar2"),
            song(22, "Once in a Lifetime", ALBUMS[2], 1980, "Rock", "Talking Heads", "ar2")],
}
for a in ALBUMS:
    a["songCount"] = len(SONGS[a["id"]])
ALL = [s for v in SONGS.values() for s in v]

def ok(**body):
    return {"subsonic-response": {"status": "ok", "version": "1.15.0", **body}}

def answer(method, q):
    one = lambda k: q.get(k, [""])[0]
    if method == "ping": return ok()
    if method == "getArtists":
        return ok(artists={"index": [
            {"name": "B", "artist": [{"id": "ar1", "name": "Blondie", "albumCount": 2, "coverArt": "al1"}]},
            {"name": "T", "artist": [{"id": "ar2", "name": "Talking Heads", "albumCount": 1, "coverArt": "al3"}]}]})
    if method == "getArtist":
        name = "Blondie" if one("id") == "ar1" else "Talking Heads"
        return ok(artist={"id": one("id"), "name": name, "album": [a for a in ALBUMS if a["artistId"] == one("id")]})
    if method == "getAlbum":
        a = next(a for a in ALBUMS if a["id"] == one("id"))
        return ok(album={**a, "song": SONGS[a["id"]]})
    if method == "getAlbumList2":
        t, albums = one("type"), list(ALBUMS)
        if t == "byYear":
            lo, hi = sorted([int(one("fromYear")), int(one("toYear"))])
            albums = [a for a in albums if lo <= a["year"] <= hi]
        if t == "byGenre": albums = [a for a in albums if a["genre"] == one("genre")]
        if t == "starred": albums = albums[:1]
        off = int(one("offset") or 0)
        return ok(albumList2={"album": albums[off:off + int(one("size") or 10)]})
    if method == "getPlaylists":
        return ok(playlists={"playlist": [{"id": "p1", "name": "Car Mix", "songCount": 3, "duration": 18, "coverArt": "al3"}]})
    if method == "getPlaylist":
        return ok(playlist={"id": "p1", "name": "Car Mix", "entry": [ALL[1], ALL[5], ALL[2]]})
    if method == "getGenres":
        return ok(genres={"genre": [{"value": "Pop", "songCount": 2, "albumCount": 1}, {"value": "Rock", "songCount": 4, "albumCount": 2}]})
    if method == "getSongsByGenre":
        off = int(one("offset") or 0)
        return ok(songsByGenre={"song": [s for s in ALL if s["genre"] == one("genre")][off:off + 500]})
    if method == "search3":
        term = one("query").lower()
        return ok(searchResult3={"song": [s for s in ALL if term in s["title"].lower()],
                                 "album": [a for a in ALBUMS if term in a["name"].lower()]})
    if method == "scrobble": return ok()
    return {"subsonic-response": {"status": "failed", "version": "1.15.0", "error": {"code": 0, "message": f"mock has no {method}"}}}

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        u = urlparse(self.path)
        method = u.path.rsplit("/", 1)[-1].removesuffix(".view")
        q = parse_qs(u.query)
        if method in ("stream", "getCoverArt"):
            path, ctype = (CLIP, "audio/mp4") if method == "stream" else (COVER, "image/png")
            data = open(path, "rb").read()
            self.send_response(200); self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
            return
        body = json.dumps(answer(method, q)).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)

if __name__ == "__main__":
    if not os.path.exists(CLIP):
        aiff = CLIP.replace(".m4a", ".aiff")
        subprocess.run(["say", "-o", aiff, "This is Veyra, playing a song from the mock server."], check=True)
        subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", aiff, CLIP], check=True)
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 4041
    print(f"mock AirSonic on http://127.0.0.1:{port}")
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
