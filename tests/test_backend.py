"""Tests for backend/octo.py that need no server: run with
python3 -m unittest discover -s tests"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "backend"))
import octo  # noqa: E402


class Untrusted(unittest.TestCase):
    def test_text_is_flattened_and_bounded(self):
        self.assertEqual(octo.text("a\nb\r\x00c"), "a b c")
        self.assertEqual(len(octo.text("x" * 5000)), octo.MAX_TEXT)
        self.assertEqual(octo.text(None), "")

    def test_markup_stays_text(self):
        # The shell shows it as plain text; the helper passes it on unchanged.
        s = octo.song({"id": "a1", "title": '<img src="https://example.invalid/t">'})
        self.assertEqual(s["title"], '<img src="https://example.invalid/t">')

    def test_ids_are_checked(self):
        self.assertEqual(octo.safe_id("cmx0h2mvl04n33tg12s8n82md"), "cmx0h2mvl04n33tg12s8n82md")
        for bad in ["", "../etc", "a b", "a;rm", "x" * 300, None]:
            with self.assertRaises(octo.Fail):
                octo.safe_id(bad)
        self.assertIsNone(octo.song({"id": "../x", "title": "t"}))

    def test_numbers_are_clamped(self):
        self.assertEqual(octo.number("12"), 12)
        self.assertEqual(octo.number("junk"), 0)
        self.assertEqual(octo.number(10**12), 10**9)
        self.assertEqual(octo.number(-5), 0)


class Normalised(unittest.TestCase):
    def test_subsonic_song(self):
        s = octo.song({"id": "s1", "title": "Go Easy", "artist": "GTA", "album": "VI", "albumId": "al1",
                       "coverArt": "al1_abc", "duration": "192", "track": 7, "starred": "2026-01-01"})
        self.assertEqual(s["cover"], "al1_abc")
        self.assertEqual(s["duration"], 192)
        self.assertTrue(s["starred"])

    def test_outside_song_is_marked(self):
        s = octo.song({"id": "ext-deezer-song-12345", "title": "Go", "isExternal": True})
        self.assertTrue(s["external"])
        self.assertFalse(octo.song({"id": "s1", "title": "Go"})["external"])
        # The mark survives the trip through the shell's queue.
        back = octo.queue_arg({"songs": [s]})[0]
        self.assertTrue(back["external"])

    def test_octo_playlists_are_marked(self):
        self.assertEqual(octo.playlist({"id": "p1", "name": "Deep Cuts", "octoList": "deepCuts"})["octo"], "deepCuts")
        self.assertEqual(octo.playlist({"id": "p2", "name": "Mine"})["octo"], "")

    def test_top_songs_take_library_and_outside_songs(self):
        body = {"entry": [{"rank": 1, "song": {"id": "s1", "title": "A"}},
                          {"rank": 2, "song": {"id": "ext-deezer-song-9", "title": "B", "isExternal": True}},
                          {"rank": 3}]}
        self.assertEqual([s["id"] for s in octo.top_songs(body)], ["s1", "ext-deezer-song-9"])

    def test_download(self):
        d = octo.download({"key": "acq-1", "title": "Go", "artist": "A", "state": "Downloading", "progress": 1.7})
        self.assertEqual((d["state"], d["progress"], d["songId"]), ("downloading", 1.0, ""))
        self.assertEqual(octo.download({"id": "x", "progress": "junk"})["progress"], -1.0)
        half = octo.download({"id": "y", "state": "downloading", "bytesDone": 50, "bytesTotal": 200, "note": "From YouTube"})
        self.assertEqual((half["progress"], half["note"]), (0.25, "From YouTube"))
        self.assertEqual(octo.download({"id": "z", "state": "done", "note": "Kept the version"})["note"], "")


class Config(unittest.TestCase):
    def test_check_config(self):
        # The password is kept as typed: it may start or end with a space.
        self.assertEqual(octo.check_config(" https://m.example/ ", "me", " pw "), ("https://m.example", "me", " pw "))
        for args in [("ftp://x", "u", "k"), ("https://x", "", "k"), ("https://x", "u", "")]:
            with self.assertRaises(octo.Fail):
                octo.check_config(*args)

    def test_configure_writes_private_file(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "sub", "config.json")
            with mock.patch.dict(os.environ, {"OMARCHY_OCTO_CONFIG": path}), \
                    mock.patch.object(octo, "call", return_value={"type": "navidrome", "serverVersion": "0.65.0"}):
                r = octo.cmd_configure({"url": "https://m.example", "username": "me", "password": "secret"})
            self.assertTrue(r["configured"])
            self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
            with open(path) as f:
                self.assertEqual(json.load(f)["password"], "secret")
            self.assertNotIn("password", r)

    def test_password_never_travels(self):
        import hashlib
        import urllib.parse
        url = octo.api_url(("https://m.example", "me", "secret"), "stream", {"id": "s1"})
        self.assertNotIn("secret", url)
        q = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(url).query))
        self.assertEqual(q["t"], hashlib.md5(("secret" + q["s"]).encode()).hexdigest())
        # A new salt every time.
        other = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(octo.api_url(("https://m", "me", "secret"), "ping")).query))
        self.assertNotEqual(q["s"], other["s"])


class Stations(unittest.TestCase):
    def test_more_leaves_out_what_is_queued(self):
        with mock.patch.object(octo, "call", return_value={"stationSongs": {"entry": [{"id": "n1", "title": "x"}]}}) as call:
            r = octo.cmd_stationmore({"id": "st-1", "after": ["a", "../bad", "b"], "count": 20}, ("https://m", "u", "k"))
        self.assertEqual(call.call_args.kwargs["after"], ["a", "b"])
        self.assertEqual([s["id"] for s in r["songs"]], ["n1"])

    def test_own_playlists_leave_octo_lists_out(self):
        lists = {"playlists": {"playlist": [{"id": "p1", "name": "Mine"}, {"id": "p2", "name": "Deep Cuts", "octoList": "deepCuts"}]}}
        with mock.patch.object(octo, "call", return_value=lists):
            r = octo.cmd_library({"kind": "playlists"}, ("https://m", "u", "k"))
        self.assertEqual([p["id"] for p in r["items"]], ["p1"])


class SaveQueue(unittest.TestCase):
    def test_window_around_current(self):
        ids = ["s%d" % i for i in range(400)]
        with mock.patch.object(octo, "call") as call:
            octo.cmd_savequeue({"ids": ids, "index": 300, "position": 12.5}, ("https://m", "u", "k"))
        kwargs = call.call_args.kwargs
        self.assertEqual(kwargs["current"], "s300")
        self.assertEqual(kwargs["id"][0], "s250")
        self.assertEqual(len(kwargs["id"]), 150)  # s250..s399
        self.assertEqual(kwargs["position"], 12500)

    def test_bad_ids_are_dropped(self):
        with mock.patch.object(octo, "call") as call:
            octo.cmd_savequeue({"ids": ["ok1", "../bad", "ok2"], "index": 1}, ("https://m", "u", "k"))
        self.assertEqual(call.call_args.kwargs["id"], ["ok1", "ok2"])


class Redirects(unittest.TestCase):
    """The token is in the query: it must not follow a redirect to another
    host (a login proxy)."""

    def serve(self, handler):
        import http.server
        srv = http.server.HTTPServer(("127.0.0.1", 0), handler)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.server_close)  # cleanups run last first: after shutdown
        self.addCleanup(srv.shutdown)
        return "http://127.0.0.1:%d" % srv.server_port

    def test_other_host_is_refused_same_host_is_followed(self):
        import http.server
        seen = []

        class Other(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                seen.append(self.path)
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b"{}")

            def log_message(self, *a):
                pass

        other = self.serve(Other)

        class Octo(Other):
            def do_GET(self):
                if self.path.startswith("/away"):
                    self.send_response(302)
                    self.send_header("Location", other + "/login?redirect_url=" + self.path)
                    self.end_headers()
                elif self.path.startswith("/here"):
                    self.send_response(302)
                    self.send_header("Location", "/ok")
                    self.end_headers()
                else:
                    super().do_GET()

        octo_url = self.serve(Octo)
        with self.assertRaises(octo.Fail):
            octo.fetch(octo_url + "/away?t=token&s=salt", 100)
        self.assertEqual(seen, [])
        data, _ = octo.fetch(octo_url + "/here", 100)
        self.assertEqual(data, b"{}")


class Player(unittest.TestCase):
    def test_two_quick_plays_start_one_mpv_and_reap_it(self):
        started = []
        real_popen = subprocess.Popen
        song = {"type": "song", "id": "s1", "title": "T", "artist": "A", "duration": 1}
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": d}), \
                mock.patch.object(octo, "mpv_alive", side_effect=lambda: threading.Event().wait(0.05) or bool(started)), \
                mock.patch.object(octo, "mpv_command"), \
                mock.patch.object(octo.subprocess, "Popen", side_effect=lambda *a, **k: started.append(real_popen(["true"])) or started[-1]):
            threads = [threading.Thread(target=octo.start_queue, args=(("https://m", "u", "k"), [song], 0))
                       for _ in range(4)]
            for t in threads:
                t.start()
            for t in threads:
                t.join()
        self.assertEqual(len(started), 1)
        deadline = time.monotonic() + 5
        while started[0].returncode is None and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertIsNotNone(started[0].returncode)  # waited on: no zombie left

    def test_artist_songs_keep_album_order(self):
        def call(_cfg, endpoint, **p):
            if endpoint == "getArtist":
                return {"artist": {"id": "ar", "name": "X", "album": [
                    {"id": "old", "name": "Old", "year": 1990}, {"id": "new", "name": "New", "year": 2020}]}}
            return {"album": {"song": [{"id": p["id"] + "1", "title": "a"}, {"id": p["id"] + "2", "title": "b"}]}}

        with mock.patch.object(octo, "call", side_effect=call):
            r = octo.cmd_artistsongs({"id": "ar"}, ("https://m", "u", "k"))
        self.assertEqual([s["id"] for s in r["songs"]], ["new1", "new2", "old1", "old2"])


class Worker(unittest.TestCase):
    def test_unknown_command_is_an_error_not_a_crash(self):
        with self.assertRaises(octo.Fail):
            octo.run("nope", {})

    def test_status_without_config(self):
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.dict(os.environ, {"OMARCHY_OCTO_CONFIG": os.path.join(d, "none.json")}):
            self.assertEqual(octo.run("status", {}), {"configured": False, "reason": "not configured"})


def clip(title, artist="Pitty", kind="", duration=255, views=0, vid="x7WHL-o5tMo"):
    return {"id": vid, "kind": kind, "title": title, "artist": artist, "duration": duration, "views": views}


class Video(unittest.TestCase):
    def score(self, c, artist="Pitty", title="Equalize", duration=232):
        return octo.score_clip(c, artist, title, duration)

    def test_official_clip_beats_a_label_upload_of_the_album_track(self):
        official = self.score(clip("Pitty - Equalize (Clipe Oficial)"))
        upload = self.score(clip("Pitty - Equalize", artist="Deck", duration=233))
        self.assertGreater(official, upload)

    def test_the_label_counts_when_youtube_music_gives_it(self):
        labelled = self.score(clip("Equalize", kind="MUSIC_VIDEO_TYPE_OMV", views=76_000_000))
        self.assertGreater(labelled, self.score(clip("Equalize")))

    def test_art_tracks_covers_and_live_takes_are_out(self):
        for c in [clip("Equalize", kind="MUSIC_VIDEO_TYPE_ATV"),
                  clip("Pitty - Equalize (Ao Vivo)"),
                  clip("Equalize - Pitty - Cover banda reggaetown", artist="Raphael souza"),
                  clip("Pitty - Equalize (Letra)", artist="Jessica Stein")]:
            self.assertIsNone(self.score(c), c["title"])

    def test_a_word_of_the_song_title_keeps_its_result(self):
        # "Live" in the song's own title is no reason to drop it.
        self.assertIsNotNone(octo.score_clip(clip("Live Forever (Official Video)", artist="Oasis"),
                                             "Oasis", "Live Forever", 255))

    def test_other_songs_and_other_artists_are_out(self):
        self.assertIsNone(self.score(clip("Teto De Vidro (Clipe Oficial)")))
        self.assertIsNone(self.score(clip("Equalize (Official Video)", artist="Someone Else")))

    def test_a_far_shorter_or_far_longer_cut_is_out(self):
        self.assertIsNone(self.score(clip("Equalize (Clipe Oficial)", duration=100)))
        self.assertIsNone(self.score(clip("Equalize (Clipe Oficial)", duration=500)))

    def test_feat_and_brackets_in_the_song_title_are_ignored(self):
        self.assertIsNotNone(octo.score_clip(clip("Its Goin Down (Official Video)", artist="Linkin Park"),
                                             "Linkin Park", "Its Goin Down (Feat Mike Shinoda)", 249))

    def test_a_joint_songs_video_on_one_of_its_artists_channels_counts(self):
        # "Joseph" is posted under Serj Tankian, the last of three credited.
        self.assertIsNotNone(octo.score_clip(
            clip("Joseph", artist="Serj Tankian", kind="MUSIC_VIDEO_TYPE_OMV", duration=258),
            "Falling In Reverse, Corey Taylor & Serj Tankian", "Joseph", 258))

    def test_youtube_music_search_is_read(self):
        def item(vid, kind, title, meta):
            return {"musicResponsiveListItemRenderer": {
                "playlistItemData": {"videoId": vid},
                "overlay": {"watchEndpointMusicConfig": {"musicVideoType": kind}},
                "flexColumns": [
                    {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": title}]}}},
                    {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [
                        {"text": t} for t in meta]}}}]}}
        body = {"contents": [item("vjVkXlxsO8Q", "MUSIC_VIDEO_TYPE_OMV", "Papercut",
                                  ["Linkin Park", " • ", "383M views", " • ", "3:13"]),
                             item("x7WHL-o5tMo", "", "Pitty - Equalize (Clipe Oficial)",
                                  ["Pitty", " • ", "4:15"])]}
        resp = mock.MagicMock()
        resp.read.return_value = json.dumps(body).encode()
        resp.__enter__.return_value = resp
        with mock.patch.object(octo.urllib.request, "urlopen", return_value=resp):
            found = octo.ytm_search("linkin park papercut")
        self.assertEqual(found[0], {"id": "vjVkXlxsO8Q", "kind": "MUSIC_VIDEO_TYPE_OMV", "title": "Papercut",
                                    "artist": "Linkin Park", "duration": 193, "views": 383_000_000})
        self.assertEqual(found[1]["duration"], 255)
        self.assertEqual(found[1]["views"], 0)

    def test_the_clip_is_lined_up_with_a_longer_intro(self):
        import random
        rnd = random.Random(7)
        song = [rnd.random() if rnd.random() < 0.3 else 0.0 for _ in range(int(200 * octo.ENV_FPS))]
        intro = int(12.5 * octo.ENV_FPS)
        clip_env = [0.0] * intro + song + [0.0] * int(3 * octo.ENV_FPS)
        offset, sure = octo.best_offset(song, clip_env, 15.5)
        self.assertAlmostEqual(offset, 12.5, places=1)
        self.assertGreater(sure, 0.5)

    def test_too_little_audio_is_not_lined_up(self):
        self.assertEqual(octo.best_offset([0.1] * 10, [0.1] * 10, 0), (0.0, 0.0))

    @unittest.skipUnless(shutil.which("ffmpeg"), "needs ffmpeg")
    def test_a_still_cover_is_not_a_moving_picture(self):
        with tempfile.TemporaryDirectory() as d:
            still, moving = os.path.join(d, "still.mp4"), os.path.join(d, "moving.mp4")
            for src, out in [("color=c=blue:s=160x90:d=20", still), ("testsrc2=s=160x90:d=20", moving)]:
                subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", src, "-pix_fmt", "yuv420p", out],
                               check=True)
            self.assertFalse(octo.is_moving(still))
            self.assertTrue(octo.is_moving(moving))

    def test_a_still_cover_is_skipped_for_the_next_and_the_match_is_cached(self):
        candidates = [dict(clip("Equalize"), id="stillcover1", score=9.0),
                      dict(clip("Equalize (Clipe Oficial)"), id="x7WHL-o5tMo", score=8.0)]
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.dict(os.environ, {"XDG_CACHE_HOME": d}), \
                mock.patch.object(octo, "find_candidates", return_value=candidates) as find, \
                mock.patch.object(octo, "fetch_video", side_effect=self.touch), \
                mock.patch.object(octo, "is_moving", side_effect=lambda p: "stillcover1" not in p), \
                mock.patch.object(octo, "line_up", return_value=(20.6, 0.7)) as line_up:
            args = {"artist": "Pitty", "title": "Equalize", "duration": 232, "id": "1dYFCfmeVrTslAANCHMKJI"}
            r = octo.cmd_video(args, None)
            self.assertEqual((r["videoId"], r["offset"], r["sure"]), ("x7WHL-o5tMo", 20.6, 0.7))
            self.assertEqual(r["tried"], ["stillcover1", "x7WHL-o5tMo"])
            again = octo.cmd_video(args, None)
            self.assertEqual(again["videoId"], "x7WHL-o5tMo")
            self.assertEqual(find.call_count, 1)
            self.assertEqual(line_up.call_count, 1)

    def touch(self, folder, vid, height=480):
        path = os.path.join(folder, "%s.%dp.mp4" % (vid, height))
        open(path, "w").close()
        return path

    SONG = {"artist": "Pitty", "title": "Equalize", "duration": 232, "id": "1dYFCfmeVrTslAANCHMKJI"}

    def cached(self, d, candidates, **patches):
        """cmd_video with YouTube, downloads and lining up stubbed; `find`
        returns the candidates not skipped."""
        def find(artist, title, duration, skip=()):
            return [c for c in candidates if c["id"] not in skip]
        stack = [mock.patch.dict(os.environ, {"XDG_CACHE_HOME": d}),
                 mock.patch.object(octo, "find_candidates", side_effect=find),
                 mock.patch.object(octo, "fetch_video", side_effect=patches.get("fetch", self.touch)),
                 mock.patch.object(octo, "is_moving", return_value=True),
                 mock.patch.object(octo, "line_up", side_effect=patches.get("line_up", lambda *a: (0.0, 0.5)))]
        return stack

    def run_video(self, d, candidates, args, **patches):
        stack = self.cached(d, candidates, **patches)
        for p in stack:
            p.start()
        try:
            return octo.cmd_video(args, None)
        finally:
            for p in reversed(stack):
                p.stop()

    def candidates(self, *ids):
        return [dict(clip("Equalize (Clipe Oficial)"), id=i, score=9.0 - n) for n, i in enumerate(ids)]

    def test_try_again_turns_down_every_clip_seen_then_starts_over(self):
        cands = self.candidates("aaaaaaaaaaa", "bbbbbbbbbbb", "ccccccccccc")
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(self.run_video(d, cands, self.SONG)["videoId"], "aaaaaaaaaaa")
            again = dict(self.SONG, refresh=True)
            self.assertEqual(self.run_video(d, cands, again)["videoId"], "bbbbbbbbbbb")
            self.assertEqual(self.run_video(d, cands, again)["videoId"], "ccccccccccc")
            none = self.run_video(d, cands, again)
            self.assertFalse(none["found"])
            self.assertTrue(none["exhausted"])
            # Asked without refresh, the answer stays "none left".
            self.assertFalse(self.run_video(d, cands, self.SONG)["found"])
            self.assertEqual(self.run_video(d, cands, again)["videoId"], "aaaaaaaaaaa")

    def test_streamed_a_clip_is_found_and_lined_up_never_downloaded(self):
        cands = self.candidates("stillcover1", "bbbbbbbbbbb")
        fetch = mock.Mock(side_effect=self.touch)
        with tempfile.TemporaryDirectory() as d:
            r = self.run_video(d, cands, dict(self.SONG, stream=True), fetch=fetch)
            self.assertEqual(r["videoId"], "stillcover1")
            self.assertNotIn("path", r)
            fetch.assert_not_called()
            # Downloaded later (another setting), it is checked then: a still
            # cover goes for the next best.
            with mock.patch.object(octo, "is_moving", side_effect=lambda p: "stillcover1" not in p):
                stack = self.cached(d, cands, fetch=self.touch)
                kept = stack[:3] + stack[4:]                    # all but is_moving's
                for x in kept:
                    x.start()
                try:
                    r = octo.cmd_video(self.SONG, None)
                finally:
                    for x in reversed(kept):
                        x.stop()
            self.assertEqual(r["videoId"], "bbbbbbbbbbb")
            self.assertTrue(r["path"].endswith(".mp4"))

    def test_a_song_whose_length_is_unknown_is_not_lined_up_yet(self):
        cands = [dict(clip("Equalize (Clipe Oficial)", duration=255), id="aaaaaaaaaaa", score=9.0)]
        line_up = mock.Mock(return_value=(20.0, 0.8))
        with tempfile.TemporaryDirectory() as d:
            r = self.run_video(d, cands, dict(self.SONG, duration=0), line_up=line_up)
            self.assertEqual((r["offset"], r["sure"]), (0.0, 0.0))
            line_up.assert_not_called()
            r = self.run_video(d, cands, self.SONG, line_up=line_up)
            self.assertEqual(r["offset"], 20.0)
            line_up.assert_called_once()

    def test_an_offset_set_by_hand_is_kept(self):
        cands = self.candidates("aaaaaaaaaaa")
        with tempfile.TemporaryDirectory() as d, mock.patch.dict(os.environ, {"XDG_CACHE_HOME": d}):
            with self.assertRaises(octo.Fail):
                octo.cmd_videooffset(dict(self.SONG, offset=1), None)
            self.run_video(d, cands, self.SONG, line_up=lambda *a: (3.0, 0.1))
            self.assertEqual(octo.cmd_videooffset(dict(self.SONG, offset="4.5"), None),
                             {"offset": 4.5, "sure": 1.0})
            r = self.run_video(d, cands, self.SONG)
            self.assertEqual((r["offset"], r["sure"]), (4.5, 1.0))
            with self.assertRaises(octo.Fail):
                octo.cmd_videooffset(dict(self.SONG, offset="soon"), None)

    def test_the_quality_asked_for_is_downloaded_within_bounds(self):
        heights = []
        def fetch(folder, vid, height=480):
            heights.append(height)
            return self.touch(folder, vid, height)
        cands = self.candidates("aaaaaaaaaaa")
        with tempfile.TemporaryDirectory() as d:
            r = self.run_video(d, cands, dict(self.SONG, height=720), fetch=fetch)
            self.assertTrue(r["path"].endswith("aaaaaaaaaaa.720p.mp4"))
            self.run_video(d, cands, dict(self.SONG, height=99999), fetch=fetch)
            self.run_video(d, cands, dict(self.SONG, height="junk"), fetch=fetch)
        self.assertEqual(heights[:2], [720, 720])
        self.assertEqual(heights[2:], [2160, 480])
        self.assertIn("height<=720", octo.video_format(720))

    def test_two_asks_for_one_song_download_it_once(self):
        calls = []
        def fetch(folder, vid, height=480):
            calls.append(vid)
            time.sleep(0.05)
            return self.touch(folder, vid, height)
        cands = self.candidates("aaaaaaaaaaa")
        with tempfile.TemporaryDirectory() as d:
            stack = self.cached(d, cands, fetch=fetch)
            for p in stack:
                p.start()
            try:
                threads = [threading.Thread(target=octo.cmd_video, args=(self.SONG, None)) for _ in range(2)]
                for t in threads:
                    t.start()
                for t in threads:
                    t.join()
            finally:
                for p in reversed(stack):
                    p.stop()
        # The first looks and downloads (twice: once to check it moves, once
        # for its path); the second finds it cached and only asks for the path.
        self.assertEqual(len(calls), 3)

    def test_keep_never_drops_below_a_few_videos(self):
        with tempfile.TemporaryDirectory() as d:
            for i in range(8):
                p = os.path.join(d, "v%d.480p.mp4" % i)
                open(p, "w").close()
                os.utime(p, (i, i))
            with mock.patch.object(octo, "prune_videos", wraps=octo.prune_videos) as prune:
                self.run_video(d, self.candidates("aaaaaaaaaaa"), dict(self.SONG, keep=1))
            self.assertEqual(prune.call_args[0][1], octo.VIDEO_KEEP_MIN)


RSS = b"""<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
<channel>
  <title>Show
 Name</title>
  <itunes:author>Host</itunes:author>
  <description>&lt;p&gt;About &lt;b&gt;the&lt;/b&gt; show&lt;/p&gt;</description>
  <itunes:image href="https://img.example.invalid/show.jpg"/>
  <item>
    <guid>older-guid</guid><title>Older</title>
    <pubDate>Mon, 01 Jan 2024 10:00:00 +0000</pubDate>
    <itunes:duration>45:30</itunes:duration>
    <enclosure url="https://cdn.example.invalid/older.mp3?x=1&amp;y=2" type="audio/mpeg" length="1"/>
  </item>
  <item>
    <guid>newer-guid</guid><title>&lt;img src="https://t.example.invalid/x"&gt; Newer</title>
    <pubDate>Tue, 02 Jan 2024 10:00:00 +0000</pubDate>
    <itunes:duration>1:02:03</itunes:duration>
    <itunes:image href="https://img.example.invalid/ep.jpg"/>
    <enclosure url="https://cdn.example.invalid/newer.mp3" type="audio/mpeg"/>
  </item>
  <item><title>No enclosure</title><guid>none</guid></item>
  <item><title>File</title><guid>f</guid><enclosure url="file:///etc/passwd"/></item>
  <item><title>Script</title><guid>j</guid><enclosure url="javascript:alert(1)"/></item>
  <item><title>Odd</title><guid>odd</guid><itunes:duration>soon</itunes:duration><pubDate>whenever</pubDate>
    <enclosure url="http://cdn.example.invalid/odd.mp3"/></item>
</channel>
</rss>"""

ATOM = b"""<?xml version="1.0"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Atom Show</title><author><name>Writer</name></author><logo>https://img.example.invalid/a.png</logo>
  <entry><id>urn:1</id><title>One</title><published>2025-03-04T05:06:07Z</published>
    <link rel="enclosure" href="https://cdn.example.invalid/one.ogg"/></entry>
</feed>"""

FEED = "https://feeds.example.invalid/show.xml"


class PodcastFeeds(unittest.TestCase):
    def test_rss_show_and_episodes(self):
        show, eps = octo.parse_feed(RSS, FEED)
        self.assertEqual((show["title"], show["author"], show["description"]), ("Show  Name", "Host", "About the show"))
        self.assertTrue(show["cover"].startswith(octo.IMAGE_PREFIX))
        self.assertEqual([e["title"] for e in eps], ['<img src="https://t.example.invalid/x"> Newer', "Older", "Odd"])
        newer, older, odd = eps
        self.assertEqual((newer["duration"], older["duration"], odd["duration"]), (3723, 2730, 0))
        self.assertEqual(older["url"], "https://cdn.example.invalid/older.mp3?x=1&y=2")
        self.assertEqual(older["date"], 1704103200)
        self.assertEqual(odd["date"], 0)
        self.assertEqual((newer["artist"], newer["show"], newer["guid"]), ("Show  Name", "Show  Name", "newer-guid"))
        # The episode's own picture, else the show's.
        self.assertNotEqual(newer["cover"], older["cover"])
        self.assertEqual(older["cover"], show["cover"])
        for e in eps:
            self.assertEqual(octo.safe_id(e["id"]), e["id"])
            self.assertTrue(octo.is_episode_id(e["id"]))

    def test_atom(self):
        show, eps = octo.parse_feed(ATOM, FEED)
        self.assertEqual((show["title"], show["author"]), ("Atom Show", "Writer"))
        self.assertEqual((eps[0]["url"], eps[0]["date"]), ("https://cdn.example.invalid/one.ogg", 1741064767))

    def test_malformed_and_hostile_feeds_are_refused(self):
        for bad in [b"<rss><channel><title>cut", b"{}", b"<html><body>hi</body></html>",
                    b'<?xml version="1.0"?><!DOCTYPE r [<!ENTITY a "aaaa">]><rss><channel/></rss>']:
            with self.assertRaises(octo.Fail):
                octo.parse_feed(bad, FEED)

    def test_dtd_is_refused_however_it_is_dressed(self):
        dtd = '<!DOCTYPE r [<!ENTITY a "aaaa">]>'
        body = "<rss><channel><title>&a;</title></channel></rss>"
        docs = [
            ("<!-- <x> -->" + dtd + body).encode(),
            ('<?xml version="1.0" encoding="UTF-16"?>' + dtd + body).encode("utf-16"),
        ]
        for doc in docs:
            with self.assertRaises(octo.Fail):
                octo.parse_feed(doc, FEED)
            self.assertTrue(octo.has_dtd(doc))

    def test_show_notes_quoting_a_doctype_still_parse(self):
        feed = (b'<?xml version="1.0"?><rss><channel><title>S</title><item><guid>g</guid>'
                b'<description><![CDATA[<!DOCTYPE html><p>notes</p>]]></description>'
                b'<enclosure url="https://cdn.example.invalid/a.mp3"/></item></channel></rss>')
        self.assertEqual(len(octo.parse_feed(feed, FEED)[1]), 1)

    def test_durations(self):
        for value, secs in [("3600", 3600), ("90.5", 90), ("05:07", 307), ("1:00:00", 3600), ("", 0),
                            ("-5", 0), ("1:2:3:4", 0), ("nan", 0), ("inf", 0), ("abc", 0)]:
            self.assertEqual(octo.parse_duration(value), secs, value)

    def test_only_web_urls(self):
        self.assertEqual(octo.web_url("https://a.example.invalid/x y.mp3"), "https://a.example.invalid/x%20y.mp3")
        for bad in ["file:///etc/passwd", "ftp://a/b", "javascript:x", "https://", "http://a/\nb", "https://a/" + "x" * 3000, None]:
            self.assertEqual(octo.web_url(bad), "", bad)


class SubsonicErrors(unittest.TestCase):
    """The shell shows the sign-in prompt by matching these exact strings."""
    CFG = ("https://m.example", "u", "k")

    def answer(self, body):
        if not isinstance(body, bytes):
            body = json.dumps({"subsonic-response": body}).encode()
        return mock.patch.object(octo, "fetch", return_value=(body, "application/json"))

    def fail(self, body):
        with self.answer(body), self.assertRaises(octo.Fail) as ctx:
            octo.call(self.CFG, "ping")
        return str(ctx.exception)

    def test_codes_map_to_the_strings_the_shell_matches(self):
        for code in (40, 41, 42, 43, 44):
            self.assertEqual(self.fail({"status": "failed", "error": {"code": code, "message": "x"}}),
                             "auth failed")
        self.assertEqual(self.fail({"status": "failed", "error": {"code": 70}}), "not found")
        self.assertEqual(self.fail({"status": "failed", "error": {"code": 10, "message": "Missing id"}}),
                         "Missing id")
        self.assertEqual(self.fail({"status": "failed"}), "server refused")
        self.assertEqual(self.fail(b"<html>login</html>"), "not a Subsonic server")
        with self.answer({"status": "ok", "x": 1}):
            self.assertEqual(octo.call(self.CFG, "ping")["x"], 1)

    def test_http_401_and_403_are_auth_failed(self):
        import http.server

        class Denied(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(401 if self.path.startswith("/a") else 403)
                self.end_headers()

            def log_message(self, *a):
                pass
        srv = http.server.HTTPServer(("127.0.0.1", 0), Denied)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        base = "http://127.0.0.1:%d" % srv.server_port
        for path in ("/a", "/b"):
            with self.assertRaises(octo.Fail) as ctx:
                octo.fetch(base + path, 100)
            self.assertEqual(str(ctx.exception), "auth failed")

    def test_lyrics_synced_and_plain(self):
        synced = {"lyricsList": {"structuredLyrics": [
            {"synced": True, "line": [{"start": 1500, "value": "one"}, {"start": 3000, "value": "two"}]}]}}
        plain = {"lyricsList": {"structuredLyrics": [
            {"synced": False, "line": [{"value": "la"}, {"value": "la la"}]}]}}
        with mock.patch.object(octo, "call", return_value=synced):
            r = octo.cmd_lyrics({"id": "s1"}, self.CFG)
        self.assertEqual(r, {"synced": True, "lines": [{"t": 1.5, "text": "one"}, {"t": 3.0, "text": "two"}]})
        with mock.patch.object(octo, "call", return_value=plain):
            r = octo.cmd_lyrics({"id": "s1"}, self.CFG)
        self.assertEqual(r, {"synced": False, "lines": [{"t": -1, "text": "la"}, {"t": -1, "text": "la la"}]})
        with mock.patch.object(octo, "call", side_effect=octo.Fail("not found")):
            self.assertEqual(octo.cmd_lyrics({"id": "s1"}, self.CFG), {"synced": False, "lines": []})

    def test_playqueue_index_and_position(self):
        body = {"playQueue": {"current": "s2", "position": 42500, "changedBy": "web",
                              "entry": [{"id": "s1", "title": "A"}, {"id": "s2", "title": "B"}]}}
        with mock.patch.object(octo, "call", return_value=body):
            r = octo.cmd_playqueue({}, self.CFG)
        self.assertEqual((r["index"], r["position"], r["changedBy"]), (1, 42.5, "web"))
        self.assertEqual([x["id"] for x in r["queue"]], ["s1", "s2"])
        with mock.patch.object(octo, "call", return_value={}):
            r = octo.cmd_playqueue({}, self.CFG)
        self.assertEqual((r["queue"], r["index"], r["position"]), ([], -1, 0.0))


class Shelves(unittest.TestCase):
    def test_sign_in_and_connection_failures_reach_the_shell(self):
        for why in ("auth failed", "not configured", "unreachable"):
            with mock.patch.object(octo, "call", side_effect=octo.Fail(why)):
                for cmd in (octo.cmd_home, octo.cmd_explore):
                    with self.assertRaises(octo.Fail) as ctx:
                        cmd({}, {})
                    self.assertEqual(str(ctx.exception), why)

    def test_one_shelf_missing_leaves_the_others(self):
        def call(cfg, endpoint, **params):
            if endpoint == "getTopChart":
                raise octo.Fail("not found")
            return {"albumList2": {"album": [{"id": "a1", "name": "A", "artist": "B"}]},
                    "playlists": {}}
        with mock.patch.object(octo, "call", side_effect=call):
            r = octo.cmd_home({}, {})
        keys = [s["key"] for s in r["sections"]]
        self.assertNotIn("popular", keys)
        self.assertIn("recent", keys)


class Podcasts(unittest.TestCase):
    def setUp(self):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        self.dir = d
        env = mock.patch.dict(os.environ, {"OMARCHY_OCTO_CONFIG": os.path.join(d, "cfg", "config.json"),
                                           "XDG_CACHE_HOME": os.path.join(d, "cache")})
        env.start()
        self.addCleanup(env.stop)

    def serve(self, feeds):
        """web_fetch answering from `feeds` (url -> bytes or an exception)."""
        calls = []

        def fetch(url, limit):
            calls.append(url)
            body = feeds.get(url)
            if isinstance(body, Exception) or body is None:
                raise body or octo.Fail("feed unreachable")
            return body, "application/rss+xml"
        p = mock.patch.object(octo, "web_fetch", side_effect=fetch)
        p.start()
        self.addCleanup(p.stop)
        return calls

    def test_subscribe_checks_the_feed_and_files_are_private(self):
        self.serve({FEED: RSS, "https://x.example.invalid/page": b"<html/>"})
        with self.assertRaises(octo.Fail):
            octo.run("subscribe", {"url": "https://x.example.invalid/page"})
        with self.assertRaises(octo.Fail):
            octo.run("subscribe", {"url": "file:///etc/passwd"})
        self.assertEqual(octo.subscriptions(), [])
        r = octo.run("subscribe", {"url": FEED})
        self.assertTrue(r["item"]["subscribed"])
        self.assertEqual(octo.subscriptions(), [FEED])
        self.assertEqual(os.stat(octo.podcast_file("podcasts.json")).st_mode & 0o777, 0o600)
        octo.run("unsubscribe", {"feed": FEED})
        self.assertEqual(octo.subscriptions(), [])

    def test_a_broken_feed_is_flagged_not_fatal_and_feeds_are_cached(self):
        broken = "https://down.example.invalid/feed"
        calls = self.serve({FEED: RSS, broken: octo.Fail("feed unreachable")})
        octo.save_subscriptions([FEED, broken])
        r = octo.run("podcasts", {})
        errors = {s["feed"]: s["error"] for s in r["shows"]}
        self.assertEqual(errors, {FEED: "", broken: "feed unreachable"})
        self.assertEqual([e["title"] for e in r["latest"]][1:], ["Older", "Odd"])  # newest first, undated last
        octo.run("podcasts", {})
        self.assertEqual(calls.count(FEED), 1)      # within the hour: from the cache
        octo.run("podcasts", {"refresh": True})
        self.assertEqual(calls.count(FEED), 2)

    def test_one_feed_failing_oddly_leaves_the_others(self):
        import http.client
        cut = "https://cut.example.invalid/feed"
        accent = "https://caf\u00e9.example.invalid/f\u00e9ed"
        octo.save_subscriptions([FEED, cut, accent])

        def opener(req, timeout=None):
            if req.full_url == cut:
                raise http.client.IncompleteRead(b"<rss")
            if req.full_url == FEED:
                resp = mock.MagicMock()
                resp.__enter__.return_value = resp
                resp.read.return_value = RSS
                resp.headers.get.return_value = "application/rss+xml"
                return resp
            raise ValueError("cannot be encoded")
        with mock.patch.object(octo.WEB_OPENER, "open", side_effect=opener):
            r = octo.run("podcasts", {})
        errors = {s["feed"]: s["error"] for s in r["shows"]}
        self.assertEqual(errors[FEED], "")
        self.assertEqual(errors[cut], "feed unreachable")
        self.assertTrue(errors[[f for f in errors if f.startswith("https://caf")][0]])
        self.assertEqual(octo.web_url(accent), "https://caf%C3%A9.example.invalid/f%C3%A9ed")

    def test_a_feed_that_stops_answering_keeps_its_episodes(self):
        feeds = {FEED: RSS}
        self.serve(feeds)
        octo.load_feed(FEED)
        feeds[FEED] = octo.Fail("feed unreachable")
        show, eps, error = octo.load_feed(FEED, refresh=True)
        self.assertEqual((show["title"], len(eps), error), ("Show  Name", 3, "feed unreachable"))

    def test_opml_round_trip(self):
        self.serve({FEED: RSS})
        octo.load_feed(FEED)
        src = os.path.join(self.dir, "in.opml")
        with open(src, "w") as f:
            f.write('<?xml version="1.0"?><opml version="1.0"><body><outline text="g">'
                    '<outline type="rss" text="A" xmlUrl="%s"/><outline xmlUrl="file:///etc/passwd"/>'
                    '<outline type="rss" xmlUrl="http://b.example.invalid/rss"/>'
                    '<outline type="rss" xmlUrl="%s"/></outline></body></opml>' % (FEED, FEED))
        self.assertEqual(octo.run("opmlimport", {"path": src})["added"], 2)
        self.assertEqual(octo.run("opmlimport", {"path": src})["added"], 0)
        out = os.path.join(self.dir, "out.opml")
        self.assertEqual(octo.run("opmlexport", {"path": out}), {"path": out, "count": 2})
        with open(out) as f:
            self.assertIn('text="Show  Name"', f.read())
        octo.save_subscriptions([])
        octo.run("opmlimport", {"path": out})
        self.assertEqual(octo.subscriptions(), [FEED, "http://b.example.invalid/rss"])
        for bad in ["relative.opml", os.path.join(self.dir, "missing.opml")]:
            with self.assertRaises(octo.Fail):
                octo.run("opmlimport", {"path": bad})
        with open(src, "w") as f:
            f.write("<rss/>")
        with self.assertRaises(octo.Fail):
            octo.run("opmlimport", {"path": src})
        dtd = '<!DOCTYPE o [<!ENTITY a "aaaa">]><opml><body/></opml>'
        for doc in [("<!-- <x> -->" + dtd).encode(), dtd.encode("utf-16")]:
            with open(src, "wb") as f:
                f.write(doc)
            with self.assertRaises(octo.Fail):
                octo.run("opmlimport", {"path": src})

    def test_progress_resume_and_played(self):
        eid = "ep-" + "a" * 24
        save = lambda **a: octo.run("episodeprogress", dict(a, id=eid))
        self.assertEqual(save(position=120.4, duration=1000), {"id": eid, "position": 120.4, "played": False, "video": False})
        self.serve({})
        merged = octo.with_progress([{"id": eid}, {"id": "ep-other"}])
        self.assertEqual([(e["position"], e["played"]) for e in merged], [(120.4, False), (0.0, False)])
        self.assertTrue(save(position=960)["played"])            # past 95%, duration remembered
        self.assertEqual(save(played=False), {"id": eid, "position": 0.0, "played": False, "video": False})
        self.assertTrue(save(played=True)["played"])
        for bad in [{"id": "s1", "position": 1}, {"id": eid, "position": "soon"}, {"id": eid, "position": "nan"}]:
            with self.assertRaises(octo.Fail):
                octo.run("episodeprogress", bad)

    def test_search_keeps_results_with_a_feed(self):
        body = {"results": [{"collectionName": "Found", "artistName": "Them", "feedUrl": FEED,
                             "artworkUrl600": "https://img.example.invalid/f.jpg"},
                            {"collectionName": "No feed"}, {"collectionName": "Bad", "feedUrl": "file:///x"}]}
        self.serve({})
        with mock.patch.object(octo, "web_fetch", return_value=(json.dumps(body).encode(), "application/json")) as f:
            r = octo.run("podcastsearch", {"q": "found"})
        self.assertIn("media=podcast", f.call_args[0][0])
        self.assertEqual([(i["title"], i["feed"], i["subscribed"]) for i in r["items"]], [("Found", FEED, False)])
        # Its picture is fetched by id, through the helper.
        self.assertTrue(r["items"][0]["cover"].startswith(octo.IMAGE_PREFIX))
        with mock.patch.object(octo, "web_fetch", return_value=(b"\x89PNG", "image/png")):
            path = octo.cmd_cover({"id": r["items"][0]["cover"]}, None)["path"]
        self.assertTrue(os.path.exists(path))
        with self.assertRaises(octo.Fail):
            octo.cmd_cover({"id": octo.IMAGE_PREFIX + "unknown"}, None)


class MixedQueue(unittest.TestCase):
    CFG = ("https://m.example", "u", "k")
    EP = {"type": "episode", "id": "ep-" + "b" * 24, "title": "Ep, one", "show": "Show", "artist": "Show",
          "url": "https://cdn.example.invalid/e.mp3?token=1", "duration": 60}

    def test_m3u_has_songs_from_octo_and_episodes_from_their_host(self):
        queue = octo.queue_arg({"songs": [{"type": "song", "id": "s1", "title": "Song", "artist": "A"}, self.EP,
                                          dict(self.EP, id="ep-" + "c" * 24, url="file:///etc/passwd"),
                                          dict(self.EP, id="s2")]})
        self.assertEqual([q["type"] for q in queue], ["song", "episode"])
        with tempfile.TemporaryDirectory() as d, mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": d}), \
                mock.patch.object(octo, "mpv_alive", return_value=True), \
                mock.patch.object(octo, "mpv_command") as mpv:
            octo.start_queue(self.CFG, queue, 1)
            with open(os.path.join(d, "omarchy-octo", "queue.m3u")) as f:
                lines = f.read().splitlines()
            self.assertEqual(lines[0], "#EXTM3U")
            self.assertTrue(lines[2].startswith("https://m.example/rest/stream.view?"))
            self.assertEqual(lines[3], "#EXTINF:60,Show - Ep  one")
            self.assertEqual(lines[4], self.EP["url"])
            self.assertIn(mock.call(["playlist-play-index", 1]), mpv.call_args_list)
            # A shell reload gets both back.
            self.assertEqual([q["type"] for q in octo.cmd_localqueue({})["queue"]], ["song", "episode"])

    def test_enqueue_adds_an_episode_by_its_url(self):
        song = {"type": "song", "id": "s1", "title": "Song"}
        with tempfile.TemporaryDirectory() as d, mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": d}), \
                mock.patch.object(octo, "mpv_alive", return_value=True), \
                mock.patch.object(octo, "mpv_command") as mpv:
            r = octo.cmd_enqueue({"songs": [self.EP], "queue": [song], "index": 0, "mode": "next"}, self.CFG)
        self.assertEqual(mpv.call_args[0][0], ["loadfile", self.EP["url"], "insert-at", 1])
        self.assertEqual([q["type"] for q in r["queue"]], ["song", "episode"])

    def test_episodes_never_reach_octo(self):
        with mock.patch.object(octo, "call") as call:
            for cmd, args in [("star", {"id": self.EP["id"], "on": True}), ("scrobble", {"id": self.EP["id"]})]:
                with self.assertRaises(octo.Fail):
                    octo.COMMANDS[cmd](args, self.CFG)
            octo.cmd_savequeue({"ids": ["s1", self.EP["id"], "s2"], "index": 0}, self.CFG)
        self.assertEqual(call.call_count, 1)
        self.assertEqual(call.call_args.kwargs["id"], ["s1", "s2"])


class EpisodeVideo(unittest.TestCase):
    EID = "ep-" + "d" * 24
    SHOW = "Byte Talk - A Weekly Show About Code"
    TITLE = "1062: Is Searching Dead? We Answer Your Questions"
    # A search as yt-dlp gives it (trimmed): the show's own upload among others.
    FOUND = [
        {"id": "Aaaaaaaaa00", "title": "Is Caching Still Needed? Choosing an Approach",
         "channel": "Big Tech Talks", "duration": 670},
        {"id": "Aaaaaaaaa01", "title": "Is Searching Dead? We Answer Your Questions",
         "channel": "Byte Talk", "duration": 3029},
        {"id": "Aaaaaaaaa03", "title": "Is Searching Dead? We Answer Your Questions",
         "channel": "Clips Daily", "duration": 3100},
        {"id": "Aaaaaaaaa02", "title": "Is Searching Dead? We Answer Your Questions",
         "channel": "Byte Talk Silicon", "duration": 3000},
    ]

    def setUp(self):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        env = mock.patch.dict(os.environ, {"OMARCHY_OCTO_CONFIG": os.path.join(d, "cfg", "config.json"),
                                           "XDG_CACHE_HOME": os.path.join(d, "cache"),
                                           "XDG_RUNTIME_DIR": os.path.join(d, "run")})
        env.start()
        self.addCleanup(env.stop)
        self.fetched, self.kept = [], []
        self.real_fetch = octo.fetch_episode_video

        def fetch(video_id, height, kind="av", keep=octo.EPISODE_VIDEO_KEEP):
            self.kept.append(keep)
            path = os.path.join(octo.episode_video_dir(), octo.VIDEO_FILES[kind] % video_id)
            if not os.path.exists(path):                        # as the real one: once
                self.fetched.append((video_id, kind))
                open(path, "wb").close()
            return path
        for name, fake in [("yt_search", lambda q, *a: list(self.FOUND)), ("fetch_episode_video", fetch)]:
            p = mock.patch.object(octo, name, side_effect=fake)
            p.start()
            self.addCleanup(p.stop)

    def watch(self, **extra):
        return octo.run("episodevideo", dict({"id": self.EID, "title": self.TITLE, "show": self.SHOW,
                                              "duration": 3028}, **extra))

    def test_the_show_s_own_upload_is_picked(self):
        self.assertEqual(octo.show_name(self.SHOW), "Byte Talk")
        score = lambda c, d=3028: octo.score_episode_video(c, self.SHOW, self.TITLE, d)
        self.assertIsNone(score(self.FOUND[0]))
        self.assertGreater(score(self.FOUND[1]), score(self.FOUND[2]))
        self.assertLess(score(self.FOUND[3]), score(self.FOUND[1]))        # not the show's channel
        self.assertEqual(octo.episode_title(self.TITLE), self.TITLE[6:])
        # Far longer or shorter than the episode, it is another thing.
        self.assertIsNone(score(self.FOUND[1], 6000))
        r = self.watch()
        self.assertTrue(r["found"])
        self.assertEqual((r["videoId"], r["channel"], r["videoDuration"]), ("Aaaaaaaaa01", "Byte Talk", 3029))
        self.assertTrue(r["path"].endswith("/episode-videos/Aaaaaaaaa01.av.mp4"))
        # Found once: the next ask is the file on disk, nothing searched or fetched.
        self.watch()
        self.assertEqual(self.fetched, [("Aaaaaaaaa01", "av")])
        octo.yt_search.reset_mock()
        # To stream, nothing is downloaded; for the panel, the picture alone.
        self.assertNotIn("path", self.watch(fetch="none"))
        self.assertTrue(self.watch(fetch="v")["path"].endswith("/Aaaaaaaaa01.v.mp4"))
        self.assertEqual(octo.yt_search.call_count, 0)

    def test_one_episode_video_is_kept_unless_the_settings_say_more(self):
        for extra in ({}, {"keep": 3}, {"keep": 99}, {"keep": "x"}):
            self.watch(fetch="v", **extra)
        self.assertEqual(self.kept, [1, 3, 20, 1])
        folder = octo.episode_video_dir()

        def download(args, **kw):
            open(args[args.index("-o") + 1].replace("%(ext)s", "mp4"), "wb").close()
        with mock.patch.object(octo, "ytdlp", side_effect=download):
            for n, vid in enumerate(["Aaaaaaaaa11", "Aaaaaaaaa12", "Aaaaaaaaa13"]):
                self.real_fetch(vid, 480, "v")
                os.utime(os.path.join(folder, vid + ".v.mp4"), (n + 1000, n + 1000))
            self.assertEqual(sorted(n for n in os.listdir(folder) if n.endswith(".mp4")), ["Aaaaaaaaa13.v.mp4"])
            self.real_fetch("Aaaaaaaaa14", 480, "av", keep=2)
            self.assertEqual(sorted(n for n in os.listdir(folder) if n.endswith(".mp4")),
                             ["Aaaaaaaaa13.v.mp4", "Aaaaaaaaa14.av.mp4"])

    def test_another_video_then_none_left(self):
        self.assertEqual(self.watch()["videoId"], "Aaaaaaaaa01")
        self.assertEqual(self.watch(refresh=True)["videoId"], "Aaaaaaaaa02")   # closest in length
        self.assertEqual(self.watch(refresh=True)["videoId"], "Aaaaaaaaa03")
        r = self.watch(refresh=True)
        self.assertFalse(r["found"])
        self.assertTrue(r["exhausted"])
        # The one playing is kept, and still plays.
        self.assertEqual(octo.episode_video(self.EID)["videoId"], "Aaaaaaaaa03")
        q = octo.queue_arg({"songs": [{"type": "episode", "id": self.EID, "title": "Ep", "video": True,
                                       "url": "https://cdn.example.invalid/e.mp3"}]})
        self.assertTrue(q[0]["video"])
        self.assertTrue(octo.stream_url(None, q[0]).endswith("/Aaaaaaaaa03.av.mp4"))
        self.assertEqual(self.watch(refresh=True)["videoId"], "Aaaaaaaaa01")   # starts over

    def test_mpv_plays_the_file_only_once_it_is_there(self):
        ep = {"type": "episode", "id": self.EID, "title": "Ep", "url": "https://cdn.example.invalid/e.mp3",
              "duration": 3028, "video": True, "path": "/etc/passwd"}
        q = octo.queue_arg({"songs": [ep]})
        self.assertNotIn("video", q[0])                       # nothing found yet
        self.assertEqual(octo.stream_url(None, q[0]), ep["url"])
        self.watch(fetch="none")
        # Found but not downloaded: streamed, or, as a file, the feed's audio.
        q = octo.queue_arg({"songs": [dict(ep, source="stream")]})
        self.assertEqual((q[0]["video"], q[0]["source"], q[0]["videoDuration"]), (True, "stream", 3029))
        self.assertEqual(octo.stream_url(None, q[0]), "ytdl://https://www.youtube.com/watch?v=Aaaaaaaaa01")
        self.assertNotIn("video", octo.queue_arg({"songs": [ep]})[0])
        # The picture alone is no sound to play.
        self.watch(fetch="v")
        self.assertNotIn("video", octo.queue_arg({"songs": [ep]})[0])
        self.watch()
        q = octo.queue_arg({"songs": [ep]})
        self.assertEqual((q[0]["video"], q[0]["source"]), (True, "file"))
        self.assertNotIn("path", q[0])
        self.assertTrue(octo.stream_url(None, q[0]).endswith("/episode-videos/Aaaaaaaaa01.av.mp4"))
        self.assertEqual(octo.stream_url(None, dict(q[0], video=False)), ep["url"])
        # A source it doesn't know is the file's; an address is never taken from the shell.
        q = octo.queue_arg({"songs": [dict(ep, source="ytdl://https://evil.example.invalid/")]})
        self.assertEqual(q[0]["source"], "file")

    def test_a_line_in_the_playlist_is_one_line(self):
        ep = {"type": "episode", "id": self.EID, "title": "Ep\nytdl://https://evil.example.invalid/\r",
              "artist": "Show\n", "url": "https://cdn.example.invalid/e.mp3"}
        q = octo.queue_arg({"songs": [ep]})
        self.assertEqual(len(octo.entry_line(q[0]).splitlines()), 1)

    def test_only_an_mpv_that_streams_gets_a_stream(self):
        self.watch(fetch="none")
        ep = {"type": "episode", "id": self.EID, "title": "Ep", "url": "https://cdn.example.invalid/e.mp3",
              "video": True, "source": "stream"}
        q = octo.queue_arg({"songs": [ep]})
        alive = [True]
        sent = []

        def command(cmd, timeout=2.0):
            sent.append(cmd)
            if cmd == ["get_property", "ytdl"]:
                return {"data": False}
            if cmd == ["quit"]:
                alive[0] = False
            return {"data": None}
        with mock.patch.object(octo, "mpv_alive", side_effect=lambda: alive[0]), \
                mock.patch.object(octo, "mpv_command", side_effect=command), \
                mock.patch.object(octo.subprocess, "Popen") as popen:
            popen.side_effect = lambda *a, **k: alive.__setitem__(0, True) or mock.Mock()
            octo.start_queue(None, q, 0)
        self.assertIn(["quit"], sent)
        argv = popen.call_args[0][0]
        self.assertIn("--ytdl=yes", argv)
        self.assertIn("--script-opts=ytdl_hook-exclude=.", argv)

    def test_the_video_window_streams_only_a_checked_video(self):
        with self.assertRaises(octo.Fail):
            octo.run("videowindow", {"videoId": "https://evil.example.invalid/x"})
        started = []
        # No window yet: loading into one fails, the new one answers.
        answer = lambda c, t=2.0: bool(started) if c == ["get_property", "pid"] else False
        with mock.patch.object(octo, "video_window_command", side_effect=answer), \
                mock.patch.object(octo.subprocess, "run") as hypr, \
                mock.patch.object(octo.subprocess, "Popen", side_effect=lambda *a, **k: started.append(1) or mock.Mock()) as popen, \
                mock.patch.object(octo.os.path, "exists", side_effect=lambda p, real=os.path.exists:
                                  p.endswith("video.sock") or real(p)):
            r = octo.run("videowindow", {"videoId": "Aaaaaaaaa01", "start": 60, "corner": "top-left; os.exit()"})
        self.assertTrue(r["socket"].endswith("/omarchy-octo/video.sock"))
        argv = popen.call_args[0][0]
        self.assertEqual(argv[-1], "ytdl://https://www.youtube.com/watch?v=Aaaaaaaaa01")
        for flag in ("--no-audio", "--no-input-default-bindings", "--script-opts=ytdl_hook-exclude=.",
                     "--wayland-app-id=omarchy-octo-video", "--start=60"):
            self.assertIn(flag, argv)
        # The window's rule: from fixed values only, an unknown corner is the default one.
        rule = hypr.call_args[0][0][2]
        self.assertNotIn("os.exit", rule)
        self.assertIn('"(monitor_w-window_w-40)", "(monitor_h-window_h-40)"', rule)

    def test_the_choice_to_watch_is_kept_with_the_progress(self):
        save = lambda **a: octo.run("episodeprogress", dict(a, id=self.EID))
        save(position=100, duration=3028)
        self.assertEqual(save(video=True), {"id": self.EID, "position": 100.0, "played": False, "video": True})
        self.assertTrue(save(position=200, duration=3028)["video"])
        self.assertFalse(save(video=False)["video"])
        self.assertEqual(save(position=300)["position"], 300.0)


if __name__ == "__main__":
    unittest.main()
