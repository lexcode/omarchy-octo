#!/usr/bin/env python3
"""Octo helper for the lexcode.octo Omarchy plugin.

The only part of the plugin that talks to the Octo server. Standard library
only, no packages to install.

Two ways to run it:

  octo.py serve            a worker for the shell: one JSON request per line on
                           stdin, one JSON reply per line on stdout, answered on
                           a small thread pool. It exits after a few idle
                           minutes; the shell starts it again when needed.
  octo.py <cmd> [json]     one request from a terminal, for debugging:
                           octo.py search '{"q": "love"}'

Request:  {"id": 7, "cmd": "search", "args": {"q": "love"}}
Reply:    {"id": 7, "ok": true, "result": {...}}  or  {"id": 7, "ok": false, "error": "..."}

Octo speaks the Subsonic API (/rest/*.view) with its own extensions on top:
songs found online beside the library, stations, Made for you lists, charts,
and downloads of what you keep. It signs in with the Navidrome login, sent as
a salted token (md5(password + salt), a new salt each request), never the
password itself.

Config (mode 600, outside the plugin folder so the password never lands in it):
  ~/.config/omarchy-octo/config.json
  {"url": "http://octo.local:5274", "username": "<Navidrome user>", "password": "<password>"}

Playback runs in mpv, started here and then driven by the shell over mpv's
JSON IPC socket. Stream URLs carry a token, so they only ever go to mpv in a
private playlist file or over the private socket, never on a command line.
"""

import array
import datetime
import email.utils
import hashlib
import html
import http.client
import json
import math
import operator
import os
import random
import secrets
import re
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import xml.parsers.expat as expat
from concurrent.futures import ThreadPoolExecutor

CLIENT = "omarchy-octo"
API_VERSION = "1.16.1"
TIMEOUT = 12
MAX_RESPONSE = 8 * 1024 * 1024
MAX_COVER = 6 * 1024 * 1024
MAX_QUEUE = 500
MAX_TEXT = 300
IDLE_EXIT = 180
SAFE_ID = re.compile(r"^[A-Za-z0-9_.:-]{1,160}$")


def config_path():
    return os.environ.get(
        "OMARCHY_OCTO_CONFIG",
        os.path.join(os.path.expanduser("~"), ".config", "omarchy-octo", "config.json"),
    )


def runtime_dir():
    return os.path.join(os.environ.get("XDG_RUNTIME_DIR") or "/tmp", "omarchy-octo")


def cache_dir():
    base = os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache")
    return os.path.join(base, "omarchy-octo")


def socket_path():
    return os.path.join(runtime_dir(), "mpv.sock")


class Fail(Exception):
    pass


# --- untrusted data --------------------------------------------------------


def text(value, limit=MAX_TEXT):
    """Bound and flatten any server string before it reaches the shell."""
    s = "" if value is None else str(value)
    s = s.replace("\r", " ").replace("\n", " ").replace("\x00", "")
    return s[:limit]


def safe_id(value):
    s = str(value or "")
    if not SAFE_ID.match(s):
        raise Fail("bad id")
    return s


def maybe_id(value):
    try:
        return safe_id(value) if value else ""
    except Fail:
        return ""


def number(value, low=0, high=10**9):
    try:
        return max(low, min(int(value or 0), high))
    except (TypeError, ValueError):
        return low


def as_list(value):
    if value is None:
        return []
    return value if isinstance(value, list) else [value]


# --- normalised items --------------------------------------------------------
# Every item the shell sees has a type, an id, a title and a subtitle, plus
# what its kind needs. Songs carry what the queue and the Now view show.


def song(entry):
    if not isinstance(entry, dict):
        return None
    sid = maybe_id(entry.get("id"))
    if not sid:
        return None
    return {
        "type": "song",
        "id": sid,
        "title": text(entry.get("title")) or "Unknown title",
        "artist": text(entry.get("artist") or entry.get("displayArtist")),
        "artistId": maybe_id(entry.get("artistId")),
        "album": text(entry.get("album")),
        "albumId": maybe_id(entry.get("albumId") or entry.get("parent")),
        "cover": maybe_id(entry.get("coverArt") or entry.get("albumId")),
        "duration": number(entry.get("duration"), 0, 24 * 3600),
        "track": number(entry.get("track"), 0, 9999),
        "year": number(entry.get("year"), 0, 9999),
        "starred": bool(entry.get("starred")),
        # Octo: found online, not a file in the library. It streams; a star
        # (Keep) downloads it into the library.
        "external": entry.get("isExternal") is True,
    }


def songs(entries, maker=song):
    result = []
    for e in as_list(entries):
        s = maker(e)
        if s:
            result.append(s)
        if len(result) >= MAX_QUEUE:
            break
    return result


def album(entry):
    if not isinstance(entry, dict):
        return None
    aid = maybe_id(entry.get("id"))
    if not aid:
        return None
    return {
        "type": "album",
        "id": aid,
        "title": text(entry.get("name") or entry.get("title") or entry.get("album")) or "Untitled",
        "artist": text(entry.get("artist")),
        "artistId": maybe_id(entry.get("artistId")),
        "cover": maybe_id(entry.get("coverArt")) or aid,
        "year": number(entry.get("year"), 0, 9999),
        "count": number(entry.get("songCount")),
        "duration": number(entry.get("duration")),
        "starred": bool(entry.get("starred")),
        "external": entry.get("isExternal") is True,
    }


def artist(entry):
    if not isinstance(entry, dict):
        return None
    aid = maybe_id(entry.get("id"))
    if not aid:
        return None
    return {
        "type": "artist",
        "id": aid,
        "title": text(entry.get("name")) or "Unknown artist",
        "cover": maybe_id(entry.get("coverArt")),
        "count": number(entry.get("albumCount")),
        "starred": bool(entry.get("starred")),
        "external": entry.get("isExternal") is True,
    }


def playlist(entry):
    if not isinstance(entry, dict):
        return None
    pid = maybe_id(entry.get("id"))
    if not pid:
        return None
    return {
        "type": "playlist",
        "id": pid,
        "title": text(entry.get("name")) or "Untitled",
        "subtitle": text(entry.get("comment")),
        "cover": maybe_id(entry.get("coverArt")),
        "count": number(entry.get("songCount")),
        "duration": number(entry.get("duration")),
        # Octo makes some playlists itself (Made for you, charts, stations,
        # its notices) and marks them; the listener's own carry none of these.
        "octo": text(entry.get("octoList") or entry.get("octoGroup") or entry.get("octoNotice")
                     or ("upkeep" if entry.get("octoUpkeep") else ""), 40),
        "readonly": entry.get("readonly") is True,
    }


def station(p):
    """One of Octo's stations, out of its playlist (octoGroup "station"): the
    songs it plays next. getInternetRadioStations lists them too, beside
    plain internet radio streams, which are not Octo's."""
    return {"type": "station", "id": p["id"], "title": p["title"], "cover": p["cover"], "count": p["count"]}


def chart(entry):
    """A chart Octo can rank (getCharts): the overall one, new, trending or a
    genre's."""
    if not isinstance(entry, dict):
        return None
    cid = maybe_id(entry.get("id"))
    if not cid:
        return None
    return {"type": "chart", "id": cid, "title": text(entry.get("name") or entry.get("label")) or "Chart",
            "subtitle": text(entry.get("label"))}


def top_songs(body):
    """The songs of a ranked list (getTopChart, getArtistTopSongs): each is a
    library song or one found online."""
    return songs([e.get("song") for e in as_list((body or {}).get("entry")) if isinstance(e, dict)])


def download(entry):
    """One of the downloads Octo does for the listener (getAcquisitions)."""
    if not isinstance(entry, dict):
        return None
    did = maybe_id(entry.get("key") or entry.get("id"))
    if not did:
        return None
    progress = entry.get("progress")
    if progress is None and number(entry.get("bytesTotal"), 0, 10**15) > 0:
        progress = number(entry.get("bytesDone"), 0, 10**15) / number(entry.get("bytesTotal"), 1, 10**15)
    try:
        progress = max(0.0, min(1.0, float(progress)))
    except (TypeError, ValueError):
        progress = -1.0
    state = text(entry.get("state"), 20).lower()
    return {
        "type": "download",
        "id": did,
        "title": text(entry.get("title")) or text(entry.get("album")) or "Download",
        "artist": text(entry.get("artist")),
        "album": text(entry.get("album")),
        "cover": maybe_id(entry.get("coverArt")),
        "state": state,
        "progress": progress,
        # Why it failed, or where it is; a finished one needs no note.
        "note": "" if state == "done" else text(entry.get("error") or entry.get("note") or entry.get("source"), 160),
        "songId": maybe_id(entry.get("libraryId")),
    }


def items(entries, maker, limit=500):
    result = []
    for e in as_list(entries):
        it = maker(e)
        if it:
            result.append(it)
        if len(result) >= limit:
            break
    return result


# --- the server --------------------------------------------------------------


def load_config():
    try:
        with open(config_path(), encoding="utf-8") as f:
            cfg = json.load(f)
    except FileNotFoundError:
        raise Fail("not configured")
    except (OSError, ValueError):
        raise Fail("bad config")
    if not isinstance(cfg, dict):
        raise Fail("bad config")
    return check_config(cfg.get("url"), cfg.get("username"), cfg.get("password"))


def check_config(url, username, password):
    url = str(url or "").strip().rstrip("/")
    # Not stripped: a password may start or end with a space.
    password = str(password or "")
    username = str(username or "").strip()
    if not url.startswith(("https://", "http://")) or not password or not username:
        raise Fail("not configured")
    if len(url) > 300 or len(password) > 300 or len(username) > 120:
        raise Fail("bad config")
    return url, username, password


def api_url(cfg, endpoint, params=None):
    url, username, password = cfg
    salt = secrets.token_hex(8)
    token = hashlib.md5((password + salt).encode("utf-8")).hexdigest()
    query = [("u", username), ("t", token), ("s", salt), ("v", API_VERSION), ("c", CLIENT), ("f", "json")]
    for k, v in (params or {}).items():
        if v is None:
            continue
        for one in v if isinstance(v, (list, tuple)) else [v]:
            query.append((k, str(one)))
    return "%s/rest/%s.view?%s" % (url, endpoint, urllib.parse.urlencode(query))


class SameServer(urllib.request.HTTPRedirectHandler):
    """The token is in the query, and urllib follows a redirect anywhere:
    follow redirects only on the same server."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        old, new = urllib.parse.urlsplit(req.full_url), urllib.parse.urlsplit(newurl)
        if (old.scheme, old.netloc) != (new.scheme, new.netloc):
            raise Fail("server redirected elsewhere (login proxy?)")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


OPENER = urllib.request.build_opener(SameServer)


class WebOnly(urllib.request.HTTPRedirectHandler):
    """Podcast feeds and their images move between hosts (feed proxies,
    CDNs) and carry no token: any redirect is followed, but only to http(s)."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urllib.parse.urlsplit(newurl).scheme.lower() not in ("http", "https"):
            raise Fail("feed unreachable")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


WEB_OPENER = urllib.request.build_opener(WebOnly)


def fetch(url, limit, headers=None, opener=None):
    hdrs = {"User-Agent": CLIENT}
    hdrs.update(headers or {})
    req = urllib.request.Request(url, headers=hdrs)
    try:
        with (opener or OPENER).open(req, timeout=TIMEOUT) as resp:
            data = resp.read(limit + 1)
            ctype = resp.headers.get("Content-Type", "")
    except urllib.error.HTTPError as e:
        raise Fail("auth failed" if e.code in (401, 403) else "server error %d" % e.code)
    except (urllib.error.URLError, OSError, TimeoutError, http.client.HTTPException, ValueError):
        # A truncated chunked body, a bad status line, or an address that
        # cannot be encoded: all the same to the listener.
        raise Fail("unreachable")
    if len(data) > limit:
        raise Fail("response too large")
    return data, ctype


def call(cfg, endpoint, **params):
    data, _ = fetch(api_url(cfg, endpoint, params), MAX_RESPONSE)
    try:
        body = json.loads(data.decode("utf-8"))["subsonic-response"]
    except (ValueError, KeyError, TypeError, UnicodeDecodeError):
        raise Fail("not a Subsonic server")
    if body.get("status") != "ok":
        err = body.get("error") or {}
        if err.get("code") in (40, 41, 42, 43, 44):
            raise Fail("auth failed")
        if err.get("code") == 70:
            raise Fail("not found")
        raise Fail(text(err.get("message") or "server refused", 120))
    return body


# --- mpv ---------------------------------------------------------------------


def mpv_command(command, timeout=2.0, path=None):
    """Send one command to the running mpv (the player, or the one at
    `path`); its answer, or None when no mpv answers."""
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        s.connect(path or socket_path())
        s.sendall((json.dumps({"command": command, "request_id": 1}) + "\n").encode())
        buf = b""
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            chunk = s.recv(65536)
            if not chunk:
                break
            buf += chunk
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                if msg.get("request_id") == 1:
                    return msg
        return None
    except OSError:
        return None
    finally:
        s.close()


def mpv_alive():
    return os.path.exists(socket_path()) and mpv_command(["get_property", "pid"], 0.5) is not None


def mpv_streams():
    """Whether the running mpv can stream from YouTube (yt-dlp on)."""
    r = mpv_command(["get_property", "ytdl"], 0.5)
    return bool(r) and r.get("data") is True


def write_private(path, content, binary=False):
    tmp = "%s.%d.tmp" % (path, threading.get_ident())
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb" if binary else "w", **({} if binary else {"encoding": "utf-8"})) as f:
        f.write(content)
    os.replace(tmp, path)


def private_dir(path):
    os.makedirs(path, mode=0o700, exist_ok=True)
    os.chmod(path, 0o700)


def stream_url(cfg, s):
    """A song streams from Octo; a podcast episode from its own enclosure
    URL, checked to be http(s) when it came in (episode_arg()), or from its
    downloaded video."""
    if s.get("type") != "episode":
        return api_url(cfg, "stream", {"id": s["id"]})
    # Its video, when it is to be watched: streamed, or a file the helper
    # downloaded, found again from the episode's id, never a path or an
    # address the shell sent.
    video = episode_video(s["id"]) if s.get("video") else None
    if video and s.get("source") == "stream":
        return youtube_stream(video["videoId"])
    path = episode_video_file(video, "av") if video else None
    return path or s["url"]


def entry_line(s):
    title = "%s - %s" % (s["artist"], s["title"]) if s.get("artist") else s["title"]
    return "#EXTINF:%d,%s" % (s.get("duration") or -1, title.replace(",", " "))


# Requests run on several threads: one play/enqueue at a time, or two quick
# plays each start an mpv, or leave the queue file and mpv disagreeing.
PLAYER_LOCK = threading.RLock()


def persist_queue(queue):
    with PLAYER_LOCK:
        private_dir(runtime_dir())
        write_private(os.path.join(runtime_dir(), "queue.json"), json.dumps({"queue": queue}))


def start_queue(cfg, queue, index):
    """Plays the queue; True when that took a new mpv (the shell connects
    to it again)."""
    with PLAYER_LOCK:
        return _start_queue(cfg, queue, index)


def _start_queue(cfg, queue, index):
    if not queue:
        raise Fail("nothing to play")
    index = max(0, min(index, len(queue) - 1))
    private_dir(runtime_dir())
    playlist_file = os.path.join(runtime_dir(), "queue.m3u")
    lines = ["#EXTM3U"]
    for s in queue:
        lines.append(entry_line(s))
        lines.append(stream_url(cfg, s))
    write_private(playlist_file, "\n".join(lines) + "\n")
    persist_queue(queue)

    if mpv_alive() and not mpv_streams():
        # Started by an older helper, with yt-dlp off: it can't stream a
        # watched episode. A new one takes over.
        if any(s.get("source") == "stream" for s in queue):
            mpv_command(["quit"])
            deadline = time.monotonic() + 3
            while mpv_alive() and time.monotonic() < deadline:
                time.sleep(0.05)
    if mpv_alive():
        mpv_command(["loadlist", playlist_file, "replace"])
        mpv_command(["playlist-play-index", index])
        mpv_command(["set_property", "pause", False])
        return False

    try:
        os.unlink(socket_path())
    except FileNotFoundError:
        pass
    proc = subprocess.Popen(
        [
            "mpv",
            "--no-video",
            "--audio-display=no",
            "--no-terminal",
            "--idle=no",
            # yt-dlp only for the `ytdl://` addresses the helper writes
            # (youtube_stream): every other address is excluded, so a
            # feed's never goes through it.
            "--ytdl=yes",
            "--script-opts=ytdl_hook-exclude=.",
            "--ytdl-format=bestaudio/best",
            "--load-unsafe-playlists=no",
            "--title=Octo",
            "--input-ipc-server=" + socket_path(),
            "--playlist-start=%d" % index,
            "--playlist=" + playlist_file,
        ],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,  # keeps playing through a shell reload
        close_fds=True,
    )
    # reaps mpv when it exits, or it stays a zombie until this helper does
    threading.Thread(target=proc.wait, daemon=True).start()
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if mpv_alive():
            return True
        time.sleep(0.1)
    raise Fail("mpv did not start")


# --- commands ----------------------------------------------------------------


def cmd_status(_args):
    try:
        url, username, _ = load_config()
    except Fail as e:
        return {"configured": False, "reason": str(e)}
    return {"configured": True, "url": url, "username": username}


def cmd_configure(args):
    cfg = check_config(args.get("url"), args.get("username"), args.get("password"))
    body = call(cfg, "ping")
    path = config_path()
    private_dir(os.path.dirname(path))
    write_private(path, json.dumps({"url": cfg[0], "username": cfg[1], "password": cfg[2]}, indent=2) + "\n")
    return {"configured": True, "url": cfg[0], "username": cfg[1], "server": text(body.get("type"), 40),
            "version": text(body.get("serverVersion"), 40)}


def cmd_ping(_args, cfg):
    body = call(cfg, "ping")
    return {"server": text(body.get("type"), 40), "version": text(body.get("serverVersion"), 40)}


def cmd_search(args, cfg):
    q = text(args.get("q"), 120).strip()
    if not q:
        return {"artists": [], "albums": [], "songs": []}
    r = call(cfg, "search3", query=q, artistCount=8, albumCount=12, songCount=40).get("searchResult3") or {}
    return {
        "artists": items(r.get("artist"), artist, 8),
        "albums": items(r.get("album"), album, 12),
        "songs": songs(r.get("song"))[:40],
    }


def album_list(cfg, kind, size=30, offset=0, **extra):
    r = call(cfg, "getAlbumList2", type=kind, size=size, offset=offset, **extra)
    return items((r.get("albumList2") or {}).get("album"), album, size)


def cmd_library(args, cfg):
    kind = args.get("kind")
    offset = number(args.get("offset"), 0, 100000)
    if kind == "playlists":
        # Only the listener's own: Octo's lists show on Home and Explore.
        return {"items": [p for p in all_playlists(cfg) if not p["octo"]]}
    if kind == "downloads":
        r = call(cfg, "getAcquisitions").get("acquisitions") or {}
        return {"items": items(r.get("acquisition"), download, 200)}
    if kind == "liked":
        r = call(cfg, "getStarred2").get("starred2") or {}
        return {"items": songs(r.get("song")), "albums": items(r.get("album"), album, 200),
                "artists": items(r.get("artist"), artist, 200)}
    if kind == "albums":
        page = album_list(cfg, "alphabeticalByName", 100, offset)
        return {"items": page, "more": len(page) == 100}
    if kind == "recent":
        return {"items": album_list(cfg, "recent", 50)}
    if kind == "artists":
        r = call(cfg, "getArtists").get("artists") or {}
        found = []
        for idx in as_list(r.get("index")):
            if isinstance(idx, dict):
                found.extend(items(idx.get("artist"), artist, 5000))
            if len(found) >= 5000:
                break
        return {"items": found[:5000]}
    raise Fail("unknown library list")


def all_playlists(cfg):
    r = call(cfg, "getPlaylists")
    return items((r.get("playlists") or {}).get("playlist"), playlist, 500)


def cmd_album(args, cfg):
    r = call(cfg, "getAlbum", id=safe_id(args.get("id"))).get("album") or {}
    head = album(r) or {"type": "album", "id": args.get("id"), "title": "Album"}
    return {"item": head, "songs": songs(r.get("song"))}


def cmd_artist(args, cfg):
    r = call(cfg, "getArtist", id=safe_id(args.get("id"))).get("artist") or {}
    head = artist(r) or {"type": "artist", "id": args.get("id"), "title": "Artist"}
    albums = items(r.get("album"), album, 300)
    albums.sort(key=lambda a: -(a.get("year") or 0))
    return {"item": head, "songs": artist_top(cfg, head), "albums": albums}


def artist_top(cfg, head):
    """An artist's top songs: Octo ranks them with the ones found online
    (getArtistTopSongs); a plain Navidrome only has its library's."""
    if not head.get("title"):
        return []
    try:
        t = call(cfg, "getArtistTopSongs", artist=head["title"], id=head["id"], count=20).get("topSongs")
        found = top_songs(t)
        if found:
            return found
    except Fail:
        pass
    try:
        t = call(cfg, "getTopSongs", artist=head["title"], count=10).get("topSongs") or {}
        return songs(t.get("song"))[:10]
    except Fail:
        return []


def cmd_artistsongs(args, cfg):
    """Every song of an artist's albums, newest album first: what Play on an
    artist plays."""
    r = call(cfg, "getArtist", id=safe_id(args.get("id"))).get("artist") or {}
    albums = items(r.get("album"), album, 60)
    albums.sort(key=lambda a: -(a.get("year") or 0))

    def album_songs(a):
        try:
            return songs((call(cfg, "getAlbum", id=a["id"]).get("album") or {}).get("song"))
        except Fail:
            return []

    found = []
    with ThreadPoolExecutor(6) as pool:
        for part in pool.map(album_songs, albums):
            found.extend(part)
    return {"item": artist(r), "songs": found[:MAX_QUEUE]}


def cmd_station(args, cfg):
    """A station plays its playlist (same id), then keeps going with
    stationmore."""
    r = call(cfg, "getPlaylist", id=safe_id(args.get("id"))).get("playlist") or {}
    head = station(playlist(r) or {"id": args.get("id"), "title": "Station", "cover": "", "count": 0})
    return {"item": head, "songs": songs(r.get("entry"))}


def cmd_stationmore(args, cfg):
    """A station's next songs, none of the ones already queued (octoStations)."""
    after = [i for i in (maybe_id(x) for x in as_list(args.get("after"))[-200:]) if i]
    r = call(cfg, "getStationSongs", id=safe_id(args.get("id")), count=number(args.get("count"), 1, 50) or 20,
             after=after).get("stationSongs") or {}
    return {"songs": songs(r.get("entry"))}


def cmd_chart(args, cfg):
    cid = safe_id(args.get("id"))
    t = call(cfg, "getTopChart", chart=cid, count=50).get("topSongs") or {}
    head = {"type": "chart", "id": cid, "title": text(t.get("name")) or text(args.get("title")) or "Chart",
            "subtitle": text(t.get("country")).upper()}
    return {"item": head, "songs": top_songs(t)}


def cmd_playlist(args, cfg):
    r = call(cfg, "getPlaylist", id=safe_id(args.get("id"))).get("playlist") or {}
    head = playlist(r) or {"type": "playlist", "id": args.get("id"), "title": "Playlist"}
    return {"item": head, "songs": songs(r.get("entry"))}


def cmd_genre(args, cfg):
    name = text(args.get("id"), 120).strip()
    if not name:
        raise Fail("bad id")
    s = call(cfg, "getSongsByGenre", genre=name, count=200).get("songsByGenre") or {}
    albums = album_list(cfg, "byGenre", 60, 0, genre=name)
    return {"item": {"type": "genre", "id": name, "title": name}, "songs": songs(s.get("song")), "albums": albums}


def cmd_radio(args, cfg):
    """Songs like this one, the song first: what the web calls a radio."""
    sid = safe_id(args.get("id"))
    r = call(cfg, "getSimilarSongs", id=sid, count=60).get("similarSongs") or {}
    found = songs(r.get("song"))
    seed = args.get("seed") if isinstance(args.get("seed"), dict) else None
    seed = song(dict(seed, coverArt=seed.get("cover"), isExternal=seed.get("external") is True)) if seed else None
    if seed:
        found = [seed] + [s for s in found if s["id"] != sid]
    return {"item": {"type": "radio", "id": sid, "title": "Radio"}, "songs": found}


def cmd_shuffle(_args, cfg):
    r = call(cfg, "getRandomSongs", size=150).get("randomSongs") or {}
    return {"songs": songs(r.get("song"))}


def section(key, entries):
    return {"key": key, "items": entries} if entries else None


def soft(fn):
    """A home or explore shelf that fails is left out, not the whole page,
    unless it failed for the server or the sign-in: then every shelf would,
    and the shell must hear it to ask for the password again."""
    try:
        return fn()
    except Fail as e:
        if str(e) in ("auth failed", "not configured", "unreachable"):
            raise
        return []


# The order Octo's apps show its Made for you lists in.
LIST_ORDER = ["liked", "newReleases", "rediscover", "deepCuts"]


def cmd_home(_args, cfg):
    lists = soft(lambda: all_playlists(cfg))
    made = [p for p in lists if p["octo"] in LIST_ORDER]
    made.sort(key=lambda p: LIST_ORDER.index(p["octo"]))
    shelves = [
        section("made", made),
        section("stations", [station(p) for p in lists if p["octo"] == "station"]),
        section("popular", soft(lambda: top_songs(call(cfg, "getTopChart", count=20).get("topSongs")))),
        section("recent", soft(lambda: album_list(cfg, "recent", 12))),
        section("newest", soft(lambda: album_list(cfg, "newest", 12))),
        section("frequent", soft(lambda: album_list(cfg, "frequent", 12))),
    ]
    return {"sections": [s for s in shelves if s]}


def cmd_explore(_args, cfg):
    def charts():
        r = call(cfg, "getCharts").get("charts") or {}
        return items(r.get("chart"), chart, 40)

    def octo_lists():
        # Octo's other lists: by genre, decade, year, country, artist...
        return [p for p in all_playlists(cfg) if p["octo"] and p["octo"] not in LIST_ORDER
                and p["octo"] not in ("chart", "station", "upkeep", "review", "duplicates")]

    def genres():
        g = as_list((call(cfg, "getGenres").get("genres") or {}).get("genre"))
        g = [x for x in g if isinstance(x, dict) and x.get("value") and number(x.get("songCount")) > 0]
        g.sort(key=lambda x: -number(x.get("songCount")))
        return [{"type": "genre", "id": text(x["value"], 120), "title": text(x["value"], 120),
                 "count": number(x.get("songCount")), "albums": number(x.get("albumCount"))} for x in g[:60]]

    shelves = [
        section("charts", soft(charts)),
        section("lists", soft(octo_lists)),
        section("random", soft(lambda: album_list(cfg, "random", 12))),
        section("genres", soft(genres)),
    ]
    return {"sections": [s for s in shelves if s]}


def not_episode(value):
    """Episodes are the widget's own: never starred, scrobbled or kept on Octo."""
    if is_episode_id(value):
        raise Fail("not a song")
    return value


def cmd_star(args, cfg):
    not_episode(args.get("id"))
    kind = args.get("kind") or "song"
    field = {"song": "id", "album": "albumId", "artist": "artistId"}.get(kind)
    if not field:
        raise Fail("bad kind")
    call(cfg, "star" if args.get("on") else "unstar", **{field: safe_id(args.get("id"))})
    return {"starred": bool(args.get("on"))}


def cmd_lyrics(args, cfg):
    sid = safe_id(args.get("id"))
    try:
        r = call(cfg, "getLyricsBySongId", id=sid).get("lyricsList") or {}
    except Fail:
        r = {}
    for lyr in as_list(r.get("structuredLyrics")):
        if not isinstance(lyr, dict):
            continue
        lines = []
        for ln in as_list(lyr.get("line"))[:2000]:
            if isinstance(ln, dict):
                lines.append({"t": number(ln.get("start"), 0, 24 * 3600 * 1000) / 1000.0 if "start" in ln else -1,
                              "text": text(ln.get("value"), 400)})
        if lines:
            return {"synced": bool(lyr.get("synced")), "lines": lines}
    return {"synced": False, "lines": []}


def cmd_cover(args, cfg):
    cid = safe_id(args.get("id"))
    if cid.startswith(IMAGE_PREFIX):
        return podcast_image(cid)
    size = 512 if number(args.get("size")) > 160 else 160
    folder = os.path.join(cache_dir(), "covers")
    private_dir(cache_dir())
    private_dir(folder)
    name = "%s-%d.img" % (re.sub(r"[^A-Za-z0-9_-]", "_", cid), size)
    path = os.path.join(folder, name)
    if os.path.exists(path):
        os.utime(path, None)
        return {"path": path}
    data, ctype = fetch(api_url(cfg, "getCoverArt", {"id": cid, "size": size}), MAX_COVER)
    if not ctype.startswith("image/"):
        raise Fail("no cover")
    write_private(path, data, binary=True)
    if random.random() < 0.05:
        prune(folder, 800)
    return {"path": path}


def prune(folder, limit):
    try:
        files = [os.path.join(folder, n) for n in os.listdir(folder) if n.endswith(".img")]
        files.sort(key=os.path.getmtime, reverse=True)
        for p in files[limit:]:
            os.unlink(p)
    except OSError:
        pass


def cmd_scrobble(args, cfg):
    call(cfg, "scrobble", id=safe_id(not_episode(args.get("id"))), submission="true" if args.get("played") else "false")
    return {}


def cmd_playqueue(_args, cfg):
    """What the server holds as this user's playback: the queue the web player
    (or any other app) saved last."""
    r = call(cfg, "getPlayQueue").get("playQueue") or {}
    queue = songs(r.get("entry"))
    current = str(r.get("current") or "")
    index = next((i for i, s in enumerate(queue) if s["id"] == current), -1)
    return {
        "queue": queue,
        "index": index,
        "position": number(r.get("position"), 0, 24 * 3600 * 1000) / 1000.0,
        "changed": text(r.get("changed"), 40),
        "changedBy": text(r.get("changedBy"), 64),
    }


def cmd_savequeue(args, cfg):
    queue = [maybe_id(i) for i in as_list(args.get("ids"))]
    queue = [i for i in queue if i and not is_episode_id(i)]
    index = number(args.get("index"), 0, len(queue))
    # A window around the song playing keeps the request well under URL limits.
    start = max(0, index - 50)
    window = queue[start:start + 200]
    if not window:
        call(cfg, "savePlayQueue")
        return {}
    current = queue[index] if index < len(queue) else window[0]
    position = int(max(0.0, float(args.get("position") or 0)) * 1000)
    call(cfg, "savePlayQueue", id=window, current=current, position=position)
    return {}


def queue_arg(args, key="songs"):
    """The queue as the shell sent it: songs and podcast episodes, mixed."""
    queue = []
    for s in as_list(args.get(key))[:MAX_QUEUE]:
        if isinstance(s, dict):
            if s.get("type") == "episode":
                fixed = episode_arg(s)
            else:
                fixed = song(dict(s, coverArt=s.get("cover"), isExternal=s.get("external") is True))
            if fixed:
                queue.append(fixed)
    return queue


def cmd_play(args, cfg):
    queue = queue_arg(args)
    index = number(args.get("index"), 0, max(0, len(queue) - 1))
    if args.get("shuffle"):
        random.shuffle(queue)
        index = 0
    fresh = start_queue(cfg, queue, index)
    return {"queue": queue, "index": index, "fresh": fresh}


def cmd_enqueue(args, cfg):
    with PLAYER_LOCK:
        return _enqueue(args, cfg)


def _enqueue(args, cfg):
    """Add songs after the one playing ("next") or at the end ("end")."""
    adding = queue_arg(args)
    queue = queue_arg(args, "queue")
    if not adding:
        raise Fail("nothing to add")
    if not queue or not mpv_alive():
        start_queue(cfg, adding, 0)
        return {"queue": adding, "index": 0, "started": True}
    index = number(args.get("index"), 0, len(queue))
    at = index + 1 if args.get("mode") == "next" else len(queue)
    if any(s.get("source") == "stream" for s in adding) and not mpv_streams():
        # Added to an mpv that can't stream it: the queue starts again in a
        # new one, from the item playing (its place is lost: a rare case,
        # only once after an update).
        queue = queue[:at] + adding + queue[at:]
        start_queue(cfg, queue[:MAX_QUEUE], index)
        return {"queue": queue[:MAX_QUEUE], "index": index, "started": True, "fresh": True}
    for i, s in enumerate(adding):
        mpv_command(["loadfile", stream_url(cfg, s), "insert-at", at + i])
    queue = queue[:at] + adding + queue[at:]
    persist_queue(queue[:MAX_QUEUE])
    return {"queue": queue[:MAX_QUEUE], "index": index, "started": False}


def cmd_persist(args, _cfg):
    persist_queue(queue_arg(args, "queue"))
    return {}


def cmd_localqueue(_args):
    try:
        with open(os.path.join(runtime_dir(), "queue.json"), encoding="utf-8") as f:
            data = json.load(f)
        return {"queue": queue_arg(data, "queue")}
    except (OSError, ValueError, AttributeError):
        return {"queue": []}


# --- music video ----------------------------------------------------------------
# Finds the song's own music video on YouTube Music. Its search labels most
# results (OMV an official music video, ATV an art track: a still cover, UGC
# anyone's upload), but not every response carries the label, so a result is
# also judged by its title ("Official Video", "Clipe Oficial"), its channel
# (the artist's own) and its views. The best few are downloaded, video only,
# until one is a moving picture and not a still cover. An official clip is
# often another edit than the album track (a longer intro), so when the
# lengths differ the clip is lined up with the song by comparing how the
# loudness of both rises and falls. Matches and offsets are cached per song.

VIDEO_ID = re.compile(r"^[A-Za-z0-9_-]{11}$")
VIDEO_SAME = 1.5             # seconds: lengths this close need no lining up
VIDEO_KEEP = 60              # videos kept on disk, the oldest played go first
VIDEO_KEEP_MIN = 5           # fewer, and fetching the next song could drop the one playing
VIDEO_HEIGHT = 480           # lines the clip has at most, unless the settings say otherwise
VIDEO_TRIES = 3              # candidates downloaded at most, looking for a moving one
VIDEO_BAD = ("live", "ao vivo", "en vivo", "cover", "lyric", "letra", "reaction", "karaoke",
             "instrumental", "remix", "acoustic", "acustico", "reanimation", "demo",
             "nightcore", "sped up", "slowed", "8d", "drum", "guitar", "bass")
VIDEO_CLIP_WORDS = ("official video", "official music video", "official mv", "clipe oficial",
                    "video oficial", "vídeo oficial", "videoclipe", "videoclip", "clip officiel",
                    "offizielles video", "music video")
YTM_SEARCH = "https://music.youtube.com/youtubei/v1/search?prettyPrint=false"
YTM_VIDEOS = "EgWKAQIQAWoKEAMQBBAJEAoQBQ%3D%3D"   # the search's "Videos" filter
VIEWS = re.compile(r"^([\d.]+)\s*([KMB]?)\s+views?$")
ENV_RATE = 8000              # Hz the audio is decoded at for lining up
ENV_HOP = 400                # samples per loudness frame: 20 frames a second
ENV_FPS = ENV_RATE / ENV_HOP


def norm_words(value):
    s = str(value or "").lower()
    s = re.sub(r"[\(\[].*?[\)\]]", " ", s)            # (feat ...), [Remastered]
    s = re.sub(r"\b(feat|ft|featuring)\b.*", " ", s)
    s = s.replace("'", "").replace("’", "")
    return [w for w in re.split(r"[^a-z0-9]+", s) if w]


def all_words(value):
    s = str(value or "").lower().replace("'", "").replace("’", "")
    return [w for w in re.split(r"[^a-z0-9]+", s) if w]


def ytm_search(query):
    body = {"context": {"client": {"clientName": "WEB_REMIX", "clientVersion": "1.20251201.01.00",
                                   "hl": "en"}},
            "query": query, "params": YTM_VIDEOS}
    req = urllib.request.Request(YTM_SEARCH, data=json.dumps(body).encode(), headers={
        "Content-Type": "application/json", "User-Agent": "Mozilla/5.0",
        "Origin": "https://music.youtube.com"})
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
            data = json.loads(resp.read(MAX_RESPONSE + 1)[:MAX_RESPONSE])
    except (urllib.error.URLError, OSError, ValueError, TimeoutError):
        raise Fail("YouTube Music unreachable")
    found = []

    def runs(col):
        r = col.get("musicResponsiveListItemFlexColumnRenderer", {}).get("text", {}).get("runs", [])
        return [str(x.get("text", "")) for x in r if isinstance(x, dict)]

    def walk(o):
        if isinstance(o, dict):
            item = o.get("musicResponsiveListItemRenderer")
            if isinstance(item, dict):
                blob = json.dumps(item)
                vid = re.search(r'"videoId": "([A-Za-z0-9_-]{11})"', blob)
                kind = re.search(r'"musicVideoType": "(\w+)"', blob)
                cols = [runs(c) for c in item.get("flexColumns", []) if isinstance(c, dict)]
                if vid and len(cols) >= 2:
                    meta = [t.strip() for t in cols[1] if t.strip() and t.strip() != "•"]
                    secs, views = 0, 0
                    for t in meta:
                        m = VIEWS.match(t)
                        if m:
                            views = int(float(m.group(1)) * {"": 1, "K": 1e3, "M": 1e6, "B": 1e9}[m.group(2)])
                        elif re.match(r"^\d+(:\d\d)+$", t):
                            secs = 0
                            for part in t.split(":"):
                                secs = secs * 60 + int(part)
                    found.append({"id": vid.group(1), "kind": kind.group(1) if kind else "",
                                  "title": text("".join(cols[0])), "artist": text(meta[0] if meta else ""),
                                  "duration": secs, "views": views})
                return
            for v in o.values():
                walk(v)
        elif isinstance(o, list):
            for v in o:
                walk(v)

    walk(data)
    return found[:25]


def artist_names(artist):
    """The credit whole and each artist in it: a joint song's video is on one
    of their channels ("A, B & C" is posted by C)."""
    whole = " ".join(norm_words(artist))
    parts = re.split(r",|&|;|/|\s+(?:feat\.?|ft\.?|featuring|with|x)\s+",
                     str(artist or ""), flags=re.I)
    names = [whole] + [" ".join(norm_words(p)) for p in parts]
    return [n for i, n in enumerate(names) if n and n not in names[:i]]


def contains_run(words, run):
    n = len(run)
    return any(words[i:i + n] == run for i in range(len(words) - n + 1))


def score_clip(c, artist, title, duration):
    """How likely a result is the song's own clip; None when it is not."""
    if c["kind"] == "MUSIC_VIDEO_TYPE_ATV":
        return None                                    # an art track: a still cover
    twords, awords = norm_words(title), norm_words(artist)
    low = c["title"].lower()
    cwords = all_words(low)
    if not twords or not contains_run(cwords, twords):
        return None
    if len(cwords) - len(twords) > len(awords) + 6:
        return None
    if any(b in low and b not in str(title).lower() for b in VIDEO_BAD):
        return None
    channel = " ".join(all_words(c["artist"]))
    names = artist_names(artist)
    own = any(channel == n or channel.replace(" ", "") == n.replace(" ", "") + "vevo"
              for n in names)
    if names and not own and not any(contains_run(cwords, n.split()) or n in channel
                                     for n in names):
        return None                                    # neither by nor naming the artist
    if duration > 0 and c["duration"]:
        diff = c["duration"] - duration
        if diff < -30 or diff > 120:                   # far shorter, or a long cut
            return None
    score = 0.0
    if c["kind"] == "MUSIC_VIDEO_TYPE_OMV":
        score += 6
    elif c["kind"] == "MUSIC_VIDEO_TYPE_UGC":
        score -= 3
    if any(w in low for w in VIDEO_CLIP_WORDS):
        score += 5
    if own:
        score += 4
    if c["views"]:
        score += math.log10(max(1, c["views"])) / 2    # a million views: +3
    return score


def find_candidates(artist, title, duration, skip=()):
    """The best few clips, leaving out `skip`: clips already turned down."""
    scored = []
    for c in ytm_search("%s %s" % (artist, title)):
        if c["id"] in skip:
            continue
        s = score_clip(c, artist, title, duration)
        if s is not None and s >= 4:
            scored.append((s, c))
    scored.sort(key=lambda sc: -sc[0])
    return [dict(c, score=round(s, 1)) for s, c in scored[:VIDEO_TRIES]]


def ytdlp(args, timeout=25, tries=2):
    """yt-dlp, tried again once: YouTube refuses a download now and then (403)."""
    for attempt in range(tries):
        try:
            out = subprocess.run(["yt-dlp", "-q", "--no-warnings", "--no-playlist"] + args,
                                 capture_output=True, text=True, timeout=timeout)
        except FileNotFoundError:
            raise Fail("yt-dlp is not installed")
        except subprocess.TimeoutExpired:
            raise Fail("yt-dlp timed out")
        if out.returncode == 0:
            return out.stdout
        last = (out.stderr or "").strip().splitlines()[-1:] or [""]
        if attempt + 1 < tries:
            time.sleep(1)
    raise Fail(text("yt-dlp failed: " + last[0], 200))


def is_moving(path):
    """False for a still cover: sampled once a second, its frames barely change."""
    try:
        out = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-i", path, "-vf",
                              "fps=1,scale=32:18,format=gray", "-f", "rawvideo", "-"],
                             capture_output=True, timeout=60).stdout
    except (FileNotFoundError, subprocess.TimeoutExpired):
        return True
    size = 32 * 18
    frames = [out[i:i + size] for i in range(0, len(out) - size + 1, size)]
    if len(frames) < 10:
        return True
    changes = [sum(abs(x - y) for x, y in zip(a, b)) / size for a, b in zip(frames, frames[1:])]
    return sum(1 for d in changes if d > 4) >= len(changes) * 0.2


def envelope(pcm):
    """How the loudness rises, 20 times a second: what lines two recordings up."""
    a = array.array("h")
    a.frombytes(pcm[: len(pcm) // 2 * 2])
    levels = []
    for i in range(0, len(a) - ENV_HOP, ENV_HOP):
        frame = a[i:i + ENV_HOP:4]
        levels.append(math.log1p(sum(x * x for x in frame) / len(frame)))
    rises = [max(0.0, levels[i] - levels[i - 1]) for i in range(1, len(levels))]
    mean = sum(rises) / len(rises) if rises else 0
    return [r - mean for r in rises]


def decode(src_args, data=None):
    try:
        out = subprocess.run(["ffmpeg", "-v", "error", "-nostdin"] + src_args +
                             ["-t", "300", "-ac", "1", "-ar", str(ENV_RATE), "-f", "s16le", "-"],
                             input=data, capture_output=True, timeout=60)
    except (FileNotFoundError, subprocess.TimeoutExpired):
        raise Fail("ffmpeg failed")
    return out.stdout


def line_up(cfg, song_id, video_id, diff):
    """Seconds the clip runs ahead of the song, and how sure that is (0-1)."""
    with tempfile.TemporaryDirectory() as tmp:
        clip_audio = os.path.join(tmp, "a")
        ytdlp(["-f", "wa[protocol^=http]/ba[protocol^=http]/wa", "-o", clip_audio,
               "https://www.youtube.com/watch?v=" + video_id], timeout=90)
        clip = envelope(decode(["-i", clip_audio]))
    # The song comes from the server. Its URL carries a token, so it goes to
    # ffmpeg on stdin, never on a command line.
    data, _ = fetch(api_url(cfg, "stream", {"id": song_id, "format": "mp3", "maxBitRate": 128}),
                    40 * 1024 * 1024)
    song = envelope(decode(["-i", "pipe:0"], data))
    return best_offset(song, clip, diff)


def best_offset(song, clip, diff):
    """Seconds `clip` runs ahead of `song` (two envelopes), and how sure (0-1).

    Extra length is nearly always an intro or an outro, so the clip runs ahead
    by between 0 and the difference in length, give or take 5 s. Songs repeat
    themselves: a wider search finds the second chorus under the first.
    """
    start = int(10 * ENV_FPS)
    probe = song[start:start + int(60 * ENV_FPS)]      # a minute, from 10 s in
    if len(probe) < 20 * ENV_FPS or len(clip) < 20 * ENV_FPS:
        return 0.0, 0.0
    norm = math.sqrt(sum(x * x for x in probe)) or 1.0
    low, high = int((min(0, diff) - 5) * ENV_FPS), int((max(0, diff) + 5) * ENV_FPS) + 1
    scores = []
    for lag in range(low, high):
        at = start + lag
        if at < 0 or at + len(probe) > len(clip):
            scores.append(-1.0)
            continue
        seg = clip[at:at + len(probe)]
        sn = math.sqrt(sum(x * x for x in seg)) or 1.0
        scores.append(sum(map(operator.mul, probe, seg)) / (norm * sn))
    best = max(range(len(scores)), key=scores.__getitem__)
    rest = sorted(x for i, x in enumerate(scores) if abs(i - best) > ENV_FPS and x > -1)
    typical = rest[len(rest) // 2] if rest else 0.0
    return (best + low) / ENV_FPS, round(max(0.0, min(1.0, scores[best] - typical)), 3)


def video_cache():
    path = os.path.join(cache_dir(), "videos.json")
    try:
        with open(path) as f:
            data = json.load(f)
        return path, data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return path, {}


VIDEO_LOCK = threading.Lock()
VIDEO_SONG_LOCKS = {}


def song_lock(key):
    """One lookup per song at a time: the panel and the prefetch may ask at
    once, and two downloads of one clip would write the same file."""
    with VIDEO_LOCK:
        return VIDEO_SONG_LOCKS.setdefault(key, threading.Lock())


def video_format(height):
    return "bv*[height<={0}][vcodec^=avc1][ext=mp4]/bv*[height<={0}][ext=mp4]/bv*[height<={0}]".format(height)


def setting_number(value, default, low, high):
    """A number from the settings, kept in bounds; the default when unreadable."""
    try:
        return max(low, min(int(value), high))
    except (TypeError, ValueError):
        return default


def video_key(args):
    artist = text(args.get("artist"), 200)
    title = text(args.get("title"), 200)
    if not title:
        raise Fail("no title")
    return artist, title, "%s\x1f%s" % (artist.lower(), title.lower())


def save_video_hit(path, key, hit):
    with VIDEO_LOCK:
        _, cache = video_cache()
        cache[key] = hit
        write_private(path, json.dumps(cache))


def prune_videos(folder, limit):
    try:
        files = [os.path.join(folder, n) for n in os.listdir(folder) if n.endswith(".mp4")]
        files.sort(key=os.path.getmtime, reverse=True)
        for p in files[limit:]:
            os.unlink(p)
    except OSError:
        pass


def fetch_video(folder, video_id, height=VIDEO_HEIGHT):
    # The height is in the name: another quality is another download.
    path = os.path.join(folder, "%s.%dp.mp4" % (video_id, height))
    if not os.path.exists(path):
        # googlevideo refuses Range requests, which players need to seek, so
        # the video is fetched whole and played from disk.
        ytdlp(["-f", video_format(height), "--no-part", "-o", path + ".dl",
               "https://www.youtube.com/watch?v=" + video_id], timeout=120)
        os.replace(path + ".dl", path)
    os.utime(path, None)
    return path


def cmd_video(args, cfg):
    """The song's clip, found, downloaded and lined up; cached per song.

    `refresh` turns down the clip found before (and every one turned down
    already) and looks for the next best; once none is left it says so, and
    the refresh after that starts over from the best.
    """
    artist, title, key = video_key(args)
    song_id = maybe_id(args.get("id"))
    duration = number(args.get("duration"), 0, 24 * 3600)
    height = setting_number(args.get("height"), VIDEO_HEIGHT, 144, 2160)
    keep = setting_number(args.get("keep"), VIDEO_KEEP, VIDEO_KEEP_MIN, 1000)
    refresh = bool(args.get("refresh"))
    # Streamed (the settings' Stream): found and lined up, never downloaded,
    # so not checked to be a moving picture either.
    stream = args.get("stream") is True
    folder = os.path.join(cache_dir(), "videos")
    private_dir(cache_dir())
    private_dir(folder)
    with song_lock(key):
        path, cache = video_cache()
        hit = cache.get(key)
        valid = isinstance(hit, dict) and hit.get("v") == 2
        if valid and not stream and hit.get("unchecked") and hit.get("found"):
            # Found while streaming: checked now it is downloaded, and a
            # still cover is turned down for the next best.
            mp4 = fetch_video(folder, hit["videoId"], height)
            if is_moving(mp4):
                hit.pop("unchecked")
            else:
                os.unlink(mp4)
                hit["rejected"] = list(hit.get("rejected") or []) + [hit["videoId"]]
                hit["tried"] = []
                refresh = True
        if not valid or refresh:
            skip = []
            if valid and refresh and not hit.get("exhausted"):
                skip = list(dict.fromkeys(list(hit.get("rejected") or []) + list(hit.get("tried") or [])))
            hit = {"v": 2, "found": False, "at": time.time(), "tried": [], "rejected": skip}
            for c in find_candidates(artist, title, duration, skip):
                if stream:
                    hit["tried"].append(c["id"])
                    hit.update(found=True, videoId=c["id"], title=c["title"], channel=c["artist"],
                               videoDuration=c["duration"], score=c["score"], unchecked=True)
                    break
                mp4 = fetch_video(folder, c["id"], height)
                hit["tried"].append(c["id"])
                if is_moving(mp4):
                    hit.update(found=True, videoId=c["id"], title=c["title"], channel=c["artist"],
                               videoDuration=c["duration"], score=c["score"])
                    break
                os.unlink(mp4)                         # a still cover: not worth keeping
            if not hit["found"] and skip:
                hit["exhausted"] = True                # every other clip was turned down
            prune_videos(folder, keep)
        result = dict(hit)
        if hit["found"]:
            vdur = hit.get("videoDuration") or 0
            # Lined up only once the song's length is known: an offset worked
            # out against no length would be cached wrong for good.
            if "offset" not in hit and duration > 0:
                if vdur and abs(vdur - duration) <= VIDEO_SAME:
                    hit["offset"], hit["sure"] = 0.0, 1.0
                elif song_id:
                    hit["offset"], hit["sure"] = line_up(cfg, song_id, hit["videoId"], vdur - duration)
            result.update(offset=hit.get("offset", 0.0), sure=hit.get("sure", 0.0))
            if not stream:
                result["path"] = fetch_video(folder, hit["videoId"], height)
        save_video_hit(path, key, hit)
    return result


# --- the video window -----------------------------------------------------------
# With the settings' Stream, nothing is downloaded: the picture plays in an
# mpv window of its own, streamed through yt-dlp, muted, and the shell keeps
# it in step over its socket. A Hyprland rule, added as it opens, floats it
# in the corner the pinned video uses, over every window, without taking
# the focus. Keys in it do nothing: a stray Space or q would set it apart
# from the sound.

VIDEO_WINDOW_CLASS = "omarchy-octo-video"
VIDEO_WINDOW_TITLE = "Octo video"
VIDEO_WINDOW_SIZE = (480, 270)
VIDEO_WINDOW_MOVE = {
    "top-left": ("40", "(monitor_h*0.04)"),
    "top-right": ("(monitor_w-window_w-40)", "(monitor_h*0.04)"),
    "bottom-left": ("40", "(monitor_h-window_h-40)"),
    "bottom-right": ("(monitor_w-window_w-40)", "(monitor_h-window_h-40)"),
}


def video_window_rule(corner):
    """The window's Hyprland rule, named, so adding it again replaces it.
    Built only from the fixed values above."""
    x, y = VIDEO_WINDOW_MOVE.get(corner, VIDEO_WINDOW_MOVE["bottom-right"])
    rule = ('hl.window_rule({ name = "%s", match = { class = "^%s$" }, float = true, pin = true, '
            'size = { %d, %d }, keep_aspect_ratio = true, no_initial_focus = true, move = { "%s", "%s" } })'
            % (VIDEO_WINDOW_CLASS, VIDEO_WINDOW_CLASS, VIDEO_WINDOW_SIZE[0], VIDEO_WINDOW_SIZE[1], x, y))
    try:
        subprocess.run(["hyprctl", "eval", rule], capture_output=True, timeout=5)
    except (FileNotFoundError, subprocess.TimeoutExpired):
        pass                                   # not Hyprland: an ordinary window


def video_socket_path():
    return os.path.join(runtime_dir(), "video.sock")


def video_window_command(command, timeout=2.0):
    """One command to the video window's mpv: True once it did it."""
    r = mpv_command(command, timeout, video_socket_path())
    return bool(r) and r.get("error") == "success"


def cmd_videowindow(args):
    """Shows a video in the window, `start` seconds in, paused (the shell
    starts it in step), or closes the window (`close`)."""
    if args.get("close"):
        video_window_command(["quit"])
        return {}
    url = youtube_stream(args.get("videoId"))
    height = setting_number(args.get("height"), VIDEO_HEIGHT, 144, 2160)
    start = number(args.get("start"), 0, 48 * 3600)
    if video_window_command(["loadfile", url, "replace", -1, "start=%d,pause=yes" % start]):
        return {"socket": video_socket_path()}
    # A window that wouldn't load it is replaced: a new one starts with it.
    if video_window_command(["get_property", "pid"], 0.5):
        video_window_command(["quit"])
        deadline = time.monotonic() + 3
        while video_window_command(["get_property", "pid"], 0.5) and time.monotonic() < deadline:
            time.sleep(0.05)
    private_dir(runtime_dir())
    try:
        os.unlink(video_socket_path())
    except FileNotFoundError:
        pass
    video_window_rule(args.get("corner"))
    proc = subprocess.Popen(
        ["mpv", "--no-terminal", "--idle=yes", "--force-window=yes", "--keep-open=yes",
         "--ytdl=yes", "--script-opts=ytdl_hook-exclude=.", "--ytdl-format=" + video_format(height) + "/b",
         "--no-audio", "--osc=no", "--no-input-default-bindings", "--input-vo-keyboard=no",
         "--title=" + VIDEO_WINDOW_TITLE, "--wayland-app-id=" + VIDEO_WINDOW_CLASS,
         "--input-ipc-server=" + video_socket_path(),
         "--start=%d" % start, "--pause=yes", url],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        start_new_session=True, close_fds=True)
    threading.Thread(target=proc.wait, daemon=True).start()
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if os.path.exists(video_socket_path()) and video_window_command(["get_property", "pid"], 0.5):
            return {"socket": video_socket_path()}
        time.sleep(0.1)
    raise Fail("mpv did not start")


def cmd_videooffset(args, cfg):
    """Sets by hand how far the song's clip runs ahead of it, in seconds."""
    _, _, key = video_key(args)
    try:
        offset = round(max(-600.0, min(float(args.get("offset")), 600.0)), 2)
    except (TypeError, ValueError):
        raise Fail("no offset")
    with song_lock(key):
        path, cache = video_cache()
        hit = cache.get(key)
        if not isinstance(hit, dict) or not hit.get("found"):
            raise Fail("no video for this song")
        hit.update(offset=offset, sure=1.0, manual=True)
        save_video_hit(path, key, hit)
    return {"offset": offset, "sure": 1.0}


# --- podcasts --------------------------------------------------------------------
# Octo hands the Subsonic podcast endpoints to Navidrome, which answers them
# all with 501, so podcasts live here: subscriptions are a list of feed URLs
# beside the config, feeds are fetched straight from their hosts and read
# here, and episodes play in the same mpv from their enclosure URL. Nothing
# about them ever goes to Octo. Feeds are untrusted: every value is bounded,
# URLs must be http(s), and a document with a DTD is refused.

FEED_TTL = 3600              # seconds a fetched feed is used before it is fetched again
FEED_RETRY = 600             # seconds before a feed that failed is tried again
MAX_FEED = 16 * 1024 * 1024
MAX_OPML = 2 * 1024 * 1024
MAX_FEEDS = 500
MAX_EPISODES = 300           # newest kept per show
MAX_LATEST = 50
MAX_URL = 2000
MAX_PROGRESS = 5000
PLAYED_AT = 0.95             # past this much of an episode, it counts as played
IMAGE_PREFIX = "pimg-"
ITUNES_SEARCH = "https://itunes.apple.com/search?"
PODCAST_LOCK = threading.Lock()


def podcast_file(name):
    """Subscriptions and progress sit beside the config, not in the cache:
    clearing the cache must not lose them."""
    return os.path.join(os.path.dirname(config_path()), name)


def read_json(path, default):
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, type(default)) else default
    except (OSError, ValueError):
        return default


def save_json(path, data):
    private_dir(os.path.dirname(path))
    write_private(path, json.dumps(data))


def web_url(value):
    """An http(s) URL from a feed or the listener, or "" for anything else.
    Never truncated: a cut URL would just fail to play."""
    s = str(value or "").strip().replace(" ", "%20")
    # Non-ASCII characters are sent as UTF-8 escapes: urllib cannot put them
    # on the wire as they are.
    s = "".join(c if ord(c) < 128 else urllib.parse.quote(c) for c in s)
    if not s or len(s) > MAX_URL or any(ord(c) < 33 or ord(c) == 127 for c in s):
        return ""
    try:
        parts = urllib.parse.urlsplit(s)
    except ValueError:
        return ""
    if parts.scheme.lower() not in ("http", "https") or not parts.netloc:
        return ""
    return s


def hashed(prefix, *parts):
    return prefix + hashlib.sha1("\x1f".join(parts).encode("utf-8")).hexdigest()[:24]


def is_episode_id(value):
    return str(value or "").startswith("ep-")


def web_fetch(url, limit):
    """fetch() for feeds, images and search: any http(s) host, with errors of
    their own (fetch's "auth failed" and "unreachable" are about Octo)."""
    url = web_url(url)
    if not url:
        raise Fail("bad feed address")
    try:
        return fetch(url, limit, opener=WEB_OPENER)
    except Fail as e:
        raise Fail("feed too large" if str(e) == "response too large" else "feed unreachable")


def plain_text(value, limit=MAX_TEXT):
    """Show notes come as HTML: tags dropped, entities read, spaces collapsed."""
    s = re.sub(r"<[^>]*>", " ", str(value or "")[:20000])
    return text(re.sub(r"\s+", " ", html.unescape(s)).strip(), limit)


def parse_duration(value):
    """itunes:duration: seconds, MM:SS or HH:MM:SS; 0 when unreadable."""
    s = str(value or "").strip()
    try:
        parts = [float(p) for p in s.split(":")] if s else []
        if not parts or len(parts) > 3 or any(p < 0 for p in parts):
            return 0
        secs = 0.0
        for p in parts:
            secs = secs * 60 + p
        return number(int(secs), 0, 48 * 3600)
    except (ValueError, OverflowError):
        return 0


def parse_date(value):
    """An RSS (RFC 822) or Atom (ISO 8601) date as epoch seconds; 0 when unreadable."""
    s = str(value or "").strip()[:80]
    if not s:
        return 0
    try:
        d = email.utils.parsedate_to_datetime(s)
    except (TypeError, ValueError, IndexError):
        try:
            d = datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))
        except ValueError:
            return 0
    try:
        if d.tzinfo is None:
            d = d.replace(tzinfo=datetime.timezone.utc)
        return number(int(d.timestamp()), 0, 2 ** 33)
    except (ValueError, OverflowError, OSError):
        return 0


def local(tag):
    """A tag without its namespace: RSS, Atom and the iTunes tags all read alike."""
    return tag.rsplit("}", 1)[-1] if isinstance(tag, str) else ""


def child(el, name, attr=None):
    for c in el:
        if local(c.tag) == name and (attr is None or c.get(attr)):
            return c
    return None


def child_text(el, *names):
    for name in names:
        c = child(el, name)
        if c is not None and (c.text or "").strip():
            return c.text.strip()
    return ""


def image_of(el):
    """itunes:image href, then RSS <image><url>, then Atom logo or icon."""
    c = child(el, "image", "href")
    if c is not None:
        return web_url(c.get("href"))
    c = child(el, "image")
    if c is not None:
        return web_url(child_text(c, "url"))
    return web_url(child_text(el, "logo", "icon"))


def author_of(el):
    c = child(el, "author")
    if c is not None and child_text(c, "name"):
        return child_text(c, "name")
    return child_text(el, "author", "creator", "managingEditor")


def enclosure_of(el):
    c = child(el, "enclosure", "url")
    if c is not None:
        return web_url(c.get("url"))
    for c in el:
        if local(c.tag) == "link" and c.get("rel") == "enclosure":
            return web_url(c.get("href"))
    return ""


class DtdFound(Exception):
    pass


def has_dtd(data):
    """True if the document declares a DTD or entities. Asked of a real XML
    parser, which reads the declared encoding and skips comments and CDATA, so
    show notes quoting "<!DOCTYPE html>" are fine. A document that does not
    parse counts too: it is refused either way."""
    def refuse(*_):
        raise DtdFound()
    parser = expat.ParserCreate()
    parser.StartDoctypeDeclHandler = refuse
    parser.EntityDeclHandler = refuse
    try:
        parser.Parse(data, True)
    except DtdFound:
        return True
    except expat.ExpatError:
        return True
    return False


def parse_feed(data, feed_url):
    """A show and its episodes, newest first, out of an RSS or Atom feed.
    Episodes without an http(s) enclosure are left out."""
    if has_dtd(data):
        raise Fail("not a podcast feed")
    try:
        root = ET.fromstring(data)
    except ET.ParseError:
        raise Fail("not a podcast feed")
    if local(root.tag) == "rss":
        channel = child(root, "channel")
        entries_tag = "item"
    elif local(root.tag) == "feed":
        channel, entries_tag = root, "entry"
    else:
        channel = None
    if channel is None:
        raise Fail("not a podcast feed")
    title = text(child_text(channel, "title")) or text(urllib.parse.urlsplit(feed_url).netloc) or "Podcast"
    show_image = image_of(channel)
    show = {
        "type": "podcast",
        "id": hashed("pod-", feed_url),
        "feed": feed_url,
        "title": title,
        "author": text(author_of(channel)),
        "description": plain_text(child_text(channel, "summary", "description", "subtitle"), 600),
        "cover": image_key(show_image),
    }
    episodes, seen, images = [], set(), set()
    for el in channel:
        if local(el.tag) != entries_tag:
            continue
        url = enclosure_of(el)
        if not url:
            continue
        guid = child_text(el, "guid", "id") or url
        eid = hashed("ep-", feed_url, guid)
        if eid in seen:
            continue
        seen.add(eid)
        image = image_of(el)
        images.add(image)
        episodes.append({
            "type": "episode",
            "id": eid,
            "guid": text(guid),
            "title": text(child_text(el, "title")) or "Episode",
            # The show where a song has its artist: Now, the bar and mpv's
            # playlist show it with nothing special to do.
            "artist": title,
            "show": title,
            "showId": show["id"],
            "feed": feed_url,
            "url": url,
            "cover": image_key(image or show_image),
            "duration": parse_duration(child_text(el, "duration")),
            "date": parse_date(child_text(el, "pubDate", "published", "updated", "date")),
        })
    episodes.sort(key=lambda e: -e["date"])
    episodes = episodes[:MAX_EPISODES]
    show["count"] = len(episodes)
    images.add(show_image)
    remember_images(images)
    return show, episodes


def image_key(url):
    """Covers are fetched by id (cmd_cover): an image URL from a feed gets one,
    kept with its URL, so the shell never fetches a feed's host itself."""
    return hashed(IMAGE_PREFIX, url) if url else ""


def remember_images(urls):
    urls = [u for u in set(urls) if u]
    if not urls:
        return
    path = os.path.join(cache_dir(), "podcast-images.json")
    with PODCAST_LOCK:
        known = read_json(path, {})
        fresh = {image_key(u): u for u in urls if image_key(u) not in known}
        if not fresh:
            return
        known.update(fresh)
        if len(known) > 20000:
            known = dict(list(known.items())[-10000:])
        private_dir(cache_dir())
        save_json(path, known)


def podcast_image(cid):
    url = read_json(os.path.join(cache_dir(), "podcast-images.json"), {}).get(cid)
    folder = os.path.join(cache_dir(), "covers")
    path = os.path.join(folder, "%s.img" % re.sub(r"[^A-Za-z0-9_-]", "_", cid))
    if os.path.exists(path):
        os.utime(path, None)
        return {"path": path}
    if not url:
        raise Fail("no cover")
    try:
        data, ctype = web_fetch(url, MAX_COVER)
    except Fail:
        raise Fail("no cover")
    if not ctype.startswith("image/"):
        raise Fail("no cover")
    private_dir(cache_dir())
    private_dir(folder)
    write_private(path, data, binary=True)
    return {"path": path}


def subscriptions():
    feeds = read_json(podcast_file("podcasts.json"), {}).get("feeds")
    return [u for u in (web_url(f) for f in as_list(feeds)) if u][:MAX_FEEDS]


def save_subscriptions(feeds):
    save_json(podcast_file("podcasts.json"), {"feeds": list(dict.fromkeys(feeds))[:MAX_FEEDS]})


def feed_cache_path(url):
    return os.path.join(cache_dir(), "podcasts", hashed("", url) + ".json")


def load_feed(url, refresh=False):
    """(show, episodes, error): from the cache within its hour, else fetched.
    A feed that fails keeps what was read of it before, with the error, so
    one broken feed never takes the list down."""
    path = feed_cache_path(url)
    cached = read_json(path, {})
    age = time.time() - (cached.get("at") or 0)
    if cached and not refresh and age < (FEED_RETRY if cached.get("error") else FEED_TTL):
        return cached.get("show"), cached.get("episodes") or [], cached.get("error") or ""
    try:
        data, _ = web_fetch(url, MAX_FEED)
        show, episodes = parse_feed(data, url)
        error = ""
    except Fail as e:
        show, episodes, error = cached.get("show"), cached.get("episodes") or [], str(e)
    if not show:
        show = {"type": "podcast", "id": hashed("pod-", url), "feed": url, "cover": "", "author": "",
                "description": "", "count": 0, "title": text(urllib.parse.urlsplit(url).netloc) or url[:80]}
    private_dir(cache_dir())
    private_dir(os.path.dirname(path))
    save_json(path, {"at": time.time(), "show": show, "episodes": episodes, "error": error})
    return show, episodes, error



def with_progress(episodes):
    """Episodes with where the listener is in each (position, played)."""
    progress = read_json(podcast_file("podcast-progress.json"), {})
    out = []
    for e in episodes:
        p = progress.get(e.get("id")) if isinstance(e, dict) else None
        p = p if isinstance(p, dict) else {}
        out.append(dict(e, position=float(p.get("p") or 0), played=p.get("played") is True,
                        video=p.get("v") is True))
    return out


def cmd_podcasts(args):
    """Every show subscribed to, and the newest episodes across them."""
    feeds = subscriptions()
    refresh = bool(args.get("refresh"))
    with ThreadPoolExecutor(6) as pool:
        loaded = list(pool.map(lambda u: load_feed(u, refresh), feeds))
    shows, latest = [], []
    for show, episodes, error in loaded:
        shows.append(dict(show, error=error, subscribed=True))
        latest.extend(episodes[:MAX_LATEST])
    shows.sort(key=lambda s: str(s.get("title") or "").casefold())
    latest.sort(key=lambda e: -(e.get("date") or 0))
    return {"shows": shows, "latest": with_progress(latest[:MAX_LATEST])}


def cmd_podcast(args):
    """One show and its episodes, newest first, subscribed to or not (a
    search result). The episodes are under "songs", as on every page."""
    url = web_url(args.get("feed"))
    if not url:
        raise Fail("bad feed address")
    show, episodes, error = load_feed(url, bool(args.get("refresh")))
    if not episodes and error:
        raise Fail(error)
    return {"item": dict(show, error=error, subscribed=url in subscriptions()), "songs": with_progress(episodes)}


def cmd_subscribe(args):
    """Subscribes to a feed once it reads as a podcast."""
    url = web_url(args.get("url"))
    if not url:
        raise Fail("bad feed address")
    show, _, error = load_feed(url, refresh=True)
    if error:
        raise Fail(error)
    with PODCAST_LOCK:
        feeds = subscriptions()
        if url not in feeds:
            if len(feeds) >= MAX_FEEDS:
                raise Fail("too many podcasts")
            save_subscriptions(feeds + [url])
    return {"item": dict(show, error="", subscribed=True)}


def cmd_unsubscribe(args):
    url = web_url(args.get("feed"))
    with PODCAST_LOCK:
        save_subscriptions([f for f in subscriptions() if f != url])
    return {"subscribed": False}


def opml_path(value, default):
    path = os.path.expanduser(str(value or "").strip() or default)
    if "\x00" in path or not os.path.isabs(path):
        raise Fail("bad path")
    return path


def cmd_opmlimport(args):
    """Subscribes to every feed of an OPML file. The feeds are not fetched
    here: one that fails shows so in the list."""
    path = opml_path(args.get("path"), "")
    try:
        with open(path, "rb") as f:
            data = f.read(MAX_OPML + 1)
    except OSError:
        raise Fail("no such file")
    if len(data) > MAX_OPML or has_dtd(data):
        raise Fail("not an OPML file")
    try:
        root = ET.fromstring(data)
    except ET.ParseError:
        raise Fail("not an OPML file")
    if local(root.tag).lower() != "opml":
        raise Fail("not an OPML file")
    found = []
    for el in root.iter():
        if local(el.tag) == "outline":
            url = web_url(el.get("xmlUrl") or el.get("xmlurl"))
            if url:
                found.append(url)
    with PODCAST_LOCK:
        feeds = subscriptions()
        fresh = [u for u in dict.fromkeys(found) if u not in feeds]
        added = fresh[:max(0, MAX_FEEDS - len(feeds))]
        save_subscriptions(feeds + added)
    return {"added": len(added), "found": len(found), "count": len(feeds) + len(added)}


def opml_document(feeds):
    root = ET.Element("opml", version="2.0")
    ET.SubElement(ET.SubElement(root, "head"), "title").text = "Podcasts"
    body = ET.SubElement(root, "body")
    for url in feeds:
        show = read_json(feed_cache_path(url), {}).get("show") or {}
        title = text(show.get("title")) or url
        ET.SubElement(body, "outline", type="rss", text=title, title=title, xmlUrl=url)
    return ET.tostring(root, encoding="unicode", xml_declaration=True) + "\n"


def cmd_opmlexport(args):
    """Writes the subscriptions to an OPML file, ~/podcasts.opml unless told."""
    path = opml_path(args.get("path"), "~/podcasts.opml")
    feeds = subscriptions()
    if not feeds:
        raise Fail("no podcasts")
    try:
        write_private(path, opml_document(feeds))
    except OSError:
        raise Fail("cannot write there")
    return {"path": path, "count": len(feeds)}


def cmd_podcastsearch(args):
    """Podcasts by name, from Apple's directory (no key needed)."""
    q = text(args.get("q"), 120).strip()
    if not q:
        return {"items": []}
    url = ITUNES_SEARCH + urllib.parse.urlencode({"media": "podcast", "entity": "podcast", "term": q, "limit": 25})
    try:
        data, _ = web_fetch(url, MAX_RESPONSE)
        found = json.loads(data.decode("utf-8")).get("results")
    except (Fail, ValueError, UnicodeDecodeError, AttributeError):
        raise Fail("podcast search failed")
    feeds = set(subscriptions())
    result, images = [], []
    for r in as_list(found):
        feed = web_url(r.get("feedUrl")) if isinstance(r, dict) else ""
        if not feed:
            continue
        image = web_url(r.get("artworkUrl600") or r.get("artworkUrl100"))
        images.append(image)
        result.append({"type": "podcast", "id": hashed("pod-", feed), "feed": feed,
                       "title": text(r.get("collectionName") or r.get("trackName")) or "Podcast",
                       "author": text(r.get("artistName")), "cover": image_key(image),
                       "count": number(r.get("trackCount"), 0, 100000), "subscribed": feed in feeds})
    remember_images(images)
    return {"items": result[:25]}


def cmd_episodeprogress(args):
    """Saves where the listener is in an episode, or marks it played or not.
    Local only. Past 95% it counts as played; marked unplayed, it starts over."""
    eid = maybe_id(args.get("id"))
    if not is_episode_id(eid):
        raise Fail("bad id")
    with PODCAST_LOCK:
        path = podcast_file("podcast-progress.json")
        progress = read_json(path, {})
        old = progress.get(eid) if isinstance(progress.get(eid), dict) else {}
        duration = number(args.get("duration"), 0, 48 * 3600) or number(old.get("d"), 0, 48 * 3600)
        if "played" in args:
            played, position = args.get("played") is True, 0.0
        elif "video" in args and "position" not in args:
            played, position = old.get("played") is True, float(old.get("p") or 0)
        else:
            try:
                position = float(args.get("position"))
            except (TypeError, ValueError):
                raise Fail("no position")
            if not math.isfinite(position):
                raise Fail("no position")
            position = max(0.0, min(position, 48 * 3600.0))
            played = old.get("played") is True or (duration > 0 and position >= PLAYED_AT * duration)
        progress.pop(eid, None)
        video = args.get("video") is True if "video" in args else old.get("v") is True
        progress[eid] = {"p": round(position, 1), "d": duration, "played": played, "at": int(time.time())}
        if video:
            progress[eid]["v"] = True
        if len(progress) > MAX_PROGRESS:
            progress = dict(sorted(progress.items(), key=lambda kv: (kv[1] or {}).get("at", 0))[-MAX_PROGRESS:])
        save_json(path, progress)
    return {"id": eid, "position": round(position, 1), "played": played, "video": video}


# --- episode videos ----------------------------------------------------------
# Many shows put each episode on YouTube too. Asked for one ("Watch video"),
# the helper searches YouTube for the episode's title and keeps the upload of
# a channel named like the show, about as long as the episode. Its sound then
# plays in mpv instead of the feed's audio (ads differ between the two, so
# one can't be kept in step with the other), and the panel shows its picture.
# How depends on the settings' video source:
#   download  the video is downloaded whole, picture and sound (minutes),
#             then mpv plays that file;
#   both      mpv streams its sound from YouTube at once, while the picture
#             alone is downloaded for the panel;
#   stream    mpv streams its sound, and the picture streams in a window.
# Hour-long files are big: one is kept unless the settings say more.

EPISODE_VIDEO_KEEP = 1        # episode videos kept on disk (the setting), the oldest played go first
EPISODE_VIDEO_TRIES = 8       # search results looked at
EPISODE_VIDEO_SPAN = 0.25     # how far the video's length may be from the episode's
EPISODE_VIDEO_TIMEOUT = 1800  # seconds a download may take


def episode_video_index():
    return os.path.join(cache_dir(), "episode-videos.json")


def episode_video_dir():
    return os.path.join(cache_dir(), "episode-videos")


# What an episode's video is downloaded as: picture and sound (mpv plays
# it), or the picture alone (the panel shows it while the sound streams).
VIDEO_FILES = {"av": "%s.av.mp4", "v": "%s.v.mp4"}


def episode_video(eid):
    """What was found for the episode: its video's id, title and length."""
    hit = read_json(episode_video_index(), {}).get(eid)
    if not isinstance(hit, dict) or not hit.get("found") or not VIDEO_ID.match(str(hit.get("videoId") or "")):
        return None
    # Its sound is the one playing: in step by nature, nothing to line up.
    return dict(hit, offset=0.0, sure=1.0)


def episode_video_file(hit, kind):
    """The video's file of that kind, if it is on disk."""
    path = os.path.join(episode_video_dir(), VIDEO_FILES[kind] % hit["videoId"])
    return path if os.path.isfile(path) else None


def youtube_stream(video_id):
    """What mpv streams a video's sound from. Only `ytdl://` addresses go
    through yt-dlp in mpv (start_queue), and only the helper writes them,
    from an id it checked: never a feed's address."""
    if not VIDEO_ID.match(str(video_id or "")):
        raise Fail("bad id")
    return "ytdl://https://www.youtube.com/watch?v=" + video_id


def show_name(show):
    """"Byte Talk - A Weekly Show About Code" -> "Byte Talk"."""
    return re.split(r"\s+[-–—|:]\s+", str(show or ""), maxsplit=1)[0].strip()


def episode_title(title):
    """The title without the feed's numbering ("1062:", "#12", "Ep. 5"):
    videos rarely carry it, and searching with it can find nothing."""
    return re.sub(r"^\s*(ep(isode)?\.?\s*)?#?\d+\s*[:.\-–—|]?\s*", "", str(title or ""), flags=re.I).strip()


def episode_words(title):
    return set(all_words(episode_title(title)))


def score_episode_video(c, show, title, duration):
    """How likely a search result is the episode's video; None when it isn't."""
    want = episode_words(title)
    if not want:
        return None
    cover = len(want & set(all_words(c.get("title")))) / len(want)
    # The show's own channel is named from its title ("Byte Talk" for "Byte
    # Talk - A Weekly Show About Code"); "Byte Talk Silicon" is someone else.
    channel = set(all_words(c.get("channel")))
    own = bool(channel) and channel <= set(all_words(show))
    if cover < (0.6 if own else 0.9):
        return None
    score = cover * 2 + (1 if own else 0)
    vdur = c.get("duration") or 0
    if duration > 0 and vdur > 0:
        off = abs(vdur - duration) / duration
        if off > EPISODE_VIDEO_SPAN:
            return None
        score += 1 - off / EPISODE_VIDEO_SPAN
    return round(score, 2)


def yt_search(query, count=EPISODE_VIDEO_TRIES):
    """YouTube's own search (yt-dlp): uploads of every kind, not only music."""
    try:
        data = json.loads(ytdlp(["--flat-playlist", "-J", "ytsearch%d:%s" % (count, text(query, 300))],
                                timeout=60))
    except ValueError:
        raise Fail("YouTube unreachable")
    found = []
    for e in as_list(data.get("entries") if isinstance(data, dict) else None):
        if isinstance(e, dict) and VIDEO_ID.match(str(e.get("id") or "")):
            found.append({"id": e["id"], "title": text(e.get("title"), 300),
                          "channel": text(e.get("channel") or e.get("uploader"), 200),
                          "duration": number(e.get("duration"), 0, 48 * 3600)})
    return found


def fetch_episode_video(video_id, height, kind="av", keep=EPISODE_VIDEO_KEEP):
    """The video, with its sound ("av") or without ("v"), as one mp4 in the
    episode videos folder."""
    folder = episode_video_dir()
    path = os.path.join(folder, VIDEO_FILES[kind] % video_id)
    if not os.path.isfile(path):
        if kind == "av":
            fmt = ("bv*[height<={0}][vcodec^=avc1][ext=mp4]+ba[ext=m4a]/bv*[height<={0}][ext=mp4]+ba[ext=m4a]/"
                   "b[height<={0}][ext=mp4]/bv*[height<={0}]+ba").format(height)
        else:
            fmt = video_format(height)
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            ytdlp(["-f", fmt,
                   "--merge-output-format", "mp4", "-o", os.path.join(tmp, "v.%(ext)s"),
                   "https://www.youtube.com/watch?v=" + video_id], timeout=EPISODE_VIDEO_TIMEOUT, tries=1)
            got = [n for n in os.listdir(tmp) if n.endswith(".mp4")]
            if not got:
                raise Fail("video unplayable")
            os.replace(os.path.join(tmp, got[0]), path)
    os.utime(path, None)
    prune_videos(folder, keep)
    return path


def cmd_episodevideo(args):
    """The episode's video, found, and downloaded as `fetch` says: "av"
    (picture and sound), "v" (the picture alone), or "none" (found only, to
    be streamed). What was found is kept; `path` is the file fetched.

    `refresh` turns the one found down for the next best, as for songs."""
    eid = maybe_id(args.get("id"))
    if not is_episode_id(eid):
        raise Fail("bad id")
    title, show = text(args.get("title"), 300), text(args.get("show"), 300)
    duration = number(args.get("duration"), 0, 48 * 3600)
    height = setting_number(args.get("height"), VIDEO_HEIGHT, 144, 2160)
    keep = setting_number(args.get("keep"), EPISODE_VIDEO_KEEP, 1, 20)
    refresh = bool(args.get("refresh"))
    fetch = args.get("fetch") if args.get("fetch") in ("av", "v", "none") else "av"
    private_dir(cache_dir())
    private_dir(episode_video_dir())

    def answer(hit):
        if fetch == "none":
            return hit
        path = fetch_episode_video(hit["videoId"], height, fetch, keep)
        return dict(hit, path=path)

    with song_lock(eid):
        old = read_json(episode_video_index(), {}).get(eid)
        old = old if isinstance(old, dict) else None
        have = episode_video(eid)
        if have and not refresh:
            return answer(have)
        skip = []
        if old and refresh and not old.get("exhausted"):
            skip = list(dict.fromkeys(list(old.get("rejected") or []) + ([old["videoId"]] if old.get("videoId") else [])))
        hit = {"found": False, "at": int(time.time()), "rejected": skip}
        scored = []
        for c in yt_search("%s %s" % (show_name(show), episode_title(title))):
            s = None if c["id"] in skip else score_episode_video(c, show, title, duration)
            if s is not None:
                scored.append((s, c))
        if scored:
            c = max(scored, key=lambda sc: sc[0])[1]
            hit.update(found=True, videoId=c["id"], title=c["title"], channel=c["channel"],
                       videoDuration=c["duration"])
        elif skip:
            hit["exhausted"] = True
        if old and old.get("found") and not hit["found"]:
            # None other: the one found stays (it may be playing), marked so
            # the next try starts over; the answer still says none.
            reply = hit
            hit = dict(old, rejected=skip, exhausted=True)
        else:
            reply = None
        with PODCAST_LOCK:
            index = read_json(episode_video_index(), {})
            index.pop(eid, None)
            index[eid] = hit
            if len(index) > MAX_PROGRESS:
                index = dict(list(index.items())[-MAX_PROGRESS:])
            save_json(episode_video_index(), index)
        found = episode_video(eid)
        if reply or not found:
            return reply or hit
        return answer(found)


def episode_arg(s):
    """An episode as the shell sent it back (play, queue): checked again, its
    URL above all, since it goes to mpv as it is."""
    eid, url = maybe_id(s.get("id")), web_url(s.get("url"))
    if not is_episode_id(eid) or not url:
        return None
    try:
        position = float(s.get("position") or 0)
    except (TypeError, ValueError):
        position = 0.0
    entry = {
        "type": "episode",
        "id": eid,
        "title": text(s.get("title")) or "Episode",
        "artist": text(s.get("artist") or s.get("show")),
        "show": text(s.get("show")),
        "showId": maybe_id(s.get("showId")),
        "feed": web_url(s.get("feed")),
        "url": url,
        "cover": maybe_id(s.get("cover")),
        "duration": number(s.get("duration"), 0, 48 * 3600),
        "date": number(s.get("date"), 0, 2 ** 33),
        "position": max(0.0, min(position, 48 * 3600.0)) if math.isfinite(position) else 0.0,
        "played": s.get("played") is True,
    }
    # Watched: its video's sound plays, streamed or from the file downloaded
    # with it. Without either, the feed's audio.
    video = episode_video(eid) if s.get("video") is True else None
    source = s.get("source") if s.get("source") in ("file", "stream") else "file"
    if video and (source == "stream" or episode_video_file(video, "av")):
        entry.update(video=True, source=source, videoDuration=number(video.get("videoDuration"), 0, 48 * 3600))
    return entry


# Commands that need no server config: podcasts are the widget's own.
OFFLINE = {"status": cmd_status, "configure": cmd_configure, "localqueue": cmd_localqueue,
           "podcasts": cmd_podcasts, "podcast": cmd_podcast, "subscribe": cmd_subscribe,
           "unsubscribe": cmd_unsubscribe, "opmlimport": cmd_opmlimport, "opmlexport": cmd_opmlexport,
           "podcastsearch": cmd_podcastsearch, "episodeprogress": cmd_episodeprogress,
           "episodevideo": cmd_episodevideo, "videowindow": cmd_videowindow}

COMMANDS = {
    "ping": cmd_ping,
    "search": cmd_search,
    "library": cmd_library,
    "album": cmd_album,
    "artist": cmd_artist,
    "artistsongs": cmd_artistsongs,
    "playlist": cmd_playlist,
    "station": cmd_station,
    "stationmore": cmd_stationmore,
    "chart": cmd_chart,
    "genre": cmd_genre,
    "radio": cmd_radio,
    "shuffle": cmd_shuffle,
    "home": cmd_home,
    "explore": cmd_explore,
    "star": cmd_star,
    "lyrics": cmd_lyrics,
    "cover": cmd_cover,
    "scrobble": cmd_scrobble,
    "playqueue": cmd_playqueue,
    "savequeue": cmd_savequeue,
    "play": cmd_play,
    "enqueue": cmd_enqueue,
    "persist": cmd_persist,
    "video": cmd_video,
    "videooffset": cmd_videooffset,
}


def run(cmd, args):
    if not isinstance(args, dict):
        args = {}
    if cmd in OFFLINE:
        return OFFLINE[cmd](args)
    if cmd not in COMMANDS:
        raise Fail("unknown command")
    return COMMANDS[cmd](args, load_config())


# --- worker --------------------------------------------------------------------


class Worker:
    def __init__(self):
        self.lock = threading.Lock()
        self.busy = 0
        self.last = time.monotonic()
        self.pool = ThreadPoolExecutor(max_workers=6)

    def reply(self, obj):
        line = json.dumps(obj, separators=(",", ":")) + "\n"
        with self.lock:
            sys.stdout.write(line)
            sys.stdout.flush()

    def handle(self, rid, cmd, args):
        try:
            self.reply({"id": rid, "ok": True, "result": run(cmd, args)})
        except Fail as e:
            self.reply({"id": rid, "ok": False, "error": str(e)})
        except Exception as e:  # never let one request take the worker down
            self.reply({"id": rid, "ok": False, "error": "helper error: %s" % type(e).__name__})
        finally:
            with self.lock:
                self.busy -= 1
                self.last = time.monotonic()

    def watchdog(self):
        while True:
            time.sleep(5)
            with self.lock:
                idle = self.busy == 0 and time.monotonic() - self.last > IDLE_EXIT
            if idle:
                os._exit(0)

    def serve(self):
        threading.Thread(target=self.watchdog, daemon=True).start()
        for raw in sys.stdin:
            if len(raw) > 512 * 1024:
                continue
            try:
                req = json.loads(raw)
                rid = req.get("id")
                cmd = str(req.get("cmd") or "")
                args = req.get("args") or {}
            except (ValueError, AttributeError):
                continue
            with self.lock:
                self.busy += 1
                self.last = time.monotonic()
            self.pool.submit(self.handle, rid, cmd, args)
        self.pool.shutdown(wait=True)


def main(argv):
    if argv and argv[0] == "serve":
        Worker().serve()
        return 0
    if not argv:
        sys.stdout.write(__doc__)
        return 2
    try:
        args = json.loads(argv[1]) if len(argv) > 1 else {}
        result = run(argv[0], args)
    except ValueError:
        print(json.dumps({"ok": False, "error": "args must be JSON"}))
        return 2
    except Fail as e:
        print(json.dumps({"ok": False, "error": str(e)}))
        return 1
    print(json.dumps({"ok": True, "result": result}, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
